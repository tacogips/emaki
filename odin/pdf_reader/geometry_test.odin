#+test
#+build darwin
package pdf_reader

// Pure geometry: Rust helper parity, range normalization, slot heights and visible ranges
// against the real heightmap.

import "core:testing"
import hm "../heightmap"
import page "../page"
import vp "../pdf_viewport"

@(private = "file")
four_slots :: proc(m: ^hm.Heightmap, height: f32) {
	hm.init(m, height)
	hm.set_line_count(m, 4)
}

@(test)
test_rust_helper_parity :: proc(t: ^testing.T) {
	m: hm.Heightmap
	four_slots(&m, 100)
	defer hm.destroy(&m)
	f, e := visible_pages(&m, 0, 100)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{0, 1})
	f, e = visible_pages(&m, 150, 100)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{1, 3})
	f, e = visible_pages(&m, 350, 100)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{3, 4})
	hm.set_line_height(&m, 200)
	f, e = visible_pages(&m, 200, 100)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{1, 2})

	testing.expect_value(t, vp.clamp_zoom(10), u32(25))
	testing.expect_value(t, vp.clamp_zoom(999), u32(400))
	testing.expect_value(t, vp.page_lod_width(3000, 2), u32(4096))
	poly := drag_rect_polygon(page.Norm_Pt{8, 9}, page.Norm_Pt{2, 3})
	testing.expect_value(t, poly, [4]page.Norm_Pt{{2, 3}, {8, 3}, {8, 9}, {2, 9}})
	rev := drag_rect_polygon(page.Norm_Pt{2, 3}, page.Norm_Pt{8, 9})
	testing.expect_value(t, rev, poly)
	px := page.norm_rect_to_px(page.Norm_Rect{1, 1, 2, 2}, 120, 120)
	testing.expect_value(t, px, page.Px_Rect{0, 0, 1, 1})
}

@(test)
test_visible_boundaries :: proc(t: ^testing.T) {
	m: hm.Heightmap
	four_slots(&m, 100)
	defer hm.destroy(&m)
	// Empty map or nonpositive height.
	f, e := visible_pages(&m, 0, 0)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{0, 0})
	f, e = visible_pages(&m, 0, -5)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{0, 0})
	// Rust treats a NaN end as extending to the end of the document.
	f, e = visible_pages(&m, 100, transmute(f32)u32(0x7fc00000))
	testing.expect_value(t, [2]u32{f, e}, [2]u32{1, 4})
	// Exact boundary: the next slot is excluded.
	f, e = visible_pages(&m, 100, 100)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{1, 2})
	// Adjacent floats around 100 move the window across the boundary.
	below := transmute(f32)(transmute(u32)f32(100) - 1)
	above := transmute(f32)(transmute(u32)f32(100) + 1)
	f, e = visible_pages(&m, below, 1)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{0, 2})
	f, e = visible_pages(&m, above, 1)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{1, 2})
	// The window end is exact when scroll is zero: the slot at 100 is excluded at 100 and
	// below, included one float above.
	f, e = visible_pages(&m, 0, below)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{0, 1})
	f, e = visible_pages(&m, 0, 100)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{0, 1})
	f, e = visible_pages(&m, 0, above)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{0, 2})
	// Past the end keeps the last slot; a viewport larger than the document shows everything.
	f, e = visible_pages(&m, 5000, 100)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{3, 4})
	f, e = visible_pages(&m, 0, 10000)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{0, 4})
	// Negative scroll clamps at zero.
	f, e = visible_pages(&m, -50, 100)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{0, 1})

	empty: hm.Heightmap
	hm.init(&empty, 1)
	defer hm.destroy(&empty)
	f, e = visible_pages(&empty, 0, 100)
	testing.expect_value(t, [2]u32{f, e}, [2]u32{0, 0})
}

@(test)
test_normalize_range :: proc(t: ^testing.T) {
	lo, hi := normalize_range(1, 3, 4)
	testing.expect_value(t, [2]u32{lo, hi}, [2]u32{1, 3})
	lo, hi = normalize_range(5, 2, 4) // reversed
	testing.expect_value(t, [2]u32{lo, hi}, [2]u32{2, 2})
	lo, hi = normalize_range(1, 100, 4) // oversized
	testing.expect_value(t, [2]u32{lo, hi}, [2]u32{1, 4})
	lo, hi = normalize_range(4, 9, 4) // last-page sentinel
	testing.expect_value(t, [2]u32{lo, hi}, [2]u32{4, 4})
	lo, hi = normalize_range(0, 0, 0) // empty document
	testing.expect_value(t, [2]u32{lo, hi}, [2]u32{0, 0})
	testing.expect(t, !in_range(4, 4, 4))
	testing.expect(t, in_range(1, 1, 3) && !in_range(3, 1, 3))
}

@(test)
test_slot_heights :: proc(t: ^testing.T) {
	ok_meta := page.Page_Meta{width = 600, height = 800}
	// 600 * 800 / 600 = 800; at 100 percent the slot is 816.
	testing.expect_value(t, raw_slot_height(100, ok_meta, true), f32(816))
	testing.expect_value(t, raw_slot_height(50, ok_meta, true), f32(416))
	// Absent metadata and a nonpositive width use the fallback base of 800.
	testing.expect_value(t, raw_slot_height(100, {}, false), f32(816))
	testing.expect_value(t, raw_slot_height(100, page.Page_Meta{width = 0, height = 10}, true), f32(816))
	testing.expect_value(t, raw_slot_height(200, page.Page_Meta{width = -3, height = 10}, true), f32(1616))
	// Nonfinite derived geometry is detectable.
	inf := page.Page_Meta{width = 1, height = max(f32)}
	testing.expect(t, !finite(raw_slot_height(400, inf, true)))
}

@(test)
test_page_rect_centered :: proc(t: ^testing.T) {
	m: hm.Heightmap
	four_slots(&m, 100)
	defer hm.destroy(&m)
	view := Rect{10, 20, 1000, 300}
	r0 := page_rect(&m, 100, 0, 0, view)
	// Width 600 centered in 1000, height 100 - 16 = 84, top at the view top.
	testing.expect_value(t, r0, Rect{10 + 200, 20, 600, 84})
	r2 := page_rect(&m, 100, 150, 2, view)
	testing.expect_value(t, r2, Rect{210, 20 + 200 - 150, 600, 84})
	// The gap belongs to the slot: a point in it hits no page rectangle.
	testing.expect(t, !rect_contains(r0, {300, 20 + 90}))
	testing.expect(t, rect_contains(r0, {300, 20 + 83}))
	testing.expect(t, !rect_contains(r0, {210 + 600, 30}))
}

@(test)
test_lod_pixels :: proc(t: ^testing.T) {
	// Portrait cap: 4096 * w / h.
	testing.expect_value(t, lod_pixels(3000, 6000, 1), u32(2048))
	// Landscape and square use 4096.
	testing.expect_value(t, lod_pixels(6000, 100, 1), u32(4096))
	testing.expect_value(t, lod_pixels(3000, 3000, 2), u32(4096))
	// Below the cap the scaled width wins, rounded up.
	testing.expect_value(t, lod_pixels(600, 800, 2), u32(1200))
	testing.expect_value(t, lod_pixels(150.25, 100, 1), u32(151))
	// The one-pixel floor can exceed the ideal portrait edge limit.
	testing.expect_value(t, lod_pixels(1, 1e6, 1), u32(1))
}

@(test)
test_colors :: proc(t: ^testing.T) {
	f := SELECTION_FILL()
	testing.expect(t, abs(f[0] - 0.1) < 1e-5 && abs(f[1] - 0.516) < 1e-5 && abs(f[2] - 0.9) < 1e-5)
	testing.expect_value(t, f[3], f32(0.3))
	testing.expect_value(t, SELECTION_STROKE()[3], f32(0.9))
	q := quantize_color({0.5, 1, 0, 0.3})
	testing.expect_value(t, q[0], f32(127) / 255)
	testing.expect_value(t, q[1], f32(1))
	testing.expect_value(t, q[2], f32(0))
	testing.expect_value(t, q[3], f32(76) / 255)
	testing.expect(t, color_valid({0, 0.5, 1, 1}))
	testing.expect(t, !color_valid({0, 0.5, 1.01, 1}))
	testing.expect(t, !color_valid({0, 0.5, 1, transmute(f32)u32(0x7FC00000)}))
}
