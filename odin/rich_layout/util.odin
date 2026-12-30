package rich_layout

// Saturating arithmetic mirroring Rust `as` casts, checked helpers and small
// binary searches. Nothing here allocates except alloc_slice. Everything is
// package-private; the exported surface is the API of design.md.

import "core:math"

// Rust `f32 as i32`: NaN is 0, out of range saturates, otherwise truncates.
@(private)
sat_i32 :: proc(x: f32) -> i32 {
	if x != x {
		return 0
	}
	if x >= 2147483648.0 {
		return max(i32)
	}
	if x <= -2147483648.0 {
		return min(i32)
	}
	return i32(x)
}

// Rust `f32 as usize`: NaN and negatives are 0, large values saturate.
@(private)
sat_uint :: proc(x: f32) -> uint {
	if !(x > 0) {
		return 0
	}
	if x >= 18446744073709551616.0 {
		return max(uint)
	}
	return uint(x)
}

@(private)
add_i32 :: proc(lhs, rhs: i32) -> i32 {
	sum := i64(lhs) + i64(rhs)
	return i32(clamp(sum, i64(min(i32)), i64(max(i32))))
}

@(private)
sub_i32 :: proc(lhs, rhs: i32) -> i32 {
	diff := i64(lhs) - i64(rhs)
	return i32(clamp(diff, i64(min(i32)), i64(max(i32))))
}

@(private)
add_checked :: proc(lhs, rhs: uint) -> (sum: uint, ok: bool) {
	if rhs > max(uint) - lhs {
		return 0, false
	}
	return lhs + rhs, true
}

@(private)
sub_sat :: proc(lhs, rhs: uint) -> uint {
	if rhs >= lhs {
		return 0
	}
	return lhs - rhs
}

@(private)
add_sat :: proc(lhs, rhs: uint) -> uint {
	if rhs > max(uint) - lhs {
		return max(uint)
	}
	return lhs + rhs
}

// Largest f32 operand-friendly finite check.
@(private)
finite32 :: proc(x: f32) -> bool {
	return x == x && x >= -max(f32) && x <= max(f32)
}

@(private)
floor32 :: proc(x: f32) -> f32 {
	return math.floor(x)
}

// Rust f32::max(x, 0.0): NaN yields 0.
@(private)
nonneg32 :: proc(x: f32) -> f32 {
	if x > 0 {
		return x
	}
	return 0
}

// alloc_slice returns a zeroed exact slice; zero length is nil without
// touching the allocator.
@(private)
alloc_slice :: proc($T: typeid, n: int, a: A) -> (out: []T, ok: bool) {
	if n < 0 {
		return nil, false
	}
	if n == 0 {
		return nil, true
	}
	buf, err := make([]T, n, a)
	if err != nil {
		return nil, false
	}
	return buf, true
}

// push appends and reports allocator failure as false.
@(private)
push :: proc(arr: ^[dynamic]$T, value: T) -> bool {
	when ODIN_TEST {before_cap := cap(arr)}
	_, err := append(arr, value)
	when ODIN_TEST {note_slab_growth(arr, before_cap)}
	return err == nil
}

// free_slice releases a nonempty result slice of the allocator that made it.
// It is exported so a caller using a freeing allocator can release the results
// of the allocating pure functions.
free_slice :: proc(s: []$T, a: A) {
	if len(s) > 0 {
		delete(s, a)
	}
}

// Copies a dynamic scratch array into an exact independent slice.
@(private)
exact_copy :: proc(src: []$T, a: A) -> (out: []T, ok: bool) {
	out, ok = alloc_slice(T, len(src), a)
	if !ok {
		return nil, false
	}
	copy(out, src)
	return out, true
}

when ODIN_TEST {
	@(private, thread_local)
	search_probes: int
}

// Number of leading entries of sorted `vals` that are < v.
@(private)
count_less :: proc(vals: []uint, v: uint) -> int {
	lo, hi := 0, len(vals)
	for lo < hi {
		when ODIN_TEST {search_probes += 1}
		mid := lo + (hi - lo) / 2
		if vals[mid] < v {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// Number of leading entries of sorted `vals` that are <= v.
@(private)
count_le :: proc(vals: []uint, v: uint) -> int {
	lo, hi := 0, len(vals)
	for lo < hi {
		when ODIN_TEST {search_probes += 1}
		mid := lo + (hi - lo) / 2
		if vals[mid] <= v {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

@(private)
is_sorted_uint :: proc(vals: []uint) -> bool {
	for i in 1 ..< len(vals) {
		if vals[i] < vals[i - 1] {
			return false
		}
	}
	return true
}

// Number of leading stops with offset < v / <= v (stops sorted by offset).
@(private)
stops_less :: proc(stops: []Stop, v: uint) -> int {
	lo, hi := 0, len(stops)
	for lo < hi {
		when ODIN_TEST {search_probes += 1}
		mid := lo + (hi - lo) / 2
		if stops[mid].offset < v {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

@(private)
stops_le :: proc(stops: []Stop, v: uint) -> int {
	lo, hi := 0, len(stops)
	for lo < hi {
		when ODIN_TEST {search_probes += 1}
		mid := lo + (hi - lo) / 2
		if stops[mid].offset <= v {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

@(private)
range_valid :: proc(bytes: R, total: uint) -> bool {
	return bytes.from <= bytes.to && bytes.to <= total
}

// An ordered set of ordinals: insert and remove by binary search. It backs
// every "first covering token" and "last field writer" sweep, so the active
// element of an interval is found without rescanning the input.
@(private)
Active_Set :: struct {
	items: [dynamic]uint,
}

@(private)
active_insert :: proc(set: ^Active_Set, ordinal: uint) -> bool {
	lo, hi := 0, len(set.items)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if set.items[mid] < ordinal {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	_, err := inject_at(&set.items, lo, ordinal)
	return err == nil
}

@(private)
active_remove :: proc(set: ^Active_Set, ordinal: uint) {
	lo, hi := 0, len(set.items)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if set.items[mid] < ordinal {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(set.items) && set.items[lo] == ordinal {
		ordered_remove(&set.items, lo)
	}
}

// Sweep event: position, ordinal and whether it opens the interval.
@(private)
Event :: struct {
	pos:     uint,
	ordinal: uint,
	open:    bool,
}

// Close events sort before open events at one position so a half-open
// interval [from, to) never overlaps one that starts at `to`.
@(private)
event_less :: proc(lhs, rhs: Event) -> bool {
	if lhs.pos != rhs.pos {
		return lhs.pos < rhs.pos
	}
	if lhs.open != rhs.open {
		return !lhs.open
	}
	return lhs.ordinal < rhs.ordinal
}

when ODIN_TEST {
	@(private, thread_local)
	count_slab_growths: bool
	@(private, thread_local)
	growing_stage: uintptr
	@(private, thread_local)
	slab_growths: int

	// Count append growths in the staged plan and its inline measures, excluding
	// scratch and transient native arrays. The array headers stay in place.
	@(private)
	note_slab_growth :: proc(slab: ^[dynamic]$T, before: int) {
		if growing_stage == 0 || cap(slab) == before {return}
		at, start := uintptr(slab), growing_stage
		if at >= start && at - start < size_of(Plan_Data) {slab_growths += 1}
	}
}
