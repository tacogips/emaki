#+test
#+build darwin
package main

import "base:runtime"
import "core:testing"
import term ".."
import tv "../view"
import "../../../vendor/gekko/ime"

// A disallowed scalar or malformed sequence invalidates the entire event,
// regardless of its position; valid text remains owned by the native client.
@(test)
parity_multiscalar_ingress_is_atomic :: proc(t: ^testing.T) {
	h: Host
	if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	defer host_teardown(&h)
	if !tv.view_proj_start(&h.view) {
		testing.fail_now(t, "projection init failed")
	}
	h.up += {.Proj}
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "draft")
	host_after(&h)
	before := term.session_revision(&h.sess)
	invalid := [9]string{"\x01a", "a\x01b", "a\x7f", "日\u009f本", "a\uf700b", "\xffa", "a\xffb", "a\xe3\x81", "a\x80b"}
	for value in invalid {
		testing.expect_value(t, host_key_input(&h, Key_Input{typed = value}), Disposition.Consumed)
		testing.expect_value(t, term.session_input(&h.sess), "draft")
		testing.expect_value(t, term.session_revision(&h.sess), before)
	}
	valid := [3]string{"日本😀", "e\u0301", "a\u200db"}
	for value in valid {
		testing.expect_value(t, host_key_input(&h, Key_Input{typed = value}), Disposition.Forward)
		testing.expect_value(t, term.session_input(&h.sess), "draft")
		testing.expect_value(t, term.session_revision(&h.sess), before)
	}
}

// Reentrant cancellation injected from the view allocator while a real IME
// mark hook is publishing its live copy: proj_changed runs inside the hook
// (in_hook > 0), so view_proj_cancel must defer instead of resetting under
// the callback. This is the genuine nested-callback path, not a simulated
// depth counter.
@(private = "file")
Cancel_Inject :: struct {
	backing: runtime.Allocator,
	v:       ^tv.View,
	armed:   bool,
	fired:   bool,
}

@(private = "file")
cancel_inject_proc :: proc(
	data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int,
	old_memory: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	f := (^Cancel_Inject)(data)
	if f.armed && !f.fired && size > 0 {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			f.fired = true
			tv.view_proj_cancel(f.v)
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private = "file")
arm_cancel_inject :: proc(h: ^Host, f: ^Cancel_Inject) {
	f^ = {backing = h.view.allocator, v = &h.view, armed = true}
	h.view.allocator = {procedure = cancel_inject_proc, data = f}
}

@(private = "file")
disarm_cancel_inject :: proc(h: ^Host, f: ^Cancel_Inject) {
	h.view.allocator = f.backing
	f.armed = false
}

// Deferred cancellation cannot grant native input until the hook unwinds and
// the projection has been cancelled and rebuilt.
@(test)
parity_pending_cancel_blocks_text :: proc(t: ^testing.T) {
	h: Host
	if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	defer host_teardown(&h)
	if !tv.view_proj_start(&h.view) {
		testing.fail_now(t, "projection init failed")
	}
	h.up += {.Proj}
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "draft")
	host_after(&h)
	inject: Cancel_Inject
	arm_cancel_inject(&h, &inject)
	mark_err := ime.mark_text(tv.view_ime_session(&h.view), "日", ime.Range{1, 0}, ime.MISSING)
	disarm_cancel_inject(&h, &inject)
	testing.expect_value(t, mark_err, ime.Error.None)
	testing.expectf(t, inject.fired, "cancel injection must fire inside the mark hook")
	testing.expect(t, h.view.proj.pending_cancel)
	testing.expect(t, !tv.view_text_permitted(&h.view))
	testing.expect_value(t, host_key_input(&h, Key_Input{typed = "x"}), Disposition.Consumed)
	testing.expect_value(t, term.session_input(&h.sess), "draft")
	tv.view_proj_flush(&h.view)
	testing.expect(t, !h.view.proj.pending_cancel)
	testing.expect(t, !h.view.proj.composing)
	testing.expect_value(t, host_key_input(&h, Key_Input{typed = "x"}), Disposition.Forward)
}

// A Return spent while IME cancellation is pending cannot submit when the
// projection becomes usable again, even if the same native event is redelivered.
@(test)
parity_pending_cancel_spends_return_identity :: proc(t: ^testing.T) {
	h: Host
	if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	defer host_teardown(&h)
	if !tv.view_proj_start(&h.view) {
		testing.fail_now(t, "projection init failed")
	}
	h.up += {.Proj}
	host_use_fake(&h, nil)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "echo hi")
	host_after(&h)
	inject: Cancel_Inject
	arm_cancel_inject(&h, &inject)
	mark_err := ime.mark_text(tv.view_ime_session(&h.view), "日", ime.Range{1, 0}, ime.MISSING)
	disarm_cancel_inject(&h, &inject)
	testing.expect_value(t, mark_err, ime.Error.None)
	testing.expectf(t, inject.fired, "cancel injection must fire inside the mark hook")
	testing.expect(t, h.view.proj.pending_cancel)
	id, next := 0, 0
	ev := Key_Input{key_code = KEY_RETURN, timestamp = 1, identity = &id}
	testing.expect_value(t, host_key_input(&h, ev), Disposition.Consumed)
	testing.expect_value(t, h.stats.deliveries, 0)
	tv.view_proj_flush(&h.view)
	testing.expect(t, !h.view.proj.pending_cancel)
	testing.expect_value(t, host_key_input(&h, ev), Disposition.Consumed)
	testing.expect_value(t, h.stats.deliveries, 0)
	testing.expect_value(t, h.fake.starts, 0)
	testing.expect_value(t, term.session_input(&h.sess), "echo hi")
	ev.timestamp = 2
	ev.identity = &next
	testing.expect_value(t, host_key_input(&h, ev), Disposition.Consumed)
	testing.expect_value(t, h.stats.deliveries, 1)
	testing.expect_value(t, h.fake.starts, 1)
}
