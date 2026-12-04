package main

import (
	"bytes"
	"context"
	_ "embed"
	"errors"
	"image"
	"image/color"
	"image/png"
	"io"
	"strings"
	"sync"
	"unicode"

	"github.com/danlock/gogosseract"
	"golang.org/x/text/unicode/norm"
)

// chi_sim's character set includes Latin letters and digits. The matching
// regression test recognizes both scripts using one resident engine on x86.
//
//go:embed ocrdata/chi_sim.traineddata
var ocrModel []byte

type ocrDocument struct {
	id      string
	png     []byte
	text    string
	started bool
}

type ocrIndex struct {
	mu        sync.Mutex
	live      map[string]*ocrDocument
	base      map[string]string
	order     []*ocrDocument
	wake      chan struct{}
	done      chan struct{}
	closed    bool
	onChange  func()
	callbacks sync.WaitGroup
}

func newOCRIndex(onChange func()) *ocrIndex {
	idx := &ocrIndex{live: make(map[string]*ocrDocument), wake: make(chan struct{}, 1), done: make(chan struct{}), onChange: onChange}
	go idx.run()
	return idx
}

func (idx *ocrIndex) notifyWorker() {
	select {
	case idx.wake <- struct{}{}:
	default:
	}
}

func (idx *ocrIndex) Update(entries []Entry) {
	idx.mu.Lock()
	defer idx.mu.Unlock()
	if idx.closed {
		return
	}
	live := make(map[string]*ocrDocument)
	base := make(map[string]string, len(entries))
	order := make([]*ocrDocument, 0, len(entries))
	for _, e := range entries {
		// History IDs digest the immutable clipboard payload. Normalize long text
		// once at capture rather than on every keystroke on the UI thread.
		if value, ok := idx.base[e.ID]; ok {
			base[e.ID] = value
		} else {
			base[e.ID] = ocrSearchableText(e)
		}
		if len(e.PNG) == 0 {
			continue
		}
		doc := idx.live[e.ID]
		if doc == nil || !bytes.Equal(doc.png, e.PNG) {
			doc = &ocrDocument{id: e.ID, png: e.PNG}
		}
		live[e.ID] = doc
		order = append(order, doc)
	}
	idx.live, idx.order, idx.base = live, order, base
	idx.notifyWorker()
}

func ocrNormalize(text string) string {
	// Tesseract sometimes inserts a word boundary between adjacent Han glyphs.
	// Keep boundaries for Latin text, e.g. “annual report”.
	var out strings.Builder
	var previous rune
	space := false
	for _, r := range norm.NFKC.String(text) {
		if unicode.IsSpace(r) {
			space = out.Len() > 0
			continue
		}
		if space && !(unicode.Is(unicode.Han, previous) && unicode.Is(unicode.Han, r)) {
			out.WriteByte(' ')
		}
		out.WriteRune(unicode.ToLower(r))
		previous = r
		space = false
	}
	return out.String()
}

func ocrSearchableText(e Entry) string {
	parts := []string{e.Title, e.Text, e.Filename, e.URL}
	for _, file := range e.Files {
		parts = append(parts, hLeaf(file))
	}
	return ocrNormalize(strings.Join(parts, "\x00"))
}

func (idx *ocrIndex) Filter(entries []Entry, query string) []Entry {
	words := strings.Fields(ocrNormalize(query))
	if len(words) == 0 {
		return entries
	}
	idx.mu.Lock()
	base := idx.base
	text := make(map[string]string, len(idx.live))
	for id, doc := range idx.live {
		text[id] = doc.text
	}
	idx.mu.Unlock()
	out := make([]Entry, 0)
	for _, e := range entries {
		value, ok := base[e.ID]
		if !ok {
			value = ocrSearchableText(e)
		}
		matches := true
		for _, word := range words {
			if !strings.Contains(value, word) && !strings.Contains(text[e.ID], word) {
				matches = false
				break
			}
		}
		if matches {
			out = append(out, e)
		}
	}
	return out
}

func (idx *ocrIndex) next() (doc *ocrDocument, empty, closed bool) {
	idx.mu.Lock()
	defer idx.mu.Unlock()
	for _, d := range idx.order {
		if !d.started {
			d.started = true
			return d, false, false
		}
	}
	return nil, len(idx.live) == 0, idx.closed
}

func (idx *ocrIndex) run() {
	defer close(idx.done)
	ctx := context.Background()
	var engine *gogosseract.Tesseract
	closeEngine := func() {
		if engine != nil {
			_ = engine.Close(ctx)
			engine = nil
		}
	}
	defer closeEngine()
	for {
		doc, empty, closed := idx.next()
		if closed {
			return
		}
		if doc == nil {
			if empty {
				closeEngine()
			}
			<-idx.wake
			continue
		}
		pixels, err := ocrPixels(doc.png)
		if err != nil {
			continue
		}
		if !idx.current(doc) {
			continue
		}
		if engine == nil {
			cfg := gogosseract.Config{Language: "chi_sim", TrainingData: bytes.NewReader(ocrModel),
				Variables: map[string]string{"tessedit_pageseg_mode": "6", "user_defined_dpi": "160"}}
			cfg.Stdout, cfg.Stderr = io.Discard, io.Discard
			engine, err = gogosseract.New(ctx, cfg)
			if err != nil {
				continue
			}
		}
		if !idx.current(doc) {
			continue
		}
		if err = engine.LoadImage(ctx, bytes.NewReader(pixels), gogosseract.LoadImageOptions{}); err != nil {
			continue
		}
		recognized, err := engine.GetText(ctx, nil)
		_ = engine.ClearImage(ctx)
		if err != nil {
			continue
		}
		if len(recognized) > 64*1024 {
			recognized = recognized[:64*1024]
		}
		normalized := ocrNormalize(recognized)
		idx.mu.Lock()
		active := idx.live[doc.id] == doc && !idx.closed
		if active {
			doc.text = normalized
			idx.callbacks.Add(1)
		}
		idx.mu.Unlock()
		if active {
			if idx.onChange != nil {
				idx.onChange()
			}
			idx.callbacks.Done()
		}
	}
}

func (idx *ocrIndex) current(doc *ocrDocument) bool {
	idx.mu.Lock()
	defer idx.mu.Unlock()
	return !idx.closed && idx.live[doc.id] == doc
}

func (idx *ocrIndex) Close() {
	idx.mu.Lock()
	idx.closed = true
	idx.live = nil
	idx.order = nil
	idx.base = nil
	idx.notifyWorker()
	idx.mu.Unlock()
	// The 32-bit interpreter can still be inside a lengthy recognition call.
	// Stop delivering UI messages immediately. The worker frees its engine as
	// soon as that call returns; exiting the application needn't wait for it.
	idx.callbacks.Wait()
}

// Retain the stored full-resolution image for paste. Bound the copies made
// inside Leptonica and the WASM engine when recognizing large screenshots.
func ocrPixels(data []byte) ([]byte, error) {
	cfg, err := png.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	if cfg.Width < 1 || cfg.Height < 1 || int64(cfg.Width)*int64(cfg.Height) > hMaxPixels {
		return nil, errors.New("unexpected clipboard image dimensions")
	}
	long := max(cfg.Width, cfg.Height)
	const maxSide = 1800
	if long <= maxSide {
		return data, nil
	}
	im, err := png.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	w := max(1, int(int64(cfg.Width)*maxSide/int64(long)))
	h := max(1, int(int64(cfg.Height)*maxSide/int64(long)))
	out := image.NewGray(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			// Composite transparency onto white, as in a text document.
			r, g, b, a := im.At(int(int64(x)*int64(cfg.Width)/int64(w)), int(int64(y)*int64(cfg.Height)/int64(h))).RGBA()
			lum := (299*uint64(r) + 587*uint64(g) + 114*uint64(b)) / 1000
			out.SetGray(x, y, color.Gray{Y: uint8((lum + 65535 - uint64(a)) >> 8)})
		}
	}
	var buf bytes.Buffer
	err = (&png.Encoder{CompressionLevel: png.BestSpeed}).Encode(&buf, out)
	return buf.Bytes(), err
}
