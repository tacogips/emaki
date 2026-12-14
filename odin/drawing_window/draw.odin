#+build darwin
package emaki_drawing_window

// Demand-driven drawing, the completion slot protocol, the service timer and the Gekko
// init, draw and close hooks.
//
// host_draw runs inside Gekko's frame cycle. It reserves a slot, synchronizes metrics,
// builds the toolbar payload in that slot, prepares the slot's drawing_view.Frame from the
// live canvas, clears the supplied attachment, opens one render encoder on the borrowed
// command buffer, encodes the canvas frame and then the toolbar, registers one completion
// block and returns. Gekko alone presents, commits and releases native frame objects. Every
// decision about slots, damage and obligations is made by the lifecycle procedures in
// lifecycle.odin.

import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import d "../drawing"
import g "../drawing_input"
import v "../drawing_view"
import gm "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import window "../../vendor/gekko/window"

Compose_Error :: enum u8 {
	None,
	Busy, // the slot's frame is still held
	Stale, // the layout does not match the frame metrics
	Toolbar, // the toolbar payload could not be built or validated
	Prepare, // permanent frame preparation failure
	Encode, // the view rejected the encode
	Metal, // no attachment or encoder
}

host_painters :: proc(h: ^Host) -> v.Painters {
	return v.Painters{renderer = h.renderer, paths_painter = &h.pp, text_painter = &h.tp}
}

// ---- compose: shared by the window draw and offscreen readback tests -----------------------

// One synchronized sample: layout check, toolbar payload and the canvas frame preparation
// for slot `idx`. Borrows (document, preview) are used only inside this call.
compose_prepare :: proc(h: ^Host, idx: int, m: window.Metrics, meta: ^Frame_Meta) -> (target: paths.Target, err: Compose_Error) {
	hs := &h.slots[idx]
	target = paths.Target {
		logical = {m.width, m.height},
		pixels  = {m.pixel_w, m.pixel_h},
	}
	if !h.layout.valid || h.layout.size != ([2]f64{m.width, m.height}) {
		diag(h, "the layout does not match the frame metrics")
		return target, .Stale
	}
	pressed: Maybe(Ctl)
	if h.has_pressed {
		pressed = h.pressed
	}
	if !toolbar_build(&hs.tb, h.allocator, &h.tp, target, &h.layout, host_facts(h), pressed, status_text(h)) {
		diag(h, "cannot build the toolbar")
		return target, .Toolbar
	}
	hs.has_canvas = false
	preview_on := false
	if h.layout.canvas_valid {
		doc := host_canvas(h)
		pv, has_pv := g.preview(host_ctrl(h))
		preview_on = has_pv
		pvp: ^g.Preview
		if has_pv {
			pvp = &pv
		}
		area := box_rect(h.layout.canvas)
		in_ := v.Prepare_Input {
			doc      = doc,
			preview  = pvp,
			camera   = doc.camera,
			viewport = area,
			clip     = area,
			target   = target,
		}
		verr := v.frame_prepare(&hs.frame, host_painters(h), in_, h.allocator)
		lc_prepared(&h.lc, verr == .None)
		switch verr {
		case .None:
			hs.has_canvas = true
		case .Busy:
			toolbar_release(&hs.tb)
			return target, .Busy
		case .Bad_Input, .Not_Ready, .Stale, .Limit, .Allocation, .Paths, .Text, .Metal:
			toolbar_release(&hs.tb)
			diag(h, "frame preparation failed: %v", verr)
			return target, .Prepare
		}
	} else {
		lc_prepared(&h.lc, true)
	}
	if meta != nil {
		meta.dsc = h.lc.dsc
		meta.size = {m.width, m.height}
		meta.shapes = len(d.shapes(host_canvas(h)))
		meta.preview = preview_on
	}
	return target, .None
}

// Clears the supplied color attachment, opens a render encoder from the borrowed command
// buffer, encodes the canvas frame, then the toolbar, and ends encoding on every path that
// opened it. A returned nonzero submission is a live debt even when `err` is set.
compose_encode :: proc(
	h: ^Host,
	idx: int,
	cmd: ^MTL.CommandBuffer,
	pass: ^MTL.RenderPassDescriptor,
	target: paths.Target,
) -> (
	sub: v.Submission,
	err: Compose_Error,
) {
	hs := &h.slots[idx]
	att := pass->colorAttachments()->object(0)
	if att == nil {
		diag(h, "the pass has no color attachment")
		return {}, .Metal
	}
	tex := att->texture()
	if tex == nil || int(tex->width()) != target.pixels.x || int(tex->height()) != target.pixels.y {
		diag(h, "the attachment does not match the target")
		return {}, .Metal
	}
	if !toolbar_validate(&hs.tb, &h.tp, tex, target.logical) {
		diag(h, "the toolbar does not match the attachment")
		return {}, .Toolbar
	}
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	bg := CANVAS_BACKGROUND
	att->setClearColor(MTL.ClearColor{bg[0], bg[1], bg[2], bg[3]})
	enc := cmd->renderCommandEncoderWithDescriptor(pass)
	if enc == nil {
		diag(h, "cannot open a render encoder")
		return {}, .Metal
	}
	enc->setViewport(MTL.Viewport{0, 0, f64(target.pixels.x), f64(target.pixels.y), 0, 1})
	verr := v.Error.None
	if hs.has_canvas {
		sub, verr = v.frame_encode(&hs.frame, enc, tex, target)
	}
	toolbar_ok := true
	if verr == .None {
		toolbar_ok = toolbar_emit(&hs.tb, h.renderer, &h.tp, enc, tex, target)
	}
	enc->endEncoding()
	if verr != .None {
		diag(h, "canvas encode failed: %v", verr)
		return sub, .Encode
	}
	if !toolbar_ok {
		diag(h, "toolbar encode failed")
		return sub, .Toolbar
	}
	return sub, .None
}

// ---- completion slots -----------------------------------------------------------------------

// Runs on a Metal completion thread. Reads the command buffer status and release-publishes
// the terminal state as its last access to the stable, incarnation-specific slot storage.
// No host mutation and no allocation.
slot_complete :: proc "c" (user: rawptr, cmd: ^MTL.CommandBuffer) {
	context = runtime.default_context()
	s := (^Host_Slot)(user)
	ok := cmd->status() == .Completed
	intrinsics.atomic_store_explicit(&s.state, SLOT_OK if ok else SLOT_ERR, .Release)
}

// Releases one host slot after its obligation was settled: frame_done exactly once per
// nonzero submission, then the block and the toolbar payload, then the atomic state last.
retire_host_slot :: proc(h: ^Host, i: int) {
	hs := &h.slots[i]
	if hs.sub.frame != nil {
		if e := v.frame_done(hs.sub); e != .None {
			fail(h, "frame_done refused a ticket: %v", e)
		}
		hs.sub = {}
	}
	if hs.block != nil {
		hs.block->release()
		hs.block = nil
	}
	toolbar_release(&hs.tb)
	hs.inc = 0
	hs.meta = {}
	intrinsics.atomic_store_explicit(&hs.state, SLOT_FREE, .Release)
}

// Moves every finished slot to its terminal accounting.
drain_slots :: proc(h: ^Host) {
	for i in 0 ..< SLOT_COUNT {
		hs := &h.slots[i]
		st := intrinsics.atomic_load_explicit(&hs.state, .Acquire)
		if st != SLOT_OK && st != SLOT_ERR {
			continue
		}
		ok := st == SLOT_OK
		meta := hs.meta
		res := lc_complete(&h.lc, i, hs.inc, ok)
		retire_host_slot(h, i)
		if res == .Done {
			if ok {
				h.frames_ok += 1
				if is_smoke(h) {
					smoke_on_complete(h, meta)
				}
			} else {
				h.frame_errors += 1
				fail(h, "a GPU frame failed")
			}
		}
	}
}

// Classifies attempts after the draw that encoded them has unwound. An attempt Gekko never
// committed is abandoned: its obligation is retired and the damage retained.
reconcile :: proc(h: ^Host, submitted: u32) {
	_ = lc_reconcile(&h.lc, submitted)
	for i in 0 ..< SLOT_COUNT {
		if h.lc.slots[i].state == .Free && intrinsics.atomic_load_explicit(&h.slots[i].state, .Acquire) == SLOT_PENDING {
			retire_host_slot(h, i)
			if is_smoke(h) {
				h.smoke.abandoned += 1
			}
		}
	}
}

reconcile_now :: proc(h: ^Host) {
	if h.win != nil {
		snap := window.gpu_snapshot(h.win)
		reconcile(h, snap.submitted)
	} else {
		reconcile(h, max(u32))
	}
}

// Bounded wait at close. A completion that has not arrived leaves the host pinned.
drain_for_close :: proc(h: ^Host) {
	start := now_ns()
	limit := CLOSE_WAIT_NS
	if h.close_wait_ns > 0 {
		limit = h.close_wait_ns
	}
	for {
		drain_slots(h)
		reconcile_now(h)
		if lc_occupied(&h.lc) == 0 {
			return
		}
		if now_ns() - start > limit {
			return
		}
		sleep_short()
	}
}

// ---- service timer ------------------------------------------------------------------------------

timer_needed :: proc(h: ^Host) -> bool {
	if h.lc.phase != .Live {
		return false
	}
	return h.lc.deferred || lc_occupied(&h.lc) > 0 || h.decision_pending || (is_smoke(h) && !h.smoke.closing && !h.smoke.failed)
}

service_tick :: proc "c" (user_data: rawptr, timer: ^NS.Timer) {
	h := (^Host)(user_data)
	if h == nil {
		return
	}
	context = h.ctx
	NS.scoped_autoreleasepool()
	host_tick(h)
}

host_tick :: proc(h: ^Host) {
	if h.win == nil || h.busy || h.in_decision {
		return
	}
	drain_slots(h)
	reconcile_now(h)
	// This tick is the wake of any redraw the unwind owed: nothing may consume it a second time.
	h.redraw_pending = false
	if lc_tick(&h.lc) {
		host_request_display(h)
	}
	host_settle(h)
	if h.decision_pending {
		host_run_decision(h)
	}
	if is_smoke(h) {
		smoke_tick(h)
	}
	if !timer_needed(h) && h.timer != nil && !h.timer_dead {
		h.timer->invalidate()
		h.timer_dead = true
	}
}

timer_start :: proc(h: ^Host) -> bool {
	if h.headless {
		return true
	}
	if h.timer != nil && h.timer_dead {
		timer_release(h)
	}
	if h.timer != nil {
		return true
	}
	blk := NS.Block_createLocalWithParam(h, service_tick)
	if blk == nil {
		return false
	}
	t := NS.Timer.scheduledTimerWithTimeInterval_repeats_block(TICK_INTERVAL, true, auto_cast blk)
	if t == nil {
		blk->release()
		return false
	}
	t->retain()
	h.timer = t
	h.timer_block = blk
	h.timer_dead = false
	return true
}

timer_ensure :: proc(h: ^Host) {
	if timer_needed(h) && !timer_start(h) {
		fail(h, "cannot start the service timer")
	}
}

timer_invalidate :: proc(h: ^Host) {
	if h.timer != nil && !h.timer_dead {
		h.timer->invalidate()
		h.timer_dead = true
	}
}

// Releases the timer and its block. Never call from inside the timer's own callback.
timer_release :: proc(h: ^Host) {
	if h.timer != nil {
		if !h.timer_dead {
			h.timer->invalidate()
		}
		h.timer->release()
		h.timer = nil
	}
	if h.timer_block != nil {
		h.timer_block->release()
		h.timer_block = nil
	}
	h.timer_dead = false
}

// ---- Gekko hooks ----------------------------------------------------------------------------------

// Destroys every slot's frame and toolbar payload, then the painters. Only called when
// every slot is free (no callback or pending work can reach them).
host_destroy_render :: proc(h: ^Host) {
	for i in 0 ..< SLOT_COUNT {
		toolbar_release(&h.slots[i].tb)
		if e := v.frame_destroy(&h.slots[i].frame); e != .None {
			diag(h, "frame_destroy refused: %v", e)
		}
	}
	if .Text_Painter in h.up {
		text.painter_destroy(&h.tp)
		h.up -= {.Text_Painter}
	}
	if .Path_Painter in h.up {
		paths.painter_destroy(&h.pp)
		h.up -= {.Path_Painter}
	}
}

// Creates the Metal painters over a ready renderer, tracking each step.
host_init_render :: proc(h: ^Host, renderer: ^gm.Renderer) -> bool {
	if e := paths.painter_init(&h.pp, renderer); e != .None {
		diag(h, "path painter init failed: %v", e)
		return false
	}
	h.up += {.Path_Painter}
	if e := text.painter_init(&h.tp, renderer); e != .None {
		diag(h, "text painter init failed: %v", e)
		return false
	}
	h.up += {.Text_Painter}
	return true
}

host_init :: proc(w: ^window.Window, user: rawptr, native: window.Native, renderer: ^gm.Renderer) -> bool {
	h := (^Host)(user)
	h.ctx = context
	h.win = w
	h.native = native
	h.renderer = renderer
	NS.scoped_autoreleasepool()
	if !h.headless {
		if !host_init_render(h, renderer) {
			h.failed = true
			return false
		}
		if !guard_install(h) {
			fail(h, "cannot install the close protection")
			return false
		}
		intrinsics.objc_send(nil, (^NS.Object)(native.window), "setContentMinSize:", NS.Size{NS.Float(MIN_CONTENT_W), NS.Float(MIN_CONTENT_H)})
		if !intrinsics.objc_send(bool, (^NS.Object)(native.window), "makeFirstResponder:", (^NS.Object)(native.view)) {
			fail(h, "the view refused first responder status")
			return false
		}
	}
	if is_smoke(h) {
		smoke_begin(h) // armed before the first display so a missing frame fails
		if !timer_start(h) {
			fail(h, "cannot start the smoke timer")
			return false
		}
	}
	update_title(h)
	return true
}

host_close :: proc(w: ^window.Window, user: rawptr, native: window.Native, reason: window.Reason) {
	h := (^Host)(user)
	NS.scoped_autoreleasepool()
	lc_close(&h.lc)
	timer_invalidate(h)
	guard_uninstall(h)
	drain_for_close(h)
	if lc_drain(&h.lc) {
		host_destroy_render(h)
	} else {
		lc_timeout(&h.lc)
		h.leaked = true
		h.failed = true
		diag(h, "GPU completion did not arrive before close")
	}
	timer_release(h)
	h.win = nil
	h.native = {}
	h.renderer = nil
}

defer_attempt :: proc(h: ^Host) -> bool {
	ok := host_defer_frame(h)
	if !ok {
		fail(h, "cannot defer the frame")
	}
	return ok
}

// A draw callback reached the host while a mutation, prepare, encode, save or decision held
// it. Nothing is touched: the attempt is abandoned through window.defer_frame, the damage
// is retained in the lifecycle and a wake is guaranteed twice over: host_leave wakes it as
// soon as the section unwinds and the service timer wakes it otherwise.
host_draw_nested :: proc(h: ^Host) -> bool {
	h.nested_dropped += 1
	if lc_busy_draw(&h.lc) {
		h.redraw_pending = true
		timer_ensure(h)
	}
	return host_defer_frame(h)
}

host_draw :: proc(w: ^window.Window, user: rawptr, f: window.Frame) -> bool {
	h := (^Host)(user)
	if h.failed {
		return false
	}
	if h.busy || h.in_decision {
		return host_draw_nested(h)
	}
	if .Text_Painter not_in h.up {
		return false
	}
	if f.renderer == nil || f.renderer != h.renderer || f.pass == nil || f.command_buffer == nil {
		return false
	}
	h.busy = true
	defer host_leave(h)

	// Gekko publishes metrics through the resize hook before it draws, so these agree. A
	// direct caller with other metrics gets the layout and viewport synchronized here, before
	// any slot is reserved.
	if !h.have_metrics || h.metrics != f.metrics {
		host_resize_apply(h, f.metrics)
	}

	// Drain finished slots and classify earlier attempts before reserving anything.
	drain_slots(h)
	if h.failed {
		return false // a failed GPU frame was just accounted: no further drawing
	}
	if f.sequence > 0 {
		reconcile(h, f.sequence - 1)
	}
	if is_smoke(h) {
		smoke_note_draw(h)
		if h.failed {
			return false
		}
	}
	decision, idx := lc_begin_draw(&h.lc, f.sequence, metrics_ok(f.metrics))
	switch decision {
	case .Skip:
		h.draw_deferred = true
		return host_defer_frame(h)
	case .Suspend:
		h.draw_deferred = true
		return defer_attempt(h)
	case .Fail:
		fail(h, "drawing refused after a failure")
		return false
	case .Defer:
		h.draw_deferred = true
		timer_ensure(h)
		return defer_attempt(h)
	case .Go:
	}

	meta := Frame_Meta {
		seq    = f.sequence,
		serial = h.lc.slots[idx].serial,
	}
	target, perr := compose_prepare(h, idx, f.metrics, &meta)
	switch perr {
	case .None:
	case .Busy:
		lc_cancel_draw(&h.lc, idx, true)
		h.draw_deferred = true
		timer_ensure(h)
		return defer_attempt(h)
	case .Stale, .Toolbar, .Prepare, .Encode, .Metal:
		lc_cancel_draw(&h.lc, idx, false)
		fail(h, "preparation failed: %s", diag_text(h))
		return false
	}

	// Completion storage exists before encoding, so nothing after the encode can fail
	// without an obligation being tracked.
	hs := &h.slots[idx]
	blk := NS.Block_createLocalWithParam(hs, slot_complete)
	if blk == nil {
		toolbar_release(&hs.tb)
		lc_cancel_draw(&h.lc, idx, false)
		fail(h, "cannot create the GPU completion block")
		return false
	}
	sub, eerr := compose_encode(h, idx, f.command_buffer, f.pass, target)
	// Record every returned nonzero submission before inspecting the error: the commands may
	// already be in the borrowed buffer, which Gekko will abandon after a failed draw.
	hs.sub = sub
	if eerr != .None {
		blk->release()
		if sub.frame != nil {
			// A live ticket with an error: keep the obligation so the abandonment retires it.
			_ = lc_encoded(&h.lc, idx, true)
			hs.inc = h.lc.slots[idx].inc
			hs.meta = meta
			intrinsics.atomic_store_explicit(&hs.state, SLOT_PENDING, .Release)
		} else {
			toolbar_release(&hs.tb)
			lc_cancel_draw(&h.lc, idx, false)
		}
		fail(h, "encoding failed: %s", diag_text(h))
		return false
	}
	if !lc_encoded(&h.lc, idx, sub.frame != nil) {
		blk->release()
		if sub.frame != nil {
			_ = v.frame_done(sub)
			hs.sub = {}
		}
		toolbar_release(&hs.tb)
		lc_cancel_draw(&h.lc, idx, false)
		fail(h, "the encoded descriptor is not the prepared one")
		return false
	}
	meta.canvas = sub.frame != nil
	hs.block = blk
	hs.inc = h.lc.slots[idx].inc
	hs.meta = meta
	intrinsics.atomic_store_explicit(&hs.state, SLOT_PENDING, .Release)
	f.command_buffer->addCompletedHandler(auto_cast blk) // copied by Metal
	timer_ensure(h)
	return true
}
