#+build darwin
#+test
package video_host

// Independent tests, sixteenth pass (after the retry-16 failure):
// the verify log (.raven/video-host-verify.log, exit 1, 115 tests,
// 1 failed) showed ad_observe_internal running update_live before
// the per-kind phase gate, so a phase-impossible Discard from
// Succeeded emitted Edit/Resize facts and rewrote the live counters
// (dec layout/damage/surface 55/66/22 -> 56/67/23, live counters
// rotated to the surface/layout/damage arguments) before being
// refused Invalid. The implement step moved the phase gate ahead
// of update_live; this pass pins that ordering exhaustively:
// every impossible kind x phase refusal is pure (decisions, live
// counters, last record, ticket, sticky, closing sync all
// untouched) under moved distinct counters, the allowed rows
// still run update_live, and a refused Discard cannot veto a
// later exact publication. Expected values are hand-derived from
// observe.odin's gate, host.qnt applyEvent and the pass10 zero-
// composer downstream rows; failures here indict production.

import "base:runtime"
import "core:testing"
import d "decisions"
import re "../rich_editor"

// Literal gate table, hand-derived from the documented per-kind
// phase rule in observe.odin. Rows are kinds (Discard, Submitted,
// Terminal_Ok, Terminal_Error, Retry, unknown), columns phases
// 0..7 (Idle, Recording, Uncertain, Submitted, Discarded,
// Succeeded, Failed, Gone). Exactly 10 allowed cells, 38 refused.
@(private)
P16_ALLOWED := [6][8]bool{
	{false, true,  true,  false, false, false, false, false},
	{false, false, true,  false, false, false, false, false},
	{false, false, true,  true,  false, false, false, false},
	{false, false, true,  true,  false, false, false, false},
	{false, false, false, false, true,  true,  true,  false},
	{false, false, false, false, false, false, false, false},
}

@(private)
P16_KINDS := [6]re.Observe_Kind{.Discard, .Submitted, .Terminal_Ok, .Terminal_Error, .Retry, re.Observe_Kind(99)}

// Ownership regression (retry-16): every phase-impossible
// observation returns Invalid with no mutation at all, even with
// all three live counters moved to distinct values (surface 9001,
// layout 9002, damage 9003, so an update_live-before-gate bug
// rotates every counter and bumps the decisions counters), a
// preset .GPU sticky, and media.closing set on even phases (the
// close sync into decisions is gated too).
@(test)
ownership_phase_gate_refusals_pure_p16 :: proc(t: ^testing.T) {
	allowed_count_p16 := 0
	for ki_p16 in 0 ..< 6 {
		for ph_p16 in 0 ..< 8 {
			if P16_ALLOWED[ki_p16][ph_p16] {allowed_count_p16 += 1}
		}
	}
	testing.expect_value(t, allowed_count_p16, 10)
	refusals_p16 := 0
	for ki_p16 in 0 ..< 6 {
		for phase_p16 in 0 ..< 8 {
			if P16_ALLOWED[ki_p16][phase_p16] {continue}
			refusals_p16 += 1
			h_p16: Host
			rv_succeeded_host(&h_p16)
			h_p16.dec.phase = phase_p16
			h_p16.sticky = .GPU
			h_p16.media.closing = phase_p16 % 2 == 0
			dec0_p16 := h_p16.dec
			last0_p16 := h_p16.last
			ticket0_p16 := h_p16.ticket
			res_p16 := ad_observe_internal(&h_p16, h_p16.ticket, P16_KINDS[ki_p16], h_p16.ticket.metrics, true, false, 9001, 9002, 9003)
			testing.expect_value(t, res_p16.err, re.Error.Invalid)
			testing.expect(t, !res_p16.retired && !res_p16.publish)
			testing.expect_value(t, h_p16.dec, dec0_p16)
			testing.expect_value(t, h_p16.last, last0_p16)
			testing.expect_value(t, h_p16.ticket, ticket0_p16)
			testing.expect_value(t, h_p16.live_layout, u64(55))
			testing.expect_value(t, h_p16.live_damage, u64(66))
			testing.expect_value(t, h_p16.live_surface, u64(22))
			testing.expect_value(t, h_p16.sticky, re.Error.GPU)
			testing.expect(t, h_p16.has_ticket && h_p16.transfer_ok && h_p16.terminal_ok)
			testing.expect(t, !h_p16.dec.closing)
			testing.expect(t, h_p16.media.closing == (phase_p16 % 2 == 0))
		}
	}
	testing.expect_value(t, refusals_p16, 38)
}

// Numerical positive controls: the five allowed rows that pass10
// pinned downstream on a zero composer still pass the gate and
// still run update_live first — moved counters bump the decisions
// counters exactly once (Edit bumps layout+damage, Seek bumps
// damage, Resize bumps surface) and rewrite the live fields,
// while the unverified composer report then refuses as before.
@(test)
numerical_phase_gate_allowed_updates_live_p16 :: proc(t: ^testing.T) {
	{ // Discard@Recording, layout and surface moved.
		h_p16: Host
		rv_succeeded_host(&h_p16)
		p10_rewind(&h_p16, 1)
		res_p16 := ad_observe_internal(&h_p16, h_p16.ticket, .Discard, h_p16.ticket.metrics, true, false, 23, 56, 66)
		testing.expect_value(t, res_p16.err, re.Error.Paint)
		testing.expect(t, !res_p16.retired && !res_p16.publish)
		testing.expect_value(t, h_p16.dec.phase, int(d.Phase.Recording))
		testing.expect_value(t, h_p16.dec.layout, 56)
		testing.expect_value(t, h_p16.dec.damage, 67)
		testing.expect_value(t, h_p16.dec.surface, 23)
		testing.expect_value(t, h_p16.dec.saved_layout, 55)
		testing.expect_value(t, h_p16.dec.saved_damage, 66)
		testing.expect_value(t, h_p16.dec.saved_surface, 22)
		testing.expect_value(t, h_p16.live_layout, u64(56))
		testing.expect_value(t, h_p16.live_damage, u64(66))
		testing.expect_value(t, h_p16.live_surface, u64(23))
		testing.expect_value(t, h_p16.dec.releases, 0)
		testing.expect_value(t, h_p16.sticky, re.Error.Paint)
		testing.expect_value(t, h_p16.last.err, re.Error.Paint)
		testing.expect(t, h_p16.has_ticket)
	}
	{ // Submitted@Uncertain, damage moved only.
		h_p16: Host
		rv_succeeded_host(&h_p16)
		p10_rewind(&h_p16, 2)
		res_p16 := ad_observe_internal(&h_p16, h_p16.ticket, .Submitted, h_p16.ticket.metrics, true, false, 22, 55, 67)
		testing.expect_value(t, res_p16.err, re.Error.Paint)
		testing.expect(t, !res_p16.retired && !res_p16.publish)
		testing.expect_value(t, h_p16.dec.phase, int(d.Phase.Submitted))
		testing.expect_value(t, h_p16.dec.layout, 55)
		testing.expect_value(t, h_p16.dec.damage, 67)
		testing.expect_value(t, h_p16.dec.surface, 22)
		testing.expect_value(t, h_p16.live_layout, u64(55))
		testing.expect_value(t, h_p16.live_damage, u64(67))
		testing.expect_value(t, h_p16.live_surface, u64(22))
		testing.expect_value(t, h_p16.dec.submitted, 1)
		testing.expect(t, !h_p16.dec.token && h_p16.dec.veto && !h_p16.transfer_ok)
		testing.expect_value(t, h_p16.sticky, re.Error.Paint)
	}
	{ // Terminal_Error@Submitted, exact counters (pass10 row).
		h_p16: Host
		rv_succeeded_host(&h_p16)
		p10_rewind(&h_p16, 3)
		res_p16 := ad_observe_internal(&h_p16, h_p16.ticket, .Terminal_Error, h_p16.ticket.metrics, true, false, 22, 55, 66)
		testing.expect_value(t, res_p16.err, re.Error.Paint)
		testing.expect_value(t, h_p16.dec.phase, int(d.Phase.Submitted))
		testing.expect_value(t, h_p16.dec.releases, 0)
		testing.expect(t, !h_p16.transfer_ok && !h_p16.terminal_ok)
		testing.expect_value(t, h_p16.sticky, re.Error.Paint)
	}
	{ // Retry@Discarded, exact counters (pass10 row).
		h_p16: Host
		rv_succeeded_host(&h_p16)
		p10_rewind(&h_p16, 4)
		res_p16 := ad_observe_internal(&h_p16, h_p16.ticket, .Retry, h_p16.ticket.metrics, true, false, 22, 55, 66)
		testing.expect_value(t, res_p16.err, re.Error.Paint)
		testing.expect(t, !res_p16.retired && !res_p16.publish)
		testing.expect_value(t, h_p16.dec.phase, int(d.Phase.Discarded))
		testing.expect_value(t, h_p16.dec.releases, 0)
		testing.expect(t, !h_p16.dec.pinned)
		testing.expect_value(t, h_p16.sticky, re.Error.Paint)
	}
	{ // Retry@Succeeded, exact counters: gate passes, the
	  // unverified drain refuses Paint with no release.
		h_p16: Host
		rv_succeeded_host(&h_p16)
		res_p16 := ad_observe_internal(&h_p16, h_p16.ticket, .Retry, h_p16.ticket.metrics, true, false, 22, 55, 66)
		testing.expect_value(t, res_p16.err, re.Error.Paint)
		testing.expect(t, !res_p16.retired && !res_p16.publish)
		testing.expect_value(t, h_p16.dec.phase, int(d.Phase.Succeeded))
		testing.expect_value(t, h_p16.dec.releases, 0)
		testing.expect(t, !h_p16.dec.pinned && h_p16.has_ticket)
		testing.expect_value(t, h_p16.sticky, re.Error.Paint)
	}
}

@(private)
p16_start_state :: proc(kind: int) -> d.State {
	s_p16 := rv_start_state(1) // Uncertain, counters 1/1/1 saved
	switch kind {
	case 0:
		_, _ = d.apply_event(&s_p16, .Submit, 1, 0, true)
		_, _ = d.apply_event(&s_p16, .Success, 1, 0, true)
	case 1:
		_, _ = d.apply_event(&s_p16, .Discard, 1, 0, true)
	case 2:
		_, _ = d.apply_event(&s_p16, .Failure, 1, 0, true)
	}
	return s_p16
}

// Counterexample: every length-6 sequence over {Edit, Seek,
// Resize, Close, Drained} from Succeeded, Discarded and Failed
// starts, against an independent oracle fold for the global
// counters (Edit +layout/+damage, Seek +damage, Resize +surface,
// all frozen once closing) and the Quint published pulse (drained
// from a terminal, unpinned, outcome-5, token-held, unvetoed,
// fresh, unclosing pre-step). Releases and publications stay at
// most one; a publishing witness (drain first), a
// release-without-publication witness (counter moved, then
// drain) and a post-close frozen-counter witness all occur.
@(test)
counterexample_length6_global_ops_p16 :: proc(t: ^testing.T) {
	ops_p16 := [5]d.Op{.Edit, .Seek, .Resize, .Close, .Drained}
	saw_pub_p16 := false
	saw_rel_unpub_p16 := false
	saw_frozen_p16 := false
	want_phases_p16 := [3]int{5, 4, 6}
	for start_p16 in 0 ..< 3 {
		testing.expect_value(t, p16_start_state(start_p16).phase, want_phases_p16[start_p16])
		for code_p16 in 0 ..< 15625 {
			digits_p16: [6]int
			tmp_p16 := code_p16
			for pos_p16 in 0 ..< 6 {
				digits_p16[pos_p16] = tmp_p16 % 5
				tmp_p16 /= 5
			}
			s_p16 := p16_start_state(start_p16)
			lay_p16, dam_p16, surf_p16 := 1, 1, 1
			closing_p16 := false
			pubs_p16 := 0
			for step_p16 in 0 ..< 6 {
				op_p16 := ops_p16[digits_p16[step_p16]]
				pre_p16 := s_p16
				want_pub_p16 := op_p16 == .Drained && pre_p16.phase >= 4 && pre_p16.phase < 7 && !pre_p16.pinned && pre_p16.outcome == 5 && pre_p16.token && !pre_p16.veto && !pre_p16.closing && lay_p16 == 1 && dam_p16 == 1 && surf_p16 == 1
				if closing_p16 && (op_p16 == .Edit || op_p16 == .Seek || op_p16 == .Resize) {
					saw_frozen_p16 = true
				}
				_, published_p16 := d.apply_event(&s_p16, op_p16, 1, 0, true)
				testing.expect(t, published_p16 == want_pub_p16)
				if !closing_p16 {
					if op_p16 == .Edit {
						lay_p16 += 1
						dam_p16 += 1
					} else if op_p16 == .Seek {
						dam_p16 += 1
					} else if op_p16 == .Resize {
						surf_p16 += 1
					} else if op_p16 == .Close {
						closing_p16 = true
					}
				}
				testing.expect_value(t, s_p16.layout, lay_p16)
				testing.expect_value(t, s_p16.damage, dam_p16)
				testing.expect_value(t, s_p16.surface, surf_p16)
				testing.expect(t, s_p16.closing == closing_p16)
				if published_p16 {pubs_p16 += 1}
				testing.expect(t, pubs_p16 <= 1 && s_p16.releases <= 1)
			}
			if pubs_p16 > 0 {saw_pub_p16 = true}
			if pubs_p16 == 0 && s_p16.releases == 1 {saw_rel_unpub_p16 = true}
		}
	}
	testing.expect(t, saw_pub_p16 && saw_rel_unpub_p16 && saw_frozen_p16)
}

// Allocation failure: representative phase-gate refusals (one per
// kind plus the unknown kind and Retry@Gone) with moved distinct
// counters run under a zero-budget allocator: every refusal is
// Invalid and pure, with zero allocation attempts. Assertions
// run after the real allocator is restored.
@(test)
allocation_failure_phase_gate_p16 :: proc(t: ^testing.T) {
	kinds_p16 := [7]re.Observe_Kind{.Discard, .Submitted, .Terminal_Ok, .Terminal_Error, .Retry, re.Observe_Kind(99), .Retry}
	phases_p16 := [7]int{5, 1, 0, 4, 2, 5, 7}
	hosts_p16: [7]Host
	dec0_p16: [7]d.State
	for i_p16 in 0 ..< 7 {
		rv_succeeded_host(&hosts_p16[i_p16])
		hosts_p16[i_p16].dec.phase = phases_p16[i_p16]
		hosts_p16[i_p16].sticky = .GPU
		dec0_p16[i_p16] = hosts_p16[i_p16].dec
	}
	fa_p16 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p16 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p16}
	results_p16: [7]re.Observe_Result
	for i_p16 in 0 ..< 7 {
		hp_p16 := &hosts_p16[i_p16]
		results_p16[i_p16] = ad_observe_internal(hp_p16, hp_p16.ticket, kinds_p16[i_p16], hp_p16.ticket.metrics, true, false, 9001, 9002, 9003)
	}
	context.allocator = old_p16
	for i_p16 in 0 ..< 7 {
		testing.expect_value(t, results_p16[i_p16].err, re.Error.Invalid)
		testing.expect(t, !results_p16[i_p16].retired && !results_p16[i_p16].publish)
		testing.expect_value(t, hosts_p16[i_p16].dec, dec0_p16[i_p16])
		testing.expect_value(t, hosts_p16[i_p16].live_layout, u64(55))
		testing.expect_value(t, hosts_p16[i_p16].live_damage, u64(66))
		testing.expect_value(t, hosts_p16[i_p16].live_surface, u64(22))
		testing.expect_value(t, hosts_p16[i_p16].sticky, re.Error.GPU)
		testing.expect(t, hosts_p16[i_p16].has_ticket)
	}
	testing.expect_value(t, fa_p16.calls, 0)
	testing.expect_value(t, fa_p16.remaining, 0)
}

// Replay: a phase-impossible Discard on a Succeeded host is
// refused state-identical at both the decisions level (Quint
// Discard from phase 5) and the host seam (moved counters), and
// neither refusal vetoes the later exact retirement, which
// publishes exactly once to the whole-State Gone literal. After
// retirement the old ticket is Stale and pure.
@(test)
replay_impossible_discard_then_publish_p16 :: proc(t: ^testing.T) {
	h_p16: Host
	rv_succeeded_host(&h_p16)
	dec0_p16 := h_p16.dec
	testing.expect_value(t, dec0_p16, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 55, damage = 66, surface = 22, saved_layout = 55, saved_damage = 66, saved_surface = 22, token = true, creates = 1, outcome = 5})
	s_dec_p16 := h_p16.dec
	acc_p16, pub_p16 := d.apply_event(&s_dec_p16, .Discard, 1, 0, true)
	testing.expect(t, !acc_p16 && !pub_p16)
	testing.expect_value(t, s_dec_p16, dec0_p16)
	res_p16 := ad_observe_internal(&h_p16, h_p16.ticket, .Discard, h_p16.ticket.metrics, true, false, 9001, 9002, 9003)
	testing.expect_value(t, res_p16.err, re.Error.Invalid)
	testing.expect(t, !res_p16.retired && !res_p16.publish)
	testing.expect_value(t, h_p16.dec, dec0_p16)
	testing.expect_value(t, h_p16.live_layout, u64(55))
	testing.expect_value(t, h_p16.live_damage, u64(66))
	testing.expect_value(t, h_p16.live_surface, u64(22))
	fin_p16 := finish_retired(&h_p16, rv_report(&h_p16, .Ok, true), true, true)
	testing.expect(t, fin_p16.retired && fin_p16.publish)
	testing.expect_value(t, fin_p16.err, re.Error.None)
	testing.expect_value(t, h_p16.dec, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 55, damage = 66, surface = 22, saved_layout = 55, saved_damage = 66, saved_surface = 22, token = true, releases = 1, creates = 1, outcome = 5})
	testing.expect(t, h_p16.last.publish && !h_p16.has_ticket)
	dec1_p16 := h_p16.dec
	stale_p16 := ad_observe_internal(&h_p16, h_p16.ticket, .Retry, h_p16.ticket.metrics, true, false, 9001, 9002, 9003)
	testing.expect_value(t, stale_p16.err, re.Error.Stale)
	testing.expect_value(t, h_p16.dec, dec1_p16)
	testing.expect_value(t, h_p16.live_layout, u64(55))
}
