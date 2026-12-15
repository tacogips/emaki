package page_catalog

// Page range and row arithmetic for a catalog over a contiguous slice of a
// document. Everything here is integer only and O(1) in time and space.
//
// Conventions
//   * Ranges are half open [start, end). Page IDs, counts, columns and row
//     endpoints are u32. All intermediate arithmetic widens to u64 first, so
//     even (2^32-1)^2 fits. No sum such as start + row * cols + cols is ever
//     evaluated in u32.
//   * Optional queries return (value, ok) with a zero payload when ok is false.
//     An empty span is a successful value, not a failure.
//   * Local indices count from the first page of the range (0 .. n-1, n =
//     end - start). Absolute IDs are start + local.
//   * Nothing here allocates or retains caller memory.

U32_MAX :: u64(max(u32))

Page_Range :: struct {
	start, end: u32,
}

Row_Span :: struct {
	first, limit: u32,
}

// Revision identifies the document incarnation including page ordering. A
// replaced document must get a new revision even when the counts are equal.
Document :: struct {
	revision: u64,
	count:    u32,
	pages:    Page_Range,
}

// document builds a canonical value: end = min(requested.end, count), start =
// min(requested.start, end). Reversed and past-end requests become empty at end.
document :: proc(revision: u64, count: u32, requested: Page_Range) -> Document {
	end := min(requested.end, count)
	start := min(requested.start, end)
	return Document{revision = revision, count = count, pages = Page_Range{start, end}}
}

// document_valid requires start <= end <= count.
document_valid :: proc(d: Document) -> bool {
	return d.pages.start <= d.pages.end && d.pages.end <= d.count
}

// document_len is end - start. Only meaningful for a valid document; for an
// invalid one it returns 0 rather than wrapping.
document_len :: proc(d: Document) -> u64 {
	if !document_valid(d) {
		return 0
	}
	return u64(d.pages.end) - u64(d.pages.start)
}

// rows_of is ceil(n / cols) for cols > 0.
@(private)
rows_of :: proc(n, cols: u64) -> u64 {
	q := n / cols
	if n % cols != 0 {
		q += 1
	}
	return q
}

// row_count returns the number of rows of a valid document for cols > 0.
row_count :: proc(d: Document, cols: u32) -> (rows: u32, ok: bool) {
	if !document_valid(d) || cols == 0 {
		return 0, false
	}
	return u32(rows_of(document_len(d), u64(cols))), true
}

// absolute_page maps a local index to an absolute page ID. It fails unless
// index < end - start. The addition is performed in u64 after the check.
absolute_page :: proc(d: Document, index: u64) -> (id: u32, ok: bool) {
	if !document_valid(d) {
		return 0, false
	}
	if index >= document_len(d) {
		return 0, false
	}
	return u32(u64(d.pages.start) + index), true
}

// local_page is the inverse of absolute_page. It fails unless the ID is a
// member of the range; the subtraction happens only after membership.
local_page :: proc(d: Document, id: u32) -> (index: u32, ok: bool) {
	if !document_valid(d) {
		return 0, false
	}
	if id < d.pages.start || id >= d.pages.end {
		return 0, false
	}
	return id - d.pages.start, true
}

// clamp_focus clamps an ID into [start, end-1]. An empty range has no focus.
clamp_focus :: proc(d: Document, id: u32) -> (focus: u32, ok: bool) {
	if !document_valid(d) || d.pages.start == d.pages.end {
		return 0, false
	}
	return min(max(id, d.pages.start), d.pages.end - 1), true
}

// row_pages returns the absolute half-open span of one existing row.
row_pages :: proc(d: Document, cols, row: u32) -> (span: Page_Range, ok: bool) {
	if !document_valid(d) || cols == 0 {
		return {}, false
	}
	n := document_len(d)
	if u64(row) >= rows_of(n, u64(cols)) {
		return {}, false
	}
	lo := min(n, u64(row) * u64(cols))
	hi := min(n, (u64(row) + 1) * u64(cols))
	base := u64(d.pages.start)
	first, last := base + lo, base + hi
	return Page_Range{u32(first), u32(last)}, true
}

// pages_for_rows maps an ordered row span with limit <= rows to absolute
// pages: each row endpoint r becomes start + min(n, r * cols). Empty spans map
// to an empty range at the mapped endpoint.
pages_for_rows :: proc(d: Document, cols: u32, rows: Row_Span) -> (span: Page_Range, ok: bool) {
	if !document_valid(d) || cols == 0 {
		return {}, false
	}
	n := document_len(d)
	if rows.first > rows.limit || u64(rows.limit) > rows_of(n, u64(cols)) {
		return {}, false
	}
	base := u64(d.pages.start)
	lo := min(n, u64(rows.first) * u64(cols))
	hi := min(n, u64(rows.limit) * u64(cols))
	return Page_Range{u32(base + lo), u32(base + hi)}, true
}

// expand_rows widens an ordered row interval [a, b) inside [0, rows] by one
// row of overscan on each side, clipped to [0, rows]. The upper overscan row is
// kept even when it lies beyond content that is only a gap.
@(private)
expand_rows :: proc(a, b, rows: u64) -> Row_Span {
	return Row_Span{u32(a - min(u64(1), a)), u32(b + min(u64(1), rows - b))}
}
