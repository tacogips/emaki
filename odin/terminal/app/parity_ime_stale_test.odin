#+test
#+build darwin
package main

import "core:testing"
import term ".."
import tv "../view"
import "../../../vendor/gekko/ime"

// A selection change invalidates the original composition token. A later
// mark must not publish its bytes, and cancellation must preserve the core.
@(test)
parity_stale_composition_mark_is_cancelled :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1)) {return}
	defer host_teardown(&h)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "abc")
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	p := tv.view_ime_session(&h.view)
	rev := term.session_revision(&h.sess)
	testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) == .None)
	testing.expect_value(t, string(h.view.proj.live[:]), "abc日")
	testing.expect_value(t, term.session_input(&h.sess), "abc")
	start := term.session_prompt_start(&h.sess)
	term.session_select(&h.sess, start, start)
	testing.expect(t, ime.mark_text(p, "日本", ime.Range{2, 0}, ime.MISSING) == .None)
	testing.expect(t, h.view.proj.pending_cancel)
	testing.expect(t, h.view.proj.dirty)
	testing.expect_value(t, string(h.view.proj.live[:]), "abc日")
	testing.expect_value(t, term.session_input(&h.sess), "abc")
	testing.expect_value(t, term.session_revision(&h.sess), rev)
	testing.expect(t, !tv.view_text_permitted(&h.view))
	tv.view_proj_flush(&h.view)
	testing.expect(t, !h.view.proj.pending_cancel)
	testing.expect_value(t, term.session_owner(&h.sess), term.Owner.Ordinary)
	testing.expect_value(t, term.session_input(&h.sess), "abc")
	testing.expect(t, tv.view_proj_valid(&h.view))
}

// Selection changes do not increment the document revision. A stale native
// commit must therefore check the full base token before touching the core.
@(test)
parity_stale_composition_commit_preserves_selection :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1)) {return}
	defer host_teardown(&h)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "abc")
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	p := tv.view_ime_session(&h.view)
	rev := term.session_revision(&h.sess)
	testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) == .None)
	start := term.session_prompt_start(&h.sess)
	term.session_select(&h.sess, start, start + 1)
	want := term.session_selection(&h.sess)
	testing.expect(t, !tv.view_proj_valid(&h.view))
	testing.expect(t, !tv.view_text_permitted(&h.view))
	testing.expect(t, ime.insert_text(p, "日本", ime.MISSING) == .None)
	testing.expect_value(t, term.session_input(&h.sess), "abc")
	testing.expect_value(t, term.session_revision(&h.sess), rev)
	testing.expect_value(t, term.session_selection(&h.sess), want)
	testing.expect_value(t, h.view.proj.rejects, 1)
	tv.view_proj_flush(&h.view)
	testing.expect(t, tv.view_proj_valid(&h.view))
}

// Reversing the selection preserves its sorted range and revision, but changes
// the directed base token on which the native composition was started.
@(test)
parity_reversed_selection_invalidates_composition :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1)) {return}
	defer host_teardown(&h)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "abc")
	start := term.session_prompt_start(&h.sess)
	term.session_select(&h.sess, start, start + 2)
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	p := tv.view_ime_session(&h.view)
	rev := term.session_revision(&h.sess)
	testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) == .None)
	term.session_select(&h.sess, start + 2, start)
	want := term.session_selection(&h.sess)
	testing.expect(t, !tv.view_proj_valid(&h.view))
	testing.expect(t, ime.insert_text(p, "日本", ime.MISSING) == .None)
	testing.expect_value(t, term.session_input(&h.sess), "abc")
	testing.expect_value(t, term.session_revision(&h.sess), rev)
	testing.expect_value(t, term.session_selection(&h.sess), want)
	testing.expect(t, h.view.proj.pending_cancel)
	tv.view_proj_flush(&h.view)
	testing.expect(t, tv.view_proj_valid(&h.view))
}
