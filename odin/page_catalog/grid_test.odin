#+test
package page_catalog

import "core:math"
import "core:testing"
import "../page"

// ---- Original named Rust cases (ordinary parity) ---------------------------

@(test)
test_grid_hit_and_fit :: proc(t: ^testing.T) {
	m, ok := grid_metrics(1000, 120, 8)
	testing.expect(t, ok)
	testing.expect_value(t, m.cols, u32(7))
	eight := document(1, 8, {0, 8})
	l := must_layout(t, eight, 1000, 600, 0, 120, 8)
	a8 := [8]f64{0.75, 0.75, 0.75, 0.75, 0.75, 0.75, 0.75, 0.75}
	_, hok := catalog_hit(l, a8[:], Point{124, 80})
	testing.expect(t, !hok, "(124,80) misses with eight 0.75 aspects")
	one := document(1, 1, {0, 1})
	l1 := must_layout(t, one, 1000, 600, 0, 120, 8)
	h, hok1 := catalog_hit(l1, []f64{0.75}, Point{60, 80})
	testing.expect(t, hok1)
	testing.expect_value(t, h.page, u32(0))
	testing.expect_value(t, h.local, Point{0.5, 0.5})
	_, hok = catalog_hit(l1, []f64{1.0}, Point{60, 5})
	testing.expect(t, !hok, "(60,5) misses a square page")
	f, fok := fit_page(120, 160, 2)
	testing.expect(t, fok)
	testing.expect_value(t, f, Rect{0, 50, 120, 110})
}

@(test)
test_browse_and_select_routing :: proc(t: ^testing.T) {
	l := pair_layout(t)
	storage: [8]page.Norm_Pt
	g: Gesture
	testing.expect(t, gesture_init(&g, .Browse, pair_doc(), storage[:]))
	o := on_down(&g, l, PAIR_ASPECTS[:], Point{60, 80})
	expect_outcome(t, o, .None, 1, .None)
	o = on_up(&g, 1, Point{60, 80}, 1)
	expect_outcome(t, o, .Activate, 1, .None)
	testing.expect_value(t, o.page, u32(0))
	o = on_key_enter(&g, pair_doc(), 1)
	expect_outcome(t, o, .Activate, 0, .None)
	testing.expect_value(t, o.page, u32(1))
	expect_outcome(t, set_mode(&g, .Select), .None, 0, .None)
	o = on_down(&g, l, PAIR_ASPECTS[:], Point{60, 80})
	expect_outcome(t, o, .None, 2, .None)
	expect_outcome(t, on_move(&g, 2, Point{180, 80}), .None, 0, .None)
	o = on_up(&g, 2, Point{180, 80}, 1)
	expect_outcome(t, o, .Lasso_Done, 2, .None)
	testing.expect_value(t, o.page, u32(0))
	expect_points(t, o.points, []page.Norm_Pt{{5000, 5000}, {10000, 5000}, {10000, 5000}})
	expect_outcome(t, on_key_enter(&g, pair_doc(), 0), .None, 0, .None)
	expect_outcome(t, on_down(&g, l, PAIR_ASPECTS[:], Point{60, 80}), .None, 3, .None)
	expect_outcome(t, on_escape(&g), .Cancelled, 3, .Escape)
	expect_outcome(t, on_up(&g, 3, Point{60, 80}, 1), .None, 0, .None)
}

@(test)
test_catalog_rows_and_normalization :: proc(t: ^testing.T) {
	p0, ok := to_norm(Point{0, 0})
	testing.expect(t, ok)
	testing.expect_value(t, p0, page.Norm_Pt{0, 0})
	p1, _ := to_norm(Point{1, 1})
	testing.expect_value(t, p1, page.Norm_Pt{10000, 10000})
	m, _ := grid_metrics(300, 50, 0)
	testing.expect_value(t, m.card, 120)
	// visible_rows cases live in range_test.odin (test_visible_rows_geometry).
}

// ---- Metrics, fit, clamps ---------------------------------------------------

@(test)
test_metrics_clamps_and_guards :: proc(t: ^testing.T) {
	m, ok := grid_metrics(1000, 500, 0)
	testing.expect(t, ok)
	testing.expect_value(t, m.card, 360)
	testing.expect_value(t, m.cell_h, 480)
	testing.expect_value(t, m.cols, u32(2))
	m, ok = grid_metrics(1000, 120, -5)
	testing.expect(t, ok)
	testing.expect_value(t, m.gap, 0)
	testing.expect_value(t, m.cols, u32(8))
	m, ok = grid_metrics(50, 120, 0) // narrower than a card: one column
	testing.expect(t, ok)
	testing.expect_value(t, m.cols, u32(1))
	// Intentional correction: Rust forced one column for width <= 0.
	_, ok = grid_metrics(0, 120, 0)
	testing.expect(t, !ok)
	_, ok = grid_metrics(-3, 120, 0)
	testing.expect(t, !ok)
	// Nonfinite per field.
	_, ok = grid_metrics(NAN, 120, 0)
	testing.expect(t, !ok)
	_, ok = grid_metrics(INF, 120, 0)
	testing.expect(t, !ok)
	_, ok = grid_metrics(100, NAN, 0)
	testing.expect(t, !ok)
	_, ok = grid_metrics(100, INF, 0)
	testing.expect(t, !ok)
	_, ok = grid_metrics(100, 120, NAN)
	testing.expect(t, !ok)
	_, ok = grid_metrics(100, 120, INF)
	testing.expect(t, !ok)
	// Extent guards: width beyond 2^52 and a gap that overflows the stride.
	_, ok = grid_metrics(EXTENT_MAX * 2, 120, 0)
	testing.expect(t, !ok)
	_, ok = grid_metrics(1000, 120, EXTENT_MAX)
	testing.expect(t, !ok)
	_, ok = grid_metrics(1000, 120, 1e300)
	testing.expect(t, !ok)
	// Column count must stay below 2^32.
	_, ok = grid_metrics(EXTENT_MAX, 120, 0)
	testing.expect(t, !ok, "2^52/120 columns is at least 2^32")
	m, ok = grid_metrics(4.0e11, 120, 0) // 3.3e9 columns: just under 2^32
	testing.expect(t, ok)
	// Subpixel positive gap rounds away without breaking validity.
	m, ok = grid_metrics(1000, 120, 1e-9)
	testing.expect(t, ok)
	// Signed-zero gap canonicalizes.
	m, ok = grid_metrics(1000, 120, math.copy_sign(f64(0), -1))
	testing.expect(t, ok)
	testing.expect_value(t, transmute(u64)m.gap, u64(0))
}

@(test)
test_fit_page :: proc(t: ^testing.T) {
	r, ok := fit_page(120, 160, 0.5) // tall: fit by height
	testing.expect(t, ok)
	testing.expect_value(t, r, Rect{20, 0, 100, 160})
	r, ok = fit_page(120, 160, 2) // wide: fit by width
	testing.expect(t, ok)
	testing.expect_value(t, r, Rect{0, 50, 120, 110})
	r, ok = fit_page(120, 160, 0.75) // exact cell ratio fills both axes
	testing.expect(t, ok)
	testing.expect_value(t, r, Rect{0, 0, 120, 160})
	for bad in ([?][3]f64{{0, 160, 1}, {120, 0, 1}, {-1, 160, 1}, {120, 160, 0}, {120, 160, -1}, {NAN, 160, 1}, {120, NAN, 1}, {120, 160, NAN}, {120, 160, INF}, {INF, 160, 1}, {120, INF, 1}}) {
		_, bok := fit_page(bad[0], bad[1], bad[2])
		testing.expectf(t, !bok, "fit_page%v must fail", bad)
	}
	// Extreme aspects are local successes when the fitted size stays positive.
	r, ok = fit_page(120, 160, 1e16)
	testing.expect(t, ok)
	testing.expect(t, r.top < r.bottom)
	// Dimension collapses to zero are rejected.
	_, ok = fit_page(120, 160, next_up(0) * 2000) // subnormal aspect
	testing.expect(t, !ok)
}

// ---- Layout validity and forged records ------------------------------------

@(test)
test_layout_guards :: proc(t: ^testing.T) {
	d := document(1, 10, {0, 10})
	_, ok := layout(d, Viewport{120, -1, 0}, 120, 0, 1)
	testing.expect(t, !ok)
	for vp in ([?]Viewport{{NAN, 100, 0}, {120, NAN, 0}, {120, 100, NAN}, {120, INF, 0}, {120, 100, INF}, {120, 100, NEG_INF}, {0, 100, 0}, {120, EXTENT_MAX, 1}}) {
		_, vok := layout(d, vp, 120, 0, 1)
		testing.expectf(t, !vok, "layout%v must fail", vp)
	}
	_, ok = layout(Document{1, 10, {6, 5}}, Viewport{120, 100, 0}, 120, 0, 1)
	testing.expect(t, !ok)
	// rows * dy beyond the extent: huge stride with many rows.
	big := document(1, max(u32), {0, max(u32)})
	_, ok = layout(big, Viewport{120, 100, 0}, 120, 1e7, 1)
	testing.expect(t, !ok)
	// Frame and revision accept the full u64 range.
	l, lok := layout(document(max(u64), 10, {0, 10}), Viewport{120, 100, 0}, 120, 0, max(u64))
	testing.expect(t, lok)
	testing.expect_value(t, l.frame, max(u64))
	testing.expect(t, layout_valid(l))
	// Forged records fail every query.
	l2 := must_layout(t, d, 120, 160, 0, 120, 0)
	f1 := l2
	f1.metrics.cols = 2
	f2 := l2
	f2.viewport.scroll_y = -1
	f3 := l2
	f3.doc.pages.end = 11
	f4 := l2
	f4.metrics.card = 100
	for f in ([?]Layout{f1, f2, f3, f4}) {
		_, rok := page_rect(f, 0, 0.75)
		testing.expect(t, !rok)
		_, cok := hit_candidate(f, Point{10, 10})
		testing.expect(t, !cok)
		_, vok := visible_rows(f)
		testing.expect(t, !vok)
		_, hok := page_hit(f, 0, 0.75, Point{10, 10})
		testing.expect(t, !hok)
		_, aok := catalog_hit(f, []f64{0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, Point{10, 10})
		testing.expect(t, !aok)
	}
}

// ---- Candidate, rectangle and hit ------------------------------------------

@(test)
test_hit_regions :: proc(t: ^testing.T) {
	l := pair_layout(t)
	// Page 0, page 1, gutter between and the dead strip right of the grid.
	id, ok := hit_candidate(l, Point{60, 80})
	testing.expect(t, ok)
	testing.expect_value(t, id, u32(0))
	id, ok = hit_candidate(l, Point{130, 10})
	testing.expect(t, ok)
	testing.expect_value(t, id, u32(1))
	id, ok = hit_candidate(l, Point{124, 80}) // gutter belongs to the stride of page 0
	testing.expect(t, ok)
	testing.expect_value(t, id, u32(0))
	_, ok = hit_candidate(l, Point{260, 80}) // right of the last column
	testing.expect(t, !ok)
	_, ok = hit_candidate(l, Point{60, 200}) // below the only row
	testing.expect(t, !ok)
	// Viewport bounds: [0,width) x [0,height).
	for bad in ([?]Point{{-0.001, 10}, {10, -0.001}, {300, 10}, {10, 400}, {NAN, 10}, {10, NAN}, {INF, 10}, {10, NEG_INF}}) {
		_, bok := hit_candidate(l, bad)
		testing.expectf(t, !bok, "%v must miss", bad)
	}
	// Closed fitted edges: the far edge itself hits, the next value does not.
	_, ok = page_hit(l, 0, 0.75, Point{120, 160})
	testing.expect(t, ok)
	_, ok = page_hit(l, 0, 0.75, Point{next_up(120), 80})
	testing.expect(t, !ok)
	h, hok := page_hit(l, 0, 0.75, Point{0, 0})
	testing.expect(t, hok)
	testing.expect_value(t, h.local, Point{0, 0})
	h, hok = page_hit(l, 0, 0.75, Point{120, 160})
	testing.expect(t, hok)
	testing.expect_value(t, h.local, Point{1, 1})
	// A neighbouring supplied ID or a bad aspect misses; other pages unaffected.
	_, ok = page_hit(l, 1, 0.75, Point{60, 80})
	testing.expect(t, !ok)
	for aspect in ([?]f64{0, -1, NAN, INF, NEG_INF}) {
		_, bok := page_hit(l, 0, aspect, Point{60, 80})
		testing.expect(t, !bok)
	}
	_, ok = page_hit(l, 1, 0.75, Point{130, 80})
	testing.expect(t, ok)
	// Letterbox: wide page 2.0 leaves 50 px above and below.
	_, ok = page_hit(l, 0, 2, Point{60, 40})
	testing.expect(t, !ok)
	_, ok = page_hit(l, 0, 2, Point{60, 50})
	testing.expect(t, ok)
	_, ok = page_hit(l, 0, 2, Point{60, 110})
	testing.expect(t, ok)
	_, ok = page_hit(l, 0, 2, Point{60, 111})
	testing.expect(t, !ok)
	// Slice wrapper: wrong length, other lengths.
	_, ok = catalog_hit(l, []f64{0.75}, Point{60, 80})
	testing.expect(t, !ok)
	_, ok = catalog_hit(l, []f64{0.75, 0.75, 0.75}, Point{60, 80})
	testing.expect(t, !ok)
	_, ok = catalog_hit(l, nil, Point{60, 80})
	testing.expect(t, !ok)
}

@(test)
test_partial_row_and_nonzero_start :: proc(t: ^testing.T) {
	// Pages 100..104 (n = 4), two columns: the last row is full; use 5 pages for a hole.
	d := document(1, 200, {100, 105})
	l := must_layout(t, d, 248, 600, 0, 120, 8) // cols = 2, rows = 3
	testing.expect_value(t, l.metrics.cols, u32(2))
	id, ok := hit_candidate(l, Point{10, 10})
	testing.expect(t, ok)
	testing.expect_value(t, id, u32(100))
	id, ok = hit_candidate(l, Point{130, 170}) // row 1, col 1
	testing.expect(t, ok)
	testing.expect_value(t, id, u32(103))
	id, ok = hit_candidate(l, Point{10, 340}) // row 2, col 0 = last page
	testing.expect(t, ok)
	testing.expect_value(t, id, u32(104))
	_, ok = hit_candidate(l, Point{130, 340}) // hole in the partial row
	testing.expect(t, !ok)
	_, ok = page_rect(l, 99, 0.75) // outside the range
	testing.expect(t, !ok)
	_, ok = page_rect(l, 105, 0.75)
	testing.expect(t, !ok)
	r, rok := page_rect(l, 104, 0.75)
	testing.expect(t, rok)
	testing.expect_value(t, r, Rect{0, 336, 120, 496})
	// Lazy and slice forms agree on a large start.
	m := max(u32)
	big := document(5, m, {m - 20, m})
	lb := must_layout(t, big, 248, 400, 0, 120, 8)
	asp: [20]f64
	for i in 0 ..< 20 {
		asp[i] = 0.75
	}
	for y := f64(0); y < 400; y += 37 {
		for x := f64(0); x < 248; x += 29 {
			p := Point{x, y}
			h1, ok1 := catalog_hit(lb, asp[:], p)
			c, cok := hit_candidate(lb, p)
			h2: Hit
			ok2 := false
			if cok {
				h2, ok2 = page_hit(lb, c, 0.75, p)
			}
			testing.expect_value(t, ok1, ok2)
			testing.expect_value(t, h1, h2)
		}
	}
}

@(test)
test_seam_and_fractional_scroll :: proc(t: ^testing.T) {
	// card 121, gap 0, scroll 1000.3, one column: row 6 bottom == row 7 top == Y(7).
	d := document(1, 20, {0, 20})
	l := must_layout(t, d, 121, 200, 1000.3, 121, 0)
	dy := l.metrics.cell_h
	y7 := f64(7) * dy - l.viewport.scroll_y
	r6, ok6 := page_rect(l, 6, 0.75)
	r7, ok7 := page_rect(l, 7, 0.75)
	testing.expect(t, ok6 && ok7)
	testing.expect_value(t, r6.bottom, y7)
	testing.expect_value(t, r7.top, y7)
	for tc in ([?]struct {
			y:    f64,
			page: u32,
		}{{next_down(y7), 6}, {y7, 7}, {next_up(y7), 7}}) {
		id, ok := hit_candidate(l, Point{60, tc.y})
		testing.expect(t, ok)
		testing.expect_value(t, id, tc.page)
		h, hok := page_hit(l, tc.page, 0.75, Point{60, tc.y})
		testing.expect(t, hok)
		testing.expect_value(t, h.page, tc.page)
	}
	// Adjacent columns with a fractional card width.
	dc := document(1, 12, {0, 12})
	lc := must_layout(t, dc, 121.5 * 3, 200, 0, 121.5, 0)
	testing.expect_value(t, lc.metrics.cols, u32(3))
	x1 := f64(1) * lc.metrics.card
	for tc in ([?]struct {
			x:    f64,
			page: u32,
		}{{next_down(x1), 0}, {x1, 1}, {next_up(x1), 1}}) {
		id, ok := hit_candidate(lc, Point{tc.x, 50})
		testing.expect(t, ok)
		testing.expect_value(t, id, tc.page)
	}
	// Last visible seam of a one-column document with 2^32-1 pages.
	m := max(u32)
	huge := document(1, m, {0, m})
	s := f64(m - 2) * 160 + 40.5
	lh := must_layout(t, huge, 120, 300, s, 120, 0)
	yseam := f64(m - 1) * 160 - s
	id, ok := hit_candidate(lh, Point{60, next_down(yseam)})
	testing.expect(t, ok)
	testing.expect_value(t, id, m - 2)
	id, ok = hit_candidate(lh, Point{60, yseam})
	testing.expect(t, ok)
	testing.expect_value(t, id, m - 1)
	// Positive gaps big enough to reach the 2^52 extent within the row count.
	gd := document(1, 1000, {0, 1000})
	_, glok := layout(gd, Viewport{120, 300, 0}, 120, 5.0e12, 1) // rows * dy = 5e15 > 2^52
	testing.expect(t, !glok)
	_, glok = layout(gd, Viewport{120, 300, 0}, 120, next_up(EXTENT_MAX / 1000), 1) // dy*1000 just over 2^52
	testing.expect(t, !glok)
}

// A valid layout whose offsets genuinely reach 2^52 (rows * dy = 4.4e15, about
// 98% of the extent). All translated origins are exact integers here, so the
// results are stated exactly and checked on every query that shares them.
@(test)
test_offsets_near_extent :: proc(t: ^testing.T) {
	gd := document(1, 1000, {0, 1000})
	gap := f64(4.4e12)
	dy := 160 + gap
	testing.expect(t, 1000 * dy < EXTENT_MAX && 1000 * dy > 0.97 * EXTENT_MAX, "rows * dy is near 2^52")
	// Scrolled so that the last row (999) starts at the viewport top.
	s := 999 * dy
	l := must_layout(t, gd, 120, 300, s, 120, gap)
	testing.expect_value(t, l.metrics.cols, u32(1))
	rs, ok := visible_rows(l)
	testing.expect(t, ok)
	testing.expect_value(t, rs, Row_Span{998, 1000})
	pg, pok := visible_pages(l)
	testing.expect(t, pok)
	testing.expect_value(t, pg, Page_Range{998, 1000})
	r, rok := page_rect(l, 999, 0.75)
	testing.expect(t, rok)
	testing.expect_value(t, r, Rect{0, 0, 120, 160})
	// The previous row is entirely above the viewport and keeps exact edges.
	r98, r98ok := page_rect(l, 998, 0.75)
	testing.expect(t, r98ok)
	testing.expect_value(t, r98, Rect{0, -dy, 120, 160 - dy})
	// Hits: inside the page, in its trailing gap, and one pixel from the end.
	id, cok := hit_candidate(l, Point{60, 80})
	testing.expect(t, cok)
	testing.expect_value(t, id, u32(999))
	h, hok := page_hit(l, 999, 0.75, Point{60, 80})
	testing.expect(t, hok)
	testing.expect_value(t, h.local, Point{0.5, 0.5})
	testing.expect_value(t, h.rect, r)
	id, cok = hit_candidate(l, Point{60, 200}) // gutter owned by the cell, not a page hit
	testing.expect(t, cok)
	testing.expect_value(t, id, u32(999))
	_, hok = page_hit(l, 999, 0.75, Point{60, 200})
	testing.expect(t, !hok)
	_, hok = page_hit(l, 998, 0.75, Point{60, 80}) // another page than the candidate
	testing.expect(t, !hok)
	// Middle of the document: row 500 at the top minus 30 pixels.
	s = 500 * dy + 30
	l = must_layout(t, gd, 120, 300, s, 120, gap)
	rs, ok = visible_rows(l)
	testing.expect(t, ok)
	testing.expect_value(t, rs, Row_Span{499, 502})
	id, cok = hit_candidate(l, Point{60, 10})
	testing.expect(t, cok)
	testing.expect_value(t, id, u32(500))
	_, hok = page_hit(l, 500, 0.75, Point{60, 10}) // row 500's page ends at 160 - 30
	testing.expect(t, hok)
	// The largest legal scroll: viewport ends exactly at the extent, below all rows.
	s = EXTENT_MAX - 300
	l = must_layout(t, gd, 120, 300, s, 120, gap)
	rs, ok = visible_rows(l)
	testing.expect(t, ok)
	testing.expect_value(t, rs, Row_Span{999, 1000})
	_, cok = hit_candidate(l, Point{60, 10})
	testing.expect(t, !cok, "everything is above the viewport")
	_, ok = layout(gd, Viewport{120, 301, s}, 120, gap, 1)
	testing.expect(t, !ok, "scroll + height beyond 2^52 is rejected")
}

// Logical layout and hit coordinates under fractional device scale: input is
// divided once, paint edges are multiplied once, and both agree with the
// layout (no second rounding path).
@(test)
test_fractional_scale_layout_and_hits :: proc(t: ^testing.T) {
	for scale in ([?]f64{1.25, 1.5}) {
		w, h := 450.0 / scale, 600.0 / scale // device 450 x 600 -> logical 360 x 480 (1.25) / 300 x 400 (1.5)
		d := document(1, 12, {0, 12})
		l := must_layout(t, d, w, h, 37.5, 120, 8)
		cols := int(l.metrics.cols)
		testing.expect(t, cols >= 2)
		for idx in 0 ..< 12 {
			id := u32(idx)
			r, rok := page_rect(l, id, 0.75)
			testing.expect(t, rok)
			// Round-trip each edge through device space; hit-test the centre.
			dev := Rect{r.left * scale, r.top * scale, r.right * scale, r.bottom * scale}
			c := Point{(dev.left + dev.right) / 2 / scale, (dev.top + dev.bottom) / 2 / scale}
			if c.x >= 0 && c.x < w && c.y >= 0 && c.y < h {
				got, hok := page_hit(l, id, 0.75, c)
				testing.expect(t, hok)
				testing.expect_value(t, got.page, id)
				testing.expect(t, got.local.x > 0.45 && got.local.x < 0.55)
				testing.expect(t, got.local.y > 0.45 && got.local.y < 0.55)
				cand, cok := hit_candidate(l, c)
				testing.expect(t, cok)
				testing.expect_value(t, cand, id)
			}
			// Edge-by-edge: the first device pixel left of the cell is not this page.
			if r.left > 0 && r.top >= 0 && r.top < h {
				outside := Point{(r.left * scale - 1) / scale, r.top}
				_, ohit := page_hit(l, id, 0.75, outside)
				testing.expect(t, !ohit, "one device pixel left of the page is a miss")
			}
		}
	}
}

@(test)
test_device_scale_round_trips :: proc(t: ^testing.T) {
	l := pair_layout(t)
	for scale in ([?]f64{1.25, 1.5}) {
		for pt in ([?]Point{{60, 80}, {130, 20}, {0, 0}, {120, 160}}) {
			dev := Point{pt.x * scale, pt.y * scale}
			back := Point{dev.x / scale, dev.y / scale}
			testing.expect_value(t, back, pt)
			c1, ok1 := hit_candidate(l, pt)
			c2, ok2 := hit_candidate(l, back)
			testing.expect_value(t, ok1, ok2)
			testing.expect_value(t, c1, c2)
		}
	}
}

@(test)
test_aspect_collapse_after_translation :: proc(t: ^testing.T) {
	d := document(1, 10, {0, 10})
	l := must_layout(t, d, 120, 160, 1e12, 120, 0)
	f, fok := fit_page(120, 160, 1e16)
	testing.expect(t, fok, "local fit is positive")
	testing.expect(t, f.top < f.bottom)
	_, ok := page_rect(l, 0, 1e16)
	testing.expect(t, !ok, "translation collapses the vertical edges")
	// Horizontal collapse: the last column of a very wide single row.
	cols := u32(1_000_000_000)
	wd := document(1, cols, {0, cols})
	lw := must_layout(t, wd, f64(cols) * 120, 160, 0, 120, 0)
	testing.expect_value(t, lw.metrics.cols, cols)
	last := cols - 1
	_, ok = page_rect(lw, last, 1e-16)
	testing.expect(t, !ok)
	_, ok = page_rect(lw, 0, 1e-16)
	testing.expect(t, ok, "near the origin the thin page is still representable")
	// No invalid capture can be created from the collapsed page.
	g: Gesture
	storage: [4]page.Norm_Pt
	testing.expect(t, gesture_init(&g, .Select, wd, storage[:]))
	o := on_down_aspect(&g, lw, Point{f64(last) * 120 + 60, 80}, 1e-16)
	expect_outcome(t, o, .None, 0, .None)
	st, _ := gesture_state(&g)
	testing.expect(t, !st.active)
	testing.expect_value(t, st.last_serial, u64(0))
}

@(test)
test_two_pow_32_pages :: proc(t: ^testing.T) {
	m := max(u32)
	d := document(1, m, {0, m})
	scroll := f64(m - 1) * 160
	l := must_layout(t, d, 120, 160, scroll, 120, 0)
	p := Point{60, 80}
	id, ok := hit_candidate(l, p)
	testing.expect(t, ok)
	testing.expect_value(t, id, m - 1)
	h, hok := page_hit(l, m - 1, 0.75, p)
	testing.expect(t, hok)
	testing.expect_value(t, h.local, Point{0.5, 0.5})
	_, hok = page_hit(l, m - 2, 0.75, p)
	testing.expect(t, !hok, "neighbouring supplied ID is rejected")
	_, hok = page_hit(l, 0, 0.75, p)
	testing.expect(t, !hok)
	s, sok := visible_rows(l)
	testing.expect(t, sok)
	testing.expect_value(t, s, Row_Span{m - 2, m})
	// Lazy gesture path with no aspect array.
	g: Gesture
	storage: [4]page.Norm_Pt
	testing.expect(t, gesture_init(&g, .Browse, d, storage[:]))
	o := on_down_aspect(&g, l, p, 0.75)
	expect_outcome(t, o, .None, 1, .None)
	o = on_up(&g, 1, p, l.frame)
	expect_outcome(t, o, .Activate, 1, .None)
	testing.expect_value(t, o.page, m - 1)
	// Replace a press via a lazy miss: aspect 0 is unusable.
	expect_outcome(t, on_down_aspect(&g, l, p, 0.75), .None, 2, .None)
	expect_outcome(t, on_down_aspect(&g, l, p, 0), .None, 0, .None)
	expect_outcome(t, on_up(&g, 2, p, l.frame), .None, 0, .None)
	st, _ := gesture_state(&g)
	testing.expect(t, !st.active)
}

// ---- Normalization ----------------------------------------------------------

@(test)
test_to_norm_dyadic_table :: proc(t: ^testing.T) {
	ks: [dynamic]int
	defer delete(ks)
	append(&ks, -1024, -1)
	for k in 0 ..= 1024 {
		append(&ks, k)
	}
	append(&ks, 1025, 2048)
	saw_lo, saw_in, saw_hi := false, false, false
	for k in ks {
		x := f64(k) / 1024
		y := 1 - x // exactly (1024 - k) / 1024
		p, ok := to_norm(Point{x, y})
		testing.expect(t, ok)
		testing.expect_value(t, p.x, ref_norm(k))
		testing.expect_value(t, p.y, ref_norm(1024 - k))
		if k < 0 {
			saw_lo = true
		} else if k > 1024 {
			saw_hi = true
		} else {
			saw_in = true
		}
	}
	testing.expect(t, saw_lo && saw_in && saw_hi)
}

@(test)
test_to_norm_float_rounding :: proc(t: ^testing.T) {
	// Independently tabulated binary32 results (value, expected).
	f32_below_one := f64(1) - math.pow(f64(2), f64(-24)) // exactly 0.99999994 (a binary32)
	Case :: struct {
		v:    f64,
		want: u16,
	}
	cases := [?]Case {
		{0, 0},
		{math.copy_sign(f64(0), -1), 0},
		{next_up(0), 0}, // smallest subnormal
		{1e-300, 0},
		{-1e-300, 0},
		{0.5, 5000},
		{0.25, 2500},
		{0.9999, 9999},
		{1, 10000},
		{next_up(1), 10000},
		{next_down(1), 10000}, // rounds to 1.0f
		{f32_below_one, 9999},
		{1e300, 10000},
		{-1e300, 0},
		{0.0001, 1},
	}
	for c in cases {
		p, ok := to_norm(Point{c.v, c.v})
		testing.expect(t, ok)
		testing.expectf(t, p.x == c.want && p.y == c.want, "to_norm(%v) = %v, want %v", c.v, p, c.want)
	}
	// Nonfinite rejection on either axis (intentional correction).
	for bad in ([?]Point{{NAN, 0.5}, {0.5, NAN}, {INF, 0.5}, {0.5, NEG_INF}}) {
		_, ok := to_norm(bad)
		testing.expect(t, !ok)
	}
}
