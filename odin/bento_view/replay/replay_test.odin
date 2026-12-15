#+test
package main

import "core:testing"
import q "../../../vendor/raven/quint-odin"

// Scripted checks of the replay adapter, independent of any Quint trace: typed inputs drive
// the production view and the actual state is read back. Expected values are derived by hand
// from the rules in interaction/route.odin and the header of view.qnt, never from the
// implementation. The last test corrupts the implementation state and expects the comparison
// to notice.

fresh :: proc(t: ^testing.T, s: ^State, h: int) -> bool {
	a := Action{op = "init", init = St_E{rt = Rt_E{h = h}}}
	ok := apply_init(s, a)
	testing.expect(t, ok, "init accepted")
	return ok
}

act :: proc(t: ^testing.T, s: ^State, op: string, i: In_E = {}) -> bool {
	ok := apply_step(s, Action{op = op, inp = i})
	testing.expectf(t, ok, "action %s accepted by the adapter", op)
	return ok
}

expect_effs :: proc(t: ^testing.T, s: ^State, want: ..Eff_E) {
	testing.expect_value(t, s.effs.n, len(want))
	for w, i in want {
		if i < s.effs.n {
			testing.expect_value(t, s.effs.items[i], w)
		}
	}
}

snap_of :: proc(t: ^testing.T, s: ^State) -> St_E {
	clear_bad(&s.bad)
	r := snapshot(s)
	testing.expectf(t, len(s.bad) == 0, "observations are fixture targets and whole points: %v", s.bad[:])
	return r
}

// ---------------------------------------------------------------------------
// Input validation

@(test)
test_valid_inputs_accepts_and_rejects :: proc(t: ^testing.T) {
	testing.expect(t, valid_inputs(Action{op = "move", inp = In_E{tg = 8}}))
	testing.expect(t, valid_inputs(Action{op = "tab", inp = In_E{shift = true}}))
	testing.expect(t, valid_inputs(Action{op = "wheel", inp = In_E{dy = -5}}))
	testing.expect(t, valid_inputs(Action{op = "vis", inp = In_E{p = 3, vv = true}}))
	testing.expect(t, valid_inputs(Action{op = "encoded", inp = In_E{tgen = 1, seq = 2, foreign_owner = true}}))
	testing.expect(t, valid_inputs(Action{op = "close", inp = In_E{drained = true}}))

	testing.expect(t, !valid_inputs(Action{op = "nope"}), "unknown op")
	testing.expect(t, !valid_inputs(Action{}), "empty op literal")
	testing.expect(t, !valid_inputs(Action{op = "leave", inp = In_E{tg = 1}}), "unused target must be reset")
	testing.expect(t, !valid_inputs(Action{op = "move", inp = In_E{tg = 9}}), "target range")
	testing.expect(t, !valid_inputs(Action{op = "move", inp = In_E{tg = 1, shift = true}}), "unused shift must be reset")
	testing.expect(t, !valid_inputs(Action{op = "vis", inp = In_E{p = 0}}), "panel range")
	testing.expect(t, !valid_inputs(Action{op = "reserve", inp = In_E{tgen = 1}}), "unused token must be reset")
	testing.expect(t, !valid_inputs(Action{op = "complete", inp = In_E{ok = true, drained = true}}), "unused drained must be reset")
	testing.expect(t, !valid_inputs(Action{op = "wheel", inp = In_E{dy = MAX_ABS + 1}}), "dy range")
	testing.expect(t, !valid_init(Action{op = "init", init = St_E{rt = Rt_E{h = 500}}}), "init height")
	testing.expect(t, valid_init(Action{op = "init", init = St_E{rt = Rt_E{h = 300}}}))
}

// ---------------------------------------------------------------------------
// Fixture agreement: the numbers view.qnt assumes about the real layout.

@(test)
test_fixture_matches_model_header :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	cases := [3][2]int{{600, 0}, {300, 48}, {200, 148}}
	for c in cases {
		if !fresh(t, &s, c[0]) {
			return
		}
		got := snap_of(t, &s)
		testing.expect_value(t, got.rt.maxs, c[1])
		testing.expect_value(t, got.rt.h, c[0])
		testing.expect_value(t, got.rt.vis, [3]bool{true, true, true})
		testing.expect_value(t, got.rt.foc, -1)
		testing.expect_value(t, got.rt.cap, 0)
	}
}

// ---------------------------------------------------------------------------
// Capture

@(test)
test_pointer_drag_cancel_outside :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	if !fresh(t, &s, 600) {
		return
	}
	act(t, &s, "down", In_E{tg = 0})
	expect_effs(t, &s, Eff_E{5, 1, 0})
	testing.expect(t, s.cons)
	got := snap_of(t, &s)
	testing.expect_value(t, got.rt.cap, 2)
	testing.expect_value(t, got.rt.ckey, 0)
	testing.expect_value(t, got.rt.cdrag, 1)
	testing.expect_value(t, got.rt.foc, 0)

	act(t, &s, "up", In_E{tg = 8})
	expect_effs(t, &s, Eff_E{7, 1, 2}) // Released_Outside, pointer
	got = snap_of(t, &s)
	testing.expect_value(t, got.rt.cap, 0)
	testing.expect_value(t, got.rt.cdrag, 0)
}

@(test)
test_armed_press_activates_on_matching_release :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	if !fresh(t, &s, 600) {
		return
	}
	act(t, &s, "down", In_E{tg = 2})
	expect_effs(t, &s)
	testing.expect_value(t, snap_of(t, &s).rt.cap, 1)
	act(t, &s, "up", In_E{tg = 2})
	expect_effs(t, &s, Eff_E{1, 1, 1})
	testing.expect_value(t, snap_of(t, &s).rt.cap, 0)

	// A release elsewhere does not activate.
	act(t, &s, "down", In_E{tg = 1})
	act(t, &s, "up", In_E{tg = 5})
	expect_effs(t, &s)
	// The hide action reports the panel and leaves hiding to the host.
	act(t, &s, "down", In_E{tg = 5})
	act(t, &s, "up", In_E{tg = 5})
	expect_effs(t, &s, Eff_E{4, 2, 0})
	testing.expect_value(t, snap_of(t, &s).rt.vis, [3]bool{true, true, true})
}

@(test)
test_disabled_press_is_absorbed :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	if !fresh(t, &s, 600) {
		return
	}
	act(t, &s, "down", In_E{tg = 3})
	expect_effs(t, &s)
	testing.expect(t, s.cons)
	got := snap_of(t, &s)
	testing.expect_value(t, got.rt.cap, 0)
	testing.expect_value(t, got.rt.foc, -1)
	act(t, &s, "up", In_E{tg = 3})
	testing.expect(t, !s.cons)
}

// ---------------------------------------------------------------------------
// Keyboard and visibility

@(test)
test_keyboard_drag_and_escape :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	if !fresh(t, &s, 600) {
		return
	}
	act(t, &s, "tab")
	testing.expect_value(t, snap_of(t, &s).rt.foc, 0)
	act(t, &s, "space")
	expect_effs(t, &s, Eff_E{5, 1, 1})
	act(t, &s, "tab") // blocked during a drag
	testing.expect_value(t, snap_of(t, &s).rt.foc, 0)
	act(t, &s, "esc")
	expect_effs(t, &s, Eff_E{7, 1, 11}) // Escape, keyboard
	testing.expect_value(t, snap_of(t, &s).rt.cap, 0)
}

@(test)
test_focus_repair_after_hide :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	if !fresh(t, &s, 600) {
		return
	}
	act(t, &s, "tab")
	act(t, &s, "tab")
	act(t, &s, "tab")
	testing.expect_value(t, snap_of(t, &s).rt.foc, 2)
	act(t, &s, "vis", In_E{p = 1, vv = false})
	got := snap_of(t, &s)
	testing.expect_value(t, got.rt.vis, [3]bool{false, true, true})
	testing.expect_value(t, got.rt.foc, 4) // the next surviving key of the old order
}

// ---------------------------------------------------------------------------
// Scroll

@(test)
test_wheel_clamps :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	if !fresh(t, &s, 200) {
		return
	}
	act(t, &s, "wheel", In_E{dy = -5})
	testing.expect_value(t, snap_of(t, &s).rt.off, 5)
	act(t, &s, "wheel", In_E{dy = -1000})
	testing.expect_value(t, snap_of(t, &s).rt.off, 148)
	act(t, &s, "wheel", In_E{dy = 1000})
	testing.expect_value(t, snap_of(t, &s).rt.off, 0)
}

// ---------------------------------------------------------------------------
// Lifetime

@(test)
test_lifetime_stale_and_foreign_tokens :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	if !fresh(t, &s, 600) {
		return
	}
	act(t, &s, "staged", In_E{tgen = 1})
	testing.expect_value(t, s.stat, 1) // nothing outstanding: Stale
	act(t, &s, "reserve")
	testing.expect_value(t, s.stat, 0)
	act(t, &s, "reserve")
	testing.expect_value(t, s.stat, 4) // Busy
	act(t, &s, "staged", In_E{tgen = 1, foreign_owner = true})
	testing.expect_value(t, s.stat, 2) // Wrong_Owner
	act(t, &s, "staged", In_E{tgen = 1})
	testing.expect_value(t, s.stat, 0)
	act(t, &s, "encoded", In_E{tgen = 1, seq = 0})
	testing.expect_value(t, s.stat, 8) // Bad_Argument
	act(t, &s, "encoded", In_E{tgen = 1, seq = 2})
	act(t, &s, "reconcile", In_E{sub = 5})
	testing.expect_value(t, s.stat, 7) // Protocol: faulted
	got := snap_of(t, &s)
	testing.expect_value(t, got.lf.phase, 5)
	testing.expect_value(t, got.lf.faults, 1)
	act(t, &s, "close", In_E{drained = false})
	testing.expect_value(t, snap_of(t, &s).lf.phase, 5)
	act(t, &s, "close", In_E{drained = true})
	got = snap_of(t, &s)
	testing.expect_value(t, got.lf.phase, 0)
	testing.expect_value(t, got.lf.reason, 7)
	act(t, &s, "reserve")
	testing.expect_value(t, s.stat, 5) // Closed
}

// ---------------------------------------------------------------------------
// The comparison notices corrupted implementation state

@(test)
test_compare_detects_corruption :: proc(t: ^testing.T) {
	s: State
	defer cleanup(&s)
	if !fresh(t, &s, 600) {
		return
	}
	want := snap_of(t, &s)
	e := Expected {
		action = Action{op = "init"},
		st     = want,
		pre    = want,
	}
	diffs := make([dynamic]q.Field_Diff, context.temp_allocator)
	testing.expect(t, compare(&s, e, &diffs), "an untouched fixture agrees with its own snapshot")

	s.life.gen += 1 // no matching acquisition: acquired - retired accounting breaks
	clear(&diffs)
	testing.expect(t, !compare(&s, e, &diffs), "a corrupted generation must be reported")
	testing.expect(t, len(diffs) > 0)

	s.life.gen -= 1
	bi_off := s.view.scroll
	s.view.scroll = 3 // a scroll beyond max 0 is outside the clamp
	clear(&diffs)
	testing.expect(t, !compare(&s, e, &diffs), "an out-of-range scroll must be reported")
	s.view.scroll = bi_off
}
