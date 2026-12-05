//go:build windows

package main

import (
	"syscall"
	"unsafe"
)

var appNotify = syscall.NewLazyDLL("shell32.dll").NewProc("Shell_NotifyIconW")

// NOTIFYICONDATAW uses natural pointer alignment on both Windows architectures.
type trayData struct {
	size                uint32
	window              uintptr
	id, flags, callback uint32
	icon                uintptr
	tip                 [128]uint16
	state, stateMask    uint32
	info                [256]uint16
	timeout             uint32
	title               [64]uint16
	infoFlags           uint32
	guid                [16]byte
	balloonIcon         uintptr
}
type trayIcon struct {
	data    trayData
	taskbar uintptr
}

func (t *trayIcon) init(hwnd, instance uintptr) {
	t.taskbar, _, _ = pUser.NewProc("RegisterWindowMessageW").Call(uintptr(unsafe.Pointer(pUTF("TaskbarCreated"))))
	t.data.size = uint32(unsafe.Sizeof(t.data))
	t.data.window, t.data.id, t.data.callback = hwnd, 1, appTray
	icon := pUser.NewProc("LoadIconW")
	t.data.icon, _, _ = icon.Call(instance, 1)
	if t.data.icon == 0 {
		t.data.icon, _, _ = icon.Call(0, 32512)
	}
	copy(t.data.tip[:], syscall.StringToUTF16("PasteBack · 长按 Ctrl+V 打开历史"))
	t.show()
}
func (t *trayIcon) show() {
	t.data.flags = 7 // NIF_MESSAGE | NIF_ICON | NIF_TIP
	appNotify.Call(0, uintptr(unsafe.Pointer(&t.data)))
}
func (t *trayIcon) close() { appNotify.Call(2, uintptr(unsafe.Pointer(&t.data))) }

func (t *trayIcon) notice(s string) {
	t.data.flags, t.data.infoFlags = 16, 1
	t.data.info = [256]uint16{}
	copy(t.data.info[:255], syscall.StringToUTF16(s))
	copy(t.data.title[:], syscall.StringToUTF16("PasteBack"))
	appNotify.Call(1, uintptr(unsafe.Pointer(&t.data)))
}

func (a *controller) menu() {
	menu, _, _ := pUser.NewProc("CreatePopupMenu").Call()
	if menu == 0 {
		return
	}
	defer pUser.NewProc("DestroyMenu").Call(menu)
	add := pUser.NewProc("AppendMenuW")
	add.Call(menu, 0, 1, uintptr(unsafe.Pointer(pUTF("使用说明"))))
	add.Call(menu, 0, 2, uintptr(unsafe.Pointer(pUTF("清空历史记录…"))))
	add.Call(menu, 0x0800, 0, 0)
	add.Call(menu, 0, 3, uintptr(unsafe.Pointer(pUTF("退出 PasteBack"))))
	var point pPoint
	pCursorPos.Call(uintptr(unsafe.Pointer(&point)))
	pForeground.Call(a.hwnd)
	choice, _, _ := pUser.NewProc("TrackPopupMenu").Call(menu, 0x182, uintptr(point.X), uintptr(point.Y), 0, a.hwnd, 0)
	pPost.Call(a.hwnd, 0, 0, 0)
	switch choice {
	case 1:
		appDialog(a.hwnd, "短按 Ctrl+V 照常粘贴。长按约 0.4 秒，在鼠标旁打开历史。\n\n保持 V 按下，松开 Ctrl，再点按 Ctrl 循环选择。松开 V 粘贴，按 Esc 取消。\n\n列表打开时按住 V 点 F，即可搜索文字、文件名或图片中的文字。使用方向键选择，回车粘贴。", 0x40)
	case 2:
		if appDialog(a.hwnd, "清空本机保存的全部剪贴板历史和图片文字索引？", 0x124) == 6 {
			a.dismiss()
			a.clearPending = true
			select {
			case a.erase <- struct{}{}:
			default:
			}
		}
	case 3:
		a.beginExit()
	}
}
