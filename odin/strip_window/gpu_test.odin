#+build darwin
package emaki_strip_window

// Real offscreen Metal readback of the host's production composition and encoding path: the
// same host_begin_attempt, host_encode_slot and host_encoded the draw hook uses, a real text
// backend (CoreText shaping, Gekko painter), a real texture and a test-owned command buffer.
// A missing device, an empty image or a failed command buffer fails the test (there is no skip
// path). No window is created and no GUI is launched.

import "core:testing"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import strip "../strip"
import gm "../../vendor/gekko/metal"
import gtext "../../vendor/gekko/text"

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

Gpu_Text :: struct {
	tp: gtext.Painter,
}

gpu_text_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: Text_Made, ok: bool) {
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
	return Text_Made{sprite = sp, bytes = bm.width * bm.height * 4, ascent = met.ascent, descent = met.descent, advance = met.advance}, true
}

gpu_text_destroy :: proc(user: rawptr, sprite: ^gtext.Sprite) {
	gtext.sprite_destroy(sprite)
}

align256 :: proc(v: int) -> int {
	return (v + 255) / 256 * 256
}

// Composes one frame of the host and encodes it into a private texture, blits to shared
// storage, waits for completion and decodes. The slot's resources are retired through the
// production completion path.
render_offscreen :: proc(t: ^testing.T, h: ^Host, r: ^gm.Renderer, tp: ^gtext.Painter, m: Metrics_In, seq: u32) -> (img: Image, ok: bool) {
	now := u64(seq - 1) * 16
	att, idx := host_begin_attempt(h, now, seq, m)
	if !testing.expect_value(t, att, Attempt.Go) {
		return
	}
	defer host_end_attempt(h, now)
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	target := target_of(m)
	w, ht := target.pixels.x, target.pixels.y
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(gm.PIXEL_FORMAT, NS.UInteger(w), NS.UInteger(ht), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := r.device->newTextureWithDescriptor(td)
	if !testing.expect(t, tex != nil, "texture") {
		host_encode_failed(h, idx)
		return
	}
	defer tex->release()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	catt := rpd->colorAttachments()->object(0)
	catt->setTexture(tex)
	cmd := r.queue->commandBuffer()
	if !testing.expect(t, cmd != nil, "command buffer") {
		host_encode_failed(h, idx)
		return
	}
	if !testing.expect(t, host_encode_slot(h, idx, r, tp, cmd, rpd, target), "encode") {
		host_encode_failed(h, idx)
		return
	}
	if !testing.expect(t, host_encoded(h, idx), "the encoded slot is accepted") {
		host_encode_failed(h, idx)
		return
	}
	stride := align256(4 * w)
	buffer := r.device->newBufferWithLength(NS.UInteger(stride * ht), MTL.ResourceOptions{})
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
	// Completion, the way the native path reports it: reconcile, then complete the slot.
	host_reconcile(h, seq)
	_ = host_complete(h, idx, h.lc.slots[idx].inc, good)
	if !good {
		return
	}
	bytes := ([^]byte)(buffer->contents())[:stride * ht]
	img = Image {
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

probe_at :: proc(img: Image, lx, ly, scale: f64) -> [3]int {
	x := min(max(int(lx * scale), 0), img.w - 1)
	y := min(max(int(ly * scale), 0), img.h - 1)
	i := 4 * (y * img.w + x)
	return {int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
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

// Pixels of the Probe pane's fill: (0.5, 0.2, 0.2).
PANE_FILL :: [3]int{128, 51, 51}

readback_at :: proc(t: ^testing.T, scale: f64) {
	renderer: gm.Renderer
	if err := gm.renderer_init(&renderer); !testing.expectf(t, err == "", "renderer_init: %s", err) {
		if len(err) > 0 {
			delete(err)
		}
		return
	}
	defer gm.renderer_destroy(&renderer)
	gt := new(Gpu_Text)
	defer free(gt)
	if e := gtext.painter_init(&gt.tp, &renderer); !testing.expectf(t, e == .None, "painter_init: %v", e) {
		return
	}
	defer gtext.painter_destroy(&gt.tp)

	env := Env {
		user = gt,
		text = Text_Backend{user = gt, make = gpu_text_make, destroy = gpu_text_destroy},
	}
	h := new(Host)
	defer free(h)
	if !testing.expect_value(t, host_init(h, env, host_default_config()), Host_Status.Ok) {
		return
	}
	m := Metrics_In {
		width    = 960,
		height   = 600,
		scale    = scale,
		pixel_w  = int(960 * scale),
		pixel_h  = int(600 * scale),
		revision = 2,
	}
	host_resize(h, m, 0)
	probes: [3]Probe
	for i in 0 ..< 3 {
		probes[i].logs = make([dynamic]Probe_Log)
		probes[i].host = h
		probes[i].label = "編集 title"
	}
	defer for i in 0 ..< 3 {
		delete(probes[i].logs)
	}
	for i in 0 ..< 3 {
		_, st := host_add_pane(
			h,
			Registration{kind = .Custom, title = "編集", width = strip.proportion(1, 3), user = &probes[i], ops = probe_ops()},
			0,
		)
		if !testing.expect_value(t, st, Host_Status.Ok) {
			return
		}
	}
	defer testing.expect(t, host_destroy(h))
	_ = host_command(h, strip.cmd_focus_column(0), 0)
	host_focus(h, true, 0)
	img, ok := render_offscreen(t, h, &renderer, &gt.tp, m, 1)
	if !ok {
		return
	}
	// Pane interiors are the probe fill; the focused column header is the focus color and its
	// neighbor the plain header color; the strip is not an empty or uniform image.
	for col in 0 ..< 3 {
		x := f64(col) * 328 + 160
		got := probe_at(img, x, 300, scale)
		testing.expectf(t, near(got, PANE_FILL, 6), "@%vx column %d interior %v", scale, col, got)
	}
	focus_hdr := probe_at(img, 310, 4, scale)
	testing.expectf(t, near(focus_hdr, bytes_of(HEADER_FOCUS_COLOR), 6), "@%vx focused header %v", scale, focus_hdr)
	plain_hdr := probe_at(img, 638, 4, scale)
	testing.expectf(t, near(plain_hdr, bytes_of(HEADER_COLOR), 6), "@%vx plain header %v", scale, plain_hdr)
	// Readable text: the Japanese title paints bright pixels inside the focused header.
	bright := 0
	for y in 0 ..< int(24 * scale) {
		for x in 0 ..< int(160 * scale) {
			i := 4 * (y * img.w + x)
			if int(img.px[i]) > 180 && int(img.px[i + 1]) > 180 && int(img.px[i + 2]) > 180 {
				bright += 1
			}
		}
	}
	testing.expectf(t, bright > 8, "@%vx the header title paints %d bright pixels", scale, bright)
	// DPI-aware clipping: nothing paints outside the strip. The band under the last pane is
	// background; with a 600-point strip the whole window is covered, so probe the far gap.
	gap := probe_at(img, 324, 300, scale)
	testing.expectf(t, !near(gap, PANE_FILL, 6), "@%vx the gap between columns is not pane fill: %v", scale, gap)
	testing.expect_value(t, tc_pin_count(&h.cache), 0)
	testing.expect_value(t, h.lc.created, h.lc.released)
	free_all(context.temp_allocator)
}

@(test)
offscreen_readback_at_1x :: proc(t: ^testing.T) {
	readback_at(t, 1)
}

@(test)
offscreen_readback_at_2x :: proc(t: ^testing.T) {
	readback_at(t, 2)
}
