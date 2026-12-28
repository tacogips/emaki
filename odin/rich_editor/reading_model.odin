#+build darwin
package rich_editor

import gm "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"

Reading_Insets :: struct {top, left, right, bottom: f64}
Reading_Areas :: struct {body, top, left, right, bottom: gm.Rect}
READING_BODY_MIN :: [2]f64{160, 120}

reading_areas :: proc(size: [2]f64, insets: Reading_Insets) -> Reading_Areas {
	w, h := reading_dimension(size.x), reading_dimension(size.y)
	hspace := max(0, w-READING_BODY_MIN.x)
	vspace := max(0, h-READING_BODY_MIN.y)
	left := min(reading_dimension(insets.left), hspace)
	top := min(reading_dimension(insets.top), vspace)
	right := min(reading_dimension(insets.right), hspace-left)
	bottom := min(reading_dimension(insets.bottom), vspace-top)
	body_w, body_h := w-left-right, h-top-bottom
	return {
		body = {left, top, body_w, body_h},
		top = {0, 0, w, top},
		left = {0, top, left, body_h},
		right = {w-right, top, right, body_h},
		bottom = {0, h-bottom, w, bottom},
	}
}

@(private)
reading_dimension :: proc(v: f64) -> f64 {
	return v if finite64(v) && v > 0 else 0
}

Reading_Edge :: enum u8 {Start, End}
Reading_Push :: struct {edge: Reading_Edge, points: f64, event: window.Scroll}

@(private)
reading_scroll_target :: proc(before, delta, limit: f64, e: window.Scroll) -> (f32, Reading_Push, bool, Error) {
	next := before-delta
	if !finite64(next) || next > f64(max(f32)) || next < -f64(max(f32)) {
		return 0, {}, false, .Overflow
	}
	if next < 0 {return 0, {.Start, -next, e}, true, .None}
	if next > limit {return f32(limit), {.End, next-limit, e}, true, .None}
	return f32(next), {}, false, .None
}

@(private)
reading_gesture :: proc(turned: ^bool, e: window.Scroll) {
	// Gekko exposes the native phase bitset. Bit zero is Began.
	if e.phase & 1 != 0 || (e.phase == 0 && e.momentum_phase == 0) {turned^ = false}
}
