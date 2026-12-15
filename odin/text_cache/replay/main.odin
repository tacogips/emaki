package main

// Replay of odin/text_cache/cache.qnt ITF traces against the production store.
//
// The only inputs to the implementation are the decoded action fields (op and
// its integers). Nothing from the expected state is ever copied into the
// implementation. After the initial state and every step the comparison reads
// the cache through its public fields and compares status, epoch, identities,
// visibility, parent edges, pins, ticket slots, vault tickets, charges, index
// capacity and the hit, miss and eviction counters, and checks an independent
// allocator ledger against the charged bytes.
//
// `replay constants` prints the two fixed per-node charges (node size plus
// cloned key bytes) that the checker substitutes into the model before
// generating traces, so the model's budget arithmetic is the production one.
//
// Failure injection: fl = 1 fails the node allocation, fl = 2 fails the
// allocation of the replacement bucket array (the only allocation whose size
// equals the next capacity times the pointer size).

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import tc ".."
import q "../../../vendor/raven/quint-odin"

LIM_ID :: 6
LIM_SLOTS :: 3
PTR :: 8

LIMITS :: tc.Limits {
	epoch       = 4,
	serial      = 10,
	pins        = 2,
	entry_id    = 6,
	edges       = 2,
	tickets     = LIM_SLOTS,
	min_buckets = 1,
}

// ---------------------------------------------------------------------------
// Payload and allocator ledger

Payload :: struct {
	data: []u8,
}

payload_destroy :: proc(p: ^Payload, a: runtime.Allocator) {
	if len(p.data) > 0 {
		delete(p.data, a)
	}
	p^ = {}
}

payload_cost :: proc(p: ^Payload) -> tc.Cost {
	return tc.Cost{u64(len(p.data)), u64(len(p.data)) * 2}
}

Cache :: tc.Cache(Payload, Payload)
Node :: tc.Node(Payload, Payload)

Probe :: struct {
	backing:    runtime.Allocator,
	live:       map[rawptr]int,
	live_bytes: int,
	fail_size:  int, // fail the next allocation of exactly this size (0 = off)
}

probe_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	probe := (^Probe)(data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if probe.fail_size != 0 && size == probe.fail_size {
			probe.fail_size = 0
			return nil, .Out_Of_Memory
		}
		out, err := probe.backing.procedure(probe.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil && size > 0 {
			probe.live[raw_data(out)] = size
			probe.live_bytes += size
		}
		return out, err
	case .Free:
		if old_memory != nil {
			probe.live_bytes -= probe.live[old_memory]
			delete_key(&probe.live, old_memory)
		}
		return probe.backing.procedure(probe.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		before := probe.live[old_memory]
		out, err := probe.backing.procedure(probe.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil {
			delete_key(&probe.live, old_memory)
			probe.live[raw_data(out)] = size
			probe.live_bytes += size - before
		}
		return out, err
	case .Free_All, .Query_Features, .Query_Info:
		return probe.backing.procedure(probe.backing.data, mode, size, alignment, old_memory, old_size, loc)
	}
	return nil, .Mode_Not_Implemented
}

// ---------------------------------------------------------------------------
// Keys

Key_Store :: struct {
	runs: [1]tc.Run_Key,
}

shape_key :: proc(k: int, ks: ^Key_Store) -> tc.Shape_Key {
	text := "s0" if k == 0 else "s1"
	ks.runs[0] = tc.Run_Key {
		len    = 2,
		weight = 400,
		color  = {0, 0, 0, 1},
	}
	size := f32(14)
	if k == 2 {
		size = math.nan_f32()
	}
	return tc.Shape_Key{text = text, family = "f", size = size, weight = 400, runs = ks.runs[:], scale_x = 1, scale_y = 1}
}

layout_key :: proc(w: int) -> tc.Layout_Key {
	if w == 3 {
		return tc.Layout_Key{wrap = true, width = math.nan_f32()}
	}
	return tc.Layout_Key{wrap = true, width = f32(100 * (w + 1))}
}

// The constant part of a node's charge, matching the model's SHAPE_BASE and
// LAYOUT_BASE.
shape_base :: proc() -> int {
	return size_of(Node) + 2 + 1 + size_of(tc.Run_Key)
}

layout_base :: proc() -> int {
	return size_of(Node)
}

// ---------------------------------------------------------------------------
// Typed action and expected state

Action :: struct {
	op:             string,
	a1, a2, a3, fl: int,
}

Ent :: struct {
	k, sk, wk, par: int,
	vis:            bool,
	pins, edges:    int,
	last, chg:      int,
}

Slot_Row :: struct {
	serial, ent: int,
}

Handle_Row :: struct {
	slot, serial, owner, ent: int,
}

Expected :: struct {
	op, st:                                           string,
	ready:                                            bool,
	budget, owner, epoch, next_id, serial, cap:       int,
	ents:                                             []Ent,
	slots:                                            []Slot_Row,
	vault:                                            []Handle_Row,
	hs, ms, hl, ml, ev:                               int,
}

VARS := []string {
	"op", "a1", "a2", "a3", "fl", "st", "ready", "budget", "owner", "epoch", "next_id", "serial", "cap",
	"ents", "slots", "vault", "hs", "ms", "hl", "ml", "ev",
}

int_of :: proc(row: q.Record, name: string) -> (int, q.Decode_Error) {
	return q.expect_int(q.field_value(row, name), int)
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.a1 = int_of(row, "a1") or_return
	r.a2 = int_of(row, "a2") or_return
	r.a3 = int_of(row, "a3") or_return
	r.fl = int_of(row, "fl") or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.st = q.expect_string(q.field_value(row, "st")) or_return
	r.ready = q.expect_bool(q.field_value(row, "ready")) or_return
	r.budget = int_of(row, "budget") or_return
	r.owner = int_of(row, "owner") or_return
	r.epoch = int_of(row, "epoch") or_return
	r.next_id = int_of(row, "next_id") or_return
	r.serial = int_of(row, "serial") or_return
	r.cap = int_of(row, "cap") or_return
	r.hs = int_of(row, "hs") or_return
	r.ms = int_of(row, "ms") or_return
	r.hl = int_of(row, "hl") or_return
	r.ml = int_of(row, "ml") or_return
	r.ev = int_of(row, "ev") or_return

	ents := q.expect_list(q.field_value(row, "ents")) or_return
	r.ents = q.alloc_slice(Ent, len(ents), a) or_return
	for item, i in ents {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, {"k", "sk", "wk", "par", "vis", "pins", "edges", "last", "chg"}) or_return
		r.ents[i].k = int_of(rec, "k") or_return
		r.ents[i].sk = int_of(rec, "sk") or_return
		r.ents[i].wk = int_of(rec, "wk") or_return
		r.ents[i].par = int_of(rec, "par") or_return
		r.ents[i].vis = q.expect_bool(q.field_value(rec, "vis")) or_return
		r.ents[i].pins = int_of(rec, "pins") or_return
		r.ents[i].edges = int_of(rec, "edges") or_return
		r.ents[i].last = int_of(rec, "last") or_return
		r.ents[i].chg = int_of(rec, "chg") or_return
	}
	slots := q.expect_list(q.field_value(row, "slots")) or_return
	r.slots = q.alloc_slice(Slot_Row, len(slots), a) or_return
	for item, i in slots {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, {"serial", "ent"}) or_return
		r.slots[i].serial = int_of(rec, "serial") or_return
		r.slots[i].ent = int_of(rec, "ent") or_return
	}
	vault := q.expect_list(q.field_value(row, "vault")) or_return
	r.vault = q.alloc_slice(Handle_Row, len(vault), a) or_return
	for item, i in vault {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, {"slot", "serial", "owner", "ent"}) or_return
		r.vault[i].slot = int_of(rec, "slot") or_return
		r.vault[i].serial = int_of(rec, "serial") or_return
		r.vault[i].owner = int_of(rec, "owner") or_return
		r.vault[i].ent = int_of(rec, "ent") or_return
	}
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

Held :: struct {
	ticket: tc.Ticket,
	ent:    int, // entry id at issuance
	rel:    int, // owner relative to the first init of the trace
}

State :: struct {
	probe:      Probe,
	a:          runtime.Allocator,
	cache:      Cache,
	started:    bool,
	owner_base: u64,
	owner_rel:  int,
	vault:      [dynamic]Held,
	st:         string,
}

status_name :: proc(status: tc.Status) -> string {
	switch status {
	case .Ok:
		return "ok"
	case .Hit:
		return "hit"
	case .Miss:
		return "miss"
	case .Invalid:
		return "invalid"
	case .Duplicate:
		return "duplicate"
	case .Stale:
		return "stale"
	case .Retired_Parent:
		return "retired_parent"
	case .No_Room:
		return "no_room"
	case .Zero_Budget:
		return "zero_budget"
	case .Out_Of_Memory:
		return "oom"
	case .Exhausted:
		return "exhausted"
	case .Busy:
		return "busy"
	case .Bad_Cost:
		return "bad_cost"
	}
	return "?"
}

do_init :: proc(s: ^State, budget: int) -> bool {
	status := tc.init(&s.cache, s.a, u64(budget), payload_destroy, payload_destroy, payload_cost, payload_cost, LIMITS)
	if status != .Ok {
		return false
	}
	if !s.started {
		s.started = true
		s.owner_base = s.cache.owner - 1
	}
	s.owner_rel = int(s.cache.owner - s.owner_base)
	s.st = "ok"
	return true
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	s.a = runtime.Allocator{probe_proc, &s.probe}
	s.probe.backing = context.allocator
	s.probe.live = make(map[rawptr]int, 64, context.allocator)
	s.vault = make([dynamic]Held, 0, 16, context.allocator)
	return a.op == "init" && do_init(s, a.a1)
}

// After a successful issuance, remember the real ticket and the entry it pins.
remember :: proc(s: ^State, ticket: tc.Ticket) {
	node := s.cache.slots[ticket.slot].node
	append(&s.vault, Held{ticket, int(node.id), s.owner_rel})
}

// Arms the failure for fl = 2: the replacement array is the allocation of the
// doubled capacity (or the minimum capacity of an empty index).
arm :: proc(s: ^State, fl: int) {
	s.probe.fail_size = 0
	switch fl {
	case 1:
		s.probe.fail_size = size_of(Node)
	case 2:
		grown := max(2 * len(s.cache.buckets), 1)
		s.probe.fail_size = grown * PTR
	}
}

payload_for :: proc(s: ^State, c: int) -> Payload {
	data, err := make([]u8, c, s.a)
	if err != nil {
		return {}
	}
	return Payload{data}
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	c := &s.cache
	switch a.op {
	case "assert":
		// Compare the complete cache and previous result without another call.
		return a.a1 == 0 && a.a2 == 0 && a.a3 == 0 && a.fl == 0
	case "init":
		return do_init(s, a.a1)
	case "begin":
		s.st = status_name(tc.begin_frame(c))
	case "acq_shape":
		if a.a1 < 0 || a.a1 > 2 {
			return false
		}
		ks: Key_Store
		ticket, status := tc.acquire_shape(c, shape_key(a.a1, &ks))
		if status == .Hit {
			remember(s, ticket)
		}
		s.st = status_name(status)
	case "acq_layout":
		if a.a1 < 0 || a.a1 >= len(s.vault) || a.a2 < 0 || a.a2 > 3 {
			return false
		}
		ticket, status := tc.acquire_layout(c, s.vault[a.a1].ticket, layout_key(a.a2))
		if status == .Hit {
			remember(s, ticket)
		}
		s.st = status_name(status)
	case "pub_shape":
		if a.a1 < 0 || a.a1 > 2 || a.a3 < 1 || a.a3 > 2 || a.fl < 0 || a.fl > 2 {
			return false
		}
		ks: Key_Store
		payload := payload_for(s, a.a3)
		arm(s, a.fl)
		ticket, status := tc.publish_shape(c, shape_key(a.a1, &ks), &payload, payload_cost(&payload))
		s.probe.fail_size = 0
		if status == .Ok {
			remember(s, ticket)
		} else {
			payload_destroy(&payload, s.a)
		}
		s.st = status_name(status)
	case "pub_layout":
		if a.a1 < 0 || a.a1 >= len(s.vault) || a.a2 < 0 || a.a2 > 3 || a.a3 < 1 || a.a3 > 2 || a.fl < 0 || a.fl > 2 {
			return false
		}
		payload := payload_for(s, a.a3)
		arm(s, a.fl)
		ticket, status := tc.publish_layout(c, s.vault[a.a1].ticket, layout_key(a.a2), &payload, payload_cost(&payload))
		s.probe.fail_size = 0
		if status == .Ok {
			remember(s, ticket)
		} else {
			payload_destroy(&payload, s.a)
		}
		s.st = status_name(status)
	case "release":
		if a.a1 < 0 || a.a1 >= len(s.vault) {
			return false
		}
		s.st = status_name(tc.release(c, s.vault[a.a1].ticket))
	case "invalidate":
		if a.a1 < 0 || a.a1 > 2 {
			return false
		}
		ks: Key_Store
		s.st = status_name(tc.invalidate_shape(c, shape_key(a.a1, &ks)))
	case "clear":
		s.st = status_name(tc.clear_all(c))
	case "destroy":
		s.st = status_name(tc.destroy(c))
	case:
		return false
	}
	return true
}

// ---------------------------------------------------------------------------
// Comparison

find_node :: proc(c: ^Cache, id: int) -> ^Node {
	for node := c.head; node != nil; node = node.all_next {
		if int(node.id) == id {
			return node
		}
	}
	return nil
}

shape_index :: proc(node: ^Node) -> int {
	return 0 if node.skey.text == "s0" else 1
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	c := &s.cache
	ok := true
	ok = q.check_field(diffs, "st", e.st, s.st) && ok
	ok = q.check_field(diffs, "ready", e.ready, c.ready) && ok
	ok = q.check_field(diffs, "budget", e.budget, int(c.budget)) && ok
	ok = q.check_field(diffs, "owner", e.owner, s.owner_rel) && ok
	ok = q.check_field(diffs, "epoch", e.epoch, int(c.epoch)) && ok
	ok = q.check_field(diffs, "next_id", e.next_id, int(c.next_id)) && ok
	ok = q.check_field(diffs, "serial", e.serial, int(c.ticket_serial)) && ok
	ok = q.check_field(diffs, "cap", e.cap, len(c.buckets)) && ok
	ok = q.check_field(diffs, "hs", e.hs, int(c.stats.shape_hits)) && ok
	ok = q.check_field(diffs, "ms", e.ms, int(c.stats.shape_misses)) && ok
	ok = q.check_field(diffs, "hl", e.hl, int(c.stats.layout_hits)) && ok
	ok = q.check_field(diffs, "ml", e.ml, int(c.stats.layout_misses)) && ok
	ok = q.check_field(diffs, "ev", e.ev, int(c.stats.evictions)) && ok

	// Entries by identity.
	if !q.check_field(diffs, "ents/len", len(e.ents), LIM_ID) {
		return false
	}
	charges := 0
	live_nodes := 0
	for id in 1 ..= LIM_ID {
		want := e.ents[id - 1]
		node := find_node(c, id)
		have: Ent
		if node != nil {
			live_nodes += 1
			have.k = 1 if node.kind == .Shape else 2
			if node.kind == .Shape {
				have.sk = shape_index(node)
			} else {
				have.sk = shape_index(node.parent)
				have.wk = int(node.lkey.width / 100) - 1
				have.par = int(node.parent.id)
			}
			have.vis = node.visible
			have.pins = int(node.pins)
			have.edges = int(node.edges)
			have.last = int(node.last_epoch)
			have.chg = int(node.charge)
		}
		charges += have.chg
		ok = q.check_field(diffs, fmt.tprintf("ents[%d]", id), want, have) && ok
	}
	// No node outside the model's id range.
	count := 0
	for node := c.head; node != nil; node = node.all_next {
		count += 1
	}
	ok = q.check_field(diffs, "node count", live_nodes, count) && ok

	// Ticket slots.
	if q.check_field(diffs, "slots/len", len(e.slots), LIM_SLOTS) {
		for i in 0 ..< LIM_SLOTS {
			have := Slot_Row{}
			if c.slots[i].live {
				have = Slot_Row{int(c.slots[i].serial), int(c.slots[i].node.id)}
			}
			ok = q.check_field(diffs, fmt.tprintf("slots[%d]", i), e.slots[i], have) && ok
		}
	} else {
		ok = false
	}

	// Every ticket ever issued: slot, serial, owner and the entry it pinned.
	if q.check_field(diffs, "vault/len", len(e.vault), len(s.vault)) {
		for held, i in s.vault {
			have := Handle_Row{int(held.ticket.slot), int(held.ticket.serial), held.rel, held.ent}
			ok = q.check_field(diffs, fmt.tprintf("vault[%d]", i), e.vault[i], have) && ok
		}
	} else {
		ok = false
	}

	// Charges and the independent allocator ledger.
	stats := tc.stats(c)
	ok = q.check_field(diffs, "retained", charges + len(c.buckets) * PTR, int(stats.retained)) && ok
	ok = q.check_field(diffs, "ledger", s.probe.live_bytes, int(stats.odin_bytes + stats.index_bytes)) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	for held in s.vault {
		tc.release(&s.cache, held.ticket) // stale tickets are rejected harmlessly
	}
	if s.cache.ready {
		tc.destroy(&s.cache)
	}
	delete(s.vault)
	delete(s.probe.live)
	s^ = {}
}

main :: proc() {
	if len(os.args) == 2 && os.args[1] == "constants" {
		fmt.printfln("SHAPE_BASE=%d LAYOUT_BASE=%d", shape_base(), layout_base())
		os.exit(0)
	}
	driver := q.Driver(State, Expected, Action) {
		name            = "text_cache",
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
