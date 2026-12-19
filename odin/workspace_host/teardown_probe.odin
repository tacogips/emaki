#+build darwin
package emaki_workspace_host

import "core:fmt"
import win "../../vendor/gekko/window"
import sw "../strip_window"
import dec "./decision"

TEARDOWN_FIXTURE :: #config(WORKSPACE_TEARDOWN_FIXTURE,false)
teardown_trace :: fmt.eprintfln

// Record the one outstanding Draw ticket alongside Document's input.
// The Gekko completion barrier precedes close; strip retirement follows it.
Teardown_Probe :: struct {
	discard, armed, bad, refuse_destroy: bool,
	seq: u32,
	inc, token, interval, key: u64,
	slot: int,
	step, cancels, retired, checks: int,
	ids: [5]sw.Pane_Id,
	permission, destroyed: [5]int,
}

probe_of :: proc(ws: ^Workspace) -> ^Teardown_Probe {
	return (^Teardown_Probe)(ws.cfg.user)
}

observe_step :: proc(p: ^Teardown_Probe, step: int, ok: bool) {
	if step != p.step+1 || !ok {
		fmt.eprintfln("teardown order failure previous=%d step=%d condition=%v",p.step,step,ok)
		p.bad = true
	}
	p.step = step
}

held_at_close :: proc(ws: ^Workspace) -> bool {
	p := probe_of(ws)
	b := ws.boxes[0]
	c := ws.app.host.child_cap
	return !ws.closed && !ws.failed && ws.st.active && ws.destroys == 0 &&
	       b.doc_drag && b.capture_token == p.token && b.capture_interval == p.interval &&
	       c.active && c.id == b.host_id && c.token == p.token && c.button == .Left &&
	       ws.st.held == p.key && ws.st.token == p.token && !dec.blocked(&ws.st)
}

teardown_tick :: proc(ws: ^Workspace, app: ^sw.App, now: u64) -> bool {
	p,h := probe_of(ws),&app.host
	if now > 20000 || ws.failed || h.failed {p.bad = true;win.request_close(app.win);return false}
	if p.armed {return true}
	if !h.active {workspace_focus(app.win,app,true);return true}
	if !ws.published || h.lc.ack < h.lc.demand || sw.lc_occupied(&h.lc) != 0 ||
	   !h.hits_ok || h.anim || h.sched.has || h.cnt.completions == 0 {return true}
	for b,i in ws.boxes[:ws.nboxes] {
		p.ids[i] = b.host_id
		for prev in p.ids[:i] {if prev == b.host_id {p.bad = true}}
	}
	b := ws.boxes[0]
	r := b.body_clip
	if !win.send_synthetic_mouse(app.win,.Down,r.x+30,r.y+16) ||
	   !win.send_synthetic_mouse(app.win,.Drag,r.x+105,r.y+36) {p.bad = true}
	p.key,p.token,p.interval = ws.dec_keys[0],b.capture_token,b.capture_interval
	p.armed = true
	observe_step(p,1,held_at_close(ws) && p.token != 0 && h.cnt.child_cancels == 0)
	sw.host_damage(h)
	return true
}

teardown_draw :: proc(w: ^win.Window, user: rawptr, frame: win.Frame) -> bool {
	ws := (^Workspace)((^sw.App)(user).cfg.user)
	p := probe_of(ws)
	ok := workspace_draw(w,user,frame)
	if !ok || !p.armed || p.seq != 0 {return ok}
	draw := ws.boxes[1]
	for s,i in draw.slots {
		if !s.active || s.sequence != frame.sequence {continue}
		p.seq,p.inc,p.slot = s.sequence,s.incarnation,i
		fmt.eprintfln("WORKSPACE_OBS draw seq=%d inc=%d slot=%d id=%d",s.sequence,s.incarnation,i,draw.host_id)
		observe_step(p,2,held_at_close(ws) && draw.lease_debt == 1 && p.inc != 0)
		if p.discard {win.request_close(w)}
		break
	}
	return ok
}

teardown_disposition :: proc(user: rawptr, seq: u32, committed: bool) {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	p := probe_of(ws)
	if p.seq == 0 {return}
	gpu := win.gpu_snapshot(app.win)
	fmt.eprintfln("WORKSPACE_OBS disposition seq=%d committed=%v submitted=%d",seq,committed,gpu.submitted)
	observe_step(p,3,seq == p.seq && committed == !p.discard && held_at_close(ws) &&
	             gpu.submitted == (seq if committed else seq-1))
	if committed {win.request_close(app.win)}
}

check_stopped :: proc(ws: ^Workspace) {
	p,h := probe_of(ws),&ws.app.host
	inputs,events,token := h.cnt.inputs,h.cnt.child_events,h.next_token
	press,count := ws.st.last_press,ws.st.count
	debt := ws.boxes[1].lease_debt
	w := ws.app.win
	// Native delegates are already disconnected. Enter the actual
	// Gekko dispatch gates directly so each refusal is observable.
	mouse := win.window_deliver_pointer(w,{kind=.Down,x=32,y=72})
	consumed,key := win.window_deliver_key(w,{kind=.Down,key_code=7})
	up := route_pointer(ws,{phase=.Up,pos={32,72}},0)
	if mouse || consumed || key || up || !ws.closed || !ws.st.stopped ||
	   inputs != h.cnt.inputs || events != h.cnt.child_events || token != h.next_token ||
	   press != ws.st.last_press || count != ws.st.count || debt != ws.boxes[1].lease_debt {
		p.bad = true
	}
	p.checks += 1
}
