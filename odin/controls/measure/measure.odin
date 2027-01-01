#+build darwin
package emaki_control_measure

import "core:math"
import "core:strings"
import controls ".."
import text "../../../vendor/gekko/text"

INK_ALPHA :: 64
ELLIPSIS :: "…"

// lifetime: the caller owns bm and its pixels throughout the scan.
scan :: proc "contextless" (bm: ^text.Bitmap, alpha: f32 = 1) -> (columns, rows: [2]int) {
	if bm == nil || alpha <= 0 do return
	threshold := int(math.ceil(f64(INK_ALPHA) * f64(alpha)))
	left, top, right, bottom := bm.width, bm.height, 0, 0
	for y in 0 ..< bm.height {
		for x in 0 ..< bm.width {
			if int(bm.pixels[y*bm.stride + 4*x + 3]) < threshold do continue
			left, top = min(left, x), min(top, y)
			right, bottom = max(right, x + 1), max(bottom, y + 1)
		}
	}
	if right > left {
		columns = {bm.left + left, bm.left + right}
		rows = {bm.top + top, bm.top + bottom}
	}
	return
}

// lifetime: the caller owns font, the local line owns its shape, and bm owns its pixels.
cap_rows :: proc(font: ^text.Font, scale: [2]f64, allocator := context.allocator) -> (int, text.Error) {
	line: text.Line
	if err := text.line_init_font(&line, "H", font, allocator); err != .None {
		return 0, .Allocation if err == .Allocation else .None
	}
	defer text.line_destroy(&line)
	bm: text.Bitmap
	if err := text.rasterize(&bm, &line, {1, 1, 1, 1}, scale, allocator); err != .None {
		return 0, .Allocation if err == .Allocation else .None
	}
	defer text.bitmap_destroy(&bm)
	_, ink_rows := scan(&bm)
	return max(-ink_rows[0], 0), .None
}

// One cache for one font family. The records are owned by value.
Caps :: struct {items: [16]Cap_Item, next: int}
Cap_Item :: struct {size: f64, scale: [2]f64, weight: text.Weight, rows: int}

// lifetime: the caller owns c, and the local font owns its native handle.
caps_get :: proc(c: ^Caps, family: string, size: f64, scale: [2]f64, weight := text.Weight.Regular,
                 allocator := context.allocator) -> (int, text.Error) {
	for item in c.items {
		if item.rows > 0 && item.size == size && item.scale == scale && item.weight == weight do return item.rows, .None
	}
	font: text.Font
	if err := text.font_init(&font, family, size, allocator, weight); err != .None {
		return 0, .Allocation if err == .Allocation else .None
	}
	defer text.font_destroy(&font)
	cap, cap_err := cap_rows(&font, scale, allocator)
	if cap_err != .None do return 0, cap_err
	if cap > 0 {
		c.items[c.next] = {size, scale, weight, cap}
		c.next = (c.next + 1) % len(c.items)
	}
	return cap, .None
}

// lifetime: bm borrows its pixels from the caller for this call.
of_bitmap :: proc "contextless" (m: text.Metrics, bm: ^text.Bitmap, cap: int, alpha: f32 = 1) -> controls.Text {
	ink, _ := scan(bm, alpha)
	return {m.advance, m.ascent, m.descent, cap, ink}
}

// The result borrows from s or dst. byte_limit also allows callers to bound their sprite keys.
// lifetime: font and the backing memory of s and dst belong to the caller.
shorten :: proc(dst: []u8, font: ^text.Font, s: string, width: f64, allocator := context.allocator,
                byte_limit := max(int)) -> (shown: string, cut, ok: bool) {
	if len(s) == 0 do return s, false, true
	if width <= 0 do return "", true, true
	if len(s) <= byte_limit {
		m, err := text.font_measure(font, s)
		if err != .None do return "", false, false
		if m.advance <= width do return s, false, true
	}
	mark, err := text.font_measure(font, ELLIPSIS)
	if err != .None do return "", false, false
	if len(ELLIPSIS) > byte_limit || mark.advance > width do return "", true, true

	end := 0
	if width > mark.advance {
		fit, fit_err := text.fit(s, font, width - mark.advance, allocator)
		if fit_err != .None do return "", false, false
		if !fit.over do end = fit.end
	}
	if end + len(ELLIPSIS) > byte_limit {
		line: text.Line
		if text.line_init_font(&line, s[:end], font, allocator) != .None do return "", false, false
		defer text.line_destroy(&line)
		end = 0
		for stop in text.line_stops(&line) {
			if stop.byte_offset > byte_limit - len(ELLIPSIS) do break
			end = stop.byte_offset
		}
	}
	for {
		prefix := strings.trim_right_space(s[:end])
		count := len(prefix) + len(ELLIPSIS)
		if count > len(dst) do return "", false, false
		copy(dst, prefix)
		copy(dst[len(prefix):], ELLIPSIS)
		result := string(dst[:count])
		m, shape_err := text.font_measure(font, result)
		if shape_err != .None do return "", false, false
		if m.advance <= width do return result, true, true

		// Pair shaping can widen the joined label. Remove one complete cluster.
		line: text.Line
		if text.line_init_font(&line, prefix, font, allocator) != .None do return "", false, false
		stops := text.line_stops(&line)
		end = stops[len(stops)-2].byte_offset if len(stops) >= 2 else 0
		text.line_destroy(&line)
	}
}

// Shapes one label for a bounded box. The caller owns and destroys line on success.
// lifetime: the temporary font and buffer end here; line_init_font owns the shaped text.
shape_label :: proc(line: ^text.Line, str, family: string, size: f64, box: controls.Rect,
                    spec: controls.Spec, scale: [2]f64, allocator := context.allocator) -> (cap: int, ok: bool) {
	font: text.Font
	if text.font_init(&font, family, size, allocator) != .None do return 0, false
	defer text.font_destroy(&font)
	buf: [1024]u8
	shown, _, fits := shorten(buf[:], &font, str, controls.label_room(box, spec), allocator, len(buf))
	if !fits do return 0, false
	if len(shown) == 0 do return 0, true
	if text.line_init_font(line, shown, &font, allocator) != .None do return 0, false
	height, err := cap_rows(&font, scale, allocator)
	if err != .None {
		text.line_destroy(line)
		return 0, false
	}
	return height, true
}
