#+build darwin
#+test
package video_host

// Independent tests, thirteenth pass (after the retry-13 consumer
// poster repair): the finish_retired failed-transfer error axis
// across the three terminal outcomes (the Paint synthesis is
// guarded on a Succeeded outcome in observe.odin, so a discarded
// or failed retirement with no sticky and an Ok report preserves
// no error), the same axis under a zero-budget allocator, a
// full-alphabet length-6 Lean fold search against the literal
// advance-table oracle, interleaved two-host retirement at the
// production seam, and a three-episode whole-State replay
// (discarded episode reusing seq, seek-vetoed second episode, a
// third episode that publishes after re-saved counters). The
// retry-13 consumer failure itself (poster registered under the
// movie path instead of the element's poster path) lives in the
// separate consumer main package and is exercised only by the
// verify step's offscreen consumer run. Expected values are
// hand-derived from proofs/VideoHost.lean, host.qnt and the
// production signatures; failures here indict production.

import "base:runtime"
import "core:testing"
import d "decisions"
import re "../rich_editor"

// Numerical: with no sticky error and an Ok, publishable report,
// finish_retired synthesises .Paint for a failed transfer only
// on a Succeeded outcome. Discarded and Failed retirements
// release exactly once, unpublished, preserving no error;
// Succeeded publishes iff the transfer held. (In the production
// flow a Terminal_Error latches the .GPU sticky before
// retirement, so the Failed row's None is the direct-call axis
// only; the sticky precedence itself is pinned in pass10.)
@(test)
numerical_finish_retired_transfer_outcome_axis_p13 :: proc(t: ^testing.T) {
	phases := [3]d.Phase{.Discarded, .Succeeded, .Failed}
	outcomes := [3]int{4, 5, 6}
	tokens := [3]bool{false, true, false}
	for kind in 0 ..< 3 {
		for tr_i in 0 ..< 2 {
			h: Host
			rv_succeeded_host(&h)
			h.dec.phase = int(phases[kind])
			h.dec.outcome = outcomes[kind]
			h.dec.token = tokens[kind]
			h.transfer_ok = tr_i == 1
			want_pub := kind == 1 && tr_i == 1
			want_err := re.Error.None
			if kind == 1 && tr_i == 0 {
				want_err = .Paint
			}
			res := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
			testing.expect(t, res.retired)
			testing.expect(t, res.publish == want_pub)
			testing.expect_value(t, res.err, want_err)
			testing.expect_value(t, h.sticky, want_err)
			testing.expect_value(t, h.last.err, want_err)
			testing.expect(t, h.last.publish == want_pub)
			testing.expect_value(t, h.dec.releases, 1)
			testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
			testing.expect(t, !h.has_ticket)
		}
	}
}

// Allocation failure: the discarded/failed failed-transfer rows
// and both succeeded rows retire with exact results under a
// zero-budget allocator recording zero allocation attempts.
// Assertions run after the real allocator is restored.
@(test)
allocation_failure_transfer_outcome_axis_p13 :: proc(t: ^testing.T) {
	make_host :: proc(h: ^Host, kind: int, transfer_ok: bool) {
		rv_succeeded_host(h)
		switch kind {
		case 0:
			h.dec.phase = int(d.Phase.Discarded)
			h.dec.outcome = 4
			h.dec.token = false
		case 2:
			h.dec.phase = int(d.Phase.Failed)
			h.dec.outcome = 6
			h.dec.token = false
		}
		h.transfer_ok = transfer_ok
	}
	disc_h: Host
	fail_h: Host
	succ_bad_h: Host
	succ_ok_h: Host
	make_host(&disc_h, 0, false)
	make_host(&fail_h, 2, false)
	make_host(&succ_bad_h, 1, false)
	make_host(&succ_ok_h, 1, true)
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	res_disc := finish_retired(&disc_h, rv_report(&disc_h, .Ok, true), true, true)
	res_fail := finish_retired(&fail_h, rv_report(&fail_h, .Ok, true), true, true)
	res_succ_bad := finish_retired(&succ_bad_h, rv_report(&succ_bad_h, .Ok, true), true, true)
	res_succ_ok := finish_retired(&succ_ok_h, rv_report(&succ_ok_h, .Ok, true), true, true)
	context.allocator = old
	testing.expect(t, res_disc.retired && !res_disc.publish)
	testing.expect_value(t, res_disc.err, re.Error.None)
	testing.expect(t, res_fail.retired && !res_fail.publish)
	testing.expect_value(t, res_fail.err, re.Error.None)
	testing.expect(t, res_succ_bad.retired && !res_succ_bad.publish)
	testing.expect_value(t, res_succ_bad.err, re.Error.Paint)
	testing.expect(t, res_succ_ok.retired && res_succ_ok.publish)
	testing.expect_value(t, res_succ_ok.err, re.Error.None)
	testing.expect_value(t, disc_h.dec.releases, 1)
	testing.expect_value(t, fail_h.dec.releases, 1)
	testing.expect_value(t, succ_bad_h.dec.releases, 1)
	testing.expect_value(t, succ_ok_h.dec.releases, 1)
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Counterexample: every length-6 sequence over the full Lean
// fact alphabet (6^6 per start phase, all eight Odin phases
// including the identity Idle) with the exact owner key, live
// authority exact and all publication flags true, compared
// against the literal-table oracle fold. Releases are bounded
// at one (zero from Idle and Gone) and publications never
// exceed releases; both witnesses occur.
@(test)
counterexample_length6_full_alphabet_counts_p13 :: proc(t: ^testing.T) {
	k := indep_key()
	facts := [6]d.Fact{.Authorize, .Abandon, .Submit, .Success, .Error, .Drained}
	saw_rel := false
	saw_pub := false
	saw_rel_unpub := false
	for start in 0 ..< 8 {
		for code in 0 ..< 46656 {
			digits: [6]int
			tmp := code
			for pos in 0 ..< 6 {
				digits[pos] = tmp % 6
				tmp /= 6
			}
			ev: [6]d.Key_Event
			obs: [6]d.Observation
			for pos in 0 ..< 6 {
				ev[pos] = {key = k, fact = facts[digits[pos]]}
				obs[pos] = {key = k, fact = facts[digits[pos]], live = k, token = true, pass_ok = true, open_now = true}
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

// Ownership: two occupied succeeded hosts retire independently
// when interleaved. The transfer-failed host retires first,
// releasing once unpublished with .Paint preserved, while the
// exact host's ticket, key, phase, sticky and last record stay
// fully intact; the exact host then publishes with no error and
// the first host's preserved error and record are unchanged.
@(test)
ownership_interleaved_hosts_retire_independent_p13 :: proc(t: ^testing.T) {
	good_h: Host
	bad_h: Host
	rv_succeeded_host(&good_h)
	rv_succeeded_host(&bad_h)
	bad_h.transfer_ok = false
	res_bad := finish_retired(&bad_h, rv_report(&bad_h, .Ok, true), true, true)
	testing.expect(t, res_bad.retired && !res_bad.publish)
	testing.expect_value(t, res_bad.err, re.Error.Paint)
	testing.expect_value(t, bad_h.sticky, re.Error.Paint)
	testing.expect_value(t, bad_h.dec.releases, 1)
	testing.expect_value(t, bad_h.dec.phase, int(d.Phase.Gone))
	testing.expect(t, !bad_h.has_ticket)
	testing.expect_value(t, bad_h.key, d.Key{})
	// The other host is untouched by the first retirement.
	testing.expect(t, good_h.has_ticket)
	testing.expect_value(t, good_h.key, rv_key())
	testing.expect_value(t, good_h.dec.releases, 0)
	testing.expect_value(t, good_h.dec.phase, int(d.Phase.Succeeded))
	testing.expect_value(t, good_h.sticky, re.Error.None)
	testing.expect(t, !good_h.last.publish)
	testing.expect_value(t, good_h.last.err, re.Error.None)
	res_good := finish_retired(&good_h, rv_report(&good_h, .Ok, true), true, true)
	testing.expect(t, res_good.retired && res_good.publish)
	testing.expect_value(t, res_good.err, re.Error.None)
	testing.expect_value(t, good_h.dec.releases, 1)
	testing.expect_value(t, good_h.dec.phase, int(d.Phase.Gone))
	testing.expect(t, good_h.last.publish)
	testing.expect_value(t, good_h.sticky, re.Error.None)
	// The first host's record is unchanged by the second retirement.
	testing.expect_value(t, bad_h.sticky, re.Error.Paint)
	testing.expect_value(t, bad_h.last.err, re.Error.Paint)
	testing.expect(t, !bad_h.last.publish)
	testing.expect_value(t, bad_h.dec.releases, 1)
}

// Replay: three whole-State episodes on one machine. Episode 1
// is discarded and drains unpublished (outcome 4, seq ==
// submitted + 1). Episode 2 reuses seq 1, submits with the
// token held, then a seek between submit and success makes the
// drain release unpublished. Episode 3 begins after an edit
// re-saves the grown counters and publishes exactly once.
// Global ops carry junk callback keys throughout (999/5),
// which the Quint protocol ignores for global events.
@(test)
replay_three_episodes_exact_state_p13 :: proc(t: ^testing.T) {
	s := d.initial_state()
	acc_b1, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b1)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, submitted = 0, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 0, creates = 1, outcome = 0})
	acc_d1, pub_d1 := d.apply_event(&s, .Discard, 1, 0, true)
	testing.expect(t, acc_d1 && !pub_d1)
	acc_r1, pub_r1 := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, acc_r1 && !pub_r1)
	testing.expect_value(t, s, d.State{phase = 7, serial = 1, seq = 1, submitted = 0, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 1, outcome = 4})
	acc_b2, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b2)
	testing.expect_value(t, s.seq, 1)
	testing.expect_value(t, s.serial, 2)
	testing.expect_value(t, s.creates, 2)
	_, _ = d.apply_event(&s, .Authorize, 2, 0, true)
	testing.expect_value(t, s.phase, int(d.Phase.Uncertain))
	_, _ = d.apply_event(&s, .Submit, 2, 0, true)
	testing.expect_value(t, s.phase, int(d.Phase.Submitted))
	testing.expect_value(t, s.submitted, 1)
	testing.expect(t, s.token)
	acc_seek, _ := d.apply_event(&s, .Seek, 999, 5, true)
	testing.expect(t, acc_seek)
	testing.expect_value(t, s.damage, 2)
	_, _ = d.apply_event(&s, .Success, 2, 0, true)
	testing.expect_value(t, s.phase, int(d.Phase.Succeeded))
	testing.expect(t, s.token && !s.veto)
	acc_r2, pub_r2 := d.apply_event(&s, .Drained, 2, 0, true)
	testing.expect(t, acc_r2 && !pub_r2)
	testing.expect_value(t, s, d.State{phase = 7, serial = 2, seq = 1, submitted = 1, layout = 1, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 2, creates = 2, outcome = 5})
	acc_edit, _ := d.apply_event(&s, .Edit, 999, 5, true)
	testing.expect(t, acc_edit)
	acc_b3, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b3)
	testing.expect_value(t, s, d.State{phase = 1, serial = 3, seq = 2, submitted = 1, layout = 2, damage = 3, surface = 1, saved_layout = 2, saved_damage = 3, saved_surface = 1, releases = 2, creates = 3, outcome = 0})
	_, _ = d.apply_event(&s, .Authorize, 3, 0, true)
	_, _ = d.apply_event(&s, .Success, 3, 0, true)
	testing.expect_value(t, s.phase, int(d.Phase.Succeeded))
	testing.expect_value(t, s.submitted, 2)
	acc_r3, pub_r3 := d.apply_event(&s, .Drained, 3, 0, true)
	testing.expect(t, acc_r3 && pub_r3)
	testing.expect_value(t, s, d.State{phase = 7, serial = 3, seq = 2, submitted = 2, layout = 2, damage = 3, surface = 1, saved_layout = 2, saved_damage = 3, saved_surface = 1, token = true, releases = 3, creates = 3, outcome = 5})
}
