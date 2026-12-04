package main

import "testing"

func TestPanelClampsToPointerMonitor(t *testing.T) {
	cases := []struct {
		name               string
		work               pRect
		point              pPoint
		width, height, gap int32
		want               pRect
	}{
		{"main", pRect{0, 0, 1920, 1040}, pPoint{300, 200}, 460, 400, 12, pRect{312, 212, 772, 612}},
		{"left screen near bottom", pRect{-1920, 0, 0, 1040}, pPoint{-20, 1010}, 460, 400, 12, pRect{-492, 598, -32, 998}},
		{"above screen at 150 percent", pRect{0, -1440, 2560, -60}, pPoint{2520, -90}, 690, 600, 18, pRect{1812, -708, 2502, -108}},
		{"work area smaller than panel", pRect{-160, -50, 80, 130}, pPoint{-40, 30}, 460, 400, 12, pRect{-160, -50, 80, 130}},
	}
	for _, tc := range cases {
		if r := pPlacement(tc.work, tc.point, tc.width, tc.height, tc.gap); r != tc.want {
			t.Errorf("%s: got %+v, want %+v", tc.name, r, tc.want)
		}
	}
}
