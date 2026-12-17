package main

// Replay the partial single-slot model against the production decision function.
// This does not model a host, identity, tickets, or resource ownership.
import "core:mem"
import "core:os"
import d "../decisions"
import q "../../../vendor/raven/quint-odin"

Row :: struct { op, state: string, debt, accepted: bool }
Action :: struct { op: string, debt: bool }
State :: struct { ready: bool, slot: d.Slot_State, op: string, debt, accepted: bool }
FIELDS := []string{"op", "state", "debt", "accepted"}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Row, err: q.Decode_Error) {
	q.require_exact_fields(row, FIELDS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.state = q.expect_string(q.field_value(row, "state")) or_return
	r.debt = q.expect_bool(q.field_value(row, "debt")) or_return
	r.accepted = q.expect_bool(q.field_value(row, "accepted")) or_return
	return r, nil
}
decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	e := decode_expected(row, a) or_return
	return {e.op, e.debt}, nil
}
apply_init :: proc(s: ^State, a: Action) -> bool {
	if s.ready || a.op != "init" || a.debt {return false}
	s^ = {ready = true, slot = .Free, op = "init"}
	return true
}
apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {return false}
	act: d.Slot_Action
	switch a.op {
	case "admit": act = .Admit; s.op = "admit"
	case "setup_ok": act = .Setup_Ok; s.op = "setup_ok"
	case "setup_failed": act = .Setup_Failed; s.op = "setup_failed"
	case "unavailable": act = .Unavailable; s.op = "unavailable"
	case "revoke": act = .Revoke; s.op = "revoke"
	case "retry": act = .Retry; s.op = "retry"
	case "drained": act = .Drained; s.op = "drained"
	case: return false
	}
	s.slot, s.accepted = d.slot_transition(s.slot, act, a.debt)
	// The action string belongs to the driver's per-step arena. Retain the
	// corresponding static literal above rather than borrowing that string.
	s.debt = a.debt
	return true
}
compare :: proc(s: ^State, e: Row, diffs: ^[dynamic]q.Field_Diff) -> bool {
	name := ""
	switch s.slot {
	case .Free: name = "free"
	case .Starting: name = "starting"
	case .Live: name = "live"
	case .Failed: name = "failed"
	case .Draining: name = "draining"
	}
	ok := q.check_field(diffs, "op", e.op, s.op)
	ok = q.check_field(diffs, "state", e.state, name) && ok
	ok = q.check_field(diffs, "debt", e.debt, s.debt) && ok
	ok = q.check_field(diffs, "accepted", e.accepted, s.accepted) && ok
	return ok
}
action_name :: proc(a: Action) -> string {return a.op}
cleanup :: proc(s: ^State) {s^ = {}}
main :: proc() {
	os.exit(q.run_cli(q.Driver(State, Row, Action){name = "editor_video_partial_lifecycle", decode_action = decode_action, decode_expected = decode_expected, apply_init = apply_init, apply_step = apply_step, compare = compare, action_name = action_name, cleanup = cleanup}))
}
