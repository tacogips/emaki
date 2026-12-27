#+build darwin
package emaki_workspace_host

import sw "../strip_window"
import d "../drawing"
import input "../drawing_input"
import dtools "../drawing_tools"
import paths "../../vendor/gekko/paths"

DRAW_BG :: [4]f32{0.10,0.12,0.16,1}
// The stroke width of a fresh canvas.
DRAW_WIDTH :: f32(2.5)

draw_init :: proc(b: ^Pane_Box, spec: Pane_Spec) -> Error {
	// The sample drawing is the opening content: it is restored into the document, so
	// the history starts empty.
	stroke := dtools.swatch_rgba(.Cyan)
	shapes := [3]d.Shape{
		{id=1, kind=d.Rect{a={36,60}, b={152,124}}, stroke=stroke, stroke_width=DRAW_WIDTH},
		{id=2, kind=d.Arrow{a={152,92}, b={226,92}}, stroke=stroke, stroke_width=DRAW_WIDTH},
		{id=3, kind=d.Ellipse{a={226,60}, b={302,124}}, stroke=stroke, stroke_width=DRAW_WIDTH},
	}
	if err, _ := d.canvas_restore(&b.doc, b.ws.dec_keys[b.spec_index], spec.title, {zoom=1}, shapes[:], b.allocator); err != .None {return .Component}
	if input.init(&b.ctrl, &b.doc, true, b.allocator) != .None {
		d.canvas_destroy(&b.doc)
		return .Component
	}
	b.draw_ready = true
	b.draw_seeded = true
	if input.dispatch(&b.ctrl, input.Set_Tool{tool=.Pen}).err != .None {return .Component}
	return .None
}

draw_attach :: proc(b: ^Pane_Box) -> bool {
	f := &b.ws.frame
	if !f.valid || f.renderer == nil || f.tp == nil {return false}
	if b.has_pp {return b.renderer == f.renderer && b.tp == f.tp}
	if paths.painter_init(&b.paths_painter, f.renderer) != .None {return false}
	b.has_pp, b.renderer, b.tp = true, f.renderer, f.tp
	return true
}

// Applies one controller command; a refused one cancels and fails the workspace.
sketch_apply :: proc(b: ^Pane_Box, cmd: input.Command) -> (result: input.Result, ok: bool) {
	result = input.dispatch(&b.ctrl, cmd)
	if result.err != .None {
		_ = input.dispatch(&b.ctrl, input.Cancel{})
		b.gesture = {}
		fail(b.ws,.Component)
		return result, false
	}
	return result, true
}

// Canvas input only: tool presses are handled by canvas_pointer.
sketch_pointer :: proc(b: ^Pane_Box, ev: sw.Pointer_Event) -> sw.Reply {
	local := ev.window - [2]f64{b.body.x,b.body.y}
	point := d.Pt{f32(local.x), f32(local.y)}
	g := &b.gesture
	cmd: input.Command
	switch ev.phase {
	case .Down:
		if b.space.active {
			if b.space.pending != 0 {return {}}
			cmd = input.Down{button=.Middle,position=point}
		} else {
			cmd = input.Down{button=.Left,position=point}
		}
	case .Move: cmd = input.Move{capture=g.token,position=point}
	case .Up: cmd = input.Up{button=.Middle if g.route == .Pan else .Left,capture=g.token,position=point}
	}
	result, ok := sketch_apply(b, cmd)
	if !ok {return {}}
	reply := sw.Reply{handled=true, damage=.Redraw in result.events || .Changed in result.events}
	switch ev.phase {
	case .Down:
		s := input.state(&b.ctrl)
		switch {
		case s.middle != 0: g^ = {route=.Pan, token=s.middle}
		case s.left != 0: g^ = {route=.Canvas, token=s.left}
		}
		reply.capture = .Acquire if g.route != .None else .Release
	case .Move:
	case .Up:
		g^ = {}
		reply.capture = .Release
	}
	return reply
}

sketch_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	if !b.draw_ready {return {}}
	if ev.mods == {} && (ev.code == 18 || ev.code == 29) {
		if ev.is_repeat || b.gesture.route != .None || input.state(&b.ctrl).left != 0 {return {}}
		result, ok := sketch_apply(b, input.Set_Tool{tool=.Pen if ev.code == 18 else .Select})
		if !ok {return {}}
		return {handled=true, damage=.Redraw in result.events}
	}
	plan := dtools.plan_key(canvas_window_key(ev))
	switch plan.intent {
	case .Undo, .Redo:
		return {handled=true, damage=canvas_undo(b, plan.intent == .Redo)}
	case .Cancel:
		_ = canvas_escape(b)
		return {handled=true}
	case .Space_Down:
		return {handled=space_arm(b)}
	case .None:
		return {handled=plan.consume}
	case .Space_Up, .Save, .Close:
	}
	return {}
}

sketch_facts :: proc(b: ^Pane_Box) -> dtools.Facts {
	undo, redo := d.history_depths(&b.doc)
	return {tool=b.doc.tool, color=b.doc.active_color, width=b.doc.stroke_width, zoom=b.doc.camera.zoom,
		undo_depth=undo, redo_depth=redo}
}

// The tool `c` was released over itself.
sketch_activate :: proc(b: ^Pane_Box, c: dtools.Ctl) {
	if !b.draw_ready || !dtools.ctl_state(sketch_facts(b), c).enabled {return}
	switch a in dtools.ctl_action(c) {
	case input.Set_Tool: _, _ = sketch_apply(b, a)
	case input.Set_Color: _, _ = sketch_apply(b, a)
	case input.Toolbar:
		#partial switch a.action {
		case .Undo, .Redo: _ = canvas_undo(b, a.action == .Redo)
		case: _, _ = sketch_apply(b, a)
		}
	case dtools.Save_Request:
	}
}
