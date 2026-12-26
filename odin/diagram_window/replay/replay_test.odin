#+build darwin
package main

import "core:mem"
import "core:testing"
import input "../../diagram_input"
import q "../../../vendor/raven/quint-odin"

// Scripted checks of the replay adapter itself, independent of any Quint trace: typed inputs
// drive the production lifecycle and host, and the actual snapshot is read back.

fresh :: proc(t: ^testing.T, s: ^State, editable := true) -> bool {
	ok := apply_init(s, Action{op = "init", b = editable})
	testing.expect(t, ok, "init")
	return ok
}

step :: proc(t: ^testing.T, s: ^State, a: Action, want_ok: bool) {
	testing.expect(t, apply_step(s, a), "action accepted by the adapter")
	testing.expect_value(t, s.ok, want_ok)
}

@(test)
test_valid_inputs_rejects_malformed :: proc(t: ^testing.T) {
	testing.expect(t, valid_inputs(Action{op = "edit", a = 1}))
	testing.expect(t, valid_inputs(Action{op = "busy"}))
	testing.expect(t, !valid_inputs(Action{op = "busy", b = true}), "unused flag must be reset")
	testing.expect(t, !valid_inputs(Action{op = "nope"}))
	testing.expect(t, !valid_inputs(Action{op = "edit", a = 2}), "range bound: H or V only")
	testing.expect(t, !valid_inputs(Action{op = "undo", a = 1}), "unused field must be reset")
	testing.expect(t, !valid_inputs(Action{op = "undo", b = true}), "unused flag must be reset")
	testing.expect(t, !valid_inputs(Action{op = "begin", a = 0}), "sequence starts at one")
	testing.expect(t, !valid_inputs(Action{op = "cancel", a = 2}), "slot bound")
	testing.expect(t, !valid_inputs(Action{op = "complete", a = 1, c = -1}), "incarnation bound")
	testing.expect(t, valid_inputs(Action{op = "complete", a = 1, c = 7, b = true}))
}

@(test)
test_busy_edit_wake_publication :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
	step(t, &s, Action{op = "reconcile", a = 1}, true)
	step(t, &s, Action{op = "edit", a = 0}, true)
	step(t, &s, Action{op = "begin", a = 2, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 1, b = true}, true)
	step(t, &s, Action{op = "reconcile", a = 2}, true)
	step(t, &s, Action{op = "edit", a = 1}, true)
	step(t, &s, Action{op = "begin", a = 3, b = true}, false) // both slots busy
	snap := snapshot(&s)
	testing.expect(t, snap.deferred)
	step(t, &s, Action{op = "complete", a = 0, c = 1, b = true}, true)
	step(t, &s, Action{op = "tick"}, true)
	snap = snapshot(&s)
	testing.expect_value(t, snap.wakes, 1)
	testing.expect(t, snap.req)
	step(t, &s, Action{op = "begin", a = 3, b = true}, true)
	testing.expect_value(t, snapshot(&s).slots[0].ser, 3)
}

@(test)
test_read_only_never_edits_or_saves :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s, false) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "edit", a = 0}, false)
	step(t, &s, Action{op = "undo"}, false)
	step(t, &s, Action{op = "save", a = 0}, false)
	snap := snapshot(&s)
	testing.expect_value(t, snap.gen, 1)
	testing.expect_value(t, snap.baseline, 1)
	testing.expect_value(t, snap.w, 0)
}

// Edits, history and overlay changes reach the session only through the production key hook,
// the real controller and the real presenter.
@(test)
test_controller_and_presenter_drive_the_actions :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)
	h := s.h

	step(t, &s, Action{op = "prepare", b = true}, true) // frame_build + presenter_assemble
	testing.expect(t, snapshot(&s).has_prep)
	testing.expect_value(t, snapshot(&s).pgen, 1)
	testing.expect(t, input.controller_revision(&h.ctrl) > 0)
	rev0 := input.controller_revision(&h.ctrl)
	step(t, &s, Action{op = "overlay"}, true) // Cmd+A: a real selection event
	testing.expect(t, input.controller_revision(&h.ctrl) > rev0, "the controller's overlay revision moved")
	step(t, &s, Action{op = "edit", a = 0}, true) // key H through host_key and the controller
	testing.expect_value(t, snapshot(&s).w, 1)
	step(t, &s, Action{op = "edit", a = 1}, true)
	testing.expect_value(t, snapshot(&s).w, 3)
	step(t, &s, Action{op = "undo"}, true) // Cmd+Z
	testing.expect_value(t, snapshot(&s).w, 1)
	step(t, &s, Action{op = "redo"}, true) // Cmd+Shift+Z
	testing.expect_value(t, snapshot(&s).w, 3)
	step(t, &s, Action{op = "redo"}, false) // nothing left to redo
	testing.expect(t, h.ctrl.bound && h.binding.session == &h.sess)
	// The prepared stamp is stale after the edits, so it must be published again.
	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, false)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
}

// A draw callback that finds the host busy retains the damage and one tick wakes it.
@(test)
test_busy_draw_retains_damage_and_tick_wakes :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "busy"}, true)
	snap := snapshot(&s)
	testing.expect(t, snap.deferred && !snap.req)
	testing.expect_value(t, snap.demand, 1)
	step(t, &s, Action{op = "edit", a = 0}, true) // coalesces: no second request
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
test_close_with_pending_work_drains_then_destroys :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
	step(t, &s, Action{op = "close"}, true)
	step(t, &s, Action{op = "edit", a = 0}, false)
	step(t, &s, Action{op = "drain"}, false) // the encoded frame is still unresolved
	step(t, &s, Action{op = "reconcile", a = 0}, true) // never committed: abandoned
	snap := snapshot(&s)
	testing.expect_value(t, snap.released, 1)
	step(t, &s, Action{op = "drain"}, true)
	step(t, &s, Action{op = "teardown"}, true)
	testing.expect_value(t, snapshot(&s).phase, 0)
	step(t, &s, Action{op = "init", b = true}, true)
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
	step(t, &s, Action{op = "edit", a = 0}, true)
	step(t, &s, Action{op = "complete", a = 0, c = 1, b = true}, true)
	snap := snapshot(&s)
	testing.expect_value(t, snap.ack, 1)
	testing.expect(t, snap.ack < snap.demand)
	step(t, &s, Action{op = "complete", a = 0, c = 1, b = true}, false) // duplicate
}

@(test)
test_save_and_undo_to_baseline_is_clean :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "edit", a = 0}, true)
	testing.expect(t, !snapshot(&s).clean)
	step(t, &s, Action{op = "save", a = 0}, true)
	snap := snapshot(&s)
	testing.expect(t, snap.clean)
	testing.expect_value(t, snap.baseline, 2)
	testing.expect_value(t, snap.bw, 1)
	step(t, &s, Action{op = "edit", a = 1}, true)
	step(t, &s, Action{op = "undo"}, true)
	testing.expect(t, snapshot(&s).clean)
	step(t, &s, Action{op = "save", a = 3}, true) // uncertain replacement
	step(t, &s, Action{op = "save", a = 0}, false) // saves are disabled
	testing.expect_value(t, snapshot(&s).baseline, 2)
}

// Out-of-order use is a malformed action, not a model rejection.
@(test)
test_reopen_requires_teardown :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	testing.expect(t, !apply_step(&s, Action{op = "init", b = true}), "init while live")
	testing.expect(t, !apply_step(&s, Action{op = "bogus"}), "unknown op")
}

// A deliberately corrupted expectation must fail on that step.
@(test)
test_corrupted_expectation_fails :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "edit", a = 0}, true)
	exp := Expected{action = Action{op = "edit", a = 0}, st = snapshot(&s), ok = true}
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

// Refuses the n-th allocation made through it and forwards everything else.
Deny :: struct {
	backing:  mem.Allocator,
	calls, n: int,
}

deny_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	d := (^Deny)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		d.calls += 1
		if d.calls == d.n {
			return nil, .Out_Of_Memory
		}
	}
	return d.backing.procedure(d.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// The fake and its two strings are refused in turn: no reader, nothing kept, then a retry.
@(test)
test_refused_fake_allocations_fail_init :: proc(t: ^testing.T) {
	s: State
	defer drop_host(&s)
	a := Action{op = "init", b = true}
	for n in 1 ..= 3 {
		d := Deny{backing = context.allocator, n = n}
		s.fake_allocator = {procedure = deny_proc, data = &d}
		testing.expectf(t, !apply_init(&s, a), "allocation %d was ignored", n)
		testing.expect(t, s.h == nil && s.fake == nil)
		s.fake_allocator = {}
		testing.expect(t, apply_init(&s, a), "retry")
		drop_host(&s)
	}
}
