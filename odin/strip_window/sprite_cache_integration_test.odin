#+test
#+build darwin
package emaki_strip_window

// The strip's text cache is odin/sprite_cache in slot mode. These tests cover the adapters,
// the typed init status and the strict teardown contract that the legacy tests do not reach.

import "base:runtime"
import "core:fmt"
import "core:testing"
import sc "../sprite_cache"

@(test)
init_status_distinguishes_allocation_from_invalid :: proc(t: ^testing.T) {
	f: Fake
	c: Text_Cache
	fa := Fail_At {
		target  = 0,
		backing = context.allocator,
	}
	alloc := runtime.Allocator {
		procedure = fail_at_proc,
		data      = &fa,
	}
	be := Text_Backend {
		user    = &f,
		make    = fake_make,
		destroy = fake_destroy_sprite,
	}
	testing.expect_value(t, tc_init_status(&c, be, 4, 1000, alloc), sc.Status.Allocation)
	testing.expect(t, !c.ready)
	testing.expect_value(t, tc_init_status(&c, be, 0, 1000, context.allocator), sc.Status.Invalid)
	testing.expect_value(t, tc_init_status(&c, be, 4, 0, context.allocator), sc.Status.Invalid)
	testing.expect_value(t, tc_init_status(&c, be, 4, 1000, context.allocator), sc.Status.Ok)
	testing.expect_value(t, tc_init_status(&c, be, 4, 1000, context.allocator), sc.Status.Invalid) // live
	testing.expect(t, tc_destroy_strict(&c))
	testing.expect(t, !c.ready)
}

@(test)
strict_destroy_refuses_while_a_pin_is_outstanding :: proc(t: ^testing.T) {
	f: Fake
	c: Text_Cache
	testing.expect(t, tc_init(&c, Text_Backend{user = &f, make = fake_make, destroy = fake_destroy_sprite}, 4, 100000, context.allocator))
	e, st := tc_get(&c, "pinned", 10, {1, 1, 1, 1}, {1, 1}, 1)
	testing.expect_value(t, st, Text_Status.Ok)
	testing.expect(t, !tc_destroy_strict(&c), "a pinned sprite may still be sampled by the GPU")
	testing.expect(t, c.ready)
	testing.expect_value(t, f.destroyed, 0)
	testing.expect_value(t, tc_pin_count(&c), u32(1))
	tc_unpin(&c, e, 1)
	testing.expect(t, tc_destroy_strict(&c))
	testing.expect_value(t, f.destroyed, 1)
	// The legacy helper drains recorded occurrences itself.
	testing.expect(t, tc_init(&c, Text_Backend{user = &f, make = fake_make, destroy = fake_destroy_sprite}, 4, 100000, context.allocator))
	_, _ = tc_get(&c, "a", 10, {1, 1, 1, 1}, {1, 1}, 0)
	_, _ = tc_get(&c, "a", 10, {1, 1, 1, 1}, {1, 1}, 1)
	tc_destroy(&c)
	testing.expect(t, !c.ready)
	testing.expect_value(t, f.made, f.destroyed)
}

@(test)
every_cache_status_maps_to_a_text_status :: proc(t: ^testing.T) {
	testing.expect_value(t, text_status_of(.Ok), Text_Status.Ok)
	testing.expect_value(t, text_status_of(.Busy), Text_Status.Busy)
	testing.expect_value(t, text_status_of(.Limit), Text_Status.Limit)
	testing.expect_value(t, text_status_of(.Exhausted), Text_Status.Limit)
	testing.expect_value(t, text_status_of(.Allocation), Text_Status.Allocation)
	testing.expect_value(t, text_status_of(.Failed), Text_Status.Failed)
	testing.expect_value(t, text_status_of(.Invalid), Text_Status.Failed)
	testing.expect_value(t, text_status_of(.State), Text_Status.Failed)
}

@(test)
host_refuses_to_tear_down_while_a_pin_outlives_slot_retirement :: proc(t: ^testing.T) {
	r := rig_new(t)
	if r == nil {
		return
	}
	defer rig_free(r)
	// A pin that no slot list records can never be retired by the host.
	e, st := tc_get(&r.host.cache, "leaked", 10, {1, 1, 1, 1}, {1, 1}, 0)
	testing.expect_value(t, st, Text_Status.Ok)
	testing.expect(t, !host_destroy(&r.host), "ownership is retained")
	testing.expect(t, r.host.owner != nil)
	testing.expect(t, r.host.cache.ready)
	testing.expect_value(t, tc_pin_count(&r.host.cache), u32(1))
	tc_unpin(&r.host.cache, e, 0)
	testing.expect(t, host_destroy(&r.host))
	testing.expect(t, r.host.owner == nil)
}

@(test)
slot_hits_do_not_scan_residents :: proc(t: ^testing.T) {
	f: Fake
	c: Text_Cache
	testing.expect(t, tc_init(&c, Text_Backend{user = &f, make = fake_make, destroy = fake_destroy_sprite}, 256, 1 << 30, context.allocator))
	defer tc_destroy(&c)
	names: [256]string
	for i in 0 ..< 256 {
		names[i] = fmt.tprintf("line %d", i)
	}
	defer free_all(context.temp_allocator)
	before := sc.counts(&c)
	for i in 0 ..< 256 {
		e, st := tc_get(&c, names[i], 10, {1, 1, 1, 1}, {1, 1}, i & 1)
		testing.expect_value(t, st, Text_Status.Ok)
		tc_unpin(&c, e, i & 1)
	}
	mid := sc.counts(&c)
	for i in 0 ..< 256 {
		e, st := tc_get(&c, names[(i * 7) % 256], 10, {1, 1, 1, 1}, {1, 1}, i & 1)
		testing.expect_value(t, st, Text_Status.Ok)
		tc_unpin(&c, e, i & 1)
	}
	after := sc.counts(&c)
	testing.expect_value(t, c.hits, u64(256))
	testing.expect_value(t, f.made, 256)
	// Counters are compiled out unless -define:SPRITE_CACHE_INSTRUMENT=true; then hits never
	// scan residents, and each hit visits a bounded number of bucket candidates.
	testing.expect_value(t, after.resident_scans - mid.resident_scans, u64(0))
	testing.expect_value(t, after.slot_scans - mid.slot_scans, u64(0))
	testing.expect_value(t, after.release_scans - before.release_scans, u64(0))
	when sc.INSTRUMENT {
		testing.expect_value(t, after.lookups - mid.lookups, u64(256))
		cand := after.candidates - mid.candidates
		testing.expect(t, cand >= 256 && cand < 8 * 256, "hits visit a bounded number of bucket candidates")
		testing.expect_value(t, after.plan_visits - mid.plan_visits, u64(0))
		testing.expect_value(t, after.commit_visits - mid.commit_visits, u64(0))
	}
}
