//go:build windows

package main

import (
	"runtime"
	"testing"
	"unsafe"
)

// Exercise actual Windows child controls without foregrounding a window, sending
// a system-wide key or touching the clipboard. The controller owns one UI thread.
func TestPanelNativeSearchCommands(t *testing.T) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	query := ""
	var pasted Entry
	cancelled := 0
	panel, err := newPanel(func(q string) { query = q }, func(e Entry) { pasted = e }, func() { cancelled++ })
	if err != nil {
		t.Fatal(err)
	}
	defer panel.Close()
	panel.mode = pSearch
	if !panel.Owns(panel.edit) || !panel.Owns(panel.hwnd) || panel.Owns(0) {
		t.Fatal("unexpected window ownership")
	}
	pText.Call(panel.edit, uintptr(unsafe.Pointer(pUTF("会议"))))
	if query != "会议" {
		t.Fatalf("wrong query %q", query)
	}
	entries := []Entry{{ID: "a", Title: "会议照片.png"}, {ID: "b", Title: "文字"}}
	panel.Results(entries)
	pSend.Call(panel.edit, 0x0100, 0x28, 0)
	if i := panel.selected(); i != 1 {
		t.Fatalf("Down selected %d", i)
	}
	panel.Results([]Entry{entries[1], entries[0]})
	if i := panel.selected(); i != 0 {
		t.Fatalf("lost selected entry after update, row %d", i)
	}
	pSend.Call(panel.edit, 0x010d, 0, 0)
	pSend.Call(panel.edit, 0x0100, 0x0d, 0)
	if pasted.ID != "" {
		t.Fatal("IME confirmation pasted an entry")
	}
	pSend.Call(panel.edit, 0x010e, 0, 0)
	pSend.Call(panel.edit, 0x0100, 0x0d, 0)
	if pasted.ID != "b" || panel.mode != 0 {
		t.Fatalf("failed submit: %+v", pasted)
	}
	panel.mode = pSearch
	pSend.Call(panel.edit, 0x0100, 0x1b, 0)
	if cancelled != 1 || panel.mode != 0 {
		t.Fatal("Esc did not dismiss the chooser")
	}
}
