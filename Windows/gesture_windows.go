//go:build windows

package main

import (
	"errors"
	"syscall"
	"time"
	"unsafe"
)

var (
	gUser          = syscall.NewLazyDLL("user32.dll")
	gKernel        = syscall.NewLazyDLL("kernel32.dll")
	gSetHook       = gUser.NewProc("SetWindowsHookExW")
	gUnhook        = gUser.NewProc("UnhookWindowsHookEx")
	gCallNext      = gUser.NewProc("CallNextHookEx")
	gAsyncKey      = gUser.NewProc("GetAsyncKeyState")
	gForeground    = gUser.NewProc("GetForegroundWindow")
	gWindowThread  = gUser.NewProc("GetWindowThreadProcessId")
	gPost          = gUser.NewProc("PostMessageW")
	gSetTimer      = gUser.NewProc("SetTimer")
	gKillTimer     = gUser.NewProc("KillTimer")
	gSendInput     = gUser.NewProc("SendInput")
	gModule        = gKernel.NewProc("GetModuleHandleW")
	gCurrentThread = gKernel.NewProc("GetCurrentThreadId")
	gHookCallback  = syscall.NewCallback(gHookProc)
	gActive        *gMonitor
)

const (
	gMessage = 0x8000 + 0x4d1
	gTimer   = 0x434c
	gMarker  = 0x43524732
	gHold    = 400 * time.Millisecond
)

type gMonitor struct {
	owner, hook, thread, target  uintptr
	keys                         gKeys
	due                          time.Time
	open                         func() bool
	next, search, commit, cancel func()
}

func startGesture(owner uintptr, onOpen func() bool, onNext, onSearch, onCommit, onCancel func()) (func(), error) {
	if owner == 0 || gActive != nil {
		return nil, errors.New("invalid gesture owner or hook already installed")
	}
	thread, _, _ := gCurrentThread.Call()
	g := &gMonitor{owner: owner, thread: thread, open: onOpen, next: onNext, search: onSearch, commit: onCommit, cancel: onCancel}
	g.keys.nativeV = gDown(gVKV)
	module, _, _ := gModule.Call(0)
	hook, _, err := gSetHook.Call(13, gHookCallback, module, 0) // WH_KEYBOARD_LL
	if hook == 0 {
		return nil, err
	}
	g.hook = hook
	gActive = g
	return func() {
		if gActive != g {
			return
		}
		gKillTimer.Call(g.owner, gTimer)
		gUnhook.Call(g.hook)
		gActive = nil
	}, nil
}

type gHookData struct {
	vk, scan, flags, stamp uint32
	extra                  uintptr
}

func gDown(vk uint32) bool {
	state, _, _ := gAsyncKey.Call(uintptr(vk))
	return state&0x8000 != 0
}

func gFront() uintptr { hwnd, _, _ := gForeground.Call(); return hwnd }

func gCtrlAfter(vk uint32, down bool, extended bool) bool {
	// A low-level hook runs before GetAsyncKeyState reflects the current edge.
	switch vk {
	case gVKLctrl:
		return down || gDown(gVKRctrl)
	case gVKRctrl:
		return down || gDown(gVKLctrl)
	case gVKCtrl:
		if extended {
			return down || gDown(gVKLctrl)
		}
		return down || gDown(gVKRctrl)
	default:
		return gDown(gVKCtrl)
	}
}

func gOtherModifier(vk uint32) bool {
	return vk == 0x10 || vk == 0x12 || vk == 0x5b || vk == 0x5c ||
		vk == 0xa0 || vk == 0xa1 || vk == 0xa4 || vk == 0xa5
}

func gModifiersHeld() bool { return gDown(0x10) || gDown(0x12) || gDown(0x5b) || gDown(0x5c) }

// All callbacks and window messages run on the installing thread. Rendering,
// clipboard I/O and search never execute inside the low-level hook.
func gHookProc(code int32, wp, lp uintptr) uintptr {
	g := gActive
	if code == 0 && g != nil {
		e := (*gHookData)(unsafe.Pointer(lp))
		if e.flags&0x10 == 0 && e.extra != gMarker { // Only physical input starts gestures.
			down := wp == 0x100 || wp == 0x104
			if g.keys.phase != gIdle || g.keys.aux != 0 || e.vk == gVKV || gIsCtrl(e.vk) {
				if g.handle(e, down) {
					return 1
				}
			}
		}
	}
	result, _, _ := gCallNext.Call(0, uintptr(code), wp, lp)
	return result
}

func (g *gMonitor) handle(e *gHookData, down bool) bool {
	foreground := gFront()
	if (g.keys.phase == gChoosing || g.keys.phase == gWaiting) && foreground != g.target {
		g.dispatch(g.keys.cancel())
	}
	eligible := false
	if g.keys.phase == gIdle && e.vk == gVKV && down && foreground != 0 {
		thread, _, _ := gWindowThread.Call(foreground, 0)
		eligible = thread != 0 && thread != g.thread
	}
	ctrl := gCtrlAfter(e.vk, down, e.flags&1 != 0)
	modified := down && gOtherModifier(e.vk) || e.flags&0x20 != 0 || gModifiersHeld()
	action, consume := g.keys.key(e.vk, down, ctrl, modified, eligible)
	if action == gArm {
		g.target = foreground
		g.due = time.Now().Add(gHold)
		gSetTimer.Call(g.owner, gTimer, uintptr(gHold.Milliseconds()), 0)
	} else {
		g.dispatch(action)
	}
	return consume
}

func (g *gMonitor) dispatch(action gAction) {
	if action == gNone {
		return
	}
	if action != gAdvance {
		gKillTimer.Call(g.owner, gTimer)
	}
	gPost.Call(g.owner, gMessage, uintptr(action), g.target)
}

// Called by the owner's WndProc before normal message handling.
func gestureMessage(msg uint32, w, l uintptr) bool {
	g := gActive
	if g == nil {
		return false
	}
	if msg == 0x113 && w == gTimer { // WM_TIMER
		if g.keys.phase != gWaiting && g.keys.phase != gChoosing {
			gKillTimer.Call(g.owner, gTimer)
		} else if gFront() != g.target {
			g.dispatch(g.keys.cancel())
			gKillTimer.Call(g.owner, gTimer)
		} else if g.keys.phase == gWaiting && !time.Now().Before(g.due) {
			gKillTimer.Call(g.owner, gTimer)
			if g.open() && g.keys.phase == gWaiting {
				g.keys.phase = gChoosing
				gSetTimer.Call(g.owner, gTimer, 250, 0) // Close the passive list if focus leaves.
			}
		}
		return true
	}
	if msg != gMessage {
		return false
	}
	action := gAction(w)
	if action == gShortPaste {
		sendPaste(l)
	} else if action == gDismiss || l != gFront() {
		g.cancel()
	} else {
		switch action {
		case gAdvance:
			g.next()
		case gFind:
			g.search()
		case gConfirm:
			g.commit()
		}
	}
	return true
}

// The INPUT union takes MOUSEINPUT's size and alignment on both x86 and x64.
type gMouseInput struct {
	x, y               int32
	data, flags, stamp uint32
	extra              uintptr
}
type gInput struct {
	kind    uint32
	payload gMouseInput
}
type gKeyInput struct {
	vk, scan     uint16
	flags, stamp uint32
	extra        uintptr
}

func gKeyEvent(vk uint16, up bool) gInput {
	in := gInput{kind: 1} // INPUT_KEYBOARD
	key := (*gKeyInput)(unsafe.Pointer(&in.payload))
	key.vk, key.extra = vk, gMarker
	if up {
		key.flags = 2
	} // KEYEVENTF_KEYUP
	return in
}

func sendPaste(target uintptr) bool {
	if target == 0 || gFront() != target || gModifiersHeld() {
		return false
	}
	alreadyHeld := gDown(gVKCtrl)
	inputs := make([]gInput, 0, 4)
	if !alreadyHeld {
		inputs = append(inputs, gKeyEvent(gVKLctrl, false))
	}
	inputs = append(inputs, gKeyEvent(gVKV, false), gKeyEvent(gVKV, true))
	if !alreadyHeld {
		inputs = append(inputs, gKeyEvent(gVKLctrl, true))
	}
	n, _, _ := gSendInput.Call(uintptr(len(inputs)), uintptr(unsafe.Pointer(&inputs[0])), unsafe.Sizeof(gInput{}))
	return n == uintptr(len(inputs))
}
