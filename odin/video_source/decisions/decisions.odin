package decisions

// Bound remains live while a poll is pending, regardless of submission state.
Phase :: enum u8 { Vacant, Ready, Bound }
Gate_Status :: enum u8 { Ok, Owner, Stale, Duplicate, Phase }
Operation :: enum u8 { Current, Discard, Poll }
Stamp :: struct { session, binding, request, sequence, slot: u64 }
Receipt :: struct {
	owner, generation: u64,
	slot: u32,
	stamp: Stamp,
	route: u8,
}
Slot :: struct {
	generation: u64,
	phase: Phase,
	stamp: Stamp,
	route: u8,
}

// A retired slot retains its generation to distinguish duplicates from stale keys.
receipt_gate :: proc(owner: u64, slots: []Slot, receipt: Receipt, op: Operation) -> Gate_Status {
	if owner == 0 || receipt.owner != owner { return .Owner }
	if u64(receipt.slot) >= u64(len(slots)) || receipt.generation == 0 { return .Stale }
	s := slots[receipt.slot]
	if s.generation != receipt.generation { return .Stale }
	if s.phase == .Vacant { return .Duplicate }
	if s.stamp != receipt.stamp || s.route != receipt.route { return .Stale }
	switch op {
	case .Discard:
		if s.phase == .Ready || s.phase == .Bound { return .Ok }
	case .Current, .Poll:
		if s.phase == .Bound { return .Ok }
	}
	return .Phase
}

Poll_Result :: enum u8 { Pending, Ok, GPU_Error, Other_Error }
Poll_Effect :: struct { phase: Phase, retired, publishable: bool }

// A refused cancellation retains the ticket and its resource debt. The pool
// decides whether a bound command was discarded; this helper consumes only the
// observed cancellation result.
cancel_effect :: proc(phase: Phase, succeeded: bool) -> Poll_Effect {
	if succeeded && (phase == .Ready || phase == .Bound) {
		return {phase = .Vacant, retired = true}
	}
	return {phase = phase}
}

// Only terminal completion retires debt; publication also requires freshness.
poll_effect :: proc(phase: Phase, result: Poll_Result, current: bool) -> Poll_Effect {
	if phase != .Bound { return {phase = phase} }
	switch result {
	case .Ok:
		return {phase = .Vacant, retired = true, publishable = current}
	case .GPU_Error:
		return {phase = .Vacant, retired = true}
	case .Pending, .Other_Error:
		return {phase = phase}
	}
	return {phase = phase}
}

Preflight :: enum u8 { Ok, Input, Full }

preflight :: proc(handles: bool, used, capacity: int) -> Preflight {
	if !handles {return .Input}
	if used >= capacity {return .Full}
	return .Ok
}

// Import establishes debt before releasing the playback lease. Only a
// successful draw binds the ticket. Failed draws remain cancellable.
import_effect :: proc(generation: u64, stamp: Stamp, route: u8, retained: bool) -> Slot {
	if !retained {return {}}
	return {generation, .Ready, stamp, route}
}

draw_effect :: proc(phase: Phase, succeeded: bool) -> Phase {
	if phase == .Ready && succeeded {return .Bound}
	return phase
}
