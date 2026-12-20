#+build darwin
package emaki_workspace_host

import sw "../strip_window"
import dec "./decision"

// One synchronous strip call owns its observation through host_leave.
// A later callback for the same pane cannot borrow a replacement press.
Pointer_Call :: struct {
	key, token, interval, press, generation: u64,
	id: sw.Pane_Id,
	clip: dec.Rect,
	phase: sw.Pointer_Phase,
	borrow: dec.Authority,
	cancel: sw.Cancel_Receipt,
}

Pointer_State :: struct {
	call: Pointer_Call,
	lifecycle_borrow: dec.Authority,
	prepared, lifecycle_return: sw.Cancel_Receipt,
	driving, draining: bool,
	ups: [64]sw.Pointer_In,
}

capture_key :: proc(ws: ^Workspace, cap: sw.Child_Capture) -> u64 {
	if !cap.active || cap.button != .Left || cap.token == 0 {return 0}
	for b,i in ws.boxes[:ws.nboxes] {
		if b != nil && b.registered && b.host_id == cap.id {return ws.dec_keys[i]}
	}
	return 0
}

// Check the strip and component copies before a lifecycle transition clears
// the decision owner. A provisional Down has no confirmed owner yet.
validate_held_capture :: proc(ws: ^Workspace) -> bool {
	key := ws.st.held
	if key == 0 {return true}
	b := box_of_key(ws, key)
	if b == nil || ws.app == nil {return false}
	h := &ws.app.host
	cap := h.child_cap
	i := sw.find_rec(h,b.host_id)
	return h.owner == h && i >= 0 && h.recs[i].user == b && cap.active && cap.id == b.host_id && cap.button == .Left &&
	       b.registered && cap.token != 0 && cap.token == ws.st.token &&
	       b.capture_token == cap.token && b.capture_interval == ws.st.interval
}

current_body :: proc(b: ^Pane_Box, pos: [2]f64) -> bool {
	ws := b.ws
	h := &ws.app.host
	if !ws.have_metrics || ws.metrics_suspended || !ws.published || !h.hits_ok ||
	   ws.published_generation != h.hits_gen || b.dead || !b.registered ||
	   !b.has_placement || b.placement.generation != h.hits_gen || !pointer_hit(b,pos) {return false}
	hit,ok := sw.host_hit_at(h,pos)
	return ok && hit.id == b.host_id
}

begin_pointer :: proc(ws: ^Workspace, p: sw.Pointer_In) {
	h := &ws.app.host
	cap := h.child_cap
	call := &ws.pointer.call
	call^ = {phase=p.phase,interval=ws.st.interval,key=capture_key(ws,cap),id=cap.id,token=cap.token}
	if p.phase != .Down || p.button != .Left || cap.active {return}
	hit,ok := sw.host_hit_at(h,p.pos)
	if !ok {return}
	for b,i in ws.boxes[:ws.nboxes] {
		if b == nil || b.host_id != hit.id || !current_body(b,p.pos) {continue}
		if ws.st.last_press == max(u64) {fail(ws,.Limit);return}
		call.key,call.id,call.token = ws.dec_keys[i],hit.id,p.token
		call.clip,call.generation = b.body_clip,h.hits_gen
		call.press = ws.st.last_press+1
		_ = dec.apply(&ws.st,.beginPress,0,0,call.press,0)
		return
	}
}

finish_pointer :: proc(ws: ^Workspace) {
	call := ws.pointer.call
	if call.cancel.source != .None {
		h := &ws.app.host
		if h.busy || h.leaving != 0 || h.cancel_returned != call.cancel {fail(ws,.Component);return}
	}
	ws.pointer.call = {}
	if call.press != 0 {_ = dec.apply(&ws.st,.endPress,0,0,call.press,0)}
	if call.borrow.kind != 0 {
		if b := box_of_key(ws,call.borrow.key); b != nil {
			unwind_callback(b,1 if call.borrow.kind >= 5 && call.borrow.kind <= 6 else 0,call.borrow)
		}
	}
}

queue_terminal :: proc(ws: ^Workspace, p: sw.Pointer_In, raw: int, loss: bool) {
	h := &ws.app.host
	cap := h.child_cap
	key := capture_key(ws,cap)
	op := dec.Action.queueLoss
	if raw >= 0 && raw < 64 {
		op = .queueUpLoss if loss else .queueUp
		duplicate := false
		for e in ws.st.queue[:ws.st.count] {
			if e.kind != 3 && e.interval == ws.st.interval && e.button == u64(raw) {duplicate = true;break}
		}
		if !duplicate {ws.pointer.ups[raw] = p}
	}
	_ = dec.apply(&ws.st,op,key,i128(raw),cap.token,ws.st.press)
}

// A missing callback must stop admission before aborting the child.
// endTerminalScope will not spend a nested authorization under a Down borrow.
expire_terminal :: proc(ws: ^Workspace, a: dec.Authority) {
	if ws.pointer.call.borrow.kind != 0 {return}
	f := dec.apply(&ws.st,.endTerminalScope,a.key,0,a.token,a.interval)
	if !f.terminal_missing {return}
	ws.pointer.call.borrow = a
	fail(ws,.Component)
	if b := box_of_key(ws,a.key); b != nil {
		b.capture_token = 0
		pane_cancel_local(b)
	}
}

settle_revocation :: proc(ws: ^Workspace, now: u64) {
	a := ws.st.authorization
	if a.kind != 7 || ws.st.callback_borrow.kind != 0 {return}
	h := &ws.app.host
	cap := h.child_cap
	b := box_of_key(ws,a.key)
	if h.owner != h || h.busy || h.leaving != 0 || b == nil || !b.registered ||
	   b.capture_token != a.token || b.capture_interval != a.interval {
		fail(ws,.Component)
		return
	}
	// Close, blur or removal may already have cleared the strip capture.
	// Only its unconsumed pre-cancel record and matching outer return
	// prove that a missing event actually had a chance to run.
	if !cap.active {
		r := ws.pointer.prepared
		if r.source == .None || r != h.cancel_returned || !r.capture.active ||
		   r.capture.id != b.host_id || r.capture.token != a.token || r.capture.button != .Left {
			fail(ws,.Component)
			return
		}
		ws.pointer.call = {key=a.key,id=b.host_id,token=a.token,interval=a.interval,cancel=r}
		ws.pointer.prepared = {}
		expire_terminal(ws,a)
		finish_pointer(ws)
		return
	}
	i := sw.find_rec(h,cap.id)
	if i < 0 || h.recs[i].user != b || cap.token != a.token ||
	   capture_key(ws,cap) != a.key || !sw.host_enter(h) {
		fail(ws,.Component)
		return
	}
	ws.pointer.call = {key=a.key,id=cap.id,token=a.token,interval=a.interval}
	previous := h.cancel_returned
	sw.host_cancel_child(h)
	sw.host_leave(h,now)
	receipt := h.cancel_returned
	if h.busy || h.leaving != 0 || receipt == previous || receipt.source != .Revoke ||
	   receipt.capture != cap || h.child_cap.active {
		fail(ws,.Component)
		return
	}
	if ws.st.authorization == a && ws.pointer.prepared != receipt {
		fail(ws,.Component)
		return
	}
	ws.pointer.call.cancel = receipt
	ws.pointer.prepared = {}
	expire_terminal(ws,a)
	finish_pointer(ws)
}

drain_pointer :: proc(ws: ^Workspace, now: u64) {
	if ws.app == nil || ws.pointer.driving || ws.pointer.draining {return}
	h := &ws.app.host
	if h.busy || h.leaving != 0 {return}
	ws.click = {} // the strip never splits a pair across outer dispatches
	ws.pointer.draining = true
	defer ws.pointer.draining = false
	// Closing stops input, but still owes the terminal callback its unwind.
	if a := ws.pointer.lifecycle_borrow; a.kind != 0 {
		b := box_of_key(ws,a.key)
		receipt := ws.pointer.lifecycle_return
		if receipt.source == .None || h.cancel_returned != receipt ||
		   h.canceling.active || h.child_cap.active || b == nil ||
		   receipt.capture.id != b.host_id || receipt.capture.token != a.token ||
		   a != ws.st.callback_borrow || b.capture_interval != a.interval || b.capture_token != 0 {
			fail(ws,.Component)
			return
		}
		ws.pointer.lifecycle_borrow = {}
		ws.pointer.lifecycle_return = {}
		unwind_callback(b,0,a)
		when TEARDOWN_FIXTURE {
			teardown_trace("WORKSPACE_OBS unwind id=%d key=%d token=%d interval=%d serial=%d clear=%v",
			               receipt.capture.id,a.key,a.token,a.interval,receipt.serial,!dec.blocked(&ws.st))
		}
	}
	settle_revocation(ws,now)
	if ws.closed || ws.failed || !sw.host_accepting(h) {return}
	for ws.st.count > 0 && !dec.blocked(&ws.st) && !ws.closed && !ws.failed {
		e := ws.st.queue[0]
		cap := h.child_cap
		key := capture_key(ws,cap)
		if ws.st.held != key || !validate_held_capture(ws) {fail(ws,.Component);return}
		p := ws.pointer.ups[e.button]
		if e.kind != 3 {ws.pointer.ups[e.button] = {}}
		fx := dec.apply(&ws.st,.drainTerminal,0,0,0,0)
		child := e.interval == ws.st.interval && e.kind >= 2 && key != 0 && e.key == key && cap.token == e.token
		if !child && fx.controller_up == 0 {continue}
		ws.pointer.call = {phase=.Up,key=key,id=cap.id,token=cap.token,interval=e.interval}
		previous := h.cancel_returned
		released: sw.Child_Capture
		if fx.controller_up != 0 {
			_,released = sw.host_pointer_with_return(h,p,now)
		} else if child && sw.host_enter(h) {
			sw.host_cancel_lost_child(h)
			sw.host_leave(h,now)
		}
		if child {
			a := dec.Authority{key=key,token=cap.token,interval=e.interval,kind=e.kind}
			// A missing callback may have been withheld or never attempted.
			// Require independent evidence of the matching operation before
			// spending its authorization, even when destruction is permitted.
			if ws.pointer.call.borrow.kind == 0 {
				if h.busy || h.leaving != 0 || h.child_cap.active {fail(ws,.Component);return}
				if e.kind == 3 {
					r := h.cancel_returned
					if r == previous || r.source != .Loss || r.capture != cap || ws.pointer.prepared != r {
						fail(ws,.Component)
						return
					}
					ws.pointer.call.cancel = r
					ws.pointer.prepared = {}
				} else if released != cap {fail(ws,.Component);return}
			}
			expire_terminal(ws,a)
		}
		finish_pointer(ws)
	}
}

// Both native and offscreen drivers enter here, including nested releases.
route_pointer :: proc(ws: ^Workspace, p: sw.Pointer_In, now: u64, raw := 0, lost_primary := false) -> bool {
	if ws.app == nil || ws.closed || ws.failed || !ws.st.active {return false}
	h := &ws.app.host
	valid := finite64(p.pos.x) && finite64(p.pos.y)
	// A valid Down can still arbitrate a strip gesture after primary loss.
	// Keep its child disposition fixed even if draining clears the old owner.
	recovery := lost_primary && h.child_cap.active
	if p.phase == .Up || !valid || recovery || (p.phase == .Move && !p.any_button && h.child_cap.active) {
		queue_terminal(ws,p,raw if valid && p.phase == .Up else -1,lost_primary || !valid || p.phase != .Up)
		drain_pointer(ws,now)
		if !valid || p.phase != .Down {return true}
	}
	if h.busy || ws.pointer.driving || ws.pointer.draining {return false}
	drain_pointer(ws,now)
	if ws.failed || ws.closed || dec.blocked(&ws.st) {return false}
	if p.phase == .Move && h.child_cap.active && p.button != h.child_cap.button {return false}
	ws.pointer.driving = true
	if !recovery {begin_pointer(ws,p)}
	handled := false
	if !ws.failed {handled = sw.host_pointer(h,p,now)}
	finish_pointer(ws)
	ws.pointer.driving = false
	drain_pointer(ws,now)
	return handled
}
