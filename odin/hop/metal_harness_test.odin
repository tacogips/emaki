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
import gt "../../vendor/gekko/gputest"
import rf "../../vendor/gekko/gputest/frame"
import ui "../../vendor/gekko/ui"
import NS "core:sys/darwin/Foundation"

// Keep at a stable address: the view and controller hold pointers into it.
Harness :: struct {
	eng:      editor.Engine,
	scene:    ui.Window,
	fixture:  gt.Fixture,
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
	policy: Label_Policy = .Bounded,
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
	if !testing.expect_value(t, gt.init(&h.fixture), gt.Status.Ok) {
		ui.window_close(&h.scene)
		editor.engine_destroy(&h.eng)
		return false
	}
	id, idok := ui.window_allocate_id(&h.scene)
	testing.expect(t, idok)
	verr := mv.init(&h.view, &h.eng, &h.scene, id, gt.renderer(&h.fixture), mv.style_default())
	if !testing.expectf(t, verr == .None, "view init: %v %s", verr, mv.view_detail(&h.view)) {
		assert(gt.destroy(&h.fixture) == .Ok)
		ui.window_close(&h.scene)
		editor.engine_destroy(&h.eng)
		return false
	}
	h.up = true
	ca := allocator
	if ca.procedure == nil {
		ca = context.allocator
	}
	if !testing.expect_value(t, controller_init(&h.ctl, &h.eng, &h.view, keys, style, ca, policy), Error.None) {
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
	assert(gt.destroy(&h.fixture) == .Ok)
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

// Encodes the prepared frame (base + overlay), appends a readback blit, waits for
// successful GPU completion and returns the pixels.
render :: proc(t: ^testing.T, h: ^Harness, p: mv.Prepare_Params) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	w, hgt := p.pixels.x, p.pixels.y
	frame: rf.Frame
	if !testing.expect_value(t, rf.begin(&frame, &h.fixture, p.pixels), gt.Status.Ok) {return}
	defer rf.release(&frame)
	tok, err, verr := controller_encode(&h.ctl, frame.cmd, frame.pass, frame.target, p)
	if !testing.expectf(t, err == .None, "controller_encode: %v (view %v)", err, verr) {
		return
	}
	status := rf.finish(&frame, true)
	controller_frame_complete(&h.ctl, tok, status == .Ok)
	if !testing.expect_value(t, status, gt.Status.Ok) {return}
	pixels, read := gt.take_bgra(&frame.work)
	if !testing.expect_value(t, read, gt.Status.Ok) {return}
	return Image{pixels = pixels, w = w, h = hgt}, true
}

// Encodes only, returning the controller error without waiting. On success the frame
// is committed, awaited and completed. On failure the buffer is discarded.
try_render :: proc(h: ^Harness, p: mv.Prepare_Params) -> (err: Error) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	frame: rf.Frame
	if rf.begin(&frame, &h.fixture, p.pixels) != .Ok {return .Overlay}
	defer rf.release(&frame)
	tok, eerr, _ := controller_encode(&h.ctl, frame.cmd, frame.pass, frame.target, p)
	if eerr != .None {
		return eerr
	}
	status := rf.finish(&frame)
	controller_frame_complete(&h.ctl, tok, status == .Ok)
	if status != .Ok {return .Overlay}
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
