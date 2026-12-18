#+build darwin
#+test
package video_host

// Independent tests, twenty-third pass (after the attempt-23
// compile repair): the attempt-23 verify run stopped at
// `odin test odin/video_host` with the unhandled-switch error
// in pass22_test.odin (an indexed d.Op does not narrow to the
// three array members); the implement step fixed that one line
// to `#partial switch` with assertions unchanged. The retry-22
// live-consumer repairs (monotonic deadlines, 2000ms fixture,
// 2-tick re-issue) live in the separate consumer main package
// and remain pending the verify step's supervised invocations.
// This pass pins production decision rows no earlier pass
// enumerated exhaustively as whole-State matrices: the Fault
// and Quarantine phase gates, the Begin inactive/closing gate
// crossed with the good flag, the Discard-from-Recording row
// (all three discard/drain episodes hand-derived), and a
// length-8 counterexample search whose fourth symbol varies
// only the publication token flag on Drained. Expected values
// are hand-derived from proofs/VideoHost.lean, host.qnt
// applyEvent and decisions/decisions.odin; no production file
// is modified.

import "base:runtime"
import "core:testing"
import d "decisions"

// Numerical: the Fault and Quarantine phase gates. Both are
// callback ops (exact serial, zero mismatch, good flag ignored)
// gated first by active (1..6): Fault latches only veto in
// phases 2..6 and is refused state-identical in Idle, Recording
// and Gone; Quarantine latches pinned+veto only in phases 4..6
// and is refused state-identical in Idle, Recording, Uncertain,
// Submitted and Gone. Whole-State literals per case, both good
// values for Fault.
@(test)
numerical_fault_quarantine_phase_matrix_p23 :: proc(t: ^testing.T) {
	for phase_fq in 0 ..< 8 {
		base_fq := d.State{phase = phase_fq, serial = 4, seq = 3, submitted = 2, layout = 10, damage = 20, surface = 30, saved_layout = 10, saved_damage = 20, saved_surface = 30, token = true, releases = 2, creates = 3, outcome = 9}
		for good_ix_fq in 0 ..< 2 {
			good_fq := good_ix_fq == 1
			s_fq := base_fq
			acc_fq, pub_fq := d.apply_event(&s_fq, .Fault, 4, 0, good_fq)
			want_fq := base_fq
			fault_ok_fq := phase_fq >= 2 && phase_fq < 7
			if fault_ok_fq {want_fq.veto = true}
			testing.expect_value(t, acc_fq, fault_ok_fq)
			testing.expect(t, !pub_fq)
			testing.expect_value(t, s_fq, want_fq)
		}
		s_qq := base_fq
		acc_qq, pub_qq := d.apply_event(&s_qq, .Quarantine, 4, 0, true)
		want_qq := base_fq
		quar_ok_qq := phase_fq >= 4 && phase_fq < 7
		if quar_ok_qq {
			want_qq.pinned = true
			want_qq.veto = true
		}
		testing.expect_value(t, acc_qq, quar_ok_qq)
		testing.expect(t, !pub_qq)
		testing.expect_value(t, s_qq, want_qq)
	}
}

// Counterexample search: every length-8 sequence over a
// four-symbol alphabet (exact Abandon; exact Success; exact
// Drained with exact live and token held; exact Drained with
// exact live but token lost) from every start phase, pass_ok
// and open_now true throughout, against indep_oracle_counts.
// The fourth symbol differs from the third only in the token
// flag, isolating that publication gate at depth eight:
// releases bounded at one (zero from Idle/Gone), publications
// never exceed releases, and release, publication and
// release-without-publication witnesses all occur.
@(test)
counterexample_length8_token_flag_drain_p23 :: proc(t: ^testing.T) {
	k_cf := indep_key()
	facts_cf := [4]d.Fact{.Abandon, .Success, .Drained, .Drained}
	tokens_cf := [4]bool{true, true, true, false}
	saw_rel_cf := false
	saw_pub_cf := false
	saw_rel_unpub_cf := false
	for start_cf in 0 ..< 8 {
		for code_cf in 0 ..< 65536 {
			digits_cf: [8]int
			tmp_cf := code_cf
			for pos_cf in 0 ..< 8 {
				digits_cf[pos_cf] = tmp_cf % 4
				tmp_cf /= 4
			}
			ev_cf: [8]d.Key_Event
			obs_cf: [8]d.Observation
			for pos_cf in 0 ..< 8 {
				sym_cf := digits_cf[pos_cf]
				ev_cf[pos_cf] = {key = k_cf, fact = facts_cf[sym_cf]}
				obs_cf[pos_cf] = {key = k_cf, fact = facts_cf[sym_cf], live = k_cf, token = tokens_cf[sym_cf], pass_ok = true, open_now = true}
			}
			want_rel_cf, want_pub_cf := indep_oracle_counts(k_cf, start_cf, ev_cf[:], obs_cf[:])
			testing.expect_value(t, d.count_releases(k_cf, d.Phase(start_cf), ev_cf[:]), want_rel_cf)
			testing.expect_value(t, d.count_publications(k_cf, d.Phase(start_cf), obs_cf[:]), want_pub_cf)
			testing.expect(t, want_rel_cf <= (0 if start_cf == 0 || start_cf == 7 else 1))
			testing.expect(t, want_pub_cf <= want_rel_cf)
			if want_rel_cf > 0 {saw_rel_cf = true}
			if want_pub_cf > 0 {saw_pub_cf = true}
			if want_rel_cf > 0 && want_pub_cf == 0 {saw_rel_unpub_cf = true}
		}
	}
	testing.expect(t, saw_rel_cf && saw_pub_cf && saw_rel_unpub_cf)
}

// Allocation failure: a Fault latch in Submitted, a Quarantine
// latch in Succeeded, a Discard from Uncertain, and a refused
// Fault in Recording run under a zero-budget allocator with
// zero allocation attempts. Assertions run after the real
// allocator is restored.
@(test)
allocation_failure_fault_quarantine_discard_p23 :: proc(t: ^testing.T) {
	s_fault_af := d.State{phase = 3, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1}
	s_quar_af := d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5}
	s_disc_af := d.State{phase = 2, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1}
	s_ref_af := d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1}
	pre_ref_af := s_ref_af
	fa_af := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_af := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_af}
	acc_fault_af, _ := d.apply_event(&s_fault_af, .Fault, 1, 0, false)
	acc_quar_af, _ := d.apply_event(&s_quar_af, .Quarantine, 1, 0, false)
	acc_disc_af, _ := d.apply_event(&s_disc_af, .Discard, 1, 0, true)
	acc_ref_af, _ := d.apply_event(&s_ref_af, .Fault, 1, 0, true)
	context.allocator = old_af
	testing.expect(t, acc_fault_af && acc_quar_af && acc_disc_af && !acc_ref_af)
	testing.expect_value(t, s_fault_af, d.State{phase = 3, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, token = true, creates = 1})
	testing.expect_value(t, s_quar_af, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, pinned = true, token = true, creates = 1, outcome = 5})
	testing.expect_value(t, s_disc_af, d.State{phase = 4, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1, outcome = 4})
	testing.expect_value(t, s_ref_af, pre_ref_af)
	testing.expect_value(t, fa_af.calls, 0)
	testing.expect_value(t, fa_af.remaining, 0)
}

// Ownership: the Begin gate over every phase x closing x good
// flag (64 cases, junk callback key). Begin is accepted iff the
// machine is inactive (Idle/Gone) and not closing; an accepted
// Begin bumps serial by one and creates by one, sets seq to
// submitted + 1 (8 here, overwriting the junk 41), saves the
// grown counters 12/13/14, latches veto exactly on good=false,
// and clears token/outcome, preserving counters, submitted,
// releases and closing. Every other case is refused
// state-identical. No Begin ever publishes.
@(test)
ownership_begin_phase_matrix_p23 :: proc(t: ^testing.T) {
	for phase_bm in 0 ..< 8 {
		for closing_ix_bm in 0 ..< 2 {
			closing_bm := closing_ix_bm == 1
			base_bm := d.State{phase = phase_bm, serial = 10, seq = 41, submitted = 7, layout = 12, damage = 13, surface = 14, saved_layout = 1, saved_damage = 2, saved_surface = 3, closing = closing_bm, veto = true, token = true, releases = 5, creates = 9, outcome = 6}
			for good_ix_bm in 0 ..< 2 {
				good_bm := good_ix_bm == 1
				s_bm := base_bm
				acc_bm, pub_bm := d.apply_event(&s_bm, .Begin, 999, 5, good_bm)
				want_bm := base_bm
				begin_ok_bm := (phase_bm == 0 || phase_bm == 7) && !closing_bm
				if begin_ok_bm {
					want_bm.serial = 11
					want_bm.seq = 8
					want_bm.phase = 1
					want_bm.creates = 10
					want_bm.saved_layout = 12
					want_bm.saved_damage = 13
					want_bm.saved_surface = 14
					want_bm.veto = !good_bm
					want_bm.token = false
					want_bm.outcome = 0
				}
				testing.expect_value(t, acc_bm, begin_ok_bm)
				testing.expect(t, !pub_bm)
				testing.expect_value(t, s_bm, want_bm)
			}
		}
	}
}

// Replay: Discard from Recording, then from Uncertain, then a
// publishing episode. Episode 1 discards directly from phase 1
// (submitted stays 0, outcome 4) and drains unpublished.
// Episode 2 reuses seq 1, discards from phase 2, and drains
// with good=false, latching the veto on the drain step itself.
// Episode 3 (still seq 1, submitted now stamped 1 by Submit)
// holds the stored token through Success and publishes exactly
// once. Whole-State literals hand-derived from applyEvent.
@(test)
replay_discard_recording_uncertain_then_publish_p23 :: proc(t: ^testing.T) {
	s_rp := d.initial_state()
	testing.expect_value(t, s_rp, d.State{layout = 1, damage = 1, surface = 1})
	acc_rp, _ := d.apply_event(&s_rp, .Begin, 999, 5, true)
	testing.expect(t, acc_rp)
	testing.expect_value(t, s_rp, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	acc_rp2, pub_rp2 := d.apply_event(&s_rp, .Discard, 1, 0, true)
	testing.expect(t, acc_rp2 && !pub_rp2)
	testing.expect_value(t, s_rp, d.State{phase = 4, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1, outcome = 4})
	acc_rp3, pub_rp3 := d.apply_event(&s_rp, .Drained, 1, 0, true)
	testing.expect(t, acc_rp3 && !pub_rp3)
	testing.expect_value(t, s_rp, d.State{phase = 7, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 1, outcome = 4})
	acc_rp4, _ := d.apply_event(&s_rp, .Begin, 999, 5, true)
	testing.expect(t, acc_rp4)
	testing.expect_value(t, s_rp, d.State{phase = 1, serial = 2, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 2})
	_, _ = d.apply_event(&s_rp, .Authorize, 2, 0, true)
	acc_rp5, _ := d.apply_event(&s_rp, .Discard, 2, 0, true)
	testing.expect(t, acc_rp5)
	testing.expect_value(t, s_rp, d.State{phase = 4, serial = 2, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 2, outcome = 4})
	acc_rp6, pub_rp6 := d.apply_event(&s_rp, .Drained, 2, 0, false)
	testing.expect(t, acc_rp6 && !pub_rp6)
	testing.expect_value(t, s_rp, d.State{phase = 7, serial = 2, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 2, creates = 2, outcome = 4})
	acc_rp7, _ := d.apply_event(&s_rp, .Begin, 999, 5, true)
	testing.expect(t, acc_rp7)
	testing.expect_value(t, s_rp, d.State{phase = 1, serial = 3, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 2, creates = 3})
	_, _ = d.apply_event(&s_rp, .Authorize, 3, 0, true)
	acc_rp8, _ := d.apply_event(&s_rp, .Submit, 3, 0, true)
	testing.expect(t, acc_rp8)
	testing.expect_value(t, s_rp, d.State{phase = 3, serial = 3, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 2, creates = 3})
	_, _ = d.apply_event(&s_rp, .Success, 3, 0, true)
	acc_rp9, pub_rp9 := d.apply_event(&s_rp, .Drained, 3, 0, true)
	testing.expect(t, acc_rp9 && pub_rp9)
	testing.expect_value(t, s_rp, d.State{phase = 7, serial = 3, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 3, creates = 3, outcome = 5})
}
