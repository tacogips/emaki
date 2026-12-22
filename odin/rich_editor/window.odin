#+build darwin
package rich_editor

// The production Gekko window adapter. The client supplies the viewport (bounds, clip, focus)
// and the media provider; the adapter owns the AppKit text-client class, the text painter, the
// rich painter, the completion slots and the service timer. See design.md "Geometry,
// invalidation and frame ownership".
//
// Gekko alone presents, commits and releases window frames. The adapter borrows the command
// buffer, the render pass and the color attachment, reserves a completion slot before any
// work, and reconciles encoded against submitted outside draw.

import "base:intrinsics"
import "core:strings"
import "core:time"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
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

// Owner-only fields can be reset together without a non-atomic write to
// the fields observed by the Metal callback.
@(private)
Slot_Data :: struct {
	ticket:    Layer_Ticket,
	block:     ^NS.Block,
	frame:     rp.Frame_Handle,
	has_frame: bool, // open, pinned, not yet submitted
	token:     rp.Token,
	has_token: bool,
	gen:       u64,
	inc:       u64,
	epoch:     u32, // session epoch captured before encoding
	seq:       u32, // Gekko submission sequence of this attempt
}

@(private)
Up_Item :: enum u8 {
	Layer,
	Text_Painter,
	Painter,
	Bridge, // bridge_init succeeded: its queue and session need bridge_destroy
	Session, // the session is attached to the view: detach before destroying it
}

@(private)
Host :: struct {
	layer: Window_Layer,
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
	timer:        ^NS.Timer,
	timer_block:  ^NS.Block,
	timer_dead:   bool,
	busy:         bool,
	in_handler:   bool, // a Reading_Handler invocation is on the stack (see invoke_reading_key)
	failed:       bool,
	leaked:       bool,
	err:          Error,
	nested:       int,
	unattended:   bool, // Gekko unattended_service delivery; no timers, no focus
	life:         sp.Life, // driver admission and delivery lifecycle (value-only policy)
	session:      ^Reading_Session, // borrowed run-owned finite session, nil for ordinary runs
	configure_err: Error, // last configure outcome seen by resample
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
run_window_impl :: proc(p: ^Panel, config: window.Config, client: Client, read_key: Reading_Handler, sess: ^Reading_Session, layer := Window_Layer{}, quarantine: ^bool = nil) -> (window.Result, Error) {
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
	h.frames.single = layer.open != nil
	h.offscreen = config.backend != nil && layer.open != nil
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
		scroll  = host_scroll,
		focus   = host_focus,
		draw    = host_draw,
		quiesce = host_quiesce,
		close   = host_close,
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
	result := window.run(cfg, hooks, h)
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

// ---------------------------------------------------------------------------
// Results and viewport sampling

@(private)
invalidate_input :: proc(h: ^Host) {
	if h.native.view == nil {
		return
	}
	ctx := intrinsics.objc_send(^NS.Object, (^NS.Object)(h.native.view), "inputContext")
	if ctx != nil {
		intrinsics.objc_send(nil, ctx, "invalidateCharacterCoordinates")
	}
}

@(private)
bridge_invalidate :: proc(user: rawptr) {
	invalidate_input((^Host)(user))
}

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

// after_native finishes a native transaction. end_native already restored consistency,
// resynchronized the session, invalidated the input context and notified the client exactly
// once, so only failure handling and the display request remain.
@(private)
after_native :: proc(h: ^Host, r: Result) {
	defer timer_ensure(h)
	fail_on(h, r.err)
	if h.win != nil && display_wake(&h.frames, h.panel.vp_valid, h.panel.dirty, r.redraw) {
		window.request_display(h.win)
	}
	free_all(context.temp_allocator)
}

@(private)
settle :: proc(h: ^Host, r: Result) {
	defer timer_ensure(h)
	fail_on(h, r.err)
	if r.changed || r.selection_changed || r.input_changed {
		if .Session in h.up && !h.bridge.in_delivery {
			if bridge_sync(&h.bridge) != .None {
				fail(h, .Native)
			}
		}
		invalidate_input(h)
	}
	if h.win != nil && display_wake(&h.frames, h.panel.vp_valid, h.panel.dirty, r.redraw) {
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
	vp.focused = h.read_key == nil && vp.focused && h.active // effective focus needs an active window and a grant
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
		settle(h, r)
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
	if !intrinsics.objc_send(bool, (^NS.Object)(native.window), "makeFirstResponder:", (^NS.Object)(native.view)) {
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
	h.bridge.invalidate = bridge_invalidate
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
	resample(h)
	if !h.failed && display_wake(&h.frames, h.panel.vp_valid, h.panel.dirty, true) {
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

// Releases a slot after its obligation was settled; the atomic state is written last.
@(private)
retire_slot :: proc(h: ^Host, i: int) {
	hs := &h.slots[i]
	if hs.block != nil {
		hs.block->release()
	}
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
		if hs.has_frame {
			token, err := rp.submit(&h.painter, hs.frame)
			if err != .None {
				// Execution is proven finished (the completion arrived): release the pin
				// instead of leaving the painter pinned for close.
				abort_slot(h,hs.frame)
				settled_ok = false
				fail(h, .Paint)
			} else {
				hs.token = token
				hs.has_token = true
			}
			hs.has_frame = false
		}
		if hs.has_token {
			if rp.complete(&h.painter, hs.token) != .None {
				h.token_debt = hs.token
				settled_ok = false
				h.leaked = true
				fail(h, .Paint)
			} else {
				retire_block_frame(h.panel, {hs.token.owner, hs.token.slot, hs.token.gen})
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
		if i in confirmed && hs.has_frame {
			token, err := rp.submit(&h.painter, hs.frame)
			if err == .None {
				hs.has_frame = false
				hs.token = token
				hs.has_token = true
			} else {
				// The buffer may still execute: keep the frame pinned. drain_slots retries and,
				// once the completion proves execution finished, aborts it.
				fail(h, .Paint)
			}
		}
		if i in abandoned {
			if hs.has_frame {
				abort_slot(h,hs.frame)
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
	drain_slots(h)
	if f.sequence > 0 {
		reconcile(h, f.sequence - 1)
	}
	resample(h)
	if h.failed {
		return false
	}
	if !h.panel.vp_valid {
		h.frames.deferred = false
		return window.defer_frame(w) // empty panel or clip: nothing to paint until a valid resize
	}
	if err := layout(h.panel); err != .None {
		fail(h, err)
		return false
	}
	idx, reserved := frames_reserve(&h.frames)
	if !reserved {
		if (h.session != nil || h.frames.single) && frames_occupied(&h.frames) == 0 {
			fail(h, .Overflow) // no recovery source: saturation, not pressure
			return false
		}
		return window.defer_frame(w) // capacity pressure: retain damage, wake once on return
	}
	hs := &h.slots[idx]
	blk := NS.Block_createLocalWithParam(hs, slot_complete)
	if blk == nil {
		frames_cancel(&h.frames, idx)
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
		return window.defer_frame(w)
	}
	if err != .None {
		blk->release()
		frames_cancel(&h.frames, idx)
		if err == .Stale && frames_retry_stale(&h.frames) {
			return window.defer_frame(w)
		}
		if err == .Busy && !h.frames.single {
			if h.session != nil {
				if frames_occupied(&h.frames) > 0 {
					// Preserve deferred demand so drain wakes Gekko once
					// capacity returns (review carry-forward 1).
					h.frames.deferred = true
					return window.defer_frame(w)
				}
				fail(h, .Busy) // unexplained Busy with no recovery source fails closed
				return false
			}
			return window.defer_frame(w)
		}
		fail(h, err)
		return false
	}
	if !frames_encoded(&h.frames, idx, f.sequence, gen) {
		abort_slot(h,frame)
		blk->release()
		frames_cancel(&h.frames, idx)
		fail(h, .Overflow)
		return false
	}
	hs.ticket = encoded.ticket
	hs.frame = frame
	hs.has_frame = true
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
	return true
}

host_quiesce :: proc(user: rawptr, reason: window.Reason) {
	h := (^Host)(user)
	if h.quiesced {return}
	h.quiesced = true
	host_disable_driver(h, .Quiesce) // before input is cancelled or layers are frozen
	timer_invalidate(h)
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
	// independent of GPU state: destroy it as soon as it is detached (also after a failed
	// attach, where init stopped between bridge_init and attach).
	if .Session in h.up {
		if ime.detach(rawptr(native.view)) == .None {
			h.up -= {.Session}
		}
	}
	if .Bridge in h.up && .Session not_in h.up {
		if bridge_destroy(&h.bridge) == .None {
			h.up -= {.Bridge}
		}
	}
	start := time.tick_now()
	for {
		drain_slots(h)
		reconcile_now(h)
		if frames_drained(&h.frames) || i64(time.tick_since(start)) > CLOSE_WAIT_NS {
			break
		}
		time.sleep(500 * time.Microsecond)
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
	timer_release(h)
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
	if h.session != nil && !h.session.frozen && !h.session.state.failed && !h.session.state.closed {return true}
	if h.layer.pending != nil {return true}
	if h.frames.deferred || frames_occupied(&h.frames) > 0 {return true}
	p := h.panel
	if p == nil || !p.media_attached || p.media_observer.needs_service == nil {return false}
	if p.busy != 0 {return h.timer != nil && !h.timer_dead}
	p.busy += 1
	defer p.busy -= 1
	return p.media_observer.needs_service(p.media_observer.user)
}

@(private)
service_tick :: proc "c" (user_data: rawptr, timer: ^NS.Timer) {
	h := (^Host)(user_data)
	if h == nil {
		return
	}
	context = h.ctx
	NS.scoped_autoreleasepool()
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
	h.busy = true
	defer h.busy = false
	drain_slots(h)
	reconcile_now(h)
	if h.session != nil {
		session_service(h)
	}
	before := h.panel.generation
	if !h.failed && !h.frames.closing && h.panel != nil && h.panel.media_attached && h.panel.media_observer.service != nil {
		fail_on(h, service_media(h.panel, h.panel.media_observer.user))
	}
	if !h.failed && h.win != nil {
		// A parked window has dirty=true but is not queued. Only a new
		// display request can wake it. Do not re-arm a wake already sent.
		queued := (h.win.dirty && h.win.frame_deferral != .Waiting) || h.win.deferred_display
		if .Layer in h.up && h.layer.pending != nil && h.layer.pending(h.layer.user) {
			h.parked = false
			if !queued {h.frames.deferred = true}
		}
		if h.parked {return}
		if h.session != nil || h.frames.single {
			waiting := h.session == nil || (!h.session.frozen && !h.session.state.failed && !h.session.state.closed)
			if waiting && !queued {
				if display_wake(&h.frames, h.panel.vp_valid, h.panel.dirty, h.panel.generation != before) {
					window.request_display(h.win)
				}
			}
		} else if display_wake(&h.frames, h.panel.vp_valid, h.panel.dirty, h.panel.generation != before) {
			window.request_display(h.win)
		}
	}
	if !timer_needed(h) && h.timer != nil && !h.timer_dead {
		h.timer->invalidate()
		h.timer_dead = true
	}
}

@(private)
timer_ensure :: proc(h: ^Host) {
	if h.unattended || !timer_needed(h) {
		return
	}
	if h.timer != nil && h.timer_dead {
		timer_release(h)
	}
	if h.timer != nil {
		return
	}
	blk := NS.Block_createLocalWithParam(h, service_tick)
	if blk == nil {
		fail(h, .Native)
		return
	}
	t := NS.Timer.scheduledTimerWithTimeInterval_repeats_block(TICK_INTERVAL, true, auto_cast blk)
	if t == nil {
		blk->release()
		fail(h, .Native)
		return
	}
	t->retain()
	h.timer = t
	h.timer_block = blk
	h.timer_dead = false
}

@(private)
timer_invalidate :: proc(h: ^Host) {
	if h.timer != nil && !h.timer_dead {
		h.timer->invalidate()
		h.timer_dead = true
	}
}

@(private)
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
	b := intrinsics.objc_send(NS.Rect, (^NS.Object)(native.view), "bounds")
	u, v, ok := window.from_top_left(f64(r.x), f64(r.y + r.h), f64(b.origin.x), f64(b.origin.y), metrics.width, metrics.height)
	if !ok {
		return {}, false
	}
	local := NS.Rect{origin = {NS.Float(u), NS.Float(v)}, size = {NS.Float(r.w), NS.Float(r.h)}}
	win_r := intrinsics.objc_send(NS.Rect, (^NS.Object)(native.view), "convertRect:toView:", local, (^NS.Object)(nil))
	scr := intrinsics.objc_send(NS.Rect, (^NS.Object)(native.window), "convertRectToScreen:", win_r)
	return ime.Rect{f64(scr.origin.x), f64(scr.origin.y), f64(scr.size.width), f64(scr.size.height)}, true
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
	scr := NS.Rect{origin = {NS.Float(p.x), NS.Float(p.y)}, size = {0, 0}}
	win_r := intrinsics.objc_send(NS.Rect, (^NS.Object)(native.window), "convertRectFromScreen:", scr)
	loc := intrinsics.objc_send(NS.Rect, (^NS.Object)(native.view), "convertRect:fromView:", win_r, (^NS.Object)(nil))
	b := intrinsics.objc_send(NS.Rect, (^NS.Object)(native.view), "bounds")
	x, y, ok := window.to_top_left(f64(loc.origin.x), f64(loc.origin.y), f64(b.origin.x), f64(b.origin.y), metrics.width, metrics.height)
	if !ok {
		return {}, false
	}
	return rl.Point{f32(x), f32(y)}, true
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

// The AppKit text-client class. Each wrapper brackets exactly one native delivery: begin_native
// captures the request, the SAVED Gekko implementation (ime's imp_*) then drives the session
// and its hooks, and end_native verifies agreement with the panel, resynchronizes, invalidates
// the input context and notifies the client once. The offscreen tests call the bridge_*
// procedures, which perform the same bracket around the same ime.Session functions.

Imp_Do_Command :: #type proc "c" (self: rawptr, sel: NS.SEL, command: NS.SEL)
Imp_Cancel :: #type proc "c" (self: rawptr, sel: NS.SEL, sender: rawptr)
Imp_Insert :: #type proc "c" (self: rawptr, sel: NS.SEL, str: rawptr, repl: NS._NSRange)
Imp_Mark :: #type proc "c" (self: rawptr, sel: NS.SEL, str: rawptr, selected: NS._NSRange, repl: NS._NSRange)
Imp_Unmark :: #type proc "c" (self: rawptr, sel: NS.SEL)
Imp_Key_Down :: #type proc "c" (self: rawptr, sel: NS.SEL, event: rawptr)
Imp_Key_Equiv :: #type proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) -> bool

Saved_Imps :: struct {
	key_down:   Imp_Key_Down,
	do_command: Imp_Do_Command,
	cancel:     Imp_Cancel,
	insert:     Imp_Insert,
	mark:       Imp_Mark,
	unmark:     Imp_Unmark,
	super_cls:  NS.Class,
	ready:      bool,
}
saved: Saved_Imps // process lifetime; written only inside install_class

@(private)
host_of :: proc "contextless" (self: rawptr) -> ^Host {
	sess := ime.bound_session(self)
	if sess == nil || sess.user == nil {
		return nil
	}
	b := (^Bridge)(sess.user)
	return (^Host)(b.user)
}

@(private)
to_ime :: proc "contextless" (r: NS._NSRange) -> ime.Range {
	return ime.Range{uint(r.location), uint(r.length)}
}

// native_begin is begin_native for a wrapper: a refused delivery records its outcome in the
// session like the Gekko implementation would, and never reaches the saved IMP.
@(private)
native_begin :: proc(h: ^Host, op: Op, repl, rel: ime.Range, payload: string) -> bool {
	if e := begin_native(&h.bridge, op, repl, rel, payload); e != .None {
		if h.bridge.inited {
			h.bridge.session.last = e
		}
		if e == .Allocation {
			// The payload copy failed: fail the host and notify the client like a failed
			// conversion instead of dropping the delivery silently.
			settle(h, Result{handled = true, err = .Allocation})
		}
		return false
	}
	return true
}

// native_ready records a refused delivery in the session exactly like native_begin, before any
// transient payload is converted.
@(private)
native_ready :: proc(h: ^Host) -> bool {
	if e := delivery_gate(&h.bridge); e != .None {
		if h.bridge.inited {
			h.bridge.session.last = e
		}
		return false
	}
	return true
}

// conversion_failed reports a failed NSString conversion: the session records the cause, an
// allocation failure fails the host like every other Allocation, and the client is notified
// once even though no delivery ran.
@(private)
conversion_failed :: proc(h: ^Host, err: ime.Error) {
	h.bridge.session.last = err
	settle(h, Result{handled = true, err = .Allocation if err == .Allocation else .Invalid})
}

@(private)
wrap_do_command :: proc "c" (self: rawptr, sel: NS.SEL, command: NS.SEL) {
	h := host_of(self)
	if h == nil {
		if saved.do_command != nil {
			saved.do_command(self, sel, command)
		}
		return
	}
	context = h.ctx
	// Escape reaches the text client as doCommandBySelector:@selector(cancelOperation:).
	is_cancel := command == intrinsics.objc_find_selector("cancelOperation:")
	if !native_begin(h, .Cancel if is_cancel else .Command, ime.MISSING, ime.MISSING, "") {
		return
	}
	if saved.do_command != nil {
		saved.do_command(self, sel, command)
	}
	after_native(h, end_native(&h.bridge))
}

@(private)
wrap_cancel :: proc "c" (self: rawptr, sel: NS.SEL, sender: rawptr) {
	h := host_of(self)
	if h == nil {
		if saved.cancel != nil {
			saved.cancel(self, sel, sender)
		}
		return
	}
	context = h.ctx
	if !native_begin(h, .Cancel, ime.MISSING, ime.MISSING, "") {
		return
	}
	if saved.cancel != nil {
		saved.cancel(self, sel, sender)
	}
	after_native(h, end_native(&h.bridge))
}

@(private)
wrap_insert :: proc "c" (self: rawptr, sel: NS.SEL, str: rawptr, repl: NS._NSRange) {
	h := host_of(self)
	if h == nil {
		if saved.insert != nil {
			saved.insert(self, sel, str, repl)
		}
		return
	}
	context = h.ctx
	if !native_ready(h) {
		return
	}
	payload, err := ime.ns_to_utf8(str, h.allocator)
	if err != .None {
		conversion_failed(h, err)
		return
	}
	defer delete(payload, h.allocator)
	text := string(payload)
	if strings.contains_rune(text, '\n') {
		// A multiline payload cannot enter the single-line session: it goes straight through
		// the panel (validated like the single-line path) and the session is reprojected.
		e, r := bridge_insert(&h.bridge, text, to_ime(repl))
		if h.bridge.inited {
			h.bridge.session.last = e // a successful insert clears an earlier error
		}
		after_native(h, r)
		return
	}
	if !native_begin(h, .Commit, to_ime(repl), ime.MISSING, text) {
		return
	}
	if saved.insert != nil {
		saved.insert(self, sel, str, repl)
	}
	after_native(h, end_native(&h.bridge))
}

@(private)
wrap_mark :: proc "c" (self: rawptr, sel: NS.SEL, str: rawptr, selected: NS._NSRange, repl: NS._NSRange) {
	h := host_of(self)
	if h == nil {
		if saved.mark != nil {
			saved.mark(self, sel, str, selected, repl)
		}
		return
	}
	context = h.ctx
	if !native_ready(h) {
		return
	}
	payload, err := ime.ns_to_utf8(str, h.allocator)
	if err != .None {
		conversion_failed(h, err)
		return
	}
	defer delete(payload, h.allocator)
	if !native_begin(h, .Mark, to_ime(repl), to_ime(selected), string(payload)) {
		return
	}
	if saved.mark != nil {
		saved.mark(self, sel, str, selected, repl)
	}
	after_native(h, end_native(&h.bridge))
}

@(private)
wrap_unmark :: proc "c" (self: rawptr, sel: NS.SEL) {
	h := host_of(self)
	if h == nil {
		if saved.unmark != nil {
			saved.unmark(self, sel)
		}
		return
	}
	context = h.ctx
	if !native_begin(h, .Unmark, ime.MISSING, ime.MISSING, "") {
		return
	}
	if saved.unmark != nil {
		saved.unmark(self, sel)
	}
	after_native(h, end_native(&h.bridge))
}

// Control-W and Control-U have no default AppKit key binding, so interpretKeyEvents: never
// produces a selector for them: the Readline profile intercepts them here, outside any
// composition. Everything else is Gekko's keyDown:.
@(private)
wrap_key_down :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) {
	h := host_of(self)
	if h != nil && event != nil {
		context = h.ctx
		if readline_key(h, event) {
			return
		}
	}
	if saved.key_down != nil {
		saved.key_down(self, sel, event)
	}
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

// Command shortcuts arrive as key equivalents. Anything else belongs to the superclass.
@(private)
key_equivalent :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) -> bool {
	h := host_of(self)
	if h != nil && event != nil {
		context = h.ctx
		flags := intrinsics.objc_send(u64, (^NS.Object)(event), "modifierFlags")
		mods := window.modifiers_from_flags(flags)
		if .Command in mods && !h.bridge.in_delivery && !h.failed {
			chars := intrinsics.objc_send(^NS.String, (^NS.Object)(event), "charactersIgnoringModifiers")
			if chars != nil {
				name := chars->odinString()
				if name == "\r" {
					name = "enter"
				}
				if name != "" {
					resample(h)
					r := dispatch(h.panel, Event{kind = .Key, key = name, mods = mods}, h.bridge.clipboard)
					if r.handled {
						settle(h, r)
						return true
					}
				}
			}
		}
	}
	if saved.super_cls != nil {
		m := ObjC.class_getInstanceMethod(saved.super_cls, sel)
		if m != nil {
			imp := Imp_Key_Equiv(ObjC.method_getImplementation(m))
			return imp(self, sel, event)
		}
	}
	return false
}

// Responder actions (Edit menu) run the same Command shortcuts through dispatch.
@(private)
run_action :: proc(self: rawptr, key: string, mods: window.Modifiers) {
	h := host_of(self)
	if h == nil {
		return
	}
	context = h.ctx
	if h.failed || h.bridge.in_delivery {
		return
	}
	resample(h)
	r := dispatch(h.panel, Event{kind = .Key, key = key, mods = mods}, h.bridge.clipboard)
	settle(h, r)
}

@(private)
act_copy :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	context = runtime.default_context()
	run_action(self, "c", {.Command})
}

@(private)
act_cut :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	context = runtime.default_context()
	run_action(self, "x", {.Command})
}

@(private)
act_paste :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	context = runtime.default_context()
	run_action(self, "v", {.Command})
}

@(private)
act_select_all :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	context = runtime.default_context()
	run_action(self, "a", {.Command})
}

@(private)
act_undo :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	context = runtime.default_context()
	run_action(self, "z", {.Command})
}

@(private)
act_redo :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	context = runtime.default_context()
	run_action(self, "z", {.Command, .Shift})
}

@(private)
swap_imp :: proc(cls: NS.Class, name: cstring, imp: rawptr) -> (orig: rawptr, ok: bool) {
	m := ObjC.class_getInstanceMethod(cls, ObjC.sel_registerName(name))
	if m == nil {
		return nil, false
	}
	orig = rawptr(ObjC.method_setImplementation(m, auto_cast imp))
	return orig, orig != nil
}

// window.Config.installer for the Text_Client key mode. The complete table is published only
// after every swap succeeded, so a failed install never leaves a half-populated table.
install_class :: proc(cls: NS.Class) -> bool {
	if ime.install(cls) != .None {
		return false
	}
	ok := true
	o: rawptr
	// The process-global table is written once, after every swap and addMethod succeeded: a
	// failing install never clobbers the table of a live class.
	loc: Saved_Imps
	loc.super_cls = ObjC.class_getSuperclass(cls)
	if o, ok = swap_imp(cls, "keyDown:", auto_cast wrap_key_down); !ok {return false}
	loc.key_down = Imp_Key_Down(o)
	if o, ok = swap_imp(cls, "doCommandBySelector:", auto_cast wrap_do_command); !ok {return false}
	loc.do_command = Imp_Do_Command(o)
	if o, ok = swap_imp(cls, "cancelOperation:", auto_cast wrap_cancel); !ok {return false}
	loc.cancel = Imp_Cancel(o)
	if o, ok = swap_imp(cls, "insertText:replacementRange:", auto_cast wrap_insert); !ok {return false}
	loc.insert = Imp_Insert(o)
	if o, ok = swap_imp(cls, "setMarkedText:selectedRange:replacementRange:", auto_cast wrap_mark); !ok {return false}
	loc.mark = Imp_Mark(o)
	if o, ok = swap_imp(cls, "unmarkText", auto_cast wrap_unmark); !ok {return false}
	loc.unmark = Imp_Unmark(o)
	add :: proc(cls: NS.Class, name: cstring, imp: rawptr, types: cstring) -> bool {
		return bool(ObjC.class_addMethod(cls, ObjC.sel_registerName(name), auto_cast imp, types))
	}
	ok = add(cls, "performKeyEquivalent:", auto_cast key_equivalent, "B@:@")
	ok = add(cls, "copy:", auto_cast act_copy, "v@:@") && ok
	ok = add(cls, "cut:", auto_cast act_cut, "v@:@") && ok
	ok = add(cls, "paste:", auto_cast act_paste, "v@:@") && ok
	ok = add(cls, "selectAll:", auto_cast act_select_all, "v@:@") && ok
	ok = add(cls, "undo:", auto_cast act_undo, "v@:@") && ok
	ok = add(cls, "redo:", auto_cast act_redo, "v@:@") && ok
	if !ok {
		return false // nothing is published
	}
	loc.ready = true
	saved = loc
	return true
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
