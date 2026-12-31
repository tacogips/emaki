#+build darwin
package emaki_strip_window

// The Gekko window session: native hooks, the text backend over CoreText, the completion
// block protocol, the service timer and the one-shot wheel wake. Everything with a decision
// in it (slots, damage, obligations, routing) lives in the headless core; this file only
// converts native values, arms timers and calls Metal.
//
// Teardown order: the close hook (timers, completions, host destroy, painter) while Gekko
// still owns the renderer; after window.run only memory is freed.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:time"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import ctl "../strip_controller"
import gm "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import sc "../sprite_cache"
import window "../../vendor/gekko/window"

SLOT_FREE :: u32(0)
SLOT_PENDING :: u32(1)
SLOT_OK :: u32(2)
SLOT_ERR :: u32(3)

TICK_INTERVAL :: 0.02 // seconds, only while work is pending
CLOSE_WAIT_NS :: i64(3_000_000_000)

Run_Config :: struct {
	title:   string,
	width:   f64,
	height:  f64,
	host:    Host_Config,
	smoke:   bool, // ignore native input that is not a scripted synthetic event
	user:    rawptr,
	// Registers panes after the renderer and painters exist.
	setup:   proc(app: ^App, user: rawptr) -> bool,
	// Runs from the service tick (never from inside a draw); returns true while it still
	// needs ticks. Used by the smoke driver.
	tick:    proc(app: ^App, user: rawptr, now: u64) -> bool,
	// Final judgement after the window closed and the host drained.
	verdict: proc(app: ^App, user: rawptr, r: window.Result) -> bool,
}

App :: struct {
	host:         Host,
	ctx:          runtime.Context,
	cfg:          Run_Config,
	win:          ^window.Window,
	native:       window.Native,
	renderer:     ^gm.Renderer,
	tp:           gtext.Painter,
	up_tp:        bool,
	sprites:      sc.Native, // CoreText backend of the text cache; stationary like the App
	t0:           i64,
	failed:       bool,
	leaked:       bool,
	more_ticks:   bool,
	timer:        window.Service_Timer, // the App must not move until it is released
	wake:         ^NS.Timer,
	wake_block:   ^NS.Block,
	old_wake:     ^NS.Timer,
	old_block:    ^NS.Block,
	diag:         [256]u8,
	diag_len:     int,
	native_abandoned: int,
}

diag :: proc(app: ^App, format: string, args: ..any) {
	msg := fmt.tprintf(format, ..args)
	n := min(len(msg), len(app.diag))
	copy(app.diag[:n], msg[:n])
	app.diag_len = n
	fmt.eprintfln("strip-window: %s", msg)
}

app_fail :: proc(app: ^App, format: string, args: ..any) {
	if !app.failed {
		diag(app, format, ..args)
	}
	app.failed = true
	host_fail(&app.host)
}

now_ms :: proc(app: ^App) -> u64 {
	d := time.tick_now()._nsec - app.t0
	if d < 0 {
		return 0
	}
	return u64(d / 1_000_000)
}

now_ns :: proc() -> i64 {
	return i64(time.tick_now()._nsec)
}

metrics_in :: proc(m: window.Metrics) -> Metrics_In {
	return Metrics_In{width = m.width, height = m.height, scale = m.scale, pixel_w = m.pixel_w, pixel_h = m.pixel_h, revision = m.revision}
}

mods_of_window :: proc(m: window.Modifiers) -> Mods {
	r: Mods
	if .Shift in m {
		r += {.Shift}
	}
	if .Control in m {
		r += {.Control}
	}
	if .Option in m {
		r += {.Option}
	}
	if .Command in m {
		r += {.Command}
	}
	return r
}

// NSEventPhase Ended (8) or Cancelled (16): the terminal event of a burst, momentum included.
scroll_terminal :: proc(phase, momentum: u64) -> bool {
	END :: u64(8 | 16)
	if momentum != 0 {
		return momentum & END != 0
	}
	return phase & END != 0
}

// ---- environment ----------------------------------------------------------------------------

env_display :: proc(user: rawptr) {
	app := (^App)(user)
	if app.win != nil {
		window.request_display(app.win)
	}
}

env_close :: proc(user: rawptr) {
	app := (^App)(user)
	if app.win != nil {
		window.request_close(app.win)
	}
}

env_defer :: proc(user: rawptr) -> bool {
	app := (^App)(user)
	if app.win == nil {
		return true
	}
	return window.defer_frame(app.win)
}

env_arm :: proc(user: rawptr, deadline_ms: u64) {
	app := (^App)(user)
	wake_arm(app, deadline_ms)
}

env_cancel :: proc(user: rawptr) {
	app := (^App)(user)
	wake_cancel(app)
}

// ---- timers -----------------------------------------------------------------------------------

timer_needed :: proc(app: ^App) -> bool {
	h := &app.host
	return host_needs_service(h) || app.more_ticks
}

service_tick :: proc(timer: ^window.Service_Timer, user: rawptr) {
	app := (^App)(user)
	context = app.ctx
	app_tick(app)
}

app_tick :: proc(app: ^App) {
	h := &app.host
	if app.win == nil || h.busy || !window.deliverable(app.win) {
		return
	}
	native_drain(app)
	native_reconcile(app)
	host_tick(h, now_ms(app))
	if app.cfg.tick != nil {
		app.more_ticks = app.cfg.tick(app, app.cfg.user, now_ms(app))
	}
	if !timer_needed(app) {
		window.timer_invalidate(&app.timer) // released later, outside the tick
	}
}

timer_start :: proc(app: ^App) -> bool {
	if window.timer_active(&app.timer) {return true}
	// Releases an invalidated timer; its own tick refuses and keeps it owned.
	if window.timer_release(&app.timer) != .None {return false}
	return window.timer_start(&app.timer, TICK_INTERVAL, service_tick, app) == .None
}

timer_ensure :: proc(app: ^App) {
	if timer_needed(app) && !timer_start(app) {
		app_fail(app, "cannot start the service timer")
	}
}

wake_fire :: proc "c" (user_data: rawptr, timer: ^NS.Timer) {
	app := (^App)(user_data)
	if app == nil {
		return
	}
	context = app.ctx
	NS.scoped_autoreleasepool()
	host_timer(&app.host, now_ms(app))
	timer_ensure(app)
}

// Retires the previous one-shot after the next arm: the callback that re-arms may be the
// previous timer's own, so it is only released one arm later (or at close).
wake_retire_old :: proc(app: ^App) {
	if app.old_wake != nil {
		app.old_wake->release()
		app.old_wake = nil
	}
	if app.old_block != nil {
		app.old_block->release()
		app.old_block = nil
	}
}

wake_cancel :: proc(app: ^App) {
	wake_retire_old(app)
	if app.wake != nil {
		app.wake->invalidate()
		app.old_wake = app.wake
		app.old_block = app.wake_block
		app.wake = nil
		app.wake_block = nil
	}
}

// Arms one wake at the absolute controller-clock deadline, replacing any earlier one.
wake_arm :: proc(app: ^App, deadline_ms: u64) {
	wake_cancel(app)
	now := now_ms(app)
	delay := 0.001
	if deadline_ms > now {
		delay = f64(deadline_ms - now) / 1000.0
	}
	blk := NS.Block_createLocalWithParam(app, wake_fire)
	if blk == nil {
		app_fail(app, "cannot create the wheel wake block")
		return
	}
	t := NS.Timer.scheduledTimerWithTimeInterval_repeats_block(NS.TimeInterval(delay), false, auto_cast blk)
	if t == nil {
		blk->release()
		app_fail(app, "cannot arm the wheel wake")
		return
	}
	t->retain()
	app.wake = t
	app.wake_block = blk
}

wake_release_all :: proc(app: ^App) {
	wake_cancel(app)
	wake_retire_old(app)
}

// ---- completion slots ---------------------------------------------------------------------------

// Runs on a Metal completion thread: release-publishes the terminal state as its last
// access to the stable slot storage.
slot_complete :: proc "c" (user: rawptr, cmd: ^gm.Command) {
	context = runtime.default_context()
	s := (^Slot_Res)(user)
	ok := gm.completed(cmd)
	intrinsics.atomic_store_explicit(&s.state, SLOT_OK if ok else SLOT_ERR, .Release)
}

native_free_slot :: proc(app: ^App, i: int) {
	s := &app.host.slots[i]
	if s.block != nil {
		s.block->release()
		s.block = nil
	}
	intrinsics.atomic_store_explicit(&s.state, SLOT_FREE, .Release)
}

// Moves every finished slot to its terminal accounting on the main thread.
native_drain :: proc(app: ^App) {
	for i in 0 ..< SLOT_COUNT {
		s := &app.host.slots[i]
		st := intrinsics.atomic_load_explicit(&s.state, .Acquire)
		if st != SLOT_OK && st != SLOT_ERR {
			continue
		}
		inc := s.inc
		res := host_complete(&app.host, i, inc, st == SLOT_OK)
		native_free_slot(app, i)
		if res == .Done && st == SLOT_ERR {
			app_fail(app, "a GPU frame failed")
		}
	}
}

// Classifies attempts after the draw that encoded them has unwound.
native_reconcile :: proc(app: ^App) {
	if app.win == nil {
		return
	}
	snap := window.gpu_snapshot(app.win)
	host_reconcile(&app.host, snap.submitted)
	native_release_abandoned(app)
}

drain_for_close :: proc(app: ^App) {
	start := now_ns()
	for {
		native_drain(app)
		native_reconcile(app)
		if lc_occupied(&app.host.lc) == 0 {
			return
		}
		if now_ns() - start > CLOSE_WAIT_NS {
			return
		}
		time.sleep(500 * time.Microsecond)
	}
}

// ---- hooks ------------------------------------------------------------------------------------------

native_init :: proc(w: ^window.Window, user: rawptr, native: window.Native, renderer: ^gm.Renderer) -> bool {
	app := (^App)(user)
	app.ctx = context
	app.host.ctx = context
	app.win = w
	app.native = native
	app.renderer = renderer
	NS.scoped_autoreleasepool()
	if e := gtext.painter_init(&app.tp, renderer); e != .None {
		diag(app, "text painter init failed: %v", e)
		app.failed = true
		return false
	}
	app.up_tp = true
	if !intrinsics.objc_send(bool, (^NS.Object)(native.window), "makeFirstResponder:", (^NS.Object)(native.view)) {
		app_fail(app, "the view refused first responder status")
		return false
	}
	if !register_extra_input(app) {
		app_fail(app, "cannot register the window for right/other button and magnify input")
		return false
	}
	if app.cfg.setup != nil && !app.cfg.setup(app, app.cfg.user) {
		app_fail(app, "pane setup failed")
		return false
	}
	if app.cfg.tick != nil {
		app.more_ticks = true
		if !timer_start(app) {
			app_fail(app, "cannot start the service timer")
			return false
		}
	}
	return true
}

native_close :: proc(w: ^window.Window, user: rawptr, native: window.Native, reason: window.Reason) {
	app := (^App)(user)
	NS.scoped_autoreleasepool()
	unregister_extra_input(app)
	host_close(&app.host)
	window.timer_invalidate(&app.timer)
	wake_release_all(app)
	drain_for_close(app)
	if lc_drain(&app.host.lc) {
		// The painter backs every cached sprite: destroy it only once the host (and with it
		// the cache) tore down. A refusal leaves ownership, painter included, alive.
		if host_destroy(&app.host) {
			if app.up_tp {
				gtext.painter_destroy(&app.tp)
				app.up_tp = false
			}
		} else {
			app.leaked = true
		}
	} else {
		lc_timeout(&app.host.lc)
		app.leaked = true
		app.failed = true
		diag(app, "GPU completion did not arrive before close")
	}
	_ = window.timer_release(&app.timer) // refused from the tick: released after the run
	app.win = nil
	app.native = {}
	app.renderer = nil
}

native_resize :: proc(w: ^window.Window, user: rawptr, m: window.Metrics) {
	app := (^App)(user)
	host_resize(&app.host, metrics_in(m), now_ms(app))
	timer_ensure(app)
}

// Real focus handling in every mode, smoke included: a genuine blur is delivered to the
// host (deactivate, cancel, child blur). The smoke driver re-asserts focus through the same
// host_focus when it finds the window inactive; it never hides a native blur.
native_focus :: proc(w: ^window.Window, user: rawptr, active: bool) {
	app := (^App)(user)
	host_focus(&app.host, active, now_ms(app))
	timer_ensure(app)
}

// A smoke run is self-driving: unscripted native input must not alter it.
native_unscripted :: proc(app: ^App) -> bool {
	return app.cfg.smoke && app.win != nil && window.synthetic_event(app.win) == nil
}

native_pointer :: proc(w: ^window.Window, user: rawptr, e: window.Pointer) {
	app := (^App)(user)
	if native_unscripted(app) {
		return
	}
	p := Pointer_In {
		button      = .Left,
		pos         = {e.x, e.y},
		mods        = mods_of_window(e.modifiers),
		click_count = u32(max(e.click_count, 0)),
	}
	switch e.kind {
	case .Down:
		p.phase = .Down
		p.token = app.host.next_token
		app.host.next_token += 1
	case .Drag:
		p.phase = .Move
		p.any_button = true
	case .Move:
		p.phase = .Move
	case .Up:
		p.phase = .Up
	case .Enter, .Leave:
		return
	}
	_ = host_pointer(&app.host, p, now_ms(app))
	timer_ensure(app)
}

native_scroll :: proc(w: ^window.Window, user: rawptr, e: window.Scroll) {
	app := (^App)(user)
	if native_unscripted(app) {
		return
	}
	wi := Wheel_In {
		pos     = {e.x, e.y},
		dx      = e.dx,
		dy      = e.dy,
		precise = e.precise,
		mods    = mods_of_window(e.modifiers),
		ended   = scroll_terminal(e.phase, e.momentum_phase),
	}
	_ = host_wheel(&app.host, wi, now_ms(app))
	timer_ensure(app)
}

// Decode the active keyboard layout without allocating an NSString copy.
// An unmapped character must not fall back to the physical US key at the same position.
layout_shortcut :: proc(chars: ^NS.String, control := false) -> rune {
	if chars == nil || chars->length() != 1 {return -1}
	r := rune(intrinsics.objc_send(u16,chars,"characterAtIndex:",NS.UInteger(0)))
	if 'A' <= r && r <= 'Z' {return r + ('a'-'A')}
	if 'a' <= r && r <= 'z' || control && r == '[' || !control && (r == ',' || r == '.') {return r}
	return -1
}

event_chars :: proc(ev: ^AK.Event) -> string {
	if ev == nil {
		return ""
	}
	s := intrinsics.objc_send(^NS.Object, (^NS.Object)(ev), "characters")
	if s == nil {
		return ""
	}
	c := intrinsics.objc_send(cstring, s, "UTF8String")
	if c == nil {
		return ""
	}
	return string(c)
}

// Text borrows the native event for the duration of the callback.
event_key :: proc(k: window.Key) -> Key_In {
	ki := Key_In {
		code      = k.key_code,
		mods      = mods_of_window(k.modifiers),
		is_repeat = k.is_repeat,
		text      = event_chars(k.event),
	}
	if .Command in ki.mods && k.event != nil {
		chars := intrinsics.objc_send(^NS.String,(^NS.Object)(k.event),"charactersIgnoringModifiers")
		ki.shortcut = layout_shortcut(chars)
	}
	return ki
}

native_key :: proc(w: ^window.Window, user: rawptr, k: window.Key) -> bool {
	app := (^App)(user)
	if k.kind != .Down || native_unscripted(app) {
		return false
	}
	ki := event_key(k)
	consumed := host_key(&app.host, ki, now_ms(app))
	timer_ensure(app)
	return consumed
}

native_draw :: proc(w: ^window.Window, user: rawptr, f: window.Frame) -> bool {
	app := (^App)(user)
	h := &app.host
	if app.failed || h.failed {
		return false
	}
	if f.renderer == nil || f.renderer != app.renderer || f.pass == nil || f.command_buffer == nil {
		return false
	}
	now := now_ms(app)
	if !h.busy {
		native_drain(app)
		if f.sequence > 0 {
			host_reconcile(h, f.sequence - 1)
			native_release_abandoned(app)
		}
	}
	attempt, idx := host_begin_attempt(h, now, f.sequence, metrics_in(f.metrics))
	switch attempt {
	case .Skip, .Suspend:
		return host_defer_frame(h)
	case .Defer, .Nested:
		timer_ensure(app)
		if !host_defer_frame(h) {
			app_fail(app, "cannot defer the frame")
			return false
		}
		return true
	case .Failed:
		timer_ensure(app)
		return false
	case .Go:
	}
	result := native_encode_attempt(app, w, f, idx, now)
	timer_ensure(app)
	switch result {
	case .Encoded: return true
	case .Refused:
		if host_defer_frame(h) {return true}
		app_fail(app, "cannot defer the refused frame")
	case .Failed:
	}
	return false
}

Encode_Result :: enum {Failed, Refused, Encoded}

// Finish one successful host_begin_attempt. The slot owns its completion block
// from registration through native_drain or native_release_abandoned.
native_encode_attempt :: proc(app: ^App, w: ^window.Window, f: window.Frame, idx: int, now: u64) -> Encode_Result {
	h := &app.host
	defer host_end_attempt(h, now)
	// lifetime: the host owns this slot until the registered block is released.
	hs := &h.slots[idx]
	blk := NS.Block_createLocalWithParam(hs, slot_complete)
	if blk == nil {
		encode_refuse(h, idx, now, .Block, "completion block allocation failed")
		return .Failed if h.failed else .Refused
	}
	target := target_of(metrics_in(f.metrics))
	if !host_encode_slot(h, idx, f.renderer, &app.tp, f.command_buffer, f.pass, target) {
		blk->release()
		host_encode_failed(h, idx, now)
		return .Failed if h.failed else .Refused
	}
	if !window.on_frame_completion(w, blk) {
		blk->release()
		encode_refuse(h, idx, now, .Register, "completion registration rejected")
		return .Failed if h.failed else .Refused
	}
	hs.block = blk
	intrinsics.atomic_store_explicit(&hs.state, SLOT_PENDING, .Release)
	if !host_encoded(h, idx) {
		lc_cancel_draw(&h.lc, idx, false)
		slot_retire(h, idx)
		host_fail(h)
		return .Failed
	}
	return .Encoded
}

native_release_abandoned :: proc(app: ^App) {
	for i in 0 ..< SLOT_COUNT {
		s := &app.host.slots[i]
		if app.host.lc.slots[i].state == .Free && intrinsics.atomic_load_explicit(&s.state, .Acquire) == SLOT_PENDING {
			native_free_slot(app, i)
			app.native_abandoned += 1
		}
	}
}

// ---- extra input: right and other buttons, magnification ----------------------------------------------
//
// Gekko's view class has no right/other mouse or magnify methods, so this package supplies
// them through `window.Config.installer`: Gekko builds a dedicated, cached subclass keyed by
// that installer's identity, runs the installer on it before registration (a refused method
// rejects the whole class) and no other Gekko window sees these methods. Each implementation
// resolves the receiving view to its own App through a registry, so a closed window's view
// resolves to nothing.

@(private = "file")
g_apps: [8]^App

// Class_Installer: adds every extra-input method to the fresh subclass. False rejects it.
install_extra_input :: proc(cls: NS.Class) -> bool {
	add :: proc(target: NS.Class, sel: cstring, imp: rawptr) -> bool {
		return bool(ObjC.class_addMethod(target, ObjC.sel_registerName(sel), auto_cast imp, "v@:@"))
	}
	ok := true
	ok = add(cls, "rightMouseDown:", auto_cast imp_right_down) && ok
	ok = add(cls, "rightMouseDragged:", auto_cast imp_right_dragged) && ok
	ok = add(cls, "rightMouseUp:", auto_cast imp_right_up) && ok
	ok = add(cls, "otherMouseDown:", auto_cast imp_other_down) && ok
	ok = add(cls, "otherMouseDragged:", auto_cast imp_other_dragged) && ok
	ok = add(cls, "otherMouseUp:", auto_cast imp_other_up) && ok
	ok = add(cls, "magnifyWithEvent:", auto_cast imp_magnify) && ok
	return ok
}

// Records the window's view so the installed methods can find their App. False when the
// registry is full or the view is missing: the window must not run without its input.
register_extra_input :: proc(app: ^App) -> bool {
	if app.native.view == nil {
		return false
	}
	for i in 0 ..< len(g_apps) {
		if g_apps[i] == nil {
			g_apps[i] = app
			return true
		}
	}
	return false
}

// UI-thread ownership query for hosts that release their App after native_close.
extra_input_registered :: proc(app: ^App) -> bool {
	if app == nil {return false}
	for entry in g_apps {
		if entry == app {return true}
	}
	return false
}

unregister_extra_input :: proc(app: ^App) {
	for i in 0 ..< len(g_apps) {
		if g_apps[i] == app {
			g_apps[i] = nil
		}
	}
}

@(private = "file")
app_for_view :: proc "contextless" (v: rawptr) -> ^App {
	for a in g_apps {
		if a != nil && rawptr(a.native.view) == v {
			return a
		}
	}
	return nil
}

@(private = "file")
deliver_extra :: proc(self: rawptr, event: ^AK.Event, phase: Pointer_Phase, button: ctl.Button, other: bool) {
	app := app_for_view(self)
	if app == nil || event == nil || native_unscripted(app) {
		return
	}
	context = app.ctx
	NS.scoped_autoreleasepool()
	x, y, ok := window.event_point(app.native.view, event)
	if !ok {
		return
	}
	btn := button
	if other {
		n := intrinsics.objc_send(int, (^NS.Object)(event), "buttonNumber")
		btn = .Middle if n == 2 else .Other
	}
	flags := transmute(u64)event->modifierFlags()
	p := Pointer_In {
		phase       = phase,
		button      = btn,
		pos         = {x, y},
		mods        = mods_of_window(window.modifiers_from_flags(flags)),
		click_count = u32(max(int(event->clickCount()), 0)),
		any_button  = phase != .Up,
	}
	if phase == .Down {
		p.token = app.host.next_token
		app.host.next_token += 1
	}
	_ = host_pointer(&app.host, p, now_ms(app))
	timer_ensure(app)
}

imp_right_down :: proc "c" (self: rawptr, _: NS.SEL, event: ^AK.Event) {
	context = runtime.default_context()
	deliver_extra(self, event, .Down, .Right, false)
}
imp_right_dragged :: proc "c" (self: rawptr, _: NS.SEL, event: ^AK.Event) {
	context = runtime.default_context()
	deliver_extra(self, event, .Move, .Right, false)
}
imp_right_up :: proc "c" (self: rawptr, _: NS.SEL, event: ^AK.Event) {
	context = runtime.default_context()
	deliver_extra(self, event, .Up, .Right, false)
}
imp_other_down :: proc "c" (self: rawptr, _: NS.SEL, event: ^AK.Event) {
	context = runtime.default_context()
	deliver_extra(self, event, .Down, .Other, true)
}
imp_other_dragged :: proc "c" (self: rawptr, _: NS.SEL, event: ^AK.Event) {
	context = runtime.default_context()
	deliver_extra(self, event, .Move, .Other, true)
}
imp_other_up :: proc "c" (self: rawptr, _: NS.SEL, event: ^AK.Event) {
	context = runtime.default_context()
	deliver_extra(self, event, .Up, .Other, true)
}
imp_magnify :: proc "c" (self: rawptr, _: NS.SEL, event: ^AK.Event) {
	context = runtime.default_context()
	app := app_for_view(self)
	if app == nil || event == nil || native_unscripted(app) {
		return
	}
	context = app.ctx
	NS.scoped_autoreleasepool()
	mag := intrinsics.objc_send(f64, (^NS.Object)(event), "magnification")
	phase := transmute(u64)event->phase()
	_ = host_pinch(&app.host, phase & 1 != 0, mag, now_ms(app))
	timer_ensure(app)
}

// ---- run ------------------------------------------------------------------------------------------------

// Runs one window to completion and returns the process status: 0 clean teardown, 1 any
// initialization, rendering, drain, verdict or shutdown failure.
run :: proc(cfg: Run_Config) -> int {
	app := new(App)
	if app == nil {
		fmt.eprintln("strip-window: out of memory")
		return 1
	}
	app.ctx = context
	app.cfg = cfg
	app.t0 = time.tick_now()._nsec
	// The painter is set up later by the native init hook; make requires it ready by then.
	app.sprites = sc.Native {
		painter   = &app.tp,
		allocator = context.allocator,
	}
	env := Env {
		user        = app,
		display     = env_display,
		close       = env_close,
		defer_frame = env_defer,
		arm_wake    = env_arm,
		cancel_wake = env_cancel,
		text        = sc.native_backend(&app.sprites),
	}
	if st := host_init(&app.host, env, cfg.host, context.allocator); st != .Ok {
		fmt.eprintfln("strip-window: host init failed: %v", st)
		free(app)
		return 1
	}
	wcfg := window.Config {
		title    = cfg.title,
		width    = cfg.width,
		height   = cfg.height,
		activate = !cfg.smoke,
		key_mode = .Normal,
		installer = install_extra_input,
	}
	hooks := window.Hooks {
		init    = native_init,
		resize  = native_resize,
		pointer = native_pointer,
		scroll  = native_scroll,
		key     = native_key,
		focus   = native_focus,
		draw    = native_draw,
		close   = native_close,
	}
	result := window.run(wcfg, hooks, app)
	// Outside every tick now. A timer still held would borrow the App, so it pins it.
	// An empty owner is not asked: Gekko refuses that too off the main thread.
	if app.timer != {} && window.timer_release(&app.timer) != .None {
		app.leaked = true
	}
	status := 0
	if !window.result_ok(result) {
		fmt.eprintfln(
			"strip-window: window run failed: %v (gpu submitted %d, finished %d, failed %d) %s",
			result.failure,
			result.gpu.submitted,
			result.gpu.finished,
			result.gpu.failed,
			window.result_diag(&result),
		)
		status = 1
	}
	if app.failed || app.host.failed {
		status = 1
	}
	if !app.leaked && cfg.verdict != nil && !cfg.verdict(app, cfg.user, result) {
		status = 1
	}
	if app.leaked {
		fmt.eprintln("strip-window: GPU work did not drain; keeping host memory alive")
		return 1
	}
	if app.host.owner != nil && !host_destroy(&app.host) {
		fmt.eprintln("strip-window: host did not tear down; keeping memory alive")
		return 1
	}
	free(app)
	return status
}
