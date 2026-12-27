// core.odin: headless residency policy of the PDF bitmap cache.
//
// Port of CacheCore from crates/emaki-pdf-gpui/src/cache.rs (commit 6937479). The core owns
// no pixels and calls no backend: an admitted image is identified by its job generation,
// which is unique within one core lifetime. Callers (the asynchronous wrapper, tests and the
// Quint replay) attach their own payloads to generations.
//
// All state lives in small arrays scanned linearly. Capacities are reserved before any
// transition publishes, so a transition either returns a resource error without mutating or
// cannot fail. Fail, release, cancel, drain and destroy never allocate.
package pdf_cache

import "base:runtime"
import "core:slice"
import page "../page"

Lod :: enum u8 {
	Thumbnail,
	Page,
}

Cache_Key :: struct {
	source_id: u64,
	page:      u32,
	lod:       Lod,
	width_px:  u32,
}

Consumer_Id :: distinct u64

Cache_Config :: struct {
	max_entries: int,
	max_bytes:   u64,
}

Lookup :: enum u8 {
	Ready,
	Pending,
	Deferred,
	Missing,
}

Admission :: enum u8 {
	Inserted,
	Refused,
	Stale,
}

Evict_Reason :: enum u8 {
	Lru,
	Demand_Pressure,
	Source_Released,
	Window_Closed,
}

// One started job. cancel is one retained owner: observe it, then jobs_destroy.
Job :: struct {
	key:        Cache_Key,
	cancel:     page.Cancel_Token,
	generation: u64,
}

Drop :: struct {
	key:        Cache_Key,
	generation: u64,
	reason:     Evict_Reason,
}

// Pure snapshot of one key. Pending reports generation and start age (equal); Ready reports
// every field; unused fields are zero.
Observation :: struct {
	lookup:     Lookup,
	generation: u64,
	age:        u64,
	bytes:      u64,
	painted:    bool,
}

@(private)
Consumer :: struct {
	id:        Consumer_Id,
	source_id: u64,
	visible:   bool,
	demand:    []Cache_Key, // sorted by key_less, unique, all of source_id; owned
}

@(private)
Entry :: struct {
	key:        Cache_Key,
	generation: u64,
	bytes:      u64,
	age:        u64,
	painted:    bool,
}

@(private)
Job_Rec :: struct {
	key:        Cache_Key,
	token:      page.Cancel_Token, // the core's owner
	generation: u64,
}

// Zero value is unusable; call core_init. The address must stay stable only for the caller's
// own references, the core holds no self pointers.
Cache_Core :: struct {
	allocator: runtime.Allocator,
	config:    Cache_Config,
	consumers: [dynamic]Consumer,
	entries:   [dynamic]Entry,
	jobs:      [dynamic]Job_Rec,
	deferred:  [dynamic]Cache_Key,
	drops:     [dynamic]Drop, // painted removals, FIFO
	retired:   [dynamic]u64, // generations of unpainted removals and discarded drops
	next_id:   u64,
	clock:     u64,
	live:      u64,
	ready:     bool,
}

default_config :: proc() -> Cache_Config {
	return Cache_Config{max_entries = 256, max_bytes = 512 * 1024 * 1024}
}

// max_entries must be positive (the Rust constructor asserted); a violation is reported as
// Overflow. Zero max_bytes is allowed. Nothing is allocated.
core_init :: proc(c: ^Cache_Core, config: Cache_Config, allocator := context.allocator) -> page.Resource_Error {
	if config.max_entries <= 0 {
		return .Overflow
	}
	c^ = {}
	c.allocator = allocator
	c.config = config
	// Zero-capacity makes allocate nothing but bind the allocator to each array.
	c.consumers = make([dynamic]Consumer, 0, 0, allocator)
	c.entries = make([dynamic]Entry, 0, 0, allocator)
	c.jobs = make([dynamic]Job_Rec, 0, 0, allocator)
	c.deferred = make([dynamic]Cache_Key, 0, 0, allocator)
	c.drops = make([dynamic]Drop, 0, 0, allocator)
	c.retired = make([dynamic]u64, 0, 0, allocator)
	c.ready = true
	return .None
}

// Releases every owned token and array. Idempotent. Jobs slices must be destroyed first.
core_destroy :: proc(c: ^Cache_Core) {
	if !c.ready {
		return
	}
	for &j in c.jobs {
		page.cancel_token_release(&j.token)
	}
	for &cons in c.consumers {
		delete(cons.demand, c.allocator)
	}
	delete(c.consumers)
	delete(c.entries)
	delete(c.jobs)
	delete(c.deferred)
	delete(c.drops)
	delete(c.retired)
	c^ = {}
}

// ---------------------------------------------------------------------------
// Helpers

@(private)
key_less :: proc(a, b: Cache_Key) -> bool {
	if a.source_id != b.source_id {
		return a.source_id < b.source_id
	}
	if a.page != b.page {
		return a.page < b.page
	}
	if a.width_px != b.width_px {
		return a.width_px < b.width_px
	}
	return u8(a.lod) < u8(b.lod)
}

@(private)
keys_contains :: proc(sorted: []Cache_Key, key: Cache_Key) -> bool {
	lo := 0
	hi := len(sorted)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if sorted[mid] == key {
			return true
		}
		if key_less(sorted[mid], key) {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return false
}

// Union membership with consumer `skip` replaced by (repl, repl_visible); skip < 0 replaces
// nothing.
@(private)
union_has_with :: proc(c: ^Cache_Core, key: Cache_Key, skip: int, repl: []Cache_Key, repl_visible: bool) -> bool {
	for i in 0 ..< len(c.consumers) {
		if i == skip {
			if repl_visible && keys_contains(repl, key) {
				return true
			}
			continue
		}
		cons := &c.consumers[i]
		if cons.visible && keys_contains(cons.demand, key) {
			return true
		}
	}
	return false
}

@(private)
union_has :: proc(c: ^Cache_Core, key: Cache_Key) -> bool {
	return union_has_with(c, key, -1, nil, false)
}

@(private)
find_entry :: proc(c: ^Cache_Core, key: Cache_Key) -> int {
	for i in 0 ..< len(c.entries) {
		if c.entries[i].key == key {
			return i
		}
	}
	return -1
}

@(private)
find_job :: proc(c: ^Cache_Core, key: Cache_Key) -> int {
	for i in 0 ..< len(c.jobs) {
		if c.jobs[i].key == key {
			return i
		}
	}
	return -1
}

@(private)
find_deferred :: proc(c: ^Cache_Core, key: Cache_Key) -> int {
	for i in 0 ..< len(c.deferred) {
		if c.deferred[i] == key {
			return i
		}
	}
	return -1
}

@(private)
find_consumer :: proc(c: ^Cache_Core, id: Consumer_Id) -> int {
	for i in 0 ..< len(c.consumers) {
		if c.consumers[i].id == id {
			return i
		}
	}
	return -1
}

@(private)
tick :: proc(c: ^Cache_Core) -> (age: u64, ok: bool) {
	if c.clock == max(u64) {
		return 0, false
	}
	c.clock += 1
	return c.clock, true
}

@(private)
sum3 :: proc(a, b, d: int) -> (int, bool) {
	s, ok := page.checked_add(a, b)
	if !ok {
		return 0, false
	}
	return page.checked_add(s, d)
}

// Reserve so that every later transition up to the capacity of the sum of all lists cannot
// allocate: items only move between entries, jobs, deferred, drops and retired, and the sum
// of the counts grows only when jobs start.
@(private)
reserve_for :: proc(c: ^Cache_Core, extra: int) -> page.Resource_Error {
	context.allocator = c.allocator
	total, ok := sum3(len(c.entries), len(c.jobs), extra)
	if !ok {
		return .Overflow
	}
	pending, ok2 := sum3(len(c.drops), len(c.retired), total)
	if !ok2 {
		return .Overflow
	}
	deferred_total, ok3 := page.checked_add(len(c.deferred), total)
	if !ok3 {
		return .Overflow
	}
	jobs_total, ok4 := page.checked_add(len(c.jobs), extra)
	if !ok4 {
		return .Overflow
	}
	if reserve(&c.jobs, jobs_total) != .None {
		return .Out_Of_Memory
	}
	if reserve(&c.entries, total) != .None {
		return .Out_Of_Memory
	}
	if reserve(&c.deferred, deferred_total) != .None {
		return .Out_Of_Memory
	}
	if reserve(&c.drops, pending) != .None {
		return .Out_Of_Memory
	}
	if reserve(&c.retired, pending) != .None {
		return .Out_Of_Memory
	}
	return .None
}

// ---------------------------------------------------------------------------
// Consumers and demand

register_consumer :: proc(c: ^Cache_Core, source_id: u64) -> (Consumer_Id, page.Resource_Error) {
	context.allocator = c.allocator
	if c.next_id == max(u64) {
		return 0, .Overflow
	}
	if reserve(&c.consumers, len(c.consumers) + 1) != .None {
		return 0, .Out_Of_Memory
	}
	c.next_id += 1
	id := Consumer_Id(c.next_id)
	append(&c.consumers, Consumer{id = id, source_id = source_id, visible = true})
	return id, .None
}

// Copy, filter by source, sort and deduplicate. The result is exactly sized and owned.
@(private)
build_demand :: proc(c: ^Cache_Core, source_id: u64, keys: []Cache_Key) -> (out: []Cache_Key, res: page.Resource_Error) {
	count := 0
	for k in keys {
		if k.source_id == source_id {
			count += 1
		}
	}
	if count == 0 {
		return nil, .None
	}
	tmp, e := make([]Cache_Key, count, c.allocator)
	if e != .None {
		return nil, page.resource_from_alloc(e)
	}
	w := 0
	for k in keys {
		if k.source_id == source_id {
			tmp[w] = k
			w += 1
		}
	}
	slice.sort_by(tmp, key_less)
	unique := 1
	for r in 1 ..< count {
		if tmp[r] != tmp[unique - 1] {
			tmp[unique] = tmp[r]
			unique += 1
		}
	}
	if unique == count {
		return tmp, .None
	}
	exact, e2 := make([]Cache_Key, unique, c.allocator)
	if e2 != .None {
		delete(tmp, c.allocator)
		return nil, page.resource_from_alloc(e2)
	}
	copy(exact, tmp[:unique])
	delete(tmp, c.allocator)
	return exact, .None
}

// After a mutation of consumer `idx` (already published, except for the replaced demand set
// which the caller still holds as old_demand): cancel jobs that left the union, clear
// deferrals that left it, drop the changed consumer's own keys, and clear all deferrals when
// a resident left the union.
@(private)
apply_change :: proc(c: ^Cache_Core, resident_left: bool, own_a, own_b: []Cache_Key) {
	i := len(c.jobs)
	for i > 0 {
		i -= 1
		if !union_has(c, c.jobs[i].key) {
			page.cancel_token_cancel(c.jobs[i].token)
			page.cancel_token_release(&c.jobs[i].token)
			ordered_remove(&c.jobs, i)
		}
	}
	i = len(c.deferred)
	for i > 0 {
		i -= 1
		k := c.deferred[i]
		if !union_has(c, k) || keys_contains(own_a, k) || keys_contains(own_b, k) {
			ordered_remove(&c.deferred, i)
		}
	}
	if resident_left {
		clear(&c.deferred)
	}
}

// Replace the demand of a consumer. Unknown ids and unchanged sets are no-ops. The new set
// is prepared before anything is published; a resource error leaves the core untouched.
set_demand :: proc(c: ^Cache_Core, id: Consumer_Id, keys: []Cache_Key) -> page.Resource_Error {
	idx := find_consumer(c, id)
	if idx < 0 {
		return .None
	}
	cons := &c.consumers[idx]
	fresh, res := build_demand(c, cons.source_id, keys)
	if res != .None {
		return res
	}
	if slice.equal(fresh, cons.demand) {
		delete(fresh, c.allocator)
		return .None
	}
	resident_left := false
	for e in c.entries {
		was := union_has_with(c, e.key, idx, cons.demand, cons.visible)
		now := union_has_with(c, e.key, idx, fresh, cons.visible)
		if was && !now {
			resident_left = true
			break
		}
	}
	old := cons.demand
	cons.demand = fresh
	apply_change(c, resident_left, old, fresh)
	delete(old, c.allocator)
	return .None
}

// replace_demand is set_demand guarded for a consumer that shares the cache: it replaces only
// when that cannot discard a deferral. A change clears deferrals of the old and new keys of this
// consumer, and every deferral once a resident leaves the union. blocked reports that the
// replacement would do either, and then nothing changes. A resident that leaves this consumer's
// visible demand counts as leaving even if a peer also demands it. The same set in any order is
// accepted without allocating. Nothing is dispatched. A resource error leaves the core
// untouched. Unknown ids are no-ops.
replace_demand :: proc(c: ^Cache_Core, id: Consumer_Id, keys: []Cache_Key) -> (blocked: bool, res: page.Resource_Error) {
	idx := find_consumer(c, id)
	if idx < 0 {
		return false, .None
	}
	cons := &c.consumers[idx]
	if len(c.deferred) > 0 {
		for k in c.deferred {
			if keys_contains(cons.demand, k) || slice.contains(keys, k) {
				return true, .None
			}
		}
		if cons.visible {
			for old in cons.demand {
				if find_entry(c, old) >= 0 && !slice.contains(keys, old) {
					return true, .None
				}
			}
		}
	}
	same := len(keys) == len(cons.demand)
	for old in cons.demand {
		if !same {
			break
		}
		same = slice.contains(keys, old)
	}
	if same {
		return false, .None
	}
	return false, set_demand(c, id, keys)
}

set_visible :: proc(c: ^Cache_Core, id: Consumer_Id, visible: bool) {
	idx := find_consumer(c, id)
	if idx < 0 {
		return
	}
	cons := &c.consumers[idx]
	if cons.visible == visible {
		return
	}
	resident_left := false
	for e in c.entries {
		was := union_has_with(c, e.key, idx, cons.demand, cons.visible)
		now := union_has_with(c, e.key, idx, cons.demand, visible)
		if was && !now {
			resident_left = true
			break
		}
	}
	cons.visible = visible
	apply_change(c, resident_left, cons.demand, nil)
}

// Empty only the target's stored demand, keeping its registration, source and
// visibility intact. Jobs and deferrals survive exactly when still in the new
// visible union (shared keys included); other jobs are cancelled once. No
// dispatch, eviction or clock advance, and no allocation. Missing ids and
// empty sets are no-ops, including for hidden consumers.
withdraw_demand :: proc(c: ^Cache_Core, id: Consumer_Id) {
	idx := find_consumer(c, id)
	if idx < 0 {
		return
	}
	cons := &c.consumers[idx]
	if len(cons.demand) == 0 {
		return
	}
	old := cons.demand
	cons.demand = nil
	apply_change(c, false, nil, nil)
	delete(old, c.allocator)
}

demanded :: proc(c: ^Cache_Core, key: Cache_Key) -> bool {
	return union_has(c, key)
}

// ---------------------------------------------------------------------------
// Jobs

// Start U minus residents, jobs and deferrals in ascending (source, page, width, lod) order.
// The clock advances once per job; the tick is both generation and start age. The whole batch
// is rejected before mutation when the clock would overflow or storage cannot be prepared.
jobs_to_start :: proc(c: ^Cache_Core) -> ([]Job, page.Resource_Error) {
	scratch := make([dynamic]Cache_Key, 0, 0, c.allocator)
	defer delete(scratch)
	for &cons in c.consumers {
		if !cons.visible {
			continue
		}
		for k in cons.demand {
			if find_entry(c, k) >= 0 || find_job(c, k) >= 0 || find_deferred(c, k) >= 0 {
				continue
			}
			if _, err := append(&scratch, k); err != .None {
				return nil, .Out_Of_Memory
			}
		}
	}
	if len(scratch) == 0 {
		return nil, .None
	}
	slice.sort_by(scratch[:], key_less)
	unique := 1
	for r in 1 ..< len(scratch) {
		if scratch[r] != scratch[unique - 1] {
			scratch[unique] = scratch[r]
			unique += 1
		}
	}
	n := unique
	if c.clock > max(u64) - u64(n) {
		return nil, .Overflow
	}
	if res := reserve_for(c, n); res != .None {
		return nil, res
	}
	out, e := make([]Job, n, c.allocator)
	if e != .None {
		return nil, page.resource_from_alloc(e)
	}
	for i in 0 ..< n {
		tok, res := page.cancel_token_create(c.allocator)
		if res != .None {
			for j in 0 ..< i {
				page.cancel_token_release(&out[j].cancel)
			}
			delete(out, c.allocator)
			return nil, res
		}
		out[i] = Job {
			key    = scratch[i],
			cancel = tok,
		}
	}
	for i in 0 ..< n {
		generation, _ := tick(c)
		out[i].generation = generation
		append(&c.jobs, Job_Rec{key = out[i].key, token = page.cancel_token_retain(out[i].cancel), generation = generation})
	}
	return out, .None
}

jobs_destroy :: proc(c: ^Cache_Core, jobs: ^[]Job) {
	for &j in jobs^ {
		page.cancel_token_release(&j.cancel)
	}
	delete(jobs^, c.allocator)
	jobs^ = nil
}

// ---------------------------------------------------------------------------
// Lookup

// Advances the clock (also on a miss) and the age of a resident. A clock at its maximum is
// reported as Overflow without mutation.
get :: proc(c: ^Cache_Core, key: Cache_Key) -> (Lookup, page.Resource_Error) {
	age, ok := tick(c)
	if !ok {
		return .Missing, .Overflow
	}
	if i := find_entry(c, key); i >= 0 {
		c.entries[i].age = age
		return .Ready, .None
	}
	if find_job(c, key) >= 0 {
		return .Pending, .None
	}
	if find_deferred(c, key) >= 0 {
		return .Deferred, .None
	}
	return .Missing, .None
}

inspect :: proc(c: ^Cache_Core, key: Cache_Key) -> Observation {
	if i := find_entry(c, key); i >= 0 {
		e := c.entries[i]
		return Observation{lookup = .Ready, generation = e.generation, age = e.age, bytes = e.bytes, painted = e.painted}
	}
	if j := find_job(c, key); j >= 0 {
		g := c.jobs[j].generation
		return Observation{lookup = .Pending, generation = g, age = g}
	}
	if find_deferred(c, key) >= 0 {
		return Observation{lookup = .Deferred}
	}
	return Observation{lookup = .Missing}
}

// Paint sets a sticky bit and never ticks.
mark_painted :: proc(c: ^Cache_Core, key: Cache_Key) {
	if i := find_entry(c, key); i >= 0 {
		c.entries[i].painted = true
	}
}

// ---------------------------------------------------------------------------
// Eviction

@(private)
remove_entry :: proc(c: ^Cache_Core, idx: int, reason: Evict_Reason) {
	e := c.entries[idx]
	if c.live >= e.bytes {
		c.live -= e.bytes
	} else {
		c.live = 0
	}
	ordered_remove(&c.entries, idx)
	if e.painted {
		append(&c.drops, Drop{key = e.key, generation = e.generation, reason = reason})
	} else {
		append(&c.retired, e.generation)
	}
}

// Minimal (class, age) among residents with age strictly below `before`. Class 0 is
// undemanded (Lru), 1 demanded Page and 2 demanded Thumbnail (both Demand_Pressure).
@(private)
pick_victim :: proc(c: ^Cache_Core, before: u64) -> (idx: int, reason: Evict_Reason, ok: bool) {
	best := -1
	best_class := 0
	for i in 0 ..< len(c.entries) {
		e := &c.entries[i]
		if e.age >= before {
			continue
		}
		class := 0
		if union_has(c, e.key) {
			class = 1 if e.key.lod == .Page else 2
		}
		if best < 0 || class < best_class || (class == best_class && e.age < c.entries[best].age) {
			best = i
			best_class = class
		}
	}
	if best < 0 {
		return 0, Evict_Reason.Lru, false
	}
	why := Evict_Reason.Demand_Pressure
	if best_class == 0 {
		why = Evict_Reason.Lru
	}
	return best, why, true
}

// Evict one victim and defer it when it was demanded. False when there is none.
@(private)
evict_one :: proc(c: ^Cache_Core, before: u64) -> bool {
	idx, reason, ok := pick_victim(c, before)
	if !ok {
		return false
	}
	key := c.entries[idx].key
	remove_entry(c, idx, reason)
	if reason == .Demand_Pressure {
		append(&c.deferred, key)
	}
	return true
}

@(private)
fits :: proc(c: ^Cache_Core, incoming: u64) -> bool {
	return len(c.entries) < c.config.max_entries && incoming <= c.config.max_bytes - c.live
}

// Consume the matching job exactly once. A stale or withdrawn job is Stale. An oversized or
// unplaceable result is deferred and Refused; earlier evictions are kept. Both limits hold
// after every transition.
complete :: proc(c: ^Cache_Core, key: Cache_Key, generation, bytes: u64) -> (Admission, page.Resource_Error) {
	j := find_job(c, key)
	if j < 0 || c.jobs[j].generation != generation {
		return .Stale, .None
	}
	// Storage was reserved when the job started; this only guards a violated contract.
	res := reserve_for(c, 0)
	age := c.jobs[j].generation
	page.cancel_token_release(&c.jobs[j].token)
	ordered_remove(&c.jobs, j)
	if !union_has(c, key) {
		return .Stale, .None
	}
	if res != .None {
		// Unreachable through the public API (storage was reserved at start). The key is not
		// deferred here because that append could fail too; it becomes startable again, which
		// is the safe direction.
		return .Refused, res
	}
	if bytes > c.config.max_bytes {
		append(&c.deferred, key)
		return .Refused, .None
	}
	for !fits(c, bytes) {
		if !evict_one(c, age) {
			append(&c.deferred, key)
			return .Refused, .None
		}
	}
	c.live += bytes
	append(&c.entries, Entry{key = key, generation = generation, bytes = bytes, age = age})
	return .Inserted, .None
}

// A matching failure defers the key; a stale one does nothing.
fail :: proc(c: ^Cache_Core, key: Cache_Key, generation: u64) {
	j := find_job(c, key)
	if j < 0 || c.jobs[j].generation != generation {
		return
	}
	page.cancel_token_release(&c.jobs[j].token)
	ordered_remove(&c.jobs, j)
	append(&c.deferred, key)
}

// Remove the consumer. Only the last consumer of a source (hidden ones count) removes the
// source's residents with Source_Released. Every successful release clears all deferrals.
release_consumer :: proc(c: ^Cache_Core, id: Consumer_Id) {
	idx := find_consumer(c, id)
	if idx < 0 {
		return
	}
	source := c.consumers[idx].source_id
	old := c.consumers[idx].demand
	resident_left := false
	for e in c.entries {
		was := union_has_with(c, e.key, idx, old, c.consumers[idx].visible)
		now := union_has_with(c, e.key, idx, nil, false)
		if was && !now {
			resident_left = true
			break
		}
	}
	ordered_remove(&c.consumers, idx)
	apply_change(c, resident_left, old, nil)
	delete(old, c.allocator)
	others := false
	for &cons in c.consumers {
		if cons.source_id == source {
			others = true
			break
		}
	}
	if !others {
		i := 0
		for i < len(c.entries) {
			if c.entries[i].key.source_id == source {
				remove_entry(c, i, .Source_Released)
			} else {
				i += 1
			}
		}
	}
	clear(&c.deferred)
}

// Evict strict excess (entries or bytes over the limit) with the u64 maximum cutoff.
maintain :: proc(c: ^Cache_Core) {
	for len(c.entries) > c.config.max_entries || c.live > c.config.max_bytes {
		if !evict_one(c, max(u64)) {
			break
		}
	}
}

// ---------------------------------------------------------------------------
// Drops and counters

pop_drop :: proc(c: ^Cache_Core) -> (Drop, bool) {
	if len(c.drops) == 0 {
		return {}, false
	}
	d := c.drops[0]
	ordered_remove(&c.drops, 0)
	return d, true
}

// Generation of an image that left residency without a delivery obligation (unpainted
// removal or a discarded drop). The owner releases its payload.
pop_retired :: proc(c: ^Cache_Core) -> (generation: u64, ok: bool) {
	return pop_safe(&c.retired)
}

// Closed window: pending drops are disposed without events. Their generations move to the
// retired queue so payloads are still released.
discard_pending_as_window_closed :: proc(c: ^Cache_Core) {
	for d in c.drops {
		append(&c.retired, d.generation)
	}
	clear(&c.drops)
}

live_entries :: proc(c: ^Cache_Core) -> int {
	return len(c.entries)
}

live_bytes :: proc(c: ^Cache_Core) -> u64 {
	return c.live
}

deferred_count :: proc(c: ^Cache_Core) -> int {
	return len(c.deferred)
}

pending_drop_count :: proc(c: ^Cache_Core) -> int {
	return len(c.drops)
}

retired_count :: proc(c: ^Cache_Core) -> int {
	return len(c.retired)
}

job_count :: proc(c: ^Cache_Core) -> int {
	return len(c.jobs)
}

consumer_count :: proc(c: ^Cache_Core) -> int {
	return len(c.consumers)
}
