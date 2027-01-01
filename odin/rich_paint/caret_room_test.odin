#+build darwin
#+test
package rich_paint

import "core:testing"

@(test)
caret_leaves_the_first_letter :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	l: Layout
	if !layout_init(t, &l) {return}
	defer layout_destroy(&l)
	logical := [2]f64{80, 40}
	for scale in ([2]f64{1, 2}) {
		for x in ([2]i32{0, 12}) {
			v, ok := layout_build(t, &l, "H", x, 60, 30)
			if !ok {return}
			p := default_params(v, logical)
			p.cursor = {1, 0, 0, 1}
			img, rendered := render(t, &rig, logical, scale, []Panel_Case{{v, p}})
			if !rendered {return}
			p.cursor = {}
			plain, rendered_plain := render(t, &rig, logical, scale, []Panel_Case{{v, p}})
			if !rendered_plain {return}
			left, right := int(f64(x-2) * scale), int(f64(x) * scale)
			if x == 0 {left, right = 0, int(scale)}
			for py in 3 * int(scale) ..< 15 * int(scale) {
				for px in 0 ..< 25 * int(scale) {
					a, b := pixel(img, px, py), pixel(plain, px, py)
					testing.expect(t, (a != b) == (left <= px && px < right), "only the reserved caret columns change")
				}
			}
		}
	}
}
