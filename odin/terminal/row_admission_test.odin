#+test
package emaki_terminal

import "core:testing"
import "core:strings"
import "../document"

tiny_row :: proc(prompt, before, insert, after: string) -> bool {
	return len(prompt) + len(before) + len(insert) + len(after) <= 15
}

@(test)
row_admission_preserves_editor :: proc(t: ^testing.T) {
	s: Session
	config := Config{cwd = "/oversized", accept_row = tiny_row}
	testing.expect_value(t, session_init(&s, config), Error.Invalid_Input)
	testing.expect(t, !s.ready)
	config.cwd = "/a"
	testing.expect_value(t, session_init(&s, config), Error.None)
	defer session_destroy(&s)
	session_set_focus(&s, true)
	type_text(t, &s, "cd xyz")
	p := s.prompt_start
	s.selection = document.Selection{p+5, p+1}
	sel, rev := s.selection, s.revision
	st, err := session_replace(&s, p+2, p+3, "日")
	testing.expect_value(t, st, Edit_Status.Rejected_Input)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, s.selection == sel && s.revision == rev && session_input(&s) == "cd xyz")
	testing.expect(t, session_accepts_tail(&s, "日本") && !session_accepts_tail(&s, "日本a"))
	testing.expect(t, !session_accepts_tail(&s, "a\nb"))
	req, _, _ := session_submit(&s, 1)
	defer request_destroy(&req)
	testing.expect_value(t, req.kind, Request_Kind.Change_Dir)
	status, _ := session_complete(&s, Completion{generation = req.generation, serial = req.serial, kind = req.kind, cwd = "/long"})
	testing.expect_value(t, status, Complete_Status.Applied)
	testing.expect_value(t, s.cwd, "/long")
	type_text(t, &s, "x")
	rev, sel = s.revision, s.selection
	changed, e := session_history_step(&s, -1)
	testing.expect(t, !changed && e == .None && !s.browsing && s.draft == "" && len(s.history) == 1)
	testing.expect(t, s.revision == rev && s.selection == sel && session_input(&s) == "x")
}

@(test)
row_admission_rejects_directory :: proc(t: ^testing.T) {
	s: Session
	testing.expect_value(t, session_init(&s, Config{cwd = "/a", accept_row = tiny_row}), Error.None)
	defer session_destroy(&s)
	session_set_focus(&s, true)
	type_text(t, &s, "cd b")
	req, _, _ := session_submit(&s, 1)
	defer request_destroy(&req)
	status, err := session_complete(&s, Completion{generation = req.generation, serial = req.serial, kind = req.kind, cwd = "/oversized"})
	testing.expect(t, status == .Applied && err == .None && s.cwd == "/a" && s.phase == .Ready)
	testing.expect(t, strings.contains(session_text(&s), "cd: failed") && strings.has_suffix(session_text(&s), "emaki:a$ "))
}
