package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
	"unicode"
)

const (
	hMaxRecords = 40
	hMaxEntry   = 8 << 20
	hMaxHistory = 32 << 20
	hMaxPixels  = 16_777_216
)

type Entry struct {
	ID       string    `json:"-"`
	Created  time.Time `json:"-"`
	Title    string    `json:"title"`
	Text     string    `json:"text,omitempty"`
	Filename string    `json:"filename,omitempty"`
	PNG      []byte    `json:"png,omitempty"`
	Files    []string  `json:"files,omitempty"`
	URL      string    `json:"url,omitempty"`
	HTML     []byte    `json:"html,omitempty"`
	RTF      []byte    `json:"rtf,omitempty"`
	NoCloud  bool      `json:"noCloud,omitempty"`
}

type History struct {
	dir         string
	mu          sync.RWMutex // guards the short in-memory UI snapshot swap only
	storeMu     sync.Mutex   // commits and pruning can block on disk or DPAPI
	clipboardMu sync.Mutex
	lastSeq     uint32
	entries     []Entry
}

type hReference struct {
	ID      string    `json:"id"`
	Created time.Time `json:"created"`
}

func (e Entry) size() int {
	n := len(e.Text) + len(e.Filename) + len(e.PNG) + len(e.URL) + len(e.HTML) + len(e.RTF)
	for _, f := range e.Files {
		n += len(f)
	}
	return n
}

func hLeaf(path string) string {
	return filepath.Base(strings.ReplaceAll(path, "\\", "/"))
}

func hTitle(e Entry) string {
	if len(e.Files) > 1 {
		return fmt.Sprintf("%s 等 %d 个文件", hLeaf(e.Files[0]), len(e.Files))
	}
	if e.Filename != "" {
		return e.Filename
	}
	if len(e.Files) == 1 {
		return hLeaf(e.Files[0])
	}
	if len(e.PNG) > 0 {
		return "图片"
	}
	value := e.Text
	if value == "" {
		value = e.URL
	}
	var b strings.Builder
	space := false
	n := 0
	for _, r := range value {
		if unicode.IsSpace(r) {
			space = b.Len() > 0
			continue
		}
		if space {
			b.WriteByte(' ')
			space = false
		}
		b.WriteRune(r)
		n++
		if n >= 140 {
			break
		}
	}
	if b.Len() > 0 {
		return b.String()
	}
	if len(e.HTML)+len(e.RTF) > 0 {
		return "富文本"
	}
	return "空白文本"
}

// The Windows implementation protects each payload with the current user's
// DPAPI key. The index contains only content digests and copy timestamps.
func loadHistory(dir string) (*History, error) {
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	h := &History{dir: dir, lastSeq: hCurrentSequence()}
	raw, err := hReadBounded(filepath.Join(dir, "index.json"), 16<<10)
	if errors.Is(err, os.ErrNotExist) {
		return h, h.pruneOrphans(nil)
	}
	if err != nil {
		return nil, err
	}
	var refs []hReference
	if err = json.Unmarshal(raw, &refs); err != nil {
		return nil, fmt.Errorf("历史索引损坏: %w", err)
	}
	total := 0
	seen := make(map[string]bool)
	for _, r := range refs {
		id, err := hex.DecodeString(r.ID)
		if err != nil || len(id) != sha256.Size || seen[r.ID] || len(h.entries) >= hMaxRecords {
			continue
		}
		raw, err = hReadBounded(h.recordPath(r.ID), hMaxEntry*6+(1<<20))
		if err != nil {
			continue
		}
		clear, err := hUnprotect(raw)
		if err != nil {
			continue
		}
		sum := sha256.Sum256(clear)
		if hex.EncodeToString(sum[:]) != r.ID {
			continue
		}
		var e Entry
		if json.Unmarshal(clear, &e) != nil || e.size() > hMaxEntry || total+e.size() > hMaxHistory {
			continue
		}
		e.ID, e.Created = r.ID, r.Created
		seen[r.ID] = true
		h.entries = append(h.entries, e)
		total += e.size()
	}
	return h, nil
}

func hReadBounded(path string, limit int64) ([]byte, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	stat, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if !stat.Mode().IsRegular() || stat.Size() > limit {
		return nil, errors.New("文件超出限制")
	}
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	if int64(len(b)) > limit {
		return nil, errors.New("文件超出限制")
	}
	return b, err
}

func (h *History) recordPath(id string) string { return filepath.Join(h.dir, "clip-"+id+".bin") }

// Entry contents are immutable after capture, so UI and OCR workers may retain
// their own slice snapshots while newer clipboard updates arrive.
func (h *History) Entries() []Entry {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return append([]Entry(nil), h.entries...)
}

func hAtomicWrite(path string, data []byte) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".clipring-save-*")
	if err != nil {
		return err
	}
	tmp := f.Name()
	defer os.Remove(tmp)
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func (h *History) add(e Entry) error {
	size := e.size()
	if size == 0 || size > hMaxEntry {
		return nil
	}
	e.Title = hTitle(e)
	raw, err := json.Marshal(e)
	if err != nil {
		return err
	}
	sum := sha256.Sum256(raw)
	e.ID = hex.EncodeToString(sum[:])
	e.Created = time.Now()
	h.storeMu.Lock()
	defer h.storeMu.Unlock()
	entries := []Entry{e}
	total := size
	known := false
	for _, v := range h.Entries() {
		if v.ID == e.ID {
			known = true
			continue
		}
		if len(entries) >= hMaxRecords || total+v.size() > hMaxHistory {
			break
		}
		entries = append(entries, v)
		total += v.size()
	}
	if !known {
		cipher, err := hProtect(raw)
		if err != nil {
			return err
		}
		if err = hAtomicWrite(h.recordPath(e.ID), cipher); err != nil {
			return err
		}
	}
	if err = h.saveIndex(entries); err != nil {
		return err
	}
	h.mu.Lock()
	h.entries = entries
	h.mu.Unlock()
	return h.pruneOrphans(entries)
}

func (h *History) saveIndex(entries []Entry) error {
	refs := make([]hReference, 0, len(entries))
	for _, e := range entries {
		refs = append(refs, hReference{e.ID, e.Created})
	}
	data, err := json.Marshal(refs)
	if err != nil {
		return err
	}
	return hAtomicWrite(filepath.Join(h.dir, "index.json"), data)
}

func (h *History) pruneOrphans(entries []Entry) error {
	keep := make(map[string]bool, len(entries))
	for _, e := range entries {
		keep[filepath.Base(h.recordPath(e.ID))] = true
	}
	files, err := os.ReadDir(h.dir)
	if err != nil {
		return err
	}
	for _, file := range files {
		name := file.Name()
		if file.IsDir() || keep[name] {
			continue
		}
		temporary := strings.HasPrefix(name, ".clipring-save-")
		record := false
		if strings.HasPrefix(name, "clip-") && strings.HasSuffix(name, ".bin") {
			raw, err := hex.DecodeString(strings.TrimSuffix(strings.TrimPrefix(name, "clip-"), ".bin"))
			record = err == nil && len(raw) == sha256.Size
		}
		if temporary || record {
			if err = os.Remove(filepath.Join(h.dir, name)); err != nil && !errors.Is(err, os.ErrNotExist) {
				return err
			}
		}
	}
	return nil
}

func (h *History) Clear() error {
	h.clipboardMu.Lock()
	defer h.clipboardMu.Unlock()
	h.storeMu.Lock()
	defer h.storeMu.Unlock()
	if err := h.saveIndex(nil); err != nil {
		return err
	}
	h.mu.Lock()
	h.entries = nil
	h.mu.Unlock()
	h.lastSeq = hCurrentSequence()
	return h.pruneOrphans(nil)
}
