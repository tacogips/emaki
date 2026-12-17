#+test
package emaki_terminal

import "core:testing"
import "../document"

// Empty history must not consume the draft or disturb a directed selection.
@(test)
parity_empty_history_preserves_directed_draft :: proc(t: ^testing.T) {
	s: Session
	new_session(t, &s, context.allocator)
	defer session_destroy(&s)
	type_text(t, &s, " 日😺 ")
	p := s.prompt_start
	s.selection = document.Selection{p + 8, p + 1}
	selection, revision := s.selection, s.revision
	directions := [3]int{-1, 1, -1}
	for direction in directions {
		changed, err := session_history_step(&s, direction)
		testing.expect(t, !changed && err == .None)
		testing.expect_value(t, session_input(&s), " 日😺 ")
		testing.expect(t, s.selection == selection && s.revision == revision)
		browsing, _ := session_history_browse(&s)
		testing.expect(t, !browsing && session_draft(&s) == "")
	}
}
