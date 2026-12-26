#+build darwin
package emaki_diagram_window

// Demand-driven drawing, the completion slot protocol, the service timer and the Gekko
// init, draw and close hooks.
//
// host_draw runs inside Gekko's frame cycle. It reserves a slot, synchronizes metrics,
// builds one input.Frame, assembles through the presenter, prepares the view, clears the
// supplied attachment, encodes into a render encoder created from the borrowed command
// buffer, lends Gekko one completion latch block and returns. Gekko alone presents, commits and
// releases native frame objects. Every decision about slots, damage and obligations is made
// by the lifecycle procedures in lifecycle.odin.

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import edit "../diagram_edit"
import input "../diagram_input"
import presenter "../diagram_presenter"
import dview "../diagram_view"
import watch "../diagram_watch"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import gtext "../../vendor/gekko/text"
import window "../../vendor/gekko/window"

Compose_Error :: enum u8 {
	None,
	Busy, // all view generations are held by outstanding submissions
	Frame, // the controller could not build a frame
	Stale, // the frame key or generation no longer matches the live session
	Assemble, // the presenter rejected the sources
	Prepare, // permanent view preparation failure
	Encode, // the view rejected the encode
	Metal, // no attachment or encoder
}

// ---- compose: shared by the window draw and the offscreen readback test -------------------

// One synchronized sample: frame, key check, presenter assembly and view_prepare. The frame
// and bundle never outlive this call.
compose_prepare :: proc(h: ^Host, m: window.Metrics, meta: ^Frame_Meta) -> (target: paths.Target, err: Compose_Error) {
	target = paths.Target {
		logical = {m.width, m.height},
		pixels  = {m.pixel_w, m.pixel_h},
	}
	fr: input.Frame
	if st := input.frame_build(&h.ctrl, &fr, h.allocator); st != .Ok {
		diag(h, "frame assembly failed: %v", st)
		return target, .Frame
	}
	defer input.frame_destroy(&fr)
	snap := edit.snapshot(&h.sess)
	live := input.Key {
		session_epoch = h.binding.session_epoch,
		generation    = snap.generation,
		catalog_epoch = h.binding.catalog_epoch,
	}
	if fr.key != live || snap.generation != h.lc.gen {
		diag(h, "frame key does not match the live session")
		return target, .Stale
	}
	params := presenter.Frame_Params {
		camera           = fr.camera,
		origin           = {0, 0},
		size             = {m.width, m.height},
		clip             = gm.Rect{0, 0, m.width, m.height},
		target           = target,
		overlay          = &fr.overlay,
		overlay_revision = fr.revision,
	}
	bundle: presenter.Bundle
	if st := presenter.presenter_assemble(active_presenter(h), h.source, params, &bundle); st != .Ok {
		diag(h, "presenter rejected the sources: %v", st)
		return target, .Assemble
	}
	// A headless host (tests and the replay) has no Metal view: everything above ran for
	// real, only the GPU preparation is absent.
	verr := dview.Error.None
	if .View in h.up {
		verr = dview.view_prepare(&h.view, &bundle.prepare)
	}
	lc_prepared(&h.lc, verr == .None)
	switch verr {
	case .None:
	case .Busy:
		return target, .Busy
	case .Bad_Input, .Not_Ready, .Stale, .Limit, .Allocation, .Geometry, .Paths, .Text, .Metal:
		diag(h, "view preparation failed: %v", verr)
		return target, .Prepare
	}
	if meta != nil {
		meta.gen = snap.generation
		meta.catalog_epoch = h.binding.catalog_epoch
		hi := edit.history_info(&h.sess, false)
		meta.can_undo = hi.can_undo
		meta.can_redo = hi.can_redo
		meta.items = len(snap.doc.elements) + len(snap.doc.connectors)
		meta.has_box = false
		for el in snap.doc.elements {
			if el.id == SMOKE_ELEMENT {
				meta.x = el.x
				meta.has_box = true
			}
		}
	}
	return target, .None
}

// Clears the supplied color attachment to the contrasting background, opens a render
// encoder from the borrowed command buffer, encodes the exact prepared descriptor and ends
// encoding on every path.
compose_encode :: proc(
	h: ^Host,
	cmd: ^gm.Command,
	pass: ^gm.Pass,
	target: paths.Target,
) -> (
	sub: dview.Submission,
	err: Compose_Error,
) {
	bg := BACKGROUND
	enc := gm.begin_clear(h.renderer, cmd, pass, target.pixels, {bg[0], bg[1], bg[2], bg[3]})
	if enc == nil {
		diag(h, "cannot open a render encoder")
		return {}, .Metal
	}
	gm.restore_full(enc, target.pixels)
	vsub, verr := dview.view_encode(&h.view, enc, target)
	gm.end_overlay(enc)
	if verr != .None {
		diag(h, "view encode failed: %v", verr)
		return {}, .Encode
	}
	return vsub, .None
}

// ---- completion slots -----------------------------------------------------------------------

// The observation of one host slot. Completion itself is published by the Gekko latch.
host_slot_state :: proc(h: ^Host, i: int) -> u32 {
	if !h.slots[i].used {
		return SLOT_FREE
	}
	switch gm.latch_state(&h.slots[i].latch) {
	case .Pending:
		return SLOT_PENDING
	case .Completed:
		return SLOT_OK
	case .Failed:
		return SLOT_ERR
	}
	return SLOT_PENDING
}

// Drops a latch whose callback can no longer run: never lent out, abandoned or terminal.
slot_latch_retire :: proc(hs: ^Host_Slot) {
	gm.latch_destroy(&hs.latch)
	hs.latch = {}
}

// Releases one host slot after its obligation was settled: view_submission_done exactly
// once per nonnil submission, then the block, then the atomic state last.
@(private)
retire_host_slot :: proc(h: ^Host, i: int) {
	hs := &h.slots[i]
	if hs.sub.frame != nil {
		dview.view_submission_done(&h.view, hs.sub)
		hs.sub = {}
	}
	slot_latch_retire(hs)
	hs.inc = 0
	hs.meta = {}
	hs.used = false
}

// Moves every finished slot to its terminal accounting.
drain_slots :: proc(h: ^Host) {
	for i in 0 ..< SLOT_COUNT {
		hs := &h.slots[i]
		st := host_slot_state(h, i)
		if st != SLOT_OK && st != SLOT_ERR {
			continue
		}
		ok := st == SLOT_OK
		if h.mode == .Journey && h.journey.info.id != 0 && h.journey.slot_inc == hs.inc && h.journey.info.sequence == hs.meta.seq {
			h.journey.completed = ok
		}
		meta := hs.meta
		res := lc_complete(&h.lc, i, hs.inc, ok)
		retire_host_slot(h, i)
		if res == .Done {
			if ok {
				h.frames_ok += 1
				if h.mode == .Smoke {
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
		if h.lc.slots[i].state == .Free && host_slot_state(h, i) == SLOT_PENDING {
			retire_host_slot(h, i)
			if h.mode == .Smoke {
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

// Work that must be served at the tick cadence, as opposed to watching libraries.
timer_busy :: proc(h: ^Host) -> bool {
	return h.lc.deferred || lc_occupied(&h.lc) > 0 || (h.mode == .Smoke && h.smoke.phase != .Done) || (h.mode == .Journey && h.journey.phase != .Done && h.journey.phase != .Failed)
}

timer_needed :: proc(h: ^Host) -> bool {
	if h.lc.phase != .Live {
		return false
	}
	return timer_busy(h) || host_watch_live(h)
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
	if h.win == nil || h.busy || h.unwinding_draw {
		return
	}
	host_service(h)
}

// One wake of the service timer. Callable with no native window.
host_service :: proc(h: ^Host) {
	h.redraw_pending = false
	drain_slots(h)
	reconcile_now(h)
	if lc_tick(&h.lc) {
		host_request_display(h)
	}
	host_settle(h)
	// Library polling lives here and only here: the service timer, never a draw, a completion
	// or a GPU callback. host_watch_tick applies every gate before any file access.
	_ = host_watch_tick(h, host_clock(h))
	if h.mode == .Smoke {
		smoke_tick(h)
	} else if h.mode == .Journey {
		journey_tick(h)
	}
	if !timer_needed(h) && h.timer != nil && !h.timer_dead {
		h.timer->invalidate()
		h.timer_dead = true
	}
	// The repeating timer would fire again after TICK_INTERVAL; park it until it is needed.
	h.timer_parked = false
	timer_schedule(h)
}

// Nanoseconds from `now` until the service routine is needed again.
// Watching alone sleeps until the next poll is due: POLL_INTERVAL_NS after a change or a failure,
// and twice as long after each unchanged poll up to WATCH_IDLE_MAX_NS.
service_delay_ns :: proc(h: ^Host, now: u64) -> u64 {
	tick := u64(TICK_INTERVAL * 1e9)
	if timer_busy(h) || !host_watch_live(h) || !h.libs.have_last {
		return tick
	}
	idle := max(h.watch_idle_ns, watch.POLL_INTERVAL_NS)
	elapsed := now - min(now, h.libs.last_ns)
	if elapsed >= idle {
		return tick // overdue: a busy host refused the poll, so try again soon
	}
	return max(idle - elapsed, tick)
}

// Moves the next fire of the live timer to the deadline. A timer that runs at the tick cadence is
// left alone, so repeated requests can never postpone it.
timer_schedule :: proc(h: ^Host) {
	delay := service_delay_ns(h, host_clock(h))
	parked := delay > u64(TICK_INTERVAL * 1e9)
	if !parked && !h.timer_parked {
		return
	}
	h.timer_parked = parked
	if h.timer != nil && !h.timer_dead {
		h.timer->setFireDate(NS.Date_dateWithTimeIntervalSinceNow(NS.TimeInterval(f64(delay) / 1e9)))
	}
}

timer_start :: proc(h: ^Host) -> bool {
	if h.headless {
		return !h.timer_fault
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
	h.timer_parked = false
	return true
}

timer_ensure :: proc(h: ^Host) {
	if !timer_needed(h) {
		return
	}
	if !timer_start(h) {
		fail(h, "cannot start the service timer")
		return
	}
	timer_schedule(h) // new work must not wait for a parked poll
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

@(private)
host_destroy_render :: proc(h: ^Host) {
	if .View in h.up {
		dview.view_destroy(&h.view)
		h.up -= {.View}
	}
	if .Text_Painter in h.up {
		gtext.painter_destroy(&h.tp)
		h.up -= {.Text_Painter}
	}
	if .Path_Painter in h.up {
		paths.painter_destroy(&h.pp)
		h.up -= {.Path_Painter}
	}
}

// Creates the Metal painters and the view over a ready renderer, tracking each step.
host_init_render :: proc(h: ^Host, renderer: ^gm.Renderer) -> bool {
	h.renderer = renderer
	if e := paths.painter_init(&h.pp, renderer); e != .None {
		diag(h, "path painter init failed: %v", e)
		return false
	}
	h.up += {.Path_Painter}
	if e := gtext.painter_init(&h.tp, renderer); e != .None {
		diag(h, "text painter init failed: %v", e)
		return false
	}
	h.up += {.Text_Painter}
	if e := dview.view_init(&h.view, renderer, &h.pp, &h.tp, h.allocator); e != .None {
		diag(h, "view init failed: %v", e)
		return false
	}
	h.up += {.View}
	return true
}

host_init :: proc(w: ^window.Window, user: rawptr, native: window.Native, renderer: ^gm.Renderer) -> bool {
	h := (^Host)(user)
	h.ctx = context
	h.win = w
	h.native = native
	NS.scoped_autoreleasepool()
	if h.headless {
		h.renderer = renderer
	} else {
		if !host_init_render(h, renderer) {
			h.failed = true
			return false
		}
		if !intrinsics.objc_send(bool, (^NS.Object)(native.window), "makeFirstResponder:", (^NS.Object)(native.view)) {
			fail(h, "the view refused first responder status")
			return false
		}
	}
	if h.mode == .Journey {
		journey_begin(h)
		if !timer_start(h) {
			fail(h, "cannot start the journey timer")
			return false
		}
	}
	if h.mode == .Smoke {
		smoke_begin(h) // armed before the first display so a missing frame fails
		if !timer_start(h) {
			fail(h, "cannot start the smoke timer")
			return false
		}
	}
	if h.mode == .Edit {
		// Registered before the service timer can deliver a reload. Headless hosts have no window.
		window_object: ^NS.Object
		if !h.headless {
			window_object = (^NS.Object)(native.window)
		}
		if !consumer_install(h, window_object) {
			fail(h, "cannot register the native actions")
			return false
		}
	}
	if host_watch_live(h) && !timer_start(h) {
		fail(h, "cannot start the library service timer")
		return false
	}
	update_title(h)
	return true
}

host_close :: proc(w: ^window.Window, user: rawptr, native: window.Native, reason: window.Reason) {
	h := (^Host)(user)
	NS.scoped_autoreleasepool()
	host_watch_stop(h) // admission first, then the timer, then everything it can reach
	consumer_release(h)
    if h.mode == .Journey && h.journey.info.id != 0 {
        _ = window.release_frame_capture(w, h.journey.info.id)
    }
	lc_close(&h.lc)
	timer_invalidate(h)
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

// A draw callback reached the host while a mutation, prepare, encode or save held it (for
// example AppKit drove a synchronous display from a title update, or Gekko's frame cycle ran
// at a deeper dispatch depth). Nothing is touched: the attempt is abandoned through
// window.defer_frame, which leaves Gekko waiting for a fresh request_display, so the damage is
// retained in the lifecycle and a wake is guaranteed twice over: host_leave wakes it as soon as
// the section unwinds and the service timer wakes it otherwise.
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
	if h.busy || h.unwinding_draw {
		return host_draw_nested(h)
	}
	if .View not_in h.up {
		return false
	}
	if f.renderer == nil || f.renderer != h.renderer || f.pass == nil || f.command_buffer == nil {
		return false
	}
	h.busy = true
	defer host_leave(h)

	// Gekko publishes metrics through the resize hook before it draws, so these agree. A
	// direct caller with other metrics gets the viewport and descriptor synchronized here,
	// before any slot is reserved.
	if !h.have_metrics || h.metrics != f.metrics {
		host_resize_apply(h, f.metrics)
	}

	// Drain finished slots and classify earlier attempts before reserving anything.
	drain_slots(h)
	if f.sequence > 0 {
		reconcile(h, f.sequence - 1)
	}
	if h.mode == .Smoke {
		smoke_note_draw(h)
		if h.failed {
			return false // the smoke run already latched its failure and asked for close
		}
	}
	decision, idx := lc_begin_draw(&h.lc, f.sequence, metrics_ok(f.metrics))
	switch decision {
	case .Skip:
		// Not live: the host is already stopping for another reason. Abandon the attempt
		// quietly; a refused deferral must not latch a second failure.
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
		seq = f.sequence,
	}
	target, perr := compose_prepare(h, f.metrics, &meta)
	switch perr {
	case .None:
	case .Busy:
		lc_cancel_draw(&h.lc, idx, true)
		h.draw_deferred = true
		timer_ensure(h)
		return defer_attempt(h)
	case .Frame, .Stale, .Assemble, .Prepare, .Encode, .Metal:
		lc_cancel_draw(&h.lc, idx, false)
		fail(h, "preparation failed: %s", diag_text(h))
		return false
	}

	// Completion storage exists before encoding, so nothing after the encode can fail
	// without an obligation being tracked.
	hs := &h.slots[idx]
	if !gm.latch_init(&hs.latch) {
		lc_cancel_draw(&h.lc, idx, false)
		fail(h, "cannot create the GPU completion block")
		return false
	}
	sub, eerr := compose_encode(h, f.command_buffer, f.pass, target)
	if eerr != .None {
		slot_latch_retire(hs)
		lc_cancel_draw(&h.lc, idx, false)
		fail(h, "encoding failed: %s", diag_text(h))
		return false
	}
	if !lc_encoded(&h.lc, idx, sub.frame != nil) {
		if sub.frame != nil {
			dview.view_submission_done(&h.view, sub)
		}
		slot_latch_retire(hs)
		lc_cancel_draw(&h.lc, idx, false)
		fail(h, "the encoded descriptor is not the prepared one")
		return false
	}
	meta.drawn = sub.frame != nil
	hs.sub = sub
	hs.inc = h.lc.slots[idx].inc
	hs.meta = meta
	hs.used = true
	// Gekko copies the block only when it commits this frame. A refusal, or any later failure
	// of this draw, leaves an unattached attempt that reconciliation abandons.
	if !window.on_frame_completion(w, gm.latch_block(&hs.latch)) {
		fail(h, "cannot attach the frame completion handler")
		return false
	}
	if h.mode == .Journey && h.journey.info.id == 0 && h.journey.phase != .Done && h.journey.phase != .Failed {
        if !meta.drawn {fail(h, "journey frame is empty"); return false}
        info, status := window.stage_frame_capture(w)
        if status != .Ok {fail(h, "journey capture staging failed"); return false}
        h.journey.info = info
        h.journey.phase_at_capture = h.journey.phase
        h.journey.slot_inc = hs.inc
        h.journey.generation = meta.gen
        h.journey.camera = input.controller_camera(&h.ctrl)
        h.journey.metrics = f.metrics
    }
	timer_ensure(h)
	return true
}
