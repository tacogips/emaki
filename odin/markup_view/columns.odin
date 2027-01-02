package markup_view

import "core:math"

MIN_COLUMN :: 24 * UNIT

// share_units divides an available width among columns with the natural widths `natural`.
// Column i keeps at least min(natural[i], least[i]) while these least widths fit together, and the
// rest goes to the narrower columns first. When they do not fit, the widest least widths are capped.
// Empty `least` asks for nothing. See proofs/MarkupView.lean. `out` must not overlap the inputs.
share_units :: proc(natural: []i64, available: i64, out: []i64, least: []i64 = nil) -> bool {
	return share(natural, least, 0, available, out)
}

// As share_units, and no column falls below min(natural, MIN_COLUMN). False when that is impossible.
share_columns :: proc(natural: []i64, available: i64, out: []i64, least: []i64 = nil) -> bool {
	if !share(natural, least, MIN_COLUMN, available, out) {return false}
	for n, i in natural {
		if out[i] < min(n, MIN_COLUMN) {return false}
	}
	return true
}

@(private)
share :: proc(natural, least: []i64, floor, available: i64, out: []i64) -> bool {
	if available < 0 || len(natural) != len(out) || (len(least) != 0 && len(least) != len(natural)) {return false}
	top: i64
	for n, i in natural {
		if n < 0 || (len(least) != 0 && least[i] < 0) {return false}
		top = max(top, n)
	}
	// At cap zero every column has its least width.
	_, whole := capped_sum(natural, least, floor, true, 0, available)
	lo, hi := i64(0), min(top, available)
	for lo < hi {
		difference := hi - lo
		mid := lo + difference / 2 + difference % 2
		_, fits := capped_sum(natural, least, floor, whole, mid, available)
		if fits {lo = mid} else {hi = mid - 1}
	}
	total, _ := capped_sum(natural, least, floor, whole, lo, available)
	extra := available - total
	for _, i in natural {
		from, to := column_band(natural, least, floor, whole, i)
		out[i] = max(from, min(to, lo))
		if from <= lo && lo < to && extra > 0 {
			out[i] += 1
			extra -= 1
		}
	}
	return true
}

// The range of a column: from its least to its natural width when all least widths fit
// (`whole`), else from zero to its least width.
@(private)
column_band :: proc(natural, least: []i64, floor: i64, whole: bool, i: int) -> (from, to: i64) {
	want := floor
	if len(least) != 0 {want = max(want, least[i])}
	want = min(want, natural[i])
	if whole {return want, natural[i]}
	return 0, want
}

@(private)
capped_sum :: proc(natural, least: []i64, floor: i64, whole: bool, cap, available: i64) -> (i64, bool) {
	total: i64
	for _, i in natural {
		from, to := column_band(natural, least, floor, whole, i)
		width := max(from, min(to, cap))
		if width > available - total {return 0, false}
		total += width
	}
	return total, true
}

// Measures the maximum natural width per column. Widths are in View row/cell order.
measure_columns :: proc(v: ^View, table: int, widths: []f32, gap, pane: f32, columns: []i64) -> (total: i64, ok: bool) {
	if v == nil || !v.ready || table < 0 || table >= len(v.tables) {return}
	t := v.tables[table]
	if t.columns <= 0 || len(columns) < t.columns || !(gap >= 0) || !(pane > 0) ||
	   gap > pane || math.is_inf(pane) || f64(gap) * UNIT >= f64(max(i64)) {return}
	for &c in columns {c = 0}
	n := 0
	for row in v.rows[t.rows[0]:t.rows[1]] {
		for i in 0 ..< row.cells[1] - row.cells[0] {
			if n >= len(widths) || !(widths[n] >= 0) || f64(widths[n]) * UNIT >= f64(max(i64)) {return}
			c := &columns[row.skipped + i]
			c^ = max(c^, units(widths[n]))
			n += 1
		}
	}
	if n != len(widths) {return}
	separators := i64(t.columns - 1)
	sep := units(gap)
	if separators > 0 && sep > max(i64) / separators {return}
	total = sep * separators
	for c in columns[:t.columns] {
		if c > max(i64) - total {return 0, false}
		total += c
	}
	return total, true
}
