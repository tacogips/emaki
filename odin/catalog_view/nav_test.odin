#+test
package catalog_view

import "core:testing"
import grid "../page_catalog"

// References below are written from the design and share no code with nav.odin.

ref_focus :: proc(n, i, cols: u64, d: Dir) -> u64 {
	k := u64(1)
	if d == .Up || d == .Down {
		k = cols
	}
	switch d {
	case .Left, .Up:
		return i - k if i >= k else 0
	case .Right, .Down:
		return n - 1 if i + k > n - 1 else i + k
	}
	return 0
}

@(test)
test_window_slot_accepts_exactly_the_span :: proc(t: ^testing.T) {
	span := grid.Page_Range{7, 12}
	for id in u32(0) ..< 20 {
		off, ok := window_slot(span, id, 5)
		want := id >= 7 && id < 12
		testing.expectf(t, ok == want, "id %d ok=%v want %v", id, ok, want)
		if ok {
			testing.expectf(t, off == int(id) - 7, "id %d offset %d", id, off)
		} else {
			testing.expectf(t, off == 0, "rejected id %d leaked offset %d", id, off)
		}
	}
}

@(test)
test_window_slot_rejects_malformed :: proc(t: ^testing.T) {
	_, ok := window_slot({7, 12}, 8, 4)
	testing.expect(t, !ok, "length one short must fail")
	_, ok = window_slot({7, 12}, 8, 6)
	testing.expect(t, !ok, "length one long must fail")
	_, ok = window_slot({7, 12}, 8, -1)
	testing.expect(t, !ok, "negative length must fail")
	_, ok = window_slot({12, 7}, 8, 0)
	testing.expect(t, !ok, "reversed span must fail")
	_, ok = window_slot({7, 7}, 7, 0)
	testing.expect(t, !ok, "empty span must fail")
}

@(test)
test_window_slot_near_u32_max :: proc(t: ^testing.T) {
	max_id := max(u32)
	span := grid.Page_Range{max_id - 3, max_id}
	off, ok := window_slot(span, max_id - 1, 3)
	testing.expect(t, ok && off == 2, "last valid slot of a span ending at u32 max")
	_, ok = window_slot(span, max_id, 3)
	testing.expect(t, !ok, "end is exclusive")
}

@(test)
test_focus_step_matches_reference_over_small_grids :: proc(t: ^testing.T) {
	for start in u32(0) ..< 3 {
		for n in u32(1) ..< 8 {
			doc := grid.document(1, start + n, grid.Page_Range{start, start + n})
			for cols in u32(1) ..< 5 {
				for i in u32(0) ..< n {
					for d in Dir {
						got, ok := focus_step(doc, cols, start + i, d)
						want := ref_focus(u64(n), u64(i), u64(cols), d)
						testing.expectf(t, ok && u64(got) == u64(start) + want, "start %d n %d cols %d i %d %v: got %d ok %v want %d", start, n, cols, i, d, got, ok, want)
					}
				}
			}
		}
	}
}

@(test)
test_focus_step_rejections :: proc(t: ^testing.T) {
	doc := grid.document(1, 12, grid.Page_Range{7, 12})
	_, ok := focus_step(doc, 0, 8, .Down)
	testing.expect(t, !ok, "zero columns")
	_, ok = focus_step(doc, 2, 6, .Down)
	testing.expect(t, !ok, "focus before the range")
	_, ok = focus_step(doc, 2, 12, .Down)
	testing.expect(t, !ok, "focus at the exclusive end")
	empty := grid.document(1, 12, grid.Page_Range{9, 9})
	_, ok = focus_step(empty, 2, 9, .Right)
	testing.expect(t, !ok, "empty range")
}

@(test)
test_focus_step_u32_extremes_do_not_wrap :: proc(t: ^testing.T) {
	m := max(u32)
	doc := grid.document(1, m, grid.Page_Range{m - 5, m})
	got, ok := focus_step(doc, m, m - 2, .Down)
	testing.expect(t, ok && got == m - 1, "down with huge columns saturates at the last page")
	got, ok = focus_step(doc, m, m - 2, .Up)
	testing.expect(t, ok && got == m - 5, "up with huge columns saturates at the first page")
	got, ok = focus_step(doc, 1, m - 1, .Right)
	testing.expect(t, ok && got == m - 1, "right at the last page is stable")
}

@(test)
test_nearest_offset_example_from_the_design :: proc(t: ^testing.T) {
	// card 120, width 248, height 200, range [7, 12): stride 168, M = 304.
	d, h, M := f64(168), f64(200), f64(304)
	testing.expect_value(t, nearest_offset(0, 1, d, h, M), 136)
	testing.expect_value(t, nearest_offset(136, 2, d, h, M), 304)
	testing.expect_value(t, nearest_offset(304, 1, d, h, M), 168)
	testing.expect_value(t, nearest_offset(0, 0, d, h, M), 0)
}

// Fractional viewport bounds must not be rounded to device pixels before
// calculating the nearest legal scroll. These values use exactly representable
// binary fractions so the expected values are independent of decimal parsing.
@(test)
test_nearest_offset_fractional_viewport :: proc(t: ^testing.T) {
	d, h, limit := f64(168.5), f64(200.25), f64(305.25)
	testing.expect_value(t, nearest_offset(0, 1, d, h, limit), 136.75)
	testing.expect_value(t, nearest_offset(136.75, 2, d, h, limit), 305.25)
	testing.expect_value(t, nearest_offset(305.25, 1, d, h, limit), 168.5)
	// With a viewport taller than the document, zero is the only legal offset.
	testing.expect_value(t, nearest_offset(12.5, 1, d, 600.25, 0), 0)
}

@(test)
test_nearest_offset_projection_properties :: proc(t: ^testing.T) {
	d, M := f64(168), f64(400)
	for h in ([]f64{50, 168, 200, 600}) {
		for row in u64(0) ..< 3 {
			for s := f64(-10); s <= 410; s += 17 {
				r := nearest_offset(s, row, d, h, M)
				testing.expectf(t, r >= 0 && r <= M, "legal: s %v row %d h %v -> %v", s, row, h, r)
				again := nearest_offset(r, row, d, h, M)
				testing.expectf(t, again == r, "idempotent: s %v row %d h %v -> %v -> %v", s, row, h, r, again)
			}
		}
	}
	// An oversized row keeps a viewport already inside it.
	testing.expect_value(t, nearest_offset(10, 0, 168, 100, 400), 10)
}

@(test)
test_nearest_offset_maximum_row_does_not_wrap :: proc(t: ^testing.T) {
	// The view uses u32 page indices, but the public query accepts a u64 row.
	// Adding one in integer arithmetic would wrap or trap at this boundary.
	r := nearest_offset(0, max(u64), 1, 1, f64(max(u64)))
	testing.expect(t, r > 0, "maximum row must not wrap to the first row")
}

// Enumerate legal integer offsets independently of the projection formula.  For
// each starting offset, reveal must choose the closest maximally visible row.
@(test)
test_nearest_offset_matches_exhaustive_row_overlap :: proc(t: ^testing.T) {
	for stride in 1 ..= 5 {
		for rows in 1 ..= 4 {
			for height in 1 ..= 8 {
				limit := max(0, rows * stride - height)
				for row in 0 ..< rows {
					for start in 0 ..= limit {
						best_overlap, best_distance, best_offset := -1, limit + 1, -1
						for candidate in 0 ..= limit {
							overlap := max(0, min((row + 1) * stride, candidate + height) - max(row * stride, candidate))
							distance := max(candidate - start, start - candidate)
							if overlap > best_overlap || (overlap == best_overlap && distance < best_distance) {
								best_overlap, best_distance, best_offset = overlap, distance, candidate
							}
						}
						got := nearest_offset(f64(start), u64(row), f64(stride), f64(height), f64(limit))
						testing.expectf(t, got == f64(best_offset), "stride %d rows %d height %d row %d start %d: got %v want %d", stride, rows, height, row, start, got, best_offset)
					}
				}
			}
		}
	}
}

@(test)
test_row_of :: proc(t: ^testing.T) {
	doc := grid.document(1, 12, grid.Page_Range{7, 12})
	row, ok := row_of(doc, 2, 11)
	testing.expect(t, ok && row == 2, "page 11 is local 4: row 2 of two columns")
	_, ok = row_of(doc, 0, 11)
	testing.expect(t, !ok, "zero columns")
	_, ok = row_of(doc, 2, 6)
	testing.expect(t, !ok, "outside the range")
}
