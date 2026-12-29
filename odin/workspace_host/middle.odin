#+build darwin
package emaki_workspace_host

import "core:math"
import d "../drawing"
import di "../diagram_input"
import draw "../drawing_input"
import rich "../rich_editor"
import ctl "../strip_controller"
import sw "../strip_window"
import ui "../../vendor/gekko/ui"
import dec "./decision"
import graph "./diagram_pane"

Middle_Pan :: struct {
	key: u64,
	body: dec.Rect,
}

Pinch_Owner :: enum u8 {None, Strip, Canvas}

@(private)
canvas_target :: proc(ws: ^Workspace, point: [2]f64) -> ^Pane_Box {
	snap, ok := ctl.snapshot(&ws.app.host.ctl)
	if !ok || snap.mode.kind != .Normal {return nil}
	for b in ws.boxes[:ws.nboxes] {
		if b != nil && (b.kind == .Draw || b.kind == .Diagram || b.kind == .Rich) &&
		   ui.area_contains(b.body, point.x, point.y) && current_body(b, point) {return b}
	}
	return nil
}

middle_cancel :: proc(b: ^Pane_Box) {
	ws := b.ws
	if ws == nil || ws.middle.key == 0 || ws.middle.key != ws.dec_keys[b.spec_index] {return}
	ws.middle = {}
	if b.kind == .Rich {
		if b.panel_ready {_ = rich.dispatch(&b.panel, {kind = .Middle_Cancel})}
	} else if b.gesture.route == .Middle {
		canvas_cancel(b)
	}
	if ws.app != nil {sw.host_damage(&ws.app.host)}
}

middle_stop :: proc(ws: ^Workspace) {
	if ws.middle.key == 0 {return}
	if b := box_of_key(ws, ws.middle.key); b != nil {middle_cancel(b)}
	ws.middle = {}
}

middle_route :: proc(ws: ^Workspace, raw: int, phase: sw.Pointer_Phase, point: [2]f64, mask: u64) -> bool {
	h := &ws.app.host
	if ws.middle.key != 0 {
		b := box_of_key(ws, ws.middle.key)
		if b == nil || b.dead || b.tier == .Offscreen || b.body != ws.middle.body ||
		   !ws.st.active || ws.st.stopped || dec.blocked(&ws.st) {
			middle_stop(ws)
			return false
		}
		if raw == 2 && phase == .Up {
			_ = middle_continue(b, phase, point)
			middle_cancel(b)
			return true
		}
		if mask != 4 || phase == .Down {
			middle_cancel(b)
			return false
		}
		if raw != 2 {return false}
		if !middle_continue(b, phase, point) {middle_cancel(b)}
		return true
	}
	if raw != 2 || phase != .Down || mask != 4 || !ws.st.active || ws.st.stopped ||
	   dec.blocked(&ws.st) || ws.pointer.driving || ws.pointer.draining || h.busy || h.child_cap.active {return false}
	b := canvas_target(ws, point)
	if b == nil || b.gesture.route != .None {return false}
	local := point - [2]f64{b.body.x,b.body.y}
	token: u64
	#partial switch b.kind {
	case .Draw:
		_, ok := sketch_apply(b, draw.Down{button = .Middle, position = {f32(local.x), f32(local.y)}})
		if !ok {return false}
		token = draw.state(&b.ctrl).middle
	case .Diagram:
		if !diagram_viewport(b) {return false}
		if graph.drafting(&b.graph) {
			// Pointer_Down supersedes a draft. Keep this gesture in the pane and
			// deliver camera-only navigation while the controller owns the draft.
			b.gesture = {route = .Middle, last = point}
			ws.middle = {ws.dec_keys[b.spec_index], b.body}
			return true
		}
		ok, _ := graph.event(&b.graph, di.Pointer_Down{button = .Middle, pos = local})
		if !ok {return false}
		token = di.controller_token(&b.graph.ctrl)
	case .Rich:
		if !b.panel_ready || !rich_configure(b, b.placement) {return false}
		r := rich.dispatch(&b.panel, {kind = .Middle_Down, x = point.x, y = point.y})
		rich_settle_result(b, r)
		if !r.handled || !r.redraw {return r.handled}
	}
	if b.kind != .Rich {
		if token == 0 {return false}
		b.gesture = {route = .Middle, token = token}
	}
	ws.middle = {ws.dec_keys[b.spec_index], b.body}
	sw.host_damage(h)
	return true
}

@(private)
middle_continue :: proc(b: ^Pane_Box, phase: sw.Pointer_Phase, point: [2]f64) -> bool {
	local := point - [2]f64{b.body.x,b.body.y}
	token := b.gesture.token
	handled, changed: bool
	if b.kind != .Rich && b.gesture.route != .Middle {return false}
	#partial switch b.kind {
	case .Draw:
		pos := d.Pt{f32(local.x), f32(local.y)}
		cmd: draw.Command = draw.Move{capture = token, position = pos}
		if phase == .Up {cmd = draw.Up{button = .Middle, capture = token, position = pos}}
		result, ok := sketch_apply(b, cmd)
		handled, changed = ok && (phase == .Up || draw.state(&b.ctrl).middle == token), .Redraw in result.events
	case .Diagram:
		if token == 0 {
			if !graph.drafting(&b.graph) {return false}
			handled = true
			if phase == .Move {
				handled, changed = graph.event(&b.graph, di.Wheel{pos = local, delta = b.gesture.last - point})
				if handled {b.gesture.last = point}
			}
		} else if phase == .Up {
			handled, changed = graph.event(&b.graph, di.Pointer_Up{button = .Middle, token = token, pos = local})
		} else {
			handled, changed = graph.event(&b.graph, di.Pointer_Move{token = token, pos = local})
		}
	case .Rich:
		kind: rich.Kind = .Middle_Up if phase == .Up else .Middle_Drag
		result := rich.dispatch(&b.panel, {kind = kind, x = point.x, y = point.y})
		rich_settle_result(b, result)
		handled, changed = result.handled, result.redraw
	}
	if changed {sw.host_damage(&b.ws.app.host)}
	return handled
}

pinch_route :: proc(ws: ^Workspace, point: [2]f64, began: bool, change: f64, now: u64) {
	if !finite64(change) {return}
	h := &ws.app.host
	if began || ws.pinch_owner == .None {
		ws.pinch_owner, ws.pinch_key = .Strip, 0
		if change > -1 {
			if b := canvas_target(ws, point); b != nil && canvas_pinch(b, point, change) {
				ws.pinch_owner, ws.pinch_key = .Canvas, ws.dec_keys[b.spec_index]
				return
			}
		}
	} else if ws.pinch_owner == .Canvas {
		if change > -1 {
			if b := canvas_target(ws, point); b != nil && ws.dec_keys[b.spec_index] == ws.pinch_key {
				_ = canvas_pinch(b, point, change)
			}
		}
		return
	}
	if ws.pinch_owner == .Strip {_ = sw.host_pinch(h, began, change, now)}
}

@(private)
canvas_pinch :: proc(b: ^Pane_Box, point: [2]f64, change: f64) -> bool {
	local := point - [2]f64{b.body.x,b.body.y}
	held := b.ws.middle.key != 0 || b.ws.app.host.child_cap.active || b.gesture.route != .None
	changed: bool
	#partial switch b.kind {
	case .Draw:
		if !held {
			before := b.doc.camera
			_ = d.zoom_at(&b.doc.camera, {f32(local.x), f32(local.y)}, f32(1 + change))
			changed = before != b.doc.camera
		}
	case .Diagram:
		if !held && diagram_viewport(b) {
			_, changed = graph.event(&b.graph, di.Pinch{pos = local, delta = math.ln(1 + change)})
		}
	case .Rich:
		if !b.panel_ready || !rich_configure(b, b.placement) {return false}
		r := rich.dispatch(&b.panel, {kind = .Pinch, x = point.x, y = point.y, change = 0 if held else change})
		rich_settle_result(b, r)
		if !r.handled {return false}
		changed = r.redraw
	}
	if changed {sw.host_damage(&b.ws.app.host)}
	return true
}
