// Package diff is the Myers shortest edit script, checked script application
// and split-pane hunk alignment.
//
// Port of crates/emaki-core/src/diff.rs (baseline "$(raven home --create)/emaki-baseline") on
// Odin dev-2026-12, 64-bit targets. A pure sequence transformation: no IO, no
// line splitting, no renderer, no verification runtime. See design.md and
// implementation.md.
//
// Elements are any comparable type (strings as lines, u8 as bytes, u64, ...).
// Elements are copied by assignment and compared with `==`; no clone or destroy
// is run. Referenced storage (string bytes) must outlive every result using it.
// Callers should use types with a stable equivalence (exclude NaN).
//
// Ownership: inputs are read-only borrows and may overlap. Every successful
// non-empty result slice is owned by the caller and released once with
// `delete(result, allocator)` using the allocator passed in. Empty results and
// every error return nil; a partial result is never exposed. All scratch is
// released before return.
//
// Search memory is O((r+1)^2) points for a search that reaches depth r; nothing
// proportional to max_cost is reserved up front.
package diff

import "base:intrinsics"
import "base:runtime"

#assert(size_of(int) == 8, "diff assumes 64-bit int")
#assert(size_of(uint) == 8, "diff assumes 64-bit uint")

Op_Kind :: enum u8 {
	Equal  = 0,
	Delete = 1,
	Insert = 2,
}

// One script entry. Equal and Delete carry the element of `a`; Insert carries
// the element of `b`.
Diff_Op :: struct($T: typeid) {
	kind:  Op_Kind,
	value: T,
}

Status :: enum {
	Ok,
	Limit_Exceeded, // Rust None from myers_diff: no script within max_cost
	Invalid_Script, // Rust None from apply_diff
	Overflow,       // a required count, size or coordinate is unrepresentable
	Allocation_Failed,
}

// Half-open ranges [a_from, a_to) and [b_from, b_to). Reversed ranges are empty.
Hunk :: struct {
	a_from, a_to, b_from, b_to: u64,
}

Split_Hunk_Alignment :: struct {
	paired, removed, added, a_fillers, b_fillers: u64,
}

// ---------------------------------------------------------------------------
// Search

// Furthest endpoint of one active diagonal (x in a, y in b).
@(private)
Point :: struct {
	x, y: u64,
}

@(private)
MAX_INT_U64 :: u64(max(int))

// Computes the exact shortest edit script that the Rust recurrence selects
// (equal predecessor x chooses deletion, equal advanced x chooses insertion).
// The search runs
// through depth min(max_cost, len(a)+len(b)) inclusively.
//
// Status: .Ok (ops may be nil when both inputs are empty), .Limit_Exceeded when
// the minimum cost exceeds the budget, .Overflow, .Allocation_Failed.
myers_diff :: proc(
	a, b: []$T,
	max_cost: u64,
	allocator := context.allocator,
) -> (
	ops: []Diff_Op(T),
	status: Status,
) where intrinsics.type_is_comparable(T) {
	return myers_diff_impl(a, b, max_cost, true, allocator)
}

// `shortcut` enables the empty-side fast path; tests run both and compare.
@(private)
myers_diff_impl :: proc(
	a, b: []$T,
	max_cost: u64,
	shortcut: bool,
	allocator: runtime.Allocator,
) -> (
	ops: []Diff_Op(T),
	status: Status,
) where intrinsics.type_is_comparable(T) {
	n := u64(len(a))
	m := u64(len(b))
	total, ov := intrinsics.overflow_add(n, m)
	if ov {
		return nil, .Overflow
	}
	limit := min(max_cost, total)
	gap := n - m if n >= m else m - n
	if gap > limit {
		return nil, .Limit_Exceeded
	}
	if n == 0 && m == 0 {
		return nil, .Ok
	}
	if shortcut && (n == 0 || m == 0) {
		return one_sided(a, b, allocator)
	}

	pts: []Point
	defer if pts != nil {
		delete(pts, allocator)
	}
	used: u64 // points stored in completed rows
	d: u64
	for {
		// Row d has d+1 slots and starts at `used`.
		row_len, o1 := intrinsics.overflow_add(d, 1)
		need, o2 := intrinsics.overflow_add(used, row_len)
		if o1 || o2 {
			return nil, .Overflow
		}
		if need > u64(len(pts)) {
			grown, gs := grow_points(pts, need, allocator)
			if gs != .Ok {
				return nil, gs
			}
			pts = grown
		}
		start := int(used)
		row := pts[start:int(need)]
		prev: []Point
		if d > 0 {
			prev = pts[start - int(d):start]
		}
		for j: u64 = 0; j <= d; j += 1 {
			x, y: u64
			switch {
			case d == 0:
				x, y = 0, 0
			case j == 0:
				p := prev[0]
				y1, o := intrinsics.overflow_add(p.y, 1)
				if o {
					return nil, .Overflow
				}
				x, y = p.x, y1
			case j == d:
				p := prev[j - 1]
				x1, o := intrinsics.overflow_add(p.x, 1)
				if o {
					return nil, .Overflow
				}
				x, y = x1, p.y
			case:
				l := prev[j - 1]
				r := prev[j]
				if l.x < r.x {
					y1, o := intrinsics.overflow_add(r.y, 1)
					if o {
						return nil, .Overflow
					}
					x, y = r.x, y1
				} else {
					x1, o := intrinsics.overflow_add(l.x, 1)
					if o {
						return nil, .Overflow
					}
					x, y = x1, l.y
				}
			}
			for x < n && y < m && a[int(x)] == b[int(y)] {
				x += 1
				y += 1
			}
			row[j] = Point{x, y}
			if x >= n && y >= m {
				return backtrack(a, b, pts, d, used, x, y, allocator)
			}
		}
		used = need
		if d >= limit {
			return nil, .Limit_Exceeded
		}
		d += 1
	}
}

// Grows the point buffer to hold at least `need` points. On failure the old
// buffer is untouched and still owned by the caller.
@(private)
grow_points :: proc(old: []Point, need: u64, allocator: runtime.Allocator) -> (grown: []Point, status: Status) {
	max_pts := MAX_INT_U64 / u64(size_of(Point))
	if need > max_pts {
		return nil, .Overflow
	}
	have := u64(len(old))
	new_cap, o := intrinsics.overflow_add(have, have)
	if o || new_cap > max_pts {
		new_cap = max_pts
	}
	new_cap = max(new_cap, need, 16)
	new_cap = min(new_cap, max_pts)
	s, err := make([]Point, int(new_cap), allocator)
	if err != nil {
		return nil, .Allocation_Failed
	}
	copy(s, old)
	if old != nil {
		delete(old, allocator)
	}
	return s, .Ok
}

// One empty side: the script is all Insert (a empty) or all Delete (b empty).
// Identical to what the general search yields; checked by tests.
@(private)
one_sided :: proc(a, b: []$T, allocator: runtime.Allocator) -> (ops: []Diff_Op(T), status: Status) {
	count := len(a) + len(b) // one side is empty, so no overflow
	if !fits_ops(T, u64(count)) {
		return nil, .Overflow
	}
	err: runtime.Allocator_Error
	ops, err = make([]Diff_Op(T), count, allocator)
	if err != nil {
		return nil, .Allocation_Failed
	}
	for v, i in a {
		ops[i] = Diff_Op(T){.Delete, v}
	}
	for v, i in b {
		ops[i] = Diff_Op(T){.Insert, v}
	}
	return ops, .Ok
}

// True when `count` elements of Diff_Op(T) can be allocated as one slice.
@(private)
fits_ops :: proc($T: typeid, count: u64) -> bool {
	return fits_bytes(count, u64(size_of(Diff_Op(T))))
}

@(private)
fits_bytes :: proc(count, elem_size: u64) -> bool {
	if count > MAX_INT_U64 {
		return false
	}
	return elem_size == 0 || count <= MAX_INT_U64 / elem_size
}

// Rebuilds the script from the winning endpoint (x, y) at depth d, whose row
// starts at `row_start` in pts. Two passes over the immutable rows: the first
// counts, the second fills the result from the back.
@(private)
backtrack :: proc(
	a, b: []$T,
	pts: []Point,
	d, row_start, x, y: u64,
	allocator: runtime.Allocator,
) -> (
	ops: []Diff_Op(T),
	status: Status,
) {
	count, ok := walk(a, b, pts, d, row_start, x, y, nil)
	if !ok {
		return nil, .Overflow // unreachable: the first finish is exact
	}
	if count == 0 {
		return nil, .Ok
	}
	if !fits_ops(T, count) {
		return nil, .Overflow
	}
	err: runtime.Allocator_Error
	ops, err = make([]Diff_Op(T), int(count), allocator)
	if err != nil {
		return nil, .Allocation_Failed
	}
	filled, ok2 := walk(a, b, pts, d, row_start, x, y, ops)
	if !ok2 || filled != count {
		delete(ops, allocator)
		return nil, .Overflow // unreachable
	}
	return ops, .Ok
}

// Walks the predecessor chain with the forward tie rule. With `out == nil` it
// only counts. Otherwise it writes operations from the end of `out`. Returns
// ok = false on any inconsistency (never expected).
@(private)
walk :: proc(
	a, b: []$T,
	pts: []Point,
	d, row_start, x0, y0: u64,
	out: []Diff_Op(T),
) -> (
	count: u64,
	ok: bool,
) {
	n := u64(len(a))
	m := u64(len(b))
	if x0 != n || y0 != m {
		return 0, false
	}
	fill := out != nil
	cx, cy := x0, y0
	emitted: u64

	rs := row_start // start of row `step`
	for step := d; step >= 1; step -= 1 {
		if rs < step {
			return 0, false
		}
		ps := rs - step // start of row step-1 (step slots)
		prev := pts[int(ps):int(rs)]
		t, o := intrinsics.overflow_add(cx, step)
		if o || t < cy {
			return 0, false
		}
		diff2 := t - cy // 2*j
		if diff2 & 1 != 0 || diff2 / 2 > step {
			return 0, false
		}
		j := diff2 / 2
		insert: bool
		switch {
		case j == 0:
			insert = true
		case j == step:
			insert = false
		case:
			insert = prev[j - 1].x < prev[j].x
		}
		pj := j if insert else j - 1
		pp := prev[pj]
		for cx > pp.x && cy > pp.y {
			cx -= 1
			cy -= 1
			if fill {
				if emitted >= u64(len(out)) {
					return 0, false
				}
				out[len(out) - 1 - int(emitted)] = Diff_Op(T){.Equal, a[int(cx)]}
			}
			emitted += 1
		}
		if cx == pp.x {
			if cy == 0 {
				return 0, false
			}
			cy -= 1
			if fill {
				if emitted >= u64(len(out)) {
					return 0, false
				}
				out[len(out) - 1 - int(emitted)] = Diff_Op(T){.Insert, b[int(cy)]}
			}
		} else {
			if cx == 0 {
				return 0, false
			}
			cx -= 1
			if fill {
				if emitted >= u64(len(out)) {
					return 0, false
				}
				out[len(out) - 1 - int(emitted)] = Diff_Op(T){.Delete, a[int(cx)]}
			}
		}
		emitted += 1
		if cx != pp.x || cy != pp.y {
			return 0, false
		}
		rs = ps
	}
	for cx > 0 && cy > 0 {
		cx -= 1
		cy -= 1
		if fill {
			if emitted >= u64(len(out)) {
				return 0, false
			}
			out[len(out) - 1 - int(emitted)] = Diff_Op(T){.Equal, a[int(cx)]}
		}
		emitted += 1
	}
	if cx != 0 || cy != 0 {
		return 0, false
	}
	return emitted, true
}

// ---------------------------------------------------------------------------
// Application

// Applies `ops` to `a`: Equal and Delete must match the next unconsumed
// element of `a`; the whole of `a` must be consumed. The result holds the
// payloads of the Equal and Insert operations, in order.
//
// Status: .Ok (nil result when the output is empty), .Invalid_Script (unknown
// tag, mismatch, exhausted or leftover input), .Overflow, .Allocation_Failed.
apply_diff :: proc(
	$T: typeid,
	ops: []Diff_Op(T),
	a: []T,
	allocator := context.allocator,
) -> (
	out: []T,
	status: Status,
) where intrinsics.type_is_comparable(T) {
	idx: int
	produced: u64
	for o in ops {
		switch o.kind {
		case .Equal:
			if idx >= len(a) || a[idx] != o.value {
				return nil, .Invalid_Script
			}
			idx += 1
			produced += 1
		case .Delete:
			if idx >= len(a) || a[idx] != o.value {
				return nil, .Invalid_Script
			}
			idx += 1
		case .Insert:
			produced += 1
		case:
			return nil, .Invalid_Script
		}
	}
	if idx != len(a) {
		return nil, .Invalid_Script
	}
	if produced == 0 {
		return nil, .Ok
	}
	if !fits_bytes(produced, u64(size_of(T))) {
		return nil, .Overflow
	}
	err: runtime.Allocator_Error
	out, err = make([]T, int(produced), allocator)
	if err != nil {
		return nil, .Allocation_Failed
	}
	w: int
	for o in ops {
		if o.kind != .Delete {
			out[w] = o.value
			w += 1
		}
	}
	return out, .Ok
}

// ---------------------------------------------------------------------------
// Split-pane alignment

// Total. Lengths are zero when the end is not after the start; both padded
// heights equal max(A, B). No signed conversion and no addition of lengths.
align_hunk :: proc "contextless" (h: Hunk) -> Split_Hunk_Alignment {
	deleted := h.a_to - h.a_from if h.a_to > h.a_from else 0
	inserted := h.b_to - h.b_from if h.b_to > h.b_from else 0
	paired := min(deleted, inserted)
	return Split_Hunk_Alignment {
		paired = paired,
		removed = deleted - paired,
		added = inserted - paired,
		a_fillers = inserted - paired,
		b_fillers = deleted - paired,
	}
}
