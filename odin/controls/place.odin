// The geometry of controls: where a label and its icon stand in a box, and how wide a box
// must be for its text. Pure, no window, no font, no allocation.
package emaki_controls

import "core:math"

Rect :: struct {x, y, w, h: f64} // points

// One measured line. cap and ink are device pixels of the scale that `place` gets.
Text :: struct {
	advance, ascent, descent: f64, // points
	cap: int,    // rows of a capital H above the baseline; 0: unknown
	ink: [2]int, // first ink column and the column after the last, from the pen; equal: unknown
}

Align :: enum u8 {Center, Start, End}

Spec :: struct {
	align: Align,
	pad:   f64,    // kept free of ink at the left and at the right
	icon:  [2]f64, // zero: no icon
	gap:   f64,    // between icon and label; unused when one of them is missing
}

Placed :: struct {
	pen:  [2]f64, // x of the pen and y of the baseline, both on whole device pixels
	icon: Rect,   // on whole device pixels; zero without an icon
	clip: Rect,   // the box without its horizontal padding
	fits: bool,   // icon, gap and ink fit between the paddings
}

// The pixel an edge is painted on: a pixel is covered when its centre is inside.
// The same rule as gpu.edge_to_pixel.
edge :: proc "contextless" (points, scale: f64) -> int {
	return int(math.ceil(points*scale - 0.5))
}

@(private)
length :: proc "contextless" (points, scale: f64) -> int {
	return max(int(math.floor(points*scale + 0.5)), 0)
}

// The free pixels before a run of `k` in `n`: both rests differ by at most one.
@(private)
lead :: proc "contextless" (n, k: int) -> int {
	return (n - k) >> 1 // rounds down, also below zero
}

// The baseline row of a line whose capitals stand in the middle of the rows [top, bottom).
@(private)
baseline_row :: proc "contextless" (top, bottom: int, t: Text, scale: f64) -> int {
	cap := t.cap if t.cap > 0 else length(t.ascent - t.descent, scale)
	return top + lead(bottom - top, cap) + cap
}

baseline :: proc "contextless" (top, height: f64, t: Text, scale: f64) -> f64 {
	return f64(baseline_row(edge(top, scale), edge(top + height, scale), t, scale)) / scale
}

place :: proc "contextless" (box: Rect, t: Text, s: Spec, scale: [2]f64) -> (p: Placed) {
	pad := length(s.pad, scale.x)
	x0, x1 := edge(box.x, scale.x) + pad, edge(box.x + box.w, scale.x) - pad
	y0, y1 := edge(box.y, scale.y), edge(box.y + box.h, scale.y)
	x1 = max(x1, x0)
	advance := int(math.ceil(t.advance * scale.x))
	ink := t.ink
	if ink[1] <= ink[0] {ink = {0, advance}}
	icon := [2]int{length(s.icon.x, scale.x), length(s.icon.y, scale.y)}
	before := 0 // pixels of the group before the ink of the label
	if icon.x > 0 {before = icon.x + (length(s.gap, scale.x) if advance > 0 else 0)}
	group := before + ink[1] - ink[0]
	p.fits = group <= x1 - x0
	at := x0 // left end of the group
	pen: int
	switch {
	case s.align == .Center && p.fits:
		at = x0 + lead(x1 - x0, group)
		pen = at + before - ink[0]
	case s.align == .End && p.fits:
		pen = x1 - max(advance, ink[1])
		at = pen + min(ink[0], 0) - before
		if at < x0 {at = x0; pen = at + before - min(ink[0], 0)}
	case: // a group that is too wide shows its beginning
		pen = at + before - min(ink[0], 0)
	}
	p.pen = {f64(pen) / scale.x, f64(baseline_row(y0, y1, t, scale.y)) / scale.y}
	if icon.x > 0 {
		p.icon = {f64(at) / scale.x, f64(y0 + lead(y1 - y0, icon.y)) / scale.y, f64(icon.x) / scale.x, f64(icon.y) / scale.y}
	}
	p.clip = {f64(x0) / scale.x, f64(y0) / scale.y, f64(x1 - x0) / scale.x, f64(max(y1 - y0, 0)) / scale.y}
	return
}

// The width a control needs, in whole points and at least `minimum`.
natural_width :: proc "contextless" (advance: f64, s: Spec, minimum: f64 = 0) -> f64 {
	icon := s.icon.x + (s.gap if advance > 0 else 0) if s.icon.x > 0 else 0
	return max(math.ceil(2*s.pad + icon + advance - 1e-6), minimum)
}

// The points a label may take in `box`; a wider one has to be shortened.
label_room :: proc "contextless" (box: Rect, s: Spec) -> f64 {
	icon := s.icon.x + s.gap if s.icon.x > 0 else 0
	return max(box.w - 2*s.pad - icon, 0)
}
