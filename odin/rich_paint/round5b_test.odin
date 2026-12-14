#+build darwin
package rich_paint

// Round 5 acceptance tests, groups 4 and 5 of review-r4.md R4-4:
//   4. begin_frame descriptor validation matrix (target format, sample count, usage, wrong or
//      resolving attachments, render-target size overrides, committed command buffer,
//      non-finite clear color, clear_pass versus load action).
//   5. allocation-failure injection into prepare_panel: every allocation the painter makes
//      while preparing one cold panel is failed in turn; each failure must roll back the frame
//      slabs, pins and holds, and the same frame (or a fresh one) must stay usable.

import "base:runtime"
import "core:math"
import "core:testing"
import rl "../rich_layout"
import metal "../../vendor/gekko/metal"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

// ---------------------------------------------------------------------------
// Group 4: begin_frame descriptor validation matrix

CLEAR_COLOR :: MTL.ClearColor{0.9, 0.85, 0.7, 1}

@(private = "file")
new_texture :: proc(rig: ^Rig, format: MTL.PixelFormat, w, h: int, usage: MTL.TextureUsage, kind: MTL.TextureType = ._2D, samples: int = 1) -> ^MTL.Texture {
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(format, NS.UInteger(w), NS.UInteger(h), false)
	if kind != ._2D {
		td->setTextureType(kind)
		td->setSampleCount(NS.UInteger(samples))
	}
	td->setUsage(usage)
	td->setStorageMode(.Private)
	return rig.renderer.device->newTextureWithDescriptor(td)
}

@(private = "file")
rpd_for :: proc(tex: ^MTL.Texture, load: MTL.LoadAction = .Clear) -> ^MTL.RenderPassDescriptor {
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	att := rpd->colorAttachments()->object(0)
	att->setTexture(tex)
	att->setLoadAction(load)
	att->setStoreAction(.Store)
	att->setClearColor(CLEAR_COLOR)
	return rpd
}

// reject asserts that one rejected begin_frame leaves the single slot free.
@(private = "file")
reject :: proc(tt: ^testing.T, p: ^Painter, label: string, cmd: ^MTL.CommandBuffer, rpd: ^MTL.RenderPassDescriptor, tex: ^MTL.Texture, logical: [2]f64, clear_pass: bool, clear: MTL.ClearColor, want: Error) {
	h, err := begin_frame(p, cmd, rpd, tex, logical, clear_pass, clear)
	testing.expectf(tt, err == want, "%s: got %v, want %v", label, err, want)
	if err == .None {
		// An unexpectedly accepted frame must not cascade into .Busy / .Pinned noise.
		_ = abort(p, h)
	}
	testing.expectf(tt, ledger_idle(&p.ledger), "%s: a rejected begin_frame reserved the slot", label)
}

@(private = "file")
fresh_cmd :: proc(tt: ^testing.T, rig: ^Rig) -> ^MTL.CommandBuffer {
	cmd := rig.renderer.queue->commandBuffer()
	testing.expect(tt, cmd != nil, "command buffer")
	return cmd
}

@(private = "file")
accepts :: proc(tt: ^testing.T, rig: ^Rig, label: string, rpd: ^MTL.RenderPassDescriptor, tex: ^MTL.Texture, logical: [2]f64, clear_pass: bool, clear: MTL.ClearColor) {
	cmd := rig.renderer.queue->commandBuffer()
	h, err := begin_frame(&rig.painter, cmd, rpd, tex, logical, clear_pass, clear)
	testing.expectf(tt, err == .None, "%s: got %v", label, err)
	if err == .None {
		testing.expect_value(tt, abort(&rig.painter, h), Error.None)
	}
}

@(test)
begin_frame_validates_the_pass_descriptor_matrix_without_reserving_a_slot :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	limits := DEFAULT_LIMITS
	limits.max_frames = 1 // any leaked reservation makes the next begin_frame return Busy
	rig: Rig
	if !rig_init(tt, &rig, limits) {return}
	defer rig_destroy(tt, &rig)
	p := &rig.painter
	W, H := 100, 40
	logical := [2]f64{f64(W), f64(H)}

	good := new_texture(&rig, metal.PIXEL_FORMAT, W, H, {.RenderTarget})
	if !testing.expect(tt, good != nil, "target texture") {return}
	defer good->release()

	// Wrong target pixel format (not Gekko's BGRA8).
	{
		other := MTL.PixelFormat.RGBA8Unorm if metal.PIXEL_FORMAT != .RGBA8Unorm else .RGBA16Float
		t := new_texture(&rig, other, W, H, {.RenderTarget})
		if testing.expect(tt, t != nil, "wrong-format texture") {
			defer t->release()
			reject(tt, p, "pixel format", fresh_cmd(tt, &rig), rpd_for(t), t, logical, true, CLEAR_COLOR, .Metal)
		}
	}
	// Multisampled target.
	{
		t := new_texture(&rig, metal.PIXEL_FORMAT, W, H, {.RenderTarget}, ._2DMultisample, 4)
		if t != nil {
			defer t->release()
			reject(tt, p, "sample count 4", fresh_cmd(tt, &rig), rpd_for(t), t, logical, true, CLEAR_COLOR, .Metal)
		}
	}
	// Target without the RenderTarget usage bit.
	{
		t := new_texture(&rig, metal.PIXEL_FORMAT, W, H, {.ShaderRead})
		if testing.expect(tt, t != nil, "read-only texture") {
			defer t->release()
			reject(tt, p, "missing RenderTarget usage", fresh_cmd(tt, &rig), rpd_for(t), t, logical, true, CLEAR_COLOR, .Metal)
		}
	}
	// Attachment 0 binds another texture, or none at all.
	{
		other := new_texture(&rig, metal.PIXEL_FORMAT, W, H, {.RenderTarget})
		if testing.expect(tt, other != nil, "second texture") {
			defer other->release()
			reject(tt, p, "attachment binds another texture", fresh_cmd(tt, &rig), rpd_for(other), good, logical, true, CLEAR_COLOR, .Bad_Input)
		}
		reject(tt, p, "attachment has no texture", fresh_cmd(tt, &rig), MTL.RenderPassDescriptor.renderPassDescriptor(), good, logical, true, CLEAR_COLOR, .Bad_Input)
	}
	// Attachment overrides and extra attachments are all rejected as Metal errors.
	{
		Case :: enum {
			Resolve,
			Color1,
			Level,
			Slice,
			Depth_Plane,
			Width,
			Height,
			Array_Length,
			Depth,
			Stencil,
		}
		for c in Case {
			rpd := rpd_for(good)
			att := rpd->colorAttachments()->object(0)
			switch c {
			case .Resolve: att->setResolveTexture(good)
			case .Color1: rpd->colorAttachments()->object(1)->setTexture(good)
			case .Level: att->setLevel(1)
			case .Slice: att->setSlice(1)
			case .Depth_Plane: att->setDepthPlane(1)
			case .Width: rpd->setRenderTargetWidth(NS.UInteger(W + 1))
			case .Height: rpd->setRenderTargetHeight(NS.UInteger(H + 1))
			case .Array_Length: rpd->setRenderTargetArrayLength(2)
			case .Depth: rpd->depthAttachment()->setTexture(good)
			case .Stencil: rpd->stencilAttachment()->setTexture(good)
			}
			reject(tt, p, "attachment override", fresh_cmd(tt, &rig), rpd, good, logical, true, CLEAR_COLOR, .Metal)
		}
	}
	// A command buffer that was already committed is no longer NotEnqueued.
	{
		cmd := fresh_cmd(tt, &rig)
		cmd->commit()
		cmd->waitUntilCompleted()
		reject(tt, p, "committed command buffer", cmd, rpd_for(good), good, logical, true, CLEAR_COLOR, .Metal)
	}
	// Non-finite logical size or one that does not match the texture's integer scale.
	{
		nan := math.nan_f64()
		reject(tt, p, "NaN logical", fresh_cmd(tt, &rig), rpd_for(good), good, {nan, 40}, true, CLEAR_COLOR, .Bad_Input)
		reject(tt, p, "zero logical", fresh_cmd(tt, &rig), rpd_for(good), good, {0, 0}, true, CLEAR_COLOR, .Bad_Input)
		reject(tt, p, "negative logical", fresh_cmd(tt, &rig), rpd_for(good), good, {-100, 40}, true, CLEAR_COLOR, .Bad_Input)
		// Gekko's scale_for_target accepts any positive finite (even non-uniform) scale, so
		// only an infinite logical size or a scale that overflows is rejected.
		reject(tt, p, "infinite logical", fresh_cmd(tt, &rig), rpd_for(good), good, {math.inf_f64(1), 40}, true, CLEAR_COLOR, .Bad_Input)
		reject(tt, p, "overflowing scale", fresh_cmd(tt, &rig), rpd_for(good), good, {1e-308, 40}, true, CLEAR_COLOR, .Bad_Input)
	}
	// clear_pass: the clear color must be finite exactly when the pass clears.
	{
		nan := math.nan_f64()
		inf := math.inf_f64(1)
		reject(tt, p, "NaN clear", fresh_cmd(tt, &rig), rpd_for(good), good, logical, true, MTL.ClearColor{nan, 0, 0, 1}, .Bad_Input)
		reject(tt, p, "Inf clear", fresh_cmd(tt, &rig), rpd_for(good), good, logical, true, MTL.ClearColor{0, inf, 0, 1}, .Bad_Input)
	}

	// What the validation does NOT do (documented in tests.md): Gekko never compares
	// `clear_pass` with the load action of the descriptor, and ignores the clear color of a
	// non-clearing pass. These shapes are accepted, so the painter accepts them as well.
	nan := math.nan_f64()
	accepts(tt, &rig, "non-uniform scale", rpd_for(good), good, {37, 40}, true, CLEAR_COLOR)
	accepts(tt, &rig, "Load action with clear_pass", rpd_for(good, .Load), good, logical, true, CLEAR_COLOR)
	accepts(tt, &rig, "Clear action with clear_pass false", rpd_for(good, .Clear), good, logical, false, CLEAR_COLOR)
	accepts(tt, &rig, "NaN clear color of a non-clearing pass", rpd_for(good, .Load), good, logical, false, MTL.ClearColor{nan, nan, 0, 1})
	// Explicit render-target size overrides that match the texture are valid.
	{
		rpd := rpd_for(good)
		rpd->setRenderTargetWidth(NS.UInteger(W))
		rpd->setRenderTargetHeight(NS.UInteger(H))
		accepts(tt, &rig, "matching size override", rpd, good, logical, true, CLEAR_COLOR)
	}

	// After the whole matrix the slot is still usable and retires exactly once.
	cmd := fresh_cmd(tt, &rig)
	h, err := begin_frame(p, cmd, rpd_for(good), good, logical, true, CLEAR_COLOR)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, abort(p, h), Error.None)
	testing.expect(tt, ledger_idle(&p.ledger) && ledger_safe(&p.ledger))
}

// ---------------------------------------------------------------------------
// Group 5: allocation-failure injection into prepare_panel

Fail_Alloc :: struct {
	backing:   runtime.Allocator,
	armed:     bool,
	countdown: int, // the allocation that makes this reach zero fails
	calls:     int, // allocation attempts while armed
	failed:    int,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.armed {
			f.calls += 1
			f.countdown -= 1
			if f.countdown == 0 {
				f.failed += 1
				return nil, .Out_Of_Memory
			}
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Sweeps the failure point over every allocation of preparing one cold panel (shaped
// Japanese and Latin text, a gutter label and a caret; the selection is collapsed and there is no media element) at 1x and 2x.
@(test)
prepare_panel_rolls_back_atomically_for_every_failing_allocation :: proc(tt: ^testing.T) {
	MAX_SWEEP :: 400
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, "日本語 Hello\nworld ab", 40, 200, 60)
	if !built {return}
	logical := [2]f64{240, 60}

	for scale in SCALES {
		reference: Image
		have_reference := false
		defer if have_reference {delete(reference.px)}
		finished := false
		for k in 1 ..= MAX_SWEEP {
			// A fresh rig per failure point keeps every sweep step cold and deterministic.
			fa := Fail_Alloc{backing = context.allocator}
			rig: Rig
			if !rig_init(tt, &rig, DEFAULT_LIMITS, runtime.Allocator{fail_alloc_proc, &fa}) {return}
			ok := sweep_step(tt, &rig, &fa, view, logical, scale, k, &reference, &have_reference)
			rig_destroy(tt, &rig)
			if !ok {return}
			if fa.failed == 0 {
				finished = true
				break
			}
		}
		testing.expectf(tt, finished, "scale %v: prepare_panel never completed within %d failure points", scale, MAX_SWEEP)
	}
}

// sweep_step fails allocation number k of one prepare_panel. Reports false only on harness
// trouble (the test cannot continue); property violations are recorded on `tt`.
@(private = "file")
sweep_step :: proc(tt: ^testing.T, rig: ^Rig, fa: ^Fail_Alloc, view: rl.View, logical: [2]f64, scale: f64, k: int, reference: ^Image, have_reference: ^bool) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	p := &rig.painter
	params := default_params(view, logical)
	params.gutter = GUTTER_STYLE
	params.cursor = Color{0, 0, 0, 1}
	of, ok := open_frame(tt, rig, logical, scale)
	if !ok {return false}
	defer close_frame(rig, of)

	fa.armed, fa.countdown = true, k
	_, err := prepare_panel(p, of.frame, view, &params)
	fa.armed = false

	if fa.failed == 0 {
		// The failure point lies beyond the last allocation: the panel simply succeeds.
		testing.expectf(tt, err == .None, "k=%d: no allocation failed yet prepare_panel returned %v", k, err)
		return true
	}
	testing.expectf(tt, err == .Out_Of_Memory, "k=%d (scale %v): failed allocation reported as %v", k, scale, err)

	// Atomic rollback: no operation, panel, pin, hold or entry id survives.
	fr := frame_slabs(rig, of)
	testing.expectf(tt, len(fr.quads) == 0 && len(fr.draws) == 0 && len(fr.medias) == 0 && len(fr.spans) == 0 && len(fr.panels) == 0, "k=%d: frame slabs not rolled back", k)
	lf := p.ledger.frames[of.frame.slot]
	testing.expectf(tt, len(lf.panels) == 0 && len(lf.pages) == 0, "k=%d: ledger kept a panel or page of the failed prepare", k)
	for i in 0 ..< len(p.pages) {
		testing.expectf(tt, ledger_pins(&p.ledger, u32(i)) == 0, "k=%d: page %d still pinned", k, i)
		testing.expectf(tt, !p.pages[i].held, "k=%d: page %d still held", k, i)
	}
	testing.expectf(tt, len(p.scratch_pages) == 0, "k=%d: scratch pages not cleared", k)
	testing.expectf(tt, p.leaked_ids == 0, "k=%d: entry ids leaked", k)
	live := 0
	for e in p.entries {
		if e != nil {live += 1}
	}
	testing.expectf(tt, live == len(p.index), "k=%d: %d live entries but %d index keys", k, live, len(p.index))
	testing.expectf(tt, ledger_safe(&p.ledger), "k=%d: ledger invariants broken", k)

	// The failed frame is still open and usable: preparing again, now without faults,
	// succeeds; then the frame is dropped and a second frame renders real ink.
	_, rerr := prepare_panel(p, of.frame, view, &params)
	testing.expectf(tt, rerr == .None, "k=%d: retry on the same frame returned %v", k, rerr)
	testing.expect_value(tt, abort(p, of.frame), Error.None)
	testing.expectf(tt, ledger_idle(&p.ledger), "k=%d: frame not retired after abort", k)
	for i in 0 ..< len(p.pages) {
		testing.expectf(tt, ledger_pins(&p.ledger, u32(i)) == 0, "k=%d: abort left page %d pinned", k, i)
	}

	panels := []Panel_Case{{view, params}}
	img, rok := render(tt, rig, logical, scale, panels)
	if !rok {return false}
	box := metal.Pixel_Box{0, 0, img.w, img.h}
	testing.expectf(tt, ink_in(img, box) > 100, "k=%d: render after a failed prepare has no ink", k)
	if !have_reference^ {
		reference^ = Image{img.w, img.h, make([]u8, len(img.px))}
		copy(reference.px, img.px)
		have_reference^ = true
	} else {
		testing.expectf(tt, region_equal(img, reference^, box), "k=%d: render after a failed prepare differs from the fault-free render", k)
	}
	return true
}
