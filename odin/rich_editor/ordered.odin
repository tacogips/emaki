#+build darwin
package rich_editor

// Opt-in ordered (retained) window delegate: the narrow acyclic seam between
// the native editor window and an external host (video_host) that owns a
// composer batch per draw. rich_editor defines the value types and the
// callback shapes only; it never imports the concrete host. A zero Delegate
// (the default in every existing Client) preserves the plain path exactly.

import "base:intrinsics"
import "core:math"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import gm "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import ime "../../vendor/gekko/ime"
import window "../../vendor/gekko/window"
import rp "../rich_paint"
import rich "../rich"

// ---------------------------------------------------------------------------
// Service callback values

Service_Action_Kind :: enum u8 {
	Continue,
	Close,
	Down,
}

Service_Action :: struct {
	kind: Service_Action_Kind,
	x, y: f64,
}

Control_View :: struct {
	id:        u64,
	slot:      int, // original ordinal in raw media order
	slot_rect: gm.Rect,
	clip:      gm.Rect,
	state:     rich.Playback_State,
	position:  u64,
	duration:  u64,
}

Service_View :: struct {
	focused:       bool,
	current:       bool,
	layout_gen:    u64,
	generation:    u64,
	surface_epoch: u64,
	controls:      [2]Control_View,
	control_count: int,
}

// ---------------------------------------------------------------------------
// Ordered frame delegate

Frame_Ticket :: struct {
	run:           u64,
	slot:          int,
	inc:           u64,
	seq:           u32,
	epoch:         u32,
	surface_epoch: u64,
	metrics:       window.Metrics,
	active:        bool,
	metrics_stale: bool,
	layout:        u64,
	damage:        u64,
	serial:        u64,
}

Observe_Kind :: enum u8 {
	Discard,
	Submitted,
	Terminal_Ok,
	Terminal_Error,
	Retry,
}

Observe_Result :: struct {
	retired: bool,
	publish: bool,
	err:     Error,
}

// Delegate callbacks. init runs after painter creation with the actual
// painter and renderer; shutdown is staged and may return Busy to resume on
// a later reconcile turn. encode returns owned/ready separately from err:
// an owned batch keeps its debt even when err != .None.
Delegate :: struct {
	user:             rawptr,
	continuation:     ^Window_Continuation,
	init:             proc(user: rawptr, painter: ^rp.Painter, renderer: ^gm.Renderer) -> Error,
	reconcile_demand: proc(user: rawptr, panel: ^Panel) -> Error,
	encode:           proc(user: rawptr, panel: ^Panel, renderer: ^gm.Renderer, cmd: ^gm.Command, pass: ^gm.Pass, logical: [2]f64, pixels: [2]int, metrics: window.Metrics, media: rp.Media_Provider, ticket: ^Frame_Ticket) -> (owned, ready: bool, err: Error),
	authorize:        proc(user: rawptr, ticket: ^Frame_Ticket, surface_epoch: u64, metrics_stale: bool, layout_now, damage_now: u64) -> Error,
	observe:          proc(user: rawptr, ticket: Frame_Ticket, kind: Observe_Kind, metrics: window.Metrics, active: bool, metrics_stale: bool, surface_epoch: u64, layout_now, damage_now: u64) -> Observe_Result,
	on_service:       proc(user: rawptr, surface_epoch: u64) -> (Service_Action, Error),
	shutdown:         proc(user: rawptr, renderer: ^gm.Renderer) -> Error,
}

delegate_enabled :: proc(d: Delegate) -> bool {
	return d.continuation != nil || d.init != nil || d.reconcile_demand != nil ||
		d.encode != nil || d.authorize != nil || d.observe != nil || d.on_service != nil || d.shutdown != nil
}

is_ordered :: proc(h: ^Host) -> bool {
	return h != nil && delegate_enabled(h.client.delegate)
}

ordered_blocked :: proc(h: ^Host) -> bool {
	return is_ordered(h) && (h.busy || (h.win != nil && h.win.in_draw))
}

// Main-thread predicate for ordered entry/progress/outcome preflight. Reads
// no panel or continuation state.
on_main_thread :: proc() -> bool {
	return bool(NS.Thread.isMainThreadStatic())
}

// ---------------------------------------------------------------------------
// Window outcome surface

Window_Outcome :: struct {
	status:   window.Retirement_Status,
	timed_out: bool,
	result:   window.Result,
	host_err: Error,
}

// Opaque caller-owned continuation storage. Only rich_editor writes it; the
// pending Retirement token never escapes.
Window_Continuation :: struct {
	owner:    window.Retirement,
	outcome:  Window_Outcome,
	panel:    ^Panel,
	host:     ^Host,
	run_id:   u64,
	admitted: bool,
	done:     bool,
	quarantined: bool,
}

run_ordered_window :: proc(p: ^Panel, config: window.Config, client: Client) -> Window_Outcome {
	o := Window_Outcome{status = .Invalid, host_err = .Invalid}
	_, _ = run_ordered_entry(p, config, client, &o)
	return o
}

@(private)
run_ordered_entry :: proc(p: ^Panel, config: window.Config, client: Client, outcome: ^Window_Outcome) -> (window.Result, Error) {
	refuse :: proc(outcome: ^Window_Outcome, status: window.Retirement_Status, err: Error) -> (window.Result, Error) {
		if outcome != nil {
			outcome^ = {status = status, host_err = err}
		}
		// Legacy projection: every pre-admission refusal is Bad_Config
		// (the outcome's own result stays zeroed).
		return {failure = .Bad_Config}, err
	}
	// Main-thread preflight before any panel or continuation read.
	if !on_main_thread() {
		return refuse(outcome, .Wrong_Thread, .Invalid)
	}
	cont := client.delegate.continuation
	if cont == nil {
		return refuse(outcome, .Invalid, .Invalid)
	}
	if cont.done {
		return refuse(outcome, .Invalid, .Invalid)
	}
	if cont.admitted {
		return refuse(outcome, .Busy, .Busy)
	}
	if p == nil || !p.ready || client.viewport == nil {
		return refuse(outcome, .Invalid, .Invalid)
	}
	if p.busy != 0 || p.adapters != 0 {
		return refuse(outcome, .Busy, .Busy)
	}
	if cont.run_id == max(u64) {
		cont.admitted = true
		cont.done = true
		cont.outcome = {status = .Done, result = {failure = .Bad_Config}, host_err = .Overflow}
		if outcome != nil {outcome^ = cont.outcome}
		return {failure = .Bad_Config}, .Overflow
	}
	// Admission point: from here local startup failures cache a Done outcome.
	cont.admitted = true
	cont.panel = p
	cont.run_id += 1
	h, aerr := new(Host, p.allocator)
	if aerr != nil {
		cont.done = true
		cont.outcome = {status = .Done, result = {failure = .Bad_Config}, host_err = .Allocation}
		if outcome != nil {outcome^ = cont.outcome}
		return {failure = .Bad_Config}, .Allocation
	}
	cont.host = h
	p.adapters += 1
	p.reading = false
	h.ctx = context
	h.allocator = p.allocator
	h.panel = p
	h.client = client
	h.run_id = cont.run_id

	cfg := config
	cfg.key_mode = .Text_Client
	cfg.installer = install_class
	live := window.Hooks {
		init    = host_init,
		resize  = host_resize,
		pointer = host_pointer,
		scroll  = host_scroll,
		focus   = host_focus,
		draw    = host_draw_ordered,
		close   = host_close_ordered,
	}
	ret_hooks := window.Retained_Hooks {
		live        = live,
		disposition = host_disposition,
		reconcile   = host_reconcile_ordered,
		release     = host_release_ordered,
	}
	report := window.run_retained(cfg, ret_hooks, h, 20_000_000)
	// Owner consistency: Pending must carry a nonzero owner, Done
	// must carry zero. An inconsistent report is quarantined: the
	// host is retained (never freed) and no adapter credit is taken.
	if (report.status == .Pending && report.owner == 0) || (report.status != .Pending && report.owner != 0) {
		h.failed = true
		if h.err == .None {
			h.err = .Invalid
		}
		cont.quarantined = true
		cont.owner = report.owner
		cont.outcome = {status = .Pending, timed_out = report.timed_out, result = report.result, host_err = .Invalid}
		if outcome != nil {
			outcome^ = cont.outcome
		}
		return {failure = .Bad_Config}, .Invalid
	}
	if report.status == .Pending {
		cont.owner = report.owner
		cont.outcome = {status = .Pending, timed_out = report.timed_out, result = report.result, host_err = h.err}
		if outcome != nil {outcome^ = cont.outcome}
		return report.result, .Busy // legacy projection only
	}
	// Done (including pre-init rollback).
	cont.owner = 0
	cont.done = true
	host_err := adjusted_host_err(h, report.result)
	leaked := h.up != {}
	if leaked && host_err == .None {
		host_err = .GPU
	}
	cont.outcome = {status = .Done, timed_out = report.timed_out, result = report.result, host_err = host_err}
	p.reading = false
	if !leaked {
		p.adapters -= 1
		cont.host = nil
		free(h, p.allocator)
	}
	if outcome != nil {outcome^ = cont.outcome}
	return report.result, host_err
}

@(private)
adjusted_host_err :: proc(h: ^Host, r: window.Result) -> Error {
	e := h.err
	if !window.result_ok(r) && e == .None {
		e = .GPU
	}
	if e == .None && h.failed {
		e = .Native
	}
	return e
}

@(private)
ordered_finish_done :: proc(cont: ^Window_Continuation, report: window.Retirement_Report) {
	h := cont.host
	host_err := cont.outcome.host_err
	if h != nil {
		host_err = adjusted_host_err(h, report.result)
	}
	leaked := h != nil && h.up != {}
	if leaked && host_err == .None {
		host_err = .GPU
	}
	cont.outcome = {status = .Done, timed_out = report.timed_out, result = report.result, host_err = host_err}
	cont.done = true
	cont.owner = 0
	if h != nil && cont.panel != nil {
		cont.panel.reading = false
		if !leaked {
			cont.panel.adapters -= 1
			free(h, cont.panel.allocator)
		}
		cont.host = nil
	}
}

progress_window :: proc(cont: ^Window_Continuation) -> Window_Outcome {
	if cont == nil {
		return {status = .Invalid, host_err = .Invalid}
	}
	if !on_main_thread() {
		return {status = .Wrong_Thread, host_err = .Invalid}
	}
	if cont.done {
		return {status = .Stale, host_err = cont.outcome.host_err}
	}
	if !cont.admitted {
		return {status = .Invalid, host_err = .Invalid}
	}
	if cont.quarantined {
		return cont.outcome
	}
	if cont.owner == 0 {
		return {status = .Stale, host_err = cont.outcome.host_err}
	}
	rep := window.retirement_progress(cont.owner)
	switch rep.status {
	case .Wrong_Thread, .Busy, .Stale, .Invalid:
		he := cont.outcome.host_err
		if rep.status == .Wrong_Thread {
			he = .Invalid
		}
		return {status = rep.status, host_err = he}
	case .Pending:
		// Pending must retain the same nonzero owner; an inconsistent
		// report is quarantined without freeing the host or token.
		if rep.owner == 0 || rep.owner != cont.owner {
			if cont.host != nil {
				cont.host.failed = true
				if cont.host.err == .None {
					cont.host.err = .Invalid
				}
			}
			cont.quarantined = true
			cont.outcome = {status = .Pending, timed_out = rep.timed_out, result = rep.result, host_err = .Invalid}
			return cont.outcome
		}
		he := cont.outcome.host_err
		if cont.host != nil && cont.host.err != .None {
			he = cont.host.err
		}
		cont.outcome = {status = .Pending, timed_out = rep.timed_out, result = rep.result, host_err = he}
		return cont.outcome
	case .Done:
		if rep.owner != 0 {
			if cont.host != nil {
				cont.host.failed = true
				if cont.host.err == .None {
					cont.host.err = .Invalid
				}
			}
			cont.quarantined = true
			cont.outcome = {status = .Pending, timed_out = rep.timed_out, result = rep.result, host_err = .Invalid}
			return cont.outcome
		}
		ordered_finish_done(cont, rep)
		return cont.outcome
	}
	return cont.outcome
}

window_outcome :: proc(cont: ^Window_Continuation) -> Window_Outcome {
	if cont == nil {
		return {status = .Invalid, host_err = .Invalid}
	}
	if !on_main_thread() {
		return {status = .Wrong_Thread, host_err = .Invalid}
	}
	if cont.done || cont.admitted {
		return cont.outcome
	}
	return {status = .Invalid, host_err = .Invalid}
}

// ---------------------------------------------------------------------------
// Ordered draw / disposition / drain

@(private)
Ord_Stage :: enum u8 {
	None,
	Recording,
	Uncertain,
	Submitted,
	Retry_Wait,
}

@(private)
live_metrics :: proc(h: ^Host) -> (window.Metrics, bool) {
	stale := false
	if h.win != nil {
		stale = h.win.metrics_stale
	}
	return h.metrics, stale
}

// Ordered wake gate (lifecycle.odin display_wake stays unchanged for
// plain clients): at one occupied slot or an active composer, retain
// deferred on dirty/fresh work and suppress the wake; at zero, wake
// once via display_wake unless a display is already queued. Waiting
// does not count as queued.
@(private)
ordered_display_wake :: proc(h: ^Host, valid, dirty, fresh: bool) -> bool {
	if !valid {
		h.frames.deferred = false
		return false
	}
	if frames_occupied(&h.frames) >= 1 || h.ord_has {
		if dirty || fresh {
			h.frames.deferred = true
		}
		return false
	}
	if h.win != nil && ((h.win.dirty && h.win.frame_deferral != .Waiting) || h.win.deferred_display) {
		return false
	}
	return display_wake(&h.frames, valid, dirty, fresh)
}

@(private)
ord_observe :: proc(h: ^Host, kind: Observe_Kind) -> Observe_Result {
	d := h.client.delegate
	m, stale := live_metrics(h)
	return d.observe(d.user, h.ord_ticket, kind, m, h.active, stale, h.surface_epoch, h.panel.layout_gen, h.panel.generation)
}

@(private)
finalize_ordered :: proc(h: ^Host, publish: bool) {
	idx := h.ord_slot
	inc := h.ord_ticket.inc
	damage := h.ord_ticket.damage
	res: Complete_Result = .Ignored
	abandoned_final: bool
	if idx >= 0 && idx < SLOT_COUNT && h.frames.slots[idx].state == .Reserved {
		// Early-failure debt never created a frames obligation: cancel
		// the reservation (blk released by retire_slot) instead of
		// confirming/completing a Reserved slot.
		frames_cancel(&h.frames, idx)
	} else if h.ord_discarded && idx >= 0 && idx < SLOT_COUNT && h.frames.slots[idx].state == .Encoded {
		// Abandoned Encoded slot: frames_reconcile retires it (delayed
		// until discard retirement because it clears slots immediately)
		// without confirm/complete/frame_finished.
		submitted_now: u32 = 0
		if h.ord_ticket.seq > 0 {
			submitted_now = h.ord_ticket.seq - 1
		}
		_, abandoned := frames_reconcile(&h.frames, submitted_now)
		abandoned_final = true
		if idx not_in abandoned {
			// Reconcile confirmed it (it was in fact submitted):
			// retire the confirmed slot, but a discarded attempt
			// still never acknowledges damage via frame_finished.
			res = frames_complete(&h.frames, idx, inc)
		}
	} else {
		_ = frames_confirm(&h.frames, idx, inc)
		res = frames_complete(&h.frames, idx, inc)
	}
	retire_slot(h, idx)
	if res == .Done && !abandoned_final {
		if fres := frame_finished(h.panel, damage, publish); fres == .Invalid {
			fail(h, .Invalid)
		}
	}
	h.ord_has = false
	h.ord_stage = .None
	h.ord_ticket = {}
	h.ord_discarded = false
}

@(private)
handle_observe :: proc(h: ^Host, res: Observe_Result) {
	if res.err != .None && !h.failed {
		fail(h, res.err)
	}
	if res.retired {
		finalize_ordered(h, res.publish && res.err == .None)
		return
	}
	h.ord_stage = .Retry_Wait
}

@(private)
consume_disposition :: proc(h: ^Host) {
	if !h.disp_valid {
		return
	}
	if !h.disp_has {
		h.disp_valid = false
		return
	}
	if !h.ord_has || h.disp_ticket != h.ord_ticket {
		h.disp_valid = false
		return
	}
	h.disp_valid = false
	if h.disp_seq != h.ord_ticket.seq {
		fail(h, .Invalid)
		return
	}
	if !h.disp_committed {
		if h.ord_stage == .Recording || h.ord_stage == .Uncertain {
			if h.client.delegate.observe == nil {
				fail(h, .Invalid)
				return
			}
			h.ord_discarded = true
			handle_observe(h, ord_observe(h, .Discard))
		} else {
			fail(h, .Invalid)
		}
		return
	}
	if h.ord_stage != .Uncertain {
		fail(h, .Invalid)
		return
	}
	st := intrinsics.atomic_load_explicit(&h.slots[h.ord_slot].state, .Acquire)
	if st == SLOT_OK || st == SLOT_ERR {
		if h.client.delegate.observe == nil {
			fail(h, .Invalid)
			return
		}
		handle_observe(h, ord_observe(h, .Terminal_Ok if st == SLOT_OK else .Terminal_Error))
		return
	}
	if h.client.delegate.observe == nil {
		fail(h, .Invalid)
		return
	}
	_ = frames_confirm(&h.frames, h.ord_slot, h.ord_ticket.inc)
	res := ord_observe(h, .Submitted)
	if res.err != .None && !h.failed {
		fail(h, res.err)
	}
	if res.retired {
		// Submitted can never retire: terminal/discard evidence is
		// required before any release.
		fail(h, .Invalid)
	} else {
		h.ord_stage = .Submitted
	}
}

@(private)
drain_slots_ordered :: proc(h: ^Host) {
	consume_disposition(h)
	if !h.ord_has {
		return
	}
	if h.ord_stage == .Submitted {
		st := intrinsics.atomic_load_explicit(&h.slots[h.ord_slot].state, .Acquire)
		if st == SLOT_OK || st == SLOT_ERR {
			handle_observe(h, ord_observe(h, .Terminal_Ok if st == SLOT_OK else .Terminal_Error))
		}
		return
	}
	if h.ord_stage == .Retry_Wait {
		handle_observe(h, ord_observe(h, .Retry))
	}
}

host_disposition :: proc(user: rawptr, sequence: u32, committed: bool) {
	h := (^Host)(user)
	if h == nil {
		return
	}
	context = h.ctx
	if h.disp_valid || !h.pair_open || sequence != h.pair_seq {
		fail(h, .GPU) // duplicate, unpaired or mismatched disposition: fail closed
		return
	}
	h.disp_valid = true
	h.disp_seq = sequence
	h.disp_committed = committed
	h.disp_ticket = h.pair_ticket
	h.disp_has = h.pair_has
	h.pair_open = false
	h.pair_has = false
	h.pair_ticket = {}
}

host_draw_ordered :: proc(w: ^window.Window, user: rawptr, f: window.Frame) -> bool {
	h := (^Host)(user)
	if h.pair_open {
		fail(h, .GPU) // prior disposition never arrived: fail closed
	}
	// Open the pairing record before any early return: Gekko delivers
	// exactly one disposition for every draw call, ticket or not.
	h.pair_open = true
	h.pair_seq = f.sequence
	h.pair_has = false
	h.pair_ticket = {}
	if h.failed {
		return false
	}
	if h.busy {
		h.nested += 1
		timer_ensure(h)
		return window.defer_frame(w)
	}
	if .Painter not_in h.up || f.renderer != h.renderer || f.pass == nil || f.command_buffer == nil {
		return false
	}
	h.busy = true
	defer h.busy = false
	NS.scoped_autoreleasepool()

	if !h.have_metrics || h.metrics != f.metrics {
		h.metrics = f.metrics
		h.have_metrics = true
	}
	drain_slots_ordered(h)
	if h.pending_resample {
		h.pending_resample = false
		resample(h)
	}
	if h.failed {
		return false
	}
	if h.pending_resample || w.metrics_stale {
		timer_ensure(h)
		return window.defer_frame(w)
	}
	if !h.panel.vp_valid {
		h.frames.deferred = false
		timer_ensure(h)
		return window.defer_frame(w)
	}
	if err := layout(h.panel); err != .None {
		fail(h, err)
		return false
	}
	d := h.client.delegate
	if d.encode == nil {
		fail(h, .Invalid)
		return false
	}
	if d.reconcile_demand != nil {
		if err := d.reconcile_demand(d.user, h.panel); err != .None {
			fail(h, err)
			return false
		}
		if h.failed {
			return false
		}
		if !is_current(h.panel) {
			timer_ensure(h)
			return window.defer_frame(w)
		}
	}
	// Single-slot ordered capacity gate, before reservation or GPU work.
	if frames_occupied(&h.frames) >= 1 {
		h.frames.deferred = true
		timer_ensure(h)
		return window.defer_frame(w)
	}
	idx, reserved := frames_reserve(&h.frames)
	if !reserved {
		if frames_occupied(&h.frames) == 0 {
			fail(h, .Overflow) // saturation with no recovery source fails closed
			return false
		}
		h.frames.deferred = true
		timer_ensure(h)
		return window.defer_frame(w)
	}
	hs := &h.slots[idx]
	blk := NS.Block_createLocalWithParam(hs, slot_complete)
	if blk == nil {
		frames_cancel(&h.frames, idx)
		fail(h, .GPU)
		return false
	}
	target := gm.color_target(f.pass)
	if target == nil {
		blk->release()
		frames_cancel(&h.frames, idx)
		fail(h, .GPU)
		return false
	}
	pixels := gm.target_size(target)
	logical := [2]f64{f.metrics.width, f.metrics.height}
	ticket := Frame_Ticket {
		run           = h.run_id,
		slot          = idx,
		inc           = h.frames.slots[idx].inc,
		seq           = f.sequence,
		surface_epoch = h.surface_epoch,
		metrics       = f.metrics,
		active        = h.active,
		metrics_stale = w.metrics_stale,
		layout        = h.panel.layout_gen,
		damage        = h.panel.generation,
	}
	owned, ready, err := d.encode(d.user, h.panel, f.renderer, f.command_buffer, f.pass, logical, pixels, f.metrics, h.client.media, &ticket)
	if !owned {
		blk->release()
		frames_cancel(&h.frames, idx)
		if err == .None {
			h.frames.deferred = true
			timer_ensure(h)
			return window.defer_frame(w)
		}
		// Unexplained Busy (or any error) with no retained debt fails closed.
		fail(h, err)
		return false
	}
	// Accepted attempt: install the record immediately. On early
	// (partial-error) failure the slot stays .Reserved, no completion
	// is attached, and blk is retained on the slot for discard
	// retirement (finalize_ordered cancels Reserved and releases it).
	hs.has_frame = false
	hs.has_token = false
	hs.gen = ticket.damage
	hs.inc = ticket.inc
	hs.epoch = 0
	hs.seq = f.sequence
	hs.block = blk
	h.ord_has = true
	h.ord_ticket = ticket
	h.ord_slot = idx
	h.ord_stage = .Recording
	h.ord_discarded = false
	h.pair_ticket = ticket
	h.pair_has = true
	if !ready {
		timer_ensure(h)
		if err != .None {
			fail(h, err)
		}
		return false
	}
	if !frames_encoded(&h.frames, idx, f.sequence, ticket.damage) {
		timer_ensure(h)
		fail(h, .Overflow)
		return false
	}
	intrinsics.atomic_store_explicit(&hs.state, SLOT_PENDING, .Release)
	if !gm.on_complete(f.command_buffer, blk) {
		fail(h, .GPU)
		return false
	}
	// Authorization is the last fallible gate before Gekko may commit:
	// arrange the timer and compare captured metrics/active/epoch to
	// live values BEFORE it. No timer work or resample follows the gate.
	timer_ensure(h)
	if h.failed {
		return false
	}
	if w.metrics_stale || h.surface_epoch != ticket.surface_epoch || h.metrics != ticket.metrics ||
	   h.active != ticket.active || !is_current(h.panel) {
		fail(h, .Stale)
		return false
	}
	if d.authorize != nil {
		aerr := d.authorize(d.user, &ticket, h.surface_epoch, w.metrics_stale, h.panel.layout_gen, h.panel.generation)
		h.ord_ticket = ticket
		if aerr != .None {
			fail(h, aerr)
			return false
		}
		h.ord_stage = .Uncertain
	}
	return true
}

// ---------------------------------------------------------------------------
// Retained shutdown integration

host_close_ordered :: proc(w: ^window.Window, user: rawptr, native: window.Native, reason: window.Reason) {
	h := (^Host)(user)
	context = h.ctx
	NS.scoped_autoreleasepool()
	_ = reason
	frames_close(&h.frames)
	if h.panel != nil && h.panel.media_attached && h.panel.media_observer.closing != nil {
		h.panel.busy += 1
		h.panel.media_observer.closing(h.panel.media_observer.user)
		h.panel.busy -= 1
	}
	timer_invalidate(h)
	if .Session in h.up && native.view != nil {
		if ime.detach(rawptr(native.view)) == .None {
			h.up -= {.Session}
		}
	}
	// Revocation only: fallible teardown happens in reconcile at zero debt.
	h.win = nil
	h.native = {}
	h.renderer = nil
}

host_reconcile_ordered :: proc(user: rawptr, renderer: ^gm.Renderer, snapshot: window.Gpu_Snapshot) -> bool {
	h := (^Host)(user)
	if h == nil {
		return false
	}
	context = h.ctx
	if h.busy {
		return false
	}
	if h.retained_renderer != nil && renderer != h.retained_renderer {
		if h.err == .None {
			h.err = .Invalid
		}
		h.failed = true
		return false
	}
	h.busy = true
	defer h.busy = false
	// Snapshot consistency: finished never exceeds submitted, finished
	// is monotone across turns, and submitted is frozen from the first turn.
	if snapshot.finished > snapshot.submitted ||
	   (h.ord_snap_seen && snapshot.finished < h.ord_snap_finished) ||
	   (h.ord_snap_seen && snapshot.submitted != h.ord_snap_submitted) {
		if h.err == .None {
			h.err = .Invalid
		}
		h.failed = true
		return false
	}
	if !h.ord_snap_seen {h.ord_snap_submitted = snapshot.submitted}
	h.ord_snap_seen = true
	h.ord_snap_finished = snapshot.finished
	if snapshot.finished == snapshot.submitted {
		h.ord_snap_frozen = true
		h.ord_snap_submitted = snapshot.submitted
	}
	drain_slots_ordered(h)
	if snapshot.finished != snapshot.submitted {
		return false
	}
	if h.ord_has {
		return false
	}
	if !frames_drained(&h.frames) {
		return false
	}
	if .Delegate in h.up {
		if h.deleg_dead {
			return false
		}
		d := h.client.delegate
		err: Error = .None
		if d.shutdown != nil {
			err = d.shutdown(d.user, renderer)
		}
		if err == .Busy {
			return false
		}
		if err != .None {
			if h.err == .None {
				h.err = err
			}
			h.failed = true
			h.deleg_dead = true
			return false
		}
		h.up -= {.Delegate}
		h.client.delegate = {} // cleared only on success, before painter destruction
	}
	if .Bridge in h.up && .Session not_in h.up {
		if bridge_destroy(&h.bridge) != .None {
			if h.err == .None {
				h.err = .Native
			}
			h.failed = true
			return false
		}
		h.up -= {.Bridge}
	}
	if .Session in h.up {
		return false // never destroy painters while the session is attached
	}
	if !frames_drained(&h.frames) {
		return false
	}
	if .Painter in h.up {
		if rp.painter_destroy(&h.painter) != .None {
			if h.err == .None {
				h.err = .Paint
			}
			h.failed = true
			return false
		}
		h.up -= {.Painter}
	}
	if .Text_Painter in h.up {
		gtext.painter_destroy(&h.tp)
		h.up -= {.Text_Painter}
	}
	timer_release(h)
	return h.up == {}
}

host_release_ordered :: proc(user: rawptr, renderer: ^gm.Renderer) {
	h := (^Host)(user)
	if h == nil {
		return
	}
	context = h.ctx
	_ = renderer
	h.win = nil
	h.native = {}
	h.renderer = nil
	h.retained_renderer = nil
	h.released = true
}

// ---------------------------------------------------------------------------
// Service-tick ordered offer (called under Host.busy in service_tick)

@(private)
finite_pair :: proc(x, y: f64) -> bool {
	return !math.is_nan(x) && !math.is_inf(x) && !math.is_nan(y) && !math.is_inf(y)
}

// Returns true when the tick must end before media service and wake.
@(private)
ordered_service_offer :: proc(h: ^Host) -> bool {
	if h.failed || h.frames.closing {
		return true
	}
	if h.pending_resample {
		h.pending_resample = false
		resample(h)
		if h.failed {
			return true
		}
	}
	d := h.client.delegate
	if d.on_service == nil {
		return false
	}
	p := h.panel
	gen0, lay0, epoch0 := p.generation, p.layout_gen, h.surface_epoch
	action, aerr := d.on_service(d.user, h.surface_epoch)
	if aerr != .None {
		fail(h, aerr)
		return true
	}
	if h.failed || h.frames.closing || h.win == nil || !h.win.callbacks {
		return true
	}
	switch action.kind {
	case .Continue:
		if !finite_pair(action.x, action.y) {
			fail(h, .Invalid)
			return true
		}
		return false
	case .Close:
		if !finite_pair(action.x, action.y) {
			fail(h, .Invalid)
			return true
		}
		if h.win != nil {
			window.request_close(h.win)
		}
		return true
	case .Down:
		if !finite_pair(action.x, action.y) {
			fail(h, .Invalid)
			return true
		}
		_, stale_now := live_metrics(h)
		if p.focused && is_current(p) && p.generation == gen0 && p.layout_gen == lay0 &&
		   h.surface_epoch == epoch0 && !h.pending_resample && !stale_now &&
		   p.busy == 0 && !h.bridge.in_delivery {
			settle(h, dispatch(p, Event{kind = .Down, x = action.x, y = action.y}, h.bridge.clipboard))
		}
		// A previously valid Down that lost freshness is dropped, never replayed.
		return false
	case:
		fail(h, .Invalid)
		return true
	}
	return false
}

// Geometry guard for the IME queries (bridge_caret/bridge_hit): while the
// ordered host is busy, drawing, or admission is closed, geometry queries
// refuse without touching layout or projection state.
geom_blocked :: proc(h: ^Host) -> bool {
	return h != nil && (h.busy || (h.win != nil && h.win.in_draw) || h.frames.closing)
}

// ---------------------------------------------------------------------------
// Embedding probes over a live ordered window.
//
// A host driving a headless or fake-backed window has no NSView whose
// selectors it can invoke, so the ordered guards and bridge queries are
// exposed over the Window handle (user is always the rich_editor Host).
// These forward to the production bodies unchanged and fail closed on a
// missing or foreign window.

@(private)
window_host :: proc(w: ^window.Window) -> ^Host {
	if w == nil {return nil}
	return (^Host)(w.user)
}

window_geom_blocked :: proc(w: ^window.Window) -> bool {
	h := window_host(w)
	return h == nil || geom_blocked(h)
}

window_ordered_blocked :: proc(w: ^window.Window) -> bool {
	h := window_host(w)
	return h == nil || ordered_blocked(h)
}

window_bridge_caret :: proc(w: ^window.Window, v: ime.View, lo, hi: int) -> (ime.Rect, int, bool) {
	h := window_host(w)
	if h == nil {return {}, 0, false}
	return bridge_caret(&h.bridge, v, lo, hi)
}

window_bridge_hit :: proc(w: ^window.Window, v: ime.View, pt: ime.Point) -> (int, bool) {
	h := window_host(w)
	if h == nil {return 0, false}
	return bridge_hit(&h.bridge, v, pt)
}

window_service_tick :: proc(w: ^window.Window) {
	if w != nil {
		service_tick(w.user, nil)
	}
}

// The Text_Client view class with the full rich_editor IMP table
// installed (IME session slot, key equivalents and responder
// actions), built once for hosts that supply their own native view
// (headless or fake backends). Nil when registration fails.
@(private)
ordered_view_cls: NS.Class

ordered_view_class :: proc() -> NS.Class {
	if ordered_view_cls != nil {return ordered_view_cls}
	cls, err := window.build_view_class(.Text_Client, install_class, "RichEditorOrderedView")
	if err != .None {return nil}
	ordered_view_cls = cls
	return cls
}

// Actual shortcut entry points over the window's bound view: the
// production key_equivalent/run_action bodies, including their
// ordered_blocked suppression. key_equivalent returns before
// touching the event while blocked, so a placeholder event pointer
// is safe (and sufficient) for that probe.
window_run_action :: proc(w: ^window.Window, key: string, mods: window.Modifiers) {
	h := window_host(w)
	if h == nil || h.native.view == nil {return}
	run_action(rawptr(h.native.view), key, mods)
}

window_key_equivalent :: proc(w: ^window.Window, event: rawptr) -> bool {
	h := window_host(w)
	if h == nil || h.native.view == nil {return false}
	return key_equivalent(rawptr(h.native.view), ObjC.sel_registerName("performKeyEquivalent:"), event)
}

// Synthesized effective focus for headless hosts: updates the
// window's focus state (key && responder) without a real key window,
// then delivers the same focus transition the driver would (host
// active/epoch, session seen-active, resample) so panel focus grants
// and dispatch behave as under a real key window. The panel grant is
// synced directly when resample cannot run yet (no metrics).
window_force_focus :: proc(w: ^window.Window, active: bool) {
	if w == nil {return}
	_, _ = window.focus_update(&w.native_state.focus, active, active)
	h := window_host(w)
	if h == nil {return}
	host_focus(w, w.user, active)
	if h.panel != nil && !h.failed {
		h.panel.focused = active && h.active
	}
}
