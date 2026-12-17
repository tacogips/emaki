#+test
package emaki_terminal

import "core:testing"

// Equal adjacent entries are distinct history positions, and browsing through
// them must still restore the exact draft after the newest entry.
@(test)
parity_adjacent_duplicate_history_positions :: proc(t: ^testing.T) {
	s: Session
	new_session(t, &s, context.allocator)
	defer session_destroy(&s)
	run_command(t, &s, "same", "")
	run_command(t, &s, "same", "")
	type_text(t, &s, " draft 😺 ")
	indices := [4]uint{1, 0, 1, 0}
	directions := [4]int{-1, -1, 1, 1}
	for direction, i in directions {
		changed, err := session_history_step(&s, direction)
		testing.expect(t, changed && err == .None)
		browsing, index := session_history_browse(&s)
		if direction == 1 && !browsing {
			testing.expect_value(t, session_input(&s), " draft 😺 ")
		} else {
			testing.expect(t, browsing)
			testing.expect_value(t, index, indices[i])
			testing.expect_value(t, session_input(&s), "same")
		}
	}
	browsing, _ := session_history_browse(&s)
	testing.expect(t, !browsing)
	testing.expect_value(t, session_history_len(&s), uint(2))
}
