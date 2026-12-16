#+test
#+build darwin
package main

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
