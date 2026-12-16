#+test
package decisions

import "core:testing"

// Explicit contract table, including inconsistent observations: only a Ready,
// successful, actually encoded draw may bind an imported ticket.
@(test)
region_effect_contract :: proc(t: ^testing.T) {
	Case :: struct { phase: Phase, ok, encoded: bool, want: Region_Effect }
	cases := [12]Case{
		{.Vacant, false, false, {.Vacant, false, false}},
		{.Vacant, false, true,  {.Vacant, false, false}},
		{.Vacant, true,  false, {.Vacant, false, false}},
		{.Vacant, true,  true,  {.Vacant, false, false}},
		{.Ready,  false, false, {.Ready, false, true}},
		{.Ready,  false, true,  {.Ready, false, true}},
		{.Ready,  true,  false, {.Ready, false, true}},
		{.Ready,  true,  true,  {.Bound, true, false}},
		{.Bound,  false, false, {.Bound, false, false}},
		{.Bound,  false, true,  {.Bound, false, false}},
		{.Bound,  true,  false, {.Bound, false, false}},
		{.Bound,  true,  true,  {.Bound, false, false}},
	}
	for c in cases {
		got := region_effect(c.phase, c.ok, c.encoded)
		testing.expect_value(t, got.phase, c.want.phase)
		testing.expect_value(t, got.bound, c.want.bound)
		testing.expect_value(t, got.cancel, c.want.cancel)
	}
}

// A clean skip retires the ticket; a refused cancellation preserves it for
// discard, while current and poll remain forbidden in Ready.
@(test)
region_skip_cleanup_ownership :: proc(t: ^testing.T) {
	effect := region_effect(.Ready, true, false)
	testing.expect_value(t, effect.bound, false)
	testing.expect_value(t, effect.cancel, true)
	stamp := Stamp{session = 1, request = 2, sequence = 3, slot = 4}
	receipt := Receipt{owner = 9, generation = 7, slot = 0, stamp = stamp, route = 1}
	slots := [1]Slot{{generation = 7, phase = effect.phase, stamp = stamp, route = 1}}
	refused := cancel_effect(effect.phase, false)
	testing.expect_value(t, refused.retired, false)
	testing.expect_value(t, refused.phase, Phase.Ready)
	testing.expect_value(t, receipt_gate(9, slots[:], receipt, .Discard), .Ok)
	testing.expect_value(t, receipt_gate(9, slots[:], receipt, .Current), .Phase)
	testing.expect_value(t, receipt_gate(9, slots[:], receipt, .Poll), .Phase)
	retired := cancel_effect(effect.phase, true)
	testing.expect_value(t, retired.retired, true)
	testing.expect_value(t, retired.phase, Phase.Vacant)
	slots[0].phase = retired.phase
	testing.expect_value(t, receipt_gate(9, slots[:], receipt, .Discard), .Duplicate)
}

// Terminal polling must retire stale work as well; freshness controls only
// publication. Pending and other errors retain the command obligation.
@(test)
region_poll_lifecycle_contract :: proc(t: ^testing.T) {
	Case :: struct { result: Poll_Result, current: bool, want: Poll_Effect }
	cases := [8]Case{
		{.Pending,     false, {.Bound, false, false}},
		{.Pending,     true,  {.Bound, false, false}},
		{.Other_Error, false, {.Bound, false, false}},
		{.Other_Error, true,  {.Bound, false, false}},
		{.Ok,          false, {.Vacant, true, false}},
		{.Ok,          true,  {.Vacant, true, true}},
		{.GPU_Error,   false, {.Vacant, true, false}},
		{.GPU_Error,   true,  {.Vacant, true, false}},
	}
	for c in cases {
		got := poll_effect(.Bound, c.result, c.current)
		testing.expect_value(t, got.phase, c.want.phase)
		testing.expect_value(t, got.retired, c.want.retired)
		testing.expect_value(t, got.publishable, c.want.publishable)
		phases := [2]Phase{.Vacant, .Ready}
		for phase in phases {
			inert := poll_effect(phase, c.result, c.current)
			testing.expect_value(t, inert.phase, phase)
			testing.expect_value(t, inert.retired, false)
			testing.expect_value(t, inert.publishable, false)
		}
	}
}

// A skip on one imported ticket cannot change a bound sibling's gate.
@(test)
region_skip_preserves_bound_sibling :: proc(t: ^testing.T) {
	stamp := Stamp{session = 1, binding = 2, request = 3, sequence = 4, slot = 5}
	sibling := Receipt{owner = 9, generation = 8, slot = 1, stamp = stamp, route = 1}
	slots := [2]Slot{
		{generation = 7, phase = .Ready, stamp = stamp, route = 1},
		{generation = 8, phase = .Bound, stamp = stamp, route = 1},
	}
	effect := region_effect(slots[0].phase, true, false)
	testing.expect_value(t, effect.bound, false)
	testing.expect_value(t, effect.cancel, true)
	cleanup := cancel_effect(effect.phase, true)
	slots[0].phase = cleanup.phase
	testing.expect_value(t, cleanup.retired, true)
	testing.expect_value(t, receipt_gate(9, slots[:], sibling, .Current), .Ok)
	testing.expect_value(t, receipt_gate(9, slots[:], sibling, .Poll), .Ok)
	testing.expect_value(t, slots[1].generation, u64(8))
	testing.expect_value(t, slots[1].phase, Phase.Bound)
}

// Reuse of a retired slot must invalidate the old receipt, even when the
// same display is acquired again with an otherwise identical key.
@(test)
region_skip_reuse_rejects_old_receipt :: proc(t: ^testing.T) {
	stamp := Stamp{session = 1, binding = 2, request = 3, sequence = 4, slot = 5}
	old := Receipt{owner = 9, generation = 7, slot = 0, stamp = stamp, route = 1}
	slots := [1]Slot{{generation = 7, phase = .Ready, stamp = stamp, route = 1}}
	skip := region_effect(slots[0].phase, true, false)
	testing.expect_value(t, skip.bound, false)
	testing.expect_value(t, skip.cancel, true)
	cleanup := cancel_effect(skip.phase, true)
	testing.expect_value(t, cleanup.retired, true)
	slots[0].phase = cleanup.phase
	testing.expect_value(t, receipt_gate(9, slots[:], old, .Discard), .Duplicate)
	slots[0].generation = 8
	slots[0].phase = .Ready
	new := Receipt{owner = 9, generation = 8, slot = 0, stamp = stamp, route = 1}
	operations := [3]Operation{.Current, .Discard, .Poll}
	for op in operations {
		testing.expect_value(t, receipt_gate(9, slots[:], old, op), .Stale)
	}
	draw := region_effect(slots[0].phase, true, true)
	testing.expect_value(t, draw.bound, true)
	testing.expect_value(t, draw.cancel, false)
	slots[0].phase = draw.phase
	testing.expect_value(t, receipt_gate(9, slots[:], new, .Current), .Ok)
	testing.expect_value(t, receipt_gate(9, slots[:], new, .Poll), .Ok)
}
