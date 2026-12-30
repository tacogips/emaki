package main

// Driver self-tests: the replay must reject malformed or unknown inputs and must
// fail at the step whose expectation is corrupted. Run:
//   odin test odin/editor/vim_replay -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -vet-packages:main -out:"$(raven home --create)/vim-replay-test"

import "core:testing"
import q "../../../vendor/raven/quint-odin"

exp_from_snap :: proc(sn: ^Snap) -> Exp_S {
	return Exp_S {
		text = sn.text[:],
		sa = sn.sa,
		sh = sn.sh,
		ro = sn.ro,
		base = sn.base[:],
		done = sn.done[:],
		undone = sn.undone[:],
		rev = sn.rev,
		lines = sn.lines,
		vh = int(sn.vh),
		scroll = int(sn.scroll),
		dirty = sn.dirty,
		vf = sn.vf,
		vt = sn.vt,
		tk = sn.tk,
		told = sn.told,
		tnew = sn.tnew,
		en = sn.en,
		mode = sn.mode,
		pend = sn.pend[:],
		cnt = sn.cnt,
		pr_on = sn.pr_on,
		pr = sn.pr[:],
		reg = sn.reg[:],
		allow = sn.allow,
		shape = sn.shape,
	}
}

expected_of :: proc(s: ^State, a: Action) -> (e: Expected, actual: Snap) {
	actual = snapshot(&s.e, context.allocator)
	e = Expected {
		action = a,
		st     = exp_from_snap(&actual),
		pre    = exp_from_snap(&s.pre),
		con    = s.con,
		exo    = s.exo,
		exn    = s.exn[:],
		exa    = s.exa[:],
		ok     = s.ok,
	}
	return
}

@(test)
corrupted_expectation_fails_at_its_step :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	testing.expect(t, apply_init(&s, Action{op = "init"}))

	act := Action {
		op = "key",
		k  = "i",
	}
	testing.expect(t, apply_step(&s, act))
	exp, actual := expected_of(&s, act)
	defer snap_destroy(&actual)

	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	testing.expect(t, compare(&s, exp, &diffs), "an honest expectation must match")
	testing.expect_value(t, actual.mode, 1) // Insert
	testing.expect_value(t, actual.shape, 0) // Bar

	// Corrupt one modeled observable at a time; each must be reported.
	clear(&diffs)
	bad := exp
	bad.st.mode = 0
	testing.expect(t, !compare(&s, bad, &diffs))
	testing.expect(t, len(diffs) > 0)

	clear(&diffs)
	bad = exp
	bad.con = !exp.con
	testing.expect(t, !compare(&s, bad, &diffs))

	clear(&diffs)
	bad = exp
	bad.st.rev += 1
	testing.expect(t, !compare(&s, bad, &diffs))

	clear(&diffs)
	bad = exp
	bad.pre.allow = !exp.pre.allow
	testing.expect(t, !compare(&s, bad, &diffs))
}

@(test)
malformed_and_unknown_actions_are_rejected :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	// A step before init and a non-zero init are rejected.
	testing.expect(t, !apply_step(&s, Action{op = "blur"}))
	testing.expect(t, !apply_init(&s, Action{op = "init", k = "h"}))
	testing.expect(t, !apply_init(&s, Action{op = "key"}))
	testing.expect(t, apply_init(&s, Action{op = "init"}))

	testing.expect(t, !apply_step(&s, Action{op = "nope"}), "unknown operation")
	testing.expect(t, !apply_step(&s, Action{op = "key", k = "w"}), "key outside the model")
	testing.expect(t, !apply_step(&s, Action{op = "key", k = ""}), "empty key")
	testing.expect(t, !apply_step(&s, Action{op = "blur", k = "h"}), "key on a non-key operation")
	testing.expect(t, !apply_step(&s, Action{op = "set_selection", na = 14}), "offset out of range")
	testing.expect(t, !apply_step(&s, Action{op = "insert", ins = []int{3}}), "scalar id out of range")
	testing.expect(t, !apply_step(&s, Action{op = "scroll_to", num = 5000}), "scroll out of range")

	// Valid actions run and report the engine's own results.
	testing.expect(t, apply_step(&s, Action{op = "key", k = "ctrl-r"}))
	testing.expect(t, s.con) // Normal mode consumes ctrl-r even with an empty history
	testing.expect(t, apply_step(&s, Action{op = "key", k = "i"}))
	testing.expect(t, apply_step(&s, Action{op = "key", k = "ctrl-r"}))
	testing.expect(t, !s.con) // Insert mode passes ctrl-r through
	testing.expect(t, apply_step(&s, Action{op = "enable", b = false}))
	testing.expect(t, apply_step(&s, Action{op = "key", k = "h"}))
	testing.expect(t, !s.con) // disabled
}
