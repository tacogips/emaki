#+build darwin
package main

// Tests of the replay adapters themselves: malformed actions are rejected, a correct expected
// state passes, and a tampered expected field fails with a recorded difference. The expected
// state is written by hand from the model's initial state; it is never read back from the
// implementation.

import "core:testing"
import q "../../../vendor/raven/quint-odin"

initial_expected :: proc(n: int) -> Expected {
	return Expected {
		act = Action{op = "init", i1 = n},
		text = INIT_TEXTS[n],
		vt = INIT_TEXTS[n],
		selk = true,
		foc = true,
		fresh = true,
		dirty = true,
		sx = 1,
		fs = make([]int, 2, context.temp_allocator),
	}
}

@(test)
test_init_matches_and_tampering_fails :: proc(t: ^testing.T) {
	for n in 0 ..< len(INIT_TEXTS) {
		s: State
		defer cleanup(&s)
		testing.expect(t, apply_init(&s, Action{op = "init", i1 = n}))
		diffs: [dynamic]q.Field_Diff
		defer delete(diffs)
		testing.expect(t, compare(&s, initial_expected(n), &diffs))
		testing.expect_value(t, len(diffs), 0)
		free_all(context.temp_allocator)
	}
	s: State
	defer cleanup(&s)
	testing.expect(t, apply_init(&s, Action{op = "init", i1 = 3}))
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	tampered := initial_expected(3)
	tampered.dirty = false
	testing.expect(t, !compare(&s, tampered, &diffs))
	testing.expect_value(t, len(diffs), 1)
	if len(diffs) == 1 {
		testing.expect_value(t, diffs[0].field, "dirty")
	}
	clear(&diffs)
	tampered = initial_expected(3)
	tampered.vt = []int{2, 0}
	testing.expect(t, !compare(&s, tampered, &diffs))
	clear(&diffs)
	tampered = initial_expected(3)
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
	testing.expect(t, compare(&s, initial_expected(2), &diffs)) // rejected actions change nothing
	free_all(context.temp_allocator)
}
