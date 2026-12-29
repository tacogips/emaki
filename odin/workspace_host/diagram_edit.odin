#+build darwin
package emaki_workspace_host

// Canvas input of the Diagram pane: pointer, keys and tools on the diagram controller.

import sw "../strip_window"
import ui "../../vendor/gekko/ui"
import window "../../vendor/gekko/window"
import di "../diagram_input"
import gtools "../diagram_tools"
import graph "./diagram_pane"

// The controller needs the viewport before a gesture or a fit; a pane that has not been
// drawn yet has none.
diagram_viewport :: proc(b: ^Pane_Box) -> bool {
	return graph.layout(&b.graph, {b.body.w, b.body.h})
}

// Ends a controller gesture by releasing it outside the canvas.
diagram_exit :: proc(b: ^Pane_Box, token: u64, button: di.Mouse_Button = .Left) {
	graph.event(&b.graph, di.Pointer_Exit{button = button, token = token})
}

diagram_pointer :: proc(b: ^Pane_Box, ev: sw.Pointer_Event) -> sw.Reply {
	g := &b.gesture
	local := ev.window - [2]f64{b.body.x, b.body.y}
	shift := .Shift in ev.mods
	switch ev.phase {
	case .Down:
		space := b.space.active
		if space && (b.space.pending != 0 || !b.graph.ctrl.space_held || ev.mods != {}) {return {}}
		if !diagram_viewport(b) {return {}}
		if !space && ev.source == .Physical && ev.click_count >= 2 {
			ok, changed := graph.event(&b.graph, di.Double_Click{pos = local})
			// The release of the second click does nothing.
			return {handled = ok, damage = changed, capture = .Acquire}
		}
		ok, changed := graph.event(&b.graph, di.Pointer_Down{button = .Left, pos = local, shift = shift})
		if !ok {return {}}
		g^ = {route = .Pan if space else .Canvas, token = di.controller_token(&b.graph.ctrl)}
		return {handled = true, damage = changed, capture = .Acquire}
	case .Move:
		ok, changed := graph.event(&b.graph, di.Pointer_Move{pos = local, shift = shift, token = g.token})
		canvas_settle(b)
		return {handled = ok, damage = changed}
	case .Up:
		ok, changed: bool
		if ui.area_contains(b.body, ev.window.x, ev.window.y) {
			ok, changed = graph.event(&b.graph, di.Pointer_Up{button = .Left, pos = local, shift = shift, token = g.token})
		}
		if !ok {
			before := graph.probe_of(&b.graph)
			diagram_exit(b, g.token)
			changed = graph.probe_of(&b.graph) != before
		}
		g^ = {}
		return {handled = true, damage = changed, capture = .Release}
	}
	return {}
}

diagram_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	k := canvas_window_key(ev)
	if k.key_code == window.KEY_SPACE && k.is_repeat {return {}}
	drafting := graph.drafting(&b.graph)
	cmdish := .Command in ev.mods || .Control in ev.mods
	fit := !drafting && ev.mods == {} && k.key_code == window.KEY_F && !k.is_repeat
	plan := gtools.plan_key(k, "", drafting, b.space.active)
	// A draft gets the committed text of a printable key as a Text_Event.
	if drafting && !cmdish && plan.kind == .None {return {}}
	if !fit && plan.kind == .None && !plan.consume {return {}}
	if !diagram_viewport(b) {return {}}
	reply: sw.Reply
	switch {
	case fit:
		ok, changed := graph.run(&b.graph, gtools.command_plan(.Fit, false))
		reply = {handled = ok, damage = changed}
	case plan.kind == .Command && plan.cmd == .Space_Down:
		reply = {handled = space_arm(b)}
	case plan.kind == .Command && (plan.cmd == .Undo || plan.cmd == .Redo):
		reply = {handled = true, damage = canvas_undo(b, plan.cmd == .Redo)}
	case plan.kind == .Command && plan.cmd == .Escape:
		reply = {handled = true, damage = canvas_escape(b)}
	case plan.kind == .None:
		reply = {handled = plan.consume}
	case plan.kind == .Save:
		return {}
	case:
		_, changed := graph.run(&b.graph, plan)
		reply = {handled = plan.consume, damage = changed}
	}
	canvas_settle(b)
	return reply
}

// The tool at `i` was released over itself.
diagram_activate :: proc(b: ^Pane_Box, i: int) {
	if !diagram_viewport(b) {return}
	cat := graph.active_catalog(&b.graph)
	a := canvas_diagram_action(cat, i, b.tools.count)
	if !gtools.action_state(cat, graph.facts(&b.graph), a).enabled {return}
	#partial switch a.kind {
	case .Undo, .Redo:
		_ = canvas_undo(b, a.kind == .Redo)
	case:
		_, _ = graph.activate(&b.graph, a)
	}
	canvas_settle(b)
}
