#+build darwin
package rich_editor

// The production Gekko window adapter. The client supplies the viewport (bounds, clip, focus)
// and the media provider; the adapter routes Gekko's text client and owns the text painter, the
// rich painter, the completion slots and the service timer. See design.md "Geometry,
// invalidation and frame ownership".
//
// Gekko alone presents, commits and releases window frames. The adapter borrows the command
// buffer, the render pass and the color attachment, reserves a completion slot before any
// work, and reconciles encoded against submitted outside draw.

import cf "../caret_follow"
import retry_gate "../draw_gate"
import "base:intrinsics"
import "core:fmt"
import "core:time"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import pb "../../vendor/gekko/pasteboard"
import ime "../../vendor/gekko/ime"
import gm "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import window "../../vendor/gekko/window"
import rl "../rich_layout"
import rp "../rich_paint"
import sp "../silent_policy"

Client :: struct {
	user:     rawptr,
	viewport: proc(user: rawptr, metrics: window.Metrics, active: bool) -> Viewport,
	notify:   proc(user: rawptr, result: Result),
	media:    rp.Media_Provider,
	driver:   Unattended_Driver, // opt-in synthetic delivery for an unattended run; zero disables
}

SLOT_FREE :: u32(0)
SLOT_PENDING :: u32(1)
SLOT_OK :: u32(2)
SLOT_ERR :: u32(3)

TICK_INTERVAL :: 0.02
CLOSE_WAIT_NS :: i64(3_000_000_000)

@(private)
Host_Slot :: struct {
	using data: Slot_Data,
	pending:   ^gm.Command, // borrowed command identity, claimed once by the matching callback
	state:     u32, // atomic; written last by the completion block
}

// The painter obligation of a slot, settled by the owner thread. nil is Empty: nothing is
// owed. An Open_Frame is pinned and not yet submitted; a Submitted_Token waits for the
// completion. It is separate from the atomic command identity the callback claims.
@(private)
Obligation :: union {
	rp.Frame_Handle, // open frame
	rp.Token, // submitted token
}

// Owner-only fields can be reset together without a non-atomic write to
// the fields observed by the Metal callback.
@(private)
Slot_Data :: struct {
	ticket:    Layer_Ticket,
	block:     ^NS.Block,
	owed:      Obligation,
	gen:       u64,
	inc:       u64,
	epoch:     u32, // session epoch captured before encoding
	seq:       u32, // Gekko submission sequence of this attempt
	chrome:    bool, // the chrome encoded into this attempt and is owed `retired`
}

@(private)
Up_Item :: enum u8 {
	Chrome,
	Layer,
	Text_Painter,
	Painter,
	Bridge, // bridge_init succeeded: its queue and session need bridge_destroy
	Session, // the session is attached to the view: detach before destroying it
}

@(private)
Host :: struct {
	follow: cf.Follow,
	gate: retry_gate.Gate,
	refused_text: retry_gate.Text,
	reading: ^Reading_Run, // lifetime: owned by run_reader_with until safe return
	layer: Window_Layer,
	chrome: Window_Chrome,
	quiesced: bool,
	frame_debt: rp.Frame_Handle,
	token_debt: rp.Token,
	offscreen: bool,
	parked: bool,
	ctx:          runtime.Context,
	allocator:    runtime.Allocator,
	panel:        ^Panel,
	client:       Client,
	read_key:     Reading_Handler,
	bridge:       Bridge,
	win:          ^window.Window,
	native:       window.Native,
	renderer:     ^gm.Renderer,
	tp:           gtext.Painter,
	painter:      rp.Painter,
	up:           bit_set[Up_Item],
	metrics:      window.Metrics,
	have_metrics: bool,
	active:       bool,
	frames:       Frames,
	slots:        [SLOT_COUNT]Host_Slot,
	timer:        window.Service_Timer, // the Host must not move until it is released
	busy:         bool,
	held_mark:    bool,
	in_handler:   bool, // a Reading_Handler invocation is on the stack (see invoke_reading_key)
	failed:       bool,
	leaked:       bool,
	err:          Error,
	nested:       int,
	unattended:   bool, // Gekko unattended_service delivery; no timers, no focus
	life:         sp.Life, // driver admission and delivery lifecycle (value-only policy)
	session:      ^Reading_Session, // borrowed run-owned finite session, nil for ordinary runs
	configure_err: Error, // last configure outcome seen by resample
	// Text route state: a detach requested inside a callback, a text message admitted but
	// not yet delivered, and the cause of a refusal that Gekko records as Rejected.
	detach_pending: bool,
	awaiting_text:  bool,
	refusal:        ime.Error,
}

// ---------------------------------------------------------------------------
// run_window

// run_window blocks on the main thread until the window closes. The Panel, allocator and
// client contexts must outlive the call. The Host is heap allocated once and never moves.
run_window :: proc(p: ^Panel, config: window.Config, client: Client, read_key: Reading_Handler = nil) -> (window.Result, Error) {
	return run_window_impl(p, config, client, read_key, nil)
}

// Shared implementation for ordinary and finite runs. A non-nil session is
// run-owned storage borrowed through return; the Host reference is cleared
// before return even on quarantine. Quarantined finite storage keeps the
// panel pinned and is never freed.
@(private)
run_window_impl :: proc(p: ^Panel, config: window.Config, client: Client, read_key: Reading_Handler, sess: ^Reading_Session, layer := Window_Layer{}, quarantine: ^bool = nil, chrome := Window_Chrome{}, run: ^Reading_Run = nil) -> (window.Result, Error) {
	if p == nil || !p.ready || client.viewport == nil {
		return window.Result{failure = .Bad_Config}, .Invalid
	}
	// Conflicting flags are rejected before any native setup: no init, no delivery, no
	// quarantine, and the caller's configuration is never rewritten.
	if !sp.admitted(host_admission(config, client, read_key, sess)) {
		return window.Result{failure = .Bad_Config}, .Invalid
	}
	if p.busy != 0 || p.adapters != 0 {
		return window.Result{failure = .Bad_Config}, .Busy // one adapter at a time, never inside a callback
	}
	h, aerr := new(Host, p.allocator)
	if aerr != nil {
		if sess != nil {
			sess.host_err = .Allocation
			sess.drained_final = true
		}
		return window.Result{failure = .Bad_Config}, .Allocation
	}
	// Pin the panel for the whole run: destroy refuses while the adapter or any of its client
	// callbacks (viewport, notify, media) can still touch it.
	p.adapters += 1
	p.reading = read_key != nil
	h.ctx = context
	h.allocator = p.allocator
	h.panel = p
	h.client = client
	h.layer = layer
	h.chrome = chrome
	h.frames.single = layer.open != nil || chrome.open != nil
	h.offscreen = config.backend != nil && (layer.open != nil || run != nil)
	h.read_key = read_key
	h.session = sess
	h.unattended = config.unattended

	cfg := config
	cfg.key_mode = .Text_Client
	cfg.installer = install_class
	hooks := window.Hooks {
		init    = host_init,
		resize  = host_resize,
		pointer = host_pointer,
		button = host_button, pinch = host_pinch,
		scroll  = host_scroll,
		focus   = host_focus,
		draw    = host_draw,
		quiesce = host_quiesce,
		close   = host_close,
	}
	if read_key == nil && run == nil {
		hooks.disposition = host_disposition
		if !cfg.unattended {hooks.close_request = host_close_request}
	}
	if cfg.unattended {
		hooks.unattended_service = host_unattended_service
	}
	if read_key != nil {
		cfg.key_mode = .Normal
		cfg.installer = nil
		hooks.key = host_read_key
		hooks.pointer = nil
	}
	if run != nil {
		h.reading, run.entered = run, true
		reading_hooks(&hooks)
	}
	result := window.run(cfg, hooks, h)
	// Outside every tick now. A timer still held would borrow the Host, so it pins it.
	// An empty owner is not asked: Gekko refuses that too off the main thread.
	if h.timer != {} && window.timer_release(&h.timer) != .None {
		h.leaked = true
	}
	err := h.err
	if !window.result_ok(result) && err == .None {
		err = .GPU
	}
	if h.failed && err == .None {
		err = .Native
	}
	// Snapshot terminal evidence into run-owned session storage, then clear
	// the Host borrow before any return path (including quarantine).
	if h.up != {} {
		h.leaked = true
	}
	if sess != nil {
		sess.host_err = h.err
		sess.host_failed = h.failed
		sess.leaked = h.leaked
		sess.up_remaining = h.up != {}
		sess.drained_final = frames_drained(&h.frames)
		sess.gpu_failed_final = result.gpu.failed
		h.session = nil
	}
	if h.leaked {
		if quarantine != nil {quarantine^ = true}
		// A completion that never arrived still points into the host. Keep both
		// the host and its panel pin alive for every quarantined window.
		p.reading = false
		if sess != nil {
			sess.quarantined = true
			return result, .GPU
		}
		return result, .GPU
	}
	p.reading = false
	p.adapters -= 1
	free(h, p.allocator) // the adapter pin guarantees no callback ran after window.run returned
	return result, err
}

@(private)
fail :: proc(h: ^Host, e: Error) {
	if h.err == .None {
		h.err = e
	}
	h.failed = true
	if h.win != nil {
		window.request_close(h.win)
	}
}

// host_unbind detaches the text client and destroys the bridge. A detach refused inside a
// callback or query is finished by `settled`; until then the client is closed. A composition
// that is still open is discarded in the input method once nothing is bound.
@(private)
host_unbind :: proc(h: ^Host) -> bool {
	h.follow = {}
	if .Session in h.up {
		view := h.bridge.session.view // host_close clears h.native
		if ime.detach(view) != .None {
			h.detach_pending = true
			return false
		}
		h.up -= {.Session}
	}
	if .Bridge in h.up && bridge_destroy(&h.bridge) == .None {
		h.up -= {.Bridge}
	}
	h.detach_pending = false
	return true
}

// ---------------------------------------------------------------------------
// Results and viewport sampling

@(private)
bridge_notify :: proc(user: rawptr, r: Result) {
	h := (^Host)(user)
	if h.client.notify != nil {
		h.client.notify(h.client.user, r)
	}
}

// Everything that follows a dispatch or configure: input context, native session, display and
// client notification, after consistency is restored.
@(private)
fail_on :: proc(h: ^Host, e: Error) {
	switch e {
	case .Native, .Overflow, .Allocation:
		fail(h, e)
	case .None, .Invalid, .Closed, .Busy, .Clipboard, .Command, .Layout, .Stale, .Paint, .GPU:
	}
}

// Interactive windows can keep their last committed frame during a refusal.
@(private)
contained :: proc(h: ^Host) -> bool {
	return h.session == nil && h.reading == nil && h.layer.open == nil && !h.unattended
}

@(private)
refusal_now :: proc() -> u64 {
	return u64(time.tick_now()._nsec) / u64(time.Millisecond)
}

@(private)
viewport_refused :: proc(err: Error) -> bool {
	return err == .Native || err == .Allocation
}

@(private)
refuse_note :: proc(h: ^Host, stage: string, err: Error) {
	first := !h.gate.refused
	retry_gate.refuse(&h.gate, refusal_now())
	buffer: [retry_gate.TEXT_MAX]u8
	message := fmt.bprintf(buffer[:], "%s %v", stage, err)
	if retry_gate.text_set(&h.refused_text, message) || first {
		fmt.eprintfln("rich editor cannot draw: %s", message)
	}
}

@(private)
refuse_frame :: proc(h: ^Host, w: ^window.Window, stage: string, err: Error) -> bool {
	refuse_note(h, stage, err)
	return window.defer_frame(w)
}

@(private)
defer_wait :: proc(h: ^Host, w: ^window.Window) -> bool {
	if contained(h) {retry_gate.postpone(&h.gate, refusal_now())}
	return window.defer_frame(w)
}

@(private)
display_due :: proc(h: ^Host, fresh, demand: bool) -> bool {
	if contained(h) && !demand && h.gate.refused {return false}
	return display_wake(&h.frames, h.panel.vp_valid, h.panel.dirty, fresh)
}

// after_native finishes a native transaction. end_native already restored consistency,
// resynchronized the session, invalidated the input context and notified the client exactly
// once, so only failure handling and the display request remain.
@(private)
after_native :: proc(h: ^Host, r: Result) {
	defer timer_ensure(h)
	if !(r.err == .Allocation && h.panel.comp.active) {fail_on(h, r.err)}
	if h.win != nil && display_due(h, r.redraw, r.changed || r.selection_changed || r.input_changed) {
		window.request_display(h.win)
	}
	free_all(context.temp_allocator)
}

@(private)
settle :: proc(h: ^Host, r: Result, fatal := true) {
	defer timer_ensure(h)
	if fatal && !(r.err == .Allocation && h.panel.comp.active) {fail_on(h, r.err)}
	if r.changed || r.selection_changed || r.input_changed {
		if .Session in h.up && !h.bridge.in_delivery {
			if bridge_sync(&h.bridge) != .None {
				fail(h, .Native)
			}
		}
	}
	if h.win != nil && display_due(h, r.redraw, r.changed || r.selection_changed || r.input_changed) {
		window.request_display(h.win)
	}
	if h.client.notify != nil {
		h.client.notify(h.client.user, r)
	}
	free_all(context.temp_allocator)
}

// resample asks the client for the current viewport and focus grant.
@(private)
resample :: proc(h: ^Host) {
	if !h.have_metrics || h.panel.busy != 0 {
		return
	}
	vp := h.client.viewport(h.client.user, h.metrics, h.active)
	vp.focused = h.held_mark && h.panel.comp.active || (h.read_key == nil && vp.focused && h.active)
	r := configure(h.panel, vp, h.panel.style)
	h.configure_err = r.err
	if h.session != nil && r.err != .None && !h.failed {
		// Finite runs fail on configuration errors even where the ordinary
		// path's fail_on is selective.
		session_latch_at(h.session, .Host, "resample_host")
		fail(h, r.err)
	}
	// An unchanged viewport is silent: resampling before a key equivalent that the panel then
	// declines must not notify the client.
	if r.err != .None || r.changed || r.selection_changed || r.input_changed || r.redraw {
		refused := contained(h) && viewport_refused(r.err)
		if refused {refuse_note(h, "viewport", r.err)}
		settle(h, r, !refused)
	}
}

// ---------------------------------------------------------------------------
// Hooks

host_init :: proc(w: ^window.Window, user: rawptr, native: window.Native, renderer: ^gm.Renderer) -> bool {
	h := (^Host)(user)
	h.ctx = context
	h.win = w
	h.native = native
	h.renderer = renderer
	NS.scoped_autoreleasepool()
	if e := gtext.painter_init(&h.tp, renderer); e != .None {
		h.err = .GPU
		h.failed = true
		return false
	}
	h.up += {.Text_Painter}
	if e := rp.painter_init(&h.painter, renderer, &h.tp, h.allocator); e != .None {
		h.err = .GPU
		h.failed = true
		return false
	}
	h.up += {.Painter}
	if h.layer.open != nil {
		h.up += {.Layer}
		if e := h.layer.open(h.layer.user,h.panel,renderer); e != .None {
			h.err,h.failed = e,true
			return false
		}
		if h.offscreen && native.window == nil && native.view == nil {
			return host_bind(h,{},{},nil)
		}
		h.offscreen = false
	}
	if h.read_key == nil && !host_bind(h, Screen{user = h, to_screen = screen_of_window, from_screen = window_of_screen}, production_clipboard(h), rawptr(native.view)) {
		return false
	}
	if h.chrome.open != nil {
		h.up += {.Chrome} // close runs even after a partial open
		if !h.chrome.open(h.chrome.user, h.panel, w, renderer) {
			h.err, h.failed = .GPU, true
			return false
		}
	}
	if !(h.reading != nil && h.offscreen && native.window == nil) && !window.focus_content(native) {
		h.err = .Native
		h.failed = true
		return false
	}
	if h.session != nil || h.layer.pending != nil {
		timer_ensure(h) // arm the service timer before the first draw
	}
	return true
}

// host_bind creates the bridge, connects its callbacks to the host and attaches its session to
// the view. host_init uses it with the production screen conversion and pasteboard; the
// offline tests inject their own screen and clipboard and run exactly this wiring. A failure
// records the cause and leaves `up` describing precisely what host_close must undo.
@(private)
host_bind :: proc(h: ^Host, screen: Screen, clip: Clipboard, view: rawptr) -> bool {
	if e := bridge_init(&h.bridge, h.panel, screen, h.allocator); e != .None {
		h.err = .Native
		h.failed = true
		return false
	}
	h.up += {.Bridge}
	h.bridge.clipboard = clip
	h.bridge.user = h
	h.bridge.notify = bridge_notify
	if ime.session_set_route(&h.bridge.session, route) != .None {
		h.err = .Native
		h.failed = true
		return false
	}
	if h.offscreen && view == nil {return true}
	if ime.attach(view, &h.bridge.session) != .None {
		h.err = .Native
		h.failed = true
		return false
	}
	h.up += {.Session}
	return true
}

host_resize :: proc(w: ^window.Window, user: rawptr, metrics: window.Metrics) {
	h := (^Host)(user)
	defer timer_ensure(h)
	if h.failed {
		return
	}
	h.metrics = metrics
	h.have_metrics = true
	if h.session != nil {
		if h.in_handler && !h.session.state.closed && !h.session.frozen {
			// A resize delivered reentrantly from inside the reading
			// handler interrupts the finite session and suppresses
			// nested panel work (design: "inside a handler").
			session_latch_at(h.session, .Interrupted, "resize_handler")
			fail(h, .Closed)
			return
		}
		if h.busy {
			// Draw/service context (not the handler): new geometry
			// invalidates the epoch now, but resampling is deferred to
			// the owning draw/service path, which re-reads h.metrics.
			session_invalidate(&h.session.state)
			return
		}
		// New published geometry invalidates the epoch even at equal generation.
		session_invalidate(&h.session.state)
	}
	if h.reading != nil && h.in_handler {return}
	resample(h)
	if !h.failed && display_due(h, true, true) {
		window.request_display(w)
	}
}

when TRACE_READING {
	// Snapshot the first loss at delivery. After teardown the window
	// no longer exists and AppKit activation may have changed.
	@(private)
	trace_focus_loss :: proc(s: ^Reading_Session, w: ^window.Window) {
		if w == nil || s == nil || !s.seen_active || s.frozen || s.state.closed ||
		   s.trace.lost_focus {return}
		cls := intrinsics.objc_find_class("NSApplication")
		app := intrinsics.objc_send(^NS.Object, (^NS.Object)(rawptr(cls)), "sharedApplication")
		s.trace.lost_focus = true
		s.trace.lost = w.native_state.focus
		s.trace.app_active = intrinsics.objc_send(bool, app, "isActive")
	}
}

host_focus :: proc(w: ^window.Window, user: rawptr, active: bool) {
	h := (^Host)(user)
	if h.failed {
		return
	}
	when TRACE_READING {
		if !active {trace_focus_loss(h.session, w)}
	}
	if h.unattended && h.session != nil && active {
		// An unattended run never acquires focus. Any acquisition, even a
		// transient one followed by loss, is a latched safety violation.
		h.session.ever_focus = true
		if !h.session.state.closed && !h.session.frozen {
			h.session.inert_violated = true
			session_latch_at(h.session, .Interrupted, "focus_acquired")
			fail(h, .Closed)
		}
		return
	}
	h.active = active
	h.held_mark = !active && w != nil && !w.native_state.focus.key && h.panel.comp.active
	if h.held_mark {cancel_gestures(h.panel)}
	if h.in_handler {
		// Reentrant focus from inside the reading handler: never
		// resample mid-handler. A finite run latches interruption
		// (mirrors host_resize); an ordinary run defers resampling to
		// the next non-busy hook, with h.active already recorded above.
		if h.session != nil && !h.session.state.closed && !h.session.frozen {
			session_latch_at(h.session, .Interrupted, "focus_handler")
			fail(h, .Closed)
		}
		return
	}
	if h.busy {
		// Draw/service context (not the handler): record the focus
		// transition and defer resampling to the owning path. A loss
		// after first activation still interrupts the finite session.
		if h.session != nil && !h.session.state.closed && !h.session.frozen {
			if active {
				h.session.seen_active = true
			} else if h.session.seen_active {
				session_latch_at(h.session, .Interrupted, "focus_busy_loss")
				fail(h, .Closed)
			}
		}
		return
	}
	if h.session != nil && !h.session.state.closed && !h.session.frozen {
		if active {
			h.session.seen_active = true
		} else if h.session.seen_active {
			// Once active, focus loss interrupts the finite session.
			session_latch_at(h.session, .Interrupted, "focus_loss")
			fail(h, .Closed)
			return
		}
	}
	resample(h)
}

host_pointer :: proc(w: ^window.Window, user: rawptr, e: window.Pointer) {
	h := (^Host)(user)
	if h.failed || h.bridge.in_delivery {
		return
	}
	ev := Event{x = e.x, y = e.y, mods = e.modifiers}
	#partial switch e.kind {
	case .Down:
		ev.kind = .Down
	case .Drag:
		ev.kind = .Drag
	case .Up:
		ev.kind = .Up
	case:
		return
	}
	resample(h)
	if ev.kind == .Down {
		if !host_commit_mark(h) {return}
		settle(h, dispatch(h.panel, {kind = .Middle_Cancel}))
	}
	if h.chrome.pointer != nil {
		if owned, taken := h.chrome.pointer(h.chrome.user, ev); owned {
			settle(h, taken)
			return
		}
	}
	r := dispatch(h.panel, ev, h.bridge.clipboard)
	settle(h, r)
	if r.request_focus {
		// The client decides; after the notification resample and deliver the down once.
		resample(h)
		if h.panel.focused {
			settle(h, dispatch(h.panel, ev, h.bridge.clipboard))
		}
	}
}

host_scroll :: proc(w: ^window.Window, user: rawptr, e: window.Scroll) {
	h := (^Host)(user)
	if h.failed || h.bridge.in_delivery || h.session != nil {
		return // physical scroll is disabled during finite runs
	}
	resample(h)
	r := dispatch(h.panel, Event{kind = .Scroll, x = e.x, y = e.y, dy = e.dy, precise = e.precise, mods = e.modifiers}, h.bridge.clipboard)
	settle(h, r)
}

// ---------------------------------------------------------------------------
// Draw and completion

@(private)
arm_completion :: proc(s: ^Host_Slot, cmd: ^gm.Command) {
	intrinsics.atomic_store_explicit(&s.state, SLOT_PENDING, .Release)
	intrinsics.atomic_store_explicit(&s.pending, cmd, .Release)
}

@(private)
slot_complete :: proc "c" (user: rawptr, cmd: ^gm.Command) {
	context = runtime.default_context()
	s := (^Host_Slot)(user)
	// Metal keeps the callback's command alive through this invocation.
	// Claim it once, before publishing status. A notification for another
	// live buffer cannot retire the current frame or acknowledge its damage.
	if cmd == nil {return}
	_, claimed := intrinsics.atomic_compare_exchange_strong_explicit(&s.pending, cmd, nil, .Acq_Rel, .Acquire)
	if !claimed {return}
	ok := gm.completed(cmd)
	intrinsics.atomic_store_explicit(&s.state, SLOT_OK if ok else SLOT_ERR, .Release)
}

// transfer_pins turns the open frame of a slot into its submitted token and is the only
// place that submits. finished says that execution is proven over (the completion arrived):
// only then may a refused transfer abort the frame and release its pins. A frame that may
// still execute stays open. Returns false when the painter refused.
@(private)
transfer_pins :: proc(h: ^Host, hs: ^Host_Slot, finished: bool) -> bool {
	frame, open := hs.owed.(rp.Frame_Handle)
	if !open {
		return true
	}
	token, err := rp.submit(&h.painter, frame)
	if err == .None {
		hs.owed = token
		return true
	}
	if finished {
		// Release the pin instead of leaving the painter pinned for close.
		abort_slot(h, frame)
		hs.owed = nil
	}
	fail(h, .Paint)
	return false
}

// Releases a slot after its obligation was settled; the atomic state is written last.
@(private)
retire_slot :: proc(h: ^Host, i: int) {
	hs := &h.slots[i]
	if hs.block != nil {
		hs.block->release()
	}
	if hs.chrome && h.chrome.retired != nil {h.chrome.retired(h.chrome.user)}
	movies_retire_slot(h.chrome.movies, hs)
	hs.data = {}
	intrinsics.atomic_store_explicit(&hs.pending, nil, .Release)
	intrinsics.atomic_store_explicit(&hs.state, SLOT_FREE, .Release)
}

@(private)
drain_slots :: proc(h: ^Host) {
	for i in 0 ..< SLOT_COUNT {
		hs := &h.slots[i]
		st := intrinsics.atomic_load_explicit(&hs.state, .Acquire)
		if st != SLOT_OK && st != SLOT_ERR {
			continue
		}
		ok := st == SLOT_OK
		ticket := hs.ticket
		gen := hs.gen
		inc := hs.inc
		epoch := hs.epoch
		seq := hs.seq
		// A completion proves the buffer was committed: transfer the pins before completing.
		if !frames_confirm(&h.frames, i, hs.inc) {
			retire_slot(h, i)
			continue
		}
		settled_ok := ok
		if !transfer_pins(h, hs, true) {
			settled_ok = false
		}
		if token, submitted := hs.owed.(rp.Token); submitted {
			if rp.complete(&h.painter, token) != .None {
				h.token_debt = token
				settled_ok = false
				h.leaked = true
				fail(h, .Paint)
			} else {
				retire_block_frame(h.panel, {token.owner, token.slot, token.gen})
			}
		}
		res := frames_complete(&h.frames, i, hs.inc)
		retire_slot(h, i)
		if res == .Done {
			if settled_ok && .Layer in h.up && !h.layer.current(h.layer.user,h.panel,ticket) {
				settled_ok = false
				h.frames.deferred = true
			}
			fres := frame_finished(h.panel, gen, settled_ok)
			if fres == .Invalid {
				settled_ok = false
				fail(h, .Invalid)
			}
			// Only successful execution AND pin settlement can acknowledge.
			// A stale generation preserves newer damage (frame_finished).
			if h.session != nil {
				session_on_retire(&h.session.state, Session_Ticket{epoch = epoch, gen = gen, inc = inc, seq = seq}, settled_ok)
			}
			if !ok {
				fail(h, .GPU)
			}
		}
	}
}

// Classify attempts after the draw that encoded them unwound. A frame Gekko never committed
// is aborted (execution is ruled out) and its damage retained.
@(private)
reconcile :: proc(h: ^Host, submitted: u32) {
	// Capture identities before frames_reconcile clears the slots.
	tickets: [SLOT_COUNT]Session_Ticket
	for i in 0 ..< SLOT_COUNT {
		hs := &h.slots[i]
		tickets[i] = Session_Ticket{epoch = hs.epoch, gen = hs.gen, inc = hs.inc, seq = hs.seq}
	}
	confirmed, abandoned := frames_reconcile(&h.frames, submitted)
	for i in 0 ..< SLOT_COUNT {
		hs := &h.slots[i]
		if i in confirmed {
			// A refused transfer keeps the frame pinned: the buffer may still execute.
			// drain_slots retries once the completion proves execution finished.
			transfer_pins(h, hs, false)
		}
		if i in abandoned {
			if frame, open := hs.owed.(rp.Frame_Handle); open {
				abort_slot(h, frame)
			}
			if h.session != nil {
				session_on_abandon(&h.session.state, tickets[i])
			}
			retire_slot(h, i)
			h.frames.deferred = true
		}
	}
}

@(private)
reconcile_now :: proc(h: ^Host) {
	if h.win != nil && !h.win.in_draw {
		reconcile(h, window.gpu_snapshot(h.win).submitted)
	}
}

host_draw :: proc(w: ^window.Window, user: rawptr, f: window.Frame) -> bool {
	h := (^Host)(user)
	defer timer_ensure(h)
	if h.failed {
		return false
	}
	if h.busy {
		h.nested += 1
		if h.session != nil || h.frames.single {
			// Preserve deferred demand: a finite no-op presentation may
			// leave the panel clean, and only `deferred` lets the service
			// tick wake a `.Waiting` window once capacity returns.
			h.frames.deferred = true
		}
		return defer_wait(h, w)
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
	drain_slots(h)
	if f.sequence > 0 {
		reconcile(h, f.sequence - 1)
	}
	resample(h)
	if h.failed {
		return false
	}
	if contained(h) && viewport_refused(h.configure_err) {
		return refuse_frame(h, w, "viewport", h.configure_err)
	}
	if !h.panel.vp_valid {
		retry_gate.clear(&h.gate)
		h.frames.deferred = false
		return window.defer_frame(w) // empty panel or clip: nothing to paint until a valid resize
	}
	if err := layout(h.panel); err != .None {
		if contained(h) {return refuse_frame(h, w, "layout", err)}
		fail(h, err)
		return false
	}
	if movies_defer(h, f.renderer) {return defer_wait(h, w)}
	idx, reserved := frames_reserve(&h.frames)
	if !reserved {
		if (contained(h) || h.session != nil || h.frames.single) && frames_occupied(&h.frames) == 0 {
			fail(h, .Overflow) // no recovery source: saturation, not pressure
			return false
		}
		return defer_wait(h, w) // capacity pressure: retain damage, wake once on return
	}
	hs := &h.slots[idx]
	blk := NS.Block_createLocalWithParam(hs, slot_complete)
	if blk == nil {
		frames_cancel(&h.frames, idx)
		if contained(h) {return refuse_frame(h, w, "completion block", .Allocation)}
		fail(h, .GPU)
		return false
	}
	// Capture the session epoch before encoding; never retag in flight.
	sess_epoch: u32
	if h.session != nil {
		sess_epoch = h.session.state.epoch
	}
	logical := [2]f64{f.metrics.width, f.metrics.height}
	encoded := host_encode(h,f,logical)
	frame,gen,err := encoded.frame,encoded.generation,encoded.err
	if encoded.debt {
		h.frame_debt,h.leaked = frame,true
		err = .GPU
	}
	h.parked = encoded.park
	// A layer can be invalidated while encoding. The handle is still
	// unsubmitted here. Abort it before publishing any completion slot.
	if err == .None && !encoded.park && .Layer in h.up &&
	   !h.layer.current(h.layer.user,h.panel,encoded.ticket) {
		abort_slot(h,frame)
		err = .Paint if h.leaked else .Stale
	}
	if encoded.park && !encoded.debt {
		blk->release()
		frames_cancel(&h.frames,idx)
		return defer_wait(h, w)
	}
	if err != .None {
		blk->release()
		frames_cancel(&h.frames, idx)
		if contained(h) {
			if h.failed || h.leaked || encoded.debt || err == .GPU || err == .Overflow {
				fail(h, err)
				return false
			}
			if err == .Busy && frames_occupied(&h.frames) > 0 {return defer_wait(h, w)}
			return refuse_frame(h, w, "encode", err)
		}
		if err == .Stale && frames_retry_stale(&h.frames) {
			return defer_wait(h, w)
		}
		if err == .Busy && !h.frames.single {
			if h.session != nil {
				if frames_occupied(&h.frames) > 0 {
					// Preserve deferred demand so drain wakes Gekko once
					// capacity returns (review carry-forward 1).
					h.frames.deferred = true
					return defer_wait(h, w)
				}
				fail(h, .Busy) // unexplained Busy with no recovery source fails closed
				return false
			}
			return defer_wait(h, w)
		}
		fail(h, err)
		return false
	}
	if movies_abandon(h, f, idx, frame, blk) {return defer_wait(h, w)}
	if !frames_encoded(&h.frames, idx, f.sequence, gen) {
		abort_slot(h,frame)
		if h.chrome.retired != nil {h.chrome.retired(h.chrome.user)}
		movies_retired(h.chrome.movies, false, false)
		blk->release()
		frames_cancel(&h.frames, idx)
		fail(h, .Overflow)
		return false
	}
	hs.ticket = encoded.ticket
	hs.chrome = h.chrome.encode != nil
	hs.owed = frame
	hs.gen = gen
	hs.inc = h.frames.slots[idx].inc
	hs.epoch = sess_epoch
	hs.seq = f.sequence
	hs.block = blk
	arm_completion(hs, f.command_buffer)
	if !gm.on_complete(f.command_buffer, blk) {
		// Both arguments were validated before publishing; fail closed and
		// reject the draw so the buffer never commits without our handler.
		abort_slot(h,frame)
		// No handler was installed and Gekko cannot submit the rejected draw.
		// Retire this sequence as abandoned, never as a confirmation.
		_,_ = frames_reconcile(&h.frames,f.sequence-1)
		retire_slot(h, idx)
		fail(h, .GPU)
		return false
	}
	if h.session != nil {
		session_on_encode(&h.session.state, Session_Ticket{epoch = sess_epoch, gen = gen, inc = hs.inc, seq = f.sequence})
	}
	retry_gate.clear(&h.gate)
	return true
}

@(private)
host_commit_mark :: proc(h: ^Host) -> bool {
	if h.panel == nil || !h.panel.comp.active {return true}
	err, r := bridge_unmark(&h.bridge)
	return err == .None && r.err == .None && !h.panel.comp.active
}

@(private)
host_close_request :: proc(w: ^window.Window, user: rawptr, request: window.Close_Request) -> window.Close_Answer {
	return .Allow if host_commit_mark((^Host)(user)) else .Refuse
}

host_quiesce :: proc(user: rawptr, reason: window.Reason) {
	h := (^Host)(user)
	if h.quiesced {return}
	h.quiesced = true
	_ = host_commit_mark(h)
	host_disable_driver(h, .Quiesce) // before input is cancelled or layers are frozen
	window.timer_invalidate(&h.timer)
	// The event loop has unwound. Stop producers without releasing any
	// resources that a submitted command can still reference.
	if h.session != nil {
		h.session.frozen = true
		h.session.close_reason = reason
		if reason == .Native_Closed && !h.session.state.closed {
			session_latch_at(h.session, .Interrupted, "close_native")
		}
	}
	if .Layer in h.up {h.layer.freeze(h.layer.user)}
}

@(private)
host_close :: proc(w: ^window.Window, user: rawptr, native: window.Native, reason: window.Reason) {
	h := (^Host)(user)
	NS.scoped_autoreleasepool()
	host_quiesce(user, reason) // also covers direct teardown of a partial host
	if h.session != nil {h.session.close_hooks += 1}
	if h.panel != nil && h.panel.media_attached && h.panel.media_observer.closing != nil {
		h.panel.busy += 1
		h.panel.media_observer.closing(h.panel.media_observer.user)
		h.panel.busy -= 1
	}
	frames_close(&h.frames)
	// Detach the session from the view before anything it references goes away. The bridge is
	// independent of GPU state.
	host_unbind(h)
	start := time.tick_now()
	for {
		drain_slots(h)
		reconcile_now(h)
		if frames_drained(&h.frames) || i64(time.tick_since(start)) > CLOSE_WAIT_NS {
			break
		}
		time.sleep(500 * time.Microsecond)
	}
	// Every attempt retired: the chrome can release its GPU parts while the view is alive.
	if frames_drained(&h.frames) && !h.leaked && .Chrome in h.up {
		h.up -= {.Chrome}
		h.chrome.close(h.chrome.user)
	}
	if frames_drained(&h.frames) && !h.leaked && .Layer in h.up {
		h.up -= {.Layer}
		if e := h.layer.close(h.layer.user); e != .None {
			h.leaked = true
			h.err = e
		}
	}
	if frames_drained(&h.frames) && !h.leaked {
		if .Painter in h.up {
			if rp.painter_destroy(&h.painter) == .None {
				h.up -= {.Painter}
			} else {
				h.leaked = true
				if h.session != nil {
					h.session.painter_destroy_failed = true
				}
			}
		}
		if .Text_Painter in h.up && .Painter not_in h.up {
			gtext.painter_destroy(&h.tp)
			h.up -= {.Text_Painter}
		}
	} else {
		h.leaked = true
		h.failed = true
		h.err = .GPU
	}
	_ = window.timer_release(&h.timer) // refused from the tick: released after the run
	h.win = nil
	h.native = {}
	h.renderer = nil
	h.session = nil // completion blocks touch only stable Host_Slot storage
}

// ---------------------------------------------------------------------------
// Service timer: drains completions and wakes deferred work outside draw.

@(private)
timer_needed :: proc(h: ^Host) -> bool {
	if h.frames.closing || h.failed {return false}
	if h.follow.valid {return true}
	if contained(h) && retry_gate.pending(h.gate) {return true}
	if h.session != nil && !h.session.frozen && !h.session.state.failed && !h.session.state.closed {return true}
	if h.layer.pending != nil {return true}
	if .Chrome in h.up && h.chrome.pending(h.chrome.user) {return true}
	if blocks_pending(h.panel) {return true}
	if h.frames.deferred || frames_occupied(&h.frames) > 0 {return true}
	p := h.panel
	if p == nil || !p.media_attached || p.media_observer.needs_service == nil {return false}
	if p.busy != 0 {return window.timer_active(&h.timer)}
	p.busy += 1
	defer p.busy -= 1
	return p.media_observer.needs_service(p.media_observer.user)
}

@(private)
service_tick :: proc(timer: ^window.Service_Timer, user: rawptr) {
	h := (^Host)(user)
	context = h.ctx
	service_body(h)
}

// Unattended delivery from Gekko's own loop at safe depth zero: the same service
// logic as the interactive timer, with no timer involved.
host_unattended_service :: proc(w: ^window.Window, user: rawptr) {
	h := (^Host)(user)
	if h == nil || h.win != w {
		return
	}
	h.ctx = context
	NS.scoped_autoreleasepool()
	host_service(h, w)
}

@(private)
service_body :: proc(h: ^Host) {
	if h.win == nil || h.busy || h.win.in_draw || h.win.depth > 0 || !h.win.callbacks || h.frames.closing || h.panel == nil || h.panel.busy != 0 || h.bridge.in_delivery {
		return
	}
	// The chrome applies a waiting choice outside every callback and before the frame scope.
	if !h.failed && .Chrome in h.up {
		r := reading_chrome_service(h) if h.reading != nil else h.chrome.service(h.chrome.user)
		if r.changed || r.selection_changed || r.input_changed || r.redraw || r.err != .None {settle(h, r)}
	}
	h.busy = true
	defer h.busy = false
	drain_slots(h)
	reconcile_now(h)
	if !h.failed {_ = cf.moved(&h.follow, rawptr(h.native.view))}
	if h.session != nil {
		session_service(h)
	}
	before := h.panel.generation
	if h.chrome.movies.gate == nil && !h.failed && !h.frames.closing && h.panel != nil && h.panel.media_attached && h.panel.media_observer.service != nil {
		fail_on(h, service_media(h.panel, h.panel.media_observer.user))
	}
	if !h.failed && !h.frames.closing {_ = service_blocks(h.panel)}
	if !h.failed && h.win != nil {
		// A parked window has dirty=true but is not queued. Only a new
		// display request can wake it. Do not re-arm a wake already sent.
		queued := (h.win.dirty && h.win.frame_deferral != .Waiting) || h.win.deferred_display
		if .Layer in h.up && h.layer.pending != nil && h.layer.pending(h.layer.user) {
			h.parked = false
			if !queued {h.frames.deferred = true}
		}
		if h.parked {return}
		if contained(h) && retry_gate.due(&h.gate, refusal_now()) {
			window.request_display(h.win)
		} else if h.session != nil || h.frames.single {
			waiting := h.session == nil || (!h.session.frozen && !h.session.state.failed && !h.session.state.closed)
			if waiting && !queued {
				if display_due(h, h.panel.generation != before, h.panel.generation != before) {
					window.request_display(h.win)
				}
			}
		} else if display_due(h, h.panel.generation != before, h.panel.generation != before) {
			window.request_display(h.win)
		}
	}
	if !timer_needed(h) {
		window.timer_invalidate(&h.timer)
	}
}

@(private)
timer_ensure :: proc(h: ^Host) {
	if h.unattended || (h.reading != nil && h.offscreen) || !timer_needed(h) {
		return
	}
	if window.timer_active(&h.timer) {
		return
	}
	// Releases an invalidated timer; its own tick refuses and keeps it owned.
	if window.timer_release(&h.timer) != .None || window.timer_start(&h.timer, TICK_INTERVAL, service_tick, h) != .None {
		fail(h, .Native)
	}
}

// ---------------------------------------------------------------------------
// Screen conversion (view, window, screen) with the flipped y axis. AppKit works in points at
// both scales; only Metal converts edges using the actual pixel dimensions.

@(private)
screen_of_window :: proc(user: rawptr, r: rl.Rect) -> (ime.Rect, bool) {
	h := (^Host)(user)
	if !h.have_metrics {return {}, false}
	return window_to_screen(h.native,h.metrics,r)
}

window_to_screen :: proc(native: window.Native, metrics: window.Metrics, r: rl.Rect) -> (ime.Rect, bool) {
	if native.view == nil || native.window == nil || !window.metrics_valid(metrics) {
		return {}, false
	}
	return ime.view_to_screen(rawptr(native.view), {f64(r.x), f64(r.y), f64(r.w), f64(r.h)})
}

// Inverse for hit testing: screen point to top-left window points.
@(private)
window_of_screen :: proc(user: rawptr, p: ime.Point) -> (rl.Point, bool) {
	h := (^Host)(user)
	if !h.have_metrics {return {}, false}
	return screen_to_window(h.native,h.metrics,p)
}

screen_to_window :: proc(native: window.Native, metrics: window.Metrics, p: ime.Point) -> (rl.Point, bool) {
	if native.view == nil || native.window == nil || !window.metrics_valid(metrics) {
		return {}, false
	}
	local, ok := ime.screen_to_view(rawptr(native.view), p)
	return rl.Point{f32(local.x), f32(local.y)}, ok
}

// ---------------------------------------------------------------------------
// Pasteboard

@(private)
production_clipboard :: proc(h: ^Host) -> Clipboard {
	return Clipboard{user = h, read = pasteboard_read, write = pasteboard_write}
}

@(private)
pasteboard_write :: proc(user: rawptr, value: string) -> bool {
	return pb.write_text(value) == .None
}

// The panel copies the temporary bytes before the next settle.
@(private)
pasteboard_read :: proc(user: rawptr) -> (value: string, present, ok: bool) {
	bytes, has_text, err := pb.read_text(context.temp_allocator)
	return string(bytes), has_text, err == .None
}

// The editor's client of Gekko's text route (ime.install_routed). Each hook brackets exactly
// one native delivery through the bridge_* procedures, which the offscreen tests call too.

@(private)
route := ime.Route {
	permit     = route_permit,
	deliver    = route_deliver,
	key        = route_key,
	equivalent = route_equivalent,
	action     = route_action,
	snapshot   = bridge_snapshot,
	settled    = route_settled,
}

// The session's user is the host's bridge.
@(private)
route_host :: proc "contextless" (user: rawptr) -> ^Host {
	return (^Host)((^Bridge)(user).user)
}

// conversion_failed reports a failed NSString conversion: the session records the cause, an
// allocation failure fails the host like every other Allocation, and the client is notified
// once even though no delivery ran.
@(private)
conversion_failed :: proc(h: ^Host, err: ime.Error) {
	h.bridge.session.last = err
	settle(h, Result{handled = true, err = .Allocation if err == .Allocation else .Invalid})
}

// A text message that was admitted and never delivered failed its conversion.
@(private)
report_conversion :: proc(h: ^Host) {
	if h.awaiting_text {
		h.awaiting_text = false
		conversion_failed(h, h.bridge.session.last)
	}
}

// A refused delivery records its cause and never pays for the string conversion. A busy
// bridge is admitted so that `deliver` can record it inside a running callback.
@(private)
route_permit :: proc(user: rawptr, kind: ime.Message_Kind) -> bool {
	h := route_host(user)
	context = h.ctx
	if h.detach_pending {
		return false
	}
	if kind == .Query || kind == .Command {
		return true // copy: and the other actions use Command
	}
	report_conversion(h)
	#partial switch e := delivery_gate(&h.bridge); e {
	case .None:
		h.awaiting_text = kind == .Insert || kind == .Mark
	case .Busy:
	case:
		h.refusal = e
		return false
	}
	return true
}

@(private)
route_deliver :: proc(user: rawptr, m: ime.Message) -> ime.Delivery {
	h := route_host(user)
	context = h.ctx
	h.awaiting_text = false
	if e := delivery_gate(&h.bridge); e != .None {
		h.bridge.session.last = e
		return .Refused
	}
	e: ime.Error
	r: Result
	switch m.kind {
	case .Insert:
		e, r = bridge_insert(&h.bridge, m.text, m.replacement)
	case .Mark:
		e, r = bridge_mark(&h.bridge, m.text, m.selected, m.replacement)
	case .Unmark:
		e, r = bridge_unmark(&h.bridge)
	case .Cancel, .Command:
		// Escape arrives as cancelOperation:. An unmapped command is dropped here, so
		// Gekko never runs it a second time.
		_, r = bridge_do_command(&h.bridge, m.selector, m.kind == .Cancel)
		after_native(h, r)
		return .Handled
	case .Query:
	}
	if h.bridge.inited {
		h.bridge.session.last = e
	}
	if e == .Allocation && r.err == .None {
		// The payload copy failed: fail the host and tell the client once.
		settle(h, Result{handled = true, err = .Allocation})
	} else {
		after_native(h, r)
	}
	return .Handled
}

@(private)
readline_key :: proc(h: ^Host, event: rawptr) -> bool {
	if h.failed || h.bridge.in_delivery || h.panel.comp.active || !h.bridge.inited || ime.has_marked_text(&h.bridge.session) {
		return false
	}
	flags := intrinsics.objc_send(u64, (^NS.Object)(event), "modifierFlags")
	mods := window.modifiers_from_flags(flags)
	if .Control not_in mods || .Command in mods || .Option in mods {
		return false
	}
	chars := intrinsics.objc_send(^NS.String, (^NS.Object)(event), "charactersIgnoringModifiers")
	if chars == nil {
		return false
	}
	key: string
	switch chars->odinString() {
	case "w", "W":
		key = "w" // Caps Lock and Shift change the case, never the binding
	case "u", "U":
		key = "u"
	case:
		return false
	}
	resample(h)
	r := dispatch(h.panel, Event{kind = .Key, key = key, mods = mods}, h.bridge.clipboard)
	if !r.handled {
		return false
	}
	settle(h, r)
	return true
}

@(private)
route_key :: proc(user: rawptr, event: rawptr, state: ime.Key_State) -> ime.Key_Route {
	h := route_host(user)
	context = h.ctx
	if h.detach_pending || chrome_route(h, event, state) || readline_key(h, event) {
		return .Consumed
	}
	return .Interpret
}

// Command shortcuts arrive as key equivalents. Anything else belongs to the superclass.
@(private)
route_equivalent :: proc(user: rawptr, event: rawptr, state: ime.Key_State) -> bool {
	h := route_host(user)
	context = h.ctx
	if h.detach_pending || h.bridge.in_delivery || h.failed {
		return false
	}
	if chrome_route(h, event, state) {return true}
	mods := window.modifiers_from_flags(intrinsics.objc_send(u64, (^NS.Object)(event), "modifierFlags"))
	chars := intrinsics.objc_send(^NS.String, (^NS.Object)(event), "charactersIgnoringModifiers")
	if .Command not_in mods || chars == nil {
		return false
	}
	name := chars->odinString()
	if name == "\r" {
		name = "enter"
	}
	if name == "" {
		return false
	}
	resample(h)
	r := dispatch(h.panel, Event{kind = .Key, key = name, mods = mods}, h.bridge.clipboard)
	if r.handled {
		settle(h, r)
	}
	return r.handled
}

// Responder actions (Edit menu) run the same Command shortcuts through dispatch.
@(private)
route_action :: proc(user: rawptr, op: ime.Edit_Op) -> bool {
	h := route_host(user)
	context = h.ctx
	key: string
	mods := window.Modifiers{.Command}
	#partial switch op {
	case .Copy:
		key = "c"
	case .Cut:
		key = "x"
	case .Paste:
		key = "v"
	case .Select_All:
		key = "a"
	case .Undo:
		key = "z"
	case .Redo:
		key, mods = "z", {.Command, .Shift}
	case:
		return false
	}
	if !h.failed && !h.bridge.in_delivery {
		resample(h)
		settle(h, dispatch(h.panel, Event{kind = .Key, key = key, mods = mods}, h.bridge.clipboard))
	}
	return true
}

// The last use of the host in a callback: a deferred detach destroys the bridge.
@(private)
route_settled :: proc(user: rawptr) {
	h := route_host(user)
	context = h.ctx
	if h.refusal != .None {
		h.bridge.session.last, h.refusal = h.refusal, .None
	}
	if h.detach_pending {
		h.awaiting_text = false // the client is closed: nothing to report
		host_unbind(h)
		return
	}
	report_conversion(h)
}

// window.Config.installer for the Text_Client key mode.
install_class :: proc(cls: NS.Class) -> bool {
	return ime.install_routed(cls) == .None
}

// Exercise the bound text session on a scripted backend without an AppKit
// view. The caller owns the window loop, just as for window_deliver_scroll.
offscreen_insert :: proc(w: ^window.Window, payload: string) -> bool {
	if w == nil || w.stopped || w.hooks.draw != host_draw || w.user == nil {return false}
	h := (^Host)(w.user)
	if h.win != w || !h.offscreen || h.busy || h.failed || .Bridge not_in h.up ||
	   .Session in h.up || h.bridge.in_delivery || h.session != nil {return false}
	if bridge_sync(&h.bridge) != .None {return false}
	e,r := bridge_insert(&h.bridge,payload,ime.MISSING)
	after_native(h,r)
	return e == .None && r.changed && r.err == .None && !h.failed
}
