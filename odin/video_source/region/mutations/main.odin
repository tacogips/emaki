package main

import "core:fmt"
import "core:mem"
import "core:os"
import d "../../decisions"
import q "../../../../vendor/raven/quint-odin"

// The command, slot, and cancellation request come only from production
// decisions. The ITF supplies a script and the external cleanup response.
Action :: struct {op: string, allowed: bool}
Observation :: struct {
	bound, cancel, retired: bool,
	phase, commands, cancellations: int,
}
State :: struct {
	capacity: int,
	shown, attempted: bool,
	seen: Observation,
}

decode :: proc(row: q.Record, alloc: mem.Allocator) -> (a: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, {"op","allowed","bound","cancel","retired","phase","commands","cancellations"}) or_return
	op := q.expect_string(q.require_field(row,"op") or_return) or_return
	a.op = fmt.aprintf("%s",op,allocator = alloc)
	a.allowed = q.expect_bool(q.require_field(row,"allowed") or_return) or_return
	return a, {}
}

expected :: proc(row: q.Record, alloc: mem.Allocator) -> (v: Observation, err: q.Decode_Error) {
	v.bound = q.expect_bool(q.require_field(row,"bound") or_return) or_return
	v.cancel = q.expect_bool(q.require_field(row,"cancel") or_return) or_return
	v.retired = q.expect_bool(q.require_field(row,"retired") or_return) or_return
	v.phase = q.expect_int(q.require_field(row,"phase") or_return,int) or_return
	v.commands = q.expect_int(q.require_field(row,"commands") or_return,int) or_return
	v.cancellations = q.expect_int(q.require_field(row,"cancellations") or_return,int) or_return
	return v, {}
}

initialize :: proc(s: ^State, a: Action) -> bool {
	s^ = {}
	return a.op == "init" && !a.allowed
}

step :: proc(s: ^State, a: Action) -> bool {
	switch a.op {
	case "open1":
		if s.capacity != 0 || a.allowed {return false}
		s.capacity = 1
	case "show":
		if s.capacity != 1 || s.shown || a.allowed {return false}
		s.shown = true
	case "encode":
		if !s.shown || s.attempted || d.preflight(true,0,s.capacity) != .Ok {return false}
		s.attempted = true
		slot := d.import_effect(1,{session = 1},1,true)
		if slot.phase != .Ready {return false}
		draw := d.region_effect(slot.phase,true,false)
		s.seen.bound,s.seen.cancel = draw.bound,draw.cancel
		s.seen.phase = int(draw.phase)
		if draw.bound {s.seen.commands += 1}
		if draw.cancel {
			s.seen.cancellations += 1
			retire := d.cancel_effect(draw.phase,a.allowed)
			s.seen.retired,s.seen.phase = retire.retired,int(retire.phase)
		}
	case: return false
	}
	return true
}

compare :: proc(s: ^State, e: Observation, diffs: ^[dynamic]q.Field_Diff) -> bool {
	v := s.seen
	return q.check_field(diffs,"bound",e.bound,v.bound) &&
	       q.check_field(diffs,"cancel",e.cancel,v.cancel) &&
	       q.check_field(diffs,"retired",e.retired,v.retired) &&
	       q.check_field(diffs,"phase",e.phase,v.phase) &&
	       q.check_field(diffs,"commands",e.commands,v.commands) &&
	       q.check_field(diffs,"cancellations",e.cancellations,v.cancellations)
}

cleanup :: proc(s: ^State) {}
name :: proc(a: Action) -> string {return a.op}
main :: proc() {
	driver := q.Driver(State,Observation,Action){
		name = "region-skip", decode_action = decode, decode_expected = expected,
		apply_init = initialize, apply_step = step, compare = compare, cleanup = cleanup, action_name = name,
	}
	os.exit(q.run_cli(driver))
}
