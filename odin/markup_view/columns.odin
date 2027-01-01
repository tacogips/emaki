package markup_view

import "core:math"

MIN_COLUMN :: 24 * UNIT

// share_units divides an available width by capping the widest columns.
// See proofs/MarkupView.lean. The output must be distinct from natural.
share_units :: proc(natural: []i64, available: i64, out: []i64) -> bool {
	if available < 0 || len(natural) != len(out) {return false}
	lo, hi := i64(0), i64(0)
	for n in natural {
		if n < 0 {return false}
		hi = max(hi, n)
	}
	hi = min(hi, available)
	for lo < hi {
		difference := hi - lo
		mid := lo + difference / 2 + difference % 2
		_, fits := capped_sum(natural, mid, available)
		if fits {lo = mid} else {hi = mid - 1}
	}
	total, _ := capped_sum(natural, lo, available)
	extra := available - total
	for n, i in natural {
		out[i] = min(n, lo)
		if n > lo && extra > 0 {
			out[i] += 1
			extra -= 1
		}
	}
	return true
}

@(private)
capped_sum :: proc(natural: []i64, cap, available: i64) -> (i64, bool) {
	total: i64
	for n in natural {
		width := min(n, cap)
		if width > available - total {return 0, false}
		total += width
	}
	return total, true
}

share_columns :: proc(natural: []i64, available: i64, out: []i64) -> bool {
	if !share_units(natural, available, out) {return false}
	for n, i in natural {
		if out[i] < min(n, MIN_COLUMN) {return false}
	}
	return true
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
