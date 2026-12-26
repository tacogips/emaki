#+test
#+build darwin
package main

// Round-2 host decision tests: Vim prompt and Normal-mode Return, protected cut, NaN
// timestamps, a cancelled refused start, and close inside a callback. No window, no
// device, no process: the runner is the Fake_Runner and the clipboard is memory.

import "base:runtime"
import "core:math"
import "core:testing"
import tp "../process"
import tv "../view"
import term ".."
import "../../../vendor/gekko/ime"
import window "../../../vendor/gekko/window"

@(private = "file")
setup :: proc(t: ^testing.T, h: ^Host, respond: tp.Fake_Respond) {
	if !host_init(h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	if !tv.view_proj_start(&h.view) {
		host_teardown(h)
		testing.fail_now(t, "projection init failed")
	}
	h.up += {.Proj} // mirror the native open hook after view_proj_start
	host_use_fake(h, respond)
	host_focus(h, true)
	term.session_insert_text(&h.sess, "echo hi")
	host_after(h)
}

@(private = "file")
hold :: proc(user: rawptr, key: tp.Key, command, cwd, path: string) -> tp.Fake_Response {
	return tp.Fake_Response{hold = true}
}

@(private = "file")
press :: proc(code: u16, typed: string, ts: f64, id: rawptr) -> Key_Input {
	return Key_Input{key_code = code, typed = typed, chars = typed, timestamp = ts, identity = id}
}

@(test)
vim_prompt_owns_return_and_never_submits :: proc(t: ^testing.T) {
	h: Host
	setup(t, &h, hold)
	defer host_teardown(&h)
	a, b, c, d := 0, 0, 0, 0
	host_key_input(&h, press(window.KEY_ESCAPE, "\x1b", 1, &a)) // Normal
	testing.expect(t, term.session_mode(&h.sess) != .Insert)
	host_key_input(&h, press(0, "/", 2, &b))
	testing.expect(t, term.session_vim_snapshot(&h.sess).has_prompt)
	host_key_input(&h, press(0, "e", 3, &c))
	disp := host_key_input(&h, press(window.KEY_RETURN, "\r", 4, &d))
	testing.expect_value(t, disp, Disposition.Consumed)
	testing.expect(t, !term.session_vim_snapshot(&h.sess).has_prompt) // the prompt executed
	testing.expect_value(t, h.stats.dispatched, 0)
	testing.expect_value(t, h.stats.deliveries, 0)
	testing.expect_value(t, h.fake.starts, 0)
	testing.expect_value(t, term.session_phase(&h.sess), term.Phase.Ready)
}

@(test)
normal_mode_return_never_submits :: proc(t: ^testing.T) {
	h: Host
	setup(t, &h, hold)
	defer host_teardown(&h)
	a, b := 0, 0
	host_key_input(&h, press(window.KEY_ESCAPE, "\x1b", 1, &a))
	host_key_input(&h, press(window.KEY_RETURN, "\r", 2, &b))
	testing.expect_value(t, h.stats.dispatched, 0)
	testing.expect_value(t, h.fake.starts, 0)
	testing.expect_value(t, h.stats.deliveries, 0)
}

@(test)
refused_cut_never_touches_the_clipboard :: proc(t: ^testing.T) {
	h: Host
	setup(t, &h, hold)
	defer host_teardown(&h)
	testing.expect(t, h.clip.write(h.clip.ctx, "SENTINEL"))
	// Insert-mode Select_All covers only the editable tail, so build a selection that
	// genuinely crosses the protected transcript explicitly.
	term.session_select(&h.sess, 0, term.session_len(&h.sess))
	testing.expect_value(t, term.session_selected_text(&h.sess), term.session_text(&h.sess))
	testing.expect(t, term.session_prompt_start(&h.sess) > 0) // there is protected text to cross
	testing.expect(t, !host_command(&h, .Cut))
	data, ok := h.clip.read(h.clip.ctx, h.allocator)
	testing.expect(t, ok)
	testing.expect_value(t, data, "SENTINEL")
	h.clip.release(h.clip.ctx, data, h.allocator)
	testing.expect_value(t, term.session_input(&h.sess), "echo hi")
	testing.expect_value(t, h.stats.cuts, 0)
}

@(test)
editable_tail_cut_writes_the_clipboard_once :: proc(t: ^testing.T) {
	h: Host
	setup(t, &h, hold)
	defer host_teardown(&h)
	testing.expect(t, h.clip.write(h.clip.ctx, "SENTINEL"))
	host_command(&h, .Select_All) // Insert mode: the editable tail only
	testing.expect(t, host_command(&h, .Cut))
	data, ok := h.clip.read(h.clip.ctx, h.allocator)
	testing.expect(t, ok)
	testing.expect_value(t, data, "echo hi")
	h.clip.release(h.clip.ctx, data, h.allocator)
	testing.expect_value(t, term.session_input(&h.sess), "")
	testing.expect_value(t, h.stats.cuts, 1)
}

@(test)
nonfinite_timestamps_are_never_fresh :: proc(t: ^testing.T) {
	h: Host
	setup(t, &h, hold)
	defer host_teardown(&h)
	id := 0
	testing.expect(t, !host_fresh_event(&h, Key_Input{timestamp = math.nan_f64(), identity = &id}))
	testing.expect(t, !host_fresh_event(&h, Key_Input{timestamp = math.inf_f64(1), identity = &id}))
	testing.expect(t, !h.have_event) // a rejected timestamp records nothing
	testing.expect(t, host_fresh_event(&h, Key_Input{timestamp = 5, identity = &id}))
}

@(test)
cancelled_refused_start_retires_from_the_rejection :: proc(t: ^testing.T) {
	h: Host
	setup(t, &h, hold)
	defer host_teardown(&h)
	id := 0
	st, _ := host_return(&h, press(window.KEY_RETURN, "\r", 10, &id))
	testing.expect_value(t, st, term.Submit_Status.Dispatched)
	kind, serial := term.session_live(&h.sess)
	// The start was refused and its diagnostic completion is still pending when the user
	// cancels: no worker envelope will ever arrive for this key.
	h.rejected = term.Completion{generation = term.session_generation(&h.sess), serial = serial, kind = kind}
	h.has_rejected = true
	_, changed := term.session_cancel(&h.sess)
	testing.expect(t, changed)
	testing.expect_value(t, term.session_phase(&h.sess), term.Phase.Cancelling)
	host_service(&h)
	testing.expect(t, !h.has_rejected)
	testing.expect_value(t, term.session_phase(&h.sess), term.Phase.Ready) // not stranded
}

@(test)
close_inside_a_callback_defers_the_view_release :: proc(t: ^testing.T) {
	h: Host
	setup(t, &h, hold)
	defer host_teardown(&h)
	h.in_key = true // the window closes from inside a key delivery
	host_close(&h)
	testing.expect(t, h.closed && h.detach_pending)
	testing.expect(t, .View in h.up) // the view (and the bound projection) is untouched
	testing.expect(t, h.view.ready && h.view.proj.up)
	h.in_key = false
	host_unwind(&h) // the outermost callback returned: the deferred half runs
	testing.expect(t, .View not_in h.up)
	testing.expect(t, !h.detach_pending)
	testing.expect(t, host_teardown(&h))
}

@(test)
close_inside_an_ime_notification_never_mutates_the_session :: proc(t: ^testing.T) {
	h: Host
	setup(t, &h, hold)
	defer host_teardown(&h)
	p := tv.view_ime_session(&h.view)
	testing.expect(t, ime.mark_text(p, "にほん", ime.Range{1, 0}, ime.MISSING) == .None)
	testing.expect(t, ime.has_marked_text(p))
	cancels := h.view.proj.cancels
	h.view.proj.in_hook = 1 // the window closes from inside an ime.Session notification
	host_close(&h)
	testing.expect_value(t, h.view.proj.cancels, cancels) // no reentrant ime.cancel
	testing.expect(t, ime.has_marked_text(p)) // the composition is untouched until the unwind
	testing.expect(t, h.detach_pending && h.closed)
	testing.expect(t, .Proj in h.up && .View in h.up)
	h.view.proj.in_hook = 0
	host_unwind(&h)
	testing.expect(t, !h.detach_pending)
	testing.expect(t, .Proj not_in h.up && .View not_in h.up)
}

@(test)
close_inside_a_text_callback_skips_the_post_close_flush :: proc(t: ^testing.T) {
	h: Host
	setup(t, &h, hold)
	defer host_teardown(&h)
	resyncs := h.view.proj.resyncs
	h.in_native = 2 // observe the inner return before the outer callback destroys the view
	host_close(&h)
	testing.expect(t, h.closing && h.detach_pending)
	h.view.proj.dirty = true // a flush would now rebuild (and reset) the projection
	text_done(&h)
	testing.expect_value(t, h.in_native, 1)
	testing.expect(t, .Proj in h.up && .View in h.up && h.detach_pending)
	testing.expect_value(t, h.view.proj.resyncs, resyncs) // no flush over a closed session
	testing.expect(t, h.view.proj.dirty)
	text_done(&h)
	testing.expect_value(t, h.in_native, 0)
	testing.expect(t, .View not_in h.up && !h.detach_pending) // the unwind released it
}

@(test)
detach_keeps_a_bound_projection_and_retries :: proc(t: ^testing.T) {
	h: Host
	setup(t, &h, hold)
	defer host_teardown(&h)
	h.view.proj.in_hook = 1
	testing.expect(t, !host_detach_text(&h))
	testing.expect(t, h.detach_pending && .Proj in h.up) // nothing was cleared
	h.view.proj.in_hook = 0
	testing.expect(t, host_detach_text(&h))
	testing.expect(t, !h.detach_pending && .Proj not_in h.up)
}

@(test)
only_outermost_text_return_resets_a_dirty_projection :: proc(t: ^testing.T) {
	h: Host
	setup(t, &h, hold)
	defer host_teardown(&h)
	h.in_native = 2
	h.view.proj.dirty = true
	before := h.view.proj.resyncs
	text_done(&h)
	testing.expect(t, h.view.proj.dirty)
	testing.expect_value(t, h.view.proj.resyncs, before)
	text_done(&h)
	testing.expect(t, !h.view.proj.dirty)
	testing.expect_value(t, h.view.proj.resyncs, before + 1)
}

// Fail only allocations made while servicing a submitted completion.
Retry_Allocator :: struct {
	backing: runtime.Allocator,
	fail: bool,
}

retry_allocator_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	a := (^Retry_Allocator)(data)
	if a.fail && size > 0 {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			return nil, .Out_Of_Memory
		}
	}
	return a.backing.procedure(a.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
refused_completions_have_independent_retry_budgets :: proc(t: ^testing.T) {
	for cancel_first in ([?]bool{false, true}) {
		a := Retry_Allocator{backing = context.allocator}
		allocator := runtime.Allocator{procedure = retry_allocator_proc, data = &a}
		h: Host
		if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1, allocator)) {return}
		host_use_fake(&h, hold)
		h.fake.reject = .Unavailable
		term.session_set_focus(&h.sess, true)
		for job in 0 ..< 2 {
			_, insert_err := term.session_insert_text(&h.sess, "echo hi")
			testing.expect_value(t, insert_err, term.Error.None)
			req, st, _ := term.session_submit(&h.sess, u64(job + 1))
			testing.expect_value(t, st, term.Submit_Status.Dispatched)
			a.fail = true
			host_dispatch(&h, &req) // the first completion application fails
			term.request_destroy(&req)
			if job == 0 {
				for _ in 1 ..< 64 {host_service(&h)}
				testing.expect_value(t, h.held_fails, 64)
				testing.expect(t, !h.failed)
				if cancel_first {
					_, changed := term.session_cancel(&h.sess)
					testing.expect(t, changed)
				}
			} else {
				testing.expect_value(t, h.held_fails, 1)
				testing.expect_value(t, h.stats.retries, 65)
				testing.expect(t, !h.failed)
			}
			a.fail = false
			host_service(&h)
			testing.expect(t, !h.has_rejected)
			testing.expect_value(t, term.session_phase(&h.sess), term.Phase.Ready)
		}
		testing.expect_value(t, h.fake.releases, 0)
		testing.expect(t, host_teardown(&h))
	}
}

@(test)
refused_completion_exhausts_only_after_64_failures :: proc(t: ^testing.T) {
	a := Retry_Allocator{backing = context.allocator}
	allocator := runtime.Allocator{procedure = retry_allocator_proc, data = &a}
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1, allocator)) {return}
	defer host_teardown(&h)
	host_use_fake(&h, hold)
	h.fake.reject = .Unavailable
	term.session_set_focus(&h.sess, true)
	term.session_insert_text(&h.sess, "echo hi")
	req, st, _ := term.session_submit(&h.sess, 1)
	testing.expect_value(t, st, term.Submit_Status.Dispatched)
	a.fail = true
	host_dispatch(&h, &req)
	term.request_destroy(&req)
	for _ in 1 ..< 63 {host_service(&h)}
	testing.expect_value(t, h.held_fails, 63)
	testing.expect(t, !h.failed)
	host_service(&h)
	testing.expect_value(t, h.held_fails, 64)
	testing.expect(t, !h.failed)
	host_service(&h)
	testing.expect_value(t, h.held_fails, 65)
	testing.expect(t, h.failed && h.has_rejected)
	testing.expect_value(t, h.stats.dispatched, 1)
	testing.expect_value(t, h.stats.retries, 65)
	testing.expect_value(t, h.fake.releases, 0)
	a.fail = false
}

@(test)
retry_budget_is_one_shared_decision :: proc(t: ^testing.T) {
	testing.expect(t, !tp.held_fails_exhausted(63))
	testing.expect(t, !tp.held_fails_exhausted(64))
	testing.expect(t, tp.held_fails_exhausted(65))
}

@(private = "file")
answer :: proc(user: rawptr, key: tp.Key, command, cwd, path: string) -> tp.Fake_Response {
	return tp.Fake_Response{stdout = "out"}
}

// Counts every release the host makes, including the one at teardown.
@(private = "file")
counted_release :: proc(ctx: rawptr, env: ^tp.Envelope) {
	(^int)(context.user_ptr)^ += 1
	tp.fake_release(ctx, env)
}

@(test)
polled_result_exhausts_only_after_64_failures :: proc(t: ^testing.T) {
	for failures in ([?]int{63, 64, 65}) {
		releases := 0
		context.user_ptr = &releases
		a := Retry_Allocator{backing = context.allocator}
		allocator := runtime.Allocator{procedure = retry_allocator_proc, data = &a}
		h: Host
		if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1, allocator)) {return}
		host_use_fake(&h, answer)
		h.runner.release = counted_release
		term.session_set_focus(&h.sess, true)
		jobs := 0
		submit :: proc(t: ^testing.T, h: ^Host, a: ^Retry_Allocator, jobs: ^int) {
			jobs^ += 1
			term.session_insert_text(&h.sess, "echo hi")
			req, st, _ := term.session_submit(&h.sess, u64(jobs^))
			testing.expect_value(t, st, term.Submit_Status.Dispatched)
			host_dispatch(h, &req)
			term.request_destroy(&req)
			a.fail = true // only applying the polled result is refused
		}
		submit(t, &h, &a, &jobs)
		for _ in 0 ..< failures {host_service(&h)}
		testing.expect_value(t, h.held_fails, failures)
		testing.expect_value(t, h.stats.retries, failures)
		testing.expect_value(t, h.failed, failures == 65)
		testing.expect(t, h.has_held)
		testing.expect_value(t, releases, 0)
		if failures < 65 {
			if failures == 64 {
				stop, changed := term.session_cancel(&h.sess)
				testing.expect(t, changed)
				testing.expect_value(t, stop.generation, h.held.generation)
				testing.expect_value(t, stop.serial, h.held.serial)
				host_forward_stop(&h, stop)
			}
			a.fail = false
			host_service(&h)
			testing.expect(t, !h.has_held && !h.failed)
			testing.expect_value(t, h.held_fails, 0)
			testing.expect_value(t, h.stats.retired, 1 if failures == 64 else 0)
			testing.expect_value(t, h.stats.applied, 0 if failures == 64 else 1)
			testing.expect_value(t, term.session_phase(&h.sess), term.Phase.Ready)
			testing.expect_value(t, releases, 1)
			// The next result starts its own count; the total keeps growing.
			submit(t, &h, &a, &jobs)
			host_service(&h)
			testing.expect_value(t, h.held_fails, 1)
			testing.expect_value(t, h.stats.retries, failures + 1)
			testing.expect(t, !h.failed)
			a.fail = false
			host_service(&h)
			testing.expect_value(t, releases, 2)
		}
		a.fail = false
		testing.expect_value(t, h.stats.dispatched, jobs) // no redispatch
		testing.expect_value(t, h.fake.starts, jobs)
		testing.expect(t, host_teardown(&h))
		testing.expect_value(t, releases, jobs)
	}
}
