#+build darwin
package document_host_native

import "core:math"
import gpu "../../../vendor/gekko/gpu"

Chrome_Input :: struct {
	width, height, strip: f64,
	pane_shown: bool,
	pane, pane_min, pane_max, content_min: f64,
}

Chrome :: struct {strip, content, divider, pane: gpu.Rect, drawer: bool}
Chrome_Part :: enum u8 {Document, Strip, Divider, Pane}

@(private)
DIVIDER_WIDTH :: 5.0

chrome_layout :: proc(i: Chrome_Input) -> Chrome {
	w, h := math.floor(i.width), math.floor(i.height)
	if !(w >= 1 && h >= 1) || math.is_inf(w) || math.is_inf(h) {return {}}
	strip := clamp(math.floor(i.strip), 0, h - 1)
	c := Chrome{content = {0, strip, w, h - strip}}
	if i.pane_shown {
		room := w - DIVIDER_WIDTH - max(i.content_min, 1)
		c.drawer = room < i.pane_min
		if c.drawer {
			width := min(clamp(i.pane, i.pane_min, i.pane_max), w)
			c.pane = {w - width, 0, width, h}
		} else {
			width := clamp(i.pane, i.pane_min, min(i.pane_max, room))
			left := w - width - DIVIDER_WIDTH
			c.content.width = left
			c.divider = {left, 0, DIVIDER_WIDTH, h}
			c.pane = {left + DIVIDER_WIDTH, 0, width, h}
		}
	}
	if strip > 0 {c.strip = {0, 0, c.content.width, strip}}
	return c
}

@(private)
rect_has :: proc(r: gpu.Rect, x, y: f64) -> bool {
	return x >= r.x && y >= r.y && x < r.x + r.width && y < r.y + r.height
}

chrome_at :: proc(c: Chrome, x, y: f64) -> Chrome_Part {
	if rect_has(c.pane, x, y) {return .Pane}
	if rect_has(c.divider, x, y) {return .Divider}
	if rect_has(c.strip, x, y) {return .Strip}
	return .Document
}

drag_width :: proc(i: Chrome_Input, x, grab: f64) -> f64 {
	room := math.floor(i.width) - DIVIDER_WIDTH - max(i.content_min, 1)
	upper := max(i.pane_min, min(i.pane_max, room))
	return clamp(math.floor(i.width) - DIVIDER_WIDTH - x + grab, i.pane_min, upper)
}
