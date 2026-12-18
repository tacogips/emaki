#+build darwin
#+test
package video_host

// Independent tests, twenty-first pass (after the retry-21 live
// repair): the twenty-first verify log passed Lean (76 theorems),
// Quint check, the consumer dependency closure, odin test
// odin/video_host (140 tests) and every baseline suite, and the
// offscreen consumer, then stopped at the first supervised live
// run with `VIDEO_HOST_CONSUMER_FAIL live seek must carry a new
// request_gen first=0 second=0`. Both generations at their zero
// defaults show neither consumer stamp was promoted. The
// promotion logic lives in the separate consumer main package;
// the production seam it depends on is copy_published
// (observe.odin): a stamp is recorded only from a decoded,
// issued, exactly matching frozen place. The eighth pass pinned
// mismatched stamps and the zero-session gate; the twentieth
// pinned request_gen/binding_gen divergence. Never pinned: an
// EXACT stamp with one axis legitimately zero (a published
// request_gen of 0 is real evidence, indistinguishable in a log
// line from the unpromoted default), one issued receipt
// satisfying two frozen places bearing the same stamp, the
// value-copy/revocation semantics of a re-copy, and a replay
// trace where quarantine pinning alone blocks the drain. This
// pass pins those, reusing indep_key-era helpers where natural
// and the in-package zero-budget Indep_Fail_Allocator. Expected
// values are hand-derived from proofs/VideoHost.lean, host.qnt
// applyEvent, design.md ("a copied placement for each actually
// issued, publishable decoded receipt") and the production
// signatures in observe.odin/decisions.odin; failures here
// indict production, not this file. No production file is
// modified.

import "base:runtime"
import "core:testing"
import d "decisions"
import mp "../media_playback"

@(private)
p21_stamp :: proc(session_id, binding_gen, request_gen, sequence, slot: u64) -> mp.Display_Stamp {
	return {session_id = session_id, id = {binding_gen = binding_gen, request_gen = request_gen}, sequence = sequence, slot = slot}
}

// Numerical: an issued stamp equal to the frozen stamp copies
// when exactly one identity axis is zero — session is the only
// zero-gated axis. Binding, request, sequence and slot at zero
// still copy (the retry-21 log's first=0/second=0 defaults are
// therefore not, by themselves, proof that no publication
// occurred: a request_gen-0 publication is legitimate and is
// pinned here). The all-zero stamp never copies; the all-maximum
// stamp copies. A non-decoded exact place never copies.
@(test)
numerical_stamp_zero_axes_exact_copy_p21 :: proc(t: ^testing.T) {
	variants: [8]mp.Display_Stamp
	variants[0] = p21_stamp(7, 11, 2, 33, 3)
	variants[1] = p21_stamp(0, 11, 2, 33, 3)
	variants[2] = p21_stamp(7, 0, 2, 33, 3)
	variants[3] = p21_stamp(7, 11, 0, 33, 3)
	variants[4] = p21_stamp(7, 11, 2, 0, 3)
	variants[5] = p21_stamp(7, 11, 2, 33, 0)
	variants[6] = p21_stamp(0, 0, 0, 0, 0)
	variants[7] = p21_stamp(max(u64), max(u64), max(u64), max(u64), max(u64))
	want := [8]int{1, 0, 1, 1, 1, 1, 0, 1}
	for v, i in variants {
		h: Host
		h.frozen_count = 1
		h.frozen[0] = {id = 102, slot = 3, incarnation = 9, decoded = true, stamp = v}
		h.issued[0] = true
		h.issued_stamp[0] = v
		copy_published(&h)
		testing.expect_value(t, h.published_count, want[i])
		if want[i] == 1 {
			testing.expect_value(t, h.published[0].stamp, v)
			testing.expect_value(t, h.published[0].id, u64(102))
		} else {
			testing.expect_value(t, h.published[0], Published_Place{})
		}
	}
	// The zero-request_gen row in isolation: session-gated
	// identity with request_gen exactly 0 publishes.
	{
		h: Host
		st := p21_stamp(7, 11, 0, 33, 3)
		h.frozen_count = 1
		h.frozen[0] = {id = 102, slot = 3, incarnation = 9, decoded = true, stamp = st}
		h.issued[0] = true
		h.issued_stamp[0] = st
		copy_published(&h)
		testing.expect_value(t, h.published_count, 1)
		testing.expect_value(t, h.published[0].stamp.id.request_gen, u64(0))
		testing.expect_value(t, h.published[0].stamp.session_id, u64(7))
	}
	// Exact stamp, decoded place withdrawn: no copy.
	{
		h: Host
		st := p21_stamp(7, 11, 2, 33, 3)
		h.frozen_count = 1
		h.frozen[0] = {id = 102, slot = 3, incarnation = 9, decoded = false, stamp = st}
		h.issued[0] = true
		h.issued_stamp[0] = st
		copy_published(&h)
		testing.expect_value(t, h.published_count, 0)
	}
}

// Independent eligibility restatement for copy_published, from
// design.md: a copied placement is exposed for each decoded
// frozen place whose full stamp was actually issued, in a
// session (zero session is never a session).
@(private)
p21_eligible :: proc(decoded: bool, stamp, issued0, issued1: mp.Display_Stamp) -> bool {
	return decoded && stamp.session_id != 0 && (stamp == issued0 || stamp == issued1)
}

@(private)
p21_variant :: proc(v: int, a, b, c: mp.Display_Stamp) -> (bool, mp.Display_Stamp) {
	zero_sess := a
	zero_sess.session_id = 0
	switch v {
	case 0: return true, a
	case 1: return true, b
	case 2: return true, c
	case 3: return false, a
	case 4: return true, zero_sess
	case: return true, mp.Display_Stamp{}
	}
}

// Counterexample search: every two-place frozen configuration
// over six place variants (decoded matching issued0, decoded
// matching issued1, decoded matching neither, non-decoded
// matching issued0, decoded zero-session, decoded all-zero)
// against the eligibility restatement above. Published entries
// are exactly the eligible places, in frozen order (36 configs;
// witnesses for counts 0, 1 and 2 all occur). One issued receipt
// satisfies both places when both bear its stamp: the copy is
// per frozen place, not per receipt.
@(test)
counterexample_copy_eligibility_exhaustive_p21 :: proc(t: ^testing.T) {
	a := p21_stamp(7, 11, 2, 33, 3)
	b := p21_stamp(7, 11, 3, 33, 0)
	c := p21_stamp(9, 12, 2, 34, 3)
	saw0, saw1, saw2 := false, false, false
	for v0 in 0 ..< 6 {
		for v1 in 0 ..< 6 {
			dec0, st0 := p21_variant(v0, a, b, c)
			dec1, st1 := p21_variant(v1, a, b, c)
			h: Host
			h.frozen_count = 2
			h.frozen[0] = {id = 101, slot = 3, incarnation = 9, decoded = dec0, stamp = st0}
			h.frozen[1] = {id = 102, slot = 0, incarnation = 9, decoded = dec1, stamp = st1}
			h.issued[0] = true
			h.issued_stamp[0] = a
			h.issued[1] = true
			h.issued_stamp[1] = b
			copy_published(&h)
			want_ids: [2]u64
			want_stamps: [2]mp.Display_Stamp
			want_n := 0
			if p21_eligible(dec0, st0, a, b) {
				want_ids[want_n] = 101
				want_stamps[want_n] = st0
				want_n += 1
			}
			if p21_eligible(dec1, st1, a, b) {
				want_ids[want_n] = 102
				want_stamps[want_n] = st1
				want_n += 1
			}
			testing.expect_value(t, h.published_count, want_n)
			for i in 0 ..< want_n {
				testing.expect_value(t, h.published[i].id, want_ids[i])
				testing.expect_value(t, h.published[i].stamp, want_stamps[i])
				testing.expect_value(t, h.published[i].incarnation, u64(9))
			}
			if want_n == 0 {saw0 = true}
			if want_n == 1 {saw1 = true}
			if want_n == 2 {saw2 = true}
		}
	}
	testing.expect(t, saw0 && saw1 && saw2)
	// Both places bearing issued0's stamp: one receipt, two
	// copied placements, frozen order, identical stamps.
	{
		h: Host
		h.frozen_count = 2
		h.frozen[0] = {id = 101, slot = 3, incarnation = 9, decoded = true, stamp = a}
		h.frozen[1] = {id = 102, slot = 0, incarnation = 9, decoded = true, stamp = a}
		h.issued[0] = true
		h.issued_stamp[0] = a
		h.issued[1] = true
		h.issued_stamp[1] = b
		copy_published(&h)
		testing.expect_value(t, h.published_count, 2)
		testing.expect_value(t, h.published[0].id, u64(101))
		testing.expect_value(t, h.published[1].id, u64(102))
		testing.expect_value(t, h.published[0].stamp, a)
		testing.expect_value(t, h.published[1].stamp, a)
	}
}

// Allocation failure: the zero-axis matrix rows — exact
// request_gen-0 copy, exact zero-session refusal, duplicate
// stamp copied for both places, receipt revocation clearing a
// prior publication — run under a zero-budget allocator with
// zero allocation attempts. Assertions run after the real
// allocator is restored.
@(test)
allocation_failure_stamp_zero_axes_p21 :: proc(t: ^testing.T) {
	h: Host
	st_zero_req := p21_stamp(7, 11, 0, 33, 3)
	st_zero_sess := p21_stamp(0, 11, 2, 33, 3)
	st_a := p21_stamp(7, 11, 2, 33, 3)
	h.frozen_count = 1
	h.frozen[0] = {id = 102, slot = 3, incarnation = 9, decoded = true, stamp = st_zero_req}
	h.issued[0] = true
	h.issued_stamp[0] = st_zero_req
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	copy_published(&h)
	count_zero_req := h.published_count
	req_zero_req := h.published[0].stamp.id.request_gen
	h.frozen[0].stamp = st_zero_sess
	h.issued_stamp[0] = st_zero_sess
	copy_published(&h)
	count_zero_sess := h.published_count
	h.frozen_count = 2
	h.frozen[0].stamp = st_a
	h.frozen[1] = {id = 103, slot = 0, incarnation = 9, decoded = true, stamp = st_a}
	h.issued_stamp[0] = st_a
	copy_published(&h)
	count_dup := h.published_count
	h.issued[0] = false
	copy_published(&h)
	count_revoked := h.published_count
	context.allocator = old
	testing.expect_value(t, count_zero_req, 1)
	testing.expect_value(t, req_zero_req, u64(0))
	testing.expect_value(t, count_zero_sess, 0)
	testing.expect_value(t, count_dup, 2)
	testing.expect_value(t, count_revoked, 0)
	// Revocation with live frozen places zeroes the stale array.
	testing.expect_value(t, h.published[0], Published_Place{})
	testing.expect_value(t, h.published[1], Published_Place{})
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Ownership: published entries are value copies. Mutating the
// frozen place and the issued receipt after a copy does not
// reach the published entry; revoking the receipt and
// re-copying clears both the count and the stale entries; an
// interleaved second host's publication is untouched by the
// first host's mutation and revocation, and vice versa. With
// no frozen places a re-copy clears the count (the array is
// dead beyond the count and is not asserted there).
@(test)
ownership_copy_published_value_copy_and_revocation_p21 :: proc(t: ^testing.T) {
	h: Host
	other: Host
	st_a := p21_stamp(7, 11, 2, 33, 3)
	st_b := p21_stamp(9, 12, 4, 34, 0)
	st_c := p21_stamp(7, 11, 5, 33, 3)
	h.frozen_count = 1
	h.frozen[0] = {id = 102, slot = 3, incarnation = 9, decoded = true, stamp = st_a}
	h.issued[0] = true
	h.issued_stamp[0] = st_a
	other.frozen_count = 1
	other.frozen[0] = {id = 201, slot = 0, incarnation = 1, decoded = true, stamp = st_b}
	other.issued[0] = true
	other.issued_stamp[0] = st_b
	copy_published(&h)
	copy_published(&other)
	testing.expect_value(t, h.published_count, 1)
	testing.expect_value(t, other.published_count, 1)
	// Mutate every source of h's copy; published is a value copy.
	h.frozen[0].id = 999
	h.frozen[0].slot = 1
	h.frozen[0].incarnation = 77
	h.frozen[0].decoded = false
	h.frozen[0].stamp = st_c
	h.issued_stamp[0] = st_c
	testing.expect_value(t, h.published[0].id, u64(102))
	testing.expect_value(t, h.published[0].slot, 3)
	testing.expect_value(t, h.published[0].incarnation, u64(9))
	testing.expect_value(t, h.published[0].stamp, st_a)
	testing.expect_value(t, other.published_count, 1)
	testing.expect_value(t, other.published[0].stamp, st_b)
	// Revoke h's receipt and re-copy: count and entries clear.
	h.issued[0] = false
	h.frozen[0].decoded = true
	copy_published(&h)
	testing.expect_value(t, h.published_count, 0)
	testing.expect_value(t, h.published[0], Published_Place{})
	// The interleaved host is untouched by h's revocation.
	testing.expect_value(t, other.published_count, 1)
	testing.expect_value(t, other.published[0].id, u64(201))
	testing.expect_value(t, other.published[0].stamp, st_b)
	// Mutating the interleaved host's sources reaches neither
	// host's published state.
	other.frozen[0].stamp = st_c
	other.issued_stamp[0] = st_c
	testing.expect_value(t, other.published[0].stamp, st_b)
	testing.expect_value(t, h.published_count, 0)
	// No frozen places: the count clears on re-copy.
	h.frozen_count = 0
	copy_published(&h)
	testing.expect_value(t, h.published_count, 0)
}

// Replay: quarantine pinning alone blocks the drain. A fresh,
// successful, token-holding terminal state is quarantined
// (pinned + veto); the exact Drained is then refused
// state-identical, a fresh Begin is refused while the pinned
// episode is still active, and Close does not unpin — the
// episode can neither release nor publish. Whole-State
// literals hand-derived from applyEvent; freshness stays true
// until Close, so the pin — not staleness — is the blocker.
@(test)
replay_quarantine_before_drain_blocks_episode_p21 :: proc(t: ^testing.T) {
	s := d.initial_state()
	acc_b, pub_b := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b && !pub_b)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	_, _ = d.apply_event(&s, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s, .Submit, 1, 0, true)
	acc_ok, pub_ok := d.apply_event(&s, .Success, 1, 0, true)
	testing.expect(t, acc_ok && !pub_ok)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5})
	testing.expect(t, d.fresh(s))
	// Quarantine latches pin and veto; freshness is unaffected.
	acc_q, pub_q := d.apply_event(&s, .Quarantine, 1, 0, true)
	testing.expect(t, acc_q && !pub_q)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, pinned = true, token = true, creates = 1, outcome = 5})
	testing.expect(t, d.fresh(s))
	// The exact drain is refused: pinned, state-identical.
	acc_d, pub_d := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, !acc_d && !pub_d)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, pinned = true, token = true, creates = 1, outcome = 5})
	// A fresh Begin is refused while the pinned episode is active.
	acc_b2, pub_b2 := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, !acc_b2 && !pub_b2)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, pinned = true, token = true, creates = 1, outcome = 5})
	// Close does not unpin: the drain stays refused, zero
	// releases, and only the closing flag has moved.
	acc_c, _ := d.apply_event(&s, .Close, 999, 5, true)
	testing.expect(t, acc_c)
	acc_d2, pub_d2 := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, !acc_d2 && !pub_d2)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, veto = true, pinned = true, token = true, releases = 0, creates = 1, outcome = 5})
	testing.expect(t, !d.fresh(s))
}
