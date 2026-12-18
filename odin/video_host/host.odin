#+build darwin
package video_host

// Ordered video host: embeds one editor_video.Host and one
// video_pass.Composer behind the rich_editor ordered delegate. The window
// path runs through rich_editor.run_ordered_window (Gekko retained
// retirement); the offscreen driver exposes the same delegate operations
// for a command-owning consumer that supplies genuine disposition.

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import d "decisions"
import r "../rich"
import re "../rich_editor"
import ev "../editor_video"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"
import vp "../video_pass"
import mp "../media_playback"

Published_Place :: struct {
	id:          u64,
	slot:        int,
	incarnation: u64,
	stamp:       mp.Display_Stamp,
}

Last_Frame :: struct {
	// Value copies of decoded placements in this terminal publication only.
	places:      [2]Published_Place,
	place_count: int,
	phase:      d.Phase,
	ticket:     re.Frame_Ticket,
	has_ticket: bool,
	err:        re.Error,
	publish:    bool,
	stage:      vp.Stage,
}

Host :: struct {
	self:      ^Host,
	panel:     ^re.Panel,
	allocator: runtime.Allocator,
	thread:    int,

	media:          ev.Host,
	composer:       vp.Composer,
	composer_inited: bool,
	composer_closed: bool,

	cont:          re.Window_Continuation,
	client_made:   bool,
	run_active:    bool,
	closed_ok:     bool,
	final_valid:   bool,
	final_outcome: re.Window_Outcome,

	busy:         bool,
	service_cb:   proc(user: rawptr, view: re.Service_View) -> re.Service_Action,
	service_user: rawptr,

	attach_lifetime: u64,
	renderer:        ^gpu.Renderer,
	painter:         ^rp.Painter,

	// Current occupied attempt (at most one).
	dec:          d.State,
	key:          d.Key,
	has_key:      bool,
	ticket:       re.Frame_Ticket,
	has_ticket:   bool,
	rec_key:      vp.Batch_Key,
	rec_command:  uintptr,
	rec_cmd:      ^gpu.Command,
	rec_target:   ^gpu.Target,
	rec_stage:    vp.Stage,
	transfer_ok:  bool,
	terminal_ok:  bool,
	sticky:       re.Error,
	loan_serial:  u64,
	issued:       [2]bool,
	issued_stamp: [2]mp.Display_Stamp,

	frozen:        [2]ev.Frozen_Place,
	frozen_count:  int,
	freeze_ok:     bool,
	freeze_layout: u64,
	encoding:      bool,

	live_surface: u64,
	live_layout:  u64,
	live_damage:  u64,

	shutdown_stage: int,
	shutdown_err:   re.Error,

	off_inc:     u64,
	off_seq:     u32,
	off_run:     u64,
	off_rev:     u64,
	off_surface: u64,

	published:        [2]Published_Place,
	published_count:  int,
	last:             Last_Frame,
	pub_layout:       u64,
	pub_damage:       u64,
	pub_surface:      u64,
}

@(private)
last_lifetime: u64

@(private)
new_lifetime :: proc() -> u64 {
	for {
		old := intrinsics.atomic_load(&last_lifetime)
		if old == max(u64) {return 0}
		if _, ok := intrinsics.atomic_compare_exchange_strong(&last_lifetime, old, old + 1); ok {
			return old + 1
		}
	}
}

@(private)
attached_ok :: proc(h: ^Host) -> bool {
	return h != nil && h.self == h && h.panel != nil && h.thread == int(sync.current_thread_id())
}

// attach binds the embedded editor_video host to a prepared panel exactly
// once. The caller keeps panel, allocator, source/output contexts and
// preloaded posters pinned through Done and successful close.
attach :: proc(h: ^Host, panel: ^re.Panel, allocator: runtime.Allocator, source := mp.Source{}, output := mp.Output{}, posters: []ev.Preloaded_Poster = nil) -> re.Error {
	if h == nil || panel == nil || allocator.procedure == nil {
		return .Invalid
	}
	if h.self != nil {
		return .Busy
	}
	if !vp.on_main_thread() {
		return .Invalid
	}
	lifetime := new_lifetime()
	if lifetime == 0 {
		return .Overflow
	}
	if err := ev.attach(&h.media, panel, allocator, source, output, posters); err != .None {
		h^ = {}
		return err
	}
	h.self = h
	h.panel = panel
	h.allocator = allocator
	h.thread = int(sync.current_thread_id())
	h.attach_lifetime = lifetime
	h.dec = d.initial_state()
	return .None
}

// client decorates a plain Client with the ordered delegate. It refuses an
// already decorated client, a second installation, or an unattached host.
client :: proc(h: ^Host, base: re.Client) -> (re.Client, re.Error) {
	if !attached_ok(h) {
		return {}, .Invalid
	}
	if h.client_made {
		return {}, .Busy
	}
	if re.delegate_enabled(base.delegate) || base.viewport == nil {
		return {}, .Invalid
	}
	out := base
	out.delegate = {
		user             = h,
		continuation     = &h.cont,
		init             = ad_init,
		reconcile_demand = ad_reconcile_demand,
		encode           = ad_encode,
		authorize        = ad_authorize,
		observe          = ad_observe,
		on_service       = ad_on_service,
		shutdown         = ad_shutdown,
	}
	h.client_made = true
	return out, .None
}

// run_window installs the delegate (once) and runs the ordered retained
// window on the attached panel. Pending requires scheduled progress(h).
run_window :: proc(h: ^Host, config: window.Config, base: re.Client, on_service: proc(user: rawptr, view: re.Service_View) -> re.Service_Action = nil, service_user: rawptr = nil) -> re.Window_Outcome {
	if !re.on_main_thread() {
		return {status = .Wrong_Thread, host_err = .Invalid}
	}
	if !attached_ok(h) {
		return {status = .Invalid, host_err = .Invalid}
	}
	if h.run_active || (h.cont.admitted && !h.cont.done) {
		return {status = .Busy, host_err = .Busy}
	}
	if h.cont.done {
		return {status = .Invalid, host_err = .Invalid}
	}
	c, err := client(h, base)
	if err != .None {
		return {status = .Invalid, host_err = err}
	}
	h.service_cb = on_service
	h.service_user = service_user
	h.run_active = true
	out := re.run_ordered_window(h.panel, config, c)
	if out.status == .Done {
		h.run_active = false
		h.final_outcome = out
		h.final_valid = true
	} else if !h.cont.admitted {
		// Pre-admission refusal: no token was taken, so roll back the
		// run markers instead of bricking the host forever.
		h.run_active = false
		h.client_made = false
		h.service_cb = nil
		h.service_user = nil
	}
	return out
}

// progress advances a pending retained window by one owner turn.
progress :: proc(h: ^Host) -> re.Window_Outcome {
	if !re.on_main_thread() {
		return {status = .Wrong_Thread, host_err = .Invalid}
	}
	if h == nil || h.self != h {
		return {status = .Invalid, host_err = .Invalid}
	}
	// After Done the advancement capability is invalidated: progress
	// reports Stale with a zero result (the cached final copy stays
	// readable through outcome).
	out := re.progress_window(&h.cont)
	if out.status == .Done {
		h.run_active = false
		h.final_outcome = out
		h.final_valid = true
	}
	return out
}

// outcome reads the cached outcome for this attempt. Before any run it
// returns Invalid; after Done (and after close) it returns the final copy.
outcome :: proc(h: ^Host) -> re.Window_Outcome {
	if !re.on_main_thread() {
		return {status = .Wrong_Thread, host_err = .Invalid}
	}
	if h == nil || h.self != h {
		return {status = .Invalid, host_err = .Invalid}
	}
	if h.final_valid {
		return h.final_outcome
	}
	return re.window_outcome(&h.cont)
}

// last_frame returns a copied diagnostic of the latest attempt. It is a
// pure read: it never pumps, settles or acquires a frame.
last_frame :: proc(h: ^Host) -> Last_Frame {
	if h == nil || h.self != h {
		return {}
	}
	out := h.last
	if out.publish && h.panel != nil {
		st := re.state(h.panel)
		if h.media.closing || h.dec.closing || st.generation != h.pub_damage ||
		   re.layout_generation(h.panel) != h.pub_layout || h.live_surface != h.pub_surface {
			out.publish = false
			out.places = {}
			out.place_count = 0
		}
	}
	return out
}

// visual_snapshot copies the cached playback visual for one element id.
visual_snapshot :: proc(h: ^Host, id: u64) -> (state: r.Playback_State, position: u64, duration: u64, stamp: mp.Display_Stamp, ok: bool) {
	if !attached_ok(h) {
		return
	}
	return ev.ordered_visual(&h.media, id)
}

// service pumps one editor_video turn for an attached offscreen owner.
// Refuses live/pending windows, closing, recursive or busy entry.
service :: proc(h: ^Host) -> re.Error {
	if !attached_ok(h) {
		return .Invalid
	}
	if h.busy || h.run_active || (h.cont.admitted && !h.cont.done) || h.panel.busy != 0 {
		return .Busy
	}
	if !vp.on_main_thread() {
		return .Invalid
	}
	return ev.service(&h.media)
}

// reconcile_demand delivers pending observer demand without pumping.
reconcile_demand :: proc(h: ^Host) -> re.Error {
	return reconcile_demand_inner(h)
}

@(private)
reconcile_demand_inner :: proc(h: ^Host) -> re.Error {
	if !attached_ok(h) {
		return .Invalid
	}
	if h.busy || h.run_active || (h.cont.admitted && !h.cont.done) {
		return .Busy
	}
	if h.panel.busy != 0 {
		return .Busy
	}
	if !re.state(h.panel).current {
		return .Stale
	}
	if ev.ordered_reconcile_pending(&h.media) {
		return re.reconcile_media(h.panel, &h.media)
	}
	return .None
}

// close finishes worker joins after the window reached Done (or when no
// window ran). Idempotent after success; Busy while a run is pending or a
// drain is unfinished — retry on later owner turns and retain all storage.
close :: proc(h: ^Host) -> re.Error {
	if h == nil {
		return .None
	}
	// A copied host is rejected even when the copy inherited the
	// closed_ok flag of a successfully closed original.
	if h.self != nil && h.self != h {
		return .Invalid
	}
	if h.closed_ok {
		return .None
	}
	if h.self == nil {
		return .None
	}
	if !re.on_main_thread() {
		return .Invalid
	}
	if h.busy {
		return .Busy
	}
	if h.cont.admitted && !h.cont.done {
		out := re.progress_window(&h.cont)
		if out.status == .Done {
			h.run_active = false
			h.final_outcome = out
			h.final_valid = true
		} else if out.status == .Busy || out.status == .Pending {
			return .Busy
		} else {
			return .Invalid
		}
	}
	if h.run_active {
		return .Busy
	}
	if h.media.ordered_bound {
		return .Busy // drive shutdown before close
	}
	if err := ev.close(&h.media); err != .None {
		return err
	}
	if h.cont.done && !h.final_valid {
		h.final_outcome = h.cont.outcome
		h.final_valid = true
	}
	h.closed_ok = true
	h.panel = nil
	return .None
}

// ---------------------------------------------------------------------------
// Offscreen driver: the same delegate operations for a command-owning
// consumer. The caller supplies genuine disposition (commit/discard and
// terminal proof) and holds its own target through retirement.

bind :: proc(h: ^Host, painter: ^rp.Painter, renderer: ^gpu.Renderer) -> re.Error {
	if !attached_ok(h) || painter == nil || renderer == nil {
		return .Invalid
	}
	if h.busy || h.run_active || (h.cont.admitted && !h.cont.done) || h.panel.busy != 0 {
		return .Busy
	}
	if !vp.on_main_thread() {
		return .Invalid
	}
	return ad_init_internal(h, painter, renderer)
}

drive_encode :: proc(h: ^Host, cmd: ^gpu.Command, pass: ^gpu.Pass, logical: [2]f64, pixels: [2]int, media: rp.Media_Provider) -> (ticket: re.Frame_Ticket, ready: bool, err: re.Error) {
	if !attached_ok(h) || cmd == nil || pass == nil {
		return {}, false, .Invalid
	}
	if h.busy || h.panel.busy != 0 {
		return {}, false, .Busy
	}
	if !h.composer_inited || h.composer_closed || h.renderer == nil {
		return {}, false, .Closed
	}
	if d.active(h.dec) || h.has_ticket {
		return {}, false, .Busy
	}
	st := re.state(h.panel)
	if !st.current {
		return {}, false, .Stale
	}
	if h.off_inc == max(u64) || h.off_seq == max(u32) || h.off_rev == max(u64) {
		return {}, false, .Overflow
	}
	h.off_inc += 1
	h.off_seq += 1
	h.off_rev += 1
	scale_x := f64(pixels.x) / logical.x if logical.x > 0 else 0
	ticket = {
		run           = h.off_run + 1,
		slot          = 0,
		inc           = h.off_inc,
		seq           = h.off_seq,
		surface_epoch = h.off_surface,
		metrics       = {width = logical.x, height = logical.y, scale = scale_x, pixel_w = pixels.x, pixel_h = pixels.y, revision = h.off_rev},
		active        = true,
		layout        = re.layout_generation(h.panel),
		damage        = st.generation,
	}
	_, ready, err = ad_encode_internal(h, h.panel, h.renderer, cmd, pass, logical, pixels, ticket.metrics, media, &ticket)
	if h.has_ticket {
		ticket = h.ticket
	}
	return ticket, ready, err
}

drive_authorize :: proc(h: ^Host, ticket: re.Frame_Ticket) -> re.Error {
	if !attached_ok(h) || h.busy {
		return .Invalid
	}
	st := re.state(h.panel)
	t := ticket
	return ad_authorize_internal(h, &t, h.off_surface, false, re.layout_generation(h.panel), st.generation)
}

drive_observe :: proc(h: ^Host, ticket: re.Frame_Ticket, kind: re.Observe_Kind) -> re.Observe_Result {
	if !attached_ok(h) || h.busy {
		return {err = .Invalid}
	}
	st := re.state(h.panel)
	m := ticket.metrics
	m.revision = h.off_rev
	return ad_observe_internal(h, ticket, kind, m, true, false, h.off_surface, re.layout_generation(h.panel), st.generation)
}

// drive_resize records a surface-epoch invalidation for the offscreen
// driver (focus/surface delivery in the window path does this natively).
drive_resize :: proc(h: ^Host) -> re.Error {
	if !attached_ok(h) {
		return .Invalid
	}
	if h.off_surface == max(u64) {
		return .Overflow
	}
	h.off_surface += 1
	return .None
}

// drive_shutdown runs one staged shutdown turn (composer close, then
// ordered unbind). Busy means retry on a later turn.
drive_shutdown :: proc(h: ^Host) -> re.Error {
	if !attached_ok(h) || h.renderer == nil {
		return .Invalid
	}
	return ad_shutdown_internal(h, h.renderer)
}
