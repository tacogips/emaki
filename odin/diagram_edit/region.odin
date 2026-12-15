// region.odin: reclaimable bump region used for every document revision, every batch's private
// work and every owned result.
//
// A Region takes chunks from a backing allocator (the session allocator) and hands out aligned
// zeroed blocks from them. Individual frees are no-ops; region_free returns every chunk to the
// backing allocator at once, so a revision, a failed batch or a result is reclaimed by one call.
// The Region must stay at a stable address while allocators made from it are in use.
package emaki_diagram_edit

import "core:mem"

CHUNK_HEADER :: 32
DEFAULT_CHUNK_SIZE :: 4096

Chunk :: struct {
	next: ^Chunk,
	data: []byte,
	used: int,
}

Region :: struct {
	backing: mem.Allocator,
	head:    ^Chunk,
	chunks:  int,
	chunk:   int, // minimum chunk size; 0 selects DEFAULT_CHUNK_SIZE (tests lower it)
}

region_init :: proc(r: ^Region, backing: mem.Allocator, chunk := 0) {
	r^ = Region{backing = backing, chunk = chunk}
}

region_allocator :: proc(r: ^Region) -> mem.Allocator {
	return mem.Allocator{procedure = region_proc, data = r}
}

@(private = "file")
chunk_bump :: proc(c: ^Chunk, size, align: int) -> (rawptr, bool) {
	base := uintptr(raw_data(c.data))
	mask := uintptr(align - 1)
	start := (base + uintptr(c.used) + mask) & ~mask
	end := int(start - base) + size
	if end > len(c.data) {return nil, false}
	c.used = end
	return rawptr(start), true
}

// Zeroed block of `size` bytes aligned to `align` (a power of two).
region_take :: proc(r: ^Region, size, align: int) -> (rawptr, bool) {
	if size < 0 || size > (max(int) / 4) {return nil, false}
	if size == 0 {return nil, true}
	al := max(align, 1)
	if r.head != nil {
		if p, ok := chunk_bump(r.head, size, al); ok {return p, true}
	}
	base_size := r.chunk if r.chunk > 0 else DEFAULT_CHUNK_SIZE
	want := max(base_size, size + al + CHUNK_HEADER)
	bytes, err := mem.alloc_bytes(want, 16, r.backing)
	if err != nil {return nil, false}
	hdr := (^Chunk)(raw_data(bytes))
	hdr^ = Chunk {
		next = r.head,
		data = bytes,
		used = CHUNK_HEADER,
	}
	r.head = hdr
	r.chunks += 1
	return chunk_bump(hdr, size, al)
}

// Returns every chunk to the backing allocator. Safe on a zero or already freed region.
region_free :: proc(r: ^Region) {
	c := r.head
	for c != nil {
		next := c.next
		data := c.data
		mem.free_bytes(data, r.backing)
		c = next
	}
	r.head = nil
	r.chunks = 0
}

// Keeps only the newest chunk, marks it empty and zeroes it so the next blocks are zeroed as
// region_take promises. Memory stays bounded by one chunk across repeated uses. Every pointer
// handed out earlier is invalid afterwards.
region_reset :: proc(r: ^Region) {
	if r.head == nil {return}
	c := r.head.next
	for c != nil {
		next := c.next
		mem.free_bytes(c.data, r.backing)
		c = next
	}
	h := r.head
	h.next = nil
	if h.used > CHUNK_HEADER {
		mem.zero(raw_data(h.data)[CHUNK_HEADER:], h.used - CHUNK_HEADER)
	}
	h.used = CHUNK_HEADER
	r.chunks = 1
}

region_proc :: proc(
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
	r := (^Region)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if size == 0 {return nil, nil}
		p, ok := region_take(r, size, alignment)
		if !ok {return nil, .Out_Of_Memory}
		return mem.byte_slice(p, size), nil
	case .Resize, .Resize_Non_Zeroed:
		if size == 0 {return nil, nil}
		p, ok := region_take(r, size, alignment)
		if !ok {return nil, .Out_Of_Memory}
		if old_memory != nil && old_size > 0 {
			mem.copy(p, old_memory, min(old_size, size))
		}
		return mem.byte_slice(p, size), nil
	case .Free:
		return nil, nil
	case .Free_All:
		return nil, .Mode_Not_Implemented
	case .Query_Features:
		set := (^mem.Allocator_Mode_Set)(old_memory)
		if set != nil {
			set^ = {.Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed, .Free, .Query_Features}
		}
		return nil, nil
	case .Query_Info:
		return nil, .Mode_Not_Implemented
	}
	return nil, nil
}
