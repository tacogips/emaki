#+build darwin
package terminal_view

import "core:math"
import gm "../../../vendor/gekko/gpu"
import text "../../../vendor/gekko/text"

STRIP_WIDTH :: 4096
STRIP_BYTE_LIMIT :: 256 * 1024

@(private)
strip_end :: proc(a, right: int) -> int {
	return a + min(STRIP_WIDTH, right - a)
}

@(private)
strip_clip :: #force_inline proc(target: Strip_Coverage, a, b: int) -> gm.Rect {
	c, size, px := target.content, target.size, target.pixels
	x := max(c.x, f64(a)*size.x/f64(px.x))
	end := min(c.x+c.w, f64(b)*size.x/f64(px.x))
	return {x, c.y, end-x, c.h}
}

@(private)
prepare_strips :: proc(v: ^View, e: ^Row_Entry, target: Strip_Coverage) -> bool {
	c, size, px := target.content, target.size, target.pixels
	if !pixels_ok(px.x, px.y) || size.x <= 0 || size.y <= 0 {return false}
	q := gm.Quad{bounds = {0, 0, size.x, size.y}, clip = {c.x, c.y, c.w, c.h}, rgba = {1,1,1,1}}
	box, visible := gm.quad_pixel_box(q, size.x, size.y, px.x, px.y)
	if !visible {return true}
	count := 1 + (box.right - box.left - 1) / STRIP_WIDTH
	slots, err := make([]Strip, count, v.allocator)
	if err != nil {reject_frame(v, .Allocation); return false}
	published := false
	defer if !published {release_strips(v, slots)}
	pen := c.x - target.scroll_x
	a := box.left
	for &slot in slots {
		b := strip_end(a, box.right)
		slot.clip = strip_clip(target, a, b)
		q.clip = slot.clip
		got, valid := gm.quad_pixel_box(q, size.x, size.y, px.x, px.y)
		if !valid || got.left != a || got.right != b || got.top != box.top || got.bottom != box.bottom {
			return false
		}
		if !build_strip(v, e, &slot, pen, a, b) {return false}
		a = b
	}
	e.strips = slots
	published = true
	return true
}

@(private)
stop_bounds :: proc(s: text.Stop) -> (lo, hi: f64) {
	if !s.has_secondary {return s.primary, s.primary}
	return min(s.primary, s.secondary), max(s.primary, s.secondary)
}

// Stops are in byte order. A bidi boundary may span two disjoint visual
// islands, so neither a binary search by x nor a first-exit scan suffices.
@(private)
strip_hull :: proc(stops: []text.Stop, left, right: f64) -> (first, last: int) {
	first, last = -1, -1
	for i := 1; i < len(stops); i += 1 {
		l0, r0 := stop_bounds(stops[i-1])
		l1, r1 := stop_bounds(stops[i])
		if max(r0,r1) < left || min(l0,l1) > right {continue}
		if first < 0 {first = i-1}
		last = i
	}
	return
}

@(private)
aligned_strip :: proc(full, part: []text.Stop, first, last, start: int, sx, pen, shifted: f64) -> bool {
	j := 0
	for j < len(part) && part[j].byte_offset < full[first].byte_offset-start {j += 1}
	for i in first ..= last {
		if j >= len(part) {return false}
		a, b := full[i], part[j]
		if a.byte_offset-start != b.byte_offset || a.has_secondary != b.has_secondary {return false}
		if abs((pen + a.primary*sx) - (shifted + b.primary*sx)) > 1 {return false}
		if a.has_secondary && abs((pen + a.secondary*sx) - (shifted + b.secondary*sx)) > 1 {return false}
		j += 1
	}
	return true
}

@(private)
build_strip :: proc(v: ^View, e: ^Row_Entry, slot: ^Strip, x: f64, a, b: int) -> bool {
	sx := v.scale.x
	pen := math.floor(x*sx + 0.5)
	stops := text.line_stops(&e.line)
	first, last := strip_hull(stops, (f64(a)-32-pen)/sx, (f64(b)+32-pen)/sx)
	if first < 0 {return true}
	anchor := stops[first].byte_offset
	if stops[last].byte_offset - anchor > STRIP_BYTE_LIMIT {return false}
	full, err := text.caret_at(&e.line, anchor)
	if err != .None || full.byte_offset != anchor {return false}
	prev_lo, prev_hi := -1, -1
	for guard in ([4]int{2,8,32,128}) {
		lo := stops[max(0, first-guard)].byte_offset
		hi := stops[min(len(stops)-1, last+guard)].byte_offset
		if lo == prev_lo && hi == prev_hi {continue}
		prev_lo, prev_hi = lo, hi
		if hi-lo > STRIP_BYTE_LIMIT || lo < 0 || hi > len(e.layout.disp) || hi <= lo {return false}
		line: text.Line
		if failure := text.line_init(&line, string(e.layout.disp[lo:hi]), FONT_FAMILY, FONT_SIZE, v.allocator); failure != .None {
			reject_text(v, failure)
			return false
		}
		defer text.line_destroy(&line)
		tmp, status := text.caret_at(&line, anchor-lo)
		if status != .None {return false}
		if tmp.byte_offset != anchor-lo {continue}
		delta := full.x - tmp.x
		// Quantize the common pen only once. Preserve fractional glyph
		// placement inside the bitmap instead of snapping each strip.
		shift := math.floor(delta*sx + 0.5)
		phase := delta*sx - shift
		shifted := pen + shift
		if !aligned_strip(stops, text.line_stops(&line), first, last, lo, sx, pen, shifted) {continue}
		ok, _ := upload_range(v, e, &line, lo, hi, &slot.sprite, phase)
		if !ok {return false}
		slot.from, slot.to, slot.pen_x = lo, hi, shifted/sx
		slot.empty_upload = slot.sprite.texture == nil
		return true
	}
	return false
}
