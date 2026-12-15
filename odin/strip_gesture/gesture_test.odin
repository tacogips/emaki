#+test
package emaki_strip_gesture

import "core:math"
import "core:mem"
import "core:testing"

// Port of gesture/machine/tests.rs plus ring, numeric-edge, robustness and
// allocation tests.

nan32 :: proc() -> f32 {
	return transmute(f32)u32(0x7fc00000)
}

inf32 :: proc() -> f32 {
	return transmute(f32)u32(0x7f800000)
}

right_trigger :: proc() -> Pan_Trigger {
	return Pan_Trigger{button = .Right}
}

axis_at :: proc(cam: f32) -> Pan_Axis {
	return Pan_Axis{cam_now = cam, scale = 1, max = 1200}
}

new_drag :: proc(threshold: f32 = 4) -> Drag_Pan {
	d: Drag_Pan
	drag_init(&d, threshold)
	return d
}

expect_out :: proc(t: ^testing.T, got: Outcome, kind: Outcome_Kind, value: f32 = 0, loc := #caller_location) {
	testing.expect_value(t, got.kind, kind, loc = loc)
	testing.expect_value(t, got.value, value, loc = loc)
}

do_begin :: proc(t: ^testing.T, d: ^Drag_Pan, p: Pos, loc := #caller_location) {
	expect_out(t, begin(d, right_trigger(), p), .Claim, loc = loc)
}

rel_right :: proc(d: ^Drag_Pan, p: Pos, tm: f32, a: Pan_Axis, mode: Pan_Release, out_of_strip: bool) -> Outcome {
	return release(d, Pan_Button.Right, p, tm, a, mode, out_of_strip, true)
}

panning_at :: proc(t: ^testing.T, cam, x: f32) -> Drag_Pan {
	d := new_drag()
	do_begin(t, &d, {0, 0})
	expect_out(t, move_to(&d, {x, 0}, 0, axis_at(cam)), .Set_Visual, cam - x)
	return d
}

@(test)
test_natural_sign :: proc(t: ^testing.T) {
	for c in ([2][2]f32{{-100, 600}, {100, 400}}) {
		d := new_drag()
		do_begin(t, &d, {0, 0})
		expect_out(t, move_to(&d, {c[0], 0}, 0, axis_at(500)), .Set_Visual, c[1])
	}
}

@(test)
test_threshold_and_release_only_displacement :: proc(t: ^testing.T) {
	d := new_drag()
	do_begin(t, &d, {0, 0})
	expect_out(t, move_to(&d, {3.9, 0}, 0, axis_at(200)), .None)
	expect_out(t, rel_right(&d, {3.9, 0}, 0.1, axis_at(200), .Free, false), .Replay_Click)
	testing.expect_value(t, drag_phase(&d), Phase.Idle)
	do_begin(t, &d, {0, 0})
	expect_out(t, move_to(&d, {4, 0}, 0, axis_at(200)), .Set_Visual, 196)
	testing.expect_value(t, drag_phase(&d), Phase.Panning)

	Case :: struct {
		x:    f32,
		kind: Outcome_Kind,
		v:    f32,
	}
	for c in ([3]Case{{3.9, .Replay_Click, 0}, {4, .Settle, 196}, {6, .Settle, 194}}) {
		p := new_drag()
		do_begin(t, &p, {0, 0})
		expect_out(t, rel_right(&p, {c.x, 0}, 0, axis_at(200), .Free, false), c.kind, c.v)
	}
	p := new_drag()
	do_begin(t, &p, {0, 0})
	expect_out(t, rel_right(&p, {4, 0}, 0, axis_at(200), .Snap_To_Column, false), .Commit_Snap, 196)
	// Vertical displacement counts toward the threshold.
	do_begin(t, &p, {100, 100})
	expect_out(t, move_to(&p, {102, 100}, 0, axis_at(200)), .None)
	expect_out(t, rel_right(&p, {110, 100}, 0.1, axis_at(200), .Free, false), .Settle, 190)
	do_begin(t, &p, {0, 0})
	expect_out(t, rel_right(&p, {100, 0}, 0, axis_at(200), .Free, true), .None)
	testing.expect_value(t, drag_phase(&p), Phase.Idle)
	do_begin(t, &p, {0, 0})
	expect_out(t, release(&p, Pan_Button.Right, {0, 0}, 0, axis_at(0), .Free, false, false), .Drop_Click)
}

@(test)
test_threshold_edges :: proc(t: ^testing.T) {
	// 3-4-5 equality crosses at exactly the threshold; one below does not.
	d := new_drag(5)
	do_begin(t, &d, {0, 0})
	expect_out(t, move_to(&d, {3, 4}, 0, axis_at(100)), .Set_Visual, 97)
	e := new_drag(5.5)
	do_begin(t, &e, {0, 0})
	expect_out(t, move_to(&e, {3, 4}, 0, axis_at(100)), .None)
	// Zero threshold crosses at the first move, even with no displacement.
	z := new_drag(0)
	do_begin(t, &z, {7, 7})
	expect_out(t, move_to(&z, {7, 7}, 0, axis_at(10)), .Set_Visual, 10)
	// Crossing and then returning to the press never replays.
	c := new_drag()
	do_begin(t, &c, {0, 0})
	expect_out(t, move_to(&c, {-10, 0}, 0, axis_at(50)), .Set_Visual, 60)
	expect_out(t, move_to(&c, {0, 0}, 0.01, axis_at(50)), .Set_Visual, 50)
	expect_out(t, rel_right(&c, {0, 0}, 0.5, axis_at(50), .Free, false), .Settle, 50)
	// Threshold normalization.
	n := new_drag(-3)
	testing.expect_value(t, n.threshold, f32(0))
	n = new_drag(nan32())
	testing.expect_value(t, n.threshold, f32(4))
	n = new_drag(inf32())
	testing.expect_value(t, n.threshold, f32(4))
}

@(test)
test_trigger_matching :: proc(t: ^testing.T) {
	right := right_trigger()
	alt_left := Pan_Trigger{.Left, {alt = true}}
	triggers := [2]Pan_Trigger{right, alt_left}
	m, ok := match_trigger(triggers[:], Pan_Button.Right, {})
	testing.expect(t, ok && m == right)
	m, ok = match_trigger(triggers[:], Pan_Button.Left, alt_left.modifiers)
	testing.expect(t, ok && m == alt_left)
	_, ok = match_trigger(triggers[:], Pan_Button.Left, {})
	testing.expect(t, !ok)
	_, ok = match_trigger(triggers[:], Pan_Button.Right, {platform = true})
	testing.expect(t, !ok)
	_, ok = match_trigger(triggers[:], Pan_Button.Left, {alt = true, shift = true})
	testing.expect(t, !ok)
	_, ok = match_trigger(nil, Pan_Button.Right, {})
	testing.expect(t, !ok)
	_, ok = match_trigger(triggers[:], nil, {})
	testing.expect(t, !ok)
	for b in ([2]Pan_Button{.Middle, .Left}) {
		one := [1]Pan_Trigger{{button = b}}
		m, ok = match_trigger(one[:], b, {})
		testing.expect(t, ok && m == one[0])
	}
	// Every modifier bit is significant.
	for bits in 0 ..< 16 {
		mods := Pan_Modifiers{bits & 1 != 0, bits & 2 != 0, bits & 4 != 0, bits & 8 != 0}
		one := [1]Pan_Trigger{{button = .Middle, modifiers = mods}}
		for other in 0 ..< 16 {
			om := Pan_Modifiers{other & 1 != 0, other & 2 != 0, other & 4 != 0, other & 8 != 0}
			_, hit := match_trigger(one[:], Pan_Button.Middle, om)
			testing.expect_value(t, hit, bits == other)
		}
	}
	// First match wins.
	dup := [2]Pan_Trigger{{.Right, {}}, {.Right, {}}}
	_, hit := match_trigger(dup[:], Pan_Button.Right, {})
	testing.expect(t, hit)
}

@(test)
test_clamp_and_immediate_reverse :: proc(t: ^testing.T) {
	d := new_drag()
	do_begin(t, &d, {0, 0})
	expect_out(t, move_to(&d, {600, 0}, 0, axis_at(500)), .Set_Visual, 0)
	expect_out(t, move_to(&d, {601, 0}, 0.01, axis_at(500)), .Set_Visual, 0)
	expect_out(t, move_to(&d, {600, 0}, 0.02, axis_at(500)), .Set_Visual, 1)
	e := new_drag()
	do_begin(t, &e, {0, 0})
	expect_out(t, move_to(&e, {-800, 0}, 0, axis_at(500)), .Set_Visual, 1200)
	expect_out(t, move_to(&e, {-799, 0}, 0.01, axis_at(500)), .Set_Visual, 1199)
}

@(test)
test_continuous_tracking :: proc(t: ^testing.T) {
	small := new_drag()
	large := new_drag()
	do_begin(t, &small, {0, 0})
	do_begin(t, &large, {0, 0})
	res: Outcome
	for i in 1 ..= 40 {
		res = move_to(&small, {-f32(i) * 0.25, 0}, f32(i) * 0.01, axis_at(123))
	}
	big := move_to(&large, {-10, 0}, 0.4, axis_at(123))
	testing.expect_value(t, res, big)
	expect_out(t, res, .Set_Visual, 133)
}

@(test)
test_free_glide_settles_once_and_bounds :: proc(t: ^testing.T) {
	g := Glide{200, 100, 0, 1200}
	rest, ok := glide_projected_rest(g)
	testing.expect(t, ok)
	testing.expect_value(t, rest, f32(225))
	previous := g.pos
	settled := 0
	final: f32
	for _ in 0 ..< 1000 {
		st := glide_step(&g, 1.0 / 60.0)
		if st == .Settled {
			settled += 1
			final = g.pos
		}
		testing.expect(t, g.pos >= previous)
		testing.expect(t, finite(g.pos) && finite(g.vel))
		previous = g.pos
	}
	testing.expect_value(t, settled, 1)
	testing.expect(t, abs(final - 225) < 0.5)

	g = Glide{1199, 8000, 0, 1200}
	testing.expect_value(t, glide_step(&g, 1.0 / 60.0), Glide_Step.Settled)
	testing.expect_value(t, g.pos, f32(1200))
	testing.expect_value(t, glide_step(&g, 1.0 / 60.0), Glide_Step.Stopped)

	p := panning_at(t, 200, -20)
	expect_out(t, rel_right(&p, {-25, 0}, 1, axis_at(200), .Free, false), .Settle, 225)
}

@(test)
test_glide_step_edges :: proc(t: ^testing.T) {
	// Zero, negative and nonfinite dt make no progress and never settle a fast glide.
	for dt in ([4]f32{0, -1, nan32(), -inf32()}) {
		g := Glide{200, 100, 0, 1200}
		testing.expect_value(t, glide_step(&g, dt), Glide_Step.Moving)
		testing.expect_value(t, g.pos, f32(200))
		testing.expect_value(t, g.vel, f32(100))
	}
	// Huge dt is capped at 1/30, so it equals the capped step.
	a := Glide{200, 100, 0, 1200}
	b := Glide{200, 100, 0, 1200}
	glide_step(&a, 100)
	glide_step(&b, MAX_DT)
	testing.expect_value(t, a, b)
	testing.expect_value(t, glide_step(&a, inf32()), Glide_Step.Moving)
	testing.expect_value(t, a, b)
	// Mirror: negative motion toward the lower bound.
	m := Glide{1000, -8000, 10, 1200}
	// The unconstrained path is 1000 - 2000*(1-exp(-4*t)).
	// It reaches 10 between the fifth and sixth capped ticks.
	for _ in 0..<5 {
		prev := m.pos
		testing.expect_value(t, glide_step(&m, MAX_DT), Glide_Step.Moving)
		testing.expect(t, m.pos > m.min && m.pos < prev)
	}
	testing.expect_value(t, glide_step(&m, MAX_DT), Glide_Step.Settled)
	testing.expect_value(t, m.pos, f32(10))
	// Travel at and below the settle threshold: |vel| * decay / 4 < 0.25.
	s := Glide{100, 1, 0, 1200}
	testing.expect_value(t, glide_step(&s, MAX_DT), Glide_Step.Settled)
	testing.expect(t, abs(s.pos - 100.25) < 1e-4)
	testing.expect_value(t, s.vel, f32(0))
	// Exact bound versus overshoot.
	e := Glide{1200, 1000, 0, 1200}
	testing.expect_value(t, glide_step(&e, MAX_DT), Glide_Step.Settled)
	testing.expect_value(t, e.pos, f32(1200))
	// Split versus combined (uncapped) steps agree with the exact exponential.
	one := Glide{300, 400, 0, 5000}
	two := Glide{300, 400, 0, 5000}
	glide_step(&one, 0.02)
	glide_step(&two, 0.01)
	glide_step(&two, 0.01)
	testing.expect(t, abs(one.pos - two.pos) < 1e-3)
	testing.expect(t, abs(one.vel - two.vel) < 1e-3)
	// Malformed glides are rejected without mutation.
	bad := [?]Glide{
		{nan32(), 1, 0, 10},
		{5, inf32(), 0, 10},
		{5, 1, 10, 0},
		{50, 1, 0, 10},
		{-1, 1, 0, 10},
		{5, 1, nan32(), 10},
	}
	for g in bad {
		c := g
		testing.expect_value(t, glide_step(&c, 0.01), Glide_Step.Invalid)
		testing.expect(t, transmute([4]u32)c == transmute([4]u32)g)
		_, ok := glide_projected_rest(g)
		testing.expect(t, !ok)
	}
	// Bounded finite outputs on every frame at the extremes.
	x := Glide{0, math.F32_MAX, 0, math.F32_MAX}
	for _ in 0 ..< 100 {
		st := glide_step(&x, 1.0 / 60.0)
		testing.expect(t, finite(x.pos) && finite(x.vel) && x.pos >= 0)
		if st == .Settled {
			break
		}
	}
}

@(test)
test_snap_uses_projected_rest :: proc(t: ^testing.T) {
	nearest :: proc(rest, vp: f32) -> int {
		center := rest + vp / 2
		best := 0
		best_d := abs(center - 300)
		for i in 1 ..< 3 {
			dd := abs(center - (f32(i) * 600 + 300))
			if dd < best_d {
				best = i
				best_d = dd
			}
		}
		return best
	}
	d := panning_at(t, 0, -200)
	expect_out(t, move_to(&d, {-220, 0}, 0.02, axis_at(0)), .Set_Visual, 220)
	o := rel_right(&d, {-220, 0}, 0.025, axis_at(0), .Snap_To_Column, false)
	testing.expect_value(t, o.kind, Outcome_Kind.Commit_Snap)
	testing.expect(t, abs(o.value - 470) < 0.01)
	testing.expect_value(t, nearest(o.value, 600), 1)
	testing.expect_value(t, nearest(220, 600), 0)
	testing.expect_value(t, drag_phase(&d), Phase.Idle)
	testing.expect_value(t, d.trigger, Maybe(Pan_Button)(nil))
	// Projection clipped at both bounds.
	hi := panning_at(t, 1100, -50)
	move_to(&hi, {-150, 0}, 0.02, axis_at(1100))
	hv := rel_right(&hi, {-150, 0}, 0.025, axis_at(1100), .Snap_To_Column, false)
	testing.expect_value(t, hv.value, f32(1200))
	lo := panning_at(t, 100, 50)
	move_to(&lo, {150, 0}, 0.02, axis_at(100))
	lv := rel_right(&lo, {150, 0}, 0.025, axis_at(100), .Snap_To_Column, false)
	testing.expect_value(t, lv.value, f32(0))
}

@(test)
test_overview_scale_and_glide :: proc(t: ^testing.T) {
	a := Pan_Axis{cam_now = 100, scale = 100.0 / 45.0, max = 500}
	d := new_drag()
	do_begin(t, &d, {0, 0})
	expect_out(t, move_to(&d, {-45, 0}, 0, a), .Set_Visual, 200)
	expect_out(t, move_to(&d, {-90, 0}, 0.02, a), .Set_Visual, 300)
	expect_out(t, rel_right(&d, {-90, 0}, 0.025, a, .Free, false), .Start_Glide)
	res := Outcome{}
	for _ in 0 ..< 1000 {
		res = step_glide(&d, 1.0 / 60.0)
		testing.expect(t, res.kind == .Set_Visual || res.kind == .Settle)
		testing.expect(t, finite(res.value) && res.value >= 0 && res.value <= 500)
		if res.kind == .Settle {
			break
		}
	}
	expect_out(t, res, .Settle, 500)
	expect_out(t, step_glide(&d, 1.0 / 60.0), .None)
	testing.expect_value(t, drag_phase(&d), Phase.Idle)
}

@(test)
test_cancel_up_out_and_gliding :: proc(t: ^testing.T) {
	d := new_drag()
	do_begin(t, &d, {0, 0})
	expect_out(t, rel_right(&d, {20, 0}, 0, axis_at(200), .Snap_To_Column, true), .None)
	p := panning_at(t, 200, -50)
	expect_out(t, rel_right(&p, {-60, 0}, 0, axis_at(200), .Snap_To_Column, true), .Settle, 250)
	q := panning_at(t, 200, -10)
	move_to(&q, {-20, 0}, 0.01, axis_at(200))
	expect_out(t, rel_right(&q, {-20, 0}, 0.015, axis_at(200), .Free, false), .Start_Glide)
	expect_out(t, cancel(&q), .Settle, 220)
	_, glide := drag_glide(&q)
	testing.expect(t, !glide)
	testing.expect_value(t, drag_sample_count(&q), 0)
}

@(test)
test_velocity_pause_cap_and_release_position :: proc(t: ^testing.T) {
	testing.expect_value(t, estimate_velocity([]Sample{{0, 200}, {0.02, 220}}, 0.08), f32(0))
	testing.expect_value(t, estimate_velocity([]Sample{{0, 0}, {0.01, 1000}}, 0.01), f32(8000))
	testing.expect_value(t, estimate_velocity([]Sample{{0, 0}, {1, 40}}, 1), f32(0))
	// Edges: the pause is strictly greater than 50 ms and the speed floor strictly below 50.
	testing.expect_value(t, estimate_velocity([]Sample{{0, 0}, {1, 50}}, 1), f32(50))
	testing.expect_value(t, estimate_velocity([]Sample{{0, 0}, {1, 49.9}}, 1), f32(0))
	testing.expect_value(t, estimate_velocity([]Sample{{0, 0}, {1, -50}}, 1), f32(-50))
	testing.expect_value(t, estimate_velocity([]Sample{{0, 0}, {1, -9000}}, 1), f32(-8000))
	testing.expect_value(t, estimate_velocity([]Sample{{0, 0}, {1, 9000}}, 1.05), f32(8000))
	testing.expect_value(t, estimate_velocity([]Sample{{0, 0}, {1, 9000}}, 1.0500001), f32(0))
	// Fewer than two, equal timestamps, reversed timestamps.
	testing.expect_value(t, estimate_velocity(nil, 0), f32(0))
	testing.expect_value(t, estimate_velocity([]Sample{{0, 0}}, 0), f32(0))
	testing.expect_value(t, estimate_velocity([]Sample{{1, 0}, {1, 500}}, 1), f32(0))
	testing.expect_value(t, estimate_velocity([]Sample{{2, 0}, {1, 500}}, 2), f32(0))
	// Nonfinite input and overflowing differences.
	testing.expect_value(t, estimate_velocity([]Sample{{0, 0}, {nan32(), 500}}, 0), f32(0))
	testing.expect_value(t, estimate_velocity([]Sample{{0, 0}, {1, 500}}, nan32()), f32(0))
	testing.expect_value(t, estimate_velocity([]Sample{{0, -math.F32_MAX}, {1, math.F32_MAX}}, 1), f32(8000))
	testing.expect_value(t, estimate_velocity([]Sample{{0, math.F32_MAX}, {1, -math.F32_MAX}}, 1), f32(-8000))
	testing.expect_value(t, estimate_velocity([]Sample{{-math.F32_MAX, 0}, {math.F32_MAX, 1}}, 0), f32(0))

	p := panning_at(t, 190, -10)
	move_to(&p, {-30, 0}, 0.02, axis_at(190))
	expect_out(t, rel_right(&p, {-30, 0}, 0.08, axis_at(190), .Free, false), .Settle, 220)
	q := panning_at(t, 190, -10)
	move_to(&q, {-20, 0}, 0.01, axis_at(190))
	move_to(&q, {-30, 0}, 0.02, axis_at(190))
	expect_out(t, rel_right(&q, {-35, 0}, 0.025, axis_at(190), .Free, false), .Start_Glide)
	g, ok := drag_glide(&q)
	testing.expect(t, ok)
	testing.expect_value(t, g.pos, f32(225))
	testing.expect_value(t, g.max, f32(1200))
	pos, took := abandon_glide_for_wheel(&q)
	testing.expect(t, took)
	testing.expect_value(t, pos, f32(225))
	testing.expect_value(t, drag_phase(&q), Phase.Idle)
	_, again := abandon_glide_for_wheel(&q)
	testing.expect(t, !again)
}

@(test)
test_concurrency_and_up_ownership :: proc(t: ^testing.T) {
	testing.expect(t, press_eligible(false, false, false))
	testing.expect(t, !press_eligible(true, false, false))
	testing.expect(t, !press_eligible(false, true, false))
	testing.expect(t, !press_eligible(false, false, true))
	// Exhaust the Boolean gates.
	for bits in 0 ..< 16 {
		over, chrome, elig, matched := bits & 1 != 0, bits & 2 != 0, bits & 4 != 0, bits & 8 != 0
		testing.expect_value(t, claim_gate(over, chrome, elig, matched), over && !chrome && elig && matched)
	}
	for bits in 0 ..< 8 {
		other, chrome, active := bits & 1 != 0, bits & 2 != 0, bits & 4 != 0
		testing.expect_value(t, press_eligible(other, chrome, active), !other && !chrome && !active)
	}
	for over in ([2]bool{true, false}) {
		for trigger_first in ([2]bool{true, false}) {
			owned: Up_Ownership
			up_on_down(&owned, Pan_Button.Right)
			up_claim(&owned, .Right)
			testing.expect_value(t, owned.owned, Maybe(Pan_Button)(Pan_Button.Right))
			p := panning_at(t, 200, -50)
			expect_out(t, release(&p, Pan_Button.Left, {0, 0}, 0, axis_at(200), .Free, false, true), .Pass)
			up_on_down(&owned, Pan_Button.Left)
			expect_out(t, observe_down(&p, Pan_Button.Left, over), .Settle, 250)
			expect_out(t, observe_down(&p, Pan_Button.Left, over), .Pass)
			order := [2]Pan_Button{.Right, .Left}
			if !trigger_first {
				order = {.Left, .Right}
			}
			for b in order {
				testing.expect_value(t, up_on_up(&owned, b, false), b == .Right)
			}
			testing.expect_value(t, owned.owned, Maybe(Pan_Button)(nil))
		}
	}
	owned: Up_Ownership
	up_claim(&owned, .Right)
	testing.expect(t, !up_on_up(&owned, Pan_Button.Right, true))
	up_on_move(&owned, true)
	testing.expect(t, !up_on_up(&owned, Pan_Button.Right, false))
	up_claim(&owned, .Right)
	up_on_down(&owned, Pan_Button.Right)
	testing.expect(t, !up_on_up(&owned, Pan_Button.Right, false))
	// Wrong and absent ups leave ownership; a move with a button down keeps it.
	up_claim(&owned, .Middle)
	testing.expect(t, !up_on_up(&owned, Pan_Button.Left, false))
	testing.expect(t, !up_on_up(&owned, nil, false))
	up_on_move(&owned, false)
	up_on_down(&owned, Pan_Button.Left)
	up_on_down(&owned, nil)
	testing.expect(t, up_on_up(&owned, Pan_Button.Middle, false))
	testing.expect(t, !up_on_up(&owned, Pan_Button.Middle, false))
	// Ownership survives drag resets and phase changes.
	d := new_drag()
	up_claim(&owned, .Right)
	do_begin(t, &d, {0, 0})
	deactivate(&d)
	drag_init(&d, 4)
	testing.expect(t, up_on_up(&owned, Pan_Button.Right, false))
	// Gliding is interrupted by an over-strip down only.
	g := panning_at(t, 190, -10)
	move_to(&g, {-20, 0}, 0.01, axis_at(190))
	move_to(&g, {-30, 0}, 0.02, axis_at(190))
	rel_right(&g, {-35, 0}, 0.025, axis_at(190), .Free, false)
	testing.expect_value(t, drag_phase(&g), Phase.Gliding)
	expect_out(t, observe_down(&g, Pan_Button.Left, false), .Pass)
	testing.expect_value(t, drag_phase(&g), Phase.Gliding)
	expect_out(t, observe_down(&g, nil, true), .Settle, 225)
	testing.expect_value(t, drag_phase(&g), Phase.Idle)
	// An unsupported (absent) down cancels a pending or panning drag anywhere.
	h := new_drag()
	do_begin(t, &h, {0, 0})
	expect_out(t, observe_down(&h, nil, false), .None)
	testing.expect_value(t, drag_phase(&h), Phase.Idle)
	// The same trigger is observed without effect.
	do_begin(t, &h, {0, 0})
	expect_out(t, observe_down(&h, Pan_Button.Right, true), .Pass)
	testing.expect_value(t, drag_phase(&h), Phase.Pending)
	// A busy begin passes and does not disturb the drag.
	expect_out(t, begin(&h, Pan_Trigger{button = .Middle}, {5, 5}), .Pass)
	testing.expect_value(t, h.trigger, Maybe(Pan_Button)(Pan_Button.Right))
}

@(test)
test_rebase_at_crossing :: proc(t: ^testing.T) {
	d := new_drag()
	do_begin(t, &d, {0, 0})
	expect_out(t, move_to(&d, {-2, 0}, 0, axis_at(0)), .None)
	expect_out(t, move_to(&d, {-10, 0}, 0.01, axis_at(300)), .Set_Visual, 310)
	// Later axis changes are ignored.
	expect_out(t, move_to(&d, {-20, 0}, 0.02, Pan_Axis{cam_now = 9, scale = 5, max = 5}), .Set_Visual, 320)
	e := new_drag()
	do_begin(t, &e, {0, 0})
	overview := Pan_Axis{cam_now = 400, scale = 100.0 / 45.0, max = 500}
	expect_out(t, move_to(&e, {-90, 0}, 0, overview), .Set_Visual, 500)
	// A negative maximum is floored at zero.
	f := new_drag()
	do_begin(t, &f, {0, 0})
	expect_out(t, move_to(&f, {-50, 0}, 0, Pan_Axis{cam_now = 10, scale = 1, max = -5}), .Set_Visual, 0)
}

@(test)
test_deactivation_and_fresh_press :: proc(t: ^testing.T) {
	d := new_drag()
	owned: Up_Ownership
	do_begin(t, &d, {0, 0})
	up_claim(&owned, .Right)
	expect_out(t, deactivate(&d), .None)
	expect_out(t, rel_right(&d, {0, 0}, 0, axis_at(200), .Free, false), .None)
	testing.expect(t, up_on_up(&owned, Pan_Button.Right, false))
	do_begin(t, &d, {0, 0})
	move_to(&d, {-50, 0}, 0, axis_at(200))
	expect_out(t, deactivate(&d), .Settle, 250)
	expect_out(t, rel_right(&d, {-50, 0}, 0, axis_at(200), .Snap_To_Column, false), .None)
	do_begin(t, &d, {0, 0})
	move_to(&d, {-10, 0}, 0, axis_at(200))
	move_to(&d, {-20, 0}, 0.01, axis_at(200))
	expect_out(t, rel_right(&d, {-20, 0}, 0.015, axis_at(200), .Free, false), .Start_Glide)
	expect_out(t, deactivate(&d), .Settle, 220)
	expect_out(t, deactivate(&d), .None)
	expect_out(t, cancel(&d), .None)
	do_begin(t, &d, {0, 0})
	// Cancel in every phase is idempotent.
	for _ in 0 ..< 2 {
		expect_out(t, cancel(&d), .None)
		testing.expect_value(t, drag_phase(&d), Phase.Idle)
	}
}

@(test)
test_release_mismatch_and_gliding_release :: proc(t: ^testing.T) {
	d := new_drag()
	expect_out(t, release(&d, Pan_Button.Right, {0, 0}, 0, axis_at(0), .Free, false, true), .None)
	do_begin(t, &d, {0, 0})
	// A mismatching up passes even when outside the strip.
	expect_out(t, release(&d, Pan_Button.Left, {0, 0}, 0, axis_at(0), .Free, true, true), .Pass)
	expect_out(t, release(&d, nil, {0, 0}, 0, axis_at(0), .Free, true, true), .Pass)
	testing.expect_value(t, drag_phase(&d), Phase.Pending)
	cancel(&d)
	// A remaining Gliding release with an absent button returns None.
	g := panning_at(t, 190, -10)
	move_to(&g, {-20, 0}, 0.01, axis_at(190))
	move_to(&g, {-30, 0}, 0.02, axis_at(190))
	rel_right(&g, {-35, 0}, 0.025, axis_at(190), .Free, false)
	expect_out(t, release(&g, Pan_Button.Right, {0, 0}, 0, axis_at(0), .Free, false, true), .Pass)
	expect_out(t, release(&g, nil, {0, 0}, 0, axis_at(0), .Free, false, true), .None)
	testing.expect_value(t, drag_phase(&g), Phase.Gliding)
	// Outside up while gliding with an absent button cancels first.
	expect_out(t, release(&g, nil, {0, 0}, 0, axis_at(0), .Free, true, true), .Settle, 225)
}

// ---------------------------------------------------------------------------
// Sample ring

Ref_History :: struct {
	items: [dynamic]Sample,
}

ref_push :: proc(h: ^Ref_History, s: Sample) {
	kept := make([dynamic]Sample, context.temp_allocator)
	for e in h.items {
		if s.t - e.t <= VELOCITY_WINDOW_S {
			append(&kept, e)
		}
	}
	if len(kept) == MAX_SAMPLES {
		ordered_remove(&kept, 0)
	}
	append(&kept, s)
	clear(&h.items)
	append(&h.items, ..kept[:])
}

check_ring :: proc(t: ^testing.T, d: ^Drag_Pan, h: ^Ref_History, loc := #caller_location) {
	testing.expect_value(t, drag_sample_count(d), len(h.items), loc = loc)
	testing.expect(t, int(d.head) < MAX_SAMPLES && int(d.count) <= MAX_SAMPLES, loc = loc)
	for i in 0 ..< len(h.items) {
		s, ok := drag_sample(d, i)
		testing.expect(t, ok, loc = loc)
		testing.expect_value(t, s, h.items[i], loc = loc)
	}
	_, past := drag_sample(d, len(h.items))
	testing.expect(t, !past, loc = loc)
}

@(test)
test_ring_matches_stable_filter_through_wraps :: proc(t: ^testing.T) {
	h: Ref_History
	h.items = make([dynamic]Sample, context.temp_allocator)
	d := new_drag()
	seed: u32 = 12345
	now: f32 = 0
	for i in 0 ..< 600 {
		seed = seed * 1664525 + 1013904223
		r := (seed >> 16) % 8
		switch r {
		case 0: // equal timestamp
		case 1: // slightly reversed
			now -= 0.03
		case 2: // expiry edge region
			now += 0.1
		case 3:
			now += 0.2
		case:
			now += 0.004 * f32(r)
		}
		s := Sample{now, f32(i % 97)}
		ring_push(&d, s)
		ref_push(&h, s)
		check_ring(t, &d, &h)
	}
	// Ordered, fast samples fill and wrap the ring: exactly the last 16 remain.
	drag_init(&d, 4)
	clear(&h.items)
	for i in 0 ..< 50 {
		s := Sample{f32(i) * 0.001, f32(i)}
		ring_push(&d, s)
		ref_push(&h, s)
	}
	check_ring(t, &d, &h)
	testing.expect_value(t, drag_sample_count(&d), 16)
	first, _ := drag_sample(&d, 0)
	testing.expect_value(t, first.cam, f32(34))
}

@(test)
test_history_expiry_edges_and_wrong_oldest :: proc(t: ^testing.T) {
	d := new_drag()
	do_begin(t, &d, {0, 0})
	move_to(&d, {-10, 0}, 0, axis_at(0)) // cam 10 at t=0
	move_to(&d, {-20, 0}, 0.05, axis_at(0)) // cam 20 at t=.05
	// 0.1 - 0 = 0.1 is retained, so the oldest sample is still t=0.
	move_to(&d, {-30, 0}, 0.1, axis_at(0))
	testing.expect_value(t, drag_sample_count(&d), 3)
	// 0.101 - 0 > 0.1 expires the oldest.
	move_to(&d, {-40, 0}, 0.101, axis_at(0))
	testing.expect_value(t, drag_sample_count(&d), 3)
	first, _ := drag_sample(&d, 0)
	testing.expect_value(t, first.t, f32(0.05))
	// Velocity uses the oldest retained sample: (40-20)/(0.101-0.05) ~ 392.
	o := rel_right(&d, {-40, 0}, 0.101, axis_at(0), .Snap_To_Column, false)
	testing.expect(t, abs(o.value - (40 + 20 / (f32(0.101) - f32(0.05)) / 4)) < 0.01)
}

@(test)
test_release_does_not_sample_or_prune :: proc(t: ^testing.T) {
	d := new_drag()
	do_begin(t, &d, {0, 0})
	move_to(&d, {-10, 0}, 0, axis_at(0))
	move_to(&d, {-20, 0}, 0.01, axis_at(0))
	rel_right(&d, {-60, 0}, 5, axis_at(0), .Free, false)
	testing.expect_value(t, drag_sample_count(&d), 2)
	// A fresh begin cannot inherit velocity.
	do_begin(t, &d, {0, 0})
	testing.expect_value(t, drag_sample_count(&d), 0)
	expect_out(t, rel_right(&d, {-60, 0}, 0.011, axis_at(100), .Free, false), .Settle, 160)
}

// ---------------------------------------------------------------------------
// Invalid data and overflow

@(test)
test_invalid_inputs_never_poison_state :: proc(t: ^testing.T) {
	nan := nan32()
	inf := inf32()
	d := new_drag()
	// Nonfinite press passes and leaves Idle.
	expect_out(t, begin(&d, right_trigger(), {nan, 0}), .Pass)
	expect_out(t, begin(&d, right_trigger(), {0, inf}), .Pass)
	testing.expect_value(t, drag_phase(&d), Phase.Idle)
	// Invalid move while pending or panning is ignored.
	do_begin(t, &d, {0, 0})
	expect_out(t, move_to(&d, {nan, 0}, 0, axis_at(10)), .None)
	expect_out(t, move_to(&d, {0, -inf}, 0, axis_at(10)), .None)
	testing.expect_value(t, drag_phase(&d), Phase.Pending)
	// Invalid crossing axis keeps Pending.
	bad_axes := [?]Pan_Axis{{nan, 1, 10}, {10, 0, 10}, {10, -1, 10}, {10, nan, 10}, {10, inf, 10}, {10, 1, nan}, {10, 1, inf}}
	for a in bad_axes {
		expect_out(t, move_to(&d, {-10, 0}, 0, a), .None)
		testing.expect_value(t, drag_phase(&d), Phase.Pending)
	}
	// A matching release with an invalid crossing axis cancels so ownership cannot stick.
	for a in bad_axes {
		x := new_drag()
		do_begin(t, &x, {0, 0})
		expect_out(t, rel_right(&x, {-10, 0}, 0, a, .Free, false), .None)
		testing.expect_value(t, drag_phase(&x), Phase.Idle)
		testing.expect_value(t, x.trigger, Maybe(Pan_Button)(nil))
	}
	// Invalid release coordinates cancel, settling a panning drag at its camera.
	p := panning_at(t, 100, -20)
	expect_out(t, rel_right(&p, {nan, 0}, 0, axis_at(0), .Free, false), .Settle, 120)
	testing.expect_value(t, drag_phase(&p), Phase.Idle)
	// Invalid axis is irrelevant once panning.
	q := panning_at(t, 100, -20)
	expect_out(t, rel_right(&q, {-30, 0}, 0, Pan_Axis{nan, nan, nan}, .Free, false), .Settle, 130)
	// A nonfinite sample time clears history and keeps the motion.
	r := panning_at(t, 100, -20)
	move_to(&r, {-25, 0}, 0.01, axis_at(0))
	testing.expect_value(t, drag_sample_count(&r), 2)
	expect_out(t, move_to(&r, {-30, 0}, nan, axis_at(0)), .Set_Visual, 130)
	testing.expect_value(t, drag_sample_count(&r), 0)
	expect_out(t, move_to(&r, {-35, 0}, inf, axis_at(0)), .Set_Visual, 135)
	expect_out(t, rel_right(&r, {-40, 0}, nan, axis_at(0), .Free, false), .Settle, 140)
	// Invalid release mode value cancels.
	s := panning_at(t, 100, -20)
	bad_mode: u8 = 7
	expect_out(t, release(&s, Pan_Button.Right, {-30, 0}, 0, axis_at(0), Pan_Release(bad_mode), false, true), .Settle, 120)
	// Invalid trigger button value is rejected.
	bad_button: u8 = 9
	z := new_drag()
	expect_out(t, begin(&z, Pan_Trigger{button = Pan_Button(bad_button)}, {0, 0}), .Pass)
	testing.expect_value(t, drag_phase(&z), Phase.Idle)
	// Recovery: the next claim works.
	cancel(&d)
	do_begin(t, &d, {1, 1})
	testing.expect_value(t, drag_phase(&d), Phase.Pending)
}

@(test)
test_extreme_finite_coordinates :: proc(t: ^testing.T) {
	big: f32 = math.F32_MAX
	// Opposing extreme coordinates overflow f32 but widen to a valid clamp.
	d := new_drag()
	do_begin(t, &d, {big, 0})
	o := move_to(&d, {-big, 0}, 0, Pan_Axis{cam_now = 10, scale = 1, max = 1200})
	expect_out(t, o, .Set_Visual, 1200)
	// Reversal after the widened overshoot moves away from the bound immediately.
	o = move_to(&d, {-big + 4e31, 0}, 0.01, axis_at(0))
	testing.expect(t, o.kind == .Set_Visual && finite(o.value) && o.value == 0)
	// The mirror: a tiny scale keeps an overflowing difference representable.
	e := new_drag()
	do_begin(t, &e, {big, 0})
	o = move_to(&e, {-big, 0}, 0, Pan_Axis{cam_now = 10, scale = 1e-36, max = 1200})
	testing.expect(t, o.kind == .Set_Visual && abs(f64(o.value) - (10 + 2 * f64(big) * 1e-36)) < 0.001)
	// Opposing extremes in the crossing test never produce NaN.
	f := new_drag()
	do_begin(t, &f, {-big, -big})
	expect_out(t, move_to(&f, {big, big}, 0, axis_at(10)), .Set_Visual, 0)
	// Maximum camera and bounds.
	g := new_drag()
	do_begin(t, &g, {0, 0})
	o = move_to(&g, {-100, 0}, 0, Pan_Axis{cam_now = big, scale = big, max = big})
	expect_out(t, o, .Set_Visual, big)
	o = rel_right(&g, {-100, 0}, 0, axis_at(0), .Snap_To_Column, false)
	expect_out(t, o, .Commit_Snap, big)
	// Release with extreme time stamps.
	h := panning_at(t, 100, -20)
	move_to(&h, {-30, 0}, big, axis_at(0))
	o = rel_right(&h, {-30, 0}, -big, axis_at(0), .Free, false)
	expect_out(t, o, .Settle, 130)
	// A glide never produces nonfinite output.
	i := new_drag()
	do_begin(t, &i, {0, 0})
	move_to(&i, {-10, 0}, 0, Pan_Axis{cam_now = 0, scale = 1, max = big})
	move_to(&i, {-1e9, 0}, 0.001, Pan_Axis{})
	testing.expect_value(t, rel_right(&i, {-1e9, 0}, 0.002, axis_at(0), .Free, false).kind, Outcome_Kind.Start_Glide)
	for _ in 0 ..< 400 {
		res := step_glide(&i, 1.0 / 60.0)
		testing.expect(t, finite(res.value))
		if res.kind == .Settle {
			break
		}
	}
	testing.expect_value(t, drag_phase(&i), Phase.Idle)
}

@(test)
test_machine_state_invariants_over_random_events :: proc(t: ^testing.T) {
	// The trigger exists exactly in Pending/Panning, a glide exactly in Gliding.
	d := new_drag()
	seed: u32 = 99
	now: f32 = 0
	vals := [?]f32{-1e30, -500, -50, -3, 0, 3, 50, 500, 1e30, nan32(), inf32()}
	buttons := [?]Maybe(Pan_Button){nil, Pan_Button.Left, Pan_Button.Right, Pan_Button.Middle}
	for _ in 0 ..< 20000 {
		seed = seed * 1664525 + 1013904223
		r := seed >> 8
		pos := Pos{vals[int(r) % len(vals)], vals[int(r >> 4) % len(vals)]}
		button := buttons[int(r >> 9) % 4]
		now += 0.004
		switch r % 9 {
		case 0:
			begin(&d, right_trigger(), pos)
		case 1, 2, 3:
			move_to(&d, pos, now, Pan_Axis{cam_now = vals[int(r >> 12) % len(vals)], scale = abs(vals[int(r >> 16) % len(vals)]), max = 1200})
		case 4:
			release(&d, button, pos, now, axis_at(100), Pan_Release(r >> 20 & 1), r >> 21 & 1 == 1, r >> 22 & 1 == 1)
		case 5:
			observe_down(&d, button, r >> 23 & 1 == 1)
		case 6:
			step_glide(&d, vals[int(r >> 13) % len(vals)])
		case 7:
			abandon_glide_for_wheel(&d)
		case 8:
			cancel(&d)
		}
		_, has_glide := drag_glide(&d)
		_, has_trigger := d.trigger.?
		testing.expect_value(t, has_glide, d.phase == .Gliding)
		testing.expect_value(t, has_trigger, d.phase == .Pending || d.phase == .Panning)
		testing.expect(t, finite(d.cam) && d.cam >= 0 && d.cam <= d.max)
		testing.expect(t, int(d.head) < MAX_SAMPLES && int(d.count) <= MAX_SAMPLES)
		if g, ok := drag_glide(&d); ok {
			testing.expect(t, glide_valid(g) && g.vel != 0)
		}
		if d.phase == .Idle {
			testing.expect_value(t, d.glide == nil, true)
		}
	}
}

@(test)
test_event_path_never_allocates :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	temp_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&temp_track, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&temp_track)
	saved := context
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&temp_track)

	d: Drag_Pan
	drag_init(&d, 4)
	owned: Up_Ownership
	triggers := [2]Pan_Trigger{{.Right, {}}, {.Left, {alt = true}}}
	rects := [2]Pane_Rect{{1, {0, 0, 100, 100}}, {2, {100, 0, 100, 100}}}
	snap := Placement_Snapshot {
		mode      = mode_normal(),
		viewport  = {200, 100},
		target    = u64(1),
	}
	for i in 0 ..< 2000 {
		f := f32(i % 50)
		match_trigger(triggers[:], Pan_Button.Right, {})
		begin(&d, right_trigger(), {0, 0})
		up_claim(&owned, .Right)
		for k in 1 ..= 30 {
			move_to(&d, {-f32(k) * 3 - f, 1}, f32(k) * 0.004, axis_at(300))
		}
		release(&d, Pan_Button.Right, {-90 - f, 0}, 0.125, axis_at(300), .Free, false, true)
		for _ in 0 ..< 10 {
			step_glide(&d, 1.0 / 60.0)
		}
		abandon_glide_for_wheel(&d)
		cancel(&d)
		up_on_up(&owned, Pan_Button.Right, false)
		click_still_valid(snap, snap, false, {10, 10}, {20, 20}, rects[:])
		placement_moved_step(false, snap, snap, false, false, false)
		overview_basis_x(10, 104, 45)
		convert_basis({0, 0, 10, 10}, mode_normal(), mode_overview(45))
	}
	context = saved
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, temp_track.total_allocation_count, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
}
