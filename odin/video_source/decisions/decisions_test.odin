#+test
package decisions

import "core:testing"

// Invalid handles take precedence over saturation; the last free slot is usable.
@(test)
preflight_handle_and_capacity_boundaries :: proc(t: ^testing.T) {
	for capacity in 1..=16 {
		for used in 0..=capacity+1 {
			testing.expect_value(t, preflight(false, used, capacity), .Input)
			expected := Preflight.Ok
			if used >= capacity { expected = .Full }
			testing.expect_value(t, preflight(true, used, capacity), expected)
		}
	}
}

@(test)
cancel_preserves_debt_on_refusal :: proc(t: ^testing.T) {
	phases := [3]Phase{.Vacant, .Ready, .Bound}
	for phase in phases {
		refused := cancel_effect(phase, false)
		testing.expect_value(t, refused.phase, phase)
		testing.expect_value(t, refused.retired, false)
		testing.expect_value(t, refused.publishable, false)
		accepted := cancel_effect(phase, true)
		testing.expect_value(t, accepted.retired, phase != .Vacant)
		testing.expect_value(t, accepted.phase, Phase.Vacant)
		testing.expect_value(t, accepted.publishable, false)
	}
}

@(test)
receipt_precedence :: proc(t: ^testing.T) {
	stamp := Stamp{session = 1, request = 2, sequence = 3, slot = 4}
	slots := [1]Slot{{generation = 7, phase = .Bound, stamp = stamp, route = 1}}
	r := Receipt{owner = 9, generation = 7, slot = 0, stamp = stamp, route = 1}
	testing.expect_value(t, receipt_gate(9, slots[:], r, .Poll), .Ok)
	bad := r
	bad.owner = 8
	bad.slot = 9
	testing.expect_value(t, receipt_gate(9, slots[:], bad, .Poll), .Owner)
	bad = r
	bad.generation = 8
	testing.expect_value(t, receipt_gate(9, slots[:], bad, .Poll), .Stale)
	slots[0].phase = .Vacant
	bad = r
	bad.route = 2
	testing.expect_value(t, receipt_gate(9, slots[:], bad, .Poll), .Duplicate)
	slots[0].phase = .Ready
	testing.expect_value(t, receipt_gate(9, slots[:], bad, .Poll), .Stale)
	testing.expect_value(t, receipt_gate(9, slots[:], r, .Poll), .Phase)
	testing.expect_value(t, receipt_gate(9, slots[:], r, .Discard), .Ok)
}

@(test)
completion_retirement :: proc(t: ^testing.T) {
	results := [4]Poll_Result{.Pending, .Ok, .GPU_Error, .Other_Error}
	values := [2]bool{false, true}
	for result in results {
		for current in values {
			e := poll_effect(.Bound, result, current)
			terminal := result == .Ok || result == .GPU_Error
			testing.expect_value(t, e.retired, terminal)
			testing.expect_value(t, e.publishable, result == .Ok && current)
			testing.expect_value(t, e.phase == .Vacant, terminal)
		}
	}
}

// Table-driven contract cases exercise precedence when multiple fields are invalid.
@(test)
receipt_contract_matrix :: proc(t: ^testing.T) {
 stamp := Stamp{session = 1, request = 2, sequence = 3, slot = 4}
 phases := [3]Phase{.Vacant, .Ready, .Bound}
 ops := [3]Operation{.Current, .Discard, .Poll}
 for phase in phases {
  for op in ops {
   slots := [1]Slot{{generation = 7, phase = phase, stamp = stamp, route = 1}}
   valid := Receipt{owner = 9, generation = 7, slot = 0, stamp = stamp, route = 1}
   expected := Gate_Status.Phase
   if phase == .Vacant { expected = .Duplicate } else if phase == .Bound || op == .Discard { expected = .Ok }
   testing.expect_value(t, receipt_gate(9, slots[:], valid, op), expected)
   bad := valid
   bad.owner = 0
   bad.generation = 0
   bad.slot = 2
   testing.expect_value(t, receipt_gate(9, slots[:], bad, op), .Owner)
   testing.expect_value(t, receipt_gate(0, slots[:], valid, op), .Owner)
   bad = valid
   bad.slot = 1
   testing.expect_value(t, receipt_gate(9, slots[:], bad, op), .Stale)
   bad = valid
   bad.generation = 0
   testing.expect_value(t, receipt_gate(9, slots[:], bad, op), .Stale)
   bad.generation = 8
   testing.expect_value(t, receipt_gate(9, slots[:], bad, op), .Stale)
   for field in 0..<6 {
    bad = valid
    switch field {
    case 0: bad.stamp.session += 1
    case 1: bad.stamp.request += 1
    case 2: bad.stamp.sequence += 1
    case 3: bad.stamp.slot += 1
    case 4: bad.route += 1
    case 5: bad.stamp.binding += 1
    }
    mismatch := Gate_Status.Stale
    if phase == .Vacant { mismatch = .Duplicate }
    testing.expect_value(t, receipt_gate(9, slots[:], bad, op), mismatch)
   }
  }
 }
}

@(test)
non_bound_poll_never_retires_or_publishes :: proc(t: ^testing.T) {
 phases := [2]Phase{.Vacant, .Ready}
 results := [4]Poll_Result{.Pending, .Ok, .GPU_Error, .Other_Error}
 values := [2]bool{false, true}
 for phase in phases {
  for result in results {
   for current in values {
    effect := poll_effect(phase, result, current)
    testing.expect_value(t, effect.phase, phase)
    testing.expect_value(t, effect.retired, false)
    testing.expect_value(t, effect.publishable, false)
   }
  }
 }
}

// Receipts address one slot: adjacent live or retired slots cannot validate it.
@(test)
receipt_uses_indexed_slot_without_mutation :: proc(t: ^testing.T) {
 stamp := Stamp{session = 11, request = 12, sequence = 13, slot = 14}
 slots := [3]Slot{
  {generation = 5, phase = .Bound, stamp = stamp, route = 1},
  {generation = 6, phase = .Ready, stamp = stamp, route = 2},
  {generation = 7, phase = .Vacant, stamp = stamp, route = 3},
 }
 original := slots
 r := Receipt{owner = 9, generation = 6, slot = 1, stamp = stamp, route = 2}
 testing.expect_value(t, receipt_gate(9, slots[:], r, .Discard), .Ok)
 testing.expect_value(t, receipt_gate(9, slots[:], r, .Poll), .Phase)
 r.slot = 0
 testing.expect_value(t, receipt_gate(9, slots[:], r, .Discard), .Stale)
 r.slot = 2
 testing.expect_value(t, receipt_gate(9, slots[:], r, .Discard), .Stale)
 r.generation = 7
 testing.expect_value(t, receipt_gate(9, slots[:], r, .Discard), .Duplicate)
 for i in 0..<len(slots) {
  testing.expect_value(t, slots[i], original[i])
 }
}
