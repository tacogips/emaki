#+build darwin
package emaki_workspace_host

import graph "./diagram_pane"
import di "../diagram_input"
import dec "./decision"

// Stored on the registration, never on the currently selected column.
// A saved Up can only finish the exact Space Down which admitted it.
Space_Arm :: struct {
	serial, pending: u64,
	active: bool,
}

// Space is armed only in the focused pane. A Diagram pane also tells its controller.
space_arm :: proc(b: ^Pane_Box) -> bool {
	a := &b.space
	if a.active || !b.focused || b.dead {return false}
	if a.serial == max(u64) {fail(b.ws,.Limit); return false}
	if b.kind == .Diagram {
		ok,_ := graph.event(&b.graph,di.Key_Event{cmd=.Space_Down})
		if !ok || !b.graph.ctrl.space_held {return false}
	}
	a.serial += 1
	a.active = true
	return true
}

space_disarm :: proc(b: ^Pane_Box, blur: bool) {
	a := &b.space
	a.pending, a.active = 0,false
	if b.kind != .Diagram {return}
	ok,_ := graph.event(&b.graph,di.Key_Event{cmd=.Focus_Lost if blur else .Space_Up})
	if !ok {fail(b.ws,.Component)}
	canvas_settle(b)
}

service_space :: proc(ws: ^Workspace) {
	if dec.blocked(&ws.st) || (ws.app != nil && ws.app.host.busy) {return}
	for b in ws.boxes[:ws.nboxes] {
		if b == nil || b.space.pending == 0 {continue}
		a := &b.space
		if a.active && a.pending == a.serial {
			space_disarm(b,b.dead || !b.focused || ws.closed || !ws.st.active)
		} else {
			a.pending = 0
		}
	}
}

space_up :: proc(ws: ^Workspace) -> bool {
	for b in ws.boxes[:ws.nboxes] {
		if b == nil || b.dead || !b.space.active {continue}
		b.space.pending = b.space.serial
		service_space(ws)
		return true
	}
	return false
}
