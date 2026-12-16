#+test
#+build darwin
package main

import "core:testing"
import term ".."
import tv "../view"
import "../../../vendor/gekko/ime"

// A Return forwarded to the IME cannot later submit after composition ends.
@(test)
parity_composition_return_redelivery_cannot_submit :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1)) {return}
	defer host_teardown(&h)
	host_use_fake(&h, nil)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "echo hi")
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	p := tv.view_ime_session(&h.view)
	if !testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) == .None) {return}
	testing.expect_value(t, term.session_owner(&h.sess), term.Owner.Composing)
	id, next := 0, 0
	ev := Key_Input{key_code = KEY_RETURN, timestamp = 1, identity = &id}
	testing.expect_value(t, host_key_input(&h, ev), Disposition.Forward)
	testing.expect_value(t, h.stats.deliveries, 0)
	testing.expect(t, ime.cancel(p) == .None)
	tv.view_proj_flush(&h.view)
	testing.expect_value(t, term.session_owner(&h.sess), term.Owner.Ordinary)
	testing.expect_value(t, host_key_input(&h, ev), Disposition.Consumed)
	if !testing.expectf(t, h.stats.deliveries == 0,
		"composingReturnTest step 4 field deliveries: expected 0 actual %d", h.stats.deliveries) {return}
	testing.expect_value(t, h.fake.starts, 0)
	testing.expect_value(t, term.session_input(&h.sess), "echo hi")
	ev.timestamp = 2
	ev.identity = &next
	testing.expect_value(t, host_key_input(&h, ev), Disposition.Consumed)
	testing.expect_value(t, h.stats.deliveries, 1)
	testing.expect_value(t, h.fake.starts, 1)
}

// A live native composition may forward keys only while its owner and base
// selection remain the ones captured when the projection was created.
@(test)
parity_stale_composition_does_not_forward :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1)) {return}
	defer host_teardown(&h)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "abc")
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	p := tv.view_ime_session(&h.view)
	if !testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) == .None) {return}
	id := 0
	ev := Key_Input{key_code = KEY_RETURN, timestamp = 1, identity = &id}
	start := term.session_prompt_start(&h.sess)
	term.session_select(&h.sess, start, start)
	testing.expect(t, !tv.view_proj_valid(&h.view))
	testing.expect_value(t, host_key_input(&h, ev), Disposition.Consumed)
	testing.expect_value(t, h.stats.deliveries, 0)
	testing.expect_value(t, term.session_input(&h.sess), "abc")
}

@(test)
parity_lost_composition_owner_rejects_mark :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1)) {return}
	defer host_teardown(&h)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "abc")
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	p := tv.view_ime_session(&h.view)
	if !testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) == .None) {return}
	term.session_end_owner(&h.sess)
	id := 0
	testing.expect_value(t, host_key_input(&h, Key_Input{key_code = KEY_RETURN, timestamp = 1, identity = &id}), Disposition.Consumed)
	testing.expect(t, ime.mark_text(p, "日本", ime.Range{2, 0}, ime.MISSING) == .None)
	testing.expect(t, h.view.proj.pending_cancel)
	testing.expect_value(t, string(h.view.proj.live[:]), "abc日")
	testing.expect_value(t, term.session_input(&h.sess), "abc")
}

// A Return consumed by Hop remains spent after Hop ownership ends.
@(test)
parity_hop_return_redelivery_cannot_submit :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1)) {return}
	defer host_teardown(&h)
	host_use_fake(&h, nil)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "echo hi")
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	term.session_key(&h.sess, "escape", false)
	if !testing.expect(t, term.session_begin_owner(&h.sess, .Hop)) {return}
	id, next := 0, 0
	ev := Key_Input{key_code = KEY_RETURN, timestamp = 1, identity = &id}
	testing.expect_value(t, host_key_input(&h, ev), Disposition.Consumed)
	testing.expect_value(t, h.stats.deliveries, 0)
	term.session_end_owner(&h.sess)
	term.session_key(&h.sess, "i", false)
	host_after(&h)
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
