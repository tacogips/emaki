package emaki_strip_layout

import "core:math"
import strip "../strip"

// Visibility tiers, tier differences, snap targets and wheel routing.

// column_tiers classifies every column for the visible interval [start, end):
// Active for columns whose nonempty span intersects it, Overscan within
// `radius` column indexes of the contiguous active range, else Offscreen.
// `out` receives one tier per column; returns the column count.
column_tiers :: proc(s: ^strip.Strip, viewport, start, end, radius: u64, out: []Tier) -> (n: int, status: Status) {
	snap, ok := strip.snapshot(s)
	if !ok {
		return 0, .Invalid_Strip
	}
	if snap.columns > u64(len(out)) {
		return 0, .Insufficient_Capacity
	}
	n = int(snap.columns)
	first, last := -1, -1
	if cur, vok := strip.visible_columns(s, viewport, start, end); vok {
		for span in strip.cursor_next(&cur) {
			if first < 0 {
				first = int(span.index)
			}
			last = int(span.index)
		}
	}
	for i in 0 ..< n {
		out[i] = tier_of(i, first, last, first >= 0, radius)
	}
	return n, .Ok
}

// tier_changes returns (ID, new tier) for IDs that are new or whose tier
// differs, ascending by ID. Removed IDs emit nothing. Inputs may be in any
// order: a strictly ascending input needs no scratch, otherwise `work` must
// cover it (Insufficient_Capacity if not; see Key_Work). Duplicate IDs and
// invalid tier tags are Invalid_Input. `out` must not overlap `prev`, `next`
// or the scratch in use, and that scratch must not overlap itself
// (Invalid_Input). Every check and the count precede the first write to
// `out`, so a failure leaves it untouched. Linear in len(prev) + len(next).
tier_changes :: proc(prev, next: []Id_Tier, out: []Id_Tier, work := Key_Work{}) -> (count: int, status: Status) {
	if slices_overlap(prev, out) || slices_overlap(next, out) {
		return 0, .Invalid_Input
	}
	for p in prev {
		if p.tier > .Offscreen {
			return 0, .Invalid_Input
		}
	}
	for n in next {
		if n.tier > .Offscreen {
			return 0, .Invalid_Input
		}
	}
	ps, ns, st := prepare_keys(prev, next, region(out), work)
	if st != .Ok {
		return 0, st
	}
	count = merge_tier_changes(prev, next, work.idx_a, work.idx_b, ps, ns, out, false)
	if count > len(out) {
		return 0, .Insufficient_Capacity
	}
	merge_tier_changes(prev, next, work.idx_a, work.idx_b, ps, ns, out, true)
	return count, .Ok
}

@(private)
merge_tier_changes :: proc "contextless" (
	prev, next: []Id_Tier,
	pidx, nidx: []int,
	psorted, nsorted: bool,
	out: []Id_Tier,
	fill: bool,
) -> (
	count: int,
) {
	i := 0
	for k in 0 ..< len(next) {
		n := next[at(nidx, nsorted, k)]
		for i < len(prev) && prev[at(pidx, psorted, i)].id < n.id {
			i += 1
		}
		if i < len(prev) {
			p := prev[at(pidx, psorted, i)]
			if p.id == n.id && p.tier == n.tier {
				continue
			}
		}
		if fill {
			out[count] = n
		}
		count += 1
	}
	return count
}

// Snap_Key is |2 * (left + width / 2) - (2 * position + viewport)| exactly,
// as a whole part and a fraction in [0, 1), so one-pixel and fractional
// differences survive at any magnitude.
@(private)
Snap_Key :: struct {
	n: i128,
	g: f64,
}

@(private)
snap_key :: proc "contextless" (left, width, viewport: u64, pos: Position) -> Snap_Key {
	di := i128(left) * 2 + i128(width) - (pos.whole * 2 + i128(viewport))
	f := -2 * pos.frac
	fl := math.floor(f)
	n := di + i128(fl)
	g := f - fl
	if g >= 1 { // a tiny negative f rounds f - floor(f) up to 1
		n += 1
		g -= 1
	}
	if n < 0 {
		if g == 0 {
			return Snap_Key{-n, 0}
		}
		return Snap_Key{-n - 1, 1 - g}
	}
	return Snap_Key{n, g}
}

@(private)
snap_less :: #force_inline proc "contextless" (a, b: Snap_Key) -> bool {
	return a.n < b.n || (a.n == b.n && a.g < b.g)
}

// snap_target is the column whose center is nearest to pos + viewport / 2,
// using resolved widths; the first index wins ties and an empty strip gives 0.
// One scan. `pos` may be fractional (a projected rest position).
snap_target :: proc(s: ^strip.Strip, viewport: u64, pos: Position) -> (index: u64, status: Status) {
	if _, ok := strip.snapshot(s); !ok {
		return 0, .Invalid_Strip
	}
	if !position_valid(pos) {
		return 0, .Invalid_Input
	}
	best: Snap_Key
	have := false
	cur := strip.scan_columns(s, viewport)
	for span in strip.cursor_next(&cur) {
		k := snap_key(span.left, span.width, viewport, pos)
		if !have || snap_less(k, best) {
			best = k
			index = span.index
			have = true
		}
	}
	return index, .Ok
}

// free_commit_camera is the camera for a free scroll commit: the visual
// position rounded half up, nonnegative and saturated.
free_commit_camera :: proc "contextless" (pos: Position) -> u64 {
	return pos_round_u64(pos)
}

// Wheel_Result distinguishes an absent axis from a selected zero.
Wheel_Result :: struct {
	has:   bool,
	delta: f64,
}

// wheel_axis picks the wheel distance. Normal: dx when |dx| > |dy|, otherwise
// dy with shift, otherwise absent. Overview: the dominant axis with dy
// winning ties regardless of shift. Lines scale by 40 once, pixels by 1.
// Inversion negates the chosen delta.
wheel_axis :: proc(mode: strip.Mode_Kind, dx, dy: f64, shift, lines, inverted: bool) -> (r: Wheel_Result, status: Status) {
	if !is_finite(dx) || !is_finite(dy) {
		return {}, .Invalid_Input
	}
	d: f64
	switch mode {
	case .Normal:
		if abs(dx) > abs(dy) {
			d = dx
		} else if shift {
			d = dy
		} else {
			return {}, .Ok
		}
	case .Overview:
		if abs(dx) > abs(dy) {
			d = dx
		} else {
			d = dy
		}
	case:
		return {}, .Invalid_Input
	}
	if lines {
		d *= WHEEL_LINE_PX
	}
	if inverted {
		d = -d
	}
	if !is_finite(d) {
		return {}, .Unrepresentable
	}
	if d == 0 {
		d = 0 // normalize -0
	}
	return Wheel_Result{has = true, delta = d}, .Ok
}

// wheel_scroll_normal subtracts delta from the visual position and clamps it
// to [0, max(0, total - viewport)].
wheel_scroll_normal :: proc(pos: Position, delta: f64, total, viewport: u64) -> (Position, Status) {
	if !position_valid(pos) || !is_finite(delta) {
		return {}, .Invalid_Input
	}
	hi := sat_sub(total, viewport)
	np, ok := pos_add(pos, -delta)
	if !ok {
		if delta > 0 {
			return {}, .Ok
		}
		return pos_from_u64(hi), .Ok
	}
	return pos_clamp(np, hi), .Ok
}
