#+build darwin
#+test
package document_host_native

import "core:testing"
import NS "core:sys/darwin/Foundation"
import dh ".."
import dv "../../document_view"
import "../../lasso"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"

@(test)
overlay_follows_origin :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	h: dh.Host
	if !testing.expect_value(t, dh.host_init(&h), dh.Error.None) {return}
	defer dh.host_destroy(&h)
	if !testing.expect_value(t, dh.bind(&h, dv.Text_Source{text = "test\ntext"}).err, dh.Error.None) {return}
	rig: gt.Fixture
	if !testing.expect_value(t, gt.init(&rig), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&rig), gt.Status.Ok)
	painter: text.Painter
	if !testing.expect_value(t, text.painter_init(&painter, gt.renderer(&rig)), text.Error.None) {return}
	defer text.painter_destroy(&painter)
	s: Surface
	if !testing.expect_value(t, surface_init(&s, &h), Error.None) {return}
	defer surface_destroy(&s)
	testing.expect_value(t, surface_attach(&s, gt.renderer(&rig), &painter), Error.None)
	testing.expect_value(t, surface_resize(&s, 100, 60, 1), Error.None)
	testing.expect_value(t, dh.dispatch(&h, dh.Focus(true)).err, dh.Error.None)
	testing.expect_value(t, dh.lasso_start(&h, {40, 32}).err, dh.Error.None)
	testing.expect_value(t, dh.lasso_move(&h, {80, 32}).err, dh.Error.None)
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	rec: Frame_Rec
	zero, a := frame_shot(t, &rig, &s, &rec, {130, 85}, {})
	moved, b := frame_shot(t, &rig, &s, &rec, {130, 85}, {origin = {20, 10}})
	if !a || !b {return}
	testing.expect(t, !is_clear(zero, 60, 32))
	testing.expect(t, is_clear(moved, 60, 32))
	i, j := (32*zero.w + 60)*4, (42*moved.w + 80)*4
	for k in 0 ..< 4 {testing.expect_value(t, zero.px[i+k], moved.px[j+k])}
}

Action_Probe :: struct {
	t: ^testing.T, // lifetime: the synchronous test owns the assertion context
	calls: int,
}

@(test)
viewer_lasso_selection_ranges :: proc(t: ^testing.T) {
	a: Viewer
	a.act = &a.b0
	if !testing.expect_value(t, dh.host_init(&a.b0.h), dh.Error.None) {return}
	defer dh.host_destroy(&a.b0.h)
	if !testing.expect_value(t, dh.bind(&a.b0.h, dv.Text_Source{text = "one\nignored\nthree"}).err, dh.Error.None) {return}
	if !testing.expect_value(t, surface_init(&a.b0.s, &a.b0.h), Error.None) {return}
	defer surface_destroy(&a.b0.s)
	p := Action_Probe{t = t}
	a.options.action = {"Share", &p, proc(user: rawptr, selected: Selected) {
		p := (^Action_Probe)(user)
		p.calls += 1
		testing.expect(p.t, selected.picked && selected.in_source)
		testing.expect_value(p.t, selected.text, "one\nthree")
		if testing.expect_value(p.t, len(selected.ranges), 2) {
			testing.expect_value(p.t, selected.ranges[0].from, uint(0))
			testing.expect_value(p.t, selected.ranges[0].to, uint(3))
			testing.expect_value(p.t, selected.ranges[1].from, uint(12))
			testing.expect_value(p.t, selected.ranges[1].to, uint(17))
		}
	}}
	ranges := [2]lasso.Text_Range{{0, 0, 3}, {2, 0, 5}}
	// The test supplies a borrowed pick, then clears it before Surface cleanup.
	a.b0.s.picked = {text = "one\nthree", ranges = ranges[:]}
	defer a.b0.s.picked = {}
	testing.expect(t, viewer_receive_selection(&a))
	ranges[1].id = 9
	testing.expect(t, !viewer_receive_selection(&a))
	testing.expect_value(t, p.calls, 1)
}

@(test)
viewer_quiesce_keeps_refused_owner :: proc(t: ^testing.T) {
	a: Viewer
	a.act = &a.b0
	a.attached, a.lent, a.at = true, true, .Pane
	a.options.pane.focus = proc(user: rawptr, active: bool, view: rawptr) -> bool {return false}
	viewer_quiesce(&a, .Requested)
	testing.expect(t, a.unsafe_focus && a.failed && a.lent && a.at == .Pane)
}
