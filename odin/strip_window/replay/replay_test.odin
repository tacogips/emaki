#+build darwin
package main

import "core:testing"
import q "../../../vendor/raven/quint-odin"

// Scripted checks of the replay adapter itself, independent of any Quint trace: typed inputs
// drive the production lifecycle and host, and the actual snapshot is read back. The last two
// tests are the mutation checks: a corrupted expectation, and a corrupted implementation
// state, must each fail the comparison on the very step they appear.

fresh :: proc(t: ^testing.T, s: ^State) -> bool {
	ok := apply_init(s, Action{op = "init"})
	testing.expect(t, ok, "init")
	return ok
}

step :: proc(t: ^testing.T, s: ^State, a: Action, want_ok: bool) {
	testing.expect(t, apply_step(s, a), "action accepted by the adapter")
	testing.expect_value(t, s.ok, want_ok)
}

@(test)
test_valid_inputs_rejects_malformed :: proc(t: ^testing.T) {
	testing.expect(t, valid_inputs(Action{op = "change", a = 2}))
	testing.expect(t, valid_inputs(Action{op = "busy"}))
	testing.expect(t, !valid_inputs(Action{op = "busy", b = true}), "unused flag must be reset")
	testing.expect(t, !valid_inputs(Action{op = "nope"}))
	testing.expect(t, !valid_inputs(Action{op = "change", a = 3}), "range bound")
	testing.expect(t, !valid_inputs(Action{op = "tick", a = 1}), "unused field must be reset")
	testing.expect(t, !valid_inputs(Action{op = "begin", a = 0}), "sequence starts at one")
	testing.expect(t, !valid_inputs(Action{op = "cancel", a = 2}), "slot bound")
	testing.expect(t, !valid_inputs(Action{op = "complete", a = 1, c = -1}), "incarnation bound")
	testing.expect(t, valid_inputs(Action{op = "complete", a = 1, c = 7, b = true}))
}

@(test)
test_wake_after_capacity_publication :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
	step(t, &s, Action{op = "reconcile", a = 1}, true)
	step(t, &s, Action{op = "change", a = 0}, true)
	step(t, &s, Action{op = "begin", a = 2, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 1, b = true}, true)
	step(t, &s, Action{op = "reconcile", a = 2}, true)
	step(t, &s, Action{op = "change", a = 2}, true)
	step(t, &s, Action{op = "begin", a = 3, b = true}, false) // both slots busy
	testing.expect(t, snapshot(&s).deferred)
	step(t, &s, Action{op = "complete", a = 0, c = 1, b = true}, true)
	step(t, &s, Action{op = "tick"}, true)
	snap := snapshot(&s)
	testing.expect_value(t, snap.wakes, 1)
	testing.expect(t, snap.req)
	step(t, &s, Action{op = "begin", a = 3, b = true}, true)
	testing.expect_value(t, snapshot(&s).slots[0].ser, 3)
}

@(test)
test_busy_draw_retains_damage_and_tick_wakes :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "busy"}, true) // the real nested-draw path
	snap := snapshot(&s)
	testing.expect(t, snap.deferred && !snap.req)
	testing.expect_value(t, snap.demand, 1)
	step(t, &s, Action{op = "change", a = 0}, false) // coalesces: no second request
	snap = snapshot(&s)
	testing.expect(t, snap.deferred && !snap.req)
	testing.expect_value(t, snap.demand, 2)
	step(t, &s, Action{op = "tick"}, true)
	snap = snapshot(&s)
	testing.expect(t, snap.req && !snap.deferred)
	testing.expect_value(t, snap.wakes, 1)
	step(t, &s, Action{op = "close"}, true)
	step(t, &s, Action{op = "busy"}, false) // a closing window retains nothing
	testing.expect(t, !snapshot(&s).deferred)
}

@(test)
test_resize_suspends_and_resumes :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "resize", b = false}, false)
	snap := snapshot(&s)
	testing.expect(t, snap.susp && !snap.req)
	step(t, &s, Action{op = "change", a = 0}, false)
	testing.expect(t, !snapshot(&s).req)
	step(t, &s, Action{op = "resize", b = true}, true)
	snap = snapshot(&s)
	testing.expect(t, !snap.susp && snap.req)
}

@(test)
test_close_with_pending_work_drains_then_destroys :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
	step(t, &s, Action{op = "close"}, true)
	step(t, &s, Action{op = "change", a = 0}, false)
	step(t, &s, Action{op = "drain"}, false) // the encoded frame is still unresolved
	step(t, &s, Action{op = "reconcile", a = 0}, true) // never committed: abandoned
	testing.expect_value(t, snapshot(&s).released, 1)
	step(t, &s, Action{op = "drain"}, true)
	step(t, &s, Action{op = "teardown"}, true)
	testing.expect_value(t, snapshot(&s).phase, 0)
	step(t, &s, Action{op = "init"}, true)
	testing.expect_value(t, snapshot(&s).phase, 1)
}

@(test)
test_stale_completion_ignored :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
	step(t, &s, Action{op = "reconcile", a = 1}, true)
	step(t, &s, Action{op = "complete", a = 0, c = 9, b = true}, false) // another incarnation
	testing.expect_value(t, snapshot(&s).created, 1)
	testing.expect_value(t, snapshot(&s).released, 0)
	step(t, &s, Action{op = "change", a = 1}, true)
	step(t, &s, Action{op = "complete", a = 0, c = 1, b = true}, true)
	snap := snapshot(&s)
	testing.expect_value(t, snap.ack, 1)
	testing.expect(t, snap.ack < snap.demand)
	step(t, &s, Action{op = "complete", a = 0, c = 1, b = true}, false) // duplicate
}

// Out-of-order use is a malformed action, not a model rejection.
@(test)
test_reopen_requires_teardown :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	testing.expect(t, !apply_step(&s, Action{op = "init"}), "init while live")
	testing.expect(t, !apply_step(&s, Action{op = "bogus"}), "unknown op")
}

// Mutation check 1: a deliberately corrupted expectation must fail on that step.
@(test)
test_corrupted_expectation_fails :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "change", a = 0}, false) // the first request is outstanding
	exp := Expected{action = Action{op = "change", a = 0}, st = snapshot(&s), ok = false}
	diffs := make([dynamic]q.Field_Diff, context.temp_allocator)
	testing.expect(t, compare(&s, exp, &diffs), "unmodified expectation matches")
	testing.expect_value(t, len(diffs), 0)

	exp.st.demand += 1
	clear(&diffs)
	testing.expect(t, !compare(&s, exp, &diffs), "a corrupted demand fails")
	testing.expect(t, len(diffs) >= 1)

	exp.st.demand -= 1
	exp.st.released += 1
	clear(&diffs)
	testing.expect(t, !compare(&s, exp, &diffs), "a corrupted release count fails")
}

// Mutation check 2: a corrupted implementation is detected against a correct expectation, by
// the field comparison and by the independent invariant.
@(test)
test_corrupted_implementation_fails :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
	exp := Expected{action = Action{op = "encode", a = 0, b = true}, st = snapshot(&s), ok = true}
	diffs := make([dynamic]q.Field_Diff, context.temp_allocator)
	testing.expect(t, compare(&s, exp, &diffs), "the real state matches")

	s.h.lc.created -= 1 // a lost release obligation
	clear(&diffs)
	testing.expect(t, !compare(&s, exp, &diffs), "a dropped obligation is detected")
	s.h.lc.created += 1

	s.h.lc.slots[1] = s.h.lc.slots[0] // a duplicated incarnation
	clear(&diffs)
	testing.expect(t, !compare(&s, exp, &diffs), "a duplicate incarnation is detected")
	s.h.lc.slots[1] = {}
}
