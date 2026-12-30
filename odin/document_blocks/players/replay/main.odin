package main

// Replays odin/document_blocks/players/players.qnt ITF traces on the production decisions.
// Nothing from the expected state initializes or repairs the actual state.

import "core:mem"
import "core:os"
import q "../../../../vendor/raven/quint-odin"
import pl ".."

Snap_Player :: struct {
	phase, epoch, element, starts, joins: int,
}

Snap :: struct {
	p0, p1:       Snap_Player,
	epoch, wanted: int,
	has, closing: bool,
}

Result :: struct {
	e0, e1: int,
	ok:     bool,
}

Action :: struct {
	op: string,
	a:  int,
}

Expected :: struct {
	action: Action,
	st:     Snap,
	res:    Result,
}

State :: struct {
	pool:          pl.Pool,
	starts, joins: [pl.MAX_PLAYERS]int,
	op:            string,
	res:           Result,
	ready:         bool,
}

VARS := []string{"op", "a", "st", "res"}
S_FIELDS := []string{"p0", "p1", "epoch", "wanted", "has", "closing"}
P_FIELDS := []string{"phase", "epoch", "element", "starts", "joins"}
R_FIELDS := []string{"e0", "e1", "ok"}
OPS :: [?]string{"init", "replace", "reconcile", "want", "fail", "drained", "shut"}

int_field :: proc(rec: q.Record, name: string) -> (int, q.Decode_Error) {
	return q.expect_int(q.field_value(rec, name), int)
}

bool_field :: proc(rec: q.Record, name: string) -> (bool, q.Decode_Error) {
	return q.expect_bool(q.field_value(rec, name))
}

decode_player :: proc(v: q.Value) -> (p: Snap_Player, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, P_FIELDS) or_return
	p.phase = int_field(rec, "phase") or_return
	p.epoch = int_field(rec, "epoch") or_return
	p.element = int_field(rec, "element") or_return
	p.starts = int_field(rec, "starts") or_return
	p.joins = int_field(rec, "joins") or_return
	return p, nil
}

decode_snap :: proc(v: q.Value) -> (s: Snap, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	s.p0 = decode_player(q.field_value(rec, "p0")) or_return
	s.p1 = decode_player(q.field_value(rec, "p1")) or_return
	s.epoch = int_field(rec, "epoch") or_return
	s.wanted = int_field(rec, "wanted") or_return
	s.has = bool_field(rec, "has") or_return
	s.closing = bool_field(rec, "closing") or_return
	return s, nil
}

decode_result :: proc(v: q.Value) -> (r: Result, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, R_FIELDS) or_return
	r.e0 = int_field(rec, "e0") or_return
	r.e1 = int_field(rec, "e1") or_return
	r.ok = bool_field(rec, "ok") or_return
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
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_snap(q.field_value(row, "st")) or_return
	r.res = decode_result(q.field_value(row, "res")) or_return
	return r, nil
}

valid_inputs :: proc(a: Action) -> bool {
	switch a.op {
	case "init", "shut":
		return a.a == 0
	case "replace", "reconcile", "want":
		return a.a >= 0 && a.a <= 15
	case "fail", "drained":
		return a.a >= 0 && a.a < pl.MAX_PLAYERS
	}
	return false
}

player_snap :: proc(s: ^State, i: int) -> Snap_Player {
	x := s.pool.players[i]
	return {int(x.phase), int(x.epoch), int(x.element), s.starts[i], s.joins[i]}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || !valid_inputs(a) {return false}
	s^ = {op = "init", ready = true}
	return true
}

count :: proc(s: ^State, effects: [pl.MAX_PLAYERS]pl.Effect) {
	s.res = {e0 = int(effects[0]), e1 = int(effects[1])}
	for e, i in effects {
		if e == .Start {s.starts[i] += 1}
	}
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !valid_inputs(a) || a.op == "init" || !s.ready {return false}
	p := &s.pool
	switch a.op {
	case "replace":
		count(s, pl.replace(p, u64(a.a)))
	case "reconcile":
		list: [4]u64
		n := 0
		for e in 1 ..= 4 {
			if a.a & (1 << uint(e - 1)) != 0 {
				list[n] = u64(e)
				n += 1
			}
		}
		count(s, pl.reconcile(p, list[:n]))
	case "want":
		pl.want(p, u64(a.a))
		s.res = {}
	case "fail":
		effects: [pl.MAX_PLAYERS]pl.Effect
		effects[a.a] = pl.fail(p, a.a)
		count(s, effects)
	case "drained":
		ok := pl.drained(p, a.a)
		if ok {s.joins[a.a] += 1}
		s.res = {ok = ok}
	case "shut":
		count(s, pl.shut(p))
	case:
		return false
	}
	s.op = a.op
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "op", e.action.op, s.op)
	ok = q.check_field(diffs, "st.p0", e.st.p0, player_snap(s, 0)) && ok
	ok = q.check_field(diffs, "st.p1", e.st.p1, player_snap(s, 1)) && ok
	ok = q.check_field(diffs, "st.epoch", e.st.epoch, int(s.pool.epoch)) && ok
	ok = q.check_field(diffs, "st.wanted", e.st.wanted, int(s.pool.wanted)) && ok
	ok = q.check_field(diffs, "st.has", e.st.has, s.pool.has_wanted) && ok
	ok = q.check_field(diffs, "st.closing", e.st.closing, s.pool.closing) && ok
	ok = q.check_field(diffs, "res.e0", e.res.e0, s.res.e0) && ok
	ok = q.check_field(diffs, "res.e1", e.res.e1, s.res.e1) && ok
	ok = q.check_field(diffs, "res.ok", e.res.ok, s.res.ok) && ok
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
		name            = "players",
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
