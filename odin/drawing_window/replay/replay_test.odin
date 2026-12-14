#+build darwin
package main

import "core:testing"
import q "../../../vendor/raven/quint-odin"

// Scripted checks of the replay adapter itself, independent of any Quint trace: typed inputs
// drive the production hooks and lifecycle, and the actual snapshot is read back. The
// expected numbers are the ones the model's named witnesses assert, so a disagreement between
// the model and the host shows up here with a precise name.

fresh :: proc(t: ^testing.T, s: ^State, editable := true, lim := 0) -> bool {
	ok := apply_init(s, Action{op = "init", a = lim, b = editable})
	testing.expect(t, ok, "init")
	return ok
}

step :: proc(t: ^testing.T, s: ^State, a: Action, want_ok: bool) {
	testing.expect(t, apply_step(s, a), "action accepted by the adapter")
	testing.expect_value(t, s.ok, want_ok)
}

@(test)
test_valid_inputs_rejects_malformed :: proc(t: ^testing.T) {
	testing.expect(t, valid_inputs(Action{op = "stroke", a = 1}))
	testing.expect(t, valid_inputs(Action{op = "busy"}))
	testing.expect(t, !valid_inputs(Action{op = "busy", b = true}), "unused flag must be reset")
	testing.expect(t, !valid_inputs(Action{op = "nope"}))
	testing.expect(t, !valid_inputs(Action{op = "stroke", a = 2}), "range bound: commit or cancel")
	testing.expect(t, !valid_inputs(Action{op = "undo", a = 1}), "unused field must be reset")
	testing.expect(t, !valid_inputs(Action{op = "undo", b = true}), "unused flag must be reset")
	testing.expect(t, !valid_inputs(Action{op = "begin", a = 0}), "sequence starts at one")
	testing.expect(t, !valid_inputs(Action{op = "cancel", a = 2}), "slot bound")
	testing.expect(t, !valid_inputs(Action{op = "complete", a = 1, c = -1}), "incarnation bound")
	testing.expect(t, valid_inputs(Action{op = "complete", a = 1, c = 7, b = true}))
	testing.expect(t, valid_inputs(Action{op = "close", b = true}))
	testing.expect(t, !valid_inputs(Action{op = "init", a = 2}), "limit selector bound")
}

@(test)
test_init_matches_the_model_state :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)
	e := snapshot(&s)
	testing.expect_value(t, e.phase, 1)
	testing.expect_value(t, e.gen, 1)
	testing.expect_value(t, e.dsc, 1)
	testing.expect_value(t, e.demand, 1)
	testing.expect(t, e.req && e.clean && e.vl && e.editable)
	testing.expect_value(t, e.w, 0)
	testing.expect_value(t, e.bw, 0)
	testing.expect_value(t, e.cam, 0)
	testing.expect_value(t, e.lim, MODEL_BIG)
	testing.expect_value(t, e.baseline, 1)
}

@(test)
test_stroke_commit_undo_redo_counts :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)
	step(t, &s, Action{op = "stroke", a = 0}, true)
	e := snapshot(&s)
	testing.expect_value(t, e.w, 1)
	testing.expect_value(t, e.gen, 2)
	testing.expect_value(t, e.demand, 4)
	testing.expect_value(t, e.dsc, 4)
	testing.expect(t, !e.clean)
	testing.expect_value(t, e.undo_len, 1)
	step(t, &s, Action{op = "undo"}, true)
	e = snapshot(&s)
	testing.expect_value(t, e.w, 0)
	testing.expect_value(t, e.gen, 3)
	testing.expect(t, e.clean)
	testing.expect_value(t, e.redo_len, 1)
	step(t, &s, Action{op = "redo"}, true)
	e = snapshot(&s)
	testing.expect_value(t, e.w, 1)
	testing.expect_value(t, e.gen, 4)
	step(t, &s, Action{op = "stroke", a = 1}, true)
	e = snapshot(&s)
	testing.expect_value(t, e.w, 1)
	testing.expect_value(t, e.gen, 4)
	testing.expect_value(t, e.demand, 9)
}

@(test)
test_read_only_navigates_but_never_edits_or_saves :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s, false) {return}
	defer cleanup(&s)
	step(t, &s, Action{op = "zoom"}, true)
	e := snapshot(&s)
	testing.expect_value(t, e.cam, 1)
	testing.expect(t, e.clean)
	testing.expect_value(t, e.gen, 1)
	testing.expect_value(t, e.dsc, 4)
	step(t, &s, Action{op = "stroke", a = 0}, false)
	testing.expect_value(t, snapshot(&s).w, 0)
	step(t, &s, Action{op = "save", a = 0}, false)
	testing.expect_value(t, snapshot(&s).baseline, 1)
	step(t, &s, Action{op = "zoom"}, true)
	testing.expect_value(t, snapshot(&s).cam, 0)
}

@(test)
test_verified_save_moves_the_baseline_and_camera_is_persistent :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)
	step(t, &s, Action{op = "stroke", a = 0}, true)
	step(t, &s, Action{op = "save", a = 1}, true) // conflict: baseline unchanged
	e := snapshot(&s)
	testing.expect(t, !e.clean)
	testing.expect_value(t, e.baseline, 1)
	testing.expect_value(t, e.bw, 0)
	step(t, &s, Action{op = "save", a = 0}, true)
	e = snapshot(&s)
	testing.expect(t, e.clean)
	testing.expect_value(t, e.baseline, 2)
	testing.expect_value(t, e.bw, 1)
	step(t, &s, Action{op = "zoom"}, true)
	e = snapshot(&s)
	testing.expect_value(t, e.cam, 1)
	testing.expect(t, !e.clean, "a camera change is a persistent change")
	step(t, &s, Action{op = "zoom"}, true)
	testing.expect(t, snapshot(&s).clean)
}

@(test)
test_dirty_close_vetoes_until_discard :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)
	step(t, &s, Action{op = "stroke", a = 0}, true)
	step(t, &s, Action{op = "close", b = false}, false)
	e := snapshot(&s)
	testing.expect_value(t, e.phase, 1)
	testing.expect_value(t, e.vetoes, 1)
	step(t, &s, Action{op = "close", b = true}, true)
	e = snapshot(&s)
	testing.expect_value(t, e.phase, 2)
	testing.expect(t, e.discard)
}

@(test)
test_resize_samples_never_repeat :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)
	for i in 0 ..< 4 {
		step(t, &s, Action{op = "resize", b = true}, true)
		testing.expect_value(t, snapshot(&s).dsc, 2 + i)
	}
	step(t, &s, Action{op = "resize", b = false}, false)
	e := snapshot(&s)
	testing.expect(t, !e.vl && e.susp)
	step(t, &s, Action{op = "resize", b = false}, false)
	testing.expect_value(t, snapshot(&s).dsc, 7)
	// Without a drawable layout the pointer is ignored: a stroke changes nothing.
	step(t, &s, Action{op = "stroke", a = 0}, false)
	testing.expect_value(t, snapshot(&s).w, 0)
}

@(test)
test_counter_overflow_fails_before_publishing :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s, true, 1) {return}
	defer cleanup(&s)
	testing.expect_value(t, snapshot(&s).lim, SMALL_LIMIT)
	for _ in 0 ..< 5 {
		step(t, &s, Action{op = "resize", b = true}, true)
	}
	e := snapshot(&s)
	testing.expect_value(t, e.dsc, 6)
	testing.expect_value(t, e.demand, 6)
	step(t, &s, Action{op = "resize", b = true}, false)
	e = snapshot(&s)
	testing.expect(t, e.failed)
	testing.expect_value(t, e.phase, 2)
	testing.expect_value(t, e.dsc, 6)
	testing.expect_value(t, e.demand, 6)
}

@(test)
test_busy_wake_publication :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)
	step(t, &s, Action{op = "busy"}, true)
	e := snapshot(&s)
	testing.expect(t, e.deferred && !e.req)
	step(t, &s, Action{op = "busy"}, true)
	step(t, &s, Action{op = "tick"}, true)
	e = snapshot(&s)
	testing.expect_value(t, e.wakes, 1)
	testing.expect(t, e.req && !e.deferred)
	step(t, &s, Action{op = "tick"}, false)
}

@(test)
test_slot_publication_and_reverse_completion :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)
	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
	step(t, &s, Action{op = "reconcile", a = 1}, true)
	step(t, &s, Action{op = "stroke", a = 0}, true)
	step(t, &s, Action{op = "begin", a = 2, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 1, b = true}, true)
	step(t, &s, Action{op = "reconcile", a = 2}, true)
	step(t, &s, Action{op = "complete", a = 1, c = 2, b = true}, true)
	testing.expect_value(t, snapshot(&s).ack, 4)
	step(t, &s, Action{op = "complete", a = 0, c = 1, b = true}, true)
	e := snapshot(&s)
	testing.expect_value(t, e.ack, 4)
	testing.expect_value(t, e.created, e.released)
}

@(test)
test_stale_incarnation_is_ignored :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)
	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
	step(t, &s, Action{op = "reconcile", a = 1}, true)
	step(t, &s, Action{op = "complete", a = 0, c = 1, b = true}, true)
	step(t, &s, Action{op = "begin", a = 2, b = true}, true)
	step(t, &s, Action{op = "complete", a = 0, c = 1, b = true}, false)
	testing.expect_value(t, snapshot(&s).slots[0].ss, 1)
}

@(test)
test_rejected_actions_leave_state_unchanged :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)
	empty := snapshot(&s)
	step(t, &s, Action{op = "undo"}, true)
	step(t, &s, Action{op = "redo"}, true)
	before := snapshot(&s)
	testing.expect(t, before.gen == empty.gen && before.demand == empty.demand + 2 && before.dsc == empty.dsc + 2)
	step(t, &s, Action{op = "encode", a = 0, b = true}, false) // no reserved slot
	step(t, &s, Action{op = "teardown"}, false) // still live
	after := snapshot(&s)
	testing.expect(t, before == after || (before.gen == after.gen && before.demand == after.demand && before.dsc == after.dsc))
}

// Tamper detection: the comparison reports a difference for each class of divergence.
@(test)
test_compare_detects_tampering :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)
	step(t, &s, Action{op = "stroke", a = 0}, true)
	good := Expected {
		action = Action{op = "stroke", a = 0},
		st     = snapshot(&s),
		ok     = true,
	}
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	testing.expect(t, compare(&s, good, &diffs), "the true state compares equal")
	clear(&diffs)

	tampered := good
	tampered.st.gen += 1
	testing.expect(t, !compare(&s, tampered, &diffs), "a wrong generation is detected")
	clear(&diffs)
	tampered = good
	tampered.st.clean = !tampered.st.clean
	testing.expect(t, !compare(&s, tampered, &diffs), "a wrong dirty flag is detected")
	clear(&diffs)
	tampered = good
	tampered.st.w += 1
	testing.expect(t, !compare(&s, tampered, &diffs), "a wrong shape count is detected")
	clear(&diffs)
	tampered = good
	tampered.ok = false
	testing.expect(t, !compare(&s, tampered, &diffs), "a wrong result is detected")
	clear(&diffs)
	tampered = good
	tampered.st.slots[1].inc += 1
	testing.expect(t, !compare(&s, tampered, &diffs), "a wrong slot is detected")
	clear(&diffs)
	tampered = good
	tampered.st.discard = true
	testing.expect(t, !compare(&s, tampered, &diffs), "a wrong discard flag is detected")
	clear(&diffs)
	// The lifecycle's own invariant is checked on the real state: breaking it is reported.
	s.h.lc.created += 1
	testing.expect(t, !compare(&s, good, &diffs), "a broken invariant is detected")
	s.h.lc.created -= 1
}
