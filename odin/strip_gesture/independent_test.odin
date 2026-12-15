#+test
package emaki_strip_gesture

import "core:math"
import "core:mem"
import "core:testing"

// Independent tests. They do not reuse production helpers or the Rust test
// fixtures. Each one states the expected behavior from design.md and checks the
// package against a small reference written from that statement:
//
//   * a closed-form f64 glide and a f64 anchor/rebase pan model (differential),
//   * exact f32 bit-adjacent edges for the 50 ms pause, the 100 ms window, the
//     50 and 8000 speed limits and the pointer threshold (boundary),
//   * a phase-by-event transition table (state machine),
//   * a host sequence that drives ownership, drag and placement together
//     (integration), and
//   * tracking allocators over the whole public surface (allocation).
//
// Times are multiples of 1/1024 and positions are small integers or halves, so
// f32 and f64 agree exactly except where a test says otherwise.

Rng :: struct {
	s: u64,
}

rng_next :: proc(r: ^Rng) -> u32 {
	r.s = r.s * 6364136223846793005 + 1442695040888963407
	return u32(r.s >> 33)
}

// rng_range returns an integer in [lo, hi].
rng_range :: proc(r: ^Rng, lo, hi: int) -> int {
	return lo + int(rng_next(r) % u32(hi - lo + 1))
}

// Next representable f32 above or below a positive finite value.
bump_up :: proc(x: f32) -> f32 {
	return transmute(f32)(transmute(u32)x + 1)
}

bump_down :: proc(x: f32) -> f32 {
	return transmute(f32)(transmute(u32)x - 1)
}

is_button :: proc(m: Maybe(Pan_Button), b: Pan_Button) -> bool {
	v, ok := m.?
	return ok && v == b
}

owns :: proc(u: ^Up_Ownership, b: Pan_Button) -> bool {
	return is_button(up_owned(u), b)
}

pick_f32 :: proc(rg: ^Rng, sp: []f32) -> f32 {
	if rng_range(rg, 0, 3) == 0 {
		return sp[rng_range(rg, 0, len(sp) - 1)]
	}
	return f32(rng_range(rg, -400, 400))
}

// ---------------------------------------------------------------------------
// Differential: velocity estimator against an exact reference

@(test)
test_indep_velocity_matches_exact_reference :: proc(t: ^testing.T) {
	r := Rng {
		s = 0x9e3779b97f4a7c15,
	}
	compared := 0
	zeros := 0
	capped := 0
	for _ in 0 ..< 6000 {
		t0 := rng_range(&r, -200, 200)
		span := rng_range(&r, -10, 150)
		rel := rng_range(&r, 0, 80)
		c0 := rng_range(&r, -2000, 2000)
		dc := rng_range(&r, -600, 600)
		first := Sample{f32(t0) / 1024, f32(c0)}
		last := Sample{f32(t0 + span) / 1024, f32(c0 + dc)}
		middle := Sample{f32(t0 + span / 2) / 1024, f32(c0 - 777)} // must be ignored
		release_t := f32(t0 + span + rel) / 1024

		want: f64
		if span > 0 && rel <= 51 { 	// 51/1024 < 0.05 < 52/1024
			q := f64(dc) * 1024 / f64(span)
			aq := abs(q)
			if abs(aq - 50) < 1e-3 || abs(aq - 8000) < 1e-3 {
				continue // f32 rounding may legitimately land on either side
			}
			if aq < 50 {
				want = 0
				zeros += 1
			} else if aq > 8000 {
				want = 8000 if q > 0 else -8000
				capped += 1
			} else {
				want = q
			}
		} else {
			zeros += 1
		}
		got := estimate_velocity([]Sample{first, middle, last}, release_t)
		two := estimate_velocity([]Sample{first, last}, release_t)
		testing.expect_value(t, got, two)
		testing.expectf(
			t,
			abs(f64(got) - want) <= 1e-6 * max(1, abs(want)),
			"t0=%d span=%d rel=%d dc=%d got=%v want=%v",
			t0,
			span,
			rel,
			dc,
			got,
			want,
		)
		compared += 1
	}
	// The generator must exercise every branch or the comparison proves nothing.
	testing.expect(t, compared > 3000, "too few compared cases")
	testing.expect(t, zeros > 200 && capped > 50, "generator missed zero or capped cases")
}

// ---------------------------------------------------------------------------
// Boundary: exact f32 edges

@(test)
test_indep_velocity_time_and_speed_edges :: proc(t: ^testing.T) {
	// Last sample at time 0 so that the release time is the pause itself.
	pair := [2]Sample{{-0.0625, -10}, {0, 0}} // 160 units per second
	testing.expect_value(t, estimate_velocity(pair[:], PAUSE_S), f32(160))
	testing.expect_value(t, estimate_velocity(pair[:], bump_up(PAUSE_S)), f32(0))
	testing.expect_value(t, estimate_velocity(pair[:], bump_down(PAUSE_S)), f32(160))

	// Speed exactly 50 is kept, the next f32 below is dropped, both signs.
	for sign in ([2]f32{1, -1}) {
		at := [2]Sample{{-1, -50 * sign}, {0, 0}}
		below := [2]Sample{{-1, -bump_down(50) * sign}, {0, 0}}
		testing.expect_value(t, estimate_velocity(at[:], 0), 50 * sign)
		testing.expect_value(t, estimate_velocity(below[:], 0), f32(0))
	}

	// Cap is symmetric and applies to any larger finite value.
	hi := [2]Sample{{-1, -8000}, {0, 0}}
	over := [2]Sample{{-1, -8001}, {0, 0}}
	huge := [2]Sample{{-1, math.F32_MAX}, {0, -math.F32_MAX}}
	testing.expect_value(t, estimate_velocity(hi[:], 0), f32(8000))
	testing.expect_value(t, estimate_velocity(over[:], 0), f32(8000))
	testing.expect_value(t, estimate_velocity(huge[:], 0), f32(-8000))

	// Degenerate sample lists.
	same_t := [2]Sample{{1, 0}, {1, 500}}
	reversed := [2]Sample{{2, 0}, {1, 500}}
	one := [1]Sample{{1, 0}}
	testing.expect_value(t, estimate_velocity(same_t[:], 1), f32(0))
	testing.expect_value(t, estimate_velocity(reversed[:], 1), f32(0))
	testing.expect_value(t, estimate_velocity(one[:], 1), f32(0))
	testing.expect_value(t, estimate_velocity(nil, 1), f32(0))
	// A release earlier than the last sample is not a pause.
	testing.expect_value(t, estimate_velocity(pair[:], -5), f32(160))
}

@(test)
test_indep_history_window_edge_is_inclusive :: proc(t: ^testing.T) {
	// A sample exactly 100 ms older than the new one is retained; the next f32
	// beyond is expired.
	for case_ in 0 ..< 2 {
		d := panning_at(t, 500, -100)
		again := VELOCITY_WINDOW_S if case_ == 0 else bump_up(VELOCITY_WINDOW_S)
		expect_out(t, move_to(&d, {-110, 0}, again, axis_at(500)), .Set_Visual, 610)
		testing.expect_value(t, drag_sample_count(&d), 2 if case_ == 0 else 1)
		first, ok := drag_sample(&d, 0)
		testing.expect(t, ok)
		testing.expect_value(t, first.t, f32(0) if case_ == 0 else again)
	}
}

@(test)
test_indep_threshold_is_euclidean_and_inclusive :: proc(t: ^testing.T) {
	// 3-4-5: distance is exactly 5, so threshold 5 crosses and the next f32
	// above does not. The vertical component counts.
	d := new_drag(5)
	do_begin(t, &d, {10, 20})
	expect_out(t, move_to(&d, {13, 24}, 0, axis_at(100)), .Set_Visual, 97)
	e := new_drag(bump_up(5))
	do_begin(t, &e, {10, 20})
	expect_out(t, move_to(&e, {13, 24}, 0, axis_at(100)), .None)
	testing.expect_value(t, drag_phase(&e), Phase.Pending)

	// Release alone uses the same comparison and never replays after crossing.
	f := new_drag(5)
	do_begin(t, &f, {10, 20})
	expect_out(t, release(&f, Pan_Button.Right, {13, 24}, 0, axis_at(100), .Free, false, true), .Settle, 97)
	g := new_drag(bump_up(5))
	do_begin(t, &g, {10, 20})
	expect_out(t, release(&g, Pan_Button.Right, {13, 24}, 0, axis_at(100), .Free, false, true), .Replay_Click)
	testing.expect_value(t, drag_phase(&g), Phase.Idle)
}

@(test)
test_indep_threshold_normalization :: proc(t: ^testing.T) {
	d: Drag_Pan
	drag_init(&d, -3)
	testing.expect_value(t, d.threshold, f32(0))
	drag_init(&d, nan32())
	testing.expect_value(t, d.threshold, DEFAULT_THRESHOLD)
	drag_init(&d, inf32())
	testing.expect_value(t, d.threshold, DEFAULT_THRESHOLD)
	drag_init(&d, 2.5)
	testing.expect_value(t, d.threshold, f32(2.5))
	// Re-init after use must drop every field, including history and glide.
	do_begin(t, &d, {0, 0})
	drag_init(&d, 4)
	testing.expect_value(t, drag_phase(&d), Phase.Idle)
	testing.expect_value(t, drag_sample_count(&d), 0)
	_, has_glide := drag_glide(&d)
	testing.expect(t, !has_glide)
	testing.expect(t, drag_trigger_button(&d) == nil)
}

// ---------------------------------------------------------------------------
// Differential: pan tracking against an anchor/rebase reference

@(test)
test_indep_tracking_matches_reference_model :: proc(t: ^testing.T) {
	r := Rng {
		s = 12345,
	}
	scales := [3]f32{1, 2, 0.5}
	overshoots := 0
	for trial in 0 ..< 300 {
		sc := scales[trial % 3]
		mx := rng_range(&r, 0, 1500)
		cam0 := rng_range(&r, 0, mx)
		d := new_drag()
		do_begin(t, &d, {0, 0})
		ref_ax: f64 = 0
		ref_ac := f64(cam0)
		latched := false
		for k in 0 ..< 60 {
			x := rng_range(&r, -300, 300)
			axis := Pan_Axis {
				cam_now = f32(cam0),
				scale   = sc,
				max     = f32(mx),
			}
			if latched {
				// Later axis values must be ignored.
				axis = Pan_Axis {
					cam_now = f32(rng_range(&r, -5000, 5000)),
					scale   = f32(rng_range(&r, 1, 9)),
					max     = f32(rng_range(&r, 0, 100)),
				}
			}
			got := move_to(&d, {f32(x), 0}, f32(k) / 1024, axis)
			if !latched {
				if abs(x) < 4 {
					expect_out(t, got, .None)
					continue
				}
				latched = true
			}
			raw := ref_ac + (ref_ax - f64(x)) * f64(sc)
			c := clamp(raw, 0, f64(mx))
			if raw != c {
				overshoots += 1
				ref_ax = f64(x)
				ref_ac = c
			}
			expect_out(t, got, .Set_Visual, f32(c))
			testing.expect_value(t, drag_camera(&d), f32(c))
			ax, ac, s, m := drag_latched(&d)
			testing.expect_value(t, ax, f32(ref_ax))
			testing.expect_value(t, ac, f32(ref_ac))
			testing.expect_value(t, s, sc)
			testing.expect_value(t, m, f32(mx))
			testing.expect(t, drag_sample_count(&d) <= MAX_SAMPLES)
		}
	}
	testing.expect(t, overshoots > 100, "generator never hit a bound")
}

// ---------------------------------------------------------------------------
// Differential: glide against the closed form

Glide_Case :: struct {
	pos, vel, lo, hi: f32,
}

@(test)
test_indep_glide_matches_closed_form_and_settles_once :: proc(t: ^testing.T) {
	cases := [?]Glide_Case {
		{200, 100, 0, 1200}, // settles near 225
		{800, -3000, 0, 1200}, // settles near 50
		{500, -2000, 100, 1200}, // overshoots the nonzero lower bound
		{1000, 8000, 0, 1200}, // overshoots the upper bound
		{300, 60, 0, 1200}, // slow glide that settles by the 0.25 travel rule
		{0, 1000, 0, 1200}, // starts on the lower bound
	}
	dt := f32(1.0 / 60.0)
	decay := math.exp(-4.0 * f64(dt))
	for c in cases {
		g := Glide {
			pos = c.pos,
			vel = c.vel,
			min = c.lo,
			max = c.hi,
		}
		rest, rest_ok := glide_projected_rest(g)
		testing.expect(t, rest_ok)
		rp, rv := f64(c.pos), f64(c.vel)
		prev := c.pos
		settled := 0
		for _ in 0 ..< 3000 {
			st := glide_step(&g, dt)
			if st == .Stopped {
				break
			}
			testing.expect(t, st == .Moving || st == .Settled)
			testing.expect(t, finite(g.pos) && finite(g.vel))
			testing.expect(t, g.pos >= c.lo && g.pos <= c.hi)
			// Monotone toward the rest and never faster than the previous frame.
			testing.expect(t, (g.pos - prev) * c.vel >= 0, "glide moved against its velocity")
			prev = g.pos

			rp += rv * (1 - decay) / 4
			rv *= decay
			if rp < f64(c.lo) || rp > f64(c.hi) {
				rp = clamp(rp, f64(c.lo), f64(c.hi))
				rv = 0
			}
			if st == .Moving {
				testing.expectf(t, abs(f64(g.pos) - rp) < 0.05, "pos %v vs %v", g.pos, rp)
				testing.expectf(t, abs(f64(g.vel) - rv) < 0.05 + 1e-3 * abs(rv), "vel %v vs %v", g.vel, rv)
			} else {
				settled += 1
				want := clamp(rp + rv / 4, f64(c.lo), f64(c.hi))
				testing.expectf(t, abs(f64(g.pos) - want) < 0.05, "final %v vs %v", g.pos, want)
				testing.expect_value(t, g.vel, f32(0))
				break
			}
		}
		testing.expect_value(t, settled, 1)
		// Conservation: the final position is the projected rest taken at the start.
		testing.expectf(t, abs(g.pos - rest) < 0.05, "final %v vs initial rest %v", g.pos, rest)
		// A settled glide never produces further progress.
		testing.expect_value(t, glide_step(&g, dt), Glide_Step.Stopped)
	}
}

@(test)
test_indep_glide_dt_rules :: proc(t: ^testing.T) {
	base := Glide{200, 4000, 0, 1200}
	// Zero, negative and nonfinite dt make no progress yet keep a live glide.
	for dt in ([4]f32{0, -1, nan32(), -inf32()}) {
		g := base
		testing.expect_value(t, glide_step(&g, dt), Glide_Step.Moving)
		testing.expect_value(t, g, base)
	}
	// dt is capped at 1/30: any larger value equals the cap exactly.
	a, b := base, base
	glide_step(&a, MAX_DT)
	glide_step(&b, 5)
	testing.expect_value(t, a, b)
	g := base
	glide_step(&g, inf32()) // +inf is nonfinite and counts as 0
	testing.expect_value(t, g, base)
	// Malformed glides are rejected without mutation.
	bad := [?]Glide {
		{nan32(), 1, 0, 10},
		{5, inf32(), 0, 10},
		{5, 1, 10, 0},
		{50, 1, 0, 10},
		{-1, 1, 0, 10},
	}
	for gb in bad {
		x := gb
		testing.expect_value(t, glide_step(&x, 0.01), Glide_Step.Invalid)
		testing.expect(t, transmute([4]u32)x == transmute([4]u32)gb)
		testing.expect_value(t, glide_valid(gb), false)
		_, ok := glide_projected_rest(gb)
		testing.expect(t, !ok)
	}
}

// ---------------------------------------------------------------------------
// State machine: phase by event table

Phase_Case :: enum {
	Idle,
	Pending,
	Panning,
	Gliding,
}

build_phase :: proc(t: ^testing.T, c: Phase_Case) -> Drag_Pan {
	d := new_drag()
	switch c {
	case .Idle:
	case .Pending:
		do_begin(t, &d, {0, 0})
	case .Panning:
		d = panning_at(t, 500, -100) // camera 600
	case .Gliding:
		d = panning_at(t, 500, -100)
		expect_out(t, move_to(&d, {-200, 0}, 0.0078125, axis_at(500)), .Set_Visual, 700)
		expect_out(
			t,
			release(&d, Pan_Button.Right, {-300, 0}, 0.015625, axis_at(500), .Free, false, true),
			.Start_Glide,
		)
	}
	return d
}

check_structure :: proc(t: ^testing.T, d: ^Drag_Pan, loc := #caller_location) {
	ph := drag_phase(d)
	active := ph == .Pending || ph == .Panning
	testing.expect_value(t, drag_trigger_button(d) != nil, active, loc = loc)
	g, has := drag_glide(d)
	testing.expect_value(t, has, ph == .Gliding, loc = loc)
	if has {
		testing.expect(t, glide_valid(g), loc = loc)
	}
	testing.expect(t, drag_sample_count(d) <= MAX_SAMPLES, loc = loc)
	testing.expect(t, int(d.head) < MAX_SAMPLES, loc = loc)
}

@(test)
test_indep_cancel_and_deactivate_table :: proc(t: ^testing.T) {
	want_kind := [Phase_Case]Outcome_Kind {
		.Idle    = .None,
		.Pending = .None,
		.Panning = .Settle,
		.Gliding = .Settle,
	}
	for c in Phase_Case {
		for use_deactivate in ([2]bool{false, true}) {
			d := build_phase(t, c)
			check_structure(t, &d)
			pos_before: f32
			if g, has := drag_glide(&d); has {
				pos_before = g.pos
			} else {
				pos_before = drag_camera(&d)
			}
			got: Outcome
			if use_deactivate {
				got = deactivate(&d)
			} else {
				got = cancel(&d)
			}
			testing.expect_value(t, got.kind, want_kind[c])
			if want_kind[c] == .Settle {
				testing.expect_value(t, got.value, pos_before)
			}
			testing.expect_value(t, drag_phase(&d), Phase.Idle)
			testing.expect_value(t, drag_sample_count(&d), 0)
			check_structure(t, &d)
			// Repeating is a no-op, never a second settle.
			again := cancel(&d)
			expect_out(t, again, .None)
			expect_out(t, deactivate(&d), .None)
			expect_out(t, step_glide(&d, 0.01), .None)
			_, wheel := abandon_glide_for_wheel(&d)
			testing.expect(t, !wheel)
		}
	}
}

@(test)
test_indep_observe_down_table :: proc(t: ^testing.T) {
	// Same button never cancels; a different button cancels an active drag.
	// A glide is interrupted only by an over-strip down.
	for c in Phase_Case {
		for btn in ([3]Pan_Button{.Right, .Left, .Middle}) {
			for over in ([2]bool{false, true}) {
				d := build_phase(t, c)
				cam := drag_camera(&d)
				gpos: f32
				if g, has := drag_glide(&d); has {
					gpos = g.pos
				}
				got := observe_down(&d, btn, over)
				cancels := false
				switch c {
				case .Idle:
				case .Pending, .Panning:
					cancels = btn != .Right
				case .Gliding:
					cancels = over
				}
				if cancels {
					want: Outcome_Kind = .Settle if c == .Panning || c == .Gliding else .None
					testing.expect_value(t, got.kind, want)
					if want == .Settle {
						testing.expect_value(t, got.value, gpos if c == .Gliding else cam)
					}
					testing.expect_value(t, drag_phase(&d), Phase.Idle)
				} else {
					expect_out(t, got, .Pass)
					testing.expect_value(t, drag_phase(&d), phase_of(c))
				}
				check_structure(t, &d)
			}
		}
		// An unsupported (absent) button behaves as a different button.
		d := build_phase(t, c)
		got := observe_down(&d, nil, true)
		if c == .Idle {
			expect_out(t, got, .Pass)
		} else {
			testing.expect(t, got.kind != .Pass)
			testing.expect_value(t, drag_phase(&d), Phase.Idle)
		}
	}
}

phase_of :: proc(c: Phase_Case) -> Phase {
	switch c {
	case .Idle:
		return .Idle
	case .Pending:
		return .Pending
	case .Panning:
		return .Panning
	case .Gliding:
		return .Gliding
	}
	return .Idle
}

@(test)
test_indep_begin_and_move_outside_active_phases :: proc(t: ^testing.T) {
	for c in Phase_Case {
		d := build_phase(t, c)
		before := d
		got := begin(&d, right_trigger(), {5, 5})
		if c == .Idle {
			expect_out(t, got, .Claim)
			testing.expect_value(t, drag_phase(&d), Phase.Pending)
		} else {
			expect_out(t, got, .Pass)
			testing.expect_value(t, d, before) // a busy begin changes nothing
		}
		check_structure(t, &d)
	}
	// Moves pass outside Pending and Panning without touching state.
	for c in ([2]Phase_Case{.Idle, .Gliding}) {
		d := build_phase(t, c)
		before := d
		expect_out(t, move_to(&d, {50, 50}, 1, axis_at(0)), .Pass)
		testing.expect_value(t, d, before)
	}
}

@(test)
test_indep_release_ownership_table :: proc(t: ^testing.T) {
	// Idle: None whatever the button. Active: a different or absent button
	// passes before anything else, even for an outside up. Gliding with the
	// absent button returns None.
	for c in Phase_Case {
		for btn in ([4]Maybe(Pan_Button){nil, Pan_Button.Left, Pan_Button.Middle, Pan_Button.Right}) {
			for outside in ([2]bool{false, true}) {
				d := build_phase(t, c)
				before := d
				got := release(&d, btn, {-300, 0}, 0.02, axis_at(500), .Free, outside, true)
				switch c {
				case .Idle:
					expect_out(t, got, .None)
				case .Pending, .Panning:
					if !is_button(btn, .Right) {
						expect_out(t, got, .Pass)
						testing.expect_value(t, d, before)
					}
				case .Gliding:
					if btn == nil {
						if outside {
							expect_out(t, got, .Settle, before.glide.?.pos)
						} else {
							expect_out(t, got, .None)
							testing.expect_value(t, d, before)
						}
					} else {
						expect_out(t, got, .Pass)
					}
				}
				check_structure(t, &d)
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Integration: host sequences over ownership, drag and placement

host_triggers :: proc() -> [2]Pan_Trigger {
	return {{.Right, {}}, {.Left, {alt = true}}}
}

host_rects :: proc() -> [2]Pane_Rect {
	return {{0, {0, 10, 600, 100}}, {max(u64), {600, 10, 600, 100}}}
}

host_press :: proc() -> Placement_Snapshot {
	return Placement_Snapshot {
		mode = mode_normal(),
		camera = 100,
		viewport = {1200, 800},
		origin = {0, 0},
		layout_epoch = 7,
		target = Pane_Id(0),
	}
}

// host_down is the documented down sequence. It returns the claim result.
host_down :: proc(d: ^Drag_Pan, u: ^Up_Ownership, b: Pan_Button, mods: Pan_Modifiers, p: Pos, over, chrome: bool) -> Outcome {
	triggers := host_triggers()
	up_on_down(u, b)
	res := Outcome {
		kind = .None,
	}
	interrupted := false
	if drag_phase(d) == .Gliding && over {
		res = observe_down(d, b, over)
		interrupted = true
	}
	eligible := press_eligible(false, chrome, drag_phase(d) != .Idle)
	trig, matched := match_trigger(triggers[:], b, mods)
	if claim_gate(over, chrome, eligible, matched) {
		res = begin(d, trig, p)
		if res.kind == .Claim {
			up_claim(u, trig.button)
		}
	} else {
		after := observe_down(d, b, over)
		if !interrupted {
			res = after
		}
	}
	return res
}

@(test)
test_indep_host_click_replay_and_drop :: proc(t: ^testing.T) {
	res, consumed, ph := host_click(t, 7, 100, false, nil)
	expect_out(t, res, .Replay_Click)
	testing.expect(t, consumed)
	testing.expect_value(t, ph, Phase.Idle)
	// Each placement change alone turns the replay into a drop; ownership is
	// consumed and the drag returns to Idle either way.
	res, consumed, ph = host_click(t, 8, 100, false, nil) // epoch
	expect_out(t, res, .Drop_Click)
	testing.expect(t, consumed)
	testing.expect_value(t, ph, Phase.Idle)
	res, _, _ = host_click(t, 7, 101, false, nil) // camera
	expect_out(t, res, .Drop_Click)
	res, _, _ = host_click(t, 7, 100, true, nil) // transition seen
	expect_out(t, res, .Drop_Click)
	res, _, _ = host_click(t, 7, 100, false, Rect{200, 0, 100, 100}) // clipped away
	expect_out(t, res, .Drop_Click)
	// A host clip that contains both points keeps the click valid.
	res, _, _ = host_click(t, 7, 100, false, Rect{0, 0, 100, 100})
	expect_out(t, res, .Replay_Click)
}

// host_click runs the documented click sequence on fresh state: claim, a release
// 2 px away, the placement decision and the physical up. It returns the release
// outcome, whether the up was consumed and the final phase.
host_click :: proc(t: ^testing.T, epoch: u64, cam: f32, anim: bool, clip: Maybe(Rect)) -> (Outcome, bool, Phase) {
	rects := host_rects()
	press := host_press()
	d := new_drag()
	u: Up_Ownership
	expect_out(t, host_down(&d, &u, .Right, {}, {50, 50}, true, false), .Claim)
	testing.expect(t, owns(&u, .Right))
	now := press
	now.layout_epoch = epoch
	now.camera = cam
	moved := placement_moved_step(false, press, now, anim, false, false)
	valid := click_replay_decision(press, now, moved, {50, 50}, {52, 50}, rects[:], clip)
	consumed := up_on_up(&u, Pan_Button.Right, false)
	res := release(&d, Pan_Button.Right, {52, 50}, 0, axis_at(100), .Free, false, valid)
	return res, consumed, drag_phase(&d)
}

@(test)
test_indep_host_pointer_leaves_pane_and_id_extremes :: proc(t: ^testing.T) {
	rects := host_rects()
	press := host_press() // target is pane id 0
	// Press and release both inside pane 0: valid.
	testing.expect(t, click_still_valid(press, press, false, {10, 50}, {599.5, 50}, rects[:]))
	// Release on the first pixel of the max(u64) pane: invalid.
	testing.expect(t, !click_still_valid(press, press, false, {10, 50}, {600, 50}, rects[:]))
	// A press target of max(u64) works as an ordinary ID.
	hi := press
	hi.target = max(u64)
	testing.expect(t, click_still_valid(hi, hi, false, {601, 50}, {1199, 50}, rects[:]))
	testing.expect(t, !click_still_valid(hi, hi, false, {599, 50}, {601, 50}, rects[:]))
	// Absent target and a point in the gap above the panes are both invalid.
	none := press
	none.target = nil
	testing.expect(t, !click_still_valid(none, none, false, {10, 50}, {20, 50}, rects[:]))
	testing.expect(t, !click_still_valid(press, press, false, {10, 5}, {20, 50}, rects[:]))
	// Bottom edge (y = 110) is exclusive, top edge (y = 10) is inclusive.
	testing.expect(t, click_still_valid(press, press, false, {10, 10}, {20, 109.5}, rects[:]))
	testing.expect(t, !click_still_valid(press, press, false, {10, 10}, {20, 110}, rects[:]))
	// The cached target and animation flag of the release snapshot are not tests.
	now := press
	now.target = Pane_Id(5)
	now.animating = true
	testing.expect(t, click_still_valid(press, now, false, {10, 50}, {20, 50}, rects[:]))
	// Movement is sticky: once set, no snapshot can clear it.
	moved := false
	for i in 0 ..< 6 {
		moved = placement_moved_step(moved, press, press, i == 2, false, false)
		testing.expect_value(t, moved, i >= 2)
	}
	// Returning to the original epoch and origin does not clear it either.
	away := press
	away.layout_epoch = 99
	away.origin.x = 3
	moved = placement_moved_step(false, press, away, false, false, false)
	testing.expect(t, moved)
	moved = placement_moved_step(moved, press, press, false, false, false)
	testing.expect(t, moved)
}

@(test)
test_indep_host_drag_glide_wheel_and_foreign_down :: proc(t: ^testing.T) {
	d := new_drag()
	u: Up_Ownership
	expect_out(t, host_down(&d, &u, .Right, {}, {0, 0}, true, false), .Claim)
	expect_out(t, move_to(&d, {-40, 0}, 0, axis_at(500)), .Set_Visual, 540)
	expect_out(t, move_to(&d, {-80, 0}, 0.0078125, axis_at(500)), .Set_Visual, 580)
	// Release at -90 and 15.625 ms: speed (580-540)/0.0078125 = 5120, camera 590.
	res := release(&d, Pan_Button.Right, {-90, 0}, 0.015625, axis_at(500), .Free, false, true)
	expect_out(t, res, .Start_Glide)
	g, has := drag_glide(&d)
	testing.expect(t, has)
	testing.expect_value(t, g, Glide{590, 5120, 0, 1200})
	// An off-strip down leaves the glide running.
	expect_out(t, host_down(&d, &u, .Left, {}, {2000, 0}, false, false), .Pass)
	testing.expect_value(t, drag_phase(&d), Phase.Gliding)
	// A few frames move it forward, never past the projected rest 590 + 1280.
	last := f32(590)
	for _ in 0 ..< 5 {
		stepped := step_glide(&d, 1.0 / 60.0)
		testing.expect_value(t, stepped.kind, Outcome_Kind.Set_Visual)
		testing.expect(t, stepped.value > last && stepped.value <= 1200)
		last = stepped.value
	}
	// Wheel abandonment returns the position once, with no settle.
	pos, took := abandon_glide_for_wheel(&d)
	testing.expect(t, took)
	testing.expect_value(t, pos, last)
	_, again := abandon_glide_for_wheel(&d)
	testing.expect(t, !again)
	expect_out(t, step_glide(&d, 1.0 / 60.0), .None) // no stale settle afterwards
	testing.expect_value(t, drag_phase(&d), Phase.Idle)
	// The physical right up is still owned and is consumed exactly once.
	testing.expect(t, up_on_up(&u, Pan_Button.Right, true) == false) // replay is ignored
	testing.expect(t, up_on_up(&u, Pan_Button.Left, false) == false)
	testing.expect(t, up_on_up(&u, nil, false) == false)
	testing.expect(t, up_on_up(&u, Pan_Button.Right, false))
	testing.expect(t, !up_on_up(&u, Pan_Button.Right, false))
	expect_out(t, release(&d, Pan_Button.Right, {0, 0}, 0, axis_at(0), .Free, false, true), .None)
}

@(test)
test_indep_host_second_button_cancels_held_drag_and_keeps_up :: proc(t: ^testing.T) {
	d := new_drag()
	u: Up_Ownership
	expect_out(t, host_down(&d, &u, .Right, {}, {0, 0}, true, false), .Claim)
	expect_out(t, move_to(&d, {-100, 0}, 0, axis_at(500)), .Set_Visual, 600)
	// Left down while Right is held (other button down): cancels, settles once,
	// and is not claimed even though it lies over the strip.
	triggers := host_triggers()
	up_on_down(&u, Pan_Button.Left)
	res := observe_down(&d, Pan_Button.Left, true)
	expect_out(t, res, .Settle, 600)
	eligible := press_eligible(true, false, drag_phase(&d) != .Idle)
	_, matched := match_trigger(triggers[:], Pan_Button.Left, {})
	testing.expect(t, !eligible && !matched)
	testing.expect(t, !claim_gate(true, false, eligible, matched))
	// The ownership of the first button outlives the cancelled drag, in either
	// release order, and a no-button move clears it.
	testing.expect(t, owns(&u, .Right))
	up_on_move(&u, false)
	testing.expect(t, owns(&u, .Right))
	testing.expect(t, !up_on_up(&u, Pan_Button.Left, false))
	testing.expect(t, up_on_up(&u, Pan_Button.Right, false))
	up_claim(&u, .Right)
	up_on_move(&u, true)
	testing.expect(t, up_owned(&u) == nil)
	// A stale claim for the same button is cleared by its next down.
	up_claim(&u, .Middle)
	up_on_down(&u, Pan_Button.Left)
	testing.expect(t, owns(&u, .Middle))
	up_on_down(&u, Pan_Button.Middle)
	testing.expect(t, up_owned(&u) == nil)
}

@(test)
test_indep_trigger_modifier_exactness :: proc(t: ^testing.T) {
	triggers := host_triggers()
	// Every one of the 16 modifier combinations for every button: only the two
	// configured pairs match, and the match returns the configured entry.
	for b in ([3]Pan_Button{.Left, .Right, .Middle}) {
		for bits in 0 ..< 16 {
			mods := Pan_Modifiers {
				alt      = bits & 1 != 0,
				shift    = bits & 2 != 0,
				control  = bits & 4 != 0,
				platform = bits & 8 != 0,
			}
			got, ok := match_trigger(triggers[:], b, mods)
			want := (b == .Right && bits == 0) || (b == .Left && bits == 1)
			testing.expect_value(t, ok, want)
			if ok {
				testing.expect_value(t, got.button, b)
				testing.expect_value(t, got.modifiers, mods)
			}
		}
	}
	_, ok := match_trigger(triggers[:], nil, {})
	testing.expect(t, !ok)
	_, ok = match_trigger(nil, Pan_Button.Right, {})
	testing.expect(t, !ok)
	// The first of two equal entries wins, even if a later one differs in nothing.
	dup := [2]Pan_Trigger{{.Middle, {shift = true}}, {.Middle, {shift = true}}}
	_, ok = match_trigger(dup[:], Pan_Button.Middle, Pan_Modifiers{shift = true})
	testing.expect(t, ok)
	// Gate truth table: a single false term closes the gate.
	for bits in 0 ..< 16 {
		over, chrome, elig, matched := bits & 1 != 0, bits & 2 != 0, bits & 4 != 0, bits & 8 != 0
		testing.expect_value(t, claim_gate(over, chrome, elig, matched), over && !chrome && elig && matched)
	}
	for bits in 0 ..< 8 {
		other, chrome, active := bits & 1 != 0, bits & 2 != 0, bits & 4 != 0
		testing.expect_value(t, press_eligible(other, chrome, active), !other && !chrome && !active)
	}
}

// ---------------------------------------------------------------------------
// Placement boundaries not covered by the ported tests

@(test)
test_indep_overview_transform_values :: proc(t: ^testing.T) {
	// Design example: 45% zoom, x 1100 and width 600 become 495 and 270 while y
	// and height are untouched, and display at 267 gives 374.85.
	r, ok := convert_basis({1100, 10, 600, 100}, mode_normal(), mode_overview(45))
	testing.expect(t, ok)
	testing.expectf(t, abs(r.x - 495) < 1e-3 && abs(r.w - 270) < 1e-3 && r.y == 10 && r.h == 100, "%v", r)
	dx, okd := overview_display_x(r.x, 267, 45)
	testing.expect(t, okd)
	testing.expectf(t, abs(dx - 374.85) < 1e-3, "%v", dx)
	back, ok2 := convert_basis(r, mode_overview(45), mode_normal())
	testing.expect(t, ok2)
	testing.expectf(t, abs(back.x - 1100) < 1e-2 && abs(back.w - 600) < 1e-2 && back.y == 10, "%v", back)
	to50, ok3 := convert_basis({0, 5, 1200, 7}, mode_normal(), mode_overview(50))
	testing.expect(t, ok3)
	testing.expectf(t, abs(to50.w - 600) < 1e-3 && to50.y == 5 && to50.h == 7, "%v", to50)
	// Integer overview camera 100 at 45%: basis = geometry + 45, then display
	// subtracts the continuous position at the same factor.
	bx, okb := overview_basis_x(10, 100, 45)
	testing.expect(t, okb)
	testing.expectf(t, abs(bx - 55) < 1e-4, "%v", bx)
	dx2, okd2 := overview_display_x(bx, 100, 45)
	testing.expect(t, okd2)
	testing.expectf(t, abs(dx2 - 10) < 1e-4, "%v", dx2)
	// Zero zoom, invalid kinds and nonfinite rectangles fail closed.
	_, bad := convert_basis({0, 0, 1, 1}, mode_normal(), mode_overview(0))
	testing.expect(t, !bad)
	_, bad = convert_basis({nan32(), 0, 1, 1}, mode_normal(), mode_overview(45))
	testing.expect(t, !bad)
	// 1% overview to Normal multiplies by 100: F32_MAX overflows and must fail.
	_, bad = convert_basis({math.F32_MAX, 0, 1, 1}, mode_overview(1), mode_normal())
	testing.expect(t, !bad)
	_, bad = overview_basis_x(0, 5, 0)
	testing.expect(t, !bad)
	// Maximum u64 camera converts without panic; it either fits or fails explicitly.
	v, okm := overview_basis_x(0, max(u64), 45)
	testing.expect(t, !okm || finite(v))
	// Identical valid modes are returned unchanged, bit for bit.
	same, oks := convert_basis({1.5, 2.5, 3.5, 4.5}, mode_overview(45), mode_overview(45))
	testing.expect(t, oks)
	testing.expect_value(t, same, Rect{1.5, 2.5, 3.5, 4.5})
}

@(test)
test_indep_hit_edges_and_degenerate_rects :: proc(t: ^testing.T) {
	r := Rect{10, 20, 30, 40}
	testing.expect(t, rect_contains({10, 20}, r))
	testing.expect(t, !rect_contains({bump_down(10), 20}, r))
	testing.expect(t, rect_contains({bump_down(40), bump_down(60)}, r))
	testing.expect(t, !rect_contains({40, 30}, r))
	testing.expect(t, !rect_contains({20, 60}, r))
	for bad in ([?]Rect{{0, 0, 0, 10}, {0, 0, 10, 0}, {0, 0, -5, 10}, {0, 0, 10, -5}, {nan32(), 0, 10, 10}, {0, 0, inf32(), 10}}) {
		testing.expect(t, !rect_contains({1, 1}, bad), "degenerate rectangle hit")
	}
	testing.expect(t, !rect_contains({nan32(), 1}, Rect{0, 0, 10, 10}))
	// Far edge overflow: x + w exceeds f32 but a point below the exact edge hits.
	big := Rect{math.F32_MAX, 0, math.F32_MAX, 10}
	testing.expect(t, rect_contains({math.F32_MAX, 1}, big))
	// Ordered rectangles: the first containing one wins and an empty list misses.
	overlap := [3]Pane_Rect{{4, {0, 0, 5, 5}}, {9, {0, 0, 10, 10}}, {2, {0, 0, 10, 10}}}
	id, hit := pane_at({1, 1}, overlap[:])
	testing.expect(t, hit && id == 4)
	id, hit = pane_at({7, 7}, overlap[:])
	testing.expect(t, hit && id == 9)
	_, hit = pane_at({1, 1}, nil)
	testing.expect(t, !hit)
	chrome := [2]Rect{{0, 0, 10, 10}, {100, 100, 10, 10}}
	testing.expect(t, hits_chrome({105, 105}, chrome[:]))
	testing.expect(t, !hits_chrome({50, 50}, chrome[:]))
	testing.expect(t, !hits_chrome({50, 50}, nil))
}

// ---------------------------------------------------------------------------
// Allocation: every public procedure, including slow paths

@(test)
test_indep_no_allocator_use_on_any_path :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	temp_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&temp_track, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&temp_track)
	saved := context
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&temp_track)

	r := Rng {
		s = 77,
	}
	d: Drag_Pan
	drag_init(&d, 4)
	u: Up_Ownership
	triggers := host_triggers()
	rects := host_rects()
	press := host_press()
	specials := [?]f32{0, -0.0, 1, -1, 1e30, -1e30, math.F32_MAX, -math.F32_MAX, nan32(), inf32(), -inf32(), 1e-30}
	for _ in 0 ..< 20000 {
		p := Pos{pick_f32(&r, specials[:]), pick_f32(&r, specials[:])}
		tm := pick_f32(&r, specials[:]) // times may be out of order, nonfinite or huge
		axis := Pan_Axis {
			cam_now = pick_f32(&r, specials[:]),
			scale   = pick_f32(&r, specials[:]),
			max     = pick_f32(&r, specials[:]),
		}
		b: Maybe(Pan_Button)
		if rng_range(&r, 0, 5) != 0 {
			b = Pan_Button(rng_range(&r, 0, 2))
		}
		switch rng_range(&r, 0, 9) {
		case 0:
			begin(&d, Pan_Trigger{button = Pan_Button(rng_range(&r, 0, 2))}, p)
			up_claim(&u, .Right)
		case 1, 2, 3:
			move_to(&d, p, tm, axis)
		case 4:
			release(&d, b, p, tm, axis, Pan_Release(rng_range(&r, 0, 1)), rng_range(&r, 0, 1) == 0, true)
			up_on_up(&u, b, false)
		case 5:
			step_glide(&d, pick_f32(&r, specials[:]))
		case 6:
			observe_down(&d, b, rng_range(&r, 0, 1) == 0)
			up_on_down(&u, b)
		case 7:
			if rng_range(&r, 0, 1) == 0 {
				cancel(&d)
			} else {
				abandon_glide_for_wheel(&d)
			}
		case 8:
			snap := press
			snap.camera = p.x
			snap.viewport = {p.y, tm}
			click_still_valid(press, snap, false, p, p, rects[:])
			click_replay_decision(press, snap, false, p, p, rects[:], Rect{p.x, p.y, tm, axis.max})
			convert_basis({p.x, p.y, tm, axis.max}, mode_normal(), mode_overview(u32(rng_range(&r, 0, 400))))
		case 9:
			match_trigger(triggers[:], b, {})
			overview_basis_x(p.x, u64(rng_range(&r, 0, 1 << 30)) * 1 << 20, u32(rng_range(&r, 0, 400)))
			overview_display_x(p.x, p.y, u32(rng_range(&r, 0, 400)))
			normal_display_x(p.x, p.y)
			glide_projected_rest(Glide{p.x, p.y, tm, axis.max})
			estimate_velocity([]Sample{{p.x, p.y}, {tm, axis.max}}, axis.cam_now)
		}
		// Structure must stay valid after every event, including hostile ones.
		ph := drag_phase(&d)
		if (ph == .Pending || ph == .Panning) != (drag_trigger_button(&d) != nil) {
			testing.fail_now(t, "trigger presence diverged from phase")
		}
		if _, has := drag_glide(&d); has != (ph == .Gliding) {
			testing.fail_now(t, "glide presence diverged from phase")
		}
	}
	context = saved
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_free_count, i64(0))
	testing.expect_value(t, temp_track.total_allocation_count, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_matching_down_cancels_without_reclaim :: proc(t: ^testing.T) {
	for moving in ([2]bool{false, true}) {
		d := new_drag()
		u: Up_Ownership
		expect_out(t, host_down(&d, &u, .Right, {}, {0, 0}, true, false), .Claim)
		if moving {
			expect_out(t, move_to(&d, {-100, 0}, 0, axis_at(500)), .Set_Visual, 600)
		}
		r := host_down(&d, &u, .Left, {alt = true}, {9, 9}, true, false)
		if moving {
			expect_out(t, r, .Settle, 600)
		} else {
			expect_out(t, r, .None)
		}
		testing.expect_value(t, drag_phase(&d), Phase.Idle)
		testing.expect(t, owns(&u, .Right))
		testing.expect(t, !up_on_up(&u, .Left, false))
		testing.expect(t, up_on_up(&u, .Right, false))
	}
}

@(test)
test_matching_down_interrupts_glide_before_eligibility :: proc(t: ^testing.T) {
	for chrome in ([2]bool{false, true}) {
		d := new_drag()
		u: Up_Ownership
		expect_out(t, host_down(&d, &u, .Right, {}, {0, 0}, true, false), .Claim)
		expect_out(t, move_to(&d, {-40, 0}, 0, axis_at(500)), .Set_Visual, 540)
		expect_out(t, move_to(&d, {-80, 0}, 0.0078125, axis_at(500)), .Set_Visual, 580)
		testing.expect(t, up_on_up(&u, .Right, false))
		expect_out(t, release(&d, .Right, {-90, 0}, 0.015625, axis_at(500), .Free, false, true), .Start_Glide)
		r := host_down(&d, &u, .Left, {alt = true}, {9, 9}, true, chrome)
		if chrome {
			expect_out(t, r, .Settle, 590)
			testing.expect_value(t, drag_phase(&d), Phase.Idle)
			testing.expect(t, up_owned(&u) == nil)
		} else {
			expect_out(t, r, .Claim)
			testing.expect_value(t, drag_phase(&d), Phase.Pending)
			testing.expect(t, owns(&u, .Left))
		}
	}
}
