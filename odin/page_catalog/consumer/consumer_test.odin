#+test
package consumer

import "core:testing"
import "../../page"
import pc "emaki:page_catalog"

@(test)
test_public_visible_span :: proc(t: ^testing.T) {
	doc := pc.document(1, 10, pc.Page_Range{0, 10})
	span, ok := visible_span(doc, pc.Viewport{120, 160, 480}, 120, 0)
	testing.expect(t, ok)
	// Rows [2,5) of a one column grid are pages [2,5).
	testing.expect_value(t, span, pc.Page_Range{2, 5})
}

@(test)
test_public_gesture_flow :: proc(t: ^testing.T) {
	doc := pc.document(1, 2, pc.Page_Range{0, 2})
	l, ok := pc.layout(doc, pc.Viewport{300, 400, 0}, 120, 8, 1)
	testing.expect(t, ok)
	storage: [4]page.Norm_Pt
	g: pc.Gesture
	testing.expect(t, pc.gesture_init(&g, .Select, doc, storage[:]))
	aspects := [2]f64{0.75, 0.75}
	o := pc.on_down(&g, l, aspects[:], pc.Point{60, 80})
	testing.expect_value(t, o.kind, pc.Outcome_Kind.None)
	testing.expect_value(t, o.serial, u64(1))
	o = pc.on_move(&g, 1, pc.Point{180, 80})
	testing.expect_value(t, o.kind, pc.Outcome_Kind.None)
	o = pc.on_up(&g, 1, pc.Point{180, 80}, 1)
	testing.expect_value(t, o.kind, pc.Outcome_Kind.Lasso_Done)
	testing.expect_value(t, o.page, u32(0))
	testing.expect_value(t, len(o.points), 3)
	testing.expect_value(t, o.points[1], page.Norm_Pt{10000, 5000})
	pt, nok := pc.to_norm(pc.Point{1, 1})
	testing.expect(t, nok)
	testing.expect_value(t, pt, page.Norm_Pt{10000, 10000})
}

@(test)
test_public_wheel_and_ranges :: proc(t: ^testing.T) {
	testing.expect(t, pc.wheel_consumes(-200, 500, 40))
	testing.expect(t, !pc.wheel_consumes(0, 500, 40))
	doc := pc.document(3, 20, pc.Page_Range{5, 9})
	id, ok := pc.absolute_page(doc, 3)
	testing.expect(t, ok)
	testing.expect_value(t, id, u32(8))
	_, ok = pc.absolute_page(doc, 4)
	testing.expect(t, !ok)
	local, lok := pc.local_page(doc, 8)
	testing.expect(t, lok)
	testing.expect_value(t, local, u32(3))
	rows, rok := pc.row_count(doc, 3)
	testing.expect(t, rok)
	testing.expect_value(t, rows, u32(2))
}
