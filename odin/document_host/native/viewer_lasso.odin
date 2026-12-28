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
		if (s.lasso_copy.write != nil || s.retain_pick) && len(owned.text) > 0 {
			lasso.selection_take(&s.picked, &owned)
		}
		lasso.selection_destroy(&owned)
	}
}

@(private)
cancel_lasso :: proc(s: ^Surface) {
	if s.lasso_sink.receive == nil && s.lasso_copy.write == nil && !s.retain_pick {return}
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
	if s.lasso_sink.receive == nil && s.lasso_copy.write == nil && !s.retain_pick {return false}
	snap, ok := dh.snapshot(s.host)
	if !ok {return false}
	point, valid := sample(e.x, e.y)
	r: dh.Result
	if e.kind == .Down {
		if snap.stroke.phase != .Idle {cancel_lasso(s)}
		if .Option not_in e.modifiers {
			if len(s.picked.text) > 0 {
				lasso.selection_destroy(&s.picked)
				if s.display_window != nil {win.request_display(s.display_window)}
			}
			return false
		}
		if !valid || e.x < 0 || e.y < 0 || e.x >= f64(s.width) || e.y >= f64(s.height) {return true}
		if dh.dispatch(s.host, dh.Focus(true)).err != .None {return true}
		if s.lasso_copy.write != nil || s.retain_pick {
			if dh.set_selection16(s.host, {}, false).err != .None {return true}
			lasso.selection_destroy(&s.picked)
		}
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
	if s.lasso_sink.receive == nil && s.lasso_copy.write == nil && !s.retain_pick {return false}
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
