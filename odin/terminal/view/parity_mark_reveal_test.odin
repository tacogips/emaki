#+test
#+build darwin
package terminal_view

import "core:testing"
import term ".."
import "../../../vendor/gekko/ime"

// A preedit changes no core revision; it must still reveal the prompt row.
@(test)
parity_mark_reveals_scrolled_prompt :: proc(t: ^testing.T) {
 s: term.Session
 v: View
 if !testing.expect(t, term.session_init(&s, term.Config{cwd = "/", home = "/", generation = 1}) == .None) {return}
 defer term.session_destroy(&s)
 if !testing.expect(t, view_init(&v, &s)) {return}
 defer view_destroy(&v)
 term.session_set_focus(&s, true)
 if !testing.expect(t, view_proj_start(&v)) {return}
 v.have_metrics = true
 v.m.width = 200
 v.m.height = HEADER_H + 2 * PAD + 16
 v.row_h = 16
 v.font_ok = true
 v.scroll_y = 0
 v.reveal_x = false
 rev := term.session_revision(&s)
 selection := term.session_selection(&s)
 proj_changed(&v, .Mark, {}, ime.View{text = "日", sel_lo = 3, sel_hi = 3, has_mark = true, mark_lo = 0, mark_hi = 3})
 testing.expect(t, v.proj.has_mark && v.proj.composing)
 testing.expect_value(t, v.scroll_y, f64(32))
 testing.expect_value(t, v.first, 2)
 testing.expect_value(t, v.end, 3)
 testing.expect(t, v.reveal_x)
 testing.expect_value(t, term.session_revision(&s), rev)
 testing.expect_value(t, term.session_selection(&s), selection)
 testing.expect_value(t, term.session_input(&s), "")
}
