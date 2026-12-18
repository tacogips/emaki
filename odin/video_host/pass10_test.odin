#+build darwin
#+test
package video_host

// Independent tests, tenth pass (after the retry-9 compile repairs):
// finish_retired primary-error precedence over every sticky/status/
// transfer combination, the publication conjunction crossed with the
// error axis, double retirement at the production seam, the
// ad_observe_internal unverified-report branches, zero-budget
// allocator guards on the observe/service wrappers, a discarded
// episode that can never publish, live_key substitution at the
// u64 boundaries, a bad-good Begin veto trace, and a fault-veto
// counterexample search. Expected values are hand-derived from
// proofs/VideoHost.lean, host.qnt, and design.md; the zero-composer
// observations rely on vp.check rejecting an unaccepted batch as
// .Stale, so every composer report there is unverified evidence.

import "base:runtime"
import "core:testing"
import d "decisions"
import re "../rich_editor"
import pb "../../vendor/gekko/pixel_buffer"

// Numerical: the primary failure reported by finish_retired follows
// sticky > GPU_Error status > failed transfer (on a Succeeded
// outcome), all other gates held exact. Publication happens only
// in the single all-clean combination of the 12.
@(test)
numerical_finish_retired_error_precedence_p10 :: proc(t: ^testing.T) {
	stickies := [3]re.Error{.None, .GPU, .Paint}
	publishes := 0
	for si in 0 ..< 3 {
		for st_i in 0 ..< 2 {
			for tr_i in 0 ..< 2 {
				h: Host
				rv_succeeded_host(&h)
				h.sticky = stickies[si]
				transfer_ok := tr_i == 1
				h.transfer_ok = transfer_ok
				status := pb.Status.GPU_Error if st_i == 1 else pb.Status.Ok
				want_err := re.Error.None
				if stickies[si] != .None {
					want_err = stickies[si]
				} else if status == .GPU_Error {
					want_err = .GPU
				} else if !transfer_ok {
					want_err = .Paint
				}
				res := finish_retired(&h, rv_report(&h, status, true), true, true)
				testing.expect(t, res.retired)
				testing.expect(t, res.publish == (want_err == .None))
				testing.expect_value(t, res.err, want_err)
				testing.expect_value(t, h.sticky, want_err)
				testing.expect_value(t, h.last.err, want_err)
				testing.expect_value(t, h.dec.releases, 1)
				testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
				if res.publish {
					publishes += 1
				}
			}
		}
	}
	testing.expect_value(t, publishes, 1)
}

// Counterexample: the 256-combination publication conjunction of
// review_test crossed with the error axis (sticky GPU, GPU_Error
// status, failed transfer). Publication holds iff every gate holds
// and the preserved primary error is .None; retirement releases
// exactly once in all 2048 combinations.
@(test)
counterexample_finish_retired_error_axis_publish_iff_p10 :: proc(t: ^testing.T) {
	pub_witnesses := 0
	for flags in 0 ..< 256 {
		pass_ok := flags % 2 == 1
		fresh_now := (flags / 2) % 2 == 1
		rpub := (flags / 4) % 2 == 1
		token_bad := (flags / 8) % 2 == 1
		live_kind := (flags / 16) % 4 // 0 exact, 1 layout, 2 damage, 3 surface
		closing_kind := (flags / 64) % 4 // 0 none, 1 dec, 2 media, 3 both
		for eaxis in 0 ..< 8 {
			sticky_bad := eaxis % 2 == 1
			gpu_status := (eaxis / 2) % 2 == 1
			transfer_bad := (eaxis / 4) % 2 == 1
			h: Host
			rv_succeeded_host(&h)
			if token_bad {
				h.dec.token = false
			}
			if closing_kind == 1 || closing_kind == 3 {
				h.dec.closing = true
			}
			if closing_kind == 2 || closing_kind == 3 {
				h.media.closing = true
			}
			switch live_kind {
			case 1:
				h.live_layout += 1
			case 2:
				h.live_damage += 1
			case 3:
				h.live_surface += 1
			}
			if sticky_bad {
				h.sticky = .GPU
			}
			if transfer_bad {
				h.transfer_ok = false
			}
			status := pb.Status.GPU_Error if gpu_status else pb.Status.Ok
			want_err := re.Error.None
			if sticky_bad {
				want_err = .GPU
			} else if gpu_status {
				want_err = .GPU
			} else if transfer_bad {
				want_err = .Paint
			}
			res := finish_retired(&h, rv_report(&h, status, rpub), pass_ok, fresh_now)
			want_pub := pass_ok && fresh_now && rpub && !token_bad && live_kind == 0 && closing_kind == 0 && want_err == .None
			testing.expect(t, res.retired)
			testing.expect(t, res.publish == want_pub)
			testing.expect_value(t, res.err, want_err)
			testing.expect_value(t, h.sticky, want_err)
			testing.expect_value(t, h.last.err, want_err)
			testing.expect_value(t, h.dec.releases, 1)
			testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
			if res.publish {
				pub_witnesses += 1
			}
		}
	}
	testing.expect(t, pub_witnesses > 0)
}

// Ownership: a second finish_retired on the retired record (the
// verified report again, then an unverified one) never releases
// twice. The Gone phase refuses with the primary error latched,
// no fault/quarantine state leaks into the machine, and a fresh
// Begin still re-occupies serial 2 afterwards.
@(test)
ownership_double_finish_retired_refused_p10 :: proc(t: ^testing.T) {
	h: Host
	rv_succeeded_host(&h)
	res1 := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
	testing.expect(t, res1.retired && res1.publish)
	testing.expect_value(t, h.dec.releases, 1)
	res2 := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
	testing.expect(t, !res2.retired && !res2.publish)
	testing.expect_value(t, res2.err, re.Error.Paint)
	testing.expect_value(t, h.dec.releases, 1)
	testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
	testing.expect(t, !h.dec.veto && !h.dec.pinned)
	testing.expect_value(t, h.sticky, re.Error.Paint)
	testing.expect_value(t, h.last.err, re.Error.Paint)
	testing.expect(t, !h.last.publish && !h.has_ticket)
	bad := rv_report(&h, .Ok, true)
	bad.command += 1
	res3 := finish_retired(&h, bad, true, true)
	testing.expect(t, !res3.retired && !res3.publish)
	testing.expect_value(t, res3.err, re.Error.Paint)
	testing.expect_value(t, h.dec.releases, 1)
	acc_b, _ := d.apply_event(&h.dec, .Begin, 0, 0, true)
	testing.expect(t, acc_b)
	testing.expect_value(t, h.dec.serial, 2)
	testing.expect_value(t, h.dec.phase, int(d.Phase.Recording))
}

// Rewind a fabricated succeeded host to an earlier decisions phase
// (1 Recording, 2 Uncertain, 3 Submitted, 4 Discarded) at serial 1
// with counters 55/66/22 saved, sticky cleared, markers held.
@(private)
p10_rewind :: proc(h: ^Host, upto: int) {
	h.dec = d.initial_state()
	h.dec.layout = 55
	h.dec.damage = 66
	h.dec.surface = 22
	_, _ = d.apply_event(&h.dec, .Begin, 1, 0, true)
	if upto >= 2 {
		_, _ = d.apply_event(&h.dec, .Authorize, 1, 0, true)
	}
	if upto == 3 {
		_, _ = d.apply_event(&h.dec, .Submit, 1, 0, true)
	}
	if upto == 4 {
		_, _ = d.apply_event(&h.dec, .Discard, 1, 0, true)
	}
	h.sticky = .None
	h.transfer_ok = true
	h.terminal_ok = true
}

// Ownership: ad_observe_internal on a zero composer. Every composer
// report is unverified (.Stale from vp.check), so Discard refuses
// state-identical with .Paint latched, Submitted records the failed
// transfer into the machine, Terminal never infers transfer and
// never advances the phase, and wrong-phase kinds are .Invalid
// with no sticky or marker movement.
@(private)
observe_kind :: proc(h: ^Host, kind: re.Observe_Kind) -> re.Observe_Result {
	return ad_observe_internal(h, h.ticket, kind, h.ticket.metrics, h.ticket.active, false, 22, 55, 66)
}

@(test)
ownership_ad_observe_unverified_paths_p10 :: proc(t: ^testing.T) {
	{
		h: Host
		rv_succeeded_host(&h)
		p10_rewind(&h, 1)
		res := observe_kind(&h, .Discard)
		testing.expect(t, !res.retired && !res.publish)
		testing.expect_value(t, res.err, re.Error.Paint)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Recording))
		testing.expect_value(t, h.dec.releases, 0)
		testing.expect_value(t, h.sticky, re.Error.Paint)
		testing.expect_value(t, h.last.err, re.Error.Paint)
		testing.expect(t, h.has_ticket)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		p10_rewind(&h, 2)
		res := observe_kind(&h, .Discard)
		testing.expect_value(t, res.err, re.Error.Paint)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Uncertain))
		testing.expect_value(t, h.dec.outcome, 0)
		testing.expect_value(t, h.dec.releases, 0)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		p10_rewind(&h, 1)
		res := observe_kind(&h, .Terminal_Error)
		testing.expect_value(t, res.err, re.Error.Invalid)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Recording))
		testing.expect_value(t, h.sticky, re.Error.None)
		testing.expect(t, h.transfer_ok && h.terminal_ok)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		p10_rewind(&h, 1)
		res := observe_kind(&h, .Submitted)
		testing.expect_value(t, res.err, re.Error.Invalid)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Recording))
		testing.expect_value(t, h.sticky, re.Error.None)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		p10_rewind(&h, 3)
		res := observe_kind(&h, .Discard)
		testing.expect_value(t, res.err, re.Error.Invalid)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Submitted))
		testing.expect_value(t, h.sticky, re.Error.None)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		p10_rewind(&h, 2)
		res := observe_kind(&h, .Submitted)
		testing.expect(t, !res.retired && !res.publish)
		testing.expect_value(t, res.err, re.Error.Paint)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Submitted))
		testing.expect_value(t, h.dec.submitted, 1)
		testing.expect(t, !h.dec.token && h.dec.veto)
		testing.expect(t, !h.transfer_ok)
		testing.expect_value(t, h.sticky, re.Error.Paint)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		p10_rewind(&h, 2)
		res := observe_kind(&h, .Terminal_Ok)
		testing.expect_value(t, res.err, re.Error.Paint)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Uncertain))
		testing.expect_value(t, h.dec.releases, 0)
		testing.expect(t, !h.transfer_ok && h.terminal_ok)
		testing.expect_value(t, h.sticky, re.Error.Paint)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		p10_rewind(&h, 3)
		res := observe_kind(&h, .Terminal_Error)
		testing.expect_value(t, res.err, re.Error.Paint)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Submitted))
		testing.expect(t, !h.transfer_ok && !h.terminal_ok)
		testing.expect_value(t, h.sticky, re.Error.Paint)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		p10_rewind(&h, 4)
		res := observe_kind(&h, .Retry)
		testing.expect(t, !res.retired && !res.publish)
		testing.expect_value(t, res.err, re.Error.Paint)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Discarded))
		testing.expect(t, !h.dec.pinned)
		testing.expect_value(t, h.dec.releases, 0)
		testing.expect_value(t, h.sticky, re.Error.Paint)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		p10_rewind(&h, 1)
		res := observe_kind(&h, .Retry)
		testing.expect_value(t, res.err, re.Error.Invalid)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Recording))
		testing.expect_value(t, h.sticky, re.Error.None)
	}
}

@(private)
p10_continue_cb :: proc(user: rawptr, view: re.Service_View) -> re.Service_Action {
	return {kind = .Continue}
}

// Allocation failure: the ad_observe and ad_on_service wrapper
// guards refuse nil, zero, copied, ticketless and busy hosts with
// the documented errors under a zero-budget allocator, recording
// zero allocation attempts. Assertions run after the real
// allocator is restored.
@(test)
allocation_failure_observe_and_service_guards_p10 :: proc(t: ^testing.T) {
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	errs: [10]re.Error
	kinds: [10]re.Service_Action_Kind
	retired_seen := true
	zh: Host
	res := ad_observe(nil, zh.ticket, .Discard, zh.ticket.metrics, false, false, 0, 0, 0)
	errs[0] = res.err
	retired_seen = retired_seen && res.retired
	res = ad_observe(&zh, zh.ticket, .Discard, zh.ticket.metrics, false, false, 0, 0, 0)
	errs[1] = res.err
	h: Host
	rv_succeeded_host(&h)
	copied := h
	res = ad_observe(&copied, h.ticket, .Discard, h.ticket.metrics, false, false, 22, 55, 66)
	errs[2] = res.err
	sh: Host
	sh.self = &sh
	res = ad_observe(&sh, sh.ticket, .Discard, sh.ticket.metrics, false, false, 0, 0, 0)
	errs[3] = res.err
	retired_seen = retired_seen && res.retired
	act, err := ad_on_service(nil, 0)
	errs[4] = err
	kinds[4] = act.kind
	act, err = ad_on_service(&zh, 0)
	errs[5] = err
	kinds[5] = act.kind
	act, err = ad_on_service(&sh, 0)
	errs[6] = err
	kinds[6] = act.kind
	panel: re.Panel
	sh.panel = &panel
	act, err = ad_on_service(&sh, 0)
	errs[7] = err
	kinds[7] = act.kind
	sh.service_cb = p10_continue_cb
	sh.busy = true
	act, err = ad_on_service(&sh, 0)
	errs[8] = err
	kinds[8] = act.kind
	sh.busy = false
	panel.busy = 1
	act, err = ad_on_service(&sh, 0)
	errs[9] = err
	kinds[9] = act.kind
	panel.busy = 0
	context.allocator = old
	testing.expect_value(t, errs[0], re.Error.Invalid)
	testing.expect_value(t, errs[1], re.Error.Invalid)
	testing.expect_value(t, errs[2], re.Error.Invalid)
	testing.expect_value(t, errs[3], re.Error.Stale)
	testing.expect_value(t, errs[4], re.Error.Invalid)
	testing.expect_value(t, errs[5], re.Error.Invalid)
	testing.expect_value(t, errs[6], re.Error.Invalid)
	testing.expect_value(t, errs[7], re.Error.None)
	testing.expect_value(t, errs[8], re.Error.Busy)
	testing.expect_value(t, errs[9], re.Error.Busy)
	for i in 4 ..< 10 {
		testing.expect_value(t, kinds[i], re.Service_Action_Kind.Continue)
	}
	testing.expect(t, !retired_seen)
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Replay: a discarded episode releases exactly once and can never
// publish, even with a failed transfer marker and every finish
// gate held true; the next episode on the same machine publishes
// normally. The decisions half pins the exact states.
@(test)
replay_discarded_episode_never_publishes_p10 :: proc(t: ^testing.T) {
	{
		s := d.initial_state()
		acc_b, pub_b := d.apply_event(&s, .Begin, 1, 0, true)
		testing.expect(t, acc_b && !pub_b)
		testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
		acc_d, pub_d := d.apply_event(&s, .Discard, 1, 0, true)
		testing.expect(t, acc_d && !pub_d)
		testing.expect_value(t, s, d.State{phase = 4, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1, outcome = 4})
		acc_r, pub_r := d.apply_event(&s, .Drained, 1, 0, true)
		testing.expect(t, acc_r && !pub_r)
		testing.expect_value(t, s, d.State{phase = 7, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 1, outcome = 4})
	}
	h: Host
	rv_succeeded_host(&h)
	p10_rewind(&h, 4)
	h.transfer_ok = false
	res1 := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
	testing.expect(t, res1.retired && !res1.publish)
	testing.expect_value(t, res1.err, re.Error.None)
	testing.expect_value(t, h.dec.releases, 1)
	testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
	testing.expect_value(t, h.last.err, re.Error.None)
	testing.expect(t, !h.last.publish)
	acc_b2, _ := d.apply_event(&h.dec, .Begin, 0, 0, true)
	testing.expect(t, acc_b2)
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
	testing.expect_value(t, h.dec.releases, 2)
}

// Numerical: live_key substitutes exactly layout and damage from
// the live counters, preserves surface (enforced separately at
// retirement) and every other field bit-for-bit, at zero, mixed
// and maximum-u64 values.
@(test)
numerical_live_key_substitution_p10 :: proc(t: ^testing.T) {
	{
		h: Host
		h.key = {lifetime = max(u64), surface = 9, frame = max(u64), batch = 3, layout = 1, damage = 2, placements = max(u64)}
		h.live_layout = max(u64)
		h.live_damage = 0
		h.live_surface = 7
		testing.expect_value(t, live_key(&h), d.Key{lifetime = max(u64), surface = 9, frame = max(u64), batch = 3, layout = max(u64), damage = 0, placements = max(u64)})
	}
	{
		h: Host
		testing.expect_value(t, live_key(&h), d.Key{})
	}
	{
		h: Host
		h.key = {lifetime = 5, surface = 6, frame = 7, batch = 8, layout = 9, damage = 10, placements = 11}
		h.live_layout = 90
		h.live_damage = 100
		h.live_surface = 60
		testing.expect_value(t, live_key(&h), d.Key{lifetime = 5, surface = 6, frame = 7, batch = 8, layout = 90, damage = 100, placements = 11})
	}
}

// Numerical: a Begin with good=false latches the veto at creation,
// so Authorize is refused state-identical and the discarded drain
// releases unpublished; a fresh good Begin clears the veto and
// that episode publishes exactly once.
@(test)
numerical_begin_bad_good_vetoes_authorize_p10 :: proc(t: ^testing.T) {
	s := d.initial_state()
	acc_b, pub_b := d.apply_event(&s, .Begin, 0, 0, false)
	testing.expect(t, acc_b && !pub_b)
	testing.expect_value(t, s.phase, int(d.Phase.Recording))
	testing.expect_value(t, s.serial, 1)
	testing.expect_value(t, s.seq, 1)
	testing.expect_value(t, s.creates, 1)
	testing.expect(t, s.veto && !s.token)
	testing.expect_value(t, s.outcome, 0)
	pre := s
	acc_a, _ := d.apply_event(&s, .Authorize, 1, 0, true)
	testing.expect(t, !acc_a)
	testing.expect_value(t, s, pre)
	acc_d, _ := d.apply_event(&s, .Discard, 1, 0, true)
	testing.expect(t, acc_d)
	testing.expect_value(t, s.phase, int(d.Phase.Discarded))
	testing.expect_value(t, s.outcome, 4)
	acc_r, pub_r := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, acc_r && !pub_r)
	testing.expect_value(t, s.releases, 1)
	testing.expect_value(t, s.phase, int(d.Phase.Gone))
	testing.expect(t, s.veto)
	acc_b2, _ := d.apply_event(&s, .Begin, 0, 0, true)
	testing.expect(t, acc_b2)
	testing.expect_value(t, s.serial, 2)
	testing.expect_value(t, s.seq, 1)
	testing.expect_value(t, s.creates, 2)
	testing.expect(t, !s.veto && !s.token)
	testing.expect_value(t, s.outcome, 0)
	acc_a2, _ := d.apply_event(&s, .Authorize, 2, 0, true)
	testing.expect(t, acc_a2)
	testing.expect_value(t, s.phase, int(d.Phase.Uncertain))
	_, _ = d.apply_event(&s, .Submit, 2, 0, true)
	_, _ = d.apply_event(&s, .Success, 2, 0, true)
	acc_r2, pub_r2 := d.apply_event(&s, .Drained, 2, 0, true)
	testing.expect(t, acc_r2 && pub_r2)
	testing.expect_value(t, s.releases, 2)
	testing.expect_value(t, s.phase, int(d.Phase.Gone))
}

// Counterexample search: every length-4 sequence over {Fault,
// Submit, Success, Drained} with the exact serial from an
// Uncertain start. Once the veto is latched no step publishes,
// publications and releases stay bounded at one apiece, and both
// a publishing witness and a faulted release witness exist.
@(test)
counterexample_fault_veto_never_publishes_p10 :: proc(t: ^testing.T) {
	ops := [4]d.Op{.Fault, .Submit, .Success, .Drained}
	pub_witnesses := 0
	release_unpublished_witnesses := 0
	fault_sequences := 0
	for code in 0 ..< 256 {
		digits: [4]int
		tmp := code
		for pos in 0 ..< 4 {
			digits[pos] = tmp % 4
			tmp /= 4
		}
		s := rv_start_state(1)
		pubs := 0
		saw_fault := false
		for step_i in 0 ..< 4 {
			op := ops[digits[step_i]]
			if op == .Fault && s.phase != int(d.Phase.Gone) {
				saw_fault = true
			}
			pre_veto := s.veto
			_, published := d.apply_event(&s, op, 1, 0, true)
			if pre_veto {
				testing.expect(t, !published)
			}
			if published {
				testing.expect(t, !s.veto)
				pubs += 1
			}
			testing.expect(t, pubs <= 1)
			testing.expect(t, s.releases <= 1)
		}
		if saw_fault {
			fault_sequences += 1
			testing.expect_value(t, pubs, 0)
			if s.releases == 1 {
				release_unpublished_witnesses += 1
			}
		} else if pubs == 1 {
			pub_witnesses += 1
		}
	}
	testing.expect(t, pub_witnesses > 0)
	testing.expect(t, release_unpublished_witnesses > 0)
	testing.expect(t, fault_sequences > 0)
}
