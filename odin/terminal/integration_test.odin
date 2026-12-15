#+test
package emaki_terminal

// Integration tests drive the public API the way a host does, with a scripted
// in-test runner. No process, filesystem, clipboard or window is touched and no
// command from user data is ever executed: the runner only looks the literal
// command up in a fixed table.

import "core:mem"
import "core:strings"
import "core:testing"
import "../document"
import "../vim"

Script_Entry :: struct {
	command: string,
	stdout:  string,
	stderr:  string,
	cwd:     string,
}

SCRIPT_TABLE := [?]Script_Entry {
	{command = "echo hi", stdout = "hi\n"},
	{command = "fail", stdout = "partial", stderr = "boom\n"},
	{command = "paint", stdout = "\x1b[31mred\x1b[0m plain \x1b[1mbold\x1b[0m\n"},
	{command = "cd /a/b", cwd = "/a/b"},
	{command = "cd /missing"},
}

// scripted_completion is the deterministic runner: a pure table lookup.
scripted_completion :: proc(req: Request) -> Completion {
	c := Completion {
		generation = req.generation,
		serial     = req.serial,
		kind       = req.kind,
	}
	for e in SCRIPT_TABLE {
		if e.command == req.command {
			c.stdout, c.stderr, c.cwd = e.stdout, e.stderr, e.cwd
			if req.kind == .Change_Dir && e.cwd == "" {
				c.diagnostic = "cd: no such directory"
			}
			return c
		}
	}
	c.diagnostic = "unscripted"
	return c
}

// Type a command, submit it explicitly and complete it with the scripted result.
drive :: proc(t: ^testing.T, s: ^Session, command: string, loc := #caller_location) -> (req_cwd: string) {
	type_text(t, s, command, loc)
	req := submit_request(t, s, loc)
	req_cwd, _ = strings.clone(req.cwd, context.temp_allocator)
	st, err := session_complete(s, scripted_completion(req))
	testing.expect_value(t, st, Complete_Status.Applied, loc = loc)
	testing.expect_value(t, err, Error.None, loc = loc)
	request_destroy(&req)
	return req_cwd
}

@(test)
test_integration_two_sessions_have_independent_cwd_and_identity :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	sa, sb: Session
	testing.expect_value(t, session_init(&sa, Config{cwd = "/one/alpha", home = "/h", generation = 1}, a), Error.None)
	defer session_destroy(&sa)
	testing.expect_value(t, session_init(&sb, Config{cwd = "/two/beta", home = "/h", generation = 2}, a), Error.None)
	defer session_destroy(&sb)
	session_set_focus(&sa, true)
	session_set_focus(&sb, true)

	type_text(t, &sa, "cd /a/b")
	type_text(t, &sb, "cd /missing")
	ra := submit_request(t, &sa)
	rb := submit_request(t, &sb)
	testing.expect_value(t, ra.serial, rb.serial) // serials restart per session ...
	testing.expect(t, ra.generation != rb.generation) // ... the generation tells them apart
	testing.expect_value(t, ra.cwd, "/one/alpha")
	testing.expect_value(t, rb.cwd, "/two/beta")

	// A's result delivered to B is stale and changes nothing
	before := take_snap2(&sb, a)
	defer free_snap2(&before, a)
	st, err := session_complete(&sb, scripted_completion(ra))
	testing.expect_value(t, st, Complete_Status.Stale)
	testing.expect_value(t, err, Error.None)
	after := take_snap2(&sb, a)
	defer free_snap2(&after, a)
	testing.expect(t, snap2_equal(before, after))

	st, _ = session_complete(&sa, scripted_completion(ra))
	testing.expect_value(t, st, Complete_Status.Applied)
	st, _ = session_complete(&sb, scripted_completion(rb))
	testing.expect_value(t, st, Complete_Status.Applied)
	// a failed cd keeps B's directory, a successful one moves only A's
	testing.expect_value(t, session_cwd(&sa), "/a/b")
	testing.expect_value(t, session_cwd(&sb), "/two/beta")
	testing.expect(t, strings.has_suffix(session_text(&sa), "emaki:b$ "))
	testing.expect(t, strings.has_suffix(session_text(&sb), "cd: no such directory\nemaki:beta$ "))
	request_destroy(&ra)
	request_destroy(&rb)
	check_invariants(t, &sa)
	check_invariants(t, &sb)
}

@(test)
test_integration_command_history_clear_and_cd_flow :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	drive(t, &s, "echo hi")
	testing.expect(t, strings.has_suffix(session_text(&s), "emaki:proj$ echo hi\nhi\nemaki:proj$ "))

	// stderr is red; stdout is not
	drive(t, &s, "fail")
	testing.expect(t, strings.has_suffix(session_text(&s), "emaki:proj$ fail\npartialboom\nemaki:proj$ "))
	boom := strings.index(session_text(&s), "boom")
	testing.expect(t, boom >= 0)
	red := false
	for sp in session_spans(&s) {
		if sp.from <= uint(boom) && uint(boom) + 4 <= sp.to {
			red = sp.pen == pen_error()
		}
	}
	testing.expect(t, red, "stderr bytes are covered by a red span")

	drive(t, &s, "paint")
	testing.expect(t, strings.contains(session_text(&s), "red plain bold\n"))
	testing.expect(t, !strings.contains(session_text(&s), "\x1b"))

	// recall walks newest to oldest, saturates, and Down restores the exact draft
	type_text(t, &s, " half typed ")
	for expect in ([?]string{"paint", "fail", "echo hi", "echo hi"}) {
		res := session_key(&s, "up", false)
		testing.expect(t, res.consumed)
		testing.expect_value(t, session_input(&s), expect)
	}
	for expect in ([?]string{"fail", "paint", " half typed "}) {
		session_key(&s, "down", false)
		testing.expect_value(t, session_input(&s), expect)
	}
	browsing, _ := session_history_browse(&s)
	testing.expect(t, !browsing)
	session_key(&s, "down", false) // idle Down is an identity
	testing.expect_value(t, session_input(&s), " half typed ")
	testing.expect_value(t, session_history_len(&s), uint(3))

	// clear keeps history and cwd, drops transcript and spans, and bumps the epoch
	session_select(&s, session_prompt_start(&s), session_len(&s))
	session_backspace(&s)
	epoch := session_epoch(&s)
	revision := session_revision(&s)
	type_text(t, &s, "clear")
	cleared := submit_request_or_clear(t, &s)
	testing.expect(t, cleared)
	testing.expect_value(t, session_text(&s), "emaki:proj$ ")
	testing.expect_value(t, session_prompt_start(&s), uint(len("emaki:proj$ ")))
	testing.expect_value(t, len(session_spans(&s)), 0)
	testing.expect_value(t, session_epoch(&s), epoch + 1)
	testing.expect(t, session_revision(&s) > revision)
	testing.expect_value(t, session_history_len(&s), uint(4)) // clear is a recorded command
	testing.expect_value(t, session_cwd(&s), "/work/proj")
	check_invariants(t, &s)

	// cd moves only the session directory and later requests carry it
	drive(t, &s, "cd /a/b")
	testing.expect_value(t, session_text(&s), "emaki:proj$ cd /a/b\nemaki:b$ ")
	cwd := drive(t, &s, "echo hi")
	testing.expect_value(t, cwd, "/a/b")
	check_invariants(t, &s)
}

@(test)
test_integration_cancel_and_completion_orders :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	// order 1: cancel, late result discarded, retirement, a newer job, then the old token
	type_text(t, &s, "echo hi")
	req1 := submit_request(t, &s)
	res := session_key(&s, "c", true)
	testing.expect(t, res.consumed && res.stop.active)
	testing.expect_value(t, res.stop.serial, req1.serial)
	st, _ := session_complete(&s, scripted_completion(req1))
	testing.expect_value(t, st, Complete_Status.Wrong_Phase)
	st, _ = session_retire(&s, req1.generation, req1.serial)
	testing.expect_value(t, st, Complete_Status.Applied)
	testing.expect_value(t, session_history_len(&s), uint(1)) // the cancelled command was accepted once

	type_text(t, &s, "fail")
	req2 := submit_request(t, &s)
	testing.expect(t, req2.serial > req1.serial, "tokens are never reused")
	snap := take_snap2(&s, a)
	defer free_snap2(&snap, a)
	st, _ = session_complete(&s, scripted_completion(req1)) // old token during a newer job
	testing.expect_value(t, st, Complete_Status.Stale)
	st, _ = session_retire(&s, req1.generation, req1.serial) // not cancelling
	testing.expect_value(t, st, Complete_Status.Wrong_Phase)
	again := take_snap2(&s, a)
	defer free_snap2(&again, a)
	testing.expect(t, snap2_equal(snap, again))
	st, _ = session_complete(&s, scripted_completion(req2))
	testing.expect_value(t, st, Complete_Status.Applied)
	st, _ = session_complete(&s, scripted_completion(req2)) // duplicate
	testing.expect_value(t, st, Complete_Status.Wrong_Phase)

	// the request owns copies: they survive every later mutation of the session
	testing.expect_value(t, req1.command, "echo hi")
	testing.expect_value(t, req1.cwd, "/work/proj")
	request_destroy(&req1)
	request_destroy(&req2)

	// order 2: completion first, then cancel does nothing and Ctrl-C is not a stop
	type_text(t, &s, "echo hi")
	req3 := submit_request(t, &s)
	st, _ = session_complete(&s, scripted_completion(req3))
	testing.expect_value(t, st, Complete_Status.Applied)
	stop, changed := session_cancel(&s)
	testing.expect(t, !stop.active && !changed)
	res = session_key(&s, "c", true)
	testing.expect(t, !res.stop.active)
	testing.expect_value(t, session_phase(&s), Phase.Ready)
	request_destroy(&req3)

	// close while running: no prompt, no redraw, no late publication
	type_text(t, &s, "echo hi")
	req4 := submit_request(t, &s)
	text_before, _ := strings.clone(session_text(&s), context.temp_allocator)
	cstop := session_close(&s)
	testing.expect(t, cstop.active && cstop.serial == req4.serial)
	st, _ = session_complete(&s, scripted_completion(req4))
	testing.expect_value(t, st, Complete_Status.Closed)
	testing.expect_value(t, session_text(&s), text_before)
	request_destroy(&req4)
	check_invariants(t, &s)
}

@(test)
test_integration_vim_routing_and_tail_authority :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "abc")
	p := session_prompt_start(&s)
	banner, _ := strings.clone(session_text(&s)[:p], context.temp_allocator)

	// Escape, gg: the caret reaches the transcript, where navigation is free
	session_key(&s, "escape", false)
	testing.expect_value(t, session_mode(&s), vim.Mode.Normal)
	session_key(&s, "g", false)
	session_key(&s, "g", false)
	testing.expect(t, session_selection(&s).head < p)

	// but nothing there is editable: x, dd and typing leave the transcript alone
	session_key(&s, "x", false)
	session_key(&s, "d", false)
	session_key(&s, "d", false)
	st, _ := session_insert_text(&s, "z")
	testing.expect(t, st != .Applied)
	testing.expect_value(t, session_text(&s)[:p], banner)
	testing.expect_value(t, session_input(&s), "abc")

	// i snaps the caret to the tail start; typing lands before the old input
	res := session_key(&s, "i", false)
	testing.expect(t, res.consumed && res.changed)
	testing.expect_value(t, session_mode(&s), vim.Mode.Insert)
	testing.expect_value(t, session_selection(&s), document.selection_cursor(p))
	type_text(t, &s, "!")
	testing.expect_value(t, session_input(&s), "!abc")

	// A appends at EOF
	session_key(&s, "escape", false)
	session_key(&s, "A", false)
	type_text(t, &s, "?")
	testing.expect_value(t, session_input(&s), "!abc?")

	// Return as a key never submits; Ex and Undo never dispatch
	session_key(&s, "enter", false)
	session_key(&s, "escape", false)
	session_key(&s, ":", false)
	session_key(&s, "q", false)
	session_key(&s, "enter", false)
	session_key(&s, "u", false)
	testing.expect_value(t, session_issued(&s), u64(0))
	testing.expect_value(t, session_phase(&s), Phase.Ready)
	testing.expect_value(t, session_text(&s)[:p], banner)
	check_invariants(t, &s)

	// the explicit submit is the only path to a request
	session_key(&s, "escape", false)
	session_key(&s, "i", false)
	req, ss, _ := session_submit(&s, session_last_delivery(&s) + 1)
	defer request_destroy(&req)
	testing.expect_value(t, ss, Submit_Status.Dispatched)
	testing.expect_value(t, session_issued(&s), u64(1))
}

@(test)
test_integration_owner_gating_and_blur :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "ab")

	// composition: the IME owns Return and keys; edits still pass the guard
	testing.expect(t, session_begin_owner(&s, .Composing))
	_, ss, _ := session_submit(&s, 1)
	testing.expect_value(t, ss, Submit_Status.Rejected_Owner)
	testing.expect_value(t, session_last_delivery(&s), u64(1)) // consumed, never replayable
	_, ss, _ = session_submit(&s, 1)
	testing.expect_value(t, ss, Submit_Status.Rejected_Delivery)
	res := session_key(&s, "left", false)
	testing.expect(t, !res.consumed)
	st, _ := session_insert_text(&s, "c")
	testing.expect_value(t, st, Edit_Status.Applied)
	tr1 := session_set_focus(&s, false)
	testing.expect(t, tr1.owner_cancelled && tr1.lost == .Composing)
	testing.expect_value(t, session_owner(&s), Owner.Ordinary)
	_, ss, _ = session_submit(&s, 2)
	testing.expect_value(t, ss, Submit_Status.Rejected_Focus)
	st, _ = session_insert_text(&s, "d")
	testing.expect_value(t, st, Edit_Status.Rejected_Focus)

	// refocus resynchronizes: the same fresh delivery rules apply, nothing was queued
	session_set_focus(&s, true)
	testing.expect_value(t, session_issued(&s), u64(0))
	req, submit_result, _ := session_submit(&s, 3)
	testing.expect_value(t, submit_result, Submit_Status.Dispatched)
	testing.expect_value(t, session_input(&s), "") // busy: P is EOF
	st, _ = session_insert_text(&s, "e")
	testing.expect_value(t, st, Edit_Status.Rejected_Phase)
	request_destroy(&req)
	check_invariants(t, &s)
}

@(test)
test_integration_hop_blocks_edits_and_navigation_is_free :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "abc")
	session_key(&s, "escape", false)
	testing.expect(t, session_begin_owner(&s, .Hop))

	before := take_snap2(&s, a)
	defer free_snap2(&before, a)
	st, _ := session_insert_text(&s, "z")
	testing.expect_value(t, st, Edit_Status.Rejected_Owner)
	st, _ = session_backspace(&s)
	testing.expect_value(t, st, Edit_Status.Rejected_Owner)
	st, _ = session_paste(&s, "z")
	testing.expect_value(t, st, Edit_Status.Rejected_Owner)
	st, _ = session_cut(&s)
	testing.expect_value(t, st, Edit_Status.Rejected_Owner)
	for key in ([?]string{"h", "j", "enter", "escape", "x"}) {
		res := session_key(&s, key, false)
		testing.expect(t, res.consumed && !res.changed, "Hop owns every key")
	}
	after := take_snap2(&s, a)
	defer free_snap2(&after, a)
	testing.expect(t, snap2_equal(before, after))

	// ending the capture restores ordinary routing
	testing.expect(t, session_end_owner(&s))
	testing.expect(t, !session_end_owner(&s))
	res := session_key(&s, "i", false)
	testing.expect(t, res.consumed)
	check_invariants(t, &s)
}

// ---------------------------------------------------------------------------
// Determinism: allocator choice and chunking never change observable output

play_script :: proc(t: ^testing.T, s: ^Session) {
	drive(t, s, "echo hi")
	drive(t, s, "paint")
	drive(t, s, "fail")
	session_key(s, "up", false)
	session_key(s, "up", false)
	session_key(s, "down", false)
	session_select(s, session_prompt_start(s), session_len(s))
	session_backspace(s) // drop the recalled line before typing the next command
	drive(t, s, "cd /a/b")
	drive(t, s, "echo hi")
}

@(test)
test_integration_script_is_deterministic_across_allocators :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	one, two: Session
	new_session(t, &one, a)
	defer session_destroy(&one)
	new_session(t, &two, context.allocator)
	defer session_destroy(&two)
	play_script(t, &one)
	play_script(t, &two)

	testing.expect_value(t, session_text(&one), session_text(&two))
	testing.expect_value(t, session_prompt_start(&one), session_prompt_start(&two))
	testing.expect_value(t, session_selection(&one), session_selection(&two))
	testing.expect_value(t, session_cwd(&one), session_cwd(&two))
	testing.expect_value(t, session_history_len(&one), session_history_len(&two))
	testing.expect_value(t, session_issued(&one), session_issued(&two))
	testing.expect_value(t, len(session_spans(&one)), len(session_spans(&two)))
	for i in 0 ..< min(len(session_spans(&one)), len(session_spans(&two))) {
		testing.expect(t, session_spans(&one)[i] == session_spans(&two)[i])
	}
	check_invariants(t, &one)
	check_invariants(t, &two)
}
