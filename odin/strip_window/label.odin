#+build darwin
package emaki_strip_window

import controls "../controls"
import measure "../controls/measure"
import sc "../sprite_cache"
import gm "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"

// Draws a label within its box and returns the placement of its optional icon.
// lifetime: the caller owns c, tc_get pins its cache entry, and the draw list owns that pin.
canvas_label :: proc(c: ^Canvas, str: string, box: Rect, spec: controls.Spec, size: f64, rgba: [4]f32,
                     emphasis: gtext.Emphasis_Flags = {}) -> (placed: controls.Placed, ok: bool) {
	if !canvas_ok(c) || c.cache == nil do return {}, false
	scale, valid := gtext.scale_for_target(c.target.logical.x, c.target.logical.y, c.target.pixels.x, c.target.pixels.y)
	if !valid || !gm.rect_valid(box) {
		c.failed = true
		return {}, false
	}
	bounds := controls.Rect{box.x, box.y, box.width, box.height}
	room := controls.label_room(bounds, spec)
	clip := rect_intersect(c.clip, box)
	if len(str) == 0 || room <= 0 || rect_empty(clip) {
		return controls.place(bounds, {}, spec, scale), true
	}

	MAX_KEYED_BYTES :: 512
	entry: ^Text_Entry
	status: Text_Status
	if len(str) <= MAX_KEYED_BYTES {
		entry, status = tc_get(c.cache, str, size, rgba, scale, c.slot, emphasis)
		if status != .Ok do return label_failure(c, status)
	}
	if entry == nil || entry.advance > room + 1e-6 {
		if entry != nil do tc_unpin(c.cache, entry, c.slot)
		font: gtext.Font
		if err := gtext.font_init(&font, "", size); err != .None {
			return label_failure(c, .Allocation if err == .Allocation else .Failed)
		}
		defer gtext.font_destroy(&font)
		buffer: [MAX_KEYED_BYTES + 16]u8
		shown, _, shortened := measure.shorten(buffer[:], &font, str, room, byte_limit = MAX_KEYED_BYTES)
		if !shortened do return label_failure(c, .Failed)
		if len(shown) == 0 do return controls.place(bounds, {}, spec, scale), true
		entry, status = tc_get(c.cache, shown, size, rgba, scale, c.slot, emphasis)
		if status != .Ok do return label_failure(c, status)
	}

	p := controls.place(bounds, sc.label_text(entry), spec, scale)
	if !p.fits {
		clip = rect_intersect(clip, {p.clip.x, p.clip.y, p.clip.w, p.clip.h})
	}
	return p, canvas_append_text(c, entry, p.pen, clip)
}

@(private)
label_failure :: proc(c: ^Canvas, status: Text_Status) -> (controls.Placed, bool) {
	c.failed, c.text_status = true, status
	return {}, false
}
