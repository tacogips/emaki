#+test
#+build darwin
package main

import "core:testing"
import term ".."
import tv "../view"

@(test)
parity_failed_host_does_not_retry :: proc(t: ^testing.T) {
	h: Host
	if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	defer host_teardown(&h)
	host_use_fake(&h, nil)
	h.has_rejected = true
	h.held_fails = 4
	host_fail(&h, "failure")
	host_service(&h)
	testing.expect(t, !h.has_rejected)
	testing.expect_value(t, h.held_fails, 4)
	testing.expect_value(t, h.stats.stale, 0)
	testing.expect_value(t, h.stats.retries, 0)
}

@(test)
parity_teardown_waits_for_command :: proc(t: ^testing.T) {
	h: Host
	if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	h.in_command = true
	testing.expect(t, !host_teardown(&h))
	testing.expect(t, .Session in h.up && .View in h.up)
	h.in_command = false
	testing.expect(t, host_teardown(&h))
}

// A tied timestamp is a bucket of identities, not just the most recent one.
@(test)
parity_return_identity_bucket_rejects_redelivery :: proc(t: ^testing.T) {
	h: Host
	a, b := 0, 0
	testing.expect(t, host_fresh_event(&h, Key_Input{timestamp = 1, identity = &a}))
	testing.expect(t, host_fresh_event(&h, Key_Input{timestamp = 1, identity = &b}))
	testing.expect(t, !host_fresh_event(&h, Key_Input{timestamp = 1, identity = &a}), "A/B/A must reject the second A")
}

@(test)
parity_return_bucket_saturation_preserves_existing_identities :: proc(t: ^testing.T) {
	h: Host
	ids: [33]int
	for i in 0..<32 {
		testing.expect(t, host_fresh_event(&h, Key_Input{timestamp = 7, identity = &ids[i]}))
	}
	testing.expect(t, !host_fresh_event(&h, Key_Input{timestamp = 7, identity = &ids[32]}))
	testing.expect(t, !host_fresh_event(&h, Key_Input{timestamp = 7, identity = &ids[0]}))
	testing.expect_value(t, h.event_count, 32)
	testing.expect(t, host_fresh_event(&h, Key_Input{timestamp = 8, identity = &ids[32]}))
	testing.expect_value(t, h.event_count, 1)
}

@(test)
parity_wrong_kind_refusal_does_not_retire_cancelled_request :: proc(t: ^testing.T) {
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
	st, _ := host_return(&h, Key_Input{key_code = KEY_RETURN, timestamp = 10, identity = &id})
	testing.expect_value(t, st, term.Submit_Status.Dispatched)
	kind, serial := term.session_live(&h.sess)
	testing.expect_value(t, kind, term.Request_Kind.Run)
	_, changed := term.session_cancel(&h.sess)
	testing.expect(t, changed)
	before := term.session_revision(&h.sess)
	h.rejected = term.Completion{generation = term.session_generation(&h.sess), serial = serial, kind = .Change_Dir}
	h.has_rejected = true
	host_service(&h)
	testing.expect(t, !h.has_rejected)
	testing.expect_value(t, h.stats.stale, 1)
	testing.expect_value(t, h.held_fails, 0)
	testing.expect_value(t, term.session_phase(&h.sess), term.Phase.Cancelling)
	testing.expect_value(t, term.session_revision(&h.sess), before)
	live_kind, live_serial := term.session_live(&h.sess)
	testing.expect_value(t, live_kind, kind)
	testing.expect_value(t, live_serial, serial)
	testing.expect_value(t, term.session_input(&h.sess), "")
}

// A Return spent while blurred cannot acquire authority when focus returns.
@(test)
parity_blurred_return_redelivery_cannot_submit :: proc(t: ^testing.T) {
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
	host_focus(&h, false)
	id, next := 0, 0
	ev := Key_Input{key_code = KEY_RETURN, timestamp = 1, identity = &id}
	testing.expect_value(t, host_key_input(&h, ev), Disposition.Ignored)
	host_focus(&h, true)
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
