// quota.odin: one allocator that charges every watch-owned allocation against a shared budget.
//
// Each block is `pad` bytes of alignment padding, whose last BLOCK_HEADER bytes hold the block's
// bookkeeping, followed by the payload. The charge is pad + size and is checked before the
// backing allocator is called, refunded in full when the block is released and, on resize,
// admitted while the old block is still live (peak pressure). A failed allocation or resize
// changes nothing: the reservation is only recorded after the backing allocation succeeded and a
// failed resize keeps the old block and its charge.
//
// The Quota struct must stay at one address while its allocator is in use and must outlive every
// block (no block may be released after the Quota is gone).
package emaki_diagram_watch

import "core:mem"

Block_Header :: struct {
	size: u64, // payload bytes
	pad:  u64, // padding bytes in front of the payload (at least BLOCK_HEADER)
}
#assert(size_of(Block_Header) == int(BLOCK_HEADER))

Quota :: struct {
	backing:   mem.Allocator,
	limit:     u64,
	used:      u64, // sum of the charges of all live blocks
	peak:      u64,
	live:      int, // live blocks
	attempts:  int, // allocation attempts, including refused ones
	fail_at:   int, // fault injection: the attempt with this 1-based number fails (0: never)
	denied:    int, // attempts refused by the limit
	underflow: int, // frees that exceeded the charge (never expected)
}

quota_init :: proc(q: ^Quota, backing: mem.Allocator, limit: u64) {
	q^ = Quota {
		backing = backing,
		limit   = limit,
	}
}

quota_allocator :: proc(q: ^Quota) -> mem.Allocator {
	return mem.Allocator{procedure = quota_proc, data = q}
}

@(private = "file")
quota_take :: proc(q: ^Quota, size, align: int) -> (rawptr, bool) {
	q.attempts += 1
	if q.fail_at != 0 && q.attempts == q.fail_at {return nil, false}
	charged, pad, ok := charge_for(size, align)
	if !ok {return nil, false}
	if !within(q.used, q.limit, charged) {
		q.denied += 1
		return nil, false
	}
	raw, err := mem.alloc(int(charged), int(pad), q.backing)
	if err != nil || raw == nil {return nil, false}
	user := rawptr(uintptr(raw) + uintptr(pad))
	hdr := (^Block_Header)(uintptr(user) - uintptr(BLOCK_HEADER))
	hdr^ = Block_Header {
		size = u64(size),
		pad  = pad,
	}
	q.used += charged
	q.peak = max(q.peak, q.used)
	q.live += 1
	return user, true
}

@(private = "file")
quota_release :: proc(q: ^Quota, user: rawptr) {
	hdr := (^Block_Header)(uintptr(user) - uintptr(BLOCK_HEADER))
	charged := hdr.pad + hdr.size
	raw := rawptr(uintptr(user) - uintptr(hdr.pad))
	if q.used >= charged {
		q.used -= charged
	} else {
		q.used = 0
		q.underflow += 1
	}
	q.live -= 1
	mem.free(raw, q.backing)
}

quota_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	q := (^Quota)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if size == 0 {return nil, nil}
		p, ok := quota_take(q, size, alignment)
		if !ok {return nil, .Out_Of_Memory}
		return mem.byte_slice(p, size), nil
	case .Free:
		if old_memory != nil {quota_release(q, old_memory)}
		return nil, nil
	case .Free_All:
		return nil, .Mode_Not_Implemented
	case .Resize, .Resize_Non_Zeroed:
		if old_memory == nil {
			if size == 0 {return nil, nil}
			p, ok := quota_take(q, size, alignment)
			if !ok {return nil, .Out_Of_Memory}
			return mem.byte_slice(p, size), nil
		}
		if size == 0 {
			quota_release(q, old_memory)
			return nil, nil
		}
		old_hdr := (^Block_Header)(uintptr(old_memory) - uintptr(BLOCK_HEADER))
		kept := old_hdr.size
		fresh, ok := quota_take(q, size, alignment)
		if !ok {return nil, .Out_Of_Memory} // the old block and its charge stay
		n := min(int(kept), size)
		mem.copy(fresh, old_memory, n)
		quota_release(q, old_memory)
		return mem.byte_slice(fresh, size), nil
	case .Query_Features:
		set := (^mem.Allocator_Mode_Set)(old_memory)
		if set != nil {
			set^ = {.Alloc, .Alloc_Non_Zeroed, .Free, .Resize, .Resize_Non_Zeroed, .Query_Features}
		}
		return nil, nil
	case .Query_Info:
		return nil, .Mode_Not_Implemented
	}
	return nil, .Mode_Not_Implemented
}
