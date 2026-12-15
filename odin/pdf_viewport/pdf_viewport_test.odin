#+test
package pdf_viewport

import "../heightmap"
import "core:mem"
import "core:testing"

NAN_F32 := transmute(f32)u32(0x7fc00000)
INF_F32 := transmute(f32)u32(0x7f800000)
NINF_F32 := transmute(f32)u32(0xff800000)
NEG_ZERO := transmute(f32)u32(0x80000000)
MAX_F32 := transmute(f32)u32(0x7f7fffff)
MIN_SUBNORMAL := transmute(f32)u32(0x00000001)

bits :: proc(x: f32) -> u32 {
	return transmute(u32)x
}

near :: proc(a, b, tol: f32) -> bool {
	d := a - b
	return d < tol && d > -tol
}

expect_window :: proc(t: ^testing.T, got: PageWindow, ok: bool, first, last: u32, loc := #caller_location) {
	testing.expect(t, ok, "window present", loc = loc)
	testing.expect_value(t, got, PageWindow{first, last}, loc)
}

// Fixture: H=100, N=4, text override 216 on page 0, above spacing 5 on page 1.
make_map :: proc(hm: ^heightmap.Heightmap, with_blocks: bool) {
	heightmap.init(hm, 100)
	heightmap.set_line_count(hm, 4)
	if with_blocks {
		heightmap.set_text_heights(hm, []heightmap.Text_Update{{0, 216}})
		heightmap.set_blocks(hm, []heightmap.Block_Entry{{line = 1, above = 5}})
	}
}

@(test)
zoom_is_clamped_and_keys_step_pages :: proc(t: ^testing.T) {
	testing.expect_value(t, clamp_zoom(0), MIN_ZOOM)
	testing.expect_value(t, clamp_zoom(100), u32(100))
	testing.expect_value(t, clamp_zoom(999), MAX_ZOOM)
	testing.expect_value(t, clamp_zoom(24), MIN_ZOOM)
	testing.expect_value(t, clamp_zoom(25), MIN_ZOOM)
	testing.expect_value(t, clamp_zoom(400), MAX_ZOOM)
	testing.expect_value(t, clamp_zoom(401), MAX_ZOOM)
	testing.expect_value(t, clamp_zoom(max(u32)), MAX_ZOOM)

	v, ok := key_page("pageup", 0, 3)
	testing.expect(t, !ok && v == 0)
	v, ok = key_page("pageup", 2, 3)
	testing.expect(t, ok && v == 1)
	v, ok = key_page("pagedown", 1, 3)
	testing.expect(t, ok && v == 2)
	v, ok = key_page("pagedown", 2, 3)
	testing.expect(t, !ok && v == 0)
	v, ok = key_page("pagedown", 0, 0)
	testing.expect(t, !ok)
	v, ok = key_page("a", 1, 3)
	testing.expect(t, !ok)
	v, ok = key_page("PageUp", 1, 3)
	testing.expect(t, !ok)
	v, ok = key_page("", 1, 3)
	testing.expect(t, !ok)
	// pageup ignores the count and succeeds with a present zero.
	v, ok = key_page("pageup", 1, 0)
	testing.expect(t, ok && v == 0)
	v, ok = key_page("pageup", max(u32), 0)
	testing.expect(t, ok && v == max(u32) - 1)
	// pagedown at M is absent; just below M with count M is absent too.
	v, ok = key_page("pagedown", max(u32), max(u32))
	testing.expect(t, !ok)
	v, ok = key_page("pagedown", max(u32) - 2, max(u32))
	testing.expect(t, ok && v == max(u32) - 1)
	v, ok = key_page("pagedown", max(u32) - 1, max(u32))
	testing.expect(t, !ok)
}

@(test)
effective_render_dpi_scales_and_clamps :: proc(t: ^testing.T) {
	testing.expect(t, near(effective_render_dpi(72, 100, 1), 72, 0.01))
	testing.expect(t, near(effective_render_dpi(72, 100, 2), 144, 0.01))
	testing.expect(t, near(effective_render_dpi(72, 150, 2), 216, 0.01))
	testing.expect(t, near(effective_render_dpi(72, 100, 0.5), 72, 0.01))
	testing.expect(t, near(effective_render_dpi(72, 100, 5), 216, 0.01))
	testing.expect(t, near(effective_render_dpi(72, 100, NAN_F32), 72, 0.01))
	testing.expect(t, near(effective_render_dpi(0, 100, 2), 144, 0.01))
	testing.expect(t, near(effective_render_dpi(NAN_F32, 100, 2), 144, 0.01))
	testing.expect(t, near(effective_render_dpi(72, 0, 1), 18, 0.01))
	testing.expect(t, near(effective_render_dpi(72, 999, 1), 288, 0.01))
	// Positive infinity scale is non-finite: it falls back to 1, not 3.
	testing.expect(t, near(effective_render_dpi(72, 100, INF_F32), 72, 0.01))
	testing.expect(t, near(effective_render_dpi(72, 100, NINF_F32), 72, 0.01))
	// Invalid bases fall back to 72.
	testing.expect(t, near(effective_render_dpi(-5, 100, 1), 72, 0.01))
	testing.expect(t, near(effective_render_dpi(INF_F32, 100, 1), 72, 0.01))
	testing.expect(t, near(effective_render_dpi(NEG_ZERO, 100, 1), 72, 0.01))
	// Overflow stays infinite; the least subnormal underflows to zero at 25%.
	testing.expect_value(t, bits(effective_render_dpi(MAX_F32, 400, 3)), bits(INF_F32))
	testing.expect_value(t, bits(effective_render_dpi(MIN_SUBNORMAL, 25, 1)), u32(0))
	// Exact order: (base * zoom) * scale.
	testing.expect_value(t, bits(effective_render_dpi(72, 150, 2)), bits(f32(216)))
}

@(test)
fit_width_zoom_computes_and_clamps_correctly :: proc(t: ^testing.T) {
	testing.expect_value(t, fit_width_zoom(632), u32(100))
	testing.expect_value(t, fit_width_zoom(932), u32(150))
	testing.expect_value(t, fit_width_zoom(40), MIN_ZOOM)
	testing.expect_value(t, fit_width_zoom(0), MIN_ZOOM)
	testing.expect_value(t, fit_width_zoom(4000), MAX_ZOOM)
	testing.expect_value(t, fit_width_zoom(NAN_F32), u32(100))
	testing.expect_value(t, fit_width_zoom(INF_F32), u32(100))
	testing.expect_value(t, fit_width_zoom(NINF_F32), u32(100))
	testing.expect_value(t, fit_width_zoom(-1000), MIN_ZOOM)
	testing.expect_value(t, fit_width_zoom(MAX_F32), MAX_ZOOM)
	// (635 - 32)/600*100 = 100.5 rounds away from zero.
	testing.expect_value(t, fit_width_zoom(635), u32(101))
	// Adjacent f32 values around 635 (Rust parity: 100, 101, 101).
	testing.expect_value(t, fit_width_zoom(transmute(f32)u32(0x441ebfff)), u32(100))
	testing.expect_value(t, fit_width_zoom(transmute(f32)u32(0x441ec001)), u32(101))
}

@(test)
reader_lod_and_quad :: proc(t: ^testing.T) {
	testing.expect_value(t, page_lod_width(3000, 2), u32(4096))
	testing.expect_value(t, page_lod_width(100.1, 1), u32(101))
	testing.expect_value(t, page_lod_width(100, 1), u32(100))
	testing.expect_value(t, page_lod_width(0, 1), u32(1))
	testing.expect_value(t, page_lod_width(-5, 1), u32(1))
	testing.expect_value(t, page_lod_width(NEG_ZERO, 1), u32(1))
	testing.expect_value(t, page_lod_width(0, INF_F32), u32(0)) // NaN product
	testing.expect_value(t, page_lod_width(NAN_F32, 1), u32(0))
	testing.expect_value(t, page_lod_width(MAX_F32, 3), u32(4096))
	testing.expect_value(t, page_lod_width(INF_F32, 1), u32(4096))
	testing.expect_value(t, page_lod_width(NINF_F32, 1), u32(1))
	testing.expect_value(t, page_lod_width(0.1, 1), u32(1))
}

@(test)
retina_page_width_clamps_scale_and_max_edge :: proc(t: ^testing.T) {
	testing.expect_value(t, retina_page_width_px(600, 800, 2), u32(1200))
	testing.expect_value(t, retina_page_width_px(600, 800, 0.5), u32(600))
	testing.expect_value(t, retina_page_width_px(600, 800, 5), u32(1800))
	testing.expect_value(t, retina_page_width_px(600, 800, NAN_F32), u32(600))
	testing.expect_value(t, retina_page_width_px(2400, 3200, 2), u32(3072))
	testing.expect_value(t, retina_page_width_px(3200, 2400, 3), u32(4096))
	// Independently invalid dimensions.
	testing.expect_value(t, retina_page_width_px(NAN_F32, 800, 2), u32(2))
	testing.expect_value(t, retina_page_width_px(600, NAN_F32, 2), u32(1200))
	testing.expect_value(t, retina_page_width_px(INF_F32, INF_F32, 2), u32(2))
	testing.expect_value(t, retina_page_width_px(-5, -5, 2), u32(2))
	// Extreme portrait ratio: cap truncates to 4 but the floor of 1 holds.
	testing.expect_value(t, retina_page_width_px(1, 1e9, 1), u32(1))
	testing.expect_value(t, retina_page_width_px(100, 1e9, 3), u32(1))
	// Fractional cap truncates toward zero: 4096 * (1000/3000) = 1365.33.
	testing.expect_value(t, retina_page_width_px(1000, 3000, 3), u32(1365))
	// Landscape cap is the full edge.
	testing.expect_value(t, retina_page_width_px(8000, 100, 1), u32(4096))
}

@(test)
keep_window_and_eviction_bounds :: proc(t: ^testing.T) {
	w, ok := keep_window({}, 10)
	testing.expect(t, !ok && w == PageWindow{})
	w, ok = keep_window([]u32{0}, 0)
	testing.expect(t, !ok)
	w, ok = keep_window([]u32{0}, 1)
	expect_window(t, w, ok, 0, 0)
	w, ok = keep_window([]u32{0}, 10)
	expect_window(t, w, ok, 0, 1)
	w, ok = keep_window([]u32{5, 6}, 10)
	expect_window(t, w, ok, 4, 7)
	w, ok = keep_window([]u32{9}, 10)
	expect_window(t, w, ok, 8, 9)
	w, ok = keep_window([]u32{20}, 10)
	expect_window(t, w, ok, 8, 9)
	// Unsorted with duplicates, and gaps stay inside the window.
	w, ok = keep_window([]u32{6, 2, 6}, 10)
	expect_window(t, w, ok, 1, 7)
	// Out-of-range members are capped, not discarded.
	w, ok = keep_window([]u32{3, 99}, 10)
	expect_window(t, w, ok, 2, 9)
	// Saturation at the u32 limit.
	w, ok = keep_window([]u32{max(u32)}, max(u32))
	expect_window(t, w, ok, max(u32) - 2, max(u32) - 1)
	w, ok = keep_window([]u32{max(u32) - 1}, max(u32))
	expect_window(t, w, ok, max(u32) - 2, max(u32) - 1)
	w, ok = keep_window([]u32{0, max(u32)}, max(u32))
	expect_window(t, w, ok, 0, max(u32) - 1)

	r, rok := last_rendered_retain_window({}, false)
	testing.expect(t, !rok)
	r, rok = last_rendered_retain_window({0, 1}, true)
	expect_window(t, r, rok, 0, 3)
	r, rok = last_rendered_retain_window({4, 7}, true)
	expect_window(t, r, rok, 2, 9)
	// No document cap, no reordering, saturation at both ends.
	r, rok = last_rendered_retain_window({9, 3}, true)
	expect_window(t, r, rok, 7, 5)
	r, rok = last_rendered_retain_window({max(u32) - 1, max(u32)}, true)
	expect_window(t, r, rok, max(u32) - 3, max(u32))
}

@(test)
bukko_pruning :: proc(t: ^testing.T) {
	keep := PageWindow{3, 5}
	// Retention is [1, 7]: 0 and 8 are pruned, 1..7 kept.
	for p in u32(0) ..= 8 {
		want := p == 0 || p == 8
		testing.expect_value(t, should_prune_last_rendered(p, keep, true), want)
	}
	for p in u32(0) ..= 3 {
		testing.expect(t, should_prune_last_rendered(p, {}, false))
	}
	// [0,0] retains 0..2.
	for p in u32(0) ..= 4 {
		testing.expect_value(t, should_prune_last_rendered(p, {0, 0}, true), p > 2)
	}
	// Reversed input is not reordered: retention [7,5] retains nothing.
	testing.expect(t, should_prune_last_rendered(6, {9, 3}, true))
	testing.expect(t, !should_prune_last_rendered(max(u32), {max(u32), max(u32)}, true))
}

@(test)
scrolling_respects_limits :: proc(t: ^testing.T) {
	hm: heightmap.Heightmap
	heightmap.init(&hm, 100)
	defer heightmap.destroy(&hm)
	heightmap.set_line_count(&hm, 4)

	low, high := scroll_limits(&hm, 0, 4, 150)
	testing.expect(t, low == 0 && high == 250)
	low, high = scroll_limits(&hm, 2, 3, 150)
	testing.expect(t, low == 200 && high == 200)
	// Empty, reversed, extrapolated, negative and NaN viewport.
	low, high = scroll_limits(&hm, 1, 1, 50)
	testing.expect(t, low == 100 && high == 100)
	low, high = scroll_limits(&hm, 3, 1, 0)
	testing.expect(t, low == 300 && high == 300)
	low, high = scroll_limits(&hm, 0, 10, 0)
	testing.expect(t, low == 0 && high == 1000)
	low, high = scroll_limits(&hm, 0, 4, -50)
	testing.expect(t, low == 0 && high == 450)
	low, high = scroll_limits(&hm, 0, 4, NAN_F32)
	testing.expect(t, low == 0 && high == 0)

	testing.expect_value(t, scrolled(10, 40, 0, 250), f32(0))
	testing.expect_value(t, scrolled(240, -40, 0, 250), f32(250))
	testing.expect_value(t, scrolled(100, -40, 0, 250), f32(140))
	testing.expect_value(t, scrolled(300, -40, 0, 250), f32(300))
	testing.expect_value(t, scrolled(300, 40, 0, 250), f32(260))
	// NaN delta takes the downward branch: min(NaN, high) = high, then max with y.
	testing.expect_value(t, scrolled(100, NAN_F32, 0, 250), f32(250))
	testing.expect_value(t, scrolled(300, NAN_F32, 0, 250), f32(300))
	// The last max compares two negative zeros in the first case.
	testing.expect_value(t, bits(scrolled(NEG_ZERO, 0, 0, 0)), bits(NEG_ZERO))
	testing.expect_value(t, bits(scrolled(0, NEG_ZERO, NEG_ZERO, NEG_ZERO)), u32(0))
}

@(test)
horizontal_scroll_and_scrollbar_geometry :: proc(t: ^testing.T) {
	testing.expect_value(t, bits(clamp_scroll_x(50, 600, 800)), u32(0))
	testing.expect_value(t, clamp_scroll_x(120, 1000, 800), f32(100))
	testing.expect_value(t, clamp_scroll_x(-120, 1000, 800), f32(-100))
	testing.expect_value(t, clamp_scroll_x(30, 1000, 800), f32(30))
	// A fitting page resets even NaN; NaN with a real limit is preserved.
	testing.expect_value(t, bits(clamp_scroll_x(NAN_F32, 600, 800)), u32(0))
	testing.expect_value(t, bits(clamp_scroll_x(NEG_ZERO, 800, 800)), u32(0))
	testing.expect(t, clamp_scroll_x(NAN_F32, 1000, 800) != clamp_scroll_x(NAN_F32, 1000, 800))

	g, ok := scrollbar_geometry(0, 0, 0, 600)
	testing.expect(t, !ok && g == ScrollbarGeometry{})
	g, ok = scrollbar_geometry(0, 0, 1200, 600)
	testing.expect(t, ok)
	testing.expect(t, near(g.thumb_top, 4, 0.01))
	testing.expect(t, g.thumb_height >= 24 && g.thumb_height < 600)
	_, ok = scrollbar_geometry(0, 0, 100, 0)
	testing.expect(t, !ok)
	_, ok = scrollbar_geometry(0, 0, 100, -3)
	testing.expect(t, !ok)
	// Rust rejects nonpositive values. NaN passes the comparison and
	// propagates through both coordinates of a present geometry.
	g, ok = scrollbar_geometry(0, 0, NAN_F32, 600)
	testing.expect(t, ok && g.thumb_top != g.thumb_top && g.thumb_height != g.thumb_height)
	g, ok = scrollbar_geometry(0, 0, 100, NAN_F32)
	testing.expect(t, ok && g.thumb_top != g.thumb_top && g.thumb_height != g.thumb_height)
	// Tiny track: v=4 gives track 1, thumb clamped to 1, zero travel.
	g, ok = scrollbar_geometry(50, 0, 100, 4)
	testing.expect(t, ok && g.thumb_height == 1 && g.thumb_top == 4)
	// Overshoot clamps progress to [0,1].
	g, ok = scrollbar_geometry(5000, 200, 1400, 600)
	testing.expect(t, ok && near(g.thumb_top + g.thumb_height, 4 + 592, 0.01))
	g, ok = scrollbar_geometry(-5000, 200, 1400, 600)
	testing.expect(t, ok && g.thumb_top == 4)
	// low=200, high=1400, v=600 against the inverse mapping used by Bukko.
	lo_g, _ := scrollbar_geometry(200, 200, 1400, 600)
	mid_g, _ := scrollbar_geometry(800, 200, 1400, 600)
	hi_g, _ := scrollbar_geometry(1400, 200, 1400, 600)
	track := f32(592)
	h := (f32(600) / (1200 + 600)) * track
	testing.expect(t, near(lo_g.thumb_height, h, 0.01))
	testing.expect(t, near(lo_g.thumb_top, 4, 0.01))
	testing.expect(t, near(mid_g.thumb_top, 4 + 0.5 * (track - h), 0.01))
	testing.expect(t, near(hi_g.thumb_top, 4 + (track - h), 0.01))
	// Inverse (thumb top -> scroll) round trip.
	inv :: proc(g: ScrollbarGeometry, track, low, high: f32) -> f32 {
		p := (g.thumb_top - 4) / (track - g.thumb_height)
		return low + p * (high - low)
	}
	testing.expect(t, near(inv(lo_g, track, 200, 1400), 200, 0.01))
	testing.expect(t, near(inv(mid_g, track, 200, 1400), 800, 0.01))
	testing.expect(t, near(inv(hi_g, track, 200, 1400), 1400, 0.01))

	d, dok := key_scroll_delta("down", false, 600)
	testing.expect(t, dok && d == -80)
	d, dok = key_scroll_delta("up", false, 600)
	testing.expect(t, dok && d == 80)
	d, dok = key_scroll_delta("space", false, 600)
	testing.expect(t, dok && d == -510)
	d, dok = key_scroll_delta("space", true, 600)
	testing.expect(t, dok && d == 510)
	d, dok = key_scroll_delta("pagedown", true, 600)
	testing.expect(t, dok && d == -510)
	d, dok = key_scroll_delta("pageup", true, 600)
	testing.expect(t, dok && d == 510)
	// Step floor of 80, NaN viewport falls to the floor.
	d, dok = key_scroll_delta("pageup", false, 10)
	testing.expect(t, dok && d == 80)
	d, dok = key_scroll_delta("pagedown", false, NAN_F32)
	testing.expect(t, dok && d == -80)
	d, dok = key_scroll_delta("Down", false, 600)
	testing.expect(t, !dok && d == 0)
}

@(test)
page_bounds_for_matches_bukko :: proc(t: ^testing.T) {
	hm: heightmap.Heightmap
	make_map(&hm, true)
	defer heightmap.destroy(&hm)
	rev := heightmap.revision(&hm)

	view := Bounds{10, 20, 500, 600}
	b := page_bounds_for(&hm, 100, 90, 16, 1, view)
	testing.expect_value(t, b, Bounds{-90, 220, 600, 84})
	// Page 0 text height 216 -> 200; slot start 0.
	b = page_bounds_for(&hm, 100, 0, 0, 0, view)
	testing.expect_value(t, b, Bounds{-40, 20, 600, 200})
	// Gap floor: text height 100 - 16 = 84; a 10px text height would floor at 1.
	small: heightmap.Heightmap
	heightmap.init(&small, 10)
	defer heightmap.destroy(&small)
	heightmap.set_line_count(&small, 2)
	b = page_bounds_for(&small, 100, 0, 0, 1, view)
	testing.expect(t, b.height == 1 && b.y == 30)
	// Fit centering: zoom 50 -> w=300, centered in 500.
	b = page_bounds_for(&hm, 50, 0, 0, 3, view)
	testing.expect(t, b.width == 300 && b.x == 110)
	// Zero zoom and a missing (extrapolated) page.
	b = page_bounds_for(&hm, 0, NAN_F32, 0, 99, view)
	testing.expect(t, b.width == 0 && b.x == 260 && b.height == 84)
	testing.expect_value(t, heightmap.revision(&hm), rev)
}

// Zero allocations after fixture construction, no mutation of the map.
@(test)
borrowed_queries_do_not_allocate :: proc(t: ^testing.T) {
	hm: heightmap.Heightmap
	make_map(&hm, true)
	defer heightmap.destroy(&hm)
	rev := heightmap.revision(&hm)
	visible := []u32{3, 1, 2}
	snapshot := [3]u32{3, 1, 2}

	guard: mem.Tracking_Allocator
	mem.tracking_allocator_init(&guard, context.allocator)
	defer mem.tracking_allocator_destroy(&guard)
	{
		context.allocator = mem.tracking_allocator(&guard)
		for _ in 0 ..< 1000 {
			w, _ := keep_window(visible, 4)
			_ = should_prune_last_rendered(7, w, true)
			lo, hi := scroll_limits(&hm, 0, 4, 150)
			_ = scrolled(10, -3, lo, hi)
			_, _ = scrollbar_geometry(10, lo, hi, 150)
			_ = page_bounds_for(&hm, 100, 1, 1, 2, Bounds{0, 0, 500, 600})
			_ = retina_page_width_px(600, 800, 2)
		}
	}
	testing.expect_value(t, guard.total_allocation_count, i64(0))
	testing.expect_value(t, len(guard.bad_free_array), 0)
	testing.expect(t, visible[0] == snapshot[0] && visible[1] == snapshot[1] && visible[2] == snapshot[2])
	testing.expect_value(t, heightmap.revision(&hm), rev)
}

@(test)
large_counts_do_not_enumerate :: proc(t: ^testing.T) {
	hm: heightmap.Heightmap
	heightmap.init(&hm, 100)
	defer heightmap.destroy(&hm)
	heightmap.set_line_count(&hm, 4_000_000_000)
	low, high := scroll_limits(&hm, 3_999_999_000, 4_000_000_000, 100)
	testing.expect(t, low < high)
	w, ok := keep_window([]u32{3_999_999_999}, 4_000_000_000)
	expect_window(t, w, ok, 3_999_999_998, 3_999_999_999)
}
