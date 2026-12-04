package main

import "testing"

func gCheck(t *testing.T, s *gKeys, vk uint32, down, ctrl, modified bool, want gAction, consumed bool) {
	t.Helper()
	action, caught := s.key(vk, down, ctrl, modified, true)
	if action != want || caught != consumed {
		t.Fatalf("vk=%x down=%v: got %v,%v; want %v,%v", vk, down, action, caught, want, consumed)
	}
}

func TestGestureShortPasteReplaysOnceForEitherReleaseOrder(t *testing.T) {
	for _, ctrlFirst := range []bool{true, false} {
		var s gKeys
		gCheck(t, &s, gVKLctrl, true, true, false, gNone, false)
		gCheck(t, &s, gVKV, true, true, false, gArm, true)
		gCheck(t, &s, gVKV, true, true, false, gNone, true)
		if ctrlFirst {
			gCheck(t, &s, gVKLctrl, false, false, false, gShortPaste, false)
			gCheck(t, &s, gVKV, false, false, false, gNone, true)
		} else {
			gCheck(t, &s, gVKV, false, true, false, gShortPaste, true)
			gCheck(t, &s, gVKLctrl, false, false, false, gNone, false)
		}
	}
}

func TestGestureCtrlEdgesAdvanceReleaseVCommits(t *testing.T) {
	s := gKeys{phase: gChoosing, ctrl: true}
	gCheck(t, &s, gVKLctrl, false, false, false, gNone, false)
	gCheck(t, &s, gVKRctrl, true, true, false, gAdvance, false)
	gCheck(t, &s, gVKRctrl, true, true, false, gNone, false)
	gCheck(t, &s, gVKV, true, true, false, gNone, true)
	gCheck(t, &s, gVKRctrl, false, false, false, gNone, false)
	gCheck(t, &s, gVKV, false, false, false, gConfirm, true)
}

func TestGestureFindSuppressesHeldKeysAndLetsSearchAcceptTyping(t *testing.T) {
	for _, ctrl := range []bool{true, false} {
		for _, fFirst := range []bool{true, false} {
			s := gKeys{phase: gChoosing, ctrl: ctrl}
			gCheck(t, &s, gVKF, true, ctrl, false, gFind, true)
			if got := s.cancel(); got != gNone {
				t.Fatal("activation canceled search")
			}
			gCheck(t, &s, gVKV, true, false, false, gNone, true)
			gCheck(t, &s, gVKF, true, false, false, gNone, true)
			if fFirst {
				gCheck(t, &s, gVKF, false, false, false, gNone, true)
				gCheck(t, &s, gVKV, false, false, false, gNone, true)
			} else {
				gCheck(t, &s, gVKV, false, false, false, gNone, true)
				gCheck(t, &s, gVKF, false, false, false, gNone, true)
			}
			gCheck(t, &s, gVKF, true, false, false, gNone, false)
			gCheck(t, &s, gVKEsc, true, false, false, gNone, false)
		}
	}
}

func TestGestureEscapeFocusLossAndNativeShortcuts(t *testing.T) {
	s := gKeys{phase: gChoosing}
	gCheck(t, &s, gVKEsc, true, false, false, gDismiss, true)
	gCheck(t, &s, gVKEsc, false, false, false, gNone, true)
	gCheck(t, &s, gVKV, false, false, false, gNone, true)
	gCheck(t, &s, 0x43, true, true, false, gNone, false)
	gCheck(t, &s, gVKF, true, true, false, gNone, false)
	gCheck(t, &s, gVKV, true, true, true, gNone, false)
	gCheck(t, &s, gVKV, true, true, false, gNone, false) // native repeat remains native
	gCheck(t, &s, gVKV, false, false, false, gNone, false)
	gCheck(t, &s, gVKV, true, true, false, gArm, true)
	if got := s.cancel(); got != gNone {
		t.Fatal("cancelling a pending gesture showed a chooser")
	}
	gCheck(t, &s, gVKV, false, true, false, gNone, true)
	if a, c := s.key(gVKV, true, true, false, false); a != gNone || c {
		t.Fatal("captured own search field's native paste")
	}
}
