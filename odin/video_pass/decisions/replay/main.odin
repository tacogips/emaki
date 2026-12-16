package main

import "core:mem"
import "core:os"
import d ".."
import q "../../../../vendor/raven/quint-odin"

Snapshot :: struct {
	phase, hold: int,
	token, sticky, retired, failed: bool,
}

Expected :: struct {
	pre, post: Snapshot,
	accepted: bool,
}

Actual :: struct {
	state: d.Disposition_State,
	pre: Snapshot,
	accepted: bool,
}

FIELDS := []string{"pre", "post", "op", "accepted"}
STATE_FIELDS := []string{"phase", "hold", "token", "sticky", "retired", "failed"}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (op: int, err: q.Decode_Error) {
	q.require_exact_fields(row, FIELDS) or_return
	return q.expect_int(q.field_value(row, "op"), int)
}

decode :: proc(value: q.Value) -> (s: Snapshot, err: q.Decode_Error) {
	record := q.expect_record(value) or_return
	q.require_exact_fields(record, STATE_FIELDS) or_return
	s.phase = q.expect_int(q.field_value(record, "phase"), int) or_return
	s.hold = q.expect_int(q.field_value(record, "hold"), int) or_return
	s.token = q.expect_bool(q.field_value(record, "token")) or_return
	s.sticky = q.expect_bool(q.field_value(record, "sticky")) or_return
	s.retired = q.expect_bool(q.field_value(record, "retired")) or_return
	s.failed = q.expect_bool(q.field_value(record, "failed")) or_return
	return
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (e: Expected, err: q.Decode_Error) {
	e.pre = decode(q.field_value(row, "pre")) or_return
	e.post = decode(q.field_value(row, "post")) or_return
	e.accepted = q.expect_bool(q.field_value(row, "accepted")) or_return
	return
}

snapshot :: proc(s: d.Disposition_State) -> Snapshot {
	return {int(s.phase), int(s.hold), s.token, s.sticky_failure, s.painter_retired, s.retirement_failed}
}

begin :: proc(s: ^Actual, op: int) -> bool {
	s^ = {accepted=true}
	return op == -1
}

step :: proc(s: ^Actual, op: int) -> bool {
	if op < 0 || op > 6 {return false}
	s.pre = snapshot(s.state)
	s.accepted = d.disposition_step(&s.state, d.Disposition_Action(op))
	return true
}

compare :: proc(s: ^Actual, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "accepted", e.accepted, s.accepted)
	ok = q.check_field(diffs, "pre", e.pre, s.pre) && ok
	ok = q.check_field(diffs, "post", e.post, snapshot(s.state)) && ok
	return ok
}

name :: proc(op: int) -> string {
	if op < 0 || op > 6 {return "init"}
	names := [7]string{"authorize", "discard", "transfer", "quarantine", "terminal", "failed", "abort"}
	return names[op]
}

cleanup :: proc(s: ^Actual) {s^ = {}}

main :: proc() {
	driver := q.Driver(Actual, Expected, int){
		name="video_pass_disposition", decode_action=decode_action, decode_expected=decode_expected,
		apply_init=begin, apply_step=step, compare=compare, action_name=name, cleanup=cleanup,
	}
	os.exit(q.run_cli(driver))
}
