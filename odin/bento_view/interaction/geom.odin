package bento_interaction

// Rectangle helpers (half-open), text measurement and cluster-safe truncation, and the
// device-pixel edge mapping shared with the painter and proved in ../proofs/View.lean.

import "core:math"
import "core:unicode/utf8"

// rect_empty: a rectangle with no area.
rect_empty :: proc "contextless" (r: Rect) -> bool {
	return !(r.w > 0) || !(r.h > 0)
}

// rect_contains is half-open: x0 <= x < x0+w, y0 <= y < y0+h.
rect_contains :: proc "contextless" (r: Rect, x, y: f32) -> bool {
	return x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
}

// rect_intersect returns the overlap, or the zero rectangle when it is empty.
rect_intersect :: proc "contextless" (a, b: Rect) -> Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.w, b.x + b.w)
	y1 := min(a.y + a.h, b.y + b.h)
	if !(x1 > x0) || !(y1 > y0) {
		return Rect{}
	}
	return Rect{x0, y0, x1 - x0, y1 - y0}
}

rect_offset :: proc "contextless" (r: Rect, dx, dy: f32) -> Rect {
	return Rect{r.x + dx, r.y + dy, r.w, r.h}
}

rect_inset :: proc "contextless" (r: Rect, d: f32) -> Rect {
	return Rect{r.x + d, r.y + d, r.w - 2 * d, r.h - 2 * d}
}

// device_edge maps a logical edge to the first device pixel whose center is not left of
// it: clamp(ceil(scale * e - 0.5), 0, limit). The wide intermediate keeps the product
// exact in f64 for every f32 input and scale 1 or 2.
device_edge :: proc "contextless" (e: f32, scale: f64, limit: int) -> int {
	v := math.ceil(scale * f64(e) - 0.5)
	if !(v > 0) {
		return 0
	}
	if v > f64(limit) {
		return limit
	}
	return int(v)
}

Pixel_Box :: struct {
	x0, y0, x1, y1: int,
}

// device_box maps a logical clip rectangle to a half-open scissor inside an attachment of
// w x h pixels. ok is false for an empty scissor.
device_box :: proc "contextless" (r: Rect, scale: f64, w, h: int) -> (box: Pixel_Box, ok: bool) {
	if rect_empty(r) || w <= 0 || h <= 0 {
		return {}, false
	}
	box = Pixel_Box {
		x0 = device_edge(r.x, scale, w),
		y0 = device_edge(r.y, scale, h),
		x1 = device_edge(r.x + r.w, scale, w),
		y1 = device_edge(r.y + r.h, scale, h),
	}
	if box.x0 >= box.x1 || box.y0 >= box.y1 {
		return {}, false
	}
	return box, true
}

// scroll_clamp is the bounded scroll offset: [0, max(0, content - viewport)].
scroll_clamp :: proc "contextless" (offset, content_h, viewport_h: f32) -> f32 {
	m := max(content_h - viewport_h, 0)
	if !(offset > 0) {
		return 0
	}
	if offset > m {
		return m
	}
	return offset
}

// ---------------------------------------------------------------------------
// Text

TEXT_TOL :: f32(0.001)
ELLIPSIS :: "…"

// estimate_width is the deterministic fallback when no measurer is installed: 0.55 em per
// rune. It is not shaped text; hosts install a CoreText measurer for real output.
estimate_width :: proc(text: string, size: f32) -> f32 {
	return f32(utf8.rune_count_in_string(text)) * size * 0.55
}

@(private)
estimate_fit :: proc(text: string, size: f32, max_w: f32) -> int {
	per := size * 0.55
	used: f32 = 0
	n := 0
	for r in text {
		w := per
		if used + w > max_w + TEXT_TOL {
			break
		}
		used += w
		n += utf8.rune_size(r)
	}
	return n
}

text_width :: proc(v: ^View, s: string, f: Font) -> f32 {
	if len(s) == 0 {
		return 0
	}
	v.stats.measure_calls += 1
	if v.measurer.width != nil {
		w := v.measurer.width(v.measurer.user, s, font_size(f), font_bold(f))
		if !(w >= 0) || w - w != 0 {
			return 0
		}
		return w
	}
	return estimate_width(s, font_size(f))
}

@(private)
text_fit :: proc(v: ^View, s: string, f: Font, max_w: f32) -> int {
	if len(s) == 0 || !(max_w >= 0) {
		return 0
	}
	n: int
	if v.measurer.fit != nil {
		n = v.measurer.fit(v.measurer.user, s, font_size(f), font_bold(f), max_w)
	} else {
		n = estimate_fit(s, font_size(f), max_w)
	}
	n = clamp(n, 0, len(s))
	// Never split a rune, whatever the measurer answered.
	for n > 0 && n < len(s) && !utf8.rune_start(s[n]) {
		n -= 1
	}
	return n
}

// truncate decides how much of `s` is shown in `avail` points: all of it when it fits;
// otherwise the longest fitting prefix plus an ellipsis when the ellipsis fits; otherwise
// nothing (empty content is suppressed, never drawn as a stray mark).
truncate :: proc(v: ^View, s: string, f: Font, avail: f32) -> (shown: int, ellipsis: bool) {
	if len(s) == 0 || !(avail > 0) {
		return 0, false
	}
	if text_width(v, s, f) <= avail + TEXT_TOL {
		return len(s), false
	}
	ell := text_width(v, ELLIPSIS, f)
	if ell > avail + TEXT_TOL {
		return 0, false
	}
	n := text_fit(v, s, f, max(avail - ell, 0))
	return n, true
}

@(private)
finite_d :: proc "contextless" (x: f64) -> bool {
	return x == x && x - x == 0
}
