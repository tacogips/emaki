#+test
package emaki_terminal

import "core:mem"
import "core:strings"
import "core:testing"
import "../document"
import "../vim"

// ---------------------------------------------------------------------------
// Initial state (Rust: new, short_dir, banner)

@(test)
test_initial_state_and_prompt :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	want := strings.concatenate({BANNER, "emaki:proj$ "}, context.temp_allocator)
	testing.expect_value(t, session_text(&s), want)
	testing.expect_value(t, session_prompt_start(&s), uint(len(want)))
	testing.expect_value(t, session_selection(&s), document.Selection{uint(len(want)), uint(len(want))})
	testing.expect_value(t, session_mode(&s), vim.Mode.Insert)
	testing.expect_value(t, session_phase(&s), Phase.Ready)
	testing.expect_value(t, session_input(&s), "")
	testing.expect_value(t, session_cwd(&s), "/work/proj")
	testing.expect(t, len(session_spans(&s)) == 0)
	testing.expect_value(t, session_history_len(&s), uint(0))
}

@(test)
test_root_and_hostile_prompts :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	s: Session
	new_session(t, &s, a, "/")
	testing.expect(t, strings.has_suffix(session_text(&s), "emaki:/$ "))
	session_destroy(&s)

	new_session(t, &s, a, "/tmp/a\nb\x1b[31m/")
	// the LF and ESC of a directory name cannot forge protected lines
	testing.expect(t, strings.has_suffix(session_text(&s), "emaki:a?b?[31m$ "))
	session_destroy(&s)

	bad := session_init(&s, Config{cwd = "relative"}, a)
	testing.expect_value(t, bad, Error.Invalid_Input)
	bad = session_init(&s, Config{cwd = "/a\x00b"}, a)
	testing.expect_value(t, bad, Error.Invalid_Input)
	bad = session_init(&s, Config{cwd = "/a", home = "\xff"}, a)
	testing.expect_value(t, bad, Error.Invalid_Input)
}

// ---------------------------------------------------------------------------
// Containment (invariant 1); Rust shell_line_guard_protects_output...

@(test)
test_rust_guard_test :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	p := session_prompt_start(&s)
	orig := strings.clone(session_text(&s)[:p], context.temp_allocator)

	st, _ := session_replace(&s, 0, 5, "hack")
	testing.expect_value(t, st, Edit_Status.Rejected_Range)
	testing.expect_value(t, session_text(&s)[:p], orig)

	type_text(t, &s, "echo hi")
	testing.expect_value(t, session_input(&s), "echo hi")

	r := session_key(&s, "escape", false)
	testing.expect(t, r.consumed)
	testing.expect_value(t, session_mode(&s), vim.Mode.Normal)
	session_key(&s, "g", false)
	session_key(&s, "g", false)
	testing.expect_value(t, session_selection(&s).head, uint(0))

	// Normal mode never edits the transcript through the Vim effect either.
	r = session_key(&s, "x", false)
	testing.expect_value(t, session_text(&s)[:p], orig)

	// Re-entering Insert snaps the caret back into the tail.
	session_key(&s, "i", false)
	testing.expect(t, session_selection(&s).head >= session_prompt_start(&s))
	testing.expect_value(t, session_mode(&s), vim.Mode.Insert)
}

@(test)
test_replacement_containment_cases :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	type_text(t, &s, "aé😀z")
	p := session_prompt_start(&s)
	n := session_len(&s)
	before := take_snap(&s, a)
	defer free_snap(&before, a)

	// reversed, before P, past EOF, inside a scalar: rejected without any change
	st, _ := session_replace(&s, p + 2, p + 1, "x")
	testing.expect_value(t, st, Edit_Status.Rejected_Range)
	st, _ = session_replace(&s, p - 1, p, "x")
	testing.expect_value(t, st, Edit_Status.Rejected_Range)
	st, _ = session_replace(&s, p, n + 1, "x")
	testing.expect_value(t, st, Edit_Status.Rejected_Range)
	st, _ = session_replace(&s, p, max(uint), "x")
	testing.expect_value(t, st, Edit_Status.Rejected_Range)
	st, _ = session_replace(&s, p + 2, p + 3, "x") // inside é
	testing.expect_value(t, st, Edit_Status.Rejected_Boundary)
	st, _ = session_replace(&s, p + 4, p + 6, "x") // inside 😀
	testing.expect_value(t, st, Edit_Status.Rejected_Boundary)
	for bad in ([]string{"a\nb", "a\rb", "a\x00b", "\xff", "\xed\xa0\x80"}) {
		st, _ = session_replace(&s, p, p, bad)
		testing.expect_value(t, st, Edit_Status.Rejected_Input)
	}
	after := take_snap(&s, a)
	defer free_snap(&after, a)
	testing.expect(t, snap_equal(before, after), "rejections must not change state")

	// empty edit and EOF insertion are valid
	st, _ = session_replace(&s, n, n, "")
	testing.expect_value(t, st, Edit_Status.Applied)
	st, _ = session_replace(&s, n, n, "!")
	testing.expect_value(t, st, Edit_Status.Applied)
	testing.expect_value(t, session_input(&s), "aé😀z!")
	testing.expect_value(t, session_selection(&s), document.Selection{n + 1, n + 1})

	// splice law: D[0:f] ++ I ++ D[t:N], prefix and P unchanged
	st, _ = session_replace(&s, p + 1, p + 3, "ü")
	testing.expect_value(t, st, Edit_Status.Applied)
	testing.expect_value(t, session_input(&s), "aü😀z!")
	testing.expect_value(t, session_prompt_start(&s), p)
	testing.expect_value(t, session_text(&s)[:p], before.text[:p])
}

@(test)
test_edit_authority_gates :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	p := session_prompt_start(&s)

	session_set_focus(&s, false)
	st, _ := session_replace(&s, p, p, "x")
	testing.expect_value(t, st, Edit_Status.Rejected_Focus)
	st, _ = session_insert_text(&s, "x")
	testing.expect_value(t, st, Edit_Status.Rejected_Focus)
	session_set_focus(&s, true)

	session_enter_normal(&s)
	st, _ = session_insert_text(&s, "x")
	testing.expect_value(t, st, Edit_Status.Rejected_Mode)
	testing.expect(t, session_begin_owner(&s, .Hop))
	st, _ = session_replace(&s, p, p, "x")
	testing.expect_value(t, st, Edit_Status.Rejected_Owner)
	session_end_owner(&s)
	session_enter_insert(&s, true)

	type_text(t, &s, "ls")
	req := submit_request(t, &s)
	// while busy, P is EOF and editing is disabled
	testing.expect_value(t, session_prompt_start(&s), session_len(&s))
	st, _ = session_replace(&s, p, p, "x")
	testing.expect_value(t, st, Edit_Status.Rejected_Phase)
	st, _ = session_insert_text(&s, "x")
	testing.expect_value(t, st, Edit_Status.Rejected_Phase)
	complete_with(t, &s, &req, "out\n")
	st, _ = session_insert_text(&s, "x")
	testing.expect_value(t, st, Edit_Status.Applied)
}

@(test)
test_typing_snap_backspace_clipboard :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	p := session_prompt_start(&s)

	// Backspace at P does nothing and never reaches the prompt.
	st, _ := session_backspace(&s)
	testing.expect_value(t, st, Edit_Status.Rejected_Range)

	type_text(t, &s, "a😀")
	st, _ = session_backspace(&s) // removes the whole emoji
	testing.expect_value(t, st, Edit_Status.Applied)
	testing.expect_value(t, session_input(&s), "a")

	// A selection reaching into the transcript is intersected with the tail
	session_select(&s, 0, session_len(&s))
	st, _ = session_backspace(&s)
	testing.expect_value(t, st, Edit_Status.Applied)
	testing.expect_value(t, session_input(&s), "")
	testing.expect_value(t, session_prompt_start(&s), p)

	// Typing with the caret in the transcript snaps to P.
	session_select(&s, 0, 0)
	type_text(t, &s, "ls")
	testing.expect_value(t, session_input(&s), "ls")

	// Copy exact bytes anywhere; cut only a wholly editable selection.
	session_select(&s, 0, 4)
	testing.expect_value(t, session_selected_text(&s), session_text(&s)[:4])
	st, _ = session_cut(&s)
	testing.expect_value(t, st, Edit_Status.Rejected_Range)
	session_select(&s, p + 1, p) // directed (reversed) selection of "l"
	testing.expect_value(t, session_selected_text(&s), "l")
	st, _ = session_cut(&s)
	testing.expect_value(t, st, Edit_Status.Applied)
	testing.expect_value(t, session_input(&s), "s")

	// Paste is one validated replacement; multiline and crossing pastes are refused.
	session_select(&s, p, p)
	st, _ = session_paste(&s, "echo\nrm")
	testing.expect_value(t, st, Edit_Status.Rejected_Input)
	session_select(&s, p - 1, p)
	st, _ = session_paste(&s, "x")
	testing.expect_value(t, st, Edit_Status.Rejected_Range)
	session_select(&s, p, p)
	st, _ = session_paste(&s, "echo ")
	testing.expect_value(t, st, Edit_Status.Applied)
	testing.expect_value(t, session_input(&s), "echo s")

	// Cmd+A: input in Insert, everything in Normal.
	session_select_all(&s)
	testing.expect_value(t, session_selection(&s), document.Selection{p, session_len(&s)})
	session_key(&s, "escape", false)
	session_select_all(&s)
	testing.expect_value(t, session_selection(&s), document.Selection{0, session_len(&s)})
}

// ---------------------------------------------------------------------------
// Submission, history, draft

@(test)
test_submit_authority :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	// Nothing but an explicit Submit creates a request.
	type_text(t, &s, "echo hi")
	st, _ := session_paste(&s, " there")
	testing.expect_value(t, st, Edit_Status.Applied)
	r := session_key(&s, "enter", false)
	testing.expect(t, !r.consumed)
	testing.expect_value(t, session_issued(&s), u64(0))

	_, ss, _ := session_submit(&s, 0) // delivery 0 is never fresh
	testing.expect_value(t, ss, Submit_Status.Rejected_Delivery)

	session_set_focus(&s, false)
	_, ss, _ = session_submit(&s, 1)
	testing.expect_value(t, ss, Submit_Status.Rejected_Focus)
	session_set_focus(&s, true)

	// delivery 1 was consumed by the rejection; the same delivery is stale
	_, ss, _ = session_submit(&s, 1)
	testing.expect_value(t, ss, Submit_Status.Rejected_Delivery)

	testing.expect(t, session_begin_owner(&s, .Composing))
	_, ss, _ = session_submit(&s, 2)
	testing.expect_value(t, ss, Submit_Status.Rejected_Owner)
	session_end_owner(&s)

	session_key(&s, "escape", false)
	_, ss, _ = session_submit(&s, 3)
	testing.expect_value(t, ss, Submit_Status.Rejected_Mode)
	session_key(&s, "A", false)
	testing.expect_value(t, session_issued(&s), u64(0))

	req, ss2, err := session_submit(&s, 4)
	testing.expect_value(t, ss2, Submit_Status.Dispatched)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, req.command, "echo hi there")
	testing.expect_value(t, req.cwd, "/work/proj")
	testing.expect_value(t, req.kind, Request_Kind.Run)
	testing.expect_value(t, req.generation, u64(7))
	testing.expect_value(t, session_issued(&s), u64(1))
	testing.expect_value(t, session_phase(&s), Phase.Running)
	// the echo is sealed with one LF and the transcript is protected
	testing.expect(t, strings.has_suffix(session_text(&s), "echo hi there\n"))
	testing.expect_value(t, session_prompt_start(&s), session_len(&s))

	// a second submit while Running is refused
	_, ss, _ = session_submit(&s, 5)
	testing.expect_value(t, ss, Submit_Status.Rejected_Phase)
	testing.expect_value(t, session_issued(&s), u64(1))
	complete_with(t, &s, &req, "hi there\n")
	testing.expect(t, strings.has_suffix(session_text(&s), "hi there\nemaki:proj$ "))
}

@(test)
test_vim_prompt_owns_return :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "ls")

	session_key(&s, "escape", false)
	session_key(&s, ":", false)
	testing.expect(t, session_vim_snapshot(&s).has_prompt)
	_, ss, _ := session_submit(&s, 1)
	testing.expect_value(t, ss, Submit_Status.Rejected_Prompt)
	// Return belongs to Vim; the Ex effect is ignored and nothing is dispatched.
	r := session_key(&s, "enter", false)
	testing.expect(t, r.consumed)
	testing.expect_value(t, session_issued(&s), u64(0))
}

@(test)
test_empty_blank_clear_and_history :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	// blank (spaces only): echo kept, LF and a fresh prompt, no history, no request
	type_text(t, &s, "   ")
	req, ss, _ := session_submit(&s, 1)
	testing.expect_value(t, ss, Submit_Status.Empty)
	testing.expect_value(t, req.kind, Request_Kind.None)
	testing.expect_value(t, session_history_len(&s), uint(0))
	testing.expect_value(t, session_issued(&s), u64(0))
	testing.expect(t, strings.has_suffix(session_text(&s), "emaki:proj$    \nemaki:proj$ "))

	run_command(t, &s, "echo one", "one\n")
	run_command(t, &s, "  echo two  ", "two\n")
	run_command(t, &s, "echo one", "one\n") // duplicates are kept
	testing.expect_value(t, session_history_len(&s), uint(3))
	h, _ := session_history_at(&s, 1)
	testing.expect_value(t, h, "echo two")

	// idle Down is an identity; first Up saves the exact tail including spaces
	rev := session_revision(&s)
	changed, _ := session_history_step(&s, 1)
	testing.expect(t, !changed)
	testing.expect_value(t, session_revision(&s), rev)
	type_text(t, &s, "  draft ")
	changed, _ = session_history_step(&s, -1)
	testing.expect(t, changed)
	testing.expect_value(t, session_input(&s), "echo one")
	testing.expect_value(t, session_draft(&s), "  draft ")
	testing.expect_value(t, session_selection(&s).head, session_len(&s))
	session_history_step(&s, -1)
	testing.expect_value(t, session_input(&s), "echo two")
	session_history_step(&s, -1)
	session_history_step(&s, -1) // saturates at the oldest
	b, idx := session_history_browse(&s)
	testing.expect(t, b)
	testing.expect_value(t, idx, uint(0))
	testing.expect_value(t, session_input(&s), "echo one")
	session_history_step(&s, 1)
	session_history_step(&s, 1)
	session_history_step(&s, 1) // past the newest restores the draft
	testing.expect_value(t, session_input(&s), "  draft ")
	b, _ = session_history_browse(&s)
	testing.expect(t, !b)
	testing.expect_value(t, session_draft(&s), "")

	// editing a recalled line detaches it and never mutates history
	session_history_step(&s, -1)
	type_text(t, &s, "!")
	b, _ = session_history_browse(&s)
	testing.expect(t, !b)
	h, _ = session_history_at(&s, 2)
	testing.expect_value(t, h, "echo one")

	// submitting resets browsing once and records the accepted command
	r2 := submit_request(t, &s)
	testing.expect_value(t, r2.command, "echo one!")
	testing.expect_value(t, session_history_len(&s), uint(4))
	req2 := r2
	complete_with(t, &s, &req2, "")

	// clear resets the transcript but retains history and cwd
	epoch := session_epoch(&s)
	type_text(t, &s, "clear")
	_, ss, _ = session_submit(&s, s.last_delivery + 1)
	testing.expect_value(t, ss, Submit_Status.Cleared)
	testing.expect_value(t, session_text(&s), "emaki:proj$ ")
	testing.expect(t, len(session_spans(&s)) == 0)
	testing.expect_value(t, session_history_len(&s), uint(5))
	testing.expect_value(t, session_cwd(&s), "/work/proj")
	testing.expect(t, session_epoch(&s) == epoch + 1)
	testing.expect_value(t, session_prompt_start(&s), session_len(&s))
}

// ---------------------------------------------------------------------------
// cd and per-session cwd

@(test)
test_cd_requests_and_sessions :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s1, s2: Session
	new_session(t, &s1, a, "/a/one", "/home/u")
	defer session_destroy(&s1)
	new_session(t, &s2, a, "/a/one", "")
	defer session_destroy(&s2)

	type_text(t, &s1, "cd  ../two dir ")
	r1 := submit_request(t, &s1)
	testing.expect_value(t, r1.kind, Request_Kind.Change_Dir)
	testing.expect_value(t, r1.path, "../two dir")
	testing.expect_value(t, r1.cwd, "/a/one")
	// the cwd is only published by a matching success
	testing.expect_value(t, session_cwd(&s1), "/a/one")
	c := Completion{generation = 7, serial = r1.serial, kind = .Change_Dir, cwd = "/a/two dir"}
	st, _ := session_complete(&s1, c)
	testing.expect_value(t, st, Complete_Status.Applied)
	request_destroy(&r1)
	testing.expect_value(t, session_cwd(&s1), "/a/two dir")
	testing.expect(t, strings.has_suffix(session_text(&s1), "cd  ../two dir \nemaki:two dir$ "))
	testing.expect_value(t, session_cwd(&s2), "/a/one") // other session unchanged

	// failure keeps the cwd and shows the red diagnostic
	type_text(t, &s1, "cd nowhere")
	r2 := submit_request(t, &s1)
	c = Completion{generation = 7, serial = r2.serial, kind = .Change_Dir, diagnostic = "cd: no such directory"}
	st, _ = session_complete(&s1, c)
	testing.expect_value(t, st, Complete_Status.Applied)
	request_destroy(&r2)
	testing.expect_value(t, session_cwd(&s1), "/a/two dir")
	spans := session_spans(&s1)
	testing.expect(t, len(spans) == 1)
	testing.expect_value(t, session_text(&s1)[spans[0].from:spans[0].to], "cd: no such directory")
	testing.expect_value(t, spans[0].pen, pen_error())

	// bare cd uses the host home, or reports a diagnostic without a request
	type_text(t, &s1, "cd")
	r3 := submit_request(t, &s1)
	testing.expect_value(t, r3.path, "/home/u")
	c = Completion{generation = 7, serial = r3.serial, kind = .Change_Dir, cwd = "/home/u"}
	session_complete(&s1, c)
	request_destroy(&r3)
	type_text(t, &s2, "cd")
	req, ss, _ := session_submit(&s2, 1)
	testing.expect_value(t, ss, Submit_Status.Local_Error)
	testing.expect_value(t, req.kind, Request_Kind.None)
	testing.expect_value(t, session_issued(&s2), u64(0))
	testing.expect(t, strings.contains(session_text(&s2), "cd: HOME not set\nemaki:one$ "))

	// a successful cd result with a non-absolute path is a failure, not a state change
	type_text(t, &s1, "cd x")
	r4 := submit_request(t, &s1)
	c = Completion{generation = 7, serial = r4.serial, kind = .Change_Dir, cwd = "relative"}
	st, _ = session_complete(&s1, c)
	testing.expect_value(t, st, Complete_Status.Applied)
	request_destroy(&r4)
	testing.expect_value(t, session_cwd(&s1), "/home/u")
}

// ---------------------------------------------------------------------------
// Identity, stale results, cancellation and close (invariant 4)

@(test)
test_stale_and_wrong_completions :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	c0 := Completion{generation = 7, serial = 1, kind = .Run, stdout = "x"}
	st, _ := session_complete(&s, c0) // nothing live
	testing.expect_value(t, st, Complete_Status.Wrong_Phase)

	type_text(t, &s, "ls")
	req := submit_request(t, &s)
	before := take_snap(&s, a)
	defer free_snap(&before, a)
	bad := []Completion {
		{generation = 8, serial = req.serial, kind = .Run, stdout = "x"},
		{generation = 7, serial = req.serial + 1, kind = .Run, stdout = "x"},
		{generation = 7, serial = 0, kind = .Run, stdout = "x"},
	}
	for c in bad {
		st, _ = session_complete(&s, c)
		testing.expect_value(t, st, Complete_Status.Stale)
	}
	st, _ = session_complete(&s, Completion{generation = 7, serial = req.serial, kind = .Change_Dir, cwd = "/etc"})
	testing.expect_value(t, st, Complete_Status.Wrong_Kind)
	after := take_snap(&s, a)
	defer free_snap(&after, a)
	testing.expect(t, snap_equal(before, after), "stale results must not change state")
	testing.expect_value(t, session_cwd(&s), "/work/proj")

	good := Completion{generation = 7, serial = req.serial, kind = .Run, stdout = "ok\n"}
	st, _ = session_complete(&s, good)
	testing.expect_value(t, st, Complete_Status.Applied)
	st, _ = session_complete(&s, good) // duplicate
	testing.expect_value(t, st, Complete_Status.Wrong_Phase)
	request_destroy(&req)

	// a token is never reused, including after clear
	type_text(t, &s, "clear")
	session_submit(&s, s.last_delivery + 1)
	type_text(t, &s, "ls")
	req2 := submit_request(t, &s)
	testing.expect(t, req2.serial > req.serial)
	// the old token delivered during the newer job is stale
	st, _ = session_complete(&s, good)
	testing.expect_value(t, st, Complete_Status.Stale)
	complete_with(t, &s, &req2, "")
}

@(test)
test_cancel_retire_and_close :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	stop, changed := session_cancel(&s) // nothing to cancel while Ready
	testing.expect(t, !stop.active && !changed)

	type_text(t, &s, "sleep")
	req := submit_request(t, &s)
	r := session_key(&s, "c", true) // Ctrl-C while running
	testing.expect(t, r.consumed && r.stop.active)
	testing.expect_value(t, r.stop.serial, req.serial)
	testing.expect_value(t, session_phase(&s), Phase.Cancelling)
	stop, changed = session_cancel(&s) // repeated cancel signals once
	testing.expect(t, !stop.active && !changed)

	// a racing result is discarded; submit is refused until retirement
	good := Completion{generation = 7, serial = req.serial, kind = .Run, stdout = "late\n"}
	st, _ := session_complete(&s, good)
	testing.expect_value(t, st, Complete_Status.Wrong_Phase)
	testing.expect(t, !strings.contains(session_text(&s), "late"))
	_, ss, _ := session_submit(&s, 10)
	testing.expect_value(t, ss, Submit_Status.Rejected_Phase)
	st, _ = session_retire(&s, 7, req.serial + 1)
	testing.expect_value(t, st, Complete_Status.Stale)
	st, _ = session_retire(&s, 7, req.serial)
	testing.expect_value(t, st, Complete_Status.Applied)
	st, _ = session_retire(&s, 7, req.serial) // exactly one prompt
	testing.expect_value(t, st, Complete_Status.Wrong_Phase)
	testing.expect_value(t, session_phase(&s), Phase.Ready)
	testing.expect(t, strings.has_suffix(session_text(&s), "sleep\n[cancelled]\nemaki:proj$ "))
	testing.expect_value(t, strings.count(session_text(&s), "[cancelled]"), 1)
	testing.expect_value(t, session_history_len(&s), uint(1)) // cancellation pushes nothing
	request_destroy(&req)

	// close is absorbing, idempotent and revokes the live identity
	type_text(t, &s, "sleep")
	req2 := submit_request(t, &s)
	stop = session_close(&s)
	testing.expect(t, stop.active)
	testing.expect_value(t, stop.serial, req2.serial)
	stop = session_close(&s)
	testing.expect(t, !stop.active)
	text := take_snap(&s, a)
	defer free_snap(&text, a)
	st, _ = session_complete(&s, Completion{generation = 7, serial = req2.serial, kind = .Run, stdout = "x"})
	testing.expect_value(t, st, Complete_Status.Closed)
	st2, _ := session_insert_text(&s, "x")
	testing.expect_value(t, st2, Edit_Status.Rejected_Phase)
	_, ss, _ = session_submit(&s, 99)
	testing.expect_value(t, ss, Submit_Status.Rejected_Phase)
	after := take_snap(&s, a)
	defer free_snap(&after, a)
	testing.expect(t, snap_equal(text, after))
	request_destroy(&req2)
}

@(test)
test_blur_while_busy_and_focus :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	type_text(t, &s, "ls")
	req := submit_request(t, &s)
	tr1 := session_set_focus(&s, false)
	testing.expect(t, tr1.changed)
	testing.expect_value(t, session_phase(&s), Phase.Running) // a running job is left alone
	r := session_key(&s, "h", false)
	testing.expect(t, !r.consumed) // blur blocks input
	session_set_focus(&s, true)
	// completion while blurred keeps focus state and returns to Ready Insert
	session_set_focus(&s, false)
	complete_with(t, &s, &req, "x\n")
	testing.expect(t, !session_focused(&s))
	testing.expect_value(t, session_mode(&s), vim.Mode.Insert)
	testing.expect_value(t, session_phase(&s), Phase.Ready)
}

// ---------------------------------------------------------------------------
// Hop ownership and Vim routing

@(test)
test_hop_ownership_and_jump :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "abc")

	testing.expect(t, !session_begin_owner(&s, .Hop)) // Insert mode
	r := session_key(&s, "escape", false)
	testing.expect(t, r.consumed)
	r = session_key(&s, "f", false)
	testing.expect_value(t, r.hop, Hop_Request.Word)
	r = session_key(&s, "s", false)
	testing.expect_value(t, r.hop, Hop_Request.Line)

	testing.expect(t, session_begin_owner(&s, .Hop))
	testing.expect(t, !session_begin_owner(&s, .Composing))
	r = session_key(&s, "enter", false)
	testing.expect(t, r.consumed) // Hop owns Return
	testing.expect_value(t, session_issued(&s), u64(0))

	rev := session_revision(&s)
	testing.expect_value(t, session_jump(&s, 3, rev + 1), Jump_Status.Stale)
	testing.expect_value(t, session_owner(&s), Owner.Ordinary)

	testing.expect(t, session_begin_owner(&s, .Hop))
	testing.expect_value(t, session_jump(&s, 3, rev), Jump_Status.Applied)
	testing.expect_value(t, session_selection(&s), document.Selection{3, 3})
	testing.expect_value(t, session_jump(&s, 3, rev), Jump_Status.Rejected_Owner)

	// selection change and blur cancel an active capture
	testing.expect(t, session_begin_owner(&s, .Hop))
	tr1 := session_select(&s, 5, 5)
	testing.expect(t, tr1.owner_cancelled && tr1.lost == .Hop)
	testing.expect(t, session_begin_owner(&s, .Hop))
	tr1 = session_set_focus(&s, false)
	testing.expect(t, tr1.owner_cancelled && tr1.lost == .Hop)
	session_set_focus(&s, true)

	// f is not hijacked while a Vim prompt or a pending prefix is open
	session_key(&s, "/", false)
	r = session_key(&s, "f", false)
	testing.expect_value(t, r.hop, Hop_Request.None)
	testing.expect_value(t, session_vim_snapshot(&s).prompt_text, "f")
}

@(test)
test_vim_edits_are_guarded_and_staged :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "abc")
	p := session_prompt_start(&s)

	session_key(&s, "escape", false)
	// dd on the prompt line cannot touch the protected prompt: rejected as a whole
	before := take_snap(&s, a)
	defer free_snap(&before, a)
	session_key(&s, "d", false)
	r := session_key(&s, "d", false)
	testing.expect(t, r.consumed)
	after := take_snap(&s, a)
	defer free_snap(&after, a)
	testing.expect_value(t, after.text, before.text)
	testing.expect_value(t, session_prompt_start(&s), p)
	// the staged register change was discarded
	testing.expect_value(t, session_vim_snapshot(&s).pending, "")

	// x inside the tail edits it
	session_select(&s, p, p)
	session_key(&s, "x", false)
	testing.expect_value(t, session_input(&s), "bc")

	// Undo, redo and Ex are ignored and never dispatched
	session_key(&s, ":", false)
	session_key(&s, "!", false)
	session_key(&s, "enter", false)
	testing.expect_value(t, session_issued(&s), u64(0))
	session_key(&s, "u", false)
	testing.expect_value(t, session_input(&s), "bc")
}

// ---------------------------------------------------------------------------
// Output decoding

@(private = "file")
decode_all :: proc(d: ^Decoder, input: string, chunk: int) {
	decoder_begin(d, Pen{})
	i := 0
	for i < len(input) {
		j := min(i + chunk, len(input))
		decoder_feed(d, transmute([]u8)input[i:j])
		i = j
	}
	decoder_finish(d)
}

@(private = "file")
runs_equal :: proc(x, y: []Run) -> bool {
	if len(x) != len(y) {
		return false
	}
	for i in 0 ..< len(x) {
		if x[i] != y[i] {
			return false
		}
	}
	return true
}

@(test)
test_sgr_basic_runs :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	d: Decoder
	decoder_init(&d, 1 << 20, 100, a)
	defer decoder_destroy(&d)

	decode_all(&d, "a\x1b[31mred\x1b[0mb\x1b[1;32mgb\x1b[mz", 1 << 20)
	testing.expect_value(t, string(d.out[:]), "aredbgbz")
	testing.expect_value(t, len(d.runs), 2)
	testing.expect_value(t, d.runs[0], Run{1, 4, Pen{fg = color_indexed(1)}})
	testing.expect_value(t, d.runs[1], Run{5, 7, Pen{fg = color_indexed(2), attrs = {.Bold}}})
}

@(test)
test_sgr_pen_transitions :: proc(t: ^testing.T) {
	p := Pen{}
	one :: proc(p: Pen, ps: ..Param) -> Pen {
		return sgr_apply(p, ps)
	}
	p = one(p, Param{1, false}, Param{3, false}, Param{4, false}, Param{9, false})
	testing.expect_value(t, p.attrs, Attrs{.Bold, .Italic, .Underline, .Strike})
	p = one(p, Param{22, false}, Param{23, false}, Param{29, false})
	testing.expect_value(t, p.attrs, Attrs{.Underline})
	p = one(p, Param{4, false}, Param{0, true}) // 4:0 clears underline
	testing.expect_value(t, p.attrs, Attrs{})
	p = one(p, Param{38, false}, Param{5, false}, Param{196, false})
	testing.expect_value(t, p.fg, color_indexed(196))
	p = one(p, Param{48, false}, Param{2, false}, Param{1, false}, Param{2, false}, Param{300, false})
	testing.expect_value(t, p.bg, color_rgb(1, 2, 44)) // 300 reduces modulo 256
	p = one(p, Param{38, false}, Param{2, true}, Param{0, true}, Param{9, true}, Param{8, true}, Param{7, true})
	testing.expect_value(t, p.fg, color_rgb(9, 8, 7)) // 38:2::r:g:b
	p = one(p, Param{38, false}, Param{2, true}, Param{4, true}, Param{5, true}, Param{6, true})
	testing.expect_value(t, p.fg, color_rgb(4, 5, 6)) // 38:2:r:g:b
	p = one(p, Param{91, false}, Param{104, false})
	testing.expect_value(t, p.fg, color_indexed(9))
	testing.expect_value(t, p.bg, color_indexed(12))
	before := p
	p = one(p, Param{77, false}, Param{38, false}, Param{9, true}) // unknown colon group
	testing.expect_value(t, p, before)
	// Sgr.extended returns the original tail for an unknown semicolon selector.
	// The next standalone parameter 9 therefore still enables strike.
	p = one(p, Param{38, false}, Param{9, false})
	testing.expect_value(t, p.attrs, Attrs{.Strike})
	p = one(p, Param{29, false})
	testing.expect_value(t, p, before)
	p = one(p, Param{39, false}, Param{49, false}, Param{7, false}, Param{27, false})
	testing.expect_value(t, p, Pen{})
	testing.expect_value(t, sgr_apply(Pen{attrs = {.Bold}}, nil), Pen{}) // empty means reset
}

@(test)
test_decoder_split_invariance :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	corpus := []string {
		"plain\r\nline\twith tab\n",
		"\x1b[31mred\x1b[1mbold\x1b[0m done \x1b[38;2;1;2;3mrgb\x1b[39m",
		"ünï \x1b[32m日本語\x1b[0m 😀\x1b[4:0m",
		"a\x1b]0;title\x07b\x1b]8;;http://x\x1b\\c\x1bPdcs\x1b\\d",
		"\x1b[?25l\x1b[2Jkept\x1b[1;2H!",
		"bad \xff\xfe \xe3\x81 tail \xf0\x9f",
		"\x1b[31;mred\x1b[0;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;m\x1b[999999999999m",
		"unfinished \x1b[31",
		"\x1b[31m\x1b[0m\x1b[31mred\x1b[0m\x1b[31mred\x1b[0m",
		"\x1b[31mx\x1b[1my\x1b[22mz",
	}
	for input in corpus {
		whole: Decoder
		decoder_init(&whole, 1 << 20, 100, a)
		decode_all(&whole, input, 1 << 20)
		for chunk in 1 ..= 7 {
			d: Decoder
			decoder_init(&d, 1 << 20, 100, a)
			decode_all(&d, input, chunk)
			testing.expect_value(t, string(d.out[:]), string(whole.out[:]))
			testing.expect(t, runs_equal(d.runs[:], whole.runs[:]), "runs differ across chunking")
			decoder_destroy(&d)
		}
		// clean output is valid UTF-8 without controls other than LF and TAB
		for c in whole.out {
			testing.expect(t, c == '\n' || c == '\t' || c >= 0x20 && c != 0x7F)
		}
		decoder_destroy(&whole)
	}
}

@(test)
test_decoder_text_and_malformed_handling :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	d: Decoder
	decoder_init(&d, 1 << 20, 100, a)
	defer decoder_destroy(&d)

	decode_all(&d, "a\r\nb\rc\x00d\x07e", 3)
	testing.expect_value(t, string(d.out[:]), "a\nbcde")
	clear(&d.out)
	clear(&d.runs)
	decode_all(&d, "x\x1b]0;never shown\x1b\\y\x1b[?1049hz\x1b[2Jw\x1b(0v", 2)
	testing.expect_value(t, string(d.out[:]), "xyzwv")
	clear(&d.out)
	decode_all(&d, "ok\xc3", 1) // incomplete scalar at EOF
	testing.expect_value(t, string(d.out[:]), "ok�")
	clear(&d.out)
	decode_all(&d, "\xe0\x80\x80\xed\xa0\x80", 2) // overlong and surrogate
	testing.expect_value(t, string(d.out[:]), "������")
	clear(&d.out)
	decode_all(&d, "a\x1b[31", 1) // unfinished escape is dropped at EOF
	testing.expect_value(t, string(d.out[:]), "a")
	testing.expect_value(t, len(d.runs), 0)
}

@(test)
test_decoder_bounds :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	d: Decoder
	decoder_init(&d, 8, 2, a)
	defer decoder_destroy(&d)
	decoder_begin(&d, Pen{})
	decoder_feed(&d, transmute([]u8)string("\x1b[31ma\x1b[32mb\x1b[33mc\x1b[34md\x1b[0mefghijkl"))
	decoder_finish(&d)
	testing.expect_value(t, string(d.out[:]), "abcdefgh")
	testing.expect(t, d.truncated)
	testing.expect(t, d.runs_truncated)
	testing.expect_value(t, len(d.runs), 2)
	// every run is nonempty, ordered, disjoint and inside the output
	last := uint(0)
	for r in d.runs {
		testing.expect(t, r.from < r.to && r.from >= last && r.to <= uint(len(d.out)))
		last = r.to
	}
}

@(test)
test_completion_output_streams_and_truncation :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	type_text(t, &s, "run")
	req := submit_request(t, &s)
	base := session_len(&s)
	c := Completion {
		generation = 7,
		serial     = req.serial,
		kind       = .Run,
		stdout     = "\x1b[1mout\n\x1b[31mleak",
		stderr     = "err",
		diagnostic = "spawn failed",
	}
	st, _ := session_complete(&s, c)
	testing.expect_value(t, st, Complete_Status.Applied)
	request_destroy(&req)
	text := session_text(&s)
	testing.expect_value(t, text[base:], "out\nleakerrspawn failed\nemaki:proj$ ")
	spans := session_spans(&s)
	// stdout pen never leaks into stderr: stderr and the diagnostic are one red run
	testing.expect(t, len(spans) == 3)
	testing.expect_value(t, text[spans[0].from:spans[0].to], "out\n")
	testing.expect_value(t, spans[0].pen, Pen{attrs = {.Bold}})
	testing.expect_value(t, text[spans[1].from:spans[1].to], "leak")
	testing.expect_value(t, text[spans[2].from:spans[2].to], "errspawn failed")
	testing.expect_value(t, spans[2].pen, pen_error())
	testing.expect_value(t, spans[0].from, base)

	// oversized capture: bounded at ingress, one visible marker, then a prompt
	type_text(t, &s, "big")
	req = submit_request(t, &s)
	big, _ := strings.repeat("x", MAX_STREAM_BYTES + 10, context.temp_allocator)
	c = Completion{generation = 7, serial = req.serial, kind = .Run, stdout = big}
	start := session_len(&s)
	st, _ = session_complete(&s, c)
	testing.expect_value(t, st, Complete_Status.Applied)
	request_destroy(&req)
	added := session_text(&s)[start:]
	testing.expect_value(t, strings.count(added, TRUNCATION_MARKER), 1)
	testing.expect_value(t, len(added), MAX_STREAM_BYTES + 1 + len(TRUNCATION_MARKER) + 1 + len("emaki:proj$ "))
	testing.expect(t, strings.has_suffix(added, "\n[output truncated]\nemaki:proj$ "))
}

@(test)
test_output_that_looks_like_a_prompt_is_inert :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "cat")
	req := submit_request(t, &s)
	complete_with(t, &s, &req, "emaki:proj$ rm -rf /\n")
	testing.expect_value(t, session_issued(&s), u64(1))
	testing.expect_value(t, session_input(&s), "")
	testing.expect_value(t, session_phase(&s), Phase.Ready)
}

// ---------------------------------------------------------------------------
// Resource failures

@(test)
test_submit_and_complete_survive_allocation_failure :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	for n in 1 ..= 60 {
		f: Fail_Alloc
		fa := fail_alloc_make(&f, a)
		s: Session
		new_session(t, &s, fa) // every owner shares the failing allocator, armed later
		type_text(t, &s, "ls")
		before := take_snap(&s, a)

		arm(&f, n)
		req, ss, err := session_submit(&s, 1)
		arm(&f, 0)
		if ss == .Failed {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			after := take_snap(&s, a)
			testing.expect(t, snap_equal(before, after), "failed submit must not change state")
			free_snap(&after, a)
			// the delivery is consumed, a fresh one succeeds
			req, ss, err = session_submit(&s, 2)
		}
		testing.expect_value(t, ss, Submit_Status.Dispatched)
		free_snap(&before, a)

		mid := take_snap(&s, a)
		arm(&f, n)
		c := Completion{generation = 7, serial = req.serial, kind = .Run, stdout = "\x1b[31mred\x1b[0m\n", stderr = "e"}
		st, cerr := session_complete(&s, c)
		arm(&f, 0)
		if st == .Failed {
			testing.expect_value(t, cerr, Error.Out_Of_Memory)
			after := take_snap(&s, a)
			testing.expect(t, snap_equal(mid, after), "failed completion must not change state")
			free_snap(&after, a)
			st, cerr = session_complete(&s, c) // retry without redispatch
		}
		testing.expect_value(t, st, Complete_Status.Applied)
		testing.expect_value(t, session_issued(&s), u64(1))
		free_snap(&mid, a)
		request_destroy(&req)
		session_destroy(&s)
	}
}

@(test)
test_init_failure_leaks_nothing :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	for n in 1 ..= 30 {
		f: Fail_Alloc
		fa := fail_alloc_make(&f, a)
		arm(&f, n)
		s: Session
		err := session_init(&s, Config{cwd = "/a/b", home = "/h"}, fa)
		if f.failed {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, !s.ready)
		} else {
			testing.expect_value(t, err, Error.None)
			session_destroy(&s)
		}
	}
}
