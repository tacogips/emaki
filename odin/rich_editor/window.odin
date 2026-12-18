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

Client :: struct {
	user:     rawptr,
	viewport: proc(user: rawptr, metrics: window.Metrics, active: bool) -> Viewport,
	notify:   proc(user: rawptr, result: Result),
	media:    rp.Media_Provider,
	delegate: Delegate, // zero-disabled ordered (retained) delegate; see ordered.odin
}

SLOT_FREE :: u32(0)
SLOT_PENDING :: u32(1)
SLOT_OK :: u32(2)
SLOT_ERR :: u32(3)

TICK_INTERVAL :: 0.02
CLOSE_WAIT_NS :: i64(3_000_000_000)

@(private)
Host_Slot :: struct {
	state:     u32, // atomic; written last by the completion block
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
	Text_Painter,
	Painter,
	Bridge, // bridge_init succeeded: its queue and session need bridge_destroy
	Session, // the session is attached to the view: detach before destroying it
	Delegate, // ordered delegate init entered: staged shutdown owed at teardown
}

@(private)
Host :: struct {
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
	session:      ^Reading_Session, // borrowed run-owned finite session, nil for ordinary runs
	configure_err: Error, // last configure outcome seen by resample
	// Ordered (retained) delegate state; inert for plain clients.
	surface_epoch:     u64,
	pending_resample:  bool,
	retained_renderer: ^gm.Renderer,
	run_id:            u64,
	ord_stage:         Ord_Stage,
	ord_ticket:        Frame_Ticket,
	ord_has:           bool,
	ord_slot:          int,
	pair_open:         bool,
	pair_seq:          u32,
	pair_ticket:       Frame_Ticket,
	pair_has:          bool,
	disp_valid:        bool,
	disp_seq:          u32,
	disp_committed:    bool,
	disp_ticket:       Frame_Ticket,
	disp_has:          bool,
	deleg_dead:        bool,
	released:          bool,
	ord_discarded:     bool,
	ord_snap_seen:     bool,
	ord_snap_frozen:   bool,
	ord_snap_finished: u32,
	ord_snap_submitted: u32,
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
run_window_impl :: proc(p: ^Panel, config: window.Config, client: Client, read_key: Reading_Handler, sess: ^Reading_Session, outcome: ^Window_Outcome = nil) -> (window.Result, Error) {
	if delegate_enabled(client.delegate) {
		if read_key != nil || sess != nil {
			if outcome != nil {
				outcome^ = {status = .Invalid, result = {failure = .Bad_Config}, host_err = .Invalid}
			}
			return window.Result{failure = .Bad_Config}, .Invalid
		}
		return run_ordered_entry(p, config, client, outcome)
	}
	if p == nil || !p.ready || client.viewport == nil {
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
	h.read_key = read_key
	h.session = sess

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
		close   = host_close,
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
		// A completion that never arrived still points into the host: keep it allocated.
		// Finite quarantine additionally keeps the panel pinned (reading
		// disabled) so no dependent storage can be destroyed under it.
		p.reading = false
		if sess != nil {
			sess.quarantined = true
			return result, .GPU
		}
		p.adapters -= 1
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
	wake := ordered_display_wake(h, h.panel.vp_valid, h.panel.dirty, r.redraw) if is_ordered(h) else display_wake(&h.frames, h.panel.vp_valid, h.panel.dirty, r.redraw)
	if h.win != nil && wake {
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
	if h.win != nil && (ordered_display_wake(h, h.panel.vp_valid, h.panel.dirty, r.redraw) if is_ordered(h) else display_wake(&h.frames, h.panel.vp_valid, h.panel.dirty, r.redraw)) {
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
	h.retained_renderer = renderer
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
	if delegate_enabled(h.client.delegate) && h.client.delegate.init != nil {
		h.up += {.Delegate} // init entered: staged shutdown is owed even on partial failure
		if derr := h.client.delegate.init(h.client.delegate.user, &h.painter, renderer); derr != .None {
			h.err = derr
			h.failed = true
			return false
		}
	}
	if h.read_key == nil && !host_bind(h, Screen{user = h, to_screen = screen_of_window, from_screen = window_of_screen}, production_clipboard(h), rawptr(native.view)) {
		return false
	}
	if !intrinsics.objc_send(bool, (^NS.Object)(native.window), "makeFirstResponder:", (^NS.Object)(native.view)) {
		h.err = .Native
		h.failed = true
		return false
	}
	if h.session != nil || (is_ordered(h) && h.client.delegate.on_service != nil) {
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
	if is_ordered(h) {
		h.bridge.guard_host = h // geometry guard installed before ime.attach, kept through detach
	}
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
	if h.failed {
		return
	}
	if is_ordered(h) {
		h.metrics = metrics
		h.have_metrics = true
		if h.surface_epoch == max(u64) {
			fail(h, .Overflow)
			return
		}
		h.surface_epoch += 1
		h.pending_resample = true
		if h.busy || (h.win != nil && h.win.in_draw) {
			return // before resample, timer manipulation, notifications or display requests
		}
		h.pending_resample = false
		resample(h)
		if !h.failed && ordered_display_wake(h, h.panel.vp_valid, h.panel.dirty, true) {
			window.request_display(w)
		}
		timer_ensure(h)
		return
	}
	defer timer_ensure(h)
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
	if is_ordered(h) {
		h.active = active
		if h.surface_epoch == max(u64) {
			fail(h, .Overflow)
			return
		}
		h.surface_epoch += 1
		h.pending_resample = true
		if h.busy || (h.win != nil && h.win.in_draw) {
			return
		}
		h.pending_resample = false
		resample(h)
		return
	}
	when TRACE_READING {
		if !active {trace_focus_loss(h.session, w)}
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
	if ordered_blocked(h) {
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
	if ordered_blocked(h) {
		return
	}
	resample(h)
	r := dispatch(h.panel, Event{kind = .Scroll, x = e.x, y = e.y, dy = e.dy, precise = e.precise, mods = e.modifiers}, h.bridge.clipboard)
	settle(h, r)
}

// ---------------------------------------------------------------------------
// Draw and completion

slot_complete :: proc "c" (user: rawptr, cmd: ^gm.Command) {
	context = runtime.default_context()
	s := (^Host_Slot)(user)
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
	hs^ = {}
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
				if rp.abort(&h.painter, hs.frame) != .None {
					h.leaked = true
				}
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
				settled_ok = false
				h.leaked = true
				fail(h, .Paint)
			}
		}
		res := frames_complete(&h.frames, i, hs.inc)
		retire_slot(h, i)
		if res == .Done {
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
				if rp.abort(&h.painter, hs.frame) != .None {
					h.leaked = true
					fail(h, .Paint)
				}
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
		if h.session != nil {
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
		if h.session != nil && frames_occupied(&h.frames) == 0 {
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
	frame, gen, err := encode_frame(h.panel, &h.painter, f.command_buffer, f.pass, logical, h.client.media)
	if err != .None {
		blk->release()
		frames_cancel(&h.frames, idx)
		if err == .Busy {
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
		if rp.abort(&h.painter, frame) != .None {
			h.leaked = true
		}
		blk->release()
		frames_cancel(&h.frames, idx)
		fail(h, .Overflow)
		return false
	}
	hs.frame = frame
	hs.has_frame = true
	hs.gen = gen
	hs.inc = h.frames.slots[idx].inc
	hs.epoch = sess_epoch
	hs.seq = f.sequence
	hs.block = blk
	intrinsics.atomic_store_explicit(&hs.state, SLOT_PENDING, .Release)
	if !gm.on_complete(f.command_buffer, blk) {
		// Both arguments were validated before publishing; fail closed and
		// reject the draw so the buffer never commits without our handler.
		if rp.abort(&h.painter, frame) != .None {
			h.leaked = true
		}
		_ = frames_confirm(&h.frames, idx, hs.inc)
		_ = frames_complete(&h.frames, idx, hs.inc)
		retire_slot(h, idx)
		fail(h, .GPU)
		return false
	}
	if h.session != nil {
		session_on_encode(&h.session.state, Session_Ticket{epoch = sess_epoch, gen = gen, inc = hs.inc, seq = f.sequence})
	}
	return true
}

host_close :: proc(w: ^window.Window, user: rawptr, native: window.Native, reason: window.Reason) {
	h := (^Host)(user)
	NS.scoped_autoreleasepool()
	if h.session != nil {
		// Freeze progress first; no close-time credit is ever granted here.
		h.session.frozen = true
		h.session.close_hooks += 1
		h.session.close_reason = reason
		if reason == .Native_Closed && !h.session.state.closed {
			session_latch_at(h.session, .Interrupted, "close_native")
		}
	}
	if h.panel != nil && h.panel.media_attached && h.panel.media_observer.closing != nil {
		h.panel.busy += 1
		h.panel.media_observer.closing(h.panel.media_observer.user)
		h.panel.busy -= 1
	}
	frames_close(&h.frames)
	timer_invalidate(h)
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
	if frames_drained(&h.frames) {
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
	if is_ordered(h) {
		if h.pending_resample {return true}
		if h.client.delegate.on_service != nil {return true}
	}
	if h.session != nil && !h.session.frozen && !h.session.state.failed && !h.session.state.closed {return true}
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
	if h.win == nil || h.busy || h.win.in_draw || h.win.depth > 0 || !h.win.callbacks || h.frames.closing || h.panel == nil || h.panel.busy != 0 || h.bridge.in_delivery {
		return
	}
	h.busy = true
	defer h.busy = false
	skip_rest := false
	if is_ordered(h) {
		drain_slots_ordered(h)
		skip_rest = ordered_service_offer(h)
	} else {
		drain_slots(h)
		reconcile_now(h)
		if h.session != nil {
			session_service(h)
		}
	}
	before := h.panel.generation
	if !skip_rest && !h.failed && !h.frames.closing && h.panel != nil && h.panel.media_attached && h.panel.media_observer.service != nil {
		fail_on(h, service_media(h.panel, h.panel.media_observer.user))
	}
	if !skip_rest && !h.failed && h.win != nil {
		if h.session != nil {
			waiting := !h.session.frozen && !h.session.state.failed && !h.session.state.closed
			// Gekko pairs `.Waiting` with dirty=true, but a parked window
			// is not queued: only request_display clears `.Waiting`. Check
			// queue state before display_wake so a suppressed wake never
			// consumes `deferred`.
			queued := (h.win.dirty && h.win.frame_deferral != .Waiting) || h.win.deferred_display
			if waiting && !queued {
				if display_wake(&h.frames, h.panel.vp_valid, h.panel.dirty, h.panel.generation != before) {
					window.request_display(h.win)
				}
			}
		} else if (ordered_display_wake(h, h.panel.vp_valid, h.panel.dirty, h.panel.generation != before) if is_ordered(h) else display_wake(&h.frames, h.panel.vp_valid, h.panel.dirty, h.panel.generation != before)) {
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
	if !timer_needed(h) {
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
	if h.native.view == nil || h.native.window == nil || !h.have_metrics {
		return {}, false
	}
	b := intrinsics.objc_send(NS.Rect, (^NS.Object)(h.native.view), "bounds")
	u, v, ok := window.from_top_left(f64(r.x), f64(r.y + r.h), f64(b.origin.x), f64(b.origin.y), h.metrics.width, h.metrics.height)
	if !ok {
		return {}, false
	}
	local := NS.Rect{origin = {NS.Float(u), NS.Float(v)}, size = {NS.Float(r.w), NS.Float(r.h)}}
	win_r := intrinsics.objc_send(NS.Rect, (^NS.Object)(h.native.view), "convertRect:toView:", local, (^NS.Object)(nil))
	scr := intrinsics.objc_send(NS.Rect, (^NS.Object)(h.native.window), "convertRectToScreen:", win_r)
	return ime.Rect{f64(scr.origin.x), f64(scr.origin.y), f64(scr.size.width), f64(scr.size.height)}, true
}

// Inverse for hit testing: screen point to top-left window points.
@(private)
window_of_screen :: proc(user: rawptr, p: ime.Point) -> (rl.Point, bool) {
	h := (^Host)(user)
	if h.native.view == nil || h.native.window == nil || !h.have_metrics {
		return {}, false
	}
	scr := NS.Rect{origin = {NS.Float(p.x), NS.Float(p.y)}, size = {0, 0}}
	win_r := intrinsics.objc_send(NS.Rect, (^NS.Object)(h.native.window), "convertRectFromScreen:", scr)
	loc := intrinsics.objc_send(NS.Rect, (^NS.Object)(h.native.view), "convertRect:fromView:", win_r, (^NS.Object)(nil))
	b := intrinsics.objc_send(NS.Rect, (^NS.Object)(h.native.view), "bounds")
	x, y, ok := window.to_top_left(f64(loc.origin.x), f64(loc.origin.y), f64(b.origin.x), f64(b.origin.y), h.metrics.width, h.metrics.height)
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
	if ordered_blocked(h) {
		return
	}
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
	if ordered_blocked(h) {
		return
	}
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
	if ordered_blocked(h) {
		return
	}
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
	if ordered_blocked(h) {
		return
	}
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
	if ordered_blocked(h) {
		return
	}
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
		if ordered_blocked(h) {
			return
		}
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
		if ordered_blocked(h) {
			return false
		}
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
	if ordered_blocked(h) {
		return
	}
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
