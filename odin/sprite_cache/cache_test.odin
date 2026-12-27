#+test
#+build darwin
package emaki_sprite_cache

import "core:fmt"
import "core:testing"

// ---- initialization -----------------------------------------------------------------------------

@(test)
init_validates_before_allocating :: proc(t: ^testing.T) {
	r: Rig
	r.p = Probe {
		backing = context.allocator,
		fail_at = -1,
	}
	be := fake_backend(&r.f)
	al := probe_allocator(&r.p)
	good := Limits{4, 400}
	testing.expect_value(t, init(nil, be, good, SLOTS, al), Status.Invalid)
	testing.expect_value(t, init(&r.c, Backend{destroy = fake_destroy}, good, SLOTS, al), Status.Invalid)
	testing.expect_value(t, init(&r.c, Backend{make = fake_make}, good, SLOTS, al), Status.Invalid)
	testing.expect_value(t, init(&r.c, be, good, SLOTS, {}), Status.Invalid)
	testing.expect_value(t, init(&r.c, be, Limits{0, 400}, SLOTS, al), Status.Invalid)
	testing.expect_value(t, init(&r.c, be, Limits{-1, 400}, SLOTS, al), Status.Invalid)
	testing.expect_value(t, init(&r.c, be, Limits{4, 0}, SLOTS, al), Status.Invalid)
	testing.expect_value(t, init(&r.c, be, Limits{max(int) / 2 + 1, 4}, SLOTS, al), Status.Invalid)
	testing.expect_value(t, init(&r.c, be, Limits{max(int) / 2, 4}, FRAME, al), Status.Invalid) // cell slab cannot be sized
	testing.expect_value(t, init(&r.c, be, good, Policy{mode = .Slots, slots = 0}, al), Status.Invalid)
	testing.expect_value(t, init(&r.c, be, good, Policy{mode = .Slots, slots = -1}, al), Status.Invalid)
	testing.expect_value(t, init(&r.c, be, good, Policy{mode = .Frame, slots = 1}, al), Status.Invalid)
	testing.expect_value(t, init(&r.c, be, good, Policy{mode = .Slots, slots = max(int) / 4 + 1}, al), Status.Invalid)
	testing.expect_value(t, init(&r.c, be, good, Policy{mode = Mode(9), slots = 1}, al), Status.Invalid)
	testing.expect_value(t, r.p.attempts, 0) // nothing allocated before validation finished
	testing.expect(t, !r.c.ready)
}

@(test)
live_reinit_is_refused_without_mutation :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 4, 400, SLOTS), Status.Ok)
	e, st := acquire_slot(&r.c, K("a"), 0)
	testing.expect_value(t, st, Status.Ok)
	before := take(&r.c)
	attempts := r.p.attempts
	testing.expect_value(t, init(&r.c, fake_backend(&r.f), Limits{8, 800}, SLOTS, probe_allocator(&r.p)), Status.Invalid)
	testing.expect_value(t, r.p.attempts, attempts)
	expect_same(t, before, take(&r.c))
	testing.expect(t, release_slot(&r.c, e, 0))
	rig_close(t, &r)
}

@(test)
init_unwinds_every_allocation_failure :: proc(t: ^testing.T) {
	for policy in ([2]Policy{SLOTS, FRAME}) {
		saw_failure, saw_success := false, false
		for n in 0 ..< 10 {
			r: Rig
			r.p = Probe {
				backing = context.allocator,
				fail_at = n,
			}
			st := init(&r.c, fake_backend(&r.f), Limits{4, 400}, policy, probe_allocator(&r.p))
			if st == .Ok {
				saw_success = true
				testing.expect(t, destroy(&r.c))
				break
			}
			saw_failure = true
			testing.expect_value(t, st, Status.Allocation)
			testing.expect(t, !r.c.ready)
			testing.expect(t, r.c.cells == nil && r.c.buckets == nil && r.c.dense == nil && r.c.rows == nil)
			testing.expect_value(t, stats(&r.c), Stats{})
		}
		testing.expect(t, saw_failure && saw_success)
	}
}

// ---- keys -----------------------------------------------------------------------------------------

@(test)
every_key_field_distinguishes_entries :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 32, 100000, SLOTS), Status.Ok)
	base := K("編集 title")
	keys := [?]Key {
		base,
		K("編集 titlf"),
		K("編集 title "),
		K(""),
		K("編集 title", 11),
		K("編集 title", 10, 2, 1),
		K("編集 title", 10, 1, 2),
		K("編集 title", 10, 2, 2),
		K("編集 title", 10, 1.0000001, 1),
		{text = base.text, size = base.size, rgba = {0.5, 1, 1, 1}, scale = {1, 1}},
		{text = base.text, size = base.size, rgba = {1, 0.5, 1, 1}, scale = {1, 1}},
		{text = base.text, size = base.size, rgba = {1, 1, 0.5, 1}, scale = {1, 1}},
		{text = base.text, size = base.size, rgba = {1, 1, 1, 0.5}, scale = {1, 1}},
	}
	got: [len(keys)]^Entry
	for k, i in keys {
		e, st := acquire_slot(&r.c, k, 0)
		testing.expect_value(t, st, Status.Ok)
		got[i] = e
		for j in 0 ..< i {
			testing.expect(t, got[j] != e, "distinct key, distinct entry")
		}
	}
	testing.expect_value(t, r.f.made, len(keys))
	for k, i in keys {
		e, st := acquire_slot(&r.c, k, 1)
		testing.expect_value(t, st, Status.Ok)
		testing.expect(t, e == got[i], "equal key, same stable entry")
	}
	testing.expect_value(t, r.f.made, len(keys)) // the second pass only hit
	testing.expect_value(t, stats(&r.c).hits, u64(len(keys)))
	audit(t, &r.c)
	for e in got {
		testing.expect(t, release_slot(&r.c, e, 0) && release_slot(&r.c, e, 1))
	}
	rig_close(t, &r)
}

@(test)
signed_zero_is_one_key_and_bad_numbers_are_invalid :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 8, 10000, SLOTS), Status.Ok)
	neg := f32(0)
	neg = -neg
	a, _ := acquire_slot(&r.c, Key{"z", 10, {0, 1, 1, 1}, {1, 1}, {}}, 0)
	b, st := acquire_slot(&r.c, Key{"z", 10, {neg, 1, 1, 1}, {1, 1}, {}}, 0)
	testing.expect_value(t, st, Status.Ok)
	testing.expect(t, a == b)
	zero := f64(0)
	nan := zero / zero
	inf := f64(1) / zero
	before := take(&r.c)
	makes := r.f.makes
	for bad in ([?]Key {
			{"z", 0, {1, 1, 1, 1}, {1, 1}, {}},
			{"z", -1, {1, 1, 1, 1}, {1, 1}, {}},
			{"z", nan, {1, 1, 1, 1}, {1, 1}, {}},
			{"z", inf, {1, 1, 1, 1}, {1, 1}, {}},
			{"z", 10, {f32(nan), 1, 1, 1}, {1, 1}, {}},
			{"z", 10, {1, 1, 1, f32(inf)}, {1, 1}, {}},
			{"z", 10, {1, 1, 1, 1}, {0, 1}, {}},
			{"z", 10, {1, 1, 1, 1}, {1, -1}, {}},
			{"z", 10, {1, 1, 1, 1}, {1, nan}, {}},
			{"z", 10, {1, 1, 1, 1}, {inf, 1}, {}},
		}) {
		e, s := acquire_slot(&r.c, bad, 0)
		testing.expect(t, e == nil && s == .Invalid)
	}
	_, s2 := acquire_slot(&r.c, K("z"), -1)
	testing.expect_value(t, s2, Status.Invalid)
	_, s3 := acquire_slot(&r.c, K("z"), 2)
	testing.expect_value(t, s3, Status.Invalid)
	testing.expect_value(t, r.f.makes, makes)
	expect_same(t, before, take(&r.c))
	testing.expect(t, release_slot(&r.c, a, 0) && release_slot(&r.c, a, 0))
	rig_close(t, &r)
}

@(test)
the_cache_owns_a_copy_of_the_key_bytes :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 4, 10000, SLOTS), Status.Ok)
	buf := [4]u8{'a', 'b', 'c', 'd'}
	e, st := acquire_slot(&r.c, K(string(buf[:])), 0)
	testing.expect_value(t, st, Status.Ok)
	buf[0] = 'z'
	testing.expect_value(t, e.text, "abcd")
	h, _ := acquire_slot(&r.c, K("abcd"), 0)
	testing.expect(t, h == e)
	testing.expect(t, release_slot(&r.c, e, 0) && release_slot(&r.c, e, 0))
	rig_close(t, &r)
}

@(test)
equal_hashes_cannot_substitute_keys :: proc(t: ^testing.T) {
	// Each victim position of a fully colliding chain: head, middle and tail.
	for which in 0 ..< 3 {
		r: Rig
		testing.expect_value(t, rig_open(&r, 3, 300, SLOTS), Status.Ok)
		r.c.hooks.force_hash = true
		r.c.hooks.hash = 99
		names := [3]string{"a", "b", "c"}
		ents: [3]^Entry
		handles: [3]int
		for n, i in names {
			e, st := acquire_slot(&r.c, K(n), 0)
			testing.expect_value(t, st, Status.Ok)
			ents[i] = e
			handles[i] = e.sprite.left
			testing.expect(t, release_slot(&r.c, e, 0))
		}
		// All three live in one chain, each found by its own key only.
		for n, i in names {
			testing.expect(t, find(&r.c, K(n), 99) >= 0)
			e, st := acquire_slot(&r.c, K(n), 0)
			testing.expect(t, st == .Ok && e == ents[i])
			testing.expect(t, release_slot(&r.c, e, 0))
		}
		audit(t, &r.c)
		// Make `which` the least recent by touching the other two.
		for i in 0 ..< 3 {
			if i != which {
				e, _ := acquire_slot(&r.c, K(names[i]), 0)
				testing.expect(t, release_slot(&r.c, e, 0))
			}
		}
		made := r.f.made
		d, st := acquire_slot(&r.c, K("d"), 0)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, r.f.made, made + 1)
		testing.expect_value(t, stats(&r.c).evictions, u64(1))
		testing.expect(t, !r.f.alive[handles[which]], "the victim's sprite was released")
		testing.expect(t, release_slot(&r.c, d, 0))
		audit(t, &r.c)
		for i in 0 ..< 3 {
			if i != which {
				e, s := acquire_slot(&r.c, K(names[i]), 0)
				testing.expect(t, s == .Ok && e == ents[i], "survivors keep their stable entries")
				testing.expect(t, release_slot(&r.c, e, 0))
			}
		}
		testing.expect_value(t, r.f.made, made + 1)
		rig_close(t, &r)
	}
}

@(test)
forced_collisions_distinguish_every_key_field :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 16, 100000, SLOTS), Status.Ok)
	r.c.hooks.force_hash = true
	r.c.hooks.hash = 0x1234
	keys := [?]Key {
		K("a"),
		K("b"),
		K("a", 11),
		K("a", 10, 2, 1),
		K("a", 10, 1, 2), // only the Y scale differs
		{text = "a", size = 10, rgba = {0.5, 1, 1, 1}, scale = {1, 1}},
		{text = "a", size = 10, rgba = {1, 0.5, 1, 1}, scale = {1, 1}},
		{text = "a", size = 10, rgba = {1, 1, 0.5, 1}, scale = {1, 1}},
		{text = "a", size = 10, rgba = {1, 1, 1, 0.5}, scale = {1, 1}},
	}
	got: [len(keys)]^Entry
	for k, i in keys {
		e, st := acquire_slot(&r.c, k, 0)
		testing.expect_value(t, st, Status.Ok)
		got[i] = e
		for j in 0 ..< i {
			testing.expect(t, got[j] != e, "wrong key returned for an equal hash")
		}
	}
	testing.expect_value(t, r.f.made, len(keys))
	for k, i in keys {
		e, st := acquire_slot(&r.c, k, 1)
		testing.expect(t, st == .Ok && e == got[i], "an equal hash must still find its own key")
	}
	testing.expect_value(t, r.f.made, len(keys))
	audit(t, &r.c)
	for e in got {
		testing.expect(t, release_slot(&r.c, e, 0) && release_slot(&r.c, e, 1))
	}
	rig_close(t, &r)
}

@(test)
a_pinned_entry_is_never_the_victim :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 2, 200, SLOTS), Status.Ok)
	a, _ := acquire_slot(&r.c, K("a"), 0) // oldest, pinned
	b, _ := acquire_slot(&r.c, K("b"), 1)
	a_handle, b_handle := a.sprite.left, b.sprite.left
	testing.expect(t, release_slot(&r.c, b, 1))
	c, st := acquire_slot(&r.c, K("c"), 1)
	testing.expect_value(t, st, Status.Ok)
	testing.expect(t, r.f.alive[a_handle], "protected victim was destroyed")
	testing.expect(t, !r.f.alive[b_handle], "the unpinned entry is the victim")
	testing.expect(t, is_protected(&r.c, a), "protected victim lost its protection")
	testing.expect_value(t, stats(&r.c).evictions, u64(1))
	testing.expect(t, release_slot(&r.c, a, 0) && release_slot(&r.c, c, 1))
	rig_close(t, &r)
}

@(test)
addresses_stay_stable_through_unrelated_replacement :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 2, 200, SLOTS), Status.Ok)
	a, _ := acquire_slot(&r.c, K("a"), 0)
	sprite := &a.sprite
	handle := a.sprite.left
	testing.expect(t, release_slot(&r.c, a, 0))
	for i in 0 ..< 6 {
		e, st := acquire_slot(&r.c, K(fmt.tprintf("n%d", i)), 0)
		testing.expect_value(t, st, Status.Ok)
		testing.expect(t, release_slot(&r.c, e, 0))
		if i == 0 {
			b, _ := acquire_slot(&r.c, K("a"), 0) // keep `a` the most recent
			testing.expect(t, b == a && &b.sprite == sprite && b.sprite.left == handle)
			testing.expect(t, release_slot(&r.c, b, 0))
		}
	}
	free_all(context.temp_allocator)
	rig_close(t, &r)
}

// ---- slot protection and admission -------------------------------------------------------------------

@(test)
slot_pins_protect_entries_and_busy_changes_nothing :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 3, 300, SLOTS), Status.Ok)
	a, _ := acquire_slot(&r.c, K("a"), 0)
	b, _ := acquire_slot(&r.c, K("b"), 1)
	c, _ := acquire_slot(&r.c, K("c"), 0)
	testing.expect(t, is_protected(&r.c, a) && is_protected(&r.c, b) && is_protected(&r.c, c))
	before := take(&r.c)
	e, st := acquire_slot(&r.c, K("d"), 0)
	testing.expect(t, e == nil && st == .Busy)
	// The rejected sprite was made once and destroyed at once; nothing else changed.
	testing.expect_value(t, r.f.made, 4)
	testing.expect_value(t, r.f.destroyed, 1)
	after := take(&r.c)
	after.stats.make_attempts, after.stats.make_successes = before.stats.make_attempts, before.stats.make_successes
	expect_same(t, before, after)
	testing.expect_value(t, stats(&r.c).make_attempts, before.stats.make_attempts + 1)
	// Release the oldest only: it is the single victim.
	testing.expect(t, release_slot(&r.c, a, 0))
	testing.expect(t, !is_protected(&r.c, a))
	d, st2 := acquire_slot(&r.c, K("d"), 0)
	testing.expect_value(t, st2, Status.Ok)
	testing.expect_value(t, stats(&r.c).evictions, u64(1))
	testing.expect(t, r.f.alive[b.sprite.left] && r.f.alive[c.sprite.left])
	testing.expect(t, release_slot(&r.c, b, 1) && release_slot(&r.c, c, 0) && release_slot(&r.c, d, 0))
	rig_close(t, &r)
}

@(test)
duplicate_and_shared_pins_balance_per_slot :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 4, 400, SLOTS), Status.Ok)
	a, _ := acquire_slot(&r.c, K("a"), 0)
	a2, _ := acquire_slot(&r.c, K("a"), 0)
	a3, _ := acquire_slot(&r.c, K("a"), 1)
	testing.expect(t, a == a2 && a == a3)
	testing.expect_value(t, a.pins[0], u32(2))
	testing.expect_value(t, a.pins[1], u32(1))
	testing.expect_value(t, stats(&r.c).total_pins, u32(3))
	testing.expect(t, !destroy(&r.c), "strict destroy refuses while pinned")
	testing.expect(t, r.c.ready)
	testing.expect(t, release_slot(&r.c, a, 1))
	testing.expect(t, !release_slot(&r.c, a, 1), "zero count")
	testing.expect(t, release_slot(&r.c, a, 0))
	testing.expect(t, is_protected(&r.c, a))
	testing.expect(t, release_slot(&r.c, a, 0)) // either completion order
	testing.expect(t, !is_protected(&r.c, a))
	testing.expect_value(t, stats(&r.c).total_pins, u32(0))
	rig_close(t, &r)
}

@(test)
release_rejects_foreign_misaligned_free_and_stale_pointers :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 4, 400, SLOTS), Status.Ok)
	a, _ := acquire_slot(&r.c, K("a"), 0)
	before := take(&r.c)
	stranger: Entry
	testing.expect(t, !release_slot(&r.c, nil, 0))
	testing.expect(t, !release_slot(&r.c, &stranger, 0))
	testing.expect(t, !release_slot(&r.c, (^Entry)(uintptr(a) + 1), 0), "misaligned")
	testing.expect(t, !release_slot(&r.c, (^Entry)(uintptr(a) + size_of(Cell)), 0), "free cell")
	testing.expect(t, !release_slot(&r.c, (^Entry)(&r.c.cells[len(r.c.cells) - 1]), 0), "marker cell")
	testing.expect(t, !release_slot(&r.c, (^Entry)(uintptr(raw_data(r.c.cells)) - size_of(Cell)), 0), "below the slab")
	testing.expect(t, !release_slot(&r.c, a, -1) && !release_slot(&r.c, a, 2))
	testing.expect(t, !release_slot(&r.c, a, 1), "other slot holds no pin")
	testing.expect(t, !is_protected(&r.c, nil) && !is_protected(&r.c, &stranger))
	expect_same(t, before, take(&r.c))
	testing.expect(t, release_slot(&r.c, a, 0))
	// A released pointer is not a token after its cell is reused for another key.
	for i in 0 ..< 8 {
		e, _ := acquire_slot(&r.c, K(fmt.tprintf("x%d", i)), 0)
		testing.expect(t, release_slot(&r.c, e, 0))
	}
	free_all(context.temp_allocator)
	stale_ok := release_slot(&r.c, a, 0)
	testing.expect(t, !stale_ok, "no pin was recorded for the reused cell")
	testing.expect(t, !release_slot(nil, a, 0))
	rig_close(t, &r)
}

@(test)
admission_evicts_the_shortest_eligible_prefix_in_recency_order :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 4, 400, SLOTS), Status.Ok)
	ents: [4]^Entry
	for n, i in ([4]string{"a", "b", "c", "d"}) {
		ents[i], _ = acquire_slot(&r.c, K(n), 0)
		testing.expect(t, release_slot(&r.c, ents[i], 0))
	}
	h, _ := acquire_slot(&r.c, K("b"), 0) // order is now a, c, d, b
	testing.expect(t, release_slot(&r.c, h, 0))
	handles := [4]int{ents[0].sprite.left, ents[1].sprite.left, ents[2].sprite.left, ents[3].sprite.left}
	r.f.charge = 250
	big, st := acquire_slot(&r.c, K("big"), 0)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, r.f.destroyed, 3)
	testing.expect_value(t, r.f.order[0], handles[0])
	testing.expect_value(t, r.f.order[1], handles[2])
	testing.expect_value(t, r.f.order[2], handles[3])
	testing.expect_value(t, stats(&r.c).evictions, u64(3))
	testing.expect_value(t, stats(&r.c).bytes, 350)
	testing.expect(t, r.f.alive[handles[1]])
	testing.expect(t, release_slot(&r.c, big, 0))
	rig_close(t, &r)
}

@(test)
partly_eligible_victims_end_in_busy_without_loss :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 3, 300, SLOTS), Status.Ok)
	a, _ := acquire_slot(&r.c, K("a"), 0)
	b, _ := acquire_slot(&r.c, K("b"), 0)
	c, _ := acquire_slot(&r.c, K("c"), 0)
	testing.expect(t, release_slot(&r.c, a, 0))
	before := take(&r.c)
	r.f.charge = 250 // needs every resident gone, but only `a` is eligible
	e, st := acquire_slot(&r.c, K("big"), 0)
	testing.expect(t, e == nil && st == .Busy)
	testing.expect_value(t, stats(&r.c).evictions, u64(0))
	testing.expect_value(t, r.f.destroyed, 1) // only the rejected sprite
	after := take(&r.c)
	after.stats.make_attempts, after.stats.make_successes = before.stats.make_attempts, before.stats.make_successes
	expect_same(t, before, after)
	testing.expect(t, r.f.alive[a.sprite.left], "the eligible resident was not consumed by the failed plan")
	testing.expect(t, release_slot(&r.c, b, 0) && release_slot(&r.c, c, 0))
	rig_close(t, &r)
}

@(test)
charges_zero_exact_negative_and_oversized :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 4, 300, SLOTS), Status.Ok)
	r.f.override = true
	r.f.override_size = 0
	z, st := acquire_slot(&r.c, K("zero"), 0)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, z.bytes, 0)
	testing.expect(t, release_slot(&r.c, z, 0))
	r.f.override_size = -1
	_, st = acquire_slot(&r.c, K("neg"), 0)
	testing.expect_value(t, st, Status.Limit)
	r.f.override_size = 301
	_, st = acquire_slot(&r.c, K("over"), 0)
	testing.expect_value(t, st, Status.Limit)
	testing.expect_value(t, r.f.destroyed, 2)
	testing.expect_value(t, stats(&r.c).live, 1)
	r.f.override_size = 300 // the exact limit evicts the zero-charge resident only if needed
	e, st2 := acquire_slot(&r.c, K("exact"), 0)
	testing.expect_value(t, st2, Status.Ok)
	testing.expect_value(t, stats(&r.c).bytes, 300)
	testing.expect(t, release_slot(&r.c, e, 0))
	r.f.override_size = max(int)
	_, st = acquire_slot(&r.c, K("max"), 0)
	testing.expect_value(t, st, Status.Limit)
	st_now := stats(&r.c)
	testing.expect_value(t, st_now.make_attempts, u64(5))
	testing.expect_value(t, st_now.make_successes, u64(5))
	rig_close(t, &r)
}

@(test)
backend_refusals_map_to_failed_or_allocation :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 2, 200, SLOTS), Status.Ok)
	a, _ := acquire_slot(&r.c, K("a"), 0)
	before := take(&r.c)
	r.f.refuse = true
	for stage in ([?]Failure{.None, .Shape, .Raster, .Upload}) {
		r.f.stage = stage
		e, st := acquire_slot(&r.c, K("fresh"), 0)
		testing.expect(t, e == nil && st == .Failed)
	}
	r.f.stage = .Allocation
	e, st := acquire_slot(&r.c, K("fresh"), 0)
	testing.expect(t, e == nil && st == .Allocation)
	after := take(&r.c)
	testing.expect_value(t, after.stats.make_attempts, before.stats.make_attempts + 5)
	testing.expect_value(t, after.stats.make_successes, before.stats.make_successes)
	after.stats.make_attempts = before.stats.make_attempts
	expect_same(t, before, after)
	r.f.refuse = false
	// A backend without a failure callback can only report Failed.
	r.c.backend.failure = nil
	r.f.refuse, r.f.stage = true, .Allocation
	_, st = acquire_slot(&r.c, K("fresh"), 0)
	testing.expect_value(t, st, Status.Failed)
	r.f.refuse = false
	testing.expect(t, release_slot(&r.c, a, 0))
	rig_close(t, &r)
}

@(test)
miss_allocation_failure_preserves_every_planned_victim :: proc(t: ^testing.T) {
	saw_failure, saw_success := false, false
	for n in 0 ..< 4 {
		r: Rig
		testing.expect_value(t, rig_open(&r, 2, 200, SLOTS), Status.Ok)
		for name in ([2]string{"a", "b"}) {
			e, _ := acquire_slot(&r.c, K(name), 0)
			testing.expect(t, release_slot(&r.c, e, 0))
		}
		before := take(&r.c)
		r.p.fail_at = r.p.attempts + n
		e, st := acquire_slot(&r.c, K("fresh"), 0)
		if st == .Ok {
			saw_success = true
			testing.expect(t, release_slot(&r.c, e, 0))
		} else {
			saw_failure = true
			testing.expect(t, e == nil && st == .Allocation)
			after := take(&r.c)
			after.stats.make_attempts, after.stats.make_successes = before.stats.make_attempts, before.stats.make_successes
			expect_same(t, before, after)
			testing.expect_value(t, r.f.destroyed, 1) // the staged sprite only
		}
		rig_close(t, &r)
	}
	testing.expect(t, saw_failure && saw_success)
}

@(test)
pin_counter_exhaustion_is_refused_before_any_work :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 2, 200, SLOTS), Status.Ok)
	a, _ := acquire_slot(&r.c, K("a"), 0)
	cell := &r.c.cells[cell_of_live(&r.c, a)]
	a.pins[0], cell.total, r.c.total_pins = max(u32), max(u32), max(u32)
	ok, why := verify_invariants(&r.c)
	testing.expectf(t, ok, "synthetic max row is consistent: %s", why)
	before := take(&r.c)
	makes := r.f.makes
	e, st := acquire_slot(&r.c, K("a"), 0)
	testing.expect(t, e == nil && st == .Exhausted)
	e, st = acquire_slot(&r.c, K("b"), 1)
	testing.expect(t, e == nil && st == .Exhausted)
	testing.expect_value(t, r.f.makes, makes)
	testing.expect_value(t, stats(&r.c).evictions, u64(0))
	expect_same(t, before, take(&r.c))
	testing.expect(t, release_slot(&r.c, a, 0))
	h, st2 := acquire_slot(&r.c, K("a"), 0)
	testing.expect(t, st2 == .Ok && h == a)
	testing.expect_value(t, a.pins[0], max(u32))
	a.pins[0], cell.total, r.c.total_pins = 1, 1, 1 // restore before cleanup
	testing.expect(t, release_slot(&r.c, a, 0))
	rig_close(t, &r)
}

@(test)
modes_are_not_conflated :: proc(t: ^testing.T) {
	s: Rig
	f: Rig
	testing.expect_value(t, rig_open(&s, 2, 200, SLOTS), Status.Ok)
	testing.expect_value(t, rig_open(&f, 2, 200, FRAME), Status.Ok)
	_, st := acquire_frame(&s.c, 1, K("a"))
	testing.expect_value(t, st, Status.State)
	_, st = acquire_slot(&f.c, K("a"), 0)
	testing.expect_value(t, st, Status.State)
	id, st2 := begin_frame(&s.c)
	testing.expect(t, id == 0 && st2 == .State)
	unready: Cache
	_, st = acquire_slot(&unready, K("a"), 0)
	testing.expect_value(t, st, Status.Invalid)
	_, st = acquire_slot(nil, K("a"), 0)
	testing.expect_value(t, st, Status.Invalid)
	rig_close(t, &s)
	rig_close(t, &f)
}

// ---- single frame ----------------------------------------------------------------------------------

@(test)
frame_lifecycle_edges_and_rejections :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 4, 400, FRAME), Status.Ok)
	c := &r.c
	testing.expect_value(t, phase(c), Phase.Idle)
	// Idle accepts only begin.
	expect_state(t, abort_frame(c, 1), seal_frame(c, 1), discard_frame(c, 1), submit_frame(c, 1), complete_frame(c, 1))
	_, st := acquire_frame(c, 1, K("a"))
	testing.expect_value(t, st, Status.State)
	id, st1 := begin_frame(c)
	testing.expect(t, id == 1 && st1 == .Ok)
	testing.expect_value(t, phase(c), Phase.Preparing)
	testing.expect_value(t, active_frame(c), Frame_Id(1))
	id2, st2 := begin_frame(c)
	testing.expect(t, id2 == 0 && st2 == .State, "overlapping begin")
	_, st = acquire_frame(c, 0, K("a"))
	testing.expect_value(t, st, Status.State)
	_, st = acquire_frame(c, 2, K("a"))
	testing.expect_value(t, st, Status.State)
	bad := K("a", 0)
	_, st = acquire_frame(c, 1, bad)
	testing.expect_value(t, st, Status.Invalid)
	a, sta := acquire_frame(c, 1, K("a"))
	b, _ := acquire_frame(c, 1, K("b"))
	testing.expect_value(t, sta, Status.Ok)
	testing.expect(t, a.pins == nil && is_protected(c, a) && is_protected(c, b))
	expect_state(t, submit_frame(c, 1), discard_frame(c, 1), complete_frame(c, 1), seal_frame(c, 2), abort_frame(c, 0))
	audit(t, c)
	testing.expect_value(t, seal_frame(c, 1), Status.Ok)
	testing.expect_value(t, phase(c), Phase.Pending)
	_, st = acquire_frame(c, 1, K("c"))
	testing.expect_value(t, st, Status.State)
	expect_state(t, abort_frame(c, 1), seal_frame(c, 1), complete_frame(c, 1))
	testing.expect(t, !destroy(c), "pending frame refuses close")
	testing.expect_value(t, discard_frame(c, 1), Status.Ok)
	testing.expect_value(t, phase(c), Phase.Idle)
	testing.expect(t, !is_protected(c, a), "nothing is protected between frames")
	audit(t, c)
	// Second frame: submit and complete.
	id, _ = begin_frame(c)
	testing.expect_value(t, id, Frame_Id(2))
	_, st = acquire_frame(c, 1, K("a"))
	testing.expect_value(t, st, Status.State) // an old id is not the active id
	testing.expect_value(t, seal_frame(c, 2), Status.Ok)
	testing.expect_value(t, submit_frame(c, 2), Status.Ok)
	testing.expect_value(t, phase(c), Phase.Inflight)
	expect_state(t, discard_frame(c, 2), abort_frame(c, 2), seal_frame(c, 2), submit_frame(c, 2))
	_, st = begin_frame(c)
	testing.expect_value(t, st, Status.State)
	testing.expect(t, !destroy(c), "inflight frame refuses close")
	testing.expect_value(t, complete_frame(c, 2), Status.Ok)
	testing.expect_value(t, phase(c), Phase.Idle)
	testing.expect_value(t, active_frame(c), Frame_Id(0))
	// Third: abort after preparation.
	id, _ = begin_frame(c)
	testing.expect_value(t, id, Frame_Id(3))
	testing.expect_value(t, abort_frame(c, 3), Status.Ok)
	rig_close(t, &r)
}

@(test)
frame_protection_is_the_marker_suffix :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 3, 300, FRAME), Status.Ok)
	c := &r.c
	id, _ := begin_frame(c)
	ents: [3]^Entry
	for n, i in ([3]string{"a", "b", "c"}) {
		ents[i], _ = acquire_frame(c, id, K(n))
	}
	// Everything is protected: a fourth key cannot be admitted, and abort restores the cache.
	before := take(c)
	e, st := acquire_frame(c, id, K("d"))
	testing.expect(t, e == nil && st == .Busy)
	after := take(c)
	after.stats.make_attempts, after.stats.make_successes = before.stats.make_attempts, before.stats.make_successes
	expect_same(t, before, after)
	testing.expect_value(t, abort_frame(c, id), Status.Ok)
	// Recency survives the frame: a is still the oldest.
	order: [3]^Entry
	n, ok := ordered_entries(c, order[:])
	testing.expect(t, ok && n == 3 && order == ents)
	short: [2]^Entry
	_, ok = ordered_entries(c, short[:])
	testing.expect(t, !ok && short[0] == nil && short[1] == nil)
	// Next frame: hit a (moves after the marker), then admit d: the oldest unprotected, b, goes.
	id, _ = begin_frame(c)
	a, _ := acquire_frame(c, id, K("a"))
	testing.expect(t, a == ents[0])
	d, std := acquire_frame(c, id, K("d"))
	testing.expect_value(t, std, Status.Ok)
	testing.expect_value(t, stats(c).evictions, u64(1))
	testing.expect(t, !is_protected(c, ents[2]) && is_protected(c, a) && is_protected(c, d))
	audit(t, c)
	testing.expect_value(t, seal_frame(c, id), Status.Ok)
	testing.expect_value(t, submit_frame(c, id), Status.Ok)
	testing.expect_value(t, complete_frame(c, id), Status.Ok)
	n, ok = ordered_entries(c, order[:])
	testing.expect(t, ok && n == 3 && order[0] == ents[2] && order[1] == a && order[2] == d)
	rig_close(t, &r)
}

@(test)
frame_ids_are_monotone_and_refuse_to_wrap :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 2, 200, FRAME), Status.Ok)
	c := &r.c
	c.last_id = max(Frame_Id) - 2
	id, st := begin_frame(c)
	testing.expect(t, id == max(Frame_Id) - 1 && st == .Ok)
	testing.expect_value(t, abort_frame(c, id), Status.Ok)
	id, st = begin_frame(c)
	testing.expect(t, id == max(Frame_Id) && st == .Ok)
	testing.expect_value(t, seal_frame(c, id), Status.Ok)
	testing.expect_value(t, submit_frame(c, id), Status.Ok)
	testing.expect_value(t, complete_frame(c, id), Status.Ok)
	before := take(c)
	id, st = begin_frame(c)
	testing.expect(t, id == 0 && st == .Exhausted)
	expect_same(t, before, take(c))
	rig_close(t, &r)
}

// ---- close and ownership ---------------------------------------------------------------------------

@(test)
destroy_is_strict_ordered_and_idempotent :: proc(t: ^testing.T) {
	testing.expect(t, destroy(nil))
	zero: Cache
	testing.expect(t, destroy(&zero))
	r: Rig
	testing.expect_value(t, rig_open(&r, 4, 400, SLOTS), Status.Ok)
	ents: [3]^Entry
	for n, i in ([3]string{"a", "b", "c"}) {
		ents[i], _ = acquire_slot(&r.c, K(n), 0)
		testing.expect(t, release_slot(&r.c, ents[i], 0))
	}
	h, _ := acquire_slot(&r.c, K("a"), 1)
	before := take(&r.c)
	testing.expect(t, !destroy(&r.c))
	expect_same(t, before, take(&r.c))
	testing.expect_value(t, r.f.destroyed, 0)
	testing.expect(t, release_slot(&r.c, h, 1))
	handles := [3]int{ents[0].sprite.left, ents[1].sprite.left, ents[2].sprite.left}
	testing.expect(t, destroy(&r.c)) // oldest first: b, c, then the refreshed a
	testing.expect_value(t, r.f.order[0], handles[1])
	testing.expect_value(t, r.f.order[1], handles[2])
	testing.expect_value(t, r.f.order[2], handles[0])
	testing.expect_value(t, r.f.made, r.f.destroyed)
	testing.expect(t, destroy(&r.c))
	testing.expect_value(t, stats(&r.c), Stats{})
	testing.expect_value(t, phase(&r.c), Phase.Idle)
	ok, _ := verify_invariants(&r.c)
	testing.expect(t, !ok)
	// A destroyed Cache can be initialized again.
	testing.expect_value(t, init(&r.c, fake_backend(&r.f), Limits{2, 200}, FRAME, probe_allocator(&r.p)), Status.Ok)
	rig_close(t, &r)
}

@(test)
a_live_cache_may_move_once_by_value :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 4, 400, SLOTS), Status.Ok)
	a, _ := acquire_slot(&r.c, K("a"), 0)
	moved := r.c
	r.c = {} // abandon the source copy
	audit(t, &moved)
	h, st := acquire_slot(&moved, K("a"), 1)
	testing.expect(t, st == .Ok && h == a)
	testing.expect(t, release_slot(&moved, a, 0) && release_slot(&moved, a, 1))
	e, _ := acquire_slot(&moved, K("b"), 0)
	testing.expect(t, release_slot(&moved, e, 0))
	testing.expect(t, destroy(&moved))
	testing.expect_value(t, r.f.made, r.f.destroyed)
	testing.expect_value(t, r.f.bad, 0)
}

// ---- warm hits ---------------------------------------------------------------------------------------

@(test)
warm_hits_allocate_nothing_make_nothing_and_probe_few_buckets :: proc(t: ^testing.T) {
	N :: 4096
	r: Rig
	testing.expect_value(t, rig_open(&r, N, 1 << 30, SLOTS), Status.Ok)
	names: [N]string
	defer for s in names {
		delete(s)
	}
	for i in 0 ..< N {
		names[i] = fmt.aprintf("行 %d: label %d / 日本語 line", i, i * 7919)
	}
	ents: [N]^Entry
	for i in 0 ..< N {
		e, st := acquire_slot(&r.c, K(names[i], 13, 2, 2), 0)
		if !testing.expect_value(t, st, Status.Ok) {
			return
		}
		ents[i] = e
		testing.expect(t, release_slot(&r.c, e, 0))
	}
	audit(t, &r.c)
	// Mean chain position of a hit, independently of the lookup path.
	total := 0
	for i in 0 ..< N {
		pos := 1
		for j := r.c.buckets[bucket_of(&r.c, hash_of(&r.c, K(names[i], 13, 2, 2)))]; j != -1; j = r.c.cells[j].bnext {
			if &r.c.cells[j].entry == ents[i] {
				break
			}
			pos += 1
		}
		total += pos
	}
	testing.expectf(t, total < 8 * N, "mean probes %v", f64(total) / f64(N))
	r.p.refuse = true
	makes, attempts := r.f.makes, r.p.attempts
	for pass in 0 ..< 4 {
		for i in 0 ..< N {
			idx := (i * 7 + pass * 13) % N
			e, st := acquire_slot(&r.c, K(names[idx], 13, 2, 2), pass & 1)
			if st != .Ok || e != ents[idx] {
				testing.expect(t, false, "a warm lookup missed")
				return
			}
			if !release_slot(&r.c, e, pass & 1) {
				testing.expect(t, false, "release failed")
				return
			}
		}
	}
	testing.expect_value(t, r.f.makes, makes)
	testing.expect_value(t, r.p.attempts, attempts)
	testing.expect_value(t, r.p.failed, 0)
	testing.expect_value(t, stats(&r.c).hits, u64(4 * N))
	r.p.refuse = false
	rig_close(t, &r)
}

@(test)
frame_boundaries_do_not_touch_residents :: proc(t: ^testing.T) {
	N :: 512
	r: Rig
	testing.expect_value(t, rig_open(&r, N, 1 << 30, FRAME), Status.Ok)
	id, _ := begin_frame(&r.c)
	for i in 0 ..< N {
		_, st := acquire_frame(&r.c, id, K(fmt.tprintf("k%d", i)))
		testing.expect_value(t, st, Status.Ok)
	}
	testing.expect_value(t, seal_frame(&r.c, id), Status.Ok)
	testing.expect_value(t, submit_frame(&r.c, id), Status.Ok)
	testing.expect_value(t, complete_frame(&r.c, id), Status.Ok)
	r.p.refuse = true
	attempts := r.p.attempts
	for _ in 0 ..< 3 {
		fid, fst := begin_frame(&r.c)
		testing.expect_value(t, fst, Status.Ok)
		testing.expect_value(t, abort_frame(&r.c, fid), Status.Ok)
	}
	testing.expect_value(t, r.p.attempts, attempts)
	r.p.refuse = false
	free_all(context.temp_allocator)
	rig_close(t, &r)
}

// ---- arithmetic against an independent wide reference ---------------------------------------------

ref_fits :: proc(count, capacity, retained, limit, charge: int) -> bool {
	if count < 0 || capacity <= 0 || limit <= 0 || retained < 0 || charge < 0 {
		return false
	}
	return count < capacity && retained <= limit && i128(retained) + i128(charge) <= i128(limit)
}

ref_pixels :: proc(width, height, stride, len_: int) -> (int, bool) {
	if width < 0 || height < 0 || stride < 0 || len_ < 0 {
		return 0, false
	}
	if width > 0 && stride == 0 {
		return 0, false
	}
	if stride == 0 || height == 0 {
		return 0, true
	}
	if width == 0 || i128(width) * 4 > i128(max(int)) || i128(stride) < i128(width) * 4 {
		return 0, false
	}
	product := i128(height) * i128(stride)
	if product > i128(max(int)) || product > i128(len_) {
		return 0, false
	}
	return int(product), true
}

@(test)
fits_budget_matches_the_wide_reference :: proc(t: ^testing.T) {
	for count in -1 ..= 4 {
		for capacity in -1 ..= 4 {
			for retained in -1 ..= 6 {
				for limit in -1 ..= 6 {
					for charge in -1 ..= 6 {
						if fits_budget(count, capacity, retained, limit, charge) != ref_fits(count, capacity, retained, limit, charge) {
							testing.expectf(t, false, "fits_budget(%d,%d,%d,%d,%d)", count, capacity, retained, limit, charge)
							return
						}
					}
				}
			}
		}
	}
	M := max(int)
	vectors := [?][5]int{{0, 1, 0, M, M}, {0, 1, 1, M, M}, {0, 1, M, M, 0}, {0, 1, M, M, 1}, {0, 1, M - 1, M, 1}, {0, 1, M - 1, M, 2}, {M, M, 0, 1, 0}, {M - 1, M, 0, 1, 1}, {0, M, 0, M, 0}, {-1, 1, 0, 1, 0}, {0, 1, 0, 1, M}, {0, 1, 0, 1, -M}}
	for v in vectors {
		testing.expectf(t, fits_budget(v[0], v[1], v[2], v[3], v[4]) == ref_fits(v[0], v[1], v[2], v[3], v[4]), "vector %v", v)
	}
}

@(test)
checked_pixel_bytes_matches_the_wide_reference :: proc(t: ^testing.T) {
	for w in -1 ..= 9 {
		for h in -1 ..= 9 {
			for s in -1 ..= 40 {
				for l in -1 ..= 40 {
					a, aok := checked_pixel_bytes(w, h, s, l)
					b, bok := ref_pixels(w, h, s, l)
					if a != b || aok != bok {
						testing.expectf(t, false, "checked_pixel_bytes(%d,%d,%d,%d) = %d,%v want %d,%v", w, h, s, l, a, aok, b, bok)
						return
					}
				}
			}
		}
	}
	M := max(int)
	vectors := [?][4]int{{M / 4, 1, M / 4 * 4, M}, {M / 4 + 1, 1, M, M}, {1, M, 4, M}, {1, M / 4, 4, M}, {1, M / 4 + 1, 4, M}, {1, 2, M, M}, {0, 5, 0, 0}, {0, 0, 7, 0}, {1, 1, 0, 9}, {2, 2, 8, 16}, {2, 2, 8, 15}, {1, 1, 3, 9}}
	for v in vectors {
		a, aok := checked_pixel_bytes(v[0], v[1], v[2], v[3])
		b, bok := ref_pixels(v[0], v[1], v[2], v[3])
		testing.expectf(t, a == b && aok == bok, "vector %v: %d,%v want %d,%v", v, a, aok, b, bok)
	}
}

@(test)
key_hash_is_canonical_and_stable :: proc(t: ^testing.T) {
	neg := f32(0)
	neg = -neg
	a := Key{"x", 10, {0, 1, 1, 1}, {1, 1}, {}}
	b := Key{"x", 10, {neg, 1, 1, 1}, {1, 1}, {}}
	testing.expect_value(t, key_hash(a), key_hash(b))
	testing.expect(t, key_hash(a) != key_hash(Key{"x", 10, {0, 1, 1, 1}, {1, 2}, {}}))
	testing.expect(t, key_hash(a) != key_hash(Key{"y", 10, {0, 1, 1, 1}, {1, 1}, {}}))
	// The length is hashed first, so text moved across the field boundary changes the hash.
	testing.expect(t, key_hash(Key{"", 10, {1, 1, 1, 1}, {1, 1}, {}}) != key_hash(Key{"\x00", 10, {1, 1, 1, 1}, {1, 1}, {}}))
	// The exact algorithm is pinned against an independent implementation by oracle/main.odin.
}
