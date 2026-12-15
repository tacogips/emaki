#+build darwin
#+test
package emaki_diagram_window

// Real offscreen Metal readback of the window's production assembly and encoding path:
// the same compose_prepare and compose_encode the draw hook uses, real painters, a real
// texture and a test-owned command buffer. A missing device, an empty image or a failed
// command buffer fails the test (there is no skip path). No window is created.

import "core:testing"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import dview "../diagram_view"
import gm "../../vendor/gekko/metal"
import window "../../vendor/gekko/window"

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

align256 :: proc(v: int) -> int {
	return (v + 255) / 256 * 256
}

// Prepares and encodes the host's live state into a private texture, blits to shared
// storage, waits for completion and decodes.
render_offscreen :: proc(t: ^testing.T, h: ^Host, r: ^gm.Renderer, m: window.Metrics) -> (img: Image, ok: bool) {
	meta: Frame_Meta
	target, perr := compose_prepare(h, m, &meta)
	if !testing.expectf(t, perr == .None, "compose_prepare: %v %s", perr, diag_text(h)) {
		return
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	w, ht := target.pixels.x, target.pixels.y
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(gm.PIXEL_FORMAT, NS.UInteger(w), NS.UInteger(ht), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := r.device->newTextureWithDescriptor(td)
	if !testing.expect(t, tex != nil, "texture") {
		return
	}
	defer tex->release()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	att := rpd->colorAttachments()->object(0)
	att->setTexture(tex)
	cmd := r.queue->commandBuffer()
	if !testing.expect(t, cmd != nil, "command buffer") {
		return
	}
	sub, eerr := compose_encode(h, cmd, rpd, target)
	if !testing.expectf(t, eerr == .None, "compose_encode: %v %s", eerr, diag_text(h)) {
		return
	}
	testing.expect(t, sub.frame != nil, "a nonempty scene produces a submission")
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
	if !testing.expectf(t, cmd->status() == .Completed, "command status %v", cmd->status()) {
		return
	}
	dview.view_submission_done(&h.view, sub)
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

probe :: proc(img: Image, lx, ly, scale: f64) -> [3]int {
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

count_red :: proc(img: Image) -> int {
	n := 0
	for i in 0 ..< img.w * img.h {
		if img.px[4 * i] > 240 && img.px[4 * i + 1] < 16 && img.px[4 * i + 2] < 16 {
			n += 1
		}
	}
	return n
}

RED :: [3]int{255, 0, 0}
BG :: [3]int{247, 247, 250} // BACKGROUND (0.97, 0.97, 0.98) in bytes

// Interior rectangle probes and background probes, before and after each document change.
expect_scene :: proc(t: ^testing.T, h: ^Host, r: ^gm.Renderer, m: window.Metrics, moved: bool, what: string) {
	img, ok := render_offscreen(t, h, r, m)
	if !ok {
		return
	}
	scale := m.scale
	left_interior := probe(img, 95, 95, scale) // inside the box at x = 40..140
	right_interior := probe(img, 215, 95, scale) // inside the box at x = 160..260
	testing.expectf(t, near(left_interior, RED if !moved else BG, 3), "%s @%vx: left interior %v", what, scale, left_interior)
	testing.expectf(t, near(right_interior, RED if moved else BG, 3), "%s @%vx: right interior %v", what, scale, right_interior)
	far := probe(img, 305, 205, scale) // away from the 20-point grid dots
	testing.expectf(t, near(far, BG, 3), "%s @%vx: far background %v", what, scale, far)
	// Not an empty or uniform image: a box-sized region is red.
	red := count_red(img)
	area := int(100 * 100 * scale * scale)
	testing.expectf(t, red > area / 2 && red <= area, "%s @%vx: %d red pixels for an area of %d", what, scale, red, area)
	free_all(context.temp_allocator)
}

readback_at :: proc(t: ^testing.T, scale: f64) {
	renderer: gm.Renderer
	if err := gm.renderer_init(&renderer); !testing.expectf(t, err == "", "renderer_init: %s", err) {
		if len(err) > 0 {
			delete(err)
		}
		return
	}
	defer gm.renderer_destroy(&renderer)
	h, opened := host_make_open(SMOKE_FIXTURE, false)
	if !opened {
		testing.expect(t, false, "open")
		return
	}
	defer host_free(h)
	if !testing.expectf(t, host_init_render(h, &renderer), "render init: %s", diag_text(h)) {
		return
	}
	m := window.Metrics {
		width    = 320,
		height   = 240,
		scale    = scale,
		pixel_w  = int(320 * scale),
		pixel_h  = int(240 * scale),
		revision = 2,
	}
	host_resize(nil, h, m)
	expect_scene(t, h, &renderer, m, false, "initial")
	drag_box(h, 90, 210)
	testing.expect_value(t, x_of(h, "box"), 160.0)
	expect_scene(t, h, &renderer, m, true, "after move")
	testing.expect(t, press(h, KC_Z, {.Command}))
	expect_scene(t, h, &renderer, m, false, "after undo")
	testing.expect(t, press(h, KC_Z, {.Command, .Shift}))
	expect_scene(t, h, &renderer, m, true, "after redo")
}

@(test)
offscreen_readback_at_1x :: proc(t: ^testing.T) {
	readback_at(t, 1)
}

@(test)
offscreen_readback_at_2x :: proc(t: ^testing.T) {
	readback_at(t, 2)
}
