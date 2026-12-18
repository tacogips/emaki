#+build darwin
#+test
package video_host

// Independent tests, thirty-fifth pass (after the retry-35
// consumer repair: the covered-toggle trial polls boundedly
// until the resident is live again instead of reading a
// one-shot Unloaded snapshot): fresh coverage of the Close
// revocation axis and the Pending no-op inside an active
// episode at the decisions level. Close is a global op: it
// latches closing in any phase, which kills freshness, so a
// later Authorize vetoes and a later Drained releases
// unpublished even with outcome 5, a held token and no veto;
// Submit/Success/Discard transitions themselves are not
// gated by closing. Oracles are hand-derived from host.qnt
// applyEvent/act (fresh = not closing and live counters
// equal saved) as mirrored in decisions.odin; failures here
// indict production.

import "base:runtime"
import "core:testing"
import d "decisions"

// Numerical: Close revocation. A: a held-token Succeeded
// machine that closes before Drained still releases exactly
// once, outcome 5 and token held, but never publishes
// (fresh is false while closing); the no-Close control C
// publishes. B: Close from Recording makes the next good
// Authorize freshness-veto (stays Recording, veto latched),
// Edit is refused while closing, and Discard + Drained
// release once unpublished. D: a second Close and a Begin
// on the closed Gone machine are refused state-identical.
@(test)
numerical_close_revocation_matrix_p35 :: proc(t: ^testing.T) {
	{ // A: close before the releasing Drained.
		s_a_p35 := d.initial_state()
		_, _ = d.apply_event(&s_a_p35, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_a_p35, .Authorize, 1, 0, true)
		_, _ = d.apply_event(&s_a_p35, .Submit, 1, 0, true)
		_, _ = d.apply_event(&s_a_p35, .Success, 1, 0, true)
		testing.expect_value(t, s_a_p35, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5})
		acc_c_p35, pub_c_p35 := d.apply_event(&s_a_p35, .Close, 0, 0, true)
		testing.expect(t, acc_c_p35 && !pub_c_p35 && s_a_p35.closing)
		testing.expect(t, !d.fresh(s_a_p35))
		acc_d_p35, pub_d_p35 := d.apply_event(&s_a_p35, .Drained, 1, 0, true)
		testing.expect(t, acc_d_p35 && !pub_d_p35)
		testing.expect_value(t, s_a_p35, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, token = true, releases = 1, creates = 1, outcome = 5})
		snap_p35 := s_a_p35
		acc_c2_p35, pub_c2_p35 := d.apply_event(&s_a_p35, .Close, 0, 0, true)
		testing.expect(t, !acc_c2_p35 && !pub_c2_p35)
		testing.expect_value(t, s_a_p35, snap_p35)
		acc_b2_p35, pub_b2_p35 := d.apply_event(&s_a_p35, .Begin, 0, 0, true)
		testing.expect(t, !acc_b2_p35 && !pub_b2_p35)
		testing.expect_value(t, s_a_p35, snap_p35)
	}
	{ // C: identical episode without Close publishes.
		s_c_p35 := d.initial_state()
		_, _ = d.apply_event(&s_c_p35, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_c_p35, .Authorize, 1, 0, true)
		_, _ = d.apply_event(&s_c_p35, .Submit, 1, 0, true)
		_, _ = d.apply_event(&s_c_p35, .Success, 1, 0, true)
		acc_dc_p35, pub_dc_p35 := d.apply_event(&s_c_p35, .Drained, 1, 0, true)
		testing.expect(t, acc_dc_p35 && pub_dc_p35)
		testing.expect_value(t, s_c_p35, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
	}
	{ // B: close from Recording vetoes Authorize by freshness.
		s_b_p35 := d.initial_state()
		_, _ = d.apply_event(&s_b_p35, .Begin, 0, 0, true)
		acc_cb_p35, _ := d.apply_event(&s_b_p35, .Close, 0, 0, true)
		testing.expect(t, acc_cb_p35 && s_b_p35.closing && s_b_p35.phase == 1)
		snapb_p35 := s_b_p35
		acc_eb_p35, pub_eb_p35 := d.apply_event(&s_b_p35, .Edit, 0, 0, true)
		testing.expect(t, !acc_eb_p35 && !pub_eb_p35)
		testing.expect_value(t, s_b_p35, snapb_p35)
		acc_ab_p35, pub_ab_p35 := d.apply_event(&s_b_p35, .Authorize, 1, 0, true)
		testing.expect(t, acc_ab_p35 && !pub_ab_p35)
		testing.expect_value(t, s_b_p35, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, veto = true, creates = 1})
		_, _ = d.apply_event(&s_b_p35, .Discard, 1, 0, true)
		acc_db_p35, pub_db_p35 := d.apply_event(&s_b_p35, .Drained, 1, 0, true)
		testing.expect(t, acc_db_p35 && !pub_db_p35)
		testing.expect_value(t, s_b_p35, d.State{phase = 7, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, veto = true, releases = 1, creates = 1, outcome = 4})
	}
}

// Counterexample: every length-5 sequence over the alphabet
// {Close; Drained/good; Drained/bad; Pending} (1024
// sequences) applied to a held-token Succeeded machine.
// Independent invariant oracle: publications and releases
// stay bounded at one; a publication requires not closing
// before its step, no veto, a held token and outcome 5; a
// release at or after Close, or on a bad drain, is
// unpublished; Pending is always state-identical. Witnesses
// for a publication, a post-Close unpublished release and a
// bad-drain unpublished release all occur.
@(test)
counterexample_length5_close_revocation_p35 :: proc(t: ^testing.T) {
	ops_p35 := [4]d.Op{.Close, .Drained, .Drained, .Pending}
	goods_p35 := [4]bool{true, true, false, true}
	saw_pub_p35 := false
	saw_close_unpub_p35 := false
	saw_bad_unpub_p35 := false
	for code_p35 in 0 ..< 1024 {
		s_p35 := d.initial_state()
		_, _ = d.apply_event(&s_p35, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_p35, .Authorize, 1, 0, true)
		_, _ = d.apply_event(&s_p35, .Submit, 1, 0, true)
		_, _ = d.apply_event(&s_p35, .Success, 1, 0, true)
		testing.expect_value(t, s_p35.phase, 5)
		testing.expect(t, s_p35.token && s_p35.outcome == 5 && !s_p35.veto && !s_p35.closing)
		digits_p35: [5]int
		tmp_p35 := code_p35
		for pos_p35 in 0 ..< 5 {
			digits_p35[pos_p35] = tmp_p35 % 4
			tmp_p35 /= 4
		}
		pubs_p35 := 0
		for pos_p35 in 0 ..< 5 {
			sym_p35 := digits_p35[pos_p35]
			op_p35 := ops_p35[sym_p35]
			good_p35 := goods_p35[sym_p35]
			pre_p35 := s_p35
			_, published_p35 := d.apply_event(&s_p35, op_p35, 1, 0, good_p35)
			if published_p35 {
				pubs_p35 += 1
				saw_pub_p35 = true
				testing.expect(t, !pre_p35.closing && !s_p35.veto && s_p35.token && s_p35.outcome == 5)
			}
			if op_p35 == .Pending {
				testing.expect_value(t, s_p35, pre_p35)
			}
			if op_p35 == .Close {
				testing.expect(t, s_p35.closing)
			}
			if s_p35.releases > pre_p35.releases {
				if pre_p35.closing && !published_p35 {saw_close_unpub_p35 = true}
				if op_p35 == .Drained && !good_p35 && !published_p35 {saw_bad_unpub_p35 = true}
				if pre_p35.closing {testing.expect(t, !published_p35)}
			}
			testing.expect(t, pubs_p35 <= 1)
			testing.expect(t, s_p35.releases <= 1)
		}
	}
	testing.expect(t, saw_pub_p35 && saw_close_unpub_p35 && saw_bad_unpub_p35)
}

// Allocation failure: the close-before-drain walk (held
// token, outcome 5, one unpublished release, closing
// latched) and the close-from-Recording walk (freshness-
// vetoed Authorize, discarded unpublished release) run
// under a zero-budget allocator with 0 allocation attempts
// and unchanged whole-State literals. Assertions run after
// the real allocator is restored.
@(test)
allocation_failure_close_revocation_walks_p35 :: proc(t: ^testing.T) {
	fa_p35 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p35 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p35}
	s_a_p35 := d.initial_state()
	_, _ = d.apply_event(&s_a_p35, .Begin, 0, 0, true)
	_, _ = d.apply_event(&s_a_p35, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s_a_p35, .Submit, 1, 0, true)
	_, _ = d.apply_event(&s_a_p35, .Success, 1, 0, true)
	_, _ = d.apply_event(&s_a_p35, .Close, 0, 0, true)
	acc_da_p35, pub_da_p35 := d.apply_event(&s_a_p35, .Drained, 1, 0, true)
	s_b_p35 := d.initial_state()
	_, _ = d.apply_event(&s_b_p35, .Begin, 0, 0, true)
	_, _ = d.apply_event(&s_b_p35, .Close, 0, 0, true)
	_, _ = d.apply_event(&s_b_p35, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s_b_p35, .Discard, 1, 0, true)
	acc_db_p35, pub_db_p35 := d.apply_event(&s_b_p35, .Drained, 1, 0, true)
	context.allocator = old_p35
	testing.expect(t, acc_da_p35 && acc_db_p35 && !pub_da_p35 && !pub_db_p35)
	testing.expect_value(t, s_a_p35, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, token = true, releases = 1, creates = 1, outcome = 5})
	testing.expect_value(t, s_b_p35, d.State{phase = 7, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, veto = true, releases = 1, creates = 1, outcome = 4})
	testing.expect_value(t, fa_p35.calls, 0)
	testing.expect_value(t, fa_p35.remaining, 0)
}

// Ownership: interleaved machines, one closing before its
// drain and one not. Both reach held-token Succeeded with
// identical whole States; B closes, so its drain releases
// unpublished while A's later drain still publishes. B's
// Close and drain leave A's whole State identical. Final
// States differ only in the closing field.
@(test)
ownership_close_divergence_p35 :: proc(t: ^testing.T) {
	a_p35 := d.initial_state()
	b_p35 := d.initial_state()
	_, _ = d.apply_event(&a_p35, .Begin, 0, 0, true)
	_, _ = d.apply_event(&b_p35, .Begin, 0, 0, true)
	_, _ = d.apply_event(&a_p35, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&b_p35, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&a_p35, .Submit, 1, 0, true)
	_, _ = d.apply_event(&b_p35, .Submit, 1, 0, true)
	_, _ = d.apply_event(&a_p35, .Success, 1, 0, true)
	_, _ = d.apply_event(&b_p35, .Success, 1, 0, true)
	testing.expect_value(t, a_p35, b_p35)
	pre_a_p35 := a_p35
	acc_bc_p35, _ := d.apply_event(&b_p35, .Close, 0, 0, true)
	testing.expect(t, acc_bc_p35)
	testing.expect_value(t, a_p35, pre_a_p35)
	acc_bd_p35, pub_bd_p35 := d.apply_event(&b_p35, .Drained, 1, 0, true)
	testing.expect(t, acc_bd_p35 && !pub_bd_p35)
	testing.expect_value(t, a_p35, pre_a_p35)
	acc_ad_p35, pub_ad_p35 := d.apply_event(&a_p35, .Drained, 1, 0, true)
	testing.expect(t, acc_ad_p35 && pub_ad_p35)
	testing.expect_value(t, a_p35, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
	testing.expect_value(t, b_p35, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, token = true, releases = 1, creates = 1, outcome = 5})
}

// Replay: Pending refusals and Close inside an active
// episode. From Uncertain, Pending with the exact serial
// and with a stale serial are both refused state-identical.
// Close then latches only closing; Edit and a second Close
// are refused state-identical while closing, yet Submit
// still transfers on the good flag and Success takes the
// stored token (closing gates publication via freshness,
// not the transitions). The Drained releases exactly once
// unpublished. Every refused step compares whole-State
// equal to its snapshot.
@(test)
replay_pending_close_refusals_then_drain_p35 :: proc(t: ^testing.T) {
	st_p35 := d.initial_state()
	_, _ = d.apply_event(&st_p35, .Begin, 0, 0, true)
	_, _ = d.apply_event(&st_p35, .Authorize, 1, 0, true)
	testing.expect_value(t, st_p35, d.State{phase = 2, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	snap_p35 := st_p35
	acc1_p35, pub1_p35 := d.apply_event(&st_p35, .Pending, 1, 0, true)
	testing.expect(t, !acc1_p35 && !pub1_p35)
	testing.expect_value(t, st_p35, snap_p35)
	acc2_p35, pub2_p35 := d.apply_event(&st_p35, .Pending, 99, 0, true)
	testing.expect(t, !acc2_p35 && !pub2_p35)
	testing.expect_value(t, st_p35, snap_p35)
	acc_c_p35, _ := d.apply_event(&st_p35, .Close, 0, 0, true)
	testing.expect(t, acc_c_p35 && st_p35.closing)
	testing.expect_value(t, st_p35, d.State{phase = 2, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, creates = 1})
	snap2_p35 := st_p35
	acc3_p35, pub3_p35 := d.apply_event(&st_p35, .Edit, 0, 0, true)
	testing.expect(t, !acc3_p35 && !pub3_p35)
	testing.expect_value(t, st_p35, snap2_p35)
	acc4_p35, pub4_p35 := d.apply_event(&st_p35, .Pending, 1, 0, true)
	testing.expect(t, !acc4_p35 && !pub4_p35)
	testing.expect_value(t, st_p35, snap2_p35)
	acc5_p35, pub5_p35 := d.apply_event(&st_p35, .Close, 0, 0, true)
	testing.expect(t, !acc5_p35 && !pub5_p35)
	testing.expect_value(t, st_p35, snap2_p35)
	acc_s_p35, _ := d.apply_event(&st_p35, .Submit, 1, 0, true)
	testing.expect(t, acc_s_p35)
	testing.expect_value(t, st_p35, d.State{phase = 3, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, token = true, creates = 1})
	acc_x_p35, pub_x_p35 := d.apply_event(&st_p35, .Success, 1, 0, false)
	testing.expect(t, acc_x_p35 && !pub_x_p35)
	acc_d_p35, pub_d_p35 := d.apply_event(&st_p35, .Drained, 1, 0, true)
	testing.expect(t, acc_d_p35 && !pub_d_p35)
	testing.expect_value(t, st_p35, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, token = true, releases = 1, creates = 1, outcome = 5})
}
