#+test
package emaki_terminal

import "core:testing"

// Whitespace around the builtin must not change its effect or its history entry.
@(test)
parity_trimmed_clear_preserves_history :: proc(t: ^testing.T) {
	s: Session
	new_session(t, &s, context.allocator)
	defer session_destroy(&s)
	run_command(t, &s, "  echo first  ", "first\n")
	type_text(t, &s, "  clear  ")
	epoch := session_epoch(&s)
	testing.expect(t, submit_request_or_clear(t, &s))
	testing.expect_value(t, session_text(&s), "emaki:proj$ ")
	testing.expect_value(t, len(session_spans(&s)), 0)
	testing.expect_value(t, session_cwd(&s), "/work/proj")
	testing.expect_value(t, session_epoch(&s), epoch + 1)
	testing.expect_value(t, session_history_len(&s), uint(2))
	first, _ := session_history_at(&s, 0)
	last, _ := session_history_at(&s, 1)
	testing.expect_value(t, first, "echo first")
	testing.expect_value(t, last, "clear")
	changed, err := session_history_step(&s, -1)
	testing.expect(t, changed && err == .None)
	testing.expect_value(t, session_input(&s), "clear")
}
