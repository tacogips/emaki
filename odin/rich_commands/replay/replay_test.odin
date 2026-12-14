package main

// Tests of the replay adapters themselves: malformed actions are rejected, a
// correct expected state passes, and a tampered expected field fails with a
// recorded difference. The expected state here is written by hand from the
// model's initial state; it is never read back from the implementation.

import "core:testing"
import q "../../../vendor/raven/quint-odin"

blank_expected :: proc(n: int) -> Expected {
	return Expected {
		op = "init",
		p = n,
		text = INIT_TEXTS[n],
		blk = make([]int, 6, context.temp_allocator),
		nid = 1,
	}
}

@(test)
test_init_state_matches_and_tampering_fails :: proc(t: ^testing.T) {
	for n in 0 ..< len(INIT_TEXTS) {
		s: State
		defer cleanup(&s)
		testing.expect(t, apply_init(&s, Action{op = "init", p = n}))
		diffs: [dynamic]q.Field_Diff
		defer delete(diffs)
		testing.expect(t, compare(&s, blank_expected(n), &diffs))
		testing.expect_value(t, len(diffs), 0)
		free_all(context.temp_allocator)
	}
	// Tamper with one field at a time: each must fail and be reported.
	s: State
	defer cleanup(&s)
	testing.expect(t, apply_init(&s, Action{op = "init", p = 3}))
	tampered := blank_expected(3)
	tampered.nid = 2
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	testing.expect(t, !compare(&s, tampered, &diffs))
	testing.expect_value(t, len(diffs), 1)
	if len(diffs) == 1 {
		testing.expect_value(t, diffs[0].field, "nid")
	}
	clear(&diffs)
	tampered = blank_expected(3)
	tampered.text = []int{2, 0}
	testing.expect(t, !compare(&s, tampered, &diffs))
	clear(&diffs)
	tampered = blank_expected(3)
	tampered.res = true
	testing.expect(t, !compare(&s, tampered, &diffs))
	free_all(context.temp_allocator)
}

@(test)
test_malformed_actions_are_rejected :: proc(t: ^testing.T) {
	bad: State
	defer cleanup(&bad)
	testing.expect(t, !apply_step(&bad, Action{op = "undo"})) // before init
	testing.expect(t, !apply_init(&bad, Action{op = "init", p = 99}))
	testing.expect(t, !apply_init(&bad, Action{op = "undo"}))
	testing.expect(t, !apply_init(&bad, Action{op = "init", p = 1, tok = 2}))
	s: State
	defer cleanup(&s)
	testing.expect(t, apply_init(&s, Action{op = "init", p = 2}))
	testing.expect(t, !apply_step(&s, Action{op = "frobnicate"}))
	testing.expect(t, !apply_step(&s, Action{op = "select", p = -1}))
	testing.expect(t, !apply_step(&s, Action{op = "select", qv = 23}))
	testing.expect(t, !apply_step(&s, Action{op = "insert", tok = 4}))
	testing.expect(t, !apply_step(&s, Action{op = "align", rv = 4}))
	testing.expect(t, !apply_step(&s, Action{op = "mark", tok = 9}))
	testing.expect(t, !apply_step(&s, Action{op = "commit", rv = -2}))
	// Rejected actions change nothing observable.
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	testing.expect(t, compare(&s, blank_expected(2), &diffs))
	free_all(context.temp_allocator)
}

@(test)
test_steps_are_applied_through_the_controller :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	testing.expect(t, apply_init(&s, Action{op = "init", p = 0}))
	testing.expect(t, apply_step(&s, Action{op = "insert", tok = 2}))
	testing.expect(t, s.res)
	exp := blank_expected(0)
	exp.op = "insert"
	exp.tok = 2
	exp.res = true
	exp.text = []int{2}
	exp.sa, exp.sh = 1, 1
	exp.rev = 1
	exp.cu_len, exp.ru_len, exp.ru_text = 1, 1, 1
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	testing.expect(t, compare(&s, exp, &diffs))
	// The same state must now fail against an expectation that forgets the edit.
	testing.expect(t, !compare(&s, blank_expected(0), &diffs))
	free_all(context.temp_allocator)
}
