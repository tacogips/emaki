#+build darwin
#+test
package metalview

import "core:testing"
import "../editor"
import "../decor"

// Use spaces so the four opaque colors are independent of the font raster.
// Count final texture pixels, not projected quads. Removing both owners must
// restore the original frame byte for byte without a text edit.
@(test)
test_overlay_pixels_restore_after_clear :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		if !harness_init(t, &h, "          \n          ") {return}
		defer harness_destroy(&h)
		p := params_for(210, 60, scale)
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
		before, ok := render(t, &h, p)
		if !ok {return}
		defer image_destroy(&before)
		red := [4]f32{1,0,0,1}
		green := [4]f32{0,1,0,1}
		blue := [4]f32{0,0,1,1}
		yellow := [4]f32{1,1,0,1}
		formats := []decor.Line_Format{{pos=0, style={background=red}}}
		marks := []decor.Mark{{from=1, to=9, style={
			background=green, underline=decor.Underline{color=blue, thickness=2}, strike=yellow,
		}}}
		testing.expect_value(t, editor.engine_set_line_formats(&h.eng, "rows", formats), editor.Error.None)
		testing.expect_value(t, editor.engine_set_marks(&h.eng, "ranges", marks), editor.Error.None)
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
		painted, painted_ok := render(t, &h, p)
		if !painted_ok {return}
		defer image_destroy(&painted)
		counts: [4]int
		colors := [4][4]int{{255,0,0,255},{0,255,0,255},{0,0,255,255},{255,255,0,255}}
		for y in 0 ..< 20*scale {
			for x in 0 ..< painted.w {
				got := px(painted,x,y)
				for c,i in colors {
					if got == c {counts[i] += 1}
				}
			}
		}
		for n,i in counts {
			testing.expectf(t,n >= 12*scale*scale,"scale=%d color=%d counts=%v",scale,i,counts)
		}
		testing.expect(t, string(before.pixels[80*scale*before.w:]) == string(painted.pixels[80*scale*before.w:]))
		testing.expect_value(t, editor.engine_clear_marks(&h.eng, "ranges"), editor.Error.None)
		testing.expect_value(t, editor.engine_clear_line_formats(&h.eng, "rows"), editor.Error.None)
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
		after, after_ok := render(t, &h, p)
		if !after_ok {return}
		defer image_destroy(&after)
		testing.expect(t, string(before.pixels) == string(after.pixels))
	}
}

// A translucent replacement exposes stale color underneath. A zero-width
// underline must suppress the earlier underline without suppressing strike.
@(test)
test_overlay_interval_pixels :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		if !harness_init(t, &h, "          \n          \n          ") {return}
		defer harness_destroy(&h)
		p := params_for(210, 60, scale)
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
		base, ok := render(t, &h, p)
		if !ok {return}
		defer image_destroy(&base)
		outer := decor.Mark_Style{
			underline = decor.Underline{color={1,0,0,1}, thickness=32},
			strike = decor.Rgba{0,1,0,1},
		}
		middle := decor.Mark_Style{
			underline = decor.Underline{color={0,0,1,1}, thickness=0},
			strike = decor.Rgba{1,0,1,0.5},
		}
		flat := []decor.Mark{{12,14,outer},{14,18,{strike=middle.strike}},{18,20,outer}}
		overlap := []decor.Mark{{12,20,outer},{14,18,middle}}
		if !testing.expect_value(t, editor.engine_set_marks(&h.eng,"ink",flat), editor.Error.None) {return}
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
		want, rendered := render(t, &h, p)
		if !rendered {return}
		defer image_destroy(&want)
		band := base.w*4*20*scale
		testing.expectf(t, string(base.pixels[:band]) == string(want.pixels[:band]),
			"thick underline bled into preceding line at %dx", scale)
		testing.expect(t, string(base.pixels[band:2*band]) != string(want.pixels[band:2*band]))
		testing.expect(t, string(base.pixels[2*band:]) == string(want.pixels[2*band:]))
		if !testing.expect_value(t, editor.engine_set_marks(&h.eng,"ink",overlap), editor.Error.None) {return}
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
		got, painted := render(t, &h, p)
		if !painted {return}
		defer image_destroy(&got)
		testing.expectf(t, string(want.pixels) == string(got.pixels),
			"overlapping strokes differ from resolved intervals at %dx", scale)
	}
}
