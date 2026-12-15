#+test
package pdf_cache

// Headless transition tests of the residency core. They port crates/emaki-pdf-gpui/tests/
// cache_residency.rs and spike_residency.rs (commit 6937479) and add the cases that the Rust
// suite could not express: exact ages, retained tokens, clock exhaustion, u64 charges, partial
// refusal, memory failure and refusing-allocator teardown.

import "base:intrinsics"
import "core:mem"
import "core:testing"
import page "../page"

@(private = "file")
new_core :: proc(t: ^testing.T, c: ^Cache_Core, config: Cache_Config, a: mem.Allocator) {
	testing.expect_value(t, core_init(c, config, a), page.Resource_Error.None)
}

@(private = "file")
find_in :: proc(jobs: []Job, key: Cache_Key) -> (Job, bool) {
	for j in jobs {
		if j.key == key {
			return j, true
		}
	}
	return {}, false
}

@(test)
test_init_contract :: proc(t: ^testing.T) {
	c: Cache_Core
	testing.expect_value(t, core_init(&c, Cache_Config{max_entries = 0, max_bytes = 4}), page.Resource_Error.Overflow)
	testing.expect_value(t, core_init(&c, Cache_Config{max_entries = -3, max_bytes = 4}), page.Resource_Error.Overflow)
	d := default_config()
	testing.expect_value(t, d.max_entries, 256)
	testing.expect_value(t, d.max_bytes, u64(512 * 1024 * 1024))
	testing.expect_value(t, core_init(&c, Cache_Config{max_entries = 1, max_bytes = 0}), page.Resource_Error.None)
	id, res := register_consumer(&c, 7)
	testing.expect_value(t, id, Consumer_Id(1))
	testing.expect_value(t, res, page.Resource_Error.None)
	id, res = register_consumer(&c, 7)
	testing.expect_value(t, id, Consumer_Id(2))
	core_destroy(&c)
	core_destroy(&c) // idempotent
}

@(test)
test_scroll_bounded_residency_and_one_drop_per_painted_eviction :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, Cache_Config{max_entries = 24, max_bytes = 96}, a)
	defer core_destroy(&c)
	consumer, _ := register_consumer(&c, 1)
	delivered: [dynamic]Drop
	defer delete(delivered)
	inserted := 0
	for i in 0 ..< 978 {
		start := u32(i) if i <= 488 else u32(488 - (i - 489))
		testing.expect_value(t, set_demand(&c, consumer, keys_range(start, start + 12)), page.Resource_Error.None)
		jobs, res := jobs_to_start(&c)
		testing.expect_value(t, res, page.Resource_Error.None)
		for j in jobs {
			adm, cres := complete(&c, j.key, j.generation, 4)
			testing.expect_value(t, cres, page.Resource_Error.None)
			if adm == .Inserted {
				inserted += 1
				mark_painted(&c, j.key)
				drain(&c, &delivered)
			}
		}
		jobs_destroy(&c, &jobs)
		maintain(&c)
		drain(&c, &delivered)
		if !check_invariants(t, &c) {
			return
		}
		if !testing.expect(t, live_entries(&c) <= 24 && live_bytes(&c) <= 96) {
			return
		}
		if !testing.expect_value(t, inserted - len(delivered), live_entries(&c)) {
			return
		}
		free_all(context.temp_allocator)
	}
	release_consumer(&c, consumer)
	drain(&c, &delivered)
	testing.expect_value(t, inserted, len(delivered))
	seen := make(map[u64]int)
	defer delete(seen)
	lru := false
	for d in delivered {
		seen[d.generation] += 1
		lru = lru || d.reason == .Lru
	}
	testing.expect_value(t, len(seen), inserted)
	for _, n in seen {
		testing.expect_value(t, n, 1)
	}
	testing.expect(t, lru)
	testing.expect_value(t, live_entries(&c), 0)
	testing.expect_value(t, live_bytes(&c), u64(0))
}

@(test)
test_zoom_spike_records_bounded_residency :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	// 24 slots of 8 x 8 x 4 bytes.
	new_core(t, &c, Cache_Config{max_entries = 24, max_bytes = 24 * 256}, a)
	defer core_destroy(&c)
	consumer, _ := register_consumer(&c, 1)
	delivered: [dynamic]Drop
	defer delete(delivered)
	samples := 0
	max_bytes_seen: u64 = 0
	max_painted := 0
	saw_in_flight := false
	inserted_order: [dynamic]u64
	defer delete(inserted_order)

	sample :: proc(c: ^Cache_Core, samples: ^int, max_bytes_seen: ^u64, max_painted: ^int, in_flight: ^bool) {
		samples^ += 1
		max_bytes_seen^ = max(max_bytes_seen^, live_bytes(c))
		painted := 0
		for e in c.entries {
			if e.painted {
				painted += 1
			}
		}
		max_painted^ = max(max_painted^, painted)
		if job_count(c) > 0 {
			in_flight^ = true
		}
	}

	visit :: proc(t: ^testing.T, c: ^Cache_Core, consumer: Consumer_Id, key: Cache_Key, delivered: ^[dynamic]Drop, order: ^[dynamic]u64, samples: ^int, mb: ^u64, mp: ^int, fl: ^bool) {
		testing.expect_value(t, set_demand(c, consumer, []Cache_Key{key}), page.Resource_Error.None)
		jobs, res := jobs_to_start(c)
		testing.expect_value(t, res, page.Resource_Error.None)
		defer jobs_destroy(c, &jobs)
		if len(jobs) == 1 {
			sample(c, samples, mb, mp, fl)
			adm, _ := complete(c, jobs[0].key, jobs[0].generation, 256)
			testing.expect_value(t, adm, Admission.Inserted)
			append(order, jobs[0].generation)
			mark_painted(c, key)
			drain(c, delivered)
		} else {
			_, _ = get(c, key)
		}
		sample(c, samples, mb, mp, fl)
	}

	for pg in 0 ..< u32(120) {
		visit(t, &c, consumer, key_of(pg, 1, .Thumbnail, 64), &delivered, &inserted_order, &samples, &max_bytes_seen, &max_painted, &saw_in_flight)
	}
	for pg in 100 ..< u32(120) {
		visit(t, &c, consumer, key_of(pg, 1, .Thumbnail, 96), &delivered, &inserted_order, &samples, &max_bytes_seen, &max_painted, &saw_in_flight)
	}
	release_consumer(&c, consumer)
	drain(&c, &delivered)
	sample(&c, &samples, &max_bytes_seen, &max_painted, &saw_in_flight)
	testing.expect_value(t, samples, 281)
	testing.expect(t, max_bytes_seen <= 6144)
	testing.expect(t, max_painted <= 24)
	testing.expect(t, saw_in_flight)
	testing.expect_value(t, len(delivered), 140)
	// Delivered in eviction order, which is insertion order here: no hits reorder anything.
	for d, i in delivered {
		testing.expect_value(t, d.generation, inserted_order[i])
	}
	testing.expect_value(t, live_bytes(&c), u64(0))
	testing.expect_value(t, job_count(&c), 0)
	testing.expect_value(t, live_entries(&c), 0)
}

@(test)
test_shared_source_release_and_closed_window :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	k := key_of(1)
	set_demand(&c, ca, []Cache_Key{k})
	set_demand(&c, cb, []Cache_Key{k})
	jobs, _ := jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 1)
	gen := jobs[0].generation
	jobs_destroy(&c, &jobs)
	adm, _ := complete(&c, k, gen, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	mark_painted(&c, k)
	mark_painted(&c, k) // repeated paints queue one event
	delivered: [dynamic]Drop
	defer delete(delivered)
	release_consumer(&c, ca)
	drain(&c, &delivered)
	look, _ := get(&c, k)
	testing.expect_value(t, look, Lookup.Ready)
	testing.expect_value(t, len(delivered), 0)
	release_consumer(&c, cb)
	testing.expect_value(t, pending_drop_count(&c), 1)
	drain(&c, &delivered)
	testing.expect_value(t, len(delivered), 1)
	testing.expect_value(t, delivered[0].generation, gen)
	testing.expect_value(t, delivered[0].reason, Evict_Reason.Source_Released)
	testing.expect_value(t, live_entries(&c), 0)
	_, more := pop_drop(&c)
	testing.expect(t, !more) // double drain

	// Closed window: pending events are disposed without delivery.
	cc, _ := register_consumer(&c, 1)
	set_demand(&c, cc, []Cache_Key{k})
	jobs, _ = jobs_to_start(&c)
	gen2 := jobs[0].generation
	jobs_destroy(&c, &jobs)
	adm, _ = complete(&c, k, gen2, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	mark_painted(&c, k)
	release_consumer(&c, cc)
	testing.expect_value(t, pending_drop_count(&c), 1)
	discard_pending_as_window_closed(&c)
	testing.expect_value(t, pending_drop_count(&c), 0)
	_, more = pop_drop(&c)
	testing.expect(t, !more)
	// The payload owner still learns that the image is gone.
	g, ok := pop_retired(&c)
	testing.expect(t, ok)
	testing.expect_value(t, g, gen2)

	// An unpainted image is removed without an event, but is retired.
	cd, _ := register_consumer(&c, 1)
	set_demand(&c, cd, []Cache_Key{k})
	jobs, _ = jobs_to_start(&c)
	gen3 := jobs[0].generation
	jobs_destroy(&c, &jobs)
	adm, _ = complete(&c, k, gen3, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	release_consumer(&c, cd)
	testing.expect_value(t, pending_drop_count(&c), 0)
	g, ok = pop_retired(&c)
	testing.expect(t, ok)
	testing.expect_value(t, g, gen3)
	check_invariants(t, &c)
}

@(test)
test_hidden_consumer_still_counts_for_source_release :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	k := key_of(3)
	set_demand(&c, ca, []Cache_Key{k})
	jobs, _ := jobs_to_start(&c)
	gen := jobs[0].generation
	jobs_destroy(&c, &jobs)
	complete(&c, k, gen, 4)
	mark_painted(&c, k)
	set_visible(&c, cb, false)
	release_consumer(&c, ca)
	testing.expect_value(t, live_entries(&c), 1) // the hidden consumer keeps the source
	testing.expect_value(t, pending_drop_count(&c), 0)
	release_consumer(&c, ca) // repeated release is a no-op
	release_consumer(&c, Consumer_Id(99)) // unknown
	set_demand(&c, Consumer_Id(99), []Cache_Key{k}) // unknown
	set_visible(&c, Consumer_Id(99), false)
	testing.expect_value(t, live_entries(&c), 1)
	release_consumer(&c, cb)
	d, ok := pop_drop(&c)
	testing.expect(t, ok)
	testing.expect_value(t, d.reason, Evict_Reason.Source_Released)
	testing.expect_value(t, live_entries(&c), 0)
}

@(test)
test_offscreen_withdraws_only_its_union_demand :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	k, j := key_of(1), key_of(2)
	set_demand(&c, ca, []Cache_Key{k, j})
	set_demand(&c, cb, []Cache_Key{k})
	jobs, _ := jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 2)
	kj, _ := find_in(jobs, k)
	jj, _ := find_in(jobs, j)
	set_visible(&c, ca, false)
	testing.expect(t, !page.cancel_token_is_cancelled(kj.cancel))
	testing.expect(t, page.cancel_token_is_cancelled(jj.cancel))
	testing.expect_value(t, inspect(&c, j).lookup, Lookup.Missing)
	adm, _ := complete(&c, k, kj.generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	adm, _ = complete(&c, j, jj.generation, 4)
	testing.expect_value(t, adm, Admission.Stale)
	jobs_destroy(&c, &jobs)
	look, _ := get(&c, k)
	testing.expect_value(t, look, Lookup.Ready)
	set_visible(&c, ca, true)
	set_demand(&c, ca, []Cache_Key{k, j})
	jobs, _ = jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 1)
	testing.expect_value(t, jobs[0].key, j)
	jobs_destroy(&c, &jobs)
}

@(test)
test_entry_and_byte_pressure_defer_without_retry_loop :: proc(t: ^testing.T) {
	configs := [2]Cache_Config{{256, 4096}, {300, 1024}}
	for config in configs {
		tr: mem.Tracking_Allocator
		a := begin_track(&tr)
		c: Cache_Core
		new_core(t, &c, config, a)
		cons, _ := register_consumer(&c, 1)
		demand := keys_range(0, 257)
		set_demand(&c, cons, demand)
		delivered: [dynamic]Drop
		jobs, _ := jobs_to_start(&c)
		testing.expect_value(t, len(jobs), 257)
		for j in jobs {
			adm, _ := complete(&c, j.key, j.generation, 4)
			testing.expect_value(t, adm, Admission.Inserted)
			mark_painted(&c, j.key)
			drain(&c, &delivered)
		}
		jobs_destroy(&c, &jobs)
		testing.expect_value(t, live_entries(&c), 256)
		testing.expect_value(t, live_bytes(&c), u64(1024))
		testing.expect_value(t, deferred_count(&c), 1)
		testing.expect_value(t, inspect(&c, key_of(0)).lookup, Lookup.Deferred)
		testing.expect_value(t, len(delivered), 1)
		testing.expect_value(t, delivered[0].reason, Evict_Reason.Demand_Pressure)
		testing.expect_value(t, delivered[0].key, key_of(0))
		for _ in 0 ..< 10 {
			set_demand(&c, cons, demand)
			jobs, _ = jobs_to_start(&c)
			testing.expect_value(t, len(jobs), 0)
			jobs_destroy(&c, &jobs)
		}
		check_invariants(t, &c)
		delete(delivered)
		core_destroy(&c)
		end_track(t, &tr)
	}
}

@(test)
test_retry_when_other_consumer_withdraws_and_stale_jobs_are_discarded :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, Cache_Config{max_entries = 1, max_bytes = 4}, a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	ka, kb := key_of(1), key_of(2)
	set_demand(&c, ca, []Cache_Key{ka})
	jobs, _ := jobs_to_start(&c)
	first_gen := jobs[0].generation
	jobs_destroy(&c, &jobs)
	adm, _ := complete(&c, ka, first_gen, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	mark_painted(&c, ka)
	set_demand(&c, cb, []Cache_Key{kb})
	jobs, _ = jobs_to_start(&c)
	b_gen := jobs[0].generation
	jobs_destroy(&c, &jobs)
	// A request made since the job began is newer than B, so B is refused.
	look, _ := get(&c, ka)
	testing.expect_value(t, look, Lookup.Ready)
	adm, _ = complete(&c, kb, b_gen, 4)
	testing.expect_value(t, adm, Admission.Refused)
	testing.expect_value(t, inspect(&c, kb).lookup, Lookup.Deferred)
	set_visible(&c, ca, false)
	jobs, _ = jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 1)
	retry_gen := jobs[0].generation
	jobs_destroy(&c, &jobs)
	adm, _ = complete(&c, kb, retry_gen, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	delivered: [dynamic]Drop
	defer delete(delivered)
	drain(&c, &delivered)
	testing.expect_value(t, len(delivered), 1)
	testing.expect_value(t, delivered[0].generation, first_gen)
	testing.expect_value(t, delivered[0].reason, Evict_Reason.Lru)
	for _ in 0 ..< 10 {
		jobs, _ = jobs_to_start(&c)
		testing.expect_value(t, len(jobs), 0)
		jobs_destroy(&c, &jobs)
	}
	adm, _ = complete(&c, kb, retry_gen, 4)
	testing.expect_value(t, adm, Admission.Stale)
	check_invariants(t, &c)
}

@(test)
test_refuses_oversized_item_and_stale_generation :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, Cache_Config{max_entries = 1, max_bytes = 3}, a)
	defer core_destroy(&c)
	cons, _ := register_consumer(&c, 1)
	k := key_of(1)
	set_demand(&c, cons, []Cache_Key{k})
	jobs, _ := jobs_to_start(&c)
	cancel := page.cancel_token_retain(jobs[0].cancel)
	gen := jobs[0].generation
	jobs_destroy(&c, &jobs)
	set_demand(&c, cons, nil)
	testing.expect(t, page.cancel_token_is_cancelled(cancel))
	page.cancel_token_release(&cancel)
	adm, _ := complete(&c, k, gen, 4)
	testing.expect_value(t, adm, Admission.Stale)
	set_demand(&c, cons, []Cache_Key{k})
	jobs, _ = jobs_to_start(&c)
	gen = jobs[0].generation
	jobs_destroy(&c, &jobs)
	adm, _ = complete(&c, k, gen, 4) // 4 into 3
	testing.expect_value(t, adm, Admission.Refused)
	testing.expect_value(t, live_entries(&c), 0)
	testing.expect_value(t, live_bytes(&c), u64(0))
	testing.expect_value(t, deferred_count(&c), 1)
}

@(test)
test_exact_ages_lookup_priority_and_paint :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	cons, _ := register_consumer(&c, 1)
	k := key_of(1)
	set_demand(&c, cons, []Cache_Key{k})
	testing.expect_value(t, inspect(&c, k), Observation{lookup = .Missing})
	jobs, _ := jobs_to_start(&c)
	testing.expect_value(t, jobs[0].generation, u64(1))
	jobs_destroy(&c, &jobs)
	testing.expect_value(t, c.clock, u64(1))
	testing.expect_value(t, inspect(&c, k), Observation{lookup = .Pending, generation = 1, age = 1})
	look, _ := get(&c, k)
	testing.expect_value(t, look, Lookup.Pending)
	testing.expect_value(t, c.clock, u64(2)) // a miss ticks
	adm, _ := complete(&c, k, 1, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	testing.expect_value(t, c.clock, u64(2)) // admission does not tick
	testing.expect_value(t, inspect(&c, k), Observation{lookup = .Ready, generation = 1, age = 1, bytes = 4, painted = false})
	look, _ = get(&c, k)
	testing.expect_value(t, look, Lookup.Ready)
	testing.expect_value(t, inspect(&c, k).age, u64(3)) // a hit updates age only
	testing.expect_value(t, inspect(&c, k).generation, u64(1))
	mark_painted(&c, k)
	testing.expect_value(t, c.clock, u64(3)) // paint does not tick
	testing.expect(t, inspect(&c, k).painted)
	testing.expect_value(t, c.clock, u64(3)) // inspection does not tick
	look, _ = get(&c, key_of(77))
	testing.expect_value(t, look, Lookup.Missing)
	testing.expect_value(t, c.clock, u64(4))
}

@(test)
test_jobs_sorted_deduplicated_and_source_filtered :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	cons, _ := register_consumer(&c, 1)
	other, _ := register_consumer(&c, 2)
	keys := []Cache_Key {
		key_of(5, 1, .Page, 100),
		key_of(5, 1, .Thumbnail, 100),
		key_of(5, 2, .Thumbnail, 100), // wrong source: filtered
		key_of(5, 1, .Thumbnail, 50),
		key_of(2, 1, .Page, 200),
		key_of(5, 1, .Page, 100), // duplicate
		key_of(2, 1, .Page, 200), // duplicate
	}
	set_demand(&c, cons, keys)
	set_demand(&c, other, []Cache_Key{key_of(1, 2, .Page, 10)})
	jobs, _ := jobs_to_start(&c)
	defer jobs_destroy(&c, &jobs)
	// Ascending (source, page, width, Thumbnail before Page): source 1 before source 2.
	expected := [5]Cache_Key {
		key_of(2, 1, .Page, 200),
		key_of(5, 1, .Thumbnail, 50),
		key_of(5, 1, .Thumbnail, 100),
		key_of(5, 1, .Page, 100),
		key_of(1, 2, .Page, 10),
	}
	testing.expect_value(t, len(jobs), 5)
	for j, i in jobs {
		testing.expect_value(t, j.key, expected[i])
		testing.expect_value(t, j.generation, u64(i + 1))
	}
	// Unchanged sets are no-ops and start nothing.
	set_demand(&c, cons, keys)
	more, _ := jobs_to_start(&c)
	testing.expect_value(t, len(more), 0)
	jobs_destroy(&c, &more)
	testing.expect(t, demanded(&c, key_of(2, 1, .Page, 200)))
	testing.expect(t, !demanded(&c, key_of(5, 2, .Thumbnail, 100)))
}

@(test)
test_mixed_lod_priority_and_multiple_victims :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, Cache_Config{max_entries = 3, max_bytes = 1000}, a)
	defer core_destroy(&c)
	cons, _ := register_consumer(&c, 1)
	ka := key_of(1, 1, .Thumbnail, 10)
	kb := key_of(2, 1, .Page, 100)
	kc := key_of(3, 1, .Thumbnail, 10)
	kd := key_of(4, 1, .Thumbnail, 10)
	ke := key_of(5, 1, .Thumbnail, 10)
	set_demand(&c, cons, []Cache_Key{ka, kb, kc})
	testing.expect_value(t, run_all(t, &c, 1, true), 3)
	// C leaves the demand: it is the Lru victim although B is older than D's start.
	set_demand(&c, cons, []Cache_Key{ka, kb, kd})
	delivered: [dynamic]Drop
	defer delete(delivered)
	testing.expect_value(t, run_all(t, &c, 1, true), 1)
	drain(&c, &delivered)
	testing.expect_value(t, len(delivered), 1)
	testing.expect_value(t, delivered[0].key, kc)
	testing.expect_value(t, delivered[0].reason, Evict_Reason.Lru)
	// All demanded: the Page image goes before the older Thumbnails.
	set_demand(&c, cons, []Cache_Key{ka, kb, kd, ke})
	testing.expect_value(t, run_all(t, &c, 1, true), 1)
	drain(&c, &delivered)
	testing.expect_value(t, len(delivered), 2)
	testing.expect_value(t, delivered[1].key, kb)
	testing.expect_value(t, delivered[1].reason, Evict_Reason.Demand_Pressure)
	testing.expect_value(t, inspect(&c, kb).lookup, Lookup.Deferred)
	testing.expect_value(t, inspect(&c, ka).lookup, Lookup.Ready)
	check_invariants(t, &c)
}

@(test)
test_partial_refusal_keeps_earlier_evictions_and_exact_fit :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, Cache_Config{max_entries = 10, max_bytes = 8}, a)
	defer core_destroy(&c)
	cons, _ := register_consumer(&c, 1)
	r1, x, r2 := key_of(1), key_of(2), key_of(3)
	set_demand(&c, cons, []Cache_Key{r1, x})
	jobs, _ := jobs_to_start(&c)
	r1_job, _ := find_in(jobs, r1)
	x_job, _ := find_in(jobs, x)
	adm, _ := complete(&c, r1, r1_job.generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	mark_painted(&c, r1)
	set_demand(&c, cons, []Cache_Key{r1, x, r2})
	more, _ := jobs_to_start(&c)
	adm, _ = complete(&c, r2, more[0].generation, 4) // exact fit: 4 + 4 = 8
	testing.expect_value(t, adm, Admission.Inserted)
	testing.expect_value(t, live_bytes(&c), u64(8))
	jobs_destroy(&c, &more)
	// x started before r2, so only r1 is older and evicting it still leaves 4 + 8 > 8.
	adm, _ = complete(&c, x, x_job.generation, 8)
	jobs_destroy(&c, &jobs)
	testing.expect_value(t, adm, Admission.Refused)
	testing.expect_value(t, live_entries(&c), 1)
	testing.expect_value(t, live_bytes(&c), u64(4))
	testing.expect_value(t, inspect(&c, x).lookup, Lookup.Deferred)
	testing.expect_value(t, inspect(&c, r1).lookup, Lookup.Deferred) // demanded victim
	d, ok := pop_drop(&c)
	testing.expect(t, ok)
	testing.expect_value(t, d.reason, Evict_Reason.Demand_Pressure)
	check_invariants(t, &c)
}

@(test)
test_zero_budget_and_max_charges :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	{
		c: Cache_Core
		new_core(t, &c, Cache_Config{max_entries = 4, max_bytes = 0}, a)
		cons, _ := register_consumer(&c, 1)
		set_demand(&c, cons, []Cache_Key{key_of(1), key_of(2)})
		jobs, _ := jobs_to_start(&c)
		adm, _ := complete(&c, jobs[0].key, jobs[0].generation, 4)
		testing.expect_value(t, adm, Admission.Refused)
		adm, _ = complete(&c, jobs[1].key, jobs[1].generation, 0)
		testing.expect_value(t, adm, Admission.Inserted)
		testing.expect_value(t, live_bytes(&c), u64(0))
		jobs_destroy(&c, &jobs)
		check_invariants(t, &c)
		core_destroy(&c)
	}
	{
		c: Cache_Core
		new_core(t, &c, Cache_Config{max_entries = 2, max_bytes = max(u64)}, a)
		cons, _ := register_consumer(&c, 1)
		set_demand(&c, cons, []Cache_Key{key_of(1), key_of(2)})
		jobs, _ := jobs_to_start(&c)
		adm, _ := complete(&c, jobs[0].key, jobs[0].generation, max(u64))
		testing.expect_value(t, adm, Admission.Inserted)
		testing.expect_value(t, live_bytes(&c), max(u64))
		adm, _ = complete(&c, jobs[1].key, jobs[1].generation, 1)
		testing.expect_value(t, adm, Admission.Inserted) // evicts the first, no overflow
		testing.expect_value(t, live_bytes(&c), u64(1))
		jobs_destroy(&c, &jobs)
		check_invariants(t, &c)
		core_destroy(&c)
	}
}

@(test)
test_completion_order_duplicates_and_failures :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	cons, _ := register_consumer(&c, 1)
	k1, k2, k3 := key_of(1), key_of(2), key_of(3)
	set_demand(&c, cons, []Cache_Key{k1, k2})
	jobs, _ := jobs_to_start(&c)
	adm, _ := complete(&c, k2, jobs[1].generation, 4) // reverse order
	testing.expect_value(t, adm, Admission.Inserted)
	adm, _ = complete(&c, k1, jobs[0].generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	adm, _ = complete(&c, k1, jobs[0].generation, 4) // duplicate
	testing.expect_value(t, adm, Admission.Stale)
	adm, _ = complete(&c, k3, 99, 4) // unknown key
	testing.expect_value(t, adm, Admission.Stale)
	jobs_destroy(&c, &jobs)

	set_demand(&c, cons, []Cache_Key{k1, k2, k3})
	jobs, _ = jobs_to_start(&c)
	old_gen := jobs[0].generation
	jobs_destroy(&c, &jobs)
	set_demand(&c, cons, []Cache_Key{k1, k2})
	set_demand(&c, cons, []Cache_Key{k1, k2, k3})
	jobs, _ = jobs_to_start(&c)
	new_gen := jobs[0].generation
	jobs_destroy(&c, &jobs)
	testing.expect(t, new_gen != old_gen)
	fail(&c, k3, old_gen) // stale failure does nothing
	testing.expect_value(t, inspect(&c, k3).lookup, Lookup.Pending)
	adm, _ = complete(&c, k3, old_gen, 4)
	testing.expect_value(t, adm, Admission.Stale)
	fail(&c, k3, new_gen)
	testing.expect_value(t, inspect(&c, k3).lookup, Lookup.Deferred)
	for _ in 0 ..< 5 {
		set_demand(&c, cons, []Cache_Key{k1, k2, k3}) // unchanged: no retry loop
		jobs, _ = jobs_to_start(&c)
		testing.expect_value(t, len(jobs), 0)
		jobs_destroy(&c, &jobs)
	}
	set_demand(&c, cons, []Cache_Key{k1, k2}) // meaningful change clears it
	testing.expect_value(t, deferred_count(&c), 0)
	set_demand(&c, cons, []Cache_Key{k1, k2, k3})
	jobs, _ = jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 1)
	jobs_destroy(&c, &jobs)
	fail(&c, k3, 12345) // wrong generation
	check_invariants(t, &c)
}

@(test)
test_release_clears_deferrals_and_cancels :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 2)
	ka, kb := key_of(1, 1), key_of(1, 2)
	set_demand(&c, ca, []Cache_Key{ka})
	set_demand(&c, cb, []Cache_Key{kb})
	jobs, _ := jobs_to_start(&c)
	fail(&c, ka, jobs[0].generation)
	tok_b := page.cancel_token_retain(jobs[1].cancel)
	jobs_destroy(&c, &jobs)
	testing.expect_value(t, deferred_count(&c), 1)
	release_consumer(&c, ca) // unrelated source, still clears every deferral
	testing.expect_value(t, deferred_count(&c), 0)
	testing.expect(t, !page.cancel_token_is_cancelled(tok_b))
	release_consumer(&c, cb)
	testing.expect(t, page.cancel_token_is_cancelled(tok_b))
	page.cancel_token_release(&tok_b)
	testing.expect_value(t, job_count(&c), 0)
}

@(test)
test_clock_exhaustion_is_rejected_before_mutation :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	cons, _ := register_consumer(&c, 1)
	set_demand(&c, cons, []Cache_Key{key_of(1), key_of(2)})
	c.clock = max(u64) - 1
	jobs, res := jobs_to_start(&c)
	testing.expect_value(t, res, page.Resource_Error.Overflow)
	testing.expect_value(t, len(jobs), 0)
	testing.expect_value(t, job_count(&c), 0)
	testing.expect_value(t, c.clock, max(u64) - 1)
	set_demand(&c, cons, []Cache_Key{key_of(1)})
	jobs, res = jobs_to_start(&c)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, jobs[0].generation, max(u64))
	jobs_destroy(&c, &jobs)
	look, gres := get(&c, key_of(1))
	testing.expect_value(t, gres, page.Resource_Error.Overflow)
	testing.expect_value(t, look, Lookup.Missing)
	testing.expect_value(t, c.clock, max(u64))
	testing.expect_value(t, inspect(&c, key_of(1)).lookup, Lookup.Pending)
}

// ---------------------------------------------------------------------------
// Memory failure

@(private = "file")
sweep_script :: proc(t: ^testing.T, c: ^Cache_Core, alloc: mem.Allocator) {
	if core_init(c, Cache_Config{max_entries = 2, max_bytes = 8}, alloc) != .None {
		return
	}
	cons, r1 := register_consumer(c, 1)
	if r1 != .None {
		return
	}
	check_invariants(t, c)
	keys := []Cache_Key{key_of(1), key_of(2), key_of(3)}
	before := job_count(c)
	if res := set_demand(c, cons, keys); res != .None {
		// Nothing was published.
		testing.expect_value(t, job_count(c), before)
		testing.expect_value(t, len(c.consumers[0].demand), 0)
		check_invariants(t, c)
		return
	}
	jobs, jres := jobs_to_start(c)
	if jres != .None {
		testing.expect_value(t, len(jobs), 0)
		testing.expect_value(t, job_count(c), 0)
		check_invariants(t, c)
		// A later request can still start the same demand.
		return
	}
	for j in jobs {
		adm, cres := complete(c, j.key, j.generation, 4)
		testing.expect_value(t, cres, page.Resource_Error.None)
		if adm == .Inserted {
			mark_painted(c, j.key)
		}
	}
	jobs_destroy(c, &jobs)
	check_invariants(t, c)
	set_visible(c, cons, false)
	maintain(c)
	drain(c, nil)
	release_consumer(c, cons)
	drain(c, nil)
	check_invariants(t, c)
}

@(test)
test_memory_failure_sweep_leaves_no_partial_state :: proc(t: ^testing.T) {
	for n in 1 ..= 200 {
		tr: mem.Tracking_Allocator
		base := begin_track(&tr)
		fa: Fail_Alloc
		alloc := fail_alloc_make(&fa, base)
		arm(&fa, n)
		c: Cache_Core
		sweep_script(t, &c, alloc)
		core_destroy(&c)
		end_track(t, &tr)
		if !did_fail(&fa) {
			testing.expectf(t, n > 6, "sweep ended too early at %d", n)
			return
		}
	}
	testing.expect(t, false, "sweep did not converge")
}

@(test)
test_failed_start_leaves_demand_for_a_later_request :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	alloc := fail_alloc_make(&fa, base)
	c: Cache_Core
	new_core(t, &c, default_config(), alloc)
	defer core_destroy(&c)
	cons, _ := register_consumer(&c, 1)
	set_demand(&c, cons, []Cache_Key{key_of(1), key_of(2)})
	intrinsics.atomic_store(&fa.deny, true)
	jobs, res := jobs_to_start(&c)
	testing.expect(t, res != .None)
	testing.expect_value(t, len(jobs), 0)
	testing.expect_value(t, job_count(&c), 0)
	testing.expect_value(t, c.clock, u64(0))
	intrinsics.atomic_store(&fa.deny, false)
	jobs, res = jobs_to_start(&c)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(jobs), 2)
	jobs_destroy(&c, &jobs)
}

@(test)
test_transitions_work_under_a_refusing_allocator :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	alloc := fail_alloc_make(&fa, base)
	c: Cache_Core
	new_core(t, &c, Cache_Config{max_entries = 2, max_bytes = 8}, alloc)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 2)
	set_demand(&c, ca, []Cache_Key{key_of(1), key_of(2), key_of(3)})
	set_demand(&c, cb, []Cache_Key{key_of(1, 2)})
	jobs, _ := jobs_to_start(&c)
	adm, _ := complete(&c, jobs[0].key, jobs[0].generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	mark_painted(&c, jobs[0].key)
	adm, _ = complete(&c, jobs[1].key, jobs[1].generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	// jobs[2] and jobs[3] stay pending.
	intrinsics.atomic_store(&fa.deny, true)
	fail(&c, jobs[2].key, jobs[2].generation)
	look, _ := get(&c, jobs[0].key)
	testing.expect_value(t, look, Lookup.Ready)
	set_visible(&c, ca, false)
	set_visible(&c, ca, true)
	set_demand(&c, ca, nil) // withdrawal needs no storage
	maintain(&c)
	jobs_destroy(&c, &jobs)
	release_consumer(&c, ca)
	drain(&c, nil)
	discard_pending_as_window_closed(&c)
	release_consumer(&c, cb)
	testing.expect_value(t, job_count(&c), 0)
	testing.expect_value(t, live_entries(&c), 0)
	check_invariants(t, &c)
	intrinsics.atomic_store(&fa.deny, false)
}
