#+build darwin
#+test
package video_host

// Independent tests, fourteenth pass (after the retry-14 progress
// repair): video_host.progress now delegates to
// rich_editor.progress_window, so after Done it reports Stale with
// a zero result whose host_err comes from the continuation outcome,
// while outcome keeps returning the pinned final copy verbatim.
// The earlier progress tests set the continuation outcome equal to
// the final outcome, so they cannot tell which stored copy a
// regression returns; every test here keeps the two sources
// divergent. Expected values are hand-derived from
// video_host/host.odin (progress/outcome) and
// rich_editor/ordered.odin (progress_window/window_outcome);
// failures here indict production.

import "base:runtime"
import "core:testing"
import re "../rich_editor"
import window "../../vendor/gekko/window"

// Numerical: after Done, progress is Stale/zero with the
// continuation's host_err for every timed_out x failure x host_err
// x final_valid combination, never installs or overwrites the
// pinned final copy, and is stable on repetition. outcome returns
// the divergent final copy verbatim when final_valid holds and
// the continuation outcome otherwise.
@(test)
numerical_progress_after_done_matrix_p14 :: proc(t: ^testing.T) {
	if !re.on_main_thread() {
		testing.expect_value(t, progress(nil).status, window.Retirement_Status.Wrong_Thread)
		testing.expect_value(t, outcome(nil).status, window.Retirement_Status.Wrong_Thread)
		return
	}
	errs_p14 := [3]re.Error{.None, .GPU, .Paint}
	fails_p14 := [2]window.Failure{.None, .Gpu}
	flags_p14 := [2]bool{false, true}
	for ei_p14 in 0 ..< 3 {
		for fi_p14 in 0 ..< 2 {
			for ti_p14 in 0 ..< 2 {
				for vi_p14 in 0 ..< 2 {
					h_p14: Host
					h_p14.self = &h_p14
					want_cont_p14 := re.Window_Outcome{
						status    = .Done,
						timed_out = flags_p14[ti_p14],
						result    = {failure = fails_p14[fi_p14]},
						host_err  = errs_p14[ei_p14],
					}
					h_p14.cont.done = true
					h_p14.cont.admitted = true
					h_p14.cont.outcome = want_cont_p14
					sentinel_p14 := re.Window_Outcome{
						status    = .Done,
						timed_out = !flags_p14[ti_p14],
						result    = {failure = .Window},
						host_err  = .Stale,
					}
					h_p14.final_outcome = sentinel_p14
					h_p14.final_valid = flags_p14[vi_p14]
					prog_p14 := progress(&h_p14)
					testing.expect_value(t, prog_p14.status, window.Retirement_Status.Stale)
					testing.expect_value(t, prog_p14.result, window.Result{})
					testing.expect(t, !prog_p14.timed_out)
					testing.expect_value(t, prog_p14.host_err, errs_p14[ei_p14])
					// The Stale refusal installs nothing: the pinned
					// copy and its validity flag are untouched.
					testing.expect_value(t, h_p14.final_valid, flags_p14[vi_p14])
					testing.expect_value(t, h_p14.final_outcome, sentinel_p14)
					testing.expect_value(t, progress(&h_p14), prog_p14)
					want_out_p14 := want_cont_p14
					if flags_p14[vi_p14] {
						want_out_p14 = sentinel_p14
					}
					testing.expect_value(t, outcome(&h_p14), want_out_p14)
				}
			}
		}
	}
}

// Counterexample: every done x admitted x final_valid x
// continuation-status x timed_out x host_err combination (owner
// stays zero, so an admitted not-done continuation resolves Stale
// without touching a real Retirement). progress after Done is
// always Stale/zero carrying the continuation host_err, never the
// divergent pinned copy; before admission it is Invalid; outcome
// follows final_valid, then done||admitted, then Invalid.
@(test)
counterexample_progress_sources_p14 :: proc(t: ^testing.T) {
	if !re.on_main_thread() {
		return
	}
	flags_p14 := [2]bool{false, true}
	stats_p14 := [2]window.Retirement_Status{.Pending, .Done}
	errs_p14 := [2]re.Error{.None, .GPU}
	for d_i_p14 in 0 ..< 2 {
		for a_i_p14 in 0 ..< 2 {
			for v_i_p14 in 0 ..< 2 {
				for s_i_p14 in 0 ..< 2 {
					for t_i_p14 in 0 ..< 2 {
						for e_i_p14 in 0 ..< 2 {
							h_p14: Host
							h_p14.self = &h_p14
							h_p14.cont.done = flags_p14[d_i_p14]
							h_p14.cont.admitted = flags_p14[a_i_p14]
							want_cont_p14 := re.Window_Outcome{
								status    = stats_p14[s_i_p14],
								timed_out = flags_p14[t_i_p14],
								host_err  = errs_p14[e_i_p14],
							}
							h_p14.cont.outcome = want_cont_p14
							sentinel_err_p14 := re.Error.Paint
							if errs_p14[e_i_p14] == .Paint {
								sentinel_err_p14 = .GPU
							}
							sentinel_p14 := re.Window_Outcome{
								status    = .Done,
								timed_out = true,
								result    = {failure = .Gpu},
								host_err  = sentinel_err_p14,
							}
							h_p14.final_outcome = sentinel_p14
							h_p14.final_valid = flags_p14[v_i_p14]
							prog_p14 := progress(&h_p14)
							if flags_p14[d_i_p14] {
								testing.expect_value(t, prog_p14.status, window.Retirement_Status.Stale)
								testing.expect_value(t, prog_p14.result, window.Result{})
								testing.expect(t, !prog_p14.timed_out)
								testing.expect_value(t, prog_p14.host_err, errs_p14[e_i_p14])
							} else if flags_p14[a_i_p14] {
								testing.expect_value(t, prog_p14.status, window.Retirement_Status.Stale)
								testing.expect_value(t, prog_p14.result, window.Result{})
								testing.expect_value(t, prog_p14.host_err, errs_p14[e_i_p14])
							} else {
								testing.expect_value(t, prog_p14.status, window.Retirement_Status.Invalid)
								testing.expect_value(t, prog_p14.host_err, re.Error.Invalid)
								testing.expect_value(t, prog_p14.result, window.Result{})
							}
							testing.expect_value(t, h_p14.final_outcome, sentinel_p14)
							testing.expect_value(t, h_p14.final_valid, flags_p14[v_i_p14])
							want_out_p14 := re.Window_Outcome{status = .Invalid, host_err = .Invalid}
							if flags_p14[v_i_p14] {
								want_out_p14 = sentinel_p14
							} else if flags_p14[d_i_p14] || flags_p14[a_i_p14] {
								want_out_p14 = want_cont_p14
							}
							testing.expect_value(t, outcome(&h_p14), want_out_p14)
						}
					}
				}
			}
		}
	}
}

// Allocation failure: the done/Stale delegation, the admitted
// owner-zero Stale, nil, copied and zero hosts all refuse or
// report under a zero-budget allocator with 0 allocation
// attempts; stored outcomes are unchanged. Assertions run after
// the real allocator is restored.
@(test)
allocation_failure_progress_outcome_p14 :: proc(t: ^testing.T) {
	done_h_p14: Host
	done_h_p14.self = &done_h_p14
	done_h_p14.cont.done = true
	done_h_p14.cont.admitted = true
	done_h_p14.cont.outcome = {status = .Done, timed_out = true, result = {failure = .Gpu}, host_err = .GPU}
	done_h_p14.final_valid = true
	done_h_p14.final_outcome = {status = .Done, timed_out = false, result = {failure = .Window}, host_err = .Paint}
	owner_h_p14: Host
	owner_h_p14.self = &owner_h_p14
	owner_h_p14.cont.admitted = true
	owner_h_p14.cont.outcome = {status = .Pending, host_err = .Paint}
	copied_p14 := done_h_p14
	zero_p14: Host
	fa_p14 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p14 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p14}
	prog_done_p14 := progress(&done_h_p14)
	out_done_p14 := outcome(&done_h_p14)
	prog_owner_p14 := progress(&owner_h_p14)
	out_owner_p14 := outcome(&owner_h_p14)
	prog_nil_p14 := progress(nil)
	out_nil_p14 := outcome(nil)
	prog_copied_p14 := progress(&copied_p14)
	out_copied_p14 := outcome(&copied_p14)
	prog_zero_p14 := progress(&zero_p14)
	out_zero_p14 := outcome(&zero_p14)
	context.allocator = old_p14
	testing.expect_value(t, fa_p14.calls, 0)
	testing.expect_value(t, fa_p14.remaining, 0)
	if re.on_main_thread() {
		testing.expect_value(t, prog_done_p14.status, window.Retirement_Status.Stale)
		testing.expect_value(t, prog_done_p14.result, window.Result{})
		testing.expect(t, !prog_done_p14.timed_out)
		testing.expect_value(t, prog_done_p14.host_err, re.Error.GPU)
		testing.expect_value(t, out_done_p14, done_h_p14.final_outcome)
		testing.expect_value(t, prog_owner_p14.status, window.Retirement_Status.Stale)
		testing.expect_value(t, prog_owner_p14.host_err, re.Error.Paint)
		testing.expect_value(t, out_owner_p14, owner_h_p14.cont.outcome)
		testing.expect_value(t, prog_nil_p14.status, window.Retirement_Status.Invalid)
		testing.expect_value(t, out_nil_p14.status, window.Retirement_Status.Invalid)
		testing.expect_value(t, prog_copied_p14.status, window.Retirement_Status.Invalid)
		testing.expect_value(t, out_copied_p14.status, window.Retirement_Status.Invalid)
		testing.expect_value(t, prog_zero_p14.status, window.Retirement_Status.Invalid)
		testing.expect_value(t, out_zero_p14.status, window.Retirement_Status.Invalid)
		testing.expect_value(t, prog_nil_p14.host_err, re.Error.Invalid)
		testing.expect_value(t, prog_copied_p14.host_err, re.Error.Invalid)
		testing.expect_value(t, prog_zero_p14.host_err, re.Error.Invalid)
	} else {
		testing.expect_value(t, prog_done_p14.status, window.Retirement_Status.Wrong_Thread)
		testing.expect_value(t, out_done_p14.status, window.Retirement_Status.Wrong_Thread)
		testing.expect_value(t, prog_owner_p14.status, window.Retirement_Status.Wrong_Thread)
		testing.expect_value(t, prog_nil_p14.status, window.Retirement_Status.Wrong_Thread)
		testing.expect_value(t, prog_copied_p14.status, window.Retirement_Status.Wrong_Thread)
		testing.expect_value(t, prog_zero_p14.status, window.Retirement_Status.Wrong_Thread)
	}
	testing.expect_value(t, done_h_p14.final_outcome.host_err, re.Error.Paint)
	testing.expect(t, done_h_p14.final_valid && done_h_p14.cont.done)
	testing.expect_value(t, owner_h_p14.cont.outcome.host_err, re.Error.Paint)
}

// Ownership: with divergent stored copies, mutating every field
// of returned progress and outcome copies never disturbs the
// pinned final outcome or the continuation outcome, and reads
// through a copied host (Invalid) leave the original readable.
@(test)
ownership_progress_outcome_divergent_copies_p14 :: proc(t: ^testing.T) {
	if !re.on_main_thread() {
		testing.expect_value(t, progress(nil).status, window.Retirement_Status.Wrong_Thread)
		return
	}
	h_p14: Host
	h_p14.self = &h_p14
	h_p14.cont.done = true
	h_p14.cont.admitted = true
	h_p14.cont.outcome = {status = .Done, timed_out = true, result = {failure = .Gpu}, host_err = .GPU}
	h_p14.final_valid = true
	h_p14.final_outcome = {status = .Done, timed_out = false, result = {failure = .Window}, host_err = .Paint}
	want_cont_p14 := h_p14.cont.outcome
	want_final_p14 := h_p14.final_outcome
	prog_p14 := progress(&h_p14)
	out_p14 := outcome(&h_p14)
	testing.expect_value(t, prog_p14.host_err, re.Error.GPU)
	testing.expect_value(t, out_p14, want_final_p14)
	prog_p14.status = .Done
	prog_p14.timed_out = true
	prog_p14.result.failure = .Gpu
	prog_p14.host_err = .Stale
	out_p14.status = .Pending
	out_p14.timed_out = true
	out_p14.result.failure = .Gpu
	out_p14.host_err = .None
	testing.expect_value(t, h_p14.final_outcome, want_final_p14)
	testing.expect_value(t, h_p14.cont.outcome, want_cont_p14)
	testing.expect_value(t, outcome(&h_p14), want_final_p14)
	prog2_p14 := progress(&h_p14)
	testing.expect_value(t, prog2_p14.status, window.Retirement_Status.Stale)
	testing.expect_value(t, prog2_p14.host_err, re.Error.GPU)
	testing.expect_value(t, prog2_p14.result, window.Result{})
	copied_p14 := h_p14
	testing.expect_value(t, progress(&copied_p14).status, window.Retirement_Status.Invalid)
	testing.expect_value(t, outcome(&copied_p14).status, window.Retirement_Status.Invalid)
	testing.expect_value(t, outcome(&h_p14), want_final_p14)
	testing.expect_value(t, h_p14.final_outcome, want_final_p14)
}

// Replay: one host through the progress/outcome lifecycle with
// exact read values at every step. Unadmitted reads are Invalid;
// admission with a zero owner is Stale carrying the continuation
// error; pinning a divergent final copy changes only outcome;
// Done then makes progress Stale/zero with the new continuation
// error while outcome still returns the pinned copy, identically
// on repetition, with no stored field disturbed by any read.
@(test)
replay_progress_outcome_lifecycle_p14 :: proc(t: ^testing.T) {
	if !re.on_main_thread() {
		testing.expect_value(t, outcome(nil).status, window.Retirement_Status.Wrong_Thread)
		return
	}
	h_p14: Host
	h_p14.self = &h_p14
	// Step 1: before admission both surfaces are Invalid/zero.
	testing.expect_value(t, progress(&h_p14), re.Window_Outcome{status = .Invalid, host_err = .Invalid})
	testing.expect_value(t, outcome(&h_p14), re.Window_Outcome{status = .Invalid, host_err = .Invalid})
	// Step 2: admitted, zero owner, Pending continuation.
	h_p14.cont.admitted = true
	h_p14.cont.outcome = {status = .Pending, host_err = .GPU}
	testing.expect_value(t, progress(&h_p14), re.Window_Outcome{status = .Stale, host_err = .GPU})
	testing.expect_value(t, outcome(&h_p14), h_p14.cont.outcome)
	testing.expect(t, !h_p14.final_valid)
	// Step 3: a divergent pinned final copy takes over outcome only.
	h_p14.final_valid = true
	h_p14.final_outcome = {status = .Done, timed_out = true, result = {failure = .Gpu}, host_err = .Paint}
	testing.expect_value(t, outcome(&h_p14), h_p14.final_outcome)
	testing.expect_value(t, progress(&h_p14), re.Window_Outcome{status = .Stale, host_err = .GPU})
	testing.expect_value(t, h_p14.final_outcome.host_err, re.Error.Paint)
	// Step 4: Done with a clean continuation; progress follows the
	// continuation (None), outcome still returns the pinned copy.
	h_p14.cont.done = true
	h_p14.cont.outcome = {status = .Done, timed_out = false, result = {}, host_err = .None}
	want_prog_p14 := re.Window_Outcome{status = .Stale, host_err = .None}
	testing.expect_value(t, progress(&h_p14), want_prog_p14)
	testing.expect_value(t, outcome(&h_p14), h_p14.final_outcome)
	// Step 5: repetition is identical and stores nothing new.
	testing.expect_value(t, progress(&h_p14), want_prog_p14)
	testing.expect_value(t, outcome(&h_p14), h_p14.final_outcome)
	testing.expect(t, h_p14.final_valid && h_p14.cont.done && h_p14.cont.admitted)
	testing.expect_value(t, h_p14.final_outcome, re.Window_Outcome{status = .Done, timed_out = true, result = {failure = .Gpu}, host_err = .Paint})
	testing.expect_value(t, h_p14.cont.outcome, re.Window_Outcome{status = .Done, timed_out = false, result = {}, host_err = .None})
}
