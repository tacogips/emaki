#+build darwin
#+test
package emaki_diagram_input

import dg "../diagram"
import cat "../diagram_catalog"
import edit "../diagram_edit"
import pres "../diagram_presenter"
import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"

// ---------------------------------------------------------------------------------------
// Fixture: the bundled catalog and two 100x100 flowchart/rect elements at (0,0) and (200,0).
// ---------------------------------------------------------------------------------------

Rig :: struct {
	lib:  cat.Load_Result,
	sess: edit.Session,
	ctl:  Controller,
}

seed_session :: proc(t: ^testing.T, lib: ^cat.Catalog, s: ^edit.Session) -> bool {
	o: edit.Owned_Doc
	if !testing.expect(t, edit.doc_new(&o, "doc", "Document", context.allocator)) {return false}
	defer edit.doc_destroy(&o)
	els := [2]edit.Element {
		{id = "element-one", shape = "flowchart/rect", x = 0, y = 0, w = 100, h = 100, z = "a"},
		{id = "element-two", shape = "flowchart/rect", x = 200, y = 0, w = 100, h = 100, z = "b"},
	}
	o.doc.elements = els[:]
	st := edit.session_init(s, &o.doc, cat.view(lib), context.allocator)
	o.doc.elements = nil // the owned region never owned the stack-resident seed
	return testing.expect_value(t, st, edit.Status.Ok)
}

rig_binding :: proc(r: ^Rig) -> Binding {
	return Binding{session = &r.sess, catalog = &r.lib.catalog, session_epoch = 1, catalog_epoch = 1}
}

// `extra` (optional JSONL) is layered over the bundled catalog, giving a fixture its own shapes.
rig_init :: proc(t: ^testing.T, r: ^Rig, alloc: mem.Allocator = {}, extra := "") -> bool {
	if extra == "" {
		if !testing.expect(t, cat.load_builtin(&r.lib, context.allocator)) {return false}
	} else {
		base: cat.Load_Result
		if !testing.expect(t, cat.load_builtin(&base, context.allocator)) {return false}
		ok := cat.load_jsonl(&base.catalog, extra, &r.lib, context.allocator)
		cat.load_result_destroy(&base)
		if !testing.expect(t, ok, "extra catalog rows") {return false}
	}
	if !seed_session(t, &r.lib.catalog, &r.sess) {
		cat.load_result_destroy(&r.lib)
		return false
	}
	a := alloc if alloc.procedure != nil else context.allocator
	if !testing.expect_value(t, controller_init(&r.ctl, a), Status.Ok) {return false}
	r.ctl.editable = true
	return testing.expect_value(t, controller_bind(&r.ctl, rig_binding(r)), Status.Ok)
}

rig_destroy :: proc(r: ^Rig) {
	controller_detach(&r.ctl)
	controller_destroy(&r.ctl)
	edit.session_destroy(&r.sess)
	cat.load_result_destroy(&r.lib)
}

send :: proc(r: ^Rig, ev: Event) -> Status {
	out: Outcome
	defer outcome_destroy(&out)
	return handle_event(&r.ctl, ev, &out, context.allocator)
}

doc_of :: proc(r: ^Rig) -> ^edit.Doc {
	return edit.snapshot(&r.sess).doc
}

elem :: proc(r: ^Rig, id: string) -> ^edit.Element {
	d := doc_of(r)
	for i in 0 ..< len(d.elements) {
		if d.elements[i].id == id {return &d.elements[i]}
	}
	return nil
}

down :: proc(x, y: f64, shift := false) -> Event {
	return Pointer_Down{pos = {x, y}, button = .Left, shift = shift}
}

move :: proc(x, y: f64, shift := false) -> Event {
	return Pointer_Move{pos = {x, y}, shift = shift}
}

up :: proc(x, y: f64, shift := false) -> Event {
	return Pointer_Up{button = .Left, pos = [2]f64{x, y}, shift = shift}
}

key :: proc(c: Command) -> Event {
	return Key_Event{cmd = c}
}

sel_is :: proc(r: ^Rig, ids: ..string) -> bool {
	s := controller_selection(&r.ctl)
	if len(s) != len(ids) {return false}
	for id, i in ids {
		if s[i] != id {return false}
	}
	return true
}

// ---------------------------------------------------------------------------------------
// diagram_canvas_input_camera_and_read_only_move
// ---------------------------------------------------------------------------------------

@(test)
diagram_canvas_input_camera_and_read_only_move :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	g0 := edit.generation(&r.sess)
	out: Outcome
	defer outcome_destroy(&out)

	testing.expect_value(t, handle_event(&r.ctl, Wheel{pos = {3, 4}, delta = {1, 2}}, &out, context.allocator), Status.Ok)
	testing.expect_value(t, out.kind, Outcome_Kind.Camera)
	testing.expect_value(t, r.ctl.camera.pan_x, i64(100))
	testing.expect_value(t, r.ctl.camera.pan_y, i64(200))

	wx0, wy0 := dg.camera_screen_to_world_f64(r.ctl.camera, 3, 4)
	testing.expect_value(t, handle_event(&r.ctl, Wheel{pos = {3, 4}, delta = {1, 2}, zoom = true}, &out, context.allocator), Status.Ok)
	testing.expect_value(t, r.ctl.camera.zoom, u32(9802))
	wx1, wy1 := dg.camera_screen_to_world_f64(r.ctl.camera, 3, 4)
	testing.expect(t, abs(wx1 - wx0) < 0.05 && abs(wy1 - wy0) < 0.05, "zoom keeps the anchor")

	z0 := dg.camera_zoom_f64(r.ctl.camera)
	testing.expect_value(t, handle_event(&r.ctl, Pinch{pos = {3, 4}, delta = 0.1}, &out, context.allocator), Status.Ok)
	want := u32(math.round(z0 * math.exp(f64(0.1)) * 10000))
	testing.expect_value(t, r.ctl.camera.zoom, want)

	// Invalid numbers and nonpositive zoom change nothing.
	cam := r.ctl.camera
	nan := transmute(f64)u64(0x7FF8000000000000)
	testing.expect_value(t, handle_event(&r.ctl, Wheel{pos = {nan, 1}, delta = {1, 1}}, &out, context.allocator), Status.Invalid_Input)
	testing.expect_value(t, handle_event(&r.ctl, Wheel{pos = {1, 1}, delta = {0, 1e3}, zoom = true}, &out, context.allocator), Status.Ok)
	testing.expect_value(t, r.ctl.camera.zoom, u32(dg.MIN_ZOOM))
	r.ctl.camera = cam
	testing.expect_value(t, handle_event(&r.ctl, Wheel{pos = {1, 1}, delta = {0, -1e9}, zoom = true}, &out, context.allocator), Status.Invalid_Input)
	testing.expect_value(t, r.ctl.camera, cam)

	// Read-only release clears the move without history.
	controller_set_camera(&r.ctl, dg.camera_default())
	controller_set_editable(&r.ctl, false)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Move)
	testing.expect_value(t, send(&r, move(70, 60)), Status.Ok)
	testing.expect_value(t, handle_event(&r.ctl, up(70, 60), &out, context.allocator), Status.Ok)
	testing.expect(t, !out.has_batch)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
	testing.expect_value(t, edit.generation(&r.sess), g0)
	testing.expect_value(t, r.sess.undo_len, 0)
	testing.expect_value(t, elem(&r, "element-one").x, f64(0))
	testing.expect_value(t, send(&r, key(.Undo)), Status.Read_Only)
}

@(test)
diagram_input_pan_space_fit_and_toolbar_zoom :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	controller_set_viewport(&r.ctl, {800, 600})
	// Middle drag pans by the screen displacement divided by zoom.
	testing.expect_value(t, send(&r, Pointer_Down{pos = {100, 100}, button = .Middle}), Status.Ok)
	testing.expect_value(t, send(&r, move(90, 70)), Status.Ok)
	testing.expect_value(t, r.ctl.camera.pan_x, i64(1000))
	testing.expect_value(t, r.ctl.camera.pan_y, i64(3000))
	testing.expect_value(t, send(&r, Pointer_Up{button = .Middle}), Status.Ok)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
	// Held Space wins over the tool.
	controller_set_camera(&r.ctl, dg.camera_default())
	testing.expect_value(t, send(&r, key(.Space_Down)), Status.Ok)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Pan)
	testing.expect(t, sel_is(&r))
	testing.expect_value(t, send(&r, Pointer_Up{button = .Left, pos = [2]f64{40, 50}}), Status.Ok)
	testing.expect_value(t, r.ctl.camera.pan_x, i64(1000))
	testing.expect_value(t, send(&r, key(.Focus_Lost)), Status.Ok)
	testing.expect(t, !r.ctl.space_held)
	// Toolbar zoom anchors at the viewport center; fit uses content bounds and margin 24.
	controller_set_camera(&r.ctl, dg.camera_default())
	testing.expect_value(t, send(&r, key(.Zoom_In)), Status.Ok)
	testing.expect_value(t, r.ctl.camera.zoom, u32(12500))
	testing.expect_value(t, send(&r, key(.Zoom_Out)), Status.Ok)
	testing.expect_value(t, r.ctl.camera.zoom, u32(10000))
	testing.expect_value(t, send(&r, key(.Fit)), Status.Ok)
	want := dg.camera_fit_to_bounds(dg.Fp_Rect{0, 0, 30000, 10000}, 80000, 60000, 2400)
	testing.expect_value(t, r.ctl.camera, want)
	// A pan never touches the document, history or generation.
	testing.expect_value(t, edit.generation(&r.sess), u64(1))
}

// ---------------------------------------------------------------------------------------
// diagram_canvas_input_selection_move_and_undo
// ---------------------------------------------------------------------------------------

@(test)
diagram_canvas_input_selection_move_and_undo :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	out: Outcome
	defer outcome_destroy(&out)

	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect(t, sel_is(&r, "element-one"))
	testing.expect_value(t, send(&r, move(70, 60)), Status.Ok)
	// The preview moves, the committed item does not.
	fr: Frame
	if !testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {return}
	if testing.expect_value(t, len(fr.overlay.preview_elements), 1) {
		testing.expect_value(t, fr.overlay.preview_elements[0].element.x, f64(20))
		testing.expect_value(t, fr.overlay.preview_elements[0].id, "element-one")
	}
	frame_destroy(&fr)
	testing.expect_value(t, elem(&r, "element-one").x, f64(0))

	g0 := edit.generation(&r.sess)
	testing.expect_value(t, handle_event(&r.ctl, up(70, 60), &out, context.allocator), Status.Ok)
	testing.expect(t, out.has_batch && out.batch.ok)
	testing.expect_value(t, out.kind, Outcome_Kind.Batch)
	testing.expect_value(t, elem(&r, "element-one").x, f64(20))
	testing.expect_value(t, elem(&r, "element-one").y, f64(10))
	testing.expect_value(t, edit.generation(&r.sess), g0 + 1)
	testing.expect_value(t, r.sess.undo_len, 1)
	testing.expect(t, sel_is(&r, "element-one"))
	outcome_destroy(&out)

	testing.expect_value(t, handle_event(&r.ctl, key(.Undo), &out, context.allocator), Status.Ok)
	testing.expect(t, out.history.changed && out.history.can_redo)
	testing.expect_value(t, elem(&r, "element-one").x, f64(0))
	testing.expect_value(t, edit.generation(&r.sess), g0 + 2)

	// Shift toggles: counts 2 then 1, and the removing press starts no drag.
	testing.expect_value(t, send(&r, down(250, 50, true)), Status.Ok)
	testing.expect_value(t, len(controller_selection(&r.ctl)), 2)
	testing.expect_value(t, send(&r, down(250, 50, true)), Status.Ok)
	testing.expect_value(t, len(controller_selection(&r.ctl)), 1)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)

	// Marquee (150,-30) to (320,120) selects the second element.
	testing.expect_value(t, send(&r, down(150, -30)), Status.Ok)
	testing.expect(t, sel_is(&r))
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Marquee)
	testing.expect_value(t, send(&r, move(320, 120)), Status.Ok)
	testing.expect_value(t, send(&r, Pointer_Up{button = .Left}), Status.Ok) // bare up uses the last sample
	testing.expect(t, sel_is(&r, "element-two"))

	// Reversed and additive marquee.
	testing.expect_value(t, send(&r, down(-20, 120, true)), Status.Ok)
	testing.expect_value(t, send(&r, up(50, -30, true)), Status.Ok)
	testing.expect(t, sel_is(&r, "element-one", "element-two"))
	// Zero motion ends without an edit.
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	g1 := edit.generation(&r.sess)
	testing.expect_value(t, send(&r, up(50, 50)), Status.Ok)
	testing.expect_value(t, edit.generation(&r.sess), g1)
	// Select all.
	testing.expect_value(t, send(&r, key(.Select_All)), Status.Ok)
	testing.expect(t, sel_is(&r, "element-one", "element-two"))
}

// ---------------------------------------------------------------------------------------
// diagram_canvas_input_resize_rotate_flip_and_label
// ---------------------------------------------------------------------------------------

@(test)
diagram_canvas_input_resize_rotate_flip_and_label :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)

	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, send(&r, up(50, 50)), Status.Ok)
	testing.expect(t, sel_is(&r, "element-one"))
	// SE (100,100) to (130,120).
	testing.expect_value(t, send(&r, down(100, 100)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Resize)
	testing.expect_value(t, send(&r, move(130, 120)), Status.Ok)
	testing.expect_value(t, send(&r, up(130, 120)), Status.Ok)
	testing.expect_value(t, elem(&r, "element-one").w, f64(130))
	testing.expect_value(t, elem(&r, "element-one").h, f64(120))
	testing.expect_value(t, elem(&r, "element-one").x, f64(0))

	// Rotation handle, Shift snaps to 15 degrees.
	snap := edit.snapshot(&r.sess)
	handles := dg.selection_handles_world(&snap.geo.elements[0], 1.0)
	testing.expect_value(t, send(&r, down(handles.rotate.x, handles.rotate.y)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Rotate)
	testing.expect_value(t, send(&r, move(170, 60, true)), Status.Ok)
	testing.expect_value(t, send(&r, up(170, 60, true)), Status.Ok)
	rot := elem(&r, "element-one").rot
	testing.expect_value(t, math.mod(rot, 15.0), f64(0))
	testing.expect_value(t, rot, f64(90))

	// Flip both axes.
	testing.expect_value(t, send(&r, key(.Flip_H)), Status.Ok)
	testing.expect(t, elem(&r, "element-one").flip_x)
	testing.expect_value(t, send(&r, key(.Flip_V)), Status.Ok)
	testing.expect(t, elem(&r, "element-one").flip_y)
	testing.expect_value(t, r.sess.undo_len, 4)

	// Label draft on the element center: first slot or main, empty text seeded.
	e := elem(&r, "element-one")
	cx := e.x + e.w / 2
	cy := e.y + e.h / 2
	testing.expect_value(t, send(&r, Double_Click{pos = {cx, cy}}), Status.Ok)
	testing.expect(t, r.ctl.draft.active)
	testing.expect_value(t, r.ctl.draft.id, "element-one")
	testing.expect_value(t, r.ctl.draft.slot, "main")
	// Command keys are suppressed while the draft is open.
	g := edit.generation(&r.sess)
	testing.expect_value(t, send(&r, key(.Delete)), Status.Ok)
	testing.expect_value(t, send(&r, key(.Undo)), Status.Ok)
	testing.expect_value(t, edit.generation(&r.sess), g)
	testing.expect_value(t, send(&r, Text_Input{text = "Hello"}), Status.Ok)
	fr: Frame
	if !testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {return}
	if label, has := fr.overlay.editing_label.?; testing.expect(t, has) {
		testing.expect_value(t, label.text, "Hello")
	}
	frame_destroy(&fr)
	testing.expect_value(t, send(&r, key(.Enter)), Status.Ok)
	testing.expect(t, !r.ctl.draft.active)
	e = elem(&r, "element-one")
	found := false
	for l in e.labels {
		if l.key == "main" && l.value == "Hello" {found = true}
	}
	testing.expect(t, found)
	testing.expect_value(t, edit.generation(&r.sess), g + 1)
}

@(test)
diagram_input_rotated_handle_fixture :: proc(t: ^testing.T) {
	// render.rs fixture: a 100x40 element at zoom 2 has NW (0,0) and rotation site (50,-12).
	el := dg.Element {
		id = "e",
		shape = "flowchart/rect",
		w = 100,
		h = 40,
	}
	h := dg.selection_handles_world(&el, 2.0)
	testing.expect_value(t, h.resize[0], [2]f64{0, 0})
	testing.expect_value(t, h.rotate, [2]f64{50, -12})
	el.rot = 90
	h = dg.selection_handles_world(&el, 2.0)
	testing.expect(t, abs(h.rotate.x - 82) < 1e-9 && abs(h.rotate.y - 20) < 1e-9)
}

@(test)
diagram_input_resize_math :: proc(t: ^testing.T) {
	orig := [5]f64{0, 0, 100, 100, 0}
	// Each edge, crossing clamps one world unit from the opposite edge.
	rc, ok := resize_rect(orig, .E, {40, 50}, false)
	testing.expect(t, ok)
	testing.expect_value(t, rc, [4]f64{0, 0, 40, 100})
	rc, ok = resize_rect(orig, .E, {-30, 50}, false)
	testing.expect_value(t, rc[2], f64(1))
	rc, ok = resize_rect(orig, .Nw, {20, 30}, false)
	testing.expect_value(t, rc, [4]f64{20, 30, 80, 70})
	// Shift restores the original aspect ratio by expanding bottom or right.
	rc, ok = resize_rect(orig, .Se, {150, 120}, true)
	testing.expect_value(t, rc[2] / rc[3], f64(1))
	// A rotated element resizes in its own frame about the original center.
	rc, ok = resize_rect([5]f64{0, 0, 100, 50, 90}, .E, {50, 75}, false)
	testing.expect(t, ok)
	testing.expect(t, abs(rc[2] - 100) < 1e-9)
	// Degenerate ratio is rejected rather than producing nonfinite geometry.
	_, ok = resize_rect([5]f64{0, 0, 10, 0, 0}, .Se, {5, 5}, true)
	testing.expect(t, !ok)
}

// ---------------------------------------------------------------------------------------
// diagram_canvas_input_insert_and_connect_ports
// ---------------------------------------------------------------------------------------

@(test)
diagram_canvas_input_insert_and_connect_ports :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)

	testing.expect_value(t, controller_set_tool(&r.ctl, .Insert, "flowchart/rect"), Status.Ok)
	testing.expect_value(t, send(&r, down(400, 20)), Status.Ok)
	testing.expect_value(t, send(&r, up(400, 20)), Status.Ok)
	testing.expect_value(t, len(doc_of(&r).elements), 3)
	// Default size substitutes for each extent below one independently.
	third := doc_of(&r).elements[2]
	testing.expect_value(t, third.w, f64(160))
	testing.expect_value(t, third.h, f64(100))
	testing.expect_value(t, third.x, f64(400))
	// Read-only (600,20) adds none.
	controller_set_editable(&r.ctl, false)
	testing.expect_value(t, send(&r, down(600, 20)), Status.Ok)
	testing.expect_value(t, send(&r, up(600, 20)), Status.Ok)
	testing.expect_value(t, len(doc_of(&r).elements), 3)
	controller_set_editable(&r.ctl, true)
	// A reverse drag with one dimension below one keeps the larger.
	testing.expect_value(t, send(&r, down(700, 100)), Status.Ok)
	testing.expect_value(t, send(&r, up(650, 100)), Status.Ok)
	fourth := doc_of(&r).elements[3]
	testing.expect_value(t, fourth.x, f64(650))
	testing.expect_value(t, fourth.w, f64(50))
	testing.expect_value(t, fourth.h, f64(100))
	// Unknown shape adds nothing.
	testing.expect_value(t, controller_set_tool(&r.ctl, .Insert, "missing/shape"), Status.Ok)
	g := edit.generation(&r.sess)
	testing.expect_value(t, send(&r, down(900, 0)), Status.Ok)
	testing.expect_value(t, send(&r, up(950, 50)), Status.Ok)
	testing.expect_value(t, edit.generation(&r.sess), g)

	// Orthogonal connection (100,50) to (200,50) attaches both ends.
	testing.expect_value(t, controller_set_tool(&r.ctl, .Connect_Orthogonal), Status.Ok)
	testing.expect_value(t, send(&r, down(100, 50)), Status.Ok)
	testing.expect_value(t, send(&r, move(200, 50)), Status.Ok)
	fr: Frame
	if !testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {return}
	if pc, has := fr.overlay.preview_connector.?; testing.expect(t, has) {
		testing.expect_value(t, pc.routing, dg.Routing_Kind.Orthogonal)
		testing.expect_value(t, pc.to, [2]f64{200, 50})
	}
	if hp, has := fr.overlay.hovered_port.?; testing.expect(t, has) {
		testing.expect_value(t, hp.element, "element-two")
		testing.expect_value(t, hp.port, "w")
	}
	frame_destroy(&fr)
	testing.expect_value(t, send(&r, up(200, 50)), Status.Ok)
	d := doc_of(&r)
	if !testing.expect_value(t, len(d.connectors), 1) {return}
	from, fok := d.connectors[0].from.(edit.Attached_Ep)
	to, tok := d.connectors[0].to.(edit.Attached_Ep)
	testing.expect(t, fok && tok)
	testing.expect_value(t, from.el, "element-one")
	testing.expect_value(t, from.port, "e")
	testing.expect_value(t, to.el, "element-two")
	testing.expect_value(t, to.port, "w")
	testing.expect_value(t, d.connectors[0].routing, dg.Routing_Kind.Orthogonal)

	// Free and mixed ends; leaving a port clears the hover.
	testing.expect_value(t, controller_set_tool(&r.ctl, .Connect_Straight), Status.Ok)
	testing.expect_value(t, send(&r, down(120, 300)), Status.Ok)
	testing.expect_value(t, send(&r, move(200, 50)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.target.has, true)
	testing.expect_value(t, send(&r, move(400, 400)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.target.has, false)
	testing.expect_value(t, send(&r, move(200, 50)), Status.Ok)
	testing.expect_value(t, send(&r, up(200, 50)), Status.Ok)
	d = doc_of(&r)
	if !testing.expect_value(t, len(d.connectors), 2) {return}
	_, free_from := d.connectors[1].from.(edit.Free_Ep)
	testing.expect(t, free_from)
	_, att_to := d.connectors[1].to.(edit.Attached_Ep)
	testing.expect(t, att_to)
	// One undo removes the whole step.
	testing.expect_value(t, send(&r, key(.Undo)), Status.Ok)
	testing.expect_value(t, len(doc_of(&r).connectors), 1)
}

@(test)
diagram_input_snap_boundary_and_hidden :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	testing.expect_value(t, controller_set_tool(&r.ctl, .Connect_Straight), Status.Ok)
	// Inclusive 12 / zoom radius: the port (100,50) is 12 away from (112,50), not from (112.5,50).
	testing.expect_value(t, send(&r, down(112, 50)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.source.has, true)
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)
	testing.expect_value(t, send(&r, down(112.5, 50)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.source.has, false)
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)
	// A hidden element offers no port.
	res: edit.Batch_Result
	edit.apply_batch(&r.sess, []edit.Reducer_Op{edit.Update_Element{id = "element-one", hidden = true}}, &res, context.allocator)
	edit.batch_result_destroy(&res)
	testing.expect_value(t, controller_sync(&r.ctl), Status.Ok)
	testing.expect_value(t, send(&r, down(100, 50)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.source.has, false)
}

// ---------------------------------------------------------------------------------------
// diagram_canvas_input_adjust_handle
// ---------------------------------------------------------------------------------------

@(test)
diagram_canvas_input_adjust_handle :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	res: edit.Batch_Result
	edit.apply_batch(
		&r.sess,
		[]edit.Reducer_Op{edit.Add_Element{id = "rounded", shape = "flowchart/rounded-rect", x = 400, y = 0, w = 160, h = 100}},
		&res,
		context.allocator,
	)
	ok := res.ok
	edit.batch_result_destroy(&res)
	if !testing.expect(t, ok) {return}
	testing.expect_value(t, controller_sync(&r.ctl), Status.Ok)
	testing.expect_value(t, send(&r, down(480, 50)), Status.Ok)
	testing.expect_value(t, send(&r, up(480, 50)), Status.Ok)
	testing.expect(t, sel_is(&r, "rounded"))

	snap := edit.snapshot(&r.sess)
	i := find_geo_element(snap.geo, "rounded")
	if !testing.expect(t, i >= 0) {return}
	el := &snap.geo.elements[i]
	def := dg.catalog_get(snap.catalog, el.shape)
	es: dg.Eval_Scratch
	dg.eval_scratch_init(&es, context.allocator)
	defer dg.eval_scratch_destroy(&es)
	shape: dg.Evaluated_Shape
	if !testing.expect_value(t, dg.evaluate_shape(def, el, &es, &shape, context.allocator), dg.Status.Ok) {return}
	defer dg.evaluated_shape_destroy(&shape)
	if !testing.expect(t, len(shape.handles) > 0) {return}
	h := shape.handles[0]

	// The adjustment handle wins over resize and rotation handles.
	testing.expect_value(t, send(&r, down(h.world_x, h.world_y)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Adjust)
	// No movement means no edit (a bare release uses the last sample, which is none).
	g := edit.generation(&r.sess)
	testing.expect_value(t, send(&r, Pointer_Up{button = .Left}), Status.Ok)
	testing.expect_value(t, edit.generation(&r.sess), g)

	testing.expect_value(t, send(&r, down(h.world_x, h.world_y)), Status.Ok)
	testing.expect_value(t, send(&r, move(h.world_x + 25, h.world_y)), Status.Ok)
	fr: Frame
	if !testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {return}
	preview_adj: []dg.Adj_Entry
	if testing.expect_value(t, len(fr.overlay.preview_elements), 1) {
		preview_adj = fr.overlay.preview_elements[0].element.adj
	}
	testing.expect(t, len(preview_adj) > 0)
	// The preview borrows controller memory: copy names before the commit releases them.
	want := make([]dg.Adj_Entry, len(preview_adj), context.temp_allocator)
	for k in 0 ..< len(preview_adj) {
		want[k] = dg.Adj_Entry {
			name  = strings.clone(preview_adj[k].name, context.temp_allocator),
			value = preview_adj[k].value,
		}
	}
	frame_destroy(&fr)
	testing.expect_value(t, send(&r, up(h.world_x + 25, h.world_y)), Status.Ok)
	got := elem(&r, "rounded").adj
	if testing.expect_value(t, len(got), len(want)) {
		for k in 0 ..< len(got) {
			testing.expect_value(t, got[k].name, want[k].name)
			testing.expect_value(t, got[k].value, want[k].value)
		}
	}
	testing.expect_value(t, send(&r, key(.Undo)), Status.Ok)
	testing.expect_value(t, len(elem(&r, "rounded").adj), 0)
}

// ---------------------------------------------------------------------------------------
// Labels, delete and history
// ---------------------------------------------------------------------------------------

connect_fixture :: proc(t: ^testing.T, r: ^Rig) -> bool {
	if !testing.expect_value(t, controller_set_tool(&r.ctl, .Connect_Straight), Status.Ok) {return false}
	send(r, down(100, 50))
	send(r, move(200, 50))
	ok := send(r, up(200, 50)) == .Ok
	controller_set_tool(&r.ctl, .Select)
	return testing.expect(t, ok && len(doc_of(r).connectors) == 1)
}

@(test)
diagram_input_connector_label_delete_and_history :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	if !connect_fixture(t, &r) {return}

	// Connector label: multibyte backspace removes one scalar; empty text is written.
	testing.expect_value(t, send(&r, Double_Click{pos = {150, 50}}), Status.Ok)
	if !testing.expect(t, r.ctl.draft.active && r.ctl.draft.is_connector) {return}
	send(&r, Text_Input{text = "a"})
	send(&r, Text_Input{text = "é"})
	send(&r, Text_Input{text = "é"})
	send(&r, key(.Backspace))
	testing.expect_value(t, string(r.ctl.draft.text[:]), "aé")
	testing.expect_value(t, send(&r, key(.Enter)), Status.Ok)
	label, has := doc_of(&r).connectors[0].label.?
	testing.expect(t, has)
	testing.expect_value(t, label, "aé")
	// Escape discards; a later Enter cannot commit it.
	g := edit.generation(&r.sess)
	testing.expect_value(t, send(&r, Double_Click{pos = {150, 50}}), Status.Ok)
	send(&r, Text_Input{text = "zz"})
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)
	testing.expect_value(t, send(&r, key(.Enter)), Status.Ok)
	testing.expect_value(t, edit.generation(&r.sess), g)
	// Empty text is a real edit.
	testing.expect_value(t, send(&r, Double_Click{pos = {150, 50}}), Status.Ok)
	send(&r, key(.Backspace))
	send(&r, key(.Backspace))
	testing.expect_value(t, send(&r, key(.Enter)), Status.Ok)
	label, has = doc_of(&r).connectors[0].label.?
	testing.expect(t, has && label == "")
	testing.expect_value(t, edit.generation(&r.sess), g + 1)

	// Mixed deletion succeeds once: elements cascade to the incident connector.
	testing.expect_value(t, send(&r, key(.Select_All)), Status.Ok)
	g = edit.generation(&r.sess)
	un := r.sess.undo_len
	testing.expect_value(t, send(&r, key(.Delete)), Status.Ok)
	testing.expect_value(t, len(doc_of(&r).elements), 0)
	testing.expect_value(t, len(doc_of(&r).connectors), 0)
	testing.expect_value(t, edit.generation(&r.sess), g + 1)
	testing.expect_value(t, r.sess.undo_len, un + 1)
	testing.expect(t, sel_is(&r))
	// Undo, redo, branch and unavailable history.
	testing.expect_value(t, send(&r, key(.Undo)), Status.Ok)
	testing.expect_value(t, len(doc_of(&r).elements), 2)
	testing.expect_value(t, len(doc_of(&r).connectors), 1)
	testing.expect_value(t, r.sess.redo_len, 1)
	testing.expect_value(t, send(&r, key(.Redo)), Status.Ok)
	testing.expect_value(t, len(doc_of(&r).elements), 0)
	g = edit.generation(&r.sess)
	testing.expect_value(t, send(&r, key(.Redo)), Status.Ok) // unavailable: nothing changes
	testing.expect_value(t, edit.generation(&r.sess), g)
	testing.expect_value(t, send(&r, key(.Undo)), Status.Ok)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, send(&r, up(60, 50)), Status.Ok) // branch clears redo
	testing.expect_value(t, r.sess.redo_len, 0)
}

@(test)
diagram_input_locked_and_slot_labels :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	res: edit.Batch_Result
	edit.apply_batch(
		&r.sess,
		[]edit.Reducer_Op {
			edit.Update_Element{id = "element-two", locked = true},
			edit.Update_Element{id = "element-one", labels = []edit.Label_Entry{{key = "alt", value = "keep"}}},
		},
		&res,
		context.allocator,
	)
	edit.batch_result_destroy(&res)
	controller_sync(&r.ctl)
	// Locked elements open no draft, are selectable and are not moved.
	testing.expect_value(t, send(&r, Double_Click{pos = {250, 50}}), Status.Ok)
	testing.expect(t, !r.ctl.draft.active)
	testing.expect_value(t, send(&r, down(250, 50)), Status.Ok)
	testing.expect(t, sel_is(&r, "element-two"))
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
	g := edit.generation(&r.sess)
	testing.expect_value(t, send(&r, key(.Flip_H)), Status.Ok)
	testing.expect_value(t, send(&r, key(.Delete)), Status.Ok)
	testing.expect_value(t, edit.generation(&r.sess), g)
	// A label edit preserves sibling slots.
	testing.expect_value(t, send(&r, Double_Click{pos = {50, 50}}), Status.Ok)
	send(&r, Text_Input{text = "x"})
	testing.expect_value(t, send(&r, key(.Enter)), Status.Ok)
	labels := elem(&r, "element-one").labels
	testing.expect_value(t, len(labels), 2)
	testing.expect_value(t, labels[0].key, "alt")
	testing.expect_value(t, labels[0].value, "keep")
	testing.expect_value(t, labels[1].key, "main")
	testing.expect_value(t, labels[1].value, "x")
}

// ---------------------------------------------------------------------------------------
// Stale or canceled work
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_cancel_and_stale :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	g := edit.generation(&r.sess)

	// Escape: selection stays, preview is dropped, a later release cannot commit.
	send(&r, down(50, 50))
	send(&r, move(90, 90))
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)
	testing.expect(t, sel_is(&r, "element-one"))
	testing.expect_value(t, send(&r, up(90, 90)), Status.Ok)
	testing.expect_value(t, edit.generation(&r.sess), g)
	// Outside release, focus loss and tool switch cancel; so does losing editability.
	send(&r, down(50, 50))
	send(&r, move(90, 90))
	testing.expect_value(t, send(&r, Pointer_Exit{button = .Left}), Status.Ok)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
	send(&r, down(50, 50))
	send(&r, key(.Focus_Lost))
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
	send(&r, down(50, 50))
	controller_set_tool(&r.ctl, .Select)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
	send(&r, down(50, 50))
	controller_set_editable(&r.ctl, false)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
	controller_set_editable(&r.ctl, true)

	// An older release token after a new press is rejected and does not clear the new drag.
	send(&r, down(50, 50))
	old := controller_token(&r.ctl)
	send(&r, down(250, 50))
	testing.expect_value(t, send(&r, Pointer_Up{button = .Left, pos = [2]f64{260, 50}, token = old}), Status.Stale)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Move)
	testing.expect_value(t, edit.generation(&r.sess), g)
	send(&r, Pointer_Exit{button = .Left})

	// An external edit invalidates the gesture even though the element ID survives.
	send(&r, down(50, 50))
	send(&r, move(70, 60))
	res: edit.Batch_Result
	edit.apply_batch(&r.sess, []edit.Reducer_Op{edit.Move_Elements{ids = []string{"element-two"}, dx = 5}}, &res, context.allocator)
	edit.batch_result_destroy(&res)
	g2 := edit.generation(&r.sess)
	// No eager sync: the release itself reports the stale completion and commits nothing.
	testing.expect_value(t, send(&r, up(70, 60)), Status.Stale)
	testing.expect_value(t, edit.generation(&r.sess), g2)
	testing.expect_value(t, elem(&r, "element-one").x, f64(0))
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
	// An external undo drops previews at the next overlay build.
	send(&r, down(50, 50))
	send(&r, move(70, 60))
	edit.undo(&r.sess)
	fr: Frame
	if testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {
		testing.expect_value(t, len(fr.overlay.preview_elements), 0)
	}
	frame_destroy(&fr)
	// A stale draft cannot commit.
	send(&r, Double_Click{pos = {50, 50}})
	testing.expect(t, r.ctl.draft.active)
	edit.redo(&r.sess)
	testing.expect_value(t, send(&r, key(.Enter)), Status.Stale)
	testing.expect(t, !r.ctl.draft.active)
}

@(test)
diagram_input_session_swap_and_detach :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	send(&r, down(50, 50))
	send(&r, up(50, 50))
	testing.expect(t, sel_is(&r, "element-one"))
	controller_set_tool(&r.ctl, .Connect_Straight)
	send(&r, key(.Space_Down))
	send(&r, down(10, 10))

	// Replace the session at the same address with the same IDs at generation 1.
	controller_detach(&r.ctl)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Not_Bound) // queued event after detach
	edit.session_destroy(&r.sess)
	if !seed_session(t, &r.lib.catalog, &r.sess) {return}
	b := rig_binding(&r)
	b.session_epoch = 2
	testing.expect_value(t, controller_bind(&r.ctl, b), Status.Ok)
	testing.expect(t, sel_is(&r))
	testing.expect_value(t, r.ctl.tool, Tool_Kind.Select)
	testing.expect(t, !r.ctl.space_held)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
	// A failed replacement keeps the old binding usable.
	bad := b
	bad.session_epoch = 3
	bad.catalog = nil
	testing.expect_value(t, controller_bind(&r.ctl, bad), Status.Invalid_Binding)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect(t, sel_is(&r, "element-one"))
	// Same session, same epoch, different address is not a swap.
	other := b
	other.session = nil
	testing.expect_value(t, controller_bind(&r.ctl, other), Status.Invalid_Binding)
	// A new session epoch at the same address resets selection even at the same generation.
	b.session_epoch = 4
	testing.expect_value(t, controller_bind(&r.ctl, b), Status.Ok)
	testing.expect(t, sel_is(&r))
}

@(test)
diagram_input_catalog_reload_invalidates :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	send(&r, down(50, 50))
	send(&r, move(70, 60))
	lib2: cat.Load_Result
	if !testing.expect(t, cat.load_builtin(&lib2, context.allocator)) {return}
	defer cat.load_result_destroy(&lib2)
	cr: edit.Catalog_Result
	edit.replace_catalog(&r.sess, cat.view(&lib2.catalog), &cr, context.allocator)
	ok := cr.status == .Ok
	edit.catalog_result_destroy(&cr)
	if !testing.expect(t, ok) {return}
	// The controller still holds the old catalog until the host rebinds.
	b := rig_binding(&r)
	b.catalog = &lib2.catalog
	b.catalog_epoch = 2
	testing.expect_value(t, controller_bind(&r.ctl, b), Status.Ok)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
	testing.expect(t, sel_is(&r, "element-one")) // exact ID survives
	// A mismatched catalog is refused and the binding stays usable.
	b2 := b
	b2.catalog = &r.lib.catalog
	b2.catalog_epoch = 3
	testing.expect_value(t, controller_bind(&r.ctl, b2), Status.Invalid_Binding)
	testing.expect_value(t, send(&r, down(250, 50)), Status.Ok)
	// Rebind to the original catalog before teardown order matters: drop the controller first.
	controller_detach(&r.ctl)
	cr2: edit.Catalog_Result
	edit.replace_catalog(&r.sess, cat.view(&r.lib.catalog), &cr2, context.allocator)
	edit.catalog_result_destroy(&cr2)
}

// ---------------------------------------------------------------------------------------
// Ownership and failure
// ---------------------------------------------------------------------------------------

Fail :: struct {
	backing: mem.Allocator,
	n:       int,
	fail_at: int,
	failed:  bool,
}

fail_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fail)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.n += 1
		if f.fail_at > 0 && f.n == f.fail_at {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Runs a fixed script with the controller allocator failing at its fail_at-th allocation.
// Each rejected step must leave the session untouched and succeed when retried. Returns
// whether a failure was injected.
fault_script :: proc(t: ^testing.T, fail_at: int) -> (injected: bool) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	f := Fail {
		backing = mem.tracking_allocator(&track),
		fail_at = fail_at,
	}
	a := mem.Allocator {
		procedure = fail_proc,
		data      = &f,
	}
	r: Rig
	if !rig_init(t, &r, a) {return false}
	defer {
		rig_destroy(&r)
		testing.expectf(t, len(track.allocation_map) == 0, "fail_at %d: %d leaked blocks", fail_at, len(track.allocation_map))
		testing.expectf(t, len(track.bad_free_array) == 0, "fail_at %d: bad frees", fail_at)
	}
	controller_set_viewport(&r.ctl, {800, 600})
	script := [?]Event {
		down(50, 50),
		move(70, 60),
		up(70, 60),
		Double_Click{pos = {70, 60}},
		Text_Input{text = "ab"},
		key(.Enter),
		key(.Select_All),
		down(150, -30),
		up(320, 120),
		key(.Fit),
		key(.Delete),
		key(.Undo),
	}
	for ev, k in script {
		g := edit.generation(&r.sess)
		x := elem(&r, "element-one").x if elem(&r, "element-one") != nil else -1
		out: Outcome
		st := handle_event(&r.ctl, ev, &out, a)
		if st == .Allocation {
			injected = true
			testing.expectf(t, edit.generation(&r.sess) == g, "fail_at %d step %d changed the generation", fail_at, k)
			e := elem(&r, "element-one")
			testing.expectf(t, (e == nil && x == -1) || (e != nil && e.x == x), "fail_at %d step %d changed the document", fail_at, k)
			outcome_destroy(&out)
			f.fail_at = 0 // retry after the failure
			st = handle_event(&r.ctl, ev, &out, a)
		}
		testing.expectf(t, st == .Ok, "fail_at %d step %d: %v", fail_at, k, st)
		outcome_destroy(&out)
	}
	fr: Frame
	if frame_build(&r.ctl, &fr, a) == .Ok {frame_destroy(&fr)}
	return injected
}

@(test)
diagram_input_allocation_failure_sweep :: proc(t: ^testing.T) {
	total := 0
	for n in 1 ..= 400 {
		if !fault_script(t, n) {break}
		total += 1
	}
	testing.expect(t, total > 10, "the sweep exercised many allocation sites")
}

@(test)
diagram_input_rejected_edit_preserves_session :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	// Populate redo, then fail an edit at the reducer: connect to a port that does not exist.
	send(&r, down(50, 50))
	send(&r, up(60, 50))
	send(&r, key(.Undo))
	testing.expect_value(t, r.sess.redo_len, 1)
	g := edit.generation(&r.sess)
	// Stage an invalid second operation by making the drag target invalid.
	controller_set_tool(&r.ctl, .Connect_Straight)
	send(&r, down(100, 50))
	port_free(r.ctl.allocator, &r.ctl.drag.source)
	bad_port, pok := port_own(r.ctl.allocator, "element-one", "no-such-port")
	if !testing.expect(t, pok == .Ok) {return}
	r.ctl.drag.source = bad_port
	out: Outcome
	defer outcome_destroy(&out)
	st := handle_event(&r.ctl, up(200, 50), &out, context.allocator)
	testing.expect_value(t, st, Status.Reducer)
	testing.expect(t, out.has_batch && !out.batch.ok)
	idx, has := out.batch.error.op_index.?
	testing.expect(t, has && idx == 0)
	testing.expect_value(t, edit.generation(&r.sess), g)
	testing.expect_value(t, r.sess.redo_len, 1)
	testing.expect_value(t, len(doc_of(&r).connectors), 0)
	// The gesture is retained for retry or explicit cancel.
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Connect)
	send(&r, key(.Escape))
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
}

@(test)
diagram_input_counters_never_wrap :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	// Revision exhaustion refuses changing events and leaves the session alone.
	r.ctl.overlay_rev = max(u64)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Revision_Exhausted)
	testing.expect_value(t, send(&r, Wheel{pos = {1, 1}, delta = {1, 1}}), Status.Ok)
	fr: Frame
	testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok)
	testing.expect_value(t, fr.revision, max(u64))
	frame_destroy(&fr)
	controller_retire_view(&r.ctl, 0)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, controller_revision(&r.ctl), u64(1))
	// Interaction serial exhaustion.
	send(&r, key(.Escape))
	r.ctl.serial = max(u64)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Capacity)
	// An exhausted generation counter rejects the edit without changes.
	r.ctl.serial = 0
	r.sess.generation = max(u64)
	controller_sync(&r.ctl)
	send(&r, down(50, 50))
	send(&r, move(70, 60))
	out: Outcome
	st := handle_event(&r.ctl, up(70, 60), &out, context.allocator)
	testing.expect_value(t, st, Status.Generation_Exhausted)
	outcome_destroy(&out)
	testing.expect_value(t, elem(&r, "element-one").x, f64(0))
	r.sess.generation = 1
}

@(test)
diagram_input_outcome_survives_session_teardown :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	send(&r, down(50, 50))
	out: Outcome
	handle_event(&r.ctl, up(70, 60), &out, context.allocator)
	testing.expect(t, out.has_batch && out.batch.ok)
	rig_destroy(&r)
	// The owned result outlives the session; destroying twice is safe.
	outcome_destroy(&out)
	outcome_destroy(&out)
	c: Controller
	controller_destroy(&c)
	controller_destroy(&c)
}

// ---------------------------------------------------------------------------------------
// Presenter boundary
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_presenter_boundary :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	p: pres.Presenter
	testing.expect_value(t, pres.presenter_init(&p, context.allocator), pres.Status.Ok)
	defer pres.presenter_destroy(&p)
	src := pres.Source {
		session       = &r.sess,
		catalog       = &r.lib.catalog,
		session_epoch = 1,
		catalog_epoch = 1,
	}
	assemble :: proc(p: ^pres.Presenter, src: pres.Source, fr: ^Frame) -> (pres.Bundle, pres.Status) {
		params := pres.Frame_Params {
			camera           = fr.camera,
			overlay          = &fr.overlay,
			overlay_revision = fr.revision,
		}
		b: pres.Bundle
		st := pres.presenter_assemble(p, src, params, &b)
		return b, st
	}
	fr: Frame
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, send(&r, move(70, 60)), Status.Ok)
	if !testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {return}
	b1, st1 := assemble(&p, src, &fr)
	testing.expect_value(t, st1, pres.Status.Ok)
	testing.expect(t, b1.prepare.overlay == &fr.overlay)
	testing.expect_value(t, b1.prepare.overlay_revision, fr.revision)
	testing.expect_value(t, b1.prepare.camera, fr.camera)
	scene1 := b1.revision
	rev1 := fr.revision
	frame_destroy(&fr)

	// Overlay-only change: the scene revision is reused, the overlay revision advances.
	send(&r, move(75, 60))
	if !testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {return}
	b2, st2 := assemble(&p, src, &fr)
	testing.expect_value(t, st2, pres.Status.Ok)
	testing.expect_value(t, b2.revision, scene1)
	testing.expect(t, fr.revision > rev1)
	// An unchanged frame reuses its revision.
	rev2 := fr.revision
	frame_destroy(&fr)
	if !testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {return}
	testing.expect_value(t, fr.revision, rev2)
	frame_destroy(&fr)

	// A commit publishes a fresh scene and leaves no preview.
	testing.expect_value(t, send(&r, up(75, 60)), Status.Ok)
	if !testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {return}
	b3, st3 := assemble(&p, src, &fr)
	testing.expect_value(t, st3, pres.Status.Ok)
	testing.expect(t, b3.revision > scene1)
	testing.expect_value(t, len(fr.overlay.preview_elements), 0)
	frame_destroy(&fr)

	// A cancelled gesture publishes no new scene: the scene revision is reused, the overlay
	// revision advances and the preview is empty.
	testing.expect_value(t, send(&r, down(75, 60)), Status.Ok)
	testing.expect_value(t, send(&r, move(95, 70)), Status.Ok)
	testing.expect_value(t, send(&r, key(.Escape)), Status.Ok)
	if !testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {return}
	b3c, st3c := assemble(&p, src, &fr)
	testing.expect_value(t, st3c, pres.Status.Ok)
	testing.expect_value(t, b3c.revision, b3.revision)
	testing.expect_value(t, len(fr.overlay.preview_elements), 0)
	frame_destroy(&fr)

	// A mismatched catalog is rejected by both sides.
	lib2: cat.Load_Result
	if !testing.expect(t, cat.load_builtin(&lib2, context.allocator)) {return}
	defer cat.load_result_destroy(&lib2)
	bad := src
	bad.catalog = &lib2.catalog
	_, st4 := assemble(&p, bad, &fr)
	testing.expect_value(t, st4, pres.Status.Invalid_Binding)
	bb := rig_binding(&r)
	bb.catalog = &lib2.catalog
	bb.catalog_epoch = 2
	testing.expect_value(t, controller_bind(&r.ctl, bb), Status.Invalid_Binding)
}
