package main

// Replay of tests/silent_editor/silent.qnt ITF traces through the production
// decisions of odin/silent_policy (the same procedures the native adapters call).
// The only inputs are the decoded action fields (event and the eleven sampled
// facts); no expected outcome is ever copied into the implementation. After the
// initial state and after every step the adapter compares every observable.

import "core:mem"
import "core:os"
import sp "../../../odin/silent_policy"
import q "../../../vendor/raven/quint-odin"

VARS := []string {
	"op", "driver", "right", "live", "service", "depthZero", "idle", "inert", "hidden",
	"unfocused", "gpuOk", "settled", "phase", "failed", "inTurn", "inDriver", "served",
	"retry", "deliveries", "wakes", "fx", "den", "pre_terminal",
}

Action :: struct {
	op:    string,
	facts: sp.Facts,
}

Expected :: struct {
	op:                                string,
	facts:                             sp.Facts,
	phase:                             int,
	failed, in_turn, in_driver:        bool,
	served, retry:                     bool,
	deliveries, wakes, fx, den:        int,
	pre_terminal:                      bool,
}

decode_facts :: proc(row: q.Record) -> (f: sp.Facts, err: q.Decode_Error) {
	f.driver = q.expect_bool(q.field_value(row, "driver")) or_return
	f.right = q.expect_bool(q.field_value(row, "right")) or_return
	f.live = q.expect_bool(q.field_value(row, "live")) or_return
	f.service = q.expect_bool(q.field_value(row, "service")) or_return
	f.depth_zero = q.expect_bool(q.field_value(row, "depthZero")) or_return
	f.idle = q.expect_bool(q.field_value(row, "idle")) or_return
	f.inert = q.expect_bool(q.field_value(row, "inert")) or_return
	f.hidden = q.expect_bool(q.field_value(row, "hidden")) or_return
	f.unfocused = q.expect_bool(q.field_value(row, "unfocused")) or_return
	f.gpu_ok = q.expect_bool(q.field_value(row, "gpuOk")) or_return
	f.settled = q.expect_bool(q.field_value(row, "settled")) or_return
	return f, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.facts = decode_facts(row) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.facts = decode_facts(row) or_return
	r.phase = q.expect_int(q.field_value(row, "phase"), int) or_return
	r.failed = q.expect_bool(q.field_value(row, "failed")) or_return
	r.in_turn = q.expect_bool(q.field_value(row, "inTurn")) or_return
	r.in_driver = q.expect_bool(q.field_value(row, "inDriver")) or_return
	r.served = q.expect_bool(q.field_value(row, "served")) or_return
	r.retry = q.expect_bool(q.field_value(row, "retry")) or_return
	r.deliveries = q.expect_int(q.field_value(row, "deliveries"), int) or_return
	r.wakes = q.expect_int(q.field_value(row, "wakes"), int) or_return
	r.fx = q.expect_int(q.field_value(row, "fx"), int) or_return
	r.den = q.expect_int(q.field_value(row, "den"), int) or_return
	r.pre_terminal = q.expect_bool(q.field_value(row, "pre_terminal")) or_return
	return r, nil
}

State :: struct {
	ready:        bool,
	op:           string,
	facts:        sp.Facts,
	life:         sp.Life,
	fx:           sp.Effect,
	den:          sp.Denial,
	pre_terminal: bool,
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.facts != (sp.Facts{}) {
		return false
	}
	s^ = State{ready = true, op = "init"}
	return true
}

event_of :: proc(op: string) -> (sp.Event, bool) {
	switch op {
	case "turn_begin": return .Turn_Begin, true
	case "deliver": return .Deliver, true
	case "driver_return": return .Driver_Return, true
	case "turn_end": return .Turn_End, true
	case "stop": return .Stop, true
	case "fail": return .Fail, true
	case "quiesce": return .Quiesce, true
	case "busy_draw": return .Busy_Draw, true
	case "settle": return .Settle, true
	case "gpu_error": return .Gpu_Error, true
	}
	return {}, false
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	e, known := event_of(a.op)
	if !known {
		return false // unknown input
	}
	s.pre_terminal = sp.terminal(s.life)
	s.op = a.op
	s.facts = a.facts
	s.life, s.fx, s.den = sp.step(s.life, e, a.facts)
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "driver", e.facts.driver, s.facts.driver) && ok
	ok = q.check_field(diffs, "right", e.facts.right, s.facts.right) && ok
	ok = q.check_field(diffs, "live", e.facts.live, s.facts.live) && ok
	ok = q.check_field(diffs, "service", e.facts.service, s.facts.service) && ok
	ok = q.check_field(diffs, "depthZero", e.facts.depth_zero, s.facts.depth_zero) && ok
	ok = q.check_field(diffs, "idle", e.facts.idle, s.facts.idle) && ok
	ok = q.check_field(diffs, "inert", e.facts.inert, s.facts.inert) && ok
	ok = q.check_field(diffs, "hidden", e.facts.hidden, s.facts.hidden) && ok
	ok = q.check_field(diffs, "unfocused", e.facts.unfocused, s.facts.unfocused) && ok
	ok = q.check_field(diffs, "gpuOk", e.facts.gpu_ok, s.facts.gpu_ok) && ok
	ok = q.check_field(diffs, "settled", e.facts.settled, s.facts.settled) && ok
	l := s.life
	ok = q.check_field(diffs, "phase", e.phase, int(l.phase)) && ok
	ok = q.check_field(diffs, "failed", e.failed, l.failed) && ok
	ok = q.check_field(diffs, "inTurn", e.in_turn, l.in_turn) && ok
	ok = q.check_field(diffs, "inDriver", e.in_driver, l.in_driver) && ok
	ok = q.check_field(diffs, "served", e.served, l.served) && ok
	ok = q.check_field(diffs, "retry", e.retry, l.retry) && ok
	ok = q.check_field(diffs, "deliveries", e.deliveries, int(l.deliveries)) && ok
	ok = q.check_field(diffs, "wakes", e.wakes, int(l.wakes)) && ok
	ok = q.check_field(diffs, "fx", e.fx, int(s.fx)) && ok
	ok = q.check_field(diffs, "den", e.den, int(s.den)) && ok
	ok = q.check_field(diffs, "pre_terminal", e.pre_terminal, s.pre_terminal) && ok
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
		name            = "silent-editor",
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
