#+build darwin
package emaki_workspace_host

import "base:intrinsics"
// Only the fixture build below uses these. The package links them through its other files.
@(require) import "core:fmt"
@(require) import ime "../../vendor/gekko/ime"
@(require) import win "../../vendor/gekko/window"
@(require) import sw "../strip_window"
@(require) import dec "./decision"

TEARDOWN_FIXTURE :: #config(WORKSPACE_TEARDOWN_FIXTURE,false)

// The probe callbacks cast Config.user to a ^Teardown_Probe, so none of this exists outside the
// fixture build. A consumer sees only the record and the tick it installs.
when TEARDOWN_FIXTURE {
	@(private)
	teardown_trace :: proc(format: string, args: ..any) {fmt.eprintfln(format,..args)}

	// Record the one outstanding Draw ticket alongside Document's input.
	// The Gekko completion barrier precedes close; strip retirement follows it.
	Teardown_Probe :: struct {
		discard, armed, bad: bool,
		retry_key: u64,
		retry_seq: u32,
		retry_frames, retries: int,
		retry_published: bool,
		fault: string,
		orphan: ime.Session,
		seq: u32,
		inc, token, interval, key: u64,
		slot: int,
		step, cancels, retired, checks: int,
		ids: [5]sw.Pane_Id,
		permission, released, destroyed: [5]int,
	}

	@(private)
	probe_of :: proc(ws: ^Workspace) -> ^Teardown_Probe {
		return (^Teardown_Probe)(ws.cfg.user)
	}

	@(private)
	observe_step :: proc(p: ^Teardown_Probe, step: int, ok: bool) {
		if step != p.step+1 || !ok {
			fmt.eprintfln("teardown order failure previous=%d step=%d condition=%v",p.step,step,ok)
			p.bad = true
		}
		p.step = step
	}

	@(private)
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
		// At idle, force a pinned draw and retire the consumer timer. The
		// deferred draw must arrange its own wake before the pin is dropped.
		if p.retry_key == 0 {
			if dec.focus(&ws.st) != ws.dec_keys[2] {
				if focus(ws,ws.dec_keys[2],now) != .None {p.bad = true;win.request_close(app.win)}
				return true
			}
			p.retry_key = dec.focus(&ws.st)
			_ = dec.apply(&ws.st,.imeBegin,p.retry_key,1,0,0)
			if !has_ime_pin(ws) {p.bad = true;win.request_close(app.win);return false}
			p.retry_frames = h.cnt.frames
			sw.host_damage(h)
			return false
		}
		if !p.retry_published {p.bad = true;win.request_close(app.win);return false}
		if dec.focus(&ws.st) != ws.dec_keys[0] {
			if focus(ws,ws.dec_keys[0],now) != .None {p.bad = true;win.request_close(app.win)}
			return true
		}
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
		teardown_trace("WORKSPACE_OBS held id=%d key=%d token=%d interval=%d",b.host_id,p.key,p.token,p.interval)
		observe_step(p,1,held_at_close(ws) && p.token != 0 && h.cnt.child_cancels == 0)
		sw.host_damage(h)
		return true
	}

	@(private)
	teardown_draw :: proc(w: ^win.Window, user: rawptr, frame: win.Frame) -> bool {
		ws := (^Workspace)((^sw.App)(user).cfg.user)
		p := probe_of(ws)
		if p.retry_key != 0 && p.retry_seq == 0 {
			if ws.schedule.consumer || ws.schedule.service != {} || service_needed(ws) {p.bad = true}
		}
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

	@(private)
	teardown_disposition :: proc(user: rawptr, seq: u32, committed: bool) {
		app := (^sw.App)(user)
		ws := (^Workspace)(app.cfg.user)
		p := probe_of(ws)
		if p.retry_key != 0 && !p.retry_published {
			h,s := &app.host,&ws.schedule
			if p.retry_seq == 0 {
				p.retry_seq = seq
				// Unattended sessions own no service timer: the hook serves the same demand.
				serviced := service_needed(ws) if ws.unattended else win.timer_active(&s.service)
				isolated := !committed && app.win.frame_deferral == .Waiting && ws.retry_display &&
				            serviced && !s.consumer && s.wheel == nil && !sw.host_needs_service(h) &&
				            h.cnt.frames == p.retry_frames && has_ime_pin(ws)
				fmt.eprintfln("WORKSPACE_OBS waiting seq=%d frames=%d isolated=%v",seq,h.cnt.frames,isolated)
				if !isolated {p.bad = true;win.request_close(app.win);return}
				_ = dec.apply(&ws.st,.imeEnd,p.retry_key,0,0,0)
				return
			}
			p.retry_published = committed && seq == p.retry_seq && !ws.retry_display && !s.consumer &&
			                    app.win.frame_deferral == .None && p.retries == 1 && ws.published &&
			                    ws.published_generation == h.hits_gen && h.cnt.frames == p.retry_frames+1
			fmt.eprintfln("WORKSPACE_OBS retry seq=%d frames=%d wakes=%d published=%v",seq,h.cnt.frames,p.retries,p.retry_published)
			if !p.retry_published {p.bad = true;win.request_close(app.win);return}
			s.consumer = true
			service_ensure(ws)
			return
		}
		if p.seq == 0 {return}
		gpu := win.gpu_snapshot(app.win)
		fmt.eprintfln("WORKSPACE_OBS disposition seq=%d committed=%v submitted=%d",seq,committed,gpu.submitted)
		observe_step(p,3,seq == p.seq && committed == !p.discard && held_at_close(ws) &&
		             gpu.submitted == (seq if committed else seq-1))
		if committed {win.request_close(app.win)}
	}

	@(private)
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

	@(private)
	// Move the actual Draw destruction callback to the permission-first
	// boundary. No input is possible and the outstanding Custom_Op still
	// owns the ticket. The stock strip must not call this adapter twice.
	inject_early_permission :: proc(p: ^Teardown_Probe, ws: ^Workspace) {
		h,b := &ws.app.host,ws.boxes[1]
		i := sw.find_rec(h,p.ids[1])
		if p.bad || p.step != 8 || i < 0 || h.recs[i].focused || h.recs[i].refs != 1 ||
		   h.recs[i].user != b || h.recs[i].ops.destroy != pane_destroy_cb ||
		   b.lease_debt != 1 || !b.slots[p.slot].active || !ws.closed || !ws.st.stopped {
			close_fatal("early permission preconditions")
		}
		cb := h.recs[i].ops.destroy
		h.recs[i].ops,h.recs[i].user = {},nil
		teardown_trace("WORKSPACE_OBS inject permission id=%d debt=%d",b.host_id,b.lease_debt)
		cb(b.host_id,b)
		if ws.boxes[1] != b || !b.dead || b.releasable || ws.destroys != 0 ||
		   p.permission[1] != 1 || p.released[1] != 0 {close_fatal("early release")}
	}

	@(private)
	// Simulate a lost strip receipt only after Gekko has finished the
	// submission and the real Metal callback has published its success.
	inject_close_fault :: proc(p: ^Teardown_Probe, app: ^sw.App) {
		if p.fault == "commit" || p.fault == "discard" {return}
		snap := win.gpu_snapshot(app.win)
		slot := &app.host.slots[p.slot]
		if p.bad || p.step != 8 || !snap.settled || snap.submitted != p.seq ||
		   snap.finished != p.seq || snap.failed != 0 || slot.inc != p.inc || !slot.sub ||
		   intrinsics.atomic_load_explicit(&slot.state,.Acquire) != sw.SLOT_OK {
			close_fatal("missing injection preconditions")
		}
		switch p.fault {
		case "refuse":
			app.host.leaked = true
		case "timeout":
			intrinsics.atomic_store_explicit(&slot.state,sw.SLOT_PENDING,.Release)
		case "ime":
			view := rawptr(app.native.view)
			if ime.session_init(&p.orphan,"",0,0,{},nil) != .None ||
			   ime.attach(view,&p.orphan) != .None || ime.bound_session(view) != &p.orphan {
				close_fatal("IME injection refused")
			}
		case:
			close_fatal("unknown injection")
		}
		fmt.eprintfln("WORKSPACE_OBS fault=%s settled=true seq=%d finished=%d",p.fault,p.seq,snap.finished)
	}
}
