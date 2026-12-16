#+private
package stream_composer

import "base:runtime"
import "core:unicode/utf8"
import stream "../stream"
import policy "./decisions"

// Entry IDs are dense and start at zero. The one-based Fenwick node i
// occupies entry i-1, keeping node and directory growth atomic.
History_Entry :: struct {
	starts: []int,
	count: int,
	tree: u64,
}

History :: struct {
	store: stream.Stream,
	entries: []History_Entry,
	count, bytes: int, // bytes include one LF between consecutive entries
	total: u64,
	allocator: runtime.Allocator,
}

History_Update :: struct {
	kind: enum {Start, Append, Finish, Submit},
	index, old_size, count, bytes: int,
	rows, node: u64,
	chunk: string, // call borrow, consumed before the stream can relocate
}

history_init :: proc(h: ^History, allocator: runtime.Allocator) {
	h.allocator = allocator
	stream.stream_init(&h.store,allocator)
}

history_destroy :: proc(h: ^History) {
	// An aborted insertion can leave capacity in the next unused slot.
	for e in h.entries {
		if e.starts != nil {delete(e.starts,h.allocator)}
	}
	if h.entries != nil {delete(h.entries,h.allocator)}
	stream.stream_destroy(&h.store)
	h^ = {}
}

history_reserve :: proc(buf: ^[]$T, need: int, a: runtime.Allocator) -> Error {
	limit :: max(int)/size_of(T)
	if need < 0 || need > limit {return .Overflow}
	old := len(buf^)
	if need <= old {return .None}
	n := max(need,4)
	if old <= limit/2 {n = max(n,old*2)}
	next,err := make([]T,n,a)
	if err != nil {return .Allocation}
	copy(next,buf^)
	if old > 0 {delete(buf^,a)}
	buf^ = next
	return .None
}

history_low_bit :: proc(i: int) -> int {return i & -i}

// Read a hypothetical node without copying the tree. Only ancestors of
// the affected entry include its new rows.
history_node :: proc(h: ^History, i: int, u: ^History_Update) -> u64 {
	if i > h.count {return u.node}
	n := h.entries[i-1].tree
	if u != nil && i-history_low_bit(i) <= u.index && u.index < i {n += u.rows}
	return n
}

history_prefix :: proc(h: ^History, end: int, u: ^History_Update = nil) -> u64 {
	n: u64
	for i := end; i > 0; i -= history_low_bit(i) {
		n += history_node(h,i,u)
	}
	return n
}

history_seek :: proc(h: ^History, rank: u64, u: ^History_Update = nil) -> (entry, ordinal: int, ok: bool) {
	n,total := h.count,h.total
	if u != nil {
		if u.index == n {n += 1}
		total += u.rows
	}
	if rank >= total {return 0,0,false}
	bit := 1
	for bit <= n/2 {bit *= 2}
	i,left := 0,rank
	for ; bit > 0; bit /= 2 {
		if i+bit > n {continue}
		size := history_node(h,i+bit,u)
		if size <= left {i += bit; left -= size}
	}
	return i,int(left),true
}

// Grow only unpublished capacity. The old lengths and all tree sums stay
// unchanged until the stream accepts the operation. A later stage may
// overwrite every byte beyond the published length after a failed edit.
history_stage :: proc(h: ^History, u: ^History_Update) -> Error {
	if (u.kind == .Start || u.kind == .Finish) && len(u.chunk) != 0 {return .Invalid}
	if u.kind == .Submit && len(u.chunk) == 0 {return .Invalid}
	u.old_size = 0
	insert := u.kind == .Start || u.kind == .Submit
	if insert {
		if _,_,ok := policy.issue(stream.stream_next_id(&h.store)); !ok {return .Overflow}
		u.index = h.count
		if err := history_reserve(&h.entries,h.count+1,h.allocator); err != .None {return err}
	}
	if u.index < 0 || u.index >= len(h.entries) || (!insert && u.index >= h.count) {return .Invalid}
	e := &h.entries[u.index]
	u.count,u.bytes = e.count,h.bytes
	if insert {
		if h.count > 0 {
			if u.bytes == max(int) {return .Overflow}
			u.bytes += 1
		}
		if err := history_reserve(&e.starts,1,h.allocator); err != .None {return err}
		e.starts[0],u.count = 0,1
	} else {
		entry,ok := stream.stream_entry_at(&h.store,uint(u.index))
		if !ok || !entry.streaming || entry.role != .Assistant {return .Invalid}
		u.old_size = len(entry.content)
	}
	if len(u.chunk) > max(int)-u.bytes {return .Overflow}
	u.bytes += len(u.chunk)
	if !utf8.valid_string(u.chunk) {return .Invalid}
	start := e.starts[u.count-1]
	for r,offset in u.chunk {
		pos := u.old_size+offset
		if r == '\n' {
			start = pos+1
		} else if pos-start > 256-utf8.rune_size(r) {
			start = pos
		} else {
			continue
		}
		if err := history_reserve(&e.starts,u.count+1,h.allocator); err != .None {return err}
		e.starts[u.count] = start
		u.count += 1
	}
	u.rows = u64(u.count-e.count)
	if _,ok := policy.extent(h.total,u.rows); !ok {return .Overflow}
	if insert {
		i := h.count+1
		u.node = h.total-history_prefix(h,i-history_low_bit(i))+u.rows
	}
	return .None
}

// Total is bounded by max(i64)/20, so each subset sum plus the same
// non-negative delta fits. Directory capacity bounds i+lowbit(i).
history_commit :: proc(h: ^History, u: ^History_Update) -> Error {
	err: stream.Error
	id: u64
	ok := true
	switch u.kind {
	case .Start: id,err = stream.stream_start_stream(&h.store)
	case .Submit: id,ok,err = submit_to_stream(&h.store,u.chunk)
	case .Append: ok,err = stream.stream_append_by_id(&h.store,u64(u.index),u.chunk)
	case .Finish: ok = stream.stream_finish_by_id(&h.store,u64(u.index))
	}
	switch err {
	case .None:
	case .Out_Of_Memory: return .Allocation
	case .Overflow: return .Overflow
	case .Invalid_Utf8: return .Invalid
	}
	if !ok {return .Invalid}
	e := &h.entries[u.index]
	if u.index == h.count {
		assert(id == u64(h.count))
		e.tree = u.node
		h.count += 1
	} else if u.rows != 0 {
		for i := u.index+1; i <= h.count; i += history_low_bit(i) {
			h.entries[i-1].tree += u.rows
		}
	}
	e.count,h.bytes = u.count,u.bytes
	h.total += u.rows
	return .None
}

// Each segment owns its bounded scratch, including a possible trailing CR.
// LF is represented separately. No pointer into storage survives a relocation.
History_Segment :: struct {
	id: u64,
	role: stream.Role,
	streaming, lf: bool,
	base, ordinal, length: int,
	bytes: [256]u8,
}

History_Cursor :: struct {
	entry, ordinal: int,
}

history_cursor :: proc(h: ^History, rank: u64, u: ^History_Update = nil) -> (History_Cursor,bool) {
	i,j,ok := history_seek(h,rank,u)
	return {i,j},ok
}

history_read :: proc(h: ^History, it: ^History_Cursor, out: ^History_Segment, u: ^History_Update = nil) -> bool {
	i,j := it.entry,it.ordinal
	pending := u != nil && u.index == i
	if i >= h.count && !pending {return false}
	e := &h.entries[i]
	n := e.count
	v: stream.Entry_View
	extra: string
	if i < h.count {
		ok: bool
		v,ok = stream.stream_entry_at(&h.store,uint(i))
		if !ok {return false}
	}
	if pending {
		n,extra = u.count,u.chunk
		switch u.kind {
		case .Start: v.role,v.streaming = .Assistant,true
		case .Submit: v.role = .User
		case .Finish: v.streaming = false
		case .Append:
		}
	}
	if j < 0 || j >= n {return false}
	base,end := e.starts[j],len(v.content)+len(extra)
	lf := false
	if j+1 < n {
		end = e.starts[j+1]
		last := end-1
		if last < len(v.content) {
			lf = v.content[last] == '\n'
		} else {
			lf = extra[last-len(v.content)] == '\n'
		}
		if lf {end -= 1}
	}
	if end < base || end-base > len(out.bytes) {return false}
	out.id,out.role,out.streaming,out.lf = u64(i),v.role,v.streaming,lf
	out.base,out.ordinal,out.length = base,j,end-base
	used := 0
	if base < len(v.content) {
		used = copy(out.bytes[:],v.content[base:min(end,len(v.content))])
	}
	if end > len(v.content) {
		copy(out.bytes[used:],extra[max(0,base-len(v.content)):end-len(v.content)])
	}
	it.ordinal += 1
	if it.ordinal == n {it.entry,it.ordinal = i+1,0}
	return true
}
