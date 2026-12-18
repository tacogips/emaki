#+build darwin
#+test
package video_host

// Independent tests, thirtieth pass (after the retry-29
// guard-poison isolation and publish-oracle repairs): the
// per-field key axes, phase/fact/flag axes, and stale-owner
// replay consequences of the Lean publish predicate, which
// earlier passes enumerated only for frame-stale keys. Oracles
// are hand-derived from proofs/VideoHost.lean and decisions.odin
// (publish = releases && phase==Succeeded && owner==live &&
// token && pass_ok && open_now; step advances only on exact
// owner==supplied). Pure decisions only; no host, GPU or pump.

import "base:runtime"
import "core:testing"
import d "decisions"

@(private)
p30_key :: proc() -> d.Key {
	return {lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 55, damage = 66, placements = 77}
}

@(private)
p30_mutate :: proc(k: d.Key, field: int) -> d.Key {
	out := k
	switch field {
	case 0: out.lifetime += 1
	case 1: out.surface += 1
	case 2: out.frame += 1
	case 3: out.batch += 1
	case 4: out.layout += 1
	case 5: out.damage += 1
	case 6: out.placements += 1
	case:
	}
	return out
}

// Numerical: mutating any single key field in live alone or in
// supplied alone vetoes publication; mutating the same field in
// all three keys consistently still publishes (equality only).
@(test)
numerical_publish_field_axes_p30 :: proc(t: ^testing.T) {
	k_p30 := p30_key()
	testing.expect(t, d.publish(k_p30, k_p30, k_p30, .Succeeded, .Drained, true, true, true))
	for field_p30 in 0 ..< 7 {
		m_p30 := p30_mutate(k_p30, field_p30)
		testing.expect(t, m_p30 != k_p30)
		testing.expect(t, !d.publish(k_p30, k_p30, m_p30, .Succeeded, .Drained, true, true, true))
		testing.expect(t, !d.publish(k_p30, m_p30, k_p30, .Succeeded, .Drained, true, true, true))
		testing.expect(t, !d.publish(k_p30, m_p30, m_p30, .Succeeded, .Drained, true, true, true))
		testing.expect(t, d.publish(m_p30, m_p30, m_p30, .Succeeded, .Drained, true, true, true))
		testing.expect(t, d.releases(m_p30, m_p30, .Succeeded, .Drained))
		testing.expect(t, !d.releases(m_p30, k_p30, .Succeeded, .Drained))
	}
}

// Counterexample: every non-Succeeded phase, every non-Drained
// fact, and each false flag alone vetoes publication at exact
// keys; Discarded/Failed exact Drained releases without
// publishing; a stale supplied key never advances step from
// any phase under any fact.
@(test)
counterexample_publish_phase_fact_flag_axes_p30 :: proc(t: ^testing.T) {
	k_p30 := p30_key()
	phases_p30 := [8]d.Phase{.Idle, .Recording, .Uncertain, .Submitted, .Discarded, .Succeeded, .Failed, .Gone}
	for ph_p30 in phases_p30 {
		want_p30 := ph_p30 == .Succeeded
		testing.expect_value(t, d.publish(k_p30, k_p30, k_p30, ph_p30, .Drained, true, true, true), want_p30)
	}
	facts_p30 := [6]d.Fact{.Authorize, .Abandon, .Submit, .Success, .Error, .Drained}
	for f_p30 in facts_p30 {
		want_p30 := f_p30 == .Drained
		testing.expect_value(t, d.publish(k_p30, k_p30, k_p30, .Succeeded, f_p30, true, true, true), want_p30)
	}
	testing.expect(t, !d.publish(k_p30, k_p30, k_p30, .Succeeded, .Drained, false, true, true))
	testing.expect(t, !d.publish(k_p30, k_p30, k_p30, .Succeeded, .Drained, true, false, true))
	testing.expect(t, !d.publish(k_p30, k_p30, k_p30, .Succeeded, .Drained, true, true, false))
	testing.expect(t, !d.publish(k_p30, k_p30, k_p30, .Succeeded, .Drained, false, false, false))
	for ph_p30 in phases_p30 {
		rel_p30 := d.releases(k_p30, k_p30, ph_p30, .Drained)
		want_rel_p30 := ph_p30 == .Discarded || ph_p30 == .Succeeded || ph_p30 == .Failed
		testing.expect_value(t, rel_p30, want_rel_p30)
	}
	stale_p30 := p30_mutate(k_p30, 2)
	for ph_p30 in phases_p30 {
		for f_p30 in facts_p30 {
			testing.expect_value(t, d.step(k_p30, stale_p30, ph_p30, f_p30), ph_p30)
			testing.expect(t, !d.releases(k_p30, stale_p30, ph_p30, f_p30))
		}
	}
}

// Allocation failure + replay: a consistently stale owner (the
// all-stale assignment of pass29) publishes exactly once on
// Success then Drained under its own key, and zero under the
// exact key; the same pure counts run unchanged with 0
// allocation attempts under the zero-budget allocator.
@(test)
replay_consistent_stale_owner_and_zero_alloc_p30 :: proc(t: ^testing.T) {
	k_p30 := p30_key()
	s_p30 := p30_mutate(k_p30, 2)
	obs_p30 := []d.Observation{
		{key = s_p30, fact = .Success, live = s_p30, token = true, pass_ok = true, open_now = true},
		{key = s_p30, fact = .Drained, live = s_p30, token = true, pass_ok = true, open_now = true},
		{key = s_p30, fact = .Drained, live = s_p30, token = true, pass_ok = true, open_now = true},
	}
	ev_p30 := []d.Key_Event{
		{key = s_p30, fact = .Success},
		{key = s_p30, fact = .Drained},
		{key = s_p30, fact = .Drained},
	}
	testing.expect_value(t, d.count_publications(s_p30, .Uncertain, obs_p30), 1)
	testing.expect_value(t, d.count_releases(s_p30, .Uncertain, ev_p30), 1)
	testing.expect_value(t, d.count_publications(k_p30, .Uncertain, obs_p30), 0)
	testing.expect_value(t, d.count_releases(k_p30, .Uncertain, ev_p30), 0)
	testing.expect_value(t, d.step(s_p30, s_p30, .Uncertain, .Success), d.Phase.Succeeded)
	testing.expect_value(t, d.step(s_p30, s_p30, .Succeeded, .Drained), d.Phase.Gone)
	fa_p30 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p30 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p30}
	pub_p30 := d.publish(s_p30, s_p30, s_p30, .Succeeded, .Drained, true, true, true)
	n_p30 := d.count_publications(s_p30, .Uncertain, obs_p30)
	r_p30 := d.count_releases(s_p30, .Uncertain, ev_p30)
	context.allocator = old_p30
	testing.expect(t, pub_p30)
	testing.expect_value(t, n_p30, 1)
	testing.expect_value(t, r_p30, 1)
	testing.expect_value(t, fa_p30.calls, 0)
	testing.expect_value(t, fa_p30.remaining, 0)
}
