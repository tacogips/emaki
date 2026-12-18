#+build darwin
#+test
package video_host

import "core:testing"
import d "decisions"

@(private)
test_key :: proc() -> d.Key {
	return {lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 55, damage = 66, placements = 77}
}

@(test)
lean_vectors_and_counts :: proc(t: ^testing.T) {
	k := test_key()
	stale := k
	stale.placements += 1
	maxk := d.Key{lifetime = max(u64), surface = max(u64), frame = max(u64), batch = max(u64), layout = max(u64), damage = max(u64), placements = max(u64)}

	// Stale supplied identities never advance or release.
	phases := [8]d.Phase{.Idle, .Recording, .Uncertain, .Submitted, .Discarded, .Succeeded, .Failed, .Gone}
	facts := [6]d.Fact{.Authorize, .Abandon, .Submit, .Success, .Error, .Drained}
	for p in phases {
		for f in facts {
			testing.expect_value(t, d.step(k, stale, p, f), p)
			testing.expect(t, !d.releases(k, stale, p, f))
			testing.expect(t, !d.publish(k, stale, k, p, f, true, true, true))
		}
	}
	// Release only on drained from a terminal phase, exactly once.
	testing.expect(t, d.releases(k, k, .Discarded, .Drained))
	testing.expect(t, d.releases(k, k, .Succeeded, .Drained))
	testing.expect(t, d.releases(k, k, .Failed, .Drained))
	testing.expect(t, !d.releases(k, k, .Recording, .Drained))
	testing.expect(t, !d.releases(k, k, .Gone, .Drained))
	testing.expect(t, !d.releases(maxk, maxk, .Succeeded, .Success))
	testing.expect(t, d.releases(maxk, maxk, .Succeeded, .Drained))

	events := []d.Key_Event{
		{key = k, fact = .Authorize}, {key = k, fact = .Success},
		{key = k, fact = .Drained}, {key = k, fact = .Drained}, {key = stale, fact = .Drained},
	}
	testing.expect_value(t, d.count_releases(k, d.Phase.Recording, events), 1)
	testing.expect_value(t, d.count_releases(k, d.Phase.Gone, events), 0)

	// Publication requires exact live authority, success phase, token,
	// pass eligibility and an open owner, all at once.
	testing.expect(t, d.publish(k, k, k, .Succeeded, .Drained, true, true, true))
	testing.expect(t, !d.publish(k, k, stale, .Succeeded, .Drained, true, true, true))
	testing.expect(t, !d.publish(k, k, k, .Failed, .Drained, true, true, true))
	testing.expect(t, !d.publish(k, k, k, .Succeeded, .Drained, false, true, true))
	testing.expect(t, !d.publish(k, k, k, .Succeeded, .Drained, true, false, true))
	testing.expect(t, !d.publish(k, k, k, .Succeeded, .Drained, true, true, false))
	testing.expect(t, !d.publish(k, k, k, .Succeeded, .Success, true, true, true))

	obs := []d.Observation{
		{key = k, fact = .Success, live = k, token = true, pass_ok = true, open_now = true},
		{key = k, fact = .Drained, live = stale, token = true, pass_ok = true, open_now = true},
		{key = k, fact = .Drained, live = k, token = true, pass_ok = true, open_now = true},
	}
	// The stale-live Drained still retires the attempt (step uses the
	// supplied key, not live), so no later observation can publish it.
	testing.expect_value(t, d.count_publications(k, d.Phase.Uncertain, obs), 0)
	// A stale supplied key does not advance the phase, so a later exact
	// Drained publishes exactly once.
	obs_retry := []d.Observation{
		{key = k, fact = .Success, live = k, token = true, pass_ok = true, open_now = true},
		{key = stale, fact = .Drained, live = k, token = true, pass_ok = true, open_now = true},
		{key = k, fact = .Drained, live = k, token = true, pass_ok = true, open_now = true},
		{key = k, fact = .Drained, live = k, token = true, pass_ok = true, open_now = true},
	}
	testing.expect_value(t, d.count_publications(k, d.Phase.Uncertain, obs_retry), 1)

	// Drain admission: pinned quarantine refuses even a claimed drain.
	testing.expect(t, d.admit_drain(false, true))
	testing.expect(t, !d.admit_drain(true, true))
	testing.expect(t, !d.admit_drain(false, false))
	testing.expect(t, !d.admit_drain(true, false))

	// Exclusive paths: submitted cannot cross to discarded.
	testing.expect_value(t, d.advance(.Submitted, .Abandon), d.Phase.Submitted)
	testing.expect_value(t, d.advance(.Recording, .Submit), d.Phase.Recording)
	testing.expect_value(t, d.advance(.Uncertain, .Success), d.Phase.Succeeded)
}

@(private)
quint_step :: proc(t: ^testing.T, s: ^d.State, op_name: string, serial: int, mismatch: int, good: bool) -> (accepted, published: bool) {
	op, ok := d.op_from_string(op_name)
	testing.expect(t, ok, op_name)
	return d.apply_event(s, op, serial, mismatch, good)
}

@(test)
quint_directed_sequences :: proc(t: ^testing.T) {
	// earlyTest
	{
		s := d.initial_state()
		_, _ = quint_step(t, &s, "begin", 1, 0, true)
		_, _ = quint_step(t, &s, "authorize", 1, 0, true)
		_, _ = quint_step(t, &s, "success", 1, 0, true)
		_, pub := quint_step(t, &s, "drained", 1, 0, true)
		testing.expect(t, pub)
		acc, _ := quint_step(t, &s, "drained", 1, 0, true)
		testing.expect(t, !acc && s.releases == 1)
	}
	// reuseTest
	{
		s := d.initial_state()
		_, _ = quint_step(t, &s, "begin", 1, 0, false)
		_, _ = quint_step(t, &s, "discard", 1, 0, true)
		_, _ = quint_step(t, &s, "pending", 1, 0, true)
		_, _ = quint_step(t, &s, "drained", 1, 0, false)
		_, _ = quint_step(t, &s, "begin", 2, 0, true)
		_, _ = quint_step(t, &s, "authorize", 2, 0, true)
		acc, _ := quint_step(t, &s, "discard", 1, 0, true)
		testing.expect(t, !acc && s.seq == 1)
		_, _ = quint_step(t, &s, "submit", 2, 0, false)
		_, _ = quint_step(t, &s, "failure", 2, 0, true)
		_, _ = quint_step(t, &s, "close", 2, 0, true)
		_, pub := quint_step(t, &s, "drained", 2, 0, true)
		testing.expect(t, s.releases == 2 && !pub)
	}
	// staleTest
	{
		s := d.initial_state()
		_, _ = quint_step(t, &s, "begin", 1, 0, true)
		_, _ = quint_step(t, &s, "authorize", 1, 0, true)
		_, _ = quint_step(t, &s, "submit", 1, 0, true)
		_, _ = quint_step(t, &s, "seek", 1, 0, true)
		_, _ = quint_step(t, &s, "success", 1, 0, true)
		_, pub := quint_step(t, &s, "drained", 1, 0, true)
		testing.expect(t, !pub && s.releases == 1)
	}
	// lostTokenTest
	{
		s := d.initial_state()
		_, _ = quint_step(t, &s, "begin", 1, 0, true)
		_, _ = quint_step(t, &s, "authorize", 1, 0, true)
		_, _ = quint_step(t, &s, "success", 1, 0, false)
		_, pub := quint_step(t, &s, "drained", 1, 0, true)
		testing.expect(t, s.releases == 1 && !s.token && !pub)
	}
	// delayedTest
	{
		s := d.initial_state()
		_, _ = quint_step(t, &s, "begin", 1, 0, true)
		_, _ = quint_step(t, &s, "authorize", 1, 0, true)
		_, _ = quint_step(t, &s, "submit", 1, 0, true)
		acc, _ := quint_step(t, &s, "discard", 1, 0, true)
		testing.expect(t, !acc)
		acc, _ = quint_step(t, &s, "success", 1, 1, true)
		testing.expect(t, !acc && s.phase == 3)
		_, _ = quint_step(t, &s, "success", 1, 0, true)
		_, _ = quint_step(t, &s, "pending", 1, 0, true)
		_, _ = quint_step(t, &s, "fault", 1, 0, false)
		_, pub := quint_step(t, &s, "drained", 1, 0, true)
		testing.expect(t, s.releases == 1 && !pub)
	}
	// stickyTest
	{
		s := d.initial_state()
		_, _ = quint_step(t, &s, "begin", 1, 0, true)
		_, _ = quint_step(t, &s, "authorize", 1, 0, true)
		_, _ = quint_step(t, &s, "fault", 1, 0, true)
		_, _ = quint_step(t, &s, "submit", 1, 0, true)
		testing.expect(t, s.veto)
		_, _ = quint_step(t, &s, "success", 1, 0, true)
		_, pub := quint_step(t, &s, "drained", 1, 0, true)
		testing.expect(t, s.veto && !pub && s.releases == 1)
	}
	// quarantineTest
	{
		s := d.initial_state()
		_, _ = quint_step(t, &s, "begin", 1, 0, true)
		_, _ = quint_step(t, &s, "authorize", 1, 0, true)
		_, _ = quint_step(t, &s, "submit", 1, 0, false)
		_, _ = quint_step(t, &s, "success", 1, 0, true)
		_, _ = quint_step(t, &s, "quarantine", 1, 0, true)
		_, _ = quint_step(t, &s, "close", 1, 0, true)
		acc, _ := quint_step(t, &s, "drained", 1, 0, true)
		testing.expect(t, s.pinned && !acc && s.releases == 0)
	}
	// discardDebtTest
	{
		s := d.initial_state()
		_, _ = quint_step(t, &s, "begin", 1, 0, false)
		_, _ = quint_step(t, &s, "discard", 1, 0, true)
		_, _ = quint_step(t, &s, "quarantine", 1, 0, true)
		acc, _ := quint_step(t, &s, "drained", 1, 0, true)
		testing.expect(t, s.pinned && s.phase == 4 && !acc && s.releases == 0)
	}
}
