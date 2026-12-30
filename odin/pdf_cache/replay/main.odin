package main

// Real Odin replay of odin/pdf_cache/cache.qnt ITF traces.
//
// Inputs come only from the decoded action fields (op, consumer, demand keys, visibility,
// key, generation, byte charge, and for "init" the consumer sources and limits). Every
// transition runs through the PUBLIC pdf_cache core: set_demand, set_visible, withdraw_demand,
// jobs_to_start, complete, fail, get, mark_painted, release_consumer, maintain, pop_drop and
// register_consumer and discard_pending_as_window_closed. Nothing from the expected state is ever copied into the
// implementation. Jobs returned by jobs_to_start are retained, with their cancel tokens, for
// later cancellation observations; the demand input is copied by the core.
//
// After init and every step the driver compares, against the trace: the operation and its
// outputs (admission, lookup, started jobs in order), the clock, live bytes and entry count,
// the per-key observation (lookup, generation, age, bytes, painted) of all 16 keys, the union
// of visible demand, the counts of jobs, deferrals and pending drops, the pending drop queue
// itself, the delivered drops, the retired generations, and the cancel flag of every job ever
// started.
//
// Key codes: ((source - 1) * 2 + page) * 2 + lod) * 2 + (width - 1), 0..15.
//
// Memory: values decoded for a step live in the driver arena and are never retained. State
// uses context.allocator, which run_cli wraps in a tracking allocator, so a leak fails the
// replay. Scratch uses context.temp_allocator.

import "core:fmt"
import "core:mem"
import "core:os"
import pc ".."
import page "../../page"
import q "../../../vendor/raven/quint-odin"

VARS := []string {
	"op",
	"in_c",
	"in_keys",
	"in_vis",
	"in_key",
	"in_gen",
	"in_bytes",
	"cfg_n",
	"cfg_b",
	"srcs",
	"cons",
	"ents",
	"jobs",
	"deferred",
	"drops",
	"delivered",
	"discarded",
	"gone",
	"painted",
	"cancelled",
	"clock",
	"live",
	"ids",
	"old_ids",
	"next_id",
	"order",
	"out_jobs",
	"out_adm",
	"out_look",
}

KEY_FIELDS := []string{"src", "pg", "lod", "w"}
UNIVERSE :: 16

key_code :: proc(k: pc.Cache_Key) -> int {
	if k.source_id < 1 || k.source_id > 2 || k.page > 1 || u8(k.lod) > 1 || k.width_px < 1 || k.width_px > 2 {
		return -1
	}
	return ((int(k.source_id - 1) * 2 + int(k.page)) * 2 + int(k.lod)) * 2 + int(k.width_px - 1)
}

key_from_code :: proc(code: int) -> pc.Cache_Key {
	return pc.Cache_Key{source_id = u64(code / 8 + 1), page = u32((code / 4) % 2), lod = pc.Lod((code / 2) % 2), width_px = u32(code % 2 + 1)}
}

// ---------------------------------------------------------------------------
// Typed action and expected state

Action :: struct {
	op:    string,
	c:     int,
	keys:  []pc.Cache_Key,
	vis:   bool,
	key:   pc.Cache_Key,
	gen:   u64,
	bytes: u64,
	n:     int, // init only
	bb:    u64, // init only
	srcs:  [2]u64, // init only
}

Consumer_View :: struct {
	alive, visible: bool,
	demand: [UNIVERSE]bool,
}

Expected :: struct {
	config: pc.Cache_Config,
	srcs: [2]u64,
	ids, old_ids: [2]u64,
	next_id: u64,
	order: []int, // live slots in registration order
	cons: [2]Consumer_View,
	painted, discarded: []int,
	op, out_adm, out_look: string,
	clock, live:           int,
	ents:                  []int, // [code, gen, bytes, age, painted] per entry
	jobs:                  []int, // code * 1000 + gen per job
	deferred:              []int, // codes
	drops, delivered:      []int, // [code, gen, reason] per drop
	retired:               []int, // unpainted removals only
	cancelled:             []int, // generations
	demanded:              []int, // codes of the visible demand union
	out_jobs:              []int, // [code, gen] per started job
}

decode_key :: proc(v: q.Value) -> (k: pc.Cache_Key, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, KEY_FIELDS) or_return
	src := q.expect_int(q.field_value(rec, "src"), u64) or_return
	pg := q.expect_int(q.field_value(rec, "pg"), u32) or_return
	lod := q.expect_int(q.field_value(rec, "lod"), u8) or_return
	w := q.expect_int(q.field_value(rec, "w"), u32) or_return
	if lod > 1 {
		return {}, q.Decode_Fault{.Type_Mismatch, "lod out of range", 0}
	}
	return pc.Cache_Key{source_id = src, page = pg, lod = pc.Lod(lod), width_px = w}, nil
}

decode_codes :: proc(v: q.Value, a: mem.Allocator, as_set: bool) -> (out: []int, err: q.Decode_Error) {
	items: []q.Value
	if as_set {
		items = ([]q.Value)(q.expect_set(v) or_return)
	} else {
		items = ([]q.Value)(q.expect_list(v) or_return)
	}
	out = q.alloc_slice(int, len(items), a) or_return
	for item, i in items {
		k := decode_key(item) or_return
		out[i] = key_code(k)
	}
	return out, nil
}

decode_ints :: proc(v: q.Value, a: mem.Allocator, as_set: bool) -> (out: []int, err: q.Decode_Error) {
	items: []q.Value
	if as_set {
		items = ([]q.Value)(q.expect_set(v) or_return)
	} else {
		items = ([]q.Value)(q.expect_list(v) or_return)
	}
	out = q.alloc_slice(int, len(items), a) or_return
	for item, i in items {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

// List of {key, gen, reason} -> [code, gen, reason, ...].
decode_drops :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list) * 3, a) or_return
	for item, i in list {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, []string{"key", "gen", "reason"}) or_return
		k := decode_key(q.field_value(rec, "key")) or_return
		out[i * 3] = key_code(k)
		out[i * 3 + 1] = q.expect_int(q.field_value(rec, "gen"), int) or_return
		out[i * 3 + 2] = q.expect_int(q.field_value(rec, "reason"), int) or_return
	}
	return out, nil
}

// List or set of {key, gen} -> [code * 1000 + gen, ...] (as_pairs) or [code, gen, ...].
decode_jobs :: proc(v: q.Value, a: mem.Allocator, as_set: bool, packed: bool) -> (out: []int, err: q.Decode_Error) {
	items: []q.Value
	if as_set {
		items = ([]q.Value)(q.expect_set(v) or_return)
	} else {
		items = ([]q.Value)(q.expect_list(v) or_return)
	}
	width := 1 if packed else 2
	out = q.alloc_slice(int, len(items) * width, a) or_return
	for item, i in items {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, []string{"key", "gen"}) or_return
		k := decode_key(q.field_value(rec, "key")) or_return
		g := q.expect_int(q.field_value(rec, "gen"), int) or_return
		if packed {
			out[i] = key_code(k) * 1000 + g
		} else {
			out[i * 2] = key_code(k)
			out[i * 2 + 1] = g
		}
	}
	return out, nil
}

decode_ents :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list) * 5, a) or_return
	for item, i in list {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, []string{"key", "gen", "bytes", "age", "painted"}) or_return
		k := decode_key(q.field_value(rec, "key")) or_return
		out[i * 5] = key_code(k)
		out[i * 5 + 1] = q.expect_int(q.field_value(rec, "gen"), int) or_return
		out[i * 5 + 2] = q.expect_int(q.field_value(rec, "bytes"), int) or_return
		out[i * 5 + 3] = q.expect_int(q.field_value(rec, "age"), int) or_return
		painted := q.expect_bool(q.field_value(rec, "painted")) or_return
		out[i * 5 + 4] = 1 if painted else 0
	}
	return out, nil
}

// Codes of the union of alive, visible consumers' demand (deduplicated, ascending).
decode_demanded :: proc(v: q.Value, a: mem.Allocator, cons: ^[2]Consumer_View) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	if len(list) != len(cons^) {
		return nil, q.Decode_Fault{.Type_Mismatch, "expected two consumers", 0}
	}
	seen: [UNIVERSE]bool
	for item, idx in list {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, []string{"alive", "vis", "dem"}) or_return
		alive := q.expect_bool(q.field_value(rec, "alive")) or_return
		vis := q.expect_bool(q.field_value(rec, "vis")) or_return
		dem := decode_codes(q.field_value(rec, "dem"), a, true) or_return
		cons[idx] = {alive = alive, visible = vis}
		for code in dem {
			if code < 0 || cons[idx].demand[code] {
				return nil, q.Decode_Fault{.Type_Mismatch, "invalid consumer demand", 0}
			}
			cons[idx].demand[code] = true
			if alive && vis {
				seen[code] = true
			}
		}
	}
	count := 0
	for present in seen {
		if present {count += 1}
	}
	out = q.alloc_slice(int, count, a) or_return
	next := 0
	for present, code in seen {
		if present {
			out[next] = code
			next += 1
		}
	}
	return out, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.c = q.expect_int(q.field_value(row, "in_c"), int) or_return
	if r.c < 0 || r.c > 1 {
		return {}, q.Decode_Fault{.Type_Mismatch, "consumer index out of range", 0}
	}
	keys := q.expect_set(q.field_value(row, "in_keys")) or_return
	r.keys = q.alloc_slice(pc.Cache_Key, len(keys), a) or_return
	for item, i in keys {
		r.keys[i] = decode_key(item) or_return
	}
	r.vis = q.expect_bool(q.field_value(row, "in_vis")) or_return
	r.key = decode_key(q.field_value(row, "in_key")) or_return
	r.gen = q.expect_int(q.field_value(row, "in_gen"), u64) or_return
	r.bytes = q.expect_int(q.field_value(row, "in_bytes"), u64) or_return
	r.n = q.expect_int(q.field_value(row, "cfg_n"), int) or_return
	r.bb = q.expect_int(q.field_value(row, "cfg_b"), u64) or_return
	srcs := q.expect_list(q.field_value(row, "srcs")) or_return
	if len(srcs) != 2 {
		return {}, q.Decode_Fault{.Type_Mismatch, "expected two consumer sources", 0}
	}
	for item, i in srcs {
		r.srcs[i] = q.expect_int(item, u64) or_return
	}
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.out_adm = q.expect_string(q.field_value(row, "out_adm")) or_return
	r.out_look = q.expect_string(q.field_value(row, "out_look")) or_return
	r.clock = q.expect_int(q.field_value(row, "clock"), int) or_return
	r.live = q.expect_int(q.field_value(row, "live"), int) or_return
	r.ents = decode_ents(q.field_value(row, "ents"), a) or_return
	r.jobs = decode_jobs(q.field_value(row, "jobs"), a, true, true) or_return
	r.deferred = decode_codes(q.field_value(row, "deferred"), a, true) or_return
	r.drops = decode_drops(q.field_value(row, "drops"), a) or_return
	r.delivered = decode_drops(q.field_value(row, "delivered"), a) or_return
	r.painted = decode_ints(q.field_value(row, "painted"), a, true) or_return
	r.discarded = decode_ints(q.field_value(row, "discarded"), a, true) or_return
	r.retired = decode_ints(q.field_value(row, "gone"), a, true) or_return
	r.config.max_entries = q.expect_int(q.field_value(row, "cfg_n"), int) or_return
	r.config.max_bytes = q.expect_int(q.field_value(row, "cfg_b"), u64) or_return
	srcs := q.expect_list(q.field_value(row, "srcs")) or_return
	if len(srcs) != 2 {
		return {}, q.Decode_Fault{.Type_Mismatch, "expected two consumer sources", 0}
	}
	for src, idx in srcs {
		r.srcs[idx] = q.expect_int(src, u64) or_return
	}
	for name, pair in ([2]string{"ids", "old_ids"}) {
		list := q.expect_list(q.field_value(row, name)) or_return
		if len(list) != 2 {
			return {}, q.Decode_Fault{.Type_Mismatch, "expected two consumer IDs", 0}
		}
		for item, idx in list {
			id := q.expect_int(item, u64) or_return
			if pair == 0 {r.ids[idx] = id} else {r.old_ids[idx] = id}
		}
	}
	r.next_id = q.expect_int(q.field_value(row, "next_id"), u64) or_return
	r.order = decode_ints(q.field_value(row, "order"), a, false) or_return
	for slot in r.order {
		if slot < 0 || slot > 1 {
			return {}, q.Decode_Fault{.Type_Mismatch, "registration slot out of range", 0}
		}
	}
	r.cancelled = decode_ints(q.field_value(row, "cancelled"), a, true) or_return
	r.demanded = decode_demanded(q.field_value(row, "cons"), a, &r.cons) or_return
	r.out_jobs = decode_jobs(q.field_value(row, "out_jobs"), a, false, false) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	srcs: [2]u64,
	last_visible: [2]bool,
	painted, discarded: [dynamic]int,
	core:      pc.Cache_Core,
	ready:     bool,
	users:     [2]pc.Consumer_Id,
	old_users: [2]pc.Consumer_Id, // the ID each slot held before its latest release
	batches:   [dynamic][]pc.Job, // retained: their tokens observe cancellation
	op:        string, // static literal
	adm:       string,
	look:      string,
	out_jobs:  [dynamic]int,
	delivered: [dynamic]int,
	retired:   [dynamic]int,
}

adm_name :: proc(a: pc.Admission) -> string {
	switch a {
	case .Inserted:
		return "Inserted"
	case .Refused:
		return "Refused"
	case .Stale:
		return "Stale"
	}
	return "?"
}

look_name :: proc(l: pc.Lookup) -> string {
	switch l {
	case .Ready:
		return "Ready"
	case .Pending:
		return "Pending"
	case .Deferred:
		return "Deferred"
	case .Missing:
		return "Missing"
	}
	return "?"
}

// False leaves the queue in the core: room for all of it exists before the first pop.
drain_retired :: proc(s: ^State) -> bool {
	// Each operation drains its own retirement queue. Only a window
	// discard can retire images that had a delivery obligation.
	record := &s.discarded if s.op == "discard" else &s.retired
	if reserve(record, len(record) + pc.retired_count(&s.core)) != nil {
		return false
	}
	for {
		g, ok := pc.pop_retired(&s.core)
		if !ok {
			return true
		}
		append(record, int(g))
	}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	if pc.core_init(&s.core, pc.Cache_Config{max_entries = a.n, max_bytes = a.bb}, context.allocator) != .None {
		return false
	}
	s.srcs = a.srcs
	s.ready = true
	for i in 0 ..< 2 {
		id, res := pc.register_consumer(&s.core, a.srcs[i])
		if res != .None {
			return false
		}
		s.users[i] = id
	}
	s.op = "init"
	return true
}

registered :: proc(s: ^State, id: pc.Consumer_Id) -> bool {
	for c in s.core.consumers {
		if c.id == id {return true}
	}
	return false
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	clear(&s.out_jobs)
	s.adm = ""
	s.look = ""
	switch a.op {
	case "set_demand":
		// Every key of the universe and one duplicate fit.
		if len(a.keys) > UNIVERSE {
			return false
		}
		list: [UNIVERSE + 1]pc.Cache_Key
		count := copy(list[:], a.keys)
		if count > 0 {
			list[count] = list[0] // a duplicate: the core deduplicates
			count += 1
		}
		if pc.set_demand(&s.core, s.users[a.c], list[:count]) != .None {
			return false
		}
	case "set_visible":
		pc.set_visible(&s.core, s.users[a.c], a.vis)
	case "withdraw_demand":
		pc.withdraw_demand(&s.core, s.users[a.c])
	case "start":
		// Both records have room before the core hands out jobs and their tokens.
		if reserve(&s.batches, len(s.batches) + 1) != nil || reserve(&s.out_jobs, 2 * UNIVERSE) != nil {
			return false
		}
		jobs, res := pc.jobs_to_start(&s.core)
		if res != .None {
			return false
		}
		// Retained first, so cleanup owns the batch whatever happens next.
		if _, err := append(&s.batches, jobs); err != nil {
			pc.jobs_destroy(&s.core, &jobs)
			return false
		}
		for j in jobs {
			if n, err := append(&s.out_jobs, key_code(j.key), int(j.generation)); err != nil || n != 2 {
				return false
			}
		}
	case "complete":
		adm, res := pc.complete(&s.core, a.key, a.gen, a.bytes)
		if res != .None {
			return false
		}
		s.adm = adm_name(adm)
	case "fail":
		pc.fail(&s.core, a.key, a.gen)
	case "get":
		look, res := pc.get(&s.core, a.key)
		if res != .None {
			return false
		}
		s.look = look_name(look)
	case "paint":
		if reserve(&s.painted, len(s.painted) + 1) != nil {
			return false
		}
		before := pc.inspect(&s.core, a.key)
		pc.mark_painted(&s.core, a.key)
		if !before.painted {
			if after := pc.inspect(&s.core, a.key); after.painted {
				append(&s.painted, int(after.generation))
			}
		}
	case "release":
		if registered(s, s.users[a.c]) {s.old_users[a.c] = s.users[a.c]}
		pc.release_consumer(&s.core, s.users[a.c])
	case "register":
		if !registered(s, s.users[a.c]) {
			id, res := pc.register_consumer(&s.core, s.srcs[a.c])
			if res != .None {
				return false
			}
			s.users[a.c], s.last_visible[a.c] = id, true
		}
	case "release_old":
		pc.release_consumer(&s.core, s.old_users[a.c])
	case "maintain":
		pc.maintain(&s.core)
	case "pop":
		// Room for the whole triple exists before the drop leaves the queue.
		if reserve(&s.delivered, len(s.delivered) + 3) != nil {
			return false
		}
		d, ok := pc.pop_drop(&s.core)
		if ok {
			if n, err := append(&s.delivered, key_code(d.key), int(d.generation), int(d.reason)); err != nil || n != 3 {
				return false
			}
		}
	case "discard":
		pc.discard_pending_as_window_closed(&s.core)
	case:
		return false // unknown input, including a second "init"
	}
	s.op = a.op
	return drain_retired(s)
}

// ---------------------------------------------------------------------------
// Comparison

expected_obs :: proc(e: Expected, code: int) -> pc.Observation {
	for i in 0 ..< len(e.ents) / 5 {
		if e.ents[i * 5] == code {
			return pc.Observation {
				lookup = .Ready,
				generation = u64(e.ents[i * 5 + 1]),
				bytes = u64(e.ents[i * 5 + 2]),
				age = u64(e.ents[i * 5 + 3]),
				painted = e.ents[i * 5 + 4] != 0,
			}
		}
	}
	for packed in e.jobs {
		if packed / 1000 == code {
			g := u64(packed % 1000)
			return pc.Observation{lookup = .Pending, generation = g, age = g}
		}
	}
	for d in e.deferred {
		if d == code {
			return pc.Observation{lookup = .Deferred}
		}
	}
	return pc.Observation{lookup = .Missing}
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "config", e.config, s.core.config) && ok
	ok = q.check_field(diffs, "srcs", e.srcs, s.srcs) && ok
	ok = q.check_set(diffs, "painted", e.painted, s.painted[:]) && ok
	ok = q.check_set(diffs, "discarded", e.discarded, s.discarded[:]) && ok
	for id, idx in s.users {
		// The model keeps the visibility bit after a consumer is released.
		got := Consumer_View{visible = s.last_visible[idx]}
		for c in s.core.consumers {
			if c.id != id {continue}
			got.alive = true
			got.visible = c.visible
			s.last_visible[idx] = c.visible
			ok = q.check_field(diffs, fmt.tprintf("source[%d]", idx), e.srcs[idx], c.source_id) && ok
			for key in c.demand {
				code := key_code(key)
				if code < 0 || got.demand[code] {return false}
				got.demand[code] = true
			}
		}
		ok = q.check_field(diffs, fmt.tprintf("consumer[%d]", idx), e.cons[idx], got) && ok
	}
	// Every ID the core issued, the ID each slot holds and held, and the live
	// registrations in the order they were made.
	ok = q.check_field(diffs, "next_id", e.next_id, s.core.next_id) && ok
	for idx in 0 ..< 2 {
		ok = q.check_field(diffs, fmt.tprintf("id[%d]", idx), e.ids[idx], u64(s.users[idx])) && ok
		ok = q.check_field(diffs, fmt.tprintf("old_id[%d]", idx), e.old_ids[idx], u64(s.old_users[idx])) && ok
	}
	ok = q.check_field(diffs, "consumer_ids_len", len(e.order), len(s.core.consumers)) && ok
	for slot, i in e.order {
		if i < len(s.core.consumers) {
			ok = q.check_field(diffs, fmt.tprintf("consumer_id[%d]", i), e.ids[slot], u64(s.core.consumers[i].id)) && ok
		}
	}
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "out_adm", e.out_adm, s.adm) && ok
	ok = q.check_field(diffs, "out_look", e.out_look, s.look) && ok
	ok = q.check_list(diffs, "out_jobs", e.out_jobs, s.out_jobs[:]) && ok
	ok = q.check_field(diffs, "clock", e.clock, int(s.core.clock)) && ok
	ok = q.check_field(diffs, "live", e.live, int(pc.live_bytes(&s.core))) && ok
	ok = q.check_field(diffs, "entries", len(e.ents) / 5, pc.live_entries(&s.core)) && ok
	ok = q.check_field(diffs, "jobs", len(e.jobs), pc.job_count(&s.core)) && ok
	ok = q.check_field(diffs, "deferred", len(e.deferred), pc.deferred_count(&s.core)) && ok
	ok = q.check_field(diffs, "pending_drops", len(e.drops) / 3, pc.pending_drop_count(&s.core)) && ok

	demanded: [UNIVERSE]int // one slot per code, so the union always fits
	demanded_count := 0
	for code in 0 ..< UNIVERSE {
		k := key_from_code(code)
		if pc.demanded(&s.core, k) {
			demanded[demanded_count] = code
			demanded_count += 1
		}
		want := expected_obs(e, code)
		got := pc.inspect(&s.core, k)
		ok = q.check_field(diffs, fmt.tprintf("key[%d]", code), want, got) && ok
	}
	ok = q.check_set(diffs, "demanded", e.demanded, demanded[:demanded_count]) && ok

	// The pending drop queue itself, in pop order.
	// Shortened storage could equal an empty expectation, so a refusal is its own difference.
	queue, queue_err := make([]int, 3 * len(s.core.drops), context.temp_allocator)
	if queue_err != nil {
		ok = q.check_field(diffs, "replay_storage", true, false) && ok
	} else {
		for d, i in s.core.drops {
			queue[3 * i], queue[3 * i + 1], queue[3 * i + 2] = key_code(d.key), int(d.generation), int(d.reason)
		}
		ok = q.check_list(diffs, "drops", e.drops, queue) && ok
	}
	ok = q.check_list(diffs, "delivered", e.delivered, s.delivered[:]) && ok
	ok = q.check_set(diffs, "retired", e.retired, s.retired[:]) && ok

	// The cancel flag of every job ever started.
	started := 0
	for batch in s.batches {
		started += len(batch)
	}
	cancelled, cancelled_err := make([]int, started, context.temp_allocator)
	if cancelled_err != nil {
		ok = q.check_field(diffs, "replay_storage", true, false) && ok
	} else {
		count := 0
		for batch in s.batches {
			for j in batch {
				if page.cancel_token_is_cancelled(j.cancel) {
					cancelled[count] = int(j.generation)
					count += 1
				}
			}
		}
		ok = q.check_set(diffs, "cancelled", e.cancelled, cancelled[:count]) && ok
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	for &batch in s.batches {
		if batch != nil {
			pc.jobs_destroy(&s.core, &batch)
		}
	}
	delete(s.batches)
	delete(s.out_jobs)
	delete(s.delivered)
	delete(s.painted)
	delete(s.discarded)
	delete(s.retired)
	pc.core_destroy(&s.core)
	s^ = {}
}

// ---------------------------------------------------------------------------
// Negative control

// A hand-written expected state for a fresh core. The comparison must accept it and reject
// each tampered copy; a comparison that cannot tell them apart would let real divergences
// through the replay.
negative_control :: proc() -> bool {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)
	s: State
	act := Action {
		op   = "init",
		n    = 2,
		bb   = 4,
		srcs = {1, 1},
	}
	if !apply_init(&s, act) {
		return false
	}
	defer cleanup(&s)
	good := Expected {
		config = {max_entries = act.n, max_bytes = act.bb},
		srcs = act.srcs,
		ids = {1, 2},
		next_id = 2,
		order = []int{0, 1},
		cons = {{alive = true, visible = true}, {alive = true, visible = true}},
		op = "init",
	}
	diffs: [dynamic]q.Field_Diff
	if !compare(&s, good, &diffs) || len(diffs) != 0 {
		return false
	}
	tampered := [?]Expected{good, good, good, good, good, good, good, good}
	tampered[0].clock = 1
	tampered[1].live = 1
	tampered[2].drops = []int{0, 1, 0}
	tampered[3].jobs = []int{1}
	tampered[4].op = "start"
	tampered[5].cancelled = []int{3}
	tampered[6].ids = {1, 3}
	tampered[7].order = []int{1, 0}
	for t in tampered {
		clear(&diffs)
		if compare(&s, t, &diffs) || len(diffs) == 0 {
			return false
		}
	}
	return true
}

// An allocator that refuses growth while `on`, after `left` further requests succeeded;
// releases always reach the backing allocator.
Deny :: struct {
	backing: mem.Allocator,
	on:      bool,
	refused: int,
	left:    int,
	once:    bool, // only the one request after `left` is refused
}

deny_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	d := (^Deny)(data)
	if d.on && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
		if d.left == 0 {
			d.refused += 1
			if d.once {
				d.left = -1
			}
			return nil, .Out_Of_Memory
		}
		d.left -= 1
	}
	return d.backing.procedure(d.backing.data, mode, size, alignment, old, old_size, loc)
}

// With demand pending, refuses the growth of the retained batches and then of the started-job
// observation: the step must fail without starting work it cannot keep, a retry must record
// the whole key and generation, and cleanup must release every job and token.
ownership_control :: proc() -> bool {
	for target in ([2]string{"batches", "out_jobs"}) {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		context.allocator = mem.tracking_allocator(&track)
		// lifetime: deny outlives s, whose refused array releases through it in cleanup.
		deny := Deny{backing = context.allocator, on = true}
		s: State
		held := apply_init(&s, Action{op = "init", n = 2, bb = 4, srcs = {1, 1}}) &&
			apply_step(&s, Action{op = "set_demand", keys = []pc.Cache_Key{key_from_code(0)}})
		if target == "batches" {
			s.batches.allocator = {deny_proc, &deny}
		} else {
			s.out_jobs.allocator = {deny_proc, &deny}
		}
		held = held && !apply_step(&s, Action{op = "start"}) && deny.refused > 0 && pc.job_count(&s.core) == 0
		deny.on = false
		held = held && apply_step(&s, Action{op = "start"}) && len(s.batches) == 1 && len(s.batches[0]) == 1 &&
			len(s.out_jobs) == 2 && s.out_jobs[0] == 0 && s.out_jobs[1] == int(s.batches[0][0].generation)
		cleanup(&s)
		if !held || len(track.allocation_map) != 0 || len(track.bad_free_array) != 0 {
			fmt.eprintln("pdf_cache replay: refused", target, "growth: held", held, "leaks", len(track.allocation_map), "bad frees", len(track.bad_free_array))
			return false
		}
	}
	return true
}

// Each observation a step records is refused in turn. The step must fail before the image is
// painted or the core queue is popped, and the retry must record it once.
record_control :: proc() -> bool {
	for target in ([4]string{"painted", "retired", "discarded", "delivered"}) {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		context.allocator = mem.tracking_allocator(&track)
		// lifetime: deny outlives s, whose refused array releases through it in cleanup.
		deny := Deny{backing = context.allocator, on = true}
		s: State
		k := key_from_code(0)
		held := apply_init(&s, Action{op = "init", n = 2, bb = 4, srcs = {1, 1}}) &&
			apply_step(&s, Action{op = "set_demand", keys = []pc.Cache_Key{k}}) &&
			apply_step(&s, Action{op = "start"}) &&
			apply_step(&s, Action{op = "complete", key = k, gen = 1, bytes = 1})
		switch target {
		case "painted":
			s.painted.allocator = {deny_proc, &deny}
			held = held && !apply_step(&s, Action{op = "paint", key = k}) && !pc.inspect(&s.core, k).painted
			deny.on = false
			held = held && apply_step(&s, Action{op = "paint", key = k}) && len(s.painted) == 1 && s.painted[0] == 1
		case "retired":
			held = held && apply_step(&s, Action{op = "release", c = 0})
			s.retired.allocator = {deny_proc, &deny}
			held = held && !apply_step(&s, Action{op = "release", c = 1}) && pc.retired_count(&s.core) == 1 && len(s.retired) == 0
			deny.on = false
			drain_retired(&s)
				held = held && pc.retired_count(&s.core) == 0 && len(s.retired) == 1 && s.retired[0] == 1
		case "discarded", "delivered":
			held = held && apply_step(&s, Action{op = "paint", key = k}) &&
				apply_step(&s, Action{op = "release", c = 0}) &&
				apply_step(&s, Action{op = "release", c = 1}) && pc.pending_drop_count(&s.core) == 1
			if target == "discarded" {
				s.discarded.allocator = {deny_proc, &deny}
				held = held && !apply_step(&s, Action{op = "discard"}) && pc.retired_count(&s.core) == 1 && len(s.discarded) == 0
				deny.on = false
				drain_retired(&s)
				held = held && pc.retired_count(&s.core) == 0 && len(s.discarded) == 1 && s.discarded[0] == 1
			} else {
				s.delivered.allocator = {deny_proc, &deny}
				held = held && !apply_step(&s, Action{op = "pop"}) && pc.pending_drop_count(&s.core) == 1 && len(s.delivered) == 0
				deny.on = false
				held = held && apply_step(&s, Action{op = "pop"}) && len(s.delivered) == 3 && s.delivered[0] == 0 &&
					s.delivered[1] == 1 && s.delivered[2] == int(pc.Evict_Reason.Source_Released)
			}
		}
		held = held && deny.refused > 0
		cleanup(&s)
		if !held || len(track.allocation_map) != 0 || len(track.bad_free_array) != 0 {
			fmt.eprintln("pdf_cache replay: refused", target, "record: held", held, "leaks", len(track.allocation_map), "bad frees", len(track.bad_free_array))
			return false
		}
	}
	return true
}

// Refuses every allocation of the demand union and of the action keys in turn.
decode_control :: proc() -> bool {
	defer free_all(context.temp_allocator)
	key := q.Value(q.Record([]q.Record_Field{{"src", q.Big_Int("1")}, {"pg", q.Big_Int("0")}, {"lod", q.Big_Int("0")}, {"w", q.Big_Int("1")}}))
	other := q.Value(q.Record([]q.Record_Field{{"src", q.Big_Int("1")}, {"pg", q.Big_Int("0")}, {"lod", q.Big_Int("0")}, {"w", q.Big_Int("2")}}))
	consumer := q.Value(q.Record([]q.Record_Field{{"alive", true}, {"vis", true}, {"dem", q.Set([]q.Value{key, other})}}))
	consumers := q.Value(q.List([]q.Value{consumer, consumer}))
	fields, fields_err := make([]q.Record_Field, len(VARS), context.temp_allocator)
	if fields_err != nil {
		return false
	}
	for name, i in VARS {
		fields[i] = {name, q.Big_Int("0")}
		switch name {
		case "op":
			fields[i].value = string("set_demand")
		case "in_keys":
			fields[i].value = q.Set([]q.Value{key, other})
		case "in_vis":
			fields[i].value = true
		case "in_key":
			fields[i].value = key
		case "srcs":
			fields[i].value = q.List([]q.Value{q.Big_Int("1"), q.Big_Int("1")})
		}
	}
	for target in ([2]string{"union", "action"}) {
		for n := 0; ; n += 1 {
			// lifetime: this iteration owns deny; nothing decoded through it is kept.
			deny := Deny{backing = context.temp_allocator, on = true, left = n}
			a := mem.Allocator{deny_proc, &deny}
			cons: [2]Consumer_View
			complete: bool
			failed: bool
			if target == "union" {
				out, err := decode_demanded(consumers, a, &cons)
				failed = err != nil
				complete = !failed && len(out) == 2 && out[0] == 0 && out[1] == 1
			} else {
				out, err := decode_action(q.Record(fields[:]), a)
				failed = err != nil
				complete = !failed && len(out.keys) == 2
			}
			if deny.refused == 0 {
				if !complete || n == 0 {
					fmt.eprintln("pdf_cache replay:", target, "decode control did not reach a full decode")
					return false
				}
				break
			}
			if !failed {
				fmt.eprintln("pdf_cache replay: refused", target, "allocation", n, "decoded a shortened value")
				return false
			}
		}
	}
	return true
}

// A core holding a pending drop and a cancelled job, compared with a state expecting neither:
// every refusal of the comparison's own storage must be a named failure, never a match.
comparison_control :: proc() -> bool {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	s: State
	k0, k1 := key_from_code(0), key_from_code(1)
	held := apply_init(&s, Action{op = "init", n = 2, bb = 4, srcs = {1, 1}}) &&
		apply_step(&s, Action{op = "set_demand", keys = []pc.Cache_Key{k0, k1}}) &&
		apply_step(&s, Action{op = "start"}) &&
		apply_step(&s, Action{op = "complete", key = k0, gen = 1, bytes = 1}) &&
		apply_step(&s, Action{op = "paint", key = k0}) &&
		apply_step(&s, Action{op = "set_demand"}) &&
		apply_step(&s, Action{op = "release", c = 0}) &&
		apply_step(&s, Action{op = "release", c = 1})
	named := 0
	kept := context.temp_allocator
	for n := 0; held; n += 1 {
		diffs: [dynamic]q.Field_Diff
		// lifetime: this iteration owns deny; kept is restored before it ends.
		deny := Deny{backing = kept, on = true, left = n, once = true}
		context.temp_allocator = {deny_proc, &deny}
		matched := compare(&s, Expected{op = s.op}, &diffs)
		context.temp_allocator = kept
		storage, drops, cancelled := false, false, false
		for d in diffs {
			storage |= d.field == "replay_storage"
			drops |= d.field == "drops"
			cancelled |= d.field == "cancelled"
		}
		delete(diffs)
		held = !matched
		if storage {
			named += 1
		}
		if deny.refused == 0 {
			held = held && !storage && drops && cancelled
			break
		}
	}
	held = held && named == 2
	cleanup(&s)
	if !held || len(track.allocation_map) != 0 || len(track.bad_free_array) != 0 {
		fmt.eprintln("pdf_cache replay: refused comparison storage: held", held, "named", named, "leaks", len(track.allocation_map))
		return false
	}
	return true
}

// Sixteen keys and the deliberate duplicate fill the fixed demand storage; one more is refused.
demand_control :: proc() -> bool {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	s: State
	keys: [UNIVERSE + 1]pc.Cache_Key
	for code in 0 ..< UNIVERSE {
		keys[code] = key_from_code(code)
	}
	keys[UNIVERSE] = keys[0]
	held := apply_init(&s, Action{op = "init", n = 2, bb = 4, srcs = {1, 2}}) &&
		apply_step(&s, Action{op = "set_demand", keys = keys[:UNIVERSE]})
	// The first consumer keeps the eight keys of its own source.
	held = held && len(s.core.consumers[0].demand) == UNIVERSE / 2
	held = held && !apply_step(&s, Action{op = "set_demand", keys = keys[:]}) && len(s.core.consumers[0].demand) == UNIVERSE / 2
	cleanup(&s)
	return held && len(track.allocation_map) == 0 && len(track.bad_free_array) == 0
}

main :: proc() {
	if !ownership_control() || !record_control() || !decode_control() || !comparison_control() || !demand_control() {
		os.exit(2)
	}
	if !negative_control() {
		fmt.eprintln("pdf_cache replay: negative control failed to detect a tampered expected field")
		os.exit(2)
	}
	driver := q.Driver(State, Expected, Action) {
		name            = "pdf_cache",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	os.exit(q.run_cli(driver))
}
