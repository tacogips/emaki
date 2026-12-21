#+test
package markup_cache

// Staged by check.py into a byte-checked copy of the package (production
// sources plus this fragment only) and built once per variant. The single
// test cache_replay replays exactly the trace named by CACHE_ITF through
// the production index transitions (register, probe, prepare_flight,
// resolve_leader, deliver_flight, unpin, invalidate_locked, close_locked,
// destroy+init) on a real State with replay limits (2, 18, 27). Only the
// decoded action inputs drive production; expected fields are only compared.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:sync"
import "core:testing"
import m "../markup"
import q "raven:quint-odin"

Replay_Action :: struct {
	op:                     string,
	act, key, outc, size, ev: int,
}

Replay_Q :: struct {
	k, charge, status: int,
}

Replay_F :: struct {
	used:     bool,
	refs:     int,
	dec:      int,
	fail:     int,
	status:   int,
	has_entry: bool,
	ekey:     int,
	echarge:  int,
	estatus:  int,
	key:      int,
	epoch:    int,
}

Replay_A :: struct {
	phase:      int,
	key:        int,
	epoch:      int,
	flight:     int,
	fail:       int,
	dstat:      int,
	dcharge:    int,
	hasres:     bool,
	ao:         int,
	asize:      int,
	prepfail:   int,
	termfail:   int,
	pendstat:   int,
	pendcharge: int,
	pendfail:   int,
}

Replay_Expected :: struct {
	op:      string,
	epoch:   int,
	closed:  bool,
	ops:     int,
	pins:    int,
	active:  int,
	queue:   []Replay_Q,
	actors:  []Replay_A,
	flights: []Replay_F,
}

REPLAY_VARS := []string{"st", "op", "act", "key", "outc", "sz", "ev"}
REPLAY_M_FIELDS := []string{"epoch", "closed", "ops", "pins", "queue", "active", "actors", "flights"}

replay_bad :: proc(what: string) -> q.Decode_Error {
	return q.Decode_Fault{.Type_Mismatch, what, 0}
}

replay_int :: proc(row: q.Record, name: string) -> (int, q.Decode_Error) {
	return q.expect_int(q.field_value(row, name), int)
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Replay_Action, err: q.Decode_Error) {
	q.require_exact_fields(row, REPLAY_VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.act = replay_int(row, "act") or_return
	r.key = replay_int(row, "key") or_return
	r.outc = replay_int(row, "outc") or_return
	r.size = replay_int(row, "sz") or_return
	r.ev = replay_int(row, "ev") or_return
	if r.act < 0 || r.act > 3 || r.key < 0 || r.key > 3 || r.outc < 0 || r.outc > 3 || r.size < 0 || r.size > 3 || r.ev < 0 || r.ev > 2 {
		return r, replay_bad("action input out of domain")
	}
	switch r.op {
	case "init", "invalidate", "close", "destroy_and_reinit", "assert":
		if r.act != 0 || r.key != 0 || r.outc != 0 || r.size != 0 || r.ev != 0 {
			return r, replay_bad("global operation inputs must be 0")
		}
	case "register", "probe", "wake", "release":
		if r.outc != 0 || r.size != 0 || r.ev != 0 {
			return r, replay_bad("operation inputs must be 0")
		}
	case "prepare", "deliver":
		if r.outc != 0 || r.size != 0 {
			return r, replay_bad("operation inputs must be 0")
		}
	case "hostret", "resolve":
		if r.ev != 0 {
			return r, replay_bad("operation inputs must be 0")
		}
	case:
		return r, replay_bad("unknown operation")
	}
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Replay_Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, REPLAY_VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	s := q.expect_record(q.field_value(row, "st")) or_return
	q.require_exact_fields(s, REPLAY_M_FIELDS) or_return
	r.epoch = replay_int(s, "epoch") or_return
	r.closed = q.expect_bool(q.field_value(s, "closed")) or_return
	r.ops = replay_int(s, "ops") or_return
	r.pins = replay_int(s, "pins") or_return
	r.active = replay_int(s, "active") or_return
	if r.epoch < 0 || r.ops < 0 || r.ops > 4 || r.pins < 0 || r.pins > 16 || r.active < -1 || r.active > 3 {
		return r, replay_bad("state counter out of domain")
	}
	ql := q.expect_list(q.field_value(s, "queue")) or_return
	if len(ql) > 4 {
		return r, replay_bad("queue out of domain")
	}
	r.queue = q.alloc_slice(Replay_Q, len(ql), a) or_return
	for item, i in ql {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, {"k", "charge", "status"}) or_return
		r.queue[i].k = replay_int(rec, "k") or_return
		r.queue[i].charge = replay_int(rec, "charge") or_return
		r.queue[i].status = replay_int(rec, "status") or_return
	}
	al := q.expect_list(q.field_value(s, "actors")) or_return
	if len(al) != 4 {
		return r, replay_bad("actors out of domain")
	}
	r.actors = q.alloc_slice(Replay_A, len(al), a) or_return
	for item, i in al {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, {"phase", "key", "epoch", "flight", "fail", "dstat", "dcharge", "hasres", "ao", "asize", "prepfail", "termfail", "pendstat", "pendcharge", "pendfail"}) or_return
		r.actors[i].phase = replay_int(rec, "phase") or_return
		r.actors[i].key = replay_int(rec, "key") or_return
		r.actors[i].epoch = replay_int(rec, "epoch") or_return
		r.actors[i].flight = replay_int(rec, "flight") or_return
		r.actors[i].fail = replay_int(rec, "fail") or_return
		r.actors[i].dstat = replay_int(rec, "dstat") or_return
		r.actors[i].dcharge = replay_int(rec, "dcharge") or_return
		r.actors[i].hasres = q.expect_bool(q.field_value(rec, "hasres")) or_return
		r.actors[i].ao = replay_int(rec, "ao") or_return
		r.actors[i].asize = replay_int(rec, "asize") or_return
		r.actors[i].prepfail = replay_int(rec, "prepfail") or_return
		r.actors[i].termfail = replay_int(rec, "termfail") or_return
		r.actors[i].pendstat = replay_int(rec, "pendstat") or_return
		r.actors[i].pendcharge = replay_int(rec, "pendcharge") or_return
		r.actors[i].pendfail = replay_int(rec, "pendfail") or_return
	}
	fl := q.expect_list(q.field_value(s, "flights")) or_return
	if len(fl) != 4 {
		return r, replay_bad("flights out of domain")
	}
	r.flights = q.alloc_slice(Replay_F, len(fl), a) or_return
	for item, i in fl {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, {"used", "refs", "dec", "fail", "status", "has_entry", "ekey", "echarge", "estatus", "key", "epoch"}) or_return
		r.flights[i].used = q.expect_bool(q.field_value(rec, "used")) or_return
		r.flights[i].refs = replay_int(rec, "refs") or_return
		r.flights[i].dec = replay_int(rec, "dec") or_return
		r.flights[i].fail = replay_int(rec, "fail") or_return
		r.flights[i].status = replay_int(rec, "status") or_return
		r.flights[i].has_entry = q.expect_bool(q.field_value(rec, "has_entry")) or_return
		r.flights[i].ekey = replay_int(rec, "ekey") or_return
		r.flights[i].echarge = replay_int(rec, "echarge") or_return
		r.flights[i].estatus = replay_int(rec, "estatus") or_return
		r.flights[i].key = replay_int(rec, "key") or_return
		r.flights[i].epoch = replay_int(rec, "epoch") or_return
	}
	return r, nil
}

// ---- implementation harness ---------------------------------------------------

REPLAY_LIMITS :: Limits{count = 2, entry = 18, total = 27}
REPLAY_CHARGES := [4]int{0, 9, 18, 19}
REPLAY_SIG := [8]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A}

Replay_Impl :: struct {
	c:           Cache,
	docs:        [2]m.Document,
	cand:        [4]^Entry,
	flight:      [4]^Flight,
	pin:         [4]^Entry,
	pend_entry:  [4]^Entry,
	staged:      [4]m.Result,
	has_staged:  [4]bool,
	akey:        [4]Key,
	aepoch:      [4]u64,
	phase:       [4]int,
	aflight:     [4]int,
	fail:        [4]Failure,
	dstat:       [4]int,
	dcharge:     [4]int,
	hasres:      [4]bool,
	ao:          [4]int,
	asize:       [4]int,
	prep_fail:   [4]Failure,
	term_fail:   [4]Failure,
	pend_stat:   [4]int,
	pend_charge: [4]int,
	pend_fail:   [4]Failure,
	// Snapshots of a flight's published entry, captured while the entry is
	// alive (refs > 0). The production flight slot keeps a dangling entry
	// pointer after the last pin frees an unindexed entry; the model
	// record retains the published values, so comparison uses these.
	fentry_has:    [MAX_OPERATIONS]bool,
	fentry_key:    [MAX_OPERATIONS]int,
	fentry_charge: [MAX_OPERATIONS]int,
	fentry_status: [MAX_OPERATIONS]int,
	host_calls:    int,
	started:     bool,
}

replay_states: int
replay_hosts: int

replay_key :: proc(ki: int) -> Key {
	body := "a"
	if ki % 2 == 1 {
		body = "b"
	}
	return Key{identity = 1, generation = u64(ki / 2 + 1), syntax = .Typst, placement = .Standalone, text = body}
}

key_id :: proc(k: Key) -> int {
	if k.identity != 1 || k.syntax != .Typst || k.placement != .Standalone || k.inline_route {
		return -2
	}
	b: int
	if k.text == "b" {
		b = 1
	} else if k.text != "a" {
		return -2
	}
	if k.generation < 1 || k.generation > 2 {
		return -2
	}
	return int(k.generation - 1) * 2 + b
}

// Production encodes a charge above the entry limit as max(int) (see
// reply_charge in render.odin); the model class for that case is 19.
replay_entry_charge :: proc(e: ^Entry) -> int {
	return e.charge == max(int) ? 19 : e.charge
}

replay_slot :: proc(st: ^State, f: ^Flight) -> int {
	if f == nil {
		return -1
	}
	for i in 0 ..< len(st.flights) {
		if &st.flights[i] == f {
			return i
		}
	}
	return -2
}

replay_reset_actor :: proc(s: ^Replay_Impl, a: int) {
	s.cand[a] = nil
	s.flight[a] = nil
	s.pin[a] = nil
	s.pend_entry[a] = nil
	s.has_staged[a] = false
	s.staged[a] = {}
	s.akey[a] = {}
	s.aepoch[a] = 0
	s.phase[a] = 0
	s.aflight[a] = -1
	s.fail[a] = .None
	s.dstat[a] = -1
	s.dcharge[a] = 0
	s.hasres[a] = false
	s.ao[a] = 0
	s.asize[a] = 0
	s.prep_fail[a] = .None
	s.term_fail[a] = .None
	s.pend_stat[a] = -1
	s.pend_charge[a] = 0
	s.pend_fail[a] = .None
}

Replay_Host :: struct {
	png:      [19]u8,
	pages:    [1]m.Page,
	size:     int,
	rejected: bool,
}

replay_stage_proc :: proc(data: rawptr, req: m.Request, body: string) -> m.Reply {
	h := (^Replay_Host)(data)
	if h.rejected {
		return m.Reply{status = .Rejected}
	}
	for i in 0 ..< len(h.png) {
		h.png[i] = 0
	}
	for i in 0 ..< len(REPLAY_SIG) {
		h.png[i] = REPLAY_SIG[i]
	}
	h.pages[0] = m.Page{png = h.png[:h.size], width = 4, height = 3}
	return m.Reply{status = .Pages, pages = h.pages[:]}
}

stage_result :: proc(s: ^Replay_Impl, ki: int, charge: int, rejected: bool) -> (m.Result, bool) {
	h: Replay_Host
	h.size = charge
	h.rejected = rejected
	res, err := m.render(&s.docs[ki % 2], 0, m.Provider{data = &h, typeset = replay_stage_proc}, s.c.state.allocator)
	if err != .None {
		return {}, false
	}
	return res, true
}

replay_copy :: proc(s: ^Replay_Impl, pin: ^Entry, ki: int) -> bool {
	rp := Replay{reply = entry_reply(pin)}
	prov := m.Provider{data = &rp, typeset = replay_proc}
	res, cerr := m.render(&s.docs[ki % 2], 0, prov, s.c.state.allocator)
	if cerr != .None {
		return false
	}
	m.result_destroy(&res)
	return true
}

apply_init :: proc(s: ^Replay_Impl, a: Replay_Action) -> bool {
	if a.op != "init" || s.started {
		return false
	}
	for i in 0 ..< 2 {
		src := "a" if i == 0 else "b"
		d, err := m.parse(src, context.allocator, .Typst)
		if err != .None {
			return false
		}
		s.docs[i] = d
	}
	if init_with(&s.c, context.allocator, REPLAY_LIMITS) != .None {
		return false
	}
	for i in 0 ..< 4 {
		replay_reset_actor(s, i)
	}
	s.started = true
	return true
}

apply_step :: proc(s: ^Replay_Impl, a: Replay_Action) -> bool {
	if !s.started || s.c.state == nil {
		return false
	}
	st := s.c.state
	alloc := st.allocator
	ai := a.act
	switch a.op {
	case "register":
		replay_reset_actor(s, ai)
		sync.mutex_lock(&st.mu)
		epoch, f := register(st, false)
		sync.mutex_unlock(&st.mu)
		if f != .None {
			s.fail[ai] = f
			return true
		}
		s.phase[ai] = 1
		s.aepoch[ai] = epoch
		s.akey[ai] = replay_key(a.key)
		return true
	case "probe":
		sync.mutex_lock(&st.mu)
		kind, e, f, failure := probe(st, s.aepoch[ai], s.akey[ai])
		sync.mutex_unlock(&st.mu)
		switch kind {
		case .Error:
			sync.mutex_lock(&st.mu)
			deregister(st)
			sync.mutex_unlock(&st.mu)
			replay_reset_actor(s, ai)
			s.fail[ai] = failure
		case .Hit:
			s.phase[ai] = 10
			s.pin[ai] = e
			s.aflight[ai] = -1
			s.pend_stat[ai] = int(e.status)
			s.pend_charge[ai] = replay_entry_charge(e)
			s.pend_fail[ai] = .None
		case .Join:
			s.phase[ai] = 5
			s.flight[ai] = f
			s.aflight[ai] = replay_slot(st, f)
		case .Wait:
			s.phase[ai] = 7
		case .Leader:
			s.phase[ai] = 2
			s.flight[ai] = f
			s.aflight[ai] = replay_slot(st, f)
			if s.aflight[ai] >= 0 {
				s.fentry_has[s.aflight[ai]] = false
			}
		}
		return true
	case "prepare":
		cand: ^Entry = nil
		if a.ev == 0 {
			cand = prepare_candidate(st, s.akey[ai])
		}
		sync.mutex_lock(&st.mu)
		pf := prepare_flight(s.flight[ai], cand)
		sync.mutex_unlock(&st.mu)
		s.cand[ai] = cand
		s.prep_fail[ai] = pf
		s.phase[ai] = 3
		return true
	case "hostret":
		f := s.flight[ai]
		sync.mutex_lock(&st.mu)
		terminal := f.decision != .Pending
		tf := f.failure
		sync.mutex_unlock(&st.mu)
		if terminal {
			s.term_fail[ai] = tf
		}
		s.ao[ai] = a.outc
		s.asize[ai] = REPLAY_CHARGES[a.size]
		s.host_calls += 1
		replay_hosts += 1
		s.phase[ai] = 4
		return true
	case "resolve":
		return replay_resolve(s, a)
	case "wake":
		return replay_wake(s, a)
	case "deliver":
		return replay_deliver(s, a)
	case "release":
		if s.has_staged[ai] {
			m.result_destroy(&s.staged[ai])
		}
		sync.mutex_lock(&st.mu)
		deregister(st)
		sync.cond_broadcast(&st.cond)
		sync.mutex_unlock(&st.mu)
		replay_reset_actor(s, ai)
		return true
	case "invalidate":
		g: Garbage
		sync.mutex_lock(&st.mu)
		r := invalidate_locked(st, &g)
		sync.cond_broadcast(&st.cond)
		sync.mutex_unlock(&st.mu)
		dispose(alloc, &g)
		return r == .None || r == .Exhausted
	case "close":
		g: Garbage
		sync.mutex_lock(&st.mu)
		close_locked(st, &g)
		sync.cond_broadcast(&st.cond)
		sync.mutex_unlock(&st.mu)
		dispose(alloc, &g)
		return true
	case "destroy_and_reinit":
		if destroy(&s.c) != .None {
			return false
		}
		if init_with(&s.c, alloc, REPLAY_LIMITS) != .None {
			return false
		}
		for i in 0 ..< 4 {
			replay_reset_actor(s, i)
		}
		for i in 0 ..< MAX_OPERATIONS {
			s.fentry_has[i] = false
		}
		return true
	case "assert":
		return true
	}
	return false
}

replay_resolve :: proc(s: ^Replay_Impl, a: Replay_Action) -> bool {
	ai := a.act
	st := s.c.state
	alloc := st.allocator
	f := s.flight[ai]
	cand := s.cand[ai]
	failure_in: Failure = .None
	if s.term_fail[ai] != .None {
		failure_in = s.term_fail[ai]
	} else if s.prep_fail[ai] != .None {
		failure_in = s.prep_fail[ai]
	} else if a.outc == 3 {
		failure_in = .Cancelled
	}
	transient := a.outc == 2
	status: m.Status = .Pages
	if a.outc == 1 {
		status = .Rejected
	} else if a.outc == 2 || a.outc == 3 {
		status = .Unsupported
	}
	positive := a.outc == 0
	use_cand := cand != nil && failure_in == .None && !transient
	r: m.Result = {}
	staged_now := false
	if failure_in == .None && !transient {
		if a.outc == 0 {
			res, ok := stage_result(s, a.key, s.asize[ai], false)
			if !ok {
				return false
			}
			r = res
			staged_now = true
		} else if a.outc == 1 {
			res, ok := stage_result(s, a.key, 0, true)
			if !ok {
				return false
			}
			r = res
			staged_now = true
		}
	}
	if use_cand {
		cand.status = status
		if positive {
			cand.charge = reply_charge(st, m.view(&r).pages)
		}
	}
	g: Garbage
	sync.mutex_lock(&st.mu)
	r_out, fail_out, leader_pin := resolve_leader(st, f, cand, &g, r, failure_in, use_cand, positive, transient, status)
	sync.cond_broadcast(&st.cond)
	sync.mutex_unlock(&st.mu)
	dispose(alloc, &g)
	s.cand[ai] = nil
	s.flight[ai] = nil
	s.aflight[ai] = -1
	s.phase[ai] = 9
	if fail_out != .None {
		if staged_now {
			m.result_destroy(&r_out)
		}
		s.fail[ai] = fail_out
		s.dstat[ai] = -1
		s.dcharge[ai] = 0
		s.hasres[ai] = false
		s.has_staged[ai] = false
		return true
	}
	s.fail[ai] = .None
	if leader_pin != nil {
		s.pin[ai] = leader_pin
		s.phase[ai] = 8
		s.dstat[ai] = -1
		s.hasres[ai] = true
		s.has_staged[ai] = false
		return true
	}
	s.dstat[ai] = int(status)
	s.dcharge[ai] = s.asize[ai] if positive else 0
	s.hasres[ai] = positive || a.outc == 1
	if staged_now && s.hasres[ai] {
		s.staged[ai] = r_out
		s.has_staged[ai] = true
	} else {
		s.has_staged[ai] = false
	}
	return true
}

replay_wake :: proc(s: ^Replay_Impl, a: Replay_Action) -> bool {
	ai := a.act
	st := s.c.state
	f := s.flight[ai]
	sync.mutex_lock(&st.mu)
	entry, status, failure := deliver_flight(f)
	pending := f.decision == .Pending
	sync.mutex_unlock(&st.mu)
	if pending {
		return true // spurious wake: deliver_flight consumed nothing
	}
	s.flight[ai] = nil
	s.aflight[ai] = -1
	s.phase[ai] = 6
	s.pend_stat[ai] = int(status)
	s.pend_fail[ai] = failure
	if entry != nil {
		s.pend_entry[ai] = entry
		s.pin[ai] = entry
		s.pend_charge[ai] = replay_entry_charge(entry)
	} else {
		s.pend_charge[ai] = 0
	}
	return true
}

replay_deliver :: proc(s: ^Replay_Impl, a: Replay_Action) -> bool {
	ai := a.act
	st := s.c.state
	alloc := st.allocator
	prev_phase := s.phase[ai]
	if prev_phase == 6 && s.pend_fail[ai] != .None {
		s.phase[ai] = 9
		s.fail[ai] = s.pend_fail[ai]
		s.dstat[ai] = -1
		s.dcharge[ai] = 0
		s.hasres[ai] = false
		s.pend_entry[ai] = nil
		return true
	}
	copy_ok := true
	if a.ev == 2 {
		copy_ok = false
	} else if s.pin[ai] != nil {
		copy_ok = replay_copy(s, s.pin[ai], a.key)
	}
	if s.pin[ai] != nil {
		g: Garbage
		sync.mutex_lock(&st.mu)
		unpin(st, &g, s.pin[ai])
		sync.mutex_unlock(&st.mu)
		s.pin[ai] = nil
		dispose(alloc, &g)
	}
	s.pend_entry[ai] = nil
	s.phase[ai] = 9
	if !copy_ok {
		s.fail[ai] = .Out_Of_Memory
		s.dstat[ai] = -1
		s.dcharge[ai] = 0
		s.hasres[ai] = false
		return true
	}
	s.fail[ai] = .None
	if prev_phase == 8 {
		s.dstat[ai] = 1
		s.dcharge[ai] = s.asize[ai]
	} else {
		s.dstat[ai] = s.pend_stat[ai]
		s.dcharge[ai] = s.pend_charge[ai]
	}
	return true
}

// ---- comparison -------------------------------------------------------------------

compare :: proc(s: ^Replay_Impl, e: Replay_Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	replay_states += 1
	if s.c.state == nil {
		ok = q.check_field(diffs, "state/live", true, false) && ok
		return ok
	}
	st := s.c.state
	ok = q.check_field(diffs, "epoch", e.epoch, int(st.epoch)) && ok
	ok = q.check_field(diffs, "closed", e.closed, st.closed) && ok
	ok = q.check_field(diffs, "ops", e.ops, st.ops) && ok
	ok = q.check_field(diffs, "pins", e.pins, st.pins) && ok
	ok = q.check_field(diffs, "active", e.active, replay_slot(st, st.active)) && ok
	if !q.check_field(diffs, "queue/len", len(e.queue), st.count) {
		ok = false
	} else {
		for i in 0 ..< st.count {
			ent := st.fifo[(st.head + i) % MAX_ENTRIES]
			ok = q.check_field(diffs, fmt.tprintf("queue[%d]/key", i), e.queue[i].k, key_id(ent.key)) && ok
			ok = q.check_field(diffs, fmt.tprintf("queue[%d]/charge", i), e.queue[i].charge, ent.charge) && ok
			ok = q.check_field(diffs, fmt.tprintf("queue[%d]/status", i), e.queue[i].status, int(ent.status)) && ok
		}
	}
	for i in 0 ..< 4 {
		ea := e.actors[i]
		ak := -1
		if s.phase[i] != 0 {
			ak = key_id(s.akey[i])
		}
		aepoch := 0
		if s.phase[i] != 0 {
			aepoch = int(s.aepoch[i])
		}
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/phase", i), ea.phase, s.phase[i]) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/key", i), ea.key, ak) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/epoch", i), ea.epoch, aepoch) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/flight", i), ea.flight, s.aflight[i]) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/fail", i), ea.fail, int(s.fail[i])) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/dstat", i), ea.dstat, s.dstat[i]) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/dcharge", i), ea.dcharge, s.dcharge[i]) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/hasres", i), ea.hasres, s.hasres[i]) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/ao", i), ea.ao, s.ao[i]) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/asize", i), ea.asize, s.asize[i]) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/prepfail", i), ea.prepfail, int(s.prep_fail[i])) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/termfail", i), ea.termfail, int(s.term_fail[i])) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/pendstat", i), ea.pendstat, s.pend_stat[i]) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/pendcharge", i), ea.pendcharge, s.pend_charge[i]) && ok
		ok = q.check_field(diffs, fmt.tprintf("actors[%d]/pendfail", i), ea.pendfail, int(s.pend_fail[i])) && ok
	}
	for i in 0 ..< 4 {
		ef := e.flights[i]
		f := &st.flights[i]
		if f.used && f.entry != nil && f.entry.refs > 0 {
			s.fentry_has[i] = true
			s.fentry_key[i] = key_id(f.entry.key)
			s.fentry_charge[i] = replay_entry_charge(f.entry)
			s.fentry_status[i] = int(f.entry.status)
		}
		if f.used && f.entry == nil {
			s.fentry_has[i] = false
		}
		ek, ec, es := -1, 0, 0
		if s.fentry_has[i] {
			ek = s.fentry_key[i]
			ec = s.fentry_charge[i]
			es = s.fentry_status[i]
		}
		fk := -1
		if len(f.key.text) > 0 {
			fk = key_id(f.key)
		}
		ok = q.check_field(diffs, fmt.tprintf("flights[%d]/used", i), ef.used, f.used) && ok
		ok = q.check_field(diffs, fmt.tprintf("flights[%d]/refs", i), ef.refs, f.refs) && ok
		ok = q.check_field(diffs, fmt.tprintf("flights[%d]/dec", i), ef.dec, int(f.decision)) && ok
		ok = q.check_field(diffs, fmt.tprintf("flights[%d]/fail", i), ef.fail, int(f.failure)) && ok
		ok = q.check_field(diffs, fmt.tprintf("flights[%d]/status", i), ef.status, int(f.status)) && ok
		ok = q.check_field(diffs, fmt.tprintf("flights[%d]/has_entry", i), ef.has_entry, s.fentry_has[i]) && ok
		ok = q.check_field(diffs, fmt.tprintf("flights[%d]/ekey", i), ef.ekey, ek) && ok
		ok = q.check_field(diffs, fmt.tprintf("flights[%d]/echarge", i), ef.echarge, ec) && ok
		ok = q.check_field(diffs, fmt.tprintf("flights[%d]/estatus", i), ef.estatus, es) && ok
		ok = q.check_field(diffs, fmt.tprintf("flights[%d]/key", i), ef.key, fk) && ok
		ok = q.check_field(diffs, fmt.tprintf("flights[%d]/epoch", i), ef.epoch, int(f.epoch)) && ok
	}
	return ok
}

action_name :: proc(a: Replay_Action) -> string {
	return a.op
}

cleanup_unpin :: proc(st: ^State, g: ^Garbage, e: ^Entry) {
	if st.pins > 0 && e.refs > (e.indexed ? 1 : 0) {
		unpin(st, g, e)
	}
}

// Teardown only (not a replayed transition): release every actor slot, pin
// and prepared candidate at whatever phase the trace ended, then destroy.
cleanup :: proc(s: ^Replay_Impl) {
	for i in 0 ..< 4 {
		if s.has_staged[i] {
			m.result_destroy(&s.staged[i])
			s.has_staged[i] = false
		}
	}
	if s.c.state != nil {
		st := s.c.state
		alloc := st.allocator
		g: Garbage
		sync.mutex_lock(&st.mu)
		for _ in 0 ..< 4 {
			deregister(st)
		}
		// A production mutant can leave the adapter holding a pin the index
		// never took. Teardown must not trip unpin's assertion before the
		// driver reports the STATE_MISMATCH, so it releases only real pins.
		for i in 0 ..< 4 {
			if s.pin[i] != nil {
				cleanup_unpin(st, &g, s.pin[i])
				s.pin[i] = nil
			}
		}
		for i in 0 ..< 4 {
			if s.phase[i] == 5 && s.flight[i] != nil && s.flight[i].entry != nil {
				cleanup_unpin(st, &g, s.flight[i].entry)
			}
		}
		close_locked(st, &g)
		st.active = nil
		st.pins = 0
		sync.mutex_unlock(&st.mu)
		for i in 0 ..< 4 {
			if s.cand[i] != nil {
				entry_free(alloc, s.cand[i])
				s.cand[i] = nil
			}
		}
		dispose(alloc, &g)
		destroy(&s.c)
	}
	for i in 0 ..< 2 {
		m.destroy(&s.docs[i])
	}
	s^ = {}
}

@(test)
cache_replay :: proc(t: ^testing.T) {
	path := os.get_env("CACHE_ITF", context.allocator)
	if len(path) == 0 {
		testing.expect(t, false, "CACHE_ITF is required")
		return
	}
	defer delete(path)
	driver := q.Driver(Replay_Impl, Replay_Expected, Replay_Action) {
		name            = "cache",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	res := q.run_suite(q.Suite(Replay_Impl, Replay_Expected, Replay_Action){driver = driver, traces = []string{path}}, path)
	testing.expect_value(t, res.passed, 1)
	testing.expect_value(t, res.failed, 0)
	fmt.printfln("cache_replay: states=%d hosts=%d", replay_states, replay_hosts)
}
