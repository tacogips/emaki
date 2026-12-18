#+build darwin
#+test
package video_host

// Independent tests, twelfth pass (review-repair audit): the
// update_live -> finish_retired veto chain with exact decisions
// counter arithmetic, a sweep of every composer-report verification
// deviation (no release, sticky preserved), shutdown guard outcomes
// and the final-outcome asymmetry under a zero-budget allocator, the
// progress/outcome final_valid asymmetry, and a replay in which an
// unverified refusal latches the sticky error that then vetoes the
// verified retirement before a fresh episode publishes. Expected
// values are hand-derived from proofs/VideoHost.lean, host.qnt,
// design.md and the production signatures in adapter.odin /
// host.odin / observe.odin; failures here indict production.

import "base:runtime"
import "core:testing"
import d "decisions"
import re "../rich_editor"
import window "../../vendor/gekko/window"

// Numerical: live movement after terminal success is driven through
// the verified counter events exactly once per update_live call
// (Edit +layout/+damage, Seek +damage, Resize +surface), however far
// the caller jumped, leaving the decisions machine non-fresh; the
// subsequent verified retirement releases exactly once but never
// publishes and preserves no error. The caller-jump case pins that
// the live fields track the caller's values (59/70) while the
// decisions counters moved by exactly one step.
@(test)
numerical_update_live_vetoes_retirement_p12 :: proc(t: ^testing.T) {
	// Edit: layout 55 -> 56 and damage 66 -> 67 in the machine,
	// although the caller jumped layout to 59.
	{
		h: Host
		rv_succeeded_host(&h)
		update_live(&h, 59, 66, 22)
		testing.expect_value(t, h.dec.layout, 56)
		testing.expect_value(t, h.dec.damage, 67)
		testing.expect_value(t, h.dec.surface, 22)
		testing.expect_value(t, h.live_layout, u64(59))
		testing.expect_value(t, h.live_damage, u64(66))
		testing.expect(t, !d.fresh(h.dec))
		res := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
		testing.expect(t, res.retired && !res.publish)
		testing.expect_value(t, res.err, re.Error.None)
		testing.expect_value(t, h.dec.releases, 1)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
		testing.expect(t, !h.last.publish)
	}
	// Seek: damage 66 -> 67 in the machine, caller jumped to 70.
	{
		h: Host
		rv_succeeded_host(&h)
		update_live(&h, 55, 70, 22)
		testing.expect_value(t, h.dec.layout, 55)
		testing.expect_value(t, h.dec.damage, 67)
		testing.expect_value(t, h.dec.surface, 22)
		testing.expect_value(t, h.live_damage, u64(70))
		testing.expect(t, !d.fresh(h.dec))
		res := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
		testing.expect(t, res.retired && !res.publish)
		testing.expect_value(t, res.err, re.Error.None)
		testing.expect_value(t, h.dec.releases, 1)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
	}
	// Resize: surface 22 -> 23 in the machine and on the live field;
	// the explicit surface gate vetoes retirement unpublished.
	{
		h: Host
		rv_succeeded_host(&h)
		update_live(&h, 55, 66, 23)
		testing.expect_value(t, h.dec.layout, 55)
		testing.expect_value(t, h.dec.damage, 66)
		testing.expect_value(t, h.dec.surface, 23)
		testing.expect_value(t, h.live_surface, u64(23))
		testing.expect(t, !d.fresh(h.dec))
		res := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
		testing.expect(t, res.retired && !res.publish)
		testing.expect_value(t, res.err, re.Error.None)
		testing.expect_value(t, h.dec.releases, 1)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
	}
}

// Counterexample: every single-axis deviation of a composer report
// from the recorded key/command (unaccepted, report command, batch
// key host, batch key command, batch key target, pass serial) is
// refused as evidence for each pre-existing sticky error: nothing
// retires or releases, the decisions state is identical, the ticket
// stays occupied, and the preserved error is the sticky one (or a
// freshly latched Paint when there was none).
@(test)
counterexample_unverified_report_deviations_p12 :: proc(t: ^testing.T) {
	stickies := [3]re.Error{.None, .GPU, .Paint}
	for si in 0 ..< 3 {
		for dev in 0 ..< 6 {
			h: Host
			rv_succeeded_host(&h)
			h.sticky = stickies[si]
			pre := h.dec
			r := rv_report(&h, .Ok, true)
			switch dev {
			case 0:
				r.accepted = false
			case 1:
				r.command += 1
			case 2:
				r.key.host += 1
			case 3:
				r.key.command += 1
			case 4:
				r.key.target += 1
			case 5:
				r.key.pass.serial += 1
			}
			want_err := stickies[si]
			if want_err == .None {
				want_err = .Paint
			}
			res := finish_retired(&h, r, true, true)
			testing.expect(t, !res.retired && !res.publish)
			testing.expect_value(t, res.err, want_err)
			testing.expect_value(t, h.sticky, want_err)
			testing.expect_value(t, h.dec, pre)
			testing.expect_value(t, h.dec.releases, 0)
			testing.expect(t, h.has_ticket)
			testing.expect_value(t, h.last.err, want_err)
			testing.expect(t, !h.last.publish)
		}
		// A verified but not-retired report also refuses release,
		// preserving a None sticky as None (no fresh Paint latch).
		{
			h: Host
			rv_succeeded_host(&h)
			h.sticky = stickies[si]
			pre := h.dec
			r := rv_report(&h, .Ok, true)
			r.retired = false
			res := finish_retired(&h, r, true, true)
			testing.expect(t, !res.retired && !res.publish)
			testing.expect_value(t, res.err, stickies[si])
			testing.expect_value(t, h.dec, pre)
			testing.expect_value(t, h.dec.releases, 0)
			testing.expect(t, h.has_ticket)
		}
	}
}

// Allocation failure: update_live counter coupling and the
// ad_shutdown_internal guard outcomes (nil host, uninitialised
// host even with a latched error, already-finished stage, latched
// error verbatim) run under a zero-budget allocator with zero
// allocation attempts and exact results. Assertions run after the
// real allocator is restored.
@(test)
allocation_failure_update_live_and_shutdown_guards_p12 :: proc(t: ^testing.T) {
	live_h: Host
	live_h.dec = d.initial_state()
	live_h.live_layout = 1
	live_h.live_damage = 1
	live_h.live_surface = 1
	uninit_h: Host
	uninit_h.shutdown_err = .Paint
	uninit_h.shutdown_stage = 1
	done_h: Host
	done_h.composer_inited = true
	done_h.shutdown_stage = 2
	latched_h: Host
	latched_h.composer_inited = true
	latched_h.shutdown_err = .Paint
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	update_live(&live_h, 2, 1, 1)
	err_nil := ad_shutdown_internal(nil, nil)
	err_uninit := ad_shutdown_internal(&uninit_h, nil)
	err_done := ad_shutdown_internal(&done_h, nil)
	err_latched := ad_shutdown_internal(&latched_h, nil)
	context.allocator = old
	testing.expect_value(t, live_h.dec.layout, 2)
	testing.expect_value(t, live_h.dec.damage, 2)
	testing.expect_value(t, live_h.dec.surface, 1)
	testing.expect_value(t, live_h.live_layout, u64(2))
	testing.expect_value(t, err_nil, re.Error.None)
	testing.expect_value(t, err_uninit, re.Error.None)
	testing.expect_value(t, uninit_h.shutdown_err, re.Error.Paint)
	testing.expect_value(t, uninit_h.shutdown_stage, 1)
	testing.expect_value(t, err_done, re.Error.None)
	testing.expect_value(t, done_h.shutdown_stage, 2)
	testing.expect_value(t, err_latched, re.Error.Paint)
	testing.expect_value(t, latched_h.shutdown_stage, 0)
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Ownership: outcome and progress disagree at every stage. With
// final_valid set but the continuation not done, outcome returns
// the stored outcome verbatim while progress falls through to the
// continuation read (Invalid, zero result). Once done, progress
// reports Stale with a zero result (first host error preserved)
// while outcome still returns the stored copy verbatim. Returned
// copies are independent, the stored outcome is never disturbed,
// and a copied host reads Invalid on both surfaces even with a
// valid stored outcome.
@(test)
ownership_progress_final_valid_requires_done_p12 :: proc(t: ^testing.T) {
	h: Host
	h.self = &h
	h.final_valid = true
	h.final_outcome = {
		status    = .Done,
		timed_out = true,
		result    = {failure = .Gpu},
		host_err  = .GPU,
	}
	if re.on_main_thread() {
		// Not done yet: outcome is verbatim, progress is Invalid.
		got_out := outcome(&h)
		testing.expect_value(t, got_out, h.final_outcome)
		got_prog := progress(&h)
		testing.expect_value(t, got_prog.status, window.Retirement_Status.Invalid)
		testing.expect_value(t, got_prog.result, window.Result{})
		testing.expect(t, !got_prog.timed_out)
		testing.expect_value(t, got_prog.host_err, re.Error.Invalid)
		// Done: progress reports Stale/zero (host error preserved);
		// the stored copy remains readable verbatim via outcome.
		h.cont.done = true
		h.cont.outcome = h.final_outcome
		got_done := progress(&h)
		testing.expect_value(t, got_done.status, window.Retirement_Status.Stale)
		testing.expect_value(t, got_done.result, window.Result{})
		testing.expect(t, !got_done.timed_out)
		testing.expect_value(t, got_done.host_err, h.final_outcome.host_err)
		// Mutating returned copies never disturbs the stored copy.
		got_out.timed_out = false
		got_done.host_err = .Stale
		testing.expect_value(t, outcome(&h), h.final_outcome)
		testing.expect(t, h.final_outcome.timed_out)
		testing.expect_value(t, h.final_outcome.host_err, re.Error.GPU)
		// A copied host reads Invalid on both surfaces.
		copied := h
		testing.expect_value(t, outcome(&copied).status, window.Retirement_Status.Invalid)
		testing.expect_value(t, progress(&copied).status, window.Retirement_Status.Invalid)
	} else {
		testing.expect_value(t, outcome(&h).status, window.Retirement_Status.Wrong_Thread)
		testing.expect_value(t, progress(&h).status, window.Retirement_Status.Wrong_Thread)
	}
	testing.expect_value(t, h.final_outcome.status, window.Retirement_Status.Done)
}

// Replay: an unverified retirement refusal latches Paint on the
// occupied attempt; the later verified retirement then releases
// exactly once but cannot publish because the sticky error is
// preserved across retirement. A fresh episode (serial 2) with the
// sticky cleared publishes again, for two releases in total.
@(test)
replay_unverified_refusal_then_second_episode_p12 :: proc(t: ^testing.T) {
	h: Host
	rv_succeeded_host(&h)
	bad := rv_report(&h, .Ok, true)
	bad.command += 1
	res_bad := finish_retired(&h, bad, true, true)
	testing.expect(t, !res_bad.retired && !res_bad.publish)
	testing.expect_value(t, res_bad.err, re.Error.Paint)
	testing.expect_value(t, h.dec.releases, 0)
	testing.expect_value(t, h.dec.phase, int(d.Phase.Succeeded))
	// Verified retirement now: released once, unpublished, Paint kept.
	res1 := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
	testing.expect(t, res1.retired && !res1.publish)
	testing.expect_value(t, res1.err, re.Error.Paint)
	testing.expect_value(t, h.dec.releases, 1)
	testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
	testing.expect_value(t, h.last.err, re.Error.Paint)
	testing.expect(t, !h.last.publish)
	// Episode 2 with the sticky cleared publishes.
	acc_b, _ := d.apply_event(&h.dec, .Begin, 0, 0, true)
	testing.expect(t, acc_b)
	testing.expect_value(t, h.dec.serial, 2)
	h.has_ticket = true
	h.ticket = {run = 1, slot = 0, inc = 1, seq = 2, layout = 55, damage = 66}
	h.key = rv_key()
	h.has_key = true
	h.live_layout = 55
	h.live_damage = 66
	h.live_surface = 22
	_, _ = d.apply_event(&h.dec, .Authorize, 2, 0, true)
	_, _ = d.apply_event(&h.dec, .Submit, 2, 0, true)
	_, _ = d.apply_event(&h.dec, .Success, 2, 0, true)
	h.transfer_ok = true
	h.terminal_ok = true
	h.sticky = .None
	res2 := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
	testing.expect(t, res2.retired && res2.publish)
	testing.expect_value(t, res2.err, re.Error.None)
	testing.expect_value(t, h.dec.releases, 2)
	testing.expect_value(t, h.dec.serial, 2)
	testing.expect(t, h.last.publish)
}
