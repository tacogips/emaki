package main

// Driver self-tests: the replay must reject malformed or unknown inputs and must
// fail at the step whose expectation is corrupted. Run:
//   odin test odin/editor/style_replay -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -vet-packages:main -out:"$(raven home --create)/style-replay-test"

import "core:testing"
import q "../../../vendor/raven/quint-odin"

style_exp_from_snap :: proc(sn: ^Snap) -> Exp_S {
	return Exp_S {
		text = sn.text[:],
		sa = sn.sa,
		sh = sn.sh,
		base = sn.base[:],
		dirty = sn.dirty,
		ro = sn.ro,
		done = sn.done[:],
		undone = sn.undone[:],
		rev = sn.rev,
		lang = sn.lang,
		marks = sn.marks[:],
		fmts = sn.fmts[:],
		drev = sn.drev,
		tkind = sn.tkind,
		toldr = sn.toldr,
		tnewr = sn.tnewr,
		tfirst = sn.tfirst,
		tlast = sn.tlast,
		tdelta = sn.tdelta,
		tk = sn.tk[:],
		tf = sn.tf,
	}
}

style_expected_of :: proc(s: ^State, a: Action) -> (e: Expected, actual: Snap) {
	actual = snapshot(&s.e, &s.req, context.allocator)
	e = Expected {
		action = a,
		st     = style_exp_from_snap(&actual),
		pre    = style_exp_from_snap(&s.pre),
		ok     = s.ok,
	}
	return
}

@(test)
style_replay_unknown_and_invalid_inputs_are_rejected :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	testing.expect(t, !apply_step(&s, Action{op = "set_language"}), "a step before init must fail")
	testing.expect(t, !apply_init(&s, Action{op = "replace"}), "init must carry the init op")
	testing.expect(t, !apply_init(&s, Action{op = "init", lg = 7}), "unknown language")
	testing.expect(t, !apply_init(&s, Action{op = "init", cnt = 1}), "init inputs must be canonical")
	testing.expect(t, apply_init(&s, Action{op = "init", lg = 1}))
	testing.expect(t, !apply_step(&s, Action{op = "frobnicate"}), "unknown op")
	testing.expect(t, !apply_step(&s, Action{op = "request", rf = 9}), "range outside the domain")
	testing.expect(t, !apply_step(&s, Action{op = "set_doc", ins = []int{0, 9}}), "unknown scalar id")
	testing.expect(t, !apply_step(&s, Action{op = "set_marks", k = 2}), "unknown owner")
}

@(test)
style_replay_corrupted_expectation_fails_at_its_step :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	testing.expect(t, apply_init(&s, Action{op = "init", lg = 1}))

	load := Action {
		op  = "set_doc",
		ins = []int{3, 4, 0, 1, 0},
	}
	testing.expect(t, apply_step(&s, load))
	marks := Action {
		op  = "set_marks",
		k   = 1,
		f   = 1,
		t   = 3,
		w   = true,
		cnt = 2,
	}
	testing.expect(t, apply_step(&s, marks))
	req := Action {
		op = "request",
		rf = 0,
		rt = 2,
	}
	testing.expect(t, apply_step(&s, req))

	exp, actual := style_expected_of(&s, req)
	defer snap_destroy(&actual)
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	testing.expect(t, compare(&s, exp, &diffs), "an honest expectation must match")
	testing.expect_value(t, len(actual.tk), 2)
	testing.expect_value(t, actual.drev, 1)
	testing.expect_value(t, len(actual.marks), 1)

	// Corrupt one modeled observable at a time; each must be reported.
	clear(&diffs)
	bad := exp
	bad.st.drev = 2
	testing.expect(t, !compare(&s, bad, &diffs))
	testing.expect(t, len(diffs) > 0)

	clear(&diffs)
	bad = exp
	bad.st.tkind = 1
	testing.expect(t, !compare(&s, bad, &diffs))

	clear(&diffs)
	bad = exp
	bad.st.lang = 0
	testing.expect(t, !compare(&s, bad, &diffs))

	clear(&diffs)
	bad = exp
	bad.ok = !exp.ok
	testing.expect(t, !compare(&s, bad, &diffs))
}
