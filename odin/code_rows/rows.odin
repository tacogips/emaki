// Package emaki_code_rows decides where a shaped line wraps and keeps the number
// of rows of every line of one text. proofs/CodeRows.lean is the model: the walk,
// the row that owns a position, the line splice and the map from a y to a row.
// It is portable: no font, no document mutation and no native binding.
package emaki_code_rows

Error :: enum u8 {
	None,
	Invalid,
	Out_Of_Memory,
}

// One shaped cluster in logical order. left <= right, in points.
Cell :: struct {
	left, right: f64,
	space:       bool,
}

// Replaces out with 0, every inner break and len(cells). An empty input gives {0, 0}.
// On error out is empty.
//
// The walk is greedy. A non-space cluster after a space is a candidate once the
// row has had a non-space cluster. When a non-space cluster that is not the
// first of the row does not fit, the row breaks at the last candidate, else at
// that cluster, and the walk starts again there. Spaces never overflow, and each
// cluster is visited at most twice.
breaks :: proc(cells: []Cell, width: f64, out: ^[dynamic]int) -> Error {
	if out == nil {return .Invalid}
	clear(out)
	n := len(cells)
	// One break per cluster at most, plus the start and the end.
	if reserve(out, n + 2) != nil {return .Out_Of_Memory}
	append(out, 0)
	start, i, cand := 0, 0, -1
	seen := false
	for i < n {
		if cells[i].space {
			i += 1
			continue
		}
		if seen && i > 0 && cells[i - 1].space {cand = i}
		if start < i && !(cells[i].right - cells[start].left <= width) {
			at := cand if cand > start && cand <= i else i
			append(out, at)
			start, i, cand, seen = at, at, -1, false
			continue
		}
		seen = true
		i += 1
	}
	append(out, n)
	return .None
}

// The row that owns a cluster position: the later row at an inner break.
row_of :: proc(breaks: []int, at: int) -> int {
	row := 0
	for i in 1 ..< len(breaks) - 1 {
		if breaks[i] > at {break}
		row = i
	}
	return row
}

// The local row of a y inside a line, clamped to [0, rows).
row_at :: proc(y, row_height: f32, rows: int) -> int {
	if rows <= 1 || !(row_height > 0) || !(y > 0) {return 0}
	q := y / row_height
	if !(q < f32(rows)) {return rows - 1}
	return int(q)
}
