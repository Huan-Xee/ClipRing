package main

import (
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"image"
	"image/color"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"syscall"
	"unsafe"
)

// runSelfTest is the dedicated --self-test process entry point, before creating
// the tray window, registering a hook, or loading the user's real history.
// A desktop by itself shares its station's clipboard. Create a separate
// station AND desktop, and fail before touching clipboard data if that fails.
func runSelfTest() error {
	return stPrivateStation(func(uintptr) error { return stScenario() })
}

func stPrivateStation(body func(desktop uintptr) error) error {
	if !strings.EqualFold(os.Getenv("CI"), "true") {
		return errors.New("--self-test requires CI=true in a dedicated test process")
	}
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	var salt [12]byte
	if _, err := rand.Read(salt[:]); err != nil {
		return err
	}
	name := "PasteBack-Test-" + hex.EncodeToString(salt[:])
	stationName, _ := syscall.UTF16PtrFromString(name)
	desktopName, _ := syscall.UTF16PtrFromString("TestDesktop")
	getStation := hUser.NewProc("GetProcessWindowStation")
	setStation := hUser.NewProc("SetProcessWindowStation")
	getDesk := hUser.NewProc("GetThreadDesktop")
	setDesk := hUser.NewProc("SetThreadDesktop")
	tid, _, _ := hKernel.NewProc("GetCurrentThreadId").Call()
	prevStation, _, _ := getStation.Call()
	prevDesk, _, _ := getDesk.Call(tid)
	station, _, err := hUser.NewProc("CreateWindowStationW").Call(uintptr(unsafe.Pointer(stationName)), 0, 0x37f, 0)
	if station == 0 {
		return fmt.Errorf("create private window station: %w", err)
	}
	defer hUser.NewProc("CloseWindowStation").Call(station)
	ok, _, err := setStation.Call(station)
	if ok == 0 {
		return fmt.Errorf("select private window station: %w", err)
	}
	defer func() {
		if prevStation != 0 {
			setStation.Call(prevStation)
		}
	}()
	desk, _, err := hUser.NewProc("CreateDesktopW").Call(uintptr(unsafe.Pointer(desktopName)), 0, 0, 0, 0x01ff, 0)
	if desk == 0 {
		return fmt.Errorf("create private desktop: %w", err)
	}
	defer func() {
		if prevStation != 0 && prevDesk != 0 {
			setStation.Call(prevStation)
			setDesk.Call(prevDesk)
		}
		hUser.NewProc("CloseDesktop").Call(desk)
	}()
	ok, _, err = setDesk.Call(desk)
	if ok == 0 {
		return fmt.Errorf("select private desktop: %w", err)
	}
	active, _, _ := getStation.Call()
	current, _, _ := getDesk.Call(tid)
	if !strings.EqualFold(stObjectName(active), name) || !strings.EqualFold(stObjectName(current), "TestDesktop") {
		return errors.New("clipboard isolation check failed")
	}
	return body(desk)
}

func stObjectName(handle uintptr) string {
	var buf [256]uint16
	var needed uint32
	ok, _, _ := hUser.NewProc("GetUserObjectInformationW").Call(handle, 2, uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)*2), uintptr(unsafe.Pointer(&needed)))
	if ok == 0 {
		return ""
	}
	return syscall.UTF16ToString(buf[:])
}

func stControl(class string, style uintptr) (uintptr, error) {
	s, _ := syscall.UTF16PtrFromString(class)
	module, _, _ := hKernel.NewProc("GetModuleHandleW").Call(0)
	h, _, err := hUser.NewProc("CreateWindowExW").Call(0, uintptr(unsafe.Pointer(s)), 0, 0x80000000|style, 0, 0, 240, 100, 0, 0, module, 0)
	if h == 0 {
		return 0, fmt.Errorf("create %s control: %w", class, err)
	}
	return h, nil
}

func stPublish(owner uintptr, formats ...hFormatData) error {
	if err := hOpenBoard(owner); err != nil {
		return err
	}
	defer hClose.Call()
	ok, _, err := hEmpty.Call()
	if ok == 0 {
		return err
	}
	for _, f := range formats {
		handle, err := hGlobal(f.data)
		if err != nil {
			return err
		}
		ok, _, err = hSet.Call(f.id, handle)
		if ok == 0 {
			hFree.Call(handle)
			return err
		}
	}
	return nil
}

func stInspect(owner uintptr, inspect func() error) error {
	if err := hOpenBoard(owner); err != nil {
		return err
	}
	defer hClose.Call()
	return inspect()
}

func stScenario() error {
	dir, err := os.MkdirTemp("", "PasteBack-selftest-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	store := filepath.Join(dir, "history")
	h, err := loadHistory(store)
	if err != nil {
		return err
	}
	source, err := stControl("EDIT", 4)
	if err != nil {
		return err
	}
	defer hUser.NewProc("DestroyWindow").Call(source)
	target, err := stControl("EDIT", 4)
	if err != nil {
		return err
	}
	defer hUser.NewProc("DestroyWindow").Call(target)
	send := hUser.NewProc("SendMessageW")

	// Source and target are distinct actual Win32 Unicode EDIT controls.
	const text = "PasteBack 真实粘贴 🚀"
	w, _ := syscall.UTF16PtrFromString(text)
	hUser.NewProc("SetWindowTextW").Call(source, uintptr(unsafe.Pointer(w)))
	send.Call(source, 0xb1, 0, ^uintptr(0)) // EM_SETSEL, all text
	send.Call(source, 0x301, 0, 0)          // WM_COPY
	if err = h.Capture(source); err != nil {
		return err
	}
	if es := h.Entries(); len(es) != 1 || es[0].Text != text {
		return errors.New("EDIT WM_COPY did not reach history")
	}

	img := image.NewNRGBA(image.Rect(0, 0, 4, 3))
	img.SetNRGBA(2, 1, color.NRGBA{R: 215, G: 38, B: 77, A: 255})
	picture, err := hEncodePNG(img)
	if err != nil {
		return err
	}
	const filename = "测试 图片 #1.png"
	if err = stPublish(source, hFormatData{hCFText, hWide(filename)}, hFormatData{hFormat("PNG"), picture},
		hFormatData{hFormat("HTML Format"), []byte("<b>filename</b>\x00")}); err != nil {
		return err
	}
	if err = h.Capture(source); err != nil {
		return err
	}
	entries := h.Entries()
	if len(entries) != 2 || entries[0].Title != filename || len(entries[0].PNG) == 0 {
		return errors.New("named image was not captured as pixels")
	}

	// Exercise real gesture-state transitions, supplying the elapsed-hold
	// transition locally. An isolated noninteractive station has no physical
	// keyboard, so no desktop-wide hook or SendInput is invoked by this test.
	index, err := stCycle(len(entries))
	if err != nil {
		return err
	}
	if err = h.Restore(source, entries[index], false); err != nil {
		return err
	}
	send.Call(target, 0x302, 0, 0) // WM_PASTE
	var result [128]uint16
	hUser.NewProc("GetWindowTextW").Call(target, uintptr(unsafe.Pointer(&result[0])), uintptr(len(result)))
	if syscall.UTF16ToString(result[:]) != text {
		return errors.New("EDIT WM_PASTE did not insert the selected Unicode record")
	}
	if err = h.Capture(source); err != nil {
		return err
	}
	if snapshot := h.Entries(); len(snapshot) != 2 || snapshot[0].ID != entries[0].ID {
		return errors.New("own clipboard publication was recaptured")
	}
	if err = h.Restore(source, entries[0], false); err != nil {
		return err
	}
	if err = stCheckImage(source, picture); err != nil {
		return err
	}

	// A real shell HDROP source adds local image pixels. Explorer itself is
	// never launched: DragQueryFileW validates Explorer's native input format.
	file := filepath.Join(dir, filename)
	if err = os.WriteFile(file, picture, 0600); err != nil {
		return err
	}
	if err = stPublish(source, hFormatData{hCFDrop, hDrop([]string{file})}); err != nil {
		return err
	}
	if err = h.Capture(source); err != nil {
		return err
	}
	files := h.Entries()
	if len(files) != 3 || files[0].Filename != filename || !bytes.Equal(files[0].PNG, picture) {
		return errors.New("Explorer file snapshot did not retain original name and pixels")
	}
	if err = h.Restore(source, files[0], true); err != nil {
		return err
	}
	if err = stInspect(source, func() error {
		if !slices.Equal(hPaths(), []string{file}) {
			return errors.New("shell file drop did not restore the original path")
		}
		effect := hReadFormat(hFormat("Preferred DropEffect"), 256)
		if len(effect) < 4 || hLE.Uint32(effect) != 1 {
			return errors.New("shell file drop does not specify copy")
		}
		return nil
	}); err != nil {
		return err
	}
	if err = os.Remove(file); err != nil {
		return err
	}
	reopened, err := loadHistory(store)
	if err != nil {
		return err
	}
	persisted := reopened.Entries()
	if len(persisted) != 3 || persisted[0].ID != files[0].ID {
		return errors.New("saved record did not survive reopening")
	}
	if err = reopened.Restore(source, persisted[0], false); err != nil {
		return err
	}
	if err = stCheckImage(source, picture); err != nil {
		return err
	}
	// Snipping tools and older paint applications may provide only a DIB.
	dib, err := hDIBForPNG(picture)
	if err != nil {
		return err
	}
	if err = stPublish(source, hFormatData{hCFV5, dib}); err != nil {
		return err
	}
	if err = reopened.Capture(source); err != nil {
		return err
	}
	captured := reopened.Entries()
	if len(captured) != 4 || captured[0].Title != "图片" || len(captured[0].PNG) == 0 {
		return errors.New("DIB-only screenshot was not captured")
	}
	if err = reopened.Restore(source, captured[0], false); err != nil {
		return err
	}
	if err = stCheckImage(source, captured[0].PNG); err != nil {
		return err
	}
	if err = stPublish(source, hFormatData{hCFText, hWide("private test")}, hFormatData{hFormat("CanIncludeInClipboardHistory"), []byte{0, 0, 0, 0}}); err != nil {
		return err
	}
	if err = reopened.Capture(source); err != nil {
		return err
	}
	if len(reopened.Entries()) != len(captured) {
		return errors.New("excluded fixture appeared in history")
	}
	return nil
}

func stCycle(count int) (int, error) {
	s := gKeys{}
	s.key(gVKLctrl, true, true, false, true)
	a, consumed := s.key(gVKV, true, true, false, true)
	if a != gArm || !consumed {
		return 0, errors.New("hold gesture failed to arm")
	}
	s.phase = gChoosing
	index := 0
	for i := 0; i < count+1; i++ {
		s.key(gVKLctrl, false, false, false, true)
		action, _ := s.key(gVKLctrl, true, true, false, true)
		if action != gAdvance {
			return 0, errors.New("Ctrl tap did not advance")
		}
		index = (index + 1) % count
	}
	action, consumed := s.key(gVKV, false, true, false, true)
	if action != gConfirm || !consumed || index != 1 {
		return 0, errors.New("release did not confirm wrapped selection")
	}
	return index, nil
}

func stCheckImage(owner uintptr, expected []byte) error {
	return stInspect(owner, func() error {
		if hHas(hCFText) || hHas(hCFDrop) {
			return errors.New("image paste incorrectly includes filename text or path")
		}
		if !bytes.Equal(bytes.TrimRight(hReadFormat(hFormat("PNG"), hMaxEntry), "\x00"), bytes.TrimRight(expected, "\x00")) {
			return errors.New("PNG publication changed image bytes")
		}
		data := hReadFormat(hCFV5, 68<<20)
		img, err := hDecodeDIB(data)
		if err != nil || img.Rect.Dx() != 4 || img.Rect.Dy() != 3 || img.NRGBAAt(2, 1) != (color.NRGBA{R: 215, G: 38, B: 77, A: 255}) {
			return errors.New("DIBV5 consumer received wrong image pixels")
		}
		return stBitmapControl(data, 4, 3)
	})
}

// A STATIC/SS_BITMAP is a real Windows bitmap display control. This consumer
// reads the native clipboard format and passes a GDI-parsed DIB section to it;
// unlike EDIT it has no built-in WM_PASTE handler.
func stBitmapControl(data []byte, width, height int32) error {
	n := int(width * height * 4)
	if len(data) < 124+n || hLE.Uint32(data) != 124 {
		return errors.New("invalid test DIBV5")
	}
	gdi := syscall.NewLazyDLL("gdi32.dll")
	var bits uintptr
	bitmap, _, err := gdi.NewProc("CreateDIBSection").Call(0, uintptr(unsafe.Pointer(&data[0])), 0, uintptr(unsafe.Pointer(&bits)), 0, 0)
	if bitmap == 0 {
		return fmt.Errorf("GDI rejected clipboard DIBV5: %w", err)
	}
	defer gdi.NewProc("DeleteObject").Call(bitmap)
	copy(unsafe.Slice((*byte)(unsafe.Pointer(bits)), n), data[124:124+n])
	control, err := stControl("STATIC", 0xe)
	if err != nil {
		return err
	}
	defer hUser.NewProc("DestroyWindow").Call(control)
	send := hUser.NewProc("SendMessageW")
	send.Call(control, 0x172, 0, bitmap)           // STM_SETIMAGE, IMAGE_BITMAP
	shown, _, _ := send.Call(control, 0x173, 0, 0) // STM_GETIMAGE
	if shown == 0 {
		return errors.New("STATIC did not accept clipboard bitmap")
	}
	defer func() {
		old, _, _ := send.Call(control, 0x172, 0, 0)
		// A static control may create an internal copy for an alpha bitmap.
		if old != 0 && old != bitmap {
			gdi.NewProc("DeleteObject").Call(old)
		}
	}()
	var shape struct {
		Kind, Width, Height, RowBytes int32
		Planes, BPP                   uint16
		Pixels                        uintptr
	}
	count, _, err := gdi.NewProc("GetObjectW").Call(shown, unsafe.Sizeof(shape), uintptr(unsafe.Pointer(&shape)))
	if count == 0 {
		return fmt.Errorf("inspect displayed bitmap: %w", err)
	}
	if shape.Width != width || shape.Height != height {
		return errors.New("STATIC displayed unexpected clipboard bitmap dimensions")
	}
	return nil
}
