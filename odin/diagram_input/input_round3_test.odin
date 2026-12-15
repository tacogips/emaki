#+build darwin
#+test
package emaki_diagram_input

// Round 3 tests: the Round 2 Finding 2 acceptance-matrix items that need fixtures the shared
// two-rectangle seed does not provide. Every fixture is local to its test (documents are edited
// through typed reducer batches and shapes come from an extra JSONL layer over the bundled
// catalog), and every expected value is computed by hand or through an independent call into
// the geometry package rather than read back from the controller.

import dg "../diagram"
import cat "../diagram_catalog"
import edit "../diagram_edit"
import pres "../diagram_presenter"
import "core:mem"
import "core:testing"

// Applies a typed batch to the live session and resynchronizes the controller. Failing the
// batch is a test failure at the call site, never a silent skip.
apply :: proc(t: ^testing.T, r: ^Rig, ops: ..edit.Reducer_Op) -> bool {
	res: edit.Batch_Result
	edit.apply_batch(&r.sess, ops, &res, context.allocator)
	ok := res.ok
	edit.batch_result_destroy(&res)
	if !testing.expect(t, ok, "fixture batch rejected") {return false}
	return testing.expect_value(t, controller_sync(&r.ctl), Status.Ok)
}

rect_el :: proc(id: string, x, y: f64, z: string, scene: Maybe(string) = nil) -> edit.Add_Element {
	return edit.Add_Element{id = id, scene = scene, shape = "flowchart/rect", x = x, y = y, w = 100, h = 100, z = z}
}

near2 :: proc(a, b: [2]f64) -> bool {
	return abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9
}

// ---------------------------------------------------------------------------------------
// Port snapping: equal-distance ties, scenes, rotated span ports
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_snap_tie_last_wins_and_other_scene_excluded :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	// element-two's east port and tie-late's west port are the same point (300, 50). Any pointer
	// is exactly equidistant from both, and the later site in document order wins.
	if !apply(t, &r, rect_el("tie-late", 300, 0, "c"), rect_el("other", 500, 0, "d", "other")) {return}
	d := doc_of(&r)
	i_two := find_doc_element(d, "element-two")
	i_late := find_doc_element(d, "tie-late")
	if !testing.expect(t, i_two >= 0 && i_late > i_two, "tie-late follows element-two in document order") {return}

	testing.expect_value(t, controller_set_tool(&r.ctl, .Connect_Straight), Status.Ok)
	testing.expect_value(t, send(&r, down(302, 51)), Status.Ok)
	testing.expect(t, r.ctl.drag.source.has)
	testing.expect_value(t, r.ctl.drag.source.el, "tie-late")
	testing.expect_value(t, r.ctl.drag.source.port, "w")
	testing.expect_value(t, r.ctl.drag.from, [2]f64{300, 50})
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)

	// The same tie reached by a move sample picks the same site.
	testing.expect_value(t, send(&r, down(100, 50)), Status.Ok)
	testing.expect_value(t, send(&r, move(298, 49)), Status.Ok)
	testing.expect(t, r.ctl.drag.target.has)
	testing.expect_value(t, r.ctl.drag.target.el, "tie-late")
	testing.expect_value(t, r.ctl.drag.target.port, "w")
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)

	// Away from the tie the only site in range wins, whatever its document position.
	testing.expect_value(t, send(&r, down(252, 98)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.source.el, "element-two")
	testing.expect_value(t, r.ctl.drag.source.port, "s")
	testing.expect_value(t, r.ctl.drag.from, [2]f64{250, 100})
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)

	// A port of an element in another scene never snaps: the press is a free endpoint.
	testing.expect_value(t, send(&r, down(500, 50)), Status.Ok)
	testing.expect(t, !r.ctl.drag.source.has)
	testing.expect_value(t, r.ctl.drag.from, [2]f64{500, 50})
	testing.expect_value(t, send(&r, move(500, 52)), Status.Ok)
	testing.expect(t, !r.ctl.drag.target.has)
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)

	// Select_All selects elements of every scene (not hidden), in byte order, other scene
	// included, although the other scene is neither hit-testable nor snappable.
	controller_set_tool(&r.ctl, .Select)
	testing.expect_value(t, send(&r, down(550, 50)), Status.Ok)
	testing.expect(t, len(controller_selection(&r.ctl)) == 0, "an element of another scene is not hit")
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)
	testing.expect_value(t, send(&r, key(.Select_All)), Status.Ok)
	testing.expect(t, sel_is(&r, "element-one", "element-two", "other", "tie-late"))
}

@(test)
diagram_input_snap_rotated_span_ports :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	// 90 degrees about the center (50, 50) of the 100x100 square: a local offset (dx, dy) maps to
	// (-dy, dx). The ports n, e, s, w sit at local offsets (0,-50), (50,0), (0,50), (-50,0), so
	// they land on world (100,50), (50,100), (0,50) and (50,0).
	if !apply(t, &r, edit.Update_Element{id = "element-one", rot = 90}) {return}
	testing.expect_value(t, controller_set_tool(&r.ctl, .Connect_Straight), Status.Ok)
	Case :: struct {
		at:   [2]f64,
		port: string,
		site: [2]f64,
	}
	cases := [?]Case {
		{{100, 50}, "n", {100, 50}},
		{{50, 100}, "e", {50, 100}},
		{{0, 50}, "s", {0, 50}},
		{{50, 0}, "w", {50, 0}},
		// Near but not on the site: the snap lands on the evaluated site, not the pointer.
		{{50, 95}, "e", {50, 100}},
		{{4, 53}, "s", {0, 50}},
	}
	for c in cases {
		testing.expect_value(t, send(&r, down(c.at.x, c.at.y)), Status.Ok)
		if testing.expect(t, r.ctl.drag.source.has, "snapped") {
			testing.expect_value(t, r.ctl.drag.source.el, "element-one")
			testing.expect_value(t, r.ctl.drag.source.port, c.port)
			testing.expect(t, near2(r.ctl.drag.from, c.site), "snapped to the evaluated site")
		}
		testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)
	}
	// The unrotated east position (100,50) is the north port now, never the east one.
	testing.expect_value(t, send(&r, down(100, 50)), Status.Ok)
	testing.expect(t, r.ctl.drag.source.port != "e")
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)
	// A committed connector keeps the attachments of the rotated ports.
	testing.expect_value(t, send(&r, down(100, 50)), Status.Ok)
	testing.expect_value(t, send(&r, move(200, 50)), Status.Ok)
	testing.expect_value(t, send(&r, up(200, 50)), Status.Ok)
	if testing.expect_value(t, len(doc_of(&r).connectors), 1) {
		from, is_att := doc_of(&r).connectors[0].from.(edit.Attached_Ep)
		testing.expect(t, is_att)
		testing.expect_value(t, from.el, "element-one")
		testing.expect_value(t, from.port, "n")
	}
}

// ---------------------------------------------------------------------------------------
// Selection and move: overlap (z-order) and mixed groups
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_overlapping_elements_use_topmost :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	// "over" (z "c") covers the lower right of element-one (z "a") on x, y in [20, 100].
	if !apply(t, &r, rect_el("over", 20, 20, "c")) {return}
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, send(&r, up(50, 50)), Status.Ok)
	testing.expect(t, sel_is(&r, "over"), "the topmost element wins the overlap")
	// Outside the overlap each element is reachable.
	testing.expect_value(t, send(&r, down(10, 10)), Status.Ok)
	testing.expect_value(t, send(&r, up(10, 10)), Status.Ok)
	testing.expect(t, sel_is(&r, "element-one"))
	testing.expect_value(t, send(&r, down(110, 110)), Status.Ok)
	testing.expect_value(t, send(&r, up(110, 110)), Status.Ok)
	testing.expect(t, sel_is(&r, "over"))
	// Shift adds the topmost element of the overlap, not the one below it, and toggles it off.
	testing.expect_value(t, send(&r, down(10, 10)), Status.Ok)
	testing.expect_value(t, send(&r, up(10, 10)), Status.Ok)
	testing.expect_value(t, send(&r, down(50, 50, true)), Status.Ok)
	testing.expect_value(t, send(&r, up(50, 50, true)), Status.Ok)
	testing.expect(t, sel_is(&r, "element-one", "over"))
	testing.expect_value(t, send(&r, down(50, 50, true)), Status.Ok)
	testing.expect(t, sel_is(&r, "element-one"), "a second shift click removes the topmost")
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
	// A plain press on the overlap moves only the topmost element.
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, send(&r, move(60, 55)), Status.Ok)
	testing.expect_value(t, send(&r, up(60, 55)), Status.Ok)
	testing.expect_value(t, elem(&r, "over").x, f64(30))
	testing.expect_value(t, elem(&r, "over").y, f64(25))
	testing.expect_value(t, elem(&r, "element-one").x, f64(0))
	testing.expect_value(t, elem(&r, "element-one").y, f64(0))
}

@(test)
diagram_input_mixed_group_move_keeps_locked_and_order :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	if !connect_fixture(t, &r) {return}
	// "aaa-late" sorts first by bytes but last in document order (z "c"); element-two is locked.
	if !apply(t, &r, rect_el("aaa-late", 0, 200, "c"), edit.Update_Element{id = "element-two", locked = true}) {return}
	testing.expect_value(t, send(&r, key(.Select_All)), Status.Ok)
	testing.expect(t, sel_is(&r, "aaa-late", "element-one", "element-two"))
	// Shift on the connector adds it to the elements; the zero-motion release ends the gesture.
	testing.expect_value(t, send(&r, down(150, 50, true)), Status.Ok)
	testing.expect_value(t, send(&r, up(150, 50, true)), Status.Ok)
	cid := doc_of(&r).connectors[0].id
	testing.expect_value(t, len(controller_selection(&r.ctl)), 4)
	has_conn := false
	for id in controller_selection(&r.ctl) {
		if id == cid {has_conn = true}
	}
	testing.expect(t, has_conn, "the connector joined the group")
	// A plain press on a selected element keeps the group and targets the unlocked elements in
	// document order.
	g := edit.generation(&r.sess)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Move)
	if testing.expect_value(t, len(r.ctl.drag.ids), 2) {
		testing.expect_value(t, r.ctl.drag.ids[0], "element-one")
		testing.expect_value(t, r.ctl.drag.ids[1], "aaa-late")
	}
	testing.expect_value(t, send(&r, move(70, 80)), Status.Ok)
	testing.expect_value(t, send(&r, up(70, 80)), Status.Ok)
	testing.expect_value(t, edit.generation(&r.sess), g + 1)
	testing.expect_value(t, elem(&r, "element-one").x, f64(20))
	testing.expect_value(t, elem(&r, "element-one").y, f64(30))
	testing.expect_value(t, elem(&r, "aaa-late").x, f64(20))
	testing.expect_value(t, elem(&r, "aaa-late").y, f64(230))
	// The locked element did not move, the connector is intact and the group survived.
	testing.expect_value(t, elem(&r, "element-two").x, f64(200))
	testing.expect_value(t, elem(&r, "element-two").y, f64(0))
	testing.expect_value(t, len(doc_of(&r).connectors), 1)
	testing.expect_value(t, len(controller_selection(&r.ctl)), 4)
	// One undo restores every element.
	testing.expect_value(t, send(&r, key(.Undo)), Status.Ok)
	testing.expect_value(t, elem(&r, "element-one").x, f64(0))
	testing.expect_value(t, elem(&r, "aaa-late").y, f64(200))
	// Flip and delete skip the locked element but process the rest of the group once.
	testing.expect_value(t, send(&r, key(.Flip_H)), Status.Ok)
	testing.expect(t, elem(&r, "element-one").flip_x)
	testing.expect(t, elem(&r, "aaa-late").flip_x)
	testing.expect(t, !elem(&r, "element-two").flip_x)
	testing.expect_value(t, send(&r, key(.Delete)), Status.Ok)
	testing.expect(t, elem(&r, "element-one") == nil)
	testing.expect(t, elem(&r, "aaa-late") == nil)
	testing.expect(t, elem(&r, "element-two") != nil, "the locked element survives")
	testing.expect_value(t, len(doc_of(&r).connectors), 0)
}

// ---------------------------------------------------------------------------------------
// Derived geometry: the sum of a finite position and a finite delta can overflow
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_move_overflow_is_rejected_without_mutation :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	if !apply(t, &r, rect_el("far", 1.0e308, 0, "c")) {return}
	testing.expect_value(t, send(&r, key(.Select_All)), Status.Ok)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Move)
	// A small first sample is accepted: far.x + 20 is finite.
	testing.expect_value(t, send(&r, move(70, 60)), Status.Ok)
	before := snap_take(&r)
	defer snap_free(&before)
	g := edit.generation(&r.sess)
	// 1e308 + (1e308 - 50) overflows to +Inf for "far" although both operands are finite.
	testing.expect_value(t, send(&r, move(1.0e308, 50)), Status.Invalid_Input)
	out: Outcome
	testing.expect_value(t, handle_event(&r.ctl, up(1.0e308, 50), &out, context.allocator), Status.Invalid_Input)
	testing.expect(t, !out.has_batch, "no batch was attempted")
	outcome_destroy(&out)
	after := snap_take(&r)
	defer snap_free(&after)
	testing.expect(t, snap_equal(&before, &after), "a rejected sample or release changed state")
	testing.expect_value(t, edit.generation(&r.sess), g)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Move)
	testing.expect_value(t, r.ctl.drag.cur, [2]f64{20, 10})
	// The gesture is still usable: cancel it, nothing moved.
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)
	testing.expect_value(t, elem(&r, "element-one").x, f64(0))
	testing.expect_value(t, elem(&r, "far").x, 1.0e308)
}

// ---------------------------------------------------------------------------------------
// Labels: a first declared slot that is not "main"
// ---------------------------------------------------------------------------------------

TITLED_SHAPE :: `{"k":"shape","v":1,"id":"test/titled","name":"Titled","category":"test","defaultSize":[160,100],"ports":[{"id":"n","x":"hc","y":0,"dir":16200000},{"id":"e","x":"w","y":"vc","dir":0},{"id":"s","x":"hc","y":"h","dir":5400000},{"id":"w","x":0,"y":"vc","dir":10800000}],"textRect":{"l":0,"t":0,"r":"w","b":"h"},"labelSlots":[{"id":"title","rect":{"l":0,"t":0,"r":"w","b":"vc"}},{"id":"body","rect":{"l":0,"t":"vc","r":"w","b":"h"}}],"pathLst":[{"fill":"norm","stroke":true,"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"lnTo","x":"w","y":0},{"op":"lnTo","x":"w","y":"h"},{"op":"lnTo","x":0,"y":"h"},{"op":"close"}]}]}`

@(test)
diagram_input_label_uses_first_declared_slot :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r, {}, TITLED_SHAPE) {return}
	defer rig_destroy(&r)
	def := dg.catalog_get(cat.view(&r.lib.catalog), "test/titled")
	if !testing.expect(t, def != nil && len(def.label_slots) == 2, "fixture shape") {return}
	testing.expect_value(t, def.label_slots[0].id, "title")
	if !apply(
		t,
		&r,
		edit.Add_Element {
			id     = "titled",
			shape  = "test/titled",
			x      = 0,
			y      = 300,
			w      = 100,
			h      = 100,
			z      = "c",
			labels = []edit.Label_Entry{{key = "body", value = "keep"}, {key = "title", value = "old"}},
		},
	) {return}
	g := edit.generation(&r.sess)
	// The draft opens on the first declared slot and is seeded with its text, not "main".
	testing.expect_value(t, send(&r, Double_Click{pos = {50, 350}}), Status.Ok)
	if !testing.expect(t, r.ctl.draft.active) {return}
	testing.expect_value(t, r.ctl.draft.slot, "title")
	testing.expect_value(t, string(r.ctl.draft.text[:]), "old")
	testing.expect_value(t, send(&r, Text_Input{text = "-new"}), Status.Ok)
	testing.expect_value(t, send(&r, key(.Enter)), Status.Ok)
	testing.expect_value(t, edit.generation(&r.sess), g + 1)
	labels := elem(&r, "titled").labels
	if testing.expect_value(t, len(labels), 2) {
		testing.expect_value(t, labels[0].key, "body")
		testing.expect_value(t, labels[0].value, "keep")
		testing.expect_value(t, labels[1].key, "title")
		testing.expect_value(t, labels[1].value, "old-new")
	}
	// An element with no label for the slot gets the slot key, never "main".
	if !apply(t, &r, edit.Add_Element{id = "blank", shape = "test/titled", x = 300, y = 300, w = 100, h = 100, z = "d"}) {return}
	testing.expect_value(t, send(&r, Double_Click{pos = {350, 350}}), Status.Ok)
	testing.expect_value(t, r.ctl.draft.slot, "title")
	testing.expect_value(t, send(&r, Text_Input{text = "T"}), Status.Ok)
	testing.expect_value(t, send(&r, key(.Enter)), Status.Ok)
	labels = elem(&r, "blank").labels
	if testing.expect_value(t, len(labels), 1) {
		testing.expect_value(t, labels[0].key, "title")
		testing.expect_value(t, labels[0].value, "T")
	}
	testing.expect_value(t, send(&r, key(.Undo)), Status.Ok)
	testing.expect_value(t, len(elem(&r, "blank").labels), 0)
}

// ---------------------------------------------------------------------------------------
// Adjust handle: expected values from the geometry package, not from the controller
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_adjust_handle_independent_expectation :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	if !adjust_fixture(&r) {
		testing.expect(t, false, "adjust fixture")
		return
	}
	testing.expect_value(t, send(&r, down(480, 50)), Status.Ok)
	testing.expect_value(t, send(&r, up(480, 50)), Status.Ok)
	h, hok := adjust_handle_pos(&r)
	if !testing.expect(t, hok, "adjust handle") {return}

	// Expectation: dg.drag_adjust_handle on the pre-edit element, called directly.
	snap := edit.snapshot(&r.sess)
	i := find_geo_element(snap.geo, "rounded")
	if !testing.expect(t, i >= 0) {return}
	el := &snap.geo.elements[i]
	def := dg.catalog_get(snap.catalog, el.shape)
	if !testing.expect(t, def != nil) {return}
	es: dg.Eval_Scratch
	dg.eval_scratch_init(&es, context.allocator)
	defer dg.eval_scratch_destroy(&es)
	at_start: [dynamic]dg.Adj_Entry
	defer delete(at_start)
	want: [dynamic]dg.Adj_Entry
	defer delete(want)
	testing.expect_value(t, dg.drag_adjust_handle(def, el, 0, h.x, h.y, &es, &at_start, context.allocator), dg.Status.Ok)
	testing.expect_value(t, dg.drag_adjust_handle(def, el, 0, h.x + 25, h.y, &es, &want, context.allocator), dg.Status.Ok)
	if !testing.expect(t, len(at_start) == 1 && len(want) == 1) {return}
	// Closed form: the handle sits at x = r = ss * adj / 100000 with ss = min(w, h) = 100, so
	// dragging a handle that sits at the default adj 16667 by +25 gives adj 16667 + 25000.
	// Handle positions are quantized to hundredths, so allow a few units of rounding.
	testing.expect_value(t, at_start[0].name, "adj")
	testing.expect(t, abs(at_start[0].value - 16667) <= 10, "dragging the handle in place reproduces the default")
	testing.expect(t, abs(want[0].value - 41667) <= 10, "plus 25 world units is plus 25000 adj")

	// The controller: preview and commit both equal the direct computation.
	testing.expect_value(t, send(&r, down(h.x, h.y)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Adjust)
	testing.expect_value(t, send(&r, move(h.x + 25, h.y)), Status.Ok)
	if testing.expect_value(t, len(r.ctl.drag.adj), 1) {
		testing.expect_value(t, r.ctl.drag.adj[0].name, want[0].name)
		testing.expect_value(t, r.ctl.drag.adj[0].value, want[0].value)
	}
	fr: Frame
	if testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {
		if testing.expect_value(t, len(fr.overlay.preview_elements), 1) {
			pa := fr.overlay.preview_elements[0].element.adj
			if testing.expect_value(t, len(pa), 1) {
				testing.expect_value(t, pa[0].value, want[0].value)
			}
		}
		frame_destroy(&fr)
	}
	testing.expect_value(t, send(&r, up(h.x + 25, h.y)), Status.Ok)
	got := elem(&r, "rounded").adj
	if testing.expect_value(t, len(got), 1) {
		testing.expect_value(t, got[0].name, want[0].name)
		testing.expect_value(t, got[0].value, want[0].value)
	}
	// The release with a final sample (no preceding move) commits the same value.
	testing.expect_value(t, send(&r, key(.Undo)), Status.Ok)
	testing.expect_value(t, len(elem(&r, "rounded").adj), 0)
	testing.expect_value(t, send(&r, down(480, 50)), Status.Ok)
	testing.expect_value(t, send(&r, up(480, 50)), Status.Ok)
	testing.expect_value(t, send(&r, down(h.x, h.y)), Status.Ok)
	testing.expect_value(t, send(&r, up(h.x + 25, h.y)), Status.Ok)
	got = elem(&r, "rounded").adj
	if testing.expect_value(t, len(got), 1) {
		testing.expect_value(t, got[0].value, want[0].value)
	}
}

// ---------------------------------------------------------------------------------------
// Presenter boundary: teardown with outstanding host-owned frames
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_teardown_with_outstanding_host_frames :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	host := mem.tracking_allocator(&track)

	r: Rig
	if !rig_init(t, &r) {return}
	p: pres.Presenter
	if !testing.expect_value(t, pres.presenter_init(&p, host), pres.Status.Ok) {
		rig_destroy(&r)
		return
	}
	// Two frames from different moments, both outstanding, the second with a live preview.
	fr1, fr2: Frame
	testing.expect_value(t, frame_build(&r.ctl, &fr1, host), Status.Ok)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, send(&r, move(70, 60)), Status.Ok)
	testing.expect_value(t, frame_build(&r.ctl, &fr2, host), Status.Ok)
	src := pres.Source {
		session       = &r.sess,
		catalog       = &r.lib.catalog,
		session_epoch = 1,
		catalog_epoch = 1,
	}
	params := pres.Frame_Params {
		camera           = fr2.camera,
		overlay          = &fr2.overlay,
		overlay_revision = fr2.revision,
	}
	b: pres.Bundle
	testing.expect_value(t, pres.presenter_assemble(&p, src, params, &b), pres.Status.Ok)
	testing.expect(t, len(track.allocation_map) > 0, "the host frames and the presenter are outstanding")

	// The host tears the input, the session and the catalog down first. The frames and the
	// presenter belong to the host and are released afterwards, without touching the dead
	// session, in any order, and exactly once each.
	rig_destroy(&r)
	frame_destroy(&fr2)
	testing.expect_value(t, fr2.revision, u64(0))
	frame_destroy(&fr2)
	frame_destroy(&fr1)
	pres.presenter_destroy(&p)
	testing.expectf(t, len(track.allocation_map) == 0, "%d host blocks leaked", len(track.allocation_map))
	testing.expect_value(t, len(track.bad_free_array), 0)
}
