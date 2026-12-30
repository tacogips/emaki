#+build darwin
#+test
package emaki_workspace_host

import "core:testing"
import graph "./diagram_pane"
import "base:intrinsics"
import dg "../diagram"
import di "../diagram_input"
import edit "../diagram_edit"
import drawing "../drawing"
import drawing_input "../drawing_input"
import dtools "../drawing_tools"
import gtools "../diagram_tools"
import strip "../strip"
import dec "./decision"
import sw "../strip_window"

// Every test drives the real workspace through the strip with no window and no GPU.
// Expected values are worked out by hand from the sample drawing (3 shapes) and the
// sample flowchart (6 elements).

KEY_Z_CODE :: 6
KEY_SPACE_CODE :: 49
KEY_ESCAPE_CODE :: 53
KEY_RETURN_CODE :: 36

// One pane per kind, each half of 960 x 600, published once.
canvas_fixture :: proc(t: ^testing.T, ws: ^Workspace, app: ^sw.App, kinds: []Kind) -> bool {
	specs: [3]Pane_Spec
	for kind, i in kinds {
		specs[i] = {kind = kind, title = "Canvas", width = strip.proportion(1, 2), rich_text = "rich"}
		if kind == .Diagram {specs[i].diagram_ops = #load("consumer/flowchart.json", string)}
	}
	if !testing.expect_value(t, init(ws, {}, specs[:len(kinds)]), Error.None) {return false}
	h := &app.host
	env := sw.Env{text = {make = test_text, destroy = test_drop_text}}
	if !testing.expect_value(t, sw.host_init(h, env, strip_config()), sw.Host_Status.Ok) {return false}
	m := sw.Metrics_In{width = 960, height = 600, scale = 1, pixel_w = 960, pixel_h = 600, revision = 1}
	sw.host_resize(h, m, tick())
	if !testing.expect_value(t, attach(ws, app, tick()), Error.None) {return false}
	for i in 0 ..< ws.nboxes {h.recs[i].ops.draw = nil} // real strip layout, no GPU
	sw.host_focus(h, true, tick())
	ws.have_metrics = true
	return testing.expect(t, publish(ws)) && testing.expect(t, ws.published && ws.boxes[0].has_placement)
}

// One clock for every strip call of the tests: it must never go backwards.
test_clock: u64
tick :: proc() -> u64 {
	return intrinsics.atomic_add(&test_clock, 1000) + 1000
}

// One frame of the strip, as the window would draw it after damage.
publish :: proc(ws: ^Workspace) -> bool {
	h := &ws.app.host
	seq := u32(h.lc.created) + 1
	now := tick()
	m := sw.Metrics_In{width = 960, height = 600, scale = 1, pixel_w = 960, pixel_h = 600, revision = 1}
	ws.frame = {valid = true, seq = seq, slot = -1}
	sw.host_damage(h)
	attempt, idx := sw.host_begin_attempt(h, now, seq, m)
	if attempt != .Go {return false}
	_ = sw.host_encoded(h, idx)
	sw.host_end_attempt(h, now)
	sw.host_reconcile(h, u32(h.cnt.commits) + 1)
	if h.lc.slots[idx].state == .Submitted {_ = sw.host_complete(h, idx, h.lc.slots[idx].inc, true)}
	frame_end(ws)
	return true
}

focus_box :: proc(t: ^testing.T, ws: ^Workspace, app: ^sw.App, i: int) {
	testing.expect_value(t, focus(ws, ws.dec_keys[i], tick()), Error.None)
	_ = publish(ws)
}

press :: proc(ws: ^Workspace, at: [2]f64, clicks: u32 = 1) -> bool {
	_ = publish(ws)
	h := &ws.app.host
	token := h.next_token
	h.next_token += 1
	return route_pointer(ws, {phase = .Down, button = .Left, pos = at, token = token, click_count = clicks}, tick())
}

move :: proc(ws: ^Workspace, at: [2]f64) {
	_ = route_pointer(ws, {phase = .Move, button = .Left, pos = at, any_button = true}, tick())
}

release :: proc(ws: ^Workspace, at: [2]f64) {
	_ = route_pointer(ws, {phase = .Up, button = .Left, pos = at}, tick())
}

drag :: proc(ws: ^Workspace, from, to: [2]f64) {
	_ = press(ws, from)
	move(ws, to)
	release(ws, to)
}

// A point inside the canvas of a pane.
canvas_at :: proc(b: ^Pane_Box, x, y: f64) -> [2]f64 {
	return {b.body.x + x, b.body.y + y}
}

key :: proc(ws: ^Workspace, code: u16, mods: sw.Mods = {}) -> bool {
	return sw.host_key(&ws.app.host, {code = code, mods = mods}, tick())
}

type_text :: proc(ws: ^Workspace, text: string) {
	_ = sw.host_key(&ws.app.host, {text = text}, tick())
}

center_of :: proc(b: ^Pane_Box, i: int) -> [2]f64 {
	cell := canvas_tool_cell(b, i)
	return {cell.x + cell.w / 2, cell.y + cell.h / 2}
}

draw_tool :: proc(b: ^Pane_Box, c: dtools.Ctl) -> [2]f64 {
	for tool, i in DRAW_TOOLS {
		if tool == c {return center_of(b, i)}
	}
	return {-1, -1}
}

diagram_tool :: proc(b: ^Pane_Box, kind: gtools.Action_Kind, shape := "") -> [2]f64 {
	cat := graph.active_catalog(&b.graph)
	for i in 0 ..< gtools.action_count(cat) {
		a := gtools.action_at(cat, i)
		if a.kind != kind {continue}
		if kind == .Shape && edit_shape_id(b, a.shape) != shape {continue}
		return center_of(b, i)
	}
	return {-1, -1}
}

edit_shape_id :: proc(b: ^Pane_Box, index: int) -> string {
	return graph.active_catalog(&b.graph).dg_catalog.shapes[index].id
}

click :: proc(ws: ^Workspace, at: [2]f64) {
	_ = press(ws, at)
	release(ws, at)
}

elements :: proc(b: ^Pane_Box) -> int {
	return len(edit.snapshot(&b.graph.session).doc.elements)
}

shapes :: proc(b: ^Pane_Box) -> int {
	return len(drawing.shapes(&b.doc))
}

depths :: proc(b: ^Pane_Box) -> [2]int {
	undo, redo := drawing.history_depths(&b.doc)
	return {undo, redo}
}

diagram_depths :: proc(b: ^Pane_Box) -> [2]int {
	info := edit.history_info(&b.graph.session, false)
	return {info.undo_depth, info.redo_depth}
}

// Chooses the Insert tool with the rectangle and drags one element into the canvas.
insert_rect :: proc(ws: ^Workspace, b: ^Pane_Box) {
	click(ws, diagram_tool(b, .Shape, "flowchart/rect"))
	drag(ws, canvas_at(b, 40, 30), canvas_at(b, 130, 90))
}

@(test)
sketch_tools_and_history :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !canvas_fixture(t, &ws, &app, {.Draw}) {return}
	b := ws.boxes[0]
	testing.expect_value(t, shapes(b), 3)
	testing.expect_value(t, depths(b), [2]int{0, 0})
	click(&ws, draw_tool(b, .Rect))
	testing.expect_value(t, b.doc.tool, drawing.Draw_Tool.Rect)
	drag(&ws, canvas_at(b, 30, 150), canvas_at(b, 130, 200))
	testing.expect_value(t, shapes(b), 4)
	testing.expect_value(t, depths(b), [2]int{1, 0})
	testing.expect(t, key(&ws, KEY_Z_CODE, {.Command}))
	testing.expect_value(t, shapes(b), 3)
	testing.expect_value(t, depths(b), [2]int{0, 1})
	testing.expect(t, key(&ws, KEY_Z_CODE, {.Command, .Shift}))
	testing.expect_value(t, shapes(b), 4)
	testing.expect_value(t, b.doc.stroke_width, f32(2.5))
	click(&ws, draw_tool(b, .Width_Plus))
	testing.expect_value(t, b.doc.stroke_width, f32(3.5))
	testing.expect(t, !ws.failed)
}

@(test)
sketch_space_pan_and_zoom :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !canvas_fixture(t, &ws, &app, {.Draw}) {return}
	b := ws.boxes[0]
	at := canvas_at(b, 100, 100)
	before := b.doc.camera
	testing.expect(t, key(&ws, KEY_SPACE_CODE) && b.space.active)
	drag(&ws, at, at + {40, 20})
	testing.expect_value(t, b.doc.camera.pan_x, before.pan_x - 40)
	testing.expect_value(t, b.doc.camera.pan_y, before.pan_y - 20)
	testing.expect_value(t, shapes(b), 3)
	testing.expect(t, space_up(&ws) && !b.space.active)
	click(&ws, draw_tool(b, .Zoom_Plus))
	testing.expect(t, abs(b.doc.camera.zoom - 1.2) < 0.001)
	panned := b.doc.camera.pan_x
	testing.expect(t, key(&ws, KEY_SPACE_CODE))
	drag(&ws, at, at + {36, 0})
	testing.expect(t, abs(b.doc.camera.pan_x - (panned - 30)) < 0.001)
	testing.expect(t, space_up(&ws) && !ws.failed)
}

@(test)
diagram_tools_insert_and_undo :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !canvas_fixture(t, &ws, &app, {.Diagram}) {return}
	b := ws.boxes[0]
	testing.expect_value(t, elements(b), 6)
	click(&ws, diagram_tool(b, .Shape, "flowchart/diamond"))
	testing.expect_value(t, b.graph.ctrl.tool, di.Tool_Kind.Insert)
	drag(&ws, canvas_at(b, 20, 20), canvas_at(b, 100, 80))
	if !testing.expect_value(t, elements(b), 7) {return}
	found := 0
	for el in edit.snapshot(&b.graph.session).doc.elements {
		if el.shape == "flowchart/diamond" {found += 1}
	}
	testing.expect_value(t, found, 2) // the sample has one decision diamond
	testing.expect(t, key(&ws, KEY_Z_CODE, {.Command}))
	testing.expect_value(t, elements(b), 6)
	testing.expect(t, !ws.failed)
}

@(test)
diagram_label_draft :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !canvas_fixture(t, &ws, &app, {.Diagram}) {return}
	b := ws.boxes[0]
	testing.expect(t, diagram_viewport(b))
	start := edit.snapshot(&b.graph.session).doc.elements[0]
	cam := di.controller_camera(&b.graph.ctrl)
	x, y := dg.camera_world_to_screen_f64(cam, start.x + start.w / 2, start.y + start.h / 2)
	at := canvas_at(b, x, y)
	click(&ws, at)
	_ = press(&ws, at, 2)
	release(&ws, at)
	if !testing.expect(t, b.graph.ctrl.draft.active) {return}
	testing.expect(t, key(&ws, 0, {.Command})) // Command-A is swallowed
	testing.expect(t, b.graph.ctrl.draft.active)
	type_text(&ws, "f")
	type_text(&ws, "0")
	testing.expect(t, key(&ws, KEY_RETURN_CODE))
	testing.expect(t, !b.graph.ctrl.draft.active)
	testing.expect_value(t, edit.snapshot(&b.graph.session).doc.elements[0].labels[0].value, "Startf0")
	testing.expect(t, di.controller_camera(&b.graph.ctrl) == cam)
	testing.expect_value(t, diagram_depths(b), [2]int{1, 0})
	testing.expect(t, !ws.failed)
}

@(test)
undo_of_one_pane_leaves_the_other :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !canvas_fixture(t, &ws, &app, {.Draw, .Diagram}) {return}
	draw, diagram := ws.boxes[0], ws.boxes[1]
	drag(&ws, canvas_at(draw, 30, 150), canvas_at(draw, 130, 200))
	testing.expect_value(t, shapes(draw), 4)
	focus_box(t, &ws, &app, 1)
	insert_rect(&ws, diagram)
	testing.expect_value(t, elements(diagram), 7)
	testing.expect(t, key(&ws, KEY_Z_CODE, {.Command}))
	testing.expect_value(t, elements(diagram), 6)
	testing.expect_value(t, shapes(draw), 4)
	testing.expect_value(t, depths(draw), [2]int{1, 0})
	testing.expect(t, !ws.failed)
}

@(test)
gesture_ends_on_blur :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !canvas_fixture(t, &ws, &app, {.Draw, .Diagram}) {return}
	draw, diagram := ws.boxes[0], ws.boxes[1]

	_ = press(&ws, canvas_at(draw, 30, 150))
	move(&ws, canvas_at(draw, 130, 200))
	testing.expect_value(t, draw.gesture.route, Canvas_Route.Canvas)
	focus_box(t, &ws, &app, 1)
	testing.expect_value(t, draw.gesture.route, Canvas_Route.None)
	_, preview := drawing_input.preview(&draw.ctrl)
	testing.expect(t, !preview)
	move(&ws, canvas_at(draw, 140, 210))
	release(&ws, canvas_at(draw, 140, 210))
	testing.expect_value(t, shapes(draw), 3)
	testing.expect_value(t, elements(diagram), 6)

	click(&ws, diagram_tool(diagram, .Shape, "flowchart/rect"))
	_ = press(&ws, canvas_at(diagram, 40, 30))
	move(&ws, canvas_at(diagram, 130, 90))
	testing.expect_value(t, diagram.gesture.route, Canvas_Route.Canvas)
	focus_box(t, &ws, &app, 0)
	testing.expect_value(t, diagram.gesture.route, Canvas_Route.None)
	testing.expect_value(t, diagram.graph.ctrl.drag.kind, di.Drag_Kind.None)
	move(&ws, canvas_at(diagram, 140, 100))
	release(&ws, canvas_at(diagram, 140, 100))
	testing.expect_value(t, elements(diagram), 6)
	testing.expect_value(t, shapes(draw), 3)
	testing.expect(t, !ws.failed)
}

@(test)
gesture_ends_offscreen_and_on_close :: proc(t: ^testing.T) {
	for kind in ([2]Kind{.Draw, .Diagram}) {
		for tool_press in ([2]bool{false, true}) {
			for closing in ([2]bool{false, true}) {
				ws: Workspace
				app: sw.App
				defer drop_pointer_fixture(t, &ws, &app)
				if !canvas_fixture(t, &ws, &app, {kind}) {return}
				b := ws.boxes[0]
				h := &app.host
				if kind == .Diagram {click(&ws, diagram_tool(b, .Shape, "flowchart/rect"))}
				at := canvas_at(b, 40, 40)
				if tool_press {at = draw_tool(b, .Zoom_Plus) if kind == .Draw else diagram_tool(b, .Zoom_In)}
				testing.expect(t, press(&ws, at))
				move(&ws, at + {1, 1})
				testing.expect(t, b.gesture.route != .None)
				zoom := b.doc.camera.zoom
				if closing {
					ws.closed = true
					_ = dec.apply(&ws.st, .shutdown, 0, 0, 0, 0)
					sw.host_close(h)
					testing.expect_value(t, b.gesture.route, Canvas_Route.None)
					drain_pointer(&ws, tick())
				} else {
					pane_visibility(b.host_id, b, .Offscreen)
					drain_pointer(&ws, tick())
					testing.expect_value(t, b.gesture.route, Canvas_Route.None)
					pane_visibility(b.host_id, b, .Active)
					release(&ws, at + {60, 60} if !tool_press else at)
				}
				if kind == .Draw {
					testing.expect_value(t, shapes(b), 3)
					testing.expect_value(t, b.doc.camera.zoom, zoom)
				} else {
					testing.expect_value(t, elements(b), 6)
				}
				testing.expect(t, !ws.failed)
			}
		}
	}
}

// The key is delivered straight to the pane to observe the reply.
pane_key :: proc(b: ^Pane_Box, code: u16, mods: sw.Mods = {}) -> sw.Reply {
	return pane_event(b.host_id, b, sw.Key_Event{code = code, mods = mods})
}

@(test)
undo_ends_the_drag_first :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !canvas_fixture(t, &ws, &app, {.Draw, .Diagram}) {return}
	draw, diagram := ws.boxes[0], ws.boxes[1]

	at := canvas_at(draw, 100, 100)
	testing.expect(t, key(&ws, KEY_SPACE_CODE))
	_ = press(&ws, at)
	move(&ws, at + {20, 0})
	testing.expect_value(t, draw.gesture.route, Canvas_Route.Pan)
	reply := pane_key(draw, KEY_Z_CODE, {.Command})
	testing.expect(t, reply.damage)
	testing.expect_value(t, draw.gesture.route, Canvas_Route.None)
	camera := draw.doc.camera
	move(&ws, at + {60, 40})
	testing.expect(t, draw.doc.camera == camera)
	release(&ws, at + {60, 40})
	_ = space_up(&ws)

	focus_box(t, &ws, &app, 1)
	testing.expect_value(t, diagram_depths(diagram), [2]int{0, 0})
	testing.expect(t, diagram_viewport(diagram))
	view := di.controller_camera(&diagram.graph.ctrl)
	start := edit.snapshot(&diagram.graph.session).doc.elements[0]
	x, y := dg.camera_world_to_screen_f64(view, start.x + start.w / 2, start.y + start.h / 2)
	on := canvas_at(diagram, x, y)
	_ = press(&ws, on)
	move(&ws, on + {30, 20})
	testing.expect(t, diagram.graph.ctrl.drag.kind != .None)
	reply = pane_key(diagram, KEY_Z_CODE, {.Command})
	testing.expect(t, reply.damage)
	testing.expect_value(t, diagram.gesture.route, Canvas_Route.None)
	testing.expect_value(t, diagram.graph.ctrl.drag.kind, di.Drag_Kind.None)
	move(&ws, on + {60, 40})
	release(&ws, on + {60, 40})
	testing.expect_value(t, elements(diagram), 6)
	testing.expect_value(t, diagram_depths(diagram), [2]int{0, 0})
	testing.expect(t, di.controller_camera(&diagram.graph.ctrl) == view)

	testing.expect(t, key(&ws, KEY_SPACE_CODE))
	_ = press(&ws, on)
	move(&ws, on + {25, 0})
	testing.expect_value(t, diagram.gesture.route, Canvas_Route.Pan)
	reply = pane_key(diagram, KEY_Z_CODE, {.Command, .Shift})
	testing.expect(t, reply.damage)
	testing.expect_value(t, diagram.gesture.route, Canvas_Route.None)
	testing.expect_value(t, diagram.graph.ctrl.drag.kind, di.Drag_Kind.None)
	panned := di.controller_camera(&diagram.graph.ctrl)
	move(&ws, on + {60, 40})
	release(&ws, on + {60, 40})
	testing.expect(t, di.controller_camera(&diagram.graph.ctrl) == panned)
	testing.expect_value(t, elements(diagram), 6)
	testing.expect(t, diagram.space.active && diagram.graph.ctrl.space_held)
	testing.expect(t, space_up(&ws) && !ws.failed)
}

@(test)
tool_needs_the_same_cell :: proc(t: ^testing.T) {
	for kind in ([2]Kind{.Draw, .Diagram}) {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t, &ws, &app)
		if !canvas_fixture(t, &ws, &app, {kind}) {return}
		b := ws.boxes[0]
		if kind == .Draw {
			drag(&ws, canvas_at(b, 30, 150), canvas_at(b, 130, 200))
		} else {
			insert_rect(&ws, b)
		}
		undo := draw_tool(b, .Undo) if kind == .Draw else diagram_tool(b, .Undo)
		redo := draw_tool(b, .Redo) if kind == .Draw else diagram_tool(b, .Redo)
		done := depths(b) if kind == .Draw else diagram_depths(b)
		testing.expect_value(t, done, [2]int{1, 0})
		state :: proc(b: ^Pane_Box) -> [2]int {
			return depths(b) if b.kind == .Draw else diagram_depths(b)
		}

		_ = press(&ws, undo)
		release(&ws, redo)
		testing.expect_value(t, state(b), done)
		_ = press(&ws, undo)
		release(&ws, canvas_at(b, 100, 100))
		testing.expect_value(t, state(b), done)

		_ = press(&ws, undo)
		b.tools.revision += 1 // the band was laid out again under the press
		release(&ws, undo)
		testing.expect_value(t, state(b), done)

		_ = press(&ws, undo)
		reply := pane_key(b, KEY_ESCAPE_CODE)
		testing.expect(t, reply.damage)
		testing.expect_value(t, b.gesture.route, Canvas_Route.None)
		release(&ws, undo)
		testing.expect_value(t, state(b), done)

		click(&ws, undo)
		testing.expect_value(t, state(b), [2]int{0, 1})
		testing.expect(t, !ws.failed)
	}
}

@(test)
idle_moves_do_not_redraw :: proc(t: ^testing.T) {
	for kind in ([2]Kind{.Draw, .Diagram}) {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t, &ws, &app)
		if !canvas_fixture(t, &ws, &app, {kind}) {return}
		b := ws.boxes[0]
		at := canvas_at(b, 100, 100)
		sample :: proc(b: ^Pane_Box, phase: sw.Pointer_Phase, at: [2]f64) -> sw.Reply {
			return canvas_pointer(b, {phase = phase, window = at, click_count = 1})
		}
		testing.expect(t, sample(b, .Down, at).handled)
		_ = sample(b, .Move, at + {30, 20})
		testing.expect(t, !sample(b, .Move, at + {30, 20}).damage)
		canvas_cancel(b)
		testing.expect(t, !sample(b, .Move, at + {50, 40}).damage)
		tool := draw_tool(b, .Zoom_Plus) if kind == .Draw else diagram_tool(b, .Zoom_In)
		testing.expect(t, sample(b, .Down, tool).damage)
		testing.expect(t, !sample(b, .Move, tool + {1, 0}).damage)
		canvas_cancel(b)
	}
}
