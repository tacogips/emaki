#+build darwin
#+test
package emaki_strip_window

// Independent differential, boundary, allocation and integration tests.
//
// The differential test drives lc_* with a pseudo-random operation stream and compares it
// with a shadow ledger that is kept only from observable results (return values and the
// before/after copy of the state). It never calls a production helper to compute an
// expectation. Literal values are used for every boundary.

import "base:runtime"
import "core:testing"

// ---- lifecycle: differential ------------------------------------------------------------------

Shadow :: struct {
	created:  u64,
	released: u64,
	ack:      u64,
	demand:   u64,
	next_inc: u64,
	seen_max: u64, // highest incarnation ever issued
}

ind_next :: proc(s: ^u64) -> u64 {
	// xorshift64: deterministic, no dependency on core:math/rand state.
	x := s^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	s^ = x
	return x
}

@(test)
lifecycle_differential_against_shadow_ledger :: proc(t: ^testing.T) {
	for seed in 1 ..= u64(300) {
		rng := seed * 0x9E3779B97F4A7C15
		lc: Lifecycle
		testing.expect(t, lc_open(&lc, seed))
		sh := Shadow {
			demand   = lc.demand,
			next_inc = lc.next_inc,
		}
		seq: u32 = 0
		ever_left_live := false
		for step in 0 ..< 80 {
			before := lc
			op := ind_next(&rng) % 14
			switch op {
			case 0:
				_ = lc_resize(&lc, true)
			case 1:
				_ = lc_resize(&lc, false)
			case 2:
				_ = lc_changed(&lc, true, false)
			case 3:
				_ = lc_changed(&lc, false, true)
			case 4, 5:
				seq += 1
				valid := ind_next(&rng) % 5 != 0
				d, idx := lc_begin_draw(&lc, seq, valid)
				if d == .Go {
					// A fresh incarnation is strictly above every earlier one.
					testing.expect(t, lc.slots[idx].inc > sh.seen_max)
					testing.expect_value(t, lc.slots[idx].inc, before.next_inc)
					testing.expect_value(t, lc.slots[idx].serial, before.demand)
					sh.seen_max = lc.slots[idx].inc
					lc_prepared(&lc, ind_next(&rng) % 6 != 0)
					has_sub := ind_next(&rng) % 4 != 0
					if lc_encoded(&lc, idx, has_sub) {
						if has_sub {
							sh.created += 1
						}
					} else {
						lc_cancel_draw(&lc, idx, true)
						testing.expect_value(t, lc.slots[idx].state, Slot_State.Free)
					}
				} else {
					testing.expect_value(t, idx, -1)
				}
			case 6:
				sub := seq
				if seq > 0 && ind_next(&rng) % 2 == 0 {
					sub = seq - 1
				}
				ab := lc_reconcile(&lc, sub)
				for i in 0 ..< SLOT_COUNT {
					if before.slots[i].state == .Encoded && before.slots[i].seq > sub {
						if before.slots[i].has_sub {
							sh.released += 1
						}
						testing.expect_value(t, lc.slots[i].state, Slot_State.Free)
					}
				}
				n := 0
				for i in 0 ..< SLOT_COUNT {
					if before.slots[i].state == .Encoded && before.slots[i].seq > sub {
						n += 1
					}
				}
				testing.expect_value(t, ab, n)
				// A second reconcile with the same observation changes nothing.
				again := lc
				testing.expect_value(t, lc_reconcile(&lc, sub), 0)
				testing.expect(t, lc == again)
			case 7, 8:
				i := int(ind_next(&rng) % SLOT_COUNT)
				s := before.slots[i]
				ok := ind_next(&rng) % 7 != 0
				res := lc_complete(&lc, i, s.inc, ok)
				if s.state == .Encoded || s.state == .Submitted {
					testing.expect_value(t, res, Complete_Result.Done)
					if s.has_sub {
						sh.released += 1
					}
					if ok && s.serial > sh.ack {
						sh.ack = s.serial
					}
					// Duplicate report for the same incarnation is stale.
					dup := lc
					testing.expect_value(t, lc_complete(&lc, i, s.inc, ok), Complete_Result.Ignored)
					testing.expect(t, lc == dup)
				} else {
					testing.expect_value(t, res, Complete_Result.Ignored)
					testing.expect(t, lc == before)
				}
			case 9:
				// Wrong incarnation or index: never releases anything.
				i := int(ind_next(&rng) % SLOT_COUNT)
				_ = lc_complete(&lc, i, 1 << 40, true)
				_ = lc_complete(&lc, -1, before.slots[i].inc, true)
				_ = lc_complete(&lc, SLOT_COUNT, before.slots[i].inc, true)
				testing.expect(t, lc == before)
			case 10:
				_ = lc_tick(&lc)
			case 11:
				if ind_next(&rng) % 6 == 0 {
					lc_close(&lc)
				} else {
					_ = lc_busy_draw(&lc)
				}
			case 12:
				if ind_next(&rng) % 3 == 0 {
					lc_timeout(&lc)
					if lc.pinned {
						// Test-only recovery of the simulated timeout so the walk can continue.
						// Pins and the sticky failure are part of what is being checked above.
						lc.pinned = false
					}
				}
				_ = lc_drain(&lc)
			case 13:
				if lc_teardown(&lc) {
					testing.expect_value(t, lc.phase, Phase.Destroyed)
					testing.expect_value(t, lc_occupied(&lc), 0)
					testing.expect_value(t, sh.created, sh.released)
				}
			}
			if lc.phase != .Live {
				ever_left_live = true
			}
			if ever_left_live {
				testing.expect(t, lc.phase != .Live, "a closed host reopened by itself")
			}
			if sh.created != lc.created || sh.released != lc.released {
				testing.expectf(t, false, "seed %v step %v op %v: ledger created/released %v/%v, host %v/%v", seed, step, op, sh.created, sh.released, lc.created, lc.released)
				return
			}
			testing.expect_value(t, lc.ack, sh.ack)
			testing.expect(t, lc.demand >= sh.demand, "demand decreased")
			testing.expect(t, lc.next_inc >= sh.next_inc, "incarnation counter decreased")
			sh.demand = lc.demand
			sh.next_inc = lc.next_inc
			ok, why := lc_invariants(&lc)
			if !ok {
				testing.expectf(t, false, "seed %v step %v op %v: invariant: %v", seed, step, op, why)
				return
			}
		}
	}
}

@(test)
closed_lifecycle_refuses_every_admission :: proc(t: ^testing.T) {
	lc: Lifecycle
	testing.expect(t, lc_open(&lc, 5))
	d, idx := lc_begin_draw(&lc, 1, true)
	testing.expect_value(t, d, Draw_Decision.Go)
	lc_prepared(&lc, true)
	testing.expect(t, lc_encoded(&lc, idx, true))
	lc_close(&lc)
	snap := lc
	testing.expect(t, !lc_changed(&lc, true, true))
	testing.expect(t, !lc_resize(&lc, true))
	testing.expect(t, !lc_want_display(&lc))
	testing.expect(t, !lc_busy_draw(&lc))
	testing.expect(t, !lc_tick(&lc))
	dd, di := lc_begin_draw(&lc, 2, true)
	testing.expect_value(t, dd, Draw_Decision.Skip)
	testing.expect_value(t, di, -1)
	testing.expect(t, lc == snap)
	// The frame in flight still retires, then drain and teardown succeed exactly once.
	testing.expect(t, !lc_drain(&lc))
	testing.expect(t, !lc_teardown(&lc))
	testing.expect_value(t, lc_complete(&lc, idx, snap.slots[idx].inc, true), Complete_Result.Done)
	testing.expect(t, lc_drain(&lc))
	testing.expect(t, lc_teardown(&lc))
	testing.expect(t, !lc_teardown(&lc))
	testing.expect_value(t, lc.created, u64(1))
	testing.expect_value(t, lc.released, u64(1))
}

// ---- lifecycle: boundaries --------------------------------------------------------------------

@(test)
lifecycle_counters_fail_without_wrapping :: proc(t: ^testing.T) {
	{
		lc: Lifecycle
		testing.expect(t, !lc_open(&lc, 0)) // zero is never a valid lifetime
		testing.expect(t, lc_open(&lc, 1))
		lc.demand = max(u64)
		testing.expect(t, !lc_changed(&lc, true, false))
		testing.expect_value(t, lc.demand, max(u64))
		testing.expect(t, lc.failed)
		testing.expect_value(t, lc.phase, Phase.Stopping)
	}
	{
		lc: Lifecycle
		_ = lc_open(&lc, 1)
		lc.gen = max(u64)
		testing.expect(t, !lc_changed(&lc, true, true))
		testing.expect_value(t, lc.gen, max(u64))
		testing.expect_value(t, lc.dsc, u64(1)) // nothing partially applied
		testing.expect_value(t, lc.demand, u64(1))
		testing.expect(t, lc.failed)
	}
	{
		lc: Lifecycle
		_ = lc_open(&lc, 1)
		lc.dsc = max(u64)
		testing.expect(t, !lc_resize(&lc, true))
		testing.expect_value(t, lc.dsc, max(u64))
		testing.expect(t, lc.failed)
	}
	{
		lc: Lifecycle
		_ = lc_open(&lc, 1)
		lc.next_inc = max(u64)
		d, idx := lc_begin_draw(&lc, 1, true)
		testing.expect_value(t, d, Draw_Decision.Fail)
		testing.expect_value(t, idx, -1)
		testing.expect_value(t, lc_occupied(&lc), 0)
		testing.expect(t, lc.failed)
	}
}

@(test)
lifecycle_rejects_out_of_range_and_stale_stamps :: proc(t: ^testing.T) {
	lc: Lifecycle
	_ = lc_open(&lc, 1)
	// An unprepared sample cannot be encoded.
	_, idx := lc_begin_draw(&lc, 1, true)
	testing.expect(t, !lc_encoded(&lc, idx, true))
	lc_prepared(&lc, false) // a failed preparation publishes nothing
	testing.expect(t, !lc_encoded(&lc, idx, true))
	lc_prepared(&lc, true)
	// A descriptor change after the sample makes the stamp stale: encode is refused.
	_ = lc_resize(&lc, true)
	testing.expect(t, !lc_encoded(&lc, idx, true))
	lc_cancel_draw(&lc, idx, true)
	testing.expect_value(t, lc.slots[idx].state, Slot_State.Free)
	testing.expect(t, lc.deferred)
	// Out-of-range indexes and wrong states are no-ops.
	snap := lc
	lc_cancel_draw(&lc, -1, true)
	lc_cancel_draw(&lc, SLOT_COUNT, false)
	lc_cancel_draw(&lc, idx, false) // free slot: nothing to cancel
	testing.expect(t, lc == snap)
	testing.expect(t, !lc_encoded(&lc, -1, true))
	testing.expect(t, !lc_encoded(&lc, SLOT_COUNT, true))
	// A cancel without retry fails the host instead of dropping damage silently.
	_, i2 := lc_begin_draw(&lc, 2, true)
	lc_cancel_draw(&lc, i2, false)
	testing.expect(t, lc.failed)
	ok, why := lc_invariants(&lc)
	testing.expect(t, ok, why)
}

@(test)
suspended_drawing_waits_for_a_valid_resize :: proc(t: ^testing.T) {
	lc: Lifecycle
	_ = lc_open(&lc, 1)
	testing.expect(t, !lc_resize(&lc, false)) // zero extent never requests paint
	testing.expect(t, lc.susp && !lc.req)
	testing.expect(t, !lc_changed(&lc, true, false)) // damage while suspended is retained, not requested
	testing.expect(t, !lc.req)
	ok, why := lc_invariants(&lc)
	testing.expect(t, ok, why)
	testing.expect(t, lc_resize(&lc, true)) // the first valid size asks exactly once
	testing.expect(t, !lc.susp && lc.req)
	testing.expect(t, !lc_resize(&lc, true)) // coalesced into the outstanding request
	d, _ := lc_begin_draw(&lc, 1, false)
	testing.expect_value(t, d, Draw_Decision.Suspend)
	testing.expect(t, lc.susp && !lc.req)
}

// ---- text cache: boundaries and allocation -----------------------------------------------------

ind_cache :: proc(f: ^Fake, entries, bytes: int, alloc: runtime.Allocator) -> (c: Text_Cache, ok: bool) {
	ok = tc_init(&c, Text_Backend{user = f, make = fake_make, destroy = fake_destroy_sprite}, entries, bytes, alloc)
	return
}

@(test)
text_cache_keys_hits_and_pins :: proc(t: ^testing.T) {
	f: Fake
	c, ok := ind_cache(&f, 8, 100000, context.allocator)
	testing.expect(t, ok)
	defer tc_destroy(&c)
	white := [4]f32{1, 1, 1, 1}
	a, s1 := tc_get(&c, "編集", 13, white, {1, 1}, 0)
	testing.expect_value(t, s1, Text_Status.Ok)
	b, s2 := tc_get(&c, "編集", 13, white, {1, 1}, 1) // same key from the other slot
	testing.expect_value(t, s2, Text_Status.Ok)
	testing.expect(t, a == b, "a hit must return the same stable entry")
	testing.expect_value(t, f.made, 1)
	testing.expect_value(t, c.hits, u64(1))
	testing.expect_value(t, c.misses, u64(1))
	testing.expect_value(t, tc_pin_count(&c), u32(2))
	// Each key component produces a distinct entry.
	_, _ = tc_get(&c, "編集", 14, white, {1, 1}, 0)
	_, _ = tc_get(&c, "編集", 13, {1, 0, 0, 1}, {1, 1}, 0)
	_, _ = tc_get(&c, "編集", 13, white, {2, 2}, 0)
	_, _ = tc_get(&c, "編集", 13, white, {2, 1}, 0) // per-axis scale
	_, _ = tc_get(&c, "描画", 13, white, {1, 1}, 0)
	testing.expect_value(t, f.made, 6)
	testing.expect_value(t, len(c.entries), 6)
	// Unpin beyond zero is ignored and never underflows.
	tc_unpin(&c, a, 0)
	tc_unpin(&c, a, 0)
	tc_unpin(&c, nil, 0)
	tc_unpin(&c, a, -1)
	tc_unpin(&c, a, SLOT_COUNT)
	testing.expect_value(t, a.pins[0], u32(0)) // one pin existed: the repeat is a no-op
	testing.expect_value(t, a.pins[1], u32(1)) // the other slot's pin is untouched
}

@(test)
text_cache_pinned_entries_are_never_evicted :: proc(t: ^testing.T) {
	f: Fake
	c, ok := ind_cache(&f, 2, 100000, context.allocator)
	testing.expect(t, ok)
	defer tc_destroy(&c)
	w := [4]f32{1, 1, 1, 1}
	a, _ := tc_get(&c, "a", 10, w, {1, 1}, 0)
	b, _ := tc_get(&c, "b", 10, w, {1, 1}, 1)
	made_before := f.made
	e, st := tc_get(&c, "c", 10, w, {1, 1}, 0)
	testing.expect_value(t, st, Text_Status.Busy)
	testing.expect(t, e == nil)
	// The sprite shaped for the rejected request is destroyed at once, nothing else is.
	testing.expect_value(t, f.made, made_before + 1)
	testing.expect_value(t, f.destroyed, 1)
	testing.expect_value(t, len(c.entries), 2)
	testing.expect_value(t, c.evictions, u64(0))
	// Release one pin; the least recently used unpinned entry is the only victim.
	tc_unpin(&c, a, 0)
	cc, st2 := tc_get(&c, "c", 10, w, {1, 1}, 0)
	testing.expect_value(t, st2, Text_Status.Ok)
	testing.expect(t, cc != nil)
	testing.expect_value(t, c.evictions, u64(1))
	testing.expect_value(t, len(c.entries), 2)
	for en in c.entries {
		testing.expect(t, en.text != "a", "the unpinned entry was evicted")
	}
	testing.expect(t, b.text == "b" && b.pins[1] == 1) // the pinned entry survived untouched
	// Recency decides among several unpinned entries.
	tc_unpin(&c, b, 1)
	tc_unpin(&c, cc, 0)
	hit, _ := tc_get(&c, "b", 10, w, {1, 1}, 0) // refresh b
	tc_unpin(&c, hit, 0)
	_, st3 := tc_get(&c, "d", 10, w, {1, 1}, 0)
	testing.expect_value(t, st3, Text_Status.Ok)
	has_b, has_c := false, false
	for en in c.entries {
		has_b ||= en.text == "b"
		has_c ||= en.text == "c"
	}
	testing.expect(t, has_b && !has_c, "least recently used entry is evicted first")
}

@(test)
text_cache_byte_limits_and_backend_failure :: proc(t: ^testing.T) {
	f: Fake
	// fake_make charges 100 + len(text) bytes.
	c, ok := ind_cache(&f, 8, 250, context.allocator)
	testing.expect(t, ok)
	defer tc_destroy(&c)
	w := [4]f32{1, 1, 1, 1}
	// One item above the hard limit is permanent failure, with nothing retained.
	buf: [200]u8
	for i in 0 ..< len(buf) {
		buf[i] = 'x'
	}
	big := string(buf[:]) // 300 bytes charged by the fake backend
	_, st := tc_get(&c, big, 10, w, {1, 1}, 0)
	testing.expect_value(t, st, Text_Status.Limit)
	testing.expect_value(t, c.bytes, 0)
	testing.expect_value(t, len(c.entries), 0)
	testing.expect_value(t, f.made, f.destroyed)
	// Two entries of 101 fit; the third needs 303 > 250 and pinned entries hold the budget.
	e1, _ := tc_get(&c, "a", 10, w, {1, 1}, 0)
	_, _ = tc_get(&c, "b", 10, w, {1, 1}, 1)
	testing.expect_value(t, c.bytes, 202)
	_, st2 := tc_get(&c, "c", 10, w, {1, 1}, 0)
	testing.expect_value(t, st2, Text_Status.Busy)
	testing.expect_value(t, c.bytes, 202)
	tc_unpin(&c, e1, 0)
	_, st3 := tc_get(&c, "c", 10, w, {1, 1}, 0)
	testing.expect_value(t, st3, Text_Status.Ok)
	testing.expect_value(t, c.bytes, 202)
	// A refusing backend changes nothing.
	f.fail_text = true
	_, st4 := tc_get(&c, "zzz", 10, w, {1, 1}, 0)
	testing.expect_value(t, st4, Text_Status.Failed)
	testing.expect_value(t, c.bytes, 202)
	// Invalid slot indexes are refused rather than indexing out of range.
	f.fail_text = false
	_, st5 := tc_get(&c, "c", 10, w, {1, 1}, SLOT_COUNT)
	testing.expect_value(t, st5, Text_Status.Failed)
	_, st6 := tc_get(&c, "c", 10, w, {1, 1}, -1)
	testing.expect_value(t, st6, Text_Status.Failed)
}

@(test)
text_cache_init_rejects_bad_configuration :: proc(t: ^testing.T) {
	f: Fake
	c: Text_Cache
	be := Text_Backend{user = &f, make = fake_make, destroy = fake_destroy_sprite}
	testing.expect(t, !tc_init(&c, be, 0, 10, context.allocator))
	testing.expect(t, !tc_init(&c, be, 10, 0, context.allocator))
	testing.expect(t, !tc_init(&c, Text_Backend{user = &f, destroy = fake_destroy_sprite}, 1, 1, context.allocator))
	testing.expect(t, !tc_init(&c, Text_Backend{user = &f, make = fake_make}, 1, 1, context.allocator))
	testing.expect(t, tc_init(&c, be, 1, 1000, context.allocator))
	testing.expect(t, !tc_init(&c, be, 1, 1000, context.allocator)) // live cache refuses reinit
	tc_destroy(&c)
	tc_destroy(&c) // repeated destroy is harmless
	testing.expect(t, !c.ready)
}

@(test)
text_cache_allocation_failure_leaks_nothing :: proc(t: ^testing.T) {
	saw_alloc_failure, saw_success := false, false
	for n in 0 ..< 12 {
		f: Fake
		fa := Fail_At {
			target  = -1,
			backing = context.allocator,
		}
		alloc := runtime.Allocator {
			procedure = fail_at_proc,
			data      = &fa,
		}
		c, ok := ind_cache(&f, 4, 100000, alloc)
		testing.expect(t, ok)
		fa.target = n // fail the n-th allocation made after construction
		fa.count = 0
		e, st := tc_get(&c, "hello", 12, {1, 1, 1, 1}, {1, 1}, 0)
		if st == .Ok {
			saw_success = true
			testing.expect(t, e != nil)
			testing.expect_value(t, tc_pin_count(&c), u32(1))
			tc_unpin(&c, e, 0)
		} else {
			saw_alloc_failure = true
			testing.expect_value(t, st, Text_Status.Allocation)
			testing.expect(t, e == nil)
			testing.expect_value(t, len(c.entries), 0)
			testing.expect_value(t, c.bytes, 0)
			testing.expect_value(t, tc_pin_count(&c), u32(0))
			testing.expect_value(t, f.made, f.destroyed) // the shaped sprite was not leaked
		}
		tc_destroy(&c)
		testing.expect_value(t, f.made, f.destroyed)
	}
	testing.expect(t, saw_alloc_failure && saw_success)
}

// ---- host integration ------------------------------------------------------------------------

@(test)
warm_cache_and_pins_across_two_slots :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	testing.expect_value(t, tc_pin_count(&h.cache), u32(0)) // the first frame already completed
	misses := h.cache.misses
	testing.expect(t, misses > 0, "visible panes shaped their labels on the cold frame")
	hits := h.cache.hits
	// Two frames in flight at once reuse the same entries and pin each slot independently.
	host_damage(h)
	_, i1 := rig_draw(r, 1, 2)
	host_damage(h)
	_, i2 := rig_draw(r, 2, 3)
	testing.expect(t, i1 != i2)
	host_reconcile(h, 3)
	testing.expect_value(t, h.cache.misses, misses) // warm: nothing shaped again
	testing.expect(t, h.cache.hits > hits)
	testing.expect(t, tc_pin_count(&h.cache) > 0)
	_ = host_complete(h, i1, h.lc.slots[i1].inc, true)
	pins_one_slot := tc_pin_count(&h.cache)
	testing.expect(t, pins_one_slot > 0, "the other slot keeps its pins")
	_ = host_complete(h, i2, h.lc.slots[i2].inc, true)
	testing.expect_value(t, tc_pin_count(&h.cache), u32(0))
	testing.expect_value(t, h.lc.created, h.lc.released)
	// Scale change is a new key: the next frame shapes again, then the old scale can retire.
	m2 := TEST_METRICS
	m2.scale = 2
	m2.pixel_w = 1920
	m2.pixel_h = 1200
	m2.revision = 2
	host_resize(h, m2, 3)
	a, idx := host_begin_attempt(h, 3, 4, m2)
	testing.expect_value(t, a, Attempt.Go)
	_ = host_encoded(h, idx)
	host_end_attempt(h, 3)
	testing.expect(t, h.cache.misses > misses)
	host_reconcile(h, 4)
	_ = host_complete(h, idx, h.lc.slots[idx].inc, true)
	testing.expect_value(t, tc_pin_count(&h.cache), u32(0))
	ok, why := lc_invariants(&h.lc)
	testing.expect(t, ok, why)
}

@(test)
destroy_releases_every_child_and_sprite_exactly_once :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	testing.expect(t, r.fake.made > 0)
	testing.expect(t, host_destroy(h))
	for i in 0 ..< 4 {
		testing.expect_value(t, r.probes[i].destroyed, 1)
	}
	testing.expect_value(t, r.fake.made, r.fake.destroyed)
	// Teardown twice and a late completion must not reach freed storage.
	testing.expect(t, host_destroy(h))
	testing.expect_value(t, host_complete(h, 0, 1, true), Complete_Result.Ignored)
	for i in 0 ..< 4 {
		testing.expect_value(t, r.probes[i].destroyed, 1)
	}
	testing.expect_value(t, r.fake.made, r.fake.destroyed)
}

@(test)
many_idle_ticks_with_resize_and_blur_request_no_extra_paint :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	displays := r.fake.displays
	// Blur and refocus are the only requests: each coalesces to one display request.
	host_focus(h, false, 10)
	host_focus(h, true, 11)
	extra := r.fake.displays - displays
	testing.expect(t, extra <= 1, "blur followed by focus coalesce into at most one request")
	for i in 0 ..< 5000 {
		host_tick(h, u64(1000 + i))
		host_timer(h, u64(1000 + i))
	}
	testing.expect_value(t, r.fake.displays - displays, extra)
	// An identical resize is not new damage beyond a single request.
	host_resize(h, TEST_METRICS, 20)
	host_resize(h, TEST_METRICS, 20)
	testing.expect(t, r.fake.displays - displays <= extra + 1)
}
