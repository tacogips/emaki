#+build darwin
#+test
package emaki_strip_window

// Offscreen Metal readback matrix: asymmetric rounded pixel dimensions, Japanese glyph ink
// against a shaped reference mask, distinct column titles, focus change, overview and stack
// treatment, and guard pixels outside a fractional host clip with a nonzero origin. Same
// production composition and encode path as gpu_test.odin; no window, no GUI.

import "core:testing"
import gm "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import strip "../strip"
import gest "../strip_gesture"

Gpu_Fixture :: struct {
	renderer: gm.Renderer,
	gt:       Gpu_Text,
	host:     Host,
	probes:   [3]Probe,
	m:        Metrics_In,
	ready:    bool,
}

// A host with three equal Japanese-titled panes at the given logical size and scale. The
// pixel dimensions round up, so a fractional size gives an asymmetric device extent.
fixture_make :: proc(t: ^testing.T, w, hgt, scale: f64, titles: [3]string, clip: Maybe(gest.Rect)) -> ^Gpu_Fixture {
	f := new(Gpu_Fixture)
	if err := gm.renderer_init(&f.renderer); !testing.expectf(t, err == "", "renderer_init: %s", err) {
		if len(err) > 0 {
			delete(err)
		}
		free(f)
		return nil
	}
	if e := gtext.painter_init(&f.gt.tp, &f.renderer); !testing.expectf(t, e == .None, "painter_init: %v", e) {
		gm.renderer_destroy(&f.renderer)
		free(f)
		return nil
	}
	env := Env {
		user = &f.gt,
		text = Text_Backend{user = &f.gt, make = gpu_text_make, destroy = gpu_text_destroy},
	}
	cfg := host_default_config()
	cfg.clip = clip
	if !testing.expect_value(t, host_init(&f.host, env, cfg), Host_Status.Ok) {
		gtext.painter_destroy(&f.gt.tp)
		gm.renderer_destroy(&f.renderer)
		free(f)
		return nil
	}
	f.m = Metrics_In {
		width    = w,
		height   = hgt,
		scale    = scale,
		pixel_w  = int(w * scale + 0.5),
		pixel_h  = int(hgt * scale + 0.5),
		revision = 2,
	}
	host_resize(&f.host, f.m, 0)
	for i in 0 ..< 3 {
		f.probes[i].logs = make([dynamic]Probe_Log)
		f.probes[i].host = &f.host
		f.probes[i].label = "本文"
		_, st := host_add_pane(
			&f.host,
			Registration{kind = .Custom, title = titles[i], width = strip.proportion(1, 3), user = &f.probes[i], ops = probe_ops()},
			0,
		)
		if !testing.expect_value(t, st, Host_Status.Ok) {
			fixture_free(f)
			return nil
		}
	}
	f.ready = true
	return f
}

fixture_free :: proc(f: ^Gpu_Fixture) {
	_ = host_destroy(&f.host)
	for i in 0 ..< 3 {
		delete(f.probes[i].logs)
	}
	gtext.painter_destroy(&f.gt.tp)
	gm.renderer_destroy(&f.renderer)
	free(f)
	free_all(context.temp_allocator)
}

fixture_render :: proc(t: ^testing.T, f: ^Gpu_Fixture, seq: u32) -> (Image, bool) {
	return render_offscreen(t, &f.host, &f.renderer, &f.gt.tp, f.m, seq)
}

pixel :: proc(img: Image, px, py: int) -> [3]int {
	cx := min(max(px, 0), img.w - 1)
	cy := min(max(py, 0), img.h - 1)
	i := 4 * (cy * img.w + cx)
	return {int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
}

// Number of pixels in a device rectangle near a color.
count_near :: proc(img: Image, x0, y0, x1, y1: int, c: [3]int, tol: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, img.h) {
		for x in max(x0, 0) ..< min(x1, img.w) {
			if near(pixel(img, x, y), c, tol) {
				n += 1
			}
		}
	}
	return n
}

// Bright title ink pixels in a device rectangle.
ink_count :: proc(img: Image, x0, y0, x1, y1: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, img.h) {
		for x in max(x0, 0) ..< min(x1, img.w) {
			p := pixel(img, x, y)
			if p[0] > 180 && p[1] > 180 && p[2] > 180 {
				n += 1
			}
		}
	}
	return n
}

// Pixels of a device rectangle that are not near a color.
count_not_near :: proc(img: Image, x0, y0, x1, y1: int, c: [3]int, tol: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, img.h) {
		for x in max(x0, 0) ..< min(x1, img.w) {
			if !near(pixel(img, x, y), c, tol) {
				n += 1
			}
		}
	}
	return n
}

// Positions where the bright-ink mask of a box at x = xa differs from the box at x = xb.
mask_diff :: proc(img: Image, xa, xb, width, y1: int) -> int {
	n := 0
	for y in 0 ..< y1 {
		for x in 0 ..< width {
			pa, pb := pixel(img, xa + x, y), pixel(img, xb + x, y)
			a := pa[0] > 180 && pa[1] > 180 && pa[2] > 180
			b := pb[0] > 180 && pb[1] > 180 && pb[2] > 180
			if a != b {
				n += 1
			}
		}
	}
	return n
}

// Pixels of a shaped reference line whose alpha is at least half, plus its device size.
reference_ink :: proc(text: string, scale: f64) -> (count, w, h: int, ok: bool) {
	line: gtext.Line
	if gtext.line_init(&line, text, "", TITLE_SIZE) != .None {
		return
	}
	defer gtext.line_destroy(&line)
	bm: gtext.Bitmap
	if gtext.rasterize(&bm, &line, TITLE_COLOR, {scale, scale}) != .None {
		return
	}
	defer gtext.bitmap_destroy(&bm)
	for y in 0 ..< bm.height {
		for x in 0 ..< bm.width {
			if bm.pixels[y * bm.stride + 4 * x + 3] >= 128 {
				count += 1
			}
		}
	}
	return count, bm.width, bm.height, true
}

@(test)
offscreen_asymmetric_rounding_and_title_ink :: proc(t: ^testing.T) {
	// 961.4 x 599.8 points at 1.5x round to 1442 x 900 device pixels (non-proportional).
	f := fixture_make(t, 961.4, 599.8, 1.5,{"編集", "図形", "概要"}, nil)
	if f == nil {
		return
	}
	defer fixture_free(f)
	testing.expect_value(t, f.m.pixel_w, 1442)
	testing.expect_value(t, f.m.pixel_h, 900)
	_ = host_command(&f.host, strip.cmd_focus_column(0), 0)
	host_focus(&f.host, true, 0)
	img, ok := fixture_render(t, f, 1)
	if !ok {
		return
	}
	testing.expect_value(t, img.w, 1442)
	testing.expect_value(t, img.h, 900)
	// The titles are distinct strings, so their ink differs column to column; each header
	// holds ink and the ink agrees in magnitude with the shaped reference mask.
	third := img.w / 3
	hdr_h := int(24 * 1.5)
	ink: [3]int
	for col in 0 ..< 3 {
		ink[col] = ink_count(img, col * third, 0, (col + 1) * third, hdr_h)
		testing.expectf(t, ink[col] > 8, "column %d header paints title ink (%d)", col, ink[col])
	}
	ref_a, rw, rh, rok := reference_ink("編集", 1.5)
	if testing.expect(t, rok, "reference mask") {
		testing.expect(t, ref_a > 8)
		// Ink is bounded by the reference raster box (plus antialiasing slack) horizontally
		// from the 8 point header inset.
		x0 := int(8 * 1.5) - 2
		in_box := ink_count(img, x0, 0, x0 + rw + 4, hdr_h)
		testing.expectf(t, in_box > ref_a / 3 && in_box < ref_a * 3, "ink %d vs reference %d (%dx%d)", in_box, ref_a, rw, rh)
		// Nothing bright to the right of the reference box within the first header.
		beyond := ink_count(img, x0 + rw + 12, 0, third - 12, hdr_h)
		testing.expectf(t, beyond == 0, "ink beyond the title box: %d", beyond)
	}
	// Different titles render different ink: columns 1 and 2 are both plain headers with the
	// same geometry, so any difference between their title boxes comes from the glyphs.
	bx1 := int(f.probes[1].last.bounds.x * 1.5) + int(8 * 1.5)
	bx2 := int(f.probes[2].last.bounds.x * 1.5) + int(8 * 1.5)
	differing := mask_diff(img, bx1, bx2, rw + 4, hdr_h)
	testing.expectf(t, differing > 8, "rendered titles differ: %d pixels", differing)
	// The same box compared with itself is identical (the comparison is not noise).
	testing.expect_value(t, mask_diff(img, bx1, bx1, rw + 4, hdr_h), 0)
	// Pane interiors at asymmetric rounding remain pane fill away from borders.
	for col in 0 ..< 3 {
		got := pixel(img, col * third + third / 2, 450)
		testing.expectf(t, near(got, PANE_FILL, 8), "column %d interior %v", col, got)
	}
	testing.expect_value(t, tc_pin_count(&f.host.cache), 0)
}

@(test)
offscreen_focus_change_moves_the_focus_header :: proc(t: ^testing.T) {
	f := fixture_make(t, 960, 600, 2, {"編集", "図形", "概要"}, nil)
	if f == nil {
		return
	}
	defer fixture_free(f)
	host_focus(&f.host, true, 0)
	_ = host_command(&f.host, strip.cmd_focus_column(0), 0)
	a, ok := fixture_render(t, f, 1)
	if !ok {
		return
	}
	focus := bytes_of(HEADER_FOCUS_COLOR)
	plain := bytes_of(HEADER_COLOR)
	testing.expect(t, near(pixel(a, 20, 6), focus, 6), "the first header is the focus color")
	// Column bands come from the delivered placements (2x device pixels).
	band :: proc(f: ^Gpu_Fixture, col: int) -> (x0, x1: int) {
		b := f.probes[col].last.bounds
		return int(b.x * 2), int((b.x + b.width) * 2)
	}
	c0x0, c0x1 := band(f, 0)
	c1x0, c1x1 := band(f, 1)
	f0 := count_near(a, c0x0, 0, c0x1, 48, focus, 6)
	f1 := count_near(a, c1x0, 0, c1x1, 48, focus, 6)
	p1 := count_near(a, c1x0, 0, c1x1, 48, plain, 6)
	testing.expectf(t, f0 > 500 && f1 == 0 && p1 > 500, "focus on column 0: %d / %d, plain %d", f0, f1, p1)
	_ = host_command(&f.host, strip.cmd_focus_column(1), 10)
	// Settle any animation: render until the focus header is under column 1 (bounded).
	moved := false
	for seq in u32(2) ..< 40 {
		img, ok2 := fixture_render(t, f, seq)
		if !ok2 {
			return
		}
		n1 := count_near(img, c1x0, 0, c1x1, 48, focus, 6)
		n0 := count_near(img, c0x0, 0, c0x1, 48, focus, 6)
		if n1 > 500 && n0 == 0 {
			moved = true
			break
		}
	}
	testing.expect(t, moved, "the focus header followed the focus command")
}

@(test)
offscreen_overview_and_stack_treatment :: proc(t: ^testing.T) {
	f := fixture_make(t, 960, 600, 2, {"編集", "図形", "概要"}, nil)
	if f == nil {
		return
	}
	defer fixture_free(f)
	host_focus(&f.host, true, 0)
	_ = host_command(&f.host, strip.cmd_focus_column(0), 0)
	base, ok := fixture_render(t, f, 1)
	if !ok {
		return
	}
	div := bytes_of(DIVIDER_COLOR)
	base_div := count_near(base, 0, 0, base.w, base.h, div, 4)
	// Stack: consuming the right neighbor into the focused column adds a stack divider.
	testing.expect_value(t, host_command(&f.host, strip.cmd_consume_right_into_focused(), 5), Host_Status.Ok)
	// The first frame starts a 180 ms interpolation at the old full height.
	// Render at 16 ms intervals until the divider reaches its final position.
	for seq in u32(2) ..< 14 {
		if _, drawn := fixture_render(t, f, seq); !drawn {return}
	}
	stacked, ok2 := fixture_render(t, f, 14)
	if !ok2 {
		return
	}
	st_div := count_near(stacked, 0, 0, stacked.w, stacked.h, div, 4)
	testing.expectf(t, st_div > base_div, "stack divider pixels %d > %d", st_div, base_div)
	// Overview: the header treatment changes to the overview colors.
	_ = host_command(&f.host, strip.cmd_toggle_overview(45), 209)
	ov_hdr := bytes_of(HEADER_OVERVIEW_COLOR)
	ov_focus := bytes_of(HEADER_OVERVIEW_FOCUS_COLOR)
	seen := false
	for seq in u32(15) ..< 60 {
		img, ok3 := fixture_render(t, f, seq)
		if !ok3 {
			return
		}
		n := count_near(img, 0, 0, img.w, img.h, ov_hdr, 4) + count_near(img, 0, 0, img.w, img.h, ov_focus, 4)
		if n > 200 {
			seen = true
			break
		}
	}
	testing.expect(t, seen, "overview header colors appear")
}

@(test)
offscreen_fractional_host_clip_guards_outside_pixels :: proc(t: ^testing.T) {
	// Nonzero origin and fractional extent: x 100.5..500.25, y 40.25..300.75 points at 2x.
	clip := gest.Rect{100.5, 40.25, 399.75, 260.5}
	f := fixture_make(t, 960, 600, 2, {"編集", "図形", "概要"}, clip)
	if f == nil {
		return
	}
	defer fixture_free(f)
	host_focus(&f.host, true, 0)
	img, ok := fixture_render(t, f, 1)
	if !ok {
		return
	}
	// Inside the clip the pane fill is present; outside (two pixels beyond each edge) no
	// pane fill and no header ink escapes.
	inside := pixel(img, 300 * 2, 150 * 2)
	testing.expectf(t, near(inside, PANE_FILL, 8), "inside the clip: %v", inside)
	bg := bytes_of(BG_COLOR)
	// Outward rounding of the 2x clip [201, 1000.5) by [80.5, 601.5).
	cx0, cx1 := 201, 1001
	cy0, cy1 := 80, 602
	guards := [?][2]int{{cx0 - 3, 200}, {cx1 + 3, 200}, {300, cy0 - 3}, {300, cy1 + 3}, {cx0 - 3, cy0 - 3}, {cx1 + 3, cy1 + 3}}
	for g in guards {
		got := pixel(img, g.x, g.y)
		testing.expectf(t, near(got, bg, 6), "guard pixel %v outside the clip is %v, want clear color %v", g, got, bg)
	}
	// Everything outside the clip (beyond a 2 pixel antialiasing margin) is exactly the clear
	// color: no pane fill, header, border, divider or glyph ink escapes the host clip.
	testing.expect_value(t, count_not_near(img, 0, 0, img.w, cy0 - 2, bg, 2), 0)
	testing.expect_value(t, count_not_near(img, 0, cy1 + 2, img.w, img.h, bg, 2), 0)
	testing.expect_value(t, count_not_near(img, 0, 0, cx0 - 2, img.h, bg, 2), 0)
	testing.expect_value(t, count_not_near(img, cx1 + 2, 0, img.w, img.h, bg, 2), 0)
	// Outside the clip rows contain no pane fill at all.
	testing.expect_value(t, count_near(img, 0, 0, img.w, cy0 - 2, PANE_FILL, 8), 0)
	testing.expect_value(t, count_near(img, 0, cy1 + 2, img.w, img.h, PANE_FILL, 8), 0)
	testing.expect_value(t, count_near(img, 0, 0, cx0 - 2, img.h, PANE_FILL, 8), 0)
	testing.expect_value(t, count_near(img, cx1 + 2, 0, img.w, img.h, PANE_FILL, 8), 0)
}
