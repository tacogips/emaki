// Package emaki_strip_layout computes the display values of a carousel strip
// without any window, clock, gesture or GPU dependency.
//
// The caller owns a public emaki_strip.Strip reducer and calls into this
// package once per frame (`frame`) or per input event (the standalone kernels:
// `stack_heights`, `drag_divider`, `join_weight`, `interpolate_rect`,
// `transition_set`, the camera procedures, the overview helpers,
// `column_tiers`, `tier_changes`, `snap_target` and the wheel helpers).
// Nothing here applies a reducer command.
//
// Ownership. `layout_init` allocates every slice a frame can need from the
// allocator given to it, sized from a checked `Capacity`. Frames never
// allocate: all scratch, both history banks and every output slice live in the
// `Layout`. The caller releases it with `layout_destroy` using the same
// allocator after the last use of any result. A frame writes into the inactive
// bank and swaps banks only on success, so a failed frame leaves the previous
// results, history, camera and reducer untouched. Results borrow bank storage
// and stay valid until the frame after the next one reuses that bank.
//
// Numerics. Continuous positions are `Position` values: an exact signed whole
// part plus a fraction in [0, 1). Display coordinates are computed from exact
// integer differences, so adjacent pixels survive above 2^53. NaN and
// infinities in any consumed scalar are rejected before anything is
// published.
package emaki_strip_layout

import "base:runtime"
import "core:math"
import "core:mem"

#assert(size_of(int) == 8, "strip_layout assumes 64-bit int")

// ---------------------------------------------------------------------------
// Constants (crates/emaki-gpui carousel_strip stack.rs, spring.rs)

MIN_PANE_H :: 80.0
DIVIDER_H :: 4.0
HEADER_H :: 24.0
TRANSITION_MS :: 180.0
OMEGA :: 28.0
MAX_SPRING_DT :: 1.0 / 30.0
WHEEL_LINE_PX :: 40.0
MAX_COORD :: max(u64)

// |offset| beyond this cannot be added to a Position without losing the
// fraction; such inputs are rejected as unrepresentable.
POSITION_LIMIT :: 1.0e30

// A Position's whole part stays within +-2^100 so doubled centers and sums
// of two positions cannot overflow i128.
POS_WHOLE_LIMIT :: i128(1) << 100

// ---------------------------------------------------------------------------
// Status

Status :: enum u8 {
	Ok, // includes empty and unchanged results
	Invalid_Strip, // nil, zero, released or copied strip handle
	Invalid_Input, // NaN/infinity, duplicate keys, overlapping writable slices, bad tag
	Insufficient_Capacity, // a caller-owned slice (output or Key_Work scratch) is too small
	Size_Overflow, // a capacity product or byte size overflows
	Unrepresentable, // an arithmetic result cannot be represented
	Out_Of_Memory, // the allocator failed while building a Layout
}

// ---------------------------------------------------------------------------
// Scalars

is_finite :: #force_inline proc "contextless" (x: f64) -> bool {
	return x - x == 0
}

@(private)
sat_add :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	if a > MAX_COORD - b {
		return MAX_COORD
	}
	return a + b
}

@(private)
sat_sub :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	if a > b {
		return a - b
	}
	return 0
}

// Position is whole + frac with frac in [0, 1). The whole part is exact.
Position :: struct {
	whole: i128,
	frac:  f64,
}

pos_from_u64 :: #force_inline proc "contextless" (v: u64) -> Position {
	return Position{whole = i128(v)}
}

position_valid :: proc "contextless" (p: Position) -> bool {
	return is_finite(p.frac) && p.frac >= 0 && p.frac < 1 && p.whole > -POS_WHOLE_LIMIT && p.whole < POS_WHOLE_LIMIT
}

// pos_add returns p + d. ok is false for a nonfinite or enormous d.
pos_add :: proc "contextless" (p: Position, d: f64) -> (r: Position, ok: bool) {
	if !is_finite(d) || abs(d) > POSITION_LIMIT || !position_valid(p) {
		return {}, false
	}
	total := p.frac + d
	fl := math.floor(total)
	r.whole = p.whole + i128(fl)
	r.frac = total - fl
	if r.frac >= 1 {
		r.whole += 1
		r.frac -= 1
	}
	if r.whole <= -POS_WHOLE_LIMIT || r.whole >= POS_WHOLE_LIMIT {
		return {}, false
	}
	return r, true
}

// pos_diff is a - b as a local float; the integer parts subtract exactly.
pos_diff :: #force_inline proc "contextless" (a, b: Position) -> f64 {
	return f64(a.whole - b.whole) + (a.frac - b.frac)
}

pos_to_f64 :: #force_inline proc "contextless" (p: Position) -> f64 {
	return f64(p.whole) + p.frac
}

pos_equal :: #force_inline proc "contextless" (a, b: Position) -> bool {
	return a.whole == b.whole && a.frac == b.frac
}

// pos_floor_u64 is the floor, clamped to [0, MAX_COORD].
pos_floor_u64 :: proc "contextless" (p: Position) -> u64 {
	if p.whole <= 0 {
		return 0
	}
	if p.whole > i128(MAX_COORD) {
		return MAX_COORD
	}
	return u64(p.whole)
}

// pos_round_u64 rounds half up, clamped to [0, MAX_COORD].
pos_round_u64 :: proc "contextless" (p: Position) -> u64 {
	w := p.whole
	if p.frac >= 0.5 {
		w += 1
	}
	if w <= 0 {
		return 0
	}
	if w > i128(MAX_COORD) {
		return MAX_COORD
	}
	return u64(w)
}

// pos_clamp limits p to [0, hi].
pos_clamp :: proc "contextless" (p: Position, hi: u64) -> Position {
	if p.whole < 0 {
		return {}
	}
	if p.whole > i128(hi) || (p.whole == i128(hi) && p.frac > 0) {
		return pos_from_u64(hi)
	}
	return p
}

// ---------------------------------------------------------------------------
// Rectangles

// Rect is a pane rectangle in strip coordinates (independent of camera and
// zoom). x and w are Positions so integer targets stay exact and interrupted
// transitions can carry fractional origins.
Rect :: struct {
	x: Position,
	w: Position,
	y: f64,
	h: f64,
}

Display_Rect :: struct {
	x, y, w, h: f64,
}

rect_equal :: proc "contextless" (a, b: Rect) -> bool {
	return pos_equal(a.x, b.x) && pos_equal(a.w, b.w) && a.y == b.y && a.h == b.h
}

rect_valid :: proc "contextless" (r: Rect) -> bool {
	return position_valid(r.x) && position_valid(r.w) && is_finite(r.y) && is_finite(r.h)
}

// ease is 1 - (1 - t)^3 with t clamped to [0, 1].
@(private)
ease :: proc "contextless" (t: f64) -> f64 {
	c := clamp(t, 0, 1)
	u := 1 - c
	return 1 - u * u * u
}

@(private)
lerp_f64 :: proc "contextless" (a, b, e: f64) -> f64 {
	d := b - a
	if is_finite(d) {
		return a + d * e
	}
	return a * (1 - e) + b * e
}

@(private)
lerp_pos :: proc "contextless" (a, b: Position, e: f64) -> (Position, bool) {
	if pos_equal(a, b) || e <= 0 {
		return a, true
	}
	if e >= 1 {
		return b, true
	}
	// Common path: a + e * (b - a). Kept bit-for-bit for ordinary values.
	if r, ok := pos_add(a, e * pos_diff(b, a)); ok && !pos_less(r, pos_min(a, b)) && !pos_less(pos_max(a, b), r) {
		return r, true
	}
	// Extreme spans (beyond POSITION_LIMIT, or rounding that left [a, b]):
	// step from the nearer endpoint with an exact whole-part difference.
	anchor, k, dw, df := a, e, b.whole - a.whole, b.frac - a.frac
	if e > 0.5 {
		anchor, k, dw, df = b, 1 - e, a.whole - b.whole, a.frac - b.frac
	}
	m := k * f64(dw)
	fm := math.floor(m)
	fr := (m - fm) + k * df + anchor.frac
	fl := math.floor(fr)
	r: Position
	r.whole = anchor.whole + i128(fm) + i128(fl)
	r.frac = fr - fl
	if r.frac >= 1 {
		r.whole += 1
		r.frac -= 1
	}
	if !position_valid(r) {
		return {}, false
	}
	return r, true
}

@(private)
pos_less :: #force_inline proc "contextless" (a, b: Position) -> bool {
	return a.whole < b.whole || (a.whole == b.whole && a.frac < b.frac)
}

@(private)
pos_min :: #force_inline proc "contextless" (a, b: Position) -> Position {
	return b if pos_less(b, a) else a
}

@(private)
pos_max :: #force_inline proc "contextless" (a, b: Position) -> Position {
	return a if pos_less(b, a) else b
}

// interpolate_rect samples a transition at raw progress `t` (elapsed / 180 ms,
// clamped to [0, 1]); the ease is applied here. Endpoints are returned exactly.
interpolate_rect :: proc "contextless" (from, to: Rect, t: f64) -> (r: Rect, status: Status) {
	if !is_finite(t) || !rect_valid(from) || !rect_valid(to) {
		return {}, .Invalid_Input
	}
	if t <= 0 {
		return from, .Ok
	}
	if t >= 1 {
		return to, .Ok
	}
	e := ease(t)
	ok1, ok2: bool
	r.x, ok1 = lerp_pos(from.x, to.x, e)
	r.w, ok2 = lerp_pos(from.w, to.w, e)
	r.y = lerp_f64(from.y, to.y, e)
	r.h = lerp_f64(from.h, to.h, e)
	if !ok1 || !ok2 || !is_finite(r.y) || !is_finite(r.h) {
		return {}, .Unrepresentable
	}
	return r, .Ok
}

// project turns a strip-coordinate rect into a local display rect:
// (x - position) * scale and w * scale, y and h unchanged.
@(private)
project :: proc "contextless" (r: Rect, pos: Position, scale: f64) -> (d: Display_Rect, ok: bool) {
	d = Display_Rect {
		x = pos_diff(r.x, pos) * scale,
		y = r.y,
		w = pos_to_f64(r.w) * scale,
		h = r.h,
	}
	return d, is_finite(d.x) && is_finite(d.y) && is_finite(d.w) && is_finite(d.h)
}

// ---------------------------------------------------------------------------
// Visibility tiers

Tier :: enum u8 {
	Active,
	Overscan,
	Offscreen,
}

// tier_of classifies column i given the contiguous active range
// [first, last] (has_active false when nothing is visible) and a radius.
@(private)
tier_of :: proc "contextless" (i, first, last: int, has_active: bool, radius: u64) -> Tier {
	if !has_active {
		return .Offscreen
	}
	if i >= first && i <= last {
		return .Active
	}
	dist: u64
	if i < first {
		dist = u64(first - i)
	} else {
		dist = u64(i - last)
	}
	if dist <= radius {
		return .Overscan
	}
	return .Offscreen
}

// ---------------------------------------------------------------------------
// Keyed values

Id_Weight :: struct {
	id:     u64,
	weight: f64,
}

Id_Tier :: struct {
	id:   u64,
	tier: Tier,
}

Id_Rect :: struct {
	id:   u64,
	rect: Rect,
}

Transition :: struct {
	id:   u64,
	from: Rect,
	to:   Rect,
}

// ---------------------------------------------------------------------------
// Frame rows

Pane_Row :: struct {
	id:      u64,
	column:  u64,
	index:   u64, // position in its stack
	focused: bool, // active pane of the focused column
	tier:    Tier,
	target:  Rect, // canonical strip-coordinate rectangle
	display: Display_Rect, // sampled and projected, local to the strip
}

Column_Row :: struct {
	index:      u64,
	left:       u64,
	right:      u64, // clipped
	width:      u64, // resolved
	tier:       Tier,
	first_pane: int, // into Frame_Result.panes
	panes:      int,
}

Header_Row :: struct {
	column: u64,
	rect:   Display_Rect,
}

Divider_Row :: struct {
	above:  u64, // pane ID above the divider
	column: u64,
	rect:   Display_Rect,
}

History :: struct {
	id:     u64,
	target: Rect,
	tier:   Tier,
}

// ---------------------------------------------------------------------------
// Storage

// Capacity bounds one Layout: columns C, panes P, longest stack K and
// supplied weights W.
Capacity :: struct {
	columns: int,
	panes:   int,
	stack:   int,
	weights: int,
}

@(private)
Bank :: struct {
	hist:        []History,
	hist_count:  int,
	trans:       []Transition,
	trans_count: int,
	columns:     []Column_Row,
	rows:        []Pane_Row,
	visible:     []u64,
	headers:     []Header_Row,
	dividers:    []Divider_Row,
	changes:     []Id_Tier,
}

@(private)
Work :: struct {
	row_keys:   []u64,
	row_idx:    []int,
	row_tmp:    []int,
	row_weight: []f64,
	row_h:      []f64,
	row_prior:  []int,
	row_tr:     []int,
	w_keys:     []u64,
	w_idx:      []int,
	w_tmp:      []int,
	stack:      Stack_Work,
}

Layout :: struct {
	owner:     ^Layout, // self when live; detects copies and zero slots
	cap:       Capacity,
	allocator: runtime.Allocator,
	valid:     bool,
	active:    int,
	banks:     [2]Bank,
	work:      Work,
}

@(private)
mul_ok :: proc "contextless" (a, b: int) -> (int, bool) {
	if a < 0 || b < 0 {
		return 0, false
	}
	r := i128(a) * i128(b)
	if r > i128(max(int)) {
		return 0, false
	}
	return int(r), true
}

@(private)
add_ok :: proc "contextless" (a, b: int) -> (int, bool) {
	if a < 0 || b < 0 || a > max(int) - b {
		return 0, false
	}
	return a + b, true
}

// storage_bytes is the total byte size layout_init would allocate. Every
// product and sum is checked. Empty capacities need no element slots.
storage_bytes :: proc "contextless" (c: Capacity) -> (bytes: int, status: Status) {
	if c.columns < 0 || c.panes < 0 || c.stack < 0 || c.weights < 0 {
		return 0, .Invalid_Input
	}
	total := 0
	add :: proc "contextless" (acc: ^int, n, size: int) -> bool {
		prod, mok := mul_ok(n, size)
		if !mok {
			return false
		}
		sum, aok := add_ok(acc^, prod)
		if !aok {
			return false
		}
		acc^ = sum
		return true
	}
	dividers := max(0, c.panes - 1) // worst case: one column holds every pane
	ok := true
	// Two banks.
	for _ in 0 ..< 2 {
		ok = ok && add(&total, c.panes, size_of(History))
		ok = ok && add(&total, c.panes, size_of(Transition))
		ok = ok && add(&total, c.columns, size_of(Column_Row))
		ok = ok && add(&total, c.panes, size_of(Pane_Row))
		ok = ok && add(&total, c.columns, size_of(u64))
		ok = ok && add(&total, c.columns, size_of(Header_Row))
		ok = ok && add(&total, dividers, size_of(Divider_Row))
		ok = ok && add(&total, c.panes, size_of(Id_Tier))
	}
	// Work.
	ok = ok && add(&total, c.panes, size_of(u64) + 2 * size_of(int) + 2 * size_of(f64) + 2 * size_of(int))
	ok = ok && add(&total, c.weights, size_of(u64) + 2 * size_of(int))
	ok = ok && add(&total, c.stack, size_of(u64) + 2 * size_of(int) + 2 * size_of(f64))
	if !ok {
		return 0, .Size_Overflow
	}
	return total, .Ok
}

@(private)
alloc_slice :: proc($T: typeid, n: int, a: runtime.Allocator) -> (s: []T, ok: bool) {
	if n == 0 {
		return nil, true
	}
	err: runtime.Allocator_Error
	s, err = make([]T, n, a)
	return s, err == nil
}

@(private)
free_slice :: proc(s: []$T, a: runtime.Allocator) {
	if len(s) > 0 {
		delete(s, a)
	}
}

// layout_init allocates a zeroed Layout of the given capacity. It requires a
// zero `l`. On any failure nothing stays allocated.
layout_init :: proc(l: ^Layout, c: Capacity, allocator := context.allocator) -> Status {
	if l == nil || l.valid || l.owner != nil {
		return .Invalid_Input
	}
	if allocator.procedure == nil {
		return .Invalid_Input
	}
	// An allocator that cannot free would leak on every failure path.
	if features := mem.query_features(allocator); features != {} && .Free not_in features {
		return .Invalid_Input
	}
	_, st := storage_bytes(c)
	if st != .Ok {
		return st
	}
	l^ = {}
	l.owner = l
	l.cap = c
	l.allocator = allocator
	ok := true
	for b in 0 ..< 2 {
		bk := &l.banks[b]
		good: bool
		bk.hist, good = alloc_slice(History, c.panes, allocator)
		ok &&= good
		bk.trans, good = alloc_slice(Transition, c.panes, allocator)
		ok &&= good
		bk.columns, good = alloc_slice(Column_Row, c.columns, allocator)
		ok &&= good
		bk.rows, good = alloc_slice(Pane_Row, c.panes, allocator)
		ok &&= good
		bk.visible, good = alloc_slice(u64, c.columns, allocator)
		ok &&= good
		bk.headers, good = alloc_slice(Header_Row, c.columns, allocator)
		ok &&= good
		bk.dividers, good = alloc_slice(Divider_Row, max(0, c.panes - 1), allocator)
		ok &&= good
		bk.changes, good = alloc_slice(Id_Tier, c.panes, allocator)
		ok &&= good
	}
	wk := &l.work
	got: bool
	wk.row_keys, got = alloc_slice(u64, c.panes, allocator)
	ok &&= got
	wk.row_idx, got = alloc_slice(int, c.panes, allocator)
	ok &&= got
	wk.row_tmp, got = alloc_slice(int, c.panes, allocator)
	ok &&= got
	wk.row_weight, got = alloc_slice(f64, c.panes, allocator)
	ok &&= got
	wk.row_h, got = alloc_slice(f64, c.panes, allocator)
	ok &&= got
	wk.row_prior, got = alloc_slice(int, c.panes, allocator)
	ok &&= got
	wk.row_tr, got = alloc_slice(int, c.panes, allocator)
	ok &&= got
	wk.w_keys, got = alloc_slice(u64, c.weights, allocator)
	ok &&= got
	wk.w_idx, got = alloc_slice(int, c.weights, allocator)
	ok &&= got
	wk.w_tmp, got = alloc_slice(int, c.weights, allocator)
	ok &&= got
	wk.stack.keys, got = alloc_slice(u64, c.stack, allocator)
	ok &&= got
	wk.stack.idx, got = alloc_slice(int, c.stack, allocator)
	ok &&= got
	wk.stack.tmp, got = alloc_slice(int, c.stack, allocator)
	ok &&= got
	wk.stack.norm, got = alloc_slice(f64, c.stack, allocator)
	ok &&= got
	wk.stack.height, got = alloc_slice(f64, c.stack, allocator)
	ok &&= got
	l.valid = true
	if !ok {
		layout_destroy(l)
		return .Out_Of_Memory
	}
	return .Ok
}

// layout_destroy frees every slice with the allocator given to layout_init.
// Safe on a zero or already destroyed Layout.
layout_destroy :: proc(l: ^Layout) {
	// A shallow copy (owner points elsewhere) shares slices it must not free.
	if l == nil || l.owner != l {
		return
	}
	a := l.allocator
	for b in 0 ..< 2 {
		bk := &l.banks[b]
		free_slice(bk.hist, a)
		free_slice(bk.trans, a)
		free_slice(bk.columns, a)
		free_slice(bk.rows, a)
		free_slice(bk.visible, a)
		free_slice(bk.headers, a)
		free_slice(bk.dividers, a)
		free_slice(bk.changes, a)
	}
	w := &l.work
	free_slice(w.row_keys, a)
	free_slice(w.row_idx, a)
	free_slice(w.row_tmp, a)
	free_slice(w.row_weight, a)
	free_slice(w.row_h, a)
	free_slice(w.row_prior, a)
	free_slice(w.row_tr, a)
	free_slice(w.w_keys, a)
	free_slice(w.w_idx, a)
	free_slice(w.w_tmp, a)
	free_slice(w.stack.keys, a)
	free_slice(w.stack.idx, a)
	free_slice(w.stack.tmp, a)
	free_slice(w.stack.norm, a)
	free_slice(w.stack.height, a)
	l^ = {}
}

// layout_live is true for an initialized, uncopied Layout.
layout_live :: #force_inline proc "contextless" (l: ^Layout) -> bool {
	return l != nil && l.valid && l.owner == l
}

// layout_forget removes pane `id` from the live history and transitions so a
// closed pane's ID can be reused before the next frame without inheriting its
// geometry or tier. Ascending order is kept; nothing allocates. Unknown IDs
// are a no-op. Returns whether anything was removed.
layout_forget :: proc "contextless" (l: ^Layout, id: u64) -> (removed: bool, status: Status) {
	if !layout_live(l) {
		return false, .Invalid_Input
	}
	bk := &l.banks[l.active]
	for i in 0 ..< bk.hist_count {
		if bk.hist[i].id == id {
			copy(bk.hist[i:bk.hist_count - 1], bk.hist[i + 1:bk.hist_count])
			bk.hist_count -= 1
			removed = true
			break
		}
	}
	for i in 0 ..< bk.trans_count {
		if bk.trans[i].id == id {
			copy(bk.trans[i:bk.trans_count - 1], bk.trans[i + 1:bk.trans_count])
			bk.trans_count -= 1
			removed = true
			break
		}
	}
	return removed, .Ok
}

// layout_reset forgets all history (counts drop to zero); storage is kept.
layout_reset :: proc "contextless" (l: ^Layout) {
	if !layout_live(l) {
		return
	}
	for b in 0 ..< 2 {
		l.banks[b].hist_count = 0
		l.banks[b].trans_count = 0
	}
	l.active = 0
}

// layout_migrate copies the active history and transitions of `src` into a
// fresh `dst` (for growing storage outside animation). It fails with
// Insufficient_Capacity when dst is too small and then leaves dst unchanged.
layout_migrate :: proc(dst, src: ^Layout) -> Status {
	if !layout_live(dst) || !layout_live(src) || dst == src {
		return .Invalid_Input
	}
	from := &src.banks[src.active]
	if from.hist_count > dst.cap.panes || from.trans_count > dst.cap.panes {
		return .Insufficient_Capacity
	}
	to := &dst.banks[dst.active]
	copy(to.hist[:from.hist_count], from.hist[:from.hist_count])
	copy(to.trans[:from.trans_count], from.trans[:from.trans_count])
	to.hist_count = from.hist_count
	to.trans_count = from.trans_count
	return .Ok
}

// layout_stack_work exposes the preallocated stack solver scratch (length K)
// so interactive drags allocate nothing.
layout_stack_work :: proc "contextless" (l: ^Layout) -> Stack_Work {
	if !layout_live(l) {
		return {}
	}
	return l.work.stack
}
