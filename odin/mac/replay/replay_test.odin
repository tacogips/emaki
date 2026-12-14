package main

import "core:testing"
import q "../../../vendor/raven/quint-odin"

// Scripted checks of the replay adapter itself, independent of any Quint trace: the typed
// inputs drive the production sync procedures and the actual snapshot is read back.

// The State owns objects that point at each other; it is initialized in place and never
// copied.
fresh :: proc(t: ^testing.T, s: ^State) -> bool {
	ok := apply_init(s, Action{op = "init"})
	testing.expect(t, ok, "init")
	return ok
}

step :: proc(t: ^testing.T, s: ^State, a: Action, want_ok: bool) {
	testing.expect(t, apply_step(s, a), "action accepted by the adapter")
	testing.expect_value(t, s.ok, want_ok)
}

text_of :: proc(s: ^State) -> []int {
	snap := snapshot(s, context.temp_allocator)
	return snap.text[:]
}

expect_ids :: proc(t: ^testing.T, got: []int, want: []int) {
	testing.expect_value(t, len(got), len(want))
	if len(got) == len(want) {
		for v, i in want {
			testing.expect_value(t, got[i], v)
		}
	}
}

@(test)
test_ids_roundtrip :: proc(t: ^testing.T) {
	ids := []int{0, 1, 2, 3}
	text, ok := text_from_ids(ids, true, context.allocator)
	defer delete(text)
	testing.expect(t, ok)
	testing.expect_value(t, len(text), 1 + 1 + 3 + 4)
	back := ids_from_text(text, context.temp_allocator)
	expect_ids(t, back[:], ids)
	_, lf_ok := text_from_ids([]int{1}, false, context.allocator)
	testing.expect(t, !lf_ok, "payloads without LF reject it")
	_, bad := text_from_ids([]int{4}, true, context.allocator)
	testing.expect(t, !bad)
}

@(test)
test_valid_inputs_rejects_malformed :: proc(t: ^testing.T) {
	testing.expect(t, valid_inputs(Action{op = "mark", pay = []int{2}}))
	testing.expect(t, !valid_inputs(Action{op = "nope"}))
	testing.expect(t, !valid_inputs(Action{op = "mark", rl = 18}), "range bound")
	testing.expect(t, !valid_inputs(Action{op = "undo", rl = 1}), "unused field must be reset")
	testing.expect(t, !valid_inputs(Action{op = "commit", rm = true, rl = 1}), "missing tag carries no range")
	testing.expect(t, !valid_inputs(Action{op = "select", pay = []int{0}}), "no payload for select")
	testing.expect(t, !valid_inputs(Action{op = "paste", pay = []int{0, 0, 0}}), "payload bound")
}

// Design example: replacing a supplementary scalar by a mark then a commit, then undo.
@(test)
test_mark_commit_undo_scenario :: proc(t: ^testing.T) {
	s: State
	ok := fresh(t, &s)
	if !ok {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "commit", rm = true, pay = []int{0, 3}}, true)
	step(t, &s, Action{op = "commit", rm = true, pay = []int{0}}, true) // a😀a
	expect_ids(t, text_of(&s), []int{0, 3, 0})
	step(t, &s, Action{op = "select", xa = 1, xh = 2}, true) // the emoji
	snap := snapshot(&s, context.temp_allocator)
	testing.expect_value(t, snap.su_lo, 1)
	testing.expect_value(t, snap.su_hi, 3) // two UTF-16 units

	step(t, &s, Action{op = "mark", rm = true, sm = true, pay = []int{2}}, true) // 猫
	snap = snapshot(&s, context.temp_allocator)
	testing.expect(t, snap.mk && snap.rbk)
	testing.expect_value(t, snap.mf, 1)
	testing.expect_value(t, snap.mt, 4)
	testing.expect_value(t, snap.mu_lo, 1)
	testing.expect_value(t, snap.mu_hi, 2)
	expect_ids(t, snap.text[:], []int{0, 2, 0})

	step(t, &s, Action{op = "commit", rm = true, pay = []int{0}}, true) // commit over the mark
	snap = snapshot(&s, context.temp_allocator)
	testing.expect(t, !snap.mk && !snap.rbk)
	expect_ids(t, snap.text[:], []int{0, 0, 0})

	step(t, &s, Action{op = "undo"}, true)
	snap = snapshot(&s, context.temp_allocator)
	expect_ids(t, snap.text[:], []int{0, 2, 0})
	testing.expect(t, !snap.mk, "undo leaves no mark")
	testing.expect(t, snap.pt_ok)
}

// A boundary inside a surrogate pair is a real rejection that changes nothing.
@(test)
test_split_surrogate_rejected :: proc(t: ^testing.T) {
	s: State
	ok := fresh(t, &s)
	if !ok {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "commit", rm = true, pay = []int{0, 3}}, true)
	before := snapshot(&s, context.temp_allocator)
	step(t, &s, Action{op = "mark", sm = true, rl = 2, rn = 0, pay = []int{2}}, false) // unit 2 is inside 😀
	after := snapshot(&s, context.temp_allocator)
	expect_ids(t, after.text[:], before.text[:])
	testing.expect_value(t, after.rev, before.rev)
	testing.expect(t, !after.mk && !after.rbk)
}

// Cancel across rows restores the original reversed selection, bytes and rows.
@(test)
test_cancel_across_rows :: proc(t: ^testing.T) {
	s: State
	ok := fresh(t, &s)
	if !ok {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "paste", pay = []int{0, 1}}, true) // "a\n"
	step(t, &s, Action{op = "paste", pay = []int{2, 0}}, true) // "a\n猫a"
	expect_ids(t, text_of(&s), []int{0, 1, 2, 0})
	step(t, &s, Action{op = "select", xa = 3, xh = 0}, true) // reversed, head on row 0, anchor on row 1
	pre := snapshot(&s, context.temp_allocator)
	testing.expect_value(t, pre.ls_lo, pre.ls_hi) // cross-row: collapsed at the head

	step(t, &s, Action{op = "mark", rm = true, sm = true, pay = []int{3}}, true) // joined projection
	mid := snapshot(&s, context.temp_allocator)
	testing.expect(t, mid.mk && mid.rbk)
	expect_ids(t, mid.text[:], []int{3, 0})
	testing.expect(t, mid.pt_ok)

	step(t, &s, Action{op = "cancel"}, true)
	post := snapshot(&s, context.temp_allocator)
	expect_ids(t, post.text[:], []int{0, 1, 2, 0})
	testing.expect_value(t, post.sa, pre.sa)
	testing.expect_value(t, post.sh, pre.sh)
	testing.expect(t, !post.mk && !post.rbk)
}

// A deliberately corrupted expectation must fail on that step.
@(test)
test_corrupted_expectation_fails :: proc(t: ^testing.T) {
	s: State
	ok := fresh(t, &s)
	if !ok {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "commit", rm = true, pay = []int{0}}, true)
	exp := expected_of(&s, Action{op = "commit", rm = true, pay = []int{0}})
	diffs := make([dynamic]q.Field_Diff, context.temp_allocator)
	testing.expect(t, compare(&s, exp, &diffs), "unmodified expectation matches")
	testing.expect_value(t, len(diffs), 0)

	exp.st.rev += 1
	clear(&diffs)
	testing.expect(t, !compare(&s, exp, &diffs), "a corrupted revision fails")
	testing.expect(t, len(diffs) >= 1)
}

// Out-of-order use is a malformed action, not a model rejection.
@(test)
test_unfocused_input_is_malformed :: proc(t: ^testing.T) {
	s: State
	ok := fresh(t, &s)
	if !ok {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "blur"}, true)
	testing.expect(t, !apply_step(&s, Action{op = "select"}), "input while unfocused")
	step(t, &s, Action{op = "focus"}, true)
	testing.expect(t, !apply_step(&s, Action{op = "focus"}), "focus while focused")
}

// Builds the Expected a perfect model would give for the current actual state, so a test
// can corrupt one field.
expected_of :: proc(s: ^State, a: Action) -> Expected {
	snap := snapshot(s, context.temp_allocator)
	conv :: proc(x: Snap) -> Exp_S {
		e: Exp_S
		e.text = x.text[:]
		e.sa, e.sh, e.mk, e.mf, e.mt = x.sa, x.sh, x.mk, x.mf, x.mt
		e.rbk, e.rbb, e.rbe, e.rbo, e.rba, e.rbh = x.rbk, x.rbb, x.rbe, x.rbo[:], x.rba, x.rbh
		e.pb, e.pl, e.ls_lo, e.ls_hi = x.pb, x.pl, x.ls_lo, x.ls_hi
		e.su_lo, e.su_hi, e.mu_lo, e.mu_hi = x.su_lo, x.su_hi, x.mu_lo, x.mu_hi
		e.done, e.undone = x.done[:], x.undone[:]
		e.rev, e.foc, e.cmds, e.status, e.lst = x.rev, x.foc, x.cmds, x.status, x.lst
		return e
	}
	// `pre` of the compared step is the snapshot taken before dispatch.
	return Expected{action = a, st = conv(snap), pre = conv(s.pre), ok = s.ok}
}
