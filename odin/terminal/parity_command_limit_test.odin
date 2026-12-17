#+test
package emaki_terminal

import "core:mem"
import "core:testing"

// One byte below the limit remains admissible after trimming and is recorded once.
@(test)
parity_command_below_limit_with_padding :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	command := fill_bytes(65535, 'x', a)
	defer delete(command, a)
	type_text(t, &s, "  ")
	type_text(t, &s, command)
	type_text(t, &s, "  ")
	req, status, err := session_submit(&s, 1)
	defer request_destroy(&req)
	testing.expect_value(t, status, Submit_Status.Dispatched)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, req.command, command)
	testing.expect_value(t, session_history_len(&s), uint(1))
	entry, ok := session_history_at(&s, 0)
	testing.expect(t, ok)
	testing.expect_value(t, entry, command)
}
