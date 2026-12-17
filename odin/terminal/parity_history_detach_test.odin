#+test
package emaki_terminal

import "core:testing"

// Editing a recalled command detaches it; the next browse saves the edited
// text as the new draft instead of resurrecting the draft from before recall.
@(test)
parity_history_edit_replaces_browse_draft :: proc(t: ^testing.T) {
	s: Session
	new_session(t, &s, context.allocator)
	defer session_destroy(&s)
	run_command(t, &s, "first", "")
	run_command(t, &s, "second", "")
	type_text(t, &s, " original 😺 ")
	ok, err := session_history_step(&s, -1)
	if !testing.expect(t, ok && err == .None && session_input(&s) == "second") {return}
	type_text(t, &s, "!")
	testing.expect_value(t, session_input(&s), "second!")
	browsing, _ := session_history_browse(&s)
	testing.expect(t, !browsing)
	ok, err = session_history_step(&s, 1)
	testing.expect(t, !ok && err == .None)
	testing.expect_value(t, session_input(&s), "second!")
	ok, err = session_history_step(&s, -1)
	testing.expect(t, ok && err == .None)
	testing.expect_value(t, session_input(&s), "second")
	ok, err = session_history_step(&s, 1)
	testing.expect(t, ok && err == .None)
	testing.expect_value(t, session_input(&s), "second!")
}
