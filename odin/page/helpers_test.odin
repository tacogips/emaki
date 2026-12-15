#+test
package page

// Shared helpers for the unit tests (compiled only by `odin test`).

import "core:mem"
import "core:testing"

// begin_track wraps the current allocator in a tracking allocator. Pair with
// `defer end_track(t, &tr)` declared FIRST so owners destroyed by later defers are released
// before the leak check runs.
begin_track :: proc(tr: ^mem.Tracking_Allocator) -> mem.Allocator {
	mem.tracking_allocator_init(tr, context.allocator)
	return mem.tracking_allocator(tr)
}

end_track :: proc(t: ^testing.T, tr: ^mem.Tracking_Allocator) {
	testing.expectf(t, len(tr.allocation_map) == 0, "%d leaked allocations", len(tr.allocation_map))
	testing.expectf(t, len(tr.bad_free_array) == 0, "%d bad frees", len(tr.bad_free_array))
	mem.tracking_allocator_destroy(tr)
}

// Fail_Alloc fails the fail_at-th (1-based) allocating call after arm().
Fail_Alloc :: struct {
	backing: mem.Allocator,
	calls:   int,
	fail_at: int, // 0 = never
	failed:  bool,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.calls == f.fail_at {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_alloc_make :: proc(f: ^Fail_Alloc, backing: mem.Allocator) -> mem.Allocator {
	f^ = Fail_Alloc{backing = backing}
	return mem.Allocator{procedure = fail_alloc_proc, data = f}
}

arm :: proc(f: ^Fail_Alloc, n: int) {
	f.calls = 0
	f.fail_at = n
	f.failed = false
}

// xorshift64 with shifts 13, 7, 17 (u64 truncation). Used for the recorded seeds.
xorshift :: proc(s: ^u64) -> u64 {
	x := s^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	s^ = x
	return x
}

poly_rect :: proc(x0, y0, x1, y1: u16) -> [4]Norm_Pt {
	return [4]Norm_Pt{{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}
}
