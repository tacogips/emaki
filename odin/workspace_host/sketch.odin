#+build darwin
package emaki_workspace_host

import sw "../strip_window"
import d "../drawing"
import input "../drawing_input"
import paths "../../vendor/gekko/paths"

DRAW_BG :: [4]f32{0.10,0.12,0.16,1}

draw_init :: proc(b: ^Pane_Box, spec: Pane_Spec) -> Error {
	if d.canvas_init(&b.doc, b.ws.dec_keys[b.spec_index], spec.title, b.allocator) != .None {return .Component}
	if input.init(&b.ctrl, &b.doc, true, b.allocator) != .None {
		d.canvas_destroy(&b.doc)
		return .Component
	}
	b.draw_ready = true
	shapes := [3]d.Shape_Kind{
		d.Rect{a={36,60}, b={152,124}},
		d.Arrow{a={152,92}, b={226,92}},
		d.Ellipse{a={226,60}, b={302,124}},
	}
	for shape in shapes {
		if _, err := d.add_shape(&b.doc, shape, {}); err != .None {return .Component}
	}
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

sketch_pointer :: proc(b: ^Pane_Box, phase: sw.Pointer_Phase, local: [2]f64) -> sw.Reply {
	point := d.Pt{f32(local.x), f32(local.y)}
	token := input.state(&b.ctrl).left
	cmd: input.Command
	switch phase {
	case .Down: cmd = input.Down{button=.Left,position=point}
	case .Move: cmd = input.Move{capture=token,position=point}
	case .Up: cmd = input.Up{button=.Left,capture=token,position=point}
	}
	result := input.dispatch(&b.ctrl, cmd)
	if result.err != .None {
		_ = input.dispatch(&b.ctrl, input.Cancel{})
		fail(b.ws,.Component)
		return {}
	}
	reply := sw.Reply{handled=true, damage=.Redraw in result.events || .Changed in result.events}
	if phase == .Down {
		reply.capture = .Acquire if input.state(&b.ctrl).left != 0 else .Release
	}
	if phase == .Up {reply.capture = .Release}
	return reply
}

sketch_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	if (ev.mods != {}) || ev.is_repeat || !b.draw_ready || input.state(&b.ctrl).left != 0 {return {}}
	tool: d.Draw_Tool
	switch ev.code {
	case 18: tool = .Pen
	case 29: tool = .Select
	case: return {}
	}
	result := input.dispatch(&b.ctrl, input.Set_Tool{tool=tool})
	if result.err != .None {
		fail(b.ws, .Component)
		return {}
	}
	return {handled=true, damage=.Redraw in result.events}
}
