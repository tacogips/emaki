#+build darwin
package rich_paint

// Offscreen Metal harness. Only the tests create command buffers, blit to shared storage,
// wait and read back. Production code never does.

import "core:math"
import "core:testing"
import rl "../rich_layout"
import t_ "../typography"
import metal "../../vendor/gekko/metal"
import text "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

CLEAR :: [4]f32{0.9, 0.85, 0.7, 1}

Rig :: struct {
	renderer: metal.Renderer,
	tp:       text.Painter,
	painter:  Painter,
}

rig_init :: proc(tt: ^testing.T, r: ^Rig, limits := DEFAULT_LIMITS, allocator := context.allocator) -> bool {
	if err := metal.renderer_init(&r.renderer); !testing.expectf(tt, err == "", "renderer_init: %s", err) {
		if len(err) > 0 {delete(err)}
		return false
	}
	if e := text.painter_init(&r.tp, &r.renderer); !testing.expectf(tt, e == .None, "text.painter_init: %v", e) {
		metal.renderer_destroy(&r.renderer)
		return false
	}
	if e := painter_init(&r.painter, &r.renderer, &r.tp, allocator, limits); !testing.expectf(tt, e == .None, "painter_init: %v", e) {
		text.painter_destroy(&r.tp)
		metal.renderer_destroy(&r.renderer)
		return false
	}
	return true
}

rig_destroy :: proc(tt: ^testing.T, r: ^Rig) {
	testing.expect_value(tt, painter_destroy(&r.painter), Error.None)
	text.painter_destroy(&r.tp)
	metal.renderer_destroy(&r.renderer)
}

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

clear_byte :: proc(k: int) -> int {
	c := CLEAR
	return int(math.round(f64(c[k]) * 255))
}

pixel :: proc(img: Image, x, y: int) -> [4]int {
	o := 4 * (y * img.w + x)
	return {int(img.px[o]), int(img.px[o + 1]), int(img.px[o + 2]), int(img.px[o + 3])}
}

is_clear :: proc(img: Image, x, y: int) -> bool {
	p := pixel(img, x, y)
	return p[0] == clear_byte(0) && p[1] == clear_byte(1) && p[2] == clear_byte(2) && p[3] == clear_byte(3)
}

// ink_in counts pixels differing from the clear color inside the half-open pixel box.
ink_in :: proc(img: Image, b: metal.Pixel_Box) -> int {
	n := 0
	for y in max(b.top, 0) ..< min(b.bottom, img.h) {
		for x in max(b.left, 0) ..< min(b.right, img.w) {
			if !is_clear(img, x, y) {
				n += 1
			}
		}
	}
	return n
}

// ink_outside counts non-clear pixels outside the half-open pixel box.
ink_outside :: proc(img: Image, b: metal.Pixel_Box) -> int {
	n := 0
	for y in 0 ..< img.h {
		for x in 0 ..< img.w {
			inside := x >= b.left && x < b.right && y >= b.top && y < b.bottom
			if !inside && !is_clear(img, x, y) {
				n += 1
			}
		}
	}
	return n
}

Panel_Case :: struct {
	view:   rl.View,
	params: Panel_Params,
}

Target_Rig :: struct {
	tex:     ^MTL.Texture,
	logical: [2]f64,
	pixels:  [2]int,
}

make_target :: proc(tt: ^testing.T, r: ^Rig, logical: [2]f64, scale: f64) -> (tr: Target_Rig, ok: bool) {
	tr.logical = logical
	tr.pixels = {int(math.round(logical.x * scale)), int(math.round(logical.y * scale))}
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(metal.PIXEL_FORMAT, NS.UInteger(tr.pixels.x), NS.UInteger(tr.pixels.y), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tr.tex = r.renderer.device->newTextureWithDescriptor(td)
	return tr, testing.expect(tt, tr.tex != nil, "target texture")
}

target_rpd :: proc(tr: Target_Rig) -> ^MTL.RenderPassDescriptor {
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	att := rpd->colorAttachments()->object(0)
	att->setTexture(tr.tex)
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(MTL.ClearColor{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])})
	return rpd
}

@(private = "file")
align256 :: proc(v: int) -> int {
	return (v + 255) / 256 * 256
}

// readback appends a blit to `cmd` and returns a function-free handle: the caller commits,
// waits and then calls `decode_readback`.
Readback :: struct {
	buffer: ^MTL.Buffer,
	stride: int,
	w, h:   int,
}

readback_encode :: proc(tt: ^testing.T, r: ^Rig, cmd: ^MTL.CommandBuffer, tr: Target_Rig) -> (rb: Readback, ok: bool) {
	rb.w, rb.h = tr.pixels.x, tr.pixels.y
	rb.stride = align256(4 * rb.w)
	rb.buffer = r.renderer.device->newBufferWithLength(NS.UInteger(rb.stride * rb.h), MTL.ResourceOptions{})
	if !testing.expect(tt, rb.buffer != nil, "readback buffer") {return}
	blit := cmd->blitCommandEncoder()
	if !testing.expect(tt, blit != nil, "blit encoder") {return}
	blit->copyFromTexture(tr.tex, 0, 0, MTL.Origin{0, 0, 0}, MTL.Size{NS.UInteger(rb.w), NS.UInteger(rb.h), 1}, rb.buffer, 0, NS.UInteger(rb.stride), NS.UInteger(rb.stride * rb.h))
	blit->endEncoding()
	return rb, true
}

readback_decode :: proc(rb: Readback) -> Image {
	bytes := ([^]byte)(rb.buffer->contents())[:rb.stride * rb.h]
	img := Image {
		w  = rb.w,
		h  = rb.h,
		px = make([]u8, rb.w * rb.h * 4, context.temp_allocator),
	}
	for y in 0 ..< rb.h {
		for x in 0 ..< rb.w {
			o := y * rb.stride + 4 * x
			d := 4 * (y * rb.w + x)
			img.px[d + 0] = bytes[o + 2]
			img.px[d + 1] = bytes[o + 1]
			img.px[d + 2] = bytes[o + 0]
			img.px[d + 3] = bytes[o + 3]
		}
	}
	return img
}

// render draws `panels` in order into a fresh target at `scale`, waits for completed
// status and returns the readback. The frame is submitted and completed.
render :: proc(
	tt: ^testing.T,
	r: ^Rig,
	logical: [2]f64,
	scale: f64,
	panels: []Panel_Case,
	hook: proc(user: rawptr) = nil,
	user: rawptr = nil,
) -> (
	img: Image,
	ok: bool,
) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	tr := make_target(tt, r, logical, scale) or_return
	defer tr.tex->release()
	rpd := target_rpd(tr)
	cmd := r.renderer.queue->commandBuffer()
	if !testing.expect(tt, cmd != nil, "command buffer") {return}
	frame, err := begin_frame(&r.painter, cmd, rpd, tr.tex, logical, true, MTL.ClearColor{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])})
	if !testing.expectf(tt, err == .None, "begin_frame: %v", err) {return}
	handles := make([]Panel_Handle, len(panels), context.temp_allocator)
	for i in 0 ..< len(panels) {
		handles[i], err = prepare_panel(&r.painter, frame, panels[i].view, &panels[i].params)
		if !testing.expectf(tt, err == .None, "prepare_panel %d: %v", i, err) {
			abort(&r.painter, frame)
			return
		}
	}
	if hook != nil {
		hook(user) // e.g. destroy the layout: prepared panels must not depend on it
	}
	enc := cmd->renderCommandEncoderWithDescriptor(rpd)
	if !testing.expect(tt, enc != nil, "encoder") {
		abort(&r.painter, frame)
		return
	}
	for h, i in handles {
		if e := encode_panel(&r.painter, h, enc); !testing.expectf(tt, e == .None, "encode_panel %d: %v", i, e) {
			enc->endEncoding()
			abort(&r.painter, frame)
			return
		}
	}
	enc->endEncoding()
	token, serr := submit(&r.painter, frame)
	if !testing.expectf(tt, serr == .None, "submit: %v", serr) {return}
	rb, rok := readback_encode(tt, r, cmd, tr)
	if !rok {
		return
	}
	defer rb.buffer->release()
	cmd->commit()
	cmd->waitUntilCompleted()
	status_ok := testing.expectf(tt, cmd->status() == .Completed, "command status %v", cmd->status())
	testing.expect_value(tt, complete(&r.painter, token), Error.None)
	if !status_ok {return}
	return readback_decode(rb), true
}

// ---------------------------------------------------------------------------
// Fixtures

Layout :: struct {
	plan: rl.Plan,
	work: rl.Workspace,
}

layout_init :: proc(tt: ^testing.T, l: ^Layout) -> bool {
	return testing.expect_value(tt, rl.workspace_init(&l.work, context.allocator), rl.Error.None)
}

layout_destroy :: proc(l: ^Layout) {
	rl.plan_destroy(&l.plan)
	rl.workspace_destroy(&l.work)
}

// layout_build shapes `body` with Helvetica 16 / line height 20 inside a viewport whose
// left edge is `viewport_x` (40 when a gutter is drawn).
layout_build :: proc(tt: ^testing.T, l: ^Layout, body: string, viewport_x: i32, width: i32, height: i32) -> (rl.View, bool) {
	font, status := t_.named_font("Helvetica")
	if !testing.expect_value(tt, status, t_.Status.Ok) {
		return {}, false
	}
	options := rl.Options {
		inputs = rl.Inputs{viewport = rl.IRect{viewport_x, 0, width, height}, wrap_width = width, wrap = true},
		font = t_.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		foreground = rl.Color{0, 0, 0, 1},
	}
	err := rl.build(&l.plan, &l.work, rl.Content{text = body}, options)
	if !testing.expect_value(tt, err, rl.Error.None) {
		return {}, false
	}
	return rl.view(&l.plan), true
}

default_params :: proc(v: rl.View, logical: [2]f64) -> Panel_Params {
	return Panel_Params {
		bounds = metal.Rect{0, 0, logical.x, logical.y},
		clip = metal.Rect{0, 0, logical.x, logical.y},
		composition = Color{0.2, 0.2, 0.9, 1},
		cursor = Color{0, 0, 0, 1},
		content_key = v.inputs.content_key,
		font_key = v.inputs.font_key,
	}
}

SCALES :: [2]f64{1, 2}

// An open frame over a fresh target, for tests that inspect or break the lifecycle.
Open_Frame :: struct {
	tr:    Target_Rig,
	cmd:   ^MTL.CommandBuffer,
	rpd:   ^MTL.RenderPassDescriptor,
	frame: Frame_Handle,
}

open_frame :: proc(tt: ^testing.T, r: ^Rig, logical: [2]f64, scale: f64) -> (of: Open_Frame, ok: bool) {
	of.tr = make_target(tt, r, logical, scale) or_return
	of.rpd = target_rpd(of.tr)
	of.cmd = r.renderer.queue->commandBuffer()
	if !testing.expect(tt, of.cmd != nil, "command buffer") {
		of.tr.tex->release()
		return
	}
	err: Error
	of.frame, err = begin_frame(&r.painter, of.cmd, of.rpd, of.tr.tex, logical, true, MTL.ClearColor{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])})
	if !testing.expectf(tt, err == .None, "begin_frame: %v", err) {
		of.tr.tex->release()
		return
	}
	return of, true
}

// close_frame abandons the frame if it is still pending and releases the target.
close_frame :: proc(r: ^Rig, of: Open_Frame) {
	abort(&r.painter, of.frame) // Stale when the test already retired it
	of.tr.tex->release()
}

frame_slabs :: proc(r: ^Rig, of: Open_Frame) -> ^Frame_Rec {
	return &r.painter.frames[of.frame.slot]
}

// synthetic_view builds a View without shaping: only what the painter consumes.
synthetic_view :: proc(viewport: rl.IRect, rows: []rl.Row, backgrounds: []rl.Background) -> rl.View {
	return rl.View{inputs = rl.Inputs{viewport = viewport}, rows = rows, backgrounds = backgrounds}
}
