//go:build windows

package main

import (
	"fmt"
	"strings"
	"unsafe"
)

var (
	pBegin      = pUser.NewProc("BeginPaint")
	pEnd        = pUser.NewProc("EndPaint")
	pFillRect   = pUser.NewProc("FillRect")
	pDrawText   = pUser.NewProc("DrawTextW")
	pSysColor   = pUser.NewProc("GetSysColor")
	pSysBrush   = pUser.NewProc("GetSysColorBrush")
	pSetColor   = pGDI.NewProc("SetTextColor")
	pBkMode     = pGDI.NewProc("SetBkMode")
	pFontNew    = pGDI.NewProc("CreateFontW")
	pGDISelect  = pGDI.NewProc("SelectObject")
	pGDIFree    = pGDI.NewProc("DeleteObject")
	pDrawBitmap = pGDI.NewProc("StretchDIBits")
)

type pMeasure struct {
	CtlType, CtlID, ID, Width, Height uint32
	Data                              uintptr
}
type pDraw struct {
	CtlType, CtlID, ID, Action, State uint32
	Window, DC                        uintptr
	Rect                              pRect
	Data                              uintptr
}
type pPaint struct {
	DC                 uintptr
	Erase              int32
	Rect               pRect
	Restore, IncUpdate int32
	Reserved           [32]byte
}

func (p *Panel) updateFonts() {
	old := [3]uintptr{p.font, p.titleFont, p.smallFont}
	font := func(size int32, weight int) uintptr {
		f, _, _ := pFontNew.Call(uintptr(-p.scale(size)), 0, 0, 0, uintptr(weight), 0, 0, 0, 1, 0, 0, 5, 0, uintptr(unsafe.Pointer(pUTF("Microsoft YaHei UI"))))
		return f
	}
	p.font, p.titleFont, p.smallFont = font(15, 400), font(16, 600), font(12, 400)
	pSend.Call(p.edit, pWMSetFont, p.font, 1)
	pSend.Call(p.list, pWMSetFont, p.font, 1)
	for _, f := range old {
		if f != 0 {
			pGDIFree.Call(f)
		}
	}
}

func (p *Panel) deleteFonts() {
	for _, f := range []uintptr{p.font, p.titleFont, p.smallFont} {
		if f != 0 {
			pGDIFree.Call(f)
		}
	}
	p.font, p.titleFont, p.smallFont = 0, 0, 0
}

func pFill(dc uintptr, r pRect, color uintptr) {
	brush, _, _ := pSysBrush.Call(color)
	pFillRect.Call(dc, uintptr(unsafe.Pointer(&r)), brush)
}

func pLabel(dc uintptr, r pRect, text string, font, color, flags uintptr) {
	old, _, _ := pGDISelect.Call(dc, font)
	rgb, _, _ := pSysColor.Call(color)
	pSetColor.Call(dc, rgb)
	pBkMode.Call(dc, 1)
	pDrawText.Call(dc, uintptr(unsafe.Pointer(pUTF(text))), ^uintptr(0), uintptr(unsafe.Pointer(&r)), 0x800|0x20|0x4|flags) // NOPREFIX | SINGLELINE | VCENTER
	pGDISelect.Call(dc, old)
}

func (p *Panel) paint() {
	var ps pPaint
	dc, _, _ := pBegin.Call(p.hwnd, uintptr(unsafe.Pointer(&ps)))
	defer pEnd.Call(p.hwnd, uintptr(unsafe.Pointer(&ps)))
	var c pRect
	pRectClient.Call(p.hwnd, uintptr(unsafe.Pointer(&c)))
	pFill(dc, c, 5) // COLOR_WINDOW
	s := p.scale
	if p.mode == pHistory {
		label := pRect{s(17), 0, c.R - s(17), s(46)}
		pLabel(dc, label, "剪贴板历史", p.titleFont, 8, 0)
		idx := max(0, p.selected()+1)
		pLabel(dc, label, fmt.Sprintf("%d / %d", idx, len(p.items)), p.smallFont, 17, 2)
	}
	footer := pRect{s(14), c.B - s(35), c.R - s(14), c.B - 1}
	pFill(dc, pRect{footer.L, footer.T, footer.R, footer.T + 1}, 15)
	help := "Ctrl 切换   ·   松开 V 粘贴   ·   松开 Ctrl 后按 F 搜索"
	if p.mode == pSearch {
		help = "↑↓ 选择    Enter 粘贴    Esc 取消"
	}
	pLabel(dc, footer, help, p.smallFont, 8, 0x8000)
	if p.mode == pSearch {
		pLabel(dc, footer, fmt.Sprintf("%d 项", len(p.items)), p.smallFont, 17, 2)
	}
	if len(p.items) == 0 {
		msg := "还没有拷贝记录"
		if p.mode == pSearch {
			msg = "没有匹配的记录"
		}
		pLabel(dc, pRect{0, s(50), c.R, footer.T}, msg, p.font, 17, 1)
	}
}

func pRowTitle(e Entry) string {
	if e.Title != "" {
		return e.Title
	}
	return hTitle(e)
}

func pRowKind(e Entry) (icon, detail string) {
	if len(e.PNG) > 0 || len(e.Files) == 1 && pImageFile(e.Files[0]) {
		return "图", "图片"
	}
	if len(e.Files) > 0 {
		if len(e.Files) == 1 {
			return "档", "文件"
		}
		return "档", fmt.Sprintf("%d 个文件", len(e.Files))
	}
	if strings.HasPrefix(e.Text, "https://") || strings.HasPrefix(e.Text, "http://") {
		return "链", "链接"
	}
	return "文", "文本"
}

func (p *Panel) drawRow(item *pDraw) {
	if item.ID == ^uint32(0) || uint64(item.ID) >= uint64(len(p.items)) {
		return
	}
	e := p.items[item.ID]
	dc, r := item.DC, item.Rect
	bg, fg, muted := uintptr(5), uintptr(8), uintptr(17)
	if item.State&1 != 0 {
		bg, fg, muted = 13, 14, 14
	}
	pFill(dc, r, bg)
	s := p.scale
	icon := pRect{r.L + s(8), r.T + (r.B-r.T-s(36))/2, r.L + s(44), r.T + (r.B-r.T+s(36))/2}
	symbol, detail := pRowKind(e)
	var thumb *pBitmap
	if symbol == "图" && p.thumbs != nil {
		thumb = p.thumbs.get(e)
	}
	if thumb != nil {
		thumb.paint(dc, icon)
	} else {
		pLabel(dc, icon, symbol, p.titleFont, muted, 1)
	}
	text := pRect{icon.R + s(10), r.T + s(3), r.R - s(9), r.T + s(29)}
	title := pRowTitle(e)
	titleFlags := uintptr(0x8000) // DT_END_ELLIPSIS
	if e.Filename != "" {
		titleFlags = 0x4000
	} // DT_PATH_ELLIPSIS preserves extension
	pLabel(dc, text, title, p.font, fg, titleFlags)
	text.T, text.B = text.B-s(3), r.B-s(3)
	pLabel(dc, text, detail, p.smallFont, muted, 0x8000)
}
