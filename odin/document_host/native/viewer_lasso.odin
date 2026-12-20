#+build darwin
package document_host_native

import "core:math"
import dh ".."
import "../../lasso"
import win "../../../vendor/gekko/window"

// Supplying a sink enables Option-drag. The event and its slices are
// borrowed only during receive. The receiver must not reenter the viewer.
Lasso_Sink :: struct {
	user: rawptr,
	receive: proc(user: rawptr, event: lasso.Event),
}

@(private)
deliver_lasso :: proc(s: ^Surface, event: lasso.Event) {
	if event.kind == .None {return}
	if s.lasso_sink.receive != nil {s.lasso_sink.receive(s.lasso_sink.user, event)}
	if event.kind == .Emitted {
		owned := event.selection
		lasso.selection_destroy(&owned)
	}
}

@(private)
cancel_lasso :: proc(s: ^Surface) {
	if s.lasso_sink.receive == nil {return}
	snap, ok := dh.snapshot(s.host)
	if ok && snap.stroke.phase != .Idle {
		surface_key(s, {special = .Escape})
	}
}

@(private)
sample :: proc(x,y: f64) -> (lasso.Point, bool) {
	rx, ry := math.round(x), math.round(y)
	if !(rx >= f64(min(i32)) && rx <= f64(max(i32)) && ry >= f64(min(i32)) && ry <= f64(max(i32))) {
		return {}, false
	}
	return {i32(rx),i32(ry)}, true
}

// Host stroke phase is the capture flag. Only Down checks modifiers and
// pane bounds. Drag and Up retain signed outside samples in logical points.
@(private)
viewer_stroke :: proc(s: ^Surface, e: win.Pointer) -> bool {
	if s.lasso_sink.receive == nil {return false}
	snap, ok := dh.snapshot(s.host)
	if !ok {return false}
	point, valid := sample(e.x, e.y)
	r: dh.Result
	if e.kind == .Down {
		if snap.stroke.phase != .Idle {cancel_lasso(s)}
		if .Option not_in e.modifiers {return false}
		if !valid || e.x < 0 || e.y < 0 || e.x >= f64(s.width) || e.y >= f64(s.height) {return true}
		if dh.dispatch(s.host, dh.Focus(true)).err != .None {return true}
		s.has_anchor = false
		r = dh.lasso_start(s.host, point)
	} else {
		if snap.stroke.phase == .Idle {return false}
		if snap.stroke.phase != .Drawing {return true}
		if !valid {
			cancel_lasso(s)
			return true
		}
		if e.kind == .Drag {r = dh.lasso_move(s.host, point)}
		else if e.kind == .Up {r = dh.lasso_release(s.host, point)}
		else {return true}
	}
	deliver_lasso(s,r.event)
	if r.err != .None {cancel_lasso(s)}
	return true
}

// Only a successfully prepared frame can spend a tick. Publication alone
// is free. A retired token cannot consume the next stroke's retry budget.
@(private)
viewer_retry_stroke :: proc(s: ^Surface) -> bool {
	if s.lasso_sink.receive == nil {return false}
	snap, ok := dh.snapshot(s.host)
	if !ok || snap.stroke.phase != .Pending {return false}
	id := dh.lifetime(s.host)
	for tick in ([2]bool{false,true}) {
		r := dh.lasso_retry(s.host,id,snap.stroke.token,tick)
		if r.event.kind != .None {deliver_lasso(s,r.event);return false}
		if r.err != .None {cancel_lasso(s);return false}
	}
	return true
}
