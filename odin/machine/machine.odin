// Fencing tokens and ordered effect lists.
//
// Direct port of crates/emaki-core/src/machine.rs at
// 6937479572a8e8fa83aecd514469fa73a44d409d. The package has no UI, OS, timer
// or application dependency. See design.md for ownership rules.
package machine

import "base:intrinsics"
import "core:mem"

// A fencing token for an asynchronous request or a debounced timer.
Attempt :: distinct u64

// Generator of Attempt tokens for one request stream. The zero value is
// ready: the most recent attempt is zero and the first issued token is one.
// All arithmetic wraps modulo 2^64. A token retained for a full cycle can
// compare equal again; do not share one Seq between unrelated streams.
Seq :: struct {
	last: u64,
}

// Advances the sequence and returns the new current token. Adjacent tokens
// always differ, including across the 2^64 rollover.
seq_issue :: proc(s: ^Seq) -> Attempt {
	s.last += 1 // unsigned arithmetic wraps
	return Attempt(s.last)
}

// The most recently issued token (zero before the first issue).
seq_current :: proc(s: Seq) -> Attempt {
	return Attempt(s.last)
}

// Reports whether `a` still matches the latest issued token. Does not change
// the sequence.
seq_is_current :: proc(s: Seq, a: Attempt) -> bool {
	return s.last == u64(a)
}

// Restores a sequence whose most recent token was `a`, for replaying a
// recorded stream from a known seed (for example zero or max(u64) - 1).
// The next issued token is `a + 1` modulo 2^64.
seq_from_attempt :: proc(a: Attempt) -> Seq {
	return Seq{last = u64(a)}
}

Error :: enum {
	None,
	// count + added elements, or the byte size of the new storage, does not
	// fit in an int.
	Overflow,
	// The allocator could not provide spill storage.
	Out_Of_Memory,
	// Spill storage is needed but the allocator has no procedure.
	Invalid_Allocator,
	// The list already spilled with a different allocator.
	Allocator_Mismatch,
}

INLINE :: 2
MIN_SPILL :: 4

// Effects requested by a pure transition. The zero value is the empty list.
// Exactly two values stay inline; the allocator is first used for the third.
// The list borrows what the values refer to and owns only its spill storage.
// Once spilled it must have one owner and be passed by pointer. Release it
// with effects_destroy (or effects_reset).
Effects :: struct($T: typeid) {
	inline:    [INLINE]T,
	heap:      [^]T,
	count:     int,
	cap:       int, // heap capacity in elements; zero while inline
	allocator: mem.Allocator, // fixed by the first spill
}

effects_none :: proc($T: typeid) -> Effects(T) {
	return {}
}

effects_one :: proc(a: $T) -> Effects(T) {
	e: Effects(T)
	e.inline[0] = a
	e.count = 1
	return e
}

effects_two :: proc(a, b: $T) -> Effects(T) {
	e: Effects(T)
	e.inline[0] = a
	e.inline[1] = b
	e.count = 2
	return e
}

effects_is_empty :: proc(e: ^Effects($T)) -> bool {
	return e.count == 0
}

effects_len :: proc(e: ^Effects($T)) -> int {
	return e.count
}

// Borrowed view of every effect in append order. It expires at the next
// successful mutation or destruction, and an inline view also expires when
// the list value moves.
effects_items :: proc(e: ^Effects($T)) -> []T {
	if e.cap > 0 {
		return e.heap[:e.count]
	}
	if size_of(T) == 0 {
		// Zero-sized values have no storage; only the count is real.
		return (cast([^]T)&e.inline)[:e.count]
	}
	return e.inline[:e.count]
}

// Appends one effect. See effects_extend.
effects_push :: proc(e: ^Effects($T), v: T, allocator: mem.Allocator) -> Error {
	item := v
	return effects_extend(e, (cast([^]T)&item)[:1], allocator)
}

// Appends `xs` in order. `xs` may be the whole batch, or any sub-slice, of
// effects_items(e). An empty `xs` succeeds without touching `allocator`.
// The allocator is needed only when the result exceeds two elements; the
// first spill fixes it for every later growth and a different one is then
// rejected with .Allocator_Mismatch. On any error the list is unchanged.
effects_extend :: proc(e: ^Effects($T), xs: []T, allocator: mem.Allocator) -> Error {
	n := len(xs)
	if n == 0 {
		return .None
	}
	if n > max(int) - e.count {
		return .Overflow
	}
	need := e.count + n
	if size_of(T) == 0 {
		e.count = need // nothing to store
		return .None
	}
	if e.cap == 0 && need <= INLINE {
		// Source and destination cannot overlap: xs lies in [0, count).
		for x, i in xs {
			e.inline[e.count + i] = x
		}
		e.count = need
		return .None
	}
	if e.cap > 0 && allocator != e.allocator {
		return .Allocator_Mismatch
	}
	if e.cap > 0 && need <= e.cap {
		for x, i in xs {
			e.heap[e.count + i] = x
		}
		e.count = need
		return .None
	}
	if allocator.procedure == nil {
		return .Invalid_Allocator
	}
	max_elems := max(int) / max(size_of(T), 1)
	if need > max_elems {
		return .Overflow
	}
	want := need
	if e.cap > 0 && e.cap <= max_elems / 2 {
		want = max(need, e.cap * 2)
	}
	want = min(max(want, MIN_SPILL), max_elems)

	raw, err := mem.alloc_bytes_non_zeroed(want * size_of(T), align_of(T), allocator)
	if err != nil || raw == nil {
		return .Out_Of_Memory
	}
	fresh := cast([^]T)raw_data(raw)
	// Copy the old items and the input before anything is released: `xs`
	// may point into the storage being replaced.
	old := effects_items(e)
	for x, i in old {
		fresh[i] = x
	}
	for x, i in xs {
		fresh[e.count + i] = x
	}
	if e.cap > 0 {
		mem.free_bytes((cast([^]byte)e.heap)[:e.cap * size_of(T)], e.allocator)
	}
	e.heap = fresh
	e.cap = want
	e.allocator = allocator
	e.count = need
	return .None
}

// Releases spill storage and resets the list to the empty zero value. Safe to
// repeat. Borrowed views expire.
effects_destroy :: proc(e: ^Effects($T)) {
	if e.cap > 0 {
		mem.free_bytes((cast([^]byte)e.heap)[:e.cap * size_of(T)], e.allocator)
	}
	e^ = {}
}

// Empties the list, releasing spill storage. Equivalent to effects_destroy.
effects_reset :: proc(e: ^Effects($T)) {
	effects_destroy(e)
}
