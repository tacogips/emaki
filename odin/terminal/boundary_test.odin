#+test
package emaki_terminal

// Boundary tests: scalar boundaries, huge offsets, numeric limits, byte budgets
// and span limits. Rejections must leave every observable field untouched.

import "core:mem"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "../document"

// Tail "a😀é" is 1 + 4 + 2 bytes; scalar boundaries are 0, 1, 5 and 7.
TAIL_BOUNDS :: [4]uint{0, 1, 5, 7}

@(test)
test_boundary_replace_every_offset_pair :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "a😀é")
	p := session_prompt_start(&s)
	n := session_len(&s)
	testing.expect_value(t, n, p + 7)

	offsets := [?]uint{p - 2, p - 1, p, p + 1, p + 2, p + 3, p + 4, p + 5, p + 6, p + 7, p + 8, max(uint) - 1, max(uint)}
	for f in offsets {
		for to in offsets {
			bounds := TAIL_BOUNDS
			f_ok, t_ok := false, false
			for b in bounds {
				f_ok = f_ok || f == p + b
				t_ok = t_ok || to == p + b
			}
			want := f_ok && t_ok && f <= to
			before := take_snap2(&s, a)
			defer free_snap2(&before, a)

			// an identity replacement keeps the bytes, so the document can be compared
			ins := ""
			if want {
				ins = strings.clone(session_text(&s)[f:to], context.temp_allocator)
			}
			st, err := session_replace(&s, f, to, ins)
			testing.expectf(t, err == .None, "replace [%d,%d): error %v", f, to, err)
			if want {
				testing.expectf(t, st == .Applied, "replace [%d,%d) must apply, got %v", f, to, st)
				sel := session_selection(&s)
				testing.expect_value(t, sel, document.Selection{to, to})
				testing.expect_value(t, session_revision(&s), before.base.revision + 1)
				testing.expect_value(t, session_text(&s), before.base.text)
			} else {
				testing.expectf(t, st != .Applied, "replace [%d,%d) must be rejected", f, to)
				after := take_snap2(&s, a)
				testing.expectf(t, snap2_equal(before, after), "rejected replace [%d,%d) changed state", f, to)
				free_snap2(&after, a)
			}
			check_invariants(t, &s)
		}
	}
}

@(test)
test_boundary_selection_clamps_and_floors :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "a😀é")
	p := session_prompt_start(&s)
	n := session_len(&s)

	session_select(&s, max(uint), max(uint) - 1)
	testing.expect_value(t, session_selection(&s), document.Selection{n, n})

	// inside the 4-byte scalar floors to its start; directed selections keep direction
	session_select(&s, p + 7, p + 3)
	testing.expect_value(t, session_selection(&s), document.Selection{p + 7, p + 1})
	testing.expect_value(t, session_selected_text(&s), "😀é")

	// a reversed selection spanning the whole document is selectable but not editable
	session_select(&s, n, 0)
	testing.expect_value(t, session_selected_text(&s), session_text(&s))
	before := take_snap2(&s, a)
	defer free_snap2(&before, a)
	st, _ := session_cut(&s)
	testing.expect(t, st != .Applied)
	st, _ = session_paste(&s, "z")
	testing.expect(t, st != .Applied)
	after := take_snap2(&s, a)
	defer free_snap2(&after, a)
	testing.expect(t, snap2_equal(before, after))

	// typing over a transcript+tail selection replaces only the tail
	st, _ = session_insert_text(&s, "z")
	testing.expect_value(t, st, Edit_Status.Applied)
	testing.expect_value(t, session_input(&s), "z")
	testing.expect_value(t, session_prompt_start(&s), p)
	check_invariants(t, &s)
}

@(test)
test_boundary_backspace_and_arrows_over_scalars :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	p := session_prompt_start(&s)

	// "e", U+0301 (2 bytes), an emoji (4 bytes), then a ZWJ (3 bytes)
	type_text(t, &s, "é😀‍")
	n := session_len(&s)
	testing.expect_value(t, n, p + 1 + 2 + 4 + 3)

	want := [?]uint{p + 7, p + 3, p + 1, p, p}
	for w in want {
		r := session_key(&s, "left", false)
		testing.expect(t, r.consumed)
		testing.expect_value(t, session_selection(&s).head, w)
		check_invariants(t, &s)
	}
	back := [?]uint{p + 1, p + 3, p + 7, p + 10, p + 10}
	for w in back {
		session_key(&s, "right", false)
		testing.expect_value(t, session_selection(&s).head, w)
	}

	// Backspace removes whole scalars and never goes past P
	sizes := [?]uint{3, 4, 2, 1}
	for sz in sizes {
		before := session_len(&s)
		st, _ := session_backspace(&s)
		testing.expect_value(t, st, Edit_Status.Applied)
		testing.expect_value(t, session_len(&s), before - sz)
		check_invariants(t, &s)
	}
	st, _ := session_backspace(&s)
	testing.expect_value(t, st, Edit_Status.Rejected_Range)
	testing.expect_value(t, session_len(&s), p)

	// a caret placed in the protected transcript neither deletes nor moves P
	session_select(&s, 3, 3)
	st, _ = session_backspace(&s)
	testing.expect_value(t, st, Edit_Status.Rejected_Range)
	session_key(&s, "left", false)
	testing.expect_value(t, session_prompt_start(&s), p)
	check_invariants(t, &s)
}

@(test)
test_boundary_invalid_insertions_are_rejected :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "ok")

	bad := [?]string {
		"\xff",
		"\xc0\xaf", // overlong
		"\xed\xa0\x80", // surrogate
		"\xf4\x90\x80\x80", // above U+10FFFF
		"é\xc3", // truncated tail
		"a\x00b",
		"a\rb",
		"a\nb",
		"\n",
		"line1\r\nline2",
	}
	before := take_snap2(&s, a)
	defer free_snap2(&before, a)
	for ins in bad {
		st, err := session_insert_text(&s, ins)
		testing.expect_value(t, st, Edit_Status.Rejected_Input)
		testing.expect_value(t, err, Error.None)
		st, err = session_paste(&s, ins)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st, Edit_Status.Rejected_Input)
		st, err = session_replace(&s, session_prompt_start(&s), session_len(&s), ins)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st, Edit_Status.Rejected_Input)
		after := take_snap2(&s, a)
		testing.expectf(t, snap2_equal(before, after), "invalid insertion %q changed state", ins)
		free_snap2(&after, a)
	}
	st, _ := session_insert_text(&s, "")
	testing.expect_value(t, st, Edit_Status.Rejected_Input)
}

@(test)
test_boundary_aliased_selection_reinsertion :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "abc")
	p := session_prompt_start(&s)

	// the insertion borrows from the document being edited
	text := session_text(&s)
	st, err := session_replace(&s, p, p + 1, text[p + 1:p + 3])
	testing.expect_value(t, st, Edit_Status.Applied)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, session_input(&s), "bcbc")

	input := session_input(&s)
	st, _ = session_replace(&s, p + 2, p + 4, input)
	testing.expect_value(t, st, Edit_Status.Applied)
	testing.expect_value(t, session_input(&s), "bcbcbc")
	check_invariants(t, &s)
}

@(test)
test_boundary_hop_jump_targets :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	dash := strings.index(session_text(&s), "—") // 3-byte em dash in the banner
	testing.expect(t, dash > 0)
	session_key(&s, "escape", false)
	rev := session_revision(&s)

	targets := [?]uint{uint(dash) + 1, uint(dash) + 2, session_len(&s) + 1, max(uint)}
	for target in targets {
		testing.expect(t, session_begin_owner(&s, .Hop))
		before := session_selection(&s)
		testing.expect_value(t, session_jump(&s, target, rev), Jump_Status.Rejected_Range)
		testing.expect_value(t, session_owner(&s), Owner.Ordinary)
		testing.expect_value(t, session_selection(&s), before)
	}
	testing.expect(t, session_begin_owner(&s, .Hop))
	testing.expect_value(t, session_jump(&s, uint(dash), rev), Jump_Status.Applied)
	testing.expect_value(t, session_selection(&s), document.Selection{uint(dash), uint(dash)})
	// navigation does not grant edit authority: Normal mode and a caret in the transcript
	st, _ := session_insert_text(&s, "z")
	testing.expect(t, st != .Applied)
	check_invariants(t, &s)
}

// ---------------------------------------------------------------------------
// Numeric limits

@(test)
test_boundary_counter_limits :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	// delivery 0 is never fresh; max(u64) is fresh once and then final
	_, ss, _ := session_submit(&s, 0)
	testing.expect_value(t, ss, Submit_Status.Rejected_Delivery)
	_, ss, _ = session_submit(&s, max(u64))
	testing.expect_value(t, ss, Submit_Status.Empty)
	_, ss, _ = session_submit(&s, max(u64))
	testing.expect_value(t, ss, Submit_Status.Rejected_Delivery)
	_, ss, _ = session_submit(&s, 5)
	testing.expect_value(t, ss, Submit_Status.Rejected_Delivery)
	testing.expect_value(t, session_last_delivery(&s), max(u64))
	testing.expect_value(t, session_issued(&s), u64(0))

	// a saturated revision refuses edits without wrapping
	s.revision = max(u64)
	before := take_snap2(&s, a)
	defer free_snap2(&before, a)
	st, err := session_insert_text(&s, "x")
	testing.expect_value(t, st, Edit_Status.Failed)
	testing.expect_value(t, err, Error.Overflow)
	after := take_snap2(&s, a)
	defer free_snap2(&after, a)
	testing.expect(t, snap2_equal(before, after))

	// a saturated serial refuses requests but not blank lines
	s2: Session
	new_session(t, &s2, a)
	defer session_destroy(&s2)
	s2.next_serial = max(u64)
	type_text(t, &s2, "ls")
	snap := take_snap2(&s2, a)
	defer free_snap2(&snap, a)
	req, ss2, err2 := session_submit(&s2, 1)
	testing.expect_value(t, ss2, Submit_Status.Failed)
	testing.expect_value(t, err2, Error.Overflow)
	testing.expect_value(t, req.kind, Request_Kind.None)
	now := take_snap2(&s2, a)
	defer free_snap2(&now, a)
	// only the delivery serial moves
	testing.expect_value(t, now.last_delivery, u64(1))
	now.last_delivery = snap.last_delivery
	testing.expect(t, snap2_equal(snap, now))

	// a blank line needs no serial and still works at the limit
	session_select(&s2, session_prompt_start(&s2), session_len(&s2))
	st, _ = session_backspace(&s2)
	testing.expect_value(t, st, Edit_Status.Applied)
	_, ss2, err2 =session_submit(&s2, 2)
	testing.expect_value(t, ss2, Submit_Status.Empty)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, session_issued(&s2), u64(0))
}

@(test)
test_boundary_command_length :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	exact := fill_bytes(MAX_COMMAND_BYTES, 'a', a)
	defer delete(exact, a)
	type_text(t, &s, exact)
	req := submit_request(t, &s)
	testing.expect_value(t, len(req.command), MAX_COMMAND_BYTES)
	complete_with(t, &s, &req, "")

	over := fill_bytes(MAX_COMMAND_BYTES + 1, 'b', a)
	defer delete(over, a)
	type_text(t, &s, over)
	_, ss, err := session_submit(&s, session_last_delivery(&s) + 1)
	testing.expect_value(t, ss, Submit_Status.Failed)
	testing.expect_value(t, err, Error.Overflow)
	testing.expect_value(t, session_phase(&s), Phase.Ready)
	testing.expect_value(t, session_issued(&s), u64(1))
	testing.expect_value(t, len(session_input(&s)), MAX_COMMAND_BYTES + 1)
	// surrounding whitespace is not counted: trimmed length decides
	session_select(&s, session_prompt_start(&s), session_len(&s))
	st, _ := session_backspace(&s)
	testing.expect_value(t, st, Edit_Status.Applied)
	type_text(t, &s, "  ")
	type_text(t, &s, exact)
	type_text(t, &s, "   ")
	req = submit_request(t, &s)
	testing.expect_value(t, len(req.command), MAX_COMMAND_BYTES)
	complete_with(t, &s, &req, "")
	check_invariants(t, &s)
}

// ---------------------------------------------------------------------------
// Output budgets and span limits

count_byte :: proc(text: string, b: u8) -> int {
	n := 0
	for i in 0 ..< len(text) {
		if text[i] == b {
			n += 1
		}
	}
	return n
}

run_with_completion :: proc(t: ^testing.T, s: ^Session, c: Completion, loc := #caller_location) {
	type_text(t, s, "run", loc)
	req := submit_request(t, s, loc)
	full := c
	full.generation = req.generation
	full.serial = req.serial
	full.kind = req.kind
	st, err := session_complete(s, full)
	testing.expect_value(t, st, Complete_Status.Applied, loc = loc)
	testing.expect_value(t, err, Error.None, loc = loc)
	request_destroy(&req)
}

@(test)
test_boundary_stream_budget :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	exact := fill_bytes(MAX_STREAM_BYTES, 'Q', a)
	defer delete(exact, a)
	over := fill_bytes(MAX_STREAM_BYTES + 1, 'Q', a)
	defer delete(over, a)

	// exactly at the budget: nothing is dropped and no marker appears
	s: Session
	new_session(t, &s, a)
	run_with_completion(t, &s, Completion{stdout = exact})
	testing.expect_value(t, count_byte(session_text(&s), 'Q'), MAX_STREAM_BYTES)
	testing.expect(t, !strings.contains(session_text(&s), TRUNCATION_MARKER))
	check_invariants(t, &s)
	session_destroy(&s)

	// one byte over: capped, marked exactly once, LF-terminated, prompt follows
	new_session(t, &s, a)
	run_with_completion(t, &s, Completion{stdout = over, stderr = over})
	text := session_text(&s)
	testing.expect_value(t, count_byte(text, 'Q'), 2 * MAX_STREAM_BYTES)
	testing.expect_value(t, strings.count(text, TRUNCATION_MARKER), 1)
	testing.expect(t, strings.has_suffix(text, TRUNCATION_MARKER + "\nemaki:proj$ "))
	testing.expect_value(t, session_phase(&s), Phase.Ready)
	// the stderr stream is red and the marker is red
	spans := session_spans(&s)
	testing.expect(t, len(spans) >= 1)
	for sp in spans {
		testing.expect_value(t, sp.pen, pen_error())
	}
	check_invariants(t, &s)
	session_destroy(&s)

	// an adapter-reported truncation alone also produces the marker
	new_session(t, &s, a)
	run_with_completion(t, &s, Completion{stdout = "x", stdout_truncated = true})
	testing.expect_value(t, strings.count(session_text(&s), TRUNCATION_MARKER), 1)
	session_destroy(&s)
}

@(test)
test_boundary_cut_inside_scalar_stays_valid :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	// 1 + 2*k bytes: the budget cuts the last two-byte scalar in half
	sb := make([dynamic]u8, 0, MAX_STREAM_BYTES + 2, a)
	defer delete(sb)
	append(&sb, 'a')
	for len(sb) < MAX_STREAM_BYTES + 1 {
		append(&sb, 0xC3, 0xA9)
	}
	diag := make([dynamic]u8, 0, MAX_DIAGNOSTIC_BYTES + 2, a)
	defer delete(diag)
	append(&diag, 'a')
	for len(diag) < MAX_DIAGNOSTIC_BYTES + 1 {
		append(&diag, 0xC3, 0xA9)
	}

	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	run_with_completion(t, &s, Completion{stdout = string(sb[:]), diagnostic = string(diag[:])})
	text := session_text(&s)
	testing.expect(t, utf8.valid_string(text))
	testing.expect(t, strings.contains(text, "�"), "the cut scalar becomes U+FFFD")
	testing.expect(t, strings.contains(text, TRUNCATION_MARKER))
	check_invariants(t, &s)
}

@(test)
test_boundary_invalid_byte_expansion_is_bounded :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	soup := fill_bytes(MAX_STREAM_BYTES, 0xFF, a)
	defer delete(soup, a)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	before := session_len(&s)
	run_with_completion(t, &s, Completion{stdout = soup, stderr = soup})
	grown := session_len(&s) - before
	testing.expect(t, grown <= uint(MAX_CLEAN_BYTES) + 256, "decoded expansion stays within the per-submission bound")
	testing.expect(t, utf8.valid_string(session_text(&s)))
	testing.expect_value(t, session_phase(&s), Phase.Ready)
	check_invariants(t, &s)
}

@(test)
test_boundary_span_limit_keeps_plain_text :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	b: strings.Builder
	strings.builder_init(&b, a)
	defer strings.builder_destroy(&b)
	for _ in 0 ..< 3000 {
		strings.write_string(&b, "\x1b[31mP\x1b[32mZ")
	}
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	before := session_len(&s)
	run_with_completion(t, &s, Completion{stdout = strings.to_string(b)})
	testing.expect_value(t, len(session_spans(&s)), MAX_SPANS_PER_SUBMISSION)
	testing.expect(t, strings.contains(session_text(&s), TRUNCATION_MARKER))
	// the plain text of every byte survives even when its color span was dropped
	body := session_text(&s)[before:]
	testing.expect_value(t, count_byte(body, 'P'), 3000)
	testing.expect_value(t, count_byte(body, 'Z'), 3000)
	check_invariants(t, &s)

	// the next submission has a fresh span budget
	run_with_completion(t, &s, Completion{stdout = "\x1b[33mok\x1b[0m\n"})
	testing.expect_value(t, len(session_spans(&s)), MAX_SPANS_PER_SUBMISSION + 1)
	check_invariants(t, &s)
}

@(test)
test_boundary_malformed_escape_flood :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	// a flood of parameters, a giant number and an unfinished OSC never leak into text
	flood, _ := strings.repeat(";1", 5000, a)
	defer delete(flood, a)
	input, _ := strings.concatenate({"x\x1b[", flood, "m\x1b[99999999999999999999999m", "y\x1b]0;", "never shown"}, a)
	defer delete(input, a)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	before := session_len(&s)
	run_with_completion(t, &s, Completion{stdout = input})
	body := session_text(&s)[before:]
	testing.expect(t, strings.contains(body, "xy\n"))
	testing.expect(t, !strings.contains(body, "never"))
	testing.expect(t, !strings.contains(body, "\x1b"))
	check_invariants(t, &s)
}

@(test)
test_boundary_cd_completion_validation :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	bad_cwds := [?]string{"", "relative/dir", "../up", "/a\x00b", "/bad\xff"}
	for bad in bad_cwds {
		type_text(t, &s, "cd /somewhere")
		req := submit_request(t, &s)
		testing.expect_value(t, req.kind, Request_Kind.Change_Dir)
		testing.expect_value(t, req.path, "/somewhere")
		testing.expect_value(t, req.cwd, "/work/proj")
		st, _ := session_complete(&s, Completion{generation = req.generation, serial = req.serial, kind = .Change_Dir, cwd = bad})
		testing.expect_value(t, st, Complete_Status.Applied)
		testing.expect_value(t, session_cwd(&s), "/work/proj") // never published
		testing.expect(t, strings.has_suffix(session_text(&s), "cd: failed\nemaki:proj$ "))
		request_destroy(&req)
		check_invariants(t, &s)
	}
	// cd keeps the literal path, including spaces inside it
	type_text(t, &s, "cd   /with space/dir  ")
	req := submit_request(t, &s)
	testing.expect_value(t, req.path, "/with space/dir")
	testing.expect_value(t, req.command, "cd   /with space/dir")
	request_destroy(&req)
	session_retire_after_cancel(t, &s)
}

// Cancel the live request and retire it so the session returns to Ready.
session_retire_after_cancel :: proc(t: ^testing.T, s: ^Session, loc := #caller_location) {
	kind, serial := session_live(s)
	testing.expect(t, kind != .None, loc = loc)
	stop, changed := session_cancel(s)
	testing.expect(t, stop.active && changed, loc = loc)
	st, err := session_retire(s, session_generation(s), serial)
	testing.expect_value(t, st, Complete_Status.Applied, loc = loc)
	testing.expect_value(t, err, Error.None, loc = loc)
}

@(test)
test_decoder_keeps_scalar_prefix :: proc(t: ^testing.T) {
	// Even the smaller suffix must be dropped when the next scalar cannot fit.
	inputs := []string{"a猫x", "a😀é", "a\xffx", "a\xe2x"}
	for input in inputs {
		for split in 0 ..= len(input) {
			d: Decoder
			decoder_init(&d, 3, 4, context.allocator)
			defer decoder_destroy(&d)
			decoder_begin(&d, pen_error())
			decoder_feed(&d, transmute([]u8)input[:split])
			decoder_feed(&d, transmute([]u8)input[split:])
			decoder_finish(&d)
			testing.expect(t, d.truncated)
			testing.expect_value(t, string(d.out[:]), "a")
			testing.expect_value(t, len(d.runs), 1)
			if len(d.runs) == 1 {
				testing.expect_value(t, d.runs[0], Run{0, 1, pen_error()})
			}
		}
	}
}

@(test)
test_literal_preserves_error_pen :: proc(t: ^testing.T) {
	d: Decoder
	new_decoder(&d, context.allocator)
	defer decoder_destroy(&d)
	diag :: "bad\x1b[0m:猫\x1b]x\x07\t!\r\n"
	expected :: "bad[0m:猫]x\t!\n"
	testing.expect_value(t, build_output(&d, "", "", "", diag, false, "> "), Error.None)
	testing.expect_value(t, string(d.out[:]), expected + "> ")
	testing.expect_value(t, len(d.runs), 1)
	if len(d.runs) == 1 {
		testing.expect_value(t, d.runs[0], Run{0, len(expected), pen_error()})
	}
}

@(test)
test_completion_diagnostic_byte_limit :: proc(t: ^testing.T) {
	d: Decoder
	new_decoder(&d, context.allocator)
	defer decoder_destroy(&d)
	raw: [MAX_DIAGNOSTIC_BYTES + 1]u8
	for &b in raw {b = 0xff}
	testing.expect_value(t, build_output(&d, "", "", "", string(raw[:]), false, "> "), Error.None)
	output := string(d.out[:])
	testing.expect_value(t, strings.count(output, "�"), MAX_DIAGNOSTIC_BYTES)
	testing.expect(t, strings.has_suffix(output, "\n" + TRUNCATION_MARKER + "\n> "))
}

@(test)
test_boundary_submit_reserves_revision_and_epoch :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "run")
	s.revision = max(u64) - 1
	before := take_snap2(&s, a)
	defer free_snap2(&before, a)
	req, status, err := session_submit(&s, 1)
	testing.expect_value(t, status, Submit_Status.Failed)
	testing.expect_value(t, err, Error.Overflow)
	testing.expect_value(t, req.kind, Request_Kind.None)
	after := take_snap2(&s, a)
	defer free_snap2(&after, a)
	testing.expect_value(t, after.last_delivery, u64(1))
	after.last_delivery = before.last_delivery
	testing.expect(t, snap2_equal(before, after))

	// The last admissible dispatch leaves exactly one revision for completion.
	s3: Session
	new_session(t, &s3, a)
	defer session_destroy(&s3)
	type_text(t, &s3, "run")
	s3.revision = max(u64) - 2
	s3.next_serial = max(u64) - 1
	req3, status3, err3 := session_submit(&s3, 1)
	testing.expect_value(t, status3, Submit_Status.Dispatched)
	testing.expect_value(t, err3, Error.None)
	testing.expect_value(t, req3.serial, max(u64) - 1)
	testing.expect_value(t, s3.next_serial, max(u64))
	complete_with(t, &s3, &req3, "")
	testing.expect_value(t, s3.revision, max(u64))

	s2: Session
	new_session(t, &s2, a)
	defer session_destroy(&s2)
	type_text(t, &s2, "clear")
	s2.epoch = max(u64)
	before2 := take_snap2(&s2, a)
	defer free_snap2(&before2, a)
	req2, status2, err2 := session_submit(&s2, 1)
	testing.expect_value(t, status2, Submit_Status.Failed)
	testing.expect_value(t, err2, Error.Overflow)
	testing.expect_value(t, req2.kind, Request_Kind.None)
	after2 := take_snap2(&s2, a)
	defer free_snap2(&after2, a)
	testing.expect_value(t, after2.last_delivery, u64(1))
	after2.last_delivery = before2.last_delivery
	testing.expect(t, snap2_equal(before2, after2))
}

@(test)
test_boundary_rejected_completion_and_history_round_trip :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)
	type_text(t, &s, "first")
	req := submit_request(t, &s)
	before := take_snap2(&s, a)
	defer free_snap2(&before, a)
	mismatches := [2]Complete_Status{.Stale, .Wrong_Kind}
	for mismatch in mismatches {
		c := Completion{generation = req.generation, serial = req.serial, kind = req.kind, stdout = "unexpected"}
		if mismatch == .Stale {
			c.generation = req.generation ~ 1
		} else {
			c.kind = .Change_Dir
			c.cwd = "/other"
		}
		st, err := session_complete(&s, c)
		testing.expect_value(t, st, mismatch)
		testing.expect_value(t, err, Error.None)
		after := take_snap2(&s, a)
		testing.expect(t, snap2_equal(before, after))
		free_snap2(&after, a)
	}
	complete_with(t, &s, &req, "accepted")
	run_command(t, &s, "second", "")
	type_text(t, &s, "  草稿😀 ")
	expected := [4]string{"second", "first", "second", "  草稿😀 "}
	for want, i in expected {
		changed, err := session_history_step(&s, -1 if i < 2 else 1)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, changed)
		testing.expect_value(t, session_input(&s), want)
		testing.expect_value(t, session_selection(&s).head, session_len(&s))
	}
	browsing, _ := session_history_browse(&s)
	testing.expect(t, !browsing)
	testing.expect_value(t, session_draft(&s), "")
	check_invariants(t, &s)
}
