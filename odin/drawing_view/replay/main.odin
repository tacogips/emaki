package main

// Real Odin replay of odin/drawing_view/frame.qnt ITF traces.
//
// Each trace starts from `init` and then drives the production reducer
// (lifecycle.step, the same procedure frame.odin uses) with decoded inputs only: operation,
// slot, injected staging/preflight outcome, late error, empty-work flag and ticket. The
// expected state is never copied into the implementation. After every step both slots
// (phase, payload identity, serial, live ticket and acquire/release counts), the returned
// error, ticket and release/adopt flags and the pre-state witness are compared field by
// field.
//
// The model's serial ceiling is the constant CEIL below, mirrored from frame.qnt.
// Memory: values decoded for a step live in the driver's per-step arena.

import "core:fmt"
import "core:mem"
import "core:os"
import lc "../lifecycle"
import q "../../../vendor/raven/quint-odin"

CEIL :: 3

Action :: struct {
	op:      string,
	slot:    int,
	outcome: string,
	late:    string,
	empty:   bool,
	ticket:  u64,
}

Exp_Slot :: struct {
	phase:    string,
	payload:  u64,
	serial:   u64,
	ticket:   u64,
	acquired: u64,
	released: u64,
}

Expected :: struct {
	op:          string,
	err:         string,
	ticket:      u64,
	release_old: bool,
	adopt:       bool,
	slots:       [2]Exp_Slot,
	pre:         [2]Exp_Slot,
}

State :: struct {
	slots: [2]lc.Slot,
	pre:   [2]lc.Slot,
	op:    string,
	res:   lc.Result,
	ready: bool,
}

VARS := []string {
	"op", "a_slot", "a_outcome", "a_late", "a_empty", "a_ticket", "r_err", "r_ticket", "r_release",
	"r_adopt", "slots", "pre",
}

SLOT_FIELDS := []string{"phase", "payload", "serial", "ticket", "acquired", "released"}

err_name :: proc(e: lc.Error) -> string {
	switch e {
	case .None:
		return "none"
	case .Bad_Input:
		return "bad_input"
	case .Not_Ready:
		return "not_ready"
	case .Busy:
		return "busy"
	case .Stale:
		return "stale"
	case .Limit:
		return "limit"
	case .Allocation:
		return "allocation"
	case .Paths:
		return "paths"
	case .Text:
		return "text"
	case .Metal:
		return "metal"
	}
	return "?"
}

phase_name :: proc(p: lc.Phase) -> string {
	switch p {
	case .Empty:
		return "empty"
	case .Ready:
		return "ready"
	case .Held:
		return "held"
	}
	return "?"
}

err_of :: proc(name: string) -> (e: lc.Error, ok: bool) {
	for v in lc.Error {
		if err_name(v) == name {
			return v, true
		}
	}
	return {}, false
}

op_of :: proc(name: string) -> (op: lc.Op, ok: bool) {
	switch name {
	case "prepare":
		return .Prepare, true
	case "encode":
		return .Encode, true
	case "done":
		return .Done, true
	case "destroy":
		return .Destroy, true
	}
	return {}, false
}

decode_slot :: proc(v: q.Value) -> (s: Exp_Slot, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, SLOT_FIELDS) or_return
	s.phase = q.expect_string(q.field_value(rec, "phase")) or_return
	s.payload = q.expect_int(q.field_value(rec, "payload"), u64) or_return
	s.serial = q.expect_int(q.field_value(rec, "serial"), u64) or_return
	s.ticket = q.expect_int(q.field_value(rec, "ticket"), u64) or_return
	s.acquired = q.expect_int(q.field_value(rec, "acquired"), u64) or_return
	s.released = q.expect_int(q.field_value(rec, "released"), u64) or_return
	return s, nil
}

decode_slots :: proc(v: q.Value) -> (out: [2]Exp_Slot, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	if len(list) != 2 {
		return {}, q.Decode_Fault{kind = .Type_Mismatch, detail = "slot list must have exactly two entries"}
	}
	for item, k in list {
		out[k] = decode_slot(item) or_return
	}
	return out, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.slot = q.expect_int(q.field_value(row, "a_slot"), int) or_return
	r.outcome = q.expect_string(q.field_value(row, "a_outcome")) or_return
	r.late = q.expect_string(q.field_value(row, "a_late")) or_return
	r.empty = q.expect_bool(q.field_value(row, "a_empty")) or_return
	r.ticket = q.expect_int(q.field_value(row, "a_ticket"), u64) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.err = q.expect_string(q.field_value(row, "r_err")) or_return
	r.ticket = q.expect_int(q.field_value(row, "r_ticket"), u64) or_return
	r.release_old = q.expect_bool(q.field_value(row, "r_release")) or_return
	r.adopt = q.expect_bool(q.field_value(row, "r_adopt")) or_return
	r.slots = decode_slots(q.field_value(row, "slots")) or_return
	r.pre = decode_slots(q.field_value(row, "pre")) or_return
	return r, nil
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	s^ = {}
	s.op = "init"
	s.ready = true
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready || a.slot < 0 || a.slot > 1 {
		return false
	}
	op, okop := op_of(a.op)
	outcome, ok1 := err_of(a.outcome)
	late, ok2 := err_of(a.late)
	if !okop || !ok1 || !ok2 {
		return false
	}
	s.pre = s.slots
	s.op = a.op
	s.res = lc.step(&s.slots[a.slot], lc.Input{op = op, outcome = outcome, late = late, empty = a.empty, ticket = a.ticket}, CEIL)
	return true
}

label :: proc(name: string, k: int, field: string) -> string {
	return fmt.tprintf("%s[%d].%s", name, k, field)
}

check_slots :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, want: [2]Exp_Slot, got: [2]lc.Slot) -> bool {
	ok := true
	for k in 0 ..< 2 {
		w, g := want[k], got[k]
		ok = q.check_field(diffs, label(name, k, "phase"), w.phase, phase_name(g.phase)) && ok
		ok = q.check_field(diffs, label(name, k, "payload"), w.payload, g.payload) && ok
		ok = q.check_field(diffs, label(name, k, "serial"), w.serial, g.serial) && ok
		ok = q.check_field(diffs, label(name, k, "ticket"), w.ticket, g.ticket) && ok
		ok = q.check_field(diffs, label(name, k, "acquired"), w.acquired, g.acquired) && ok
		ok = q.check_field(diffs, label(name, k, "released"), w.released, g.released) && ok
	}
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "r_err", e.err, err_name(s.res.err)) && ok
	ok = q.check_field(diffs, "r_ticket", e.ticket, s.res.ticket) && ok
	ok = q.check_field(diffs, "r_release", e.release_old, s.res.release_old) && ok
	ok = q.check_field(diffs, "r_adopt", e.adopt, s.res.adopt) && ok
	ok = check_slots(diffs, "slots", e.slots, s.slots) && ok
	ok = check_slots(diffs, "pre", e.pre, s.pre) && ok
	for k in 0 ..< 2 {
		if !lc.slot_consistent(s.slots[k]) {
			append(diffs, q.Field_Diff{"slot_consistent", "true", "false"})
			ok = false
		}
	}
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
		name            = "drawing_view",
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
