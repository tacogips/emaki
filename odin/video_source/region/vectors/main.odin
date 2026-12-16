package main

import "core:fmt"
import d "../../decisions"

// Enumerate inputs, not expected results; the implementation supplies outputs.
main :: proc() {
	for scenario in 0 ..< 6 {
		for phase in 0 ..< 3 {
			for op in 0 ..< 3 {
				max_key := ~u64(0)
				slots := [2]d.Slot{
					{generation = max_key, phase = d.Phase(phase), stamp = {max_key, max_key, max_key, max_key, max_key}, route = 255},
					d.import_effect(1, {1, 1, 1, 1, 1}, 1, true),
				}
				receipt := d.Receipt{owner = max_key, generation = max_key, slot = 0, stamp = slots[0].stamp, route = 255}
				owner := max_key
				switch scenario {
				case 0: owner = 0; receipt.owner = 0
				case 1:
				case 2: receipt.slot = ~u32(0)
				case 3: receipt.generation = max_key - 1
				case 4: slots[0].stamp.request = 1
				case 5:
					slots[0], slots[1] = slots[1], slots[0]
					receipt.slot = 1
				}
				before := slots
				result := d.receipt_gate(owner, slots[:], receipt, d.Operation(op))
				if slots != before {panic("receipt validation mutated the pool")}
				fmt.printf("receipt_edge %d %d %d | %d\n", scenario, phase, op, u8(result))
			}
		}
	}
	for status in 0 ..< 9 {
		for encoded in 0 ..< 2 {
			for success in 0 ..< 2 {
				// One neighboring bound ticket must survive every outcome.
				slots := [2]d.Slot{
					{generation = 2, phase = .Bound, stamp = {1, 2, 3, 4, 5}, route = 2},
					d.import_effect(1, {1, 1, 1, 1, 1}, 1, true),
				}
				neighbor := slots[0]
				effect := d.region_effect(slots[1].phase, status == 0, encoded == 1)
				phase := effect.phase
				retired := false
				if effect.cancel {
					cleanup := d.cancel_effect(phase, success == 1)
					phase = cleanup.phase
					retired = cleanup.retired
				}
				slots[1].phase = phase
				if slots[0] != neighbor {panic("neighbor changed")}
				used, commands := 0, 0
				for slot in slots {
					if slot.phase != .Vacant {used += 1}
					if slot.phase == .Bound {commands += 1}
				}
				fmt.printf("composed %d %d %d | %d %d %d %d %d %d %d %d\n", status, encoded, success,
				           status, u8(phase), int(effect.bound), int(effect.cancel), int(retired), int(phase != .Vacant), used - 1, commands - 1)
			}
		}
	}
	// Mutate each component separately and in combinations to exercise precedence.
	for mask in 0 ..< 1024 {
		for phase in 0 ..< 3 {
			for op in 0 ..< 3 {
				slots := [1]d.Slot{{generation = 1, phase = d.Phase(phase), stamp = {1, 1, 1, 1, 1}, route = 1}}
				receipt := d.Receipt{owner = 1, generation = 1, slot = 0, stamp = {1, 1, 1, 1, 1}, route = 1}
				if mask & 1 != 0 {receipt.owner = 2}
				if mask & 2 != 0 {receipt.slot = 1}
				if mask & 4 != 0 {receipt.generation = 2}
				if mask & 8 != 0 {receipt.stamp.session = 2}
				if mask & 16 != 0 {receipt.stamp.binding = 2}
				if mask & 32 != 0 {receipt.stamp.request = 2}
				if mask & 64 != 0 {receipt.stamp.sequence = 2}
				if mask & 128 != 0 {receipt.stamp.slot = 2}
				if mask & 256 != 0 {receipt.route = 2}
				if mask & 512 != 0 {receipt.generation = 0}
				result := d.receipt_gate(1, slots[:], receipt, d.Operation(op))
				fmt.printf("receipt %d %d %d | %d\n", mask, phase, op, u8(result))
			}
		}
	}
	for handles in 0 ..< 2 {
		for capacity in 1 ..= 16 {
			for used in 0 ..= capacity + 1 {
				result := d.preflight(handles == 1, used, capacity)
				fmt.printf("preflight %d %d %d | %d\n", handles, capacity, used, u8(result))
			}
		}
	}
	for p in 0 ..< 3 {
		for ok in 0 ..< 2 {
			for encoded in 0 ..< 2 {
				e := d.region_effect(d.Phase(p), ok == 1, encoded == 1)
				fmt.printf("region %d %d %d | %d %d %d\n", p, ok, encoded,
				           u8(e.phase), int(e.bound), int(e.cancel))
			}
		}
		for success in 0 ..< 2 {
			e := d.cancel_effect(d.Phase(p), success == 1)
			fmt.printf("cancel %d %d | %d %d %d\n", p, success,
			           u8(e.phase), int(e.retired), int(e.publishable))
		}
		for result in 0 ..< 4 {
			for fresh in 0 ..< 2 {
				e := d.poll_effect(d.Phase(p), d.Poll_Result(result), fresh == 1)
				fmt.printf("poll %d %d %d | %d %d %d\n", p, result, fresh,
				           u8(e.phase), int(e.retired), int(e.publishable))
			}
		}
	}
}
