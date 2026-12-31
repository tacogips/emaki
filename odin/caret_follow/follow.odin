package emaki_caret_follow

import "core:math"
import ime "../gekko/ime"

Look :: enum {Busy, Unanswered, Unmarked, Marked}
Anchors :: [2]ime.Rect

// The host owns this state and uses it on the main thread.
Follow :: struct {
	seen: Anchors,
	origin: ime.Rect,
	valid: bool,
	telling: bool,
}

step :: proc(f: ^Follow, look: Look, at: Anchors) -> bool {
	switch look {
	case .Busy, .Unanswered:
		return false
	case .Unmarked:
		f.valid = false
		return false
	case .Marked:
		if f.valid && f.seen == at {return false}
		f.seen = at
		f.valid = true
		return true
	}
	unreachable()
}

inside_mark :: proc(v: ime.View, lo, hi: int) -> bool {
	return v.has_mark && v.mark_lo <= lo && lo <= hi && hi <= v.mark_hi
}

@(private)
finite :: proc(x: f64) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

@(private)
clamp_axis :: proc(a, n, p, m: f64) -> (f64, f64, bool) {
	if !finite(a) || !finite(n) || !finite(p) || !finite(m) || n < 0 || m <= 0 {
		return 0, 0, false
	}
	end, edge := a + n, p + m
	if !finite(end) || !finite(edge) {return 0, 0, false}
	if n == 0 && p <= a && a <= edge {return a, 0, true}
	lo, hi := max(a, p), min(end, edge)
	if lo < hi {return lo, hi - lo, true}
	size := min(1.0, m)
	if end <= p {return p, size, true}
	return edge - size, size, true
}

clamp_visible :: proc(r, visible: ime.Rect) -> (ime.Rect, bool) {
	x, w, x_ok := clamp_axis(r.x, r.w, visible.x, visible.w)
	y, h, y_ok := clamp_axis(r.y, r.h, visible.y, visible.h)
	if !x_ok || !y_ok {return {}, false}
	return {x, y, w, h}, true
}
