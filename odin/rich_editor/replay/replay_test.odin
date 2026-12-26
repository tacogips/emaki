#+build darwin
package main

// Tests of the replay adapters themselves: malformed actions are rejected, a correct expected
// state passes, and a tampered expected field fails with a recorded difference. The expected
// state is written by hand from the model's initial state; it is never read back from the
// implementation.

import "base:runtime"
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
