#+build darwin
package main

// Tests of the replay adapters themselves: malformed actions are rejected, a correct expected
// state passes, and a tampered expected field fails with a recorded difference. The expected
// state is written by hand from the model's initial state; it is never read back from the
// implementation.

import "base:runtime"
import "core:strings"
import "core:testing"
import rc "../../rich_commands"
import re ".."
import q "../../../vendor/raven/quint-odin"

// The model's state after init(n). The slot lists are borrowed from the caller's zeroed
// arrays, which must outlive every use of the result.
initial_expected :: proc(n: int, fs, fq, fi: []int) -> Expected {
	return Expected {
		act = Action{op = "init", i1 = n},
		text = INIT_TEXTS[n],
		vt = INIT_TEXTS[n],
		selk = true,
		foc = true,
		fresh = true,
		dirty = true,
		sx = 1,
		fs = fs, // lifetime: the caller's arrays
		fq = fq,
		fi = fi,
	}
}

@(test)
test_init_matches_and_tampering_fails :: proc(t: ^testing.T) {
	fs, fq, fi: [re.SLOT_COUNT]int
	for n in 0 ..< len(INIT_TEXTS) {
		s: State
		defer cleanup(&s)
		testing.expect(t, apply_init(&s, Action{op = "init", i1 = n}))
		diffs: [dynamic]q.Field_Diff
		defer delete(diffs)
		testing.expect(t, compare(&s, initial_expected(n, fs[:], fq[:], fi[:]), &diffs))
		testing.expect_value(t, len(diffs), 0)
		free_all(context.temp_allocator)
	}
	s: State
	defer cleanup(&s)
	testing.expect(t, apply_init(&s, Action{op = "init", i1 = 3}))
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	tampered := initial_expected(3, fs[:], fq[:], fi[:])
	tampered.dirty = false
	testing.expect(t, !compare(&s, tampered, &diffs))
	testing.expect_value(t, len(diffs), 1)
	if len(diffs) == 1 {
		testing.expect_value(t, diffs[0].field, "dirty")
	}
	clear(&diffs)
	tampered = initial_expected(3, fs[:], fq[:], fi[:])
	tampered.vt = []int{2, 0}
	testing.expect(t, !compare(&s, tampered, &diffs))
	clear(&diffs)
	tampered = initial_expected(3, fs[:], fq[:], fi[:])
	tampered.fresh = false
	testing.expect(t, !compare(&s, tampered, &diffs))
	free_all(context.temp_allocator)
}

@(test)
test_malformed_actions_are_rejected :: proc(t: ^testing.T) {
	bad: State
	defer cleanup(&bad)
	testing.expect(t, !apply_step(&bad, Action{op = "layout"})) // before init
	testing.expect(t, !apply_init(&bad, Action{op = "init", i1 = 99}))
	testing.expect(t, !apply_init(&bad, Action{op = "undo"}))
	testing.expect(t, !apply_init(&bad, Action{op = "init", i1 = 1, f1 = true}))
	s: State
	defer cleanup(&s)
	testing.expect(t, apply_init(&s, Action{op = "init", i1 = 2}))
	testing.expect(t, !apply_step(&s, Action{op = "frobnicate"}))
	testing.expect(t, !apply_step(&s, Action{op = "insert", i1 = 4}))
	testing.expect(t, !apply_step(&s, Action{op = "mark", i1 = 3}))
	testing.expect(t, !apply_step(&s, Action{op = "select", i1 = 2, i2 = 1}))
	testing.expect(t, !apply_step(&s, Action{op = "scroll", i1 = 0}))
	testing.expect(t, !apply_step(&s, Action{op = "encode", i1 = 9}))
	testing.expect(t, !apply_step(&s, Action{op = "rescale", i1 = 3}))
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	fs, fq, fi: [re.SLOT_COUNT]int
	testing.expect(t, compare(&s, initial_expected(2, fs[:], fq[:], fi[:]), &diffs)) // rejected actions change nothing
	free_all(context.temp_allocator)
}

// The trace of editor.qnt's ime_commit_undo_run (quint test, seed 12345).
IME_UNDO_TRACE := #load("../tests/ime-commit-undo.json", []byte)

Tamper :: enum {
	Flag,
	Flag_And_Endpoint,
	Endpoint,
}

// Replays the trace's actions through the real panel up to the undo row and compares that
// row's expected state, altered as asked.
@(private = "file")
undo_row :: proc(t: ^testing.T, trace: ^q.Trace, tamper: Maybe(Tamper), diffs: ^[dynamic]q.Field_Diff) -> (matched, reached: bool) {
	s: State
	defer cleanup(&s)
	for value, i in trace.states {
		record, is_record := value.(q.Record)
		if !testing.expect(t, is_record) {
			return
		}
		expected, err := decode_expected(record, context.temp_allocator)
		if !testing.expect(t, err == nil) {
			return
		}
		applied := apply_init(&s, expected.act) if i == 0 else apply_step(&s, expected.act)
		if !testing.expectf(t, applied, "row %d", i) {
			return
		}
		if expected.op != "undo" {
			continue
		}
		testing.expect(t, expected.selk && expected.sa == expected.sh, "the undo row has a known selection")
		if kind, altered := tamper.?; altered {
			if kind != .Endpoint {
				expected.selk = false
			}
			if kind != .Flag {
				expected.sh += 1
			}
		}
		return compare(&s, expected, diffs), true
	}
	testing.expect(t, false, "the trace has no undo row")
	return
}

@(test)
test_undo_row_selection_is_always_compared :: proc(t: ^testing.T) {
	trace: q.Trace
	if !testing.expect(t, q.parse_trace(&trace, IME_UNDO_TRACE, context.allocator) == nil) {
		return
	}
	defer q.destroy_trace(&trace)
	wanted := [Tamper][]string{
		.Flag              = {"selk"},
		.Flag_And_Endpoint = {"selk", "sh"},
		.Endpoint          = {"sh"},
	}
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	matched, reached := undo_row(t, &trace, nil, &diffs)
	testing.expectf(t, reached && matched && len(diffs) == 0, "the original row: %v", diffs[:])
	for fields, kind in wanted {
		clear(&diffs)
		matched, reached = undo_row(t, &trace, kind, &diffs)
		testing.expectf(t, reached && !matched, "%v was accepted", kind)
		if testing.expectf(t, len(diffs) == len(fields), "%v: %v", kind, diffs[:]) {
			for field, i in fields {
				testing.expect_value(t, diffs[i].field, field)
			}
		}
		free_all(context.temp_allocator)
	}
}

// The first composing row of the saved undo trace marks tokens [1,2). A public range shifted to
// [0,1) has the same length and lies inside the text; only the endpoints tell it apart.
@(test)
test_marked_range_endpoints_are_compared :: proc(t: ^testing.T) {
	trace: q.Trace
	if !testing.expect(t, q.parse_trace(&trace, IME_UNDO_TRACE, context.allocator) == nil) {
		return
	}
	defer q.destroy_trace(&trace)
	s: State
	defer cleanup(&s)
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	for value, i in trace.states {
		record, is_record := value.(q.Record)
		if !testing.expect(t, is_record) {return}
		expected, err := decode_expected(record, context.temp_allocator)
		if !testing.expect(t, err == nil) {return}
		applied := apply_init(&s, expected.act) if i == 0 else apply_step(&s, expected.act)
		if !testing.expectf(t, applied, "row %d", i) {return}
		if !expected.comp {continue}
		got := re.marked_range(&s.p)
		testing.expect_value(t, got, rc.Optional_Range{true, {1, 2}})
		testing.expectf(t, compare_marked(expected, got, &diffs), "true range: %v", diffs[:])
		testing.expect(t, !compare_marked(expected, {true, {0, 1}}, &diffs), "a shifted range was accepted")
		if testing.expect_value(t, len(diffs), 1) {
			testing.expect_value(t, diffs[0].field, "api_marked_range")
		}
		free_all(context.temp_allocator)
		return
	}
	testing.expect(t, false, "the trace has no composing row")
}

// A mark behind U+1F600 starts after its two UTF-16 units.
@(test)
test_marked_range_after_a_supplementary_scalar :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	if !testing.expect(t, apply_init(&s, Action{op = "init", i1 = 2})) {return}
	if !testing.expect(t, apply_step(&s, Action{op = "select", i1 = 3, i2 = 3})) {return}
	if !testing.expect(t, apply_step(&s, Action{op = "mark", i1 = 0})) {return}
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	// "日\n😀" then the marked "a": units 1 + 1 + 2 precede it.
	expected := Expected{comp = true, ofr = 3, mk = {0}, vt = {1, 3, 2, 0}}
	testing.expect_value(t, re.marked_range(&s.p), rc.Optional_Range{true, {4, 5}})
	testing.expectf(t, compare_marked(expected, re.marked_range(&s.p), &diffs), "%v", diffs[:])
	free_all(context.temp_allocator)
}

@(test)
test_saved_traces_replay :: proc(t: ^testing.T) {
	// The two IME regressions and editor.qnt's frame_reuse_run.
	for data in ([3][]byte{IME_UNDO_TRACE, #load("../tests/ime-copy.json", []byte), #load("../tests/frame-reuse.json", []byte)}) {
		trace: q.Trace
		if !testing.expect(t, q.parse_trace(&trace, data, context.allocator) == nil) {
			continue
		}
		defer q.destroy_trace(&trace)
		failure: q.Failure
		defer q.destroy_failure(&failure)
		testing.expectf(t, q.replay_trace(editor_driver(), &trace, "saved", &failure), "%s", failure.detail)
	}
}

@(private = "file")
refuse :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		return nil, .Out_Of_Memory
	}
	return nil, nil
}

@(test)
test_slot_observations_need_no_storage :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	if !testing.expect(t, apply_init(&s, Action{op = "init", i1 = 3})) {return}
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	if !testing.expect(t, reserve(&diffs, 4) == nil) {return}
	fields := [3]string{"fs", "fq", "fi"}
	fs, fq, fi, other: [re.SLOT_COUNT]int
	for &v in other {v = 1}
	lengths: [3]int
	count, rejected: int
	matched: bool
	kept := context.temp_allocator
	{
		// Refused from before the fixture is built: neither side may need storage.
		context.temp_allocator = {refuse, nil}
		defer context.temp_allocator = kept
		right := initial_expected(3, fs[:], fq[:], fi[:])
		lengths = {len(right.fs), len(right.fq), len(right.fi)}
		matched = compare_slots(right, &s, &diffs)
		count = len(diffs)
		wrong := [3]Expected{right, right, right}
		wrong[0].fs, wrong[1].fq, wrong[2].fi = other[:], other[:], other[:]
		for e, i in wrong {
			clear(&diffs)
			if !compare_slots(e, &s, &diffs) && len(diffs) == 1 && diffs[0].field == fields[i] {rejected += 1}
		}
	}
	testing.expect_value(t, lengths, [3]int{re.SLOT_COUNT, re.SLOT_COUNT, re.SLOT_COUNT})
	testing.expect(t, matched && count == 0, "the true slots were not observed")
	testing.expect_value(t, rejected, 3)
	free_all(context.temp_allocator)
}

// A token outside the tables, or a mark offset past the text, is a named difference and never an
// index into TOKEN_UNITS.
@(test)
test_invalid_visible_tokens_are_named_differences :: proc(t: ^testing.T) {
	trace: q.Trace
	if !testing.expect(t, q.parse_trace(&trace, IME_UNDO_TRACE, context.allocator) == nil) {
		return
	}
	defer q.destroy_trace(&trace)
	s: State
	defer cleanup(&s)
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	for value, i in trace.states {
		record, is_record := value.(q.Record)
		if !testing.expect(t, is_record) {return}
		expected, err := decode_expected(record, context.temp_allocator)
		if !testing.expect(t, err == nil) {return}
		applied := apply_init(&s, expected.act) if i == 0 else apply_step(&s, expected.act)
		if !testing.expectf(t, applied, "row %d", i) {return}
		if !expected.comp {continue}
		testing.expect(t, compare(&s, expected, &diffs), "the saved row")
		if !testing.expect_value(t, len(expected.vt), 2) {return}
		for bad in ([2]int{-1, 4}) {
			clear(&diffs)
			altered := expected
			// lifetime: this iteration owns vt; the synchronous compare only borrows it.
			vt := [2]int{expected.vt[0], expected.vt[1]}
			vt[0] = bad
			altered.vt = vt[:]
			testing.expect(t, !compare(&s, altered, &diffs))
			testing.expectf(t, has_field(diffs[:], "vt_tokens"), "token %d: %v", bad, diffs[:])
		}
		for ofr in ([3]int{-1, len(expected.vt) + 1, max(int)}) {
			clear(&diffs)
			altered := expected
			altered.ofr = ofr
			testing.expect(t, !compare_marked(altered, re.marked_range(&s.p), &diffs))
			testing.expectf(t, has_field(diffs[:], "api_marked_tokens"), "offset %d: %v", ofr, diffs[:])
		}
		free_all(context.temp_allocator)
		return
	}
	testing.expect(t, false, "the trace has no composing row")
}

@(private = "file")
has_field :: proc(diffs: []q.Field_Diff, field: string) -> bool {
	for d in diffs {
		if d.field == field {return true}
	}
	return false
}

// Grants `left` allocations and refuses every later one.
@(private = "file")
Budget :: struct {
	backing:       runtime.Allocator,
	left, refused: int,
}

@(private = "file")
budget_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	b := (^Budget)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		if b.left == 0 {
			b.refused += 1
			return nil, .Out_Of_Memory
		}
		b.left -= 1
	}
	return b.backing.procedure(b.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
test_refused_initial_text_fails_the_setup :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	// lifetime: budget outlives the calls made while it is the temporary allocator.
	budget := Budget{context.temp_allocator, 0, 0}
	kept := context.temp_allocator
	context.temp_allocator = {budget_proc, &budget}
	applied := apply_init(&s, Action{op = "init", i1 = 2})
	context.temp_allocator = kept
	testing.expectf(t, !applied && !s.ready && budget.refused > 0, "%v after %d refusals", applied, budget.refused)
	testing.expect(t, apply_init(&s, Action{op = "init", i1 = 2}) && rc.text(&s.p.cmds) == "日\n😀")
	// An empty initial text needs no storage and stays valid.
	e: State
	defer cleanup(&e)
	testing.expect(t, apply_init(&e, Action{op = "init", i1 = 0}) && rc.text(&e.p.cmds) == "")
	free_all(context.temp_allocator)
}

// Committed, visible and clipboard text are each refused in turn against an empty expectation,
// which a silently shortened conversion would satisfy.
@(test)
test_refused_comparison_storage_is_a_named_failure :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	if !testing.expect(t, apply_init(&s, Action{op = "init", i1 = 2})) {return}
	written, clone_err := strings.clone("日")
	if !testing.expectf(t, clone_err == nil, "clipboard fixture: %v", clone_err) {return}
	s.clip.written = written // owned by s; cleanup deletes it
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	kept := context.temp_allocator
	fs, fq, fi: [re.SLOT_COUNT]int
	clip := [1]int{1}
	for n in 0 ..< 3 {
		clear(&diffs)
		// lifetime: this iteration owns budget; kept is restored before it ends.
		budget := Budget{kept, n, 0}
		context.temp_allocator = {budget_proc, &budget}
		matched := compare(&s, Expected{act = s.act, selk = true}, &diffs)
		context.temp_allocator = kept
		testing.expectf(t, !matched && budget.refused > 0, "allocation %d: %v after %d refusals", n, matched, budget.refused)
		testing.expectf(t, len(diffs) == 1 && diffs[0].field == "replay_storage", "allocation %d: %v", n, diffs[:])
		// The refusal left the state whole: with storage it matches, clipboard included.
		clear(&diffs)
		whole := initial_expected(2, fs[:], fq[:], fi[:])
		whole.clip = clip[:]
		testing.expectf(t, compare(&s, whole, &diffs) && len(diffs) == 0, "retry %d: %v", n, diffs[:])
		free_all(context.temp_allocator)
	}
}

// The composing preview copy, the committed tokens and the probe's tokens are needed before an
// action may reach the panel.
@(test)
test_refused_step_storage_applies_nothing :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	if !testing.expect(t, apply_init(&s, Action{op = "init", i1 = 2})) {return}
	if !testing.expect(t, apply_step(&s, Action{op = "select", i1 = 3, i2 = 3})) {return}
	if !testing.expect(t, apply_step(&s, Action{op = "mark", i1 = 1})) {return}
	before := generation(&s)
	kept := context.temp_allocator
	for n in 0 ..< 2 {
		// lifetime: this iteration owns budget; kept is restored before it ends.
		budget := Budget{kept, n, 0}
		context.temp_allocator = {budget_proc, &budget}
		applied := apply_step(&s, Action{op = "cancel"})
		context.temp_allocator = kept
		testing.expectf(t, !applied && budget.refused > 0, "allocation %d: %v after %d refusals", n, applied, budget.refused)
		testing.expect(t, s.p.comp.active && generation(&s) == before && s.act.op == "mark")
		free_all(context.temp_allocator)
	}
	testing.expect(t, apply_step(&s, Action{op = "cancel"}) && !s.p.comp.active)
	// lifetime: this test owns budget; kept is restored before the next statement uses it.
	budget := Budget{kept, 0, 0}
	context.temp_allocator = {budget_proc, &budget}
	_, _, found := hit_point(&s, 1)
	context.temp_allocator = kept
	testing.expect(t, !found && budget.refused > 0, "a probe without its tokens found a point")
	_, _, found = hit_point(&s, 1)
	testing.expect(t, found)
	free_all(context.temp_allocator)
}

// A refused replacement is a refused write: the old clipboard text, the write count and the
// selection a cut would have removed all stay, and the retry writes exactly once.
@(test)
test_refused_clipboard_replacement_keeps_the_old_text :: proc(t: ^testing.T) {
	// Registered first, so it runs after cleanup on every exit.
	defer free_all(context.temp_allocator)
	s: State
	defer cleanup(&s)
	if !testing.expect(t, apply_init(&s, Action{op = "init", i1 = 2})) {return}
	old, clone_err := strings.clone("a")
	if !testing.expectf(t, clone_err == nil, "clipboard fixture: %v", clone_err) {return}
	s.clip.written = old // owned by s; cleanup deletes it
	if !testing.expect(t, apply_step(&s, Action{op = "select", i1 = 0, i2 = 2})) {return}
	kept := context.allocator
	// lifetime: this test owns budget; kept is restored before the next statement uses it.
	budget := Budget{kept, 0, 0}
	context.allocator = {budget_proc, &budget}
	written := clip_write(&s.clip, "日😀")
	context.allocator = kept
	testing.expect(t, !written && budget.refused > 0, "a refused replacement reported success")
	testing.expect_value(t, s.clip.written, "a")
	testing.expect_value(t, s.clip.writes, 0)

	// The cut reaches the same writer through the panel: nothing is removed.
	text_before, text_err := strings.clone(rc.text(&s.p.cmds), context.temp_allocator)
	if !testing.expectf(t, text_err == nil, "text snapshot: %v", text_err) {return}
	sel_before := rc.selection(&s.p.cmds)
	budget = Budget{kept, 0, 0}
	context.allocator = {budget_proc, &budget}
	applied := apply_step(&s, Action{op = "cut", f1 = true})
	context.allocator = kept
	testing.expect(t, applied && !s.res && budget.refused > 0, "a cut without its copy removed text")
	testing.expect_value(t, rc.text(&s.p.cmds), text_before)
	testing.expect_value(t, rc.selection(&s.p.cmds), sel_before)
	testing.expect_value(t, s.clip.written, "a")
	testing.expect_value(t, s.clip.writes, 0)

	// lifetime: selected borrows text_before, a temporary copy no call below changes or resets;
	// the test's deferred reset ends both.
	selected := text_before[sel_before.anchor:sel_before.head]
	testing.expect(t, apply_step(&s, Action{op = "cut", f1 = true}) && s.res)
	testing.expect_value(t, s.clip.writes, 1)
	testing.expect_value(t, s.clip.written, selected)
	testing.expect(t, apply_step(&s, Action{op = "paste", f1 = true, f2 = true}) && s.res)
	testing.expect_value(t, rc.text(&s.p.cmds), text_before)

	// An empty replacement needs no storage and stays a valid write.
	budget = Budget{kept, 0, 0}
	context.allocator = {budget_proc, &budget}
	written = clip_write(&s.clip, "")
	context.allocator = kept
	testing.expect(t, written && s.clip.written == "" && s.clip.writes == 2)
	// A modeled refusal is unchanged.
	s.clip.write_ok = false
	testing.expect(t, !clip_write(&s.clip, "x") && s.clip.writes == 2 && s.clip.written == "")
}
