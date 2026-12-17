#+test
package emaki_terminal

import "core:testing"
import "../document"

// Down outside a browse must leave an existing Unicode draft and selection intact.
@(test)
parity_history_idle_down_preserves_draft :: proc(t: ^testing.T) {
	s: Session
	new_session(t, &s, context.allocator)
	defer session_destroy(&s)
	run_command(t, &s, "previous", "")
	type_text(t, &s, "日😺")
	p := s.prompt_start
	s.selection = document.Selection{p + 7, p}
	selection, revision := s.selection, s.revision
	changed, err := session_history_step(&s, 1)
	testing.expect(t, !changed && err == .None)
	testing.expect_value(t, session_input(&s), "日😺")
	testing.expect(t, s.selection == selection && s.revision == revision)
	browsing, _ := session_history_browse(&s)
	testing.expect(t, !browsing)
	testing.expect_value(t, session_history_len(&s), uint(1))
	entry, ok := session_history_at(&s, 0)
	testing.expect(t, ok && entry == "previous")
}
