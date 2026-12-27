#+build darwin
#+test
package emaki_diagram_view

// The same nested contours, wound the same way, under both fill rules through the production
// fill_path, prepare and encode. The winding number of the inner square is 2: nonzero covers
// it and even-odd leaves it clear. The ring has winding 1 and is covered by both.

import "core:testing"
import dg "../diagram"
import gpu "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"

@(private = "file")
append_nested_squares :: proc(r: ^Rig, target: paths.Target, rule: paths.Fill_Rule) -> Error {
	b: Builder
	b.v = &r.view
	b.allocator = r.view.allocator
	b.frame = r.view.current // the published empty frame takes one more operation
	b.target = target
	b.eff = gpu.Rect{0, 0, target.logical.x, target.logical.y}
	b.conv.cmds = make([dynamic]paths.Command, 0, 16, b.allocator)
	b.conv.limit = r.view.limits.commands
	defer delete(b.conv.cmds)
	for q in ([2][4]f64{{10, 10, 50, 50}, {20, 20, 40, 40}}) {
		conv_move(&b.conv, {q[0], q[1]})
		conv_line(&b.conv, {q[2], q[1]})
		conv_line(&b.conv, {q[2], q[3]})
		conv_line(&b.conv, {q[0], q[3]})
		conv_close(&b.conv)
	}
	return fill_path(&b, rule, {1, 0, 0, 1})
}

@(test)
fill_rules_differ_only_inside_the_nested_contour :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	RED :: [3]int{255, 0, 0}
	BACK :: [3]int{51, 102, 153} // CLEAR 0.2, 0.4, 0.6
	Case :: struct {
		rule:   paths.Fill_Rule,
		center: [3]int,
	}
	revision: u64
	for scale in ([2]f64{1, 2}) {
		for c in ([2]Case{{.Nonzero, RED}, {.Even_Odd, BACK}}) {
			revision += 1
			doc: dg.Diagram_Doc
			cat := fixture_catalog()
			in_ := fixture_input(&doc, &cat, nil, 10000, scale, revision)
			in_.clip = {} // no grid: only the two contours are drawn
			if e := view_prepare(&rig.view, &in_); !testing.expectf(t, e == .None, "prepare: %v", e) {return}
			if e := append_nested_squares(&rig, in_.target, c.rule); !testing.expectf(t, e == .None, "fill: %v", e) {return}
			img, ok := render_published(t, &rig, in_.target)
			if !ok {return}
			at :: proc(img: Image, x, y, scale: f64) -> [3]int {
				i := 4 * (int(y * scale) * img.w + int(x * scale))
				return {int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
			}
			near :: proc(a, b: [3]int) -> bool {
				return abs(a[0] - b[0]) <= 1 && abs(a[1] - b[1]) <= 1 && abs(a[2] - b[2]) <= 1
			}
			testing.expectf(t, near(at(img, 30, 30, scale), c.center), "%v at %vx: center %v", c.rule, scale, at(img, 30, 30, scale))
			testing.expectf(t, near(at(img, 15, 30, scale), RED), "%v at %vx: ring %v", c.rule, scale, at(img, 15, 30, scale))
			testing.expectf(t, near(at(img, 5, 5, scale), BACK), "%v at %vx: outside %v", c.rule, scale, at(img, 5, 5, scale))
		}
	}
}
