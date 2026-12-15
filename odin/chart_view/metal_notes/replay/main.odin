package main

import "core:os"
import cv "../.."
import q "../../../../vendor/raven/quint-odin"

Action :: struct {
	op: string,
	t: u64,
	q, n: u32,
	settled, fail, ok, drained: bool,
}

State :: struct {
	st, pre: cv.Life,
	applied: bool,
}

decode_action :: proc(row: q.Record, alloc: type_of(context.allocator)) -> (a: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, []string{"op","inp","pre","st","applied"}) or_return
	a.op = q.expect_string(q.field_value(row, "op")) or_return
	r := q.expect_record(q.field_value(row, "inp")) or_return
	q.require_exact_fields(r, []string{"t","q","n","settled","fail","ok","drained"}) or_return
	a.t = q.expect_int(q.field_value(r, "t"), u64) or_return
	a.q = q.expect_int(q.field_value(r, "q"), u32) or_return
	a.n = q.expect_int(q.field_value(r, "n"), u32) or_return
	a.settled = q.expect_bool(q.field_value(r, "settled")) or_return
	a.fail = q.expect_bool(q.field_value(r, "fail")) or_return
	a.ok = q.expect_bool(q.field_value(r, "ok")) or_return
	a.drained = q.expect_bool(q.field_value(r, "drained")) or_return
	return a, nil
}

decode_frame :: proc(v: q.Value) -> (s: cv.Life, err: q.Decode_Error) {
	r := q.expect_record(v) or_return
	q.require_exact_fields(r, []string{"phase","closed","gen","seq","acq","ret"}) or_return
	s.phase = cv.Phase(q.expect_int(q.field_value(r, "phase"), u8) or_return)
	s.closed = q.expect_bool(q.field_value(r, "closed")) or_return
	s.gen = q.expect_int(q.field_value(r, "gen"), u64) or_return
	s.seq = q.expect_int(q.field_value(r, "seq"), u32) or_return
	s.acquired = q.expect_int(q.field_value(r, "acq"), u64) or_return
	s.retired = q.expect_int(q.field_value(r, "ret"), u64) or_return
	return s, nil
}

decode_expected :: proc(row: q.Record, alloc: type_of(context.allocator)) -> (s: State, err: q.Decode_Error) {
	s.pre = decode_frame(q.field_value(row, "pre")) or_return
	s.st = decode_frame(q.field_value(row, "st")) or_return
	s.applied = q.expect_bool(q.field_value(row, "applied")) or_return
	return s, nil
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	cv.life_init(&s.st, 1)
	s.pre = s.st
	return a == Action{op = "init"}
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	s.pre = s.st
	l := &s.st
	token := cv.Token{owner = l.owner, gen = a.t}
	r: cv.Life_Result
	switch a.op {
	case "reserve": _, r = cv.life_reserve(l)
	case "stage_fail": r = cv.life_stage_failed(l, token)
	case "staged": r = cv.life_staged(l, token)
	case "discard": r = cv.life_discard(l, token)
	case "encode_abort": r = cv.life_encode_aborted(l, token)
	case "encode": r = cv.life_encoded(l, token, a.q)
	case "reconcile": r = cv.life_reconcile(l, a.n, a.settled, a.fail)
	case "complete": r = cv.life_complete(l, token, a.ok)
	case "timeout": r = cv.life_timeout(l)
	case "close": r = cv.life_close(l, a.drained)
	case: return false
	}
	// An unsettled poll of an already submitted frame is a successful
	// observation with no transition. A protocol fault enters Faulted.
	s.applied = r == .Protocol || (r == .Ok && !(a.op == "reconcile" && s.pre.phase == .Submitted && l.phase == .Submitted))
	return cv.life_safe(l)
}

compare :: proc(s: ^State, e: State, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "applied", e.applied, s.applied)
	for v, i in ([2]cv.Life{s.pre, s.st}) {
		w := e.pre if i == 0 else e.st
		ok = q.check_field(diffs, i == 0 ? "pre.phase" : "st.phase", u8(w.phase), u8(v.phase)) && ok
		ok = q.check_field(diffs, i == 0 ? "pre.closed" : "st.closed", w.closed, v.closed) && ok
		ok = q.check_field(diffs, i == 0 ? "pre.gen" : "st.gen", w.gen, v.gen) && ok
		ok = q.check_field(diffs, i == 0 ? "pre.seq" : "st.seq", w.seq, v.seq) && ok
		ok = q.check_field(diffs, i == 0 ? "pre.acq" : "st.acq", w.acquired, v.acquired) && ok
		ok = q.check_field(diffs, i == 0 ? "pre.ret" : "st.ret", w.retired, v.retired) && ok
	}
	return ok
}

main :: proc() {
	driver := q.Driver(State, State, Action) {
		name = "lifetime",
		decode_action = decode_action, decode_expected = decode_expected,
		apply_init = apply_init, apply_step = apply_step, compare = compare,
		action_name = proc(a: Action) -> string {return a.op},
		cleanup = proc(s: ^State) {s^ = {}},
	}
	os.exit(q.run_cli(driver))
}
