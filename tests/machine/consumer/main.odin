package main

// External caller of emaki:machine. It prints the same vectors as the Rust
// driver in tests/machine/vectors.rs; odin/machine/check.py compares them.
// Build with -collection:emaki=odin.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import machine "emaki:machine"

value :: proc(r: u32) -> u64 {
	if r % 5 == 0 {
		return max(u64) - u64(r % 3)
	}
	return u64(r % 1000)
}

show :: proc(b: ^strings.Builder, ep, step: u32, e: ^machine.Effects(u64)) {
	items := machine.effects_items(e)
	fmt.sbprintf(b, "eff %d %d %d %v ", ep, step, len(items), machine.effects_is_empty(e))
	for item, i in items {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		fmt.sbprintf(b, "%d", item)
	}
	strings.write_byte(b, '\n')
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)

	out: strings.Builder
	strings.builder_init(&out)
	for seed in ([]u64{0, 1, max(u64) - 1, max(u64), 1 << 63, (1 << 63) - 1}) {
		s := machine.seq_from_attempt(machine.Attempt(seed))
		for _ in 0 ..< 5 {
			before := machine.seq_current(s)
			a := machine.seq_issue(&s)
			fmt.sbprintfln(
				&out,
				"seq %d %d %d %v %v %v",
				seed,
				u64(a),
				u64(machine.seq_current(s)),
				machine.seq_is_current(s, a),
				machine.seq_is_current(s, before),
				before != a,
			)
		}
	}

	state := u32(0xb569_d52d)
	next :: proc(st: ^u32) -> u32 {
		st^ ~= st^ << 13
		st^ ~= st^ >> 17
		st^ ~= st^ << 5
		return st^
	}
	failed := false
	for ep in u32(0) ..< 64 {
		e: machine.Effects(u64)
		switch ep % 3 {
		case 0:
			e = machine.effects_none(u64)
		case 1:
			e = machine.effects_one(value(next(&state)))
		case:
			a := value(next(&state))
			b := value(next(&state))
			e = machine.effects_two(a, b)
		}
		show(&out, ep, 0, &e)
		for step in u32(1) ..= 12 {
			err := machine.Error.None
			switch next(&state) % 3 {
			case 0:
				err = machine.effects_push(&e, value(next(&state)), context.allocator)
			case 1:
				k := next(&state) % 5
				xs: [4]u64
				for i in 0 ..< k {
					xs[i] = value(next(&state))
				}
				err = machine.effects_extend(&e, xs[:k], context.allocator)
			}
			if err != .None {
				fmt.eprintfln("episode %d step %d: %v", ep, step, err)
				failed = true
			}
			show(&out, ep, step, &e)
		}
		machine.effects_destroy(&e)
	}
	fmt.print(strings.to_string(out))
	strings.builder_destroy(&out)
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln("memory error: %d leaks, %d bad frees", len(track.allocation_map), len(track.bad_free_array))
		failed = true
	}
	if failed {
		os.exit(1)
	}
}
