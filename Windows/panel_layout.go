package main

type pRect struct{ L, T, R, B int32 }
type pPoint struct{ X, Y int32 }

func pPlacement(work pRect, pt pPoint, w, h, gap int32) pRect {
	w = min(w, max(1, work.R-work.L))
	h = min(h, max(1, work.B-work.T))
	x, y := pt.X+gap, pt.Y+gap
	if x+w > work.R {
		x = pt.X - gap - w
	}
	if y+h > work.B {
		y = pt.Y - gap - h
	}
	x = max(work.L, min(x, work.R-w))
	y = max(work.T, min(y, work.B-h))
	return pRect{x, y, x + w, y + h}
}
