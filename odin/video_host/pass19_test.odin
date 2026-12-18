#+build darwin
#+test
package video_host

// Independent tests, nineteenth pass (after the retry-19 repairs):
// the nineteenth verify log passed Lean (76 theorems), Quint check,
// the consumer dependency closure, odin test odin/video_host (130
// tests) and every baseline suite in none mode, then stopped at the
// first offscreen consumer run with `VIDEO_HOST_CONSUMER_FAIL pb
// upload balance 0/0`. The implement step repaired the consumer
// check only (upload leases are the checked copy path for sources
// without an IOSurface; the AVFoundation frames here take the
// zero-copy wrapper path, so balance is required without a nonzero
// floor) and tightened one production edge in host.odin: close now
// rejects a copied host before the closed_ok idempotence return, so
// a copy inheriting a successfully closed original's flag is
// .Invalid, never a silent .None. The upload-balance check lives in
// the separate consumer main package and is exercised only by the
// verify step's consumer invocations, so no in-package regression
// can cover it; the copied-host edge is covered directly below
// (ownership_copied_closed_ok_close_p19), since the pre-existing
// copied-host test in directed_test.odin copies a host whose
// closed_ok is still false and so cannot distinguish the gate
// order. This pass reuses the rv_* fabricators and the in-package
// zero-budget Indep_Fail_Allocator. Expected values are hand-derived
// from proofs/VideoHost.lean, host.qnt applyEvent and the production
// signatures in host.odin/decisions.odin; failures here indict
// production, not this file. No production file is modified.

import "base:runtime"
import "core:testing"
import d "decisions"
import re "../rich_editor"

// Numerical: Close is a global op — it ignores the callback key
// entirely. From a fresh initial state, every (serial, mismatch,
// good) combination is accepted exactly once, sets closing, and
// leaves phase and all counters untouched; a sequential run of all
// eight combinations on one state accepts exactly the first. The
// same holds from a literal terminal Succeeded state: Close moves
// only the closing flag (freshness is lost), and a second Close is
// state-identical.
@(test)
numerical_close_acceptance_matrix_p19 :: proc(t: ^testing.T) {
	for code in 0 ..< 8 {
		ser := 999 if (code & 1) != 0 else 0
		mis := 5 if (code & 2) != 0 else 0
		good := (code & 4) != 0
		s := d.initial_state()
		acc, pub := d.apply_event(&s, .Close, ser, mis, good)
		testing.expect(t, acc && !pub)
		testing.expect_value(t, s, d.State{layout = 1, damage = 1, surface = 1, closing = true})
		testing.expect(t, !d.fresh(s))
	}
	s := d.initial_state()
	accepted := 0
	for code in 0 ..< 8 {
		ser := 999 if (code & 1) != 0 else 0
		mis := 5 if (code & 2) != 0 else 0
		good := (code & 4) != 0
		acc, _ := d.apply_event(&s, .Close, ser, mis, good)
		if acc {accepted += 1}
	}
	testing.expect_value(t, accepted, 1)
	testing.expect_value(t, s, d.State{layout = 1, damage = 1, surface = 1, closing = true})
	// From a terminal Succeeded state Close touches only closing.
	s2 := d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 55, damage = 66, surface = 22, saved_layout = 55, saved_damage = 66, saved_surface = 22, token = true, creates = 1, outcome = 5}
	testing.expect(t, d.fresh(s2))
	acc2, pub2 := d.apply_event(&s2, .Close, 999, 5, false)
	testing.expect(t, acc2 && !pub2)
	testing.expect_value(t, s2, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 55, damage = 66, surface = 22, saved_layout = 55, saved_damage = 66, saved_surface = 22, closing = true, token = true, creates = 1, outcome = 5})
	testing.expect(t, !d.fresh(s2))
	acc3, _ := d.apply_event(&s2, .Close, 1, 0, true)
	testing.expect(t, !acc3)
	testing.expect_value(t, s2, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 55, damage = 66, surface = 22, saved_layout = 55, saved_damage = 66, saved_surface = 22, closing = true, token = true, creates = 1, outcome = 5})
}

// Counterexample: every length-9 sequence over a three-symbol
// alphabet (exact Success; exact Drained with exact live authority;
// stale-supplied Drained with exact live authority) from every
// start phase, all flags true, against the literal-table oracle
// folds. A stale-supplied drain never advances the phase, so it
// can neither consume the release nor publish; releases are
// bounded at one (zero from Idle/Gone) and publications never
// exceed releases, with release, publication and
// release-without-publication witnesses.
@(test)
counterexample_length9_stale_supplied_drain_p19 :: proc(t: ^testing.T) {
	k := indep_key()
	stale := indep_flip(k, 6)
	facts := [3]d.Fact{.Success, .Drained, .Drained}
	keys := [3]d.Key{k, k, stale}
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
				ev[pos] = {key = keys[sym], fact = facts[sym]}
				obs[pos] = {key = keys[sym], fact = facts[sym], live = k, token = true, pass_ok = true, open_now = true}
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

// Ownership (retry-19 regression): close rejects a copied host
// BEFORE the closed_ok idempotence return. A copy of a genuinely
// closed original inherits closed_ok == true, but closing the copy
// is .Invalid — never the silent .None the pre-repair gate order
// returned — and leaves the copy (flags and self identity) and the
// original untouched. A copied host with closed_ok == false is
// likewise .Invalid, on repetition. The genuine closed original
// still closes idempotently with .None; a zero host is a pure
// .None no-op twice; nil is .None.
@(test)
ownership_copied_closed_ok_close_p19 :: proc(t: ^testing.T) {
	orig: Host
	rv_succeeded_host(&orig)
	orig.closed_ok = true
	testing.expect_value(t, close(&orig), re.Error.None)
	testing.expect(t, orig.closed_ok)
	copied := orig
	testing.expect(t, copied.self == &orig)
	testing.expect(t, copied.closed_ok)
	testing.expect_value(t, close(&copied), re.Error.Invalid)
	testing.expect_value(t, close(&copied), re.Error.Invalid)
	testing.expect(t, copied.closed_ok)
	testing.expect(t, copied.self == &orig)
	testing.expect(t, orig.closed_ok && orig.self == &orig)
	copied_open := orig
	copied_open.closed_ok = false
	testing.expect_value(t, close(&copied_open), re.Error.Invalid)
	testing.expect(t, !copied_open.closed_ok)
	testing.expect(t, copied_open.self == &orig)
	testing.expect(t, orig.closed_ok)
	z: Host
	testing.expect_value(t, close(&z), re.Error.None)
	testing.expect_value(t, close(&z), re.Error.None)
	testing.expect(t, z.self == nil)
	testing.expect(t, !z.closed_ok)
	testing.expect_value(t, z.dec, d.State{})
	testing.expect_value(t, close(nil), re.Error.None)
}

// Allocation failure: the same close gate matrix — copied closed,
// copied open, genuine closed, zero host (twice) and nil — runs
// under a zero-budget allocator: exact results with zero
// allocation attempts, and the copied hosts' flags and identities
// unchanged. Assertions run after the real allocator is restored.
@(test)
allocation_failure_copied_close_p19 :: proc(t: ^testing.T) {
	orig: Host
	rv_succeeded_host(&orig)
	orig.closed_ok = true
	copied := orig
	copied_open := orig
	copied_open.closed_ok = false
	z: Host
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	err_copied := close(&copied)
	err_copied_open := close(&copied_open)
	err_genuine := close(&orig)
	err_zero := close(&z)
	err_zero2 := close(&z)
	err_nil := close(nil)
	context.allocator = old
	testing.expect_value(t, err_copied, re.Error.Invalid)
	testing.expect_value(t, err_copied_open, re.Error.Invalid)
	testing.expect_value(t, err_genuine, re.Error.None)
	testing.expect_value(t, err_zero, re.Error.None)
	testing.expect_value(t, err_zero2, re.Error.None)
	testing.expect_value(t, err_nil, re.Error.None)
	testing.expect(t, copied.closed_ok && copied.self == &orig)
	testing.expect(t, !copied_open.closed_ok && copied_open.self == &orig)
	testing.expect(t, orig.closed_ok && orig.self == &orig)
	testing.expect(t, z.self == nil && !z.closed_ok)
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Replay: Close between terminal Success and Drained, then a Fault
// on the exact serial, releases exactly once unpublished (closing
// bars freshness and the fault latches the veto). Afterwards Edit
// and Begin are refused state-identical under closing. Whole-State
// literals hand-derived from applyEvent; global ops carry junk
// callback keys (999/5).
@(test)
replay_close_then_fault_then_drain_p19 :: proc(t: ^testing.T) {
	s := d.initial_state()
	acc_b, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	_, _ = d.apply_event(&s, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s, .Submit, 1, 0, true)
	acc_ok, _ := d.apply_event(&s, .Success, 1, 0, true)
	testing.expect(t, acc_ok)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5})
	// Close (junk key) moves only the closing flag.
	acc_c, pub_c := d.apply_event(&s, .Close, 999, 5, false)
	testing.expect(t, acc_c && !pub_c)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, token = true, creates = 1, outcome = 5})
	// Fault on the exact serial still latches the veto.
	acc_f, pub_f := d.apply_event(&s, .Fault, 1, 0, false)
	testing.expect(t, acc_f && !pub_f)
	testing.expect_value(t, s, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, veto = true, token = true, creates = 1, outcome = 5})
	// The drain releases exactly once, unpublished: closing bars
	// freshness and the veto is latched.
	acc_d, pub_d := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, acc_d && !pub_d)
	testing.expect_value(t, s, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, veto = true, token = true, releases = 1, creates = 1, outcome = 5})
	// Under closing, Edit and Begin are refused state-identical.
	acc_e, _ := d.apply_event(&s, .Edit, 999, 5, true)
	testing.expect(t, !acc_e)
	acc_b2, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, !acc_b2)
	testing.expect_value(t, s, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, veto = true, token = true, releases = 1, creates = 1, outcome = 5})
}
