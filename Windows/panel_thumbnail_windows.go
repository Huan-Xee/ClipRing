//go:build windows

package main

import (
	"bytes"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"unsafe"
)

type pBitmap struct {
	width, height int32
	pixels        []byte
}
type pBitmapInfo struct {
	Size                   uint32
	Width, Height          int32
	Planes, Bits           uint16
	Compression, ImageSize uint32
	XPels, YPels           int32
	Colors, Important      uint32
}

func (b *pBitmap) paint(dc uintptr, r pRect) {
	w, h := r.R-r.L, r.B-r.T
	if w*b.height > h*b.width {
		w = h * b.width / b.height
	} else {
		h = w * b.height / b.width
	}
	w, h = max(1, w), max(1, h)
	x, y := r.L+(r.R-r.L-w)/2, r.T+(r.B-r.T-h)/2
	header := pBitmapInfo{Size: 40, Width: b.width, Height: -b.height, Planes: 1, Bits: 32}
	pDrawBitmap.Call(dc, uintptr(x), uintptr(y), uintptr(w), uintptr(h), 0, 0, uintptr(b.width), uintptr(b.height), uintptr(unsafe.Pointer(&b.pixels[0])), uintptr(unsafe.Pointer(&header)), 0, 0x00CC0020)
}

type pThumbJob struct {
	source    []byte
	path      string
	preview   atomic.Pointer[pBitmap]
	cancelled atomic.Bool
}
type pThumbnails struct {
	jobs    chan *pThumbJob
	done    chan struct{}
	entries map[string]*pThumbJob
}

func pNewThumbnails(hwnd uintptr) *pThumbnails {
	t := &pThumbnails{jobs: make(chan *pThumbJob, 48), done: make(chan struct{}), entries: map[string]*pThumbJob{}}
	go func() {
		for {
			select {
			case <-t.done:
				return
			case job := <-t.jobs:
				if job.cancelled.Load() {
					continue
				}
				bitmap := pDecodeThumb(job)
				if bitmap != nil && !job.cancelled.Load() {
					job.preview.Store(bitmap)
					pPost.Call(hwnd, pThumbReady, 0, 0)
				}
			}
		}
	}()
	return t
}

func (t *pThumbnails) clear() {
	for _, job := range t.entries {
		job.cancelled.Store(true)
	}
	clear(t.entries)
	// Only the UI thread enqueues new jobs. Drop pending work from the old
	// presentation immediately so the next panel can enqueue its visible rows.
	for {
		select {
		case <-t.jobs:
		default:
			return
		}
	}
}
func (t *pThumbnails) close() { t.clear(); close(t.done) }

func pImageFile(path string) bool {
	switch strings.ToLower(filepath.Ext(path)) {
	case ".jpg", ".jpeg", ".png", ".gif", ".bmp", ".heic", ".webp", ".tif", ".tiff":
		return true
	}
	return false
}

func (t *pThumbnails) get(e Entry) *pBitmap {
	path := ""
	if len(e.PNG) == 0 {
		if len(e.Files) != 1 || !pImageFile(e.Files[0]) {
			return nil
		}
		path = e.Files[0]
	}
	if current := t.entries[e.ID]; current != nil {
		if current.path == path && bytes.Equal(current.source, e.PNG) {
			return current.preview.Load()
		}
		current.cancelled.Store(true)
	}
	job := &pThumbJob{source: e.PNG, path: path}
	select {
	case t.jobs <- job:
		t.entries[e.ID] = job
	default: // Another paint can retry after a worker finishes.
	}
	return nil
}

func pDecodeThumb(job *pThumbJob) *pBitmap {
	var r io.ReadSeeker
	if len(job.source) > 0 {
		r = bytes.NewReader(job.source)
	} else {
		if !hLocalImagePath(job.path) {
			return nil
		}
		f, err := os.Open(job.path)
		if err != nil {
			return nil
		}
		defer f.Close()
		info, err := f.Stat()
		if err != nil || !info.Mode().IsRegular() || info.Size() > 64<<20 {
			return nil
		}
		r = f
	}
	config, _, err := image.DecodeConfig(r)
	if err != nil || config.Width < 1 || config.Height < 1 || int64(config.Width)*int64(config.Height) > 32_000_000 || job.cancelled.Load() {
		return nil
	}
	if _, err = r.Seek(0, 0); err != nil {
		return nil
	}
	im, _, err := image.Decode(r)
	if err != nil || job.cancelled.Load() {
		return nil
	}
	bounds := im.Bounds()
	w, h := bounds.Dx(), bounds.Dy()
	long := max(w, h)
	if long < 1 {
		return nil
	}
	const size = 96
	tw, th := max(1, w*min(size, long)/long), max(1, h*min(size, long)/long)
	b := &pBitmap{width: int32(tw), height: int32(th), pixels: make([]byte, tw*th*4)}
	for y := 0; y < th; y++ {
		for x := 0; x < tw; x++ {
			red, green, blue, alpha := im.At(bounds.Min.X+x*w/tw, bounds.Min.Y+y*h/th).RGBA()
			i := (y*tw + x) * 4
			b.pixels[i] = byte((blue + 65535 - alpha) >> 8)
			b.pixels[i+1] = byte((green + 65535 - alpha) >> 8)
			b.pixels[i+2] = byte((red + 65535 - alpha) >> 8)
		}
	}
	return b
}
