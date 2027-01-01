#+build darwin
#+test
package emaki_diagram_view

import "core:testing"
import dg "../diagram"
import gpu "../../vendor/gekko/gpu"

@(test)
line_outside_box_by_hand :: proc(t: ^testing.T) {
	box := gpu.Rect{4, -1, 2, 2}
	p, n := line_outside_box({0, 0}, {10, 0}, box)
	testing.expect(t, n == 2 && p[0] == {{0, 0}, {4, 0}} && p[1] == {{6, 0}, {10, 0}})
	p, n = line_outside_box({0, 2}, {10, 2}, box)
	testing.expect(t, n == 1 && p[0] == {{0, 2}, {10, 2}})
	p, n = line_outside_box({0, 1}, {10, 1}, box)
	testing.expect(t, n == 1 && p[0] == {{0, 1}, {10, 1}})
	_, n = line_outside_box({4.5, 0}, {5.5, 0}, box)
	testing.expect_value(t, n, 0)
	p, n = line_outside_box({0, 0}, {10, 10}, {4, 4, 2, 2})
	testing.expect(t, n == 2 && p[0][1] == {4, 4} && p[1][0] == {6, 6})
}

label_fixture :: proc(t: ^testing.T, rig: ^Rig, from, to: f64, label: string) -> (Image, bool) {
	edges := [1]dg.Connector{{id = "c", z = "1", from = dg.Free_Endpoint{pt = {from, 30}},
		to = dg.Free_Endpoint{pt = {to, 30}}, style = {stroke_width = 2}}}
	doc := dg.Diagram_Doc{connectors = edges[:]}
	cat := fixture_catalog()
	style := [1]Style_Entry{{id = "c", fields = {stroke = "#ff0000"}}}
	labels := [1]Label_Entry{{id = "c", text = label}}
	side := Sidecar_Input{connectors = style[:], connector_labels = labels[:]}
	input := fixture_input(&doc, &cat, &side, 10000, 1, 1)
	return render_input(t, rig, &input)
}

@(test)
edge_label_has_a_gap :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	img, ok := label_fixture(t, &rig, 10, 80, "Edge")
	if !ok {return}
	testing.expect(t, label_red(img, 20, 32), "shaft before label")
	testing.expect(t, label_red(img, 76, 32), "shaft after label")
	no_red := true
	for x in 36 ..< 60 {
		o := 4 * (32 * img.w + x)
		no_red &&= !(img.px[o] > 240 && img.px[o + 1] < 20 && img.px[o + 2] < 20)
	}
	testing.expect(t, no_red, "the shaft colour is absent inside the shaped label")
}

@(test)
short_edge_moves_its_label :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	img, ok := label_fixture(t, &rig, 37, 53, "MMMM")
	if !ok {return}
	testing.expect(t, label_red(img, 48, 32), "the short shaft remains whole")
	found := false
	for y in 12 ..< 30 {
		for x in 35 ..< 60 {
			o := 4 * (y * img.w + x)
			found ||= img.px[o] < 90 && img.px[o + 1] < 90 && img.px[o + 2] < 90
		}
	}
	testing.expect(t, found, "the label stands above the shaft")
}

label_red :: proc(img: Image, x, y: int) -> bool {
	i := 4 * (y * img.w + x)
	return img.px[i] > 240 && img.px[i + 1] < 20 && img.px[i + 2] < 20
}
