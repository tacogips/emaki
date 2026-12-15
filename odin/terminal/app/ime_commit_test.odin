#+test
#+build darwin
package main

import "core:testing"
import term ".."
import tv "../view"
import "../../../vendor/gekko/ime"

@(test)
ime_commits_against_the_editable_tail :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/work/proj", "/work", 1)) {return}
	defer host_teardown(&h)
	s := &h.sess
	host_focus(&h, true)
	term.session_insert_text(s, "echo hi")
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	p := tv.view_ime_session(&h.view)
	for text in ([]string{"に", "にほん"}) {
		testing.expect(t, ime.mark_text(p, text, ime.Range{1, 0}, ime.MISSING) == .None)
		testing.expect_value(t, term.session_input(s), "echo hi")
	}
	testing.expect(t, ime.insert_text(p, "日本", ime.MISSING) == .None)
	testing.expect_value(t, term.session_input(s), "echo hi日本")
	testing.expect_value(t, term.session_owner(s), term.Owner.Ordinary)
	testing.expect(t, tv.view_proj_valid(&h.view))

	testing.expect(t, ime.mark_text(p, "語", ime.Range{1, 0}, ime.MISSING) == .None)
	ime.unmark(p)
	testing.expect_value(t, term.session_input(s), "echo hi日本語")
	testing.expect(t, ime.mark_text(p, "仮", ime.Range{1, 0}, ime.MISSING) == .None)
	ime.cancel(p)
	testing.expect_value(t, term.session_input(s), "echo hi日本語")
	testing.expect(t, tv.view_proj_valid(&h.view))
}
