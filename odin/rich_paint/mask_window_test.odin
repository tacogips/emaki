#+build darwin
#+test
package rich_paint

import "core:testing"
import gpu "../../vendor/gekko/gpu"
import rl "../rich_layout"

@(test)
range_refuses_masks_outside_the_translated_viewport :: proc(tt: ^testing.T) {
	rows: [2]rl.Row
	vp := rl.IRect{40, 0, 100, 32}
	origin := [2]f64{100.2, 33.2}
	text_rect := irect_to_rect(vp, origin)
	gutter_rect := gpu.Rect{origin.x, origin.y, 40, 32}
	view := rl.View{rows = rows[:], inputs = {viewport = vp},
		paint_reach = rl.Paint_Reach{rows = {1, 2}, viewport = vp, row_count = 2, margin = 48}}
	// Inject masks after clipping. Public prepare always intersects with the viewport.
	params := Panel_Params{gutter = {enabled = true, size = 13, line_height = 22}}
	target := gpu.Rect{0, 0, 320, 120}
	b := Build{view = view, origin = origin, params = &params,
		text_mask = rect_intersect(text_rect, target), gutter_mask = rect_intersect(gutter_rect, target)}
	window, accepted := panel_rows(&b, text_rect, gutter_rect)
	testing.expect(tt, accepted)
	testing.expect_value(tt, window, [2]int{1, 2})
	b.text_mask.height += 1
	window, accepted = panel_rows(&b, text_rect, gutter_rect)
	testing.expect(tt, !accepted)
	testing.expect_value(tt, window, [2]int{0, 2})
	b.text_mask = rect_intersect(text_rect, target)
	b.gutter_mask.y -= 1
	window, accepted = panel_rows(&b, text_rect, gutter_rect)
	testing.expect(tt, !accepted)
	testing.expect_value(tt, window, [2]int{0, 2})
}
