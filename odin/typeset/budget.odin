#+private
package typeset

// A counting allocator wrapped around the caller's fallible scratch allocator.
// It enforces MAX_PROVIDER_ALLOC over the live requests of one render, records
// the peak and can inject a failure at a chosen request for sweeps. Callers
// must free with sizes (delete of slices and dynamic arrays), never with bare
// free of a single pointer, because the live total is reduced by old_size.

import "base:runtime"

Budget :: struct {
	parent:     runtime.Allocator,
	limit:      int,
	live:       int,
	peak:       int,
	requests:   int, // allocation requests seen, including refused ones
	allocs:     int,
	frees:      int,
	refused:    int,
	fail_at:    int, // zero based request index to refuse, or -1
	fail_count: int, // a request index at or above fail_at is refused while count > 0
}

budget_init :: proc(b: ^Budget, parent: runtime.Allocator, limit := MAX_PROVIDER_ALLOC) {
	b^ = Budget {
		parent  = parent,
		limit   = limit,
		fail_at = -1,
	}
}

budget_allocator :: proc(b: ^Budget) -> runtime.Allocator {
	return runtime.Allocator{procedure = budget_proc, data = b}
}

@(private = "file")
budget_charge :: proc(b: ^Budget, amount: int) -> bool {
	b.requests += 1
	if b.fail_at >= 0 && b.requests - 1 >= b.fail_at && b.fail_count > 0 {
		b.fail_count -= 1
		b.refused += 1
		return false
	}
	if amount < 0 || !alloc_admit(u64(b.live), u64(amount)) || amount > b.limit - b.live {
		b.refused += 1
		return false
	}
	b.live += amount
	if b.live > b.peak {
		b.peak = b.live
	}
	return true
}

budget_proc :: proc(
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
	b := (^Budget)(data)
	p := b.parent
	if p.procedure == nil {
		return nil, .Out_Of_Memory
	}
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if !budget_charge(b, size) {
			return nil, .Out_Of_Memory
		}
		out, err := p.procedure(p.data, mode, size, alignment, old_memory, old_size, loc)
		if err != nil {
			b.live -= size
			return nil, err
		}
		b.allocs += 1
		return out, nil
	case .Free:
		if old_memory == nil {
			return nil, nil
		}
		out, err := p.procedure(p.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil {
			b.live -= old_size
			b.frees += 1
		}
		return out, err
	case .Resize, .Resize_Non_Zeroed:
		if old_memory == nil {
			if !budget_charge(b, size) {
				return nil, .Out_Of_Memory
			}
		} else if size > old_size {
			if !budget_charge(b, size - old_size) {
				return nil, .Out_Of_Memory
			}
		} else {
			b.requests += 1
		}
		out, err := p.procedure(p.data, mode, size, alignment, old_memory, old_size, loc)
		if err != nil {
			if old_memory == nil {
				b.live -= size
			} else if size > old_size {
				b.live -= size - old_size
			}
			return nil, err
		}
		if old_memory != nil && size < old_size {
			b.live -= old_size - size
		}
		b.allocs += 1
		return out, nil
	case .Free_All, .Query_Info:
		return nil, .Mode_Not_Implemented
	case .Query_Features:
		set := (^runtime.Allocator_Mode_Set)(old_memory)
		if set != nil {
			set^ = {.Alloc, .Alloc_Non_Zeroed, .Free, .Resize, .Resize_Non_Zeroed, .Query_Features}
		}
		return nil, nil
	}
	return nil, .Mode_Not_Implemented
}
