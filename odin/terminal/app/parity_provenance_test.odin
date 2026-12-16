#+test
#+build darwin
package main

import "core:testing"
import "core:math"
import term ".."
import tv "../view"

// Rejected provenance must not replace the current bucket or spend an identity.
@(test)
parity_invalid_provenance_preserves_bucket :: proc(t: ^testing.T) {
	h: Host
	a, b := 0, 0
	testing.expect(t, !host_fresh_event(&h, Key_Input{timestamp = 100, identity = nil}))
	testing.expect(t, !h.have_event)
	testing.expect_value(t, h.event_count, 0)
	testing.expect(t, host_fresh_event(&h, Key_Input{timestamp = 10, identity = &a}))
	testing.expect(t, !host_fresh_event(&h, Key_Input{timestamp = 100, identity = nil}))
	testing.expect(t, !host_fresh_event(&h, Key_Input{timestamp = 9, identity = &b}))
	testing.expect_value(t, h.last_ts, 10)
	testing.expect_value(t, h.event_count, 1)
	testing.expect(t, !host_fresh_event(&h, Key_Input{timestamp = 10, identity = &a}))
	testing.expect(t, host_fresh_event(&h, Key_Input{timestamp = 10, identity = &b}))
	testing.expect_value(t, h.event_count, 2)
}

// Invalid Return timestamps cannot spend provenance or submit through host ingress.
@(test)
parity_nonfinite_return_ingress :: proc(t: ^testing.T) {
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
	id := 0
	timestamps := [3]f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}
	for timestamp in timestamps {
		testing.expect(t, host_key_input(&h, Key_Input{key_code = KEY_RETURN, timestamp = timestamp, identity = &id}) == .Consumed)
		testing.expect(t, !h.have_event)
		testing.expect_value(t, h.stats.deliveries, 0)
		testing.expect_value(t, h.fake.starts, 0)
		testing.expect_value(t, term.session_input(&h.sess), "echo hi")
	}
	host_key_input(&h, Key_Input{key_code = KEY_RETURN, timestamp = 1, identity = &id})
	testing.expect_value(t, h.stats.deliveries, 1)
	testing.expect_value(t, h.fake.starts, 1)
}

@(test)
parity_dead_key_forwards_only_when_text_permitted :: proc(t: ^testing.T) {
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
	host_after(&h)
	testing.expect(t, host_key_input(&h, Key_Input{}) == .Forward)
	invalid_text := [5]string{"\u0080", "\u009f", "\uf700", "a\u0080", "\xff"}
	for text in invalid_text {
		testing.expect_value(t, host_key_input(&h, Key_Input{typed = text}), Disposition.Consumed)
	}
	testing.expect_value(t, host_key_input(&h, Key_Input{typed = "日本😀"}), Disposition.Forward)
	testing.expect(t, host_key_input(&h, Key_Input{key_code = KEY_TAB}) == .Consumed)
	host_focus(&h, false)
	testing.expect(t, host_key_input(&h, Key_Input{}) == .Ignored)
}

// A repeated or modified Return consumes its identity even if redelivered plain.
@(test)
parity_return_repeat_and_modifier_spend_identity :: proc(t: ^testing.T) {
	keys := [2]u16{KEY_RETURN, KEY_ENTER}
	repeats := [2]bool{true, false}
	for key in keys {
		for repeated in repeats {
			h: Host
			if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
				testing.fail_now(t, "host_init failed")
			}
			if !tv.view_proj_start(&h.view) {
				host_teardown(&h)
				testing.fail_now(t, "projection init failed")
			}
			h.up += {.Proj}
			host_use_fake(&h, nil)
			host_focus(&h, true)
			term.session_insert_text(&h.sess, "echo hi")
			host_after(&h)
			id, next := 0, 0
			ev := Key_Input{key_code = key, timestamp = 1, identity = &id, is_repeat = repeated}
			if !repeated {
				ev.modifiers = {.Command}
			}
			testing.expect_value(t, host_key_input(&h, ev), Disposition.Consumed)
			ev.is_repeat = false
			ev.modifiers = {}
			testing.expect_value(t, host_key_input(&h, ev), Disposition.Consumed)
			testing.expect_value(t, h.stats.deliveries, 0)
			testing.expect_value(t, h.fake.starts, 0)
			testing.expect_value(t, term.session_input(&h.sess), "echo hi")
			ev.timestamp = 2
			ev.identity = &next
			testing.expect_value(t, host_key_input(&h, ev), Disposition.Consumed)
			testing.expect_value(t, h.stats.deliveries, 1)
			testing.expect_value(t, h.fake.starts, 1)
			host_teardown(&h)
		}
	}
}
