#+build darwin
#+test
package emaki_diagram_window

// Acceptance-matrix gaps closed headless through the production hooks: rotate and adjust
// handles, both connector tools with their overlay draft, connector labels, Space-drag pan and
// the wheel cursor anchor. Each test checks document, history and damage.

import "core:testing"
import dg "../diagram"
import edit "../diagram_edit"
import input "../diagram_input"
import window "../../vendor/gekko/window"

HEX_FIXTURE :: `{"k":"doc","v":1,"id":"hex","title":"Hex","libraries":["flowchart"]}` + "\n" + `{"k":"el","id":"hex","shape":"flowchart/hexagon","x":40,"y":40,"w":100,"h":100,"z":"a","style":{"fill":"#00ff00"}}` + "\n"

@(test)
rotate_handle_drag_rotates_and_undo_restores :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	ptr(h, .Down, 90, 90)
	ptr(h, .Up, 90, 90)
	testing.expect_value(t, len(input.controller_selection(&h.ctrl)), 1)
	gen0 := gen_of(h)
	reqs := h.display_requests
	ptr(h, .Down, 90, 16) // the rotation handle: 24 px above the top center (90, 40)
	testing.expect(t, h.capture)
	ptr(h, .Drag, 140, 90)
	testing.expect_value(t, gen_of(h), gen0) // a preview only
	ptr(h, .Up, 140, 90)
	el := edit.snapshot(&h.sess).doc.elements[0]
	testing.expect(t, gen_of(h) > gen0, "the rotation committed")
	testing.expectf(t, abs(el.rot - 90) < 0.5, "rotation %v", el.rot)
	testing.expect(t, h.display_requests > reqs)
	testing.expect_value(t, h.lc.gen, gen_of(h))
	hi := edit.history_info(&h.sess, false)
	testing.expect(t, hi.can_undo && !hi.can_redo)
	testing.expect(t, press(h, window.KEY_Z, {.Command}))
	testing.expect(t, abs(edit.snapshot(&h.sess).doc.elements[0].rot) < 0.5)
	expect_lc(t, h, "rotate")
}

@(test)
adjust_handle_drag_changes_the_shape_adjustment :: proc(t: ^testing.T) {
	h := open_or_fail(t, HEX_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	ptr(h, .Down, 90, 90)
	ptr(h, .Up, 90, 90)
	testing.expect_value(t, len(input.controller_selection(&h.ctrl)), 1)
	gen0 := gen_of(h)
	// The hexagon's adjustment handle sits at x = w * adj / 100000 = 20 on the top edge.
	ptr(h, .Down, 60, 40)
	testing.expect(t, h.capture)
	ptr(h, .Drag, 70, 40)
	ptr(h, .Up, 80, 40)
	testing.expect(t, gen_of(h) > gen0, "the adjustment committed")
	adj := i64(-1)
	for a in edit.snapshot(&h.sess).doc.elements[0].adj {
		if a.name == "adj" {
			adj = a.value
		}
	}
	testing.expectf(t, adj > 35000 && adj <= 45000, "adjustment %d", adj)
	testing.expect(t, press(h, window.KEY_Z, {.Command}))
	testing.expect_value(t, len(edit.snapshot(&h.sess).doc.elements[0].adj), 0)
	expect_lc(t, h, "adjust")
}

@(test)
both_connector_tools_create_connectors_with_an_overlay_draft :: proc(t: ^testing.T) {
	h := open_or_fail(t, TWO_BOXES)
	if h == nil {return}
	defer host_free(h)
	// Straight: from the east port of "box" to the west port of "other".
	testing.expect(t, press(h, window.KEY_3))
	gen0 := gen_of(h)
	reqs := h.display_requests
	ptr(h, .Down, 140, 90)
	ptr(h, .Drag, 170, 90)
	fr: input.Frame
	testing.expect_value(t, input.frame_build(&h.ctrl, &fr, context.allocator), input.Status.Ok)
	pc, has := fr.overlay.preview_connector.?
	testing.expect(t, has && pc.routing == .Straight, "the connector draft is in the overlay")
	input.frame_destroy(&fr)
	testing.expect_value(t, gen_of(h), gen0)
	ptr(h, .Up, 200, 90)
	doc := edit.snapshot(&h.sess).doc
	testing.expect_value(t, len(doc.connectors), 1)
	if len(doc.connectors) == 1 {
		c := doc.connectors[0]
		from, fok := c.from.(edit.Attached_Ep)
		to, tok := c.to.(edit.Attached_Ep)
		testing.expect(t, c.routing == .Straight && fok && tok)
		testing.expect(t, from.el == "box" && to.el == "other", "both ends attach to ports")
	}
	testing.expect(t, gen_of(h) > gen0 && h.display_requests > reqs)
	testing.expect_value(t, h.lc.gen, gen_of(h))
	expect_lc(t, h, "straight connector")

	// Orthogonal: between the south ports.
	testing.expect(t, press(h, window.KEY_4))
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Connect_Orthogonal)
	gen1 := gen_of(h)
	ptr(h, .Down, 90, 140)
	ptr(h, .Drag, 150, 150)
	ptr(h, .Up, 250, 140)
	doc = edit.snapshot(&h.sess).doc
	testing.expect_value(t, len(doc.connectors), 2)
	ortho := 0
	for c in doc.connectors {
		if c.routing == .Orthogonal {
			ortho += 1
		}
	}
	testing.expect_value(t, ortho, 1)
	testing.expect(t, gen_of(h) > gen1)
	// History: undo removes the newest connector only.
	testing.expect(t, press(h, window.KEY_Z, {.Command}))
	testing.expect_value(t, len(edit.snapshot(&h.sess).doc.connectors), 1)
	expect_lc(t, h, "orthogonal connector")
}

@(test)
connector_double_click_labels_the_connector :: proc(t: ^testing.T) {
	h := open_or_fail(t, TWO_BOXES)
	if h == nil {return}
	defer host_free(h)
	testing.expect(t, press(h, window.KEY_3))
	ptr(h, .Down, 140, 90)
	ptr(h, .Drag, 170, 90)
	ptr(h, .Up, 200, 90)
	testing.expect_value(t, len(edit.snapshot(&h.sess).doc.connectors), 1)
	testing.expect(t, press(h, window.KEY_1))
	gen0 := gen_of(h)
	ptr(h, .Down, 170, 90, 2) // the middle of the straight connector
	ptr(h, .Up, 170, 90, 2)
	testing.expect(t, h.ctrl.draft.active, "a double click on a connector opens its label draft")
	testing.expect_value(t, gen_of(h), gen0)
	testing.expect(t, press(h, 0, {}, "é日"))
	fr: input.Frame
	testing.expect_value(t, input.frame_build(&h.ctrl, &fr, context.allocator), input.Status.Ok)
	label, has := fr.overlay.editing_label.?
	id := edit.snapshot(&h.sess).doc.connectors[0].id
	testing.expect(t, has && label.text == "é日" && label.id == id, "the draft is in the overlay")
	input.frame_destroy(&fr)
	testing.expect(t, press(h, window.KEY_RETURN))
	testing.expect(t, !h.ctrl.draft.active)
	testing.expect(t, gen_of(h) > gen0)
	text, set := edit.snapshot(&h.sess).doc.connectors[0].label.?
	testing.expect(t, set && text == "é日", "the committed label is in the document")
	expect_lc(t, h, "connector label")
}

@(test)
space_drag_pans_and_release_restores_editing :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	cam0 := input.controller_camera(&h.ctrl)
	gen0 := gen_of(h)
	reqs := h.display_requests
	testing.expect(t, press(h, window.KEY_SPACE, {}, " "))
	testing.expect(t, h.space && h.ctrl.space_held)
	ptr(h, .Down, 100, 100)
	testing.expect(t, h.capture)
	ptr(h, .Drag, 140, 130)
	ptr(h, .Up, 140, 130)
	cam1 := input.controller_camera(&h.ctrl)
	testing.expect(t, cam1 != cam0, "the camera moved")
	testing.expect_value(t, gen_of(h), gen0) // pan never edits the document
	testing.expect(t, h.display_requests > reqs)
	testing.expect(t, press(h, window.KEY_SPACE, {}, "", .Up), "the release is consumed while Space is held")
	testing.expect(t, !h.space && !h.ctrl.space_held)
	// Without Space a press no longer pans: the camera stays where the pan left it.
	ptr(h, .Down, 300, 250) // empty canvas: a marquee, never a pan
	ptr(h, .Drag, 340, 280)
	ptr(h, .Up, 340, 280)
	testing.expect(t, input.controller_camera(&h.ctrl) == cam1)
	testing.expect_value(t, gen_of(h), gen0)
	expect_lc(t, h, "pan")
}

@(test)
wheel_zoom_keeps_the_point_under_the_cursor :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	cursor := [2]f64{150, 120}
	cam0 := input.controller_camera(&h.ctrl)
	wx0, wy0 := dg.camera_screen_to_world_f64(cam0, cursor.x, cursor.y)
	host_scroll(nil, h, window.Scroll{x = cursor.x, y = cursor.y, dy = 1, precise = false, modifiers = {.Command}})
	cam1 := input.controller_camera(&h.ctrl)
	testing.expect(t, cam1.zoom != cam0.zoom, "Command + wheel zooms")
	wx1, wy1 := dg.camera_screen_to_world_f64(cam1, cursor.x, cursor.y)
	testing.expectf(t, abs(wx1 - wx0) < 0.5 && abs(wy1 - wy0) < 0.5, "the anchor drifted: (%v,%v) -> (%v,%v)", wx0, wy0, wx1, wy1)
	// Control selects zoom as well; the sign of the line delta decides the direction.
	host_scroll(nil, h, window.Scroll{x = cursor.x, y = cursor.y, dy = -1, precise = false, modifiers = {.Control}})
	cam2 := input.controller_camera(&h.ctrl)
	testing.expect(t, cam2.zoom != cam1.zoom)
	wx2, wy2 := dg.camera_screen_to_world_f64(cam2, cursor.x, cursor.y)
	testing.expect(t, abs(wx2 - wx0) < 0.5 && abs(wy2 - wy0) < 0.5)
	expect_lc(t, h, "anchor")
}
