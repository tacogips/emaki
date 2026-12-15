#+test
package pdf_cache

// Independent differential test of the residency core.
//
// The reference model below was written from design.md alone (sections "Scope and invariant
// review" 1 to 6) using plain arrays and naive scans. It shares no code with core.odin: it does
// not use key_less, union_has_with, apply_change, pick_victim or any core counter. A seeded
// random driver feeds identical operations to the model and to the production core and compares
// every observable after every step.
//
// The model is not the pinned Rust implementation; it is a second reading of the written
// policy. Agreement shows that core.odin matches that reading under bounded random schedules.

import "core:mem"
import "core:slice"
import "core:testing"
import page "../page"

Diff_Rng :: struct {
	s: u64,
}

diff_next :: proc(r: ^Diff_Rng) -> u64 {
	r.s ~= r.s << 13
	r.s ~= r.s >> 7
	r.s ~= r.s << 17
	return r.s
}

diff_below :: proc(r: ^Diff_Rng, n: int) -> int {
	return int(diff_next(r) % u64(n))
}

Ref_Entry :: struct {
	key:     Cache_Key,
	gen:     u64,
	bytes:   u64,
	age:     u64,
	painted: bool,
}

Ref_Cons :: struct {
	id:      u64,
	source:  u64,
	visible: bool,
	demand:  [dynamic]Cache_Key,
}

Ref_Job :: struct {
	key: Cache_Key,
	gen: u64,
}

Ref_Issued :: struct {
	key:       Cache_Key,
	gen:       u64,
	cancelled: bool,
}

Ref_Model :: struct {
	max_entries: int,
	max_bytes:   u64,
	clock:       u64,
	next_id:     u64,
	retired:     int,
	cons:        [dynamic]Ref_Cons,
	entries:     [dynamic]Ref_Entry,
	jobs:        [dynamic]Ref_Job,
	deferred:    [dynamic]Cache_Key,
	drops:       [dynamic]Drop,
	issued:      [dynamic]Ref_Issued,
}

diff_less :: proc(a, b: Cache_Key) -> bool {
	if a.source_id != b.source_id {
		return a.source_id < b.source_id
	}
	if a.page != b.page {
		return a.page < b.page
	}
	if a.width_px != b.width_px {
		return a.width_px < b.width_px
	}
	return a.lod == .Thumbnail && b.lod == .Page
}

ref_has :: proc(keys: []Cache_Key, k: Cache_Key) -> bool {
	for x in keys {
		if x == k {
			return true
		}
	}
	return false
}

ref_in_union :: proc(r: ^Ref_Model, k: Cache_Key) -> bool {
	for &cn in r.cons {
		if cn.visible && ref_has(cn.demand[:], k) {
			return true
		}
	}
	return false
}

ref_entry :: proc(r: ^Ref_Model, k: Cache_Key) -> int {
	for e, i in r.entries {
		if e.key == k {
			return i
		}
	}
	return -1
}

ref_job :: proc(r: ^Ref_Model, k: Cache_Key) -> int {
	for j, i in r.jobs {
		if j.key == k {
			return i
		}
	}
	return -1
}

ref_cons :: proc(r: ^Ref_Model, id: u64) -> int {
	for cn, i in r.cons {
		if cn.id == id {
			return i
		}
	}
	return -1
}

ref_live :: proc(r: ^Ref_Model) -> u64 {
	sum: u64 = 0
	for e in r.entries {
		sum += e.bytes
	}
	return sum
}

ref_register :: proc(r: ^Ref_Model, source: u64) -> u64 {
	r.next_id += 1
	append(&r.cons, Ref_Cons{id = r.next_id, source = source, visible = true})
	return r.next_id
}

// Which residents are demanded right now.
ref_resident_membership :: proc(r: ^Ref_Model) -> []bool {
	out := make([]bool, len(r.entries))
	for e, i in r.entries {
		out[i] = ref_in_union(r, e.key)
	}
	return out
}

ref_any_left :: proc(r: ^Ref_Model, was: []bool) -> bool {
	for e, i in r.entries {
		if was[i] && !ref_in_union(r, e.key) {
			return true
		}
	}
	return false
}

ref_apply_change :: proc(r: ^Ref_Model, resident_left: bool, a, b: []Cache_Key) {
	kept_jobs := make([dynamic]Ref_Job)
	for j in r.jobs {
		if ref_in_union(r, j.key) {
			append(&kept_jobs, j)
		} else {
			for &iss in r.issued {
				if iss.key == j.key && iss.gen == j.gen {
					iss.cancelled = true
				}
			}
		}
	}
	r.jobs = kept_jobs
	kept_def := make([dynamic]Cache_Key)
	for k in r.deferred {
		if ref_in_union(r, k) && !ref_has(a, k) && !ref_has(b, k) {
			append(&kept_def, k)
		}
	}
	r.deferred = kept_def
	if resident_left {
		clear(&r.deferred)
	}
}

ref_set_demand :: proc(r: ^Ref_Model, id: u64, keys: []Cache_Key) {
	idx := ref_cons(r, id)
	if idx < 0 {
		return
	}
	fresh := make([dynamic]Cache_Key)
	for k in keys {
		if k.source_id == r.cons[idx].source && !ref_has(fresh[:], k) {
			append(&fresh, k)
		}
	}
	old := slice.clone(r.cons[idx].demand[:])
	same := len(old) == len(fresh)
	for k in fresh {
		if !ref_has(old, k) {
			same = false
		}
	}
	if same {
		return
	}
	was := ref_resident_membership(r)
	r.cons[idx].demand = fresh
	left := ref_any_left(r, was)
	ref_apply_change(r, left, old, fresh[:])
}

ref_set_visible :: proc(r: ^Ref_Model, id: u64, visible: bool) {
	idx := ref_cons(r, id)
	if idx < 0 || r.cons[idx].visible == visible {
		return
	}
	was := ref_resident_membership(r)
	r.cons[idx].visible = visible
	left := ref_any_left(r, was)
	ref_apply_change(r, left, r.cons[idx].demand[:], nil)
}

ref_start :: proc(r: ^Ref_Model) -> []Ref_Job {
	elig := make([dynamic]Cache_Key)
	for &cn in r.cons {
		if !cn.visible {
			continue
		}
		for k in cn.demand {
			if ref_entry(r, k) >= 0 || ref_job(r, k) >= 0 || ref_has(r.deferred[:], k) || ref_has(elig[:], k) {
				continue
			}
			append(&elig, k)
		}
	}
	slice.sort_by(elig[:], diff_less)
	out := make([dynamic]Ref_Job)
	for k in elig {
		r.clock += 1
		j := Ref_Job {
			key = k,
			gen = r.clock,
		}
		append(&r.jobs, j)
		append(&r.issued, Ref_Issued{key = k, gen = r.clock})
		append(&out, j)
	}
	return out[:]
}

ref_remove :: proc(r: ^Ref_Model, idx: int, reason: Evict_Reason) {
	e := r.entries[idx]
	ordered_remove(&r.entries, idx)
	if e.painted {
		append(&r.drops, Drop{key = e.key, generation = e.gen, reason = reason})
	} else {
		r.retired += 1
	}
}

ref_complete :: proc(r: ^Ref_Model, key: Cache_Key, gen, bytes: u64) -> Admission {
	ji := -1
	for j, i in r.jobs {
		if j.key == key && j.gen == gen {
			ji = i
		}
	}
	if ji < 0 {
		return .Stale
	}
	ordered_remove(&r.jobs, ji)
	if !ref_in_union(r, key) {
		return .Stale
	}
	if bytes > r.max_bytes {
		append(&r.deferred, key)
		return .Refused
	}
	for {
		if len(r.entries) < r.max_entries && bytes <= r.max_bytes - ref_live(r) {
			break
		}
		victim := -1
		vclass := 0
		for e, i in r.entries {
			if e.age >= gen {
				continue
			}
			class := 0
			if ref_in_union(r, e.key) {
				class = 1
				if e.key.lod == .Thumbnail {
					class = 2
				}
			}
			if victim < 0 || class < vclass || (class == vclass && e.age < r.entries[victim].age) {
				victim = i
				vclass = class
			}
		}
		if victim < 0 {
			append(&r.deferred, key)
			return .Refused
		}
		vkey := r.entries[victim].key
		reason := Evict_Reason.Lru
		if vclass > 0 {
			reason = .Demand_Pressure
		}
		ref_remove(r, victim, reason)
		if vclass > 0 {
			append(&r.deferred, vkey)
		}
	}
	append(&r.entries, Ref_Entry{key = key, gen = gen, bytes = bytes, age = gen})
	return .Inserted
}

ref_fail :: proc(r: ^Ref_Model, key: Cache_Key, gen: u64) {
	for j, i in r.jobs {
		if j.key == key && j.gen == gen {
			ordered_remove(&r.jobs, i)
			append(&r.deferred, key)
			return
		}
	}
}

ref_get :: proc(r: ^Ref_Model, key: Cache_Key) -> Lookup {
	r.clock += 1
	if i := ref_entry(r, key); i >= 0 {
		r.entries[i].age = r.clock
		return .Ready
	}
	if ref_job(r, key) >= 0 {
		return .Pending
	}
	if ref_has(r.deferred[:], key) {
		return .Deferred
	}
	return .Missing
}

ref_inspect :: proc(r: ^Ref_Model, key: Cache_Key) -> Observation {
	if i := ref_entry(r, key); i >= 0 {
		e := r.entries[i]
		return Observation{lookup = .Ready, generation = e.gen, age = e.age, bytes = e.bytes, painted = e.painted}
	}
	if j := ref_job(r, key); j >= 0 {
		return Observation{lookup = .Pending, generation = r.jobs[j].gen, age = r.jobs[j].gen}
	}
	if ref_has(r.deferred[:], key) {
		return Observation{lookup = .Deferred}
	}
	return Observation{lookup = .Missing}
}

ref_paint :: proc(r: ^Ref_Model, key: Cache_Key) {
	if i := ref_entry(r, key); i >= 0 {
		r.entries[i].painted = true
	}
}

ref_release :: proc(r: ^Ref_Model, id: u64) {
	idx := ref_cons(r, id)
	if idx < 0 {
		return
	}
	source := r.cons[idx].source
	old := slice.clone(r.cons[idx].demand[:])
	was := ref_resident_membership(r)
	ordered_remove(&r.cons, idx)
	left := ref_any_left(r, was)
	ref_apply_change(r, left, old, nil)
	others := false
	for cn in r.cons {
		if cn.source == source {
			others = true
		}
	}
	if !others {
		i := 0
		for i < len(r.entries) {
			if r.entries[i].key.source_id == source {
				ref_remove(r, i, .Source_Released)
			} else {
				i += 1
			}
		}
	}
	clear(&r.deferred)
}

ref_discard :: proc(r: ^Ref_Model) {
	r.retired += len(r.drops)
	clear(&r.drops)
}

// ---------------------------------------------------------------------------
// Driver

DIFF_STEPS :: 400

Diff_Setup :: struct {
	config: Cache_Config,
	label:  string,
}

@(private = "file")
diff_setups := [?]Diff_Setup {
	{Cache_Config{max_entries = 3, max_bytes = 12}, "3 entries 12 bytes"},
	{Cache_Config{max_entries = 1, max_bytes = 4}, "1 entry 4 bytes"},
	{Cache_Config{max_entries = 5, max_bytes = 0}, "zero byte budget"},
	{Cache_Config{max_entries = 4, max_bytes = 16}, "4 entries 16 bytes"},
	{Cache_Config{max_entries = 2, max_bytes = 100}, "entry bound dominates"},
}

diff_universe :: proc() -> []Cache_Key {
	out := make([dynamic]Cache_Key)
	for src in 1 ..= 3 {
		for pg in 0 ..< 4 {
			for width in ([2]u32{10, 20}) {
				for lod in Lod {
					if src == 3 && pg > 0 {
						continue
					}
					append(&out, Cache_Key{source_id = u64(src), page = u32(pg), lod = lod, width_px = width})
				}
			}
		}
	}
	// A key that no operation ever demands.
	append(&out, Cache_Key{source_id = 1, page = 99, lod = .Page, width_px = 7})
	return out[:]
}

diff_compare :: proc(t: ^testing.T, c: ^Cache_Core, r: ^Ref_Model, universe: []Cache_Key, real: []Job, drain_now, release_like: bool, label: string, seed, step: int, op: string) -> bool {
	ok := true
	// Drops may accumulate between drains so that the closed-window discard sees pending
	// events. Last-release drops arrive in unspecified order, so compare those as a set.
	if drain_now {
		got := make([dynamic]Drop)
		for {
			d, more := pop_drop(c)
			if !more {
				break
			}
			append(&got, d)
		}
		want := slice.clone(r.drops[:])
		clear(&r.drops)
		if release_like {
			slice.sort_by(got[:], proc(x, y: Drop) -> bool {return x.generation < y.generation})
			slice.sort_by(want, proc(x, y: Drop) -> bool {return x.generation < y.generation})
		}
		if !slice.equal(got[:], want) {
			ok = false
			testing.expectf(t, false, "[%s seed %d step %d %s] drops %v != model %v", label, seed, step, op, got[:], want)
		}
	}
	if pending_drop_count(c) != len(r.drops) {
		ok = false
		testing.expectf(t, false, "[%s seed %d step %d %s] pending drops %d != model %d", label, seed, step, op, pending_drop_count(c), len(r.drops))
	}
	if c.clock != r.clock {
		ok = false
		testing.expectf(t, false, "[%s seed %d step %d %s] clock %d != model %d", label, seed, step, op, c.clock, r.clock)
	}
	if live_entries(c) != len(r.entries) || live_bytes(c) != ref_live(r) {
		ok = false
		testing.expectf(t, false, "[%s seed %d step %d %s] residency %d/%d != model %d/%d", label, seed, step, op, live_entries(c), live_bytes(c), len(r.entries), ref_live(r))
	}
	if deferred_count(c) != len(r.deferred) || job_count(c) != len(r.jobs) {
		ok = false
		testing.expectf(t, false, "[%s seed %d step %d %s] deferred/jobs %d/%d != model %d/%d", label, seed, step, op, deferred_count(c), job_count(c), len(r.deferred), len(r.jobs))
	}
	if retired_count(c) != r.retired {
		ok = false
		testing.expectf(t, false, "[%s seed %d step %d %s] retired %d != model %d", label, seed, step, op, retired_count(c), r.retired)
	}
	if consumer_count(c) != len(r.cons) {
		ok = false
		testing.expectf(t, false, "[%s seed %d step %d %s] consumers %d != model %d", label, seed, step, op, consumer_count(c), len(r.cons))
	}
	for k in universe {
		a := inspect(c, k)
		b := ref_inspect(r, k)
		if a != b {
			ok = false
			testing.expectf(t, false, "[%s seed %d step %d %s] inspect %v: %v != model %v", label, seed, step, op, k, a, b)
		}
		if demanded(c, k) != ref_in_union(r, k) {
			ok = false
			testing.expectf(t, false, "[%s seed %d step %d %s] demanded %v differs", label, seed, step, op, k)
		}
	}
	for i in 0 ..< len(real) {
		if page.cancel_token_is_cancelled(real[i].cancel) != r.issued[i].cancelled {
			ok = false
			testing.expectf(t, false, "[%s seed %d step %d %s] cancel flag of job %d differs", label, seed, step, op, i)
		}
	}
	if !check_invariants(t, c) {
		ok = false
	}
	return ok
}

diff_run :: proc(t: ^testing.T, setup: Diff_Setup, seed: int) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	// Model and scratch storage live on the test's temporary arena.
	context.allocator = context.temp_allocator

	rng := Diff_Rng {
		s = u64(seed) * 0x9E3779B97F4A7C15 + 0x1234567,
	}
	universe := diff_universe()
	demand_pool := universe[:len(universe) - 1] // everything but the never-demanded key

	c: Cache_Core
	if !testing.expect_value(t, core_init(&c, setup.config, a), page.Resource_Error.None) {
		return
	}
	r := Ref_Model {
		max_entries = setup.config.max_entries,
		max_bytes   = setup.config.max_bytes,
	}
	sources := [3]u64{1, 1, 2}
	ids: [3]u64
	for s, i in sources {
		got, res := register_consumer(&c, s)
		testing.expect_value(t, res, page.Resource_Error.None)
		ids[i] = ref_register(&r, s)
		testing.expect_value(t, u64(got), ids[i])
	}
	real := make([dynamic]Job)
	batches := make([dynamic][]Job)

	unordered := false
	good := diff_compare(t, &c, &r, universe, real[:], true, false, setup.label, seed, 0, "init")
	for step in 1 ..= DIFF_STEPS {
		if !good {
			break
		}
		slot := diff_below(&rng, 3)
		id := ids[slot]
		if diff_below(&rng, 12) == 0 {
			unknown := [3]u64{0, 99, 1000}
			id = unknown[diff_below(&rng, 3)] // unknown consumer
		}
		op := "?"
		release_like := false
		choice := diff_below(&rng, 100)
		switch {
		case choice < 25:
			op = "set_demand"
			n := diff_below(&rng, 11)
			keys := make([]Cache_Key, n)
			for i in 0 ..< n {
				keys[i] = demand_pool[diff_below(&rng, len(demand_pool))]
			}
			testing.expect_value(t, set_demand(&c, Consumer_Id(id), keys), page.Resource_Error.None)
			ref_set_demand(&r, id, keys)
		case choice < 35:
			op = "set_visible"
			vis := diff_below(&rng, 2) == 0
			set_visible(&c, Consumer_Id(id), vis)
			ref_set_visible(&r, id, vis)
		case choice < 55:
			op = "start"
			batch, res := jobs_to_start(&c)
			testing.expect_value(t, res, page.Resource_Error.None)
			want := ref_start(&r)
			if len(batch) != len(want) {
				good = false
				testing.expectf(t, false, "[%s seed %d step %d] batch %d != model %d", setup.label, seed, step, len(batch), len(want))
			} else {
				for j, i in batch {
					if j.key != want[i].key || j.generation != want[i].gen {
						good = false
						testing.expectf(t, false, "[%s seed %d step %d] job %d is %v/%d, model %v/%d", setup.label, seed, step, i, j.key, j.generation, want[i].key, want[i].gen)
					}
				}
			}
			if len(batch) > 0 {
				append(&batches, batch)
				for j in batch {
					append(&real, j)
				}
			}
			if !good {
				break
			}
		case choice < 75:
			op = "complete"
			if len(real) == 0 {
				continue
			}
			i := diff_below(&rng, len(real))
			gen := real[i].generation
			if diff_below(&rng, 12) == 0 {
				gen += 1000
			}
			bytes := u64(diff_below(&rng, 6))
			if diff_below(&rng, 10) == 0 {
				bytes = 1000
			}
			if diff_below(&rng, 40) == 0 {
				bytes = max(u64)
			}
			adm, res := complete(&c, real[i].key, gen, bytes)
			testing.expect_value(t, res, page.Resource_Error.None)
			want := ref_complete(&r, real[i].key, gen, bytes)
			if adm != want {
				good = false
				testing.expectf(t, false, "[%s seed %d step %d] admission %v != model %v", setup.label, seed, step, adm, want)
			}
		case choice < 80:
			op = "fail"
			if len(real) == 0 {
				continue
			}
			i := diff_below(&rng, len(real))
			gen := real[i].generation
			if diff_below(&rng, 6) == 0 {
				gen += 1
			}
			fail(&c, real[i].key, gen)
			ref_fail(&r, real[i].key, gen)
		case choice < 88:
			op = "get"
			k := universe[diff_below(&rng, len(universe))]
			look, res := get(&c, k)
			testing.expect_value(t, res, page.Resource_Error.None)
			want := ref_get(&r, k)
			if look != want {
				good = false
				testing.expectf(t, false, "[%s seed %d step %d] lookup %v != model %v", setup.label, seed, step, look, want)
			}
		case choice < 93:
			op = "paint"
			k := universe[diff_below(&rng, len(universe))]
			mark_painted(&c, k)
			ref_paint(&r, k)
		case choice < 96:
			op = "release"
			release_like = true
			release_consumer(&c, Consumer_Id(id))
			ref_release(&r, id)
			if id == ids[slot] && diff_below(&rng, 2) == 0 {
				got, res := register_consumer(&c, sources[slot])
				testing.expect_value(t, res, page.Resource_Error.None)
				ids[slot] = ref_register(&r, sources[slot])
				testing.expect_value(t, u64(got), ids[slot])
			}
		case choice < 98:
			op = "maintain"
			maintain(&c) // limits already hold, so this must change nothing
		case:
			op = "discard"
			discard_pending_as_window_closed(&c)
			// The drop queue is drained by the comparison; the model discards the same events.
			ref_discard(&r) // pending events are disposed without delivery on both sides
		}
		if !good {
			break
		}
		unordered ||= release_like
		drain_now := diff_below(&rng, 3) == 0
		good = diff_compare(t, &c, &r, universe, real[:], drain_now, unordered, setup.label, seed, step, op)
		if drain_now {
			unordered = false
		}
	}

	for &b in batches {
		jobs_destroy(&c, &b)
	}
	core_destroy(&c)
}

@(test)
test_core_matches_independent_reference_model :: proc(t: ^testing.T) {
	for setup in diff_setups {
		for seed in 1 ..= 12 {
			diff_run(t, setup, seed)
		}
	}
}

// ---------------------------------------------------------------------------
// Boundary cases that the random driver reaches only rarely.

@(test)
test_unchanged_set_and_visibility_are_pure_noops :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	testing.expect_value(t, core_init(&c, Cache_Config{max_entries = 4, max_bytes = 64}, a), page.Resource_Error.None)
	defer core_destroy(&c)
	id, _ := register_consumer(&c, 1)
	keys := []Cache_Key{key_of(2), key_of(1), key_of(2)} // shuffled, duplicated
	set_demand(&c, id, keys)
	jobs, _ := jobs_to_start(&c)
	defer jobs_destroy(&c, &jobs)
	testing.expect_value(t, len(jobs), 2)
	testing.expect_value(t, jobs[0].key, key_of(1))
	testing.expect_value(t, jobs[1].key, key_of(2))
	clock := c.clock
	// Same set in another order, same visibility: nothing is cancelled and nothing restarts.
	set_demand(&c, id, []Cache_Key{key_of(1), key_of(2)})
	set_visible(&c, id, true)
	testing.expect(t, !page.cancel_token_is_cancelled(jobs[0].cancel))
	testing.expect(t, !page.cancel_token_is_cancelled(jobs[1].cancel))
	again, res := jobs_to_start(&c)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(again), 0)
	testing.expect_value(t, c.clock, clock)
	// Unknown ids change nothing at all.
	set_demand(&c, Consumer_Id(500), []Cache_Key{key_of(9)})
	set_visible(&c, Consumer_Id(500), false)
	release_consumer(&c, Consumer_Id(500))
	testing.expect_value(t, job_count(&c), 2)
	check_invariants(t, &c)
}

@(test)
test_inspect_is_pure_and_get_ticks_on_a_miss :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	testing.expect_value(t, core_init(&c, Cache_Config{max_entries = 2, max_bytes = 8}, a), page.Resource_Error.None)
	defer core_destroy(&c)
	id, _ := register_consumer(&c, 1)
	set_demand(&c, id, []Cache_Key{key_of(1)})
	jobs, _ := jobs_to_start(&c)
	defer jobs_destroy(&c, &jobs)
	adm, _ := complete(&c, jobs[0].key, jobs[0].generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	before := c.clock
	for _ in 0 ..< 5 {
		_ = inspect(&c, key_of(1))
		_ = demanded(&c, key_of(1))
	}
	testing.expect_value(t, c.clock, before)
	look, _ := get(&c, key_of(77)) // miss still ticks
	testing.expect_value(t, look, Lookup.Missing)
	testing.expect_value(t, c.clock, before + 1)
	look, _ = get(&c, key_of(1))
	testing.expect_value(t, look, Lookup.Ready)
	testing.expect_value(t, inspect(&c, key_of(1)).age, before + 2)
	mark_painted(&c, key_of(1))
	testing.expect_value(t, c.clock, before + 2) // paint never ticks
}
