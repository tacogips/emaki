#+test
package machine

import "core:mem"
import "core:slice"
import "core:testing"

// Allocator that counts calls and can refuse growth. Backed by the test
// allocator, whose tracking reports leaks and bad frees.
Probe :: struct {
	backing:    mem.Allocator,
	fail:       bool,
	allocs:     int,
	frees:      int,
	attempts:   int,
	last_size:  int,
	last_align: int,
}

probe_proc :: proc(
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
	p := (^Probe)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		p.attempts += 1
		p.last_size = size
		p.last_align = alignment
		if p.fail {
			return nil, .Out_Of_Memory
		}
		p.allocs += 1
	case .Free:
		p.frees += 1
	}
	return p.backing.procedure(p.backing.data, mode, size, alignment, old, old_size, loc)
}

probe_make :: proc(p: ^Probe) -> mem.Allocator {
	p.backing = context.allocator
	return mem.Allocator{procedure = probe_proc, data = p}
}

expect_items :: proc(t: ^testing.T, e: ^Effects($T), want: []T, loc := #caller_location) {
	testing.expect_value(t, effects_len(e), len(want), loc)
	testing.expect_value(t, effects_is_empty(e), len(want) == 0, loc)
	testing.expect(t, slice.equal(effects_items(e), want), "items differ", loc = loc)
}

@(test)
seq_zero_value_and_issue :: proc(t: ^testing.T) {
	s: Seq
	testing.expect_value(t, seq_current(s), Attempt(0))
	testing.expect(t, seq_is_current(s, 0))
	a := seq_issue(&s)
	testing.expect_value(t, a, Attempt(1))
	testing.expect(t, seq_is_current(s, a))
	b := seq_issue(&s)
	testing.expect(t, a != b)
	testing.expect(t, !seq_is_current(s, a))
	testing.expect(t, seq_is_current(s, b))
	testing.expect_value(t, seq_current(s), b)
	// Testing a token never advances the sequence.
	_ = seq_is_current(s, a)
	testing.expect_value(t, seq_current(s), b)
}

@(test)
seq_wraps_modulo_two_to_the_64 :: proc(t: ^testing.T) {
	for seed in ([]u64{0, 1, max(u64) - 1, max(u64), 1 << 63, (1 << 63) - 1}) {
		s := seq_from_attempt(Attempt(seed))
		testing.expect_value(t, seq_current(s), Attempt(seed))
		prev := seq_current(s)
		for _ in 0 ..< 5 {
			a := seq_issue(&s)
			testing.expect_value(t, u64(a), u64(prev) + 1)
			testing.expect(t, a != prev)
			testing.expect(t, seq_is_current(s, a))
			testing.expect(t, !seq_is_current(s, prev))
			prev = a
		}
	}
	s := seq_from_attempt(Attempt(max(u64)))
	testing.expect_value(t, seq_issue(&s), Attempt(0))
	testing.expect_value(t, seq_issue(&s), Attempt(1))
	// A token held for a full cycle matches again.
	s = Seq {
		last = 5,
	}
	old := seq_current(s)
	s.last = 4
	testing.expect(t, !seq_is_current(s, old))
	s.last += 1
	testing.expect(t, seq_is_current(s, old))
}

@(test)
effects_zero_value_and_constructors :: proc(t: ^testing.T) {
	probe: Probe
	allocator := probe_make(&probe)
	e: Effects(int)
	expect_items(t, &e, []int{})
	one := effects_one(7)
	expect_items(t, &one, []int{7})
	two := effects_two(7, 8)
	expect_items(t, &two, []int{7, 8})
	none := effects_none(int)
	expect_items(t, &none, []int{})
	// Up to two values never touch the allocator, even a missing one.
	testing.expect_value(t, effects_push(&e, 1, {}), Error.None)
	testing.expect_value(t, effects_push(&e, 2, {}), Error.None)
	testing.expect_value(t, effects_extend(&one, []int{9}, {}), Error.None)
	expect_items(t, &e, []int{1, 2})
	expect_items(t, &one, []int{7, 9})
	testing.expect_value(t, probe.attempts, 0)
	// The third value is the first spill.
	testing.expect_value(t, effects_push(&e, 3, allocator), Error.None)
	testing.expect_value(t, probe.allocs, 1)
	expect_items(t, &e, []int{1, 2, 3})
	effects_destroy(&e)
	testing.expect_value(t, probe.frees, 1)
}

@(test)
effects_rejected_spill_leaves_every_prefix_intact :: proc(t: ^testing.T) {
	for start in 0 ..= 2 {
		for added in 1 ..= 6 {
			if start + added <= INLINE {
				continue
			}
			probe: Probe
			allocator := probe_make(&probe)
			e: Effects(int)
			want := make([dynamic]int, context.temp_allocator)
			for i in 0 ..< start {
				effects_push(&e, i + 10, allocator)
				append(&want, i + 10)
			}
			extra := make([]int, added, context.temp_allocator)
			for i in 0 ..< added {
				extra[i] = i + 100
			}
			probe.fail = true
			testing.expect_value(t, effects_extend(&e, extra, allocator), Error.Out_Of_Memory)
			expect_items(t, &e, want[:])
			testing.expect_value(t, e.cap, 0)
			probe.fail = false
			testing.expect_value(t, effects_extend(&e, extra, allocator), Error.None)
			append(&want, ..extra)
			expect_items(t, &e, want[:])
			effects_destroy(&e)
			testing.expect_value(t, probe.allocs, probe.frees)
			testing.expect_value(t, probe.allocs, 1)
		}
	}
}

@(test)
effects_every_growth_can_fail_without_loss :: proc(t: ^testing.T) {
	probe: Probe
	allocator := probe_make(&probe)
	e: Effects(int)
	want := make([dynamic]int, context.temp_allocator)
	for i in 0 ..< 70 {
		before_cap := e.cap
		before_heap := e.heap
		needs_growth := len(want) >= max(before_cap, INLINE)
		if needs_growth {
			probe.fail = true
			testing.expect_value(t, effects_push(&e, i, allocator), Error.Out_Of_Memory)
			testing.expect_value(t, e.cap, before_cap)
			testing.expect(t, e.heap == before_heap)
			expect_items(t, &e, want[:])
			probe.fail = false
		}
		testing.expect_value(t, effects_push(&e, i, allocator), Error.None)
		append(&want, i)
		expect_items(t, &e, want[:])
	}
	// Doubling keeps the allocation count logarithmic.
	testing.expect(t, probe.allocs <= 6)
	testing.expect_value(t, probe.frees, probe.allocs - 1)
	effects_destroy(&e)
	testing.expect_value(t, probe.frees, probe.allocs)
}

@(test)
effects_self_extend_with_and_without_growth :: proc(t: ^testing.T) {
	for count in 0 ..= 12 {
		for lo in 0 ..= count {
			for hi in lo ..= count {
				// lo = 0, hi = count is the whole batch; the rest are sub-slices.
				probe: Probe
				allocator := probe_make(&probe)
				e: Effects(int)
				want := make([dynamic]int, context.temp_allocator)
				for i in 0 ..< count {
					testing.expect_value(t, effects_push(&e, i + 1, allocator), Error.None)
					append(&want, i + 1)
				}
				view := effects_items(&e)[lo:hi]
				expected := slice.clone_to_dynamic(want[:], context.temp_allocator)
				append(&expected, ..want[lo:hi])
				testing.expect_value(t, effects_extend(&e, view, allocator), Error.None)
				expect_items(t, &e, expected[:])
				effects_destroy(&e)
				testing.expect_value(t, probe.allocs, probe.frees)
			}
		}
	}
}

@(test)
effects_failed_self_extend_rolls_back :: proc(t: ^testing.T) {
	for count in 1 ..= 9 {
		probe: Probe
		allocator := probe_make(&probe)
		e: Effects(int)
		want := make([dynamic]int, context.temp_allocator)
		for i in 0 ..< count {
			effects_push(&e, i, allocator)
			append(&want, i)
		}
		// Fill to capacity so that the next extension must grow.
		for effects_len(&e) < max(e.cap, INLINE) {
			effects_push(&e, 99, allocator)
			append(&want, 99)
		}
		heap := e.heap
		cap_before := e.cap
		probe.fail = true
		view := effects_items(&e)
		testing.expect_value(t, effects_extend(&e, view, allocator), Error.Out_Of_Memory)
		testing.expect(t, e.heap == heap)
		testing.expect_value(t, e.cap, cap_before)
		expect_items(t, &e, want[:])
		testing.expect(t, slice.equal(view, want[:]), "borrowed view must stay valid after rejection")
		probe.fail = false
		effects_destroy(&e)
		testing.expect_value(t, probe.allocs, probe.frees)
	}
}

@(test)
effects_destroy_is_idempotent_and_resets :: proc(t: ^testing.T) {
	probe: Probe
	allocator := probe_make(&probe)
	e: Effects(int)
	for i in 0 ..< 9 {
		effects_push(&e, i, allocator)
	}
	effects_reset(&e)
	released := probe.frees
	testing.expect_value(t, released, probe.allocs)
	testing.expect(t, e == Effects(int){})
	effects_destroy(&e)
	effects_reset(&e)
	testing.expect_value(t, probe.frees, released)
	expect_items(t, &e, []int{})
	// The list is reusable and may now adopt another allocator.
	other: Probe
	other_allocator := probe_make(&other)
	for i in 0 ..< 3 {
		testing.expect_value(t, effects_push(&e, i, other_allocator), Error.None)
	}
	expect_items(t, &e, []int{0, 1, 2})
	effects_destroy(&e)
	testing.expect_value(t, other.frees, 1)
	// Inline-only destruction needs no allocator at all.
	small := effects_two(1, 2)
	effects_destroy(&small)
	expect_items(t, &small, []int{})
}

@(test)
effects_reject_mismatched_and_missing_allocators :: proc(t: ^testing.T) {
	first, second: Probe
	a := probe_make(&first)
	b := probe_make(&second)
	e: Effects(int)
	testing.expect_value(t, effects_extend(&e, []int{1, 2, 3}, {}), Error.Invalid_Allocator)
	expect_items(t, &e, []int{})
	for i in 0 ..< 3 {
		effects_push(&e, i, a)
	}
	testing.expect_value(t, effects_push(&e, 9, b), Error.Allocator_Mismatch)
	testing.expect_value(t, effects_push(&e, 9, {}), Error.Allocator_Mismatch)
	// A mismatch is reported even when the capacity would have sufficed.
	testing.expect(t, e.cap > e.count)
	expect_items(t, &e, []int{0, 1, 2})
	testing.expect_value(t, second.attempts, 0)
	testing.expect_value(t, effects_push(&e, 3, a), Error.None)
	// An empty extension is a no-op for any allocator.
	testing.expect_value(t, effects_extend(&e, nil, b), Error.None)
	testing.expect_value(t, effects_extend(&e, []int{}, {}), Error.None)
	expect_items(t, &e, []int{0, 1, 2, 3})
	effects_destroy(&e)
	testing.expect_value(t, first.allocs, first.frees)
}

@(test)
effects_support_zero_sized_elements :: proc(t: ^testing.T) {
	Unit :: struct {}
	e: Effects(Unit)
	for _ in 0 ..< 100 {
		testing.expect_value(t, effects_push(&e, Unit{}, {}), Error.None)
	}
	testing.expect_value(t, effects_len(&e), 100)
	testing.expect_value(t, len(effects_items(&e)), 100)
	testing.expect_value(t, effects_extend(&e, effects_items(&e), {}), Error.None)
	testing.expect_value(t, effects_len(&e), 200)
	effects_destroy(&e)
	testing.expect(t, effects_is_empty(&e))
	e.count = max(int)
	testing.expect_value(t, effects_push(&e, Unit{}, {}), Error.Overflow)
	testing.expect_value(t, e.count, max(int))
	e = {}
}

@(test)
effects_check_arithmetic_limits :: proc(t: ^testing.T) {
	probe: Probe
	allocator := probe_make(&probe)

	// Count overflow is detected before any allocation.
	e: Effects(u8)
	e.count = max(int) - 1
	testing.expect_value(t, effects_extend(&e, []u8{1, 2}, allocator), Error.Overflow)
	testing.expect_value(t, e.count, max(int) - 1)
	testing.expect_value(t, probe.attempts, 0)
	e = {}

	// Byte-count overflow for wide elements.
	Wide :: struct {
		v: [16]u8,
	}
	w: Effects(Wide)
	max_elems := max(int) / size_of(Wide)
	w.count = max_elems
	testing.expect_value(t, effects_push(&w, Wide{}, allocator), Error.Overflow)
	testing.expect_value(t, w.count, max_elems)
	testing.expect_value(t, probe.attempts, 0)
	w = {}

	// Doubling would overflow: the request is clamped to the exact need and
	// made once. The allocator refuses, so no storage is dereferenced.
	huge: Effects(u8)
	spare: [1]u8
	huge.heap = raw_data(spare[:])
	huge.cap = max(int) / 2 + 1
	huge.count = huge.cap
	huge.allocator = allocator
	probe.fail = true
	testing.expect_value(t, effects_push(&huge, 1, allocator), Error.Out_Of_Memory)
	testing.expect_value(t, probe.attempts, 1)
	testing.expect_value(t, probe.last_size, max(int) / 2 + 2)
	testing.expect_value(t, huge.count, max(int) / 2 + 1)

	// Doubling in range is exact.
	huge.cap = 1 << 20
	huge.count = huge.cap
	testing.expect_value(t, effects_push(&huge, 1, allocator), Error.Out_Of_Memory)
	testing.expect_value(t, probe.last_size, 1 << 21)

	// The largest count cannot grow at all.
	huge.cap = max(int)
	huge.count = max(int)
	probe.attempts = 0
	testing.expect_value(t, effects_push(&huge, 1, allocator), Error.Overflow)
	testing.expect_value(t, probe.attempts, 0)
}

@(test)
effects_alignment_and_borrowed_payloads :: proc(t: ^testing.T) {
	Aligned :: struct #align (32) {
		p: ^int,
	}
	probe: Probe
	allocator := probe_make(&probe)
	value := 41
	e: Effects(Aligned)
	for _ in 0 ..< 9 {
		testing.expect_value(t, effects_push(&e, Aligned{&value}, allocator), Error.None)
	}
	testing.expect(t, probe.last_align >= 32)
	testing.expect_value(t, uintptr(e.heap) % 32, uintptr(0))
	for item in effects_items(&e) {
		testing.expect(t, item.p == &value)
	}
	effects_destroy(&e)
	// The pointee is borrowed, not owned.
	testing.expect_value(t, value, 41)
	testing.expect_value(t, probe.allocs, probe.frees)
}
