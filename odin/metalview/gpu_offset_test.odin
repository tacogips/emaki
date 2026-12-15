#+build darwin
#+test
package metalview

// GPU readback for an editor rectangle that is offset inside the target, with an
// opaque editor surface fill and a gutter label (review finding 7). Real Metal device,
// no window, at 1x and 2x.

import "core:math"
import "core:testing"
import ui "../../vendor/gekko/ui"

@(private = "file")
c8 :: proc(x: f32) -> int {
	return int(math.floor(f64(x) * 255 + 0.5))
}

@(private = "file")
close_px :: proc(t: ^testing.T, got, want: [4]int, what: string, tol := 2) {
	for i in 0 ..< 4 {
		if abs(got[i] - want[i]) > tol {
			testing.expectf(t, false, "%s: got %v want %v", what, got, want)
			return
		}
	}
}

@(test)
test_gpu_offset_bounds_surface_and_gutter_label_1x_2x :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		if !harness_init(t, &h, "Hello\n\nWorld") {return}
		defer harness_destroy(&h)
		st := h.view.style
		st.editor.surface = ui.Color{0, 0, 1, 1} // opaque blue content fill
		if !testing.expect_value(t, set_style(&h.view, st), Error.None) {return}

		p := params_for(160, 80, scale)
		p.bounds = ui.Rect{20, 10, 120, 60} // gutter x 20..60, content x 60..140, y 10..70
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
		img, ok := render(t, &h, p)
		if !ok {return}
		defer image_destroy(&img)
		s := scale
		gutter := [4]int{c8(st.gutter_fill[0]), c8(st.gutter_fill[1]), c8(st.gutter_fill[2]), 255}

		// outside bounds: only the clear color
		close_px(t, px(img, 2 * s, 40 * s), {255, 255, 255, 255}, "left of bounds")
		close_px(t, px(img, 150 * s, 40 * s), {255, 255, 255, 255}, "right of bounds")
		close_px(t, px(img, 80 * s, 5 * s), {255, 255, 255, 255}, "above bounds")
		close_px(t, px(img, 80 * s, 75 * s), {255, 255, 255, 255}, "below bounds")
		// inside: gutter fill left of the label column, opaque surface in empty content
		close_px(t, px(img, 22 * s, 40 * s), gutter, "gutter fill at the offset")
		close_px(t, px(img, 130 * s, 60 * s), {0, 0, 255, 255}, "opaque editor surface")

		// the gutter label of row 0 is inked (differs from the fill) right-aligned in
		// x 40..58, y 10..30; nothing is inked left of the gutter
		inked := false
		for y in 10 * s ..< 30 * s {
			for x in 40 * s ..< 58 * s {
				if abs(px(img, x, y)[0] - gutter[0]) > 10 {
					inked = true
				}
			}
		}
		testing.expectf(t, inked, "gutter label ink missing at %dx", scale)
		bad := 0
		for y in 10 * s ..< 70 * s {
			for x in 0 ..< 20 * s {
				if px(img, x, y) != ([4]int{255, 255, 255, 255}) {
					bad += 1
				}
			}
		}
		testing.expect_value(t, bad, 0)
	}
}
