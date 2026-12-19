#+test
#+build darwin
package emaki_workspace_host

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
	schedule_bound(app, ws.schedule.service, false, app.win)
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
	if !testing.expect(t, s.service != nil && stock_idle(&app)) {return}
	w.stopped = true
	schedule_bound(&app,s.service,false,&w)
	w.stopped = false
	other := win.Window{user=&app, phase=.Live, callbacks=true}
	schedule_bound(&app,s.service,false,&other)
	testing.expect(t,p.hits == 0 && w.depth == 0)
	schedule_bound(&app,s.service,false,&w)
	testing.expect(t,p.inside && p.hits == 1 && w.depth == 0 && f.counts[.Display] == 1)
	testing.expect(t,s.service == nil && s.retired != nil)
	// A retry must outlive a pinned input callback even at zero GPU debt.
	ws.st.panes[0].ime_pinned = true
	ws.retry_display, w.frame_deferral = true, .Waiting
	service_ensure(&ws)
	schedule_bound(&app,s.retired,false,&w)
	testing.expect(t,w.frame_deferral == .Waiting && ws.retry_display)
	schedule_bound(&app,s.service,false,&w)
	testing.expect(t,w.frame_deferral == .Waiting && s.service != nil && ws.retry_display)
	ws.st.panes[0].ime_pinned = false
	schedule_bound(&app,s.service,false,&w)
	testing.expect(t,w.frame_deferral == .None && !ws.retry_display && s.service == nil)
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
	testing.expect(t,h.cnt.timer_services == start && s.wake.due && s.service != nil)
	schedule_bound(&app,s.service,false,&w)
	testing.expect(t,h.cnt.timer_services == start+1 && !s.wake.due && !h.sched.has && s.wheel == nil)
	_ = sw.host_wheel(h,input,sw.now_ms(&app)+1)
	if !testing.expect(t,s.wheel != nil && h.sched.has) {return}
	app.t0 -= 300_000_000
	schedule_bound(&app,s.wheel,true,&w)
	testing.expect(t,h.cnt.timer_services == start+2 && !h.sched.has && w.depth == 0 && stock_idle(&app))
}
