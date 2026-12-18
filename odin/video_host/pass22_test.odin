#+build darwin
#+test
package video_host

// Independent tests, twenty-second pass (after the retry-22 live
// repair): the twenty-second verify log
// (evidence directory video-host.n35q4i07, exit 1) passed Lean
// (76 theorems, axiom audit ok), Quint check, the consumer
// dependency closure, odin test odin/video_host (145 tests) and
// every baseline suite in both compiler modes, both offscreen
// consumer runs, and the none-mode supervised live run
// (VIDEO_HOST_WINDOW_OK first=0 second=3 submitted=9 finished=9
// failed=0 detached=1), then stopped at the speed-mode live run:
// VIDEO_HOST_LIVE_DIAG ticks=2001 focused=22 rec=1998
// publishes=1970 play=1 pause=0 seek=0 last_state=5
// seek_issued=false have_first=true have_second=false, failing
// with `live distinct stamps first=0 second=0 have=true/false`.
// The implement step repaired only the separate consumer main
// package (monotonic 40s/25s deadlines instead of a 2000-tick
// budget that expired almost entirely unfocused, a 2000ms live
// fixture instead of 400ms so playback cannot reach Ended before
// play -> pause -> seek lands, and 2-tick Down re-issue spacing).
// That timing lives in consumer/main.odin and is exercised only
// by the verify step's supervised live invocations, so no
// in-package regression can cover it directly. This pass pins
// the production decision rows the live protocol depends on but
// no earlier pass enumerated exhaustively: the Authorize
// veto/freshness matrix, the global-op closing gate over every
// phase, the Submitted-phase lost-transfer row (Success uses the
// stored token, not the callback flag), and a length-8
// four-symbol Error/Drain counterexample search. Expected values
// are hand-derived from proofs/VideoHost.lean, host.qnt
// applyEvent and the production signatures in
// decisions/decisions.odin; failures here indict production, not
// this file. No production file is modified.

import "base:runtime"
import "core:testing"
import d "decisions"

// Numerical: the Authorize matrix from Recording. Authorize is a
// callback op (exact serial, zero mismatch): with no veto it
// advances to Uncertain only when good && fresh (no closing and
// layout/damage/surface all equal to the saved counters);
// otherwise it latches the veto and stays Recording. With the
// veto already latched it is refused state-identical, as are
// stale-serial and nonzero-mismatch calls. Whole-State literals
// hand-derived from applyEvent.
@(test)
numerical_authorize_matrix_p22 :: proc(t: ^testing.T) {
	base := d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1}
	testing.expect(t, d.fresh(base))
	{ // good && fresh, no veto: advance to Uncertain.
		s := base
		acc, pub := d.apply_event(&s, .Authorize, 1, 0, true)
		testing.expect(t, acc && !pub)
		testing.expect_value(t, s, d.State{phase = 2, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	}
	{ // good but not fresh (damage moved): veto, stay Recording.
		s := base
		s.damage = 2
		testing.expect(t, !d.fresh(s))
		acc, pub := d.apply_event(&s, .Authorize, 1, 0, true)
		testing.expect(t, acc && !pub)
		testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1})
	}
	{ // bad flag, fresh: veto, stay Recording.
		s := base
		acc, pub := d.apply_event(&s, .Authorize, 1, 0, false)
		testing.expect(t, acc && !pub)
		testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1})
	}
	{ // bad flag and not fresh (surface moved): veto, stay.
		s := base
		s.surface = 2
		acc, pub := d.apply_event(&s, .Authorize, 1, 0, false)
		testing.expect(t, acc && !pub)
		testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 2, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1})
	}
	{ // closing makes fresh false even with exact counters: veto.
		s := base
		s.closing = true
		testing.expect(t, !d.fresh(s))
		acc, pub := d.apply_event(&s, .Authorize, 1, 0, true)
		testing.expect(t, acc && !pub)
		testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, veto = true, creates = 1})
	}
	{ // veto already latched, good && fresh: refused identical.
		s := base
		s.veto = true
		acc, pub := d.apply_event(&s, .Authorize, 1, 0, true)
		testing.expect(t, !acc && !pub)
		testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1})
	}
	{ // veto latched, bad and not fresh: still refused identical.
		s := base
		s.veto = true
		s.layout = 5
		acc, pub := d.apply_event(&s, .Authorize, 1, 0, false)
		testing.expect(t, !acc && !pub)
		testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 5, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1})
	}
	{ // Stale serial: refused identical even when good && fresh.
		s := base
		acc, pub := d.apply_event(&s, .Authorize, 999, 0, true)
		testing.expect(t, !acc && !pub)
		testing.expect_value(t, s, base)
	}
	{ // Nonzero mismatch: refused identical.
		s := base
		acc, pub := d.apply_event(&s, .Authorize, 1, 5, true)
		testing.expect(t, !acc && !pub)
		testing.expect_value(t, s, base)
	}
}

// Counterexample search: every length-8 sequence over a
// four-symbol alphabet (exact Success; exact Error; exact
// Drained with exact live authority; exact Drained with stale
// live authority) from every start phase, all flags true,
// against the literal-table oracle folds. Releases are bounded
// at one (zero from Idle/Gone) and publications never exceed
// releases; release, publication and release-without-publication
// witnesses all occur. Unlike the Success-only alphabets of the
// earlier passes, the Error symbol reaches Failed without ever
// publishing, so a release-without-publication through Failed is
// exercised at depth eight.
@(test)
counterexample_length8_success_error_drain_p22 :: proc(t: ^testing.T) {
	k := indep_key()
	stale := indep_flip(k, 6)
	facts := [4]d.Fact{.Success, .Error, .Drained, .Drained}
	live_stale := [4]bool{false, false, false, true}
	saw_rel := false
	saw_pub := false
	saw_rel_unpub := false
	for start in 0 ..< 8 {
		for code in 0 ..< 65536 {
			digits: [8]int
			tmp := code
			for pos in 0 ..< 8 {
				digits[pos] = tmp % 4
				tmp /= 4
			}
			ev: [8]d.Key_Event
			obs: [8]d.Observation
			for pos in 0 ..< 8 {
				sym := digits[pos]
				live := stale if live_stale[sym] else k
				ev[pos] = {key = k, fact = facts[sym]}
				obs[pos] = {key = k, fact = facts[sym], live = live, token = true, pass_ok = true, open_now = true}
			}
			want_rel, want_pub := indep_oracle_counts(k, start, ev[:], obs[:])
			testing.expect_value(t, d.count_releases(k, d.Phase(start), ev[:]), want_rel)
			testing.expect_value(t, d.count_publications(k, d.Phase(start), obs[:]), want_pub)
			testing.expect(t, want_rel <= (0 if start == 0 || start == 7 else 1))
			testing.expect(t, want_pub <= want_rel)
			if want_rel > 0 {saw_rel = true}
			if want_pub > 0 {saw_pub = true}
			if want_rel > 0 && want_pub == 0 {saw_rel_unpub = true}
		}
	}
	testing.expect(t, saw_rel && saw_pub && saw_rel_unpub)
}

// Allocation failure: the Authorize advance/veto rows plus the
// Edit/Seek/Resize/Close global ops run under a zero-budget
// allocator with zero allocation attempts. Assertions run after
// the real allocator is restored.
@(test)
allocation_failure_authorize_and_global_ops_p22 :: proc(t: ^testing.T) {
	base := d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1}
	s_adv := base
	s_veto := base
	s_edit := base
	s_seek := base
	s_resize := base
	s_close := base
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	acc_adv, _ := d.apply_event(&s_adv, .Authorize, 1, 0, true)
	acc_veto, _ := d.apply_event(&s_veto, .Authorize, 1, 0, false)
	acc_edit, _ := d.apply_event(&s_edit, .Edit, 999, 5, false)
	acc_seek, _ := d.apply_event(&s_seek, .Seek, 999, 5, false)
	acc_resize, _ := d.apply_event(&s_resize, .Resize, 999, 5, false)
	acc_close, _ := d.apply_event(&s_close, .Close, 999, 5, false)
	context.allocator = old
	testing.expect(t, acc_adv && acc_veto && acc_edit && acc_seek && acc_resize && acc_close)
	testing.expect_value(t, s_adv.phase, 2)
	testing.expect_value(t, s_veto.phase, 1)
	testing.expect(t, s_veto.veto)
	testing.expect_value(t, s_edit.layout, 2)
	testing.expect_value(t, s_edit.damage, 2)
	testing.expect_value(t, s_seek.damage, 2)
	testing.expect_value(t, s_resize.surface, 2)
	testing.expect(t, s_close.closing)
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Ownership: the global ops Edit/Seek/Resize ignore the callback
// key entirely and apply in every phase exactly when not
// closing: Edit moves layout+damage, Seek damage, Resize
// surface, each by exactly one, accepted iff !closing, never
// publishing, every other field preserved. Under closing each
// is refused state-identical. All 8 phases x closing on/off x
// 3 ops = 48 cases from one literal base shape.
@(test)
ownership_global_ops_closing_matrix_p22 :: proc(t: ^testing.T) {
	ops := [3]d.Op{.Edit, .Seek, .Resize}
	for phase in 0 ..< 8 {
		for closing_ix in 0 ..< 2 {
			closing := closing_ix == 1
			base := d.State{phase = phase, serial = 3, seq = 2, submitted = 2, layout = 10, damage = 20, surface = 30, saved_layout = 10, saved_damage = 20, saved_surface = 30, closing = closing, token = true, releases = 1, creates = 2, outcome = 5}
			for op_ix in 0 ..< 3 {
				s := base
				acc, pub := d.apply_event(&s, ops[op_ix], 999, 5, false)
				want := base
				if !closing {
					#partial switch ops[op_ix] {
					case .Edit:
						want.layout += 1
						want.damage += 1
					case .Seek:
						want.damage += 1
					case .Resize:
						want.surface += 1
					case:
					}
				}
				testing.expect_value(t, acc, !closing)
				testing.expect(t, !pub)
				testing.expect_value(t, s, want)
			}
		}
	}
}

// Replay: a lost transfer at Submit poisons the Submitted-phase
// terminal. Submit with good=false stamps submitted == seq,
// drops the token and latches the veto; the following Success
// (callback good=true) still ends tokenless because a Submitted
// terminal transfers the STORED token, not the flag — fresh
// counters notwithstanding, the drain releases exactly once
// unpublished. A fresh Begin/Submit(good)/Success/Drained
// episode on the same machine then publishes exactly once.
// Whole-State literals hand-derived from applyEvent.
@(test)
replay_submit_bad_transfer_then_drain_p22 :: proc(t: ^testing.T) {
	s := d.initial_state()
	testing.expect_value(t, s, d.State{layout = 1, damage = 1, surface = 1})
	acc_b, pub_b := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b && !pub_b)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	acc_a, _ := d.apply_event(&s, .Authorize, 1, 0, true)
	testing.expect(t, acc_a)
	testing.expect_value(t, s, d.State{phase = 2, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	// Submit with a lost transfer: submitted == seq, tokenless,
	// veto latched.
	acc_s, pub_s := d.apply_event(&s, .Submit, 1, 0, false)
	testing.expect(t, acc_s && !pub_s)
	testing.expect_value(t, s, d.State{phase = 3, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1})
	// Success from Submitted transfers the stored (lost) token,
	// so the good callback flag cannot rescue publication.
	acc_ok, pub_ok := d.apply_event(&s, .Success, 1, 0, true)
	testing.expect(t, acc_ok && !pub_ok)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1, outcome = 5})
	testing.expect(t, d.fresh(s))
	// The drain releases exactly once, unpublished (veto).
	acc_d, pub_d := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, acc_d && !pub_d)
	testing.expect_value(t, s, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 1, creates = 1, outcome = 5})
	// Episode 2 with a held transfer publishes exactly once.
	acc_b2, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b2)
	testing.expect_value(t, s, d.State{phase = 1, serial = 2, seq = 2, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 2})
	_, _ = d.apply_event(&s, .Authorize, 2, 0, true)
	acc_s2, _ := d.apply_event(&s, .Submit, 2, 0, true)
	testing.expect(t, acc_s2)
	testing.expect_value(t, s, d.State{phase = 3, serial = 2, seq = 2, submitted = 2, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 2})
	acc_ok2, _ := d.apply_event(&s, .Success, 2, 0, true)
	testing.expect(t, acc_ok2)
	testing.expect_value(t, s, d.State{phase = 5, serial = 2, seq = 2, submitted = 2, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 2, outcome = 5})
	acc_d2, pub_d2 := d.apply_event(&s, .Drained, 2, 0, true)
	testing.expect(t, acc_d2 && pub_d2)
	testing.expect_value(t, s, d.State{phase = 7, serial = 2, seq = 2, submitted = 2, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 2, creates = 2, outcome = 5})
}
