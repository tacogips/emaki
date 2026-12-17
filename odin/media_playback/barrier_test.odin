#+test
package media_playback

// Review regressions: deterministic executor-stage barriers, blocked provider calls on
// threaded sessions, stale publication, destroyed stores, malformed buffers and failure
// injection into both the session allocator and the rich store allocator.

import "base:intrinsics"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "../rich"

Stage_Ctx :: struct {
	s:         ^Session,
	fx:        ^Fixture,
	stage:     Stage,
	action:    int, // 0 replace by seek, 1 pause, 2 dispose, 3 dispose and destroy the store
	fired:     bool,
	destroyed: bool,
}

stage_hook :: proc(data: rawptr, stage: Stage) {
	h := cast(^Stage_Ctx)data
	if h.fired || stage != h.stage {
		return
	}
	h.fired = true
	switch h.action {
	case 0:
		_ = seek_ms(h.s, 100)
	case 1:
		_ = pause(h.s)
	case 2:
		dispose(h.s)
	case 3:
		dispose(h.s)
		fixture_destroy(h.fx)
		h.destroyed = true
	}
}

// A replacement or pause that lands at each executor stage (before open, read, Show and
// Finish) leaves the old request unable to publish and balances every close and release.
@(test)
test_stage_barriers_replace_and_pause :: proc(t: ^testing.T) {
	for action in 0 ..< 2 {
		for stage in Stage {
			f: Fake
			fake_init(&f, 10, 1000, 10)
			fx: Fixture
			fixture_init(t, &fx, "clip.mov")
			run: Run
			s: Session
			ready_session(t, &s, &f, &fx, &run)
			testing.expect_value(t, seek_ms(&s, 300).kind, Status_Kind.OK)
			hc := Stage_Ctx {
				s      = &s,
				fx     = &fx,
				stage  = stage,
				action = action,
			}
			run.hook = stage_hook
			run.hook_data = &hc
			_ = manual_run(&s, &run)
			run.hook = nil
			testing.expect(t, hc.fired)
			v := row(&fx, fx.a)
			if action == 0 {
				// the replacement is the only current request and has not run yet
				testing.expect_value(t, v.state, rich.Playback_State.Loading)
				testing.expect_value(t, v.position_slot, u64(1))
				testing.expect_value(t, snapshot(&s).request_gen, u64(3))
				_ = manual_run(&s, &run)
				v = row(&fx, fx.a)
				testing.expect_value(t, v.state, rich.Playback_State.Ready)
				testing.expect_value(t, v.position_slot, u64(1))
				shown := snapshot(&s).shown_slot
				testing.expect(t, shown.present && shown.value == 1)
			} else {
				testing.expect_value(t, v.state, rich.Playback_State.Ready)
				want := u64(3) if stage == .Before_Finish else u64(0) // Finish follows an accepted Show
				testing.expect_value(t, v.position_slot, want)
				testing.expect_value(t, snapshot(&s).phase, Phase.Idle)
			}
			sn := snapshot(&s)
			testing.expect_value(t, ld(&f.made) - ld(&f.released), int(sn.lease_balance))
			testing.expect_value(t, ld(&f.closes), f.n_opens)
			finish_session(t, &s)
			testing.expect_value(t, ld(&f.made), ld(&f.released))
			fixture_destroy(&fx)
		}
	}
}

// Dispose at each stage, optionally destroying the rich store inside the barrier: the old
// executor continues against a destroyed store and may neither publish nor touch it.
@(test)
test_stage_barriers_dispose_destroy_store :: proc(t: ^testing.T) {
	for action in 2 ..= 3 {
		for stage in Stage {
			f: Fake
			fake_init(&f, 10, 1000, 10)
			fx: Fixture
			fixture_init(t, &fx, "clip.mov")
			run: Run
			s: Session
			ready_session(t, &s, &f, &fx, &run)
			testing.expect_value(t, seek_ms(&s, 300).kind, Status_Kind.OK)
			hc := Stage_Ctx {
				s      = &s,
				fx     = &fx,
				stage  = stage,
				action = action,
			}
			run.hook = stage_hook
			run.hook_data = &hc
			_ = manual_run(&s, &run)
			run.hook = nil
			testing.expect(t, hc.fired)
			want_accepted := 1 if stage == .Before_Finish else 0
			testing.expect_value(t, run.accepted, want_accepted)
			testing.expect_value(t, join_retry(&s), Status_Kind.OK)
			testing.expect_value(t, ld(&f.made), ld(&f.released))
			testing.expect_value(t, ld(&f.closes), f.n_opens)
			if !hc.destroyed {
				fixture_destroy(&fx)
			}
		}
	}
}

// The worker is blocked in a read, the session is disposed and the store destroyed, and
// only then is the worker released.
@(test)
test_threaded_dispose_destroy_store_before_unblock :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	f.block_slot = 3
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	s: Session
	testing.expect_value(t, session_init(&s, fake_source(&f), {}, context.allocator), Error.None)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	testing.expect(t, wait_until(&s, is_idle))
	testing.expect_value(t, seek_ms(&s, 300).kind, Status_Kind.OK)
	testing.expect(t, sync.sema_wait_with_timeout(&f.reached, 5 * time.Second))
	dispose(&s)
	// Disposal does not make a blocked worker safe to join without waiting.
	testing.expect(t, !join_ready(&s))
	fixture_destroy(&fx)
	intrinsics.atomic_store(&f.unblock, true)
	sync.sema_post(&f.proceed)
	ready := false
	for _ in 0 ..< 5000 {
		if join_ready(&s) {
			ready = true
			break
		}
		time.sleep(time.Millisecond)
	}
	testing.expect(t, ready)
	testing.expect_value(t, join_retry(&s), Status_Kind.OK)
	testing.expect(t, !join_ready(&s))
	testing.expect_value(t, ld(&f.made), ld(&f.released))
	testing.expect_value(t, ld(&f.closes), f.n_opens)
}

// Cancellation while the probe is blocked detaches immediately; the stale probe result
// cannot write the row and a fresh bind probes again.
@(test)
test_threaded_blocked_probe_cancel :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	f.block_probe = 1
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	s: Session
	testing.expect_value(t, session_init(&s, fake_source(&f), {}, context.allocator), Error.None)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	testing.expect(t, sync.sema_wait_with_timeout(&f.reached, 5 * time.Second))
	testing.expect_value(t, snapshot(&s).phase, Phase.Probing)
	testing.expect_value(t, cancel(&s).kind, Status_Kind.OK)
	testing.expect_value(t, snapshot(&s).phase, Phase.Detached)
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Unloaded)
	// the cancelled worker unwinds; its result is stale and nothing is written
	for _ in 0 ..< 50 {
		_ = pump(&s)
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Unloaded)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	testing.expect(t, wait_until(&s, is_idle))
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Ready)
	dispose(&s)
	testing.expect_value(t, join_retry(&s), Status_Kind.OK)
}

// Replacement while open is blocked: the interrupted open owes no close and the new
// request opens and publishes normally.
@(test)
test_threaded_blocked_open_replace :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	s: Session
	testing.expect_value(t, session_init(&s, fake_source(&f), {}, context.allocator), Error.None)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	testing.expect(t, wait_until(&s, is_idle))
	intrinsics.atomic_store(&f.block_open, 1)
	testing.expect_value(t, seek_ms(&s, 300).kind, Status_Kind.OK)
	testing.expect(t, sync.sema_wait_with_timeout(&f.reached, 5 * time.Second))
	testing.expect_value(t, seek_ms(&s, 100).kind, Status_Kind.OK)
	ok := wait_until(&s, is_slot1_stopped)
	testing.expect(t, ok)
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Ready)
	testing.expect_value(t, row(&fx, fx.a).position_slot, u64(1))
	testing.expect_value(t, f.n_opens, 2)
	testing.expect_value(t, ld(&f.closes), 1) // the interrupted open produced no stream
	dispose(&s)
	testing.expect_value(t, join_retry(&s), Status_Kind.OK)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
}

is_slot1_stopped :: proc(sn: Snapshot) -> bool {
	return sn.phase == .Idle && sn.last_ack.present && sn.last_ack.value == 1 && sn.outcome.kind == .Stopped
}

has_first_display :: proc(sn: Snapshot) -> bool {
	return sn.shown_slot.present
}

is_shown_stopped :: proc(sn: Snapshot) -> bool {
	return sn.phase == .Idle && sn.shown_slot.present && sn.outcome.kind == .Stopped
}

// Replacement while the recovery scan (after an overestimated seek reached EOF) is blocked.
@(test)
test_threaded_recovery_scan_replace :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 2200, 10)
	f.block_slot = 5
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	s: Session
	testing.expect_value(t, session_init(&s, fake_source(&f), {}, context.allocator), Error.None)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	testing.expect(t, wait_until(&s, is_idle))
	testing.expect_value(t, seek_ms(&s, 2200).kind, Status_Kind.OK)
	testing.expect(t, sync.sema_wait_with_timeout(&f.reached, 5 * time.Second))
	testing.expect_value(t, seek_ms(&s, 100).kind, Status_Kind.OK)
	testing.expect(t, wait_until(&s, is_slot1_stopped))
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Ready)
	testing.expect_value(t, row(&fx, fx.a).position_slot, u64(1))
	testing.expect(t, !row(&fx, fx.a).last_slot_exact) // the abandoned recovery recorded nothing
	// The retired job's unwind must not leak its recovery into the newer request.
	testing.expect_value(t, snapshot(&s).recovery_count, u8(0))
	testing.expect_value(t, f.n_opens, 3)
	testing.expect_value(t, f.opens[0], u64(21))
	testing.expect_value(t, f.opens[1], u64(0))
	testing.expect_value(t, f.opens[2], u64(1))
	testing.expect_value(t, ld(&f.closes), 3)
	dispose(&s)
	testing.expect_value(t, join_retry(&s), Status_Kind.OK)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
}

// The worker has parked a Show in the mailbox and waits for its acknowledgment while the
// owner never pumped. A replacement supersedes it; the stale Show cannot publish.
@(test)
test_threaded_queued_show_replaced :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	s: Session
	testing.expect_value(t, session_init(&s, fake_source(&f), {}, context.allocator), Error.None)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	testing.expect(t, wait_until(&s, is_idle))
	testing.expect_value(t, play(&s).kind, Status_Kind.OK)
	testing.expect(t, wait_event(&s))
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Loading)
	testing.expect(t, !snapshot(&s).shown_slot.present) // nothing was published yet
	testing.expect_value(t, seek_ms(&s, 500).kind, Status_Kind.OK)
	// A seek while Loading resumes Playing. Each pump accepts at most one
	// event, so observe the first display before pumping through EOF.
	testing.expect(t, !snapshot(&s).shown_slot.present)
	testing.expect(t, wait_until(&s, has_first_display))
	first := snapshot(&s)
	testing.expect_value(t, first.shown_slot.value, u64(5))
	testing.expect(t, first.last_ack.present && first.last_ack.value == 5)
	testing.expect_value(t, row(&fx, fx.a).position_slot, u64(5))
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Playing)
	testing.expect(t, wait_until(&s, is_idle))
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Ended)
	testing.expect_value(t, snapshot(&s).shown_slot.value, u64(9))
	testing.expect_value(t, ld(&f.made) - ld(&f.released), int(snapshot(&s).lease_balance))
	dispose(&s)
	testing.expect_value(t, join_retry(&s), Status_Kind.OK)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
}

// Same barrier, but the session is disposed with the Show still queued: join drops it.
@(test)
test_threaded_queued_show_disposed :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	s: Session
	testing.expect_value(t, session_init(&s, fake_source(&f), {}, context.allocator), Error.None)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	testing.expect(t, wait_until(&s, is_idle))
	testing.expect_value(t, play(&s).kind, Status_Kind.OK)
	testing.expect(t, wait_event(&s))
	dispose(&s)
	fixture_destroy(&fx)
	testing.expect_value(t, join_retry(&s), Status_Kind.OK)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
	testing.expect_value(t, ld(&f.closes), f.n_opens)
}

// A delayed interrupt of an old request cannot terminate a later request: tokens are
// job-local, and servicing the old claim never latches or signals the new token.
@(test)
test_delayed_old_interrupt :: proc(t: ^testing.T) {
	old_tok, e1 := cancel_new(context.allocator)
	testing.expect_value(t, e1, Error.None)
	new_tok, e2 := cancel_new(context.allocator)
	testing.expect_value(t, e2, Error.None)
	f: Fake
	fake_init(&f, 10, 1000, 10)
	h := Interrupt {
		ctx     = &f,
		signal  = fake_signal,
		release = fake_irelease,
	}
	testing.expect_value(t, register_interrupt(old_tok, h), Error.None)
	testing.expect(t, cancel_latch(old_tok)) // the claim waits to be serviced: the delayed interrupt
	testing.expect_value(t, register_interrupt(new_tok, h), Error.None)
	testing.expect(t, service_claim(old_tok)) // the old interrupt finally fires
	testing.expect(t, !cancelled(new_tok))
	testing.expect(t, !service_claim(new_tok))
	sig, rel := cancel_counts(old_tok)
	testing.expect_value(t, sig, 1)
	testing.expect_value(t, rel, 1)
	sig, rel = cancel_counts(new_tok)
	testing.expect_value(t, sig, 0)
	testing.expect_value(t, rel, 0)
	unregister_interrupt(new_tok, h)
	sig, rel = cancel_counts(new_tok)
	testing.expect_value(t, sig, 0)
	testing.expect_value(t, rel, 1)
	testing.expect_value(t, ld(&f.isignals), 1)
	testing.expect_value(t, ld(&f.ireleases), 2)
	cancel_free(old_tok)
	cancel_free(new_tok)
}

// Two steps before the first is acknowledged: the second supersedes the first and both
// target the slot after the display, not two slots ahead.
@(test)
test_repeated_pending_steps :: proc(t: ^testing.T) {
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
	gen := snapshot(&s).request_gen
	testing.expect_value(t, step(&s, .Forward).kind, Status_Kind.OK)
	testing.expect_value(t, step(&s, .Forward).kind, Status_Kind.OK)
	sn := snapshot(&s)
	testing.expect_value(t, sn.request_gen, gen + 2)
	testing.expect(t, sn.current == sn.pending) // exactly one pending request
	v := row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Loading)
	testing.expect_value(t, v.position_slot, u64(5))
	_ = manual_run(&s, &run)
	testing.expect_value(t, row(&fx, fx.a).position_slot, u64(6))
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Ready)
	testing.expect_value(t, f.n_opens, 2) // the seek, then only the second step ran
	testing.expect_value(t, f.opens[1], u64(6))
	finish_session(t, &s)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
}

// Cancel while the probe is outstanding: the probe result is rejected and the row stays
// unloaded until the session is bound again.
@(test)
test_cancel_while_probing :: proc(t: ^testing.T) {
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
	testing.expect_value(t, cancel(&s).kind, Status_Kind.OK)
	testing.expect_value(t, snapshot(&s).phase, Phase.Detached)
	info, err := job.source.probe(job.source.ctx, job.path, job.output, job.token)
	ev := job_event(&job, info, err)
	ack := deliver(&s, &ev)
	testing.expect(t, !ack.accepted)
	job_release(&job)
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Unloaded)
	testing.expect_value(t, play(&s).kind, Status_Kind.Not_Ready)
	run: Run
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	_ = manual_run(&s, &run)
	testing.expect_value(t, row(&fx, fx.a).state, rich.Playback_State.Ready)
	finish_session(t, &s)
}

release_on_thread :: proc(data: rawptr) {
	release_frame(cast(^Frame)data)
}

// The consumer releases its frame on another thread after the session was disposed.
@(test)
test_cross_thread_release_after_dispose :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	s: Session
	testing.expect_value(t, session_init(&s, fake_source(&f), {}, context.allocator), Error.None)
	testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
	testing.expect(t, wait_until(&s, is_idle))
	testing.expect_value(t, seek_ms(&s, 200).kind, Status_Kind.OK)
	testing.expect(t, wait_until(&s, is_shown_stopped))
	fr, ast := acquire_frame(&s)
	testing.expect_value(t, ast.kind, Status_Kind.OK)
	dispose(&s)
	testing.expect_value(t, join_destroy(&s).kind, Status_Kind.Busy) // the lease is still held
	th := thread.create_and_start_with_data(&fr, release_on_thread)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, fr.release == nil)
	testing.expect_value(t, join_retry(&s), Status_Kind.OK)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
}

// Threaded destruction after dispose never reports a spurious Busy while the shutdown
// interrupt is drained, and only a held lease keeps join busy.
@(test)
test_threaded_join_not_spuriously_busy :: proc(t: ^testing.T) {
	for _ in 0 ..< 20 {
		f: Fake
		fake_init(&f, 10, 1000, 10)
		f.block_slot = 3
		fx: Fixture
		fixture_init(t, &fx, "clip.mov")
		s: Session
		testing.expect_value(t, session_init(&s, fake_source(&f), {}, context.allocator), Error.None)
		testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
		testing.expect(t, wait_until(&s, is_idle))
		testing.expect_value(t, seek_ms(&s, 300).kind, Status_Kind.OK)
		testing.expect(t, sync.sema_wait_with_timeout(&f.reached, 5 * time.Second))
		dispose(&s)
		testing.expect_value(t, join_destroy(&s).kind, Status_Kind.OK) // no retry loop
		testing.expect_value(t, ld(&f.made), ld(&f.released))
		fixture_destroy(&fx)
	}
}

// Malformed frame buffers fail the request once, release the buffer and publish nothing.
@(test)
test_malformed_frame_rejected :: proc(t: ^testing.T) {
	Case :: struct {
		mode: int,
		want: Error,
	}
	cases := [?]Case{{1, .Metadata}, {2, .Metadata}, {3, .Metadata}, {4, .Protocol}}
	for c in cases {
		f: Fake
		fake_init(&f, 10, 1000, 10)
		f.malformed = c.mode
		fx: Fixture
		fixture_init(t, &fx, "clip.mov")
		run: Run
		s: Session
		ready_session(t, &s, &f, &fx, &run)
		testing.expect_value(t, seek_ms(&s, 300).kind, Status_Kind.OK)
		_ = manual_run(&s, &run)
		v := row(&fx, fx.a)
		testing.expect_value(t, v.state, rich.Playback_State.Unavailable)
		testing.expect_value(t, v.reason, error_text(c.want))
		sn := snapshot(&s)
		testing.expect_value(t, sn.outcome.kind, Outcome_Kind.Failed)
		testing.expect_value(t, sn.outcome.err, c.want)
		testing.expect(t, !sn.shown_slot.present)
		testing.expect_value(t, sn.lease_balance, u8(0))
		testing.expect_value(t, ld(&f.made), ld(&f.released)) // released exactly once (mode 4 has no owner)
		testing.expect_value(t, ld(&f.closes), f.n_opens)
		finish_session(t, &s)
		fixture_destroy(&fx)
	}
}

// Rust ffmpeg_audio_tail_exact_final_slot_and_cached_seek: the duration is overestimated at
// 2200 ms for a ten-frame clip. Seeking to the end opens at 21, finds EOF, recovers by scanning
// from zero and caches the exact end; the next end seek opens at 9. Opens are [21, 0, 9].
@(test)
test_recovery_with_cache :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 2200, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	run: Run
	s: Session
	ready_session(t, &s, &f, &fx, &run)
	testing.expect_value(t, row(&fx, fx.a).last_slot, u64(21))
	testing.expect_value(t, seek_ms(&s, 2200).kind, Status_Kind.OK)
	testing.expect_value(t, row(&fx, fx.a).position_slot, u64(21))
	_ = manual_run(&s, &run)
	v := row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Ended)
	testing.expect_value(t, v.position_slot, u64(9))
	testing.expect_value(t, v.last_slot, u64(9))
	testing.expect(t, v.last_slot_exact)
	sn := snapshot(&s)
	testing.expect(t, sn.shown_slot.present && sn.shown_slot.value == 9)
	testing.expect_value(t, sn.recovery_count, u8(1))
	testing.expect_value(t, f.n_opens, 2)
	testing.expect_value(t, f.opens[0], u64(21))
	testing.expect_value(t, f.opens[1], u64(0))
	testing.expect_value(t, ld(&f.made) - ld(&f.released), 1) // only the display remains

	// the cached exact end is used directly
	testing.expect_value(t, seek_ms(&s, 2200).kind, Status_Kind.OK)
	testing.expect_value(t, row(&fx, fx.a).position_slot, u64(9))
	_ = manual_run(&s, &run)
	v = row(&fx, fx.a)
	testing.expect_value(t, v.state, rich.Playback_State.Ended)
	testing.expect_value(t, v.position_slot, u64(9))
	testing.expect_value(t, f.n_opens, 3)
	testing.expect_value(t, f.opens[2], u64(9))
	finish_session(t, &s)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
	testing.expect_value(t, ld(&f.closes), f.n_opens)
}

// Threaded sessions allocate on the worker through the session allocator, so the tracking
// allocator sees those allocations before join; failures injected into it settle cleanly.
@(test)
test_threaded_worker_allocation :: proc(t: ^testing.T) {
	{
		f: Fake
		fake_init(&f, 10, 1000, 10)
		fx: Fixture
		fixture_init(t, &fx, "clip.mov")
		fs := Fail_State {
			backing = context.allocator,
		}
		alloc := fail_allocator(&fs)
		s: Session
		testing.expect_value(t, session_init(&s, fake_source(&f), {}, alloc), Error.None)
		testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
		testing.expect(t, wait_until(&s, is_idle))
		before := intrinsics.atomic_load(&fs.count)
		testing.expect_value(t, seek_ms(&s, 300).kind, Status_Kind.OK)
		testing.expect(t, wait_until(&s, is_shown_stopped))
		// fake_open allocates its stream on the worker thread with context.allocator
		testing.expect(t, intrinsics.atomic_load(&fs.count) > before)
		dispose(&s)
		testing.expect_value(t, join_retry(&s), Status_Kind.OK)
		testing.expect_value(t, ld(&f.made), ld(&f.released))
		fixture_destroy(&fx)
	}
	for n in 1 ..= 4 {
		f: Fake
		fake_init(&f, 10, 1000, 10)
		fx: Fixture
		fixture_init(t, &fx, "clip.mov")
		fs := Fail_State {
			backing = context.allocator,
		}
		alloc := fail_allocator(&fs)
		s: Session
		testing.expect_value(t, session_init(&s, fake_source(&f), {}, alloc), Error.None)
		testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
		testing.expect(t, wait_until(&s, is_idle))
		arm(&fs, n)
		st := seek_ms(&s, 300)
		testing.expect(t, st.kind == .OK || st.err == .Allocation)
		testing.expect(t, wait_until(&s, is_settled))
		disarm(&fs)
		dispose(&s)
		testing.expect_value(t, join_retry(&s), Status_Kind.OK)
		testing.expect_value(t, ld(&f.made), ld(&f.released))
		testing.expect_value(t, ld(&f.closes), f.n_opens - ld(&f.open_fails))
		fixture_destroy(&fx)
	}
}

Arm_Ctx :: struct {
	fs:    ^Fail_State,
	armed: bool,
}

arm_at_finish :: proc(data: rawptr, stage: Stage) {
	h := cast(^Arm_Ctx)data
	if stage == .Before_Finish && !h.armed {
		h.armed = true
		arm(h.fs, 1)
	}
}

// rich.Out_Of_Memory injected into the store: probe failure, decode failure and empty EOF
// reject their acknowledgment with Allocation, keep the original diagnostic, fall back to the
// allocation-free reason and leave no display.
@(test)
test_rich_allocation_failures :: proc(t: ^testing.T) {
	// probe failure whose reason cannot be copied
	{
		f: Fake
		fake_init(&f, 10, 1000, 10)
		f.probe_err = .Unsupported
		fs := Fail_State {
			backing = context.allocator,
		}
		fx: Fixture
		fixture_init_with(t, &fx, "clip.mov", fail_allocator(&fs))
		s: Session
		testing.expect_value(t, session_init_manual(&s, fake_source(&f), {}, context.allocator), Error.None)
		testing.expect_value(t, bind(&s, &fx.store, fx.a), Error.None)
		job, status := take_work(&s)
		testing.expect_value(t, status.kind, Status_Kind.OK)
		info, err := job.source.probe(job.source.ctx, job.path, job.output, job.token)
		ev := job_event(&job, info, err)
		arm(&fs, 1)
		ack := deliver(&s, &ev)
		disarm(&fs)
		job_release(&job)
		testing.expect(t, !ack.accepted)
		testing.expect_value(t, ack.status.kind, Status_Kind.Failed)
		testing.expect_value(t, ack.status.err, Error.Allocation)
		v := row(&fx, fx.a)
		testing.expect_value(t, v.state, rich.Playback_State.Unavailable)
		testing.expect_value(t, v.reason, "")
		sn := snapshot(&s)
		testing.expect_value(t, sn.phase, Phase.Unavailable)
		testing.expect_value(t, sn.diagnostic, Error.Unsupported)
		finish_session(t, &s)
		fixture_destroy(&fx)
	}
	// decode failure on an empty stream, then an empty stream that ends cleanly
	Case :: struct {
		end_err: Error,
		diag:    Error,
	}
	cases := [?]Case{{.Decode, .Decode}, {.None, .No_Frames}}
	for c in cases {
		f: Fake
		fake_init(&f, 10, 1000, 10)
		fs := Fail_State {
			backing = context.allocator,
		}
		fx: Fixture
		fixture_init_with(t, &fx, "clip.mov", fail_allocator(&fs))
		run: Run
		s: Session
		ready_session(t, &s, &f, &fx, &run)
		f.empty = true
		f.end_err = c.end_err
		testing.expect_value(t, play(&s).kind, Status_Kind.OK)
		fh := Arm_Ctx {
			fs = &fs,
		}
		run.hook = arm_at_finish
		run.hook_data = &fh
		accepted_before := run.accepted
		_ = manual_run(&s, &run)
		run.hook = nil
		disarm(&fs)
		testing.expect(t, fh.armed)
		testing.expect_value(t, run.accepted, accepted_before) // the Finish was rejected
		v := row(&fx, fx.a)
		testing.expect_value(t, v.state, rich.Playback_State.Unavailable)
		testing.expect_value(t, v.reason, "")
		sn := snapshot(&s)
		testing.expect_value(t, sn.phase, Phase.Unavailable)
		testing.expect_value(t, sn.diagnostic, c.diag)
		testing.expect(t, !sn.shown_slot.present)
		testing.expect_value(t, sn.lease_balance, u8(0))
		finish_session(t, &s)
		fixture_destroy(&fx)
	}
}
