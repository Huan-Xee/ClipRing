package main

const (
	gVKCtrl  = 0x11
	gVKEsc   = 0x1b
	gVKF     = 0x46
	gVKV     = 0x56
	gVKLctrl = 0xa2
	gVKRctrl = 0xa3
)

type gPhase uint8

const (
	gIdle gPhase = iota
	gWaiting
	gChoosing
	gSwallowRelease
)

type gAction uintptr

const (
	gNone gAction = iota
	gArm
	gShortPaste
	gAdvance
	gFind
	gConfirm
	gDismiss
)

type gKeys struct {
	phase   gPhase
	ctrl    bool
	nativeV bool   // V was pressed for ordinary typing before Ctrl was pressed.
	aux     uint32 // Swallow repeats and the release of an intercepted F or Escape.
}

func gIsCtrl(vk uint32) bool { return vk == gVKCtrl || vk == gVKLctrl || vk == gVKRctrl }

func (s *gKeys) cancel() gAction {
	old := s.phase
	if old != gIdle {
		s.phase = gSwallowRelease
	}
	if old == gChoosing {
		return gDismiss
	}
	return gNone
}

// ctrl and modified describe the modifier state after this event. Only consumed
// V/F/Escape key events are withheld; physical Ctrl transitions always reach Windows.
func (s *gKeys) key(vk uint32, down, ctrl, modified, eligible bool) (gAction, bool) {
	wasCtrl := s.ctrl
	s.ctrl = ctrl
	if s.aux != 0 && s.aux == vk {
		if !down {
			s.aux = 0
		}
		return gNone, true
	}
	if vk == gVKV {
		if s.phase != gIdle {
			if down {
				return gNone, true
			}
			old := s.phase
			s.phase = gIdle
			if old == gChoosing {
				return gConfirm, true
			}
			if old == gWaiting {
				return gShortPaste, true
			}
			return gNone, true
		}
		if down && !s.nativeV && eligible && ctrl && !modified {
			s.phase = gWaiting
			return gArm, true
		}
		s.nativeV = down
		return gNone, false
	}
	if gIsCtrl(vk) {
		if s.phase == gWaiting && !ctrl {
			s.phase = gSwallowRelease
			return gShortPaste, false
		}
		if s.phase == gChoosing && ctrl && !wasCtrl && !modified {
			return gAdvance, false
		}
		return gNone, false
	}
	if !down {
		return gNone, false
	}
	switch s.phase {
	case gWaiting:
		s.phase = gSwallowRelease
		return gShortPaste, false
	case gChoosing:
		if vk == gVKF && !modified {
			s.aux = vk
			s.phase = gSwallowRelease
			return gFind, true
		}
		action := s.cancel()
		if vk == gVKEsc {
			s.aux = vk
			return action, true
		}
		return action, false
	}
	return gNone, false
}
