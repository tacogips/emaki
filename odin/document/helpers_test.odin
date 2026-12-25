#+test
package document

// Shared helpers for the unit tests (compiled only by `odin test`).

import "core:mem"
import "core:testing"
import "core:unicode/utf8"

// begin_track wraps the current allocator in a tracking allocator and returns
// it. Pair with `defer end_track(t, &tr)` declared FIRST, so owners destroyed
// by later defers are released before the leak check runs.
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

// ---------------------------------------------------------------------------

count_scalars :: proc(s: string) -> int {
	n := 0
	for _ in s {
		n += 1
	}
	return n
}

// B(s, i): byte length of the UTF-8 encoding of the first i scalars of s.
scalar_to_byte :: proc(s: string, scalars: int) -> int {
	off := 0
	n := 0
	for r in s {
		if n == scalars {
			break
		}
		off += utf8.rune_size(r)
		n += 1
	}
	return off
}

doc_new :: proc(t: ^testing.T, text: string, a: mem.Allocator, loc := #caller_location) -> Document {
	d: Document
	err := document_init(&d, text, a)
	testing.expect_value(t, err, Error.None, loc = loc)
	return d
}

entry_new :: proc(
	t: ^testing.T,
	a: mem.Allocator,
	before, after: string,
	bsel, asel: Selection,
	loc := #caller_location,
) -> History_Entry {
	e: History_Entry
	err := entry_init(&e, before, after, bsel, asel, a)
	testing.expect_value(t, err, Error.None, loc = loc)
	return e
}

history_same :: proc(x, y: ^History) -> bool {
	if x.budget != y.budget || x.total != y.total || x.reduced != y.reduced {
		return false
	}
	// Only the live entries: eviction leaves dead slots in front of them, a clone has none.
	if history_undo_depth(x) != history_undo_depth(y) || history_redo_depth(x) != history_redo_depth(y) {
		return false
	}
	for i in 0 ..< history_undo_depth(x) {
		a, _ := history_undo_at(x, i)
		b, _ := history_undo_at(y, i)
		if a != b {
			return false
		}
	}
	for i in 0 ..< history_redo_depth(x) {
		a, _ := history_redo_at(x, i)
		b, _ := history_redo_at(y, i)
		if a != b {
			return false
		}
	}
	return true
}

// Charges of a stack, oldest first.
stack_bytes :: proc(a: [dynamic]History_Entry) -> (sum: uint) {
	for e in a {
		sum += e.bytes
	}
	return
}
