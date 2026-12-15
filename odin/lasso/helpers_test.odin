#+test
package lasso

// Shared test helpers: a counting, failing allocator and fixture builders.

import "base:runtime"

Fail_State :: struct {
	backing:  runtime.Allocator,
	count:    int, // allocation events seen
	fail_at:  int, // 1-based ordinal that fails; 0 never fails
	live:     int, // allocations minus frees
}

fail_proc :: proc(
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
	s := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		s.count += 1
		if s.fail_at != 0 && s.count == s.fail_at {
			return nil, .Out_Of_Memory
		}
		if mode == .Alloc || mode == .Alloc_Non_Zeroed {
			s.live += 1
		}
	case .Free:
		s.live -= 1
	}
	return s.backing.procedure(s.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(s: ^Fail_State) -> runtime.Allocator {
	s.backing = context.allocator
	return runtime.Allocator{fail_proc, s}
}

text_target :: proc(id: u64, from, to: uint, box: Box) -> Target {
	return Target{box = box, kind = .Text, id = id, from = from, to = to}
}

media_target :: proc(id: u64, box: Box) -> Target {
	return Target{box = box, kind = .Media, id = id}
}

// A large square that contains every fixture box.
BIG := [4]Point{{-100, -100}, {100, -100}, {100, 100}, {-100, 100}}

// Selection holds slices and is not comparable; this is the zero check.
zero_selection :: proc(s: Selection) -> bool {
	return s.ranges == nil && len(s.text) == 0 && s.media == nil && !s.has_crop && s.crop == Box{}
}
