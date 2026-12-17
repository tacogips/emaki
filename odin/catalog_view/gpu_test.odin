#+test
#+build darwin
package catalog_view

// Real Metal pixel evidence at 1x and 2x through the published Gekko gputest fixture.
// Covers: placeholder paper -> real thumbnail after the gated worker is released, exterior
// clear color outside a fractional pane with an inherited clip, an ordered translucent
// highlight, and a negative control proving the sampled regions are not all identical.
// Run with MTL_DEBUG_LAYER=1 (tests/catalog-view/check.py sets it).

import "base:intrinsics"
import "core:mem"
import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import grid "../page_catalog"
import page "../page"
import pc "../pdf_cache"
import rd "../pdf_reader"
import gfx "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"

GCLEAR :: [4]u8{51, 102, 153, 255}

GRig :: struct {
	fixture: gt.Fixture,
	pp:      paths.Painter,
	tp:      text.Painter,
	gpu:     rd.Gpu,
}

grig_init :: proc(t: ^testing.T, r: ^GRig) -> bool {
	if !testing.expect_value(t, gt.init(&r.fixture), gt.Status.Ok) {return false}
	if e := paths.painter_init(&r.pp, gt.renderer(&r.fixture)); !testing.expectf(t, e == .None, "paths.painter_init %v", e) {
		assert(gt.destroy(&r.fixture) == .Ok)
		return false
	}
	if e := text.painter_init(&r.tp, gt.renderer(&r.fixture)); !testing.expectf(t, e == .None, "text.painter_init %v", e) {
		paths.painter_destroy(&r.pp)
		assert(gt.destroy(&r.fixture) == .Ok)
		return false
	}
	if e := rd.gpu_init(&r.gpu, gt.renderer(&r.fixture), &r.pp, &r.tp); !testing.expectf(t, e == .None, "gpu_init %v", e) {
		text.painter_destroy(&r.tp)
		paths.painter_destroy(&r.pp)
		assert(gt.destroy(&r.fixture) == .Ok)
		return false
	}
	return true
}

grig_destroy :: proc(r: ^GRig) {
	rd.gpu_destroy(&r.gpu)
	text.painter_destroy(&r.tp)
	paths.painter_destroy(&r.pp)
	assert(gt.destroy(&r.fixture) == .Ok)
}

// Same as env_init but with the fixture's real Metal device behind the cache.
genv_init :: proc(t: ^testing.T, e: ^Env, count: u32, device: ^gfx.Device, capacity := 256) -> bool {
	e^ = {}
	mem.tracking_allocator_init(&e.tr, context.allocator)
	e.alloc = mem.tracking_allocator(&e.tr)
	e.fx.count = count
	e.fx.patches = true
	if res := pc.cache_init(&e.cache, pc.Cache_Config{max_entries = capacity, max_bytes = 256 * 1024 * 1024}, device, e.alloc); !testing.expectf(t, res == .None, "cache_init %v", res) {
		return false
	}
	if err := rd.registry_init(&e.reg, &e.cache, {}, e.alloc); !testing.expectf(t, err == .None, "registry_init %v", err) {
		pc.cache_shutdown(&e.cache)
		return false
	}
	e.ok = true
	return true
}

Readback :: struct {
	w, h: int,
	px:   []u8, // RGBA, temp allocated
}

// Metal can finish the command before the completion handler publishes
// its signal. Bound the wait by elapsed time, independent of CPU speed.
await_gpu_retirement :: proc(e: ^Env) {
	start := time.tick_now()
	for e.reg.live_tickets > 0 {
		rd.registry_retire_done(&e.reg)
		if e.reg.live_tickets == 0 || time.tick_since(start) >= 10 * time.Second {return}
		time.sleep(500 * time.Microsecond)
	}
}

draw :: proc(t: ^testing.T, r: ^GRig, e: ^Env, h: Handle, scale: int, label: string) -> (img: Readback, ok: bool) {
	id, perr := prepare(h, &r.gpu)
	if !testing.expect_value(t, perr, Error.None) {return}
	w, hh := 248 * scale, 200 * scale
	size := [2]int{w, hh}
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(&r.fixture, &color, size, .Private), gt.Status.Ok) {
		rd.frame_abort(id)
		return
	}
	defer assert(gt.release_color(&color) == .Ok)
	cmd: gt.Command
	if !testing.expect_value(t, gt.begin(&r.fixture, &cmd, &color, size), gt.Status.Ok) {
		rd.frame_abort(id)
		return
	}
	enc, st := gt.open(&cmd, .Clear, gfx.Clear_Color{0.2, 0.4, 0.6, 1})
	if !testing.expect_value(t, st, gt.Status.Ok) {
		assert(gt.discard(&cmd) == .Ok)
		rd.frame_abort(id)
		return
	}
	eerr, partial := rd.frame_encode(id, enc, gt.target(&color))
	if !testing.expectf(t, eerr == .None && !partial, "frame_encode %v partial %v", eerr, partial) {
		assert(gt.end(&cmd) == .Ok)
		assert(gt.discard(&cmd) == .Ok)
		rd.frame_abort(id)
		return
	}
	if !testing.expect_value(t, rd.frame_submit(id, gt.handle(&cmd)), rd.Error.None) {
		assert(gt.end(&cmd) == .Ok)
		assert(gt.discard(&cmd) == .Ok)
		rd.frame_abort(id)
		return
	}
	assert(gt.end(&cmd) == .Ok)
	staged := gt.stage_bgra(&cmd, size)
	assert(gt.commit(&cmd) == .Ok)
	defer assert(gt.close(&cmd) == .Ok)
	if !testing.expect_value(t, gt.wait(&cmd), gt.Status.Ok) || !testing.expect_value(t, staged, gt.Status.Ok) {
		return
	}
	bytes, read := gt.take_bgra(&cmd, context.temp_allocator)
	if !testing.expect_value(t, read, gt.Status.Ok) || !testing.expect_value(t, len(bytes), w * hh * 4) {
		return
	}
	for i := 0; i < len(bytes); i += 4 {
		bytes[i], bytes[i + 2] = bytes[i + 2], bytes[i]
	}
	await_gpu_retirement(e)
	// A completed command is not evidence that the registry has retired its
	// ticket. Do not let a successful readback hide a leaked frame or lease.
	if !testing.expect_value(t, e.reg.live_tickets, 0) {return}
	if !testing.expect_value(t, e.reg.live_leases, 0) {return}
	if dir := os.get_env("CATALOG_PIXELS", context.temp_allocator); dir != "" {
		path := fmt.tprintf("%s/%dx-%s.rgba", dir, scale, label)
		if !testing.expectf(t, os.write_entire_file(path, bytes) == nil, "capture %s", path) {
			return
		}
	}
	return Readback{w, hh, bytes}, true
}

px_at :: proc(img: Readback, scale: int, lx, ly: f64) -> [4]u8 {
	x, y := int(lx * f64(scale)), int(ly * f64(scale))
	o := 4 * (y * img.w + x)
	return {img.px[o], img.px[o + 1], img.px[o + 2], img.px[o + 3]}
}

close_to :: proc(a, b: [4]u8, tol: int) -> bool {
	for i in 0 ..< 4 {
		if abs(int(a[i]) - int(b[i])) > tol {return false}
	}
	return true
}

// Independent straight-alpha source-over reference for an opaque capture pixel.
gblend :: proc(dst: [4]u8, src: [4]f32) -> [4]u8 {
	out: [4]u8
	for i in 0 ..< 3 {
		v := src[i] * src[3] + (f32(dst[i]) / 255) * (1 - src[3])
		out[i] = u8(clamp(v * 255 + 0.5, 0, 255))
	}
	out[3] = 255
	return out
}

// Check the pixel oracle independently of a capture. In particular, an oracle
// that ignores alpha or overlay order must not make the GPU comparisons pass.
@(test)
test_gpu_blend_reference_controls :: proc(t: ^testing.T) {
	base := [4]u8{0, 0, 0, 255}
	red := [4]f32{1, 0, 0, 0.5}
	blue := [4]f32{0, 0, 1, 0.5}
	red_then_blue := gblend(gblend(base, red), blue)
	blue_then_red := gblend(gblend(base, blue), red)
	testing.expect_value(t, gblend(base, red), [4]u8{128, 0, 0, 255})
	testing.expect_value(t, red_then_blue, [4]u8{64, 0, 128, 255})
	testing.expect_value(t, blue_then_red, [4]u8{128, 0, 64, 255})
	testing.expect(t, !close_to(red_then_blue, blue_then_red, 3), "reversed overlay order must fail the pixel comparison")
	testing.expect(t, !close_to(red_then_blue, base, 3), "missing overlays must fail the pixel comparison")
}

run_gpu_pixels :: proc(t: ^testing.T, scale: int) {
	rig: GRig
	if !grig_init(t, &rig) {return}
	defer grig_destroy(&rig)
	env: Env
	if !genv_init(t, &env, 12, gfx.borrow_device(gt.renderer(&rig.fixture))) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ierr := init(&o, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	if !testing.expect_value(t, ierr, Error.None) {return}
	defer close(h)

	// Fractional pane inside the 248 x 200 target, clipped to a smaller inherited clip.
	pane := Bounds{10.5, 8.25, 200, 160}
	target := rd.Frame_Params {
		logical = {248, 200},
		pixels  = {248 * scale, 200 * scale},
		clip    = {10.5, 8.25, 150.5, 120.5},
	}
	testing.expect_value(t, set_card_size(h, 60), Error.None)
	testing.expect_value(t, set_viewport(h, pane, target), Error.None)
	testing.expect_value(t, set_range(h, grid.Page_Range{1, 12}), Error.None)
	s, _ := snapshot(h)
	if !testing.expect(t, len(s.cells) > 0 && s.cells[0].ok, "a laid out first cell") {return}
	cell := s.cells[0].rect
	// Snapshot slices expire on the next mutation, including prepare. Save the
	// scalar page identity before drawing instead of retaining the borrowed cell.
	pg0 := s.cells[0].page
	cx := pane.x + (cell.left + cell.right) / 2
	cy := pane.y + (cell.top + cell.bottom) / 2
	// A point inside cell 0's real image but below the inherited clip (the
	// clip ends at y=128.75, the cell image runs to y=168.25), plus one
	// outside the pane. Sampling cell 0 itself is what makes the pixels-clip
	// control fail this native test and not only the Python probes.
	clipped_pt := [2]f64{pane.x + 60, pane.y + 145}
	outside_pt := [2]f64{3, 3}

	// Placeholder: the worker is gated, so no real thumbnail yet.
	intrinsics.atomic_store(&env.fx.gate, true)
	// A failed capture must not leave the worker blocked when the deferred view and
	// cache cleanup run. Defers run in reverse order, so release it before close.
	defer intrinsics.atomic_store(&env.fx.gate, false)
	first, ok := draw(t, &rig, &env, h, scale, "paper")
	if !ok {return}
	placeholder := px_at(first, scale, cx, cy)
	testing.expectf(t, !close_to(placeholder, GCLEAR, 2), "placeholder paper differs from clear: %v", placeholder)
	testing.expectf(t, close_to(px_at(first, scale, outside_pt.x, outside_pt.y), GCLEAR, 2), "outside the pane is clear")
	testing.expectf(t, close_to(px_at(first, scale, clipped_pt.x, clipped_pt.y), GCLEAR, 2), "outside the inherited clip is clear")

	// Release the worker, let thumbnails land, and draw again.
	intrinsics.atomic_store(&env.fx.gate, false)
	if !settle(t, &env) {return}
	second, ok2 := draw(t, &rig, &env, h, scale, "image")
	if !ok2 {return}
	real := px_at(second, scale, cx, cy)
	testing.expectf(t, !close_to(real, GCLEAR, 2), "thumbnail is not clear: %v", real)
	testing.expectf(t, !close_to(real, placeholder, 3), "placeholder %v did not become a thumbnail %v", placeholder, real)
	testing.expectf(t, close_to(px_at(second, scale, outside_pt.x, outside_pt.y), GCLEAR, 2), "outside the pane stays clear")
	testing.expectf(t, close_to(px_at(second, scale, clipped_pt.x, clipped_pt.y), GCLEAR, 2), "outside the clip stays clear")

	// Focus starts on the first page of the requested range. Hovering that
	// same page must add the outer band without replacing the inset focus band.
	// Sample away from corners and use the page geometry shared by hit testing.
	band_x := pane.x + (cell.left + cell.right) / 2
	outer_y := pane.y + cell.top + 1
	inner_y := pane.y + cell.top + 4
	focus_color := [4]u8{0x31, 0x5f, 0xd4, 255}
	hover_color := [4]u8{0x19, 0x9c, 0x91, 255}
	testing.expectf(t, close_to(px_at(second, scale, band_x, inner_y), focus_color, 3), "initial focus band")
	pointer_move(h, {}, grid.Point{cx, cy})
	hovered, hok := draw(t, &rig, &env, h, scale, "hover")
	if !hok {return}
	testing.expectf(t, close_to(px_at(hovered, scale, band_x, outer_y), hover_color, 3), "hover outer band")
	testing.expectf(t, close_to(px_at(hovered, scale, band_x, inner_y), focus_color, 3), "focus remains inside hover")
	testing.expectf(t, !close_to(px_at(second, scale, band_x, outer_y), hover_color, 3), "hover negative control")
	pointer_leave(h)
	unhovered, uok := draw(t, &rig, &env, h, scale, "leave")
	if !uok {return}
	testing.expectf(t, close_to(px_at(unhovered, scale, band_x, outer_y), px_at(second, scale, band_x, outer_y), 3), "leaving removes hover")
	testing.expectf(t, close_to(px_at(unhovered, scale, band_x, inner_y), focus_color, 3), "leaving preserves focus")

	// A translucent highlight over the first page changes pixels inside the card only.
	hs := []page.Page_Highlight {
		{id = 1, page = pg0, rects = []page.Norm_Rect{{0, 0, u16(page.NORM_SCALE), u16(page.NORM_SCALE)}}, rgba = {1, 0, 0, 0.5}},
	}
	testing.expect_value(t, set_highlights(h, hs), Error.None)
	third, ok3 := draw(t, &rig, &env, h, scale, "red")
	if !ok3 {return}
	hl := px_at(third, scale, cx, cy)
	testing.expectf(t, hl[0] > real[0] && !close_to(hl, real, 8), "highlight tint %v over %v", hl, real)
	// Check the actual blend, not merely that the red channel increased. This
	// catches an opaque fill and a wrong alpha as well as a missing overlay.
	hl_want := gblend(real, [4]f32{1, 0, 0, 127.0 / 255})
	testing.expectf(t, close_to(hl, hl_want, 3), "highlight blend %v, expected %v", hl, hl_want)
	testing.expect(t, !close_to(hl_want, [4]u8{255, 0, 0, 255}, 3), "opaque highlight control differs")
	testing.expectf(t, close_to(px_at(third, scale, outside_pt.x, outside_pt.y), GCLEAR, 2), "highlight does not leak outside")
	// Two overlapping records must retain input order. Both are translucent, so
	// reversing them produces a different, independently calculated pixel.
	blue := page.Page_Highlight{id = 2, page = pg0, rects = []page.Norm_Rect{{1500, 1000, 9500, 9000}}, rgba = {0, 0, 1, 0.5}}
	pair := [2]page.Page_Highlight{hs[0], blue}
	red_color := [4]f32{1, 0, 0, 127.0 / 255}
	blue_color := [4]f32{0, 0, 1, 127.0 / 255}
	testing.expect_value(t, set_highlights(h, pair[:]), Error.None)
	forward, fok := draw(t, &rig, &env, h, scale, "forward")
	if !fok {return}
	fp := px_at(forward, scale, cx, cy)
	fwant := gblend(gblend(real, red_color), blue_color)
	testing.expectf(t, close_to(fp, fwant, 3), "red then blue: got %v want %v", fp, fwant)
	pair[0], pair[1] = pair[1], pair[0]
	testing.expect_value(t, set_highlights(h, pair[:]), Error.None)
	reverse, rok := draw(t, &rig, &env, h, scale, "reverse")
	if !rok {return}
	rp := px_at(reverse, scale, cx, cy)
	rwant := gblend(gblend(real, blue_color), red_color)
	testing.expectf(t, close_to(rp, rwant, 3), "blue then red: got %v want %v", rp, rwant)
	testing.expectf(t, !close_to(fp, rp, 8), "order control must distinguish %v from %v", fp, rp)
	// Compare each real capture to the wrong reference as well as to its
	// matching reference. These controls fail if ordering or either overlay
	// disappears, even when a capture differs from the unpainted image.
	testing.expectf(t, !close_to(fp, rwant, 3), "forward capture rejects reversed order")
	testing.expectf(t, !close_to(rp, fwant, 3), "reverse capture rejects forward order")
	testing.expectf(t, !close_to(fp, gblend(real, red_color), 3), "forward capture rejects missing blue")
	testing.expectf(t, !close_to(rp, gblend(real, blue_color), 3), "reverse capture rejects missing red")
	testing.expectf(t, close_to(px_at(forward, scale, clipped_pt.x, clipped_pt.y), GCLEAR, 2), "forward highlights respect inherited clip")
	testing.expectf(t, close_to(px_at(reverse, scale, clipped_pt.x, clipped_pt.y), GCLEAR, 2), "ordered highlights respect inherited clip")
	// The selection stroke is open and is painted over the highlights. Use an
	// L-shaped capture so the absent closing diagonal has an independent control.
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	lasso_base, lbok := draw(t, &rig, &env, h, scale, "base")
	if !lbok {return}
	left := pane.x + cell.left
	top := pane.y + cell.top
	width := cell.right - cell.left
	height := cell.bottom - cell.top
	a := grid.Point{left + width * 0.2, top + height * 0.2}
	b := grid.Point{left + width * 0.8, top + height * 0.2}
	c := grid.Point{left + width * 0.8, top + height * 0.65}
	down := pointer_down(h, a)
	if !testing.expect(t, down.capture.serial != 0, "lasso capture armed") {return}
	pointer_move(h, down.capture, b)
	pointer_move(h, down.capture, c)
	lasso, lok := draw(t, &rig, &env, h, scale, "stroke")
	if !lok {return}
	// Search a small neighborhood on the horizontal segment to tolerate sample
	// coverage at fractional logical coordinates. The center of the implied
	// diagonal is far from both real segments and must remain unchanged.
	changed := false
	stroke_over_highlight := false
	// Independent HSLA(0.58, 0.8, 0.5, 0.9) conversion. A fully
	// covered sample must match source-over applied to the highlighted pixel;
	// a stroke drawn underneath the highlights cannot satisfy this control.
	stroke_color := [4]f32{0.1, 0.516, 0.9, 0.9}
	for dy in -2 ..= 2 {
		for dx in -2 ..= 2 {
			x := (a.x + b.x) / 2 + f64(dx) / f64(scale)
			y := a.y + f64(dy) / f64(scale)
			baseline := px_at(lasso_base, scale, x, y)
			actual := px_at(lasso, scale, x, y)
			if !close_to(actual, baseline, 3) {
				changed = true
			}
			want := gblend(baseline, stroke_color)
			if !close_to(want, baseline, 8) && close_to(actual, want, 6) {
				stroke_over_highlight = true
			}
		}
	}
	testing.expect(t, changed, "open lasso visibly overlays highlighted page")
	testing.expect(t, stroke_over_highlight, "lasso source-over color is above highlights")
	diagonal_x, diagonal_y := (a.x + c.x) / 2, (a.y + c.y) / 2
	testing.expectf(t, close_to(px_at(lasso, scale, diagonal_x, diagonal_y), px_at(lasso_base, scale, diagonal_x, diagonal_y), 3), "lasso has no closing edge")
	testing.expectf(t, close_to(px_at(lasso, scale, clipped_pt.x, clipped_pt.y), GCLEAR, 2), "lasso respects inherited clip")
	// Extend the stroke through the bottom of the inherited clip so the
	// second capture distinguishes a clipped endpoint from a missing segment.
	pointer_move(h, down.capture, grid.Point{c.x, top + height * 0.90})
	_, extended := draw(t, &rig, &env, h, scale, "clipped")
	if !extended {return}
	cancelled := cancel(h)
	testing.expect(t, cancelled.release_capture, "cancel releases lasso capture")
	after_cancel, acok := draw(t, &rig, &env, h, scale, "cancel")
	if !acok {return}
	for dy in -2 ..= 2 {
		for dx in -2 ..= 2 {
			x := (a.x + b.x) / 2 + f64(dx) / f64(scale)
			y := a.y + f64(dy) / f64(scale)
			testing.expectf(t, close_to(px_at(after_cancel, scale, x, y), px_at(lasso_base, scale, x, y), 3), "cancel removes lasso stroke")
		}
	}
	// Letterbox and inter-card gutter: switch every page to a 2:1 landscape
	// aspect so the fitted image (120x60) is centered in the 120x160 cell.
	// The cell allocation above and below the fitted image, and the 8pt
	// gutter between row 0 and row 1, must stay clear while the fitted
	// image itself paints its known patches. The second capture then cuts
	// the inherited clip through the fitted image: the clipped portion of
	// the real image must be clear, the portion inside the clip unchanged.
	testing.expect_value(t, set_highlights(h, nil), Error.None)
	env.fx.landscape = true
	pane2 := Bounds{10.5, 8.25, 200, 180}
	target2 := rd.Frame_Params {
		logical = {248, 200},
		pixels  = {248 * scale, 200 * scale},
		clip    = {10.5, 8.25, 200, 180},
	}
	testing.expect_value(t, set_viewport(h, pane2, target2), Error.None)
	for _ in 0 ..< 3 {
		wid, werr := prepare(h, nil)
		if !testing.expect_value(t, werr, Error.None) {return}
		testing.expect(t, rd.frame_abort(wid))
		if !settle(t, &env) {return}
	}
	s2, _ := snapshot(h)
	if !testing.expect(t, len(s2.cells) > 0 && s2.cells[0].ok, "letterbox cell laid out") {return}
	fit := s2.cells[0].rect
	pg1 := s2.cells[0].page
	fcx := pane2.x + (fit.left + fit.right) / 2
	fcy := pane2.y + (fit.top + fit.bottom) / 2
	lb_top := [2]f64{fcx, pane2.y + fit.top / 2}
	lb_bot := [2]f64{fcx, pane2.y + (fit.bottom + 160) / 2}
	gutter_pt := [2]f64{fcx, pane2.y + 164}
	patch_want := [4]u8{96, 64, u8(120 + pg1 % 64), 255}
	scope, sok2 := draw(t, &rig, &env, h, scale, "letterbox")
	if !sok2 {return}
	testing.expectf(t, close_to(px_at(scope, scale, fcx, fcy), patch_want, 3), "fitted landscape image patch: %v want %v", px_at(scope, scale, fcx, fcy), patch_want)
	testing.expectf(t, close_to(px_at(scope, scale, lb_top.x, lb_top.y), GCLEAR, 2), "top letterbox is clear: %v", px_at(scope, scale, lb_top.x, lb_top.y))
	testing.expectf(t, close_to(px_at(scope, scale, lb_bot.x, lb_bot.y), GCLEAR, 2), "bottom letterbox is clear: %v", px_at(scope, scale, lb_bot.x, lb_bot.y))
	testing.expectf(t, close_to(px_at(scope, scale, gutter_pt.x, gutter_pt.y), GCLEAR, 2), "inter-card gutter is clear: %v", px_at(scope, scale, gutter_pt.x, gutter_pt.y))
	target3 := target2
	target3.clip = {10.5, 8.25, 200, 100}
	testing.expect_value(t, set_viewport(h, pane2, target3), Error.None)
	scope_clip, sok3 := draw(t, &rig, &env, h, scale, "letterbox-clip")
	if !sok3 {return}
	clipped_img := [2]f64{fcx, pane2.y + fit.bottom - 5}
	testing.expectf(t, close_to(px_at(scope_clip, scale, fcx, fcy), patch_want, 3), "image inside clip unchanged")
	testing.expectf(t, close_to(px_at(scope_clip, scale, clipped_img.x, clipped_img.y), GCLEAR, 2), "clipped portion of fitted image is clear: %v", px_at(scope_clip, scale, clipped_img.x, clipped_img.y))
	testing.expectf(t, close_to(px_at(scope_clip, scale, lb_bot.x, lb_bot.y), GCLEAR, 2), "letterbox below clip stays clear")
	testing.expectf(t, close_to(px_at(scope_clip, scale, gutter_pt.x, gutter_pt.y), GCLEAR, 2), "gutter below clip stays clear")

	// Negative control: the clear region and the card are genuinely different evidence.
	testing.expect(t, !close_to(hl, GCLEAR, 2), "control: card is not clear")
}

@(test)
test_gpu_pixels_1x :: proc(t: ^testing.T) {
	run_gpu_pixels(t, 1)
}

@(test)
test_gpu_pixels_2x :: proc(t: ^testing.T) {
	run_gpu_pixels(t, 2)
}

// A failed pass must never publish a paint or strand the thumbnail lease.
// The encoder may already reference ticket resources. Discard before abort.
@(test)
test_catalog_gpu_failure_recovery :: proc(t: ^testing.T) {
	run_gpu_recovery(t, false)
}

@(test)
test_catalog_generation_replacement :: proc(t: ^testing.T) {
	run_gpu_recovery(t, true)
}

run_gpu_recovery :: proc(t: ^testing.T, replace: bool) {
	rig: GRig
	if !grig_init(t, &rig) {return}
	defer grig_destroy(&rig)
	e: Env
	if !genv_init(t, &e, 12, gfx.borrow_device(gt.renderer(&rig.fixture)), 1) {return}
	defer env_destroy(t, &e)
	o: Owner
	h, err := init(&o, &e.reg, env_source(&e), DEFAULT_LIMITS, e.alloc)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(h)
	params := rd.Frame_Params{logical = {248, 200}, pixels = {248, 200}, clip = {0, 0, 248, 200}}
	testing.expect_value(t, set_viewport(h, {0, 0, 248, 200}, params), Error.None)
	testing.expect_value(t, set_range(h, {1, 2}), Error.None)
	warm, werr := prepare(h, nil)
	if !testing.expect_value(t, werr, Error.None) {return}
	testing.expect(t, rd.frame_abort(warm))
	if !settle(t, &e) {return}
	s, _ := snapshot(h)
	if !testing.expect_value(t, len(s.wanted), 1) {return}
	key := s.wanted[0]
	core := pc.cache_core(&e.cache)
	before := pc.inspect(core, key)
	if !testing.expect_value(t, before.lookup, pc.Lookup.Ready) {return}
	check_idle :: proc(t: ^testing.T, e: ^Env) {
		testing.expect_value(t, e.reg.live_tickets, 0)
		testing.expect_value(t, e.reg.live_leases, 0)
		testing.expect_value(t, rd.registry_frames(&e.reg), 0)
	}

	rig.gpu.inject.fail_step_at = rig.gpu.steps + 1
	failed, ferr := prepare(h, &rig.gpu)
	rig.gpu.inject.fail_step_at = 0
	if !testing.expect_value(t, ferr, Error.Injected) {
		if ferr == .None {rd.frame_abort(failed)}
		return
	}
	check_idle(t, &e)
	stale := warm
	sizes := [2][2]int{{247, 200}, {248, 200}}
	for size in sizes {
		id, perr := prepare(h, &rig.gpu)
		if !testing.expect_value(t, perr, Error.None) {return}
		testing.expect(t, !rd.frame_abort(stale))
		testing.expect_value(t, e.reg.live_leases, 1)
		{
			defer testing.expect(t, rd.frame_abort(id))
			color: gt.Color
			if !testing.expect_value(t, gt.make_color(&rig.fixture, &color, size, .Private), gt.Status.Ok) {return}
			defer assert(gt.release_color(&color) == .Ok)
			cmd: gt.Command
			if !testing.expect_value(t, gt.begin(&rig.fixture, &cmd, &color, size), gt.Status.Ok) {return}
			defer assert(gt.discard(&cmd) == .Ok)
			enc, st := gt.open(&cmd, .Clear, {})
			if !testing.expect_value(t, st, gt.Status.Ok) {return}
			defer assert(gt.end(&cmd) == .Ok)
			rig.gpu.inject.fail_encode_at = 2
			result, partial := rd.frame_encode(id, enc, gt.target(&color))
			rig.gpu.inject.fail_encode_at = 0
			if size == params.pixels {
				testing.expect_value(t, result, rd.Error.Injected)
				testing.expect(t, partial, "partial span must require command discard")
			} else {
				testing.expect_value(t, result, rd.Error.Bad_Input)
				testing.expect(t, !partial)
			}
			testing.expect_value(t, rd.frame_submit(id, gt.handle(&cmd)), rd.Error.Bad_Input)
		}
		stale = id
		check_idle(t, &e)
		obs := pc.inspect(core, key)
		testing.expect_value(t, obs.generation, before.generation)
		testing.expect(t, !obs.painted)
	}
	// Hold both command buffers uncommitted until the owner is gone. Each
	// ticket must keep its own lease even after replacement under the same key.
	colors: [2]gt.Color
	cmds: [2]gt.Command
	ids: [2]rd.Frame_Id
	submitted := 0
	defer {
		for i in 0 ..< submitted {
			assert(gt.commit(&cmds[i]) == .Ok)
		}
		for i in 0 ..< submitted {
			testing.expect_value(t, gt.wait(&cmds[i]), gt.Status.Ok)
			assert(gt.close(&cmds[i]) == .Ok)
			assert(gt.release_color(&colors[i]) == .Ok)
		}
		await_gpu_retirement(&e)
		check_idle(t, &e)
		for i in 0 ..< submitted {
			_, live := rd.frame_status(ids[i])
			testing.expect(t, !live)
		}
	}
	for i in 0 ..< len(ids) {
		id, perr := prepare(h, &rig.gpu)
		if !testing.expect_value(t, perr, Error.None) {return}
		defer if submitted == i {rd.frame_abort(id)}
		ids[i] = id
		if replace && i == 0 {
			// One cache entry. Cycle through page 2 and back using ordinary
			// demand while the first ticket still owns page 1's original image.
			for step in 0 ..< 2 {
				pg := u32(2 - step)
				if !testing.expect_value(t, set_range(h, {pg, pg + 1}), Error.None) {return}
				tmp, terr := prepare(h, nil)
				if !testing.expect_value(t, terr, Error.None) {return}
				testing.expect(t, rd.frame_abort(tmp))
				if !settle(t, &e) {return}
				if step == 0 {
					testing.expect_value(t, pc.inspect(core, key).lookup, pc.Lookup.Missing)
				}
			}
			next := pc.inspect(core, key)
			if !testing.expect_value(t, next.lookup, pc.Lookup.Ready) {return}
			testing.expect(t, next.generation > before.generation && !next.painted)
			testing.expect_value(t, e.reg.live_leases, 1)
		}
		color, cmd := &colors[i], &cmds[i]
		if !testing.expect_value(t, gt.make_color(&rig.fixture, color, params.pixels, .Private), gt.Status.Ok) {return}
		defer if submitted == i {assert(gt.release_color(color) == .Ok)}
		if !testing.expect_value(t, gt.begin(&rig.fixture, cmd, color, params.pixels), gt.Status.Ok) {return}
		defer if submitted == i {assert(gt.discard(cmd) == .Ok)}
		enc, st := gt.open(cmd, .Clear, {})
		if !testing.expect_value(t, st, gt.Status.Ok) {return}
		defer assert(gt.end(cmd) == .Ok)
		result, partial := rd.frame_encode(id, enc, gt.target(color))
		if !testing.expect_value(t, result, rd.Error.None) {return}
		testing.expect(t, !partial)
		if replace && i == 0 {
			testing.expect(t, !pc.inspect(core, key).painted, "old ticket must not mark replacement")
		}
		again, wrote := rd.frame_encode(id, enc, gt.target(color))
		testing.expect_value(t, again, rd.Error.Bad_Input)
		testing.expect(t, !wrote)
		if !testing.expect_value(t, rd.frame_submit(id, gt.handle(cmd)), rd.Error.None) {return}
		submitted += 1
		testing.expect_value(t, rd.frame_submit(id, gt.handle(cmd)), rd.Error.Bad_Input)
		testing.expect(t, !rd.frame_abort(id))
	}
	testing.expect(t, pc.inspect(core, key).painted)
	testing.expect(t, close(h))
	testing.expect(t, !close(h))
	testing.expect_value(t, e.reg.live_leases, 2)
	testing.expect_value(t, e.reg.live_tickets, 2)
	testing.expect_value(t, rd.registry_frames(&e.reg), 2)
	testing.expect_value(t, rd.registry_retire_done(&e.reg), 0)
}
