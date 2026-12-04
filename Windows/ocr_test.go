package main

import (
	"os"
	"testing"
	"time"
)

func TestOCRRecognizesChineseAndEnglishPixels(t *testing.T) {
	changed := make(chan struct{}, 8)
	idx := newOCRIndex(func() { changed <- struct{}{} })
	defer idx.Close()
	var entries []Entry
	for _, name := range []string{"zh", "en"} {
		img, err := os.ReadFile("ocrdata/testdata/" + name + ".png")
		if err != nil {
			t.Fatal(err)
		}
		entries = append(entries, Entry{ID: name, Title: "图片", PNG: img})
	}
	idx.Update(entries)
	timer := time.NewTimer(4 * time.Minute)
	defer timer.Stop()
	for {
		zh, en := idx.Filter(entries, "会议记录"), idx.Filter(entries, "project atlas")
		if len(zh) == 1 && zh[0].ID == "zh" && len(en) == 1 && en[0].ID == "en" {
			break
		}
		select {
		case <-changed:
		case <-timer.C:
			idx.mu.Lock()
			for id, d := range idx.live {
				t.Logf("fixture %s recognized as %q", id, d.text)
			}
			idx.mu.Unlock()
			t.Fatal("OCR did not find both fixture phrases")
		}
	}
	idx.Update(nil)
	if got := idx.Filter(entries, "会议记录"); len(got) != 0 {
		t.Fatal("cleared OCR result resurfaced")
	}
}

func TestOCRFiltersTextAndFilenameImmediately(t *testing.T) {
	idx := newOCRIndex(nil)
	defer idx.Close()
	entries := []Entry{{ID: "a", Text: "PLAN for Atlas"}, {ID: "b", Filename: "会议摘要.png"}}
	if got := idx.Filter(entries, "atlas plan"); len(got) != 1 || got[0].ID != "a" {
		t.Fatal(got)
	}
	if got := idx.Filter(entries, "会议"); len(got) != 1 || got[0].ID != "b" {
		t.Fatal(got)
	}
	if len(idx.Filter(entries, "missing")) != 0 {
		t.Fatal("unrelated term matched")
	}
}
