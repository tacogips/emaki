#+build darwin
#+test
package video_host

// Independent tests, eighteenth pass (after the retry-18 consumer
// repair): the eighteenth verify log passed Lean (76 theorems),
// Quint check, the consumer dependency closure, odin test
// odin/video_host (125 tests) and every baseline suite in none
// mode, then stopped at the consumer build with the sole error
// 'main_pre' declared but not used in consumer/main.odin. The
// implement step discarded that rect with the liveness assertion
// unchanged. That build error lives in the separate consumer main
// package and is exercised only by the verify step's consumer
// invocations, so no in-package regression can cover it; this
// pass adds the remaining independent backstops in every
// category, reusing the rv_* fabricators and the in-package
// zero-budget Indep_Fail_Allocator. Expected values are
// hand-derived from proofs/VideoHost.lean, host.qnt applyEvent
// and the production signatures in observe.odin; failures here
// indict production, not this file. No production file is
// modified.

import "base:runtime"
import "core:testing"
import d "decisions"
import re "../rich_editor"

// Numerical: Begin with good=false latches the veto at episode
// creation, so Authorize is refused state-identical, and the
// discard/drain episode releases exactly once unpublished with
// outcome 4. A fresh Begin with good=true clears the veto, and
// the direct-terminal episode (seq reused as submitted + 1 = 1)
// publishes exactly once. Whole-State literals hand-derived
// from applyEvent; global ops carry junk callback keys (999/5).
@(test)
numerical_bad_begin_veto_p18 :: proc(t: ^testing.T) {
	s := d.initial_state()
	acc_b, _ := d.apply_event(&s, .Begin, 999, 5, false)
	testing.expect(t, acc_b)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1})
	// Vetoed at begin: Authorize cannot advance, state identical.
	acc_a, pub_a := d.apply_event(&s, .Authorize, 1, 0, true)
	testing.expect(t, !acc_a && !pub_a)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1})
	acc_d, pub_d := d.apply_event(&s, .Discard, 1, 0, true)
	testing.expect(t, acc_d && !pub_d)
	acc_r, pub_r := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, acc_r && !pub_r)
	testing.expect_value(t, s, d.State{phase = 7, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 1, creates = 1, outcome = 4})
	// Re-begin with good=true clears veto/token/outcome; seq
	// reuses submitted + 1 = 1 and serial advances to 2.
	acc_b2, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b2)
	testing.expect_value(t, s, d.State{phase = 1, serial = 2, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 2})
	_, _ = d.apply_event(&s, .Authorize, 2, 0, true)
	acc_ok, _ := d.apply_event(&s, .Success, 2, 0, true)
	testing.expect(t, acc_ok)
	testing.expect_value(t, s.submitted, 1)
	acc_r2, pub_r2 := d.apply_event(&s, .Drained, 2, 0, true)
	testing.expect(t, acc_r2 && pub_r2)
	testing.expect_value(t, s, d.State{phase = 7, serial = 2, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 2, creates = 2, outcome = 5})
}

// Counterexample: every length-8 sequence over a four-symbol
// mixed alphabet (exact Error; exact Drained with exact live;
// exact Drained with stale live; stale-supplied Error) from
// every start phase, all flags true, against the literal-table
// oracle folds. Releases are bounded at one (zero from
// Idle/Gone) and publications never exceed releases; release,
// publication and release-without-publication witnesses occur.
@(test)
counterexample_length8_error_drain_mixed_p18 :: proc(t: ^testing.T) {
	k := indep_key()
	stale := indep_flip(k, 0)
	facts := [4]d.Fact{.Error, .Drained, .Drained, .Error}
	keys := [4]d.Key{k, k, k, stale}
	lives := [4]d.Key{k, k, stale, k}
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
				ev[pos] = {key = keys[sym], fact = facts[sym]}
				obs[pos] = {key = keys[sym], fact = facts[sym], live = lives[sym], token = true, pass_ok = true, open_now = true}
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

// Ownership: a pinned (permanently quarantined) succeeded host
// refuses retirement through finish_retired — Fault then
// Quarantine latch the veto, the ticket stays occupied, no
// release is consumed and Paint is preserved — while an
// interleaved succeeded host is fully intact and then publishes
// to the Gone literal. The pinned host stays occupied.
@(test)
ownership_pinned_retirement_refused_p18 :: proc(t: ^testing.T) {
	pinned_h: Host
	good_h: Host
	rv_succeeded_host(&pinned_h)
	rv_succeeded_host(&good_h)
	pinned_h.dec.pinned = true
	good_dec_0 := good_h.dec
	res := finish_retired(&pinned_h, rv_report(&pinned_h, .Ok, true), true, true)
	testing.expect(t, !res.retired && !res.publish)
	testing.expect_value(t, res.err, re.Error.Paint)
	testing.expect_value(t, pinned_h.sticky, re.Error.Paint)
	testing.expect_value(t, pinned_h.last.err, re.Error.Paint)
	testing.expect(t, !pinned_h.last.publish)
	testing.expect(t, pinned_h.dec.pinned)
	testing.expect(t, pinned_h.dec.veto)
	testing.expect_value(t, pinned_h.dec.phase, int(d.Phase.Succeeded))
	testing.expect_value(t, pinned_h.dec.releases, 0)
	testing.expect(t, pinned_h.has_ticket)
	// The interleaved host is untouched by the refusal.
	testing.expect_value(t, good_h.dec, good_dec_0)
	testing.expect(t, good_h.has_ticket)
	testing.expect_value(t, good_h.dec.releases, 0)
	testing.expect_value(t, good_h.sticky, re.Error.None)
	// The good host publishes; the pinned host stays occupied.
	res_good := finish_retired(&good_h, rv_report(&good_h, .Ok, true), true, true)
	testing.expect(t, res_good.retired && res_good.publish)
	testing.expect_value(t, res_good.err, re.Error.None)
	testing.expect_value(t, good_h.dec, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 55, damage = 66, surface = 22, saved_layout = 55, saved_damage = 66, saved_surface = 22, token = true, releases = 1, creates = 1, outcome = 5})
	testing.expect(t, pinned_h.has_ticket)
	testing.expect_value(t, pinned_h.dec.releases, 0)
	testing.expect_value(t, pinned_h.dec.phase, int(d.Phase.Succeeded))
	testing.expect_value(t, pinned_h.sticky, re.Error.Paint)
}

// Allocation failure: the pinned refusal on one host and an
// exact publishing finish_retired on another both run under a
// zero-budget allocator: the refusal preserves Paint with the
// ticket occupied and veto latched, the retirement publishes
// to the Gone literal, with zero allocation attempts.
// Assertions run after the real allocator is restored.
@(test)
allocation_failure_pinned_refusal_then_publish_p18 :: proc(t: ^testing.T) {
	pa: Host
	ga: Host
	rv_succeeded_host(&pa)
	rv_succeeded_host(&ga)
	pa.dec.pinned = true
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	res_p := finish_retired(&pa, rv_report(&pa, .Ok, true), true, true)
	res_g := finish_retired(&ga, rv_report(&ga, .Ok, true), true, true)
	context.allocator = old
	testing.expect(t, !res_p.retired && !res_p.publish)
	testing.expect_value(t, res_p.err, re.Error.Paint)
	testing.expect_value(t, pa.sticky, re.Error.Paint)
	testing.expect(t, pa.dec.pinned && pa.dec.veto)
	testing.expect_value(t, pa.dec.releases, 0)
	testing.expect(t, pa.has_ticket)
	testing.expect(t, res_g.retired && res_g.publish)
	testing.expect_value(t, res_g.err, re.Error.None)
	testing.expect_value(t, ga.dec, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 55, damage = 66, surface = 22, saved_layout = 55, saved_damage = 66, saved_surface = 22, token = true, releases = 1, creates = 1, outcome = 5})
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Replay: a Fault between Authorize and Success latches the
// veto, so the later good Success (token held from Uncertain)
// still drains exactly once unpublished. A fresh Begin clears
// veto/token/outcome and stamps seq = submitted + 1 = 2, and
// that episode publishes. Whole-State literals hand-derived
// from applyEvent; global ops carry junk callback keys.
@(test)
replay_fault_between_authorize_and_success_p18 :: proc(t: ^testing.T) {
	s := d.initial_state()
	acc_b, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	acc_a, _ := d.apply_event(&s, .Authorize, 1, 0, true)
	testing.expect(t, acc_a)
	testing.expect_value(t, s.phase, int(d.Phase.Uncertain))
	// Fault in Uncertain latches the veto, phase unchanged.
	acc_f, pub_f := d.apply_event(&s, .Fault, 1, 0, false)
	testing.expect(t, acc_f && !pub_f)
	testing.expect_value(t, s, d.State{phase = 2, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1})
	// Direct Success holds the token but cannot clear the veto.
	acc_ok, pub_ok := d.apply_event(&s, .Success, 1, 0, true)
	testing.expect(t, acc_ok && !pub_ok)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, token = true, creates = 1, outcome = 5})
	// The drain releases exactly once, unpublished.
	acc_d, pub_d := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, acc_d && !pub_d)
	testing.expect_value(t, s, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, token = true, releases = 1, creates = 1, outcome = 5})
	// Re-begin clears veto/token/outcome; seq = submitted + 1.
	acc_b2, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b2)
	testing.expect_value(t, s, d.State{phase = 1, serial = 2, seq = 2, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 2})
	_, _ = d.apply_event(&s, .Authorize, 2, 0, true)
	acc_ok2, _ := d.apply_event(&s, .Success, 2, 0, true)
	testing.expect(t, acc_ok2)
	testing.expect_value(t, s.submitted, 2)
	testing.expect(t, s.token && !s.veto)
	acc_d2, pub_d2 := d.apply_event(&s, .Drained, 2, 0, true)
	testing.expect(t, acc_d2 && pub_d2)
	testing.expect_value(t, s, d.State{phase = 7, serial = 2, seq = 2, submitted = 2, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 2, creates = 2, outcome = 5})
}
