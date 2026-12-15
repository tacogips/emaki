#+build darwin
package main

// Replay of odin/sprite_cache/cache.qnt ITF traces against the production cache.
//
// The only inputs to the implementation are the decoded action fields (op and a1, a2, a3, fl).
// Nothing from the expected state is ever copied into the implementation. After the initial
// state and every step the comparison reads the cache through its public API and compares the
// status, readiness, mode, phase, last and active frame ids, retained bytes, hit, admission,
// eviction and make counters, the ordered residents with their key, fake handle identity, slot
// pins and protection, and the fake backend's identity counter and destroy history. It also runs
// the independent audit, checks that every sprite the fake made and did not destroy is resident
// and that a closed cache holds no allocation.
//
// Failure injection: fl = 1 refuses the backend, fl = 2 refuses it with an allocation stage,
// fl = 3 fails the next cache allocation (the key clone); for init fl = 1 fails the first one.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import sc ".."
import gtext "../../../vendor/gekko/text"
import q "../../../vendor/raven/quint-odin"

CAP :: 3
MAXB :: 300
SLOTS_N :: 2
NKEYS :: 5
HANDLES :: 512

KEY_TEXT := [NKEYS]string{"k0", "k1", "k2", "k3", "k4"}
KEY_CHARGE := [NKEYS]int{100, 100, 200, 0, 400}

key_of :: proc(k: int) -> sc.Key {
	if k >= 0 && k < NKEYS {
		return sc.Key{text = KEY_TEXT[k], size = 10, rgba = {1, 1, 1, 1}, scale = {1, 1}}
	}
	return sc.Key{text = "k5", size = 0, rgba = {1, 1, 1, 1}, scale = {1, 1}} // the invalid key
}

key_index :: proc(text: string) -> int {
	for t, i in KEY_TEXT {
		if t == text {
			return i
		}
	}
	return -1
}

// ---------------------------------------------------------------------------
// Fake backend and allocator ledger

Fake :: struct {
	next:      int,
	destroyed: int,
	bad:       int,
	alive:     [HANDLES]bool,
	order:     [HANDLES]int,
	refuse:    bool,
	stage:     sc.Failure,
}

fake_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: sc.Made, ok: bool) {
	f := (^Fake)(user)
	if f.refuse {
		return {}, false
	}
	k := key_index(text)
	if k < 0 || f.next + 1 >= HANDLES {
		f.bad += 1
		return {}, false
	}
	f.next += 1
	f.alive[f.next] = true
	return sc.Made{sprite = gtext.Sprite{ready = true, left = f.next}, bytes = KEY_CHARGE[k], ascent = 10, descent = 3, advance = f64(len(text)) * 7}, true
}

fake_destroy :: proc(user: rawptr, sprite: ^gtext.Sprite) {
	f := (^Fake)(user)
	h := sprite.left
	if h <= 0 || h >= HANDLES || !f.alive[h] {
		f.bad += 1
		return
	}
	f.alive[h] = false
	f.order[f.destroyed] = h
	f.destroyed += 1
	sprite^ = {}
}

fake_failure :: proc(user: rawptr) -> sc.Failure {
	return (^Fake)(user).stage
}

Probe :: struct {
	backing:  runtime.Allocator,
	attempts: int,
	fail_at:  int,
	live:     int, // successful allocations not yet freed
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
	p := (^Probe)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		n := p.attempts
		p.attempts += 1
		if n == p.fail_at {
			return nil, .Out_Of_Memory
		}
		out, err := p.backing.procedure(p.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil && size > 0 {
			p.live += 1
		}
		return out, err
	case .Free:
		if old_memory != nil {
			p.live -= 1
		}
	}
	return p.backing.procedure(p.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---------------------------------------------------------------------------
// Typed action and expected state

Action :: struct {
	op:             string,
	a1, a2, a3, fl: int,
}

Ent :: struct {
	k, h, p0, p1: int,
	s:            bool,
}

Expected :: struct {
	op, st:                                                    string,
	ready:                                                     bool,
	mode, phase, last_id, active, bytes, hits, adm, evi:       int,
	att, suc, made:                                            int,
	gone:                                                      []int,
	ord:                                                       []Ent,
}

VARS := []string {
	"ready", "mode", "ord", "phase", "last_id", "active", "bytes", "hits", "adm", "evi", "att", "suc", "made",
	"gone", "op", "st", "a1", "a2", "a3", "fl",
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
	r.mode = int_of(row, "mode") or_return
	r.phase = int_of(row, "phase") or_return
	r.last_id = int_of(row, "last_id") or_return
	r.active = int_of(row, "active") or_return
	r.bytes = int_of(row, "bytes") or_return
	r.hits = int_of(row, "hits") or_return
	r.adm = int_of(row, "adm") or_return
	r.evi = int_of(row, "evi") or_return
	r.att = int_of(row, "att") or_return
	r.suc = int_of(row, "suc") or_return
	r.made = int_of(row, "made") or_return
	gone := q.expect_list(q.field_value(row, "gone")) or_return
	r.gone = q.alloc_slice(int, len(gone), a) or_return
	for item, i in gone {
		r.gone[i] = q.expect_int(item, int) or_return
	}
	ord := q.expect_list(q.field_value(row, "ord")) or_return
	r.ord = q.alloc_slice(Ent, len(ord), a) or_return
	for item, i in ord {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, {"k", "h", "p0", "p1", "s"}) or_return
		r.ord[i].k = int_of(rec, "k") or_return
		r.ord[i].h = int_of(rec, "h") or_return
		r.ord[i].p0 = int_of(rec, "p0") or_return
		r.ord[i].p1 = int_of(rec, "p1") or_return
		r.ord[i].s = q.expect_bool(q.field_value(rec, "s")) or_return
	}
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	f:      Fake,
	p:      Probe,
	c:      sc.Cache,
	st:     string,
	frame:  sc.Frame_Id, // the id the last successful begin returned
	addr:   [NKEYS]^sc.Entry, // entry address last observed per key
	addr_h: [NKEYS]int, // and the fake handle it held
	// The identity returned by the last action when it was an acquire; cleared by every action.
	acquired:   bool,
	last_entry: ^sc.Entry,
}

status_name :: proc(status: sc.Status) -> string {
	switch status {
	case .Ok:
		return "ok"
	case .Invalid:
		return "invalid"
	case .State:
		return "state"
	case .Exhausted:
		return "exhausted"
	case .Busy:
		return "busy"
	case .Limit:
		return "limit"
	case .Allocation:
		return "allocation"
	case .Failed:
		return "failed"
	}
	return "?"
}

backend :: proc(s: ^State) -> sc.Backend {
	return sc.Backend{user = &s.f, make = fake_make, destroy = fake_destroy, failure = fake_failure}
}

do_init :: proc(s: ^State, mode, fl: int) -> sc.Status {
	policy := sc.Policy {
		mode = .Slots,
		slots = SLOTS_N,
	}
	if mode == 1 {
		policy = sc.Policy {
			mode = .Frame,
		}
	}
	s.p.fail_at = s.p.attempts if fl == 1 else -1
	status := sc.init(&s.c, backend(s), sc.Limits{CAP, MAXB}, policy, runtime.Allocator{procedure = probe_proc, data = &s.p})
	s.p.fail_at = -1
	return status
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	s.p = Probe {
		backing = context.allocator,
		fail_at = -1,
	}
	if a.op != "init" || (a.a1 != 0 && a.a1 != 1) {
		return false
	}
	status := do_init(s, a.a1, 0)
	s.st = status_name(status)
	return status == .Ok
}

arm :: proc(s: ^State, fl: int) {
	switch fl {
	case 1:
		s.f.refuse, s.f.stage = true, .None
	case 2:
		s.f.refuse, s.f.stage = true, .Allocation
	case 3:
		s.p.fail_at = s.p.attempts
	}
}

disarm :: proc(s: ^State) {
	s.f.refuse, s.f.stage = false, .None
	s.p.fail_at = -1
}

frame_id :: proc(s: ^State, sel: int) -> (sc.Frame_Id, bool) {
	switch sel {
	case 0:
		return s.frame, true
	case 1:
		return 0, true
	case 2:
		return s.frame + 1, true
	}
	return 0, false
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	c := &s.c
	s.acquired, s.last_entry = false, nil
	switch a.op {
	case "assert":
		return a.a1 == 0 && a.a2 == 0 && a.a3 == 0 && a.fl == 0
	case "init":
		if (a.a1 != 0 && a.a1 != 1) || a.fl < 0 || a.fl > 3 {
			return false
		}
		s.st = status_name(do_init(s, a.a1, a.fl))
	case "acq_slot":
		if a.a1 < 0 || a.a1 > NKEYS || a.fl < 0 || a.fl > 3 {
			return false
		}
		arm(s, a.fl)
		status: sc.Status
		s.last_entry, status = sc.acquire_slot(c, key_of(a.a1), a.a2)
		s.acquired = true
		disarm(s)
		s.st = status_name(status)
	case "rel_slot":
		if a.a1 < 0 || a.a1 > NKEYS {
			return false
		}
		found: ^sc.Entry // nil for a key that is not resident
		for e in c.entries {
			if a.a1 < NKEYS && e.text == KEY_TEXT[a.a1] {
				found = e
			}
		}
		s.st = "ok" if sc.release_slot(c, found, a.a2) else "none"
	case "begin":
		id, status := sc.begin_frame(c)
		if status == .Ok {
			s.frame = id
		}
		s.st = status_name(status)
	case "acq_frame":
		id, ok := frame_id(s, a.a3)
		if !ok || a.a1 < 0 || a.a1 > NKEYS || a.fl < 0 || a.fl > 3 {
			return false
		}
		arm(s, a.fl)
		status: sc.Status
		s.last_entry, status = sc.acquire_frame(c, id, key_of(a.a1))
		s.acquired = true
		disarm(s)
		s.st = status_name(status)
	case "abort", "seal", "discard", "submit", "complete":
		id, ok := frame_id(s, a.a3)
		if !ok {
			return false
		}
		status: sc.Status
		switch a.op {
		case "abort":
			status = sc.abort_frame(c, id)
		case "seal":
			status = sc.seal_frame(c, id)
		case "discard":
			status = sc.discard_frame(c, id)
		case "submit":
			status = sc.submit_frame(c, id)
		case "complete":
			status = sc.complete_frame(c, id)
		}
		s.st = status_name(status)
	case "destroy":
		s.st = "ok" if sc.destroy(c) else "refused"
	case:
		return false
	}
	return true
}

// ---------------------------------------------------------------------------
// Comparison

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	c := &s.c
	ok := true
	ok = q.check_field(diffs, "st", e.st, s.st) && ok
	ok = q.check_field(diffs, "ready", e.ready, c.ready) && ok
	ok = q.check_field(diffs, "mode", e.mode, int(sc.mode_of(c))) && ok
	ok = q.check_field(diffs, "phase", e.phase, int(sc.phase(c))) && ok
	ok = q.check_field(diffs, "last_id", e.last_id, int(sc.last_frame(c))) && ok
	ok = q.check_field(diffs, "active", e.active, int(sc.active_frame(c))) && ok
	stats := sc.stats(c)
	ok = q.check_field(diffs, "ready/stats", e.ready, stats.ready) && ok
	ok = q.check_field(diffs, "bytes", e.bytes, stats.bytes) && ok
	ok = q.check_field(diffs, "hits", e.hits, int(stats.hits)) && ok
	ok = q.check_field(diffs, "adm", e.adm, int(stats.admissions)) && ok
	ok = q.check_field(diffs, "evi", e.evi, int(stats.evictions)) && ok
	ok = q.check_field(diffs, "att", e.att, int(stats.make_attempts)) && ok
	ok = q.check_field(diffs, "suc", e.suc, int(stats.make_successes)) && ok
	ok = q.check_field(diffs, "made", e.made, s.f.next) && ok
	// The destroy history survives cache destruction.
	if q.check_field(diffs, "gone/len", len(e.gone), s.f.destroyed) {
		for h, i in e.gone {
			ok = q.check_field(diffs, fmt.tprintf("gone[%d]", i), h, s.f.order[i]) && ok
		}
	} else {
		ok = false
	}
	// Ordered residents, oldest first.
	buf: [8]^sc.Entry
	n, listed := sc.ordered_entries(c, buf[:])
	// A closed cache lists nothing and says so.
	ok = q.check_field(diffs, "ord/listed", e.ready, listed) && ok
	if !q.check_field(diffs, "ord/len", len(e.ord), n) || n > len(buf) {
		return false
	}
	alive := 0
	for h in 1 ..< HANDLES {
		if s.f.alive[h] {
			alive += 1
		}
	}
	for i in 0 ..< n {
		en := buf[i]
		have := Ent {
			k = key_index(en.text),
			h = en.sprite.left,
		}
		if len(en.pins) == SLOTS_N {
			have.p0, have.p1 = int(en.pins[0]), int(en.pins[1])
		}
		protected := sc.is_protected(c, en)
		if sc.mode_of(c) == .Frame {
			have.s = protected
		} else {
			ok = q.check_field(diffs, fmt.tprintf("ord[%d] protected", i), have.p0 + have.p1 > 0, protected) && ok
		}
		ok = q.check_field(diffs, fmt.tprintf("ord[%d]", i), e.ord[i], have) && ok
		// Every resident is charged exactly what its fake backend reported.
		if have.k >= 0 {
			ok = q.check_field(diffs, fmt.tprintf("ord[%d] bytes", i), KEY_CHARGE[have.k], en.bytes) && ok
		}
		// A resident keeps its address for as long as it keeps its identity.
		if have.k >= 0 {
			if s.addr_h[have.k] == have.h {
				ok = q.check_field(diffs, fmt.tprintf("ord[%d] address", i), s.addr[have.k], en) && ok
			}
			s.addr[have.k], s.addr_h[have.k] = en, have.h
		}
	}
	// Returned identity: a failed acquire returns nil; a successful one returns the newest
	// resident, whose fake handle is the model's newest handle.
	if s.acquired {
		if e.st == "ok" {
			good := n > 0 && s.last_entry != nil && s.last_entry == buf[n - 1] && s.last_entry.sprite.left == e.ord[n - 1].h
			ok = q.check_field(diffs, "returned identity", true, good) && ok
		} else {
			ok = q.check_field(diffs, "returned identity on failure", true, s.last_entry == nil) && ok
		}
	}
	// Independent accounting: live fake sprites are exactly the residents; a closed cache
	// holds no allocation.
	ok = q.check_field(diffs, "alive sprites", n, alive) && ok
	ok = q.check_field(diffs, "fake misuse", 0, s.f.bad) && ok
	if c.ready {
		audit_ok, why := sc.verify_invariants(c)
		ok = q.check_field(diffs, fmt.tprintf("audit %s", why), true, audit_ok) && ok
	} else {
		ok = q.check_field(diffs, "allocations after close", 0, s.p.live) && ok
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	if s.c.ready {
		for e in s.c.entries {
			for count, slot in e.pins {
				for _ in 0 ..< count {
					_ = sc.release_slot(&s.c, e, slot)
				}
			}
		}
		if s.c.phase != .Idle {
			// Unwind an interrupted frame in order.
			id := sc.active_frame(&s.c)
			_ = sc.abort_frame(&s.c, id)
			_ = sc.discard_frame(&s.c, id)
			_ = sc.complete_frame(&s.c, id)
		}
		_ = sc.destroy(&s.c)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "sprite_cache",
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
