#+build darwin
package render_consumer

// External consumer of the exported painter API with a real offscreen Metal renderer.
// Private BGRA8Unorm target, blit to an aligned shared buffer, waitUntilCompleted, status
// check, BGRA to RGBA decode, painter_complete. 1x and 2x, dark and light, over two known
// backdrops. Expectations are source-over values computed here from the archived theme
// literals and the standalone control rectangles; they never read painter geometry, caches
// or draw counts. Probes stay at least three logical points from every analytic edge, and
// sentinel pixels outside every control must equal the backdrop exactly.

import "core:testing"
import bv "../.."
import bi "../../interaction"
import gm "../../../../vendor/gekko/metal"
import MTL "vendor:darwin/Metal"
import NS "core:sys/darwin/Foundation"

W :: 240
H :: 320

BACKDROP_DARK :: bi.Hsla{0.62, 0.12, 0.11, 1}
BACKDROP_LIGHT :: bi.Hsla{0.60, 0.20, 0.98, 1}

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA
}

align256 :: proc(v: int) -> int {
	return (v + 255) / 256 * 256
}

Fixture :: struct {
	r:   gm.Renderer,
	p:   bv.Painter,
	rev: u64,
}

fixture_init :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	if err := gm.renderer_init(&f.r); !testing.expectf(t, err == "", "no Metal device or renderer_init failed: %s", err) {
		delete(err)
		return false
	}
	if !testing.expect_value(t, bv.painter_init(&f.p, &f.r, context.allocator, bv.default_painter_config()), bv.Status.Ok) {
		gm.renderer_destroy(&f.r)
		return false
	}
	return true
}

fixture_destroy :: proc(f: ^Fixture) {
	_ = bv.painter_close(&f.p, true)
	_ = bv.painter_destroy(&f.p)
	gm.renderer_destroy(&f.r)
}

clear_color :: proc(h: bi.Hsla) -> MTL.ClearColor {
	c := bi.hsla_to_rgba(h)
	return MTL.ClearColor{f64(c[0]), f64(c[1]), f64(c[2]), f64(c[3])}
}

// render stages, encodes, commits with a readback blit, waits and decodes one frame.
render :: proc(t: ^testing.T, f: ^Fixture, in_: bv.Scene_Input, scale: int, backdrop: bi.Hsla, changed := true, replace_before_commit: ^bi.Content = nil) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	in2 := in_
	if changed { f.rev += 1 }
	in2.content_rev = f.rev
	pw, ph := W * scale, H * scale
	target := bv.Target {
		logical = {W, H},
		pixels  = {pw, ph},
	}
	tok, st := bv.painter_prepare(&f.p, in2, target)
	if !testing.expect_value(t, st, bv.Status.Ok) {
		return
	}
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(gm.PIXEL_FORMAT, NS.UInteger(pw), NS.UInteger(ph), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := f.r.device->newTextureWithDescriptor(td)
	if !testing.expect(t, tex != nil, "target texture") {
		_ = bv.painter_discard(&f.p, tok)
		return
	}
	defer tex->release()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	rpd->colorAttachments()->object(0)->setTexture(tex)
	cmd := f.r.queue->commandBuffer()
	if !testing.expect_value(t, bv.painter_encode_pass(&f.p, tok, cmd, rpd, clear_color(backdrop), 1), bv.Status.Ok) {
		_ = bv.painter_discard(&f.p, tok)
		return
	}
	stride := align256(4 * pw)
	buffer := f.r.device->newBufferWithLength(NS.UInteger(stride * ph), MTL.ResourceOptions{})
	if !testing.expect(t, buffer != nil, "readback buffer") {
		_ = bv.painter_observe(&f.p, 0, false, false) // never committed: abandon the attempt
		return
	}
	defer buffer->release()
	blit := cmd->blitCommandEncoder()
	blit->copyFromTexture(tex, 0, 0, MTL.Origin{0, 0, 0}, MTL.Size{NS.UInteger(pw), NS.UInteger(ph), 1}, buffer, 0, NS.UInteger(stride), NS.UInteger(stride * ph))
	blit->endEncoding()
	if replace_before_commit != nil {
		// No command has been submitted yet. Replace the live view's owned
		// strings and layout while Metal still needs every encoded resource.
		frozen := bv.painter_life(&f.p)
		testing.expect(t, bi.life_safe(&frozen) && frozen.phase == .Encoded)
		testing.expect_value(t, frozen.gen, tok.gen)
		r := bi.view_update(in2.view, replace_before_commit^)
		testing.expect_value(t, r.status, bi.Status.Ok)
		_, next := bv.painter_prepare(&f.p, in2, target)
		testing.expect_value(t, next, bv.Status.Busy)
		testing.expect(t, bv.painter_life(&f.p) == frozen, "busy prepare changed the outstanding generation")
	}
	cmd->commit()
	cmd->waitUntilCompleted()
	good := cmd->status() == .Completed
	testing.expectf(t, good, "command status %v", cmd->status())
	testing.expect_value(t, bv.painter_complete(&f.p, tok, good), bv.Status.Ok)
	if !good {
		return
	}
	testing.expect(t, bv.painter_idle(&f.p), "retired after completion")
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

// ---------------------------------------------------------------------------
// Independent oracle

pixel :: proc(img: Image, lx, ly: f64, scale: int) -> [3]int {
	x := min(max(int(lx * f64(scale)), 0), img.w - 1)
	y := min(max(int(ly * f64(scale)), 0), img.h - 1)
	i := 4 * (y * img.w + x)
	return {int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
}

rgb8 :: proc(h: bi.Hsla) -> [3]int {
	c := bi.hsla_to_rgba(h)
	return {int(c[0] * 255 + 0.5), int(c[1] * 255 + 0.5), int(c[2] * 255 + 0.5)}
}

// over is `top` (straight alpha, times opacity) composited over an opaque base.
over :: proc(base: [3]int, top: bi.Hsla, opacity: f32 = 1) -> [3]int {
	c := bi.hsla_to_rgba(top)
	a := c[3] * opacity
	out: [3]int
	for i in 0 ..< 3 {
		out[i] = int(f32(base[i]) * (1 - a) + c[i] * 255 * a + 0.5)
	}
	return out
}

near :: proc(a, b: [3]int, tol: int) -> bool {
	for i in 0 ..< 3 {
		if abs(a[i] - b[i]) > tol {
			return false
		}
	}
	return true
}

expect_px :: proc(t: ^testing.T, img: Image, lx, ly: f64, scale: int, want: [3]int, tol: int, what: string, loc := #caller_location) {
	got := pixel(img, lx, ly, scale)
	testing.expectf(t, near(got, want, tol), "%s at (%v,%v) x%d: got %v want %v", what, lx, ly, scale, got, want, loc = loc)
}

// Control rectangles in logical points. The probe sits 4 points inside the left edge at
// the vertical middle, far from the 15 point icon centered in the 60 x 40 rectangle and from
// the 6 point corner radius.
RECT_PLAIN :: bi.Rect{20, 20, 60, 40}
RECT_SELECTED :: bi.Rect{100, 20, 60, 40}
RECT_DISABLED :: bi.Rect{170, 20, 60, 40}
RECT_CLIPPED :: bi.Rect{20, 70, 60, 40}

probe :: proc(r: bi.Rect, dx: f32 = 4) -> (f64, f64) {
	return f64(r.x + dx), f64(r.y + r.h * 0.5)
}

scene :: proc(controls: []bv.Standalone, th: ^bi.Bento_Theme, backdrop: bi.Hsla) -> bv.Scene_Input {
	return bv.Scene_Input{standalone = controls, theme = th, background = backdrop, has_background = true}
}

check_buttons :: proc(t: ^testing.T, f: ^Fixture, dark: bool, scale: int, backdrop: bi.Hsla) {
	th := bi.theme_dark() if dark else bi.theme_light()
	ic := bi.icon_theme_from_bento(th)
	controls := [3]bv.Standalone {
		{kind = .Icon_Button, rect = RECT_PLAIN, icon = .Search},
		{kind = .Icon_Button, rect = RECT_SELECTED, icon = .Search, selected = true},
		{kind = .Icon_Button, rect = RECT_DISABLED, icon = .Search, disabled = true},
	}
	// The fourth control is clipped to its left half: pixels right of the clip must stay
	// the untouched backdrop although the rectangle covers them.
	clipped := [4]bv.Standalone {
		controls[0],
		controls[1],
		controls[2],
		{kind = .Icon_Button, rect = RECT_CLIPPED, clip = {20, 70, 30, 40}, icon = .Search},
	}
	img, ok := render(t, f, scene(clipped[:], &th, backdrop), scale, backdrop)
	if !ok {
		return
	}
	bd := rgb8(backdrop)
	x, y := probe(RECT_PLAIN)
	expect_px(t, img, x, y, scale, over(bd, ic.surface_bg), 2, "plain button fill")
	x, y = probe(RECT_SELECTED)
	expect_px(t, img, x, y, scale, over(bd, ic.active_bg), 2, "selected button fill")
	x, y = probe(RECT_DISABLED)
	expect_px(t, img, x, y, scale, over(bd, ic.surface_bg, 0.42), 2, "disabled button fill at 0.42 opacity")
	// Selected and plain fills must differ, or the oracle could not tell them apart.
	testing.expect(t, !near(over(bd, ic.surface_bg), over(bd, ic.active_bg), 4), "oracle separates selected from plain")

	// Clip: inside the clip the fill is present, outside it is exactly the backdrop.
	x, y = probe(RECT_CLIPPED, 4)
	expect_px(t, img, x, y, scale, over(bd, ic.surface_bg), 2, "clipped button, inside clip")
	x, y = probe(RECT_CLIPPED, 45)
	expect_px(t, img, x, y, scale, bd, 0, "clipped button, outside clip")

	// Sentinels away from every control are the backdrop exactly.
	for s in ([4][2]f64{{5, 5}, {120, 100}, {235, 115}, {95, 65}}) {
		expect_px(t, img, s.x, s.y, scale, bd, 0, "sentinel")
	}
	// The icon glyph of the plain button changes pixels at its center: ink versus fill.
	cx, cy := f64(RECT_PLAIN.x + RECT_PLAIN.w * 0.5), f64(RECT_PLAIN.y + RECT_PLAIN.h * 0.5)
	probe_fill := over(bd, ic.surface_bg)
	// Search is a ring plus handle; its center is empty, so scan the 15 point box for ink.
	ink := 0
	for dy in -7 ..= 7 {
		for dx in -7 ..= 7 {
			p := pixel(img, cx + f64(dx), cy + f64(dy), scale)
			if !near(p, probe_fill, 6) {
				ink += 1
			}
		}
	}
	testing.expectf(t, ink > 10, "icon ink inside the glyph box, %d differing pixels", ink)
}

@(test)
test_buttons_dark_1x :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {
		return
	}
	defer fixture_destroy(&f)
	check_buttons(t, &f, true, 1, BACKDROP_DARK)
	check_buttons(t, &f, true, 1, BACKDROP_LIGHT)
}

@(test)
test_buttons_dark_2x :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {
		return
	}
	defer fixture_destroy(&f)
	check_buttons(t, &f, true, 2, BACKDROP_DARK)
	check_buttons(t, &f, true, 2, BACKDROP_LIGHT)
}

@(test)
test_buttons_light_1x :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {
		return
	}
	defer fixture_destroy(&f)
	check_buttons(t, &f, false, 1, BACKDROP_LIGHT)
	check_buttons(t, &f, false, 1, BACKDROP_DARK)
}

@(test)
test_buttons_light_2x :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {
		return
	}
	defer fixture_destroy(&f)
	check_buttons(t, &f, false, 2, BACKDROP_LIGHT)
	check_buttons(t, &f, false, 2, BACKDROP_DARK)
}

// A frame with no content leaves the whole target the backdrop.
@(test)
test_empty_scene_is_backdrop :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {
		return
	}
	defer fixture_destroy(&f)
	for scale in 1 ..= 2 {
		img, ok := render(t, &f, bv.Scene_Input{background = BACKDROP_DARK, has_background = true}, scale, BACKDROP_DARK)
		if !ok {
			return
		}
		bd := rgb8(BACKDROP_DARK)
		for p in ([3][2]f64{{0, 0}, {120, 60}, {239, 119}}) {
			expect_px(t, img, p.x, p.y, scale, bd, 1, "backdrop")
		}
	}
}

// Invalid targets fail closed without touching the lifetime.
@(test)
test_zero_target_is_rejected :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {
		return
	}
	defer fixture_destroy(&f)
	_, st := bv.painter_prepare(&f.p, bv.Scene_Input{}, bv.Target{logical = {0, 0}, pixels = {0, 0}})
	testing.expect_value(t, st, bv.Status.Zero_Target)
	testing.expect(t, bv.painter_idle(&f.p), "idle after a rejected prepare")
}

// A second prepare while one is staged is Busy and the staged frame is still encodable.
@(test)
test_second_prepare_is_busy :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {
		return
	}
	defer fixture_destroy(&f)
	target := bv.Target {
		logical = {W, H},
		pixels  = {W, H},
	}
	tok, st := bv.painter_prepare(&f.p, bv.Scene_Input{content_rev = 1}, target)
	testing.expect_value(t, st, bv.Status.Ok)
	_, st2 := bv.painter_prepare(&f.p, bv.Scene_Input{content_rev = 2}, target)
	testing.expect_value(t, st2, bv.Status.Busy)
	testing.expect_value(t, bv.painter_discard(&f.p, tok), bv.Status.Ok)
	testing.expect(t, bv.painter_idle(&f.p), "idle after discard")
}

// Count painter-side work only. The offscreen harness allocates separate targets and
// readback buffers so a retained image cannot make the second frame pass.
@(test)
test_warm_frame_reuses_instances_until_content_changes :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {
		return
	}
	defer fixture_destroy(&f)
	th := bi.theme_dark()
	ic := bi.icon_theme_from_bento(th)
	items := [1]bv.Standalone{{kind = .Icon_Button, rect = RECT_PLAIN, icon = .Search}}
	input := scene(items[:], &th, BACKDROP_DARK)
	x, y := probe(RECT_PLAIN)
	bg := rgb8(BACKDROP_DARK)
	first, ok := render(t, &f, input, 2, BACKDROP_DARK)
	if !ok {
		return
	}
	expect_px(t, first, x, y, 2, over(bg, ic.surface_bg), 2, "cold")
	before := bv.painter_stats(&f.p)
	calls := bv.painter_heap(&f.p).calls
	testing.expect(t, before.instances > 0 && before.buffer_uploads > 0)
	for _ in 0 ..< 4 {
		warm, ready := render(t, &f, input, 2, BACKDROP_DARK, changed = false)
		if !ready {
			return
		}
		expect_px(t, warm, x, y, 2, over(bg, ic.surface_bg), 2, "reused")
	}
	after := bv.painter_stats(&f.p)
	testing.expect_value(t, after.reuses, before.reuses + 4)
	testing.expect_value(t, after.encodes, before.encodes + 4)
	testing.expect_value(t, after.rebuilds, before.rebuilds)
	testing.expect_value(t, after.buffer_creations, before.buffer_creations)
	testing.expect_value(t, after.uploaded_bytes, before.uploaded_bytes)
	testing.expect_value(t, after.buffer_uploads, before.buffer_uploads)
	testing.expect_value(t, bv.painter_heap(&f.p).calls, calls)

	items[0].selected = true
	updated, ready := render(t, &f, input, 2, BACKDROP_DARK)
	if ready {
		expect_px(t, updated, x, y, 2, over(bg, ic.active_bg), 2, "changed selection")
		testing.expect_value(t, bv.painter_stats(&f.p).rebuilds, after.rebuilds + 1)
	}
}

@(test)
test_encoded_view_survives_content_replacement :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {return}
	defer fixture_destroy(&f)
	v: bi.View
	if !testing.expect_value(t, bi.view_init(&v, bi.Config{max_panels = 2}, context.allocator), bi.Status.Ok) {
		return
	}
	defer bi.view_destroy(&v)
	bv.painter_attach(&f.p, &v)
	defer bv.painter_detach(&v)
	a := [1]bi.Panel{{id = 1, height = 100, title = "編集 A"}}
	b := [1]bi.Panel{{id = 1, height = 100, title = "Replacement B"}}
	replacement := bi.Content{panels = b[:]}
	input := bv.Scene_Input{view = &v, background = BACKDROP_DARK, has_background = true}
	for scale in 1 ..= 2 {
		testing.expect_value(t, bi.view_load(&v, bi.Content{panels = a[:]}).status, bi.Status.Ok)
		m := bi.View_Metrics{width = W, height = H, margin = 8, scale = f32(scale), min_column_width = 100, column_gap = 8, row_gap = 8}
		testing.expect_value(t, bi.view_resize(&v, m).status, bi.Status.Ok)
		baseline, ok := render(t, &f, input, scale, BACKDROP_DARK)
		if !ok {return}
		held, held_ok := render(t, &f, input, scale, BACKDROP_DARK, false, &replacement)
		if !held_ok {return}
		// The caller content revision stays fixed. Only the view stamp has changed.
		next, next_ok := render(t, &f, input, scale, BACKDROP_DARK, false)
		if !next_ok {return}
		corrupt, changed := 0, 0
		for byte, i in baseline.px {
			if held.px[i] != byte {corrupt += 1}
			if next.px[i] != byte {changed += 1}
		}
		testing.expect_value(t, corrupt, 0)
		testing.expectf(t, changed > 64, "replacement title did not change pixels at %dx", scale)
		expect_px(t, held, 2, 2, scale, rgb8(BACKDROP_DARK), 1, "outside card")
	}
}
