#+test
package main

// The comparison must notice a wrong expectation, not only agree with a right one.

import "core:testing"
import q "../../../vendor/raven/quint-odin"

@(test)
replay_agrees_and_detects_divergence :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	testing.expect(t, apply_init(&s, {op = "init"}))
	testing.expect(t, apply_step(&s, {op = "bind", a = 3}))
	testing.expect(t, apply_step(&s, {op = "pin"}))
	testing.expect_value(t, s.res.serial, 1)

	want := Expected {
		action = {op = "pin"},
		st = {bound = true, epoch = 3, gen = 1, live = 3, last = 1, phase = 1, pser = 1, pep = 3, pgen = 1, pins = 1},
		res = {serial = 1},
	}
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	testing.expect(t, compare(&s, want, &diffs), "matching expectation")
	clear(&diffs)
	wrong := want
	wrong.st.phase = 0
	testing.expect(t, !compare(&s, wrong, &diffs), "wrong phase is reported")
	testing.expect(t, len(diffs) > 0)
}

@(test)
replay_rejects_malformed_inputs :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	testing.expect(t, !apply_step(&s, {op = "pin"}), "step before init")
	testing.expect(t, apply_init(&s, {op = "init"}))
	testing.expect(t, !apply_init(&s, {op = "init", a = 1}), "unused input must be reset")
	testing.expect(t, !apply_step(&s, {op = "pin", b = true}))
	testing.expect(t, !apply_step(&s, {op = "bind", a = -1}))
	testing.expect(t, !apply_step(&s, {op = "unknown"}))
}
