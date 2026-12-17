#+test
#+build darwin
package terminal_view

import "core:testing"
import term ".."
import "../../../vendor/gekko/ime"

// Invalid selection and mark ranges must not publish an edit or preedit.
@(test)
parity_ime_out_of_bounds_callbacks_preserve_core :: proc(t: ^testing.T) {
	cases := [6]ime.View{
		{text = "a😀", sel_lo = -1, sel_hi = 0},
		{text = "a😀", sel_lo = 0, sel_hi = 6},
		{text = "a😀", sel_lo = 5, sel_hi = 1},
		{text = "a😀", sel_lo = 0, sel_hi = 0, has_mark = true, mark_lo = -1, mark_hi = 0},
		{text = "a😀", sel_lo = 0, sel_hi = 0, has_mark = true, mark_lo = 0, mark_hi = 6},
		{text = "a😀", sel_lo = 0, sel_hi = 0, has_mark = true, mark_lo = 5, mark_hi = 1},
	}
	for candidate in cases {
		s: term.Session
		v: View
		if !testing.expect(t, term.session_init(&s, term.Config{cwd = "/", home = "/", generation = 1}) == .None) {return}
		if !testing.expect(t, view_init(&v, &s)) {term.session_destroy(&s); return}
		term.session_set_focus(&s, true)
		term.session_insert_text(&s, "original")
		if !testing.expect(t, view_proj_start(&v)) {view_destroy(&v); term.session_destroy(&s); return}
		rev, selection := term.session_revision(&s), term.session_selection(&s)
		kind := ime.Change_Kind.Commit
		if candidate.has_mark {kind = .Mark}
		proj_changed(&v, kind, {}, candidate)
		testing.expect(t, v.proj.pending_cancel && v.proj.dirty)
		testing.expect(t, !v.proj.has_mark && !v.proj.composing && len(v.proj.live) == 0)
		testing.expect_value(t, term.session_input(&s), "original")
		testing.expect_value(t, term.session_revision(&s), rev)
		testing.expect_value(t, term.session_selection(&s), selection)
		testing.expect_value(t, term.session_owner(&s), term.Owner.Ordinary)
		view_destroy(&v)
		term.session_destroy(&s)
	}
}
