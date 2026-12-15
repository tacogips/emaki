#+test
package media_playback

// Reducer regressions ported from kit/media/driver.rs and tests.rs. A tiny
// interpreter answers each Action with scripted items and a simulated clock.

import "core:testing"

Spec :: struct {
	kind:    Item_Kind,
	slot:    u64,
	err:     Error,
	pts:     u64,
	own_pts: bool,
}

Script :: struct {
	items:    [16]Spec,
	n:        int,
	open_err: Error,
}

script_frames :: proc(a, b: u64) -> Script {
	s: Script
	for i in a ..= b {
		s.items[s.n] = Spec {
			kind = .Frame,
			slot = i,
		}
		s.n += 1
	}
	return s
}

script_push :: proc(s: ^Script, sp: Spec) {
	s.items[s.n] = sp
	s.n += 1
}

script_open_fail :: proc(e: Error) -> Script {
	return Script{open_err = e}
}

Env :: struct {
	now:          u64,
	shown:        [32]u64,
	show_at:      [32]u64,
	n_shown:      int,
	opens:        [8]u64,
	n_opens:      int,
	releases:     [32]u64,
	n_rel:        int,
	closes:       int,
	n_wait:       int,
	cancel_after: int,
	reject:       bool,
}

env_new :: proc() -> Env {
	return Env{cancel_after = -1}
}

INFO10 :: Info {
	w           = 1,
	h           = 1,
	rate        = 10,
	duration_ms = 1000,
}

rq :: proc(start: u64, playing, exact: bool, pin := false) -> Request {
	return Request{start_slot = start, estimated_end = 9, playing = playing, exact_end = exact, pin_first = pin, info = INFO10}
}

run_drive :: proc(req: Request, scripts: []Script, env: ^Env) -> Outcome {
	d := drive_init(req)
	in_ := Input {
		kind = .Start,
	}
	sidx := -1
	pos := 0
	for _ in 0 ..< 10000 {
		act := advance(&d, in_)
		switch act.kind {
		case .None:
			return Outcome{kind = .Failed, err = .Protocol}
		case .Open:
			env.opens[env.n_opens] = act.slot
			env.n_opens += 1
			sidx += 1
			pos = 0
			in_ = Input {
				kind       = .Opened,
				elapsed_ms = env.now,
			}
			if sidx >= len(scripts) {
				in_.err = .Open
			} else if scripts[sidx].open_err != .None {
				in_.err = scripts[sidx].open_err
			}
		case .Read:
			if env.cancel_after >= 0 && env.n_shown >= env.cancel_after {
				in_ = Input {
					kind = .Cancel,
				}
				continue
			}
			sc := &scripts[sidx]
			in_ = Input {
				kind       = .Item,
				elapsed_ms = env.now,
			}
			if pos < sc.n {
				sp := sc.items[pos]
				pos += 1
				in_.item = sp.kind
				in_.err = sp.err
				in_.slot = sp.slot
				if sp.own_pts {
					in_.pts_ms = sp.pts
				} else {
					in_.pts_ms, _ = grid_ms(sp.slot, req.info.rate)
				}
			} else {
				in_.item = .EOF
			}
		case .Wait:
			env.n_wait += 1
			env.now += act.wait_ms
			in_ = Input {
				kind       = .Wake,
				elapsed_ms = env.now,
			}
		case .Show:
			if env.reject {
				in_ = Input {
					kind       = .Ack,
					accepted   = false,
					elapsed_ms = env.now,
				}
			} else {
				env.shown[env.n_shown] = act.slot
				env.show_at[env.n_shown] = env.now
				env.n_shown += 1
				in_ = Input {
					kind       = .Ack,
					accepted   = true,
					elapsed_ms = env.now,
				}
			}
		case .Release:
			env.releases[env.n_rel] = act.slot
			env.n_rel += 1
			in_ = Input {
				kind       = .Done,
				elapsed_ms = env.now,
			}
		case .Close:
			env.closes += 1
			in_ = Input {
				kind       = .Done,
				elapsed_ms = env.now,
			}
		case .Finish:
			return act.outcome
		}
	}
	return Outcome{kind = .Failed, err = .Protocol}
}

shown_is :: proc(env: ^Env, want: []u64) -> bool {
	if env.n_shown != len(want) {
		return false
	}
	for w, i in want {
		if env.shown[i] != w {
			return false
		}
	}
	return true
}

@(test)
test_paused_one_frame_stop :: proc(t: ^testing.T) {
	env := env_new()
	sc := [1]Script{script_frames(5, 5)}
	out := run_drive(rq(5, false, false), sc[:], &env)
	testing.expect_value(t, out.kind, Outcome_Kind.Stopped)
	testing.expect(t, shown_is(&env, []u64{5}))
	testing.expect_value(t, env.closes, 1)
	testing.expect_value(t, env.n_wait, 0)
}

@(test)
test_paused_final_eof :: proc(t: ^testing.T) {
	env := env_new()
	sc := [1]Script{script_frames(9, 9)}
	out := run_drive(rq(9, false, false), sc[:], &env)
	testing.expect_value(t, out.kind, Outcome_Kind.Ended)
	testing.expect(t, out.last.present && out.last.value == 9)
	testing.expect(t, shown_is(&env, []u64{9}))
	// An underestimate: one more frame past the estimate stops and is released.
	env2 := env_new()
	sc2 := [1]Script{script_frames(9, 10)}
	out2 := run_drive(rq(9, false, false), sc2[:], &env2)
	testing.expect_value(t, out2.kind, Outcome_Kind.Stopped)
	testing.expect(t, shown_is(&env2, []u64{9}))
	// An error past the estimate propagates.
	env3 := env_new()
	s3 := script_frames(9, 9)
	script_push(&s3, Spec{kind = .Failure, err = .Decode})
	sc3 := [1]Script{s3}
	out3 := run_drive(rq(9, false, false), sc3[:], &env3)
	testing.expect_value(t, out3.kind, Outcome_Kind.Failed)
	testing.expect_value(t, out3.err, Error.Decode)
}

@(test)
test_pause_resume_from_presented_slot :: proc(t: ^testing.T) {
	first := env_new()
	first.cancel_after = 3
	sc := [1]Script{script_frames(0, 5)}
	out := run_drive(rq(0, true, false), sc[:], &first)
	testing.expect_value(t, out.kind, Outcome_Kind.Stopped)
	testing.expect(t, shown_is(&first, []u64{0, 1, 2}))
	resumed := env_new()
	sc2 := [1]Script{script_frames(2, 5)}
	out2 := run_drive(rq(2, true, false), sc2[:], &resumed)
	testing.expect_value(t, out2.kind, Outcome_Kind.Ended)
	testing.expect(t, out2.last.present && out2.last.value == 5)
	testing.expect(t, shown_is(&resumed, []u64{2, 3, 4, 5}))
}

@(test)
test_late_frame_drops_only_with_newer :: proc(t: ^testing.T) {
	env := env_new()
	env.now = 201
	sc := [1]Script{script_frames(0, 1)}
	out := run_drive(rq(0, true, true), sc[:], &env)
	testing.expect_value(t, out.kind, Outcome_Kind.Ended)
	testing.expect(t, shown_is(&env, []u64{1}))
	testing.expect_value(t, env.n_rel, 1)
	testing.expect_value(t, env.releases[0], u64(0))
	// EOF and a truncated tail keep the late frame.
	tails := [2]Spec{{kind = .EOF}, {kind = .Failure, err = .Truncated}}
	for tail, i in tails {
		s := script_frames(0, 0)
		if tail.kind != .EOF {
			script_push(&s, tail)
		}
		e := env_new()
		e.now = 201
		scs := [1]Script{s}
		o := run_drive(rq(0, true, true), scs[:], &e)
		testing.expect(t, shown_is(&e, []u64{0}))
		if i == 0 {
			testing.expect_value(t, o.kind, Outcome_Kind.Ended)
		} else {
			testing.expect_value(t, o.kind, Outcome_Kind.Failed)
			testing.expect_value(t, o.err, Error.Truncated)
		}
	}
}

@(test)
test_unpinned_201_shows_only_1 :: proc(t: ^testing.T) {
	env := env_new()
	env.now = 201
	sc := [1]Script{script_frames(0, 1)}
	out := run_drive(rq(0, true, false, false), sc[:], &env)
	testing.expect(t, shown_is(&env, []u64{1}))
	testing.expect_value(t, out.kind, Outcome_Kind.Ended)
	testing.expect(t, out.last.present && out.last.value == 1)
}

@(test)
test_pinned_first_survives :: proc(t: ^testing.T) {
	env := env_new()
	env.now = 201
	sc := [1]Script{script_frames(0, 1)}
	out := run_drive(rq(0, true, true, true), sc[:], &env)
	// Frame 0 is pinned. Frame 1 is then late (101 > 100) and a lookahead EOF
	// preserves it.
	testing.expect(t, shown_is(&env, []u64{0, 1}))
	testing.expect_value(t, out.kind, Outcome_Kind.Ended)
	testing.expect(t, out.last.present && out.last.value == 1)
	testing.expect_value(t, env.n_rel, 0)
}

@(test)
test_immediate_eof_recovery :: proc(t: ^testing.T) {
	env := env_new()
	sc := [2]Script{{}, script_frames(0, 3)}
	out := run_drive(rq(8, false, false), sc[:], &env)
	testing.expect_value(t, out.kind, Outcome_Kind.Ended)
	testing.expect(t, out.last.present && out.last.value == 3)
	testing.expect(t, shown_is(&env, []u64{3}))
	testing.expect_value(t, env.n_opens, 2)
	testing.expect_value(t, env.opens[0], u64(8))
	testing.expect_value(t, env.opens[1], u64(0))
	testing.expect_value(t, env.n_rel, 3)
	testing.expect_value(t, env.closes, 2)

	env2 := env_new()
	sc2 := [2]Script{{}, {}}
	out2 := run_drive(rq(8, false, false), sc2[:], &env2)
	testing.expect_value(t, out2.kind, Outcome_Kind.Ended)
	testing.expect(t, !out2.last.present)
	testing.expect_value(t, env2.n_opens, 2)
	testing.expect_value(t, env2.n_shown, 0)

	// Recovery is limited: exact, zero start and shown frames never reopen.
	env3 := env_new()
	sc3 := [1]Script{{}}
	o3 := run_drive(rq(9, false, true), sc3[:], &env3)
	testing.expect(t, !o3.last.present)
	testing.expect_value(t, env3.n_opens, 1)
	env4 := env_new()
	sc4 := [1]Script{{}}
	_ = run_drive(rq(0, false, false), sc4[:], &env4)
	testing.expect_value(t, env4.n_opens, 1)
	env5 := env_new()
	sc5 := [1]Script{script_frames(9, 9)}
	_ = run_drive(rq(9, false, false), sc5[:], &env5)
	testing.expect_value(t, env5.n_opens, 1)
}

@(test)
test_recovery_failed_reopen :: proc(t: ^testing.T) {
	env := env_new()
	sc := [2]Script{{}, script_open_fail(.Open)}
	out := run_drive(rq(8, false, false), sc[:], &env)
	testing.expect_value(t, out.kind, Outcome_Kind.Failed)
	testing.expect_value(t, out.err, Error.Open)
	testing.expect_value(t, env.n_opens, 2)
	testing.expect_value(t, env.closes, 1) // a failed open owes no close
}

@(test)
test_failed_scan :: proc(t: ^testing.T) {
	env := env_new()
	s := script_frames(0, 1)
	script_push(&s, Spec{kind = .Failure, err = .Decode})
	sc := [2]Script{{}, s}
	out := run_drive(rq(8, false, false), sc[:], &env)
	testing.expect_value(t, out.kind, Outcome_Kind.Failed)
	testing.expect_value(t, out.err, Error.Decode)
	testing.expect_value(t, env.n_shown, 0)
	testing.expect_value(t, env.n_rel, 2) // both scanned leases were released
	testing.expect_value(t, env.closes, 2)
}

@(test)
test_failures_and_rejected_show :: proc(t: ^testing.T) {
	env := env_new()
	sc := [1]Script{script_open_fail(.Truncated)}
	out := run_drive(rq(0, true, true), sc[:], &env)
	testing.expect_value(t, out.kind, Outcome_Kind.Failed)
	testing.expect_value(t, out.err, Error.Truncated)
	testing.expect_value(t, env.n_shown, 0)
	testing.expect_value(t, env.closes, 0)

	env2 := env_new()
	s := script_frames(0, 0)
	script_push(&s, Spec{kind = .Failure, err = .Truncated})
	sc2 := [1]Script{s}
	out2 := run_drive(rq(0, true, true), sc2[:], &env2)
	testing.expect_value(t, out2.kind, Outcome_Kind.Failed)
	testing.expect(t, shown_is(&env2, []u64{0})) // the valid frame was acknowledged first

	env3 := env_new()
	env3.reject = true
	sc3 := [1]Script{script_frames(0, 1)}
	out3 := run_drive(rq(0, true, true), sc3[:], &env3)
	testing.expect_value(t, out3.kind, Outcome_Kind.Stopped)
	testing.expect_value(t, env3.n_shown, 0)
	testing.expect_value(t, env3.closes, 1)
}

@(test)
test_cancellation_after_open :: proc(t: ^testing.T) {
	env := env_new()
	env.cancel_after = 0
	sc := [1]Script{script_frames(0, 1)}
	out := run_drive(rq(0, true, true), sc[:], &env)
	testing.expect_value(t, out.kind, Outcome_Kind.Stopped)
	testing.expect_value(t, env.closes, 1) // a successful open always closes
	testing.expect_value(t, env.n_shown, 0)
}

@(test)
test_wake_201_vs_first_sample_201 :: proc(t: ^testing.T) {
	setup :: proc(sample: u64) -> (Drive, Action) {
		req := rq(0, true, true, true)
		d := drive_init(req)
		_ = advance(&d, Input{kind = .Start})
		_ = advance(&d, Input{kind = .Opened})
		_ = advance(&d, Input{kind = .Item, item = .Frame, slot = 0, pts_ms = 0})
		_ = advance(&d, Input{kind = .Ack, accepted = true})
		a := advance(&d, Input{kind = .Item, item = .Frame, slot = 1, pts_ms = 100, elapsed_ms = sample})
		return d, a
	}
	// Sampled early at 99: wait one millisecond, then Wake at 201 shows at once.
	d, a := setup(99)
	testing.expect_value(t, a.kind, Action_Kind.Wait)
	testing.expect_value(t, a.slot, u64(1))
	testing.expect_value(t, a.wait_ms, u64(1))
	a = advance(&d, Input{kind = .Wake, elapsed_ms = 201})
	testing.expect_value(t, a.kind, Action_Kind.Show)
	testing.expect_value(t, a.slot, u64(1))
	// An early Wake repeats Wait for the remainder.
	d2, a2 := setup(50)
	testing.expect_value(t, a2.kind, Action_Kind.Wait)
	testing.expect_value(t, a2.wait_ms, u64(10))
	a2 = advance(&d2, Input{kind = .Wake, elapsed_ms = 60})
	testing.expect_value(t, a2.kind, Action_Kind.Wait)
	testing.expect_value(t, a2.wait_ms, u64(10))
	// First sampled at 201 and unpinned: lookahead.
	d3, a3 := setup(201)
	testing.expect_value(t, a3.kind, Action_Kind.Read)
	testing.expect_value(t, d3.mode, Read_Mode.Lookahead)
}

@(test)
test_clock_drift_3hz :: proc(t: ^testing.T) {
	info := Info {
		w           = 1,
		h           = 1,
		rate        = 3,
		duration_ms = 3000,
	}
	req := Request {
		start_slot    = 0,
		estimated_end = 8,
		playing       = true,
		info          = info,
	}
	env := env_new()
	sc := [1]Script{script_frames(0, 8)}
	out := run_drive(req, sc[:], &env)
	testing.expect_value(t, out.kind, Outcome_Kind.Ended)
	testing.expect_value(t, env.n_shown, 9)
	for i in 0 ..< env.n_shown {
		want, _ := grid_ms(u64(i), 3)
		testing.expect_value(t, env.show_at[i], want) // no cumulative rounding
	}
	testing.expect_value(t, env.now, u64(2666))
	testing.expect(t, env.n_wait >= 8)
}

@(test)
test_discontinuities :: proc(t: ^testing.T) {
	run_case :: proc(t: ^testing.T, req: Request, s: Script, want: Error, shown: int) {
		env := env_new()
		sc := [1]Script{s}
		out := run_drive(req, sc[:], &env)
		testing.expect_value(t, out.kind, Outcome_Kind.Failed)
		testing.expect_value(t, out.err, want)
		testing.expect_value(t, env.n_shown, shown)
		testing.expect_value(t, env.closes, 1)
	}
	// missing slot
	s1 := script_frames(0, 0)
	script_push(&s1, Spec{kind = .Frame, slot = 2})
	run_case(t, rq(0, true, true), s1, .Discontinuity, 1)
	// duplicate
	s2 := script_frames(0, 0)
	script_push(&s2, Spec{kind = .Frame, slot = 0})
	run_case(t, rq(0, true, true), s2, .Discontinuity, 1)
	// reversal
	s3 := script_frames(0, 1)
	script_push(&s3, Spec{kind = .Frame, slot = 0})
	run_case(t, rq(0, true, true), s3, .Discontinuity, 2)
	// timestamp inconsistent with the grid
	s4 := script_frames(0, 0)
	script_push(&s4, Spec{kind = .Frame, slot = 1, own_pts = true, pts = 101})
	run_case(t, rq(0, true, true), s4, .Discontinuity, 1)
	// wrong first slot
	s5 := Script{}
	script_push(&s5, Spec{kind = .Frame, slot = 4})
	run_case(t, rq(3, true, true), s5, .Discontinuity, 0)
	// no frame after maxu64
	info1 := Info {
		w           = 1,
		h           = 1,
		rate        = 1,
		duration_ms = 1,
	}
	big := Request {
		start_slot = max(u64),
		playing    = true,
		exact_end  = true,
		info       = info1,
	}
	s6 := Script{}
	script_push(&s6, Spec{kind = .Frame, slot = max(u64), own_pts = true, pts = max(u64)})
	s7 := s6
	script_push(&s6, Spec{kind = .Frame, slot = 0, own_pts = true, pts = 0})
	run_case(t, big, s6, .Overflow, 1)
	// but EOF at maxu64 is fine
	env := env_new()
	sc := [1]Script{s7}
	out := run_drive(big, sc[:], &env)
	testing.expect_value(t, out.kind, Outcome_Kind.Ended)
	testing.expect(t, out.last.present && out.last.value == max(u64))
	// zero rate fails before any open
	bad := rq(0, true, true)
	bad.info.rate = 0
	env2 := env_new()
	out2 := run_drive(bad, nil, &env2)
	testing.expect_value(t, out2.kind, Outcome_Kind.Failed)
	testing.expect_value(t, out2.err, Error.Metadata)
	testing.expect_value(t, env2.n_opens, 0)
}

@(test)
test_zero_duration :: proc(t: ^testing.T) {
	info := Info {
		w           = 1,
		h           = 1,
		rate        = 10,
		duration_ms = 0,
	}
	// paused, nonempty: one frame, then the read past the estimate hits EOF
	req := Request {
		start_slot = 0,
		info       = info,
	}
	env := env_new()
	sc := [1]Script{script_frames(0, 0)}
	out := run_drive(req, sc[:], &env)
	testing.expect_value(t, out.kind, Outcome_Kind.Ended)
	testing.expect(t, out.last.present && out.last.value == 0)
	testing.expect(t, shown_is(&env, []u64{0}))
	// playing with multiple real frames plays them all without a synthesized end
	req.playing = true
	env2 := env_new()
	sc2 := [1]Script{script_frames(0, 2)}
	out2 := run_drive(req, sc2[:], &env2)
	testing.expect_value(t, out2.kind, Outcome_Kind.Ended)
	testing.expect(t, shown_is(&env2, []u64{0, 1, 2}))
	// empty with an exact end is directly unavailable
	req.exact_end = true
	env3 := env_new()
	sc3 := [1]Script{{}}
	out3 := run_drive(req, sc3[:], &env3)
	testing.expect_value(t, out3.kind, Outcome_Kind.Ended)
	testing.expect(t, !out3.last.present)
	testing.expect_value(t, env3.n_opens, 1)
}

@(test)
test_backward_clock_clamped :: proc(t: ^testing.T) {
	d := drive_init(rq(0, true, true, true))
	_ = advance(&d, Input{kind = .Start})
	_ = advance(&d, Input{kind = .Opened, elapsed_ms = 500})
	testing.expect_value(t, d.elapsed_ms, u64(500))
	// A backward sample never moves the clock back.
	a := advance(&d, Input{kind = .Item, item = .Frame, slot = 0, pts_ms = 0, elapsed_ms = 100})
	testing.expect_value(t, d.elapsed_ms, u64(500))
	testing.expect_value(t, a.kind, Action_Kind.Show) // the pinned first frame is late but survives
	_ = advance(&d, Input{kind = .Ack, accepted = true, elapsed_ms = 0})
	testing.expect_value(t, d.elapsed_ms, u64(500))
	_ = advance(&d, Input{kind = .Item, item = .Frame, slot = 1, pts_ms = 100, elapsed_ms = 20})
	testing.expect_value(t, d.elapsed_ms, u64(500))
}
