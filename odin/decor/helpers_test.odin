#+test
package decor

// Shared helpers for the unit tests (compiled only by `odin test`).

import "core:mem"
import "core:testing"
import "../document"

begin_track :: proc(tr: ^mem.Tracking_Allocator) -> mem.Allocator {
	mem.tracking_allocator_init(tr, context.allocator)
	return mem.tracking_allocator(tr)
}

// Declare `defer end_track` FIRST so owners destroyed by later defers are
// released before the leak check runs.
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

// ---------------------------------------------------------------------------

RED :: Rgba{1, 0, 0, 1}
BLUE :: Rgba{0, 0, 1, 1}
GREEN :: Rgba{0, 1, 0, 1}

mk :: proc(from, to: uint, color: Maybe(Rgba) = nil) -> Mark {
	return Mark{from = from, to = to, style = Mark_Style{color = color}}
}

mk_width :: proc(from, to: uint, width: f32) -> Mark {
	return Mark{from = from, to = to, style = Mark_Style{min_width = width}}
}

lf :: proc(pos: uint, color: Maybe(Rgba) = nil) -> Line_Format {
	return Line_Format{pos = pos, style = Line_Format_Style{color = color}}
}

doc_new :: proc(t: ^testing.T, text: string, a: mem.Allocator, loc := #caller_location) -> document.Document {
	d: document.Document
	err := document.document_init(&d, text, a)
	testing.expect_value(t, err, document.Error.None, loc = loc)
	return d
}

store_new :: proc(t: ^testing.T, a: mem.Allocator, loc := #caller_location) -> Decor_Store {
	s: Decor_Store
	err := store_init(&s, a)
	testing.expect_value(t, err, Error.None, loc = loc)
	return s
}

// marks_of returns the owner's marks borrowed from the store (empty if absent).
marks_of :: proc(s: ^Decor_Store, owner: string) -> []Mark {
	m, _ := store_owner_marks(s, owner)
	return m
}

expect_marks :: proc(t: ^testing.T, s: ^Decor_Store, owner: string, want: []Mark, loc := #caller_location) {
	got := marks_of(s, owner)
	testing.expectf(t, len(got) == len(want), "owner %q: %d marks, want %d", owner, len(got), len(want), loc = loc)
	if len(got) != len(want) {
		return
	}
	for i in 0 ..< len(want) {
		testing.expectf(t, got[i] == want[i], "owner %q mark %d: got %v want %v", owner, i, got[i], want[i], loc = loc)
	}
}

// all_marks_ordered is the full ordered filter used as the index oracle.
all_marks_ordered :: proc(s: ^Decor_Store, allocator := context.temp_allocator) -> []Mark {
	out := make([dynamic]Mark, 0, 16, allocator)
	it := store_marks_iter(s)
	for {
		_, m, ok := mark_iter_next(&it)
		if !ok {
			break
		}
		append(&out, m)
	}
	return out[:]
}

// xorshift64 deterministic generator for randomized comparisons.
rng_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}
