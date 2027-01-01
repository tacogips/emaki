#+build darwin
package emaki_workspace_host

import "../key_rules"
import "core:time"
import NS "core:sys/darwin/Foundation"
import strip "../strip"
import "core:os"
import gm "../../vendor/gekko/gpu"
import ime "../../vendor/gekko/ime"
import "core:fmt"
import sw "../strip_window"
import sc "../sprite_cache"
import win "../../vendor/gekko/window"
import dec "./decision"
import va "../view_access"
import rh "../recovery_host"

attach :: proc(ws: ^Workspace, app: ^sw.App, now: u64) -> Error {
	if !ws.modal_ok || ws.closed || ws.attached {return .Invalid}
	ws.app, ws.attached = app, true
	requested := ws.st.selected
	if !book_attach(ws,app) {return .Component}
	for box, i in ws.boxes[:ws.nboxes] {
		spec := ws.specs[i]
		id, st := sw.host_add_pane(&app.host, {
			kind=Pane_Kind(spec.kind), title=spec.title, width=spec.width, user=box, ops=pane_ops(),
			claims_cmd_j=box.kind == .Stream,
		}, now)
		if st != .Ok {return .Component}
		box.host_id, box.registered = id, true
		if box.kind == .Catalog {
			if sw.host_command(&app.host,strip.cmd_focus_step(-1),now) != .Ok ||
			   sw.host_command(&app.host,strip.cmd_consume_right_into_focused(),now) != .Ok {return .Component}
		}
		when STARTUP_FIXTURE {
			probe := ws.startup
			probe.accepted += 1
			if i == probe.stop_after && probe.partial {return .Component}
		}
	}
	return focus(ws,requested,now)
}

workspace_init :: proc(w: ^win.Window, user: rawptr, native: win.Native, renderer: ^gm.Renderer) -> bool {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	ws.init_entered = true
	when STARTUP_FIXTURE {ws.startup.inits += 1}
	// Observe the real process and window before setup can succeed or fail.
	inert := observe_inert(ws,w,native,.Init)
	if !sw.native_init(w,user,native,renderer) || !stock_idle(app) || !inert {return false}
	if !ws.silent && !ws.unattended || ws.cfg.recovery.below != rh.USER_BELOW {
		_ = rh.guard_start(&ws.recovery.guard, workspace_recovery_tick, ws)
	}
	return true
}

workspace_setup :: proc(app: ^sw.App, user: rawptr) -> bool {
	ws := (^Workspace)(user)
	when STARTUP_FIXTURE {ws.startup.setups += 1}
	access_open(ws, app)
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
	if changed {middle_stop(ws)}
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

// A drawable can precede the resize callback. Authorize the terminal
// pointer event before the strip can observe the new pixel dimensions.
admit_draw_metrics :: proc(w: ^win.Window, app: ^sw.App, m: win.Metrics) -> bool {
	ws := (^Workspace)(app.cfg.user)
	if m.revision < ws.metrics_revision {
		ws.published = false
		ws.retry_display = !ws.metrics_suspended
		return false
	}
	if !ws.have_metrics || ws.metrics != m {
		workspace_resize(w,app,m)
	}
	return ws.have_metrics && ws.metrics == m && !ws.failed && !ws.closed
}

workspace_draw :: proc(w: ^win.Window, user: rawptr, frame: win.Frame) -> bool {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	h := &app.host
	if ws.failed || app.failed || h.failed || frame.renderer == nil || frame.renderer != app.renderer ||
	   frame.pass == nil || frame.command_buffer == nil {return false}
	defer service_ensure(ws)
	ok, idx := workspace_strip_frame(w,ws,app,frame)
	// The strip encoder and its frame scope have ended. The movie joins the
	// same command, or the whole command is abandoned.
	if ok && idx >= 0 && video_append(ws,frame.renderer,frame.command_buffer,frame.pass,idx) {
		ws.published = false
		if !sw.host_defer_frame(h) {fail(ws,.Render);return false}
	}
	return ok
}

// idx is the encoded strip slot, or -1 when this turn encoded none.
workspace_strip_frame :: proc(w: ^win.Window, ws: ^Workspace, app: ^sw.App, frame: win.Frame) -> (ok: bool, idx: int) {
	h := &app.host
	if !observe_inert(ws,w,app.native,.Draw) {fail(ws,.Component);return false,-1}
	if !admit_draw_metrics(w,app,frame.metrics) {
		return !ws.failed && !ws.closed && sw.host_defer_frame(h), -1
	}
	if ws.frame.valid || has_ime_pin(ws) {
		ws.retry_display = !ws.metrics_suspended
		return sw.host_defer_frame(h), -1
	}
	metrics := sw.metrics_in(frame.metrics)
	if !frame_begin(ws,frame.command_buffer,frame.pass,frame.renderer,&app.tp,
	                         sw.target_of(metrics),frame.metrics,-1,frame.sequence) {return false,-1}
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
	if ws.closed || ws.failed {return false,-1}
	if !h.busy && video_gate(ws,frame.renderer) {return sw.host_defer_frame(h), -1}
	now := sw.now_ms(app)
	attempt, slot := sw.host_begin_attempt(h,now,frame.sequence,metrics)
	switch attempt {
	case .Skip,.Suspend,.Nested,.Defer:
		if sw.host_defer_frame(h) {return true,-1}
	case .Failed:
	case .Go:
		switch sw.native_encode_attempt(app,w,frame,slot,now) {
		case .Encoded: return true,slot
		case .Refused:
			if sw.host_defer_frame(h) {return true,-1}
		case .Failed:
		}
	}
	fail(ws,.Render)
	return false,-1
}

workspace_close_request :: proc(w: ^win.Window, user: rawptr, request: win.Close_Request) -> win.Close_Answer {
	ws := (^Workspace)((^sw.App)(user).cfg.user)
	if owner := ws.text_client.owner; owner != nil && !text_pinned(owner) && !settle_mark(ws) {return .Refuse}
	return workspace_recovery_close_request(w, user, request)
}

workspace_focus :: proc(w: ^win.Window, user: rawptr, active: bool) {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	if !validate_held_capture(ws) {fail(ws,.Component)}
	owner := ws.text_client.owner
	if !active && owner != nil && pane_composing(owner) {
		if w != nil && !w.native_state.focus.key {owner.ime_held = true} else if !settle_mark(ws) {owner.ime_held = true}
	}
	if dec.apply(&ws.st,.window,0,i128(active),0,0).interval_limit {fail(ws,.Limit)}
	if !active {middle_stop(ws); ws.pinch_owner = .None}
	if ws.st.stopped || ws.closed || ws.failed {return}
	defer service_ensure(ws)
	sw.host_focus(&app.host,active,sw.now_ms(app))
	if active && holding_mark(owner) && (owner.focused || settle_mark(ws)) {owner.ime_held = false}
	service_text_client(ws)
}

// Only the top-row number keys are workspace commands. No strip
// controller chord uses these key codes. On French layouts, digits need Shift. Resolve them outside host_key,
// which holds the host borrow while dispatching a focused pane event.
focus_digit :: proc(key: win.Key) -> int {
	if key.kind != .Down || key.is_repeat || (key.modifiers - {.Caps_Lock} != {.Command}) {return 0}
	switch key.key_code {
	case 18: return 1
	case 19: return 2
	case 20: return 3
	case 21: return 4
	case 23: return 5
	case 22: return 6
	case 26: return 7
	case 28: return 8
	case 25: return 9
	}
	return 0
}

composing :: proc(ws: ^Workspace) -> bool {
	for b in ws.boxes[:ws.nboxes] {
		if b != nil && pane_composing(b) {return true}
	}
	return false
}

focus_command :: proc(ws: ^Workspace, key: win.Key, now: u64) -> bool {
	digit := focus_digit(key)
	if digit == 0 || dec.blocked(&ws.st) || ws.closed || ws.failed || ws.app == nil {return false}
	h := &ws.app.host
	if !h.active || h.busy || !sw.host_accepting(h) {return false}
	if !settle_mark(ws) {return false}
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
		if !settle_mark(ws) {return}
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

NOT_SAVED :: "Not saved: this window does not write files"
HOP_REFUSED :: "Hop labels could not be drawn"

@(private)
hop_refused :: proc(b: ^Pane_Box) {
	b.ws.hop_note = b.ws.dec_keys[b.spec_index]
	sw.host_damage(&b.ws.app.host)
}

@(private)
save_refused :: proc(ws: ^Workspace) -> bool {
	key := dec.focus(&ws.st)
	if key == 0 do return false
	ws.save_note = key
	if ws.app != nil do sw.host_damage(&ws.app.host)
	return true
}

@(private)
clear_save_note :: proc(ws: ^Workspace) {
	if ws.save_note == 0 && ws.hop_note == 0 do return
	ws.save_note, ws.hop_note = 0, 0
	if ws.app != nil do sw.host_damage(&ws.app.host)
}

@(private)
save_chord :: proc(key: win.Key, ev: sw.Key_In) -> bool {
	mods := key.modifiers - {.Caps_Lock}
	if key.kind != .Down || (mods != {.Command} && mods != {.Command, .Shift}) do return false
	letter := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
	return letter == 's' || letter == 'S'
}

workspace_key :: proc(w: ^win.Window, user: rawptr, key: win.Key) -> bool {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	if sw.native_unscripted(app) || ws.closed || ws.failed {return false}
	if key.kind == .Down && key_rules.quit_key(key.event) {
		win.perform_close(w)
		return true
	}
	if focus_digit(key) != 0 {
		focus_command(ws, key, sw.now_ms(app))
		return true
	}
	defer service_ensure(ws)
	if key.kind == .Up && key.key_code == 49 {return space_up(ws)}
	if dec.blocked(&ws.st) {return false}
	service_space(ws)
	defer service_space(ws)
	defer drain_pointer(ws,sw.now_ms(app))
	if key.kind == .Down do clear_save_note(ws)
	ev := sw.event_key(key)
	if .Command in key.modifiers {
		if composing(ws) {
			if key.kind != .Down {return false}
			if key.event != nil {return client_shortcut(app, (^NS.Object)(key.event))}
			if save_chord(key, ev) {return save_refused(ws)}
			return marked_chord(ev)
		}
	}
	if key.kind != .Down {return false}
	handled := sw.host_key(&app.host, ev, sw.now_ms(app))
	return handled || (save_chord(key, ev) && save_refused(ws))
}

// Returning from this hook authorizes immediate release of the view and
// renderer. Keeping the Odin allocation alive cannot extend those borrows.
close_fatal :: proc(reason: string) -> ! {
	fmt.eprintfln("WORKSPACE_CLOSE_FATAL %s",reason)
	os.exit(70)
}

workspace_close :: proc(w: ^win.Window, user: rawptr, native: win.Native, reason: win.Reason) {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	rh.end(&ws.recovery.guard)
	// Sample before any release, accounting or fault injection can run.
	_ = observe_inert(ws,w,native,.Close)
	if w == nil || w.phase != .Draining || !w.stopped || w.callbacks || w.loop_active ||
	   w.depth != 1 || w.in_draw || w.draw_depth != 0 || w.close_calls != 1 ||
	   !w.init_entered || w.reason != reason || !win.gpu_snapshot(w).settled {
		close_fatal("Gekko dispatch still active")
	}
	if w.user != user || w.acquired != win.SLOTS_ALL || w.b == nil || app.renderer == nil ||
	   w.b.renderer(w.b,w) != app.renderer || w.b.native(w.b,w) != native ||
	   native.view == nil || native.window == nil {
		close_fatal("Gekko resource identity")
	}
	if !ws.init_entered || ws.close_returned || app.win != w || app.native != native ||
	   (ws.attached && (ws.app != app || !sw.extra_input_registered(app))) {
		close_fatal("native association")
	}
	if app.host.busy || app.host.leaving != 0 || ws.frame.valid || ws.pointer.driving || ws.pointer.draining || ws.text_client.servicing {
		close_fatal("dispatch still active")
	}
	when TEARDOWN_FIXTURE {
		p := probe_of(ws)
		teardown_trace("WORKSPACE_OBS close depth=%d stopped=%v settled=%v resources=true",w.depth,w.stopped,win.gpu_snapshot(w).settled)
		observe_step(p,4,reason == .Requested && held_at_close(ws) && app.up_tp &&
		             app.host.cnt.child_cancels == 0 && ws.boxes[1].lease_debt == 1 && win.gpu_snapshot(w).settled)
	}
	ws.closed = true
	ws.follow = {}
	if !validate_held_capture(ws) {fail(ws,.Component)}
	_ = dec.apply(&ws.st,.shutdown,0,0,0,0)
	when TEARDOWN_FIXTURE {
		a := ws.st.authorization
		observe_step(p,5,ws.st.stopped && ws.st.held == 0 && app.host.child_cap.active &&
		             a.kind == 7 && a.key == p.key && a.token == p.token && a.interval == p.interval)
	}
	schedule_stop(&ws.schedule)
	rh.guard_stop(&ws.recovery.guard)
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
		probe.access_seen = va.is_open(&ws.access)
		probe.entry = sw.extra_input_registered(app) && app.up_tp && app.win == w && app.renderer != nil && app.native.view == native.view &&
		              native.view != nil && ime.bound_session(rawptr(native.view)) == nil
	}
	if app.host.busy || app.host.child_cap.active || ws.st.held != 0 || dec.blocked(&ws.st) ||
	   ws.pointer.lifecycle_borrow.kind != 0 || ws.pointer.call.borrow.kind != 0 {
		close_fatal("capture still borrowed")
	}
	when TEARDOWN_FIXTURE {
		if p.fault == "early" {inject_early_permission(p,ws)} else {inject_close_fault(p,app)}
	}
	if ws.ime_registered || ws.text_client.owner != nil ||
	   (native.view != nil && ime.bound_session(rawptr(native.view)) != nil) {
		close_fatal("IME still attached")
	}
	// The movie releases while the borrowed renderer is still alive.
	if video_box(ws) != nil {
		sw.drain_for_close(app)
		if !video_shutdown(ws) {close_fatal("video still live")}
	}
	if !va.close(&ws.access) {close_fatal("accessibility still attached")}
	sw.native_close(w,user,native,reason)
	if app.host.lc.pinned {close_fatal("strip completion deadline exceeded")}
	if app.leaked {close_fatal("strip destruction refused")}
	if !book_close(&ws.book) {close_fatal("PDF frames still live")}
	if !book_close(&ws.scans) {close_fatal("Scans frames still live")}
	if native.view != nil && ime.bound_session(rawptr(native.view)) != nil {close_fatal("IME rebound")}
	if !session_clear(ws,app) {close_fatal("unreleased session resources")}
	ws.close_returned = true
	when TEARDOWN_FIXTURE {
		teardown_trace("WORKSPACE_OBS painter released=%v boxes=%d",!app.up_tp,ws.destroys)
		observe_step(p,10,!app.up_tp && ws.destroys == 5 && p.cancels == 1 && p.retired == 1 && !app.leaked)
	}
	when STARTUP_FIXTURE {
		probe.exit = probe.entry && probe.released_live == 1 && session_clear(ws,app)
	}
	ws.attached,ws.app = false,nil
}

strip_config :: proc() -> sw.Host_Config {
	cfg := sw.host_default_config()
	cfg.controller.min_width = 320
	return cfg
}

// After init, only the native close hook may unwind strip storage. Before
// init there can be no native resources or registered child callbacks.
session_clear :: proc(ws: ^Workspace, app: ^sw.App) -> bool {
	if !stock_idle(app) || ws.schedule != (Schedule{}) || rh.guard_held(&ws.recovery.guard) || va.is_open(&ws.access) {return false}
	if sw.extra_input_registered(app) || app.host.owner != nil || app.host.nrecs != 0 || sw.lc_occupied(&app.host.lc) != 0 ||
	   app.win != nil || app.renderer != nil || app.native.view != nil || app.up_tp ||
	   app.timer != {} || app.wake != nil || app.wake_block != nil ||
	   app.old_wake != nil || app.old_block != nil || ws.ime_registered || ws.text_client.owner != nil {return false}
	for slot in app.host.slots {
		if slot.block != nil || slot.live {return false}
	}
	for b in ws.boxes[:ws.nboxes] {
		if b != nil && (b.registered || b.bridge_up || b.session_attached || b.lease_debt != 0 || b.video != nil) {return false}
	}
	return true
}

// The window request of one run. Scripted runs are unattended: nothing orders, activates or
// fronts a window. Every other run lets Gekko ask for activation once.
@(private)
run_config :: proc(opts: Window_Options) -> win.Config {
	cfg := win.Config{title=opts.title,width=opts.width,height=opts.height,activate= !opts.smoke,
	                  key_mode=.Text_Client,installer=install_text_client}
	cfg.unattended = opts.smoke
	return cfg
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
	              arm_wake=wheel_arm,cancel_wake=wheel_cancel,refused=workspace_refused,text=sc.native_backend(&app.sprites)}
	if sw.host_init(&app.host,env,app.cfg.host) != .Ok {report.first_err = .Component;free(app);return}
	cfg := run_config(opts)
	when WORKSPACE_VISUAL {
		// Only the explicit manual build looks at a real window. Its helper
		// activates the process, so the session runs the interactive scheduler.
		cfg.unattended = false
	}
	if opts.smoke && opts.smoke_installer != nil {cfg.installer = opts.smoke_installer}
	when STARTUP_FIXTURE {
		probe := ws.startup
		if !probe.partial {
			// Gekko rejects an unattended or nonactivating custom backend.
			// The recording backend must fail at Block before any native window.
			cfg.backend = &probe.fake.b
			cfg.unattended,cfg.activate,cfg.nonactivating = false,false,false
		}
	}
	ws.silent,ws.unattended = opts.smoke,cfg.unattended
	hooks := win.Hooks{init=workspace_init,resize=workspace_resize,focus=workspace_focus,
	                   key=workspace_key,pointer=workspace_pointer,scroll=workspace_scroll,
	                   draw=workspace_draw,disposition=workspace_disposition,close=workspace_close,close_request=workspace_close_request}
	if cfg.unattended {hooks.unattended_service = workspace_service}
	if opts.smoke && opts.smoke_frame != nil {hooks.draw = supervised_draw}
	when TEARDOWN_FIXTURE {
		hooks.draw,hooks.disposition = teardown_draw,teardown_disposition
	}
	result := win.run(cfg,hooks,app)
	// A latched violation or missing phase ends the process before cleanup.
	inert_verdict(ws,opts.inert_required)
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
	// Outside every tick now: a close issued by a tick left its timer owned.
	// An empty owner is not asked: Gekko refuses that too off the main thread.
	collect_timer(&ws.schedule)
	if !ws.init_entered {rh.end(&ws.recovery.guard)}
	if !workspace_recovery_destroy(ws) {app.leaked = true}
	if app.timer != {} && win.timer_release(&app.timer) != .None {app.leaked = true}
	clear := !app.leaked && (!ws.init_entered || ws.close_returned) && session_clear(ws,app)
	report = {window_failure=result.failure,cleanup_failed= !clear,submitted=int(result.gpu.submitted),finished=int(result.gpu.finished),
	          failed=int(result.gpu.failed),released=ws.destroys,first_err=ws.first_err}
	when TEARDOWN_FIXTURE {
		fmt.eprintfln("WORKSPACE_OBS gpu submitted=%d finished=%d completed=%d failed=%d settled=%v clear=%v returned=%v",
		              result.gpu.submitted,result.gpu.finished,result.gpu.completed,result.gpu.failed,result.gpu.settled,clear,ws.close_returned)
	}
	ok = clear && win.result_ok(result) && !ws.failed && !app.leaked && !app.failed && !app.host.failed
	refusal := sw.host_last_refusal(&app.host)
	if opts.smoke && refusal.count != 0 {ok = false}
	if refusal.count != 0 {
		fmt.eprintfln("workspace %v %v %s %s refused %d: %s: %v: %s",
		              report, result.failure, win.result_diag(&result), app.diag[:app.diag_len],
		              refusal.count, ws.refused_pane, refusal.stage, sw.refusal_text(&refusal))
	} else if !ok {
		fmt.eprintfln("workspace %v %v %s %s",report,result.failure,win.result_diag(&result),app.diag[:app.diag_len])
	}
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

// Opt-in for the manual visual build only. No automated task defines it.
WORKSPACE_VISUAL :: #config(WORKSPACE_VISUAL,false)

// Only the dedicated startup executable supplies this observation record.
when STARTUP_FIXTURE {
	Startup_Probe :: struct {
		partial: bool,
		stop_after: int,
		fake: win.Fake,
		inits, setups, accepted, closes, fallbacks, sessions_freed, released_live: int,
		permissions, local: [MAX_PANES]int,
		entry, exit, returned, access_seen: bool,
	}

	Startup_State :: ^Startup_Probe
} else {
	Startup_State :: struct {}
}
