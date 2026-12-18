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
//
// Retry-36 tests appended below (no new pass file): after
// the retry-36 consumer repair (stale plan slices must never
// be written through after a layout rebuild; re-query and
// re-find by identity instead), the decisions-level analogue
// is pinned here — global counter movement between terminal
// success and the releasing drain makes the episode stale,
// stale-serial/mismatched drains are refused state-identical
// and never consume the release, and only an exact drain on
// a re-saved episode publishes.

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

// Numerical (retry-36 regression): movement between Success
// and Drained, then stale drain attempts, then the exact
// drain. A: Edit after the held-token Succeeded moves
// layout/damage to 2/2; a stale-serial Drained and a
// mismatched Drained are refused state-identical (the
// release is not consumed by a stale identity); the exact
// Drained releases exactly once unpublished (live counters
// no longer equal the saved ones, outcome 5, token held, no
// veto). C: the identical episode without the Edit, with the
// same stale attempts first, publishes on the exact drain.
@(test)
numerical_movement_then_stale_drains_p36 :: proc(t: ^testing.T) {
	{ // A: Edit, stale attempts, exact drain releases unpublished.
		s_a_p36 := d.initial_state()
		_, _ = d.apply_event(&s_a_p36, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_a_p36, .Authorize, 1, 0, true)
		_, _ = d.apply_event(&s_a_p36, .Submit, 1, 0, true)
		_, _ = d.apply_event(&s_a_p36, .Success, 1, 0, true)
		testing.expect_value(t, s_a_p36, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5})
		acc_e_p36, pub_e_p36 := d.apply_event(&s_a_p36, .Edit, 999, 7, true)
		testing.expect(t, acc_e_p36 && !pub_e_p36)
		testing.expect_value(t, s_a_p36, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 2, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5})
		snap_p36 := s_a_p36
		acc_s1_p36, pub_s1_p36 := d.apply_event(&s_a_p36, .Drained, 999, 0, true)
		testing.expect(t, !acc_s1_p36 && !pub_s1_p36)
		testing.expect_value(t, s_a_p36, snap_p36)
		acc_s2_p36, pub_s2_p36 := d.apply_event(&s_a_p36, .Drained, 1, 1, true)
		testing.expect(t, !acc_s2_p36 && !pub_s2_p36)
		testing.expect_value(t, s_a_p36, snap_p36)
		acc_d_p36, pub_d_p36 := d.apply_event(&s_a_p36, .Drained, 1, 0, true)
		testing.expect(t, acc_d_p36 && !pub_d_p36)
		testing.expect_value(t, s_a_p36, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 2, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
	}
	{ // C: no Edit; the same stale attempts publish on drain.
		s_c_p36 := d.initial_state()
		_, _ = d.apply_event(&s_c_p36, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_c_p36, .Authorize, 1, 0, true)
		_, _ = d.apply_event(&s_c_p36, .Submit, 1, 0, true)
		_, _ = d.apply_event(&s_c_p36, .Success, 1, 0, true)
		snap_c_p36 := s_c_p36
		acc_s1_p36, pub_s1_p36 := d.apply_event(&s_c_p36, .Drained, 999, 0, true)
		testing.expect(t, !acc_s1_p36 && !pub_s1_p36)
		testing.expect_value(t, s_c_p36, snap_c_p36)
		acc_s2_p36, pub_s2_p36 := d.apply_event(&s_c_p36, .Drained, 1, 1, true)
		testing.expect(t, !acc_s2_p36 && !pub_s2_p36)
		testing.expect_value(t, s_c_p36, snap_c_p36)
		acc_d_p36, pub_d_p36 := d.apply_event(&s_c_p36, .Drained, 1, 0, true)
		testing.expect(t, acc_d_p36 && pub_d_p36)
		testing.expect_value(t, s_c_p36, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
	}
}

// Counterexample (retry-36): every length-5 sequence over
// {Edit; Drained exact; Drained stale serial; Drained
// mismatch} (1024 sequences) applied to a held-token
// Succeeded machine. Independent invariant oracle: stale and
// mismatched drains are always state-identical and never
// consume the release; Edit always moves layout+damage by
// one; a publication requires an exact drain while no prior
// Edit has moved the live counters from the saved ones, with
// token held and outcome 5; releases/publications bounded at
// one. Witnesses: a publication, a publication after a stale
// attempt, an unpublished release after movement, and a
// release after a stale attempt.
@(test)
counterexample_length5_movement_stale_drains_p36 :: proc(t: ^testing.T) {
	ops_p36 := [4]d.Op{.Edit, .Drained, .Drained, .Drained}
	serials_p36 := [4]int{999, 1, 999, 1}
	mismatches_p36 := [4]int{7, 0, 0, 1}
	saw_pub_p36 := false
	saw_pub_after_stale_p36 := false
	saw_unpub_release_p36 := false
	saw_release_after_stale_p36 := false
	for code_p36 in 0 ..< 1024 {
		s_p36 := d.initial_state()
		_, _ = d.apply_event(&s_p36, .Begin, 0, 0, true)
		_, _ = d.apply_event(&s_p36, .Authorize, 1, 0, true)
		_, _ = d.apply_event(&s_p36, .Submit, 1, 0, true)
		_, _ = d.apply_event(&s_p36, .Success, 1, 0, true)
		testing.expect_value(t, s_p36.phase, 5)
		testing.expect(t, s_p36.token && s_p36.outcome == 5 && !s_p36.veto && !s_p36.closing)
		digits_p36: [5]int
		tmp_p36 := code_p36
		for pos_p36 in 0 ..< 5 {
			digits_p36[pos_p36] = tmp_p36 % 4
			tmp_p36 /= 4
		}
		pubs_p36 := 0
		stale_pending_p36 := false
		for pos_p36 in 0 ..< 5 {
			sym_p36 := digits_p36[pos_p36]
			pre_p36 := s_p36
			moved_p36 := pre_p36.layout != pre_p36.saved_layout || pre_p36.damage != pre_p36.saved_damage || pre_p36.surface != pre_p36.saved_surface
			acc_p36, published_p36 := d.apply_event(&s_p36, ops_p36[sym_p36], serials_p36[sym_p36], mismatches_p36[sym_p36], true)
			if sym_p36 == 0 {
				testing.expect(t, acc_p36 && !published_p36)
				testing.expect_value(t, s_p36.layout, pre_p36.layout + 1)
				testing.expect_value(t, s_p36.damage, pre_p36.damage + 1)
				testing.expect_value(t, s_p36.surface, pre_p36.surface)
			}
			if sym_p36 == 2 || sym_p36 == 3 {
				testing.expect(t, !acc_p36 && !published_p36)
				testing.expect_value(t, s_p36, pre_p36)
				if pre_p36.phase == 5 {stale_pending_p36 = true}
			}
			if sym_p36 == 1 {
				if pre_p36.phase == 5 {
					testing.expect(t, acc_p36)
					testing.expect_value(t, s_p36.phase, 7)
					testing.expect_value(t, s_p36.releases, pre_p36.releases + 1)
					testing.expect(t, published_p36 == !moved_p36)
					if published_p36 {
						saw_pub_p36 = true
						if stale_pending_p36 {saw_pub_after_stale_p36 = true}
					} else if moved_p36 {
						saw_unpub_release_p36 = true
					}
					if stale_pending_p36 {saw_release_after_stale_p36 = true}
				} else {
					testing.expect(t, !acc_p36 && !published_p36)
					testing.expect_value(t, s_p36, pre_p36)
				}
			}
			if published_p36 {
				pubs_p36 += 1
				testing.expect(t, !moved_p36 && !s_p36.veto && s_p36.token && s_p36.outcome == 5 && !s_p36.closing)
			}
			testing.expect(t, pubs_p36 <= 1)
			testing.expect(t, s_p36.releases <= 1)
		}
	}
	testing.expect(t, saw_pub_p36 && saw_pub_after_stale_p36 && saw_unpub_release_p36 && saw_release_after_stale_p36)
}

// Allocation failure (retry-36): the movement-then-stale-
// drains walk (one unpublished release) and the no-movement
// control (one publication) run under a zero-budget
// allocator with 0 allocation attempts and unchanged
// whole-State literals. Assertions run after the real
// allocator is restored.
@(test)
allocation_failure_movement_stale_drains_p36 :: proc(t: ^testing.T) {
	fa_p36 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p36 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p36}
	s_a_p36 := d.initial_state()
	_, _ = d.apply_event(&s_a_p36, .Begin, 0, 0, true)
	_, _ = d.apply_event(&s_a_p36, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s_a_p36, .Submit, 1, 0, true)
	_, _ = d.apply_event(&s_a_p36, .Success, 1, 0, true)
	_, _ = d.apply_event(&s_a_p36, .Edit, 999, 7, true)
	_, _ = d.apply_event(&s_a_p36, .Drained, 999, 0, true)
	_, _ = d.apply_event(&s_a_p36, .Drained, 1, 1, true)
	acc_da_p36, pub_da_p36 := d.apply_event(&s_a_p36, .Drained, 1, 0, true)
	s_c_p36 := d.initial_state()
	_, _ = d.apply_event(&s_c_p36, .Begin, 0, 0, true)
	_, _ = d.apply_event(&s_c_p36, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s_c_p36, .Submit, 1, 0, true)
	_, _ = d.apply_event(&s_c_p36, .Success, 1, 0, true)
	_, _ = d.apply_event(&s_c_p36, .Drained, 999, 0, true)
	acc_dc_p36, pub_dc_p36 := d.apply_event(&s_c_p36, .Drained, 1, 0, true)
	context.allocator = old_p36
	testing.expect(t, acc_da_p36 && acc_dc_p36 && !pub_da_p36 && pub_dc_p36)
	testing.expect_value(t, s_a_p36, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 2, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
	testing.expect_value(t, s_c_p36, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
	testing.expect_value(t, fa_p36.calls, 0)
	testing.expect_value(t, fa_p36.remaining, 0)
}

// Ownership (retry-36): interleaved machines at identical
// held-token Succeeded states. A moves (Edit with a junk
// key) and makes stale/mismatched drain attempts; B makes
// none. B's exact drain publishes while A's whole State is
// untouched by every B step; A's exact drain then releases
// unpublished while B's final State is untouched. Final
// States differ only in layout/damage.
@(test)
ownership_movement_stale_drains_independent_p36 :: proc(t: ^testing.T) {
	a_p36 := d.initial_state()
	b_p36 := d.initial_state()
	_, _ = d.apply_event(&a_p36, .Begin, 0, 0, true)
	_, _ = d.apply_event(&b_p36, .Begin, 0, 0, true)
	_, _ = d.apply_event(&a_p36, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&b_p36, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&a_p36, .Submit, 1, 0, true)
	_, _ = d.apply_event(&b_p36, .Submit, 1, 0, true)
	_, _ = d.apply_event(&a_p36, .Success, 1, 0, true)
	_, _ = d.apply_event(&b_p36, .Success, 1, 0, true)
	testing.expect_value(t, a_p36, b_p36)
	pre_b_p36 := b_p36
	acc_ea_p36, _ := d.apply_event(&a_p36, .Edit, 999, 7, true)
	testing.expect(t, acc_ea_p36)
	testing.expect_value(t, b_p36, pre_b_p36)
	snap_a_p36 := a_p36
	acc_s1_p36, pub_s1_p36 := d.apply_event(&a_p36, .Drained, 999, 0, true)
	testing.expect(t, !acc_s1_p36 && !pub_s1_p36)
	testing.expect_value(t, a_p36, snap_a_p36)
	testing.expect_value(t, b_p36, pre_b_p36)
	acc_s2_p36, pub_s2_p36 := d.apply_event(&a_p36, .Drained, 1, 1, true)
	testing.expect(t, !acc_s2_p36 && !pub_s2_p36)
	testing.expect_value(t, a_p36, snap_a_p36)
	testing.expect_value(t, b_p36, pre_b_p36)
	acc_bd_p36, pub_bd_p36 := d.apply_event(&b_p36, .Drained, 1, 0, true)
	testing.expect(t, acc_bd_p36 && pub_bd_p36)
	testing.expect_value(t, a_p36, snap_a_p36)
	final_b_p36 := b_p36
	acc_ad_p36, pub_ad_p36 := d.apply_event(&a_p36, .Drained, 1, 0, true)
	testing.expect(t, acc_ad_p36 && !pub_ad_p36)
	testing.expect_value(t, b_p36, final_b_p36)
	testing.expect_value(t, a_p36, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 2, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
	testing.expect_value(t, b_p36, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
}

// Replay (retry-36 regression trace): a held-token episode
// succeeds, a global Edit (layout rebuild) moves the live
// counters, stale-serial and mismatched drains are refused
// state-identical, and the exact drain releases once
// unpublished. A further Edit and a fresh Begin re-save the
// grown counters (3,3,1); the second episode (serial 2)
// succeeds on its stored token and publishes on drain.
// Whole-State literals at every boundary.
@(test)
replay_movement_stale_drains_then_rebegin_p36 :: proc(t: ^testing.T) {
	st_p36 := d.initial_state()
	_, _ = d.apply_event(&st_p36, .Begin, 0, 0, true)
	_, _ = d.apply_event(&st_p36, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&st_p36, .Submit, 1, 0, true)
	_, _ = d.apply_event(&st_p36, .Success, 1, 0, true)
	testing.expect_value(t, st_p36, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5})
	_, _ = d.apply_event(&st_p36, .Edit, 999, 7, true)
	snap_p36 := st_p36
	testing.expect_value(t, snap_p36, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 2, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5})
	acc1_p36, pub1_p36 := d.apply_event(&st_p36, .Drained, 999, 0, true)
	testing.expect(t, !acc1_p36 && !pub1_p36)
	testing.expect_value(t, st_p36, snap_p36)
	acc2_p36, pub2_p36 := d.apply_event(&st_p36, .Drained, 1, 1, true)
	testing.expect(t, !acc2_p36 && !pub2_p36)
	testing.expect_value(t, st_p36, snap_p36)
	acc_d_p36, pub_d_p36 := d.apply_event(&st_p36, .Drained, 1, 0, true)
	testing.expect(t, acc_d_p36 && !pub_d_p36)
	testing.expect_value(t, st_p36, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 2, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
	_, _ = d.apply_event(&st_p36, .Edit, 999, 0, true)
	acc_b_p36, _ := d.apply_event(&st_p36, .Begin, 999, 0, true)
	testing.expect(t, acc_b_p36)
	testing.expect_value(t, st_p36, d.State{phase = 1, serial = 2, seq = 2, submitted = 1, layout = 3, damage = 3, surface = 1, saved_layout = 3, saved_damage = 3, saved_surface = 1, releases = 1, creates = 2})
	_, _ = d.apply_event(&st_p36, .Authorize, 2, 0, true)
	_, _ = d.apply_event(&st_p36, .Submit, 2, 0, true)
	acc_s_p36, pub_s_p36 := d.apply_event(&st_p36, .Success, 2, 0, false)
	testing.expect(t, acc_s_p36 && !pub_s_p36)
	testing.expect_value(t, st_p36, d.State{phase = 5, serial = 2, seq = 2, submitted = 2, layout = 3, damage = 3, surface = 1, saved_layout = 3, saved_damage = 3, saved_surface = 1, token = true, releases = 1, creates = 2, outcome = 5})
	acc_d2_p36, pub_d2_p36 := d.apply_event(&st_p36, .Drained, 2, 0, true)
	testing.expect(t, acc_d2_p36 && pub_d2_p36)
	testing.expect_value(t, st_p36, d.State{phase = 7, serial = 2, seq = 2, submitted = 2, layout = 3, damage = 3, surface = 1, saved_layout = 3, saved_damage = 3, saved_surface = 1, token = true, releases = 2, creates = 2, outcome = 5})
}
