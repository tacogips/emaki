#+test
package emaki_terminal

import "core:testing"
import "core:strings"
import "../document"

// A full row must reject a growing replacement atomically, but permit a
// scalar-aligned shrinking replacement without disturbing the prompt.
@(test)
parity_admission_multibyte_replacement_boundary :: proc(t: ^testing.T) {
	s: Session
	if !testing.expect(t, session_init(&s, Config{cwd = "/a", accept_row = tiny_row}) == .None) {return}
	defer session_destroy(&s)
	session_set_focus(&s, true)
	st, err := session_insert_text(&s, "a😀b")
	testing.expect(t, st == .Applied && err == .None)
	p := session_prompt_start(&s)
	s.selection = document.Selection{p + 6, p + 1}
	selection, revision := s.selection, session_revision(&s)
	st, err = session_replace(&s, p + 5, p + 6, "日")
	testing.expect(t, st == .Rejected_Input && err == .None)
	testing.expect_value(t, session_text(&s), strings.concatenate({BANNER, "emaki:a$ a😀b"}, context.temp_allocator))
	testing.expect(t, s.selection == selection && session_revision(&s) == revision)
	st, err = session_replace(&s, p + 1, p + 5, "é")
	testing.expect(t, st == .Applied && err == .None)
	testing.expect_value(t, session_input(&s), "aéb")
	testing.expect_value(t, session_revision(&s), revision + 1)
	testing.expect(t, s.selection == document.Selection{p + 3, p + 3})
}
