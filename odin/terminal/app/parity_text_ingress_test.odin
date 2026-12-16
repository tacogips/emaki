#+test
#+build darwin
package main

import "core:testing"
import term ".."
import tv "../view"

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
	h.view.proj.in_hook += 1
	tv.view_proj_cancel(&h.view)
	testing.expect(t, h.view.proj.pending_cancel)
	testing.expect(t, !tv.view_text_permitted(&h.view))
	testing.expect_value(t, host_key_input(&h, Key_Input{typed = "x"}), Disposition.Consumed)
	tv.view_proj_flush(&h.view)
	testing.expect(t, h.view.proj.pending_cancel)
	h.view.proj.in_hook -= 1
	tv.view_proj_flush(&h.view)
	testing.expect(t, !h.view.proj.pending_cancel)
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
	h.view.proj.in_hook += 1
	tv.view_proj_cancel(&h.view)
	id, next := 0, 0
	ev := Key_Input{key_code = KEY_RETURN, timestamp = 1, identity = &id}
	testing.expect_value(t, host_key_input(&h, ev), Disposition.Consumed)
	testing.expect_value(t, h.stats.deliveries, 0)
	h.view.proj.in_hook -= 1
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
