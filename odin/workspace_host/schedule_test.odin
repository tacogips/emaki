#+test
#+build darwin
package emaki_workspace_host

import "base:intrinsics"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import win "../../vendor/gekko/window"
import sw "../strip_window"

Service_Probe :: struct {
	fake: ^win.Fake,
	hits, before: int,
	inside: bool,
}

nested_tick :: proc(ws: ^Workspace, app: ^sw.App, now: u64) -> bool {
	p := (^Service_Probe)(ws.cfg.user)
	p.hits += 1
	if p.hits != 1 {return false}
	win.request_display(app.win)
	win.request_display(app.win)
	schedule_bound(app, &ws.schedule.service, false, app.win)
	p.inside = app.win.depth == 1 && p.fake.counts[.Display] == p.before && app.win.deferred_display
	return false
}

@(test)
timer_ingress :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	ws: Workspace
	app: sw.App
	f: win.Fake
	win.fake_init(&f)
	defer win.fake_destroy(&f)
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document) {return}
	w := win.Window{b=&f.b, user=&app, phase=.Live, callbacks=true}
	app.cfg.user, app.win = &ws, &w
	s, h := &ws.schedule, &app.host
	defer {
		schedule_stop(s)
		app.win = nil
	}
	h.env.user, h.env.display = &app, sw.env_display
	h.env.arm_wake, h.env.cancel_wake = wheel_arm, wheel_cancel
	p := Service_Probe{fake=&f}
	ws.cfg.user, ws.driver.tick = &p, nested_tick
	s.started, s.consumer = true, true
	service_ensure(&ws)
	if !testing.expect(t, win.timer_active(&s.service) && stock_idle(&app)) {return}
	w.stopped = true
	schedule_bound(&app,&s.service,false,&w)
	w.stopped = false
	other := win.Window{user=&app, phase=.Live, callbacks=true}
	schedule_bound(&app,&s.service,false,&other)
	testing.expect(t,p.hits == 0 && w.depth == 0)
	schedule_bound(&app,&s.service,false,&w)
	testing.expect(t,p.inside && p.hits == 1 && w.depth == 0 && f.counts[.Display] == 1)
	testing.expect(t,s.service == {} && s.retired == nil)
	// A retry must outlive a pinned input callback even at zero GPU debt.
	ws.st.panes[0].ime_pinned = true
	ws.retry_display, w.frame_deferral = true, .Waiting
	// A released owner delivers nothing.
	schedule_bound(&app,&s.service,false,&w)
	testing.expect(t,w.frame_deferral == .Waiting && ws.retry_display)
	service_ensure(&ws)
	schedule_bound(&app,&s.service,false,&w)
	testing.expect(t,w.frame_deferral == .Waiting && win.timer_active(&s.service) && ws.retry_display)
	ws.st.panes[0].ime_pinned = false
	schedule_bound(&app,&s.service,false,&w)
	testing.expect(t,w.frame_deferral == .None && !ws.retry_display && s.service == {})
	// The real controller supplies a deadline and full token. App.t0 is
	// zero, so the manual fire is past both deadlines without sleeping.
	input := sw.Wheel_In{pos={10,100},dx= -100,precise=true}
	_ = sw.host_wheel(h,input,10)
	if !testing.expect(t,s.wheel != nil && h.sched.has) {return}
	old := s.wheel
	old->retain()
	defer old->release()
	_ = sw.host_wheel(h,input,40)
	if !testing.expect(t,s.wheel != nil && old != s.wheel) {return}
	start := h.cnt.timer_services
	schedule_bound(&app,old,true,&w)
	testing.expect(t,h.cnt.timer_services == start && !s.wake.due)
	if !testing.expect(t,sw.host_enter(h)) {return}
	schedule_bound(&app,s.wheel,true,&w)
	sw.host_leave(h,45)
	testing.expect(t,h.cnt.timer_services == start && s.wake.due && win.timer_active(&s.service))
	schedule_bound(&app,&s.service,false,&w)
	testing.expect(t,h.cnt.timer_services == start+1 && !s.wake.due && !h.sched.has && s.wheel == nil)
	_ = sw.host_wheel(h,input,sw.now_ms(&app)+1)
	if !testing.expect(t,s.wheel != nil && h.sched.has) {return}
	app.t0 -= 300_000_000
	schedule_bound(&app,s.wheel,true,&w)
	testing.expect(t,h.cnt.timer_services == start+2 && !h.sched.has && w.depth == 0 && stock_idle(&app))
}

import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import re "../rich_editor"
import strip "../strip"
import dec "./decision"

Timer_Display :: struct {
	app: ^sw.App,
	fake: ^win.Fake,
	before, requests, retired: int,
	inside: bool,
}

timer_display :: proc(user: rawptr) {
	p := (^Timer_Display)(context.user_ptr)
	sw.env_display(user)
	w := p.app.win
	p.requests += 1
	p.inside = p.inside && w.depth == 1 && w.deferred_display && p.fake.counts[.Display] == p.before
}

timer_retire :: proc(user: rawptr) {
	p := (^Timer_Display)(user)
	p.retired += 1
	sw.host_request_display(&p.app.host)
	sw.host_request_display(&p.app.host)
}

timer_draw :: proc(id: sw.Pane_Id, user: rawptr, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	if !sw.canvas_custom(c, {
		user=context.user_ptr,
		prepare=proc(user: rawptr, viewport, clip: gm.Rect, target: paths.Target) -> bool {return true},
		encode=proc(user: rawptr, enc: ^gm.Encoder, attachment: ^gm.Texture, target: paths.Target) -> bool {return true},
		retire=timer_retire,
	}) {return .Failed}
	return .Ok
}

@(test)
timer_completion_and_wheel_display :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for wheel in ([2]bool{false,true}) {
		ws: Workspace
		app: sw.App
		f: win.Fake
		win.fake_init(&f)
		defer win.fake_destroy(&f)
		defer drop_pointer_fixture(t,&ws,&app)
		if !pointer_fixture(t,&ws,&app,.Document) {return}
		w := win.Window{b=&f.b,user=&app,phase=.Live,callbacks=true}
		app.cfg.user,app.win = &ws,&w
		h,s := &app.host,&ws.schedule
		defer {schedule_stop(s);app.win=nil}
		h.env.user,h.env.display = &app,sw.env_display
		h.env.arm_wake,h.env.cancel_wake = wheel_arm,wheel_cancel
		s.started = true
		p := Timer_Display{app=&app,fake=&f,inside=true}
		context.user_ptr = &p
		if wheel {
			for _ in 0..<3 {
				_,status := sw.host_add_pane(h,{kind=.Custom,title="Extra",width=strip.proportion(1,2)},1)
				if !testing.expect_value(t,status,sw.Host_Status.Ok) {return}
			}
			_ = sw.host_wheel(h,{pos={10,100},dx= -100,precise=true},10)
			if !testing.expect(t,s.wheel != nil && h.sched.has) {return}
		} else {
			h.recs[0].ops.draw = timer_draw
			sw.host_damage(h)
		}
		attempt,idx := sw.host_begin_attempt(h,11,2,h.metrics)
		if !testing.expect_value(t,attempt,sw.Attempt.Go) {return}
		testing.expect(t,sw.host_encoded(h,idx))
		sw.host_end_attempt(h,11)
		sw.host_reconcile(h,2)
		if wheel {
			if h.lc.slots[idx].state == .Submitted {_ = sw.host_complete(h,idx,h.lc.slots[idx].inc,true)}
		} else {
			h.slots[idx].state = sw.SLOT_OK
			service_ensure(&ws)
		}
		tx := rawptr(s.wheel) if wheel else rawptr(&s.service)
		if !testing.expect(t,(s.wheel != nil if wheel else win.timer_active(&s.service)) && w.depth == 0) {return}
		p.before = f.counts[.Display]
		h.env.display = timer_display
		queue_terminal(&ws,{phase=.Up,button=.Left,pos={20,100}},0,false)
		before, wake, sched := h.cnt,s.wake,h.sched
		terminal,slot := ws.st.queue[0],h.lc.slots[idx]
		testing.expect_value(t,ws.st.count,1)
		w.stopped = true
		schedule_bound(&app,tx,wheel,&w)
		testing.expect(t,ws.st.count == 1 && ws.st.queue[0] == terminal && h.lc.slots[idx] == slot)
		testing.expect(t,h.cnt == before && s.wake == wake && h.sched == sched && p.retired == 0 &&
		               p.requests == 0 && f.counts[.Display] == p.before && w.depth == 0)
		w.stopped = false
		schedule_bound(&app,tx,wheel,&w)
		if wheel {
			testing.expect(t,h.cnt.timer_services == before.timer_services+1 && !h.sched.has && s.wheel == nil)
			testing.expect_value(t,p.requests,1)
		} else {
			testing.expect(t,h.cnt.completions == before.completions+1 && p.retired == 1 && s.service == {})
			testing.expect_value(t,p.requests,2)
		}
		testing.expect_value(t,ws.st.count,0)
		testing.expect(t,p.inside && !w.deferred_display && w.depth == 0)
		testing.expect_value(t,f.counts[.Display],p.before+1)
	}
}

@(test)
rich_removal_arms_cleanup :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	ws: Workspace
	app: sw.App
	f: win.Fake
	win.fake_init(&f)
	defer win.fake_destroy(&f)
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Rich) {return}
	w := win.Window{b=&f.b,user=&app,phase=.Live,callbacks=true}
	app.cfg.user,app.win = &ws,&w
	h,s,b := &app.host,&ws.schedule,ws.boxes[0]
	defer {schedule_stop(s);app.win=nil}
	s.started = true
	if !b.bridge_up {
		if !testing.expect_value(t,re.bridge_init(&b.bridge,&b.panel,{},b.allocator),re.Error.None) {return}
		b.bridge_up = true
	}
	b.bridge.session.pins = 1
	testing.expect(t,!sw.host_needs_service(h) && s.service == {} && !s.consumer)
	testing.expect_value(t,sw.host_close_pane(h,b.host_id,1),sw.Host_Status.Ok)
	b.bridge.session.pins = 0
	testing.expect(t,!sw.host_needs_service(h) && b.dead && b.bridge_up && ws.destroys == 0)
	testing.expect(t,win.timer_active(&s.service) && s.wheel == nil && !s.consumer)
	schedule_bound(&app,&s.service,false,&w)
	testing.expect(t,!ws.failed && ws.boxes[0] == nil && ws.destroys == 1 && s.service == {})
}

// The unattended adapter has no AppKit timer, balances Gekko's dispatch depth on
// every return, and delivers the controller wheel from its own deadline poll.
@(test)
unattended_service_adapter :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	ws: Workspace
	app: sw.App
	f: win.Fake
	win.fake_init(&f)
	defer win.fake_destroy(&f)
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document) {return}
	w := win.Window{b=&f.b, user=&app, phase=.Live, callbacks=true}
	app.cfg.user, app.win = &ws, &w
	s, h := &ws.schedule, &app.host
	defer {
		schedule_stop(s)
		app.win = nil
	}
	h.env.user, h.env.display = &app, sw.env_display
	h.env.arm_wake, h.env.cancel_wake = wheel_arm, wheel_cancel
	ws.unattended, s.started = true, true
	ws.inert.opened = true
	ws.inert.probe = proc(w: ^win.Window, native: win.Native) -> Inert_Observation {return {sample = {accessory = true}}}
	input := sw.Wheel_In{pos={10,100},dx= -100,precise=true}
	_ = sw.host_wheel(h,input,sw.now_ms(&app)+1)
	timerless := proc(s: ^Schedule, app: ^sw.App) -> bool {
		return s.wheel == nil && s.wheel_block == nil && s.service == {} &&
		       s.executing == nil && s.retired == nil && stock_idle(app)
	}
	if !testing.expect(t,s.wake.armed && h.sched.has && timerless(s,&app)) {return}
	start := h.cnt.timer_services
	// Before the deadline nothing is claimed or cleared.
	service_bound(&app,&w)
	testing.expect(t,h.cnt.timer_services == start && s.wake.armed && w.depth == 0 && !s.running && !s.service_active)
	app.t0 -= 300_000_000
	// Denied entries never reach the body and never leave depth unbalanced.
	w.stopped = true
	service_bound(&app,&w)
	w.stopped = false
	s.service_active = true
	service_bound(&app,&w)
	s.service_active = false
	w.depth = 1
	service_bound(&app,&w)
	w.depth = 0
	testing.expect(t,h.cnt.timer_services == start && s.wake.armed && w.depth == 0)
	// Due while busy latches. The next idle turn consumes it once.
	if !testing.expect(t,sw.host_enter(h)) {return}
	service_bound(&app,&w)
	sw.host_leave(h,sw.now_ms(&app))
	testing.expect(t,h.cnt.timer_services == start && s.wake.due && w.depth == 0 && timerless(s,&app))
	service_bound(&app,&w)
	testing.expect(t,h.cnt.timer_services == start+1 && !s.wake.due && !s.wake.armed && w.depth == 0 && timerless(s,&app))
	service_bound(&app,&w)
	testing.expect(t,h.cnt.timer_services == start+1 && w.depth == 0 && !s.running && !s.service_active)
	// A rearmed deadline in the past is delivered by the first poll.
	_ = sw.host_wheel(h,input,sw.now_ms(&app)+1)
	if !testing.expect(t,h.sched.has && s.wake.armed && timerless(s,&app)) {return}
	app.t0 -= 300_000_000
	service_bound(&app,&w)
	testing.expect(t,h.cnt.timer_services == start+2 && !h.sched.has && w.depth == 0 && timerless(s,&app))
	testing.expect(t,dec.inert_accepts(ws.inert.log,{.Service}) && !ws.failed)
	// An unsafe observation latches, fails the workspace and does no work.
	_ = sw.host_wheel(h,input,sw.now_ms(&app)+1)
	app.t0 -= 300_000_000
	ws.inert.probe = proc(w: ^win.Window, native: win.Native) -> Inert_Observation {return {sample = {accessory = true, active = true}}}
	service_bound(&app,&w)
	testing.expect(t,ws.failed && ws.inert.log.violated && !dec.inert_accepts(ws.inert.log,{.Service}))
	testing.expect(t,h.cnt.timer_services == start+2 && w.depth == 0)
}

// A refusal names what was missing or measured, from the one reading that was
// judged, and a later quiet sample neither clears nor replaces it.
@(test)
inert_refusal_reason :: proc(t: ^testing.T) {
	quiet := win.Unattended_Process_Facts{exists = true, policy = win.UNATTENDED_POLICY_ACCESSORY}
	ok := inert_observation(quiet, true, true, 0, {})
	testing.expect(t, dec.inert_ok(ok.sample) && !ok.no_window && !ok.no_native)
	Case :: struct {
		facts: win.Unattended_Process_Facts,
		window, native: bool,
		text: string,
	}
	unknown := quiet
	unknown.policy = -1
	regular := quiet
	regular.policy = 0
	cases := [?]Case{
		{{}, true, true, "window=present native=present exists=false policy=0"},
		{quiet, false, true, "window=missing native=present exists=true policy=1"},
		{quiet, true, false, "window=present native=missing exists=true policy=1"},
		{unknown, true, true, "window=present native=present exists=true policy=-1"},
		{regular, true, true, "window=present native=present exists=true policy=0"},
	}
	for c in cases {
		o := inert_observation(c.facts, c.window, c.native, 0, {})
		buf: [INERT_REASON]u8
		reason := inert_reason(buf[:], o)
		testing.expectf(t, !dec.inert_ok(o.sample) && strings.has_prefix(reason, c.text), "%s: %v %s", c.text, o.sample, reason)
	}
	// Window facts keep their own guards, including the application main window.
	for window in ([?]Inert_Window{{main_app = true}, {key = true}, {main = true}, {visible = true}, {listed = true}}) {
		testing.expect(t, !dec.inert_ok(inert_observation(quiet, true, true, 0, window).sample))
	}
	testing.expect(t, !dec.inert_ok(inert_observation(quiet, true, true, 1, {}).sample))

	ws := Workspace{unattended = true}
	ws.inert.opened = true
	ws.inert.probe = proc(w: ^win.Window, native: win.Native) -> Inert_Observation {
		return inert_observation({exists = true, policy = -1}, true, true, 0, {})
	}
	testing.expect(t, !observe_inert(&ws, nil, {}, .Draw))
	ws.inert.probe = proc(w: ^win.Window, native: win.Native) -> Inert_Observation {
		return inert_observation({exists = true, policy = win.UNATTENDED_POLICY_ACCESSORY}, true, true, 0, {})
	}
	testing.expect(t, !observe_inert(&ws, nil, {}, .Service))
	buf: [INERT_LINE]u8
	line := inert_violation_line(buf[:], &ws.inert, .Close, ws.inert.probe(nil, {}).sample)
	testing.expect(t, strings.has_prefix(line, "WORKSPACE_INERT_VIOLATION phase=Close "))
	testing.expectf(t, strings.contains(line, "first=Draw window=present native=present exists=true policy=-1 "), "%s", line)
}

// Runs the main run loop in the default mode, where the service timer is scheduled.
@(private = "file")
run_loop :: proc(seconds: f64) {
	loop := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSRunLoop")), "mainRunLoop")
	intrinsics.objc_send(nil, loop, "runUntilDate:", NS.Date_dateWithTimeIntervalSinceNow(NS.TimeInterval(seconds)))
}

@(private = "file")
Stop_Probe :: struct {
	s:            ^Schedule,
	ticks:        int,
	kept:         bool, // the owner survived the stop from its own tick
	restart_busy: bool,
}

@(private = "file")
stop_in_tick :: proc(timer: ^win.Service_Timer, user: rawptr) {
	p := (^Stop_Probe)(user)
	p.ticks += 1
	schedule_stop(p.s)
	p.kept = p.s.service != {} && !win.timer_active(&p.s.service)
	p.restart_busy = win.timer_release(&p.s.service) == .Busy
}

// A real main-thread timer without a window: a stop inside its own tick keeps the
// owner, a later collect releases it, and it starts again.
@(test)
service_timer_survives_a_stop_from_its_tick :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	s, s_err := new(Schedule)
	if !testing.expect(t, s_err == nil && s != nil, "setup: schedule allocation") {return}
	defer free(s)
	p := Stop_Probe{s=s}
	if !testing.expect_value(t,win.timer_start(&s.service,0.005,stop_in_tick,&p),win.Timer_Error.None) {return}
	testing.expect_value(t,win.timer_start(&s.service,0.005,stop_in_tick,&p),win.Timer_Error.Already_Started)
	run_loop(0.05)
	testing.expectf(t,p.ticks == 1 && p.kept && p.restart_busy,"ticks %d kept %v busy %v",p.ticks,p.kept,p.restart_busy)
	collect_timer(s)
	testing.expect(t,s.service == {})
	testing.expect_value(t,win.timer_start(&s.service,60,stop_in_tick,&p),win.Timer_Error.None)
	// Repeated stops of an idle owner are harmless.
	schedule_stop(s)
	schedule_stop(s)
	testing.expect(t,s^ == {} && p.ticks == 1)
}

@(test)
idle_tick_does_not_retire_before_it_ends :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	ws: Workspace
	app: sw.App
	f: win.Fake
	win.fake_init(&f)
	defer win.fake_destroy(&f)
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document) {return}
	w := win.Window{b=&f.b, user=&app, phase=.Live, callbacks=true}
	app.cfg.user, app.win = &ws, &w
	s := &ws.schedule
	defer {
		schedule_stop(s)
		app.win = nil
	}
	s.started, s.consumer = true, true
	service_ensure(&ws)
	if !testing.expect(t, win.timer_active(&s.service)) {return}
	s.consumer = false
	if !testing.expect(t, !service_needed(&ws)) {return}
	s.ticking = true
	service_ensure(&ws)
	testing.expect(t, win.timer_active(&s.service))
	s.ticking = false
	service_ensure(&ws)
	testing.expect(t, s.service == {})
}

@(test)
follow_keeps_service :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	ws.app = &app // lifetime: app lives through the service queries below.
	testing.expect(t, !service_needed(&ws))
	ws.follow.valid = true
	testing.expect(t, service_needed(&ws))
	ws.follow = {}
	testing.expect(t, !service_needed(&ws))
}
