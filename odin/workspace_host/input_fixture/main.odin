#+build darwin
package main

import "core:fmt"
import "core:os"
import host "emaki:workspace_host"
import dec "emaki:workspace_host/decision"
import strip "emaki:strip"
import sw "emaki:strip_window"
import win "../../../vendor/gekko/window"

// Interpose only at the Document's registered reply boundary. The native
// selector, strip dispatch, local edit and callback unwind all run normally.
Probe :: struct {
	mode: string,
	downs, cancels: int,
	token, interval: u64,
	observed, settled, offscreen: bool,
	before: int,
	at: [2]f64,
	callbacks: int,
	scope: dec.Authority,
	outcome: i128,
	reply_token: u64,
}

record :: proc(a: dec.Authority, outcome: i128, token: u64) {
	p := (^Probe)(context.user_ptr)
	p.callbacks += 1
	p.scope,p.outcome,p.reply_token = a,outcome,token
}

drop :: proc(_: ^dec.State, a: dec.Authority, outcome: i128) -> dec.Outcome {
	record(a,outcome,0)
	return {}
}

wrong :: proc(s: ^dec.State, a: dec.Authority, outcome: i128) -> dec.Outcome {
	token := a.token+1
	record(a,outcome,token)
	return dec.apply(s,.downReply,a.key,outcome,token,a.interval)
}

event :: proc(id: sw.Pane_Id, user: rawptr, e: sw.Event) -> sw.Reply {
	b := (^host.Pane_Box)(user)
	ws := b.ws
	p := (^Probe)(ws.cfg.user)
	h := &ws.app.host
	if ev,down := e.(sw.Pointer_Event); down && ev.phase == .Down {
		p.downs += 1
		p.token = ev.token
		if ev.source != .Physical || !h.busy || !ws.pointer.driving || win.synthetic_event(ws.app.win) == nil {return {}}
		reply: sw.Reply
		switch p.mode {
		case "offscreen": reply = host.pane_event(id,user,e)
		case "missing":
			context.user_ptr = p
			reply = host.dispatch_pane_event(id,user,e,drop)
		case "wrong":
			context.user_ptr = p
			reply = host.dispatch_pane_event(id,user,e,wrong)
		case "resize","withheld":
			reply = host.pane_event(id,user,e)
			if !b.doc_drag || reply.capture != .Acquire {return {}}
			m := ws.metrics
			m.revision += 1
			m.width -= 20
			m.pixel_w -= int(20*m.scale)
			host.workspace_resize(ws.app.win,ws.app,m)
		}
		a := ws.st.callback_borrow
		p.interval = a.interval
		p.observed = a.kind == 6 && a.token == p.token && a.key == ws.dec_keys[0] && ws.destroys == 0
		if p.mode == "offscreen" {
			p.observed = p.observed && b.doc_drag && reply.capture == .Acquire && h.child_cap.active
		} else if p.mode == "resize" || p.mode == "withheld" {
			p.observed = p.observed && h.pend_resize != nil && ws.st.authorization.kind == 7 && b.doc_drag
		} else {
			p.observed = p.observed && p.callbacks == 1 && p.scope == a && p.outcome == 2 &&
			             p.reply_token == (p.token+1 if p.mode == "wrong" else 0) &&
			             ws.failed && ws.st.stopped && !b.doc_drag &&
			             ws.st.authorization.kind == 0 && b.capture_token == 0 && reply.capture == .Release
		}
		return reply
	}
	if cancel,ok := e.(sw.Cancel_Event); ok {
		p.cancels += 1
		p.observed = p.observed && h.busy && !h.child_cap.active && b.doc_drag &&
		             (ws.st.callback_borrow.kind == 6 if p.mode != "offscreen" else p.offscreen && ws.pointer.draining && ws.pointer.prepared.source == .Revoke) &&
		             ws.pointer.prepared.capture.token == p.token &&
		             cancel.token == p.token && ws.st.authorization.interval == p.interval
		if p.mode == "withheld" {return {}}
	}
	return host.pane_event(id,user,e)
}

visibility :: proc(id: sw.Pane_Id, user: rawptr, tier: sw.Tier) {
	b := (^host.Pane_Box)(user)
	ws := b.ws
	p := (^Probe)(ws.cfg.user)
	host.pane_visibility(id,user,tier)
	if tier == .Offscreen {
		p.offscreen = ws.app.host.busy && b.doc_drag && ws.st.authorization.kind == 7 &&
		              ws.st.authorization.token == p.token && ws.app.host.child_cap.active
	}
}

tick :: proc(ws: ^host.Workspace, app: ^sw.App, now: u64) -> bool {
	h,p := &app.host,(^Probe)(ws.cfg.user)
	if now > 20000 || ws.failed || h.failed {win.request_close(app.win);return false}
	if !h.active {host.workspace_focus(app.win,app,true);return true}
	if !ws.published || h.lc.ack < h.lc.demand || sw.lc_occupied(&h.lc) != 0 ||
	   !h.hits_ok || h.anim || h.sched.has || h.cnt.completions == 0 {return true}
	b := ws.boxes[0]
	i := sw.find_rec(h,b.host_id)
	if p.mode == "offscreen" && p.downs != 0 {
		p.settled = p.offscreen && int(h.cnt.completions) > p.before && b.tier == .Offscreen &&
		            !b.doc_drag && !h.child_cap.active && !dec.blocked(&ws.st) && ws.st.held == 0 &&
		            h.cancel_returned.source == .Revoke && h.cancel_returned.capture.token == p.token &&
		            ws.pointer.prepared == sw.Cancel_Receipt{} && !host.current_body(b,p.at)
		fmt.eprintfln("INPUT down=%d cancel=%d token=%d interval=%d observed=%v settled=%v error=%v",
		              p.downs,p.cancels,p.token,p.interval,p.observed,p.settled,ws.first_err)
		win.request_close(app.win)
		return false
	}
	if i < 0 || h.recs[i].user != b || h.recs[i].ops.event != host.pane_event {win.request_close(app.win);return false}
	r := b.body_clip
	p.at = {r.x+30,r.y+16}
	if !host.current_body(b,p.at) {win.request_close(app.win);return false}
	h.recs[i].ops.event = event
	sent := win.send_synthetic_mouse(app.win,.Down,p.at.x,p.at.y)
	if p.mode == "offscreen" && sent && p.observed {
		h.recs[i].ops.visibility = visibility
		p.before = int(h.cnt.completions)
		if host.focus(ws,ws.dec_keys[2],now) == .None {return true}
	}
	if i < len(h.recs) && h.recs[i].user == b {h.recs[i].ops.event = host.pane_event}
	p.settled = sent && ws.boxes[0] == b && !b.doc_drag && !h.child_cap.active && !h.busy &&
	            !dec.blocked(&ws.st) && ws.st.held == 0 && ws.st.offered == 0 &&
	            !ws.pointer.driving && !ws.pointer.draining && ws.pointer.prepared == sw.Cancel_Receipt{}
	fmt.eprintfln("INPUT down=%d cancel=%d token=%d interval=%d observed=%v settled=%v error=%v",
	              p.downs,p.cancels,p.token,p.interval,p.observed,p.settled,ws.first_err)
	win.request_close(app.win)
	return false
}

main :: proc() {
	if len(os.args) != 2 {os.exit(2)}
	mode := os.args[1]
	if mode != "offscreen" && mode != "wrong" && mode != "missing" && mode != "resize" && mode != "withheld" {os.exit(2)}
	p := Probe{mode=mode}
	specs := [?]host.Pane_Spec{{kind=.Document,title="Document",doc_text="編集対象 document",width=strip.proportion(1,1)},
		{kind=.Draw,title="Sketch",width=strip.proportion(1,1)},
		{kind=.Code,title="Source",width=strip.proportion(1,1)}}
	ws: host.Workspace
	count := 3 if mode == "offscreen" else 1
	if host.init(&ws,{user=&p},specs[:count]) != .None {os.exit(1)}
	r,ok := host.run_window(&ws,{title="Emaki input",width=800,height=600,smoke=true,tick=tick,inert_required={.Init,.Service,.Draw,.Close}})
	stopped := ws.close_returned && ws.app == nil && !ws.attached
	clean := host.destroy(&ws)
	fmt.eprintfln("INPUT closed=%v cleanup=%v released=%d submitted=%d finished=%d failed=%d",
	              stopped,clean,r.released,r.submitted,r.finished,r.failed)
	if !stopped || clean != .None || !p.observed || !p.settled || p.token == 0 || p.interval == 0 ||
	   p.downs != 1 || p.cancels != int(mode == "resize" || mode == "withheld" || mode == "offscreen") ||
	   ok != (mode == "resize" || mode == "offscreen") || r.first_err != (.None if ok else .Component) ||
	   r.released != count || r.submitted <= 0 || r.finished != r.submitted || r.failed != 0 {os.exit(1)}
	fmt.println("WORKSPACE_INPUT_OK",mode)
}
