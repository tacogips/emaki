#+test
#+build darwin
package main

import "core:fmt"
import "core:testing"
import term ".."
import tv "../view"
import "../../../vendor/gekko/ime"

// Explicit replacement ranges use UTF-16 units, while the core uses UTF-8 bytes.
@(test)
parity_ime_explicit_replacement_and_surrogate_cut :: proc(t: ^testing.T) {
 h: Host
 if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1)) {return}
 defer host_teardown(&h)
 host_focus(&h, true)
 term.session_insert_text(&h.sess, "a😀b")
 if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
 h.up += {.Proj}
 p := tv.view_ime_session(&h.view)
 before := term.session_revision(&h.sess)
 selection := term.session_selection(&h.sess)
 testing.expect(t, ime.insert_text(p, "x", ime.Range{2, 1}) != .None)
 testing.expect_value(t, term.session_input(&h.sess), "a😀b")
 testing.expect_value(t, term.session_revision(&h.sess), before)
 testing.expect_value(t, term.session_selection(&h.sess), selection)
 testing.expect(t, ime.insert_text(p, "e\u0301", ime.Range{1, 2}) == .None)
 testing.expect_value(t, term.session_input(&h.sess), "ae\u0301b")
 testing.expect_value(t, term.session_revision(&h.sess), before + 1)
 start := term.session_prompt_start(&h.sess)
 testing.expect_value(t, term.session_selection(&h.sess).anchor, start + uint(len("ae\u0301")))
 testing.expect_value(t, term.session_selection(&h.sess).head, start + uint(len("ae\u0301")))
}

// Committing over an active mark replaces the provisional text exactly once;
// the core never contained the marked bytes.
@(test)
parity_ime_insert_over_active_mark :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1)) {return}
	defer host_teardown(&h)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "a😀b")
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	p := tv.view_ime_session(&h.view)
	rev := term.session_revision(&h.sess)
	testing.expect(t, ime.mark_text(p, "にほん", ime.Range{3, 0}, ime.MISSING) == .None)
	testing.expect(t, h.view.proj.composing && h.view.proj.has_mark)
	testing.expect_value(t, term.session_input(&h.sess), "a😀b")
	testing.expect_value(t, term.session_revision(&h.sess), rev)
	testing.expect(t, ime.insert_text(p, "日本", ime.MISSING) == .None)
	testing.expect_value(t, term.session_input(&h.sess), "a😀b日本")
	testing.expect_value(t, term.session_revision(&h.sess), rev + 1)
	testing.expect_value(t, term.session_owner(&h.sess), term.Owner.Ordinary)
	testing.expect(t, !h.view.proj.composing && !h.view.proj.has_mark)
}

// Stale ranges, blurred commits and invalid payloads never reach the core;
// after a blur refusal the projection resyncs and the next commit lands.
@(test)
parity_ime_insert_stale_blur_and_invalid :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1)) {return}
	defer host_teardown(&h)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "abc")
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	p := tv.view_ime_session(&h.view)
	rev := term.session_revision(&h.sess)
	sel := term.session_selection(&h.sess)
	// Stale replacement range far beyond the live text.
	testing.expect(t, ime.insert_text(p, "x", ime.Range{99, 2}) != .None)
	testing.expect_value(t, term.session_input(&h.sess), "abc")
	testing.expect_value(t, term.session_revision(&h.sess), rev)
	// Invalid payloads never reach the core: line validation refuses LF and
	// malformed UTF-8 at the session, and the projection hook refuses NUL.
	for bad in ([3]string{"a\nb", "a\x00b", "\xff"}) {
		ime.insert_text(p, bad, ime.MISSING)
		testing.expectf(t, term.session_input(&h.sess) == "abc" && term.session_revision(&h.sess) == rev, "payload %q reached the core", bad)
	}
	// Resync first: the invalid-payload case above may have dirtied the
	// projection, so the blurred commit below must start from a clean,
	// synchronized projection and dirty it *because of the blur* alone.
	tv.view_proj_flush(&h.view)
	testing.expect(t, tv.view_proj_valid(&h.view), "projection resynced before blur case")
	testing.expect(t, !h.view.proj.dirty && !h.view.proj.pending_cancel, "clean baseline before blur")
	testing.expect_value(t, term.session_selection(&h.sess), sel)
	// Blurred commit: the session accepts, the projection hook refuses.
	host_focus(&h, false)
	testing.expect(t, ime.insert_text(p, "z", ime.MISSING) == .None)
	testing.expect_value(t, term.session_input(&h.sess), "abc")
	testing.expect_value(t, term.session_revision(&h.sess), rev)
	testing.expect(t, h.view.proj.dirty || h.view.proj.pending_cancel, "blur refusal dirtied the projection")
	host_focus(&h, true)
	tv.view_proj_flush(&h.view)
	testing.expect(t, tv.view_proj_valid(&h.view))
	testing.expect(t, term.session_selection(&h.sess) == sel)
	testing.expect(t, ime.insert_text(p, "z", ime.MISSING) == .None)
	testing.expect_value(t, term.session_input(&h.sess), "abcz")
	testing.expect_value(t, term.session_revision(&h.sess), rev + 1)
}

// OOM inside the IME session leaves the core untouched and the retry lands.
@(test)
parity_ime_insert_oom_preserves_core :: proc(t: ^testing.T) {
	f: Fail_Alloc
	a := fail_alloc_make(&f, context.allocator)
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1, a)) {return}
	defer host_teardown(&h)
	arm(&f, 0)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "abc")
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	p := tv.view_ime_session(&h.view)
	rev := term.session_revision(&h.sess)
	arm(&f, 1)
	testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) != .None)
	testing.expect(t, f.failed)
	arm(&f, 0)
	testing.expect_value(t, term.session_input(&h.sess), "abc")
	testing.expect_value(t, term.session_revision(&h.sess), rev)
	testing.expect(t, !h.view.proj.composing)
	testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) == .None)
	testing.expect(t, ime.insert_text(p, "語", ime.MISSING) == .None)
	testing.expect_value(t, term.session_input(&h.sess), "abc語")
	testing.expect_value(t, term.session_revision(&h.sess), rev + 1)
}

// OOM faulted directly inside ime.insert_text (not mark_text): every failed
// attempt fires the fault, leaves the core byte-identical, and resyncs; the
// succeeding attempt asserts the fault never fired (!failed) and lands.
@(test)
parity_ime_insert_text_oom_preserves_core :: proc(t: ^testing.T) {
	f: Fail_Alloc
	a := fail_alloc_make(&f, context.allocator)
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1, a)) {return}
	defer host_teardown(&h)
	arm(&f, 0)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "abc")
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	p := tv.view_ime_session(&h.view)
	rev := term.session_revision(&h.sess)
	sel := term.session_selection(&h.sess)
	// ime.insert_text returns .None when the Gekko session accepts even if
	// the projection hook then refuses the commit, so "landed" is judged by
	// the core input, not the returned error. Capture f.failed before
	// disarming: arm() resets it.
	landed := false
	for at in 1 ..= 64 {
		arm(&f, at)
		err := ime.insert_text(p, "語", ime.MISSING)
		hit, calls := f.failed, f.calls
		arm(&f, 0)
		fmt.printf("insert_oom at=%d err=%v hit=%v calls=%d input=%q valid=%v dirty=%v pending=%v\n", at, err, hit, calls, term.session_input(&h.sess), tv.view_proj_valid(&h.view), h.view.proj.dirty, h.view.proj.pending_cancel)
		if term.session_input(&h.sess) == "abc語" {
			testing.expectf(t, err == .None && !hit, "landing insert_text err=%v hit=%v at %d", err, hit, at)
			landed = true
			break
		}
		// Not landed: the core is byte-identical and the fault fired.
		testing.expectf(t, hit, "insert_text refused at %d without firing the fault (err=%v calls=%d)", at, err, calls)
		testing.expect_value(t, term.session_input(&h.sess), "abc")
		testing.expect_value(t, term.session_revision(&h.sess), rev)
		testing.expect_value(t, term.session_selection(&h.sess), sel)
		// Resync any dirty/pending projection state a refused commit left
		// behind, so the next attempt faults insert_text from a clean base.
		tv.view_proj_flush(&h.view)
		testing.expectf(t, tv.view_proj_valid(&h.view), "projection resynced after insert OOM at %d", at)
	}
	testing.expect(t, landed, "insert_text eventually succeeds unfaulted")
	testing.expect_value(t, term.session_input(&h.sess), "abc語")
	testing.expect_value(t, term.session_revision(&h.sess), rev + 1)
}
