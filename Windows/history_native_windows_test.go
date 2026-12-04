package main

import (
	"bytes"
	"image"
	"image/color"
	"testing"
)

func TestWindowsDPAPIUserProtectionRoundTrip(t *testing.T) {
	plain := []byte("本地剪贴板保护 sample")
	protected, err := hProtect(plain)
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(protected, plain) {
		t.Fatal("protected ciphertext contains test payload")
	}
	back, err := hUnprotect(protected)
	if err != nil || !bytes.Equal(back, plain) {
		t.Fatal("DPAPI round trip", err)
	}
}

func TestWindowsEditorAndExplorerFormats(t *testing.T) {
	im := image.NewNRGBA(image.Rect(0, 0, 3, 2))
	im.SetNRGBA(1, 1, color.NRGBA{R: 235, A: 255})
	pngData, err := hEncodePNG(im)
	if err != nil {
		t.Fatal(err)
	}
	e := Entry{Filename: "截图.png", Files: []string{`C:\folder\截图.png`}, PNG: pngData, NoCloud: true}
	formats, err := hPasteFormats(e, false)
	if err != nil {
		t.Fatal(err)
	}
	have := map[uintptr]bool{}
	for _, f := range formats {
		have[f.id] = true
	}
	if !have[hCFV5] || !have[hFormat("PNG")] || have[hCFDrop] || have[hCFText] || !have[hFormat("CanUploadToCloudClipboard")] {
		t.Fatal("incorrect editor formats", have)
	}
	formats, err = hPasteFormats(e, true)
	if err != nil {
		t.Fatal(err)
	}
	if formats[0].id != hCFDrop || hUTF16(formats[0].data[20:]) != e.Files[0] {
		t.Fatal("incorrect Explorer file list")
	}
}
