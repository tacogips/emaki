#+build darwin
#+test
package rich_paint

// Round 5 acceptance tests, groups 4 and 5 of review-r4.md R4-4:
//   4. begin_frame descriptor validation matrix (target format, sample count, usage, wrong or
//      resolving attachments, render-target size overrides, committed command buffer,
//      non-finite clear color, clear_pass versus load action).
//   5. allocation-failure injection into prepare_panel: every allocation the painter makes
//      while preparing one cold panel is failed in turn; each failure must roll back the frame
//      slabs, pins and holds, and the same frame (or a fresh one) must stay usable.

import "base:runtime"
import "core:log"
import "core:math"
import "core:testing"
import rl "../rich_layout"
import gpu "../../vendor/gekko/gpu"
import NS "core:sys/darwin/Foundation"
import gt "../../vendor/gekko/gputest"

// ---------------------------------------------------------------------------
// Group 4: begin_frame descriptor validation matrix

CLEAR_COLOR :: gpu.Clear_Color{0.9, 0.85, 0.7, 1}

// reject asserts that one rejected begin_frame leaves the single slot free.
@(private = "file")
reject :: proc(tt: ^testing.T, p: ^Painter, label: string, cmd: ^gpu.Command, rpd: ^gpu.Pass, tex: ^gpu.Target, logical: [2]f64, clear_pass: bool, clear: gpu.Clear_Color, want: Error) {
	h, err := begin_frame(p, cmd, rpd, tex, logical, clear_pass, clear)
	testing.expectf(tt, err == want, "%s: got %v, want %v", label, err, want)
	if err == .None {
		// An unexpectedly accepted frame must not cascade into .Busy / .Pinned noise.
		_ = abort(p, h)
	}
	testing.expectf(tt, ledger_idle(&p.ledger), "%s: a rejected begin_frame reserved the slot", label)
}

@(private = "file")
accepts :: proc(tt: ^testing.T, rig: ^Rig, cmd: ^gpu.Command, label: string, rpd: ^gpu.Pass, tex: ^gpu.Target, logical: [2]f64, clear_pass: bool, clear: gpu.Clear_Color) {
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

	tr, ok := make_target(tt, &rig, logical, 1)
	if !ok {return}
	defer release_target(tr)
	cmd, good := tr.cmd, tr.target
	// Each descriptor has its own texture. Supply that exact target for
	// format and override checks so an identity error cannot mask them.
	for kind in gt.Diagnostic_Kind {
		d: gt.Diagnostic_Pass
		made := gt.make_diagnostic_pass(&rig.fixture, &d, tr.size, kind)
		if made == .Unsupported && (kind == .Memoryless || kind == .MSAA4) {
			log.warnf("device does not support the %v diagnostic target", kind)
			continue
		}
		if !testing.expect_value(tt, made, gt.Status.Ok) {return}
		defer testing.expect_value(tt, gt.release_diagnostic_pass(&d), gt.Status.Ok)
		pass, st := gt.diagnostic_pass(&d, &tr.work)
		if !testing.expect_value(tt, st, gt.Status.Ok) {return}
		switch kind {
		case .Missing, .BGRA:
			reject(tt, p, "missing or different target", cmd, pass, good, logical, true, CLEAR_COLOR, .Bad_Input)
		case .Matching_Size:
			accepts(tt, &rig, cmd, "matching size override", pass, gpu.color_target(pass), logical, true, CLEAR_COLOR)
		case .Array_2D, .Memoryless:
			target := gt.diagnostic_target(&d)
			if !testing.expect(tt, target != nil && target == gpu.color_target(pass)) {return}
			reject(tt, p, "non-2D or memoryless target", cmd, pass, target, logical, true, CLEAR_COLOR, .Metal)
		case .RGBA, .Sample_Only, .MSAA4, .Resolve, .Color1, .Level, .Slice, .Depth_Plane, .Width, .Height, .Array_Length, .Depth, .Stencil:
			reject(tt, p, "invalid target or attachment", cmd, pass, gpu.color_target(pass), logical, true, CLEAR_COLOR, .Metal)
		}
	}
	{
		done, ready := make_target(tt, &rig, logical, 1)
		if !ready {return}
		defer release_target(done)
		commit_target(done)
		if !wait_target(tt, done) {return}
		reject(tt, p, "committed command buffer", done.cmd, done.pass, done.target, logical, true, CLEAR_COLOR, .Metal)
	}
	// Non-finite logical size or one that does not match the texture's integer scale.
	{
		nan := math.nan_f64()
		reject(tt, p, "NaN logical", cmd, tr.pass, good, {nan, 40}, true, CLEAR_COLOR, .Bad_Input)
		reject(tt, p, "zero logical", cmd, tr.pass, good, {0, 0}, true, CLEAR_COLOR, .Bad_Input)
		reject(tt, p, "negative logical", cmd, tr.pass, good, {-100, 40}, true, CLEAR_COLOR, .Bad_Input)
		// Gekko's scale_for_target accepts any positive finite (even non-uniform) scale, so
		// only an infinite logical size or a scale that overflows is rejected.
		reject(tt, p, "infinite logical", cmd, tr.pass, good, {math.inf_f64(1), 40}, true, CLEAR_COLOR, .Bad_Input)
		reject(tt, p, "overflowing scale", cmd, tr.pass, good, {1e-308, 40}, true, CLEAR_COLOR, .Bad_Input)
	}
	// clear_pass: the clear color must be finite exactly when the pass clears.
	{
		nan := math.nan_f64()
		inf := math.inf_f64(1)
		reject(tt, p, "NaN clear", cmd, tr.pass, good, logical, true, gpu.Clear_Color{nan, 0, 0, 1}, .Bad_Input)
		reject(tt, p, "Inf clear", cmd, tr.pass, good, logical, true, gpu.Clear_Color{0, inf, 0, 1}, .Bad_Input)
	}

	// What the validation does NOT do (documented in tests.md): Gekko never compares
	// `clear_pass` with the load action of the descriptor, and ignores the clear color of a
	// non-clearing pass. These shapes are accepted, so the painter accepts them as well.
	nan := math.nan_f64()
	accepts(tt, &rig, cmd, "non-uniform scale", tr.pass, good, {37, 40}, true, CLEAR_COLOR)
	accepts(tt, &rig, cmd, "Clear action with clear_pass false", tr.pass, good, logical, false, CLEAR_COLOR)
	load, st := gt.pass(&tr.work, .Load)
	if !testing.expect_value(tt, st, gt.Status.Ok) {return}
	accepts(tt, &rig, cmd, "Load action with clear_pass", load, good, logical, true, CLEAR_COLOR)
	accepts(tt, &rig, cmd, "NaN clear color of a non-clearing pass", load, good, logical, false, gpu.Clear_Color{nan, nan, 0, 1})

	// After the whole matrix the slot is still usable and retires exactly once.
	pass, ps := gt.pass(&tr.work, .Clear, CLEAR_COLOR)
	if !testing.expect_value(tt, ps, gt.Status.Ok) {return}
	h, err := begin_frame(p, cmd, pass, good, logical, true, CLEAR_COLOR)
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
	box := gpu.Pixel_Box{0, 0, img.w, img.h}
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
