#+test
#+build darwin
package main

import "core:testing"
import term ".."
import tv "../view"
import "../../../vendor/gekko/ime"

// A rejected commit has already changed the native session. Input stays blocked
// until the deferred reset, after which a new commit must use the core selection.
@(test)
parity_rejected_commit_blocks_until_reset_and_recovers :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1)) {return}
	defer host_teardown(&h)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "abc")
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	p := tv.view_ime_session(&h.view)
	testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) == .None)
	start := term.session_prompt_start(&h.sess)
	term.session_select(&h.sess, start, start + 1)
	want := term.session_selection(&h.sess)
	rev := term.session_revision(&h.sess)
	testing.expect(t, ime.insert_text(p, "日本", ime.MISSING) == .None)
	testing.expect(t, h.view.proj.pending_cancel)
	testing.expect(t, h.view.proj.dirty)
	testing.expect(t, !tv.view_text_permitted(&h.view))
	testing.expect_value(t, host_key_input(&h, Key_Input{typed = "x"}), Disposition.Consumed)
	testing.expect_value(t, term.session_input(&h.sess), "abc")
	testing.expect_value(t, term.session_revision(&h.sess), rev)
	testing.expect_value(t, term.session_selection(&h.sess), want)
	tv.view_proj_flush(&h.view)
	testing.expect(t, !h.view.proj.pending_cancel)
	testing.expect(t, tv.view_proj_valid(&h.view))
	testing.expect(t, ime.insert_text(p, "語", ime.MISSING) == .None)
	testing.expect_value(t, term.session_input(&h.sess), "語bc")
	testing.expect_value(t, h.view.proj.commits, 1)
}
