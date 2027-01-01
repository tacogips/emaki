#+build darwin
package emaki_source_editor

import "core:math"
import rl "../rich_layout"
import ed "../rich_editor"
import gpu "../../vendor/gekko/gpu"

Frame :: struct {
	strip, gutter, text, bounds: gpu.Rect,
	scroll_x, max_x: f64,
}

@(private)
MARGIN :: 24.0

@(private)
CARET_ROOM :: f64(rl.PAINT_CARET_BAR)

@(private)
gutter_width :: proc(lines: int, digit: f64) -> f64 {
	digits := 1
	for n := lines; n >= 10; n /= 10 {digits += 1}
	return math.ceil(f64(max(3, digits)) * digit + 12)
}

@(private)
place :: proc(area: gpu.Rect, strip, gutter, content, scroll_x, scale: f64, wrap: bool) -> Frame {
	w, h := max(0, area.width), max(0, area.height)
	sh := clamp(strip, 0, h)
	gw := clamp(gutter, 0, w)
	y := area.y + sh
	text := gpu.Rect{area.x + gw, y, w - gw, h - sh}
	max_x := f64(0)
	if !wrap && text.width > 0 && text.height > 0 {
		max_x = max(0, clamp(content, 0, 4e6) + MARGIN + CARET_ROOM - text.width)
	}
	offset := min(math.round(clamp(scroll_x, 0, max_x) * scale), math.floor(max_x * scale)) / scale
	return {
		strip = {area.x, area.y, w, sh},
		gutter = {area.x, y, gw, h - sh},
		text = text,
		bounds = {text.x + CARET_ROOM - offset, text.y, max(0, text.width - CARET_ROOM) + math.ceil(max_x / 256) * 256, text.height},
		scroll_x = offset,
		max_x = max_x,
	}
}

@(private)
reveal_x :: proc(caret, visible, scroll_x, margin: f64) -> f64 {
	pad := min(margin, visible / 2)
	if caret < scroll_x + pad {return max(0, caret - pad)}
	if caret > scroll_x + visible - pad {return caret - visible + pad}
	return scroll_x
}

@(private)
Press_Owner :: enum {None, Panel, Strip}

@(private)
press_route :: proc(owner: ^Press_Owner, kind: ed.Kind, inside: bool) -> bool {
	#partial switch kind {
	case .Down:
		owner^ = .Strip if inside else .Panel
	case .Drag:
	case .Up:
		taken := owner^ == .Strip
		owner^ = .None
		return taken
	case:
		return false
	}
	return owner^ == .Strip
}

@(private)
contains :: proc(r: gpu.Rect, x, y: f64) -> bool {
	return x >= r.x && y >= r.y && x < r.x + r.width && y < r.y + r.height
}
