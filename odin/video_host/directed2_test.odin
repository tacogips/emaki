#+build darwin
#+test
package video_host

// Review round 2 (group 4) directed integration tests over the real
// Gekko retained driver with the window fake Backend: zero-debt
// reconcile deferral and permanent refusal through
// re.run_ordered_window/re.progress_window, recursive-admission and
// stale-token reads around a real Pending/Done lifecycle, reading
// exclusions at zero allocation with detach re-admitting the finite
// session preflight, and ordered_validate_down occlusion/clipping
// against mutated (but production-consumed) plan geometry.

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import MTK "vendor:darwin/MetalKit"
import gt "../../vendor/gekko/gputest"
import rf "../../tests/render_frame"
import "core:time"
import gpu "../../vendor/gekko/gpu"
import re "../rich_editor"
import rich "../rich"
import rp "../rich_paint"
import ty "../typography"
import window "../../vendor/gekko/window"
import ev "../editor_video"
import rl "../rich_layout"

// --- fake retained run harness ----------------------------------------------

@(private)
Fake_Panel :: struct {
	panel:   re.Panel,
	backing: []u8,
	arena:   mem.Arena,
}

@(private)
fake_panel_init :: proc(fp: ^Fake_Panel) -> bool {
	fp.backing = make([]u8, 1 << 21, context.allocator)
	mem.arena_init(&fp.arena, fp.backing)
	alloc := mem.arena_allocator(&fp.arena)
	font, fstatus := ty.named_font("Helvetica")
	if fstatus != ty.Status.Ok {return false}
	style := re.Style{
		font = {size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1,
		wrap = true,
		cursor = .Bar,
		foreground = {0, 0, 0, 1},
		caret = {0, 0, 0, 1},
	}
	if re.init(&fp.panel, "Hello\n", nil, style, alloc) != .None {return false}
	vp0 := re.Viewport{
		bounds = {10, 20, 600, 440}, clip = {10, 20, 600, 440}, focused = false,
		metrics = {width = 640, height = 480, scale = 1, pixel_w = 640, pixel_h = 480, revision = 1},
	}
	return re.configure(&fp.panel, vp0, style).err == .None
}

@(private)
fake_panel_destroy :: proc(fp: ^Fake_Panel) {
	// Refusal (permanent-retention cases) leaves the arena to be freed
	// wholesale with its backing store below.
	_ = re.destroy(&fp.panel)
	delete(fp.backing)
}

@(private)
fake_viewport2 :: proc(user: rawptr, m: window.Metrics, active: bool) -> re.Viewport {
	return {bounds = {10, 20, 600, 440}, clip = {10, 20, 600, 440}, focused = active, metrics = m}
}

@(private)
Fake_Live_Ctx :: struct {
	fx:           ^gt.Fixture,
	w:            ^window.Window,
	panel:        ^re.Panel,
	win:          ^AK.Window,
	view:         ^MTK.View,
	orig_acquire: proc(b: ^window.Backend, w: ^window.Window, slot: window.Slot) -> bool,
	orig_native:  proc(b: ^window.Backend, w: ^window.Window) -> window.Native,
	del:          ^Fake_Delegate,
	// probe results recorded inside the fake loop
	idle_geom, idle_blocked, idle_caret_ok, idle_hit_ok: bool,
	draw_geom, draw_blocked, draw_caret_ok, draw_hit_ok, draw_gen_same: bool,
	svc_calls:    int,
	svc_geom, svc_blocked, svc_caret_ok, svc_hit_ok: bool,
	svc_keyeq, svc_run_gen_same: bool,
	after_continue_stopped, after_close_stopped, close_gen_same: bool,
	observer_calls, first_observer_at_offer, after_continue_observer, after_error_observer: int,
	after_error_stopped, error_gen_same: bool,
	run_idle_changed, run_draw_same, keyeq_draw: bool,
	rf_frame:     rf.Frame,
	handler_calls: int,
	orig_frame_commit: proc(b: ^window.Backend, w: ^window.Window),
	orig_frame_abandon: proc(b: ^window.Backend, w: ^window.Window),
}

Fake_Delegate :: struct {
	inits:     int,
	shutdowns: int,
	mode:      int, // 0 Busy once then None, 1 always Paint
	ctx:       ^Fake_Live_Ctx,
	svc_mode:  int, // 0 Continue, 1 Close
}

@(private)
fake_del_init :: proc(user: rawptr, painter: ^rp.Painter, renderer: ^gpu.Renderer) -> re.Error {
	(^Fake_Delegate)(user).inits += 1
	return .None
}

@(private)
fake_del_shutdown :: proc(user: rawptr, renderer: ^gpu.Renderer) -> re.Error {
	f := (^Fake_Delegate)(user)
	f.shutdowns += 1
	if f.mode == 1 {return .Paint}
	if f.shutdowns == 1 {return .Busy}
	return .None
}

@(private)
fake_renderer :: proc(b: ^window.Backend, w: ^window.Window) -> ^gpu.Renderer {
	f := (^window.Fake)(b.data)
	return gt.renderer((^Fake_Live_Ctx)(f.user).fx)
}

@(private)
fake_close_loop :: proc(w: ^window.Window, f: ^window.Fake) {
	window.request_close(w)
}

@(private)
fake_backend_setup :: proc(fk: ^window.Fake, ctx: ^Fake_Live_Ctx) -> window.Config {
	window.fake_init(fk)
	fk.user = ctx
	fk.loop_script = fake_close_loop
	fk.b.renderer = fake_renderer
	return {title = "ret", width = 100, height = 100, backend = &fk.b}
}

// --- live fake-backend run: real offscreen native view ----------------------
// The fake backend's empty Native makes host_bind fail before the loop
// ever runs. The wrappers below supply a real (never-fronted) window
// and MTKView of an ime-installed class so init reaches Live state;
// the rich_editor wrapper IMPs (key_equivalent/run_action) are not
// installed on this class, so those entries are probed through the
// window_ordered_blocked predicate instead of selector invocation.

@(private)
fake_make_native :: proc(ctx: ^Fake_Live_Ctx) {
	cls := re.ordered_view_class()
	if cls == nil {return}
	ctx.win = nil
	frame := NS.Rect{{0, 0}, {800, 600}}
	win := AK.Window.alloc()->initWithContentRect(frame, {.Titled, .Closable, .Resizable, .Miniaturizable}, .Buffered, false)
	if win == nil {return}
	win->setReleasedWhenClosed(false)
	raw := intrinsics.objc_send(^MTK.View, (^MTK.View)(cls), "alloc")
	if raw == nil {
		win->release()
		return
	}
	view := raw->initWithFrame(frame, gt.renderer(ctx.fx).device)
	if view == nil {
		win->release()
		return
	}
	ctx.win = win
	ctx.view = view
	win->setContentView(view)
}

@(private)
fake_acquire :: proc(b: ^window.Backend, w: ^window.Window, slot: window.Slot) -> bool {
	ctx := (^Fake_Live_Ctx)((^window.Fake)(b.data).user)
	ctx.w = w
	if slot == .View && ctx.win == nil {
		fake_make_native(ctx)
	}
	return ctx.orig_acquire(b, w, slot)
}

@(private)
fake_native_live :: proc(b: ^window.Backend, w: ^window.Window) -> window.Native {
	ctx := (^Fake_Live_Ctx)((^window.Fake)(b.data).user)
	return {window = ctx.win, view = ctx.view}
}

@(private)
fake_del_service :: proc(user: rawptr, surface_epoch: u64) -> (re.Service_Action, re.Error) {
	f := (^Fake_Delegate)(user)
	ctx := f.ctx
	ctx.svc_calls += 1
	if ctx.svc_calls == 1 {ctx.first_observer_at_offer = ctx.observer_calls}
	ctx.svc_geom = re.window_geom_blocked(ctx.w)
	ctx.svc_blocked = re.window_ordered_blocked(ctx.w)
	_, _, cok := re.window_bridge_caret(ctx.w, {}, 0, 1)
	ctx.svc_caret_ok = cok
	_, hok := re.window_bridge_hit(ctx.w, {}, {0, 0})
	ctx.svc_hit_ok = hok
	ctx.svc_keyeq = re.window_key_equivalent(ctx.w, rawptr(uintptr(1)))
	g0 := ctx.panel.generation
	re.window_run_action(ctx.w, "x", {})
	ctx.svc_run_gen_same = ctx.panel.generation == g0
	if f.svc_mode == 2 {return {}, .Paint}
	if f.svc_mode == 1 {return {kind = .Close}, .None}
	return {kind = .Continue}, .None
}

@(private)
fake_del_demand :: proc(user: rawptr, panel: ^re.Panel) -> re.Error {
	return .None
}

@(private)
fake_del_encode :: proc(user: rawptr, panel: ^re.Panel, renderer: ^gpu.Renderer, cmd: ^gpu.Command, pass: ^gpu.Pass, logical: [2]f64, pixels: [2]int, metrics: window.Metrics, media: rp.Media_Provider, ticket: ^re.Frame_Ticket) -> (bool, bool, re.Error) {
	return false, false, .None
}

@(private)
fake_live_loop :: proc(w: ^window.Window, f: ^window.Fake) {
	ctx := (^Fake_Live_Ctx)(f.user)
	p := ctx.panel
	// Idle: guards clear, the real bridge answers geometry queries,
	// and run_action actually dispatches (a plain typed key changes
	// the document generation; select-all would not).
	ctx.idle_geom = re.window_geom_blocked(w)
	ctx.idle_blocked = re.window_ordered_blocked(w)
	// Effective focus: dispatch inserts keys only into a focused
	// panel, so synthesize the grant before the idle shortcut probe.
	re.window_force_focus(w, true)
	rg0 := p.generation
	re.window_run_action(w, "x", {})
	ctx.run_idle_changed = p.generation != rg0
	rect, _, cok := re.window_bridge_caret(w, {}, 0, 1)
	ctx.idle_caret_ok = cok
	_, hok := re.window_bridge_hit(w, {}, {rect.x + 1, rect.y + 1})
	ctx.idle_hit_ok = hok
	// In-draw: both guards refuse and neither query touches layout.
	w.in_draw = true
	g0, l0 := p.generation, p.layout_gen
	_, _, dcok := re.window_bridge_caret(w, {}, 0, 1)
	_, dhok := re.window_bridge_hit(w, {}, {rect.x + 1, rect.y + 1})
	ctx.draw_caret_ok = dcok
	ctx.draw_hit_ok = dhok
	ctx.draw_geom = re.window_geom_blocked(w)
	ctx.draw_blocked = re.window_ordered_blocked(w)
	ctx.draw_gen_same = p.generation == g0 && p.layout_gen == l0
	// Actual shortcut entries under in-draw: both suppressed, no dispatch.
	g2 := p.generation
	re.window_run_action(w, "x", {})
	ctx.run_draw_same = p.generation == g2
	ctx.keyeq_draw = re.window_key_equivalent(w, rawptr(uintptr(1)))
	w.in_draw = false
	// Service ticks: Continue proceeds; Close stops the window inside
	// the same tick with no dispatch (generation unchanged).
	fd := ctx.del
	re.window_service_tick(w)
	ctx.after_continue_stopped = w.stopped
	fd.svc_mode = 1
	g1 := p.generation
	re.window_service_tick(w)
	ctx.after_close_stopped = w.stopped
	ctx.close_gen_same = p.generation == g1
	window.request_close(w)
}

@(private)
fake_live_setup :: proc(fk: ^window.Fake, ctx: ^Fake_Live_Ctx) -> window.Config {
	window.fake_init(fk)
	fk.user = ctx
	fk.loop_script = fake_live_loop
	ctx.orig_acquire = fk.b.acquire
	ctx.orig_native = fk.b.native
	fk.b.acquire = fake_acquire
	fk.b.native = fake_native_live
	fk.b.renderer = fake_renderer
	return {title = "ret", width = 800, height = 600, backend = &fk.b}
}

// Zero-debt reconcile deferral: the first shutdown turn defers at zero
// GPU debt (retained Pending, same renderer, no native release), a
// recursive admission is refused Busy without touching the token, and
// the resumed turn finishes exactly once through Done with one final
// release. Progress after Done is Stale with a zero result.
@(test)
directed_fake_backend_deferred_shutdown_done :: proc(t: ^testing.T) {
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) {return}
	defer _ = gt.destroy(&fixture)
	fp: Fake_Panel
	if !testing.expect(t, fake_panel_init(&fp)) {return}
	defer fake_panel_destroy(&fp)
	fk: window.Fake
	lctx := Fake_Live_Ctx{fx = &fixture}
	cfg := fake_backend_setup(&fk, &lctx)
	defer window.fake_destroy(&fk)
	fake := Fake_Delegate{}
	cont: re.Window_Continuation
	client := re.Client{
		viewport = fake_viewport2,
		delegate = {user = &fake, continuation = &cont, init = fake_del_init, shutdown = fake_del_shutdown},
	}
	out := re.run_ordered_window(&fp.panel, cfg, client)
	testing.expect_value(t, out.status, window.Retirement_Status.Pending)
	testing.expect_value(t, fake.inits, 1)
	testing.expect_value(t, fake.shutdowns, 1)
	testing.expect(t, cont.owner != 0)
	testing.expect_value(t, fp.panel.adapters, 1)
	testing.expect_value(t, fk.counts[.Release], 0)
	// Recursive admission while pending: Busy, token and stages untouched.
	owner0 := cont.owner
	busy := re.run_ordered_window(&fp.panel, cfg, client)
	testing.expect_value(t, busy.status, window.Retirement_Status.Busy)
	testing.expect_value(t, busy.host_err, re.Error.Busy)
	testing.expect_value(t, fake.shutdowns, 1)
	testing.expect_value(t, cont.owner, owner0)
	// Resumed progress turn: shutdown succeeds, one release, Done.
	done := re.progress_window(&cont)
	testing.expect_value(t, done.status, window.Retirement_Status.Done)
	testing.expect_value(t, fake.shutdowns, 2)
	testing.expect(t, fk.counts[.Release] > 0)
	testing.expect_value(t, fp.panel.adapters, 0)
	testing.expect(t, cont.host == nil)
	testing.expect_value(t, re.window_outcome(&cont).status, window.Retirement_Status.Done)
	// Stale token after Done: zero result, no timeout, no re-shutdown.
	stale := re.progress_window(&cont)
	testing.expect_value(t, stale.status, window.Retirement_Status.Stale)
	testing.expect_value(t, stale.result, window.Result{})
	testing.expect_value(t, fake.shutdowns, 2)
}

// Live-loop guards: with a real offscreen native view of the
// rich_editor-installed class the ordered run reaches Live state, so
// IME geometry answers at idle, refuses during in-draw without
// touching layout, and refuses under the service offer's busy guard;
// the actual run_action/key_equivalent entries dispatch at idle and
// are suppressed (no generation change) in-draw and under busy; a
// Close action stops the window inside the same service tick
// without dispatch.
@(test)
directed_fake_backend_live_guards :: proc(t: ^testing.T) {
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) {return}
	defer _ = gt.destroy(&fixture)
	fp: Fake_Panel
	if !testing.expect(t, fake_panel_init(&fp)) {return}
	defer fake_panel_destroy(&fp)
	fk: window.Fake
	lctx := Fake_Live_Ctx{fx = &fixture, panel = &fp.panel}
	cfg := fake_live_setup(&fk, &lctx)
	defer window.fake_destroy(&fk)
	defer {
		if lctx.win != nil {
			lctx.win->release()
			if lctx.view != nil {lctx.view->release()}
		}
	}
	fake := Fake_Delegate{ctx = &lctx}
	lctx.del = &fake
	cont: re.Window_Continuation
	client := re.Client{
		viewport = fake_viewport2,
		delegate = {
			user = &fake, continuation = &cont, init = fake_del_init, shutdown = fake_del_shutdown,
			reconcile_demand = fake_del_demand, encode = fake_del_encode, on_service = fake_del_service,
		},
	}
	out := re.run_ordered_window(&fp.panel, cfg, client)
	testing.expect_value(t, out.status, window.Retirement_Status.Pending)
	testing.expect_value(t, fake.inits, 1)
	// Idle answers and in-draw refusals recorded inside the loop.
	testing.expect(t, !lctx.idle_geom && !lctx.idle_blocked)
	testing.expect(t, lctx.idle_caret_ok && lctx.idle_hit_ok)
	testing.expect(t, lctx.run_idle_changed)
	testing.expect(t, lctx.draw_geom && lctx.draw_blocked)
	testing.expect(t, !lctx.draw_caret_ok && !lctx.draw_hit_ok && lctx.draw_gen_same)
	testing.expect(t, lctx.run_draw_same && !lctx.keyeq_draw)
	// Service offer: busy guard held during the callback, Continue
	// proceeds, Close stops the window in the same tick undispatched.
	testing.expect_value(t, lctx.svc_calls, 2)
	testing.expect(t, lctx.svc_geom && lctx.svc_blocked && !lctx.svc_caret_ok && !lctx.svc_hit_ok)
	testing.expect(t, !lctx.svc_keyeq && lctx.svc_run_gen_same)
	testing.expect(t, !lctx.after_continue_stopped && lctx.after_close_stopped && lctx.close_gen_same)
	done := re.progress_window(&cont)
	testing.expect_value(t, done.status, window.Retirement_Status.Done)
	testing.expect_value(t, fake.shutdowns, 2)
}

// --- same-tick service ordering and service-error close --------------------
// A counting media observer stands in for production service_media
// (editor_video.service, which pumps): the on_service offer must run
// BEFORE the first observer service in the same tick, and a delegate
// error must close the window in that tick with no dispatch (panel
// generation unchanged) and no further observer service.

@(private)
fake_observer_service :: proc(user: rawptr, can_publish: bool) -> (bool, bool, re.Error) {
	ctx := (^Fake_Live_Ctx)(user)
	ctx.observer_calls += 1
	return false, false, .None
}

@(private)
fake_observer_layout :: proc(user: rawptr, view: rl.View, items: []rich.Rich_Element, viewport: re.Viewport, generation: u64) {
}

@(private)
fake_observer_invalidated :: proc(user: rawptr, items: []rich.Rich_Element, replaced: bool) {
}

@(private)
fake_order_loop :: proc(w: ^window.Window, f: ^window.Fake) {
	ctx := (^Fake_Live_Ctx)(f.user)
	p := ctx.panel
	ctx.del.svc_mode = 0
	re.window_service_tick(w)
	ctx.after_continue_observer = ctx.observer_calls
	g0 := p.generation
	ctx.del.svc_mode = 2
	re.window_service_tick(w)
	ctx.after_error_stopped = w.stopped
	ctx.error_gen_same = p.generation == g0
	ctx.after_error_observer = ctx.observer_calls
	window.request_close(w)
}

@(test)
directed_fake_backend_service_order_and_error :: proc(t: ^testing.T) {
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) {return}
	defer _ = gt.destroy(&fixture)
	fp: Fake_Panel
	if !testing.expect(t, fake_panel_init(&fp)) {return}
	defer fake_panel_destroy(&fp)
	fk: window.Fake
	lctx := Fake_Live_Ctx{fx = &fixture, panel = &fp.panel}
	cfg := fake_live_setup(&fk, &lctx)
	fk.loop_script = fake_order_loop
	defer window.fake_destroy(&fk)
	defer {
		if lctx.win != nil {
			lctx.win->release()
			if lctx.view != nil {lctx.view->release()}
		}
	}
	observer := re.Media_Observer {
		service = fake_observer_service, layout = fake_observer_layout,
		invalidated = fake_observer_invalidated, user = &lctx,
	}
	testing.expect_value(t, re.attach_media_observer(&fp.panel, observer), re.Error.None)
	fake := Fake_Delegate{ctx = &lctx}
	lctx.del = &fake
	cont: re.Window_Continuation
	client := re.Client{
		viewport = fake_viewport2,
		delegate = {
			user = &fake, continuation = &cont, init = fake_del_init, shutdown = fake_del_shutdown,
			reconcile_demand = fake_del_demand, encode = fake_del_encode, on_service = fake_del_service,
		},
	}
	out := re.run_ordered_window(&fp.panel, cfg, client)
	testing.expect_value(t, out.status, window.Retirement_Status.Pending)
	testing.expect_value(t, lctx.svc_calls, 2)
	// Offer before service in the same tick; error closes undispatched
	// with no second observer service.
	testing.expect_value(t, lctx.first_observer_at_offer, 0)
	testing.expect_value(t, lctx.after_continue_observer, 1)
	testing.expect_value(t, lctx.after_error_observer, 1)
	testing.expect(t, lctx.after_error_stopped && lctx.error_gen_same)
	done := re.progress_window(&cont)
	testing.expect_value(t, done.status, window.Retirement_Status.Done)
	testing.expect_value(t, re.detach_media_observer(&fp.panel, &lctx), re.Error.None)
}

// --- succeeding finite reading session after detach -------------------------
// The session run needs (a) the backend parameter added to
// run_reading_session, (b) synthesized effective focus
// (window_force_focus), and (c) real frame cycles: the wrappers below
// begin/commit genuine gt commands per frame_begin/frame_commit and
// complete immediately, mirroring render_frame.

@(private)
fake_reading_handler :: proc(user: rawptr, p: ^re.Panel, key: re.Reading_Key) -> re.Error {
	(^Fake_Live_Ctx)(user).handler_calls += 1
	return .None
}

@(private)
fake_frame_begin :: proc(b: ^window.Backend, w: ^window.Window, fr: ^window.Frame) -> window.Frame_Decision {
	ctx := (^Fake_Live_Ctx)((^window.Fake)(b.data).user)
	if ctx.rf_frame.pass != nil {
		rf.release(&ctx.rf_frame)
	}
	if rf.begin(&ctx.rf_frame, ctx.fx, {1600, 1200}) != .Ok {return .Skip}
	fr.pass = ctx.rf_frame.pass
	fr.command_buffer = ctx.rf_frame.cmd
	fr.metrics = (^window.Fake)(b.data).metrics
	fr.renderer = gt.renderer(ctx.fx)
	return .Draw
}

@(private)
fake_frame_commit :: proc(b: ^window.Backend, w: ^window.Window) {
	ctx := (^Fake_Live_Ctx)((^window.Fake)(b.data).user)
	if ctx.rf_frame.pass != nil {
		_ = gt.commit(&ctx.rf_frame.work)
		// render_frame.release closes submitted work, which requires
		// terminal completion: wait synchronously before the fake
		// backend reports the frame settled.
		_ = gt.wait(&ctx.rf_frame.work)
		ctx.rf_frame.submitted = true
	}
	ctx.orig_frame_commit(b, w)
}

@(private)
fake_frame_abandon :: proc(b: ^window.Backend, w: ^window.Window) {
	ctx := (^Fake_Live_Ctx)((^window.Fake)(b.data).user)
	ctx.orig_frame_abandon(b, w)
	if ctx.rf_frame.pass != nil {
		rf.release(&ctx.rf_frame)
	}
}

@(private)
fake_reading_loop :: proc(w: ^window.Window, f: ^window.Fake) {
	re.window_force_focus(w, true)
	for _ in 0 ..< 500 {
		if w.stopped {break}
		_ = window.window_frame_cycle(w)
		re.window_service_tick(w)
		time.sleep(time.Millisecond)
	}
	window.request_close(w)
}

@(private)
fake_reading_setup :: proc(fk: ^window.Fake, ctx: ^Fake_Live_Ctx) -> window.Config {
	window.fake_init(fk)
	fk.user = ctx
	fk.complete_on_commit = 1
	fk.loop_script = fake_reading_loop
	ctx.orig_acquire = fk.b.acquire
	ctx.orig_native = fk.b.native
	ctx.orig_frame_commit = fk.b.frame_commit
	ctx.orig_frame_abandon = fk.b.frame_abandon
	fk.b.acquire = fake_acquire
	fk.b.native = fake_native_live
	fk.b.renderer = fake_renderer
	fk.b.frame_begin = fake_frame_begin
	fk.b.frame_commit = fake_frame_commit
	fk.b.frame_abandon = fake_frame_abandon
	return {title = "reading", width = 800, height = 600, backend = &fk.b}
}

@(test)
directed_reading_session_succeeds_after_detach :: proc(t: ^testing.T) {
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) {return}
	defer _ = gt.destroy(&fixture)
	fp: Fake_Panel
	if !testing.expect(t, fake_panel_init(&fp)) {return}
	defer fake_panel_destroy(&fp)
	fk: window.Fake
	lctx := Fake_Live_Ctx{fx = &fixture, panel = &fp.panel}
	cfg := fake_reading_setup(&fk, &lctx)
	defer window.fake_destroy(&fk)
	defer {
		if lctx.win != nil {
			lctx.win->release()
			if lctx.view != nil {lctx.view->release()}
		}
		if lctx.rf_frame.pass != nil {
			rf.release(&lctx.rf_frame)
		}
	}
	_ = cfg
	h: Host
	testing.expect_value(t, attach(&h, &fp.panel, mem.arena_allocator(&fp.arena)), re.Error.None)
	defer _ = close(&h)
	keys := [1]re.Reading_Key{.Next}
	// Attached: refused Busy before any window work (observer intact).
	refused := re.run_reading_session(&fp.panel, "t", &lctx, fake_reading_handler, keys[:], 5000, {}, &fk.b)
	testing.expect_value(t, refused.status, re.Reading_Session_Status.Busy)
	testing.expect_value(t, fp.panel.adapters, 0)
	// Detach, then the same session runs to Success over the fake
	// backend: one key dispatched, presentations credited per key.
	testing.expect_value(t, close(&h), re.Error.None)
	testing.expect(t, !fp.panel.media_attached)
	r := re.run_reading_session(&fp.panel, "t", &lctx, fake_reading_handler, keys[:], 5000, {}, &fk.b)
	testing.expect_value(t, r.status, re.Reading_Session_Status.Success)
	testing.expect(t, r.ok)
	testing.expect_value(t, lctx.handler_calls, 1)
	testing.expect_value(t, r.actions, u32(1))
	testing.expect(t, r.presentations >= 2)
	testing.expect_value(t, fp.panel.adapters, 0)
}

foreign import vh_libc "system:System"

@(default_calling_convention = "c")
foreign vh_libc {
	@(link_name = "fork")
	vh_fork :: proc() -> i32 ---
	@(link_name = "waitpid")
	vh_waitpid :: proc(pid: i32, status: ^i32, options: i32) -> i32 ---
	@(link_name = "_exit")
	vh__exit :: proc(status: i32) ---
	@(link_name = "getenv")
	vh_getenv :: proc(name: cstring) -> cstring ---
	@(link_name = "setenv")
	vh_setenv :: proc(name, value: cstring, overwrite: i32) -> i32 ---
}

// Permanent refusal: shutdown fails non-Busy, the driver holds Pending
// with the host retained (no release, no adapter credit taken), and
// the latched stage is never retried. This run never reaches Done by
// design, and the Gekko retained owner it leaves pending holds the
// process-wide run guard, so in-process it would poison every later
// retained run in this test binary (Nested_Run). It therefore runs
// in a fresh exec of this test binary (marker env var): a plain fork
// child cannot create a Metal command queue after fork, while the
// exec'd process runs the suite normally until this test, executes
// the scenario, and exits with the verdict before any later test;
// the parent process never claims the guard.
@(private)
perm_refusal_scenario :: proc(t: ^testing.T) -> bool {
	ok := true
	fixture: gt.Fixture
	ok = testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) && ok
	if !ok {return false}
	defer _ = gt.destroy(&fixture)
	fp: Fake_Panel
	ok = testing.expect(t, fake_panel_init(&fp)) && ok
	if !ok {return false}
	defer fake_panel_destroy(&fp)
	fk: window.Fake
	lctx := Fake_Live_Ctx{fx = &fixture}
	cfg := fake_backend_setup(&fk, &lctx)
	defer window.fake_destroy(&fk)
	fake := Fake_Delegate{mode = 1}
	cont: re.Window_Continuation
	client := re.Client{
		viewport = fake_viewport2,
		delegate = {user = &fake, continuation = &cont, init = fake_del_init, shutdown = fake_del_shutdown},
	}
	out := re.run_ordered_window(&fp.panel, cfg, client)
	ok = testing.expect_value(t, out.status, window.Retirement_Status.Pending) && ok
	ok = testing.expect_value(t, fake.shutdowns, 1) && ok
	ok = testing.expect_value(t, fk.counts[.Release], 0) && ok
	for _ in 0 ..< 2 {
		p := re.progress_window(&cont)
		ok = testing.expect_value(t, p.status, window.Retirement_Status.Pending) && ok
		ok = testing.expect_value(t, fake.shutdowns, 1) && ok
		ok = testing.expect(t, cont.host != nil) && ok
		ok = testing.expect_value(t, fp.panel.adapters, 1) && ok
		ok = testing.expect_value(t, fk.counts[.Release], 0) && ok
	}
	return ok
}

@(test)
directed_fake_backend_permanent_refusal :: proc(t: ^testing.T) {
	if vh_getenv("VH_PERM_REFUSAL_CHILD") != nil {
		ok := perm_refusal_scenario(t)
		vh__exit(ok ? 0 : 1)
	}
	pid := vh_fork()
	if pid == 0 {
		_ = vh_setenv("VH_PERM_REFUSAL_CHILD", "1", 1)
		// Re-exec this test binary. argv[0] under the Odin test
		// runner is not a reliable executable path (the child
		// exited 127 = execl failure in the verify run), so resolve
		// the running executable directly and fall back to argv[0].
		if exe, eerr := os.get_executable_path(context.temp_allocator); eerr == nil {
			path, perr := strings.clone_to_cstring(exe, context.temp_allocator)
			if perr == runtime.Allocator_Error.None {
				_ = posix.execl(path, path, cstring(nil))
			}
		}
		if len(os.args) > 0 {
			path, perr := strings.clone_to_cstring(os.args[0], context.temp_allocator)
			if perr == runtime.Allocator_Error.None {
				_ = posix.execl(path, path, cstring(nil))
			}
		}
		vh__exit(127)
	}
	testing.expect(t, pid > 0)
	if pid <= 0 {return}
	status: i32
	for {
		rc := vh_waitpid(pid, &status, 0)
		if rc == pid {break}
		if rc >= 0 {break}
	}
	testing.expect_value(t, status, i32(0))
}

// --- zero-allocation reading exclusions and detach re-admission ---------------

@(private)
Count_State :: struct {
	backing: runtime.Allocator,
	n:       int,
}

@(private)
count_alloc_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	cs := (^Count_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		cs.n += 1
	}
	return cs.backing.procedure(cs.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Both reading exclusions refuse before any allocation, and after
// vh.close detaches, every finite-session preflight condition is
// clear again. (run_reading_session builds its own AppKit Config
// with no backend injection point, so a windowless successful run
// cannot be driven; its Busy preflight is the observable contract.)
@(test)
directed_reading_exclusions_zero_alloc :: proc(t: ^testing.T) {
	cs := Count_State{backing = context.allocator}
	alloc := runtime.Allocator{procedure = count_alloc_proc, data = &cs}
	panel: re.Panel
	h: Host
	font, fstatus := ty.named_font("Helvetica")
	if !testing.expect_value(t, fstatus, ty.Status.Ok) {return}
	style := re.Style {
		font = {size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1,
		wrap = true,
		cursor = .Bar,
		foreground = {0, 0, 0, 1},
		caret = {0, 0, 0, 1},
	}
	if !testing.expect_value(t, re.init(&panel, "Hello\n", nil, style, alloc), re.Error.None) {return}
	vp0 := re.Viewport {
		bounds = {10, 20, 600, 440},
		clip = {10, 20, 600, 440},
		focused = false,
		metrics = {width = 640, height = 480, scale = 1, pixel_w = 640, pixel_h = 480, revision = 1},
	}
	if !testing.expect_value(t, re.configure(&panel, vp0, style).err, re.Error.None) {return}
	if !testing.expect_value(t, attach(&h, &panel, alloc), re.Error.None) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	cs.n = 0
	r := re.run_reading_session(&panel, "t", nil, directed_reading_handler, {}, 1000)
	testing.expect_value(t, r.status, re.Reading_Session_Status.Busy)
	testing.expect_value(t, cs.n, 0)
	c, cerr := client(&h, re.Client{viewport = directed_viewport})
	testing.expect_value(t, cerr, re.Error.None)
	cs.n = 0
	res, err := re.run_window(&panel, window.Config{}, c, directed_reading_handler)
	testing.expect_value(t, err, re.Error.Invalid)
	testing.expect_value(t, res.failure, window.Failure.Bad_Config)
	testing.expect_value(t, cs.n, 0)
	testing.expect_value(t, close(&h), re.Error.None)
	testing.expect(t, !panel.media_attached)
	testing.expect_value(t, panel.busy, 0)
	testing.expect_value(t, panel.adapters, 0)
	testing.expect(t, !panel.focused && !panel.comp.active && !panel.dragging)
}

// --- ordered Down validation: valid, clipped-out, and occluded hits ---------

// Flow layout stacks block media disjointly; overlap is fabricated by
// moving the later sibling's plan rects (the slices production paint
// and press consume) onto the video control strip, then restoring
// them. Validation itself is the production reverse-paint-order walk.
@(test)
directed_validate_down_valid_clipped_occluded :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, true) {return}
	defer {
		// The inserted video resident may still be draining; retry
		// close (each attempt drains it one poll) until it detaches,
		// so the panel destroy below is not refused with media
		// attached. Sleep between attempts: a tight spin outruns
		// the worker thread that must finish opening the (missing)
		// source before join_ready reports, which left every close
		// Busy and leaked the whole panel (100 leaks in the
		// verify run). Bounded at 5000 x 1ms.
		for _ in 0 ..< 5000 {
			if close(&h) == .None {break}
			time.sleep(time.Millisecond)
		}
		_ = re.destroy(&panel)
	}
	testing.expect(t, re.dispatch(&panel, {kind = .Insert_Element, media = rich.Video{src = "/nonexistent/video-host-nope.mov"}}).changed)
	testing.expect(t, re.dispatch(&panel, {kind = .Insert_Element, media = rich.Image{src = "occ2.png", alt = "occ"}}).changed)
	testing.expect_value(t, re.layout(&panel), re.Error.None)
	vid_id, img_id: u64
	for item in re.state(&panel).content.elements {
		if _, is_vid := item.media.(rich.Video); is_vid {vid_id = item.id}
		if im, is_img := item.media.(rich.Image); is_img && im.src == "occ2.png" {img_id = item.id}
	}
	testing.expect(t, vid_id != 0 && img_id != 0 && vid_id != img_id)
	if vid_id == 0 || img_id == 0 {return}
	pv, live := re.view(&panel)
	testing.expect(t, live)
	if !live {return}
	origin := [2]f64{panel.vp.bounds.x, panel.vp.bounds.y}
	vid_raw, vid_pub, img_raw, img_pub := -1, -1, -1, -1
	for raw, i in pv.raw_media {
		if raw.id == vid_id {vid_raw = i}
		if raw.id == img_id {img_raw = i}
	}
	for pub, i in pv.media {
		if pub.id == vid_id {vid_pub = i}
		if pub.id == img_id {img_pub = i}
	}
	testing.expect(t, vid_raw >= 0 && vid_pub >= 0 && img_raw >= 0 && img_pub >= 0)
	if vid_raw < 0 || vid_pub < 0 || img_raw < 0 || img_pub < 0 {return}
	slot_vid := rp.irect_to_rect(pv.raw_media[vid_raw].rect, origin)
	testing.expect(t, slot_vid.width >= 48 && slot_vid.height >= 32)
	offered: re.Service_View
	offered.current = true
	offered.layout_gen = re.layout_generation(&panel)
	offered.controls[0] = {id = vid_id, slot = vid_raw, slot_rect = slot_vid, clip = rp.irect_to_rect(pv.media[vid_pub].rect, origin)}
	offered.control_count = 1
	tx := slot_vid.x + 12
	ty := slot_vid.y + slot_vid.height - 10
	// Uncovered toggle hit validates.
	testing.expect_value(t, ev.ordered_validate_down(&h.media, offered, tx, ty), re.Error.None)
	// Clipped-out: published rect shrinks above the strip, so the
	// toggle point is inside the slot but outside the effective clip.
	saved_pub := pv.media[vid_pub].rect
	pv.media[vid_pub].rect.h -= 20
	offered.controls[0].clip = rp.irect_to_rect(pv.media[vid_pub].rect, origin)
	testing.expect_value(t, ev.ordered_validate_down(&h.media, offered, tx, ty), re.Error.Invalid)
	pv.media[vid_pub].rect = saved_pub
	offered.controls[0].clip = rp.irect_to_rect(saved_pub, origin)
	testing.expect_value(t, ev.ordered_validate_down(&h.media, offered, tx, ty), re.Error.None)
	// Occluded: the later image rect covers the toggle point; the
	// walk must refuse without falling through to the video, while a
	// seek point outside the covering rect still validates.
	saved_img_raw := pv.raw_media[img_raw].rect
	saved_img_pub := pv.media[img_pub].rect
	cover := pv.raw_media[vid_raw].rect
	cover.y += cover.h - 20
	cover.w = 120
	cover.h = 20
	pv.raw_media[img_raw].rect = cover
	pv.media[img_pub].rect = cover
	testing.expect_value(t, ev.ordered_validate_down(&h.media, offered, tx, ty), re.Error.Invalid)
	testing.expect_value(t, ev.ordered_validate_down(&h.media, offered, slot_vid.x + 200, ty), re.Error.None)
	pv.raw_media[img_raw].rect = saved_img_raw
	pv.media[img_pub].rect = saved_img_pub
}

// Exercise the concrete host shutdown, not a substitute delegate. Holding
// the panel busy defers ordered_unbind after the real composer close.
@(private)
fake_video_defer_loop :: proc(w: ^window.Window, f: ^window.Fake) {
	ctx := (^Fake_Live_Ctx)(f.user)
	ctx.panel.busy = 1
	window.request_close(w)
}

@(test)
directed_real_host_shutdown_resumes_after_unbind_busy :: proc(t: ^testing.T) {
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) {return}
	defer _ = gt.destroy(&fixture)
	fp: Fake_Panel
	if !testing.expect(t, fake_panel_init(&fp)) {return}
	defer fake_panel_destroy(&fp)
	h: Host
	if !testing.expect_value(t, attach(&h, &fp.panel, context.allocator), re.Error.None) {return}
	defer {
		fp.panel.busy = 0
		_ = close(&h)
	}
	fk: window.Fake
	ctx := Fake_Live_Ctx{fx = &fixture, panel = &fp.panel}
	cfg := fake_live_setup(&fk, &ctx)
	fk.loop_script = fake_video_defer_loop
	defer window.fake_destroy(&fk)
	defer {
		if ctx.win != nil {
			ctx.win->release()
			if ctx.view != nil {ctx.view->release()}
		}
	}
	out := run_window(&h, cfg, re.Client{viewport = fake_viewport2})
	testing.expect_value(t, out.status, window.Retirement_Status.Pending)
	testing.expect_value(t, out.host_err, re.Error.None)
	testing.expect(t, h.composer_inited && h.composer_closed)
	testing.expect_value(t, h.shutdown_stage, 1)
	testing.expect(t, h.media.ordered_bound && h.media.bound_renderer == gt.renderer(&fixture))
	testing.expect(t, h.cont.host != nil && fp.panel.adapters == 1)
	testing.expect_value(t, fk.counts[.Release], 0)
	fp.panel.busy = 0
	done := progress(&h)
	testing.expect_value(t, done.status, window.Retirement_Status.Done)
	testing.expect_value(t, done.host_err, re.Error.None)
	testing.expect(t, h.composer_closed && !h.media.ordered_bound)
	testing.expect_value(t, h.shutdown_stage, 2)
	testing.expect(t, h.cont.host == nil && fp.panel.adapters == 0)
	testing.expect(t, fk.counts[.Release] > 0)
	testing.expect_value(t, close(&h), re.Error.None)
}

// A quarantined continuation must never use even an invalid nonzero token;
// repeated progress and cached reads preserve the failure and pinned owner.
@(test)
directed_quarantined_continuation_is_inert :: proc(t: ^testing.T) {
	panel: re.Panel
	panel.adapters = 1
	host: re.Host
	cont := re.Window_Continuation{
		admitted = true, quarantined = true, owner = 1, panel = &panel, host = &host,
		outcome = {status = .Pending, timed_out = true, result = {failure = .Bad_Config}, host_err = .Invalid},
	}
	for _ in 0 ..< 3 {
		got := re.progress_window(&cont)
		testing.expect_value(t, got, cont.outcome)
		testing.expect_value(t, re.window_outcome(&cont), cont.outcome)
		testing.expect(t, !cont.done && cont.host == &host && cont.panel == &panel)
		testing.expect_value(t, panel.adapters, 1)
	}
}
