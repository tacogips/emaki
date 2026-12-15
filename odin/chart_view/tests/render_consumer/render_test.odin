#+build darwin
package render_consumer

// External consumer of the exported painter API with a real offscreen Metal renderer.
// Private BGRA8Unorm target, blit to an aligned shared buffer, waitUntilCompleted, status
// check, BGRA to RGBA decode. 1x and 2x, dark and light.

import "core:testing"
import cv "../.."
import ci "../../interaction"
import gm "../../../../vendor/gekko/metal"
import paths "../../../../vendor/gekko/paths"
import MTL "vendor:darwin/Metal"
import NS "core:sys/darwin/Foundation"

W :: 360
H :: 260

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
	series := make([]ci.Series_In, 2, context.temp_allocator)
	series[0] = {label = "入力", color = {0.58, 0.7, 0.55, 1}}
	series[1] = {label = "出力", color = {0.08, 0.8, 0.55, 1}}
	buckets := make([]ci.Bucket_In, rows, context.temp_allocator)
	for i in 0 ..< rows {
		vals := make([]f64, 2, context.temp_allocator)
		vals[0] = f64(10 + i % 7 * 10)
		vals[1] = f64(5 + i % 5 * 8)
		buckets[i] = {label = "日", values = vals}
	}
	_ = ci.chart_set_data(&f.chart, series, buckets)
	return true
}

fixture_destroy :: proc(f: ^Fixture) {
	cv.painter_close(&f.p, true)
	cv.painter_detach(&f.chart)
	cv.painter_destroy(&f.p)
	ci.chart_destroy(&f.chart)
	gm.renderer_destroy(&f.r)
}

// Renders one frame and decodes it. `hold` leaves the command buffer retired (complete)
// only when true; used by lifetime tests.
render :: proc(t: ^testing.T, f: ^Fixture, scale: f64, dark: bool) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	pw, ph := int(W * scale), int(H * scale)
	target := paths.Target {
		logical = {W, H},
		pixels  = {pw, ph},
	}
	in_ := cv.Scene_Input {
		chart          = &f.chart,
		background     = dark ? ci.Hsla{0.62, 0.12, 0.11, 1} : ci.Hsla{0.6, 0.2, 0.98, 1},
		has_background = true,
		content_rev    = 1,
	}
	tok, st := cv.painter_prepare(&f.p, in_, target)
	if !testing.expect_value(t, st, cv.Status.Ok) {
		return
	}
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(gm.PIXEL_FORMAT, NS.UInteger(pw), NS.UInteger(ph), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := f.r.device->newTextureWithDescriptor(td)
	if !testing.expect(t, tex != nil) {
		return
	}
	defer tex->release()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	rpd->colorAttachments()->object(0)->setTexture(tex)
	cmd := f.r.queue->commandBuffer()
	bg := ci.hsla_to_rgba(in_.background)
	clear := MTL.ClearColor{f64(bg[0]), f64(bg[1]), f64(bg[2]), f64(bg[3])}
	if !testing.expect_value(t, cv.painter_encode_pass(&f.p, tok, cmd, rpd, clear, 1), cv.Status.Ok) {
		return
	}
	stride := align256(4 * pw)
	buffer := f.r.device->newBufferWithLength(NS.UInteger(stride * ph), MTL.ResourceOptions{})
	if !testing.expect(t, buffer != nil) {
		return
	}
	defer buffer->release()
	blit := cmd->blitCommandEncoder()
	blit->copyFromTexture(tex, 0, 0, MTL.Origin{0, 0, 0}, MTL.Size{NS.UInteger(pw), NS.UInteger(ph), 1}, buffer, 0, NS.UInteger(stride), NS.UInteger(stride * ph))
	blit->endEncoding()
	cmd->commit()
	cmd->waitUntilCompleted()
	good := cmd->status() == .Completed
	testing.expectf(t, good, "command status %v", cmd->status())
	// Reconcile: the frame was submitted as sequence 1 and settled.
	_ = cv.painter_observe(&f.p, 1, true, !good)
	testing.expect(t, cv.painter_idle(&f.p), "retired after completion")
	if !good {
		return
	}
	bytes := ([^]byte)(buffer->contents())[:stride * ph]
	img = Image {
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
	return img, true
}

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

// Counts pixels in a box that differ from the background pixel.
ink :: proc(img: Image, x0, y0, x1, y1, scale: f64, bg: [3]int) -> int {
	n := 0
	for y := int(y0 * scale); y < int(y1 * scale) && y < img.h; y += 1 {
		for x := int(x0 * scale); x < int(x1 * scale) && x < img.w; x += 1 {
			i := 4 * (y * img.w + x)
			if color_differs({int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}, bg, 12) {
				n += 1
			}
		}
	}
	return n
}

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
				// Clear color reaches the target edge: corners are the background.
				testing.expect(t, !color_differs(bg, pixel(img, W - 2, H - 2, scale), 6), "uniform background outside the chart")
				// The chart region draws segments and labels.
				testing.expect(t, ink(img, 10, 40, W - 10, 240, scale, bg) > 500, "chart ink at this scale")
				// Clip sentinel: nothing is drawn outside the chart bounds' left margin strip.
				testing.expect_value(t, ink(img, 0, 250, 4, H, scale, bg), 0)
			}
			fixture_destroy(&f)
		}
	}
}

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
		changed := 0
		for y := int((cy - 12)*scale); y < int((cy + 12)*scale); y += 1 {
			for x := int((cx - 70)*scale); x < int((cx + 70)*scale); x += 1 {
				i := 4 * (y*inked.w + x)
				if abs(int(inked.px[i]) - int(blank.px[i])) > 12 {changed += 1}
			}
		}
		testing.expectf(t, changed > int(50*scale*scale), "caption at %vx changed only %d pixels", scale, changed)
	}
}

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
	in_ := cv.Scene_Input{chart = &f.chart, content_rev = 1}
	tok, st := cv.painter_prepare(&f.p, in_, target)
	testing.expect_value(t, st, cv.Status.Ok)
	_, st2 := cv.painter_prepare(&f.p, in_, target)
	testing.expect_value(t, st2, cv.Status.Busy)
	testing.expect_value(t, cv.painter_destroy(&f.p), cv.Status.Busy)
	cv.painter_discard(&f.p, tok)
	_, st3 := cv.painter_prepare(&f.p, in_, target)
	testing.expect_value(t, st3, cv.Status.Ok)
}

@(test)
test_warm_frames_do_not_allocate :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 12) {
		return
	}
	defer fixture_destroy(&f)
	_, ok := render(t, &f, 1, true) // warm up
	testing.expect(t, ok)
	h := cv.painter_heap(&f.p)
	before := h.calls
	for _ in 0 ..< 3 {
		_, ok2 := render(t, &f, 1, true)
		testing.expect(t, ok2)
	}
	testing.expect_value(t, h.calls, before)
}
