#+build darwin
package pdf_reader

// Offscreen macOS Metal tests: the real renderer, painters, image pipeline and a device-backed
// page bitmap cache fed by the deterministic fixture source. Only this file creates a command
// buffer, blits to shared storage, waits and reads back; production code never does. A missing
// Metal device FAILS the gate (it is never reported as a pass).

import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import pc "../pdf_cache"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"

Rig :: struct {
	renderer: metal.Renderer,
	pp:       paths.Painter,
	tp:       text.Painter,
	gpu:      Gpu,
	gpu_ok:   bool,
}

rig_init :: proc(t: ^testing.T, r: ^Rig, inject := Gpu_Inject{}) -> bool {
	if err := metal.renderer_init(&r.renderer); !testing.expectf(t, err == "", "renderer_init (no Metal device?): %s", err) {
		if len(err) > 0 {
			delete(err)
		}
		return false
	}
	if e := paths.painter_init(&r.pp, &r.renderer); !testing.expectf(t, e == .None, "paths.painter_init: %v", e) {
		metal.renderer_destroy(&r.renderer)
		return false
	}
	if e := text.painter_init(&r.tp, &r.renderer); !testing.expectf(t, e == .None, "text.painter_init: %v", e) {
		paths.painter_destroy(&r.pp)
		metal.renderer_destroy(&r.renderer)
		return false
	}
	r.gpu.inject = inject
	return true
}

rig_gpu :: proc(t: ^testing.T, r: ^Rig) -> bool {
	if e := gpu_init(&r.gpu, &r.renderer, &r.pp, &r.tp); !testing.expectf(t, e == .None, "gpu_init: %v (image painter %v)", e, r.gpu.image_error) {
		return false
	}
	r.gpu_ok = true
	return true
}

rig_destroy :: proc(r: ^Rig) {
	if r.gpu_ok {
		gpu_destroy(&r.gpu)
	}
	text.painter_destroy(&r.tp)
	paths.painter_destroy(&r.pp)
	metal.renderer_destroy(&r.renderer)
}

// ---------------------------------------------------------------------------------------
// Offscreen pass with real Metal readback

CLEAR :: [4]f32{0.2, 0.4, 0.6, 1}

Image_Rb :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

align256 :: proc(v: int) -> int {
	return (v + 255) / 256 * 256
}

Pass :: struct {
	r:      ^Rig,
	w, h:   int,
	tex:    ^MTL.Texture,
	cmd:    ^MTL.CommandBuffer,
	enc:    ^MTL.RenderCommandEncoder,
}

pass_begin :: proc(t: ^testing.T, r: ^Rig, w, h: int) -> (p: Pass, ok: bool) {
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(metal.PIXEL_FORMAT, NS.UInteger(w), NS.UInteger(h), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := r.renderer.device->newTextureWithDescriptor(td)
	if !testing.expect(t, tex != nil, "texture") {
		return
	}
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	att := rpd->colorAttachments()->object(0)
	att->setTexture(tex)
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(MTL.ClearColor{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])})
	cmd := r.renderer.queue->commandBuffer()
	if !testing.expect(t, cmd != nil, "command buffer") {
		tex->release()
		return
	}
	enc := cmd->renderCommandEncoderWithDescriptor(rpd)
	if !testing.expect(t, enc != nil, "encoder") {
		tex->release()
		return
	}
	enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h), 0, 1})
	return Pass{r = r, w = w, h = h, tex = tex, cmd = cmd, enc = enc}, true
}

// Ends encoding without committing: the unsubmitted buffer is discarded.
pass_discard :: proc(p: ^Pass) {
	p.enc->endEncoding()
	p.tex->release()
	p^ = {}
}

// Ends encoding, blits to shared storage, commits, waits and decodes (BGRA to RGBA).
pass_finish :: proc(t: ^testing.T, p: ^Pass) -> (img: Image_Rb, ok: bool) {
	w, h := p.w, p.h
	p.enc->endEncoding()
	stride := align256(4 * w)
	buffer := p.r.renderer.device->newBufferWithLength(NS.UInteger(stride * h), MTL.ResourceOptions{})
	defer p.tex->release()
	if !testing.expect(t, buffer != nil, "readback buffer") {
		return
	}
	defer buffer->release()
	blit := p.cmd->blitCommandEncoder()
	if !testing.expect(t, blit != nil, "blit encoder") {
		return
	}
	blit->copyFromTexture(p.tex, 0, 0, MTL.Origin{0, 0, 0}, MTL.Size{NS.UInteger(w), NS.UInteger(h), 1}, buffer, 0, NS.UInteger(stride), NS.UInteger(stride * h))
	blit->endEncoding()
	p.cmd->commit()
	p.cmd->waitUntilCompleted()
	if !testing.expectf(t, p.cmd->status() == .Completed, "command status %v", p.cmd->status()) {
		return
	}
	bytes := ([^]byte)(buffer->contents())[:stride * h]
	img = Image_Rb {
		w  = w,
		h  = h,
		px = make([]u8, w * h * 4, context.temp_allocator),
	}
	for y in 0 ..< h {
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

pixel_at :: proc(img: Image_Rb, x, y: int) -> [4]u8 {
	o := 4 * (y * img.w + x)
	return {img.px[o], img.px[o + 1], img.px[o + 2], img.px[o + 3]}
}

// The pixel containing logical point (lx, ly) at `scale`.
sample_at :: proc(img: Image_Rb, scale: int, lx, ly: int) -> [4]u8 {
	return pixel_at(img, lx * scale, ly * scale)
}

clear_bytes :: proc() -> [4]u8 {
	return {51, 102, 153, 255}
}

near :: proc(a, b: [4]u8, tol: int) -> bool {
	for i in 0 ..< 4 {
		if abs(int(a[i]) - int(b[i])) > tol {
			return false
		}
	}
	return true
}

// Logical target 700 x 900 at an integer scale; bounds (0, 0, 700, 900); page 0 is 600 x 800
// at x 50 .. 650, y 0 .. 800.
gpu_params :: proc(scale: int) -> Frame_Params {
	return Frame_Params {
		logical = {700, 900},
		pixels = {700 * scale, 900 * scale},
		clip = {0, 0, 700, 900},
	}
}

gpu_reader :: proc(t: ^testing.T, e: ^Env, r: ^Reader) -> bool {
	if !new_reader(t, e, r, 900) {
		return false
	}
	return testing.expect_value(t, reader_set_bounds(r, true, Rect{0, 0, 700, 900}), Error.None)
}

// Encodes and renders one frame with the real GPU and retires its ticket.
draw_frame :: proc(t: ^testing.T, rig: ^Rig, e: ^Env, r: ^Reader, scale: int) -> (img: Image_Rb, ok: bool) {
	return draw_params(t, rig, e, r, gpu_params(scale), nil)
}

// Same with explicit frame parameters and optional host quads drawn AFTER ticket_encode on the
// same encoder: they only appear when the reader restored the full scissor.
draw_params :: proc(t: ^testing.T, rig: ^Rig, e: ^Env, r: ^Reader, prm: Frame_Params, host: []metal.Quad) -> (img: Image_Rb, ok: bool) {
	tk, err := reader_prepare(r, &rig.gpu, prm, e.alloc)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	p, pok := pass_begin(t, rig, prm.pixels.x, prm.pixels.y)
	if !pok {
		ticket_abort(tk)
		return
	}
	eerr, partial := ticket_encode(tk, p.enc, p.tex)
	if !testing.expectf(t, eerr == .None && !partial, "ticket_encode: %v partial %v", eerr, partial) {
		pass_discard(&p)
		ticket_abort(tk)
		return
	}
	if len(host) > 0 {
		metal.emit_quads(&rig.renderer, p.enc, prm.logical, prm.pixels, host, nil)
	}
	if !testing.expect_value(t, ticket_submit(tk, p.cmd), Error.None) {
		pass_discard(&p)
		ticket_abort(tk)
		return
	}
	img, ok = pass_finish(t, &p)
	retire_all(t, e)
	return
}

// The completion handler may run a moment after waitUntilCompleted returns.
retire_all :: proc(t: ^testing.T, e: ^Env) {
	start := time.tick_now()
	for {
		registry_retire_done(&e.reg)
		if e.reg.live_tickets == 0 {
			return
		}
		if time.duration_seconds(time.tick_since(start)) > 10 {
			testing.expect(t, false, "ticket was not retired after GPU completion")
			return
		}
		time.sleep(500 * time.Microsecond)
	}
}

QUADRANTS :: [4][2]int{{200, 200}, {500, 200}, {200, 600}, {500, 600}}
QUADRANT_COLORS :: [4][4]u8{{230, 30, 30, 255}, {30, 230, 30, 255}, {30, 30, 230, 255}, {230, 230, 30, 255}}

check_page_zero :: proc(t: ^testing.T, img: Image_Rb, scale: int) {
	pts := QUADRANTS
	cols := QUADRANT_COLORS
	for i in 0 ..< 4 {
		got := sample_at(img, scale, pts[i].x, pts[i].y)
		testing.expectf(t, near(got, cols[i], 2), "scale %d quadrant %d: got %v want %v", scale, i, got, cols[i])
	}
	// The width-specific center marker: red 30 + width % 200 with width 600 * scale.
	marker := [4]u8{u8(30 + (600 * scale) % 200), 128, 128, 255}
	got := sample_at(img, scale, 350, 400)
	testing.expectf(t, near(got, marker, 2), "scale %d center marker: got %v want %v", scale, got, marker)
}

@(private = "file")
run_pixels :: proc(t: ^testing.T, scale: int) {
	rig: Rig
	if !rig_init(t, &rig) {
		return
	}
	defer rig_destroy(&rig)
	if !rig_gpu(t, &rig) {
		return
	}
	e: Env
	ok := env_init(t, &e, 5, rig.renderer.device)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !gpu_reader(t, &e, &r) {
		return
	}
	defer reader_release(&r)

	// Nothing rendered yet (the worker is gated): paper and label only, no page content.
	fixture_close_gates(&e.fx, 0, 1, 2)
	first, fok := draw_frame(t, &rig, &e, &r, scale)
	if !fok {
		return
	}
	got := sample_at(first, scale, 200, 200)
	testing.expectf(t, !near(got, QUADRANT_COLORS[0], 8), "placeholder shows page content: %v", got)
	testing.expect_value(t, e.reg.live_leases, 0)

	// Open the gate and let the cache upload the textures.
	fixture_open_gates(&e.fx)
	if !settle(t, &e) {
		return
	}
	img, iok := draw_frame(t, &rig, &e, &r, scale)
	if !iok {
		return
	}
	check_page_zero(t, img, scale)
	// The gap between pages and the margin keep the target clear color or the host background:
	// the page is clipped to its rectangle, so a point left of x = 50 is not page content.
	left := sample_at(img, scale, 20, 200)
	testing.expectf(t, !near(left, QUADRANT_COLORS[0], 8), "margin shows page content: %v", left)
	testing.expect_value(t, e.reg.live_leases, 0)
	testing.expect_value(t, e.reg.tickets_retired, e.reg.tickets_prepared)
}

@(test)
test_metal_pixels_1x :: proc(t: ^testing.T) {
	run_pixels(t, 1)
}

@(test)
test_metal_pixels_2x :: proc(t: ^testing.T) {
	run_pixels(t, 2)
}

// A submitted ticket keeps its image leases through GPU completion even after the reader is
// released and the cache has dropped every entry.
@(test)
test_metal_lease_survives_release :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {
		return
	}
	defer rig_destroy(&rig)
	if !rig_gpu(t, &rig) {
		return
	}
	e: Env
	ok := env_init(t, &e, 5, rig.renderer.device)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !gpu_reader(t, &e, &r) {
		return
	}
	defer reader_release(&r)
	// Warm the cache.
	warm, werr := reader_prepare(&r, &rig.gpu, gpu_params(1), e.alloc)
	if !testing.expect_value(t, werr, Error.None) {
		return
	}
	ticket_abort(warm)
	if !settle(t, &e) {
		return
	}

	prm := gpu_params(1)
	tk, err := reader_prepare(&r, &rig.gpu, prm, e.alloc)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	held := ticket_leases(tk)
	testing.expect(t, held >= 1)
	p, pok := pass_begin(t, &rig, prm.pixels.x, prm.pixels.y)
	if !pok {
		ticket_abort(tk)
		return
	}
	if eerr, partial := ticket_encode(tk, p.enc, p.tex); !testing.expectf(t, eerr == .None && !partial, "ticket_encode: %v", eerr) {
		pass_discard(&p)
		ticket_abort(tk)
		return
	}
	// Submitted but not committed: the buffer stays pending while everything else goes away.
	if !testing.expect_value(t, ticket_submit(tk, p.cmd), Error.None) {
		pass_discard(&p)
		ticket_abort(tk)
		return
	}
	testing.expect(t, reader_release(&r))
	registry_flush(&e.reg)
	testing.expect_value(t, e.reg.live_leases, held)
	testing.expect_value(t, e.reg.consumer_releases, 1)
	testing.expect_value(t, pc.live_entries(pc.cache_core(&e.cache)), 0)
	// The painted entries were dropped through the shared sink while their leases live on.
	testing.expect(t, e.drops >= 1, "painted entries are delivered as drops")

	img, fok := pass_finish(t, &p)
	if fok {
		check_page_zero(t, img, 1)
	}
	retire_all(t, &e)
	testing.expect_value(t, e.reg.live_leases, 0)
	testing.expect_value(t, e.reg.tickets_retired, 1)
}

// Failure injection: nothing is leaked and every ticket stays abortable.
@(test)
test_metal_injected_failures :: proc(t: ^testing.T) {
	// A missing pipeline: gpu_init fails and the Gpu is not usable.
	{
		rig: Rig
		if !rig_init(t, &rig, Gpu_Inject{fail_pipeline = true}) {
			return
		}
		defer rig_destroy(&rig)
		testing.expect_value(t, gpu_init(&rig.gpu, &rig.renderer, &rig.pp, &rig.tp), Error.Metal)
		testing.expect(t, !rig.gpu.ready)
	}
	// The first encode span fails: partial or not, the discarded buffer leaves the ticket abortable.
	{
		rig: Rig
		if !rig_init(t, &rig, Gpu_Inject{fail_encode_at = 1}) {
			return
		}
		defer rig_destroy(&rig)
		if !rig_gpu(t, &rig) {
			return
		}
		e: Env
		ok := env_init(t, &e, 5, rig.renderer.device)
		defer env_destroy(t, &e)
		if !ok {
			return
		}
		r: Reader
		if !gpu_reader(t, &e, &r) {
			return
		}
		defer reader_release(&r)
		prm := gpu_params(1)
		tk, err := reader_prepare(&r, &rig.gpu, prm, e.alloc)
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		p, pok := pass_begin(t, &rig, prm.pixels.x, prm.pixels.y)
		if !pok {
			ticket_abort(tk)
			return
		}
		eerr, _ := ticket_encode(tk, p.enc, p.tex)
		testing.expect(t, eerr != .None, "the injected encode failure is reported")
		pass_discard(&p)
		testing.expect(t, ticket_abort(tk))
		testing.expect_value(t, e.reg.live_tickets, 0)
		testing.expect_value(t, e.reg.live_leases, 0)
	}
	// A failing build step during preparation leaves no ticket and no lease behind.
	{
		rig: Rig
		if !rig_init(t, &rig, Gpu_Inject{fail_step_at = 1}) {
			return
		}
		defer rig_destroy(&rig)
		if e := gpu_init(&rig.gpu, &rig.renderer, &rig.pp, &rig.tp); e != .None {
			testing.expect(t, !rig.gpu.ready)
			return
		}
		rig.gpu_ok = true
		e: Env
		ok := env_init(t, &e, 5, rig.renderer.device)
		defer env_destroy(t, &e)
		if !ok {
			return
		}
		fixture_close_gates(&e.fx, 0, 1, 2)
		r: Reader
		if !gpu_reader(t, &e, &r) {
			return
		}
		defer reader_release(&r)
		tk, err := reader_prepare(&r, &rig.gpu, gpu_params(1), e.alloc)
		testing.expect(t, err != .None && tk == nil, "the injected step failure is reported")
		testing.expect_value(t, e.reg.live_tickets, 0)
		testing.expect_value(t, e.reg.live_leases, 0)
	}
}

@(test)
test_image_painter_reinit_preserves_live_resources :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	if !rig_gpu(t, &rig) {return}
	before := rig.gpu.image_painter
	testing.expect_value(t, gpu_init(&rig.gpu, &rig.renderer, &rig.pp, &rig.tp), Error.Bad_Input)
	testing.expect(t, rig.gpu.ready && rig.gpu.image_painter == before)
}
