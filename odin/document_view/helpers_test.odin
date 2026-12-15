#+test
package document_view

import "base:runtime"
import "core:testing"
import "../document"
import "../lasso"
import "../stream"

// Fault is an allocator wrapper that fails every recoverable allocation
// after `budget` successful ones. calls counts attempts that reached it.
Fault :: struct {
	backing: runtime.Allocator,
	budget:  int,
	calls:   int,
	failed:  bool,
}

fault_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.calls > f.budget {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fault_allocator :: proc(f: ^Fault) -> runtime.Allocator {
	return runtime.Allocator{procedure = fault_proc, data = f}
}

// open creates a view with a reliable allocator.
open :: proc(t: ^testing.T) -> View {
	v: View
	testing.expect_value(t, init(&v), Error.None)
	return v
}

// open_entries binds an Entries feed.
open_entries :: proc(t: ^testing.T, entries: []stream.Entry_View) -> View {
	v := open(t)
	_, err := set_source(&v, entries)
	testing.expect_value(t, err, Error.None)
	return v
}

ab_feed := [2]stream.Entry_View {
	{id = 1, role = .User, content = "ab"},
	{id = 2, role = .Assistant, content = "😀c\n猫", streaming = true},
}

// live_of samples a Live consistent with the view's committed state.
live_of :: proc(v: ^View, text_revision, serial: u64, vp := lasso.Box{0, 0, 200, 200}) -> Live {
	sel, _ := selection(v)
	top, _ := scroll_top(v)
	return Live {
		lifetime_id = 1,
		text_revision = text_revision,
		pass_serial = serial,
		generation = generation(v),
		scroll_y = top,
		viewport = vp,
		wrap = true,
		wrap_width = 200,
		selection = sel,
	}
}

// ab_rows lays out "ab\n😀c\n猫" (entry 2 starts at byte 3).
ab_rows :: proc() -> [3]Layout_Row {
	return [3]Layout_Row {
		{line = 0, from = 0, to = 2, box = {0, 0, 100, 20}},
		{line = 1, from = 3, to = 8, box = {0, 20, 100, 40}},
		{line = 2, from = 9, to = 12, box = {0, 40, 100, 60}},
	}
}

expect_range :: proc(t: ^testing.T, got: document.Range, from, to: uint, loc := #caller_location) {
	testing.expect_value(t, got.from, from, loc)
	testing.expect_value(t, got.to, to, loc)
}
