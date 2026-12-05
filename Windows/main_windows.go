//go:build windows

package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"syscall"
	"time"
	"unsafe"
)

const (
	appTray = 0x8000 + 101 + iota
	appHistoryChanged
	appIndexChanged
	appPasteReady
	appCleared
	appWorkerDone
	appError
)

var (
	appClassProc  = syscall.NewCallback(controllerProc)
	appGetMsg     = pUser.NewProc("GetMessageW")
	appTranslate  = pUser.NewProc("TranslateMessage")
	appDispatch   = pUser.NewProc("DispatchMessageW")
	appQuit       = pUser.NewProc("PostQuitMessage")
	appListen     = pUser.NewProc("AddClipboardFormatListener")
	appUnlisten   = pUser.NewProc("RemoveClipboardFormatListener")
	appClassName  = pUser.NewProc("GetClassNameW")
	appMessageBox = pUser.NewProc("MessageBoxW")
	appController *controller
)

type appMsg struct {
	window         uintptr
	message        uint32
	wParam, lParam uintptr
	time           uint32
	point          pPoint
	private        uint32
}

type pasteJob struct {
	target   uintptr
	entry    Entry
	explorer bool
}

type controller struct {
	closing, clearPending bool
	erase                 chan struct{}
	hwnd, target          uintptr
	history               *History
	panel                 *Panel
	index                 *ocrIndex
	rows                  []Entry
	cursor, mode          int
	query                 string
	stopGesture           func()
	capture               chan struct{}
	paste                 chan pasteJob
	failures              chan error
	done                  chan struct{}
	worker                sync.WaitGroup
	tray                  trayIcon
}

func main() {
	runtime.LockOSThread()
	if len(os.Args) == 2 && os.Args[1] == "--self-test" {
		if err := runSelfTest(); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	if err := runPasteBack(); err != nil {
		appDialog(0, err.Error(), 0x10)
		os.Exit(1)
	}
}

func appDialog(owner uintptr, message string, flags uintptr) uintptr {
	answer, _, _ := appMessageBox.Call(owner, uintptr(unsafe.Pointer(pUTF(message))), uintptr(unsafe.Pointer(pUTF("PasteBack"))), flags)
	return answer
}

func runPasteBack() error {
	aware := pUser.NewProc("SetProcessDpiAwarenessContext")
	if aware.Find() == nil {
		aware.Call(^uintptr(3)) // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
	}
	// Released versions share this mutex and history directory, including portable copies.
	lock, _, lockErr := pKernel.NewProc("CreateMutexW").Call(0, 0, uintptr(unsafe.Pointer(pUTF(`Local\ClipRing.Desktop`))))
	if lock == 0 {
		return fmt.Errorf("无法创建单实例锁：%w", lockErr)
	}
	defer syscall.CloseHandle(syscall.Handle(lock))
	if lockErr == syscall.Errno(183) { // ERROR_ALREADY_EXISTS
		return nil
	}
	root, err := os.UserCacheDir()
	if err != nil {
		return err
	}
	h, err := loadHistory(filepath.Join(root, "ClipRing", "History"))
	if err != nil {
		return err
	}
	a := &controller{history: h, erase: make(chan struct{}, 1), capture: make(chan struct{}, 1), paste: make(chan pasteJob, 1), failures: make(chan error, 1), done: make(chan struct{})}
	instance, _, _ := pModule.Call(0)
	class := pWndClass{Proc: appClassProc, Instance: instance, Name: pUTF("PasteBack.Controller")}
	class.Size = uint32(unsafe.Sizeof(class))
	if atom, _, err := pRegister.Call(uintptr(unsafe.Pointer(&class))); atom == 0 && err != syscall.Errno(1410) {
		return fmt.Errorf("无法注册 PasteBack 窗口：%w", err)
	}
	appController = a
	defer func() { appController = nil }()
	win, _, err := pCreate.Call(0x80, uintptr(unsafe.Pointer(class.Name)), uintptr(unsafe.Pointer(pUTF("PasteBack"))), 0x80000000, 0, 0, 0, 0, 0, 0, instance, 0)
	if win == 0 {
		return fmt.Errorf("无法创建 PasteBack 窗口：%w", err)
	}
	a.hwnd = win
	defer pDestroy.Call(win)
	a.panel, err = newPanel(a.filter, a.submit, a.dismiss)
	if err != nil {
		return err
	}
	defer a.panel.Close()
	a.index = newOCRIndex(func() { pPost.Call(win, appIndexChanged, 0, 0) })
	defer a.index.Close()
	a.index.Update(h.Entries())
	if ok, _, err := appListen.Call(win); ok == 0 {
		return fmt.Errorf("无法监听剪贴板：%w", err)
	}
	defer appUnlisten.Call(win)
	a.stopGesture, err = startGesture(win, a.open, a.advance, a.search, a.commit, a.dismiss)
	if err != nil {
		return fmt.Errorf("无法启用 Ctrl+V：%w", err)
	}
	defer a.stopGesture()
	a.tray.init(win, instance)
	defer a.tray.close()
	a.worker.Add(1)
	go a.processClipboard()
	defer func() { a.beginExit(); a.worker.Wait() }()
	var msg appMsg
	for {
		result, _, err := appGetMsg.Call(uintptr(unsafe.Pointer(&msg)), 0, 0, 0)
		switch int32(result) {
		case -1:
			return err
		case 0:
			return nil
		}
		appTranslate.Call(uintptr(unsafe.Pointer(&msg)))
		appDispatch.Call(uintptr(unsafe.Pointer(&msg)))
	}
}

func controllerProc(hwnd, message, w, l uintptr) uintptr {
	a := appController
	if a == nil || hwnd != a.hwnd {
		r, _, _ := pDef.Call(hwnd, message, w, l)
		return r
	}
	if gestureMessage(uint32(message), w, l) {
		return 0
	}
	if a.tray.taskbar != 0 && message == a.tray.taskbar {
		a.tray.show()
		return 0
	}
	switch message {
	case 0x031d: // WM_CLIPBOARDUPDATE
		select {
		case a.capture <- struct{}{}:
		default:
		}
	case appHistoryChanged:
		a.index.Update(a.history.Entries())
		if a.mode == pSearch {
			a.filter(a.query)
		}
	case appIndexChanged:
		if a.mode == pSearch {
			a.filter(a.query)
		}
	case appCleared:
		a.clearPending = false
		a.index.Update(a.history.Entries())
	case appWorkerDone:
		appQuit.Call(0)
	case appPasteReady:
		if a.closing || hCurrentSequence() != uint32(l) || !hHas(hFormat("ClipRing.Restored.1")) {
			return 0
		}
		if !sendPaste(w) && w == gFront() {
			a.tray.notice("所选内容已放入剪贴板，可在目标应用中按 Ctrl+V。")
		}
	case appError:
		select {
		case err := <-a.failures:
			a.tray.notice(err.Error())
		default:
		}
	case appTray:
		if l == 0x0205 || l == 0x0202 {
			a.menu()
		}
	case 0x0010, 0x0002: // WM_CLOSE, WM_DESTROY
		a.beginExit()
	default:
		r, _, _ := pDef.Call(hwnd, message, w, l)
		return r
	}
	return 0
}

func (a *controller) beginExit() {
	if !a.closing {
		a.closing = true
		close(a.done)
	}
}

func (a *controller) processClipboard() {
	defer func() { a.worker.Done(); pPost.Call(a.hwnd, appWorkerDone, 0, 0) }()
	for {
		select {
		case <-a.done:
			return
		case <-a.erase:
			if err := a.history.Clear(); err != nil {
				a.report(err)
			}
			pPost.Call(a.hwnd, appCleared, 0, 0)
		case <-a.capture:
			err := a.history.Capture(0)
			if err != nil {
				time.Sleep(65 * time.Millisecond)
				err = a.history.Capture(0)
			}
			if err != nil {
				a.report(err)
				continue
			}
			pPost.Call(a.hwnd, appHistoryChanged, 0, 0)
		case job := <-a.paste:
			if gFront() != job.target {
				continue
			}
			if err := a.history.Restore(a.hwnd, job.entry, job.explorer); err != nil {
				a.report(err)
				continue
			}
			pPost.Call(a.hwnd, appPasteReady, job.target, uintptr(hCurrentSequence()))
		}
	}
}

func (a *controller) report(err error) {
	select {
	case a.failures <- err:
		pPost.Call(a.hwnd, appError, 0, 0)
	default:
	}
}

func (a *controller) open() bool {
	target := gFront()
	if a.clearPending || a.closing || target == 0 || a.panel.Owns(target) || a.mode != 0 {
		return false
	}
	a.rows = a.history.Entries()
	a.target, a.cursor, a.mode = target, 0, pHistory
	a.panel.ShowHistory(a.rows)
	return true
}
func (a *controller) advance() {
	if a.mode == pHistory && len(a.rows) > 0 {
		a.cursor = (a.cursor + 1) % len(a.rows)
		a.panel.Select(a.cursor)
	}
}
func (a *controller) search() {
	if a.mode != pHistory {
		return
	}
	a.mode = pSearch
	a.withTargetInput(func() { a.panel.ShowSearch() })
}
func (a *controller) filter(q string) {
	a.query = q
	a.panel.Results(a.index.Filter(a.history.Entries(), q))
}
func (a *controller) dismiss() {
	a.panel.Hide()
	a.target, a.mode, a.rows, a.query = 0, 0, nil, ""
}
func (a *controller) commit() {
	if a.mode == pHistory && a.cursor < len(a.rows) {
		a.submit(a.rows[a.cursor])
		return
	}
	a.dismiss()
}
func explorerTarget(hwnd uintptr) bool {
	var name [64]uint16
	appClassName.Call(hwnd, uintptr(unsafe.Pointer(&name[0])), uintptr(len(name)))
	switch syscall.UTF16ToString(name[:]) {
	case "CabinetWClass", "ExploreWClass", "Progman", "WorkerW":
		return true
	}
	return false
}
func (a *controller) submit(entry Entry) {
	target, mode := a.target, a.mode
	a.dismiss()
	if target == 0 {
		return
	}
	if mode == pSearch && gFront() != target {
		a.activate(target)
	}
	if gFront() != target {
		a.tray.notice("请切回原窗口，再选择要粘贴的记录。")
		return
	}
	job := pasteJob{target: target, entry: entry, explorer: explorerTarget(target)}
	select {
	case a.paste <- job:
	default:
		a.report(errors.New("上一次粘贴仍在进行中。"))
	}
}

// A foreground app may own a different input queue. Link the queues only for
// the user's explicit transition into or back out of the search edit control.
func (a *controller) withTargetInput(action func()) {
	current, _, _ := gCurrentThread.Call()
	other, _, _ := gWindowThread.Call(gFront(), 0)
	if other != 0 && other != current {
		attach := pUser.NewProc("AttachThreadInput")
		ok, _, _ := attach.Call(current, other, 1)
		if ok != 0 {
			defer attach.Call(current, other, 0)
		}
	}
	action()
}
func (a *controller) activate(target uintptr) {
	a.withTargetInput(func() { pForeground.Call(target) })
}
