#+build darwin
package render_consumer

// External consumer of the exported painter API with a real offscreen Metal renderer.
// Private BGRA8Unorm target, blit to an aligned shared buffer, waitUntilCompleted, status
// check, BGRA to RGBA decode, painter_complete. 1x and 2x, dark and light. Flat-interior
// probes use opaque colors so equality is exact up to rounding; edges are only probed away
// from antialiasing (at least one pixel from the analytic boundary).

import "core:testing"
import "core:fmt"
import "core:time"
import cv "../.."
import ci "../../interaction"
import gm "../../../../vendor/gekko/metal"
import paths "../../../../vendor/gekko/paths"
import MTL "vendor:darwin/Metal"
import NS "core:sys/darwin/Foundation"

W :: 360
H :: 260

DARK_BG :: ci.Hsla{0.62, 0.12, 0.11, 1}
LIGHT_BG :: ci.Hsla{0.6, 0.2, 0.98, 1}

Image :: struct {
	w, h: int,
	px:   []u8,
}

align256 :: proc(v: int) -> int {
	return (v + 255) / 256 * 256
}

Fixture :: struct {
	r:     gm.Renderer,
	chart: ci.Chart,
	p:     cv.Painter,
	rev:   u64, // content revision counter for inputs that pass content_rev = 0
}

fixture_init :: proc(t: ^testing.T, f: ^Fixture, dark: bool, rows: int) -> bool {
	if err := gm.renderer_init(&f.r); !testing.expectf(t, err == "", "renderer_init: %s", err) {
		delete(err)
		return false
	}
	if !testing.expect_value(t, ci.chart_init(&f.chart, context.allocator), ci.Status.Ok) {
		gm.renderer_destroy(&f.r)
		return false
	}
	if !testing.expect_value(t, cv.painter_init(&f.p, &f.r, context.allocator, cv.default_painter_config()), cv.Status.Ok) {
		ci.chart_destroy(&f.chart)
		gm.renderer_destroy(&f.r)
		return false
	}
	cv.painter_attach(&f.p, &f.chart)
	ci.chart_set_theme(&f.chart, dark ? ci.theme_dark() : ci.theme_light())
	cfg := ci.default_config()
	cfg.height = 200
	_ = ci.chart_set_config(&f.chart, cfg)
	_ = ci.chart_set_bounds(&f.chart, {10, 40, W - 20, 200}, {W, H})
	set_rows(&f.chart, rows, 0)
	return true
}

// Replaces the chart data with `rows` buckets of two series. `shift` changes the values.
set_rows :: proc(c: ^ci.Chart, rows, shift: int) {
	series := make([]ci.Series_In, 2, context.temp_allocator)
	series[0] = {label = "入力", color = {0.58, 0.7, 0.55, 1}}
	series[1] = {label = "出力", color = {0.08, 0.8, 0.55, 1}}
	buckets := make([]ci.Bucket_In, rows, context.temp_allocator)
	for i in 0 ..< rows {
		vals := make([]f64, 2, context.temp_allocator)
		vals[0] = f64(10 + (i + shift) % 7 * 10)
		vals[1] = f64(5 + (i + shift) % 5 * 8)
		buckets[i] = {label = "日", values = vals}
	}
	_ = ci.chart_set_data(c, series, buckets)
}

fixture_destroy :: proc(f: ^Fixture) {
	cv.painter_close(&f.p, true)
	cv.painter_detach(&f.chart)
	cv.painter_destroy(&f.p)
	ci.chart_destroy(&f.chart)
	gm.renderer_destroy(&f.r)
}

// ---------------------------------------------------------------------------
// Rendering

// One staged, encoded and committed frame that has not been waited for.
Submission :: struct {
	tok:    cv.Token,
	cmd:    ^MTL.CommandBuffer,
	tex:    ^MTL.Texture,
	buffer: ^MTL.Buffer,
	pw, ph: int,
	stride: int,
}

make_target :: proc(f: ^Fixture, pw, ph: int) -> ^MTL.Texture {
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(gm.PIXEL_FORMAT, NS.UInteger(pw), NS.UInteger(ph), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	return f.r.device->newTextureWithDescriptor(td)
}

clear_color :: proc(h: ci.Hsla) -> MTL.ClearColor {
	c := ci.hsla_to_rgba(h)
	return MTL.ClearColor{f64(c[0]), f64(c[1]), f64(c[2]), f64(c[3])}
}

// Appends the blit that copies `tex` into a fresh shared buffer, then commits `cmd`.
commit_readback :: proc(t: ^testing.T, f: ^Fixture, cmd: ^MTL.CommandBuffer, tex: ^MTL.Texture, pw, ph: int) -> (buffer: ^MTL.Buffer, stride: int) {
	stride = align256(4 * pw)
	buffer = f.r.device->newBufferWithLength(NS.UInteger(stride * ph), MTL.ResourceOptions{})
	if !testing.expect(t, buffer != nil) {
		return nil, stride
	}
	blit := cmd->blitCommandEncoder()
	blit->copyFromTexture(tex, 0, 0, MTL.Origin{0, 0, 0}, MTL.Size{NS.UInteger(pw), NS.UInteger(ph), 1}, buffer, 0, NS.UInteger(stride), NS.UInteger(stride * ph))
	blit->endEncoding()
	cmd->commit()
	return buffer, stride
}

decode :: proc(buffer: ^MTL.Buffer, pw, ph, stride: int) -> Image {
	bytes := ([^]byte)(buffer->contents())[:stride * ph]
	img := Image {
		w  = pw,
		h  = ph,
		px = make([]u8, pw * ph * 4, context.temp_allocator),
	}
	for y in 0 ..< ph {
		for x in 0 ..< pw {
			o, d := y * stride + 4 * x, 4 * (y * pw + x)
			img.px[d + 0], img.px[d + 1], img.px[d + 2], img.px[d + 3] = bytes[o + 2], bytes[o + 1], bytes[o], bytes[o + 3]
		}
	}
	return img
}

// Stages `in_` on `p`, encodes it into a private target and commits it together with the
// readback blit. The caller owns the autorelease pool for the lifetime of the submission and
// must call finish_frame or abandon_frame. content_rev 0 asks for a fresh revision.
submit_frame :: proc(t: ^testing.T, f: ^Fixture, p: ^cv.Painter, in_: cv.Scene_Input, scale: f64, clear: ci.Hsla) -> (sub: Submission, ok: bool) {
	in2 := in_
	if in2.content_rev == 0 {
		f.rev += 1
		in2.content_rev = f.rev
	}
	pw, ph := int(W * scale), int(H * scale)
	target := paths.Target {
		logical = {W, H},
		pixels  = {pw, ph},
	}
	tok, st := cv.painter_prepare(p, in2, target)
	if !testing.expect_value(t, st, cv.Status.Ok) {
		return
	}
	tex := make_target(f, pw, ph)
	if !testing.expect(t, tex != nil) {
		_ = cv.painter_discard(p, tok)
		return
	}
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	rpd->colorAttachments()->object(0)->setTexture(tex)
	cmd := f.r.queue->commandBuffer()
	if !testing.expect_value(t, cv.painter_encode_pass(p, tok, cmd, rpd, clear_color(clear), 1), cv.Status.Ok) {
		_ = cv.painter_discard(p, tok) // a no-op when the failed encode already retired it
		tex->release()
		return
	}
	buffer, stride := commit_readback(t, f, cmd, tex, pw, ph)
	if buffer == nil {
		_ = cv.painter_observe(p, 0, false, false) // never committed: abandon the attempt
		tex->release()
		return
	}
	return Submission{tok = tok, cmd = cmd, tex = tex, buffer = buffer, pw = pw, ph = ph, stride = stride}, true
}

// Waits for the submission, retires the generation with painter_complete and decodes it.
finish_frame :: proc(t: ^testing.T, p: ^cv.Painter, sub: Submission) -> (img: Image, ok: bool) {
	sub.cmd->waitUntilCompleted()
	good := sub.cmd->status() == .Completed
	testing.expectf(t, good, "command status %v", sub.cmd->status())
	testing.expect_value(t, cv.painter_complete(p, sub.tok, good), cv.Status.Ok)
	if good {
		testing.expect(t, cv.painter_idle(p), "retired after completion")
		img = decode(sub.buffer, sub.pw, sub.ph, sub.stride)
	}
	sub.buffer->release()
	sub.tex->release()
	return img, good
}

// Waits for the GPU and releases the objects without retiring the frame (timeout paths).
abandon_frame :: proc(sub: Submission) {
	sub.cmd->waitUntilCompleted()
	sub.buffer->release()
	sub.tex->release()
}

render_input :: proc(t: ^testing.T, f: ^Fixture, in_: cv.Scene_Input, scale: f64, clear: ci.Hsla) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	sub, sok := submit_frame(t, f, &f.p, in_, scale, clear)
	if !sok {
		return
	}
	return finish_frame(t, &f.p, sub)
}

// The chart on a plain background.
chart_input :: proc(f: ^Fixture, dark: bool) -> cv.Scene_Input {
	return cv.Scene_Input{chart = &f.chart, background = dark ? DARK_BG : LIGHT_BG, has_background = true}
}

render :: proc(t: ^testing.T, f: ^Fixture, scale: f64, dark: bool) -> (img: Image, ok: bool) {
	return render_input(t, f, chart_input(f, dark), scale, dark ? DARK_BG : LIGHT_BG)
}

// ---------------------------------------------------------------------------
// Pixel helpers

pixel :: proc(img: Image, lx, ly, scale: f64) -> [3]int {
	x := min(max(int(lx * scale), 0), img.w - 1)
	y := min(max(int(ly * scale), 0), img.h - 1)
	i := 4 * (y * img.w + x)
	return {int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
}

color_differs :: proc(a, b: [3]int, tol: int) -> bool {
	for i in 0 ..< 3 {
		if abs(a[i] - b[i]) > tol {
			return true
		}
	}
	return false
}

rgb8 :: proc(h: ci.Hsla) -> [3]int {
	c := ci.hsla_to_rgba(h)
	return {int(c[0] * 255 + 0.5), int(c[1] * 255 + 0.5), int(c[2] * 255 + 0.5)}
}

// `top` composited over an opaque `base`, with an extra opacity factor.
blend8 :: proc(base: [3]int, top: ci.Hsla, opacity: f32 = 1) -> [3]int {
	c := ci.hsla_to_rgba(top)
	a := c[3] * opacity
	out: [3]int
	for i in 0 ..< 3 {
		out[i] = int(f32(base[i]) * (1 - a) + c[i] * 255 * a + 0.5)
	}
	return out
}

// Counts pixels in a box that differ from the background pixel.
ink :: proc(img: Image, x0, y0, x1, y1, scale: f64, bg: [3]int) -> int {
	n := 0
	for y := max(int(y0 * scale), 0); y < int(y1 * scale) && y < img.h; y += 1 {
		for x := max(int(x0 * scale), 0); x < int(x1 * scale) && x < img.w; x += 1 {
			i := 4 * (y * img.w + x)
			if color_differs({int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}, bg, 12) {
				n += 1
			}
		}
	}
	return n
}

// Pixels of a logical box that differ between two images by more than tol.
diff_box :: proc(a, b: Image, x0, y0, x1, y1, scale: f64, tol: int) -> int {
	n := 0
	for y := max(int(y0 * scale), 0); y < int(y1 * scale) && y < a.h; y += 1 {
		for x := max(int(x0 * scale), 0); x < int(x1 * scale) && x < a.w; x += 1 {
			i := 4 * (y * a.w + x)
			if color_differs({int(a.px[i]), int(a.px[i + 1]), int(a.px[i + 2])}, {int(b.px[i]), int(b.px[i + 1]), int(b.px[i + 2])}, tol) {
				n += 1
			}
		}
	}
	return n
}

Box :: struct {
	x0, y0, x1, y1: f64,
}

box_of :: proc(r: [4]f32) -> Box {
	return Box{f64(r[0]), f64(r[1]), f64(r[0] + r[2]), f64(r[1] + r[3])}
}

// Pixels that differ between the images and lie outside every excluded logical box. Each
// box is padded by two device pixels: its fractional, antialiased edges bleed into the
// neighboring pixels whose centers lie just outside the box.
diff_outside :: proc(a, b: Image, scale: f64, tol: int, excluded_in: []Box) -> int {
	pad := 2.0 / scale
	n := 0
	for y in 0 ..< min(a.h, b.h) {
		for x in 0 ..< min(a.w, b.w) {
			lx, ly := (f64(x) + 0.5) / scale, (f64(y) + 0.5) / scale
			skip := false
			for e in excluded_in {
				if lx >= e.x0 - pad && lx < e.x1 + pad && ly >= e.y0 - pad && ly < e.y1 + pad {
					skip = true
					break
				}
			}
			if skip {
				continue
			}
			i := 4 * (y * a.w + x)
			if color_differs({int(a.px[i]), int(a.px[i + 1]), int(a.px[i + 2])}, {int(b.px[i]), int(b.px[i + 1]), int(b.px[i + 2])}, tol) {
				n += 1
			}
		}
	}
	return n
}

// ---------------------------------------------------------------------------
// Stacked chart

@(test)
test_render_matrix :: proc(t: ^testing.T) {
	for dark in ([2]bool{true, false}) {
		for scale in ([2]f64{1, 2}) {
			f: Fixture
			if !fixture_init(t, &f, dark, 12) {
				return
			}
			img, ok := render(t, &f, scale, dark)
			if ok {
				bg := pixel(img, 2, 2, scale)
				testing.expect(t, !color_differs(bg, rgb8(dark ? DARK_BG : LIGHT_BG), 2), "the clear color reaches the target")
				// Clear color reaches the target edge: corners are the background.
				testing.expect(t, !color_differs(bg, pixel(img, W - 2, H - 2, scale), 2), "uniform background outside the chart")
				// The chart region draws segments and labels.
				testing.expect(t, ink(img, 10, 40, W - 10, 240, scale, bg) > 500, "chart ink at this scale")

				sc, st := ci.chart_scene(&f.chart)
				testing.expect_value(t, st, ci.Status.Ok)
				// Clip sentinels: nothing is drawn outside the chart bounds.
				bx0, by0 := f64(sc.bounds.x), f64(sc.bounds.y)
				bx1, by1 := bx0 + f64(sc.bounds.width), by0 + f64(sc.bounds.height)
				testing.expect_value(t, ink(img, 0, 0, bx0 - 1, H, scale, bg), 0)
				testing.expect_value(t, ink(img, bx1 + 1, 0, W, H, scale, bg), 0)
				testing.expect_value(t, ink(img, 0, 0, W, by0 - 1, scale, bg), 0)
				testing.expect_value(t, ink(img, 0, by1 + 1, W, H, scale, bg), 0)
				probe_segments(t, &f, img, scale, bg)

				stats := cv.painter_stats(&f.p)
				testing.expect(t, stats.draw_runs > 0, "draw runs are counted")
				testing.expect_value(t, stats.draw_runs, stats.quad_draws + stats.path_draws + stats.text_draws)
				testing.expect_value(t, stats.pool_exhausted, u64(0))
			}
			fixture_destroy(&f)
		}
	}
}

// Flat interiors match the series colors, the topmost segment is rounded and the base is
// square.
probe_segments :: proc(t: ^testing.T, f: ^Fixture, img: Image, scale: f64, bg: [3]int) {
	sc, st := ci.chart_scene(&f.chart)
	if !testing.expect_value(t, st, ci.Status.Ok) {
		return
	}
	px, py := f64(sc.plot.x), f64(sc.plot.y)
	radius := f64(ci.chart_config(&f.chart).bar_corner_radius)
	checked := false
	for col in sc.columns {
		if len(col.segments) < 2 {
			continue
		}
		top, low := col.segments[0], col.segments[0]
		for seg in col.segments {
			if seg.rect.y < top.rect.y {
				top = seg
			}
			if seg.rect.y + seg.rect.height > low.rect.y + low.rect.height {
				low = seg
			}
		}
		if top.series_index == low.series_index || !(top.rect.width > 8) || !(top.rect.height > 8) || !(low.rect.height > 8) {
			continue
		}
		// Flat interiors (the centers of both segments) within 2 of the exact series color.
		for seg in ([2]type_of(top){top, low}) {
			want := rgb8(ci.chart_series_color(&f.chart, seg.series_index))
			got := pixel(img, px + f64(seg.rect.x + seg.rect.width / 2), py + f64(seg.rect.y + seg.rect.height / 2), scale)
			testing.expectf(t, !color_differs(got, want, 2), "series %d interior %v want %v", seg.series_index, got, want)
		}
		// The base is square at its bottom-left corner.
		low_color := rgb8(ci.chart_series_color(&f.chart, low.series_index))
		corner := pixel(img, px + f64(low.rect.x) + 0.5, py + f64(low.rect.y + low.rect.height) - 0.5, scale)
		testing.expectf(t, !color_differs(corner, low_color, 3), "square base corner %v want %v", corner, low_color)
		// The topmost segment is rounded at its top-left corner when a radius is configured.
		if radius >= 3 && top.is_topmost {
			top_color := rgb8(ci.chart_series_color(&f.chart, top.series_index))
			tc := pixel(img, px + f64(top.rect.x) + 0.5, py + f64(top.rect.y) + 0.5, scale)
			testing.expectf(t, color_differs(tc, top_color, 6), "rounded top corner %v must not be the series color %v", tc, top_color)
		}
		checked = true
		break
	}
	testing.expect(t, checked, "a column with two segments exists")
	_ = bg
}

// Hover changes only the hovered slot (wash) and the tooltip panel; moving it to another
// slot in the same scene moves the wash; the panel is opaque in its corners.
@(test)
test_hover_wash_tooltip_and_transfer :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_init(t, &f, true, 12) {
			return
		}
		defer fixture_destroy(&f)
		base, ok := render(t, &f, scale, true)
		if !ok {
			return
		}
		sc0, _ := ci.chart_scene(&f.chart)
		if !testing.expect(t, len(sc0.columns) >= 6) {
			return
		}
		plot := sc0.plot
		ca, cb := sc0.columns[1], sc0.columns[len(sc0.columns) - 2]
		ax := f64(plot.x + ca.slot_x + ca.slot_width / 2)
		bx := f64(plot.x + cb.slot_x + cb.slot_width / 2)
		hy := f64(plot.y + plot.height * 0.9)
		slot_a := Box{f64(plot.x + ca.slot_x), f64(plot.y), f64(plot.x + ca.slot_x + ca.slot_width), f64(plot.y + plot.height)}
		slot_b := Box{f64(plot.x + cb.slot_x), f64(plot.y), f64(plot.x + cb.slot_x + cb.slot_width), f64(plot.y + plot.height)}

		_ = ci.chart_dispatch(&f.chart, ci.Move{pos = {ax, hy}})
		hov_a, ok_a := render(t, &f, scale, true)
		scene_a, _ := ci.chart_scene(&f.chart)
		if !ok_a || !testing.expect(t, scene_a.tooltip.active, "hover opens the tooltip") {
			return
		}
		tip_a := box_of({scene_a.tooltip.bounds.x, scene_a.tooltip.bounds.y, scene_a.tooltip.bounds.width, scene_a.tooltip.bounds.height})
		// Nothing outside the hovered slot and the panel changed.
		testing.expect_value(t, diff_outside(base, hov_a, scale, 2, []Box{slot_a, tip_a}), 0)
		// The wash itself is visible in the slot (outside the panel and the bars' own color).
		changed := diff_box(base, hov_a, slot_a.x0, slot_a.y0, slot_a.x1, slot_a.y1, scale, 2)
		testing.expect(t, changed > 0, "the hovered slot is washed")
		// The four inset corners of the panel carry the (opaque) tooltip background.
		th := ci.chart_theme(&f.chart)
		tb := scene_a.tooltip.bounds
		for corner in ([4][2]f64{{5, 5}, {f64(tb.width) - 5, 5}, {5, f64(tb.height) - 5}, {f64(tb.width) - 5, f64(tb.height) - 5}}) {
			cx, cy := f64(tb.x) + corner.x, f64(tb.y) + corner.y
			// Over whatever the unhovered image shows there (opaque panels hide it).
			want := blend8(pixel(base, cx, cy, scale), th.tooltip_bg)
			got := pixel(hov_a, cx, cy, scale)
			testing.expectf(t, !color_differs(got, want, 6), "tooltip corner %v want %v", got, want)
		}

		// Same scene, other slot: the old wash is gone and the new one appears.
		_ = ci.chart_dispatch(&f.chart, ci.Move{pos = {bx, hy}})
		hov_b, ok_b := render(t, &f, scale, true)
		scene_b, _ := ci.chart_scene(&f.chart)
		if !ok_b || !testing.expect(t, scene_b.tooltip.active) {
			return
		}
		tip_b := box_of({scene_b.tooltip.bounds.x, scene_b.tooltip.bounds.y, scene_b.tooltip.bounds.width, scene_b.tooltip.bounds.height})
		testing.expect_value(t, diff_outside(base, hov_b, scale, 2, []Box{slot_b, tip_b}), 0)
		testing.expect(t, diff_box(base, hov_b, slot_b.x0, slot_b.y0, slot_b.x1, slot_b.y1, scale, 2) > 0, "the new slot is washed")

		// Leaving restores the exact base image (tooltip and wash disappear together).
		_ = ci.chart_dispatch(&f.chart, ci.Leave{})
		gone, ok_g := render(t, &f, scale, true)
		if ok_g {
			testing.expect_value(t, diff_outside(base, gone, scale, 0, nil), 0)
		}
	}
}

// A hidden series stays in the legend at 0.42 opacity and leaves the plot.
@(test)
test_hidden_series_legend_opacity :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_init(t, &f, true, 12) {
			return
		}
		defer fixture_destroy(&f)
		_, tog := ci.chart_toggle_series(&f.chart, 0)
		testing.expect(t, tog)
		img, ok := render(t, &f, scale, true)
		if !ok {
			return
		}
		sc, _ := ci.chart_scene(&f.chart)
		if !testing.expect(t, len(sc.legend) == 2) {
			return
		}
		bg := rgb8(DARK_BG)
		for it in sc.legend {
			// The swatch is an 8 point disc at the left of the item rectangle.
			sx := f64(it.rect.x) + f64(ci.SWATCH) / 2
			sy := f64(it.rect.y) + f64(ci.LINE_HEIGHT) / 2
			color := ci.chart_series_color(&f.chart, it.series)
			want := blend8(bg, color, it.visible ? 1 : 0.42)
			got := pixel(img, sx, sy, scale)
			testing.expectf(t, !color_differs(got, want, 3), "legend swatch %d (visible %v) %v want %v", it.series, it.visible, got, want)
		}
	}
}

// ---------------------------------------------------------------------------
// Gauges

DONUT_ARC :: ci.Hsla{0.1, 0.9, 0.5, 1}
GAUGE_TRACK :: ci.Hsla{0.6, 0.1, 0.4, 1}

donut_with :: proc(fraction, size, stroke: f32, line_cap: ci.Line_Cap) -> ci.Donut {
	d := ci.donut_make(fraction, ci.theme_dark())
	ci.donut_set_size(&d, size)
	ci.donut_set_stroke(&d, stroke)
	d.line_cap = line_cap
	d.has_fill = true
	d.fill_color = DONUT_ARC
	d.track_color = GAUGE_TRACK
	return d
}

render_donut :: proc(t: ^testing.T, f: ^Fixture, d: ci.Donut, scale: f64) -> (Image, bool) {
	items := [1]cv.Donut_Item{{x = 20, y = 20, d = d}}
	in_ := cv.Scene_Input {
		background     = DARK_BG,
		has_background = true,
		donuts         = items[:],
	}
	return render_input(t, f, in_, scale, DARK_BG)
}

// Donut of size 100, stroke 12 at (20, 20): center (70, 70), ring radius 44 (38 to 50).
// The sweep is clockwise from noon.
@(test)
test_donut_gauge_pixels :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 0) {
		return
	}
	defer fixture_destroy(&f)
	arc, trk, bg := rgb8(DONUT_ARC), rgb8(GAUGE_TRACK), rgb8(DARK_BG)
	expect_px :: proc(t: ^testing.T, img: Image, scale: f64, x, y: f64, want: [3]int, what: string) {
		got := pixel(img, x, y, scale)
		testing.expectf(t, !color_differs(got, want, 3), "%s at (%v, %v): %v want %v", what, x, y, got, want)
	}
	for scale in ([2]f64{1, 2}) {
		// A quarter turn: arc in the top-right quadrant, track elsewhere, clear hole.
		for line_cap in ([3]ci.Line_Cap{.Butt, .Square, .Round}) {
			img, ok := render_donut(t, &f, donut_with(0.25, 100, 12, line_cap), scale)
			if !ok {
				continue
			}
			expect_px(t, img, scale, 95.5, 70.5, bg, "hole")
			expect_px(t, img, scale, 101.5, 39.5, arc, "arc midpoint")
			expect_px(t, img, scale, 38.5, 101.5, trk, "track bottom-left")
			expect_px(t, img, scale, 38.5, 38.5, trk, "track top-left")
			expect_px(t, img, scale, 101.5, 101.5, trk, "track bottom-right")
			expect_px(t, img, scale, 73.5, 26.5, arc, "arc just after noon")
			expect_px(t, img, scale, 114.5, 66.5, arc, "arc just before the end")
			// Caps: butt stops exactly at noon and 3 o'clock; square and round overshoot.
			over_start: [3]int = line_cap == .Butt ? trk : arc
			over_end: [3]int = line_cap == .Butt ? trk : arc
			expect_px(t, img, scale, 67.5, 26.5, over_start, "before noon")
			expect_px(t, img, scale, 114.5, 73.5, over_end, "beyond 3 o'clock")
			// The far corner of a square cap lies outside a round cap's circle.
			corner: [3]int = line_cap == .Square ? arc : trk
			expect_px(t, img, scale, 109.5, 75.5, corner, "cap corner")
		}

		// Zero: no arc at all, the seam at noon is track.
		zero, ok0 := render_donut(t, &f, donut_with(0, 100, 12, .Round), scale)
		if ok0 {
			expect_px(t, zero, scale, 73.5, 26.5, trk, "zero progress right of noon")
			expect_px(t, zero, scale, 67.5, 26.5, trk, "zero progress left of noon")
			expect_px(t, zero, scale, 101.5, 39.5, trk, "zero progress")
		}
		// Full: one closed arc, seamless at noon.
		full, ok1 := render_donut(t, &f, donut_with(1, 100, 12, .Round), scale)
		if ok1 {
			expect_px(t, full, scale, 73.5, 26.5, arc, "full right of noon")
			expect_px(t, full, scale, 67.5, 26.5, arc, "full left of noon")
			expect_px(t, full, scale, 38.5, 101.5, arc, "full bottom-left")
			expect_px(t, full, scale, 95.5, 70.5, bg, "full hole")
		}
		// An oversized stroke is clamped to 0.48 of the side: the ring covers radius 25.
		fat, ok2 := render_donut(t, &f, donut_with(0, 100, 1000, .Butt), scale)
		if ok2 {
			expect_px(t, fat, scale, 95.5, 70.5, trk, "clamped stroke reaches radius 25")
			expect_px(t, fat, scale, 70.5, 2.5, bg, "nothing outside the box")
		}
	}
}

// Nonfinite percentages and bars narrower than the readout: the frame still succeeds, the
// bar collapses cleanly and nothing is drawn outside the item box.
@(test)
test_quota_nonfinite_and_narrow :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 0) {
		return
	}
	defer fixture_destroy(&f)
	bg := DARK_BG
	bg8 := rgb8(bg)
	nan := transmute(f32)u32(0x7FC00000)
	inf := transmute(f32)u32(0x7F800000)
	lh := f64(ci.LINE_HEIGHT)
	for scale in ([2]f64{1, 2}) {
		for width in ([3]f32{300, 40, 12}) {
			for percent in ([3]f32{nan, inf, -inf}) {
				q := ci.quota_make(50, ci.theme_dark())
				q.percent = percent
				q.bar_height = 8
				items := [1]cv.Quota_Item{{rect = {20, 40, width, 0}, q = q}}
				in_ := cv.Scene_Input {
					background     = bg,
					has_background = true,
					quotas         = items[:],
				}
				img, ok := render_input(t, &f, in_, scale, bg)
				if !ok {
					continue
				}
				x1 := 20 + f64(width)
				what := fmt.tprintf("width %v percent %v at %vx", width, percent, scale)
				testing.expectf(t, ink(img, 0, 0, 19, H, scale, bg8) == 0, "ink left of the box: %s", what)
				testing.expectf(t, ink(img, x1 + 1, 0, W, H, scale, bg8) == 0, "ink right of the box: %s", what)
				testing.expectf(t, ink(img, 0, 0, W, 39, scale, bg8) == 0, "ink above the box: %s", what)
				testing.expectf(t, ink(img, 0, 40 + lh + 1, W, H, scale, bg8) == 0, "ink below the box: %s", what)
			}
		}
	}
}

// Quota track at (20, 40), width 300, bar 8: the pill spans y 44 to 52 (center 48).
@(test)
test_quota_gauge_pixels :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 0) {
		return
	}
	defer fixture_destroy(&f)
	fill, trk, bg := ci.Hsla{0.35, 0.8, 0.5, 1}, GAUGE_TRACK, DARK_BG
	// Edge rows share their pixel with the antialiased boundary at 1x, so they use a looser
	// tolerance that is still far below the fill/track contrast (a flat vertical cut fails).
	expect_px :: proc(t: ^testing.T, img: Image, scale: f64, x, y: f64, want: [3]int, what: string, tol: int = 3) {
		got := pixel(img, x, y, scale)
		testing.expectf(t, !color_differs(got, want, tol), "%s at (%v, %v): %v want %v", what, x, y, got, want)
	}
	for scale in ([2]f64{1, 2}) {
		for percent in ([4]f32{1, 50, 100, 0}) {
			q := ci.quota_make(percent, ci.theme_dark())
			q.has_fill = true
			q.fill_color = fill
			q.track_color = trk
			q.bar_height = 8
			items := [1]cv.Quota_Item{{rect = {20, 40, 300, 0}, q = q}}
			in_ := cv.Scene_Input {
				background     = bg,
				has_background = true,
				quotas         = items[:],
			}
			img, ok := render_input(t, &f, in_, scale, bg)
			if !ok {
				continue
			}
			dst: [32]u8
			readout_w := max(32, f64(cv.painter_text_width(&f.p, ci.quota_text(q, dst[:]), ci.TEXT_SIZE)))
			track_w := 300 - readout_w - 6
			frac := f64(ci.quota_fill_fraction(q))
			fw := track_w * frac
			top, mid := 44.5, 47.5
			fill8, trk8, bg8 := rgb8(fill), rgb8(trk), rgb8(bg)
			// The pill silhouette: its square corners are background.
			expect_px(t, img, scale, 20.25, top, bg8, "pill top-left corner", 8)
			expect_px(t, img, scale, 20 + track_w - 0.25, 51.5, bg8, "pill bottom-right corner", 8)
			switch percent {
			case 0:
				expect_px(t, img, scale, 22.5, mid, trk8, "no fill at zero")
			case 1:
				// Tiny: the fill is narrower than the cap radius.
				expect_px(t, img, scale, 21.5, mid, fill8, "tiny fill")
				expect_px(t, img, scale, 20 + fw + 3.5, mid, trk8, "track after a tiny fill")
				expect_px(t, img, scale, 20.25, top, bg8, "tiny fill stays inside the pill", 8)
			case 50:
				// Inside the fill near its end, the rounded right end excludes the top and
				// bottom rows (a flat vertical cut would still fill them there).
				expect_px(t, img, scale, 20 + fw - 4.5, mid, fill8, "half fill body")
				expect_px(t, img, scale, 20 + fw - 2.5, mid, fill8, "half fill center row near the end")
				expect_px(t, img, scale, 20 + fw - 0.75, top, trk8, "rounded fill end, top row", 8)
				expect_px(t, img, scale, 20 + fw - 0.75, 51.5, trk8, "rounded fill end, bottom row", 8)
				expect_px(t, img, scale, 20 + fw + 4.5, mid, trk8, "track after the fill")
				expect_px(t, img, scale, 22.5, mid, fill8, "half fill start")
			case 100:
				expect_px(t, img, scale, 20 + track_w - 1.5, mid, fill8, "full fill reaches the end")
				expect_px(t, img, scale, 20 + track_w - 0.25, top, bg8, "full fill keeps the rounded end", 8)
			}
		}
	}
}

// Threshold stops 15 / 35 / 65 classify the fill color; Used mode inverts; an explicit fill
// wins.
@(test)
test_quota_threshold_colors :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 0) {
		return
	}
	defer fixture_destroy(&f)
	th := ci.theme_dark()
	trk := GAUGE_TRACK
	Case :: struct {
		percent: f32,
		used:    bool,
		explicit: bool,
	}
	cases := [?]Case{{15, false, false}, {16, false, false}, {35, false, false}, {36, false, false}, {65, false, false}, {66, false, false}, {80, true, false}, {20, false, false}, {50, false, true}}
	quotas: [len(cases)]cv.Quota_Item
	for c, i in cases {
		q := ci.quota_make(c.percent, th)
		q.track_color = trk
		q.bar_height = 8
		if c.used {
			q.mode = .Used
		}
		if c.explicit {
			q.has_fill = true
			q.fill_color = DONUT_ARC
		}
		quotas[i] = cv.Quota_Item{rect = {20, 8 + f32(i) * 24, 300, 0}, q = q}
	}
	for scale in ([2]f64{1, 2}) {
		img, ok := render_input(t, &f, cv.Scene_Input{background = DARK_BG, has_background = true, quotas = quotas[:]}, scale, DARK_BG)
		if !ok {
			continue
		}
		colors: [len(cases)][3]int
		for it, i in quotas {
			colors[i] = blend8(rgb8(trk), ci.quota_fill_color(it.q))
			cy := f64(it.rect.y) + 8 // bar row center: the row is 16 high
			got := pixel(img, 20 + 3.5, cy - 0.5, scale)
			testing.expectf(t, !color_differs(got, colors[i], 3), "case %d (%v%%) %v want %v", i, cases[i].percent, got, colors[i])
		}
		// The stops separate the classes exactly at 15, 35 and 65.
		testing.expect(t, color_differs(colors[0], colors[1], 2), "15 and 16 are different classes")
		testing.expect(t, color_differs(colors[2], colors[3], 2), "35 and 36 are different classes")
		testing.expect(t, color_differs(colors[4], colors[5], 2), "65 and 66 are different classes")
		// 80 used leaves 20 remaining.
		testing.expect(t, !color_differs(colors[6], colors[7], 2), "Used 80 equals Remaining 20")
		testing.expect(t, !color_differs(colors[8], rgb8(DONUT_ARC), 2), "an explicit fill wins over the thresholds")
	}
}

// ---------------------------------------------------------------------------
// Japanese text

@(test)
test_japanese_text_has_ink :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 0) {
		return
	}
	defer fixture_destroy(&f)
	w := cv.painter_text_width(&f.p, "データがありません", 12)
	testing.expect(t, w > 12 * 4 && w < 12 * 12, "CoreText width of a nine-glyph Japanese label")
	testing.expect(t, cv.painter_text_width(&f.p, "日本語", 12) > cv.painter_text_width(&f.p, "ab", 12))
	// Subtract the identical empty plot without its caption. Grid lines and
	// legend text must not count as evidence of a rasterized Japanese label.
	for scale in ([2]f64{1, 2}) {
		cfg := ci.chart_config(&f.chart)
		cfg.empty_label = ""
		testing.expect_value(t, ci.chart_set_config(&f.chart, cfg), ci.Status.Ok)
		blank, ok := render(t, &f, scale, true)
		if !ok {return}
		cfg = ci.chart_config(&f.chart)
		cfg.empty_label = "データがありません"
		testing.expect_value(t, ci.chart_set_config(&f.chart, cfg), ci.Status.Ok)
		inked, good := render(t, &f, scale, true)
		if !good {return}
		sc, status := ci.chart_scene(&f.chart)
		testing.expect_value(t, status, ci.Status.Ok)
		testing.expect(t, sc.empty)
		cx := f64(sc.plot.x + sc.plot.width / 2)
		cy := f64(sc.plot.y + sc.plot.height / 2)
		changed := diff_box(blank, inked, cx - 70, cy - 12, cx + 70, cy + 12, scale, 12)
		testing.expectf(t, changed > int(50 * scale * scale), "caption at %vx changed only %d pixels", scale, changed)
	}
}

// 日 and 月 produce nonblank ink that differs from each other, from blank and from a
// missing-glyph control (an unassigned code point).
@(test)
test_japanese_glyph_ink_controls :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 0) {
		return
	}
	defer fixture_destroy(&f)
	texts := [4]string{"", "日", "月", "͸"}
	for scale in ([2]f64{1, 2}) {
		imgs: [4]Image
		good := true
		for text, i in texts {
			items := [1]cv.Text_Item{{text = text, x = 20, top = 20, height = 40, size = 28, color = {0, 0, 1, 1}, opacity = 1}}
			img, ok := render_input(t, &f, cv.Scene_Input{background = DARK_BG, has_background = true, texts = items[:]}, scale, DARK_BG)
			if !ok {
				good = false
				break
			}
			imgs[i] = img
		}
		if !good {
			continue
		}
		min_px := int(20 * scale * scale)
		nichi := diff_box(imgs[0], imgs[1], 10, 10, 80, 70, scale, 12)
		tsuki := diff_box(imgs[0], imgs[2], 10, 10, 80, 70, scale, 12)
		testing.expectf(t, nichi > min_px, "日 has ink: %d pixels", nichi)
		testing.expectf(t, tsuki > min_px, "月 has ink: %d pixels", tsuki)
		testing.expectf(t, diff_box(imgs[1], imgs[2], 10, 10, 80, 70, scale, 12) > min_px, "日 and 月 differ")
		testing.expectf(t, diff_box(imgs[1], imgs[3], 10, 10, 80, 70, scale, 12) > min_px, "日 differs from the missing-glyph control")
		testing.expectf(t, diff_box(imgs[2], imgs[3], 10, 10, 80, 70, scale, 12) > min_px, "月 differs from the missing-glyph control")
		// Nothing outside the text box.
		testing.expect_value(t, diff_outside(imgs[0], imgs[1], scale, 12, []Box{{10, 10, 80, 70}}), 0)
	}
}

// ---------------------------------------------------------------------------
// Lifetime and cost

@(test)
test_unretired_frame_blocks_reuse :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 4) {
		return
	}
	defer fixture_destroy(&f)
	target := paths.Target {
		logical = {W, H},
		pixels  = {W, H},
	}
	in_ := cv.Scene_Input {
		chart       = &f.chart,
		content_rev = 1,
	}
	tok, st := cv.painter_prepare(&f.p, in_, target)
	testing.expect_value(t, st, cv.Status.Ok)
	_, st2 := cv.painter_prepare(&f.p, in_, target)
	testing.expect_value(t, st2, cv.Status.Busy)
	testing.expect_value(t, cv.painter_destroy(&f.p), cv.Status.Busy)
	testing.expect_value(t, cv.painter_discard(&f.p, tok), cv.Status.Ok)
	_, st3 := cv.painter_prepare(&f.p, in_, target)
	testing.expect_value(t, st3, cv.Status.Ok)
}

// A frame that is committed and held keeps its own storage: replacing the chart data while
// the command runs neither blocks nor changes the pixels, a second prepare is Busy, and the
// painter is reusable only after completion.
@(test)
test_held_command_survives_chart_replacement :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_init(t, &f, true, 12) {
			return
		}
		defer fixture_destroy(&f)
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()

		base, ok := render(t, &f, scale, true)
		if !ok {
			return
		}
		sub, sok := submit_frame(t, &f, &f.p, chart_input(&f, true), scale, DARK_BG)
		if !sok {
			return
		}
		// While the command is in flight: replace the data, and try to stage again.
		set_rows(&f.chart, 5, 3)
		target := paths.Target {
			logical = {W, H},
			pixels  = {sub.pw, sub.ph},
		}
		_, busy := cv.painter_prepare(&f.p, chart_input(&f, true), target)
		testing.expect_value(t, busy, cv.Status.Busy)
		testing.expect(t, !cv.painter_idle(&f.p), "the held frame occupies the painter")
		held, hok := finish_frame(t, &f.p, sub)
		if !hok {
			return
		}
		testing.expect_value(t, diff_outside(base, held, scale, 0, nil), 0) // the old pixels
		fresh, fok := render(t, &f, scale, true)
		if fok {
			testing.expect(t, diff_box(base, fresh, 10, 40, W - 10, 240, scale, 6) > 100, "the replaced data renders differently")
		}
	}
}

// painter_complete: an error status keeps the frame (Faulted) until the drained close, a
// stale token is refused after retirement, and two painters never accept each other's
// tokens. painter_timeout faults an encoded frame the same way.
@(test)
test_complete_error_timeout_and_two_painters :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 6) {
		return
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	defer fixture_destroy(&f)

	p2 := new(cv.Painter)
	defer free(p2)
	cfg := cv.default_painter_config()
	cfg.scratch_bytes = 1 << 20
	if !testing.expect_value(t, cv.painter_init(p2, &f.r, context.allocator, cfg), cv.Status.Ok) {
		return
	}
	plain := cv.Scene_Input {
		background     = DARK_BG,
		has_background = true,
		fills          = []cv.Fill_Item{{rect = {10, 10, 100, 40}, color = DONUT_ARC}},
	}

	// Foreign tokens.
	target := paths.Target {
		logical = {W, H},
		pixels  = {W, H},
	}
	tok1, s1 := cv.painter_prepare(&f.p, chart_input(&f, true), target)
	tok2, s2 := cv.painter_prepare(p2, plain, target)
	testing.expect_value(t, s1, cv.Status.Ok)
	testing.expect_value(t, s2, cv.Status.Ok)
	testing.expect_value(t, cv.painter_discard(p2, tok1), cv.Status.Stale)
	testing.expect_value(t, cv.painter_discard(&f.p, tok2), cv.Status.Stale)
	testing.expect_value(t, cv.painter_discard(&f.p, tok1), cv.Status.Ok)
	testing.expect_value(t, cv.painter_discard(p2, tok2), cv.Status.Ok)

	// A completed token is stale afterwards.
	sub, ok := submit_frame(t, &f, &f.p, chart_input(&f, true), 1, DARK_BG)
	if ok {
		_, fin := finish_frame(t, &f.p, sub)
		testing.expect(t, fin)
		testing.expect_value(t, cv.painter_complete(&f.p, sub.tok, true), cv.Status.Stale)
	}

	// Timeout on the second painter: the frame stays occupied until the drained close.
	sub2, ok2 := submit_frame(t, &f, p2, plain, 1, DARK_BG)
	if ok2 {
		testing.expect_value(t, cv.painter_timeout(p2), cv.Status.Ok)
		testing.expect_value(t, cv.painter_life(p2).phase, cv.Phase.Faulted)
		testing.expect_value(t, cv.painter_destroy(p2), cv.Status.Busy)
		abandon_frame(sub2)
		testing.expect_value(t, cv.painter_close(p2, false), cv.Status.Ok)
		testing.expect(t, !cv.painter_idle(p2), "an undrained close keeps a faulted frame")
		testing.expect_value(t, cv.painter_close(p2, true), cv.Status.Ok)
		testing.expect(t, cv.painter_idle(p2), "the drained close retires it")
	}
	cv.painter_close(p2, true)
	testing.expect_value(t, cv.painter_destroy(p2), cv.Status.Ok)

	// An error completion on the fixture painter: Faulted, Busy, then the drained close.
	sub3, ok3 := submit_frame(t, &f, &f.p, chart_input(&f, true), 1, DARK_BG)
	if ok3 {
		sub3.cmd->waitUntilCompleted()
		testing.expect_value(t, cv.painter_complete(&f.p, sub3.tok, false), cv.Status.Ok)
		testing.expect_value(t, cv.painter_life(&f.p).phase, cv.Phase.Faulted)
		testing.expect_value(t, cv.painter_complete(&f.p, sub3.tok, true), cv.Status.Protocol)
		_, busy := cv.painter_prepare(&f.p, chart_input(&f, true), target)
		testing.expect_value(t, busy, cv.Status.Busy)
		sub3.buffer->release()
		sub3.tex->release()
	}
}

// Quads through the painter's persistent buffer equal gm.emit_quads at the batch
// boundaries (127, 128, 129 and the multiples).
@(test)
test_emit_quads_parity :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 0) {
		return
	}
	defer fixture_destroy(&f)
	for count in ([?]int{1, 127, 128, 129, 255, 256, 257}) {
		fills := make([]cv.Fill_Item, count, context.temp_allocator)
		quads := make([]gm.Quad, count, context.temp_allocator)
		for i in 0 ..< count {
			// Overlapping cells so the paint order matters.
			x := f32(i % 22) * 15.5 + 3.25
			y := f32(i / 22) * 15.5 + 3.5
			color := ci.Hsla{f32(i) * 0.61803 - f32(int(f32(i) * 0.61803)), 0.7, 0.5, 1}
			fills[i] = cv.Fill_Item{rect = {x, y, 14.25, 17.5}, color = color}
			quads[i] = gm.Quad {
				bounds = gm.Rect{f64(x), f64(y), 14.25, 17.5},
				clip   = gm.Rect{0, 0, W, H},
				rgba   = ci.hsla_to_rgba(color),
			}
		}
		for scale in ([2]f64{1, 2}) {
			before := cv.painter_stats(&f.p)
			got, ok := render_input(t, &f, cv.Scene_Input{fills = fills}, scale, DARK_BG)
			after := cv.painter_stats(&f.p)
			if !ok {
				continue
			}
			testing.expect_value(t, after.instances, u64(count))
			testing.expect_value(t, after.quad_draws - before.quad_draws, u64(1)) // one instanced draw
			ref, rok := render_reference(t, &f, quads, scale, DARK_BG)
			if rok {
				testing.expectf(t, diff_outside(got, ref, scale, 1, nil) == 0, "%d quads at %vx differ from gm.emit_quads", count, scale)
			}
		}
	}
}

render_reference :: proc(t: ^testing.T, f: ^Fixture, quads: []gm.Quad, scale: f64, clear: ci.Hsla) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	pw, ph := int(W * scale), int(H * scale)
	tex := make_target(f, pw, ph)
	if !testing.expect(t, tex != nil) {
		return
	}
	defer tex->release()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	att := rpd->colorAttachments()->object(0)
	att->setTexture(tex)
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(clear_color(clear))
	cmd := f.r.queue->commandBuffer()
	enc := cmd->renderCommandEncoderWithDescriptor(rpd)
	stats: gm.Encode_Stats
	gm.emit_quads(&f.r, enc, {W, H}, {pw, ph}, quads, &stats)
	enc->endEncoding()
	buffer, stride := commit_readback(t, f, cmd, tex, pw, ph)
	if buffer == nil {
		return
	}
	defer buffer->release()
	cmd->waitUntilCompleted()
	if !testing.expect_value(t, cmd->status(), MTL.CommandBufferStatus.Completed) {
		return
	}
	return decode(buffer, pw, ph, stride), true
}

// Warmed frames that really rebuild (new content revisions, alternating hover and pan) make
// no heap call, no buffer growth and no sprite miss; identical frames are served again.
@(test)
test_warm_frames_do_not_allocate :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 40) {
		return
	}
	defer fixture_destroy(&f)
	cfg := ci.chart_config(&f.chart)
	cfg.min_slot_width = {value = 40, present = true}
	testing.expect_value(t, ci.chart_set_config(&f.chart, cfg), ci.Status.Ok)

	// One cycle: two hovers at the start, two at the end of the scroll range.
	cycle :: proc(t: ^testing.T, f: ^Fixture) -> bool {
		for end in ([2]bool{false, true}) {
			if end {
				ci.chart_scroll_to_latest(&f.chart)
			} else {
				ci.chart_scroll_to_start(&f.chart)
			}
			sc, _ := ci.chart_scene(&f.chart)
			hy := f64(sc.plot.y + sc.plot.height * 0.9)
			for fx in ([2]f64{0.3, 0.7}) {
				_ = ci.chart_dispatch(&f.chart, ci.Move{pos = {f64(sc.plot.x + sc.plot.width * f32(fx)), hy}})
				if _, ok := render(t, f, 1, true); !ok {
					return false
				}
			}
		}
		return true
	}
	// Warm up: the same cycle twice (sprites, measurements and capacities).
	if !cycle(t, &f) || !cycle(t, &f) {
		return
	}
	h := cv.painter_heap(&f.p)
	calls := h.calls
	before := cv.painter_stats(&f.p)
	for _ in 0 ..< 3 {
		if !cycle(t, &f) {
			return
		}
	}
	after := cv.painter_stats(&f.p)
	testing.expect_value(t, h.calls, calls)
	testing.expect_value(t, after.prepares - before.prepares, u64(12))
	testing.expect_value(t, after.reuses, before.reuses) // every frame was a real rebuild
	testing.expect_value(t, after.growth_events, before.growth_events)
	testing.expect_value(t, after.sprite_misses, before.sprite_misses)
	testing.expect_value(t, after.native_measures, before.native_measures)
	testing.expect_value(t, after.buffer_creations, before.buffer_creations)

	// An identical input is served again without a rebuild.
	in_ := chart_input(&f, true)
	in_.content_rev = 9999
	_, ok := render_input(t, &f, in_, 1, DARK_BG)
	testing.expect(t, ok)
	mid := cv.painter_stats(&f.p)
	_, ok = render_input(t, &f, in_, 1, DARK_BG)
	testing.expect(t, ok)
	end := cv.painter_stats(&f.p)
	testing.expect_value(t, end.reuses - mid.reuses, u64(1))
	testing.expect_value(t, end.uploaded_bytes, mid.uploaded_bytes)
	testing.expect_value(t, h.calls, calls)
}

Bound :: struct {
	rows_visited:  u64,
	columns:       u64,
	instances:     u64,
	spans:         u64,
	uploaded:      u64,
	measures:      u64, // native shapings of the measured rebuild
	heap_calls:    u64, // heap calls of the measured rebuild
	prepare_ns:    i64,
	sprite_high:   int,
	cold_calls:    u64, // heap calls of the first (cold) frame
}

measure_bound :: proc(t: ^testing.T, rows: int) -> (b: Bound, ok: bool) {
	f: Fixture
	if !fixture_init(t, &f, true, rows) {
		return
	}
	defer fixture_destroy(&f)
	// A fixed slot width keeps the viewport at the same number of columns whatever the row
	// count (fit-all-buckets mode would squeeze every row into the plot).
	slot_cfg := ci.chart_config(&f.chart)
	slot_cfg.min_slot_width = {
		value   = 40,
		present = true,
	}
	if !testing.expect_value(t, ci.chart_set_config(&f.chart, slot_cfg), ci.Status.Ok) {
		return
	}
	h := cv.painter_heap(&f.p)
	c0 := h.calls
	if _, rok := render(t, &f, 1, true); !rok {
		return
	}
	b.cold_calls = h.calls - c0

	// A rebuild of the same scene with a new revision: this is the steady-state cost.
	before := cv.painter_stats(&f.p)
	calls := h.calls
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	in_ := chart_input(&f, true)
	f.rev += 1
	in_.content_rev = 1_000_000 + f.rev
	target := paths.Target {
		logical = {W, H},
		pixels  = {W, H},
	}
	t0 := time.tick_now()
	tok, st := cv.painter_prepare(&f.p, in_, target)
	t1 := time.tick_now()
	if !testing.expect_value(t, st, cv.Status.Ok) {
		return
	}
	_ = cv.painter_discard(&f.p, tok)
	after := cv.painter_stats(&f.p)
	b.rows_visited = after.rows_visited
	b.columns = after.columns
	b.instances = after.instances
	b.spans = after.spans
	b.uploaded = after.uploaded_bytes - before.uploaded_bytes
	b.measures = after.native_measures - before.native_measures
	b.heap_calls = h.calls - calls
	b.prepare_ns = time.duration_nanoseconds(time.tick_diff(t0, t1))
	b.sprite_high = after.sprite_high_water
	return b, true
}

// The cost of a rebuild depends on the visible range, not on the data size: 1,000 and
// 100,000 buckets (same viewport) visit, measure, emit and upload the same amount, and a
// warmed rebuild of either makes no heap call.
@(test)
test_work_is_bounded_by_the_visible_range :: proc(t: ^testing.T) {
	small, ok1 := measure_bound(t, 1000)
	if !ok1 {
		return
	}
	large, ok2 := measure_bound(t, 100_000)
	if !ok2 {
		return
	}
	free_all(context.temp_allocator)
	fmt.printfln("1000 rows: %v", small)
	fmt.printfln("100000 rows: %v", large)
	testing.expectf(t, large.rows_visited <= small.rows_visited + 8, "visited %d rows vs %d", large.rows_visited, small.rows_visited)
	testing.expectf(t, large.columns <= small.columns + 8, "columns %d vs %d", large.columns, small.columns)
	testing.expectf(t, large.instances <= 2 * small.instances + 64, "instances %d vs %d", large.instances, small.instances)
	testing.expectf(t, large.spans <= 2 * small.spans + 16, "spans %d vs %d", large.spans, small.spans)
	testing.expectf(t, large.uploaded <= 2 * small.uploaded + 4096, "uploaded %d vs %d", large.uploaded, small.uploaded)
	testing.expect_value(t, small.measures, u64(0))
	testing.expect_value(t, large.measures, u64(0))
	testing.expect_value(t, small.heap_calls, u64(0))
	testing.expect_value(t, large.heap_calls, u64(0))
	testing.expectf(t, large.cold_calls <= 2 * small.cold_calls + 64, "cold heap calls %d vs %d", large.cold_calls, small.cold_calls)
	testing.expectf(t, large.sprite_high <= 2 * small.sprite_high + 8, "sprite cache %d vs %d", large.sprite_high, small.sprite_high)
}
