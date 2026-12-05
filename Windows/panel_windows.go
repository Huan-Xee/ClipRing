//go:build windows

package main

import (
	"fmt"
	"strings"
	"syscall"
	"unsafe"
)

var (
	pUser        = syscall.NewLazyDLL("user32.dll")
	pGDI         = syscall.NewLazyDLL("gdi32.dll")
	pCommon      = syscall.NewLazyDLL("comctl32.dll")
	pKernel      = syscall.NewLazyDLL("kernel32.dll")
	pImm         = syscall.NewLazyDLL("imm32.dll")
	pModule      = pKernel.NewProc("GetModuleHandleW")
	pRegister    = pUser.NewProc("RegisterClassExW")
	pCreate      = pUser.NewProc("CreateWindowExW")
	pDestroy     = pUser.NewProc("DestroyWindow")
	pDef         = pUser.NewProc("DefWindowProcW")
	pCursor      = pUser.NewProc("LoadCursorW")
	pSend        = pUser.NewProc("SendMessageW")
	pPost        = pUser.NewProc("PostMessageW")
	pWindowPos   = pUser.NewProc("SetWindowPos")
	pShow        = pUser.NewProc("ShowWindow")
	pText        = pUser.NewProc("SetWindowTextW")
	pTextLen     = pUser.NewProc("GetWindowTextLengthW")
	pReadText    = pUser.NewProc("GetWindowTextW")
	pFocus       = pUser.NewProc("SetFocus")
	pForeground  = pUser.NewProc("SetForegroundWindow")
	pCurrentFG   = pUser.NewProc("GetForegroundWindow")
	pIsChild     = pUser.NewProc("IsChild")
	pInvalidate  = pUser.NewProc("InvalidateRect")
	pRectClient  = pUser.NewProc("GetClientRect")
	pCursorPos   = pUser.NewProc("GetCursorPos")
	pMonitorAt   = pUser.NewProc("MonitorFromRect")
	pInfo        = pUser.NewProc("GetMonitorInfoW")
	pWorkArea    = pUser.NewProc("SystemParametersInfoW")
	pMonitorDPI  = syscall.NewLazyDLL("shcore.dll").NewProc("GetDpiForMonitor")
	pSub         = pCommon.NewProc("SetWindowSubclass")
	pSubDef      = pCommon.NewProc("DefSubclassProc")
	pImmContext  = pImm.NewProc("ImmGetContext")
	pComposition = pImm.NewProc("ImmGetCompositionStringW")
	pImmRelease  = pImm.NewProc("ImmReleaseContext")
	pWndThunk    = syscall.NewCallback(pWndProc)
	pEditThunk   = syscall.NewCallback(pEditProc)
	pActive      *Panel // Window procedures always run on the controller's locked UI thread.
)

type pMonitorInfo struct {
	Size          uint32
	Monitor, Work pRect
	Flags         uint32
}
type pWndClass struct {
	Size, Style                        uint32
	Proc                               uintptr
	ClassExtra, WndExtra               int32
	Instance, Icon, Cursor, Background uintptr
	Menu, Name                         *uint16
	SmallIcon                          uintptr
}

const (
	pHistory    = 1
	pSearch     = 2
	pThumbReady = 0x8000 + 302
	pFocusLost  = 0x8000 + 303
	pLBAdd      = 0x0180
	pLBReset    = 0x0184
	pLBSelect   = 0x0186
	pLBCurrent  = 0x0188
	pLBHeight   = 0x01a0
	pWMSetFont  = 0x0030
)

type Panel struct {
	hwnd, list, edit           uintptr
	mode                       int
	dpi                        int32
	font, titleFont, smallFont uintptr
	composing                  bool
	items                      []Entry
	onQuery                    func(string)
	onSubmit                   func(Entry)
	onCancel                   func()
	thumbs                     *pThumbnails
}

func pUTF(s string) *uint16 {
	ptr, _ := syscall.UTF16PtrFromString(strings.ReplaceAll(s, "\x00", " "))
	return ptr
}

func newPanel(onQuery func(string), onSubmit func(Entry), onCancel func()) (*Panel, error) {
	p := &Panel{dpi: 96, onQuery: onQuery, onSubmit: onSubmit, onCancel: onCancel}
	instance, _, _ := pModule.Call(0)
	cursor, _, _ := pCursor.Call(0, 32512) // IDC_ARROW
	class := pWndClass{Proc: pWndThunk, Instance: instance, Cursor: cursor, Name: pUTF("PasteBack.ClipboardPanel")}
	class.Size = uint32(unsafe.Sizeof(class))
	if atom, _, err := pRegister.Call(uintptr(unsafe.Pointer(&class))); atom == 0 && err != syscall.Errno(1410) {
		return nil, fmt.Errorf("register clipboard panel: %w", err)
	}
	pActive = p
	h, _, err := pCreate.Call(0x88, uintptr(unsafe.Pointer(class.Name)), uintptr(unsafe.Pointer(pUTF("剪贴板历史"))), 0x82800000, 0, 0, 320, 220, 0, 0, instance, 0)
	if h == 0 {
		pActive = nil
		return nil, fmt.Errorf("create clipboard panel: %w", err)
	}
	p.hwnd = h
	// Native controls supply screen-reader names, standard text editing and IME integration.
	p.list, _, err = pCreate.Call(0, uintptr(unsafe.Pointer(pUTF("LISTBOX"))), uintptr(unsafe.Pointer(pUTF("剪贴板记录"))), 0x40200151, 0, 0, 100, 100, h, 1, instance, 0)
	if p.list == 0 {
		p.Close()
		return nil, fmt.Errorf("create list: %w", err)
	}
	p.edit, _, err = pCreate.Call(0x200, uintptr(unsafe.Pointer(pUTF("EDIT"))), 0, 0x40000080, 0, 0, 100, 30, h, 2, instance, 0)
	if p.edit == 0 {
		p.Close()
		return nil, fmt.Errorf("create search field: %w", err)
	}
	if ok, _, err := pSub.Call(p.edit, pEditThunk, 1, 0); ok == 0 {
		p.Close()
		return nil, fmt.Errorf("attach search field: %w", err)
	}
	pSend.Call(p.edit, 0x1501, 1, uintptr(unsafe.Pointer(pUTF("搜索文字、文件名或图片中的文字")))) // EM_SETCUEBANNER
	pSend.Call(p.edit, 0x00c5, 4096, 0)                                             // EM_LIMITTEXT
	p.thumbs = pNewThumbnails(h)
	return p, nil
}

func (p *Panel) Owns(hwnd uintptr) bool {
	if hwnd == 0 || p.hwnd == 0 {
		return false
	}
	if hwnd == p.hwnd {
		return true
	}
	child, _, _ := pIsChild.Call(p.hwnd, hwnd)
	return child != 0
}

func (p *Panel) ShowHistory(entries []Entry) {
	p.Hide()
	p.mode = pHistory
	p.position(len(entries))
	p.results(entries, false)
	pShow.Call(p.hwnd, 4) // SW_SHOWNOACTIVATE
}

func (p *Panel) ShowSearch() {
	p.Hide()
	// Clear the previous query before enabling EN_CHANGE notifications.
	pText.Call(p.edit, uintptr(unsafe.Pointer(pUTF(""))))
	p.mode = pSearch
	p.position(7)
	pShow.Call(p.edit, 5)
	pShow.Call(p.hwnd, 5)
	pForeground.Call(p.hwnd)
	pFocus.Call(p.edit)
	p.onQuery("")
}

func (p *Panel) Results(entries []Entry) {
	if p.mode == pSearch {
		p.results(entries, true)
	}
}

func (p *Panel) results(entries []Entry, preserve bool) {
	var id string
	i := p.selected()
	if preserve && i >= 0 && i < len(p.items) {
		id = p.items[i].ID
	}
	p.items = entries
	pSend.Call(p.list, 0x000b, 0, 0) // WM_SETREDRAW
	pSend.Call(p.list, pLBReset, 0, 0)
	index := 0
	for n, entry := range entries {
		title := pRowTitle(entry)
		pSend.Call(p.list, pLBAdd, 0, uintptr(unsafe.Pointer(pUTF(title))))
		if id != "" && entry.ID == id {
			index = n
		}
	}
	p.Select(index)
	pSend.Call(p.list, 0x000b, 1, 0)
	if len(entries) == 0 {
		pShow.Call(p.list, 0)
	} else {
		pShow.Call(p.list, 4)
	}
	pInvalidate.Call(p.hwnd, 0, 1)
	pInvalidate.Call(p.list, 0, 1)
}

func (p *Panel) Select(index int) {
	if index >= 0 && index < len(p.items) {
		pSend.Call(p.list, pLBSelect, uintptr(index), 0)
		pInvalidate.Call(p.hwnd, 0, 0)
	}
}

func (p *Panel) selected() int {
	i, _, _ := pSend.Call(p.list, pLBCurrent, 0, 0)
	return int(int32(i))
}

func (p *Panel) Hide() {
	p.mode = 0
	p.composing = false
	if p.hwnd == 0 {
		return
	}
	pShow.Call(p.hwnd, 0)
	pShow.Call(p.edit, 0)
	p.items = nil
	pSend.Call(p.list, pLBReset, 0, 0)
	if p.thumbs != nil {
		p.thumbs.clear()
	}
}

func (p *Panel) Close() {
	p.mode = 0
	if p.thumbs != nil {
		p.thumbs.close()
		p.thumbs = nil
	}
	if p.hwnd != 0 {
		pDestroy.Call(p.hwnd)
		p.hwnd = 0
	}
	p.deleteFonts()
	if pActive == p {
		pActive = nil
	}
}

func (p *Panel) finish(submit bool) {
	if p.mode != pSearch {
		return
	}
	if submit {
		i := p.selected()
		if i < 0 || i >= len(p.items) {
			return
		}
		entry := p.items[i]
		p.Hide()
		p.onSubmit(entry)
	} else {
		p.Hide()
		p.onCancel()
	}
}

func (p *Panel) scale(n int32) int32 { return (n*p.dpi + 48) / 96 }

func (p *Panel) position(rows int) {
	var pt pPoint
	pCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
	pointRect := pRect{pt.X, pt.Y, pt.X + 1, pt.Y + 1}
	monitor, _, _ := pMonitorAt.Call(uintptr(unsafe.Pointer(&pointRect)), 2)
	mi := pMonitorInfo{}
	mi.Size = uint32(unsafe.Sizeof(mi))
	if ok, _, _ := pInfo.Call(monitor, uintptr(unsafe.Pointer(&mi))); ok == 0 {
		pWorkArea.Call(0x0030, 0, uintptr(unsafe.Pointer(&mi.Work)), 0)
	}
	dpi, dy := uint32(96), uint32(96)
	if pMonitorDPI.Find() == nil {
		pMonitorDPI.Call(monitor, 0, uintptr(unsafe.Pointer(&dpi)), uintptr(unsafe.Pointer(&dy)))
	}
	if dpi < 72 || dpi > 768 {
		dpi = 96
	}
	if p.dpi != int32(dpi) || p.font == 0 {
		p.dpi = int32(dpi)
		p.updateFonts()
	}
	rows = max(1, min(rows, 7))
	header := int32(47)
	width := int32(460)
	if p.mode == pSearch {
		header = 57
		width = 500
	}
	r := pPlacement(mi.Work, pt, p.scale(width), p.scale(header+int32(rows)*52+38), p.scale(12))
	pWindowPos.Call(p.hwnd, ^uintptr(0), uintptr(r.L), uintptr(r.T), uintptr(r.R-r.L), uintptr(r.B-r.T), 0x10)
	var client pRect
	pRectClient.Call(p.hwnd, uintptr(unsafe.Pointer(&client)))
	m := p.scale(8)
	pWindowPos.Call(p.edit, 0, uintptr(m+3), uintptr(m+3), uintptr(max(1, client.R-2*m-6)), uintptr(p.scale(34)), 0x14)
	y := p.scale(header)
	pWindowPos.Call(p.list, 0, uintptr(m), uintptr(y), uintptr(max(1, client.R-2*m)), uintptr(max(1, client.B-y-p.scale(37))), 0x14)
	pSend.Call(p.list, pLBHeight, 0, uintptr(p.scale(52)))
}

func pWndProc(hwnd, msg, wp, lp uintptr) uintptr {
	p := pActive
	if p != nil && p.hwnd == hwnd {
		switch msg {
		case 0x000f:
			p.paint()
			return 0 // WM_PAINT
		case 0x0014:
			return 1 // WM_ERASEBKGND, drawn in WM_PAINT
		case 0x002c: // WM_MEASUREITEM
			if lp != 0 {
				(*pMeasure)(unsafe.Pointer(lp)).Height = uint32(p.scale(52))
			}
			return 1
		case 0x002b: // WM_DRAWITEM
			if lp != 0 {
				p.drawRow((*pDraw)(unsafe.Pointer(lp)))
			}
			return 1
		case 0x0021:
			if p.mode == pHistory {
				return 4
			} // MA_NOACTIVATEANDEAT
		case 0x0010:
			p.finish(false)
			return 0 // WM_CLOSE
		case 0x0006: // WM_ACTIVATE
			if p.mode == pSearch && wp&0xffff == 0 {
				pPost.Call(hwnd, pFocusLost, 0, 0)
			}
		case pFocusLost:
			if fg, _, _ := pCurrentFG.Call(); p.mode == pSearch && fg != 0 && !p.Owns(fg) {
				p.finish(false)
			}
			return 0
		case pThumbReady:
			pInvalidate.Call(p.list, 0, 0)
			return 0
		case 0x0111: // WM_COMMAND
			notice := wp >> 16 & 0xffff
			if lp == p.edit && notice == 0x0300 && p.mode == pSearch {
				length, _, _ := pTextLen.Call(lp)
				buf := make([]uint16, length+1)
				pReadText.Call(lp, uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
				p.onQuery(syscall.UTF16ToString(buf))
			}
			if lp == p.list && p.mode == pSearch {
				if notice == 2 {
					p.finish(true)
				} else if notice == 1 {
					pFocus.Call(p.edit)
				}
			}
			return 0
		}
	}
	v, _, _ := pDef.Call(hwnd, msg, wp, lp)
	return v
}

func pEditProc(hwnd, msg, wp, lp, id, data uintptr) uintptr {
	p := pActive
	if p != nil && p.mode == pSearch {
		switch msg {
		case 0x010d:
			p.composing = true // WM_IME_STARTCOMPOSITION
		case 0x010e:
			p.composing = false
		case 0x0100: // WM_KEYDOWN
			if wp == 0x0d || wp == 0x1b || wp == 0x26 || wp == 0x28 {
				if !p.composing && !pMarked(hwnd) {
					switch wp {
					case 0x0d:
						p.finish(true)
					case 0x1b:
						p.finish(false)
					case 0x26:
						p.Select(max(0, p.selected()-1))
					case 0x28:
						p.Select(min(len(p.items)-1, p.selected()+1))
					}
					return 0
				}
			}
		case 0x0102:
			if wp == 1 {
				pSend.Call(hwnd, 0x00b1, 0, ^uintptr(0))
				return 0
			} // Ctrl+A
		}
	}
	v, _, _ := pSubDef.Call(hwnd, msg, wp, lp)
	return v
}

func pMarked(hwnd uintptr) bool {
	himc, _, _ := pImmContext.Call(hwnd)
	if himc == 0 {
		return false
	}
	n, _, _ := pComposition.Call(himc, 8, 0, 0)
	pImmRelease.Call(hwnd, himc)
	return int32(n) > 0
}
