package main

import (
	"bytes"
	"errors"
	"fmt"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

var (
	hUser          = syscall.NewLazyDLL("user32.dll")
	hKernel        = syscall.NewLazyDLL("kernel32.dll")
	hCrypt         = syscall.NewLazyDLL("crypt32.dll")
	hOpen          = hUser.NewProc("OpenClipboard")
	hClose         = hUser.NewProc("CloseClipboard")
	hEmpty         = hUser.NewProc("EmptyClipboard")
	hGet           = hUser.NewProc("GetClipboardData")
	hSet           = hUser.NewProc("SetClipboardData")
	hAvail         = hUser.NewProc("IsClipboardFormatAvailable")
	hRegister      = hUser.NewProc("RegisterClipboardFormatW")
	hSequence      = hUser.NewProc("GetClipboardSequenceNumber")
	hAlloc         = hKernel.NewProc("GlobalAlloc")
	hLock          = hKernel.NewProc("GlobalLock")
	hUnlock        = hKernel.NewProc("GlobalUnlock")
	hSize          = hKernel.NewProc("GlobalSize")
	hFree          = hKernel.NewProc("GlobalFree")
	hLocalFree     = hKernel.NewProc("LocalFree")
	hDriveType     = hKernel.NewProc("GetDriveTypeW")
	hQueryDrop     = syscall.NewLazyDLL("shell32.dll").NewProc("DragQueryFileW")
	hProtectProc   = hCrypt.NewProc("CryptProtectData")
	hUnprotectProc = hCrypt.NewProc("CryptUnprotectData")
)

const (
	hCFText = 13 // CF_UNICODETEXT
	hCFDIB  = 8
	hCFDrop = 15
	hCFV5   = 17
)

type hBlob struct {
	size uint32
	data *byte
}

func hCryptBlob(proc *syscall.LazyProc, data []byte) ([]byte, error) {
	if len(data) == 0 {
		return nil, errors.New("空数据")
	}
	in := hBlob{uint32(len(data)), &data[0]}
	var out hBlob
	ok, _, err := proc.Call(uintptr(unsafe.Pointer(&in)), 0, 0, 0, 0, 1, uintptr(unsafe.Pointer(&out)))
	runtime.KeepAlive(data)
	if ok == 0 {
		return nil, err
	}
	defer hLocalFree.Call(uintptr(unsafe.Pointer(out.data)))
	return append([]byte(nil), unsafe.Slice(out.data, int(out.size))...), nil
}
func hProtect(b []byte) ([]byte, error)   { return hCryptBlob(hProtectProc, b) }
func hUnprotect(b []byte) ([]byte, error) { return hCryptBlob(hUnprotectProc, b) }

func hFormat(name string) uintptr {
	s, _ := syscall.UTF16PtrFromString(name)
	id, _, _ := hRegister.Call(uintptr(unsafe.Pointer(s)))
	return id
}
func hHas(id uintptr) bool {
	if id == 0 {
		return false
	}
	v, _, _ := hAvail.Call(id)
	return v != 0
}
func hReadFormat(id uintptr, limit int) []byte {
	if !hHas(id) {
		return nil
	}
	handle, _, _ := hGet.Call(id)
	if handle == 0 {
		return nil
	}
	size, _, _ := hSize.Call(handle)
	if size == 0 || size > uintptr(limit) {
		return nil
	}
	ptr, _, _ := hLock.Call(handle)
	if ptr == 0 {
		return nil
	}
	defer hUnlock.Call(handle)
	return append([]byte(nil), unsafe.Slice((*byte)(unsafe.Pointer(ptr)), int(size))...)
}
func hCurrentSequence() uint32 {
	seq, _, _ := hSequence.Call()
	return uint32(seq)
}

func hOpenBoard(owner uintptr) error {
	var err error
	for i := 0; i < 7; i++ {
		var ok uintptr
		ok, _, err = hOpen.Call(owner)
		if ok != 0 {
			return nil
		}
		if i < 6 {
			time.Sleep(5 * time.Millisecond)
		}
	}
	return fmt.Errorf("无法打开剪贴板: %w", err)
}

func hPaths() []string {
	handle, _, _ := hGet.Call(hCFDrop)
	if handle == 0 {
		return nil
	}
	count, _, _ := hQueryDrop.Call(handle, 0xffffffff, 0, 0)
	if count == 0 || count > 256 {
		return nil
	}
	files := make([]string, 0, count)
	total := 0
	for i := uintptr(0); i < count; i++ {
		n, _, _ := hQueryDrop.Call(handle, i, 0, 0)
		if n == 0 || n > 32767 {
			return nil
		}
		buf := make([]uint16, n+1)
		got, _, _ := hQueryDrop.Call(handle, i, uintptr(unsafe.Pointer(&buf[0])), n+1)
		if got != n {
			return nil
		}
		name := syscall.UTF16ToString(buf)
		total += len(name)
		if total > hMaxEntry {
			return nil
		}
		files = append(files, name)
	}
	return files
}

func hIsImageFile(path string) bool {
	switch strings.ToLower(filepath.Ext(path)) {
	case ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".dib":
		return true
	}
	return false
}

func hLocalImagePath(path string) bool {
	if !hIsImageFile(path) || !filepath.IsAbs(path) {
		return false
	}
	vol := filepath.VolumeName(path)
	if len(vol) != 2 || vol[1] != ':' {
		return false
	}
	root, _ := syscall.UTF16PtrFromString(vol + "\\")
	typ, _, _ := hDriveType.Call(uintptr(unsafe.Pointer(root)))
	if typ != 2 && typ != 3 && typ != 6 {
		return false
	}
	p, err := syscall.UTF16PtrFromString(path)
	if err != nil {
		return false
	}
	attr, err := syscall.GetFileAttributes(p)
	const unavailable = 0x400 | 0x1000 | 0x40000 | 0x400000 // reparse, offline, recall
	return err == nil && attr&(unavailable|0x10) == 0
}

func hPNGFile(path string) []byte {
	if !hLocalImagePath(path) {
		return nil
	}
	b, err := hReadBounded(path, hMaxEntry)
	if err != nil {
		return nil
	}
	if strings.EqualFold(filepath.Ext(path), ".dib") {
		img, err := hDecodeDIB(b)
		if err != nil {
			return nil
		}
		out, _ := hEncodePNG(img)
		return out
	}
	out, _ := hNormalizeImage(b)
	return out
}

type hSnapshot struct {
	entry Entry
	dib   []byte
	png   []byte
}

func hReadClipboard() hSnapshot {
	var s hSnapshot
	ignore := hFormat("ExcludeClipboardContentFromMonitorProcessing")
	include := hFormat("CanIncludeInClipboardHistory")
	if hHas(ignore) || hHas(hFormat("Clipboard Viewer Ignore")) || hHas(hFormat("ClipRing.Restored.1")) ||
		(hHas(include) && !hHistoryAllowed(include)) {
		return s
	}
	cloud := hFormat("CanUploadToCloudClipboard")
	s.entry.NoCloud = hHas(cloud) && !hHistoryAllowed(cloud)
	if hHas(hCFDrop) {
		s.entry.Files = hPaths()
		if len(s.entry.Files) != 1 {
			return s
		}
		s.entry.Filename = hLeaf(s.entry.Files[0])
		if !hIsImageFile(s.entry.Filename) {
			return s
		}
	}
	pngFormat := hFormat("PNG")
	hasImage := hHas(pngFormat) || hHas(hCFDIB) || hHas(hCFV5)
	if hasImage {
		s.png = hReadFormat(pngFormat, hMaxEntry)
		if len(s.png) == 0 {
			s.dib = hReadFormat(hCFV5, 68<<20)
			if len(s.dib) == 0 {
				s.dib = hReadFormat(hCFDIB, 68<<20)
			}
		}
		if len(s.entry.Files) > 0 {
			return s
		}
		name := hUTF16(hReadFormat(hFormat("FileNameW"), 4096))
		if name == "" {
			name = hUTF16(hReadFormat(hCFText, 1024))
		}
		if name != "" && hIsImageFile(name) && !strings.ContainsAny(name, "\r\n") {
			s.entry.Filename = hLeaf(name)
		}
		return s
	}
	if len(s.entry.Files) > 0 {
		return s
	}
	s.entry.Text = hUTF16(hReadFormat(hCFText, hMaxEntry*2+2))
	s.entry.URL = hUTF16(hReadFormat(hFormat("UniformResourceLocatorW"), hMaxEntry*2+2))
	s.entry.HTML = bytes.TrimRight(hReadFormat(hFormat("HTML Format"), hMaxEntry), "\x00")
	s.entry.RTF = bytes.TrimRight(hReadFormat(hFormat("Rich Text Format"), hMaxEntry), "\x00")
	return s
}

func hHistoryAllowed(id uintptr) bool {
	b := hReadFormat(id, 256)
	return len(b) >= 4 && hLE.Uint32(b) != 0
}

// Capture copies clipboard-owned data while the clipboard is open. Image
// conversion and persistent storage happen after releasing the system lock.
func (h *History) Capture(owner uintptr) error {
	h.clipboardMu.Lock()
	defer h.clipboardMu.Unlock()
	runtime.LockOSThread()
	if err := hOpenBoard(owner); err != nil {
		runtime.UnlockOSThread()
		return err
	}
	seq, _, _ := hSequence.Call()
	if seq != 0 && uint32(seq) == h.lastSeq {
		hClose.Call()
		runtime.UnlockOSThread()
		return nil
	}
	s := hReadClipboard()
	seq, _, _ = hSequence.Call() // delayed rendering can advance this count
	hClose.Call()
	runtime.UnlockOSThread()
	e := s.entry
	if len(e.Files) == 1 && hIsImageFile(e.Files[0]) {
		e.PNG = hPNGFile(e.Files[0])
	}
	if len(e.PNG) == 0 && len(s.png) > 0 {
		e.PNG, _ = hNormalizeImage(s.png)
	}
	if len(e.PNG) == 0 && len(s.dib) > 0 {
		if img, err := hDecodeDIB(s.dib); err == nil {
			e.PNG, _ = hEncodePNG(img)
		}
	}
	if len(e.PNG) == 0 && len(e.Files) == 0 && e.Text == "" && e.URL == "" && len(e.HTML)+len(e.RTF) == 0 {
		h.lastSeq = uint32(seq)
		return nil
	}
	if e.size() > hMaxEntry && len(e.Files) > 0 {
		e.PNG = nil
	}
	if err := h.add(e); err != nil {
		return err
	}
	h.lastSeq = uint32(seq)
	return nil
}

type hFormatData struct {
	id   uintptr
	data []byte
}

func hPasteFormats(e Entry, explorer bool) ([]hFormatData, error) {
	var result []hFormatData
	pngBytes := e.PNG
	if !explorer && len(pngBytes) == 0 && len(e.Files) == 1 && hIsImageFile(e.Files[0]) {
		pngBytes = hPNGFile(e.Files[0])
		if len(pngBytes) == 0 {
			return nil, errors.New("图片不可读取或超出大小限制")
		}
	}
	switch {
	case len(e.Files) > 0 && (explorer || len(pngBytes) == 0):
		result = append(result, hFormatData{hCFDrop, hDrop(e.Files)}, hFormatData{hFormat("Preferred DropEffect"), []byte{1, 0, 0, 0}})
	case len(pngBytes) > 0:
		dib, err := hDIBForPNG(pngBytes)
		if err != nil {
			return nil, err
		}
		result = append(result, hFormatData{hFormat("PNG"), pngBytes}, hFormatData{hCFV5, dib})
	default:
		if len(e.RTF) > 0 {
			result = append(result, hFormatData{hFormat("Rich Text Format"), append(bytes.Clone(e.RTF), 0)})
		}
		if len(e.HTML) > 0 {
			result = append(result, hFormatData{hFormat("HTML Format"), append(bytes.Clone(e.HTML), 0)})
		}
		if e.URL != "" {
			result = append(result, hFormatData{hFormat("UniformResourceLocatorW"), hWide(e.URL)})
		}
		value := e.Text
		if value == "" {
			value = e.URL
		}
		if value != "" {
			result = append(result, hFormatData{hCFText, hWide(value)})
		}
	}
	if len(result) == 0 {
		return nil, errors.New("没有可以粘贴的内容")
	}
	if e.NoCloud {
		result = append(result, hFormatData{hFormat("CanUploadToCloudClipboard"), []byte{0, 0, 0, 0}})
	}
	return append(result, hFormatData{hFormat("ClipRing.Restored.1"), []byte{1}}), nil
}

func hGlobal(data []byte) (uintptr, error) {
	if len(data) == 0 {
		return 0, errors.New("空剪贴板格式")
	}
	handle, _, err := hAlloc.Call(0x42, uintptr(len(data)))
	if handle == 0 {
		return 0, err
	}
	ptr, _, err := hLock.Call(handle)
	if ptr == 0 {
		hFree.Call(handle)
		return 0, err
	}
	copy(unsafe.Slice((*byte)(unsafe.Pointer(ptr)), len(data)), data)
	hUnlock.Call(handle)
	return handle, nil
}

func (h *History) Restore(owner uintptr, e Entry, forExplorer bool) error {
	if owner == 0 {
		return errors.New("缺少剪贴板所有者窗口")
	}
	h.clipboardMu.Lock()
	defer h.clipboardMu.Unlock()
	formats, err := hPasteFormats(e, forExplorer)
	if err != nil {
		return err
	}
	handles := make([]uintptr, len(formats))
	defer func() {
		for _, p := range handles {
			if p != 0 {
				hFree.Call(p)
			}
		}
	}()
	for i, f := range formats {
		if f.id == 0 {
			return errors.New("剪贴板格式注册失败")
		}
		handles[i], err = hGlobal(f.data)
		if err != nil {
			return err
		}
	}
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if err = hOpenBoard(owner); err != nil {
		return err
	}
	defer hClose.Call()
	ok, _, err := hEmpty.Call()
	if ok == 0 {
		return err
	}
	// Some formats may already have been published if an optional format fails.
	// In that case consume our sequence as well, preventing a self-capture.
	defer func() { h.lastSeq = hCurrentSequence() }()
	for i, f := range formats {
		ok, _, err = hSet.Call(f.id, handles[i])
		if ok == 0 {
			return err
		}
		handles[i] = 0 // ownership passes to Windows
	}
	return nil
}
