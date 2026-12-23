#+test
package viewer_blocks

import "core:testing"

@(test)
lease_full_cycle_publishes_once :: proc(t: ^testing.T) {
	l: Lease
	testing.expect_value(t, lease_bind(&l, 5), Status.None)
	serial, st := lease_pin(&l)
	testing.expect_value(t, st, Status.None)
	testing.expect_value(t, serial, u64(1))
	testing.expect_value(t, lease_submit(&l, serial), Status.None)
	publish, tst := lease_terminal(&l, serial, true)
	testing.expect(t, publish && tst == .None)
	testing.expect(t, lease_invariants(l))
	// A repeated terminal report releases nothing and publishes nothing.
	again, ast := lease_terminal(&l, serial, true)
	testing.expect(t, !again && ast == .Rejected)
	testing.expect_value(t, l.releases, u64(1))
	testing.expect_value(t, l.publications, u64(1))
}

@(test)
lease_pin_blocks_replace_and_close :: proc(t: ^testing.T) {
	l: Lease
	lease_bind(&l, 1)
	serial, _ := lease_pin(&l)
	before := l
	testing.expect_value(t, lease_bind(&l, 2), Status.Busy)
	testing.expect_value(t, lease_close(&l), Status.Busy)
	_, busy := lease_pin(&l)
	testing.expect_value(t, busy, Status.Busy)
	testing.expect(t, l == before, "busy changes nothing")
	// Wrong serials release nothing.
	testing.expect_value(t, lease_discard(&l, serial + 1), Status.Rejected)
	testing.expect_value(t, lease_submit(&l, 0), Status.Rejected)
	testing.expect_value(t, lease_discard(&l, serial), Status.None)
	testing.expect_value(t, lease_discard(&l, serial), Status.Rejected)
	testing.expect_value(t, lease_bind(&l, 2), Status.None)
	testing.expect_value(t, l.generation, u64(2))
	testing.expect_value(t, lease_close(&l), Status.None)
	testing.expect_value(t, lease_close(&l), Status.None)
	testing.expect(t, lease_invariants(l))
}

@(test)
lease_stale_completion_releases_without_publishing :: proc(t: ^testing.T) {
	l: Lease
	lease_bind(&l, 1)
	serial, _ := lease_pin(&l)
	lease_submit(&l, serial)
	lease_observe(&l, 2)
	publish, st := lease_terminal(&l, serial, true)
	testing.expect(t, !publish && st == .None)
	testing.expect_value(t, l.releases, u64(1))
	testing.expect_value(t, l.publications, u64(0))
	// Failure never publishes even with unchanged authority.
	lease_bind(&l, 2)
	s2, _ := lease_pin(&l)
	lease_submit(&l, s2)
	failed, _ := lease_terminal(&l, s2, false)
	testing.expect(t, !failed && lease_invariants(l))
}

@(test)
lease_same_epoch_is_cache_hit :: proc(t: ^testing.T) {
	l: Lease
	lease_bind(&l, 7)
	lease_bind(&l, 7)
	testing.expect_value(t, l.generation, u64(1))
	testing.expect_value(t, lease_bind(&l, 0), Status.Rejected)
	_, unbound := lease_pin(&Lease{})
	testing.expect_value(t, unbound, Status.Unbound)
}

// Vectors at zero, one, max-1 and max are the same literals evaluated in
// proofs/Lease.lean. They are duplicated by hand, not extracted.
@(test)
lease_counter_boundaries :: proc(t: ^testing.T) {
	cases := [?]struct {
		serial: u64,
		ok:     bool,
		next:   u64,
	}{{0, true, 1}, {1, true, 2}, {max(u64) - 1, true, max(u64)}, {max(u64), false, max(u64)}}
	for c in cases {
		l := Lease{bound = true, epoch = 1, live_epoch = 1, generation = 1, last_serial = c.serial, pin_serial = c.serial}
		s, st := lease_pin(&l)
		testing.expect_value(t, st == .None, c.ok)
		testing.expect_value(t, l.last_serial, c.next)
		if !c.ok {
			testing.expect_value(t, st, Status.Exhausted)
			testing.expect_value(t, l.phase, Phase.Idle)
			testing.expect_value(t, s, u64(0))
		}
	}
	g := Lease{bound = true, epoch = 1, generation = max(u64)}
	testing.expect_value(t, lease_bind(&g, 2), Status.Exhausted)
	testing.expect_value(t, g.epoch, u64(1))
}

@(test)
admission_never_wraps :: proc(t: ^testing.T) {
	testing.expect(t, admit_total(0, 10, 10))
	testing.expect(t, !admit_total(0, 11, 10))
	testing.expect(t, !admit_total(1, 10, 10))
	testing.expect(t, !admit_total(max(u64), 1, max(u64)))
	testing.expect(t, admit_total(max(u64) - 1, 1, max(u64)))
	testing.expect(t, !admit_total(1, max(u64), max(u64)))
	testing.expect(t, admit_raster(2048, 2048, 0))
	testing.expect(t, !admit_raster(2049, 1, 0))
	testing.expect(t, !admit_raster(0, 1, 0))
	testing.expect(t, !admit_raster(2048, 2048, 1))
	testing.expect(t, admit_raster(1, 1, MAX_RASTER_BYTES - 4))
	testing.expect(t, !admit_raster(1, 1, MAX_RASTER_BYTES - 3))
}

@(test)
outcome_mapping_is_total :: proc(t: ^testing.T) {
	expected := [Resource]Outcome {
		.Present         = .Draw,
		.Missing         = .Decline,
		.Unavailable     = .Decline,
		.Unconfigured    = .Decline,
		.Over_Cap        = .Decline,
		.Stale           = .Fail,
		.Alloc_Error     = .Fail,
		.Backend_Invalid = .Fail,
		.Draw_Error      = .Fail,
	}
	for r in Resource {
		testing.expect_value(t, outcome_for(r), expected[r])
	}
}

@(test)
lease_wrong_serial_and_phase_release_nothing :: proc(t: ^testing.T) {
	l: Lease
	lease_bind(&l, 1)
	serial, _ := lease_pin(&l)
	// A terminal report before submission is out of phase.
	early, est := lease_terminal(&l, serial, true)
	testing.expect(t, !early && est == .Rejected)
	lease_submit(&l, serial)
	before := l
	// A second submit and a discard after submission are rejected.
	testing.expect_value(t, lease_submit(&l, serial), Status.Rejected)
	testing.expect_value(t, lease_discard(&l, serial), Status.Rejected)
	wrong, wst := lease_terminal(&l, serial + 1, true)
	testing.expect(t, !wrong && wst == .Rejected)
	testing.expect(t, l == before && lease_invariants(l))
	testing.expect_value(t, lease_close(&l), Status.Busy)
}
