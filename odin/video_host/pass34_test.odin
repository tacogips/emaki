#+build darwin
#+test
package video_host

// Independent tests, thirty-fourth pass (after the retry-34
// repairs in directed2_test.odin: the exec-isolated child
// resolves its binary through os.get_executable_path, and the
// validate-down deferred close sleeps between attempts): fresh
// coverage of the direct early-terminal transfer rows from
// Uncertain (Success/Failure with a lost transfer, the
// flag-ignored Discard row), of the Lean publication flags
// being evaluated only at the releasing Drained step, and of
// the pinned refusal battery on a vetoed Succeeded machine.
// Oracles are hand-derived from proofs/VideoHost.lean
// (advance/publish definitions) and host.qnt applyEvent/act
// as mirrored in decisions.odin; failures here indict
// production.

import "base:runtime"
import "core:testing"
import d "decisions"

// Numerical: direct early terminals from Uncertain. A: Success
// with good=false loses the transfer (token false, veto
// latched, submitted stamped 1, outcome 5), drains unpublished
// even with good=true, and the next Begin stamps seq 2. B:
// Failure with good=false loses the transfer the same way
// (outcome 6). C: Success with good=true holds the transfer
// and publishes on the drain. D: Discard ignores its good
// flag entirely (no veto latched by the discard itself); the
// following Drained with good=true releases veto-free.
@(test)
numerical_early_terminal_transfer_matrix_p34 :: proc(t: ^testing.T) {
	{ // A: direct Success, lost transfer.
		s_a_p34 := d.initial_state()
		_, _ = d.apply_event(&s_a_p34, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_a_p34, .Authorize, 1, 0, true)
		acc_s_p34, pub_s_p34 := d.apply_event(&s_a_p34, .Success, 1, 0, false)
		testing.expect(t, acc_s_p34 && !pub_s_p34)
		testing.expect_value(t, s_a_p34, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1, outcome = 5})
		acc_d_p34, pub_d_p34 := d.apply_event(&s_a_p34, .Drained, 1, 0, true)
		testing.expect(t, acc_d_p34 && !pub_d_p34)
		testing.expect_value(t, s_a_p34, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 1, creates = 1, outcome = 5})
		acc_b_p34, _ := d.apply_event(&s_a_p34, .Begin, 0, 0, true)
		testing.expect(t, acc_b_p34)
		testing.expect_value(t, s_a_p34, d.State{phase = 1, serial = 2, seq = 2, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 2})
	}
	{ // B: direct Failure, lost transfer.
		s_b_p34 := d.initial_state()
		_, _ = d.apply_event(&s_b_p34, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_b_p34, .Authorize, 1, 0, true)
		acc_f_p34, pub_f_p34 := d.apply_event(&s_b_p34, .Failure, 1, 0, false)
		testing.expect(t, acc_f_p34 && !pub_f_p34)
		testing.expect_value(t, s_b_p34, d.State{phase = 6, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1, outcome = 6})
		acc_d_p34, pub_d_p34 := d.apply_event(&s_b_p34, .Drained, 1, 0, true)
		testing.expect(t, acc_d_p34 && !pub_d_p34)
		testing.expect_value(t, s_b_p34, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 1, creates = 1, outcome = 6})
	}
	{ // C: direct Success, held transfer, publishes.
		s_c_p34 := d.initial_state()
		_, _ = d.apply_event(&s_c_p34, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_c_p34, .Authorize, 1, 0, true)
		acc_s_p34, pub_s_p34 := d.apply_event(&s_c_p34, .Success, 1, 0, true)
		testing.expect(t, acc_s_p34 && !pub_s_p34)
		testing.expect_value(t, s_c_p34, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5})
		acc_d_p34, pub_d_p34 := d.apply_event(&s_c_p34, .Drained, 1, 0, true)
		testing.expect(t, acc_d_p34 && pub_d_p34)
		testing.expect_value(t, s_c_p34, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
	}
	{ // D: Discard ignores good; clean drain stays veto-free.
		s_d_p34 := d.initial_state()
		_, _ = d.apply_event(&s_d_p34, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_d_p34, .Authorize, 1, 0, true)
		acc_x_p34, pub_x_p34 := d.apply_event(&s_d_p34, .Discard, 1, 0, false)
		testing.expect(t, acc_x_p34 && !pub_x_p34)
		testing.expect_value(t, s_d_p34, d.State{phase = 4, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1, outcome = 4})
		acc_d_p34, pub_d_p34 := d.apply_event(&s_d_p34, .Drained, 1, 0, true)
		testing.expect(t, acc_d_p34 && !pub_d_p34)
		testing.expect_value(t, s_d_p34, d.State{phase = 7, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 1, outcome = 4})
	}
}

// Numerical: the Lean publish flags are evaluated only at
// the releasing Drained observation. From Uncertain, a
// Success observation carrying token/pass_ok/open_now low
// still publishes when the Drained observation carries all
// three high; conversely a high Success observation does not
// publish when any single flag is low at the drain. Literal
// counts (1 or 0 publications, 1 release) plus oracle folds.
@(test)
numerical_publish_flags_evaluated_at_drain_p34 :: proc(t: ^testing.T) {
	k_p34 := indep_key()
	flags_p34 := [8][2][3]bool{
		{{false, true, true}, {true, true, true}},
		{{true, true, true}, {false, true, true}},
		{{true, false, true}, {true, true, true}},
		{{true, true, true}, {true, false, true}},
		{{true, true, false}, {true, true, true}},
		{{true, true, true}, {true, true, false}},
		{{true, true, true}, {true, true, true}},
		{{false, false, false}, {false, false, false}},
	}
	want_pub_p34 := [8]int{1, 0, 1, 0, 1, 0, 1, 0}
	for row_p34 in 0 ..< 8 {
		ev_p34 := []d.Key_Event{
			{key = k_p34, fact = .Success},
			{key = k_p34, fact = .Drained},
		}
		obs_p34 := []d.Observation{
			{key = k_p34, fact = .Success, live = k_p34, token = flags_p34[row_p34][0][0], pass_ok = flags_p34[row_p34][0][1], open_now = flags_p34[row_p34][0][2]},
			{key = k_p34, fact = .Drained, live = k_p34, token = flags_p34[row_p34][1][0], pass_ok = flags_p34[row_p34][1][1], open_now = flags_p34[row_p34][1][2]},
		}
		want_rel_p34, want_pub_oracle_p34 := indep_oracle_counts(k_p34, 2, ev_p34, obs_p34)
		testing.expect_value(t, want_rel_p34, 1)
		testing.expect_value(t, want_pub_oracle_p34, want_pub_p34[row_p34])
		testing.expect_value(t, d.count_releases(k_p34, .Uncertain, ev_p34), 1)
		testing.expect_value(t, d.count_publications(k_p34, .Uncertain, obs_p34), want_pub_p34[row_p34])
	}
}

// Counterexample: every length-6 sequence over the
// four-symbol alphabet {Success with token held; Success with
// token lost; Drained with token held; Drained with token
// lost} (pass_ok and open_now true throughout, exact live)
// from every start phase (4^6 x 8 = 32768 sequences) against
// the oracle folds. Releases bounded at one (zero from
// Idle/Gone), publications never exceed releases. Witnesses:
// a release, a publication, an unpublished release, and a
// publication whose releasing Drained is preceded by a
// token-lost Success in the same sequence (the early token
// flag is not consulted by the Lean fold).
@(test)
counterexample_length6_token_positions_p34 :: proc(t: ^testing.T) {
	k_p34 := indep_key()
	facts_p34 := [4]d.Fact{.Success, .Success, .Drained, .Drained}
	tokens_p34 := [4]bool{true, false, true, false}
	saw_rel_p34 := false
	saw_pub_p34 := false
	saw_rel_unpub_p34 := false
	saw_pub_after_low_p34 := false
	for start_p34 in 0 ..< 8 {
		for code_p34 in 0 ..< 4096 {
			digits_p34: [6]int
			tmp_p34 := code_p34
			for pos_p34 in 0 ..< 6 {
				digits_p34[pos_p34] = tmp_p34 % 4
				tmp_p34 /= 4
			}
			ev_p34: [6]d.Key_Event
			obs_p34: [6]d.Observation
			for pos_p34 in 0 ..< 6 {
				sym_p34 := digits_p34[pos_p34]
				ev_p34[pos_p34] = {key = k_p34, fact = facts_p34[sym_p34]}
				obs_p34[pos_p34] = {key = k_p34, fact = facts_p34[sym_p34], live = k_p34, token = tokens_p34[sym_p34], pass_ok = true, open_now = true}
			}
			want_rel_p34, want_pub_p34 := indep_oracle_counts(k_p34, start_p34, ev_p34[:], obs_p34[:])
			testing.expect_value(t, d.count_releases(k_p34, d.Phase(start_p34), ev_p34[:]), want_rel_p34)
			testing.expect_value(t, d.count_publications(k_p34, d.Phase(start_p34), obs_p34[:]), want_pub_p34)
			testing.expect(t, want_rel_p34 <= (0 if start_p34 == 0 || start_p34 == 7 else 1))
			testing.expect(t, want_pub_p34 <= want_rel_p34)
			if want_rel_p34 > 0 {saw_rel_p34 = true}
			if want_pub_p34 > 0 {
				saw_pub_p34 = true
				ph_p34 := start_p34
				rel_pos_p34 := -1
				for pos_p34 in 0 ..< 6 {
					nxt_p34 := indep_oracle_step(k_p34, k_p34, ph_p34, int(facts_p34[digits_p34[pos_p34]]))
					if ph_p34 != 7 && nxt_p34 == 7 {rel_pos_p34 = pos_p34}
					ph_p34 = nxt_p34
				}
				testing.expect(t, rel_pos_p34 >= 0)
				for pos_p34 in 0 ..< 6 {
					if pos_p34 < rel_pos_p34 && digits_p34[pos_p34] == 1 {saw_pub_after_low_p34 = true}
				}
			}
			if want_rel_p34 > 0 && want_pub_p34 == 0 {saw_rel_unpub_p34 = true}
		}
	}
	testing.expect(t, saw_rel_p34 && saw_pub_p34 && saw_rel_unpub_p34 && saw_pub_after_low_p34)
}

// Allocation failure: the lost-transfer early Success walk
// (vetoed, one unpublished release, submitted stamped) and
// the flag-ignored Discard walk (veto-free unpublished
// release) run under a zero-budget allocator with 0
// allocation attempts and unchanged whole-State literals.
// Assertions run after the real allocator is restored.
@(test)
allocation_failure_early_terminal_walks_p34 :: proc(t: ^testing.T) {
	fa_p34 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p34 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p34}
	s_a_p34 := d.initial_state()
	_, _ = d.apply_event(&s_a_p34, .Begin, 0, 0, true)
	_, _ = d.apply_event(&s_a_p34, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s_a_p34, .Success, 1, 0, false)
	acc_da_p34, pub_da_p34 := d.apply_event(&s_a_p34, .Drained, 1, 0, true)
	s_d_p34 := d.initial_state()
	_, _ = d.apply_event(&s_d_p34, .Begin, 0, 0, true)
	_, _ = d.apply_event(&s_d_p34, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s_d_p34, .Discard, 1, 0, false)
	acc_dd_p34, pub_dd_p34 := d.apply_event(&s_d_p34, .Drained, 1, 0, true)
	context.allocator = old_p34
	testing.expect(t, acc_da_p34 && acc_dd_p34 && !pub_da_p34 && !pub_dd_p34)
	testing.expect_value(t, s_a_p34, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 1, creates = 1, outcome = 5})
	testing.expect_value(t, s_d_p34, d.State{phase = 7, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 1, outcome = 4})
	testing.expect_value(t, fa_p34.calls, 0)
	testing.expect_value(t, fa_p34.remaining, 0)
}

// Ownership: interleaved machines diverge on the submitted
// counter. A takes the lost-transfer early Success (submitted
// stamped 1, so its next Begin is seq 2) and then publishes a
// direct-Success episode. B takes the flag-ignored Discard
// (submitted stays 0, so its next Begin reuses seq 1) and
// then publishes a Submit/Success episode. A's drain leaves
// B's whole State identical and vice versa.
@(test)
ownership_early_terminal_vs_discard_seq_p34 :: proc(t: ^testing.T) {
	a_p34 := d.initial_state()
	b_p34 := d.initial_state()
	_, _ = d.apply_event(&a_p34, .Begin, 0, 0, true)
	_, _ = d.apply_event(&b_p34, .Begin, 0, 0, true)
	_, _ = d.apply_event(&a_p34, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&b_p34, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&a_p34, .Success, 1, 0, false)
	_, _ = d.apply_event(&b_p34, .Discard, 1, 0, false)
	pre_b_p34 := b_p34
	acc_ad1_p34, pub_ad1_p34 := d.apply_event(&a_p34, .Drained, 1, 0, true)
	testing.expect_value(t, b_p34, pre_b_p34)
	pre_a_p34 := a_p34
	acc_bd1_p34, pub_bd1_p34 := d.apply_event(&b_p34, .Drained, 1, 0, true)
	testing.expect(t, acc_ad1_p34 && acc_bd1_p34 && !pub_ad1_p34 && !pub_bd1_p34)
	testing.expect_value(t, a_p34, pre_a_p34)
	_, _ = d.apply_event(&a_p34, .Begin, 0, 0, true)
	_, _ = d.apply_event(&b_p34, .Begin, 0, 0, true)
	testing.expect_value(t, a_p34.seq, 2)
	testing.expect_value(t, b_p34.seq, 1)
	_, _ = d.apply_event(&a_p34, .Authorize, 2, 0, true)
	_, _ = d.apply_event(&b_p34, .Authorize, 2, 0, true)
	_, _ = d.apply_event(&a_p34, .Success, 2, 0, true)
	_, _ = d.apply_event(&b_p34, .Submit, 2, 0, true)
	_, _ = d.apply_event(&b_p34, .Success, 2, 0, false)
	acc_ad2_p34, pub_ad2_p34 := d.apply_event(&a_p34, .Drained, 2, 0, true)
	acc_bd2_p34, pub_bd2_p34 := d.apply_event(&b_p34, .Drained, 2, 0, true)
	testing.expect(t, acc_ad2_p34 && acc_bd2_p34 && pub_ad2_p34 && pub_bd2_p34)
	testing.expect_value(t, a_p34, d.State{phase = 7, serial = 2, seq = 2, submitted = 2, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 2, creates = 2, outcome = 5})
	testing.expect_value(t, b_p34, d.State{phase = 7, serial = 2, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 2, creates = 2, outcome = 5})
}

// Replay: the refusal battery on a vetoed Succeeded machine.
// After a direct Success with a lost transfer (phase 5,
// veto latched, token lost), Discard, Submit, Authorize,
// Failure and a second Success are all refused
// state-identical; Fault is also refused state-identical
// because the veto it would latch is already latched
// (accepted measures change, not applicability).
// Quarantine then latches pinned (the only change), after
// which both Drained forms and a fresh Begin are refused
// state-identical: the episode can never release. Every
// refused step compares whole-State equal to its snapshot.
@(test)
replay_early_terminal_refusal_battery_p34 :: proc(t: ^testing.T) {
	st_p34 := d.initial_state()
	_, _ = d.apply_event(&st_p34, .Begin, 0, 0, true)
	_, _ = d.apply_event(&st_p34, .Authorize, 1, 0, true)
	acc_s_p34, _ := d.apply_event(&st_p34, .Success, 1, 0, false)
	testing.expect(t, acc_s_p34)
	testing.expect_value(t, st_p34, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1, outcome = 5})
	snap_p34 := st_p34
	acc1_p34, pub1_p34 := d.apply_event(&st_p34, .Discard, 1, 0, true)
	testing.expect(t, !acc1_p34 && !pub1_p34)
	testing.expect_value(t, st_p34, snap_p34)
	acc2_p34, pub2_p34 := d.apply_event(&st_p34, .Submit, 1, 0, true)
	testing.expect(t, !acc2_p34 && !pub2_p34)
	testing.expect_value(t, st_p34, snap_p34)
	acc3_p34, pub3_p34 := d.apply_event(&st_p34, .Authorize, 1, 0, true)
	testing.expect(t, !acc3_p34 && !pub3_p34)
	testing.expect_value(t, st_p34, snap_p34)
	acc4_p34, pub4_p34 := d.apply_event(&st_p34, .Failure, 1, 0, true)
	testing.expect(t, !acc4_p34 && !pub4_p34)
	testing.expect_value(t, st_p34, snap_p34)
	acc5_p34, pub5_p34 := d.apply_event(&st_p34, .Success, 1, 0, true)
	testing.expect(t, !acc5_p34 && !pub5_p34)
	testing.expect_value(t, st_p34, snap_p34)
	acc6_p34, pub6_p34 := d.apply_event(&st_p34, .Fault, 1, 0, true)
	testing.expect(t, !acc6_p34 && !pub6_p34)
	testing.expect_value(t, st_p34, snap_p34)
	acc_q_p34, pub_q_p34 := d.apply_event(&st_p34, .Quarantine, 1, 0, true)
	testing.expect(t, acc_q_p34 && !pub_q_p34)
	testing.expect_value(t, st_p34, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, pinned = true, creates = 1, outcome = 5})
	snap2_p34 := st_p34
	acc7_p34, pub7_p34 := d.apply_event(&st_p34, .Drained, 1, 0, true)
	testing.expect(t, !acc7_p34 && !pub7_p34)
	testing.expect_value(t, st_p34, snap2_p34)
	acc8_p34, pub8_p34 := d.apply_event(&st_p34, .Drained, 1, 0, false)
	testing.expect(t, !acc8_p34 && !pub8_p34)
	testing.expect_value(t, st_p34, snap2_p34)
	acc9_p34, pub9_p34 := d.apply_event(&st_p34, .Begin, 0, 0, true)
	testing.expect(t, !acc9_p34 && !pub9_p34)
	testing.expect_value(t, st_p34, snap2_p34)
}
