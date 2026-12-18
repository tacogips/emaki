#+build darwin
#+test
package video_host

// Independent tests, thirty-third pass (after the retry-32/33
// repairs: the `ix_p32` vet discard in pass32_test.odin): fresh
// coverage of the Failure/Error terminal axis and its drain
// interaction, plus phase-impossible Submit/Authorize/Discard
// refusals. Oracles are hand-derived from
// proofs/VideoHost.lean (advance table; publish requires the
// Success fact from Succeeded) and host.qnt applyEvent/act as
// mirrored in decisions.odin; failures here indict production.

import "base:runtime"
import "core:testing"
import d "decisions"

// Numerical: a Failure episode never publishes. A: direct
// Failure with good transfer from Uncertain (phase 6,
// submitted 1, token held, outcome 6), then Drained with
// good=false latches the veto on the drain step itself (one
// release, unpublished). B: the same Failure drained with
// good=true stays veto-free yet still unpublished (outcome
// is 6, not 5). C: Failure from Submitted takes the stored
// token (true) regardless of the callback flag (good=false
// still holds the token, no veto). D: Submitted with a lost
// transfer keeps token=false through Failure (good=true).
@(test)
numerical_failure_drain_good_matrix_p33 :: proc(t: ^testing.T) {
	{ // A: direct Failure, drained with good=false.
		s_a_p33 := d.initial_state()
		_, _ = d.apply_event(&s_a_p33, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_a_p33, .Authorize, 1, 0, true)
		acc_f_p33, pub_f_p33 := d.apply_event(&s_a_p33, .Failure, 1, 0, true)
		testing.expect(t, acc_f_p33 && !pub_f_p33)
		testing.expect_value(t, s_a_p33, d.State{phase = 6, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 6})
		acc_d_p33, pub_d_p33 := d.apply_event(&s_a_p33, .Drained, 1, 0, false)
		testing.expect(t, acc_d_p33 && !pub_d_p33)
		testing.expect_value(t, s_a_p33, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, token = true, releases = 1, creates = 1, outcome = 6})
	}
	{ // B: direct Failure, drained with good=true.
		s_b_p33 := d.initial_state()
		_, _ = d.apply_event(&s_b_p33, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_b_p33, .Authorize, 1, 0, true)
		_, _ = d.apply_event(&s_b_p33, .Failure, 1, 0, true)
		acc_d_p33, pub_d_p33 := d.apply_event(&s_b_p33, .Drained, 1, 0, true)
		testing.expect(t, acc_d_p33 && !pub_d_p33)
		testing.expect_value(t, s_b_p33, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 6})
	}
	{ // C: Failure from Submitted uses the stored token.
		s_c_p33 := d.initial_state()
		_, _ = d.apply_event(&s_c_p33, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_c_p33, .Authorize, 1, 0, true)
		_, _ = d.apply_event(&s_c_p33, .Submit, 1, 0, true)
		acc_f_p33, pub_f_p33 := d.apply_event(&s_c_p33, .Failure, 1, 0, false)
		testing.expect(t, acc_f_p33 && !pub_f_p33)
		testing.expect_value(t, s_c_p33, d.State{phase = 6, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 6})
		acc_d_p33, pub_d_p33 := d.apply_event(&s_c_p33, .Drained, 1, 0, true)
		testing.expect(t, acc_d_p33 && !pub_d_p33)
		testing.expect_value(t, s_c_p33.releases, 1)
		testing.expect_value(t, s_c_p33.phase, 7)
	}
	{ // D: lost stored token survives a good Failure flag.
		s_d_p33 := d.initial_state()
		_, _ = d.apply_event(&s_d_p33, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_d_p33, .Authorize, 1, 0, true)
		_, _ = d.apply_event(&s_d_p33, .Submit, 1, 0, false)
		acc_f_p33, pub_f_p33 := d.apply_event(&s_d_p33, .Failure, 1, 0, true)
		testing.expect(t, acc_f_p33 && !pub_f_p33)
		testing.expect_value(t, s_d_p33, d.State{phase = 6, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1, outcome = 6})
		acc_d_p33, pub_d_p33 := d.apply_event(&s_d_p33, .Drained, 1, 0, true)
		testing.expect(t, acc_d_p33 && !pub_d_p33)
		testing.expect_value(t, s_d_p33, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 1, creates = 1, outcome = 6})
	}
}

// Counterexample: every length-5 sequence over the four-symbol
// alphabet {exact Error; exact Success; exact Drained with exact
// live; exact Drained with stale live} from every start phase
// (4^5 x 8 = 8192 sequences), all flags true, against the
// independent oracle folds. Releases are bounded at one (zero
// from Idle/Gone), publications never exceed releases; release,
// publication (Success path) and release-without-publication
// (Error path) witnesses all occur.
@(test)
counterexample_length5_error_drained_alphabet_p33 :: proc(t: ^testing.T) {
	k_p33 := indep_key()
	stale_p33 := indep_flip(k_p33, 6)
	facts_p33 := [4]d.Fact{.Error, .Success, .Drained, .Drained}
	live_stale_p33 := [4]bool{false, false, false, true}
	saw_rel_p33 := false
	saw_pub_p33 := false
	saw_rel_unpub_p33 := false
	for start_p33 in 0 ..< 8 {
		for code_p33 in 0 ..< 1024 {
			digits_p33: [5]int
			tmp_p33 := code_p33
			for pos_p33 in 0 ..< 5 {
				digits_p33[pos_p33] = tmp_p33 % 4
				tmp_p33 /= 4
			}
			ev_p33: [5]d.Key_Event
			obs_p33: [5]d.Observation
			for pos_p33 in 0 ..< 5 {
				sym_p33 := digits_p33[pos_p33]
				live_p33 := stale_p33 if live_stale_p33[sym_p33] else k_p33
				ev_p33[pos_p33] = {key = k_p33, fact = facts_p33[sym_p33]}
				obs_p33[pos_p33] = {key = k_p33, fact = facts_p33[sym_p33], live = live_p33, token = true, pass_ok = true, open_now = true}
			}
			want_rel_p33, want_pub_p33 := indep_oracle_counts(k_p33, start_p33, ev_p33[:], obs_p33[:])
			testing.expect_value(t, d.count_releases(k_p33, d.Phase(start_p33), ev_p33[:]), want_rel_p33)
			testing.expect_value(t, d.count_publications(k_p33, d.Phase(start_p33), obs_p33[:]), want_pub_p33)
			testing.expect(t, want_rel_p33 <= (0 if start_p33 == 0 || start_p33 == 7 else 1))
			testing.expect(t, want_pub_p33 <= want_rel_p33)
			if want_rel_p33 > 0 {saw_rel_p33 = true}
			if want_pub_p33 > 0 {saw_pub_p33 = true}
			if want_rel_p33 > 0 && want_pub_p33 == 0 {saw_rel_unpub_p33 = true}
		}
	}
	testing.expect(t, saw_rel_p33 && saw_pub_p33 && saw_rel_unpub_p33)
}

// Allocation failure: the A walk above (direct Failure drained
// with good=false: veto latched at the drain, one unpublished
// release) and the C walk (Failure from Submitted taking the
// stored token), plus the Error-then-Drained count fold from
// Uncertain (1 release, 0 publications), run under a
// zero-budget allocator with 0 allocation attempts and
// unchanged whole-State literals. Assertions run after the
// real allocator is restored.
@(test)
allocation_failure_failure_episode_p33 :: proc(t: ^testing.T) {
	k_p33 := indep_key()
	ev_p33 := []d.Key_Event{
		{key = k_p33, fact = .Error},
		{key = k_p33, fact = .Drained},
	}
	obs_p33 := []d.Observation{
		{key = k_p33, fact = .Error, live = k_p33, token = true, pass_ok = true, open_now = true},
		{key = k_p33, fact = .Drained, live = k_p33, token = true, pass_ok = true, open_now = true},
	}
	fa_p33 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p33 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p33}
	s_a_p33 := d.initial_state()
	_, _ = d.apply_event(&s_a_p33, .Begin, 0, 0, true)
	_, _ = d.apply_event(&s_a_p33, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s_a_p33, .Failure, 1, 0, true)
	acc_da_p33, pub_da_p33 := d.apply_event(&s_a_p33, .Drained, 1, 0, false)
	s_c_p33 := d.initial_state()
	_, _ = d.apply_event(&s_c_p33, .Begin, 0, 0, true)
	_, _ = d.apply_event(&s_c_p33, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s_c_p33, .Submit, 1, 0, true)
	_, _ = d.apply_event(&s_c_p33, .Failure, 1, 0, false)
	acc_dc_p33, pub_dc_p33 := d.apply_event(&s_c_p33, .Drained, 1, 0, true)
	rel_p33 := d.count_releases(k_p33, .Uncertain, ev_p33)
	pub_p33 := d.count_publications(k_p33, .Uncertain, obs_p33)
	context.allocator = old_p33
	testing.expect(t, acc_da_p33 && acc_dc_p33 && !pub_da_p33 && !pub_dc_p33)
	testing.expect_value(t, s_a_p33, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, token = true, releases = 1, creates = 1, outcome = 6})
	testing.expect_value(t, s_c_p33, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 6})
	testing.expect_value(t, rel_p33, 1)
	testing.expect_value(t, pub_p33, 0)
	testing.expect_value(t, fa_p33.calls, 0)
	testing.expect_value(t, fa_p33.remaining, 0)
}

// Ownership: two machines interleaved step by step stay fully
// independent. A takes the clean Failure drain (one release,
// outcome 6, unpublished); B takes the clean Success drain
// (one release, outcome 5, published). A's drain leaves B's
// succeeded State identical, and B's drain leaves A's retired
// State identical.
@(test)
ownership_failure_success_machines_p33 :: proc(t: ^testing.T) {
	a_p33 := d.initial_state()
	b_p33 := d.initial_state()
	_, _ = d.apply_event(&a_p33, .Begin, 0, 0, true)
	_, _ = d.apply_event(&b_p33, .Begin, 0, 0, true)
	_, _ = d.apply_event(&a_p33, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&b_p33, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&a_p33, .Failure, 1, 0, true)
	_, _ = d.apply_event(&b_p33, .Success, 1, 0, true)
	pre_b_p33 := b_p33
	acc_ad_p33, pub_ad_p33 := d.apply_event(&a_p33, .Drained, 1, 0, true)
	testing.expect_value(t, b_p33, pre_b_p33)
	pre_a_p33 := a_p33
	acc_bd_p33, pub_bd_p33 := d.apply_event(&b_p33, .Drained, 1, 0, true)
	testing.expect(t, acc_ad_p33 && acc_bd_p33)
	testing.expect(t, !pub_ad_p33 && pub_bd_p33)
	testing.expect_value(t, a_p33, pre_a_p33)
	testing.expect_value(t, a_p33, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 6})
	testing.expect_value(t, b_p33, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
}

// Replay: phase-impossible callback ops are refused
// state-identical. Submit from Recording and a stale-serial
// Submit from Uncertain change nothing; after the exact
// Submit (Submitted, stored token held), Discard and
// Authorize from Submitted change nothing; Failure then
// takes the stored token to phase 6 and the exact Drained
// releases exactly once unpublished. A second Drained on
// the retired machine is refused state-identical. Every
// refused step compares whole-State equal to its snapshot.
@(test)
replay_submit_refusals_then_failure_p33 :: proc(t: ^testing.T) {
	st_p33 := d.initial_state()
	acc_b_p33, _ := d.apply_event(&st_p33, .Begin, 0, 0, true)
	testing.expect(t, acc_b_p33)
	testing.expect_value(t, st_p33, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	snap_p33 := st_p33
	acc1_p33, pub1_p33 := d.apply_event(&st_p33, .Submit, 1, 0, true)
	testing.expect(t, !acc1_p33 && !pub1_p33)
	testing.expect_value(t, st_p33, snap_p33)
	acc_a_p33, _ := d.apply_event(&st_p33, .Authorize, 1, 0, true)
	testing.expect(t, acc_a_p33)
	snap2_p33 := st_p33
	acc2_p33, pub2_p33 := d.apply_event(&st_p33, .Submit, 99, 0, true)
	testing.expect(t, !acc2_p33 && !pub2_p33)
	testing.expect_value(t, st_p33, snap2_p33)
	acc3_p33, _ := d.apply_event(&st_p33, .Submit, 1, 0, true)
	testing.expect(t, acc3_p33)
	testing.expect_value(t, st_p33, d.State{phase = 3, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1})
	snap3_p33 := st_p33
	acc4_p33, pub4_p33 := d.apply_event(&st_p33, .Discard, 1, 0, true)
	testing.expect(t, !acc4_p33 && !pub4_p33)
	testing.expect_value(t, st_p33, snap3_p33)
	acc5_p33, pub5_p33 := d.apply_event(&st_p33, .Authorize, 1, 0, true)
	testing.expect(t, !acc5_p33 && !pub5_p33)
	testing.expect_value(t, st_p33, snap3_p33)
	acc_f_p33, pub_f_p33 := d.apply_event(&st_p33, .Failure, 1, 0, false)
	testing.expect(t, acc_f_p33 && !pub_f_p33)
	testing.expect_value(t, st_p33, d.State{phase = 6, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 6})
	acc_d_p33, pub_d_p33 := d.apply_event(&st_p33, .Drained, 1, 0, true)
	testing.expect(t, acc_d_p33 && !pub_d_p33)
	snap4_p33 := st_p33
	acc6_p33, pub6_p33 := d.apply_event(&st_p33, .Drained, 1, 0, true)
	testing.expect(t, !acc6_p33 && !pub6_p33)
	testing.expect_value(t, st_p33, snap4_p33)
	testing.expect_value(t, st_p33, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 6})
}
