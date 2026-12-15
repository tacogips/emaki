#+test
package page_catalog

import "core:testing"

@(test)
test_document_canonicalization :: proc(t: ^testing.T) {
	testing.expect_value(t, document(7, 10, {3, 8}), Document{7, 10, {3, 8}})
	testing.expect_value(t, document(7, 10, {8, 3}).pages, Page_Range{3, 3}) // reversed
	testing.expect_value(t, document(7, 10, {5, 50}).pages, Page_Range{5, 10}) // past end
	testing.expect_value(t, document(7, 10, {20, 30}).pages, Page_Range{10, 10}) // start past end
	testing.expect_value(t, document(7, 0, {0, 5}).pages, Page_Range{0, 0})
	testing.expect(t, document_valid(document(1, 10, {2, 9})))
	testing.expect(t, !document_valid(Document{1, 10, {5, 4}}))
	testing.expect(t, !document_valid(Document{1, 10, {5, 11}}))
	testing.expect_value(t, document_len(Document{1, 10, {5, 4}}), 0)
}

@(test)
test_absolute_local_translation :: proc(t: ^testing.T) {
	d := document(1, 15, {5, 8})
	for i in 0 ..< 3 {
		id, ok := absolute_page(d, u64(i))
		testing.expect(t, ok)
		testing.expect_value(t, id, u32(5 + i))
		li, lok := local_page(d, id)
		testing.expect(t, lok)
		testing.expect_value(t, li, u32(i))
	}
	_, ok := absolute_page(d, 3)
	testing.expect(t, !ok)
	_, ok = absolute_page(d, max(u64))
	testing.expect(t, !ok)
	_, ok = local_page(d, 4)
	testing.expect(t, !ok)
	_, ok = local_page(d, 8)
	testing.expect(t, !ok)
	// Empty range rejects everything.
	e := document(1, 15, {5, 5})
	_, ok = absolute_page(e, 0)
	testing.expect(t, !ok)
	_, ok = local_page(e, 5)
	testing.expect(t, !ok)
	// Invalid document rejects.
	bad := Document{1, 10, {5, 4}}
	_, ok = absolute_page(bad, 0)
	testing.expect(t, !ok)
}

@(test)
test_u32_boundary :: proc(t: ^testing.T) {
	m := max(u32)
	d := document(1, m, {m - 1, m})
	id, ok := absolute_page(d, 0)
	testing.expect(t, ok)
	testing.expect_value(t, id, m - 1)
	_, ok = absolute_page(d, 1)
	testing.expect(t, !ok)
	li, lok := local_page(d, m - 1)
	testing.expect(t, lok)
	testing.expect_value(t, li, u32(0))
	_, ok = local_page(d, m) // one past
	testing.expect(t, !ok)
	// Whole range: every product stays in u64.
	full := document(1, m, {0, m})
	rows, rok := row_count(full, 1)
	testing.expect(t, rok)
	testing.expect_value(t, rows, m)
	span, sok := pages_for_rows(full, m, Row_Span{0, 1})
	testing.expect(t, sok)
	testing.expect_value(t, span, Page_Range{0, m})
	span, sok = pages_for_rows(full, 2, Row_Span{0, u32((u64(m) + 1) / 2)})
	testing.expect(t, sok)
	testing.expect_value(t, span, Page_Range{0, m})
	last, lk := row_pages(full, 2, u32((u64(m) + 1) / 2 - 1))
	testing.expect(t, lk)
	testing.expect_value(t, last, Page_Range{m - 1, m}) // partial last row
	// Nonzero base at the boundary.
	nb := document(1, m, {m - 5, m})
	span, sok = pages_for_rows(nb, 2, Row_Span{1, 3})
	testing.expect(t, sok)
	testing.expect_value(t, span, Page_Range{m - 3, m})
}

@(test)
test_clamp_focus :: proc(t: ^testing.T) {
	d := document(1, 20, {4, 9})
	for tc in ([?][2]u32{{0, 4}, {4, 4}, {6, 6}, {8, 8}, {9, 8}, {100, 8}}) {
		f, ok := clamp_focus(d, tc[0])
		testing.expect(t, ok)
		testing.expect_value(t, f, tc[1])
	}
	_, ok := clamp_focus(document(1, 20, {4, 4}), 4)
	testing.expect(t, !ok)
	_, ok = clamp_focus(Document{1, 3, {2, 9}}, 2)
	testing.expect(t, !ok)
}

@(test)
test_rows_against_enumeration :: proc(t: ^testing.T) {
	for start in ([?]u32{0, 3, 1000}) {
		for n in 0 ..< u32(22) {
			d := document(1, start + n + 5, {start, start + n})
			for cols in 1 ..< u32(7) {
				rows, rok := row_count(d, cols)
				testing.expect(t, rok)
				want_rows := (n + cols - 1) / cols
				testing.expect_value(t, rows, want_rows)
				for r in 0 ..< want_rows {
					span, ok := row_pages(d, cols, r)
					testing.expect(t, ok)
					lo := start + r * cols
					hi := min(start + n, lo + cols)
					testing.expect_value(t, span, Page_Range{lo, hi})
				}
				_, ok := row_pages(d, cols, want_rows)
				testing.expect(t, !ok)
				for a in 0 ..= want_rows {
					for b in a ..= want_rows {
						span, ok2 := pages_for_rows(d, cols, Row_Span{a, b})
						testing.expect(t, ok2)
						testing.expect_value(t, span, Page_Range{start + min(n, a * cols), start + min(n, b * cols)})
					}
				}
				_, ok = pages_for_rows(d, cols, Row_Span{0, want_rows + 1})
				testing.expect(t, !ok)
				if want_rows > 0 {
					_, ok = pages_for_rows(d, cols, Row_Span{1, 0})
					testing.expect(t, !ok)
				}
			}
		}
	}
	_, ok := row_count(document(1, 5, {0, 5}), 0)
	testing.expect(t, !ok)
	_, ok = row_pages(document(1, 5, {0, 5}), 0, 0)
	testing.expect(t, !ok)
	_, ok = pages_for_rows(document(1, 5, {0, 5}), 0, Row_Span{})
	testing.expect(t, !ok)
	_, ok = pages_for_rows(Document{1, 5, {3, 2}}, 2, Row_Span{})
	testing.expect(t, !ok)
}

@(test)
test_visible_rows_geometry :: proc(t: ^testing.T) {
	// catalog_rows_and_normalization: width = card = 120, gap 0, ten pages, height 160.
	doc := document(1, 10, {0, 10})
	for tc in ([?][3]u32{{0, 0, 2}, {480, 2, 5}, {1440, 8, 10}}) {
		l := must_layout(t, doc, 120, 160, f64(tc[0]), 120, 0)
		s, ok := visible_rows(l)
		testing.expect(t, ok)
		testing.expect_value(t, s, Row_Span{tc[1], tc[2]})
	}
	// Past the end keeps the last row. Negative scroll is clamped to zero.
	l := must_layout(t, doc, 120, 160, 100000, 120, 0)
	s, _ := visible_rows(l)
	testing.expect_value(t, s, Row_Span{9, 10})
	l = must_layout(t, doc, 120, 160, -50, 120, 0)
	s, _ = visible_rows(l)
	testing.expect_value(t, s, Row_Span{0, 2})
	testing.expect_value(t, l.viewport.scroll_y, 0)
	// Zero height and an empty document are empty successes.
	l = must_layout(t, doc, 120, 0, 300, 120, 0)
	ok: bool
	s, ok = visible_rows(l)
	testing.expect(t, ok)
	testing.expect_value(t, s, Row_Span{})
	l = must_layout(t, document(1, 10, {4, 4}), 120, 160, 0, 120, 0)
	s, ok = visible_rows(l)
	testing.expect(t, ok)
	testing.expect_value(t, s, Row_Span{})
	// Partial last row, nonzero start crossing rows: demand maps to absolute pages.
	l = must_layout(t, document(1, 40, {5, 12}), 360, 160, 160, 120, 0) // 3 cols, rows = 3
	rs, _ := visible_rows(l)
	testing.expect_value(t, rs, Row_Span{0, 3})
	pg, pok := visible_pages(l)
	testing.expect(t, pok)
	testing.expect_value(t, pg, Page_Range{5, 12})
	// Stride gaps: with gap 8, dy = 168.
	l = must_layout(t, doc, 120, 100, 168, 120, 8)
	s, _ = visible_rows(l)
	testing.expect_value(t, s, Row_Span{0, 3}) // row 1 visible, overscan both sides
	// Scrolling inside the trailing gap of the last row ("last gutter"): a single
	// row of two pages, gap 8, dy = 168. Row 0's stride cell [0, 168) still
	// intersects the viewport at scroll 164, and the row stays as overscan once
	// the scroll reaches or passes the end of the content.
	tail := must_layout(t, pair_doc(), 300, 400, 164, 120, 8)
	s, _ = visible_rows(tail)
	testing.expect_value(t, s, Row_Span{0, 1})
	pg, pok = visible_pages(tail)
	testing.expect(t, pok)
	testing.expect_value(t, pg, Page_Range{0, 2})
	hid, hok := hit_candidate(tail, Point{60, 2}) // y = 166 in content: the gutter of row 0
	testing.expect(t, hok)
	testing.expect_value(t, hid, u32(0))
	_, hhit := page_hit(tail, 0, 0.75, Point{60, 2})
	testing.expect(t, !hhit, "the trailing gutter is not a page hit")
	_, hok = hit_candidate(tail, Point{60, 5}) // y = 169: past the last row
	testing.expect(t, !hok)
	for scroll in ([?]f64{167, 168, 169, 1000}) {
		tail = must_layout(t, pair_doc(), 300, 400, scroll, 120, 8)
		s, _ = visible_rows(tail)
		testing.expect_value(t, s, Row_Span{0, 1})
		pg, pok = visible_pages(tail)
		testing.expect(t, pok)
		testing.expect_value(t, pg, Page_Range{0, 2})
	}
	// Invalid layouts fail closed.
	forged := l
	forged.metrics.cols += 1
	_, ok = visible_rows(forged)
	testing.expect(t, !ok)
}

@(test)
test_wheel_policy :: proc(t: ^testing.T) {
	// The original named cases.
	testing.expect(t, !wheel_consumes(0, 500, 40), "top_up_bubbles")
	testing.expect(t, wheel_consumes(0, 500, -40), "top_down_consumes")
	testing.expect(t, !wheel_consumes(-500, 500, -40), "bottom_down_bubbles")
	testing.expect(t, wheel_consumes(-200, 500, 40), "middle_up_consumes")
	testing.expect(t, !wheel_consumes(-100, 0, -40), "no_range_bubbles")
	testing.expect(t, !wheel_consumes(-200, 500, 0), "zero_delta_bubbles")
	// Opposite directions in the middle both consume.
	testing.expect(t, wheel_consumes(-200, 500, -40))
	// Finite overscroll keeps strict comparisons.
	testing.expect(t, wheel_consumes(30, 500, -40)) // pulled past the top, scrolling down
	testing.expect(t, !wheel_consumes(30, 500, 40))
	testing.expect(t, !wheel_consumes(-530, 500, -40)) // past the bottom
	testing.expect(t, wheel_consumes(-530, 500, 40))
	testing.expect(t, !wheel_consumes(-500, 500, -1)) // exactly at the bottom
	// Negative or zero maximum, negative zero, nonfinite fields.
	testing.expect(t, !wheel_consumes(-100, -5, -40))
	testing.expect(t, !wheel_consumes(-200, 500, -0.0))
	testing.expect(t, !wheel_consumes(NAN, 500, -40))
	testing.expect(t, !wheel_consumes(-200, NAN, -40))
	testing.expect(t, !wheel_consumes(-200, 500, NAN))
	testing.expect(t, !wheel_consumes(-200, INF, 40))
	testing.expect(t, !wheel_consumes(NEG_INF, 500, 40))
	testing.expect(t, !wheel_consumes(-200, 500, INF))
}
