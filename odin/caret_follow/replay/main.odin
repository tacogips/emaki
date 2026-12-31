package main

import "core:mem"
import "core:os"
import q "../../../vendor/raven/quint-odin"
import cf ".."

Op :: enum {Invalid, Init, Mark, Unmark, Enter, Leave, Close, Open, Move, Present}
Action :: struct {op: Op, at: int}
State :: struct {
	follow: cf.Follow,
	marked, busy, open: bool,
	place, tells: int,
}
Expected :: struct {
	marked, busy, open: bool,
	place, seen, tells: int,
}
names := [?]string{"invalid", "init", "mark", "unmark", "enter", "leave", "close", "open", "move", "present"}

decode_action :: proc(row: q.Record, allocator: mem.Allocator) -> (a: Action, err: q.Decode_Error) {
	name := q.expect_string(q.field_value(row, "op")) or_return
	for op in Op {
		if name == names[int(op)] {a.op = op; break}
	}
	a.at = q.expect_int(q.field_value(row, "at"), int) or_return
	return
}

decode_expected :: proc(row: q.Record, allocator: mem.Allocator) -> (e: Expected, err: q.Decode_Error) {
	st := q.expect_record(q.field_value(row, "st")) or_return
	e.marked = q.expect_bool(q.field_value(st, "marked")) or_return
	e.busy = q.expect_bool(q.field_value(st, "busy")) or_return
	e.open = q.expect_bool(q.field_value(st, "open")) or_return
	e.place = q.expect_int(q.field_value(st, "place"), int) or_return
	e.seen = q.expect_int(q.field_value(st, "seen"), int) or_return
	e.tells = q.expect_int(q.field_value(st, "tells"), int) or_return
	return
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != .Init || a.at != 0 {return false}
	s^ = {open = true}
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if a.op != .Move && a.at != 0 {return false}
	switch a.op {
	case .Invalid, .Init: return false
	case .Mark: s.marked = true
	case .Unmark: s.marked = false
	case .Enter: s.busy = true
	case .Leave: s.busy = false
	case .Close: s.open = false
	case .Open: s.open = true
	case .Move: s.place = a.at
	case .Present:
		look: cf.Look
		if s.busy {look = .Busy}
		else if !s.marked {look = .Unmarked}
		else if !s.open {look = .Unanswered}
		else {look = .Marked}
		at := cf.Anchors{{f64(s.place), 0, 0, 1}, {f64(s.place), 0, 0, 1}}
		if cf.step(&s.follow, look, at) {s.tells += 1}
	}
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "st.marked", e.marked, s.marked)
	ok = q.check_field(diffs, "st.busy", e.busy, s.busy) && ok
	ok = q.check_field(diffs, "st.open", e.open, s.open) && ok
	ok = q.check_field(diffs, "st.place", e.place, s.place) && ok
	ok = q.check_field(diffs, "st.seen", e.seen, int(s.follow.seen[0].x) if s.follow.valid else -1) && ok
	ok = q.check_field(diffs, "st.tells", e.tells, s.tells) && ok
	return ok
}

action_name :: proc(a: Action) -> string {return names[int(a.op)]}

main :: proc() {
	os.exit(q.run_cli(q.Driver(State, Expected, Action){
		name = "follow",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
	}))
}
