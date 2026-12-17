#+test
package media_playback

import "core:sync"
import "core:testing"
import "core:time"
import "../rich"

// join_retry calls join_destroy exactly once. Threaded shutdown drains inside the join, so
// Busy is reported only for a held lease or a manual job, never spuriously.
join_retry :: proc(s: ^Session) -> Status_Kind {
	return join_destroy(s).kind
}

Hook_Ctx :: struct {
	s:      ^Session,
	n:      int,
	at:     int,
	status: Status,
}

pause_at_show :: proc(data: rawptr, stage: Stage) {
	h := cast(^Hook_Ctx)data
	if stage == .Before_Show {
		h.n += 1
		if h.n == h.at {
			h.status = pause(h.s)
		}
	}
}

// copy_items copies the element rows; their strings borrow from the store.
copy_items :: proc(fx: ^Fixture) -> []rich.Rich_Element {
	els := rich.elements(&fx.store)
	items := make([]rich.Rich_Element, len(els))
	copy(items, els)
	return items
}

@(test)
test_session_play_pause_seek_step :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	run: Run
	s: Session
	ready_session(t, &s, &f, &fx, &run)

	v := row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Ready)
	testing.expect_value(t, v.rate, u32(10))
	testing.expect_value(t, v.last_slot, u64(9))
	testing.expect_value(t, v.position_slot, u64(0))
	testing.expect_value(t, snapshot(&s).phase, Phase.Idle)
	testing.expect_value(t, snapshot(&s).binding_gen, u64(1))

	// seek: Loading with the target position, then one frame and a stop
	testing.expect_value(t, seek_ms(&s, 500).kind, Status_Kind.OK)
	v = row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Loading)
	testing.expect_value(t, v.position_slot, u64(5))
	sn := snapshot(&s)
	testing.expect_value(t, sn.phase, Phase.Decoding)
	testing.expect_value(t, sn.kind, Job_Kind.Seek)
	testing.expect(t, sn.current == sn.pending && sn.current.request_gen == 2)
	testing.expect_value(t, sn.sequence, u64(1))
	testing.expect_value(t, manual_run(&s, &run).kind, Status_Kind.OK)
	v = row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Ready)
	testing.expect_value(t, v.position_slot, u64(5))
	sn = snapshot(&s)
	testing.expect(t, sn.shown_slot.present && sn.shown_slot.value == 5)
	testing.expect(t, sn.last_ack.present && sn.last_ack.value == 5)
	testing.expect_value(t, sn.outcome.kind, Outcome_Kind.Stopped)
	testing.expect_value(t, sn.phase, Phase.Idle)
	testing.expect_value(t, sn.lease_balance, u8(1))
	testing.expect_value(t, ld(&f.made) - ld(&f.released), 1)

	// step forward and backward use the displayed slot
	testing.expect_value(t, step(&s, .Forward).kind, Status_Kind.OK)
	testing.expect_value(t, row(&fx, fx.a).position_slot, u64(5))
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Loading)
	testing.expect_value(t, manual_run(&s, &run).kind, Status_Kind.OK)
	testing.expect_value(t, row(&fx, fx.a).position_slot, u64(6))
	testing.expect_value(t, step(&s, .Backward).kind, Status_Kind.OK)
	testing.expect_value(t, manual_run(&s, &run).kind, Status_Kind.OK)
	testing.expect_value(t, row(&fx, fx.a).position_slot, u64(5))

	// play to the natural end
	testing.expect_value(t, play(&s).kind, Status_Kind.OK)
	v = row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Loading)
	testing.expect_value(t, v.resume_state, rich.Playback_State.Playing)
	testing.expect_value(t, manual_run(&s, &run).kind, Status_Kind.OK)
	v = row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Ended)
	testing.expect_value(t, v.position_slot, u64(9))
	testing.expect(t, v.last_slot_exact)
	sn = snapshot(&s)
	testing.expect_value(t, sn.outcome.kind, Outcome_Kind.Ended)
	testing.expect(t, sn.outcome.last.present && sn.outcome.last.value == 9)
	testing.expect_value(t, sn.lease_balance, u8(1))
	testing.expect_value(t, ld(&f.made) - ld(&f.released), 1)

	// pause in the middle of a restart
	testing.expect_value(t, play(&s).kind, Status_Kind.OK)
	hc := Hook_Ctx {
		s  = &s,
		at = 3,
	}
	run.hook = pause_at_show
	run.hook_data = &hc
	testing.expect_value(t, manual_run(&s, &run).kind, Status_Kind.OK)
	run.hook = nil
	testing.expect_value(t, hc.status.kind, Status_Kind.OK)
	v = row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Paused)
	testing.expect_value(t, v.position_slot, u64(1))
	testing.expect_value(t, snapshot(&s).phase, Phase.Idle)
	testing.expect_value(t, ld(&f.made) - ld(&f.released), 1)
	finish_session(t, &s)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
}

@(test)
test_ended_restart :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 300, 3)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	run: Run
	s: Session
	ready_session(t, &s, &f, &fx, &run)
	testing.expect_value(t, play(&s).kind, Status_Kind.OK)
	_ = manual_run(&s, &run)
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Ended)
	testing.expect_value(t, row(&fx, fx.a).last_slot, u64(2))
	testing.expect_value(t, play(&s).kind, Status_Kind.OK)
	v := row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Loading)
	testing.expect_value(t, v.position_slot, u64(0)) // Ended restarts at zero
	_ = manual_run(&s, &run)
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Ended)
	testing.expect_value(t, f.n_opens, 2)
	testing.expect_value(t, f.opens[0], u64(0))
	testing.expect_value(t, f.opens[1], u64(0))
	finish_session(t, &s)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
}

@(test)
test_ended_step_then_play :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	run: Run
	s: Session
	ready_session(t, &s, &f, &fx, &run)
	testing.expect_value(t, seek_ms(&s, 900).kind, Status_Kind.OK)
	_ = manual_run(&s, &run)
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Ended)
	testing.expect_value(t, row(&fx, fx.a).position_slot, u64(9))

	// Ended -> backward step: Paused intent, position stays at the display.
	testing.expect_value(t, step(&s, .Backward).kind, Status_Kind.OK)
	v := row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Loading)
	testing.expect_value(t, v.position_slot, u64(9))
	testing.expect_value(t, v.resume_state, rich.Playback_State.Paused)

	// play before acknowledgment: position is the step target throughout Loading
	testing.expect_value(t, play(&s).kind, Status_Kind.OK)
	v = row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Loading)
	testing.expect_value(t, v.position_slot, u64(8))
	testing.expect_value(t, v.resume_state, rich.Playback_State.Playing)
	_ = manual_run(&s, &run)
	v = row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Ended)
	testing.expect_value(t, v.position_slot, u64(9))
	finish_session(t, &s)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
}

@(test)
test_step_overflow_rollback :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	run: Run
	s: Session
	ready_session(t, &s, &f, &fx, &run)
	// A display at the largest slot cannot be reached through a real stream
	// without an exact end; set it directly (package-private) for the check.
	impl := impl_of(&s)
	impl.shown_slot = rich.Opt(u64){true, max(u64)}
	before_row := row(&fx, fx.a)
	before := snapshot(&s)
	st := step(&s, .Forward)
	testing.expect_value(t, st.kind, Status_Kind.Failed)
	testing.expect_value(t, st.err, Error.Overflow)
	after := snapshot(&s)
	testing.expect(t, row(&fx, fx.a) == before_row)
	testing.expect(t, after.current == before.current && after.pending == before.pending)
	testing.expect_value(t, after.request_gen, before.request_gen)
	testing.expect_value(t, after.phase, before.phase)
	// Backward saturating arithmetic is unaffected.
	testing.expect_value(t, step(&s, .Backward).kind, Status_Kind.OK)
	impl.shown_slot = {}
	finish_session(t, &s)
}

@(test)
test_dispose_during_loading :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	run: Run
	s: Session
	ready_session(t, &s, &f, &fx, &run)
	testing.expect_value(t, play(&s).kind, Status_Kind.OK)
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Loading)
	// Dispose is a pure detach: the row is left exactly as it is.
	dispose(&s)
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Loading)
	testing.expect_value(t, snapshot(&s).phase, Phase.Disposed)
	testing.expect_value(t, snapshot(&s).pending, Identity{})
	testing.expect_value(t, play(&s).kind, Status_Kind.Disposed)
	testing.expect_value(t, pump(&s).kind, Status_Kind.Disposed)
	_, ast := acquire_frame(&s)
	testing.expect_value(t, ast.kind, Status_Kind.Disposed)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.Protocol)
	dispose(&s) // idempotent
	testing.expect_value(t, join_retry(&s), Status_Kind.OK)

	// Cancelling first settles Loading.
	s2: Session
	ready_session(t, &s2, &f, &fx, &run)
	testing.expect_value(t, play(&s2).kind, Status_Kind.OK)
	testing.expect_value(t, cancel(&s2).kind, Status_Kind.OK)
	v := row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Paused)
	testing.expect_value(t, snapshot(&s2).phase, Phase.Idle)
	testing.expect_value(t, snapshot(&s2).pending, Identity{})
	finish_session(t, &s2)
}

@(test)
test_stale_publication_rejected :: proc(t: ^testing.T) {
	// A stale request can have exactly the same sequence as the new probe.
	// Rejection must leave the current probe's publication permission intact.
	{
		f: Fake
		fake_init(&f, 10, 1000, 10)
		fx: Fixture
		fixture_init(t, &fx, "clip.mov")
		defer fixture_destroy(&fx)
		s: Session
		testing.expect_value(t, session_init_manual(&s, fake_source(&f), {}, context.allocator), Error.None)
		testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
		job, status := take_work(&s)
		testing.expect_value(t, status.kind, Status_Kind.OK)
		info, err := job.source.probe(job.source.ctx, job.path, job.output, job.token)
		current := job_event(&job, info, err)
		stale := current
		stale.id.request_gen -= 1
		rejected := deliver(&s, &stale)
		testing.expect(t, !rejected.accepted, "wrong request accepted at matching sequence")
		testing.expect_value(t, snapshot(&s).phase, Phase.Probing)
		testing.expect_value(t, snapshot(&s).sequence, current.sequence)
		ack := deliver(&s, &current)
		testing.expect(t, ack.accepted)
		testing.expect_value(t, snapshot(&s).sequence, u64(0))
		job_release(&job)
		finish_session(t, &s)
	}

	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	run: Run
	s: Session
	ready_session(t, &s, &f, &fx, &run)
	testing.expect_value(t, seek_ms(&s, 300).kind, Status_Kind.OK)
	hc := Hook_Ctx {
		s  = &s,
		at = 1,
	}
	run.hook = pause_at_show
	run.hook_data = &hc
	_ = manual_run(&s, &run)
	run.hook = nil
	testing.expect_value(t, hc.status.kind, Status_Kind.OK)
	testing.expect(t, run.stale >= 1)
	testing.expect_value(t, run.accepted, 0)
	v := row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Ready)
	testing.expect_value(t, v.position_slot, u64(0)) // frame 3 never published
	sn := snapshot(&s)
	testing.expect(t, !sn.last_ack.present)
	testing.expect(t, !sn.shown_slot.present)
	testing.expect_value(t, sn.lease_balance, u8(0))
	testing.expect_value(t, ld(&f.made), ld(&f.released))
	testing.expect_value(t, ld(&f.closes), 1)
	finish_session(t, &s)
}

@(test)
test_duplicate_completion :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	run: Run
	s: Session
	ready_session(t, &s, &f, &fx, &run)
	testing.expect_value(t, seek_ms(&s, 500).kind, Status_Kind.OK)
	_ = manual_run(&s, &run)
	v1 := row(&fx, fx.a)
	sn1 := snapshot(&s)
	dup := run.last_finish
	testing.expect_value(t, dup.kind, Event_Kind.Finish)
	ack := deliver(&s, &dup)
	testing.expect(t, !ack.accepted)
	testing.expect_value(t, ack.status.kind, Status_Kind.Stale)
	testing.expect(t, row(&fx, fx.a) == v1)
	sn2 := snapshot(&s)
	testing.expect_value(t, sn2.phase, sn1.phase)
	testing.expect_value(t, sn2.sequence, sn1.sequence)
	testing.expect_value(t, sn2.outcome.kind, sn1.outcome.kind)
	finish_session(t, &s)
}

@(test)
test_busy_join :: proc(t: ^testing.T) {
	testing.expect(t, !join_ready(nil))
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	run: Run
	s: Session
	ready_session(t, &s, &f, &fx, &run)
	testing.expect(t, !join_ready(&s))
	testing.expect_value(t, seek_ms(&s, 200).kind, Status_Kind.OK)
	_ = manual_run(&s, &run)
	fr, ast := acquire_frame(&s)
	testing.expect_value(t, ast.kind, Status_Kind.OK)
	testing.expect_value(t, fr.slot, u64(2))
	_, ast2 := acquire_frame(&s)
	testing.expect_value(t, ast2.kind, Status_Kind.Busy)
	testing.expect(t, snapshot(&s).consumer_held)
	dispose(&s)
	testing.expect(t, !join_ready(&s))
	testing.expect_value(t, join_destroy(&s).kind, Status_Kind.Busy)
	release_frame(&fr)
	testing.expect(t, join_ready(&s))
	testing.expect_value(t, join_retry(&s), Status_Kind.OK)
	testing.expect(t, !join_ready(&s))
	testing.expect_value(t, ld(&f.made), ld(&f.released))

	// A manual job that was taken but not released also keeps join busy.
	f2: Fake
	fake_init(&f2, 10, 1000, 10)
	s2: Session
	ready_session(t, &s2, &f2, &fx, &run)
	testing.expect_value(t, seek_ms(&s2, 200).kind, Status_Kind.OK)
	job, tst := take_work(&s2)
	testing.expect_value(t, tst.kind, Status_Kind.OK)
	_, tst2 := take_work(&s2)
	testing.expect_value(t, tst2.kind, Status_Kind.Busy)
	dispose(&s2)
	testing.expect(t, !join_ready(&s2))
	testing.expect_value(t, join_destroy(&s2).kind, Status_Kind.Busy)
	job_release(&job)
	testing.expect(t, join_ready(&s2))
	testing.expect_value(t, join_destroy(&s2).kind, Status_Kind.OK)
}

@(test)
test_release_after_dispose :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	run: Run
	s: Session
	ready_session(t, &s, &f, &fx, &run)
	testing.expect_value(t, seek_ms(&s, 400).kind, Status_Kind.OK)
	_ = manual_run(&s, &run)
	fr, ast := acquire_frame(&s)
	testing.expect_value(t, ast.kind, Status_Kind.OK)
	dispose(&s)
	// the consumer still owns its reference; the display reference is gone
	testing.expect_value(t, ld(&f.released), 0)
	testing.expect_value(t, snapshot(&s).lease_balance, u8(1))
	release_frame(&fr)
	testing.expect(t, fr.release == nil)
	testing.expect_value(t, ld(&f.released), 1)
	release_frame(&fr) // safe on a zero frame
	testing.expect_value(t, ld(&f.released), 1)
	testing.expect_value(t, join_retry(&s), Status_Kind.OK)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
}

@(test)
test_allocator_failure :: proc(t: ^testing.T) {
	for n in 1 ..= 6 {
		f: Fake
		fake_init(&f, 10, 1000, 10)
		fx: Fixture
		fixture_init(t, &fx, "clip.mov")
		fs := Fail_State {
			backing = context.allocator,
		}
		alloc := fail_allocator(&fs)
		arm(&fs, n)
		s: Session
		run: Run
		ierr := session_init_manual(&s, fake_source(&f), {}, alloc)
		if ierr == .None {
			berr := bind(&s, &fx.store, fx.a)
			if berr == .None {
				_ = manual_run(&s, &run)
				_ = seek_ms(&s, 300)
				_ = manual_run(&s, &run)
			} else {
				testing.expect_value(t, berr, Error.Allocation)
				testing.expect_value(t, snapshot(&s).phase, Phase.Detached)
			}
			dispose(&s)
			testing.expect_value(t, join_retry(&s), Status_Kind.OK)
		} else {
			testing.expect_value(t, ierr, Error.Allocation)
			testing.expect(t, s.impl == nil)
		}
		disarm(&fs)
		testing.expect_value(t, ld(&f.made), ld(&f.released))
		fixture_destroy(&fx)
	}

	// A worker-side allocation failure fails the job with Allocation and
	// clears the row for the poster fallback.
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	fs := Fail_State {
		backing = context.allocator,
	}
	alloc := fail_allocator(&fs)
	s: Session
	run: Run
	testing.expect_value(t, session_init_manual(&s, fake_source(&f), {}, alloc), Error.None)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	_ = manual_run(&s, &run)
	testing.expect_value(t, seek_ms(&s, 300).kind, Status_Kind.OK)
	arm(&fs, 1) // the first allocation is the worker's stream allocation
	_ = manual_run(&s, &run)
	disarm(&fs)
	v := row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Unavailable)
	testing.expect_value(t, v.reason, error_text(.Allocation))
	sn := snapshot(&s)
	testing.expect_value(t, sn.phase, Phase.Unavailable)
	testing.expect_value(t, sn.outcome.kind, Outcome_Kind.Failed)
	testing.expect_value(t, sn.outcome.err, Error.Allocation)
	// ordinary controls cannot revive Unavailable
	testing.expect_value(t, play(&s).kind, Status_Kind.Not_Ready)
	finish_session(t, &s)
}

@(test)
test_probe_validation :: proc(t: ^testing.T) {
	// Explicit zero, partial and over-limit outputs are rejected at init.
	f: Fake
	fake_init(&f, 10, 1000, 10)
	bad_outputs := [?]Output {
		{w = some32(2)},
		{h = some32(2)},
		{w = some32(0), h = some32(1)},
		{w = some32(1), h = some32(0)},
		{rate = some32(0)},
		{w = some32(65536), h = some32(65536)},
	}
	for o in bad_outputs {
		s: Session
		e := session_init_manual(&s, fake_source(&f), o, context.allocator)
		testing.expect(t, e != .None)
		testing.expect(t, s.impl == nil)
	}
	s0: Session
	testing.expect_value(t, session_init_manual(&s0, Source{}, {}, context.allocator), Error.Protocol)

	// Probe results that disagree with the explicit output or are unusable
	// fail before rich.loaded.
	Case :: struct {
		out:  Output,
		info: Info,
		want: Error,
	}
	cases := [?]Case {
		{Output{w = some32(2), h = some32(2)}, Info{w = 1, h = 1, rate = 10, duration_ms = 1000}, .Metadata},
		{Output{rate = some32(5)}, Info{w = 1, h = 1, rate = 10, duration_ms = 1000}, .Metadata},
		{Output{}, Info{w = 1, h = 1, rate = 0, duration_ms = 1000}, .Metadata},
		{Output{}, Info{w = 0, h = 1, rate = 10, duration_ms = 1000}, .Metadata},
		{Output{}, Info{w = 65536, h = 65536, rate = 10, duration_ms = 1000}, .Overflow},
	}
	for c in cases {
		fx: Fixture
		fixture_init(t, &fx, "clip.mov")
		g: Fake
		fake_init(&g, 10, 1000, 10)
		g.info = c.info
		s: Session
		run: Run
		testing.expect_value(t, session_init_manual(&s, fake_source(&g), c.out, context.allocator), Error.None)
		testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
		_ = manual_run(&s, &run)
		v := row(&fx, fx.a)
		testing.expect_value(t, v.state, rich.Playback_State.Unavailable)
		testing.expect_value(t, v.reason, error_text(c.want))
		testing.expect_value(t, v.rate, u32(0)) // never loaded
		testing.expect_value(t, snapshot(&s).phase, Phase.Unavailable)
		testing.expect_value(t, snapshot(&s).diagnostic, c.want)
		testing.expect_value(t, snapshot(&s).outcome.kind, Outcome_Kind.Failed)
		testing.expect_value(t, snapshot(&s).outcome.err, c.want)
		testing.expect_value(t, snapshot(&s).sequence, u64(0))
		testing.expect_value(t, play(&s).kind, Status_Kind.Not_Ready)
		finish_session(t, &s)
		fixture_destroy(&fx)
	}

	// A provider probe error also fails the row.
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	g: Fake
	fake_init(&g, 10, 1000, 10)
	g.probe_err = .Unsupported
	s: Session
	run: Run
	testing.expect_value(t, session_init_manual(&s, fake_source(&g), {}, context.allocator), Error.None)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	// pause leaves a probe running and reports Not_Ready
	testing.expect_value(t, pause(&s).kind, Status_Kind.Not_Ready)
	testing.expect_value(t, snapshot(&s).phase, Phase.Probing)
	_ = manual_run(&s, &run)
	testing.expect_value(t, row(&fx, fx.a).reason, error_text(.Unsupported))
	finish_session(t, &s)
}

@(test)
test_real_video_row_identity :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	run: Run
	s: Session
	testing.expect_value(t, session_init_manual(&s, fake_source(&f), {}, context.allocator), Error.None)
	// a non-video and an unknown ID are rejected without touching the session
	testing.expect_value(t, bind(&s, &fx.store, fx.img), Error.Invalid_Element)
	testing.expect_value(t, bind(&s, &fx.store, 9999), Error.Invalid_Element)
	testing.expect_value(t, snapshot(&s).phase, Phase.Detached)
	testing.expect_value(t, play(&s).kind, Status_Kind.Not_Ready)

	other_before := row(&fx, fx.b)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	testing.expect_value(t, snapshot(&s).element_id, fx.a)
	_ = manual_run(&s, &run)
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Ready)
	testing.expect_value(t, play(&s).kind, Status_Kind.OK)
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Loading)
	testing.expect(t, row(&fx, fx.b) == other_before) // the same-path sibling is untouched
	testing.expect_value(t, cancel(&s).kind, Status_Kind.OK)

	// Row relocation: identical replacement keeps the binding valid.
	text := rich.buffer_text(&fx.buf)
	items := copy_items(&fx)
	testing.expect_value(t, rich.replace_elements(&fx.store, text, items), rich.Error.None)
	delete(items) // its strings borrowed the replaced store rows
	testing.expect_value(t, pause(&s).kind, Status_Kind.OK)
	testing.expect_value(t, seek_ms(&s, 300).kind, Status_Kind.OK)
	_ = manual_run(&s, &run)
	testing.expect_value(t, row(&fx, fx.a).position_slot, u64(3))
	testing.expect(t, row(&fx, fx.b) == other_before)

	// A source change is detected on the next command; nothing is written.
	items = copy_items(&fx)
	for &it in items {
		if it.id == fx.a {
			it.media = rich.Video {
				src = "other.mov",
			}
		}
	}
	testing.expect_value(t, rich.replace_elements(&fx.store, text, items), rich.Error.None)
	delete(items)
	changed := row(&fx, fx.a)
	testing.expect_value(t, seek_ms(&s, 100).kind, Status_Kind.Stale)
	testing.expect(t, row(&fx, fx.a) == changed)
	testing.expect_value(t, snapshot(&s).phase, Phase.Detached)
	testing.expect_value(t, snapshot(&s).current, Identity{})

	// Rebind the sibling (identical path) with a fresh probe, then remove it.
	testing.expect_value(t, bind(&s, &fx.store, fx.b), Error.None)
	testing.expect_value(t, snapshot(&s).binding_gen, u64(2))
	_ = manual_run(&s, &run)
	testing.expect_value(t, row(&fx, fx.b).state, rich.Playback_State.Ready)
	items = copy_items(&fx)
	kept := make([dynamic]rich.Rich_Element)
	for it in items {
		if it.id != fx.b {
			append(&kept, it)
		}
	}
	testing.expect_value(t, rich.replace_elements(&fx.store, text, kept[:]), rich.Error.None)
	delete(kept)
	delete(items)
	testing.expect_value(t, play(&s).kind, Status_Kind.Stale)
	testing.expect_value(t, snapshot(&s).phase, Phase.Detached)
	finish_session(t, &s)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
}

@(test)
test_replace_during_blocked_read :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	f.block_slot = 3
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	s: Session
	testing.expect_value(t, session_init(&s, fake_source(&f), {}, context.allocator), Error.None)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	testing.expect(t, wait_until(&s, is_idle))
	testing.expect_value(t, seek_ms(&s, 300).kind, Status_Kind.OK)
	testing.expect(t, sync.sema_wait_with_timeout(&f.reached, 5 * time.Second)) // worker is blocked in read
	// Replace while blocked: the interrupt wakes the old read independently.
	testing.expect_value(t, seek_ms(&s, 100).kind, Status_Kind.OK)
	ok := wait_until(&s, proc(sn: Snapshot) -> bool {
		return sn.phase == .Idle && sn.last_ack.present && sn.last_ack.value == 1 && sn.outcome.kind == .Stopped
	})
	testing.expect(t, ok)
	v := row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Ready)
	testing.expect_value(t, v.position_slot, u64(1)) // slot 3 was never published
	testing.expect_value(t, snapshot(&s).request_gen, u64(3))
	testing.expect_value(t, ld(&f.closes), 2)
	testing.expect_value(t, f.n_opens, 2)
	testing.expect(t, ld(&f.isignals) >= 1)
	testing.expect_value(t, ld(&f.ireleases), 1)
	dispose(&s)
	testing.expect_value(t, join_retry(&s), Status_Kind.OK)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
}

@(test)
test_replacements_stress :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	f.block_slot = 3
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	s: Session
	testing.expect_value(t, session_init(&s, fake_source(&f), {}, context.allocator), Error.None)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	testing.expect(t, wait_until(&s, is_idle))
	// retain a display for the whole run
	testing.expect_value(t, seek_ms(&s, 100).kind, Status_Kind.OK)
	testing.expect(t, wait_until(&s, proc(sn: Snapshot) -> bool {
		return sn.phase == .Idle && sn.shown_slot.present && sn.outcome.kind == .Stopped
	}))
	held, hst := acquire_frame(&s)
	testing.expect_value(t, hst.kind, Status_Kind.OK)
	testing.expect_value(t, held.slot, u64(1))

	failures := 0
	max_occupied := u8(0)
	for i in 0 ..< 10000 {
		if seek_ms(&s, 300).kind != .OK {
			failures += 1
		}
		// Exercise replacement of a registered interrupt even if the owner
		// can enqueue the entire burst before the worker gets a timeslice.
		if i == 0 {
			testing.expect(t, sync.sema_wait_with_timeout(&f.reached, 5 * time.Second))
		}
		_ = pump(&s)
		if i % 500 == 0 {
			max_occupied = max(max_occupied, snapshot(&s).occupied_slots)
		}
	}
	testing.expect_value(t, failures, 0)
	sn := snapshot(&s)
	testing.expect(t, max_occupied <= 4 && sn.occupied_slots <= 4)
	testing.expect(t, sn.consumer_held)
	testing.expect_value(t, sn.request_gen, u64(10002))
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Loading)
	dispose(&s)
	release_frame(&held)
	testing.expect_value(t, join_retry(&s), Status_Kind.OK)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
	testing.expect(t, ld(&f.isignals) >= 1)
	testing.expect(t, ld(&f.ireleases) >= 1)
}
