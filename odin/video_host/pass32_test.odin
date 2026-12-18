#+build darwin
#+test
package video_host

// Independent tests, thirty-second pass (after the retry-32
// execl foreign-signature compile failure, repaired in
// directed2_test.odin by deleting the test-local `execl`
// redeclaration and calling core:sys/posix `execl` directly):
// fresh coverage of the global-op axes (Edit/Seek/Resize/
// Close/Pending), which ignore the callback serial/mismatch
// key, and of their interaction with the saved-counter
// freshness gate on Authorize. Oracles are hand-derived from
// host.qnt applyEvent/act as mirrored in decisions.odin
// (apply_pure globals first; Authorize requires fresh).

import "base:runtime"
import "core:testing"
import d "decisions"

// Numerical: Begin saves (1,1,1); Edit/Seek/Resize then move
// live counters to (2,3,2), so a good Authorize is refused
// freshness, vetoes, and stays Recording. The episode can
// only retire unpublished: Discard then Drained releases
// exactly once with outcome 4. Whole-State literals.
@(test)
numerical_global_ops_stale_saved_authorize_p32 :: proc(t: ^testing.T) {
	st_p32 := d.initial_state()
	acc_b_p32, pub_b_p32 := d.apply_event(&st_p32, .Begin, 0, 0, true)
	testing.expect(t, acc_b_p32 && !pub_b_p32)
	testing.expect_value(t, st_p32, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	acc_e_p32, _ := d.apply_event(&st_p32, .Edit, 0, 0, true)
	acc_sk_p32, _ := d.apply_event(&st_p32, .Seek, 0, 0, true)
	acc_r_p32, _ := d.apply_event(&st_p32, .Resize, 0, 0, true)
	testing.expect(t, acc_e_p32 && acc_sk_p32 && acc_r_p32)
	testing.expect(t, !d.fresh(st_p32))
	acc_a_p32, pub_a_p32 := d.apply_event(&st_p32, .Authorize, 1, 0, true)
	testing.expect(t, acc_a_p32 && !pub_a_p32)
	testing.expect_value(t, st_p32.phase, 1)
	testing.expect(t, st_p32.veto)
	acc_d_p32, _ := d.apply_event(&st_p32, .Discard, 1, 0, true)
	acc_dr_p32, pub_dr_p32 := d.apply_event(&st_p32, .Drained, 1, 0, true)
	testing.expect(t, acc_d_p32 && acc_dr_p32 && !pub_dr_p32)
	testing.expect_value(t, st_p32, d.State{phase = 7, serial = 1, seq = 1, layout = 2, damage = 3, surface = 2, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 1, creates = 1, outcome = 4})
}

// Counterexample: every length-3 sequence over the global
// ops {Edit, Seek, Resize, Close, Pending} (125 sequences)
// from initial_state, with junk serial/mismatch arguments
// (globals ignore the callback key). An independent oracle
// fold (Close latches closing; Edit/Seek/Resize apply only
// while not closing; Pending is a no-op) predicts the
// accepted pulse and every counter at every step. No episode
// ever begins: phase/serial/counters of activity stay at
// their initial values and fresh stays false throughout
// because the saved counters remain 0.
@(test)
counterexample_length3_global_ops_p32 :: proc(t: ^testing.T) {
	ops_p32 := [5]d.Op{.Edit, .Seek, .Resize, .Close, .Pending}
	saw_closed_p32 := false
	saw_pristine_p32 := false
	for seq_p32 in 0 ..< 125 {
		st_p32 := d.initial_state()
		l_p32, dm_p32, s_p32 := 1, 1, 1
		closing_p32 := false
		rem_p32 := seq_p32
		for ix_p32 in 0 ..< 3 {
			_ = ix_p32
			digit_p32 := rem_p32 % 5
			rem_p32 /= 5
			op_p32 := ops_p32[digit_p32]
			acc_want_p32 := false
			#partial switch op_p32 {
			case .Close:
				acc_want_p32 = !closing_p32
				closing_p32 = true
			case .Edit:
				acc_want_p32 = !closing_p32
				if !closing_p32 {l_p32 += 1; dm_p32 += 1}
			case .Seek:
				acc_want_p32 = !closing_p32
				if !closing_p32 {dm_p32 += 1}
			case .Resize:
				acc_want_p32 = !closing_p32
				if !closing_p32 {s_p32 += 1}
			case .Pending:
			}
			acc_p32, pub_p32 := d.apply_event(&st_p32, op_p32, 99, 7, true)
			testing.expect_value(t, acc_p32, acc_want_p32)
			testing.expect(t, !pub_p32)
			testing.expect_value(t, st_p32.layout, l_p32)
			testing.expect_value(t, st_p32.damage, dm_p32)
			testing.expect_value(t, st_p32.surface, s_p32)
			testing.expect_value(t, st_p32.closing, closing_p32)
			testing.expect_value(t, st_p32.phase, 0)
			testing.expect_value(t, st_p32.serial, 0)
			testing.expect_value(t, st_p32.seq, 0)
			testing.expect_value(t, st_p32.submitted, 0)
			testing.expect_value(t, st_p32.releases, 0)
			testing.expect_value(t, st_p32.creates, 0)
			testing.expect_value(t, st_p32.outcome, 0)
			testing.expect_value(t, st_p32.saved_layout, 0)
			testing.expect_value(t, st_p32.saved_damage, 0)
			testing.expect_value(t, st_p32.saved_surface, 0)
			testing.expect(t, !st_p32.token && !st_p32.veto && !st_p32.pinned)
			testing.expect(t, !d.fresh(st_p32))
		}
		if closing_p32 {saw_closed_p32 = true}
		if !closing_p32 && l_p32 == 1 && dm_p32 == 1 && s_p32 == 1 {saw_pristine_p32 = true}
	}
	testing.expect(t, saw_closed_p32)
	testing.expect(t, saw_pristine_p32)
}

// Allocation failure: the numerical trace above (Begin,
// Edit/Seek/Resize, freshness-vetoed Authorize, Discard,
// unpublished Drained) runs under a zero-budget allocator
// with 0 allocation attempts and an unchanged whole-State
// literal. Assertions run after the real allocator returns.
@(test)
allocation_failure_global_ops_walk_p32 :: proc(t: ^testing.T) {
	fa_p32 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p32 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p32}
	st_p32 := d.initial_state()
	acc_b_p32, _ := d.apply_event(&st_p32, .Begin, 0, 0, true)
	_, _ = d.apply_event(&st_p32, .Edit, 0, 0, true)
	_, _ = d.apply_event(&st_p32, .Seek, 0, 0, true)
	_, _ = d.apply_event(&st_p32, .Resize, 0, 0, true)
	acc_a_p32, pub_a_p32 := d.apply_event(&st_p32, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&st_p32, .Discard, 1, 0, true)
	acc_dr_p32, pub_dr_p32 := d.apply_event(&st_p32, .Drained, 1, 0, true)
	context.allocator = old_p32
	testing.expect(t, acc_b_p32 && acc_a_p32 && acc_dr_p32)
	testing.expect(t, !pub_a_p32 && !pub_dr_p32)
	testing.expect_value(t, st_p32, d.State{phase = 7, serial = 1, seq = 1, layout = 2, damage = 3, surface = 2, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 1, creates = 1, outcome = 4})
	testing.expect_value(t, fa_p32.calls, 0)
	testing.expect_value(t, fa_p32.remaining, 0)
}

// Ownership: two machines whose global counters diverge.
// A edits/seeks/resizes BEFORE Begin, so its saved counters
// are (2,3,2) and it stays fresh: Authorize, direct Success
// and Drained publish exactly once. B begins pristine
// (saved 1,1,1), then edits, so its good Authorize vetoes on
// freshness and its episode drains unpublished. Closing B
// afterwards leaves A's whole State identical.
@(test)
ownership_divergent_saved_counters_p32 :: proc(t: ^testing.T) {
	a_p32 := d.initial_state()
	b_p32 := d.initial_state()
	_, _ = d.apply_event(&a_p32, .Edit, 0, 0, true)
	_, _ = d.apply_event(&b_p32, .Begin, 0, 0, true)
	_, _ = d.apply_event(&a_p32, .Seek, 0, 0, true)
	_, _ = d.apply_event(&b_p32, .Edit, 0, 0, true)
	_, _ = d.apply_event(&a_p32, .Resize, 0, 0, true)
	acc_ba_p32, pub_ba_p32 := d.apply_event(&b_p32, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&a_p32, .Begin, 0, 0, true)
	acc_aa_p32, _ := d.apply_event(&a_p32, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&b_p32, .Discard, 1, 0, true)
	_, _ = d.apply_event(&a_p32, .Success, 1, 0, true)
	acc_bd_p32, pub_bd_p32 := d.apply_event(&b_p32, .Drained, 1, 0, true)
	acc_ad_p32, pub_ad_p32 := d.apply_event(&a_p32, .Drained, 1, 0, true)
	testing.expect(t, acc_ba_p32 && acc_aa_p32 && acc_bd_p32 && acc_ad_p32)
	testing.expect(t, !pub_ba_p32 && !pub_bd_p32 && pub_ad_p32)
	testing.expect_value(t, b_p32.phase, 7)
	testing.expect(t, b_p32.veto)
	pre_a_p32 := a_p32
	acc_bc_p32, _ := d.apply_event(&b_p32, .Close, 0, 0, true)
	testing.expect(t, acc_bc_p32 && b_p32.closing)
	testing.expect_value(t, a_p32, pre_a_p32)
	testing.expect_value(t, a_p32, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 2, damage = 3, surface = 2, saved_layout = 2, saved_damage = 3, saved_surface = 2, token = true, releases = 1, creates = 1, outcome = 5})
	testing.expect_value(t, b_p32, d.State{phase = 7, serial = 1, seq = 1, layout = 2, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, veto = true, releases = 1, creates = 1, outcome = 4})
}

// Replay: the mismatch gate. After Begin, Authorize and
// Success with mismatch=1 are refused state-identical; a
// global Edit with junk serial/mismatch still applies
// (layout/damage 2,2); Discard mismatched is refused, then
// Discard exact lands (phase 4, outcome 4); Drained
// mismatched is refused, Drained exact releases once,
// unpublished. Every refused step is whole-State identical
// to its pre-step snapshot and reports accepted=false.
@(test)
replay_mismatch_refusals_p32 :: proc(t: ^testing.T) {
	st_p32 := d.initial_state()
	acc_b_p32, _ := d.apply_event(&st_p32, .Begin, 0, 0, true)
	testing.expect(t, acc_b_p32)
	testing.expect_value(t, st_p32, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	snap_p32 := st_p32
	acc1_p32, pub1_p32 := d.apply_event(&st_p32, .Authorize, 1, 1, true)
	testing.expect(t, !acc1_p32 && !pub1_p32)
	testing.expect_value(t, st_p32, snap_p32)
	acc2_p32, pub2_p32 := d.apply_event(&st_p32, .Success, 1, 1, true)
	testing.expect(t, !acc2_p32 && !pub2_p32)
	testing.expect_value(t, st_p32, snap_p32)
	acc_e_p32, _ := d.apply_event(&st_p32, .Edit, 99, 7, true)
	testing.expect(t, acc_e_p32)
	snap2_p32 := st_p32
	acc3_p32, _ := d.apply_event(&st_p32, .Discard, 1, 1, true)
	testing.expect(t, !acc3_p32)
	testing.expect_value(t, st_p32, snap2_p32)
	acc_d_p32, _ := d.apply_event(&st_p32, .Discard, 1, 0, true)
	testing.expect(t, acc_d_p32)
	snap3_p32 := st_p32
	acc4_p32, pub4_p32 := d.apply_event(&st_p32, .Drained, 1, 1, true)
	testing.expect(t, !acc4_p32 && !pub4_p32)
	testing.expect_value(t, st_p32, snap3_p32)
	acc_dr_p32, pub_dr_p32 := d.apply_event(&st_p32, .Drained, 1, 0, true)
	testing.expect(t, acc_dr_p32 && !pub_dr_p32)
	testing.expect_value(t, st_p32, d.State{phase = 7, serial = 1, seq = 1, layout = 2, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 1, outcome = 4})
}
