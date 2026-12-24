#+build darwin
package emaki_workspace_host

import NS "core:sys/darwin/Foundation"
import win "../../vendor/gekko/window"
import sw "../strip_window"
import dec "./decision"

// Main-run-loop only. Blocks borrow the stable App for the window lifetime.
// Never free the timer whose callback is currently on the stack.
Schedule :: struct {
	service, wheel, executing, retired: ^NS.Timer,
	service_block, wheel_block: ^NS.Block,
	wake: dec.Wake,
	started, consumer, running: bool,
	// Unattended sessions only: the service hook is on the stack, and the
	// last paced body ran at paced_ms. No timer or block exists in this mode.
	service_active, paced: bool,
	paced_ms: u64,
}

stock_idle :: proc(app: ^sw.App) -> bool {
	return app.cfg.tick == nil && !app.more_ticks && app.timer == nil && app.timer_block == nil &&
	       app.wake == nil && app.wake_block == nil && app.old_wake == nil && app.old_block == nil
}

schedule_live :: proc(ws: ^Workspace) -> bool {
	app := ws.app
	return app != nil && !ws.closed && !ws.failed && !ws.st.stopped && !app.failed &&
	       app.win != nil && win.deliverable(app.win) && sw.host_accepting(&app.host)
}

retire_timer :: proc(s: ^Schedule, slot: ^^NS.Timer) {
	timer := slot^
	if timer == nil {return}
	slot^ = nil
	timer->invalidate()
	if timer == s.executing {
		s.retired = timer
	} else {
		timer->release()
	}
}

collect_timer :: proc(s: ^Schedule) {
	if s.retired != nil && s.executing == nil {
		s.retired->release()
		s.retired = nil
	}
}

schedule_stop :: proc(s: ^Schedule) {
	retire_timer(s, &s.service)
	retire_timer(s, &s.wheel)
	collect_timer(s)
	if s.service_block != nil {s.service_block->release()}
	if s.wheel_block != nil {s.wheel_block->release()}
	s^ = {}
}

schedule_close :: proc(user: rawptr) {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	if ws != nil && ws.app == app && !ws.closed {close(ws);return}
	sw.env_close(user)
}

wheel_cancel :: proc(user: rawptr) {
	s := &(^Workspace)((^sw.App)(user).cfg.user).schedule
	retire_timer(s, &s.wheel)
	s.wake = {}
}

wheel_ticket :: proc(s: sw.Sched) -> dec.Wake_Ticket {
	return {s.deadline, s.token.instance, s.token.serial}
}

wheel_arm :: proc(user: rawptr, deadline: u64) {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	s := &ws.schedule
	wheel_cancel(user)
	if !schedule_live(ws) {return}
	if ws.unattended {
		// Gekko's service turns poll this ticket against the controller clock.
		s.wake = {armed=true, ticket=wheel_ticket(app.host.sched)}
		return
	}
	if s.wheel_block == nil {s.wheel_block = NS.Block_createLocalWithParam(app, wheel_fire)}
	if s.wheel_block == nil {fail(ws,.Allocation);return}
	now := sw.now_ms(app)
	delay := f64(deadline-now)/1000 if deadline > now else 0.001
	t := NS.Timer.scheduledTimerWithTimeInterval_repeats_block(NS.TimeInterval(delay), false, auto_cast s.wheel_block)
	if t == nil {fail(ws,.Allocation);return}
	t->retain()
	s.wheel = t
	s.wake = {armed=true, ticket=wheel_ticket(app.host.sched)}
}

has_ime_pin :: proc(ws: ^Workspace) -> bool {
	for p in ws.st.panes {if p.ime_pinned {return true}}
	if b := ws.text_client.owner; b != nil && text_pinned(b) {return true}
	return false
}

service_needed :: proc(ws: ^Workspace) -> bool {
	if book_busy(&ws.book) || book_busy(&ws.scans) || sw.host_needs_service(&ws.app.host) || ws.schedule.consumer || ws.schedule.wake.due ||
	   ws.st.count != 0 || ws.retry_display || ws.ime_pending_detach || video_demand(ws) || stream_demand(ws) {return true}
	for b in ws.boxes[:ws.nboxes] {
		if b != nil && b.dead && !b.cleanup_failed {return true}
	}
	return false
}

service_ensure :: proc(ws: ^Workspace) {
	s := &ws.schedule
	if !s.started || !schedule_live(ws) {return}
	app := ws.app
	if !stock_idle(app) {fail(ws,.Component);return}
	if ws.unattended {
		// Gekko delivers the service hook every turn. Demand is evaluated there.
		if s.service != nil || s.wheel != nil || s.service_block != nil || s.wheel_block != nil {fail(ws,.Component)}
		return
	}
	if !service_needed(ws) {
		retire_timer(s,&s.service)
		return
	}
	if s.service != nil {return}
	if s.service_block == nil {s.service_block = NS.Block_createLocalWithParam(app, service_fire)}
	if s.service_block == nil {fail(ws,.Allocation);return}
	t := NS.Timer.scheduledTimerWithTimeInterval_repeats_block(sw.TICK_INTERVAL,true,auto_cast s.service_block)
	if t == nil {fail(ws,.Allocation);return}
	t->retain()
	s.service = t
}

// A native timer reports that it fired. The unattended poll instead reports
// the clock and the deadline decides. Both share one claim and one delivery.
wheel_dispatch :: proc(ws: ^Workspace, fired, busy: bool, poll := false) {
	s := &ws.schedule
	h := &ws.app.host
	now := sw.now_ms(ws.app)
	live := h.sched.has && h.sched.armed
	claimed := dec.wake_sweep(&s.wake, wheel_ticket(h.sched), live, now, busy) if poll else
	           dec.wake_claim(&s.wake, wheel_ticket(h.sched), live, fired, busy)
	if !claimed {return}
	sw.host_timer(h,now)
}

service_fire :: proc "c" (user: rawptr, timer: ^NS.Timer) {
	app := (^sw.App)(user)
	if app == nil {return}
	context = app.ctx
	NS.scoped_autoreleasepool()
	schedule_fire(app,timer,false)
}

wheel_fire :: proc "c" (user: rawptr, timer: ^NS.Timer) {
	app := (^sw.App)(user)
	if app == nil {return}
	context = app.ctx
	NS.scoped_autoreleasepool()
	schedule_fire(app,timer,true)
}

schedule_fire :: proc(app: ^sw.App, timer: ^NS.Timer, wheel: bool) {
	if timer == nil || app.win == nil || app.native.view == nil {return}
	schedule_bound(app,timer,wheel,win.bound_window(rawptr(app.native.view)))
}

// This is also the test seam for simulating a view association with Gekko's
// recording backend. The dispatch gate and all ownership checks stay live.
schedule_bound :: proc(app: ^sw.App, timer: ^NS.Timer, wheel: bool, w: ^win.Window) {
	if timer == nil || w == nil || w != app.win || w.user != app || !win.dispatch_begin(w) {return}
	defer win.dispatch_end(w)
	ws := (^Workspace)(app.cfg.user)
	if ws == nil || ws.app != app || !schedule_live(ws) {return}
	s := &ws.schedule
	if ws.unattended || timer != (s.wheel if wheel else s.service) {return}
	schedule_dispatch(ws,app,w,timer,wheel)
}

// The dispatch body shared by the native timer adapter and the unattended
// service hook. The caller holds one dispatch_begin and has validated the
// view binding, the window identity and the live session. In unattended mode
// timer is nil and the wheel is polled against the controller clock.
schedule_dispatch :: proc(ws: ^Workspace, app: ^sw.App, w: ^win.Window, timer: ^NS.Timer, wheel: bool) {
	s := &ws.schedule
	h := &app.host
	if s.running || h.busy || ws.pointer.driving || ws.pointer.draining || ws.frame.valid {
		if wheel {
			wheel_dispatch(ws,true,true,ws.unattended)
			service_ensure(ws)
		}
		return
	}
	collect_timer(s)
	s.running, s.executing = true, timer
	defer {
		if schedule_live(ws) {
			drain_pointer(ws,sw.now_ms(app))
			service_ensure(ws)
		}
		s.running, s.executing = false, nil
	}
	if wheel {
		wheel_dispatch(ws,true,false,ws.unattended)
		return
	}
	sw.native_drain(app)
	if !schedule_live(ws) {return}
	sw.native_reconcile(app)
	if !schedule_live(ws) {return}
	sw.host_tick(h)
	if schedule_live(ws) {book_service(ws)}
	if schedule_live(ws) {video_service(ws)}
	if !schedule_live(ws) {return}
	if s.wake.due {wheel_dispatch(ws,false,false,ws.unattended)}
	if !schedule_live(ws) {return}
	service_text_client(ws)
	if !schedule_live(ws) {return}
	stream_service_panes(ws,sw.now_ms(app))
	if !schedule_live(ws) {return}
	if ws.retry_display && !has_ime_pin(ws) {
		when TEARDOWN_FIXTURE {
			p := probe_of(ws)
			if p.retry_seq != 0 && !p.retry_published && w.frame_deferral == .Waiting &&
			   !s.consumer && !sw.host_needs_service(h) {p.retries += 1}
		}
		ws.retry_display = false
		win.request_display(w)
	}
	if s.consumer && ws.driver.tick != nil && schedule_live(ws) {
		s.consumer = ws.driver.tick(ws,app,sw.now_ms(app))
	}
}

// Gekko's Hooks.unattended_service. It runs at dispatch depth zero between
// frames, including while a host deferral is Waiting. One dispatch_begin is
// balanced by exactly one deferred dispatch_end on every return path.
workspace_service :: proc(w: ^win.Window, user: rawptr) {
	app := (^sw.App)(user)
	if app == nil || w == nil || w != app.win || w.user != app {return}
	service_bound(app,w)
}

service_bound :: proc(app: ^sw.App, w: ^win.Window) {
	ws := (^Workspace)(app.cfg.user)
	if ws == nil || ws.app != app || !ws.unattended || ws.schedule.service_active || w.depth != 0 || w.in_draw {return}
	if !win.dispatch_begin(w) {return}
	defer win.dispatch_end(w)
	s := &ws.schedule
	s.service_active = true
	defer s.service_active = false
	if !schedule_live(ws) {return}
	if !observe_inert(ws,w,app.native,.Service) {fail(ws,.Component);return}
	now := sw.now_ms(app)
	// Demand mirrors the interactive service timer, at the same cadence.
	if s.started && (!s.paced || now - s.paced_ms >= u64(sw.TICK_INTERVAL*1000)) && service_needed(ws) {
		s.paced, s.paced_ms = true, now
		schedule_dispatch(ws,app,w,nil,false)
		if !schedule_live(ws) {return}
	}
	// Wheel deadlines are polled whether or not any service work is pending.
	if s.wake.armed || s.wake.due {schedule_dispatch(ws,app,w,nil,true)}
}
