#+test
#+build darwin
package emaki_workspace_host

import "core:testing"
import dh "../document_host"
import sw "../strip_window"
import dec "./decision"
import strip "../strip"
import gtext "../../vendor/gekko/text"
import drawing "../drawing"

@(test)
visibility_matches_decision :: proc(t: ^testing.T) {
	ws: Workspace
	specs := [1]Pane_Spec{{kind=.Draw,title="Draw",width=strip.proportion(1,2)}}
	if !testing.expect_value(t, init(&ws,{},specs[:]),Error.None) {return}
	defer testing.expect_value(t, destroy(&ws), Error.None)
	b := ws.boxes[0]
	b.host_id = 42
	app: sw.App
	ws.app = &app
	for tier,i in ([3]sw.Tier{.Active,.Overscan,.Offscreen}) {
		pane_visibility(42,b,tier)
		row := dec.pane_of(&ws.st,1)
		testing.expect_value(t,row.tier,2 if tier == .Active else 1 if tier == .Overscan else 0)
		reserve_fixture(&ws,0,u64(i+1))
		token := ticket_pin(b,0,true)
		testing.expect(t,(token != nil) == (tier != .Offscreen))
		if token != nil {
			testing.expect_value(t,ticket_observation(b,token),sw.Retirement.Discard)
			ticket_finish(b,token)
			testing.expect(t,ticket_pin(b,0,true) == nil)
		}
	}
	testing.expect_value(t,b.lease_debt,0)
}

pointer_fixture :: proc(t: ^testing.T, ws: ^Workspace, app: ^sw.App, kind: Kind, allocator := context.allocator, second := false, second_kind := Kind.Document) -> bool {
	specs := [2]Pane_Spec{
		{kind=kind,title="Pointer",width=strip.proportion(1,2),doc_text="select this document text"},
		{kind=second_kind,title="Other",width=strip.proportion(1,2),doc_text="other document text"},
	}
	if !testing.expect_value(t,init(ws,{},specs[:1+int(second)],allocator),Error.None) {return false}
	h := &app.host
	env := sw.Env{text={make=test_text,destroy=test_drop_text}}
	if !testing.expect_value(t,sw.host_init(h,env,strip_config()),sw.Host_Status.Ok) {return false}
	m := sw.Metrics_In{width=960,height=600,scale=1,pixel_w=960,pixel_h=600,revision=1}
	sw.host_resize(h,m,0)
	if !testing.expect_value(t,attach(ws,app,0),Error.None) {return false}
	b := ws.boxes[0]
	for i in 0..<ws.nboxes {h.recs[i].ops.draw = nil} // real strip layout, no GPU
	sw.host_focus(h,true,0)
	ws.have_metrics = true
	ws.frame = {valid=true,seq=1,slot=-1}
	attempt,idx := sw.host_begin_attempt(h,0,1,m)
	if !testing.expect(t,attempt == .Go) {return false}
	testing.expect(t,sw.host_encoded(h,idx))
	sw.host_end_attempt(h,0)
	sw.host_reconcile(h,1)
	if h.lc.slots[idx].state == .Submitted {_ = sw.host_complete(h,idx,h.lc.slots[idx].inc,true)}
	frame_end(ws)
	if !testing.expect(t,ws.published && b.has_placement) {return false}
	return true
}

drop_pointer_fixture :: proc(t: ^testing.T, ws: ^Workspace, app: ^sw.App) {
	h := &app.host
	if h.owner == h {
		sw.host_close(h)
		testing.expect(t,sw.host_destroy(h))
	}
	ws.attached,ws.app = false,nil
	testing.expect_value(t,destroy(ws),Error.None)
}

@(test)
document_cancel_during_close :: proc(t: ^testing.T) {
	for withheld in ([2]bool{false,true}) {
		for inspect_return in ([2]bool{true,false}) {
			ws: Workspace
			app: sw.App
			defer drop_pointer_fixture(t,&ws,&app)
			if !pointer_fixture(t,&ws,&app,.Document) {return}
			h,b := &app.host,ws.boxes[0]
			at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
			if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},1)) {return}
			_ = route_pointer(&ws,{phase=.Move,pos=at+{65,0},any_button=true},2)
			if !testing.expect(t,h.child_cap.active && b.doc_drag && ws.st.held == 1) {return}
			if withheld {h.recs[0].ops.event = nil}
			if inspect_return {
				ws.closed = true
				_ = dec.apply(&ws.st,.shutdown,0,0,0,0)
				sw.host_close(h)
				testing.expect(t,!h.busy && !h.child_cap.active && b.doc_drag == withheld)
				testing.expect(t,ws.st.callback_borrow.kind == (0 if withheld else 7))
				testing.expect(t,ws.st.authorization.kind == (7 if withheld else 0))
				if withheld {
					receipt := h.cancel_returned
					testing.expect(t, receipt.source == .Close && receipt.capture.token == b.capture_token)
					testing.expect(t, ws.pointer.prepared == receipt && receipt.serial > 0)
				}
				drain_pointer(&ws,3)
			} else {
				close(&ws)
			}
			testing.expect(t,ws.st.stopped && !b.doc_drag && !h.child_cap.active && b.capture_token == 0)
			testing.expect(t,ws.st.callback_borrow.kind == 0 && ws.st.authorization.kind == 0)
			testing.expect(t,ws.failed == withheld && ws.first_err == (.Component if withheld else .None))
			drain_pointer(&ws,4)
			testing.expect(t,!route_pointer(&ws,{phase=.Up,pos=at},5) && ws.st.held == 0)
		}
	}
}

Close_Probe :: struct {
	withheld, confirmed, nested: bool,
	cancels: int,
}

// Reenter after the installed child has answered Down, before strip applies
// the reply. host_leave must cancel under the original Down borrow.
close_after_down :: proc(id: sw.Pane_Id, user: rawptr, event: sw.Event) -> sw.Reply {
	b := (^Pane_Box)(user)
	ws := b.ws
	p := (^Close_Probe)(context.user_ptr)
	reply := pane_event(id,user,event)
	if ev,ok := event.(sw.Pointer_Event); ok && ev.phase == .Down {
		p.confirmed = b.doc_drag && ws.st.held == 1 && ws.st.callback_borrow.kind == 6
		if p.withheld {ws.app.host.recs[0].ops.event = nil}
		close(ws)
		p.confirmed = p.confirmed && ws.app.host.pend_close && ws.st.authorization.kind == 7
	} else if _,cancel := event.(sw.Cancel_Event); cancel {
		p.cancels += 1
		p.nested = ws.st.callback_borrow.kind == 6 && ws.st.authorization.kind == 0 &&
		           ws.pointer.driving && !b.doc_drag && !ws.app.host.child_cap.active
	}
	return reply
}

@(test)
document_close_under_down :: proc(t: ^testing.T) {
	for withheld in ([2]bool{false,true}) {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t,&ws,&app)
		if !pointer_fixture(t,&ws,&app,.Document) {return}
		h,b := &app.host,ws.boxes[0]
		probe := Close_Probe{withheld=withheld}
		h.recs[0].ops.event = close_after_down
		at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
		{
			context.user_ptr = &probe
			_ = route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},1)
		}
		testing.expect(t,probe.confirmed && h.cnt.child_cancels == 1)
		testing.expect(t,probe.cancels == (0 if withheld else 1) && probe.nested == !withheld)
		testing.expect(t,ws.closed && ws.st.stopped && !b.doc_drag && !h.child_cap.active)
		testing.expect(t,ws.st.callback_borrow.kind == 0 && ws.st.authorization.kind == 0)
		testing.expect(t,ws.failed == withheld && ws.first_err == (.Component if withheld else .None))
	}
}

@(test)
stroke_and_cancel :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Draw) {return}
	h,b := &app.host,ws.boxes[0]
	count := len(drawing.shapes(&b.doc))
	at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
	hidden := pane_event(b.host_id,b,sw.Pointer_Event{phase=.Down,window={b.body_clip.x-1,at.y}})
	testing.expect(t,!hidden.handled && ws.st.held == 0)
	for pass in 0 ..< 2 {
		token := u64(pass+1)
		if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=token,click_count=1},1+u64(pass)*3)) {return}
		testing.expect(t,h.child_cap.active && ws.st.held == 1 && ws.st.token == token)
		_ = route_pointer(&ws,{phase=.Move,pos=at+{70,55},any_button=true},2+u64(pass)*3)
		if pass == 0 {
			pane_visibility(b.host_id,b,.Offscreen)
			testing.expect(t,ws.st.authorization.kind == 7 && ws.st.held == 0)
			drain_pointer(&ws,3)
			testing.expect(t,!h.child_cap.active && !ws.failed)
			pane_visibility(b.host_id,b,.Active)
			_ = route_pointer(&ws,{phase=.Up,pos=at+{100,90}},4)
			testing.expect(t,len(drawing.shapes(&b.doc)) == count && ws.st.authorization.kind == 0)
		} else {
			testing.expect(t,sw.host_enter(h))
			_ = pane_event(b.host_id,b,sw.Cancel_Event{token=1})
			_ = pane_event(b.host_id,b,sw.Pointer_Event{phase=.Up,token=1,window=at})
			testing.expect(t,ws.st.held == 1 && ws.st.token == token)
			_ = route_pointer(&ws,{phase=.Up,pos=at+{100,90}},5)
			_ = route_pointer(&ws,{phase=.Up,pos=at},6)
			testing.expect(t,ws.st.count == 1 && ws.pointer.ups[0].pos == at+{100,90} && h.pend_up == nil)
			sw.host_leave(h,6)
			drain_pointer(&ws,6)
			testing.expect(t,len(drawing.shapes(&b.doc)) == count+1 && ws.st.held == 0 && !ws.failed)
		}
	}
	// A loss wins before the primary Up. Every raw button still owes
	// one controller receipt, even though buttons 3..63 share a category.
	if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=3,click_count=1},7)) {return}
	testing.expect(t,sw.host_enter(h))
	queue_terminal(&ws,{},-1,true)
	for raw in 0 ..< 64 {
		p := sw.Pointer_In{phase=.Up,button=auto_cast min(3,raw),pos={f64(raw)+1,20}}
		queue_terminal(&ws,p,raw,false)
		queue_terminal(&ws,{phase=.Up,pos=at},raw,false)
	}
	testing.expect(t,ws.st.count == 65 && ws.st.queue[0].kind == 3)
	for raw in 0 ..< 64 {
		testing.expect(t,ws.st.queue[raw+1].button == u64(raw) && ws.pointer.ups[raw].pos.x == f64(raw)+1)
	}
	before := h.cnt.inputs
	sw.host_leave(h,8)
	drain_pointer(&ws,8)
	testing.expect(t,h.cnt.inputs == before+64 && ws.st.count == 0 && !h.child_cap.active)
	testing.expect(t,len(drawing.shapes(&b.doc)) == count+1 && !ws.failed)
	// A replacement press reaches the strip exactly once but may not
	// start a second child stroke, including after a synchronous loss drain.
	for lost,i in ([2]bool{false,true}) {
		token := u64(4+2*i)
		if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=token,click_count=1},9)) {return}
		press,inputs,cancels := ws.st.last_press,h.cnt.inputs,h.cnt.child_cancels
		_ = route_pointer(&ws,{phase=.Down,pos=at,token=token+1,click_count=1},9,0,lost)
		testing.expect(t,h.cnt.inputs == inputs+1 && h.cnt.child_cancels == cancels+1)
		testing.expect(t,ws.st.last_press == press && ws.st.held == 0 && !h.child_cap.active)
		_ = route_pointer(&ws,{phase=.Up,pos=at},9)
		testing.expect(t,len(drawing.shapes(&b.doc)) == count+1 && !ws.failed)
	}
	// Withholding the real Up callback expires the scope and aborts the stroke.
	if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=8,click_count=1},9)) {return}
	h.recs[0].ops.event = nil
	_ = route_pointer(&ws,{phase=.Up,pos=at+{100,90}},10)
	testing.expect(t,ws.failed && ws.first_err == .Component && ws.st.stopped)
	testing.expect(t,ws.st.callback_borrow.kind == 0 && ws.st.authorization.kind == 0)
	testing.expect(t,len(drawing.shapes(&b.doc)) == count+1)
}

test_text :: proc(_: rawptr, _: string, _: f64, _: [4]f32, _: [2]f64) -> (sw.Text_Made,bool) {
	return {sprite={ready=true},bytes=64,ascent=10,descent=3,advance=7},true
}

test_drop_text :: proc(_: rawptr, _: ^gtext.Sprite) {}

Resize_Probe :: struct {
	withheld, deferred, pinned: bool,
	observed, delivered: int,
}

resize_after_down :: proc(id: sw.Pane_Id, user: rawptr, event: sw.Event) -> sw.Reply {
	b := (^Pane_Box)(user)
	ws := b.ws
	h := &ws.app.host
	p := (^Resize_Probe)(context.user_ptr)
	if ev,ok := event.(sw.Pointer_Event); ok && ev.phase == .Down {
		reply := pane_event(id,user,event)
		workspace_resize(nil,ws.app,{width=900,height=600,scale=1,pixel_w=900,pixel_h=600,revision=2})
		a := ws.st.authorization
		p.deferred = h.pend_resize != nil && h.metrics.width == 960 && h.child_cap.active &&
		             h.child_cap.id == id && h.child_cap.token == ev.token && reply.capture == .Acquire &&
		             a.kind == 7 && a.key == 1 && a.token == ev.token && a.interval == b.capture_interval
		return reply
	}
	if ev,cancel := event.(sw.Cancel_Event); cancel {
		p.observed += 1
		a := ws.st.authorization
		// Inject permission at the adapter boundary. Strip has already
		// removed the record of capture, but still owns its registration.
		pane_destroy_cb(id,b)
		pane_destroy_cb(id,b)
		early := dec.apply(&ws.st,.endTerminalScope,a.key,0,a.token,a.interval)
		p.pinned = !h.child_cap.active && h.busy && h.metrics.width == 900 && a.token == ev.token &&
		           !early.terminal_missing && ws.st.authorization == a && ws.st.callback_borrow.kind == 6 &&
		           b.doc_drag && b.lease_debt == 0 && ws.dec_storage[0].permitted && ws.destroys == 0
		reply: sw.Reply
		if !p.withheld {
			reply = pane_event(id,user,event)
			if reply.handled {p.delivered += 1}
			duplicate := pane_event(id,user,event)
			p.pinned = p.pinned && !duplicate.handled && !b.doc_drag
		}
		_ = dec.apply(&ws.st,.unwindCallback,a.key,0,a.token,a.interval)
		_ = dec.apply(&ws.st,.unwindCallback,a.key,1,a.token+1,a.interval)
		p.pinned = p.pinned && ws.st.callback_borrow.kind == 6 && ws.destroys == 0
		return reply
	}
	return pane_event(id,user,event)
}

@(test)
document_resize_under_down :: proc(t: ^testing.T) {
	for withheld in ([2]bool{false,true}) {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t,&ws,&app)
		if !pointer_fixture(t,&ws,&app,.Document) {return}
		h,b := &app.host,ws.boxes[0]
		app.cfg.user = &ws
		probe := Resize_Probe{withheld=withheld}
		h.recs[0].ops.event = resize_after_down
		input := sw.Pointer_In{phase=.Down,pos={b.body_clip.x+30,b.body_clip.y+16},token=1,click_count=1}
		{
			context.user_ptr = &probe
			testing.expect(t,route_pointer(&ws,input,1))
		}
		// The injected permission retired this registration. Do not deliver
		// a second destroy from the fixture's remaining strip record.
		h.recs[0].ops = {}
		h.recs[0].user = nil
		testing.expect(t,probe.deferred && probe.pinned && probe.observed == 1)
		testing.expect(t,probe.delivered == (0 if withheld else 1))
		testing.expect(t,!h.busy && !ws.pointer.driving && !ws.pointer.draining)
		testing.expect(t,ws.pointer.prepared == sw.Cancel_Receipt{})
		if withheld {testing.expect(t,ws.st.stopped && ws.first_err == .Component)}
		drain_pointer(&ws,2)
		service_retirements(&ws)
		testing.expect(t,ws.failed == withheld && ws.destroys == 1 && ws.boxes[0] == nil)
		testing.expect(t,ws.st.callback_borrow.kind == 0 && ws.st.authorization.kind == 0)
	}
}

wrong_down_reply :: proc(s: ^dec.State, a: dec.Authority, outcome: i128) -> dec.Outcome {
	return dec.apply(s,.downReply,a.key,outcome,a.token+1,a.interval)
}

drop_down_reply :: proc(_: ^dec.State, _: dec.Authority, _: i128) -> dec.Outcome {
	return {}
}

unanswered_down :: proc(id: sw.Pane_Id, user: rawptr, event: sw.Event) -> sw.Reply {
	b := (^Pane_Box)(user)
	p := (^Close_Probe)(context.user_ptr)
	reply: sw.Reply
	if p.withheld {
		reply = dispatch_pane_event(id,user,event,drop_down_reply)
	} else {
		reply = dispatch_pane_event(id,user,event,wrong_down_reply)
	}
	s := &b.ws.st
	p.confirmed = s.stopped && b.ws.failed && s.callback_borrow.kind == 6 &&
	              s.authorization.kind == 0 && !b.doc_drag && b.capture_token == 0 &&
	              reply.capture == .Release && b.ws.app.host.busy
	return reply
}

@(test)
document_unanswered_down :: proc(t: ^testing.T) {
	for withheld in ([2]bool{false,true}) {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t,&ws,&app)
		if !pointer_fixture(t,&ws,&app,.Document) {return}
		h,b := &app.host,ws.boxes[0]
		probe := Close_Probe{withheld=withheld}
		h.recs[0].ops.event = unanswered_down
		at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
		{
			context.user_ptr = &probe
			_ = route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},1)
		}
		testing.expect(t,probe.confirmed && ws.first_err == .Component && !h.child_cap.active)
		testing.expect(t,ws.st.callback_borrow.kind == 0 && ws.st.offered == 0 && ws.st.held == 0)
		testing.expect(t,!route_pointer(&ws,{phase=.Down,pos=at,token=2,click_count=1},2))
	}
}

wrong_interval_reply :: proc(s: ^dec.State, a: dec.Authority, outcome: i128) -> dec.Outcome {
	return dec.apply(s,.downReply,a.key,outcome,a.token,a.interval+1)
}

interval_down_event :: proc(id: sw.Pane_Id, user: rawptr, event: sw.Event) -> sw.Reply {
	return dispatch_pane_event(id,user,event,wrong_interval_reply)
}

@(test)
document_wrong_interval_down_reply :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document) {return}
	h,b := &app.host,ws.boxes[0]
	h.recs[0].ops.event = interval_down_event
	at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
	_ = route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},1)
	testing.expect(t,ws.failed && ws.first_err == .Component && ws.st.stopped)
	testing.expect(t,!h.child_cap.active && !b.doc_drag && b.capture_token == 0)
	testing.expect(t,ws.st.callback_borrow.kind == 0 && ws.st.authorization.kind == 0)
	testing.expect(t,ws.st.offered == 0 && ws.st.held == 0)
}

Move_Revoke_Probe :: struct {
	closing, stale_release, pending, protected, settled: bool,
	cancels: int,
}

revoke_during_move :: proc(id: sw.Pane_Id, user: rawptr, event: sw.Event) -> sw.Reply {
	b := (^Pane_Box)(user)
	ws := b.ws
	h := &ws.app.host
	p := (^Move_Revoke_Probe)(context.user_ptr)
	if ev, ok := event.(sw.Pointer_Event); ok && ev.phase == .Move {
		reply := pane_event(id, user, event)
		saved := h.child_cap
		if p.closing {
			close(ws)
		} else {
			workspace_focus(nil, ws.app, false)
		}
		p.pending = h.busy && (h.pend_close if p.closing else h.pend_blur) &&
		            h.child_cap == saved && saved.active && b.doc_drag && p.cancels == 0 &&
		            ws.st.authorization.kind == 7 && ws.st.held == 0
		if p.stale_release {
			reply.capture = .Release
			reply = move_release(b, ev.token, reply)
		}
		p.protected = reply.capture == .None && b.capture_token == saved.token
		return reply
	}
	if ev, ok := event.(sw.Cancel_Event); ok {
		p.cancels += 1
		a := ws.st.authorization
		saved := h.canceling
		// Neither a busy host with no saved capture nor a loss receipt
		// may spend the pending lifecycle cancellation.
		h.canceling = {}
		absent := pane_event(id, user, event)
		h.canceling, h.cancel_loss = saved, true
		loss := pane_event(id, user, event)
		h.cancel_loss = false
		source := h.cancel_current.source
		h.cancel_current.source = .Pan
		wrong := pane_event(id,user,event)
		h.cancel_current.source = source
		p.protected = p.protected && !wrong.handled && !absent.handled && !loss.handled && b.doc_drag &&
		              ws.st.authorization == a && saved.id == id && saved.token == ev.token
		reply := pane_event(id, user, event)
		p.settled = reply.handled && !b.doc_drag && ws.st.callback_borrow == a &&
		            h.busy && !h.child_cap.active && !pane_event(id, user, event).handled
		return reply
	}
	return pane_event(id, user, event)
}

@(test)
document_move_revocation :: proc(t: ^testing.T) {
	for closing in ([2]bool{false, true}) {
		for stale in ([2]bool{false, true}) {
			ws: Workspace
			app: sw.App
			defer drop_pointer_fixture(t, &ws, &app)
			if !pointer_fixture(t, &ws, &app, .Document) {return}
			app.cfg.user = &ws
			h, b := &app.host, ws.boxes[0]
			at := [2]f64{b.body_clip.x+30, b.body_clip.y+16}
			if !testing.expect(t, route_pointer(&ws, {phase=.Down, pos=at, token=1, click_count=1}, 1)) {return}
			testing.expect(t, validate_held_capture(&ws))
			h.child_cap.token += 1
			testing.expect(t, !validate_held_capture(&ws))
			h.child_cap.token -= 1
			b.capture_interval += 1
			testing.expect(t, !validate_held_capture(&ws))
			b.capture_interval -= 1
			p := Move_Revoke_Probe{closing=closing, stale_release=stale}
			h.recs[0].ops.event = revoke_during_move
			{
				context.user_ptr = &p
				_ = route_pointer(&ws, {phase=.Move, pos=at+{45,0}, any_button=true}, 2)
			}
			h.recs[0].ops.event = pane_event
			testing.expect(t, p.pending && p.protected && p.settled && p.cancels == 1)
			testing.expect(t, !h.busy && !h.canceling.active && !h.cancel_loss && !h.child_cap.active)
			testing.expect(t, !ws.failed && !dec.blocked(&ws.st) && !b.doc_drag && b.capture_token == 0)
		}
	}
}

@(test)
document_remove_owns_cancel :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document) {return}
	h,b := &app.host,ws.boxes[0]
	at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
	if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},1)) {return}
	cap := h.child_cap
	// A busy unrelated call cannot mint a cancellation from the saved token.
	if !testing.expect(t,sw.host_enter(h)) {return}
	h.child_cap,h.canceling = {},cap
	reply := pane_event(b.host_id,b,sw.Cancel_Event{token=cap.token})
	h.child_cap,h.canceling = cap,{}
	sw.host_leave(h,2)
	testing.expect(t,!reply.handled && b.doc_drag && validate_held_capture(&ws) && ws.st.held == 1)
	if !testing.expect_value(t,sw.host_close_pane(h,cap.id,3),sw.Host_Status.Ok) {return}
	receipt := h.cancel_returned
	testing.expect(t,receipt.source == .Remove && receipt.capture == cap && receipt.serial == 1)
	testing.expect(t,!b.doc_drag && b.dead && !b.destroyed && ws.st.callback_borrow.kind == 7)
	testing.expect(t,ws.pointer.lifecycle_return == receipt && ws.st.held == 0)
	drain_pointer(&ws,4)
	testing.expect(t,!ws.failed && !dec.blocked(&ws.st) && h.cnt.child_cancels == 1)
}

@(test)
document_offscreen_revocation :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document) {return}
	h,b := &app.host,ws.boxes[0]
	at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
	if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},1)) {return}
	cap := h.child_cap
	if !testing.expect(t,sw.host_enter(h)) {return}
	pane_visibility(b.host_id,b,.Offscreen)
	drain_pointer(&ws,2)
	testing.expect(t,ws.st.authorization.kind == 7 && h.child_cap == cap && b.doc_drag)
	sw.host_leave(h,2)
	drain_pointer(&ws,3)
	testing.expect(t,h.cancel_returned.source == .Revoke && h.cancel_returned.capture == cap)
	testing.expect(t,!ws.failed && !b.doc_drag && !dec.blocked(&ws.st) && !h.child_cap.active)
}

@(test)
document_stale_cancel_return :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document) {return}
	h,b := &app.host,ws.boxes[0]
	at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
	if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},1)) {return}
	if !testing.expect(t,sw.host_enter(h)) {return}
	sw.host_focus(h,false,2)
	testing.expect(t,h.pend_blur && h.child_cap.active && b.doc_drag)
	sw.host_leave(h,2)
	saved := h.cancel_returned
	a := ws.st.callback_borrow
	testing.expect(t,!h.busy && h.leaving == 0 && saved.source == .Blur && a.kind == 7)
	h.cancel_returned.serial -= 1
	drain_pointer(&ws,3)
	testing.expect(t,ws.failed && ws.first_err == .Component && ws.st.callback_borrow == a)
	h.cancel_returned = saved
	drain_pointer(&ws,4)
	testing.expect(t,!dec.blocked(&ws.st) && ws.pointer.lifecycle_return == sw.Cancel_Receipt{})
}

@(test)
document_revocation_refuses_wrong_strip_token :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Document) {return}
	h, b := &app.host, ws.boxes[0]
	at := [2]f64{b.body_clip.x+30, b.body_clip.y+16}
	if !testing.expect(t, route_pointer(&ws, {phase=.Down, pos=at, token=1, click_count=1}, 1)) {return}
	if !testing.expect(t, sw.host_enter(h)) {return}
	pane_visibility(b.host_id, b, .Offscreen)
	a := ws.st.authorization
	cap := h.child_cap
	if !testing.expect(t, a.kind == 7 && cap.active) {return}
	sw.host_leave(h, 2)
	h.child_cap.token += 1
	drain_pointer(&ws, 3)
	testing.expect(t, ws.failed && ws.first_err == .Component)
	testing.expect(t, ws.st.authorization == a && ws.st.callback_borrow.kind == 0)
	testing.expect(t, b.doc_drag && b.capture_token == cap.token && !b.destroyed)
	h.child_cap = cap
	drain_pointer(&ws, 4)
}

@(test)
document_revocation_refuses_missing_strip_owner :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Document) {return}
	h, b := &app.host, ws.boxes[0]
	at := [2]f64{b.body_clip.x+30, b.body_clip.y+16}
	if !testing.expect(t, route_pointer(&ws, {phase=.Down, pos=at, token=1, click_count=1}, 1)) {return}
	if !testing.expect(t, sw.host_enter(h)) {return}
	pane_visibility(b.host_id, b, .Offscreen)
	a := ws.st.authorization
	cap := h.child_cap
	if !testing.expect(t, a.kind == 7 && cap.active) {return}
	sw.host_leave(h, 2)
	h.child_cap = {}
	drain_pointer(&ws, 3)
	testing.expect(t, ws.failed && ws.first_err == .Component)
	testing.expect(t, ws.st.authorization == a && ws.st.callback_borrow.kind == 0)
	testing.expect(t, b.doc_drag && b.capture_token == cap.token && !b.destroyed)
	h.child_cap = cap
	drain_pointer(&ws, 4)
}

@(test)
missing_cancel_requires_matching_return :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document) {return}
	h,b := &app.host,ws.boxes[0]
	at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
	if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},1)) {return}
	h.recs[0].ops.event = nil
	sw.host_focus(h,false,2)
	saved,a := h.cancel_returned,ws.st.authorization
	testing.expect(t,saved.source == .Blur && !h.child_cap.active && a.kind == 7 && b.doc_drag)
	h.cancel_returned.serial -= 1
	drain_pointer(&ws,3)
	testing.expect(t,ws.failed && ws.st.authorization == a && b.doc_drag && !b.destroyed)
	h.cancel_returned = saved
	drain_pointer(&ws,4)
	testing.expect(t,!b.doc_drag && !dec.blocked(&ws.st) && ws.pointer.prepared == sw.Cancel_Receipt{})
}

@(test)
document_missing_terminal_requires_operation_return :: proc(t: ^testing.T) {
	Case :: enum {Up, Loss, Revoke, Unprepared_Loss, Unprepared_Revoke, Wrong_Button}
	for scenario in Case {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t,&ws,&app)
		if !pointer_fixture(t,&ws,&app,.Document) {return}
		h,b := &app.host,ws.boxes[0]
		at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
		if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},1)) {return}
		cap := h.child_cap
		h.recs[0].ops.event = nil
		unprepared := scenario == .Unprepared_Loss || scenario == .Unprepared_Revoke
		if unprepared {h.recs[0].ops.before_cancel = nil}
		switch scenario {
		case .Revoke,.Unprepared_Revoke:
			if !testing.expect(t,sw.host_enter(h)) {return}
			pane_visibility(b.host_id,b,.Offscreen)
			sw.host_leave(h,2)
		case .Loss,.Unprepared_Loss:
			queue_terminal(&ws,{},-1,true)
		case .Up,.Wrong_Button:
			// The queue identifies a primary up. The corrupted payload releases
			// another button and cannot consume the actual primary capture.
			queue_terminal(&ws,{phase=.Up,pos=at,button=.Right if scenario == .Wrong_Button else .Left},0,false)
		}
		drain_pointer(&ws,3)
		testing.expect(t,ws.failed && ws.first_err == .Component)
		if unprepared || scenario == .Wrong_Button {
			a := ws.st.authorization
			testing.expect(t,a.kind != 0 && a.token == cap.token && b.doc_drag && !b.destroyed)
			testing.expect(t,h.child_cap.active == (scenario == .Wrong_Button))
			h.recs[0].ops = {}
			h.recs[0].user = nil
			pane_destroy_cb(b.host_id,b)
			a.blocked = true
			testing.expect(t,ws.dec_storage[0].permitted && ws.boxes[0] == b && ws.destroys == 0 &&
			                 ws.st.authorization == a && b.lease_debt == 0)
			// Fault injection stopped the host with an unprovable dispatch.
			// End only this fixture's artificial scope after observing the pin.
			h.child_cap = {}
			expire_terminal(&ws,a)
			finish_pointer(&ws)
			testing.expect(t,ws.destroys == 1 && ws.boxes[0] == nil)
		} else {
			testing.expect(t,ws.boxes[0] == b && !b.doc_drag)
		}
		testing.expect(t,!dec.blocked(&ws.st) && !h.child_cap.active)
	}
}

// Exercise the strip's real replay path, including its busy/leave bracket.
@(test)
synthetic_publication_and_endpoints :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document) {return}
	b,h := ws.boxes[0],&app.host
	r := b.body_clip
	for mode in 0..<6 {
		h.replay = {target=b.host_id,instance=h.ctl.instance,generation=h.ctl.epoch}
		h.replay.down.pos = {f32(r.x+30),f32(r.y+16)}
		h.replay.up.pos = {f32(r.x+60),f32(r.y+16)}
		switch mode {
		case 0: h.replay.down.pos.y = f32(r.y-1)
		case 1: h.replay.up.pos.y = f32(r.y-1)
		case 2: ws.metrics.revision += 1
		case 3: ws.metrics_suspended = true
		case 4: h.replay.generation += 1
		}
		before := h.cnt.replays
		h.replay_has = true
		sw.host_replay_run(h,1)
		testing.expectf(t,h.cnt.replays == before + int(mode != 4),"mode %d must exercise the intended gate",mode)
		ws.metrics = ws.published_metrics
		ws.metrics_suspended = false
		testing.expectf(t,ws.admitted_clicks == u64(mode == 5),"mode %d admitted %d",mode,ws.admitted_clicks)
		sel,ok := dh.selection_bytes(&b.doc_host)
		testing.expectf(t,ok && (sel.anchor < sel.head) == (mode == 5),"mode %d selection %v",mode,sel)
		testing.expect(t,!b.doc_drag && !h.child_cap.active && ws.click.owner == nil)
	}
}

@(test)
synthetic_down_waits_for_matching_replay :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document) {return}
	b,h := ws.boxes[0],&app.host
	at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
	h.replay = {target=b.host_id,instance=h.ctl.instance,generation=h.ctl.epoch}
	h.replay.down.pos = {f32(at.x),f32(at.y)}
	h.replay.up.pos = h.replay.down.pos
	h.busy = true
	down := sw.Pointer_Event{phase=.Down,source=.Synthetic,button=.Left,window=at}
	up := down
	up.phase = .Up
	reply := pane_event(b.host_id,b,down)
	testing.expect(t,!reply.handled && !reply.damage && !b.doc_drag && ws.click.owner == b)
	h.cnt.replays += 1
	_ = pane_event(b.host_id,b,up)
	testing.expect(t,ws.click.owner == nil && ws.admitted_clicks == 0)
	_ = pane_event(b.host_id,b,down)
	h.busy = false
	drain_pointer(&ws,1)
	testing.expect(t,ws.click.owner == nil)
	if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},2)) {return}
	cap := h.child_cap
	h.replay_has = true
	sw.host_replay_run(h,3)
	testing.expect(t,ws.admitted_clicks == 0 && b.doc_drag && cap == h.child_cap)
	_ = route_pointer(&ws,{phase=.Up,pos=at,token=1,click_count=1},4)
}

// A delayed pair must not survive losing and regaining window focus,
// even if its strip generation, target, coordinates and replay id match.
@(test)
synthetic_activation_interval :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document) {return}
	b,h := ws.boxes[0],&app.host
	at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
	h.replay = {target=b.host_id,instance=h.ctl.instance,generation=h.ctl.epoch}
	h.replay.down.pos = {f32(at.x),f32(at.y)}
	h.replay.up.pos = h.replay.down.pos
	h.busy = true
	down := sw.Pointer_Event{phase=.Down,source=.Synthetic,button=.Left,window=at}
	up := down
	up.phase = .Up
	_ = pane_event(b.host_id,b,down)
	testing.expect(t,ws.click.owner == b)
	start := ws.st.interval
	_ = dec.apply(&ws.st,.window,0,0,0,0)
	_ = dec.apply(&ws.st,.window,0,1,0,0)
	testing.expect(t,ws.st.active && ws.st.interval == start+1)
	stale := pane_event(b.host_id,b,up)
	testing.expect(t,!stale.handled && !stale.damage && ws.admitted_clicks == 0 && ws.click.owner == nil)
	_ = dec.apply(&ws.st,.window,0,0,0,0)
	_ = pane_event(b.host_id,b,down)
	testing.expect(t,ws.click.owner == nil)
	_ = dec.apply(&ws.st,.window,0,1,0,0)
	_ = pane_event(b.host_id,b,up)
	testing.expect(t,ws.admitted_clicks == 0 && !b.doc_drag)
	_ = pane_event(b.host_id,b,down)
	_ = pane_event(b.host_id,b,up)
	h.busy = false
	testing.expect(t,ws.admitted_clicks == 1 && !b.doc_drag && !h.child_cap.active)
}

@(test)
synthetic_pair_in_physical_unwind :: proc(t: ^testing.T) {
	for capture in ([2]bool{false,true}) {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t,&ws,&app)
		if !pointer_fixture(t,&ws,&app,.Code,second=true) {return}
		left,right,h := ws.boxes[0],ws.boxes[1],&app.host
		at := [2]f64{left.body_clip.x+90,left.body_clip.y+16}
		if capture && !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},2)) {return}
		cap := h.child_cap
		held := ws.st.authorization
		r := right.body_clip
		h.replay = {target=right.host_id,instance=h.ctl.instance,generation=h.ctl.epoch}
		h.replay.down.pos = {f32(r.x+30),f32(r.y+16)}
		h.replay.up.pos = {f32(r.x+70),f32(r.y+16)}
		h.replay_has = true
		_ = route_pointer(&ws,{phase=.Move,pos=at,any_button=capture},3)
		sel,ok := dh.selection_bytes(&right.doc_host)
		testing.expectf(t,ws.admitted_clicks == 1 && ok && sel.head > sel.anchor && !right.doc_drag,
			"capture %v delivered %d dropped %d admitted %d selection %v",capture,h.cnt.replays,h.cnt.replays_dropped,ws.admitted_clicks,sel)
		testing.expect(t,cap == h.child_cap && held == ws.st.authorization && left.adapter.dragging == capture)
		if capture {_ = route_pointer(&ws,{phase=.Up,pos=at,token=1},4)}
	}
}
