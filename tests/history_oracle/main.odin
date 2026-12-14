package main

import "core:fmt"
import d "../../odin/document"

next :: proc(seed: ^u64) -> u64 {
	seed^ ~= seed^ << 13
	seed^ ~= seed^ >> 7
	seed^ ~= seed^ << 17
	return seed^
}

// Match test_oracle_history_rows, but emit actual state for independent Lean execution.
main :: proc() {
	seed: u64 = 0x0123_4567_89ab_cdef
	for i in 0 ..< 220 {
		budget := uint(next(&seed) % 500) + 1
		if i == 0 {budget = 0}
		h: d.History
		d.history_init(&h, budget, context.allocator)
		defer d.history_destroy(&h)
		fmt.print(budget)
		for _ in 0 ..< 12 {
			x := next(&seed)
			op := uint(x % 6)
			if op >= 2 {op = 2 + uint((x >> 8) % 178)}
			fmt.printf(" %d", op)
			entry: d.History_Entry
			if op < 2 {
				step := d.history_undo if op == 0 else d.history_redo
				found, err := step(&h, &entry)
				assert(err == .None)
				if found {d.entry_destroy(&entry)}
			} else {
				err := d.entry_init_with_bytes(&entry, "", "", {}, {}, op, context.allocator)
				assert(err == .None)
				push_err := d.history_push(&h, &entry)
				assert(push_err == .None)
			}
		}
		fmt.printfln(" %d %d %d %d", d.history_undo_depth(&h), d.history_redo_depth(&h),
			d.history_total_bytes(&h), int(d.history_reduced(&h)))
	}
}
