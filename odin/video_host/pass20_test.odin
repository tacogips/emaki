#+build darwin
#+test
package video_host

// Independent tests, twentieth pass (after the retry-20 live
// repair): the twentieth verify log passed Lean (76 theorems),
// Quint check, the consumer dependency closure, odin test
// odin/video_host (135 tests) and every baseline suite in both
// compiler modes, the offscreen consumer in both modes, and the
// none-mode supervised live run, then stopped at the speed-mode
// live run with `VIDEO_HOST_CONSUMER_FAIL live seek must carry a
// new request_gen first=2 second=2`. By inspection the consumer
// counted a free-running Playing frame (a distinct slot under the
// play job's request_gen 2) as the seek result; the repair gates
// first/second promotion in the separate consumer main package on
// a stable display, an actually issued seek, a distinct slot and
// a new request_gen. That promotion logic lives in consumer/main
// and is exercised only by the verify step's supervised live
// invocations, so no in-package regression can cover it directly.
// The production seam it depends on is full Display_Stamp identity
// in copy_published (observe.odin): the eighth-pass test varied
// sequence and slot, but never the request_gen or binding_gen
// axes that distinguish a free-running play frame from a seek
// job. This pass pins those axes, plus the remaining backstops in
// every category, reusing the rv_* fabricators, indep_key /
// indep_oracle_counts and the in-package zero-budget
// Indep_Fail_Allocator. Expected values are hand-derived from
// proofs/VideoHost.lean, host.qnt applyEvent and the production
// signatures in observe.odin/decisions.odin; failures here indict
// production, not this file. No production file is modified.

import "base:runtime"
import "core:testing"
import d "decisions"
import mp "../media_playback"

@(private)
p20_stamp :: proc(request_gen: u64, slot: u64) -> mp.Display_Stamp {
	return {session_id = 7, id = {binding_gen = 11, request_gen = request_gen}, sequence = 33, slot = slot}
}

// Numerical: copy_published copies a decoded frozen place only
// when an issued stamp equals the FULL stamp. Flipping exactly one
// identity axis of the issued stamp — session, binding_gen,
// request_gen, sequence, or slot — blocks the copy, as does a
// wrapped-to-zero request_gen against a maximum-u64 frozen one.
// The exact stamp copies once. Two decoded places under the SAME
// request_gen on distinct slots both copy in frozen order when
// both are issued: distinct slots alone are distinct placements,
// not evidence of a new job — the seek distinction is the
// request_gen identity pinned here.
@(test)
numerical_stamp_identity_axes_p20 :: proc(t: ^testing.T) {
	base := p20_stamp(2, 3)
	variants: [6]mp.Display_Stamp
	variants[0] = base
	variants[0].session_id = 8
	variants[1] = base
	variants[1].id.binding_gen = 12
	variants[2] = base
	variants[2].id.request_gen = 3
	variants[3] = base
	variants[3].sequence = 34
	variants[4] = base
	variants[4].slot = 2
	variants[5] = p20_stamp(max(u64), 3)
	variants[5].id.request_gen = 0
	for v in variants {
		h: Host
		h.frozen_count = 1
		h.frozen[0] = {id = 102, slot = 3, incarnation = 9, decoded = true, stamp = base if v.id.request_gen != 0 || v.slot != 3 else p20_stamp(max(u64), 3)}
		h.issued[0] = true
		h.issued_stamp[0] = v
		copy_published(&h)
		testing.expect_value(t, h.published_count, 0)
	}
	// Exact issued stamps copy, including at maximum request_gen.
	{
		h: Host
		h.frozen_count = 1
		h.frozen[0] = {id = 102, slot = 3, incarnation = 9, decoded = true, stamp = base}
		h.issued[0] = true
		h.issued_stamp[0] = base
		copy_published(&h)
		testing.expect_value(t, h.published_count, 1)
		testing.expect_value(t, h.published[0].stamp, base)
	}
	{
		h: Host
		st_max := p20_stamp(max(u64), 3)
		h.frozen_count = 1
		h.frozen[0] = {id = 102, slot = 3, incarnation = 9, decoded = true, stamp = st_max}
		h.issued[0] = true
		h.issued_stamp[0] = st_max
		copy_published(&h)
		testing.expect_value(t, h.published_count, 1)
		testing.expect_value(t, h.published[0].stamp.id.request_gen, max(u64))
	}
	// Same request_gen, distinct slots: both issued places copy.
	{
		h: Host
		s2 := p20_stamp(2, 2)
		s3 := p20_stamp(2, 3)
		h.frozen_count = 2
		h.frozen[0] = {id = 101, slot = 2, incarnation = 9, decoded = true, stamp = s2}
		h.frozen[1] = {id = 102, slot = 3, incarnation = 9, decoded = true, stamp = s3}
		h.issued[0] = true
		h.issued_stamp[0] = s2
		h.issued[1] = true
		h.issued_stamp[1] = s3
		copy_published(&h)
		testing.expect_value(t, h.published_count, 2)
		testing.expect_value(t, h.published[0].stamp, s2)
		testing.expect_value(t, h.published[1].stamp, s3)
		testing.expect_value(t, h.published[0].stamp.id.request_gen, u64(2))
		testing.expect_value(t, h.published[1].stamp.id.request_gen, u64(2))
	}
}

// Counterexample: every length-10 sequence over a three-symbol
// alphabet (exact Success; exact Drained with exact live
// authority; exact Drained with stale live authority) from every
// start phase, all flags true, against the literal-table oracle
// folds. A stale-live drain still consumes the single release
// without publishing, so releases are bounded at one (zero from
// Idle/Gone) and publications never exceed releases, with
// release, publication and release-without-publication witnesses.
@(test)
counterexample_length10_success_drain_stale_live_p20 :: proc(t: ^testing.T) {
	k := indep_key()
	stale := indep_flip(k, 6)
	facts := [3]d.Fact{.Success, .Drained, .Drained}
	live_stale := [3]bool{false, false, true}
	saw_rel := false
	saw_pub := false
	saw_rel_unpub := false
	for start in 0 ..< 8 {
		for code in 0 ..< 59049 {
			digits: [10]int
			tmp := code
			for pos in 0 ..< 10 {
				digits[pos] = tmp % 3
				tmp /= 3
			}
			ev: [10]d.Key_Event
			obs: [10]d.Observation
			for pos in 0 ..< 10 {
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

// Ownership (retry-20 regression at the production seam): a seek
// job's receipt carries a NEW request_gen. A decoded frozen place
// still bearing the play job's request_gen (2) does not copy
// against the seek job's issued stamp (request_gen 3) even when
// session, binding_gen, sequence and slot all match — the stale
// play receipt cannot stand in for the seek. Re-freezing the
// place under the seek stamp copies it with request_gen 3. An
// interleaved host with its own exact stamp is untouched.
@(test)
ownership_seek_request_gen_identity_p20 :: proc(t: ^testing.T) {
	h: Host
	other: Host
	play_stamp := p20_stamp(2, 3)
	seek_stamp := p20_stamp(3, 3)
	other_stamp := p20_stamp(2, 0)
	h.frozen_count = 1
	h.frozen[0] = {id = 102, slot = 3, incarnation = 9, decoded = true, stamp = play_stamp}
	h.issued[0] = true
	h.issued_stamp[0] = seek_stamp
	other.frozen_count = 1
	other.frozen[0] = {id = 201, slot = 0, incarnation = 1, decoded = true, stamp = other_stamp}
	other.issued[0] = true
	other.issued_stamp[0] = other_stamp
	copy_published(&other)
	testing.expect_value(t, other.published_count, 1)
	// Play-job frozen stamp vs seek-job issued stamp: no copy.
	copy_published(&h)
	testing.expect_value(t, h.published_count, 0)
	// The interleaved host is untouched by the refusal.
	testing.expect_value(t, other.published_count, 1)
	testing.expect_value(t, other.published[0].stamp, other_stamp)
	testing.expect_value(t, other.published[0].id, u64(201))
	// Re-freezing under the seek stamp copies with the new job.
	h.frozen[0].stamp = seek_stamp
	copy_published(&h)
	testing.expect_value(t, h.published_count, 1)
	testing.expect_value(t, h.published[0].stamp, seek_stamp)
	testing.expect_value(t, h.published[0].stamp.id.request_gen, u64(3))
	testing.expect_value(t, other.published_count, 1)
	testing.expect_value(t, other.published[0].stamp, other_stamp)
}

// Allocation failure: the request_gen identity matrix — exact
// copy (twice, idempotent), seek-job issued stamp refused against
// the play-job frozen stamp, re-frozen seek stamp copied — runs
// under a zero-budget allocator with zero allocation attempts.
// Assertions run after the real allocator is restored.
@(test)
allocation_failure_stamp_identity_p20 :: proc(t: ^testing.T) {
	h: Host
	play_stamp := p20_stamp(2, 3)
	seek_stamp := p20_stamp(3, 3)
	h.frozen_count = 1
	h.frozen[0] = {id = 102, slot = 3, incarnation = 9, decoded = true, stamp = play_stamp}
	h.issued[0] = true
	h.issued_stamp[0] = play_stamp
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	copy_published(&h)
	count_exact := h.published_count
	copy_published(&h)
	count_exact2 := h.published_count
	h.issued_stamp[0] = seek_stamp
	copy_published(&h)
	count_seek_issued := h.published_count
	h.frozen[0].stamp = seek_stamp
	copy_published(&h)
	count_refrozen := h.published_count
	req_refrozen := h.published[0].stamp.id.request_gen
	context.allocator = old
	testing.expect_value(t, count_exact, 1)
	testing.expect_value(t, count_exact2, 1)
	testing.expect_value(t, count_seek_issued, 0)
	testing.expect_value(t, count_refrozen, 1)
	testing.expect_value(t, req_refrozen, u64(3))
	testing.expect_value(t, h.published[0].stamp, seek_stamp)
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Replay: two Seek steps and a Resize (junk callback keys, global
// ops) between terminal Success and Drained move damage 1->3 and
// surface 1->2, so the drain releases exactly once unpublished
// (not fresh) with outcome 5 and the token held. A fresh Begin
// re-saves the grown counters (saved damage 3, surface 2) and the
// second episode publishes exactly once. Whole-State literals
// hand-derived from applyEvent.
@(test)
replay_seeks_between_success_and_drain_p20 :: proc(t: ^testing.T) {
	s := d.initial_state()
	acc_b, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	_, _ = d.apply_event(&s, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s, .Submit, 1, 0, true)
	acc_ok, _ := d.apply_event(&s, .Success, 1, 0, true)
	testing.expect(t, acc_ok)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5})
	// Two seeks and a resize after success: damage 1->3, surface 1->2.
	acc_s1, _ := d.apply_event(&s, .Seek, 999, 5, true)
	acc_s2, _ := d.apply_event(&s, .Seek, 999, 5, false)
	acc_rz, _ := d.apply_event(&s, .Resize, 999, 5, true)
	testing.expect(t, acc_s1 && acc_s2 && acc_rz)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 3, surface = 2, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5})
	testing.expect(t, !d.fresh(s))
	// The drain releases exactly once, unpublished: not fresh.
	acc_d, pub_d := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, acc_d && !pub_d)
	testing.expect_value(t, s, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 3, surface = 2, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
	// Re-begin re-saves the grown counters; seq = submitted + 1 = 2.
	acc_b2, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b2)
	testing.expect_value(t, s, d.State{phase = 1, serial = 2, seq = 2, submitted = 1, layout = 1, damage = 3, surface = 2, saved_layout = 1, saved_damage = 3, saved_surface = 2, releases = 1, creates = 2})
	_, _ = d.apply_event(&s, .Authorize, 2, 0, true)
	_, _ = d.apply_event(&s, .Submit, 2, 0, true)
	acc_ok2, _ := d.apply_event(&s, .Success, 2, 0, true)
	testing.expect(t, acc_ok2)
	testing.expect_value(t, s.submitted, 2)
	acc_d2, pub_d2 := d.apply_event(&s, .Drained, 2, 0, true)
	testing.expect(t, acc_d2 && pub_d2)
	testing.expect_value(t, s, d.State{phase = 7, serial = 2, seq = 2, submitted = 2, layout = 1, damage = 3, surface = 2, saved_layout = 1, saved_damage = 3, saved_surface = 2, token = true, releases = 2, creates = 2, outcome = 5})
}
