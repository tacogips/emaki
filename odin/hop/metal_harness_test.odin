#+build darwin
#+test
package hop

// Shared Metal fixtures: a real engine, ui.Window, Metal renderer, metalview.View and
// hop Controller, rendered offscreen into a private BGRA8Unorm texture and read back
// through a blit. No native window or GUI. A machine without a Metal device fails
// these tests: that is an unverified check, not a pass.

import "core:math"
import "core:mem"
import "core:testing"
import "../editor"
import mv "../metalview"
import metal "../../vendor/gekko/metal"
import ui "../../vendor/gekko/ui"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

// Keep at a stable address: the view and controller hold pointers into it.
Harness :: struct {
	eng:      editor.Engine,
	scene:    ui.Window,
	renderer: metal.Renderer,
	view:     mv.View,
	ctl:      Controller,
	up:       bool,
	ctl_up:   bool,
}

harness_init :: proc(
	t: ^testing.T,
	h: ^Harness,
	src: string,
	keys: string = DEFAULT_KEYS,
	allocator: mem.Allocator = {},
	style: Style = {},
) -> bool {
	h^ = {}
	if !testing.expect_value(
		t,
		editor.engine_init(&h.eng, src, editor.config_default(), context.allocator, context.allocator),
		editor.Error.None,
	) {
		return false
	}
	ui.window_init(&h.scene)
	if rerr := metal.renderer_init(&h.renderer); !testing.expectf(t, rerr == "", "renderer_init: %s", rerr) {
		ui.window_close(&h.scene)
		editor.engine_destroy(&h.eng)
		return false
	}
	id, idok := ui.window_allocate_id(&h.scene)
	testing.expect(t, idok)
	verr := mv.init(&h.view, &h.eng, &h.scene, id, &h.renderer, mv.style_default())
	if !testing.expectf(t, verr == .None, "view init: %v %s", verr, mv.view_detail(&h.view)) {
		metal.renderer_destroy(&h.renderer)
		ui.window_close(&h.scene)
		editor.engine_destroy(&h.eng)
		return false
	}
	h.up = true
	ca := allocator
	if ca.procedure == nil {
		ca = context.allocator
	}
	if !testing.expect_value(t, controller_init(&h.ctl, &h.eng, &h.view, keys, style, ca), Error.None) {
		harness_destroy(h)
		return false
	}
	h.ctl_up = true
	return true
}

harness_destroy :: proc(h: ^Harness) {
	if !h.up {
		return
	}
	if h.ctl_up {
		controller_destroy(&h.ctl)
	}
	mv.destroy(&h.view)
	ui.window_close(&h.scene)
	editor.engine_destroy(&h.eng)
	metal.renderer_destroy(&h.renderer)
	h^ = {}
}

params_for :: proc(lw, lh: f64, scale: int) -> mv.Prepare_Params {
	return mv.Prepare_Params {
		logical = {lw, lh},
		pixels = {int(lw) * scale, int(lh) * scale},
		viewport = ui.Rect{0, 0, f32(lw), f32(lh)},
		bounds = ui.Rect{0, 0, f32(lw), f32(lh)},
	}
}

Image :: struct {
	pixels: []byte, // tightly packed top-down BGRA
	w, h:   int,
}

image_destroy :: proc(img: ^Image) {
	delete(img.pixels)
	img^ = {}
}

// RGBA at (x, y); the texture stores BGRA.
px :: proc(img: Image, x, y: int) -> [4]int {
	o := (y * img.w + x) * 4
	return {int(img.pixels[o + 2]), int(img.pixels[o + 1]), int(img.pixels[o + 0]), int(img.pixels[o + 3])}
}

images_equal :: proc(a, b: Image) -> bool {
	if a.w != b.w || a.h != b.h || len(a.pixels) != len(b.pixels) {
		return false
	}
	for i in 0 ..< len(a.pixels) {
		if a.pixels[i] != b.pixels[i] {
			return false
		}
	}
	return true
}

align256 :: proc(v: int) -> int {
	return (v + 255) / 256 * 256
}

// Encodes the prepared frame (base + overlay), appends a readback blit, waits for
// successful GPU completion and returns the pixels.
render :: proc(t: ^testing.T, h: ^Harness, p: mv.Prepare_Params) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	w, hgt := p.pixels.x, p.pixels.y
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(metal.PIXEL_FORMAT, NS.UInteger(w), NS.UInteger(hgt), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := h.renderer.device->newTextureWithDescriptor(td)
	if !testing.expect(t, tex != nil, "target allocation") {
		return
	}
	defer tex->release()
	stride := align256(4 * w)
	buffer := h.renderer.device->newBufferWithLength(NS.UInteger(stride * hgt), MTL.ResourceOptions{})
	if !testing.expect(t, buffer != nil, "readback buffer allocation") {
		return
	}
	defer buffer->release()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	rpd->colorAttachments()->object(0)->setTexture(tex)
	cmd := h.renderer.queue->commandBuffer()
	if !testing.expect(t, cmd != nil, "command buffer") {
		return
	}
	tok, err, verr := controller_encode(&h.ctl, cmd, rpd, tex, p)
	if !testing.expectf(t, err == .None, "controller_encode: %v (view %v)", err, verr) {
		return
	}
	blit := cmd->blitCommandEncoder()
	if !testing.expect(t, blit != nil, "blit encoder") {
		controller_frame_complete(&h.ctl, tok, false)
		return
	}
	blit->copyFromTexture(
		tex,
		0,
		0,
		MTL.Origin{0, 0, 0},
		MTL.Size{NS.UInteger(w), NS.UInteger(hgt), 1},
		buffer,
		0,
		NS.UInteger(stride),
		NS.UInteger(stride * hgt),
	)
	blit->endEncoding()
	cmd->commit()
	cmd->waitUntilCompleted()
	completed := cmd->status() == .Completed
	controller_frame_complete(&h.ctl, tok, completed)
	if !testing.expectf(t, completed, "command status %v", cmd->status()) {
		return
	}
	src := ([^]byte)(buffer->contents())[:stride * hgt]
	pixels := make([]byte, w * hgt * 4)
	for y in 0 ..< hgt {
		copy(pixels[y * w * 4:(y + 1) * w * 4], src[y * stride:y * stride + w * 4])
	}
	return Image{pixels = pixels, w = w, h = hgt}, true
}

// Encodes only, returning the controller error without waiting. On success the frame
// is committed, awaited and completed. On failure the buffer is discarded.
try_render :: proc(h: ^Harness, p: mv.Prepare_Params) -> (err: Error) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(metal.PIXEL_FORMAT, NS.UInteger(p.pixels.x), NS.UInteger(p.pixels.y), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := h.renderer.device->newTextureWithDescriptor(td)
	if tex == nil {
		return .Overlay
	}
	defer tex->release()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	rpd->colorAttachments()->object(0)->setTexture(tex)
	cmd := h.renderer.queue->commandBuffer()
	tok, eerr, _ := controller_encode(&h.ctl, cmd, rpd, tex, p)
	if eerr != .None {
		return eerr
	}
	cmd->commit()
	cmd->waitUntilCompleted()
	controller_frame_complete(&h.ctl, tok, cmd->status() == .Completed)
	return .None
}

// A rectangle in target points: x, y, width, height.
Box :: struct {
	x, y, w, h: f64,
}

c8 :: proc(x: f32) -> int {
	return int(math.floor(f64(x) * 255 + 0.5))
}

near :: proc(got, want: [4]int, tol := 3) -> bool {
	for i in 0 ..< 4 {
		if abs(got[i] - want[i]) > tol {
			return false
		}
	}
	return true
}
