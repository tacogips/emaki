package main

// Replays machine.qnt traces against the public machine API. Every
// transition is driven from the typed action alone; the model's expected state
// is only ever compared with what the implementation reports.

import "core:mem"
import "core:os"
import machine ".."
import q "../../../quint-odin"

// Rejects every request, as an exhausted allocator would.
Refused :: struct {
	calls: int,
}

refuse_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	r := (^Refused)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		r.calls += 1
		return nil, .Out_Of_Memory
	}
	return nil, nil
}

State :: struct {
	seq:      machine.Seq,
	effects:  machine.Effects(u64),
	refused:  Refused,
	observed: bool,
	accepted: bool,
}

// The model records unused action fields as zero or empty; anything else is
// a malformed trace, not a transition to interpret.
well_formed :: proc(a: Action, takes_arg, takes_values: bool) -> bool {
	return (takes_arg || a.arg == 0) && (takes_values || len(a.values) == 0)
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || !well_formed(a, true, false) {
		return false
	}
	machine.effects_destroy(&s.effects)
	s^ = {}
	s.seq = machine.seq_from_attempt(machine.Attempt(a.arg))
	s.accepted = true
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	s.observed = false
	s.accepted = true
	err := machine.Error.None
	switch a.op {
	case "issue":
		if !well_formed(a, false, false) {return false}
		machine.seq_issue(&s.seq)
	case "probe":
		if !well_formed(a, true, false) {return false}
		s.observed = machine.seq_is_current(s.seq, machine.Attempt(a.arg))
	case "push":
		if !well_formed(a, true, false) {return false}
		err = machine.effects_push(&s.effects, a.arg, context.allocator)
	case "extend":
		if !well_formed(a, false, true) {return false}
		err = machine.effects_extend(&s.effects, a.values, context.allocator)
	case "double":
		if !well_formed(a, false, false) {return false}
		// The whole batch is both the receiver and the source.
		err = machine.effects_extend(&s.effects, machine.effects_items(&s.effects), context.allocator)
	case "refuse":
		if !well_formed(a, true, false) {return false}
		s.refused = {}
		rejecting := mem.Allocator {
			procedure = refuse_proc,
			data      = &s.refused,
		}
		err = machine.effects_push(&s.effects, a.arg, rejecting)
		if err == .Out_Of_Memory && s.refused.calls == 0 {
			return false // an error the refused allocator never produced
		}
	case "reset":
		if !well_formed(a, false, false) {return false}
		machine.effects_reset(&s.effects)
	case:
		return false // "init" after the first state, or an unknown operation
	}
	s.accepted = err == .None
	return true
}

compare :: proc(s: ^State, expected: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "generation", expected.generation, u64(machine.seq_current(s.seq)))
	ok = q.check_field(diffs, "observed", expected.observed, s.observed) && ok
	ok = q.check_list(diffs, "pending", expected.pending, machine.effects_items(&s.effects)) && ok
	ok = q.check_field(diffs, "accepted", expected.accepted, s.accepted) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	machine.effects_destroy(&s.effects)
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "machine",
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
