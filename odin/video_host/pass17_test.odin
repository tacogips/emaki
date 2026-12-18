#+build darwin
#+test
package video_host

// Independent tests, seventeenth pass (after the retry-17 consumer
// repair): the implement step fixed only the separate consumer main
// package — the occluder trial moved to just after repeated
// placement (before reveal scrolling can push the main slot above
// the viewport), a scroll_to_top helper made the clip and
// negative-origin trials deterministic, and the negative-origin
// shift grew from 160pt to 320pt. That geometry lives in
// consumer/main.odin and is exercised only by the verify step's
// offscreen/live consumer invocations, so no in-package regression
// can cover it; this pass adds the remaining independent backstops
// in every category, reusing the rv_* fabricators and the
// in-package zero-budget Indep_Fail_Allocator. Expected values are
// hand-derived from proofs/VideoHost.lean, host.qnt applyEvent and
// the production signatures in observe.odin; failures here indict
// production, not this file. No production file is modified.

import "base:runtime"
import "core:testing"
import d "decisions"
import re "../rich_editor"

// Numerical: a direct terminal from Uncertain stamps submitted ==
// seq (1) with the callback good flag as the transfer, for both
// Success and Failure and both flag values. Whole-State literals
// hand-derived from applyEvent: transferred = good in phase 2,
// veto latches exactly when the transfer is lost, outcome is the
// terminal phase (5 or 6).
@(test)
numerical_direct_terminal_stamps_p17 :: proc(t: ^testing.T) {
	start := rv_start_state(1)
	testing.expect_value(t, start, d.State{phase = 2, serial = 1, seq = 1, submitted = 0, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	{ // Success, good: token held, no veto.
		s := start
		acc, pub := d.apply_event(&s, .Success, 1, 0, true)
		testing.expect(t, acc && !pub)
		testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5})
	}
	{ // Success, bad: token lost, veto latched.
		s := start
		acc, pub := d.apply_event(&s, .Success, 1, 0, false)
		testing.expect(t, acc && !pub)
		testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1, outcome = 5})
	}
	{ // Failure, good: token held, outcome 6.
		s := start
		acc, pub := d.apply_event(&s, .Failure, 1, 0, true)
		testing.expect(t, acc && !pub)
		testing.expect_value(t, s, d.State{phase = 6, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 6})
	}
	{ // Failure, bad: token lost, veto latched.
		s := start
		acc, pub := d.apply_event(&s, .Failure, 1, 0, false)
		testing.expect(t, acc && !pub)
		testing.expect_value(t, s, d.State{phase = 6, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1, outcome = 6})
	}
}

// Counterexample: every length-9 sequence over a three-symbol
// alphabet (exact Success; exact Drained with exact live; exact
// Drained with stale live) from every start phase, all flags
// true, against the literal-table oracle folds. Releases are
// bounded at one (zero from Idle/Gone) and publications never
// exceed releases; release, publication and
// release-without-publication witnesses all occur.
@(test)
counterexample_length9_success_drain_p17 :: proc(t: ^testing.T) {
	k := indep_key()
	stale := indep_flip(k, 6)
	facts := [3]d.Fact{.Success, .Drained, .Drained}
	live_stale := [3]bool{false, false, true}
	saw_rel := false
	saw_pub := false
	saw_rel_unpub := false
	for start in 0 ..< 8 {
		for code in 0 ..< 19683 {
			digits: [9]int
			tmp := code
			for pos in 0 ..< 9 {
				digits[pos] = tmp % 3
				tmp /= 3
			}
			ev: [9]d.Key_Event
			obs: [9]d.Observation
			for pos in 0 ..< 9 {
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

// Ownership: a phase-impossible Discard on one host (moved
// distinct counters, so an update_live-before-gate regression
// would rotate every counter) is pure and leaves a second,
// interleaved succeeded host fully intact; the second host then
// publishes through finish_retired while the first stays occupied
// and pure, and the first publishes afterwards unchanged.
@(test)
ownership_phase_gate_refusal_interleaved_p17 :: proc(t: ^testing.T) {
	h1: Host
	h2: Host
	rv_succeeded_host(&h1)
	rv_succeeded_host(&h2)
	dec1_0 := h1.dec
	dec2_0 := h2.dec
	ticket2_0 := h2.ticket
	key2_0 := h2.key
	res := ad_observe_internal(&h1, h1.ticket, .Discard, h1.ticket.metrics, true, false, 9001, 9002, 9003)
	testing.expect_value(t, res.err, re.Error.Invalid)
	testing.expect(t, !res.retired && !res.publish)
	testing.expect_value(t, h1.dec, dec1_0)
	testing.expect_value(t, h1.live_layout, u64(55))
	testing.expect_value(t, h1.live_damage, u64(66))
	testing.expect_value(t, h1.live_surface, u64(22))
	testing.expect(t, h1.has_ticket)
	// The interleaved host is untouched by the refusal.
	testing.expect_value(t, h2.dec, dec2_0)
	testing.expect_value(t, h2.ticket, ticket2_0)
	testing.expect_value(t, h2.key, key2_0)
	testing.expect_value(t, h2.live_layout, u64(55))
	testing.expect_value(t, h2.live_damage, u64(66))
	testing.expect_value(t, h2.live_surface, u64(22))
	testing.expect_value(t, h2.dec.releases, 0)
	testing.expect_value(t, h2.dec.phase, int(d.Phase.Succeeded))
	testing.expect_value(t, h2.sticky, re.Error.None)
	testing.expect(t, h2.has_ticket)
	// The second host publishes; the first stays occupied and pure.
	res2 := finish_retired(&h2, rv_report(&h2, .Ok, true), true, true)
	testing.expect(t, res2.retired && res2.publish)
	testing.expect_value(t, res2.err, re.Error.None)
	testing.expect_value(t, h2.dec.releases, 1)
	testing.expect_value(t, h1.dec, dec1_0)
	testing.expect(t, h1.has_ticket)
	testing.expect_value(t, h1.dec.releases, 0)
	// The refused host then publishes exactly once as well.
	res1 := finish_retired(&h1, rv_report(&h1, .Ok, true), true, true)
	testing.expect(t, res1.retired && res1.publish)
	testing.expect_value(t, res1.err, re.Error.None)
	testing.expect_value(t, h1.dec, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 55, damage = 66, surface = 22, saved_layout = 55, saved_damage = 66, saved_surface = 22, token = true, releases = 1, creates = 1, outcome = 5})
	testing.expect_value(t, h2.dec.releases, 1)
}

// Allocation failure: a phase-impossible Discard with moved
// counters on one host and an exact publishing finish_retired on
// another both run under a zero-budget allocator: the refusal is
// Invalid and pure, the retirement publishes to the Gone literal,
// with zero allocation attempts. Assertions run after the real
// allocator is restored.
@(test)
allocation_failure_refusal_then_publish_p17 :: proc(t: ^testing.T) {
	ha: Host
	hb: Host
	rv_succeeded_host(&ha)
	rv_succeeded_host(&hb)
	dec_a_0 := ha.dec
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	res_a := ad_observe_internal(&ha, ha.ticket, .Discard, ha.ticket.metrics, true, false, 9001, 9002, 9003)
	res_b := finish_retired(&hb, rv_report(&hb, .Ok, true), true, true)
	context.allocator = old
	testing.expect_value(t, res_a.err, re.Error.Invalid)
	testing.expect(t, !res_a.retired && !res_a.publish)
	testing.expect_value(t, ha.dec, dec_a_0)
	testing.expect_value(t, ha.live_layout, u64(55))
	testing.expect_value(t, ha.live_damage, u64(66))
	testing.expect_value(t, ha.live_surface, u64(22))
	testing.expect(t, ha.has_ticket)
	testing.expect_value(t, ha.sticky, re.Error.None)
	testing.expect(t, res_b.retired && res_b.publish)
	testing.expect_value(t, res_b.err, re.Error.None)
	testing.expect_value(t, hb.dec, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 55, damage = 66, surface = 22, saved_layout = 55, saved_damage = 66, saved_surface = 22, token = true, releases = 1, creates = 1, outcome = 5})
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Replay: a lost transfer at submit (Submit with good=false)
// makes the later Success take the stored (false) token, so the
// drain releases exactly once unpublished with the veto latched.
// A fresh Begin clears veto/token/outcome and reuses
// submitted + 1 as the new seq, and that episode publishes.
// Whole-State literals hand-derived from applyEvent; global ops
// carry junk callback keys, which the protocol ignores.
@(test)
replay_bad_submit_token_then_rebegin_p17 :: proc(t: ^testing.T) {
	s := d.initial_state()
	acc_b, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	acc_a, _ := d.apply_event(&s, .Authorize, 1, 0, true)
	testing.expect(t, acc_a)
	testing.expect_value(t, s.phase, int(d.Phase.Uncertain))
	// Submit with a lost transfer: Submitted, submitted stamps
	// seq, token false, veto latched.
	acc_s, pub_s := d.apply_event(&s, .Submit, 1, 0, false)
	testing.expect(t, acc_s && !pub_s)
	testing.expect_value(t, s, d.State{phase = 3, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1})
	// Success with good=true still takes the stored false token.
	acc_ok, pub_ok := d.apply_event(&s, .Success, 1, 0, true)
	testing.expect(t, acc_ok && !pub_ok)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1, outcome = 5})
	// The drain releases exactly once, unpublished.
	acc_d, pub_d := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, acc_d && !pub_d)
	testing.expect_value(t, s, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 1, creates = 1, outcome = 5})
	// Re-begin clears veto/token/outcome; seq = submitted + 1 = 2.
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
