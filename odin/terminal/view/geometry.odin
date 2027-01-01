// Package terminal_view is the Darwin view adapter of the terminal: layout, scroll,
// Hop capture, IME projection and the Gekko Metal painter. It borrows the core session
// on the UI thread and the renderer during its native lifetime. It never imports the
// process adapter; it returns input intents and damage to the host.
//
// This file is the portable geometry: logical points, a positive row pitch h, and
// checked pixel products. Nothing here touches Metal or AppKit.
package terminal_view

import controls "../../controls"
import "core:math"

FONT_FAMILY :: "Menlo"
FONT_SIZE :: 13.0
HINT_SIZE :: 11.0
HEADER_H :: controls.TERMINAL_HEADER_H
PAD :: 12.0
ROW_GAP :: 2.0
TAB_STOP :: 4
MAX_PIXELS :: i64(1) << 28 // bound on a drawable's pixel product
MAX_COORD :: 1.0e7
BOTTOM_EPS :: 0.5
LINE_WHEEL_ROWS :: 3.0 // rows per line-based wheel unit

finite :: proc(v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

// Content clip in logical points, after header and padding. Empty (w or h <= 0) means
// the target is suspended.
Content :: struct {
	x, y, w, h: f64,
}

content_rect :: proc(width, height: f64) -> (c: Content, ok: bool) {
	if !finite(width) || !finite(height) || width > MAX_COORD || height > MAX_COORD {
		return {}, false
	}
	c = Content{PAD, HEADER_H + PAD, width - 2 * PAD, height - HEADER_H - 2 * PAD}
	return c, c.w > 0 && c.h > 0
}

// Checked drawable size: positive dimensions whose product fits the bound.
pixels_ok :: proc(w, h: int) -> bool {
	if w <= 0 || h <= 0 {
		return false
	}
	return i64(w) <= MAX_PIXELS / i64(h)
}

max_scroll_y :: proc(rows: uint, row_h, view_h: f64) -> f64 {
	if !finite(row_h) || !(row_h > 0) || !finite(view_h) {
		return 0
	}
	return max(0, f64(rows) * row_h - view_h)
}

clamp_scroll_y :: proc(y: f64, rows: uint, row_h, view_h: f64) -> f64 {
	if !finite(y) {
		return 0
	}
	return clamp(y, 0, max_scroll_y(rows, row_h, view_h))
}

// Horizontal overflow: the widest row minus the view width, never negative.
clamp_scroll_x :: proc(x: f64, widest, view_w: f64) -> f64 {
	if !finite(x) || !finite(widest) || !finite(view_w) {
		return 0
	}
	return clamp(x, 0, max(0, widest - view_w))
}

// Rows [first, end) whose box intersects [y, y+h), clamped to the document.
// first = floor(y/h_row), end = ceil((y+view_h)/h_row), both limited to rows.
visible_range :: proc(y: f64, view_h, row_h: f64, rows: uint) -> (first, end: uint) {
	if !(view_h > 0) || !(row_h > 0) || !finite(y) || !finite(view_h) || !finite(row_h) || rows == 0 {
		return 0, 0
	}
	f := math.floor(max(y, 0) / row_h)
	e := math.ceil((max(y, 0) + view_h) / row_h)
	first = min(uint(f), rows)
	end = min(uint(e), rows)
	if end < first {
		end = first
	}
	return
}

at_bottom :: proc(y: f64, rows: uint, row_h, view_h: f64) -> bool {
	return y >= max_scroll_y(rows, row_h, view_h) - BOTTOM_EPS
}

// Smallest scroll change that brings row `r` fully into view (as far as it fits).
reveal_row_y :: proc(y: f64, r: uint, rows: uint, row_h, view_h: f64) -> f64 {
	if !(row_h > 0) || !(view_h > 0) {
		return y
	}
	top := f64(r) * row_h
	bottom := top + row_h
	ny := y
	if top < ny {
		ny = top
	} else if bottom > ny + view_h {
		ny = bottom - view_h
	}
	return clamp_scroll_y(ny, rows, row_h, view_h)
}

// Smallest horizontal change that brings x..x+w into view.
reveal_x :: proc(sx: f64, x, w: f64, widest, view_w: f64) -> f64 {
	if !(view_w > 0) {
		return sx
	}
	nx := sx
	if x < nx {
		nx = x
	} else if x + w > nx + view_w {
		nx = x + w - view_w
	}
	return clamp_scroll_x(nx, widest, view_w)
}

// Convert one wheel event once. Precise deltas are device-independent points; line
// deltas are rows. Positive dy scrolls toward the top, so the offset decreases.
wheel_delta :: proc(dx, dy: f64, precise: bool, row_h: f64) -> (sx, sy: f64, ok: bool) {
	if !finite(dx) || !finite(dy) || !finite(row_h) || !(row_h > 0) {
		return 0, 0, false
	}
	if precise {
		return -dx, -dy, true
	}
	k := row_h * LINE_WHEEL_ROWS
	return -dx * k, -dy * k, true
}
