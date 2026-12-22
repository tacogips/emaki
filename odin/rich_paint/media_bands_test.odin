#+build darwin
#+test
package rich_paint

// A two band provider anchored to the full 20 point media slot, drawn through the
// real block layout and paint callback. The callback leaves its quad clip open,
// so only the painter's scissor crops the bands. Every bound below is literal.

import "core:testing"
import r "../rich"
import rl "../rich_layout"
import gm "../../vendor/gekko/gpu"

@(private = "file")
Bands :: struct {
	requests: [dynamic]Media_Request,
}

@(private = "file")
draw_bands :: proc(user: rawptr, enc: ^gm.Encoder, draw: ^Media_Draw) -> bool {
	seen := (^Bands)(user)
	append(&seen.requests, draw.request)
	slot := draw.slot
	open := gm.Rect{0, 0, draw.logical.x, draw.logical.y}
	quads := [2]gm.Quad {
		{bounds = {slot.x, slot.y, slot.width, 10}, clip = open, rgba = {1, 0, 0, 1}},
		{bounds = {slot.x, slot.y + 10, slot.width, 10}, clip = open, rgba = {0, 0, 1, 1}},
	}
	gm.emit_quads(draw.renderer, enc, draw.logical, draw.pixels, quads[:], nil)
	return true
}

@(test)
media_bands_keep_the_full_slot_and_crop_without_rescaling :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{120, 60}
	Case :: struct {
		line_height, scroll: f32,
		viewport_height:     i32,
		slot, clip:          gm.Rect, // empty: no callback
		red_bottom:          int,
	}
	cases := [4]Case {
		// Only the first ten points survive.
		{40, 0, 50, {10, 40, 100, 20}, {10, 40, 100, 10}, 50},
		// The last fifteen survive with the band transition at y = 5.
		{40, 45, 50, {10, -5, 100, 20}, {10, 0, 100, 15}, 5},
		{50, 0, 50, {}, {}, 0},
		{40, 0, 0, {}, {}, 0},
	}
	for scale in SCALES {
		s := int(scale)
		for want in cases {
			lay: Layout
			if !layout_init(tt, &lay) {return}
			defer layout_destroy(&lay)
			// The text row is a space, so all ink comes from the provider.
			elements := []r.Rich_Element{{id = 7, pos = 1, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 30, height = 20}}}
			view, built := build_content(tt, &lay, rl.Content{text = " ￼", elements = elements}, rl.IRect{10, 0, 100, want.viewport_height}, .Bar, 16, want.line_height, want.scroll)
			if !built {return}
			seen := Bands{make([dynamic]Media_Request, context.allocator)}
			defer delete(seen.requests)
			params := default_params(view, logical)
			params.cursor = {}
			params.media = Media_Provider{&seen, draw_bands}
			img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
			if !ok {continue}
			if want.clip == {} {
				testing.expect_value(tt, len(seen.requests), 0)
				testing.expect_value(tt, ink_in(img, {0, 0, img.w, img.h}), 0)
				continue
			}
			if !testing.expect_value(tt, len(seen.requests), 1) {continue}
			request := seen.requests[0]
			top, bottom := int(want.clip.y) * s, int(want.clip.y + want.clip.height) * s
			box := gm.Pixel_Box{10 * s, top, 110 * s, bottom}
			testing.expect_value(tt, request.id, u64(7))
			testing.expect_value(tt, request.slot, want.slot)
			testing.expect_value(tt, request.clip, want.clip)
			testing.expect_value(tt, request.clip_px, box)
			testing.expect_value(tt, ink_outside(img, box), 0)
			wrong := 0
			for y in top ..< bottom {
				for x in box.left ..< box.right {
					expected := [4]int{255, 0, 0, 255} if y < want.red_bottom * s else [4]int{0, 0, 255, 255}
					if pixel(img, x, y) != expected {wrong += 1}
				}
			}
			testing.expectf(tt, wrong == 0, "scale %v clip %v: %d wrong band pixels", scale, want.clip, wrong)
		}
	}
}
