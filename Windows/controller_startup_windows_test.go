package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"
	"unsafe"
)

const previousCopy = "升级前保存的文字"

// The child runs the regular app startup, with no GUI on the user's desktop.
// The process-private window station is essential; setting only LOCALAPPDATA
// or creating another desktop would still expose the current user's clipboard.
func TestControllerStartupCaptureAndClose(t *testing.T) {
	if !strings.EqualFold(os.Getenv("CI"), "true") {
		t.Skip("dedicated Windows CI process required")
	}
	if os.Getenv("PASTEBACK_STARTUP_TEST_PROCESS") == "1" {
		if err := stPrivateStation(stRunController); err != nil {
			t.Fatal(err)
		}
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	temporary := t.TempDir()
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestControllerStartupCaptureAndClose$", "-test.v")
	cmd.Env = append(os.Environ(), "PASTEBACK_STARTUP_TEST_PROCESS=1", "LOCALAPPDATA="+temporary, "APPDATA="+temporary)
	output, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("isolated controller subprocess: %v (%v)\n%s", err, ctx.Err(), output)
	}
}

func stRunController(desktop uintptr) error {
	startupThread, _, _ := hKernel.NewProc("GetCurrentThreadId").Call()
	dir := filepath.Join(os.Getenv("LOCALAPPDATA"), "ClipRing", "History")
	previous, err := loadHistory(dir)
	if err != nil {
		return err
	}
	if err := previous.add(Entry{Text: previousCopy}); err != nil {
		return err
	}
	done := make(chan struct{})
	checked := make(chan error, 1)
	go func() {
		// This new thread explicitly joins the private desktop before creating
		// any window or searching for the controller.
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()
		ok, _, err := hUser.NewProc("SetThreadDesktop").Call(desktop)
		if ok == 0 {
			checked <- fmt.Errorf("select probe desktop: %w", err)
			hUser.NewProc("PostThreadMessageW").Call(startupThread, 0x12, 0, 0)
			return
		}
		err = stCheckController(dir, done)
		if err != nil {
			hUser.NewProc("PostThreadMessageW").Call(startupThread, 0x12, 0, 0)
		}
		checked <- err
	}()
	// runPasteBack returns an error on hook or clipboard-listener registration
	// failure. A successful WM_CLOSE returns only after its message loop and
	// worker shut down.
	err = runPasteBack()
	close(done)
	probe := <-checked
	if err != nil {
		return fmt.Errorf("controller startup: %w", err)
	}
	return probe
}

func stCheckController(dir string, done <-chan struct{}) error {
	class, _ := syscall.UTF16PtrFromString("PasteBack.Controller")
	title, _ := syscall.UTF16PtrFromString("PasteBack")
	var hwnd uintptr
	deadline := time.Now().Add(15 * time.Second)
	for hwnd == 0 && time.Now().Before(deadline) {
		select {
		case <-done:
			return errors.New("controller exited before HWND appeared")
		case <-time.After(30 * time.Millisecond):
		}
		hwnd, _, _ = hUser.NewProc("FindWindowW").Call(uintptr(unsafe.Pointer(class)), uintptr(unsafe.Pointer(title)))
	}
	if hwnd == 0 {
		return errors.New("controller HWND did not appear")
	}
	var pid uint32
	hUser.NewProc("GetWindowThreadProcessId").Call(hwnd, uintptr(unsafe.Pointer(&pid)))
	if int(pid) != os.Getpid() {
		return errors.New("unexpected controller HWND owner")
	}
	source, err := stControl("STATIC", 0)
	if err != nil {
		return err
	}
	defer hUser.NewProc("DestroyWindow").Call(source)
	const fixture = "注册的剪贴板监听器 startup fixture"
	// HWND creation precedes listener registration. Publish again if startup
	// was still finishing during the previous notification.
	deadline = time.Now().Add(15 * time.Second)
	for time.Now().Before(deadline) {
		select {
		case <-done:
			return errors.New("controller exited before receiving clipboard update")
		default:
		}
		err = stPublish(source, hFormatData{hCFText, hWide(fixture)})
		if err != nil {
			return err
		}
		select {
		case <-done:
			return errors.New("controller exited before persisting fixture")
		case <-time.After(100 * time.Millisecond):
		}
		// Wait until the listener has committed its fixture before reopening the
		// history. Opening it earlier could prune a record still being written.
		data, err := os.ReadFile(filepath.Join(dir, "index.json"))
		if err != nil {
			return err
		}
		var refs []hReference
		if err := json.Unmarshal(data, &refs); err != nil {
			return err
		}
		if len(refs) == 1 {
			continue
		}
		h, err := loadHistory(dir)
		if err != nil {
			return err
		}
		entries := h.Entries()
		if len(entries) == 2 && entries[0].Text == fixture && entries[1].Text == previousCopy {
			// The private station contains only this test process's windows.
			ok, _, err := hUser.NewProc("PostMessageW").Call(hwnd, 0x10, 0, 0)
			if ok == 0 {
				return fmt.Errorf("post WM_CLOSE: %w", err)
			}
			return nil
		}
		return errors.New("persisted history did not contain the new copy and the pre-upgrade record")
	}
	return errors.New("WM_CLIPBOARDUPDATE did not produce a saved record")
}
