#+build darwin
package emaki_strip_window_example

// Real offscreen Metal readback of the two example panes through the host's production
// composition and encode path (the same host_begin_attempt, host_encode_slot and host_encoded
// the draw hook uses): a real CoreText text backend, a real paths painter for the canvas
// pane's typed custom operation, a private texture, a blit to shared storage and a command
// buffer the test owns. A missing device or a failed command buffer fails the test; no window
// is created and no GUI is launched.
//
// Geometry is literal: 960 x 600 points at 2x, two columns of one third at x = 0 and 328,
// header 24 points high, panes 576 high.

import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import sw ".."
import strip "../../strip"
import ctl "../../strip_controller"
import gm "../../../vendor/gekko/metal"
import gtext "../../../vendor/gekko/text"

SCALE :: 2

Shot :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

Gpu_Text :: struct {
	tp: gtext.Painter,
}

gpu_text_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: sw.Text_Made, ok: bool) {
	g := (^Gpu_Text)(user)
	line: gtext.Line
	if gtext.line_init(&line, text, "", size) != .None {
		return {}, false
	}
	defer gtext.line_destroy(&line)
	bm: gtext.Bitmap
	if gtext.rasterize(&bm, &line, rgba, scale) != .None {
		return {}, false
	}
	defer gtext.bitmap_destroy(&bm)
	sp: gtext.Sprite
	if gtext.upload(&sp, &g.tp, &bm) != .None {
		return {}, false
	}
	met := gtext.line_metrics(&line)
	return sw.Text_Made{sprite = sp, bytes = bm.width * bm.height * 4, ascent = met.ascent, descent = met.descent, advance = met.advance},
		true
}

gpu_text_destroy :: proc(user: rawptr, sprite: ^gtext.Sprite) {
	gtext.sprite_destroy(sprite)
}

Gpu_Rig :: struct {
	renderer: gm.Renderer,
	gt:       Gpu_Text,
	host:     sw.Host,
	m:        sw.Metrics_In,
	editor:   ^Editor_Pane,
	canvas:   ^Canvas_Pane,
	seq:      u32,
	now:      u64,
}

rig_destroy :: proc(g: ^Gpu_Rig) {
	_ = sw.host_destroy(&g.host) // destroys both panes exactly once
	gtext.painter_destroy(&g.gt.tp)
	gm.renderer_destroy(&g.renderer)
	free(g)
	free_all(context.temp_allocator)
}

// An editor column and a canvas column, the editor focused, a window that is active.
rig_make :: proc(t: ^testing.T) -> ^Gpu_Rig {
	g := new(Gpu_Rig)
	if err := gm.renderer_init(&g.renderer); !testing.expectf(t, err == "", "renderer_init: %s", err) {
		if len(err) > 0 {
			delete(err)
		}
		free(g)
		return nil
	}
	if e := gtext.painter_init(&g.gt.tp, &g.renderer); !testing.expectf(t, e == .None, "painter_init: %v", e) {
		gm.renderer_destroy(&g.renderer)
		free(g)
		return nil
	}
	env := sw.Env {
		user = &g.gt,
		text = sw.Text_Backend{user = &g.gt, make = gpu_text_make, destroy = gpu_text_destroy},
	}
	if !testing.expect_value(t, sw.host_init(&g.host, env, sw.host_default_config()), sw.Host_Status.Ok) {
		gtext.painter_destroy(&g.gt.tp)
		gm.renderer_destroy(&g.renderer)
		free(g)
		return nil
	}
	g.m = sw.Metrics_In {
		width    = 960,
		height   = 600,
		scale    = SCALE,
		pixel_w  = 960 * SCALE,
		pixel_h  = 600 * SCALE,
		revision = 2,
	}
	sw.host_resize(&g.host, g.m, 0)
	g.editor = editor_pane_new(EDITOR_SEED)
	g.canvas = canvas_pane_new(&g.renderer, &g.gt.tp)
	if g.editor == nil || g.canvas == nil {
		testing.fail_now(t, "pane allocation")
	}
	_, st1 := sw.host_add_pane(
		&g.host,
		sw.Registration{kind = ctl.Pane_Kind.Code_Editor, title = "編集 1", width = strip.proportion(1, 3), user = g.editor, ops = editor_ops()},
		0,
	)
	_, st2 := sw.host_add_pane(
		&g.host,
		sw.Registration{kind = ctl.Pane_Kind.Draw_Canvas, title = "描画 2", width = strip.proportion(1, 3), user = g.canvas, ops = canvas_ops()},
		0,
	)
	if !testing.expect_value(t, st1, sw.Host_Status.Ok) || !testing.expect_value(t, st2, sw.Host_Status.Ok) {
		rig_destroy(g)
		return nil
	}
	_ = sw.host_command(&g.host, strip.cmd_focus_column(0), 0)
	sw.host_focus(&g.host, true, 0)
	return g
}

align256 :: proc(v: int) -> int {
	return (v + 255) / 256 * 256
}

// Composes, encodes and reads back one frame. Each call advances the fake clock by 16 ms; the
// slot is completed through the production completion path.
render :: proc(t: ^testing.T, g: ^Gpu_Rig) -> (img: Shot, ok: bool) {
	g.seq += 1
	g.now += 16
	h := &g.host
	att, idx := sw.host_begin_attempt(h, g.now, g.seq, g.m)
	if !testing.expect_value(t, att, sw.Attempt.Go) {
		return
	}
	defer sw.host_end_attempt(h, g.now)
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	target := sw.target_of(g.m)
	w, ht := target.pixels.x, target.pixels.y
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(gm.PIXEL_FORMAT, NS.UInteger(w), NS.UInteger(ht), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := g.renderer.device->newTextureWithDescriptor(td)
	if !testing.expect(t, tex != nil, "texture") {
		sw.host_encode_failed(h, idx)
		return
	}
	defer tex->release()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	rpd->colorAttachments()->object(0)->setTexture(tex)
	cmd := g.renderer.queue->commandBuffer()
	if !testing.expect(t, cmd != nil, "command buffer") {
		sw.host_encode_failed(h, idx)
		return
	}
	if !testing.expect(t, sw.host_encode_slot(h, idx, &g.renderer, &g.gt.tp, cmd, rpd, target), "encode") {
		sw.host_encode_failed(h, idx)
		return
	}
	if !testing.expect(t, sw.host_encoded(h, idx), "the encoded slot is accepted") {
		sw.host_encode_failed(h, idx)
		return
	}
	stride := align256(4 * w)
	buffer := g.renderer.device->newBufferWithLength(NS.UInteger(stride * ht), MTL.ResourceOptions{})
	if !testing.expect(t, buffer != nil, "readback buffer") {
		return
	}
	defer buffer->release()
	blit := cmd->blitCommandEncoder()
	if !testing.expect(t, blit != nil, "blit encoder") {
		return
	}
	blit->copyFromTexture(tex, 0, 0, MTL.Origin{0, 0, 0}, MTL.Size{NS.UInteger(w), NS.UInteger(ht), 1}, buffer, 0, NS.UInteger(stride), NS.UInteger(stride * ht))
	blit->endEncoding()
	cmd->commit()
	cmd->waitUntilCompleted()
	good := cmd->status() == .Completed
	testing.expectf(t, good, "command status %v", cmd->status())
	sw.host_reconcile(h, g.seq)
	_ = sw.host_complete(h, idx, h.lc.slots[idx].inc, good)
	if !good {
		return
	}
	bytes := ([^]byte)(buffer->contents())[:stride * ht]
	img = Shot {
		w  = w,
		h  = ht,
		px = make([]u8, w * ht * 4, context.temp_allocator),
	}
	for y in 0 ..< ht {
		for x in 0 ..< w {
			o := y * stride + 4 * x
			d := 4 * (y * w + x)
			img.px[d + 0] = bytes[o + 2]
			img.px[d + 1] = bytes[o + 1]
			img.px[d + 2] = bytes[o + 0]
			img.px[d + 3] = bytes[o + 3]
		}
	}
	return img, true
}

at :: proc(s: Shot, x, y: int) -> [3]int {
	i := 4 * (min(max(y, 0), s.h - 1) * s.w + min(max(x, 0), s.w - 1))
	return {int(s.px[i]), int(s.px[i + 1]), int(s.px[i + 2])}
}

near :: proc(a, b: [3]int, tol: int) -> bool {
	for k in 0 ..< 3 {
		if abs(a[k] - b[k]) > tol {
			return false
		}
	}
	return true
}

bytes_of :: proc(c: [4]f32) -> [3]int {
	return {int(c[0] * 255 + 0.5), int(c[1] * 255 + 0.5), int(c[2] * 255 + 0.5)}
}

bright :: proc(s: Shot, x, y: int) -> bool {
	p := at(s, x, y)
	return p[0] > 180 && p[1] > 180 && p[2] > 180
}

// Pixels of a device rectangle near a color.
count_near :: proc(s: Shot, x0, y0, x1, y1: int, c: [3]int, tol: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, s.h) {
		for x in max(x0, 0) ..< min(x1, s.w) {
			if near(at(s, x, y), c, tol) {
				n += 1
			}
		}
	}
	return n
}

count_bright :: proc(s: Shot, x0, y0, x1, y1: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, s.h) {
		for x in max(x0, 0) ..< min(x1, s.w) {
			if bright(s, x, y) {
				n += 1
			}
		}
	}
	return n
}

// Pixels whose RGB differ by more than `tol` between two shots of one rectangle.
count_changed :: proc(a, b: Shot, x0, y0, x1, y1: int, tol: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, min(a.h, b.h)) {
		for x in max(x0, 0) ..< min(x1, min(a.w, b.w)) {
			if !near(at(a, x, y), at(b, x, y), tol) {
				n += 1
			}
		}
	}
	return n
}

// Positions where the bright-ink mask of a header box at `xa` differs from the one at `xb`.
mask_diff :: proc(s: Shot, xa, xb, width, y1: int) -> int {
	n := 0
	for y in 0 ..< y1 {
		for x in 0 ..< width {
			if bright(s, xa + x, y) != bright(s, xb + x, y) {
				n += 1
			}
		}
	}
	return n
}

// Pane regions in device pixels.
EDITOR_X0 :: 0
EDITOR_X1 :: 320 * SCALE
CANVAS_X0 :: 328 * SCALE
CANVAS_X1 :: 648 * SCALE
PANE_Y0 :: 24 * SCALE
PANE_Y1 :: 600 * SCALE

@(test)
offscreen_example_panes_render_real_content :: proc(t: ^testing.T) {
	g := rig_make(t)
	if g == nil {
		return
	}
	defer rig_destroy(g)
	first, ok := render(t, g)
	if !ok {
		return
	}
	// Editor: its own background, bright seed text and a caret while it holds focus.
	bg := bytes_of(EDITOR_BG)
	probe := at(first, 150 * SCALE, 500 * SCALE)
	testing.expectf(t, near(probe, bg, 6), "editor background %v want %v", probe, bg)
	seed_ink := count_bright(first, EDITOR_X0, PANE_Y0, EDITOR_X1, PANE_Y0 + 60 * SCALE)
	testing.expectf(t, seed_ink > 20, "the seed text paints ink (%d)", seed_ink)
	caret := count_near(first, EDITOR_X0, PANE_Y0, EDITOR_X1, PANE_Y1, bytes_of(EDITOR_CARET), 8)
	testing.expectf(t, caret > 0, "the focused editor paints a caret (%d)", caret)
	// Canvas: its background and no strokes yet.
	cbg := bytes_of(CANVAS_BG)
	cp := at(first, 480 * SCALE, 300 * SCALE)
	testing.expectf(t, near(cp, cbg, 6), "canvas background %v want %v", cp, cbg)
	// The two column headers show different Japanese titles: their ink masks differ.
	diff := mask_diff(first, 8 * SCALE, (328 + 8) * SCALE, 100 * SCALE, 20 * SCALE)
	testing.expectf(t, diff > 8, "editor and canvas titles render differently (%d differing pixels)", diff)
	// The header band itself differs between the focused and the plain column.
	testing.expect(t, !near(at(first, 4, 4), at(first, CANVAS_X0 + 4, 4), 3), "focused and plain headers differ")

	// Typing changes the editor's pixels and its document, through the real key path.
	g.now += 1
	typed := sw.host_key(&g.host, sw.Key_In{code = 6, text = "Z"}, g.now)
	testing.expect(t, typed, "the focused editor handled the key")
	testing.expect(t, strings.contains(editor_text(g.editor), "Z"), "the document holds the typed character")
	second, ok2 := render(t, g)
	if !ok2 {
		return
	}
	edited := count_changed(first, second, EDITOR_X0, PANE_Y0, EDITOR_X1, PANE_Y0 + 60 * SCALE, 10)
	testing.expectf(t, edited > 10, "typing changed the editor's pixels (%d)", edited)
	// The canvas column is untouched by editor input.
	testing.expect_value(t, count_changed(first, second, CANVAS_X0, PANE_Y0, CANVAS_X1, PANE_Y1, 10), 0)

	// Dragging a rectangle in the canvas column adds a shape and changes only its pixels.
	g.now += 1
	_ = sw.host_pointer(&g.host, sw.Pointer_In{phase = .Down, button = .Left, pos = {400, 200}, click_count = 1, token = 1}, g.now)
	g.now += 1
	_ = sw.host_pointer(&g.host, sw.Pointer_In{phase = .Move, button = .Left, pos = {520, 330}, any_button = true}, g.now)
	g.now += 1
	_ = sw.host_pointer(&g.host, sw.Pointer_In{phase = .Move, button = .Left, pos = {600, 450}, any_button = true}, g.now)
	g.now += 1
	_ = sw.host_pointer(&g.host, sw.Pointer_In{phase = .Up, button = .Left, pos = {600, 450}}, g.now)
	testing.expect_value(t, canvas_shapes(g.canvas), 1)
	third, ok3 := render(t, g)
	if !ok3 {
		return
	}
	shape := count_changed(second, third, CANVAS_X0, PANE_Y0, CANVAS_X1, PANE_Y1, 12)
	testing.expectf(t, shape > 100, "the rectangle changed the canvas pixels (%d)", shape)
	// The outline of the dragged rectangle lies inside the pane: the pixels outside the
	// canvas column's rectangle are unchanged apart from the focus move away from the editor
	// (the editor caret disappears and the header focus color moves).
	beyond := count_changed(second, third, CANVAS_X1 + 4 * SCALE, PANE_Y0, 960 * SCALE, PANE_Y1, 10)
	testing.expect_value(t, beyond, 0)
}
