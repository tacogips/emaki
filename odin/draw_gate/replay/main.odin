package main

import "core:mem"
import "core:os"
import q "../../../vendor/raven/quint-odin"
import gate ".."

Op :: enum {Invalid, Init, Advance, Tick, Refuse, Clear, Postpone}
Action :: struct {op: Op, ms: u64}
State :: struct {
	g: gate.Gate,
	now, asks, refusals, postpones: u64,
	last_ask: i64,
	spaced: bool,
}
Expected :: struct {st: State, action: Action}

decode_action :: proc(row: q.Record, allocator: mem.Allocator) -> (a: Action, err: q.Decode_Error) {
	name := q.expect_string(q.field_value(row, "op")) or_return
	switch name {
	case "init": a.op = .Init
	case "advance": a.op = .Advance
	case "tick": a.op = .Tick
	case "refuse": a.op = .Refuse
	case "clear": a.op = .Clear
	case "postpone": a.op = .Postpone
	}
	a.ms = q.expect_int(q.field_value(row, "ms"), u64) or_return
	return
}

decode_expected :: proc(row: q.Record, allocator: mem.Allocator) -> (e: Expected, err: q.Decode_Error) {
	e.action = decode_action(row, allocator) or_return
	rec := q.expect_record(q.field_value(row, "st")) or_return
	e.st.now = q.expect_int(q.field_value(rec, "now"), u64) or_return
	e.st.asks = q.expect_int(q.field_value(rec, "asks"), u64) or_return
	e.st.refusals = q.expect_int(q.field_value(rec, "refusals"), u64) or_return
	e.st.postpones = q.expect_int(q.field_value(rec, "postpones"), u64) or_return
	e.st.last_ask = q.expect_int(q.field_value(rec, "lastAsk"), i64) or_return
	e.st.spaced = q.expect_bool(q.field_value(rec, "spaced")) or_return
	e.st.g.refused = q.expect_bool(q.field_value(rec, "refused")) or_return
	e.st.g.asked = q.expect_bool(q.field_value(rec, "asked")) or_return
	e.st.g.strikes = q.expect_int(q.field_value(rec, "strikes"), u8) or_return
	e.st.g.at = q.expect_int(q.field_value(rec, "at"), u64) or_return
	return
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != .Init || a.ms != 0 {return false}
	s^ = {last_ask = -100, spaced = true}
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if a.op != .Advance && a.ms != 0 {return false}
	switch a.op {
	case .Invalid, .Init: return false
	case .Advance:
		if a.ms > u64(max(i64)) - s.now {return false}
		s.now += a.ms
	case .Tick:
		if gate.due(&s.g, s.now) {
			at := i64(s.now)
			s.spaced = s.spaced && (s.last_ask < 0 || at - s.last_ask >= 100)
			s.last_ask = at
			s.asks += 1
		}
	case .Refuse:
		before := s.g
		gate.refuse(&s.g, s.now)
		if s.g != before {s.refusals += 1}
	case .Postpone:
		before := s.g
		gate.postpone(&s.g, s.now)
		if s.g != before {s.postpones += 1}
	case .Clear:
		gate.clear(&s.g)
		s.asks, s.refusals, s.postpones, s.last_ask, s.spaced = 0, 0, 0, -100, true
	}
	return true
}

compare :: proc(got: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	want := e.st
	ok := q.check_field(diffs, "st.now", want.now, got.now)
	ok = q.check_field(diffs, "st.asks", want.asks, got.asks) && ok
	ok = q.check_field(diffs, "st.refusals", want.refusals, got.refusals) && ok
	ok = q.check_field(diffs, "st.postpones", want.postpones, got.postpones) && ok
	ok = q.check_field(diffs, "st.lastAsk", want.last_ask, got.last_ask) && ok
	ok = q.check_field(diffs, "st.spaced", want.spaced, got.spaced) && ok
	ok = q.check_field(diffs, "st.refused", want.g.refused, got.g.refused) && ok
	ok = q.check_field(diffs, "st.asked", want.g.asked, got.g.asked) && ok
	ok = q.check_field(diffs, "st.strikes", want.g.strikes, got.g.strikes) && ok
	ok = q.check_field(diffs, "st.at", want.g.at, got.g.at) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	names := [?]string{"invalid", "init", "advance", "tick", "refuse", "clear", "postpone"}
	return names[a.op]
}

cleanup :: proc(s: ^State) {
	s^ = {}
}

main :: proc() {
	os.exit(q.run_cli(q.Driver(State, Expected, Action){
		name = "gate",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
		cleanup = cleanup,
	}))
}
