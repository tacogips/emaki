#+build darwin
package emaki_workspace_host

import "core:time"
import gm "../../vendor/gekko/gpu"
import ime "../../vendor/gekko/ime"
import "core:fmt"
import sw "../strip_window"
import sc "../sprite_cache"
import win "../../vendor/gekko/window"
import dec "./decision"

attach :: proc(ws: ^Workspace, app: ^sw.App, now: u64) -> Error {
	if !ws.modal_ok || ws.closed || ws.attached {return .Invalid}
	ws.app, ws.attached = app, true
	requested := ws.st.selected
	for box, i in ws.boxes[:ws.nboxes] {
		spec := ws.specs[i]
		id, st := sw.host_add_pane(&app.host, {
			kind=Pane_Kind(spec.kind), title=spec.title, width=spec.width, user=box, ops=pane_ops(),
		}, now)
		if st != .Ok {return .Component}
		box.host_id, box.registered = id, true
		when STARTUP_FIXTURE {
			probe := ws.startup
			probe.accepted += 1
			if i == 0 && probe.partial {return .Component}
		}
	}
	return focus(ws,requested,now)
}

workspace_init :: proc(w: ^win.Window, user: rawptr, native: win.Native, renderer: ^gm.Renderer) -> bool {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	ws.init_entered = true
	when STARTUP_FIXTURE {ws.startup.inits += 1}
	return sw.native_init(w,user,native,renderer) && stock_idle(app)
}

workspace_setup :: proc(app: ^sw.App, user: rawptr) -> bool {
	ws := (^Workspace)(user)
	when STARTUP_FIXTURE {ws.startup.setups += 1}
	err := attach(ws,app,sw.now_ms(app))
	if err != .None {
		// native_init performs the actual stop on setup refusal.
		if !ws.failed {ws.first_err = err}
		ws.failed = true
	}
	return err == .None
}

workspace_metrics :: proc(ws: ^Workspace, m: win.Metrics) -> bool {
	valid, suspended := validate_window_metrics(m)
	if m.revision < ws.metrics_revision {
		if !valid {ws.have_metrics = false}
		ws.published = false
		return false
	}
	if !valid || !ws.have_metrics || ws.metrics != m {ws.published = false}
	ws.metrics_suspended = suspended
	ws.have_metrics = valid
	if suspended {ws.metrics_revision = m.revision}
	if valid {
		ws.metrics, ws.metrics_revision = m,m.revision
	}
	return valid
}

workspace_resize :: proc(w: ^win.Window, user: rawptr, m: win.Metrics) {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	if m.revision < ws.metrics_revision {return}
	changed := ws.metrics != m || !ws.have_metrics
	valid := workspace_metrics(ws,m)
	if !validate_held_capture(ws) {fail(ws,.Component)}
	_ = dec.apply(&ws.st,.resize,0,0,0,0)
	if ws.closed || ws.st.stopped || ws.failed {return}
	if schedule_live(ws) {ws.schedule.started = true}
	defer service_ensure(ws)
	if valid {
		sw.host_resize(&app.host,sw.metrics_in(m),sw.now_ms(app))
	} else {
		app.host.hits_ok = false
		ws.retry_display = false
		if !ws.metrics_suspended {fail(ws,.Invalid)}
	}
	drain_pointer(ws,sw.now_ms(app))
	service_space(ws)
	if changed && ws.have_metrics {sw.host_damage(&app.host)}
}

workspace_draw :: proc(w: ^win.Window, user: rawptr, frame: win.Frame) -> bool {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	h := &app.host
	if ws.failed || app.failed || h.failed || frame.renderer == nil || frame.renderer != app.renderer ||
	   frame.pass == nil || frame.command_buffer == nil {return false}
	defer service_ensure(ws)
	if frame.metrics.revision >= ws.metrics_revision {
		if valid, suspended := validate_window_metrics(frame.metrics); !valid {
			workspace_resize(w,user,frame.metrics)
			return suspended && sw.host_defer_frame(h)
		}
		// A drawable can arrive before its resize callback. Revoke capture
		// through the same transition before strip metrics can cancel it.
		if !ws.have_metrics || ws.metrics != frame.metrics {
			workspace_resize(w,user,frame.metrics)
			if ws.failed || ws.closed {return false}
		}
	}
	if ws.frame.valid || has_ime_pin(ws) || frame.metrics.revision < ws.metrics_revision {
		if frame.metrics.revision < ws.metrics_revision {ws.published = false}
		ws.retry_display = !ws.metrics_suspended
		return sw.host_defer_frame(h)
	}
	metrics := sw.metrics_in(frame.metrics)
	if !workspace_metrics(ws,frame.metrics) {return sw.host_defer_frame(h)}
	if !frame_begin(ws,frame.command_buffer,frame.pass,frame.renderer,&app.tp,
	                         sw.target_of(metrics),frame.metrics,-1,frame.sequence) {return false}
	defer {
		frame_end(ws)
		if !h.busy {service_text_client(ws)}
	}
	if !h.busy {
		sw.native_drain(app)
		if frame.sequence > 0 {
			sw.host_reconcile(h,frame.sequence-1)
			sw.native_release_abandoned(app)
		}
	}
	if ws.closed || ws.failed {return false}
	now := sw.now_ms(app)
	attempt, idx := sw.host_begin_attempt(h,now,frame.sequence,metrics)
	switch attempt {
	case .Skip,.Suspend,.Nested,.Defer:
		if sw.host_defer_frame(h) {return true}
	case .Failed:
	case .Go:
		if sw.native_encode_attempt(app,w,frame,idx,now) {return true}
	}
	fail(ws,.Render)
	return false
}

workspace_focus :: proc(w: ^win.Window, user: rawptr, active: bool) {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	if !validate_held_capture(ws) {fail(ws,.Component)}
	if dec.apply(&ws.st,.window,0,i128(active),0,0).interval_limit {fail(ws,.Limit)}
	if ws.st.stopped || ws.closed || ws.failed {return}
	defer service_ensure(ws)
	sw.host_focus(&app.host,active,sw.now_ms(app))
	service_text_client(ws)
}

// Only the top-row number keys are workspace commands. No strip
// controller chord uses these key codes. Resolve them outside host_key,
// which holds the host borrow while dispatching a focused pane event.
focus_digit :: proc(key: win.Key) -> int {
	if key.kind != .Down || key.is_repeat || (key.modifiers - {.Caps_Lock} != {.Command}) {return 0}
	switch key.key_code {
	case 18: return 1
	case 19: return 2
	case 20: return 3
	case 21: return 4
	case 23: return 5
	}
	return 0
}

composing :: proc(ws: ^Workspace) -> bool {
	for b in ws.boxes[:ws.nboxes] {
		if b == nil || b.kind != .Rich || !b.panel_ready {continue}
		if b.panel.comp.active || (b.bridge_up && ime.has_marked_text(&b.bridge.session)) {return true}
	}
	return false
}

focus_command :: proc(ws: ^Workspace, key: win.Key, now: u64) -> bool {
	digit := focus_digit(key)
	if digit == 0 || dec.blocked(&ws.st) || ws.closed || ws.failed || ws.app == nil || composing(ws) {return false}
	h := &ws.app.host
	if !h.active || h.busy || !sw.host_accepting(h) {return false}
	if ws.cfg.title_for_digit == nil {
		return digit <= ws.nboxes && focus(ws, ws.dec_keys[digit-1], now) == .None
	}
	title := ws.cfg.title_for_digit(ws.cfg.user, digit)
	buf: [MAX_PANES]dec.Row
	target := dec.lookup(title, rows_now(ws, buf[:]))
	return target != 0 && focus(ws, target, now) == .None
}

workspace_pointer :: proc(w: ^win.Window, user: rawptr, e: win.Pointer) {
	ws := (^Workspace)((^sw.App)(user).cfg.user)
	service_space(ws)
	defer service_space(ws)
	app := ws.app
	if sw.native_unscripted(app) {return}
	p := sw.Pointer_In{button=.Left,pos={e.x,e.y},mods=sw.mods_of_window(e.modifiers),click_count=u32(max(e.click_count,0))}
	switch e.kind {
	case .Down:
		if app.host.next_token == 0 || app.host.next_token == max(u64) {fail(ws,.Limit);return}
		p.phase,p.token = .Down,app.host.next_token
		app.host.next_token += 1
	case .Move,.Drag: p.phase,p.any_button = .Move,e.kind == .Drag
	case .Up: p.phase = .Up
	case .Enter,.Leave: return
	}
	_ = route_pointer(ws,p,sw.now_ms(app))
	service_ensure(ws)
}

workspace_scroll :: proc(w: ^win.Window, user: rawptr, e: win.Scroll) {
	ws := (^Workspace)((^sw.App)(user).cfg.user)
	if dec.blocked(&ws.st) || ws.closed || ws.failed {return}
	defer service_ensure(ws)
	defer service_space(ws)
	defer drain_pointer(ws,sw.now_ms(ws.app))
	app := ws.app
	if sw.native_unscripted(app) {return}
	_ = sw.host_wheel(&app.host,{pos={e.x,e.y}, dx=e.dx, dy=e.dy, precise=e.precise,
	                            mods=sw.mods_of_window(e.modifiers),
	                            ended=sw.scroll_terminal(e.phase,e.momentum_phase)},sw.now_ms(app))
}

workspace_key :: proc(w: ^win.Window, user: rawptr, key: win.Key) -> bool {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	if sw.native_unscripted(app) || ws.closed || ws.failed {return false}
	defer service_ensure(ws)
	if key.kind == .Up && key.key_code == 49 {return diagram_space_up(ws)}
	if dec.blocked(&ws.st) {return false}
	service_space(ws)
	defer service_space(ws)
	defer drain_pointer(ws,sw.now_ms(app))
	if .Command in key.modifiers {
		if composing(ws) {return false}
		if focus_digit(key) != 0 {
			handled := focus_command(ws, key, sw.now_ms(app))
			return handled
		}
	}
	if key.kind != .Down {return false}
	return sw.host_key(&app.host,{code=key.key_code,mods=sw.mods_of_window(key.modifiers),
	                              is_repeat=key.is_repeat,text=sw.event_chars(key.event)},sw.now_ms(app))
}

workspace_close :: proc(w: ^win.Window, user: rawptr, native: win.Native, reason: win.Reason) {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	when TEARDOWN_FIXTURE {
		p := probe_of(ws)
		observe_step(p,4,reason == .Requested && held_at_close(ws) && app.up_tp &&
		             app.host.cnt.child_cancels == 0 && ws.boxes[1].lease_debt == 1 && win.gpu_snapshot(w).settled)
	}
	ws.closed = true
	if !validate_held_capture(ws) {fail(ws,.Component)}
	_ = dec.apply(&ws.st,.shutdown,0,0,0,0)
	when TEARDOWN_FIXTURE {
		a := ws.st.authorization
		observe_step(p,5,ws.st.stopped && ws.st.held == 0 && app.host.child_cap.active &&
		             a.kind == 7 && a.key == p.key && a.token == p.token && a.interval == p.interval)
	}
	sw.host_close(&app.host)
	when TEARDOWN_FIXTURE {
		observe_step(p,7,!app.host.busy && !app.host.child_cap.active && !ws.boxes[0].doc_drag &&
		             ws.st.callback_borrow.kind == 7 && ws.st.callback_borrow == a)
	}
	service_text_client(ws)
	when TEARDOWN_FIXTURE {
		observe_step(p,8,!dec.blocked(&ws.st) && ws.destroys == 0 && app.up_tp && ws.boxes[1].lease_debt == 1)
		check_stopped(ws)
	}
	when STARTUP_FIXTURE {
		probe := ws.startup
		probe.closes += 1
		probe.entry = sw.extra_input_registered(app) && app.up_tp && app.win == w && app.renderer != nil && app.native.view == native.view &&
		              native.view != nil && ime.bound_session(rawptr(native.view)) == nil
	}
	schedule_stop(&ws.schedule)
	sw.native_close(w,user,native,reason)
	ws.close_returned = true
	when TEARDOWN_FIXTURE {
		observe_step(p,10,!app.up_tp && ws.destroys == 5 && p.cancels == 1 && p.retired == 1 && !app.leaked)
	}
	when STARTUP_FIXTURE {
		probe.exit = probe.entry && probe.released_live == 1 && session_clear(ws,app)
	}
	ws.attached = app.leaked
	if !ws.attached {ws.app = nil}
}

strip_config :: proc() -> sw.Host_Config {
	cfg := sw.host_default_config()
	cfg.controller.min_width = 320
	return cfg
}

// After init, only the native close hook may unwind strip storage. Before
// init there can be no native resources or registered child callbacks.
session_clear :: proc(ws: ^Workspace, app: ^sw.App) -> bool {
	if !stock_idle(app) || ws.schedule != (Schedule{}) {return false}
	if sw.extra_input_registered(app) || app.host.owner != nil || app.host.nrecs != 0 || sw.lc_occupied(&app.host.lc) != 0 ||
	   app.win != nil || app.renderer != nil || app.native.view != nil || app.up_tp ||
	   app.timer != nil || app.timer_block != nil || app.wake != nil || app.wake_block != nil ||
	   app.old_wake != nil || app.old_block != nil || ws.ime_registered || ws.text_client.owner != nil {return false}
	for b in ws.boxes[:ws.nboxes] {
		if b != nil && (b.registered || b.bridge_up || b.session_attached || b.lease_debt != 0) {return false}
	}
	return true
}

run_window :: proc(ws: ^Workspace, opts: Window_Options) -> (report: Report, ok: bool) {
	if !ws.modal_ok || ws.closed || ws.attached {return}
	app := new(sw.App)
	if app == nil {report.first_err = .Allocation;return}
	app.ctx, app.t0 = context, time.tick_now()._nsec
	app.cfg = {user=ws,setup=workspace_setup,smoke=opts.smoke,host=strip_config()}
	ws.driver = opts
	ws.schedule.consumer = opts.tick != nil
	app.sprites = sc.Native{painter=&app.tp,allocator=context.allocator}
	env := sw.Env{user=app,display=sw.env_display,close=schedule_close,defer_frame=sw.env_defer,
	              arm_wake=wheel_arm,cancel_wake=wheel_cancel,text=sc.native_backend(&app.sprites)}
	if sw.host_init(&app.host,env,app.cfg.host) != .Ok {report.first_err = .Component;free(app);return}
	cfg := win.Config{title=opts.title,width=opts.width,height=opts.height,activate= !opts.smoke,
	                  key_mode=.Text_Client,installer=install_text_client}
	if opts.smoke && opts.smoke_installer != nil {cfg.installer = opts.smoke_installer}
	when STARTUP_FIXTURE {
		probe := ws.startup
		if !probe.partial {cfg.backend = &probe.fake.b}
	}
	hooks := win.Hooks{init=workspace_init,resize=workspace_resize,focus=workspace_focus,
	                   key=workspace_key,pointer=workspace_pointer,scroll=workspace_scroll,
	                   draw=workspace_draw,close=workspace_close}
	if opts.smoke && opts.smoke_frame != nil {hooks.draw = supervised_draw}
	when TEARDOWN_FIXTURE {
		hooks.draw,hooks.disposition = teardown_draw,teardown_disposition
	}
	result := win.run(cfg,hooks,app)
	when STARTUP_FIXTURE {
		probe.returned = !ws.init_entered || probe.exit
	}
	if !ws.init_entered {
		schedule_stop(&ws.schedule)
		ws.closed = true
		_ = dec.apply(&ws.st,.shutdown,0,0,0,0)
		if app.host.owner != nil {
			when STARTUP_FIXTURE {ws.startup.fallbacks += 1}
			if !sw.host_destroy(&app.host) {app.leaked = true}
		}
	}
	clear := !app.leaked && (!ws.init_entered || ws.close_returned) && session_clear(ws,app)
	report = {window_failure=result.failure,cleanup_failed= !clear,submitted=int(result.gpu.submitted),finished=int(result.gpu.finished),
	          failed=int(result.gpu.failed),released=ws.destroys,first_err=ws.first_err}
	when TEARDOWN_FIXTURE {
		fmt.eprintfln("WORKSPACE_OBS gpu submitted=%d finished=%d completed=%d failed=%d settled=%v clear=%v returned=%v",
		              result.gpu.submitted,result.gpu.finished,result.gpu.completed,result.gpu.failed,result.gpu.settled,clear,ws.close_returned)
	}
	ok = clear && win.result_ok(result) && !ws.failed && !app.leaked && !app.failed && !app.host.failed
	if !ok {fmt.eprintfln("workspace %v %v %s %s",report,result.failure,win.result_diag(&result),app.diag[:app.diag_len])}
	if !app.leaked && opts.verdict != nil {ok = opts.verdict(ws,app,result) && ok}
	if clear {
		ws.app,ws.attached = nil,false
		free(app)
		when STARTUP_FIXTURE {ws.startup.sessions_freed += 1}
	} else {
		// Preserve the owners if any callback or frame can still reach them.
		ws.app,ws.attached = app,true
		ok = false
	}
	return
}

supervised_draw :: proc(w: ^win.Window, user: rawptr, frame: win.Frame) -> bool {
	ws := (^Workspace)((^sw.App)(user).cfg.user)
	return workspace_draw(w,user,ws.driver.smoke_frame(ws,frame))
}

STARTUP_FIXTURE :: #config(WORKSPACE_STARTUP_FIXTURE,false)

// Only the dedicated startup executable supplies this observation record.
when STARTUP_FIXTURE {
	Startup_Probe :: struct {
		partial: bool,
		fake: win.Fake,
		inits, setups, accepted, closes, fallbacks, sessions_freed, released_live: int,
		permissions, local: [MAX_PANES]int,
		entry, exit, returned: bool,
	}

	Startup_State :: ^Startup_Probe
} else {
	Startup_State :: struct {}
}
