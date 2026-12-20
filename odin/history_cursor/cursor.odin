// Editing history positions. The application owns the edits and the current
// document. A cursor counts the applied prefix of the logical edit sequence.
package history_cursor

Direction :: enum {Undo, Redo}

// Plan a step before changing payload ownership. The inverse uses the same slot.
seek :: #force_inline proc "contextless" (pos, count: int, direction: Direction) -> (index, next: int, ok: bool) {
	if pos < 0 || pos > count {return 0, pos, false}
	if direction == .Undo {
		if pos == 0 {return 0, pos, false}
		return pos-1, pos-1, true
	}
	if pos == count {return 0, pos, false}
	return pos, pos+1, true
}

// Fixed-capacity history for freely copyable values only. Never put an
// owning pointer here. Eviction and branch truncation do not call destructors.
Ring :: struct($N: int, $T: typeid) where N > 0 {
	values: [N]T,
	first, position, count: int,
}

// Physical slot given 0 <= first,i < capacity. Avoid overflow of first+i.
slot :: #force_inline proc "contextless" (capacity, first, i: int) -> int {
	tail := capacity - first
	return first+i if i < tail else i-tail
}

// Record the prior document exactly once on a successful nonempty edit.
record :: proc "contextless" (r: ^Ring($N,$T), prior: T) {
	if r.position == N {
		r.values[r.first] = prior
		r.first = 0 if r.first+1 == N else r.first+1
		return
	}
	r.values[slot(N,r.first,r.position)] = prior
	r.position += 1
	r.count = r.position
}

step :: proc "contextless" (r: ^Ring($N,$T), current: ^T, direction: Direction) -> bool {
	i, next, ok := seek(r.position, r.count, direction)
	if !ok {return false}
	j := slot(N,r.first,i)
	current^, r.values[j] = r.values[j], current^
	r.position = next
	return true
}

// Retain the latest undo entries first, then the nearest redo entries.
// The caller owns the storage and can rotate the origin by drop.
retain :: proc (pos, count, limit: int) -> (drop, next, kept: int) {
	assert(0 <= pos && pos <= count && limit >= 0)
	next = min(pos, limit)
	return pos-next, next, min(count, limit)
}
