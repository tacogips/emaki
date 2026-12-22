#+build darwin
#+test
package rich_paint

// Rust rich_text_tests alignment_and_media_clipping, driven through the real
// rich_layout.build and the offscreen paint path. A 40 tall text row places the
// first block at y=40 in a viewport of height 50 at x=10. The layout decides the
// raw slot and the clip, and the painter must hand exactly those to the media
// callback and omit slots that are fully clipped or empty.

import "core:testing"
import r "../rich"
import rl "../rich_layout"
import gm "../../vendor/gekko/gpu"

@(private = "file")
Seen :: struct {
	requests: [dynamic]Media_Request,
}

@(private = "file")
record_media :: proc(user: rawptr, enc: ^gm.Encoder, draw: ^Media_Draw) -> bool {
	seen := (^Seen)(user)
	append(&seen.requests, draw.request)
	return true
}

@(test)
media_clip_layout_reaches_the_paint_callback :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{120, 60}

	for scale in SCALES {
		// Case 1: a 20 tall block at y=40 clips to height 10 at the viewport bottom.
		{
			lay: Layout
			if !layout_init(tt, &lay) {return}
			defer layout_destroy(&lay)
			els := []r.Rich_Element{{id = 7, pos = 1, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 30, height = 20}}}
			view, built := build_content(tt, &lay, rl.Content{text = "A￼", elements = els}, rl.IRect{10, 0, 100, 50}, .Bar, 16, 40)
			if !built {return}
			seen := Seen{}
			seen.requests = make([dynamic]Media_Request, context.allocator)
			defer delete(seen.requests)
			params := default_params(view, logical)
			params.media = Media_Provider{&seen, record_media}
			img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
			if !ok {continue}
			if testing.expect_value(tt, len(seen.requests), 1) {
				req := seen.requests[0]
				testing.expect_value(tt, req.id, u64(7))
				// The slot keeps its full layout height and the clip is the visible part.
				testing.expect_value(tt, req.slot, gm.Rect{10, 40, 100, 20})
				testing.expect_value(tt, req.clip, gm.Rect{10, 40, 100, 10})
				box, visible := rect_pixel_box(req.clip, logical.x, logical.y, img.w, img.h)
				testing.expect(tt, visible)
				testing.expect_value(tt, req.clip_px, box)
			}
		}
		// Case 2: a block that starts at y=50 is fully clipped, the one ending at 50 stays whole.
		{
			lay: Layout
			if !layout_init(tt, &lay) {return}
			defer layout_destroy(&lay)
			els := []r.Rich_Element {
				{id = 5, pos = 1, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 30, height = 10}},
				{id = 6, pos = 4, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 30, height = 20}},
			}
			view, built := build_content(tt, &lay, rl.Content{text = "A￼￼", elements = els}, rl.IRect{10, 0, 100, 50}, .Bar, 16, 40)
			if !built {return}
			seen := Seen{}
			seen.requests = make([dynamic]Media_Request, context.allocator)
			defer delete(seen.requests)
			params := default_params(view, logical)
			params.media = Media_Provider{&seen, record_media}
			_, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
			if !ok {continue}
			if testing.expect_value(tt, len(seen.requests), 1) {
				testing.expect_value(tt, seen.requests[0].id, u64(5))
				testing.expect_value(tt, seen.requests[0].slot, gm.Rect{10, 40, 100, 10})
				testing.expect_value(tt, seen.requests[0].clip, gm.Rect{10, 40, 100, 10})
			}
		}
		// Case 3: the negative edge through the real layout. A scroll of 45 moves
		// the block from y=40 to y=-5 and the clip is the visible 15 high part.
		{
			lay: Layout
			if !layout_init(tt, &lay) {return}
			defer layout_destroy(&lay)
			els := []r.Rich_Element{{id = 3, pos = 1, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 30, height = 20}}}
			view, built := build_content(tt, &lay, rl.Content{text = "A￼", elements = els}, rl.IRect{10, 0, 100, 50}, .Bar, 16, 40, 45)
			if !built {return}
			seen := Seen{}
			seen.requests = make([dynamic]Media_Request, context.allocator)
			defer delete(seen.requests)
			params := default_params(view, logical)
			params.media = Media_Provider{&seen, record_media}
			_, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
			if !ok {continue}
			if testing.expect_value(tt, len(seen.requests), 1) {
				testing.expect_value(tt, seen.requests[0].slot, gm.Rect{10, -5, 100, 20})
				testing.expect_value(tt, seen.requests[0].clip, gm.Rect{10, 0, 100, 15})
			}
		}
		// Case 4: an empty viewport height publishes no media from the real layout,
		// so the callback is never called.
		{
			lay: Layout
			if !layout_init(tt, &lay) {return}
			defer layout_destroy(&lay)
			els := []r.Rich_Element{{id = 3, pos = 1, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 30, height = 20}}}
			view, built := build_content(tt, &lay, rl.Content{text = "A￼", elements = els}, rl.IRect{10, 0, 100, 0}, .Bar, 16, 40)
			if !built {return}
			testing.expect_value(tt, len(view.raw_media), 0)
			testing.expect_value(tt, len(view.media), 0)
			seen := Seen{}
			seen.requests = make([dynamic]Media_Request, context.allocator)
			defer delete(seen.requests)
			params := default_params(view, logical)
			params.media = Media_Provider{&seen, record_media}
			_, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
			if !ok {continue}
			testing.expect_value(tt, len(seen.requests), 0)
		}
	}
}
