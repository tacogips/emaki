#+build darwin
package rich_editor

// Finite reading sessions: consume a bounded sequence of Reading_Key actions,
// crediting exactly one settled presentation before each key and one final
// presentation before an explicit close. See tests/reading_session/design.md.
// The pure Session_* procedures below are the production owner decisions: the
// window adapter (window.odin) and the Quint replay adapter drive exactly
// these transitions. Theorem scope is tests/reading_session/Session.lean.

import "core:time"
import NS "core:sys/darwin/Foundation"
import rp "../rich_paint"
import window "../../vendor/gekko/window"

Reading_Session_Status :: enum {
	Incomplete,
	Success,
	Invalid,
	Busy,
	Allocation,
	Handler,
	Timeout,
	Interrupted,
	Overflow,
	Host_Error,
	Device,
	Unsafe,
}

Reading_Session_Result :: struct {
	status:                     Reading_Session_Status,
	err:                        Error,
	ok, safe:                   bool,
	actions, presentations:     u32,
	last_sequence:              u32,
	last_generation:            u64,
}

SESSION_MAX_KEYS :: 256
SESSION_MAX_TITLE :: 4096
SESSION_MAX_TIMEOUT_MS :: 60000

Session_Ticket :: struct {
	epoch: u32,
	gen:   u64,
	inc:   u64,
	seq:   u32,
}

Session_State :: struct {
	n:                    u32,
	cursor:               u32,
	credits:              u32,
	epoch:                u32,
	last_seq:             u32,
	last_gen:             u64,
	closed:               bool, // close intent latched (Lean `closed`)
	failed:               bool,
	latest:               Session_Ticket,
	retired:              Session_Ticket,
}

Session_Sample :: struct {
	latest:    Session_Ticket,
	retired:   Session_Ticket,
	live_gen:  u64,
	submitted: u32,
	finished:  u32,
	completed: u32,
	errors:    u32,
	stable:    bool,
	drained:   bool,
	clean:     bool,
	active:    bool, // actual native focus; evidence only, never a precondition
	eligible:  bool, // unattended eligibility: inert process, window and delivery
	fatal:     bool,
}

// Observed inputs of the unattended-eligibility decision. Every field is a
// fact read from Gekko or the host at a service point; none is synthesized.
Inert_Observation :: struct {
	observed:        bool, // the owned native handle and dispatch state were read
	process_inert:   bool, // accessory, inactive, no loop, no key or visible window
	service_active:  bool, // the matching unattended service delivery is on the stack
	depth_zero:      bool, // dispatch and draw depth zero, outside draw
	visible:         bool,
	key:             bool,
	main:            bool,
	effective_focus: bool, // Gekko's native effective focus
	host_active:     bool, // the host's focus-hook record
	panel_focused:   bool,
}

Inert_Verdict :: enum {
	Unobserved, // eligibility not established yet; wait within the deadline
	Eligible,
	Violated, // an inertness input failed; latched for the rest of the run
}

// Pure decision. A violated safety input wins over missing observations; a
// missing observation can never establish eligibility.
@(private)
session_inert_decide :: proc(o: Inert_Observation) -> Inert_Verdict {
	if o.visible || o.key || o.main || o.effective_focus || o.host_active || o.panel_focused {
		return .Violated
	}
	if o.observed && !o.process_inert {
		return .Violated
	}
	if !o.observed || !o.service_active || !o.depth_zero {
		return .Unobserved
	}
	return .Eligible
}

Session_Decision :: enum {
	None,
	Dispatch_Key,
	Request_Close,
	Failed,
}

@(private)
session_ticket_equal :: proc(a, b: Session_Ticket) -> bool {
	return a.epoch == b.epoch && a.gen == b.gen && a.inc == b.inc && a.seq == b.seq
}

// Mirrors `eligible` in Session.lean exactly.
@(private)
session_eligible :: proc(s: Session_State, x: Session_Sample) -> bool {
	return(
		x.stable && x.drained && x.clean && x.eligible &&
		session_ticket_equal(x.latest, x.retired) &&
		x.retired.epoch == s.epoch &&
		x.retired.gen == x.live_gen &&
		x.retired.inc != 0 &&
		s.last_seq < x.retired.seq &&
		x.retired.seq == x.submitted &&
		x.finished == x.submitted &&
		x.completed == x.submitted &&
		x.errors == 0 \
	)
}

session_init_state :: proc(s: ^Session_State, n: u32) -> bool {
	if n > SESSION_MAX_KEYS {
		return false
	}
	s^ = Session_State{n = n}
	return true
}

// A newly encoded attempt supersedes the latest-ticket view. The retirement
// candidate is preserved but cannot be credited while it differs from latest.
session_on_encode :: proc(s: ^Session_State, t: Session_Ticket) {
	if s.failed || s.closed || t.inc == 0 {
		return
	}
	s.latest = t
}

// A successful retirement becomes the candidate only when it is not older
// than the current candidate: a late older completion cannot erase a newer
// candidate. A failed execution is a device error and wins over everything.
session_on_retire :: proc(s: ^Session_State, t: Session_Ticket, ok: bool) {
	if t.inc == 0 || s.failed {
		return
	}
	if !ok {
		s.failed = true // a late device error vetoes even provisional close
		return
	}
	if s.closed {
		return
	}
	if s.retired.inc == 0 || s.retired.seq <= t.seq {
		s.retired = t
	}
}

// An abandoned attempt invalidates its own candidate and nothing else.
session_on_abandon :: proc(s: ^Session_State, t: Session_Ticket) {
	if session_ticket_equal(s.retired, t) {
		s.retired = {}
	}
}

// New published geometry: advance the epoch even for an equal generation and
// discard the candidate. An in-flight attempt is never retagged.
session_invalidate :: proc(s: ^Session_State) {
	if s.failed || s.closed {
		return
	}
	if s.epoch == max(u32) {
		s.failed = true
		return
	}
	s.epoch += 1
	s.retired = {}
}

// Native close / interruption before close intent is absorbing failure.
@(private)
session_stop :: proc(s: ^Session_State) {
	if !s.closed {
		s.failed = true
	}
}

// Decide once after a whole drain batch. Mirrors `step`/`spend` in
// Session.lean: fatal evidence fails before progress, an ineligible sample
// changes nothing, and an eligible sample reserves its credit immediately
// (a rejected handler therefore leaves credits one ahead of cursor).
session_observe :: proc(s: ^Session_State, x: Session_Sample) -> Session_Decision {
	if s.failed {
		return .Failed
	}
	if x.fatal || x.errors != 0 {
		s.failed = true
		return .Failed
	}
	if s.closed {
		return .None
	}
	if !session_eligible(s^, x) {
		return .None
	}
	if s.credits == max(u32) || x.retired.seq == max(u32) {
		s.failed = true
		return .Failed
	}
	s.credits += 1
	s.last_seq = x.retired.seq
	s.last_gen = x.retired.gen
	s.retired = {}
	if s.cursor == s.n {
		s.closed = true
		return .Request_Close
	}
	return .Dispatch_Key
}

// Complete a reserved dispatch. Success advances cursor and epoch and
// discards the candidate; failure latches without counting the key. A
// successful callback counts even when an interruption latched during it
// (the Lean `spend` records reservation and outcome atomically); the latch
// then authorizes no further work, but the callback itself is not erased.
session_key_done :: proc(s: ^Session_State, ok: bool) -> bool {
	if s.closed {
		return false
	}
	if !ok {
		s.failed = true
		return true
	}
	if s.cursor >= s.n || s.epoch == max(u32) {
		s.failed = true
		return true
	}
	s.cursor += 1
	s.epoch += 1
	s.retired = {}
	return true
}

// Scalar preflight shared by the entry point and the differential vectors.
// Returns (status, err); status Incomplete with err None means acceptable.
@(private)
session_args_check :: proc(
	title_len: int,
	n_keys: int,
	timeout_ms: u32,
	handler_nil: bool,
	keys_wellformed: bool,
) -> (
	Reading_Session_Status,
	Error,
) {
	if handler_nil {
		return .Invalid, .Invalid
	}
	if title_len < 0 || title_len > SESSION_MAX_TITLE {
		return .Invalid, .Invalid
	}
	if n_keys < 0 {
		return .Invalid, .Invalid
	}
	if n_keys > SESSION_MAX_KEYS {
		return .Overflow, .Overflow
	}
	if timeout_ms == 0 || timeout_ms > SESSION_MAX_TIMEOUT_MS {
		return .Invalid, .Invalid
	}
	if !keys_wellformed {
		return .Invalid, .Invalid
	}
	return .Incomplete, .None
}

// ---------------------------------------------------------------------------
// Run-owned session context (borrowed by Host through return only)

@(private)
Session_Cause :: enum {
	None,
	Handler,
	Timeout,
	Interrupted,
	Host,
	Device,
}

@(private)
Reading_Session :: struct {
	trace:                  Reading_Trace,
	state:                  Session_State,
	keys:                   [SESSION_MAX_KEYS]Reading_Key,
	handler:                Reading_Handler,
	user:                   rawptr,
	budget_ns:              i64,
	start:                  time.Tick,
	cause:                  Session_Cause,
	latch_site:             string, // static label of the first latch; trace evidence only
	seen_active:            bool, // legacy interactive focus gate; unused when unattended
	seen_eligible:          bool, // unattended eligibility was established once
	ever_focus:             bool, // actual focus of any kind was ever observed (evidence)
	services:               u32, // positive unattended service observations
	path:                   window.Present_Path, // Gekko's observed real target
	inert_violated:         bool, // latched safety violation, retained through teardown
	frozen:                 bool,
	close_hooks:            int,
	close_reason:           window.Reason,
	painter_destroy_failed: bool,
	drained_final:          bool,
	host_err:               Error,
	host_failed:            bool,
	leaked:                 bool,
	up_remaining:           bool,
	quarantined:            bool,
	gpu_failed_final:       u32,
	timed_out:              bool,
}

@(private)
session_expired :: proc(sess: ^Reading_Session) -> bool {
	return time.tick_since(sess.start) >= time.Duration(sess.budget_ns)
}

@(private)
session_latch_at :: proc(sess: ^Reading_Session, cause: Session_Cause, site: string) {
	if sess.cause == .None {
		sess.cause = cause
		sess.latch_site = site
	}
	sess.state.failed = true
}

@(private)
session_latch :: proc(sess: ^Reading_Session, cause: Session_Cause) {
	session_latch_at(sess, cause, "latch")
}

// Map the terminal snapshot to the public result. Safety is computed
// independently of the first cause: any unproven release, GPU execution
// error or drain timeout is Unsafe even when another cause came first.
@(private)
session_finish :: proc(
	sess: ^Reading_Session,
	result: window.Result,
	live_gen: u64,
	live_dirty: bool,
) -> Reading_Session_Result {
	st := sess.state
	r := Reading_Session_Result {
		err             = sess.host_err,
		actions         = st.cursor,
		presentations   = st.credits,
		last_sequence   = st.last_seq,
		last_generation = st.last_gen,
	}
	unsafe :=
		sess.quarantined || sess.leaked || sess.up_remaining || !sess.drained_final || sess.painter_destroy_failed ||
		sess.gpu_failed_final > 0 || result.gpu.failed > 0 ||
		result.gpu.finished != result.gpu.submitted ||
		u64(result.gpu.completed) + u64(result.gpu.failed) != u64(result.gpu.finished) ||
		result.failure == .Gpu || result.failure == .Drain_Timeout
	if unsafe {
		r.status = .Unsafe
		if r.err == .None {
			r.err = .GPU
		}
		return r
	}
	r.safe = true
	timely := !sess.timed_out && !session_expired(sess)
	success :=
		sess.cause == .None && !st.failed && st.closed &&
		st.cursor == st.n && st.credits == st.n + 1 &&
		sess.close_hooks == 1 && sess.close_reason == .Requested &&
		sess.host_err == .None && !sess.host_failed &&
		result.failure == .None && result.reason == .Requested &&
		result.gpu.settled && result.gpu.submitted == st.last_seq &&
		st.last_gen == live_gen && !live_dirty
	if success && timely {
		r.status = .Success
		r.ok = true
		return r
	}
	if success {
		r.status = .Timeout
		return r
	}
	switch sess.cause {
	case .Handler:
		r.status = .Handler
	case .Timeout:
		r.status = .Timeout
	case .Interrupted:
		r.status = .Interrupted
	case .Device:
		r.status = .Device
	case .Host:
		r.status = .Host_Error
	case .None:
		if result.failure == .Renderer ||
		   (result.failure == .Command_Buffer && result.gpu.submitted == 0) ||
		   (sess.host_err == .GPU && result.gpu.submitted == 0 && result.failure == .None) ||
		   (sess.host_err == .GPU && result.failure == .Init_Rejected) {
			r.status = .Device
			if r.err == .None {
				r.err = .GPU
			}
		} else if sess.host_err == .Allocation {
			r.status = .Allocation
		} else if sess.host_err == .Overflow {
			r.status = .Overflow
		} else if sess.host_err != .None {
			r.status = .Host_Error
		} else if result.failure != .None {
			r.status = .Host_Error
			r.err = .GPU
		} else {
			r.status = .Incomplete
		}
	}
	return r
}

// One main-thread owner supplies stable panel, allocator and backing memory,
// title, handler context, callback code and provider context through return.
// The handler receives `user`; the media draw receives `media.user`.
// Six-argument calls remain valid: a nil draw leaves media slots empty even
// with a non-nil media.user. Never attach a media observer during the call.
run_reading_session :: proc(
	p: ^Panel,
	title: string,
	user: rawptr,
	handler: Reading_Handler,
	keys: []Reading_Key,
	timeout_ms: u32,
	media := rp.Media_Provider{},
) -> Reading_Session_Result {
	r := Reading_Session_Result{status = .Invalid, err = .Invalid, safe = true}
	if p == nil {
		return r
	}
	if !bool(NS.Thread.isMainThreadStatic()) {
		return r // check affinity before touching panel fields
	}
	if !p.ready {
		return r
	}
	wellformed := true
	if len(keys) > 0 {
		if raw_data(keys) == nil {
			wellformed = false
		} else {
			for k in keys {
				if int(k) < 0 || int(k) > int(Reading_Key.Cancel) {
					wellformed = false
				}
			}
		}
	}
	st, err := session_args_check(len(title), len(keys), timeout_ms, handler == nil, wellformed)
	if st != .Incomplete {
		r.status = st
		r.err = err
		return r
	}
	if p.busy != 0 || p.adapters != 0 || p.focused || p.comp.active || p.dragging || p.media_attached {
		r.status = .Busy
		r.err = .Busy
		return r
	}
	if !generation_ok(p) {
		r.status = .Overflow
		r.err = .Overflow
		return r
	}
	sess: Reading_Session
	_ = session_init_state(&sess.state, u32(len(keys)))
	for k, i in keys {
		sess.keys[i] = k
	}
	sess.handler = handler
	sess.user = user
	sess.drained_final = true // no frames exist until the adapter encodes
	sess.budget_ns = i64(timeout_ms) * 1_000_000
	sess.start = time.tick_now()
	result, _ := run_window_impl(
		p,
		{title = title, width = 820, height = 720, unattended = true},
		{user = user, viewport = reading_viewport, media = media},
		handler,
		&sess,
	)
	finished := session_finish(&sess, result, p.generation, p.dirty)
	when TRACE_READING {
		trace_result(&sess, result)
	}
	return finished
}

// Read-only observation of the owned window, dispatch state and process.
// Uses only Gekko's pinned observation procedures on the borrowed handle.
@(private)
session_observe_inert :: proc(h: ^Host, w: ^window.Window) -> Inert_Observation {
	o: Inert_Observation
	if w == nil || h.win != w || window.native_window(w) == nil {
		return o
	}
	ws := window.unattended_window_state(w)
	ds := window.unattended_dispatch_state(w)
	o = {
		observed        = true,
		process_inert   = window.unattended_process_inert(),
		service_active  = ds.service_active,
		depth_zero      = ds.depth == 0 && ds.draw_depth == 0 && !ds.in_draw,
		visible         = ws.visible,
		key             = ws.key,
		main            = ws.main,
		effective_focus = window.focus_state(w).effective,
		host_active     = h.active,
		panel_focused   = h.panel != nil && h.panel.focused,
	}
	return o
}

// The single finite decision point, called from service_tick after the
// whole drain/reconcile batch and outside draw. Order: host/device and
// settlement failures, stopped/native close or interruption, deadline,
// then progress. A tick is an opportunity to drain, never evidence.
@(private)
session_service :: proc(h: ^Host) {
	sess := h.session
	w := h.win
	if sess == nil || w == nil || sess.frozen {
		return
	}
	if w.in_draw || w.depth > 0 || !w.callbacks {
		return // never decide inside Gekko draw/dispatch (mirrors service_tick)
	}
	if h.failed || sess.state.failed {
		// Fail closed: a latched failure without fail() (epoch/cursor
		// overflow, post-handler pin loss) still owes the live window a
		// close; the service timer stops once failed.
		if !w.stopped {
			window.request_close(w)
		}
		if !sess.state.closed && sess.cause == .None {
			if h.err == .Allocation || h.err == .Overflow {
				// Preserve the allocation/overflow classification:
				// leave cause None so session_finish maps host_err
				// to .Allocation/.Overflow instead of .Host_Error.
			} else {
				sess.cause = .Host
				if window.gpu_snapshot(w).failed > 0 {
					sess.cause = .Device
				}
			}
		}
		return
	}
	snap := window.gpu_snapshot(w)
	if snap.failed > 0 {
		session_latch_at(sess, .Device, "service_device")
		window.request_close(w)
		return
	}
	if w.stopped || w.phase != .Live {
		if !sess.state.closed {
			session_latch_at(sess, .Interrupted, "service_stopped")
		}
		return
	}
	if session_expired(sess) {
		when TRACE_READING {
			sess.trace.deadline = {true, window.focus_state(w), w.metrics_stale, w.dirty, w.deferred_display}
		}
		sess.timed_out = true
		if h.unattended {
			// A deadline that wins first still records positive evidence
			// of an inert window; focus is only ever observed here.
			obs := session_observe_inert(h, w)
			if obs.observed {
				sess.services += 1
			}
			if obs.effective_focus || obs.host_active || obs.panel_focused || obs.key || obs.main {
				sess.ever_focus = true
			}
		}
		session_latch_at(sess, .Timeout, "service_timeout")
		window.request_close(w)
		return
	}
	eligible := false
	if h.unattended {
		// Unattended: eligibility is observed, never granted. Actual focus
		// stays false and is only evidence; h.active is never assigned here.
		obs := session_observe_inert(h, w)
		if obs.observed {
			sess.services += 1
			sess.path = window.unattended_target(w).path
		}
		if obs.effective_focus || obs.host_active || obs.panel_focused || obs.key || obs.main {
			sess.ever_focus = true
		}
		switch session_inert_decide(obs) {
		case .Violated:
			sess.inert_violated = true
			session_latch_at(sess, .Interrupted, "inert_violation")
			window.request_close(w)
			return
		case .Unobserved:
			return // never wait for focus; the deadline keeps running
		case .Eligible:
			eligible = true
			if !sess.seen_eligible {
				sess.seen_eligible = true
				resample(h)
				if h.failed || sess.state.failed || sess.frozen {
					if !sess.frozen && !w.stopped {
						window.request_close(w)
					}
					return
				}
			}
		}
	} else if !sess.seen_active {
		// Gekko re-reads key/responder from the native objects on every
		// focus sync, so its published state is ground truth even when
		// the hook delivery itself was lost or deferred while busy.
		if window.focus_state(w).effective {
			sess.seen_active = true
			h.active = true
			resample(h)
			if h.failed || sess.state.failed || sess.frozen {
				if !sess.frozen && !w.stopped {
					window.request_close(w)
				}
				return
			}
		} else {
			// The platform owns activation. A background session must never
			// take focus from another application on a service tick.
			return // wait for first active focus; the deadline keeps running
		}
	} else if !h.active {
		return
	}
	when TEST_SERVICE_POINT {
		// Native test build only: act on the exact owned window after the
		// first handler returned and before another credit is spent.
		if h.unattended && service_point_run(h, w) {
			return
		}
	}
	cm, cok := window.current_metrics(w)
	sample := Session_Sample {
		latest    = sess.state.latest,
		retired   = sess.state.retired,
		live_gen  = h.panel.generation,
		submitted = snap.submitted,
		finished  = snap.finished,
		completed = snap.completed,
		errors    = snap.failed,
		stable    = cok && cm == h.metrics && !w.metrics_stale,
		drained   = frames_drained(&h.frames),
		clean     = !h.panel.dirty && h.panel.acked == h.panel.generation &&
			is_current(h.panel) && !h.frames.deferred && !w.dirty && !w.deferred_display,
		active    = h.active,
		eligible  = eligible || (!h.unattended && h.active),
		fatal     = h.failed,
	}
	decision := session_observe(&sess.state, sample)
	when TRACE_READING {
		if decision == .Dispatch_Key || decision == .Request_Close {
			i := sess.trace.count
			if i < len(sess.trace.records) {
				sess.trace.records[i] = {sample, h.panel.acked, sess.state.epoch, decision == .Request_Close, sess.path}
				sess.trace.count += 1
			}
		}
	}
	switch decision {
	case .Request_Close:
		window.request_close(w)
	case .Failed:
		if sess.cause == .None && h.err != .Allocation && h.err != .Overflow {
			sess.cause = .Host
		}
		window.request_close(w)
	case .Dispatch_Key:
		key := sess.keys[sess.state.cursor]
		err := invoke_reading_key(h, key)
		if err != .None {
			_ = session_key_done(&sess.state, false)
			session_latch_at(sess, .Handler, "handler_error")
			fail(h, err)
			return
		}
		_ = session_key_done(&sess.state, true)
		if sess.state.failed {
			if !w.stopped {
				window.request_close(w)
			}
			return // interruption or host failure latched inside the handler
		}
		if session_expired(sess) {
			sess.timed_out = true
			session_latch_at(sess, .Timeout, "post_handler_timeout")
			window.request_close(w)
			return
		}
		// Revalidate liveness after the handler before demanding display:
		// the callback may have interrupted, failed, closed or lost the pin.
		if h.failed || sess.frozen || h.win != w || w.stopped || w.phase != .Live ||
		   h.panel == nil || !h.panel.ready || h.panel.adapters == 0 {
			if !sess.state.closed {
				cause := Session_Cause.Host if (h.failed || h.panel == nil || h.panel.adapters == 0) else Session_Cause.Interrupted
				session_latch_at(sess, cause, "post_handler")
			}
			if !w.stopped {
				window.request_close(w)
			}
			return
		}
		// Demand one fresh display even when the generation is unchanged
		// (a no-op key still needs its own settled presentation), unless a
		// display is already queued in the window. A `.Waiting` window is
		// parked, not queued, and display_wake must not consume `deferred`
		// when the wake is suppressed.
		display_queued := (w.dirty && w.frame_deferral != .Waiting) || w.deferred_display
		if !display_queued {
			if display_wake(&h.frames, h.panel.vp_valid, h.panel.dirty, true) {
				window.request_display(w)
			}
		}
	case .None:
	}
}
