#+build darwin
#+test
package emaki_workspace_host

import "core:testing"
import dg "../diagram"
import cat "../diagram_catalog"
import di "../diagram_input"
import edit "../diagram_edit"
import graph "./diagram_pane"
import gtools "../diagram_tools"
import ctl "../strip_controller"
import sw "../strip_window"
import dec "./decision"
import band "./tool_band"

@(test)
middle_pans_draw_and_diagram :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !canvas_fixture(t, &ws, &app, {.Draw, .Diagram}) {return}
	for b in ws.boxes[:2] {
		at := canvas_at(b, 40, 160)
		if b.kind == .Diagram && !diagram_viewport(b) {testing.expect(t, false); return}
		before := di.controller_camera(&b.graph.ctrl) if b.kind == .Diagram else dg.Diagram_Camera{}
		if b.kind == .Draw {b.doc.camera = {10, 20, 2}}
		if !testing.expect(t, middle_route(&ws, 2, .Down, at, 4)) {return}
		testing.expect(t, middle_route(&ws, 2, .Move, at + {30, -10}, 4))
		testing.expect(t, middle_route(&ws, 2, .Up, at + {30, -10}, 0))
		testing.expect(t, ws.st.held == 0 && !app.host.child_cap.active)
		if b.kind == .Draw {
			testing.expect(t, b.doc.camera.pan_x == -5 && b.doc.camera.pan_y == 25)
			testing.expect_value(t, depths(b), [2]int{})
		} else {
			after := di.controller_camera(&b.graph.ctrl)
			x, y := dg.camera_screen_to_world_f64(before, 40, 160)
			moved_x, moved_y := dg.camera_screen_to_world_f64(after, 70, 150)
			testing.expect(t, abs(x - moved_x) <= 0.011 && abs(y - moved_y) <= 0.011)
			testing.expect_value(t, diagram_depths(b), [2]int{})
		}
	}
}

@(test)
middle_ends :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !canvas_fixture(t, &ws, &app, {.Diagram}) {return}
	b := ws.boxes[0]
	at := canvas_at(b, 40, 160)
	testing.expect(t, !middle_route(&ws, 2, .Down, at, 5))
	for ending in 0 ..< 8 {
		if !testing.expect(t, middle_route(&ws, 2, .Down, at, 4)) {return}
		switch ending {
		case 0: _ = middle_route(&ws, 2, .Up, at, 0)
		case 1: _ = middle_route(&ws, 0, .Move, at, 0)
		case 2: _ = middle_route(&ws, 0, .Down, at, 5)
		case 3:
			b.body.w -= 1
			_ = middle_route(&ws, 2, .Move, at, 4)
			b.body.w += 1
		case 4:
			tier := b.tier
			b.tier = .Offscreen
			_ = middle_route(&ws, 2, .Move, at, 4)
			b.tier = tier
		case 5: pane_cancel_local(b)
		case 6: _ = canvas_undo(b, false)
		case 7: middle_stop(&ws)
		}
		testing.expect_value(t, ws.middle.key, u64(0))
		testing.expect_value(t, b.gesture.route, Canvas_Route.None)
		testing.expect_value(t, b.graph.ctrl.drag.kind, di.Drag_Kind.None)
	}
	if !testing.expect(t, diagram_viewport(b)) {return}
	start := edit.snapshot(&b.graph.session).doc.elements[0]
	camera := di.controller_camera(&b.graph.ctrl)
	x, y := dg.camera_world_to_screen_f64(camera, start.x + start.w / 2, start.y + start.h / 2)
	if began, _ := graph.event(&b.graph, di.Double_Click{pos = {x, y}}); !testing.expect(t, began && graph.drafting(&b.graph)) {return}
	_, _ = graph.event(&b.graph, di.Text_Input{text = " draft"})
	testing.expect(t, middle_route(&ws, 2, .Down, at, 4))
	testing.expect(t, middle_route(&ws, 2, .Move, at + {30, -10}, 4))
	testing.expect(t, middle_route(&ws, 2, .Up, at + {30, -10}, 0))
	testing.expect(t, graph.drafting(&b.graph) && string(b.graph.ctrl.draft.text[:]) == "Start draft")
	testing.expect(t, di.controller_camera(&b.graph.ctrl) != camera)
	testing.expect_value(t, diagram_depths(b), [2]int{})
}

@(test)
middle_keeps_focus :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !canvas_fixture(t, &ws, &app, {.Code, .Diagram}) {return}
	testing.expect_value(t, dec.focus(&ws.st), ws.dec_keys[0])
	at := canvas_at(ws.boxes[1], 40, 160)
	testing.expect(t, middle_route(&ws, 2, .Down, at, 4))
	testing.expect(t, middle_route(&ws, 2, .Move, at + {30, -10}, 4))
	testing.expect(t, middle_route(&ws, 2, .Up, at, 0))
	testing.expect_value(t, dec.focus(&ws.st), ws.dec_keys[0])
}

@(test)
pinch_has_one_owner :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !canvas_fixture(t, &ws, &app, {.Code, .Diagram}) {return}
	b := ws.boxes[1]
	if !testing.expect(t, diagram_viewport(b)) {return}
	z := di.controller_camera(&b.graph.ctrl).zoom
	diagram_at := canvas_at(b, 40, 160)
	code_at := canvas_at(ws.boxes[0], 40, 160)
	pinch_route(&ws, diagram_at, true, -0.5, tick())
	zoomed := di.controller_camera(&b.graph.ctrl).zoom
	testing.expect(t, abs(i64(zoomed) * 2 - i64(z)) <= 2)
	pinch_route(&ws, code_at, false, -0.5, tick())
	snap, _ := ctl.snapshot(&app.host.ctl)
	testing.expect(t, snap.mode.kind == .Normal)
	pinch_route(&ws, code_at, true, -0.5, tick())
	snap, _ = ctl.snapshot(&app.host.ctl)
	testing.expect(t, snap.mode.kind == .Overview)
	pinch_route(&ws, diagram_at, true, 0.5, tick())
	snap, _ = ctl.snapshot(&app.host.ctl)
	testing.expect(t, snap.mode.kind == .Normal)
	testing.expect_value(t, di.controller_camera(&b.graph.ctrl).zoom, zoomed)
}

@(test)
crowded_toolbar_keeps_undo :: proc(t: ^testing.T) {
	shapes: [80]dg.Shape_Def
	catalog := cat.Catalog{dg_catalog = {shapes = shapes[:]}}
	testing.expect_value(t, gtools.action_count(&catalog), 90)
	testing.expect_value(t, canvas_diagram_action(&catalog, band.MAX_TOOLS - 5).kind, gtools.Action_Kind.Undo)
	testing.expect_value(t, canvas_diagram_action(&catalog, band.MAX_TOOLS - 1).kind, gtools.Action_Kind.Fit)
}
