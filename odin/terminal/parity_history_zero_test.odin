#+test
package emaki_terminal

import "core:testing"
import "../document"

// A zero-direction history request must preserve a live browse and its draft.
@(test)
parity_history_zero_direction_preserves_browse :: proc(t: ^testing.T) {
	s: Session
	new_session(t, &s, context.allocator)
	defer session_destroy(&s)
	run_command(t, &s, "first", "")
	run_command(t, &s, "日本", "")
	type_text(t, &s, " draft 😺 ")
	changed, err := session_history_step(&s, -1)
	if !testing.expect(t, changed && err == .None) {return}
	p := s.prompt_start
	s.selection = document.Selection{p + 6, p}
	selection, revision := s.selection, s.revision
	changed, err = session_history_step(&s, 0)
	testing.expect(t, !changed && err == .None)
	browsing, index := session_history_browse(&s)
	testing.expect(t, browsing && index == 1)
	testing.expect_value(t, session_input(&s), "日本")
	testing.expect_value(t, session_draft(&s), " draft 😺 ")
	testing.expect(t, s.selection == selection && s.revision == revision)
	changed, err = session_history_step(&s, 1)
	testing.expect(t, changed && err == .None)
	testing.expect_value(t, session_input(&s), " draft 😺 ")
	browsing, _ = session_history_browse(&s)
	testing.expect(t, !browsing)
}
