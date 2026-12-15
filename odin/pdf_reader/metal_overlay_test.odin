#+test
#+build darwin
package pdf_reader

// Round 2 offscreen Metal gates (review.md findings 1, 2, 6 and 7.2), every one at 1x and 2x
// where pixels are compared. The production prepare/encode/submit path runs on a real device,
// a device-backed cache fed by the deterministic fixture and a sentinel-cleared BGRA target; the
// readback is compared with expectations derived from the fixture palette and straight-alpha
// source-over blending, never with the code under test. A missing Metal device fails these tests.
//
// Fixture geometry used below (logical points, page widths 600 at 100 percent):
//   page 0 600 x 800 slot 0, page 1 600 x 300 slot 816, page 2 600 x 600 slot 1132.
//   Page p's quadrant colors rotate with p (see fixture_pixel); the 5x5 texel marker at the
//   texture center has red 30 + width % 200.

import "base:intrinsics"
import "core:testing"
import "core:time"
import page "../page"
import pc "../pdf_cache"
import metal "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"

// ---------------------------------------------------------------------------
// Pixel helpers

PAPER_BYTES :: [4]u8{230, 230, 230, 255} // 0.9 gray

// Straight-alpha source-over of `src` on an opaque destination, rounded to 8 bits like the
// attachment store.
blend_px :: proc(dst: [4]u8, src: [4]f32) -> [4]u8 {
	a := src[3]
	out: [4]u8
	for i in 0 ..< 3 {
		v := src[i] * a + (f32(dst[i]) / 255) * (1 - a)
		out[i] = u8(clamp(v * 255 + 0.5, 0, 255))
	}
	out[3] = 255
	return out
}

// The device pixel at the top-left of logical cell (x, y).
cell :: proc(img: Image_Rb, scale, x, y: int) -> [4]u8 {
	return pixel_at(img, x * scale, y * scale)
}

// Mismatching pixels of the logical region [x0, x1) x [y0, y1) against one color.
region_bad :: proc(img: Image_Rb, scale, x0, y0, x1, y1: int, want: [4]u8, tol: int) -> (bad: int, first: [4]u8) {
	for y in y0 * scale ..< y1 * scale {
		for x in x0 * scale ..< x1 * scale {
			p := pixel_at(img, x, y)
			if !near(p, want, tol) {
				if bad == 0 {
					first = p
				}
				bad += 1
			}
		}
	}
	return
}

// Dark (label ink) pixels of a logical region and the darkest red value among them.
ink_stats :: proc(img: Image_Rb, scale, x0, y0, x1, y1: int) -> (n: int, darkest: int) {
	darkest = 255
	for y in y0 * scale ..< y1 * scale {
		for x in x0 * scale ..< x1 * scale {
			p := pixel_at(img, x, y)
			if int(p[0]) < 190 && int(p[1]) < 190 && int(p[2]) < 190 {
				n += 1
				darkest = min(darkest, int(p[0]))
			}
		}
	}
	return
}

// Logical half-open box.
Lbox :: struct {
	x0, y0, x1, y1: int,
}

// Pixels that differ from `base` by more than one level outside every box grown by `margin`
// logical points: nothing may be drawn outside the expected footprint.
diff_outside :: proc(base, over: Image_Rb, scale: int, boxes: []Lbox, margin: int) -> (count: int, first: [2]int) {
	for y in 0 ..< base.h {
		for x in 0 ..< base.w {
			lx, ly := x / scale, y / scale
			inside := false
			for b in boxes {
				if lx >= b.x0 - margin && lx < b.x1 + margin && ly >= b.y0 - margin && ly < b.y1 + margin {
					inside = true
					break
				}
			}
			if inside {
				continue
			}
			if !near(pixel_at(base, x, y), pixel_at(over, x, y), 1) {
				if count == 0 {
					first = {x, y}
				}
				count += 1
			}
		}
	}
	return
}

expect_cell :: proc(t: ^testing.T, img: Image_Rb, scale, x, y: int, want: [4]u8, tol: int, what: string, loc := #caller_location) {
	got := cell(img, scale, x, y)
	testing.expectf(t, near(got, want, tol), "scale %d %s at (%d, %d): got %v want %v", scale, what, x, y, got, want, loc = loc)
}

host_quad :: proc() -> metal.Quad {
	return metal.Quad{bounds = metal.Rect{0, 500, 30, 30}, clip = metal.Rect{0, 0, 700, 900}, rgba = {1, 0, 1, 1}}
}

// A host draw issued after ticket_encode shows only when the full scissor was restored.
expect_host_quad :: proc(t: ^testing.T, img: Image_Rb, scale: int) {
	expect_cell(t, img, scale, 10, 510, {255, 0, 255, 255}, 2, "host draw after ticket_encode (scissor restoration)")
}

// Reader with the fixture source, bounds and a vertical scroll.
reader_at :: proc(t: ^testing.T, e: ^Env, r: ^Reader, bounds: Rect, scroll: f32) -> bool {
	if !new_reader(t, e, r, bounds.height) {
		return false
	}
	if !testing.expect_value(t, reader_set_bounds(r, true, bounds), Error.None) {
		return false
	}
	if scroll > 0 {
		res := reader_scroll(r, -scroll, .Pixels)
		if !testing.expect_value(t, res.err, Error.None) {
			return false
		}
		return testing.expect_value(t, reader_snapshot(r).scroll_y, scroll)
	}
	return true
}

// Prepare, abort and let the worker finish: every demanded key is resident afterwards.
warm_frame :: proc(t: ^testing.T, rig: ^Rig, e: ^Env, r: ^Reader, prm: Frame_Params) -> bool {
	tk, err := reader_prepare(r, &rig.gpu, prm, e.alloc)
	if !testing.expect_value(t, err, Error.None) {
		return false
	}
	ticket_abort(tk)
	return settle(t, e)
}

// Poll until `key` is resident (other jobs may stay blocked behind a gate).
wait_ready :: proc(t: ^testing.T, e: ^Env, key: pc.Cache_Key) -> bool {
	start := time.tick_now()
	for {
		registry_poll(&e.reg)
		if pc.inspect(pc.cache_core(&e.cache), key).lookup == .Ready {
			return true
		}
		if time.duration_seconds(time.tick_since(start)) > 10 {
			testing.expect(t, false, "wait_ready: the key never became resident")
			return false
		}
		time.sleep(500 * time.Microsecond)
	}
}

// Poll until `n` tickets were retired in total (a completion handler may lag the wait).
retire_until :: proc(t: ^testing.T, e: ^Env, n: int) -> bool {
	start := time.tick_now()
	for {
		registry_retire_done(&e.reg)
		if e.reg.tickets_retired >= n {
			return true
		}
		if time.duration_seconds(time.tick_since(start)) > 10 {
			testing.expectf(t, false, "only %d of %d tickets retired", e.reg.tickets_retired, n)
			return false
		}
		time.sleep(500 * time.Microsecond)
	}
}

painted :: proc(e: ^Env, key: pc.Cache_Key) -> bool {
	return pc.inspect(pc.cache_core(&e.cache), key).painted
}

resident :: proc(e: ^Env, key: pc.Cache_Key) -> bool {
	return pc.inspect(pc.cache_core(&e.cache), key).lookup == .Ready
}

check_quadrants :: proc(t: ^testing.T, img: Image_Rb, scale: int) {
	pts := QUADRANTS
	cols := QUADRANT_COLORS
	for i in 0 ..< 4 {
		expect_cell(t, img, scale, pts[i].x, pts[i].y, cols[i], 2, "quadrant")
	}
}

// ---------------------------------------------------------------------------
// Placeholder, thumbnail alone, full (single page document, bounds 700 x 900)

@(private = "file")
run_states :: proc(t: ^testing.T, scale: int) {
	rig: Rig
	if !rig_init(t, &rig) {
		return
	}
	defer rig_destroy(&rig)
	if !rig_gpu(t, &rig) {
		return
	}
	e: Env
	ok := env_init(t, &e, 1, rig_device(&rig))
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !gpu_reader(t, &e, &r) {
		return
	}
	defer reader_release(&r)
	_, full := page_keys(&r, 0, f32(scale))
	thumb := pc.Cache_Key {
		source_id = FIXTURE_ID,
		page      = 0,
		lod       = .Thumbnail,
		width_px  = THUMBNAIL_WIDTH,
	}
	testing.expect_value(t, full.width_px, u32(600 * scale))

	// 1. Nothing resident: numbered paper only.
	fixture_close_gates(&e.fx, 0)
	f1, ok1 := draw_frame(t, &rig, &e, &r, scale)
	if !ok1 {
		return
	}
	bad, first := region_bad(f1, scale, 150, 100, 600, 750, PAPER_BYTES, 2)
	testing.expectf(t, bad == 0, "scale %d paper: %d pixels differ, first %v", scale, bad, first)
	for box in ([3]Lbox{{0, 0, 50, 900}, {650, 0, 700, 900}, {0, 800, 700, 900}}) {
		bad, first = region_bad(f1, scale, box.x0, box.y0, box.x1, box.y1, clear_bytes(), 1)
		testing.expectf(t, bad == 0, "scale %d exterior %v keeps the clear sentinel: %d differ, first %v", scale, box, bad, first)
	}
	ink, darkest := ink_stats(f1, scale, 56, 6, 90, 36)
	testing.expectf(t, ink >= 3 && darkest <= 160, "scale %d the label '1' is drawn at (+8,+8): %d ink pixels, darkest %d", scale, ink, darkest)
	testing.expect_value(t, e.reg.live_leases, 0)
	testing.expect_value(t, e.cache.uploads, 0)

	// 2. Thumbnail alone: renders wider than the thumbnail stay blocked.
	intrinsics.atomic_store(&e.fx.gate_wide, THUMBNAIL_WIDTH)
	intrinsics.atomic_store(&e.fx.gate[0], false)
	if !wait_ready(t, &e, thumb) {
		return
	}
	testing.expect(t, !resident(&e, full), "the full render is still blocked")
	f2, ok2 := draw_frame(t, &rig, &e, &r, scale)
	if !ok2 {
		return
	}
	check_quadrants(t, f2, scale)
	// The thumbnail's own center marker: red 30 + 120 % 200.
	expect_cell(t, f2, scale, 350, 400, {150, 128, 128, 255}, 3, "thumbnail marker")
	bad, first = region_bad(f2, scale, 58, 10, 72, 28, QUADRANT_COLORS[0], 4)
	testing.expectf(t, bad == 0, "scale %d no label over a thumbnail: %d differ, first %v", scale, bad, first)
	testing.expect(t, painted(&e, thumb), "the drawn thumbnail key was marked painted")
	testing.expect(t, !painted(&e, full), "the absent full key was not")
	testing.expect_value(t, e.cache.uploads, 1)
	testing.expect_value(t, e.drops, 0)
	testing.expect_value(t, e.reg.live_leases, 0)

	// 3. Full image: the unblocked render replaces the thumbnail.
	fixture_open_gates(&e.fx)
	if !settle(t, &e) {
		return
	}
	f3, ok3 := draw_frame(t, &rig, &e, &r, scale)
	if !ok3 {
		return
	}
	check_page_zero(t, f3, scale)
	bad, first = region_bad(f3, scale, 58, 10, 72, 28, QUADRANT_COLORS[0], 4)
	testing.expectf(t, bad == 0, "scale %d no label over the full image: %d differ, first %v", scale, bad, first)
	testing.expect(t, painted(&e, full), "the full key was marked painted")
	testing.expect_value(t, e.cache.uploads, 2)
	testing.expect_value(t, e.reg.live_leases, 0)
	testing.expect_value(t, e.reg.tickets_retired, e.reg.tickets_prepared - e.reg.tickets_aborted)
}

@(test)
test_metal_placeholder_thumbnail_full_1x :: proc(t: ^testing.T) {
	run_states(t, 1)
}

@(test)
test_metal_placeholder_thumbnail_full_2x :: proc(t: ^testing.T) {
	run_states(t, 2)
}

// ---------------------------------------------------------------------------
// Clipped UVs, nonzero origin, partial clips, two pages with the gap, parent clip, scissor

@(private = "file")
run_clipped :: proc(t: ^testing.T, scale: int) {
	rig: Rig
	if !rig_init(t, &rig) {
		return
	}
	defer rig_destroy(&rig)
	if !rig_gpu(t, &rig) {
		return
	}
	e: Env
	ok := env_init(t, &e, 5, rig_device(&rig))
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	// Reader (40, 30, 500, 400): the 600-wide page overhangs 10 points on each side. At scroll
	// 600 page 0 ends at y 230, the gap is 230 .. 246, page 1 spans 246 .. 546 (cut at 430).
	r: Reader
	if !reader_at(t, &e, &r, Rect{40, 30, 500, 400}, 600) {
		return
	}
	defer reader_release(&r)
	prm := gpu_params(scale)
	if !warm_frame(t, &rig, &e, &r, prm) {
		return
	}
	host := [1]metal.Quad{host_quad()}

	check := proc(t: ^testing.T, img: Image_Rb, scale: int, x0, x1: int, label: string) {
		// x0 .. x1 is the visible column range of the frame.
		BLUE :: [4]u8{30, 30, 230, 255}
		YELLOW :: [4]u8{230, 230, 30, 255}
		GREEN :: [4]u8{30, 230, 30, 255}
		RED :: [4]u8{230, 30, 30, 255}
		CLR := clear_bytes()
		// Page 0 (origin x -10): lower half rows, the quadrant edge at local x 300 is X 290.
		expect_cell(t, img, scale, 280, 130, BLUE, 2, label)
		expect_cell(t, img, scale, 300, 130, YELLOW, 2, label)
		// Page 1 (origin x -10, y 246): its own quadrant edge is at Y 396 and X 290.
		expect_cell(t, img, scale, 150, 300, GREEN, 2, label)
		expect_cell(t, img, scale, 150, 380, GREEN, 2, label)
		expect_cell(t, img, scale, 150, 412, YELLOW, 2, label)
		expect_cell(t, img, scale, 300, 300, BLUE, 2, label)
		expect_cell(t, img, scale, 300, 420, RED, 2, label)
		// The gap between the two pages and everything outside the reader keep the sentinel.
		expect_cell(t, img, scale, 300, 238, CLR, 1, "gap")
		expect_cell(t, img, scale, 300, 10, CLR, 1, "above the reader")
		expect_cell(t, img, scale, 300, 450, CLR, 1, "below the reader (page 1 is cut at 430)")
		expect_cell(t, img, scale, 300, 560, CLR, 1, "below page 1")
		// Hard clip edges are exact at pixel boundaries.
		y := 130 * scale
		testing.expectf(t, near(pixel_at(img, x0 * scale - 1, y), CLR, 1), "%s: left of the clip at x %d is clear: %v", label, x0, pixel_at(img, x0 * scale - 1, y))
		testing.expectf(t, !near(pixel_at(img, x0 * scale, y), CLR, 8), "%s: first clipped column shows the page: %v", label, pixel_at(img, x0 * scale, y))
		testing.expectf(t, near(pixel_at(img, x1 * scale, y), CLR, 1), "%s: right of the clip at x %d is clear: %v", label, x1, pixel_at(img, x1 * scale, y))
		testing.expectf(t, !near(pixel_at(img, x1 * scale - 1, y), CLR, 8), "%s: last clipped column shows the page: %v", label, pixel_at(img, x1 * scale - 1, y))
		x := 150 * scale
		testing.expectf(t, near(pixel_at(img, x, 30 * scale - 1), CLR, 1), "%s: row above the top clip is clear", label)
		testing.expectf(t, near(pixel_at(img, x, 30 * scale), BLUE, 2), "%s: first row shows page 0 unshifted: %v", label, pixel_at(img, x, 30 * scale))
		testing.expectf(t, near(pixel_at(img, x, 430 * scale - 1), YELLOW, 2), "%s: last row shows page 1: %v", label, pixel_at(img, x, 430 * scale - 1))
		testing.expectf(t, near(pixel_at(img, x, 430 * scale), CLR, 1), "%s: row below the bottom clip is clear", label)
		expect_host_quad(t, img, scale)
	}

	// Frame A: the whole target is visible, so the reader rectangle clips (40 .. 540).
	img, iok := draw_params(t, &rig, &e, &r, prm, host[:])
	if !iok {
		return
	}
	check(t, img, scale, 40, 540, "reader clip")
	// Frame B: a parent clip x 100 .. 400 narrows the same page without shifting its pixels.
	prm.clip = metal.Rect{100, 0, 300, 900}
	img, iok = draw_params(t, &rig, &e, &r, prm, host[:])
	if !iok {
		return
	}
	check(t, img, scale, 100, 400, "parent clip")
	expect_cell(t, img, scale, 450, 130, clear_bytes(), 1, "outside the parent clip")

	// Painted keys: the two drawn pages, not the prefetched neighbor.
	_, full0 := page_keys(&r, 0, f32(scale))
	_, full1 := page_keys(&r, 1, f32(scale))
	_, full2 := page_keys(&r, 2, f32(scale))
	testing.expect(t, painted(&e, full0) && painted(&e, full1), "the drawn pages were marked painted")
	testing.expect(t, resident(&e, full2) && !painted(&e, full2), "a prefetched neighbor is resident but never painted")
	testing.expect_value(t, e.reg.live_leases, 0)
}

@(test)
test_metal_clipped_pages_1x :: proc(t: ^testing.T) {
	run_clipped(t, 1)
}

@(test)
test_metal_clipped_pages_2x :: proc(t: ^testing.T) {
	run_clipped(t, 2)
}

// ---------------------------------------------------------------------------
// Highlights: overlap, thin projection, top clip, exterior unchanged

OVERLAY_BOUNDS :: Rect{50, 20, 600, 760}

@(private = "file")
run_highlights :: proc(t: ^testing.T, scale: int) {
	rig: Rig
	if !rig_init(t, &rig) {
		return
	}
	defer rig_destroy(&rig)
	if !rig_gpu(t, &rig) {
		return
	}
	e: Env
	ok := env_init(t, &e, 5, rig_device(&rig))
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !reader_at(t, &e, &r, OVERLAY_BOUNDS, 600) {
		return
	}
	defer reader_release(&r)
	prm := gpu_params(scale)
	if !warm_frame(t, &rig, &e, &r, prm) {
		return
	}
	host := [1]metal.Quad{host_quad()}
	base, bok := draw_params(t, &rig, &e, &r, prm, host[:])
	if !bok {
		return
	}

	// Page 1 sits at (50, 236) and is 600 x 300; page 0 at (50, -580).
	h1 := [1]page.Norm_Rect{{1000, 2000, 5000, 6000}} // X 110..350, Y 296..416
	h2 := [1]page.Norm_Rect{{3000, 3000, 7000, 7000}} // X 230..470, Y 326..446
	thin := [1]page.Norm_Rect{{8000, 8000, 8001, 8001}} // one logical point at (530, 476)
	h3 := [1]page.Norm_Rect{{0, 6000, 10000, 10000}} // page 0, X 50..650, Y -100..220 (cut at 20)
	hs := [4]page.Page_Highlight {
		{id = 1, page = 1, rects = h1[:], rgba = {1, 0.5, 0, 0.4}},
		{id = 2, page = 1, rects = h2[:], rgba = {0, 0, 1, 0.5}},
		{id = 3, page = 1, rects = thin[:], rgba = {1, 0, 1, 1}},
		{id = 4, page = 0, rects = h3[:], rgba = {0, 0, 0, 0.5}},
	}
	if !testing.expect_value(t, reader_set_highlights(&r, hs[:]), Error.None) {
		return
	}
	over, ook := draw_params(t, &rig, &e, &r, prm, host[:])
	if !ook {
		return
	}
	// Components are truncated to 8 bits before blending: 0.5 -> 127/255, 0.4 -> 102/255.
	c1 := [4]f32{1, 127.0 / 255, 0, 102.0 / 255}
	c2 := [4]f32{0, 0, 1, 127.0 / 255}
	c4 := [4]f32{0, 0, 0, 127.0 / 255}
	// Only the first, only the second and both overlapping translucent colors.
	expect_cell(t, over, scale, 150, 336, blend_px(cell(base, scale, 150, 336), c1), 2, "highlight 1 only")
	expect_cell(t, over, scale, 420, 430, blend_px(cell(base, scale, 420, 430), c2), 2, "highlight 2 only")
	expect_cell(t, over, scale, 300, 360, blend_px(blend_px(cell(base, scale, 300, 360), c1), c2), 2, "overlap in input order")
	// A rectangle on the partially clipped page 0, up to the top clip of the reader.
	expect_cell(t, over, scale, 150, 100, blend_px(cell(base, scale, 150, 100), c4), 2, "highlight on the clipped page")
	testing.expectf(t, near(pixel_at(over, 100 * scale, 20 * scale), blend_px(pixel_at(base, 100 * scale, 20 * scale), c4), 2), "the first row inside the top clip is tinted")
	testing.expectf(t, near(pixel_at(over, 100 * scale, 20 * scale - 1), clear_bytes(), 1), "the row above the top clip stays clear")
	// The thin rectangle projects to one logical point: a full device block, neighbors untouched.
	for dy in 0 ..< scale {
		for dx in 0 ..< scale {
			got := pixel_at(over, 530 * scale + dx, 476 * scale + dy)
			testing.expectf(t, near(got, {255, 0, 255, 255}, 2), "scale %d thin highlight pixel (%d, %d): %v", scale, dx, dy, got)
		}
	}
	for off in ([4][2]int{{-1, 0}, {1, 0}, {0, -1}, {0, 1}}) {
		x, y := (530 + off.x) * scale, (476 + off.y) * scale
		testing.expectf(t, near(pixel_at(over, x, y), pixel_at(base, x, y), 1), "the neighbor of the thin highlight at offset %v is unchanged", off)
	}
	// Nothing is drawn outside the union of the four rectangles (and the host quad).
	boxes := [5]Lbox{{110, 296, 350, 416}, {230, 326, 470, 446}, {530, 476, 531, 477}, {50, 20, 650, 220}, {0, 500, 30, 530}}
	n, at := diff_outside(base, over, scale, boxes[:], 1)
	testing.expectf(t, n == 0, "scale %d: %d pixels changed outside the highlight footprint, first %v", scale, n, at)
	// The exterior of the reader is the untouched sentinel.
	expect_cell(t, over, scale, 20, 400, clear_bytes(), 1, "left of the reader")
	expect_cell(t, over, scale, 400, 800, clear_bytes(), 1, "below the reader")
}

@(test)
test_metal_highlights_1x :: proc(t: ^testing.T) {
	run_highlights(t, 1)
}

@(test)
test_metal_highlights_2x :: proc(t: ^testing.T) {
	run_highlights(t, 2)
}

// ---------------------------------------------------------------------------
// Live selection: sentence preview rectangles and the open stroke

@(private = "file")
run_selection :: proc(t: ^testing.T, scale: int) {
	rig: Rig
	if !rig_init(t, &rig) {
		return
	}
	defer rig_destroy(&rig)
	if !rig_gpu(t, &rig) {
		return
	}
	e: Env
	ok := env_init(t, &e, 5, rig_device(&rig))
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !reader_at(t, &e, &r, OVERLAY_BOUNDS, 600) {
		return
	}
	defer reader_release(&r)
	prm := gpu_params(scale)
	if !warm_frame(t, &rig, &e, &r, prm) {
		return
	}
	host := [1]metal.Quad{host_quad()}
	base, bok := draw_params(t, &rig, &e, &r, prm, host[:])
	if !bok {
		return
	}
	reader_set_tool(&r, .Text_Drag)

	// (a) A drag over blank page area: no sentence rectangles, only the open stroke on three
	// sides. Page 1 origin (50, 236): norm (6000, 4000) -> (410, 356), (9000, 8000) -> (590, 476).
	testing.expect(t, reader_mouse_down(&r, {410, 356}).consumed)
	testing.expect(t, reader_mouse_move(&r, {590, 476}).consumed)
	snap := reader_snapshot(&r)
	poly := drag_rect_polygon(snap.drag_points[0], snap.drag_points[len(snap.drag_points) - 1])
	x0 := 50 + int(f32(600) * f32(poly[0].x) / 10000)
	x1 := 50 + int(f32(600) * f32(poly[2].x) / 10000)
	y0 := 236 + int(f32(300) * f32(poly[0].y) / 10000)
	y1 := 236 + int(f32(300) * f32(poly[2].y) / 10000)
	testing.expect_value(t, [4]int{x0, x1, y0, y1}, [4]int{410, 590, 356, 476})
	blank, bk := draw_params(t, &rig, &e, &r, prm, host[:])
	if !bk {
		return
	}
	stroke := SELECTION_STROKE()
	mx, my := (x0 + x1) / 2, (y0 + y1) / 2
	// Two device rows (columns) around each drawn edge are fully covered by the 2 point stroke.
	for d in 0 ..< 2 {
		expect_cell(t, blank, scale, mx, y0 - 1 + d, blend_px(cell(base, scale, mx, y0 - 1 + d), stroke), 3, "top edge")
		expect_cell(t, blank, scale, x1 - 1 + d, my, blend_px(cell(base, scale, x1 - 1 + d, my), stroke), 3, "right edge")
		expect_cell(t, blank, scale, mx, y1 - 1 + d, blend_px(cell(base, scale, mx, y1 - 1 + d), stroke), 3, "bottom edge")
	}
	// No closing edge on the left, and no fill inside.
	for d in -1 ..= 1 {
		expect_cell(t, blank, scale, x0 + d, my, cell(base, scale, x0 + d, my), 1, "no closing edge")
	}
	expect_cell(t, blank, scale, mx, my, cell(base, scale, mx, my), 1, "polygon interior is not filled")
	expect_host_quad(t, blank, scale)
	stroke_box := Lbox{x0, y0, x1 + 1, y1 + 1}
	boxes := [2]Lbox{stroke_box, {0, 500, 30, 530}}
	n, at := diff_outside(base, blank, scale, boxes[:], 4)
	testing.expectf(t, n == 0, "scale %d: %d pixels changed outside the stroke bounds, first %v", scale, n, at)

	// (b) A drag over the first word of page 1: the live sentence preview fills its rectangles.
	reader_set_tool(&r, .Text_Drag) // every tool assignment cancels the drag
	testing.expect(t, reader_mouse_down(&r, {125, 273.5}).consumed)
	testing.expect(t, reader_mouse_move(&r, {200, 311}).consumed)
	sel, sok, serr := reader_selection(&r)
	defer page.selection_destroy(&sel)
	if !testing.expect_value(t, serr, Error.None) || !testing.expect(t, sok && len(sel.rects) >= 1, "the preview selects the sentence") {
		return
	}
	live, lk := draw_params(t, &rig, &e, &r, prm, host[:])
	if !lk {
		return
	}
	fill := SELECTION_FILL()
	covers :: proc(rects: []page.Norm_Rect, x, y: int) -> int {
		n := 0
		for nr in rects {
			px := page.norm_rect_to_px(nr, 600, 300)
			if x >= 50 + int(px.x0) && x < 50 + int(px.x1) && y >= 236 + int(px.y0) && y < 236 + int(px.y1) {
				n += 1
			}
		}
		return n
	}
	checked := 0
	rect_boxes: [dynamic]Lbox
	defer delete(rect_boxes)
	for nr in sel.rects {
		px := page.norm_rect_to_px(nr, 600, 300)
		bx := Lbox{50 + int(px.x0), 236 + int(px.y0), 50 + int(px.x1), 236 + int(px.y1)}
		append(&rect_boxes, bx)
		for y in bx.y0 ..< bx.y1 {
			for x in bx.x0 ..< bx.x1 {
				// Away from the stroke of the drag rectangle (X 125, 200; Y 273.5, 311).
				if abs(x - 125) <= 4 || abs(x - 200) <= 4 || abs(y - 273) <= 4 || abs(y - 311) <= 4 {
					continue
				}
				if checked >= 6 || (x + y) % 5 != 0 {
					continue
				}
				k := covers(sel.rects[:], x, y)
				want := cell(base, scale, x, y)
				for _ in 0 ..< k {
					want = blend_px(want, fill)
				}
				expect_cell(t, live, scale, x, y, want, 2 + k, "sentence preview fill")
				checked += 1
			}
		}
	}
	testing.expect(t, checked >= 1, "at least one preview pixel away from the stroke was checked")
	append(&rect_boxes, Lbox{125, 273, 201, 312}, Lbox{0, 500, 30, 530})
	n, at = diff_outside(base, live, scale, rect_boxes[:], 4)
	testing.expectf(t, n == 0, "scale %d: %d pixels changed outside the preview footprint, first %v", scale, n, at)
	expect_host_quad(t, live, scale)

	// Releasing the drag removes the preview from the next frame.
	up := reader_mouse_up(&r)
	event_destroy(&up.event)
	after, ak := draw_params(t, &rig, &e, &r, prm, host[:])
	if !ak {
		return
	}
	n, at = diff_outside(base, after, scale, nil, 0)
	testing.expectf(t, n == 0, "scale %d: a frame after the drag differs from the baseline in %d pixels, first %v", scale, n, at)
}

@(test)
test_metal_selection_overlay_1x :: proc(t: ^testing.T) {
	run_selection(t, 1)
}

@(test)
test_metal_selection_overlay_2x :: proc(t: ^testing.T) {
	run_selection(t, 2)
}

// ---------------------------------------------------------------------------
// Lifetime

// Two tickets submitted together complete independently, in command-queue order.
@(test)
test_metal_two_tickets_complete_independently :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {
		return
	}
	defer rig_destroy(&rig)
	if !rig_gpu(t, &rig) {
		return
	}
	e: Env
	ok := env_init(t, &e, 5, rig_device(&rig))
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !gpu_reader(t, &e, &r) {
		return
	}
	defer reader_release(&r)
	prm := gpu_params(1)
	if !warm_frame(t, &rig, &e, &r, prm) {
		return
	}
	tk1, err1 := reader_prepare(&r, &rig.gpu, prm, e.alloc)
	if !testing.expect_value(t, err1, Error.None) {
		return
	}
	tk2, err2 := reader_prepare(&r, &rig.gpu, prm, e.alloc)
	if !testing.expect_value(t, err2, Error.None) {
		ticket_abort(tk1)
		return
	}
	held1, held2 := ticket_leases(tk1), ticket_leases(tk2)
	testing.expect(t, held1 >= 1 && held2 >= 1)
	// Each ticket owns its own leases of the same resident images.
	testing.expect_value(t, e.reg.live_leases, held1 + held2)
	// Created in this order, a command buffer executes in this order.
	p1: Pass
	ok1 := pass_begin(t, &p1, &rig, prm.pixels.x, prm.pixels.y)
	if !ok1 {
		ticket_abort(tk1)
		ticket_abort(tk2)
		return
	}
	p2: Pass
	ok2 := pass_begin(t, &p2, &rig, prm.pixels.x, prm.pixels.y)
	if !ok2 {
		pass_discard(&p1)
		ticket_abort(tk1)
		ticket_abort(tk2)
		return
	}
	e1, part1 := ticket_encode(tk1, p1.enc, p1.tex)
	e2, part2 := ticket_encode(tk2, p2.enc, p2.tex)
	if !testing.expectf(t, e1 == .None && e2 == .None && !part1 && !part2, "encode: %v %v", e1, e2) {
		pass_discard(&p1)
		pass_discard(&p2)
		ticket_abort(tk1)
		ticket_abort(tk2)
		return
	}
	testing.expect_value(t, ticket_submit(tk1, p1.cmd), Error.None)
	testing.expect_value(t, ticket_submit(tk2, p2.cmd), Error.None)
	_, inflight, live := registry_pending(&e.reg)
	testing.expect_value(t, inflight, 2)
	testing.expect_value(t, live, 2)

	// Only the first buffer is committed: the second ticket must stay live with its leases.
	img1, f1 := pass_finish(t, &p1)
	if f1 {
		check_page_zero(t, img1, 1)
	}
	if !retire_until(t, &e, 1) {
		return
	}
	testing.expect_value(t, e.reg.tickets_retired, 1)
	_, inflight, live = registry_pending(&e.reg)
	testing.expect_value(t, inflight, 1)
	testing.expect_value(t, live, 1)
	testing.expect_value(t, e.reg.live_leases, held2)
	img2, f2 := pass_finish(t, &p2)
	if f2 {
		check_page_zero(t, img2, 1)
	}
	if !retire_until(t, &e, 2) {
		return
	}
	testing.expect_value(t, e.reg.live_leases, 0)
	testing.expect_value(t, e.reg.live_tickets, 0)
}

// An encode failure after partial commands: the discarded buffer, the aborted ticket, no marked
// keys and no leaked lease.
@(test)
test_metal_partial_encode_failure :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig, Gpu_Inject{fail_encode_at = 2}) {
		return
	}
	defer rig_destroy(&rig)
	if !rig_gpu(t, &rig) {
		return
	}
	e: Env
	ok := env_init(t, &e, 5, rig_device(&rig))
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !gpu_reader(t, &e, &r) {
		return
	}
	defer reader_release(&r)
	prm := gpu_params(1)
	if !warm_frame(t, &rig, &e, &r, prm) {
		return
	}
	_, full := page_keys(&r, 0, 1)
	tk, err := reader_prepare(&r, &rig.gpu, prm, e.alloc)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	p: Pass
	pok := pass_begin(t, &p, &rig, prm.pixels.x, prm.pixels.y)
	if !pok {
		ticket_abort(tk)
		return
	}
	eerr, partial := ticket_encode(tk, p.enc, p.tex)
	testing.expect_value(t, eerr, Error.Injected)
	testing.expect(t, partial, "the failure came after the first span was encoded")
	pass_discard(&p)
	testing.expect(t, !painted(&e, full), "no key is marked painted by a failed encode")
	testing.expect(t, ticket_abort(tk))
	testing.expect_value(t, e.reg.live_tickets, 0)
	testing.expect_value(t, e.reg.live_leases, 0)
	testing.expect_value(t, e.reg.tickets_retired, 0)
}

// A terminal GPU error retires the ticket exactly like a success and frees its leases.
@(test)
test_metal_terminal_error_cleanup :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {
		return
	}
	defer rig_destroy(&rig)
	if !rig_gpu(t, &rig) {
		return
	}
	e: Env
	ok := env_init(t, &e, 5, rig_device(&rig))
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !gpu_reader(t, &e, &r) {
		return
	}
	defer reader_release(&r)
	prm := gpu_params(1)
	if !warm_frame(t, &rig, &e, &r, prm) {
		return
	}
	tk, err := reader_prepare(&r, &rig.gpu, prm, e.alloc)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	p: Pass
	pok := pass_begin(t, &p, &rig, prm.pixels.x, prm.pixels.y)
	if !pok {
		ticket_abort(tk)
		return
	}
	if eerr, partial := ticket_encode(tk, p.enc, p.tex); !testing.expectf(t, eerr == .None && !partial, "encode %v", eerr) {
		pass_discard(&p)
		ticket_abort(tk)
		return
	}
	testing.expect_value(t, ticket_submit(tk, p.cmd), Error.None)
	// The buffer is never committed, so its real handler never runs; the error is signalled by
	// the stand-in handler. The ticket is not abortable once submitted.
	testing.expect(t, !ticket_abort(tk), "a submitted ticket cannot be aborted")
	testing.expect_value(t, registry_retire_done(&e.reg), 0)
	ticket_complete_manual(tk, false)
	testing.expect_value(t, registry_retire_done(&e.reg), 1)
	testing.expect_value(t, e.reg.live_leases, 0)
	testing.expect_value(t, e.reg.live_tickets, 0)
	pass_discard(&p)
}

// ---------------------------------------------------------------------------
// Validation guards (finding 6)

@(test)
test_metal_validation_guards :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {
		return
	}
	defer rig_destroy(&rig)

	// gpu_init requires ready painters.
	pp0: paths.Painter
	tp0: text.Painter
	g: Gpu
	testing.expect_value(t, gpu_init(&g, rig_renderer(&rig), &pp0, &rig.tp), Error.Bad_Input)
	testing.expect_value(t, gpu_init(&g, rig_renderer(&rig), &rig.pp, &tp0), Error.Bad_Input)
	testing.expect(t, !g.ready)

	if !rig_gpu(t, &rig) {
		return
	}
	// A headless cache cannot feed a Metal frame: rejected before anything is requested.
	{
		eh: Env
		okh := env_init(t, &eh, 5)
		defer env_destroy(t, &eh)
		if !okh {
			return
		}
		rh: Reader
		if !gpu_reader(t, &eh, &rh) {
			return
		}
		defer reader_release(&rh)
		tkh, errh := reader_prepare(&rh, &rig.gpu, gpu_params(1), eh.alloc)
		testing.expectf(t, errh == .Metal && tkh == nil, "got %v", errh)
		testing.expect_value(t, len(reader_snapshot(&rh).demand), 0)
		testing.expect_value(t, eh.reg.live_tickets, 0)
	}
	// A ticket encodes once and a Metal ticket needs an encoded state and a command buffer.
	e: Env
	ok := env_init(t, &e, 5, rig_device(&rig))
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !gpu_reader(t, &e, &r) {
		return
	}
	defer reader_release(&r)
	prm := gpu_params(1)
	if !warm_frame(t, &rig, &e, &r, prm) {
		return
	}
	tk, err := reader_prepare(&r, &rig.gpu, prm, e.alloc)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	p: Pass
	pok := pass_begin(t, &p, &rig, prm.pixels.x, prm.pixels.y)
	if !pok {
		ticket_abort(tk)
		return
	}
	testing.expect_value(t, ticket_submit(tk, p.cmd), Error.Bad_Input) // not encoded yet
	eerr, partial := ticket_encode(tk, p.enc, p.tex)
	testing.expectf(t, eerr == .None && !partial, "first encode: %v", eerr)
	_, full := page_keys(&r, 0, 1)
	testing.expect(t, painted(&e, full))
	again, apartial := ticket_encode(tk, p.enc, p.tex)
	testing.expectf(t, again == .Bad_Input && !apartial, "second encode: %v", again)
	testing.expect_value(t, ticket_submit(tk, nil), Error.Bad_Input) // Metal tickets need a buffer
	testing.expect_value(t, ticket_submit(tk, p.cmd), Error.None)
	testing.expect_value(t, ticket_submit(tk, p.cmd), Error.Bad_Input) // a second submit
	img, fok := pass_finish(t, &p)
	if fok {
		check_page_zero(t, img, 1)
	}
	retire_all(t, &e)
	testing.expect_value(t, e.reg.live_leases, 0)
}

// ---------------------------------------------------------------------------
// Poll with an upload error still notifies every subscriber (finding 7.2)

@(test)
test_metal_poll_error_still_notifies_subscribers :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {
		return
	}
	defer rig_destroy(&rig)
	e: Env
	ok := env_init(t, &e, 1, rig_device(&rig))
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r1, r2: Reader
	if !gpu_reader(t, &e, &r1) {
		return
	}
	defer reader_release(&r1)
	if !gpu_reader(t, &e, &r2) {
		return
	}
	defer reader_release(&r2)
	e.cache.fail_upload_at = 1
	tk, err := reader_prepare(&r1, nil, gpu_params(1), e.alloc)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	ticket_abort(tk)
	reader_take_dirty(&r1)
	reader_take_dirty(&r2)
	start := time.tick_now()
	saw_error := false
	for {
		n1, n2 := r1.notifications, r2.notifications
		processed, res := registry_poll(&e.reg)
		if res != .None {
			saw_error = true
			testing.expect(t, processed > 0, "an error batch still processed results")
			testing.expect(t, r1.notifications > n1 && r2.notifications > n2, "both subscribers were notified although the poll reported an error")
			testing.expect(t, reader_take_dirty(&r1) && reader_take_dirty(&r2))
		}
		if saw_error && pc.job_count(pc.cache_core(&e.cache)) == 0 {
			break
		}
		if time.duration_seconds(time.tick_since(start)) > 10 {
			testing.expect(t, false, "the injected upload failure was never reported")
			return
		}
		time.sleep(500 * time.Microsecond)
	}
	testing.expect(t, e.reg.polls >= 1)
}

// ---------------------------------------------------------------------------
// GPU-backed allocation rollback (finding 1): highlights, an active drag with its sentence
// preview and open stroke, and the placeholder label are all prepared under a failing allocator.

@(private = "file")
sweep_prepare :: proc(t: ^testing.T, resident_images: bool) {
	rig: Rig
	if !rig_init(t, &rig) {
		return
	}
	defer rig_destroy(&rig)
	if !rig_gpu(t, &rig) {
		return
	}
	e: Env
	ok := env_init(t, &e, 5, rig_device(&rig))
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	if !resident_images {
		fixture_close_gates(&e.fx, 0, 1, 2)
	}
	r: Reader
	if !gpu_reader(t, &e, &r) {
		return
	}
	defer reader_release(&r)
	prm := gpu_params(1)
	if resident_images && !warm_frame(t, &rig, &e, &r, prm) {
		return
	}
	rects := [1]page.Norm_Rect{{1000, 1000, 3000, 1500}}
	hs := [2]page.Page_Highlight {
		{id = 1, page = 0, rects = rects[:], rgba = {1, 0.5, 0, 0.4}},
		{id = 2, page = 1, rects = rects[:], rgba = {0, 0.5, 1, 0.4}},
	}
	if !testing.expect_value(t, reader_set_highlights(&r, hs[:]), Error.None) {
		return
	}
	reader_set_tool(&r, .Text_Drag)
	testing.expect(t, reader_mouse_down(&r, {125, 100}).consumed)
	testing.expect(t, reader_mouse_move(&r, {200, 200}).consumed)

	failures := 0
	succeeded := false
	prepared := e.reg.tickets_prepared
	for n in 1 ..= 600 {
		arm(&e.rd_fa, n)
		tk, err := reader_prepare(&r, &rig.gpu, prm, e.rd_alloc)
		failed := did_fail(&e.rd_fa)
		disarm(&e.rd_fa)
		if failed {
			failures += 1
			testing.expectf(t, err != .None && tk == nil, "n=%d: a failed allocation is reported and no ticket escapes (err %v)", n, err)
			testing.expect_value(t, e.reg.live_tickets, 0)
			testing.expect_value(t, e.reg.live_leases, 0)
			testing.expect_value(t, e.reg.tickets_prepared, prepared)
		} else {
			testing.expect_value(t, err, Error.None)
			if tk != nil {
				ticket_abort(tk)
			}
			succeeded = true
			break
		}
	}
	testing.expect(t, succeeded, "the sweep reached a prepare that needed no failed allocation")
	testing.expect(t, failures > 0, "the injector reached the GPU-backed prepare")
	testing.expect_value(t, e.reg.live_tickets, 0)
	testing.expect_value(t, e.reg.live_leases, 0)
}

@(test)
test_metal_prepare_allocation_rollback_placeholders :: proc(t: ^testing.T) {
	sweep_prepare(t, false)
}

@(test)
test_metal_prepare_allocation_rollback_images :: proc(t: ^testing.T) {
	sweep_prepare(t, true)
}
