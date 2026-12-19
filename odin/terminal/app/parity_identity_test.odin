#+test
#+build darwin
package main

import "core:testing"
import term ".."
import tv "../view"

// A held envelope collects real retry failures (first allocation faulted
// per service, as in the exhaustion test); once the host fails, its retry
// count is frozen: further services are inert and never re-apply it.
@(test)
parity_failed_host_does_not_retry :: proc(t: ^testing.T) {
	f: Fail_Alloc
	a := fail_alloc_make(&f, context.allocator)
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1, a)) {return}
	host_use_fake(&h, respond_ok)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "echo hi")
	host_after(&h)
	if !testing.expect(t, tv.view_proj_start(&h.view)) {host_teardown(&h); return}
	h.up += {.Proj}
	testing.expect(t, tv.view_measure(&h.view))
	testing.expect(t, tv.view_resize(&h.view, {width = 360, height = 120, pixel_w = 360, pixel_h = 120, scale = 1, revision = 1}))
	id := 0
	st, _ := host_return(&h, Key_Input{key_code = KEY_RETURN, timestamp = 1, identity = &id})
	testing.expect_value(t, st, term.Submit_Status.Dispatched)
	for attempt in 1 ..= 4 {
		arm(&f, 1)
		host_service(&h)
		testing.expectf(t, f.failed && h.has_held, "attempt %d must hold with a fired fault", attempt)
	}
	testing.expect_value(t, h.held_fails, 4)
	testing.expect_value(t, h.stats.retries, 4)
	host_fail(&h, "failure")
	arm(&f, 0)
	host_service(&h)
	host_service(&h)
	testing.expect_value(t, h.held_fails, 4)
	testing.expect_value(t, h.stats.retries, 4)
	testing.expect_value(t, h.stats.stale, 0)
	testing.expect_value(t, h.stats.applied, 0)
	testing.expect(t, h.has_held && h.fake.releases == 0, "held envelope untouched while failed")
	host_close(&h)
	testing.expect(t, host_teardown(&h))
	testing.expect(t, !h.has_held)
}

// Teardown waits for an in-flight command: attempted from inside a real
// clipboard write callback it refuses and leaves the host up; afterwards
// the same teardown succeeds. (The probe lives in
// parity_clipboard_test.odin's reentry test; here the refusal is observed
// through the command's own completion.)
@(test)
parity_teardown_waits_for_command :: proc(t: ^testing.T) {
	h: Host
	if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	host_use_fake(&h, nil)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "original")
	host_command(&h, .Select_All)
	h.mem.on_op = teardown_probe_op
	h.mem.on_op_user = &h
	teardown_probe_ran = false
	teardown_probe_ok = true
	host_command(&h, .Copy) // returns false: a copy changes nothing on screen
	testing.expect_value(t, h.stats.copies, 1)
	testing.expect(t, teardown_probe_ran && !teardown_probe_ok, "teardown during a command callback must be refused")
	testing.expect(t, .Session in h.up && .View in h.up)
	testing.expect(t, host_teardown(&h))
}

@(private = "file")
teardown_probe_ran: bool

@(private = "file")
teardown_probe_ok: bool

@(private = "file")
teardown_probe_op :: proc(user: rawptr) {
	teardown_probe_ran = true
	teardown_probe_ok = host_teardown((^Host)(user))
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

// The wrong-kind record is a defensive invariant: dispatch allocates a
// fresh serial per request, so a same-generation/same-serial record with a
// different kind cannot arise from a real start. The record is therefore
// installed directly to prove host_service's full-K comparison refuses it
// without retiring the cancelled request.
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

// 64-retry exhaustion through the real runner path: every held apply fails
// OOM at the first allocation (armed per attempt), the envelope is retained
// with zero releases, and the 65th failure fails the host closed.
@(test)
parity_held_retry_exhaustion_fails_closed :: proc(t: ^testing.T) {
	f: Fail_Alloc
	a := fail_alloc_make(&f, context.allocator)
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1, a)) {return}
	host_use_fake(&h, respond_ok)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "echo hi")
	host_after(&h)
	if !testing.expect(t, tv.view_proj_start(&h.view)) {host_teardown(&h); return}
	h.up += {.Proj}
	testing.expect(t, tv.view_measure(&h.view))
	testing.expect(t, tv.view_resize(&h.view, {width = 360, height = 120, pixel_w = 360, pixel_h = 120, scale = 1, revision = 1}))
	id := 0
	st, _ := host_return(&h, Key_Input{key_code = KEY_RETURN, timestamp = 1, identity = &id})
	if !testing.expect_value(t, st, term.Submit_Status.Dispatched) {host_teardown(&h); return}
	testing.expect_value(t, h.fake.starts, 1)
	attempts := 0
	for attempts < 100 {
		arm(&f, 1)
		host_service(&h)
		attempts += 1
		testing.expectf(t, f.failed, "attempt %d must fire the OOM fault (held=%v retries=%d)", attempts, h.has_held, h.stats.retries)
		if h.failed {break}
		testing.expectf(t, h.has_held && h.fake.releases == 0, "held envelope retained at attempt %d", attempts)
		testing.expect_value(t, h.stats.applied, 0)
	}
	testing.expect_value(t, attempts, MAX_HELD_FAILS + 1)
	testing.expect_value(t, h.held_fails, MAX_HELD_FAILS + 1)
	testing.expect_value(t, h.stats.retries, MAX_HELD_FAILS + 1)
	testing.expect(t, h.failed)
	testing.expect(t, h.has_held && h.fake.releases == 0)
	testing.expect_value(t, term.session_phase(&h.sess), term.Phase.Running)
	// Fail-closed means inert: further services change nothing.
	retries := h.stats.retries
	arm(&f, 0)
	host_service(&h)
	testing.expect_value(t, h.stats.retries, retries)
	host_close(&h)
	testing.expect(t, host_teardown(&h))
	testing.expect(t, !h.has_held)
}
