package main

import (
	"bytes"
	"image"
	"image/color"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"unicode/utf16"
)

func TestHistoryBoundedDedupPersistenceAndClear(t *testing.T) {
	dir := t.TempDir()
	h, err := loadHistory(dir)
	if err != nil {
		t.Fatal(err)
	}
	if err = h.add(Entry{Text: "开头", HTML: []byte("<b>开头</b>")}); err != nil {
		t.Fatal(err)
	}
	first := h.Entries()[0]
	if err = h.add(Entry{Text: "第二行"}); err != nil {
		t.Fatal(err)
	}
	if err = h.add(first); err != nil {
		t.Fatal(err)
	}
	got := h.Entries()
	if len(got) != 2 || got[0].ID != first.ID || got[0].Text != first.Text {
		t.Fatalf("unexpected history: %v", got)
	}
	for i := 0; i < hMaxRecords; i++ {
		if err = h.add(Entry{Text: strings.Repeat("词", i+1)}); err != nil {
			t.Fatal(err)
		}
	}
	restored, err := loadHistory(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(restored.Entries()) != hMaxRecords || restored.Entries()[0].ID != h.Entries()[0].ID {
		t.Fatal("lost record ordering or cap")
	}
	files, _ := filepath.Glob(filepath.Join(dir, "clip-*.bin"))
	if len(files) != hMaxRecords {
		t.Fatal("stale payloads", len(files))
	}
	if err = restored.Clear(); err != nil {
		t.Fatal(err)
	}
	restored, err = loadHistory(dir)
	if err != nil || len(restored.Entries()) != 0 {
		t.Fatal("clear failed", err)
	}
	files, _ = filepath.Glob(filepath.Join(dir, "clip-*.bin"))
	if len(files) != 0 {
		t.Fatal("clear left payloads")
	}
}

func TestHistoryIgnoresOversizedEntriesAndCapsAggregate(t *testing.T) {
	h, err := loadHistory(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if err = h.add(Entry{Text: strings.Repeat("a", hMaxEntry+1)}); err != nil || len(h.Entries()) != 0 {
		t.Fatal("oversized record was kept", err)
	}
	// Check the aggregate limit without producing many redundant files.
	for i := 0; i < 5; i++ {
		if err = h.add(Entry{Text: strings.Repeat(string(rune('A'+i)), hMaxEntry)}); err != nil {
			t.Fatal(err)
		}
	}
	if len(h.Entries()) != 4 {
		t.Fatalf("cap: got %d records", len(h.Entries()))
	}
}

func TestDIBPaddingOrientationBoundsAndTransparency(t *testing.T) {
	// 1x2, padded bottom-up BGR rows: red at top, blue at bottom.
	b := make([]byte, 48)
	hLE.PutUint32(b, 40)
	hLE.PutUint32(b[4:], 1)
	hLE.PutUint32(b[8:], 2)
	hLE.PutUint16(b[12:], 1)
	hLE.PutUint16(b[14:], 24)
	copy(b[40:], []byte{255, 0, 0, 0, 0, 0, 255, 0})
	img, err := hDecodeDIB(b)
	if err != nil {
		t.Fatal(err)
	}
	if img.NRGBAAt(0, 0) != (color.NRGBA{255, 0, 0, 255}) || img.NRGBAAt(0, 1) != (color.NRGBA{0, 0, 255, 255}) {
		t.Fatal("wrong pixels", img.Pix)
	}
	img.SetNRGBA(0, 0, color.NRGBA{30, 60, 90, 120})
	encoded, err := hEncodePNG(img)
	if err != nil {
		t.Fatal(err)
	}
	dib, err := hDIBForPNG(encoded)
	if err != nil {
		t.Fatal(err)
	}
	roundTrip, err := hDecodeDIB(dib)
	if err != nil || !bytes.Equal(img.Pix, roundTrip.Pix) {
		t.Fatal("PNG/DIBV5 round trip failed", err, roundTrip)
	}
	if _, err = hDecodeDIB(b[:46]); err == nil {
		t.Fatal("truncated rows accepted")
	}
	hLE.PutUint32(b[4:], 0x7fffffff)
	if _, err = hDecodeDIB(b); err == nil {
		t.Fatal("unbounded bitmap accepted")
	}
}

func TestBitmapFileOffsetUnicodeAndExplorerDrops(t *testing.T) {
	b := make([]byte, 68)
	copy(b, "BM")
	hLE.PutUint32(b[10:], 64)
	hLE.PutUint32(b[14:], 40)
	hLE.PutUint32(b[18:], 1)
	hLE.PutUint32(b[22:], 1)
	hLE.PutUint16(b[26:], 1)
	hLE.PutUint16(b[28:], 24)
	copy(b[64:], []byte{1, 2, 3})
	p, err := hNormalizeImage(b)
	if err != nil {
		t.Fatal(err)
	}
	im, _, err := image.Decode(bytes.NewReader(p))
	if err != nil {
		t.Fatal(err)
	}
	if got := color.NRGBAModel.Convert(im.At(0, 0)).(color.NRGBA); got != (color.NRGBA{3, 2, 1, 255}) {
		t.Fatal("bad BMP offset", got)
	}
	f := []string{`C:\文档\图 😀.png`, `D:\A B.txt`}
	d := hDrop(f)
	if hLE.Uint32(d) != 20 || hLE.Uint32(d[16:]) != 1 {
		t.Fatal("bad DROPFILES header")
	}
	d = d[20:]
	for _, expected := range f {
		if got := hUTF16(d); got != expected {
			t.Fatal("Unicode path corrupted", got)
		}
		d = d[2*(len(utf16.Encode([]rune(expected)))+1):]
	}
	if !bytes.Equal(d, []byte{0, 0}) {
		t.Fatal("missing HDROP list terminator")
	}
	if got := hTitle(Entry{Files: f}); got != "图 😀.png 等 2 个文件" {
		t.Fatal(got)
	}
}

func TestFailedIndexCommitLeavesPriorVisibleState(t *testing.T) {
	dir := t.TempDir()
	h, err := loadHistory(dir)
	if err != nil {
		t.Fatal(err)
	}
	if err = h.add(Entry{Text: "first"}); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "index.json")
	if err = os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err = os.Mkdir(path, 0700); err != nil {
		t.Fatal(err)
	}
	if err = h.add(Entry{Text: "second"}); err == nil {
		t.Fatal("expected failing commit")
	}
	if len(h.Entries()) != 1 || h.Entries()[0].Text != "first" {
		t.Fatal("published a failed update")
	}
}

func TestHistoryConcurrentReadersCommitAndClear(t *testing.T) {
	h, err := loadHistory(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	var workers sync.WaitGroup
	errors := make(chan error, 3)
	for group := 0; group < 3; group++ {
		workers.Add(1)
		go func(group int) {
			defer workers.Done()
			for n := 0; n < 12; n++ {
				snapshot := h.Entries()
				for _, e := range snapshot {
					if e.ID == "" || e.Title == "" {
						t.Error("reader observed partial record")
						return
					}
				}
				var err error
				if group == 0 && n%3 == 0 {
					err = h.Clear()
				} else {
					err = h.add(Entry{Text: strings.Repeat(string(rune('a'+group)), n+1)})
				}
				if err != nil {
					errors <- err
					return
				}
			}
		}(group)
	}
	workers.Wait()
	close(errors)
	for err := range errors {
		t.Fatal(err)
	}
	reopened, err := loadHistory(h.dir)
	if err != nil {
		t.Fatal(err)
	}
	all, saved := h.Entries(), reopened.Entries()
	if len(all) != len(saved) {
		t.Fatal("disk and current state differ")
	}
	for i := range all {
		if all[i].ID != saved[i].ID {
			t.Fatal("stored order changed")
		}
	}
}
