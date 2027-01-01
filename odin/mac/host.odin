#+build darwin
package main

// The native Emaki macOS host. One Host owns the editor engine, the scene, the Metal
// view, the text-client session and its synchronizer at stable addresses for the whole
// blocking `window.run`. Only the main thread touches it; GPU completion blocks write only
// to their own atomic frame slot.
//
// Teardown order (host_close, called by Gekko while the renderer and native handles are
// still valid): stop timers, finish frame accounting, detach the text client, destroy the
// session, destroy the Metal view, close the scene. The engine, path and file state are
// destroyed by main after `run` returns.

import cf "../caret_follow"
import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"
import NS "core:sys/darwin/Foundation"
import "../editor"
import "../editor_scene"
import hop "../hop"
import "../metalview"
import "../recovery"
import rh "../recovery_host"
import "../vim"
import vs "../vim_status"
import gm "../../vendor/gekko/gpu"
import ui "../../vendor/gekko/ui"
import ime "../../vendor/gekko/ime"
import window "../../vendor/gekko/window"
import msync "sync"
import hr "hop_route"

WINDOW_WIDTH :: 900.0
WINDOW_HEIGHT :: 640.0
SYNTAX_BUDGET :: 4 * time.Millisecond
TICK_INTERVAL :: 0.02 // seconds, only while frames are pending or smoke runs
MAX_SLOTS :: 4 // strictly more than the view's pending limit (3)
CLOSE_WAIT_NS :: i64(3_000_000_000)
MAX_COORD :: 1.0e7

Mode :: enum u8 {
	Edit,
	Smoke,
}

Up :: enum u8 {
	Scene,
	View,
	Session, // initialized (by msync.start)
	Sync,
	Attached,
	Vim_Status,
	Hop, // the odin/hop controller (borrows the engine, view and renderer)
}
Ups :: bit_set[Up;u8]

SLOT_FREE :: u32(0)
SLOT_ENCODED :: u32(1)
SLOT_OK :: u32(2)
SLOT_ERR :: u32(3)

// What a frame contained, recorded at encode time and kept with its terminal outcome.
Frame_Meta :: struct {
	seq:      u32,
	rev:      u64,
	marked:   bool,
	sel_quad: bool,
	width:    f64,
	height:   f64,
	scroll:   f32,
	shape:    vim.Cursor_Shape, // engine caret shape when encoded
	caret_w:  f64, // shaped Vim caret quad of this frame (0 when none)
	caret_h:  f64,
	// Hop state by value at encode time (zero when idle).
	hop_gen:   u64,
	hop_phase: hop.Phase,
	hop_live:  uint, // remaining labels while Choosing
	hop_used:  uint, // typed label digits
	hop_sel:   [2]uint, // anchor, head
	// Vim status bar emission by value at encode time (zero when absent), so a
	// completed frame can be checked for the runs it actually drew.
	status_present: bool,
	status:         vs.Emit_Stats,
}

// One stable slot per encoded frame. `state` is the only field a completion thread
// touches, and it is the last access (release store).
Frame_Slot :: struct {
	state: u32, // atomic
	tok:   metalview.Frame_Token,
	meta:  Frame_Meta,
	block: ^NS.Block,
	status_ticket: vs.Ticket,
	has_status: bool,
}

Completed :: struct {
	meta: Frame_Meta,
	ok:   bool,
}
COMPLETED_RING :: 32

when EMAKI_SMOKE {
	Smoke_State :: struct {
		using smoke_args: Smoke_Args,
		smoke:  Smoke,
		vsmoke: Vim_Smoke,
		hsmoke: Hop_Smoke,
	}
} else {
	Smoke_State :: struct {}
}

// lifetime: the caller owns h for this read.
smoke_mode :: proc(h: ^Host) -> bool {
	when EMAKI_SMOKE {return h.mode == .Smoke}
	return false
}

Host :: struct {
	follow: cf.Follow,
	ctx:             runtime.Context,
	mode:            Mode,
	allocator:       runtime.Allocator,
	failed:          bool,
	diag:            [256]u8,
	diag_len:        int,
	up:              Ups,
	io_calls:        int, // file and pasteboard operations performed (zero in smoke)
	test_paste: proc(allocator: runtime.Allocator) -> ([]u8, bool),
	recovery: Code_Recovery,
	// document source
	path:            string, // owned, "" for scratch and smoke
	fs:              File_State,
	// owners
	eng:             editor.Engine,
	scene:           ui.Window,
	view:            metalview.View,
	vim_bar:         vs.Presenter,
	sess:            ime.Session,
	sync:            msync.Sync,
	// borrowed from the window session
	win:             ^window.Window,
	native:          window.Native,
	renderer:        ^gm.Renderer,
	id:              ui.ID,
	leaked:          bool, // a GPU completion never arrived; the host memory must not be freed
	// geometry
	metrics:         window.Metrics,
	have_metrics:    bool,
	geometry_valid: bool,
	geometry_present: bool,
	geometry_metrics: window.Metrics,
	active:          bool,
	focus_requested: bool,
	// commands
	in_command:      bool,
	dirty:           bool,
	dirty_rev:       u64,
	dirty_valid:     bool,
	status:          [96]u8,
	status_len:      int,
	title:           [320]u8,
	title_len:       int,
	// Vim (opt-in). `in_key` guards one whole keyDown: delivery, separately from
	// in_command, sync.in_native, sync.in_hook and the Gekko busy counter.
	in_key:          bool,
	quit_pending:    bool, // retry a close after the key delivery settles
	key_open:        bool, // this in_key is the text route's and ends when the delivery settles
	blur_deferred:   bool,
	focus_deferred:  bool, // window deactivation reported inside a delivery: cleanup runs after it
	mark_held: bool,
	vim_seg:         [VIM_SEG_MAX]u8,
	vim_seg_len:     int,
	vim_blocked:     int, // text callbacks and text selectors refused by the permission gate
	// Hop (hop_host.odin). `hop_in` marks a Hop-owned delivery; `hop_own` is the physical key
	// whose first press Hop consumed (its auto-repeats are swallowed until a fresh press).
	hop:             hop.Controller,
	hop_view:        hr.View,
	hop_gen:         u64, // advances with every visible Hop presentation change
	hop_seg:         [HOP_SEG_MAX]u8,
	hop_seg_len:     int,
	hop_in:          bool,
	hop_own:         hr.Own,
	hop_stats:       Hop_Stats,
	// frames
	slots:           [MAX_SLOTS]Frame_Slot,
	pending_frames:  int,
	deferred_damage: bool,
	refinement_waiting: bool,
	frames_encoded:  int,
	frames_ok:       int,
	frame_errors:    int,
	damage_requests: int, // every request_damage call, windowless fixtures included
	last_seq:        u32,
	completed:       [COMPLETED_RING]Completed,
	completed_n:     int,
	// service timer
	timer:           window.Service_Timer, // the Host must not move until it is released
	using smoke_state: Smoke_State,
}

// ---- diagnostics and failure -------------------------------------------------------

diag :: proc(h: ^Host, format: string, args: ..any) {
	msg := fmt.tprintf(format, ..args)
	n := min(len(msg), len(h.diag))
	copy(h.diag[:n], msg[:n])
	h.diag_len = n
	fmt.eprintfln("emaki: %s", msg)
}

// Latches a host failure and asks for an orderly failed close.
fail :: proc(h: ^Host, format: string, args: ..any) {
	if !h.failed {
		msg := fmt.tprintf(format, ..args)
		diag(h, "%s", msg)
	}
	h.failed = true
	if h.win != nil {
		window.request_close(h.win)
	}
}

set_status :: proc(h: ^Host, msg: string) {
	n := min(len(msg), len(h.status))
	copy(h.status[:n], msg[:n])
	h.status_len = n
	update_title(h)
}

ns_string :: proc(s: string) -> ^NS.String {
	return NS.String.alloc()->initWithBytes(raw_data(s), NS.UInteger(len(s)), NS.UTF8StringEncoding)
}

ns_release :: proc(o: rawptr) {
	if o != nil {
		(^NS.Object)(o)->release()
	}
}

basename :: proc(path: string) -> string {
	i := strings.last_index_byte(path, '/')
	if i < 0 {
		return path
	}
	return path[i + 1:]
}

// Window title: name, dirty marker, last status. Written only when it changes.
update_title :: proc(h: ^Host) {
	if h.native.window == nil || .Attached not_in h.up {
		return
	}
	NS.scoped_autoreleasepool()
	title := compose_title(h)
	if string(h.title[:h.title_len]) == title {
		return
	}
	copy(h.title[:len(title)], title)
	h.title_len = len(title)
	window.set_title(h.native, title)
}

// The window title for the current host state, in the temp allocator.
compose_title :: proc(h: ^Host) -> string {
	name := "scratch"
	if smoke_mode(h) {
		name = "smoke"
	} else if h.path != "" {
		name = basename(h.path)
	}
	// The Hop prompt is a dedicated leading segment. Everything after the file name (dirty
	// marker, modal segment, host feedback) is built first so the name alone absorbs a long
	// title: space is reserved before any truncation, and no scalar is ever split.
	head := strings.builder_make(context.temp_allocator)
	strings.write_string(&head, "Emaki — ")
	if h.hop_seg_len > 0 {
		strings.write_string(&head, string(h.hop_seg[:h.hop_seg_len]))
		strings.write_string(&head, " — ")
	}
	tail := strings.builder_make(context.temp_allocator)
	if h.dirty {
		strings.write_string(&tail, " •")
	}
	if h.vim_seg_len > 0 {
		// The modal segment precedes the transient host status, so a long prompt or error
		// is never pushed off the end of the title.
		strings.write_string(&tail, " — ")
		strings.write_string(&tail, string(h.vim_seg[:h.vim_seg_len]))
		strings.write_string(&tail, " —")
		if h.status_len > 0 {
			strings.write_string(&tail, " ")
			strings.write_string(&tail, string(h.status[:h.status_len]))
		}
	} else if h.status_len > 0 {
		strings.write_string(&tail, " — ")
		strings.write_string(&tail, string(h.status[:h.status_len]))
	}
	room := max(len(h.title) - len(strings.to_string(head)) - len(strings.to_string(tail)), 0)
	if len(name) > room {
		name = name[:msync.align_down(name, room, 0)]
	}
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, strings.to_string(head))
	strings.write_string(&sb, name)
	strings.write_string(&sb, strings.to_string(tail))
	title := strings.to_string(sb)
	if len(title) > len(h.title) {
		// Back up to the start of any scalar straddling the limit, so no lead byte is left.
		title = title[:msync.align_down(title, len(h.title), 0)]
	}
	return title
}

// Dirty is byte inequality with the clean baseline, recomputed per edit and per save,
// never during draw.
refresh_dirty :: proc(h: ^Host) {
	rev := editor.engine_revision(&h.eng)
	if h.dirty_valid && h.dirty_rev == rev {
		return
	}
	h.dirty = editor.engine_is_dirty(&h.eng)
	h.dirty_rev = rev
	h.dirty_valid = true
	update_title(h)
}

mark_clean_cache :: proc(h: ^Host) {
	h.dirty = false
	h.dirty_rev = editor.engine_revision(&h.eng)
	h.dirty_valid = true
	update_title(h)
}

// ---- damage ---------------------------------------------------------------------------

pending_limit :: proc(h: ^Host) -> int {
	return h.view.limits.max_pending
}

retain_damage :: proc(h: ^Host) -> bool {
	h.deferred_damage = true
	if !timer_start(h) {
		fail(h, "cannot schedule a redraw after GPU backpressure")
		return false
	}
	return true
}

// Coalesced redraw request. At capacity the damage is retained and the service timer
// retries when a completion frees a slot. Never an idle redraw loop.
request_damage :: proc(h: ^Host) {
	if !h.failed { h.damage_requests += 1 }
	if h.win == nil || h.failed {
		return
	}
	if h.pending_frames >= pending_limit(h) {
		retain_damage(h)
		return
	}
	window.request_display(h.win)
}

// Called by the synchronizer after a native text transaction.
host_sync_notify :: proc(owner: rawptr, ev: msync.Event) {
	h := (^Host)(owner)
	hop_cancel(h) // an edit or a composition change invalidates every label
	if ev == .Edited {
		metalview.cancel_capture(&h.view)
		reveal_after_edit(h) // reveal after raw edits
		refresh_dirty(h)
	}
	request_damage(h)
}

// ---- window hooks ----------------------------------------------------------------------

host_init :: proc(w: ^window.Window, user: rawptr, native: window.Native, renderer: ^gm.Renderer) -> bool {
	h := (^Host)(user)
	h.ctx = context
	h.win = w
	h.native = native
	h.renderer = renderer
	NS.scoped_autoreleasepool()

	ui.window_init(&h.scene, h.allocator)
	h.up += {.Scene}
	id, idok := ui.window_allocate_id(&h.scene)
	if !idok {
		fail(h, "cannot allocate a scene id")
		return false
	}
	h.id = id
	if verr := metalview.init(&h.view, &h.eng, &h.scene, id, renderer, metalview.style_default(), "", {}, h.allocator);
	   verr != .None {
		fail(h, "metalview init failed: %v %s", verr, metalview.view_detail(&h.view))
		return false
	}
	h.up += {.View}
	// Language comes from the opened path (empty for scratch and smoke: plaintext, no
	// lexer, no syntax work). Never parsed again in draw.
	if serr := metalview.syntax_bind(&h.view, h.path); serr != .None {
		fail(h, "syntax binding failed: %v", serr)
		return false
	}

	if !hop_init(h) {
		return false
	}
	msync.init(&h.sync, &h.eng, &h.sess, h, host_sync_notify, h.allocator, true)
	h.up += {.Sync}
	if serr := host_start_text(h); serr != .None {
		fail(h, "text session init failed: %v", serr)
		return false
	}
	h.up += {.Session}
	view := rawptr(native.view)
	if aerr := ime.attach(view, &h.sess); aerr != .None {
		fail(h, "text client attach failed: %v", aerr)
		return false
	}
	h.up += {.Attached}
	if !window.focus_content(native) {
		fail(h, "the view refused first responder status")
		return false
	}
	metalview.activate(&h.view)
	h.active = true
	vim_refresh_status(h)
	when EMAKI_SMOKE {
		if smoke_mode(h) {
			smoke_begin(h) // starts before the first display so a missing first frame fails
			if !timer_start(h) {
				fail(h, "cannot start the smoke timer")
				return false
			}
		}
	}
	refresh_dirty(h)
	if !rh.guard_start(&h.recovery.guard, code_recovery_tick, h) {
		message, _ := rh.note(&h.recovery.guard)
		set_status(h, message)
	}
	return true
}

host_close :: proc(w: ^window.Window, user: rawptr, native: window.Native, reason: window.Reason) {
	h := (^Host)(user)
	NS.scoped_autoreleasepool()
	if !finish_mark(h) && !h.sync.dead {_, _ = msync.native_cancel(&h.sync)}
	recovery.record_destroy(&h.recovery.pending)
	rh.end(&h.recovery.guard)
	window.timer_invalidate(&h.timer)
	rh.guard_stop(&h.recovery.guard)
	h.follow = {}
	if hop_ready(h) {
		hr.cancel(&h.hop) // quiet: no title or damage work while closing
	}
	drain_for_close(h)
	if .Attached in h.up {
		if derr := ime.detach(rawptr(native.view)); derr != .None {
			diag(h, "text client detach refused: %v", derr)
			h.failed = true
		}
		h.up -= {.Attached}
		h.hop_own = {} // the consumed-key guard never outlives the attachment
	}
	if .Session in h.up {
		if serr := ime.session_destroy(&h.sess); serr != .None {
			diag(h, "session destroy refused: %v", serr)
			h.failed = true
		}
		h.up -= {.Session}
	}
	if .Sync in h.up {
		msync.destroy(&h.sync)
		h.up -= {.Sync}
	}
	release_render(h)
	_ = window.timer_release(&h.timer) // refused from the tick: host_destroy releases it
}

// Destroys the controller, then the view and the scene, once and in that order. A GPU
// completion that never arrived (`leaked`) pins all three: the outstanding work still
// references them, so nothing they own is destroyed and no completion is manufactured.
release_render :: proc(h: ^Host) {
	hop_destroy(h) // once, before the view, scene, renderer or engine disappear
	if h.leaked {
		return
	}
	if .Vim_Status in h.up {
		if err := vs.destroy(&h.vim_bar); err != .None {
			diag(h, "status teardown failed: %v", err)
			h.failed = true
			h.leaked = true
			return
		}
		h.up -= {.Vim_Status}
	}
	if .View in h.up {
		metalview.destroy(&h.view)
		h.up -= {.View}
	}
	if .Scene in h.up {
		ui.window_close(&h.scene)
		h.up -= {.Scene}
	}
}

host_resize :: proc(w: ^window.Window, user: rawptr, m: window.Metrics) {
	h := (^Host)(user)
	when EMAKI_SMOKE {
		if h.smoke_hop && h.have_metrics && m.revision != h.metrics.revision {
			hop_smoke_resize(h)
		}
	}
	hop_cancel(h) // resize, zero size and scale changes make every label stale
	h.metrics = m
	h.have_metrics = true
	if .View in h.up {
		p, _, err := host_params(h, m)
		if err == .Suspended { h.geometry_valid = false; _ = metalview.prepare(&h.view, p) }
	}
	request_damage(h) // composition is preserved across a resize
}

host_focus :: proc(w: ^window.Window, user: rawptr, active: bool) {
	h := (^Host)(user)
	if h.failed || .View not_in h.up {
		return
	}
	h.active = active
	h.mark_held = !active && w != nil && !w.native_state.focus.key && msync.composing(&h.sync)
	if !active {
		hop_cancel(h)
		h.hop_own.valid = false
	}
	if active {
		metalview.activate(&h.view)
		if h.view.committed {
			request_scene_focus(h)
		}
	} else {
		if h.in_key {
			// Synchronous deactivation inside a Vim delivery: the delivery unwinds first.
			h.focus_deferred = true
			h.blur_deferred = true
		} else {
			focus_lost(h)
		}
	}
	request_damage(h)
}

// Window deactivation cleanup. The blur finishes a live composition exactly once (through
// vim_end_mark, with Gekko reporting the end to the input method) before
// the view is deactivated and the controller's transient state is cleared.
focus_lost :: proc(h: ^Host) {
	if h.failed || .View not_in h.up {
		return
	}
	hop_cancel(h)
	if !h.mark_held && !vim_end_mark(h) {h.mark_held = true}
	metalview.deactivate(&h.view)
	vim_blur(h)
}

request_scene_focus :: proc(h: ^Host) {
	fx := ui.request_focus(&h.scene, h.id)
	editor_scene.adapter_deliver(&h.view.adapter, &h.eng, committed_shaper(h), &h.scene, fx)
}

finite64 :: proc(v: f64) -> bool {
	return v == v && v - v == 0 // not NaN, not infinite
}

host_pointer :: proc(w: ^window.Window, user: rawptr, e: window.Pointer) {
	h := (^Host)(user)
	if h.failed || .View not_in h.up {
		return
	}
	switch e.kind {
	case .Down, .Drag, .Up:
	case .Enter, .Leave, .Move:
		return
	}
	if !finite64(e.x) || !finite64(e.y) || abs(e.x) > MAX_COORD || abs(e.y) > MAX_COORD {
		diag(h, "pointer coordinates rejected")
		return
	}
	fx, xok := window.narrow(e.x)
	fy, yok := window.narrow(e.y)
	if !xok || !yok {
		diag(h, "pointer coordinates overflow")
		return
	}
	when EMAKI_SMOKE {
		if smoke_mode(h) {
			if window.synthetic_event(w) == nil {return}
			h.smoke.pointer_events += 1
		}
	}
	p := ui.Point{fx, fy}
	if e.kind == .Down && !vim_end_mark(h) {return}
	hop_cancel(h) // an accepted press, drag or release cancels before the original action, once
	// Picks must see geometry for the current metrics (a resize publishes no prepare).
	if !ensure_ready(h) {
		return
	}
	_, layout, lerr := host_params(h, h.metrics)
	if lerr == .None && status_bar_hit(layout, e.x, e.y) {
		if e.kind == .Drag || e.kind == .Up { metalview.cancel_capture(&h.view) }
		return
	}
	focused_before := h.view.adapter.focused
	res: metalview.Input_Result
	err: metalview.Error
	switch e.kind {
	case .Down:
		res, err = metalview.pointer_down(&h.view, p, .Shift in e.modifiers)
	case .Drag:
		res, err = metalview.pointer_move(&h.view, p)
	case .Up:
		res, err = metalview.pointer_up(&h.view, p)
	case .Enter, .Leave, .Move:
		return
	}
	if err != .None {
		diag(h, "pointer input rejected: %v", err)
		return
	}
	if focused_before && !h.view.adapter.focused {
		vim_blur(h) // scene focus loss (gutter click) is a blur too; finishes a mark once
	}
	if res.selection_changed || res.revision_changed || res.handled {
		if !after_engine_change(h, false) {
			return
		}
	} else if h.view.adapter.focused != focused_before {
		request_damage(h) // a gutter click blurs the editor without touching the engine
	}
}

host_scroll :: proc(w: ^window.Window, user: rawptr, e: window.Scroll) {
	h := (^Host)(user)
	if h.failed || .View not_in h.up {
		return
	}
	when EMAKI_SMOKE {
		if smoke_mode(h) && !h.smoke.injecting {
			if window.synthetic_event(w) == nil {return}
			h.smoke.seen = Scroll_Seen{e.dx, e.dy, e.precise, true}
		}
	}
	if !finite64(e.x) || !finite64(e.y) || !finite64(e.dy) || abs(e.x) > MAX_COORD || abs(e.y) > MAX_COORD {
		return
	}
	fx, xok := window.narrow(e.x)
	fy, yok := window.narrow(e.y)
	fdy, dok := window.narrow(e.dy)
	if !xok || !yok || !dok {
		return
	}
	hop_cancel(h) // every accepted wheel delivery, even one that clamps
	if !ensure_ready(h) {
		return
	}
	_, layout, lerr := host_params(h, h.metrics)
	if lerr == .None && status_bar_hit(layout, e.x, e.y) { return }
	before := editor.engine_scroll_top(&h.eng)
	hit := metalview.wheel(&h.view, ui.Point{fx, fy}, fdy, .Points if e.precise else .Lines)
	if hit && editor.engine_scroll_top(&h.eng) != before {
		request_damage(h)
	}
}

// ---- service timer (frame draining, retained damage, smoke phases) ---------------------

service_tick :: proc(timer: ^window.Service_Timer, user: rawptr) {
	h := (^Host)(user)
	context = h.ctx
	host_tick(h)
}

host_tick :: proc(h: ^Host) {
	if h.win == nil {
		return
	}
	drain_slots(h)
	when EMAKI_SMOKE {
		if smoke_mode(h) {
			smoke_tick(h)
		}
	}
	if !smoke_mode(h) && !h.failed && .Attached in h.up {
		_ = cf.moved(&h.follow, rawptr(h.native.view))
	}
	if h.refinement_waiting && !h.failed {
		pending, err := metalview.refine(&h.view, SYNTAX_BUDGET)
		h.refinement_waiting = pending
		if err != .None {
			fail(h, "cannot refine syntax highlighting")
		} else if !pending && metalview.refinement_pending(&h.view) {
			h.deferred_damage = true
		}
	}
	if h.deferred_damage && h.pending_frames < pending_limit(h) {
		h.deferred_damage = false
		request_damage(h)
	}
	if !smoke_mode(h) && h.pending_frames == 0 && !h.deferred_damage && !h.follow.valid && !h.refinement_waiting {
		window.timer_invalidate(&h.timer) // safe inside the tick; released later outside it
	}
}

timer_start :: proc(h: ^Host) -> bool {
	if window.timer_active(&h.timer) {return true}
	// Releases an invalidated timer; its own tick refuses and keeps it owned.
	if window.timer_release(&h.timer) != .None {return false}
	return window.timer_start(&h.timer, TICK_INTERVAL, service_tick, h) == .None
}

// Bounded wait used only at close and at capacity, never per paint.
sleep_short :: proc() {
	time.sleep(500 * time.Microsecond)
}

now_ns :: proc() -> i64 {
	return i64(time.tick_now()._nsec)
}
