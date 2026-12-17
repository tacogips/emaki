package catalog_view

// Pure, allocation free queries used by the view. They are the functions proved in
// tests/catalog-view/proofs/Verified.lean and compared against the executable Lean oracle.
// Platform independent: only page_catalog is imported.

import grid "../page_catalog"

Dir :: enum u8 {
	Left,
	Right,
	Up,
	Down,
}

// window_slot maps absolute page id to its offset inside a half-open span whose backing
// storage has exactly `length` slots. It succeeds iff start <= id < end and end - start ==
// length. The subtraction happens only after the membership check.
window_slot :: proc(span: grid.Page_Range, id: u32, length: int) -> (offset: int, ok: bool) {
	if span.start > span.end || id < span.start || id >= span.end {
		return 0, false
	}
	n := u64(span.end) - u64(span.start)
	if length < 0 || u64(length) != n || n == 0 {
		return 0, false
	}
	off := u64(id - span.start)
	if off >= n {
		return 0, false
	}
	return int(off), true
}

// focus_step moves the absolute focus by one linear step (Left/Right) or one row (Up/Down),
// saturating at the first and last page of the range. Horizontal movement wraps rows.
// Fails for an invalid document, an empty range, zero columns or a focus outside the range.
focus_step :: proc(doc: grid.Document, cols: u32, focus: u32, dir: Dir) -> (next: u32, ok: bool) {
	if cols == 0 {
		return 0, false
	}
	i32_, lok := grid.local_page(doc, focus)
	if !lok {
		return 0, false
	}
	n := grid.document_len(doc)
	if n == 0 {
		return 0, false
	}
	i := u64(i32_)
	k := u64(1)
	if dir == .Up || dir == .Down {
		k = u64(cols)
	}
	j: u64
	switch dir {
	case .Left, .Up:
		j = i - k if i >= k else 0
	case .Right, .Down:
		j = min(n - 1, i + k) // i + k <= 2 * (2^32 - 1): no u64 wrap
	case:
		return 0, false
	}
	id, aok := grid.absolute_page(doc, j)
	if !aok {
		return 0, false
	}
	return id, true
}

// nearest_offset projects the scroll offset s onto the legal offsets that expose local row
// `row` with the least displacement. d is the row stride (cell height plus gap), height the
// viewport height and max_scroll the maximum scroll. A fitting row ends fully exposed; an
// oversized row keeps a viewport already inside it, otherwise exposes its nearest edge.
nearest_offset :: proc(s: f64, row: u64, d, height, max_scroll: f64) -> f64 {
	a := f64(row) * d
	// Convert before adding: the public query accepts u64, including its maximum.
	// Actual grid rows are bounded by u32, so this is exact for view inputs.
	b := (f64(row) + 1) * d
	lo := min(a, b - height)
	hi := max(a, b - height)
	lo = min(max(lo, 0), max_scroll)
	hi = min(max(hi, 0), max_scroll)
	return min(max(s, lo), hi)
}

// row_of is the grid row of a focused page (local index / cols).
row_of :: proc(doc: grid.Document, cols: u32, focus: u32) -> (row: u64, ok: bool) {
	if cols == 0 {
		return 0, false
	}
	i, lok := grid.local_page(doc, focus)
	if !lok {
		return 0, false
	}
	return u64(i) / u64(cols), true
}
