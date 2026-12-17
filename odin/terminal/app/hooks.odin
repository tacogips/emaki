#+build darwin
package main

import "base:intrinsics"
import "base:runtime"
import "core:time"
import "core:fmt"
import NS "core:sys/darwin/Foundation"
import "../../../vendor/gekko/ime"
import gm "../../../vendor/gekko/gpu"
import window "../../../vendor/gekko/window"
import tp "../process"
import tv "../view"
import term ".."

// The one host of this process. Written before window.run and cleared after it; every
// native callback finds the host through it (timer) or through the IME session (views).
g_host: ^Host

TICK_INTERVAL :: 0.05 // seconds: runner polling, blink, retirement and smoke steps
WINDOW_WIDTH :: 960.0
WINDOW_HEIGHT :: 640.0

host_hooks :: proc() -> window.Hooks {
	return window.Hooks {
		init = h_init,
		resize = h_resize,
		pointer = h_pointer,
		scroll = h_scroll,
		key = h_key,
		focus = h_focus,
		draw = h_draw,
		close = h_close,
	}
}

// Only the isolated startup-test executable reads this switch. It still
// acquires and releases every predecessor through the real AppKit hooks.
startup_fault :: proc(h: ^Host, stage: string) -> bool {
	when #config(TERMINAL_STARTUP_TEST, false) {
		if h.mode == .Smoke {
			if name := c_getenv("EMAKI_FAIL_STARTUP"); name != nil {return string(name) == stage}
		}
	}
	return false
}

h_init :: proc(w: ^window.Window, user: rawptr, native: window.Native, renderer: ^gm.Renderer) -> bool {
	h := (^Host)(user)
	h.win, h.native, h.renderer = w, native, renderer
	h.started = time.now()
	if startup_fault(h, "renderer") || !tv.view_attach_renderer(&h.view, renderer) {
		host_fail(h, "could not create the text painter")
		return false
	}
	if startup_fault(h, "projection") || !tv.view_proj_start(&h.view) {
		host_fail(h, "could not create the input projection")
		return false
	}
	h.up += {.Proj}
	h.view.to_screen, h.view.from_screen, h.view.screen_user = screen_to, screen_from, h
	if startup_fault(h, "attach") || ime.attach(rawptr(native.view), tv.view_ime_session(&h.view)) != .None {
		host_fail(h, "could not attach the text client")
		return false
	}
	h.up += {.Attached}
	if startup_fault(h, "responder") || !intrinsics.objc_send(bool, (^NS.Object)(native.window), "makeFirstResponder:", (^NS.Object)(native.view)) {
		host_fail(h, "text client refused first responder")
		return false
	}
	block: ^NS.Block
	if !startup_fault(h, "block") {block = NS.Block_createLocalWithParam(nil, host_tick)}
	if block == nil {
		host_fail(h, "timer block allocation failed")
		return false
	}
	h.timer_block = block
	timer: ^NS.Timer
	if !startup_fault(h, "timer") {
		timer = NS.Timer.scheduledTimerWithTimeInterval_repeats_block(TICK_INTERVAL, true, auto_cast block)
	}
	if timer == nil {
		host_stop_timer(h)
		host_fail(h, "timer allocation failed")
		return false
	}
	timer->retain() // retained beyond the scheduling pool until invalidated in close
	h.timer = timer
	h.up += {.Timer}
	return true
}

h_close :: proc(w: ^window.Window, user: rawptr, native: window.Native, reason: window.Reason) {
	h := (^Host)(user)
	h.close_calls += 1
	host_close(h)
}

h_resize :: proc(w: ^window.Window, user: rawptr, m: window.Metrics) {
	h := (^Host)(user)
	if h.closing || h.failed {
		return
	}
	h.resizes += 1
	h.last_resize = m
	if h.mode == .Smoke && h.smoke.stage == .Resize && h.smoke.target_w > 0 &&
	   h.resizes > h.smoke.resizes_before && abs(m.width - h.smoke.target_w) <= 0.5 &&
	   abs(m.height - h.smoke.target_h) <= 0.5 {
		h.smoke.resize_match = m
	}
	if !tv.view_resize(&h.view, m) {
		host_fail(h, "the window reported unusable geometry")
		return
	}
	host_after(h)
}

h_pointer :: proc(w: ^window.Window, user: rawptr, e: window.Pointer) {
	h := (^Host)(user)
	if h.closing || h.failed || (h.mode == .Smoke && window.synthetic_event(w) == nil) {
		return // smoke ignores real user input
	}
	res := tv.view_pointer(&h.view, e)
	if res.button {
		host_hop_button(h)
	}
	if res.handled || res.redraw {
		host_after(h)
	}
}

h_scroll :: proc(w: ^window.Window, user: rawptr, e: window.Scroll) {
	h := (^Host)(user)
	if h.closing || h.failed || (h.mode == .Smoke && window.synthetic_event(w) == nil) {
		return
	}
	h.scrolls += 1
	h.last_scroll = e
	if tv.view_scroll(&h.view, e) {
		host_damage(h)
	}
}

// In Text_Client mode the installed keyDown: owns key delivery; this hook sees nothing.
h_key :: proc(w: ^window.Window, user: rawptr, e: window.Key) -> bool {
	return false
}

h_focus :: proc(w: ^window.Window, user: rawptr, active: bool) {
	h := (^Host)(user)
	if h.closing || h.failed {
		return
	}
	if h.mode == .Smoke && !h.smoke.focus_from_window {
		return // smoke drives focus itself
	}
	host_focus(h, active)
}

h_draw :: proc(w: ^window.Window, user: rawptr, f: window.Frame) -> bool {
	h := (^Host)(user)
	if h.closing || h.failed {
		return false
	}
	// AppKit may request another draw before the timer observes the retained
	// frame. Keep this smoke-only retry pending until the timer has collected
	// its owners and recorded the wakeup under test.
	if h.mode == .Smoke && h.smoke.stage == .Pin_Retry &&
	   h.view.pending_retry && !h.smoke.pin_wake {
		return window.defer_frame(w)
	}
	before := h.view.stats.frames_encoded
	// Exercise the actual deferred window path without changing the host allocator.
	inject := h.mode == .Smoke && h.smoke.stage == .Retry && h.smoke.retry_ticks < 2
	tmp := context.temp_allocator
	context.temp_allocator = runtime.nil_allocator() if inject else tmp
	ok := tv.view_draw(&h.view, w, f)
	context.temp_allocator = tmp
	if inject && (!ok || !h.view.pending_retry || h.view.failure != .Allocation ||
	   h.view.stats.frames_encoded != before || len(h.view.retired) != 0) {
		smoke_fail(h, fmt.tprintf("expected zero-pin deferral, got ok=%v pending=%v failure=%v encoded=%v retired=%v", ok, h.view.pending_retry, h.view.failure, h.view.stats.frames_encoded-before, len(h.view.retired)))
		return false
	}
	if ok && h.view.stats.frames_encoded > before {
		h.frames += 1
		h.last_seq = f.sequence
		if h.mode == .Smoke && h.smoke.stage == .Resize && h.smoke.resize_seq == 0 &&
		   h.smoke.resize_match.width > 0 && h.smoke.resize_match.revision == f.metrics.revision {
			h.smoke.resize_seq = f.sequence
		}
	}
	return ok
}

host_tick :: proc "c" (user_data: rawptr, timer: ^NS.Timer) {
	h := g_host
	if h == nil {
		return
	}
	context = h.ctx
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	if h.closing || h.closed || h.failed || h.win == nil {
		return
	}
	host_service(h)
	if tv.view_tick(&h.view, i64(time.since(h.started))) {
		host_damage(h)
	}
	if h.win != nil {
		tv.view_collect(&h.view, window.gpu_snapshot(h.win))
	}
	if h.mode == .Smoke {
		smoke_step(h)
	}
	if (h.view.proj.dirty || h.view.proj.pending_cancel) && !h.in_key && !h.in_command && h.in_native == 0 && h.view.proj.in_hook == 0 {
		tv.view_proj_flush(&h.view)
	}
	if h.view.pending_retry || tv.view_backpressured(&h.view) || h.view.proj.dirty || h.view.proj.pending_cancel {
		if h.mode == .Smoke && h.smoke.stage == .Retry && h.view.pending_retry &&
		   h.view.deferrals > h.smoke.retry_ticks {
			h.smoke.retry_ticks += 1
		}
		if h.mode == .Smoke && h.smoke.stage == .Pin_Retry && h.view.pending_retry &&
		   h.view.failure == .Retained && len(h.view.retired) == 0 {
			h.smoke.pin_wake = true
		}
		host_damage(h) // retry a deferred frame from the timer
	}
}

host_stop_timer :: proc(h: ^Host) {
	// Invalidate before releasing the block.
	if h.timer != nil {
		h.timer->invalidate()
		h.timer->release()
		h.timer = nil
	}
	if h.timer_block != nil {
		h.timer_block->release()
		h.timer_block = nil
	}
	h.up -= {.Timer}
}

// Detach the text client once no callback is active, then destroy the projection.
host_detach_text :: proc(h: ^Host) -> bool {
	if h.in_key || h.in_command || h.in_native > 0 || h.view.proj.in_hook > 0 {
		h.detach_pending = true
		return false
	}
	if .Attached in h.up && h.native.view != nil {
		if ime.detach(rawptr(h.native.view)) != .None {
			h.detach_pending = true
			return false
		}
	}
	h.up -= {.Attached}
	if .Proj in h.up {
		if !tv.view_proj_destroy(&h.view) {
			h.detach_pending = true // still bound: keep the projection and retry on unwind
			return false
		}
		h.up -= {.Proj}
	}
	h.detach_pending = false
	return true
}

// host_close is the window close hook body: native objects are valid and the GPU is
// drained. Order: gate events, close the core (honor Stop), invalidate the timer,
// detach the text client, join the worker, then release the view and its images.
// Idempotent.
host_close :: proc(h: ^Host) {
	if h.closed {
		return
	}
	h.closing = true
	stop := term.session_close(&h.sess)
	host_forward_stop(h, stop)
	host_stop_timer(h)
	if .Proj in h.up && !h.in_key && !h.in_command && h.in_native == 0 && h.view.proj.in_hook == 0 {
		tv.view_proj_cancel(&h.view)
	}
	detached := host_detach_text(h)
	if tp.runner_valid(h.runner) {
		if !h.runner.shutdown(h.runner.ctx) {
			// Keep the worker and any held result reachable for teardown retry.
			h.win = nil
			h.closed = true
			host_fail(h, "terminal runner shutdown failed")
			return
		}
		if h.has_held {
			h.runner.release(h.runner.ctx, &h.held)
			h.has_held = false
		}
	}
	// A close issued inside a key or text callback leaves AppKit bound to the projection
	// session: the view then stays alive and is released by host_unwind once the
	// outermost callback returns (or by host_teardown), never beneath the binding.
	if detached {
		host_release_view(h)
	}
	h.win = nil
	h.closed = true
}

// host_release_view destroys the view when nothing is bound to it. It keeps `.View` set
// (and the view intact) while the text client or a callback still reaches it.
host_release_view :: proc(h: ^Host) -> bool {
	if .View not_in h.up {
		return true
	}
	if h.detach_pending || .Attached in h.up || h.in_key || h.in_command || h.in_native > 0 || h.view.proj.in_hook > 0 {
		return false
	}
	if !tv.view_destroy(&h.view) {
		return false
	}
	h.up -= {.View}
	return true
}

// ---------------------------------------------------------------------------
// Screen conversion for IME rectangles (logical top-left view points <-> AppKit screen)

screen_to :: proc(user: rawptr, x, y, w, h: f64) -> (rx, ry, rw, rh: f64, ok: bool) {
	host := (^Host)(user)
	view, win := (^NS.Object)(host.native.view), (^NS.Object)(host.native.window)
	if view == nil || win == nil {
		return 0, 0, 0, 0, false
	}
	bounds := intrinsics.objc_send(NS.Rect, view, "bounds")
	r := NS.Rect{{NS.Float(x), NS.Float(f64(bounds.size.height) - y - h)}, {NS.Float(w), NS.Float(h)}}
	wr := intrinsics.objc_send(NS.Rect, view, "convertRect:toView:", r, rawptr(nil))
	sr := intrinsics.objc_send(NS.Rect, win, "convertRectToScreen:", wr)
	return f64(sr.origin.x), f64(sr.origin.y), f64(sr.size.width), f64(sr.size.height), true
}

screen_from :: proc(user: rawptr, x, y, w, h: f64) -> (rx, ry, rw, rh: f64, ok: bool) {
	host := (^Host)(user)
	view, win := (^NS.Object)(host.native.view), (^NS.Object)(host.native.window)
	if view == nil || win == nil {
		return 0, 0, 0, 0, false
	}
	sr := NS.Rect{{NS.Float(x), NS.Float(y)}, {0, 0}}
	wr := intrinsics.objc_send(NS.Rect, win, "convertRectFromScreen:", sr)
	p := intrinsics.objc_send(NS.Point, view, "convertPoint:fromView:", wr.origin, rawptr(nil))
	bounds := intrinsics.objc_send(NS.Rect, view, "bounds")
	return f64(p.x), f64(bounds.size.height) - f64(p.y), 0, 0, true
}
