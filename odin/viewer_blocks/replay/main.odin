package main

// Independent real-implementation replay of odin/viewer_blocks/lease.qnt ITF traces.
//
// Each trace starts from an empty production Lease. Nothing from the expected state ever
// initializes or repairs the actual state. The only inputs are the decoded action fields
// (op, a, b). Every step calls the public production decision and reads the post-state
// back for comparison, together with the independent lease_invariants check.

import "core:fmt"
import "core:mem"
import "core:os"
import q "../../../vendor/raven/quint-odin"
import vb ".."

Snap :: struct {
	closed, bound:                                  bool,
	epoch, gen, live, last, phase:                  int,
	pser, pep, pgen, pins, rels, pubs:              int,
}

Result :: struct {
	status, serial: int,
	publish:        bool,
}

Action :: struct {
	op: string,
	a:  int,
	b:  bool,
}

Expected :: struct {
	action: Action,
	st:     Snap,
	res:    Result,
}

State :: struct {
	lease: vb.Lease,
	op:    string,
	res:   Result,
	ready: bool,
}

VARS := []string{"op", "a", "b", "st", "res"}
S_FIELDS := []string{"closed", "bound", "epoch", "gen", "live", "last", "phase", "pser", "pep", "pgen", "pins", "rels", "pubs"}
R_FIELDS := []string{"status", "serial", "publish"}
OPS :: [?]string{"init", "bind", "observe", "pin", "submit", "discard", "terminal", "close"}

int_field :: proc(rec: q.Record, name: string) -> (int, q.Decode_Error) {
	return q.expect_int(q.field_value(rec, name), int)
}

bool_field :: proc(rec: q.Record, name: string) -> (bool, q.Decode_Error) {
	return q.expect_bool(q.field_value(rec, name))
}

decode_snap :: proc(v: q.Value) -> (s: Snap, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	s.closed = bool_field(rec, "closed") or_return
	s.bound = bool_field(rec, "bound") or_return
	s.epoch = int_field(rec, "epoch") or_return
	s.gen = int_field(rec, "gen") or_return
	s.live = int_field(rec, "live") or_return
	s.last = int_field(rec, "last") or_return
	s.phase = int_field(rec, "phase") or_return
	s.pser = int_field(rec, "pser") or_return
	s.pep = int_field(rec, "pep") or_return
	s.pgen = int_field(rec, "pgen") or_return
	s.pins = int_field(rec, "pins") or_return
	s.rels = int_field(rec, "rels") or_return
	s.pubs = int_field(rec, "pubs") or_return
	return s, nil
}

decode_result :: proc(v: q.Value) -> (r: Result, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, R_FIELDS) or_return
	r.status = int_field(rec, "status") or_return
	r.serial = int_field(rec, "serial") or_return
	r.publish = bool_field(rec, "publish") or_return
	return r, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	op := q.expect_string(q.field_value(row, "op")) or_return
	// The driver resets its decode arena between steps. Keep only the literal.
	names := OPS
	for literal in names {
		if op == literal {
			r.op = literal
			break
		}
	}
	r.a = q.expect_int(q.field_value(row, "a"), int) or_return
	r.b = q.expect_bool(q.field_value(row, "b")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_snap(q.field_value(row, "st")) or_return
	r.res = decode_result(q.field_value(row, "res")) or_return
	return r, nil
}

// Which raw fields an op reads. Everything else must be in its reset state.
valid_inputs :: proc(a: Action) -> bool {
	switch a.op {
	case "init", "pin", "close":
		return a.a == 0 && !a.b
	case "bind", "observe":
		return a.a >= 0 && !a.b
	case "submit", "discard":
		return a.a >= 0 && !a.b
	case "terminal":
		return a.a >= 0
	}
	return false
}

snapshot :: proc(l: vb.Lease) -> Snap {
	return Snap {
		closed = l.closed,
		bound = l.bound,
		epoch = int(l.epoch),
		gen = int(l.generation),
		live = int(l.live_epoch),
		last = int(l.last_serial),
		phase = int(l.phase),
		pser = int(l.pin_serial),
		pep = int(l.pin_epoch),
		pgen = int(l.pin_generation),
		pins = int(l.pins),
		rels = int(l.releases),
		pubs = int(l.publications),
	}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || !valid_inputs(a) {
		return false
	}
	s.lease = {}
	s.op = "init"
	s.res = {}
	s.ready = true
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !valid_inputs(a) || a.op == "init" || !s.ready {
		return false
	}
	l := &s.lease
	res: Result
	switch a.op {
	case "bind":
		res.status = int(vb.lease_bind(l, u64(a.a)))
	case "observe":
		res.status = int(vb.lease_observe(l, u64(a.a)))
	case "pin":
		serial, st := vb.lease_pin(l)
		res.status, res.serial = int(st), int(serial)
	case "submit":
		res.status = int(vb.lease_submit(l, u64(a.a)))
	case "discard":
		res.status = int(vb.lease_discard(l, u64(a.a)))
	case "terminal":
		publish, st := vb.lease_terminal(l, u64(a.a), a.b)
		res.status, res.publish = int(st), publish
	case "close":
		res.status = int(vb.lease_close(l))
	case:
		return false
	}
	s.op = a.op
	s.res = res
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	got := snapshot(s.lease)
	f :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, e, a: $T) -> bool {
		return q.check_field(diffs, fmt.tprintf("st.%s", name), e, a)
	}
	ok = f(diffs, "closed", e.st.closed, got.closed) && ok
	ok = f(diffs, "bound", e.st.bound, got.bound) && ok
	ok = f(diffs, "epoch", e.st.epoch, got.epoch) && ok
	ok = f(diffs, "gen", e.st.gen, got.gen) && ok
	ok = f(diffs, "live", e.st.live, got.live) && ok
	ok = f(diffs, "last", e.st.last, got.last) && ok
	ok = f(diffs, "phase", e.st.phase, got.phase) && ok
	ok = f(diffs, "pser", e.st.pser, got.pser) && ok
	ok = f(diffs, "pep", e.st.pep, got.pep) && ok
	ok = f(diffs, "pgen", e.st.pgen, got.pgen) && ok
	ok = f(diffs, "pins", e.st.pins, got.pins) && ok
	ok = f(diffs, "rels", e.st.rels, got.rels) && ok
	ok = f(diffs, "pubs", e.st.pubs, got.pubs) && ok
	ok = q.check_field(diffs, "res.status", e.res.status, s.res.status) && ok
	ok = q.check_field(diffs, "res.serial", e.res.serial, s.res.serial) && ok
	ok = q.check_field(diffs, "res.publish", e.res.publish, s.res.publish) && ok
	ok = q.check_field(diffs, "lease_invariants", true, vb.lease_invariants(s.lease)) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "lease",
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
