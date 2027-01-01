#+build darwin
package main

import cf "../../caret_follow"
import "base:intrinsics"
import "core:time"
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
		disposition = host_disposition,
		close = h_close,
		close_request = h_close_request,
	}
}

h_init :: proc(w: ^window.Window, user: rawptr, native: window.Native, renderer: ^gm.Renderer) -> bool {
	h := (^Host)(user)
	h.win, h.native, h.renderer = w, native, renderer
	h.started = time.now()
	if !tv.view_attach_renderer(&h.view, renderer) {
		host_fail(h, "could not create the text painter")
		return false
	}
	if !tv.view_proj_start(&h.view) {
		host_fail(h, "could not create the input projection")
		return false
	}
	h.up += {.Proj}
	h.view.to_screen, h.view.from_screen, h.view.screen_user = screen_to, screen_from, h
	if !host_attach_text(h, rawptr(native.view)) {
		host_fail(h, "could not attach the text client")
		return false
	}
	h.up += {.Attached}
	window.focus_content(native)
	if err := window.timer_start(&h.timer, TICK_INTERVAL, host_tick, h); err != .None {
		host_fail(h, "could not start the service timer")
		return false
	}
	h.up += {.Timer}
	return true
}

h_close_request :: proc(w: ^window.Window, user: rawptr, request: window.Close_Request) -> window.Close_Answer {
	h := (^Host)(user)
	if h.in_native != 0 || h.in_command {return .Refuse}
	if .Proj in h.up {
		session := tv.view_ime_session(&h.view)
		if ime.has_marked_text(session) && ime.unmark(session) != .None {return .Refuse}
	}
	return .Allow
}

h_close :: proc(w: ^window.Window, user: rawptr, native: window.Native, reason: window.Reason) {
	h := (^Host)(user)
	h.close_calls += 1
	host_close(h)
}

h_resize :: proc(w: ^window.Window, user: rawptr, m: window.Metrics) {
	h := (^Host)(user)
	if h.closing {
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
	if h.closing || (h.mode == .Smoke && window.synthetic_event(w) == nil) {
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
	if h.closing || (h.mode == .Smoke && window.synthetic_event(w) == nil) {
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
	if h.mode == .Smoke && !h.smoke.focus_from_window {
		return // smoke drives focus itself
	}
	if !active && w != nil && !w.native_state.focus.key && h.sess.owner == .Composing {
		h.view.drag = false
		return
	}
	host_focus(h, active)
}

h_draw :: proc(w: ^window.Window, user: rawptr, f: window.Frame) -> bool {
	h := (^Host)(user)
	if h.closing {
		return false
	}
	before := h.view.stats.frames_encoded
	ok := tv.view_draw(&h.view, w, f)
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

host_disposition :: proc(user: rawptr, sequence: u32, committed: bool) {
	// lifetime: the terminal run owns the host through the last disposition.
	h := (^Host)(user)
	if !committed || h == nil || h.closing || h.closed || .Attached not_in h.up {return}
	_ = cf.presented(&h.follow, rawptr(h.native.view))
}

host_tick :: proc(timer: ^window.Service_Timer, user: rawptr) {
	h := (^Host)(user)
	context = h.ctx
	if h.closing || h.closed || h.win == nil {
		return
	}
	host_service(h)
	if !h.closing && !h.closed {_ = cf.moved(&h.follow, rawptr(h.native.view))}
	if tv.view_tick(&h.view, i64(time.since(h.started))) {
		host_damage(h)
	}
	if h.win != nil {
		tv.view_collect(&h.view, window.gpu_snapshot(h.win))
	}
	if h.mode == .Smoke {
		smoke_step(h)
	}
	if h.view.proj.dirty && !h.in_key && h.in_native == 0 {
		tv.view_proj_flush(&h.view)
	}
	if tv.view_backpressured(&h.view) || h.view.proj.dirty {
		host_damage(h) // retry a deferred frame from the timer
	}
}

// Invalidates at once. From the tick the release is refused and `.Timer` stays up,
// so host_teardown releases it after the run.
host_stop_timer :: proc(h: ^Host) -> bool {
	window.timer_invalidate(&h.timer)
	if window.timer_release(&h.timer) != .None {
		return false
	}
	h.up -= {.Timer}
	return true
}

// Detach the text client once no callback is active, then destroy the projection.
host_detach_text :: proc(h: ^Host) -> bool {
	if h.in_key || h.in_native > 0 || h.view.proj.in_hook > 0 {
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
	h.follow = {}
	stop := term.session_close(&h.sess)
	host_forward_stop(h, stop)
	_ = host_stop_timer(h)
	if .Proj in h.up {
		tv.view_proj_cancel(&h.view)
	}
	detached := host_detach_text(h)
	if tp.runner_valid(h.runner) {
		h.runner.shutdown(h.runner.ctx)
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
	if h.detach_pending || .Attached in h.up || h.in_key || h.in_native > 0 || h.view.proj.in_hook > 0 {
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
	r := ime.view_to_screen(rawptr((^Host)(user).native.view), {x, y, w, h}) or_return
	return r.x, r.y, r.w, r.h, true
}

screen_from :: proc(user: rawptr, x, y, w, h: f64) -> (rx, ry, rw, rh: f64, ok: bool) {
	p := ime.screen_to_view(rawptr((^Host)(user).native.view), {x, y}) or_return
	return p.x, p.y, 0, 0, true
}
