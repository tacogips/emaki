#+build darwin
#+test
package rich_editor

// Differential vectors for the finite reading session (design.md
// "Verification obligations"). The same numbered cases are proved against
// the Lean functions in tests/reading_session/Vectors.lean.fragment
// (concatenated after Session.lean by check.py) and modelled in
// tests/reading_session/session.qnt. Expected fields below are the vector
// oracle; production outputs are derived only from the session_* procs.

import "core:testing"
import "core:time"
import window "../../vendor/gekko/window"
import gtext "../../vendor/gekko/text"
import rp "../rich_paint"

vec_ticket :: proc(epoch: u32, gen: u64, inc: u64, seq: u32) -> Session_Ticket {
	return Session_Ticket{epoch = epoch, gen = gen, inc = inc, seq = seq}
}

// An otherwise-eligible sample for `s` at sequence `seq`.
vec_sample :: proc(s: Session_State, seq: u32, gen: u64 = 7, inc: u64 = 3) -> Session_Sample {
	t := vec_ticket(s.epoch, gen, inc, seq)
	return Session_Sample {
		latest = t, retired = t, live_gen = gen,
		submitted = seq, finished = seq, completed = seq, errors = 0,
		stable = true, drained = true, clean = true, active = true, fatal = false,
	}
}

vec_expect :: proc(
	t: ^testing.T,
	s: Session_State,
	cursor, credits, epoch, last_seq: u32,
	closed, failed: bool,
) {
	testing.expect_value(t, s.cursor, cursor)
	testing.expect_value(t, s.credits, credits)
	testing.expect_value(t, s.epoch, epoch)
	testing.expect_value(t, s.last_seq, last_seq)
	testing.expect_value(t, s.closed, closed)
	testing.expect_value(t, s.failed, failed)
}

// Run one observe (+ key_done when the vector has a key outcome) and compare.
vec_run :: proc(
	t: ^testing.T,
	s: ^Session_State,
	x: Session_Sample,
	handler_ok: bool,
	want_eligible: bool,
	want_decision: Session_Decision,
) {
	testing.expect_value(t, session_eligible(s^, x), want_eligible)
	d := session_observe(s, x)
	testing.expect_value(t, d, want_decision)
	if d == .Dispatch_Key {
		testing.expect_value(t, session_key_done(s, handler_ok), true)
	}
}

@(test)
session_vectors_progress :: proc(t: ^testing.T) {
	// 1: zero plan, first presentation closes (credits = n+1 = 1).
	{
		s: Session_State
		testing.expect(t, session_init_state(&s, 0))
		vec_run(t, &s, vec_sample(s, 1, 7, 1), true, true, .Request_Close)
		vec_expect(t, s, 0, 1, 0, 1, true, false)
	}
	// 2: one key accepted; epoch advances with the key.
	{
		s: Session_State
		testing.expect(t, session_init_state(&s, 1))
		vec_run(t, &s, vec_sample(s, 1), true, true, .Dispatch_Key)
		vec_expect(t, s, 1, 1, 1, 1, false, false)
	}
	// 3: mid-plan at the 256 bound.
	{
		s := Session_State{n = 256, cursor = 255, credits = 255, epoch = 9, last_seq = 41}
		vec_run(t, &s, vec_sample(s, 42), true, true, .Dispatch_Key)
		vec_expect(t, s, 256, 256, 10, 42, false, false)
	}
	// 4: final presentation at the 256 bound closes with credits = 257.
	{
		s := Session_State{n = 256, cursor = 256, credits = 256, epoch = 10, last_seq = 42}
		vec_run(t, &s, vec_sample(s, 43), true, true, .Request_Close)
		vec_expect(t, s, 256, 257, 10, 43, true, false)
	}
	// 19: rejected handler consumes its prerequisite, does not count the key.
	{
		s: Session_State
		testing.expect(t, session_init_state(&s, 2))
		vec_run(t, &s, vec_sample(s, 5), false, true, .Dispatch_Key)
		vec_expect(t, s, 0, 1, 0, 5, false, true)
	}
	// A successful callback counts even when interruption latched during it;
	// no further work follows (service checks `failed` after key_done).
	{
		s: Session_State
		testing.expect(t, session_init_state(&s, 2))
		x := vec_sample(s, 1)
		testing.expect_value(t, session_observe(&s, x), Session_Decision.Dispatch_Key)
		s.failed = true // interruption latched inside the handler
		testing.expect_value(t, session_key_done(&s, true), true)
		vec_expect(t, s, 1, 1, 1, 1, false, true)
	}
}

@(test)
session_vectors_gates :: proc(t: ^testing.T) {
	base := Session_State{n = 2, epoch = 4, last_seq = 2}
	// 5-8: each boolean gate independently refuses without any change.
	for gate in 0 ..< 4 {
		s := base
		x := vec_sample(s, 3)
		switch gate {
		case 0: x.stable = false
		case 1: x.drained = false
		case 2: x.clean = false
		case 3: x.active = false
		}
		vec_run(t, &s, x, true, false, .None)
		vec_expect(t, s, 0, 0, 4, 2, false, false)
	}
	// 9: fatal evidence fails before progress (`eligible` itself ignores
	// `fatal`; the observe step refuses first, as in Lean `step`).
	{
		s := base
		x := vec_sample(s, 3)
		x.fatal = true
		vec_run(t, &s, x, true, true, .Failed)
		vec_expect(t, s, 0, 0, 4, 2, false, true)
	}
	// 10: a nonzero error count fails the session.
	{
		s := base
		x := vec_sample(s, 3)
		x.errors = 1
		vec_run(t, &s, x, true, false, .Failed)
		vec_expect(t, s, 0, 0, 4, 2, false, true)
	}
}

@(test)
session_vectors_stale :: proc(t: ^testing.T) {
	base := Session_State{n = 2, epoch = 4, last_seq = 2}
	none_stale :: proc(t: ^testing.T, s: Session_State, x: Session_Sample, epoch: u32) {
		testing.expect_value(t, session_eligible(s, x), false)
		ss := s
		testing.expect_value(t, session_observe(&ss, x), Session_Decision.None)
		vec_expect(t, ss, s.cursor, s.credits, epoch, s.last_seq, false, false)
	}
	// 11: latest differs from retired (a newer encode superseded it).
	{
		x := vec_sample(base, 3)
		x.latest.inc = 4
		none_stale(t, base, x, 4)
	}
	// 12: stale epoch after a resize (the mutation-control vector).
	{
		x := vec_sample(base, 3)
		x.latest.epoch = 3
		x.retired.epoch = 3
		none_stale(t, base, x, 4)
	}
	// 13: generation mismatch against the live panel.
	{
		x := vec_sample(base, 3)
		x.retired.gen = 8
		x.latest.gen = 8
		x.live_gen = 7
		none_stale(t, base, x, 4)
	}
	// 14: zero incarnation is absent evidence.
	{
		x := vec_sample(base, 3, 7, 0)
		none_stale(t, base, x, 4)
	}
	// 15: replay of the last credited sequence.
	{
		x := vec_sample(base, 2)
		none_stale(t, base, x, 4)
	}
	// 16: retired sequence ahead of submissions.
	{
		x := vec_sample(base, 3)
		x.submitted = 2
		x.finished = 2
		x.completed = 2
		none_stale(t, base, x, 4)
	}
	// 17: finished lags submitted.
	{
		x := vec_sample(base, 3)
		x.finished = 2
		none_stale(t, base, x, 4)
	}
	// 18: completed lags submitted.
	{
		x := vec_sample(base, 3)
		x.completed = 2
		none_stale(t, base, x, 4)
	}
	// 22: invalidation advances the epoch (and discards the candidate)
	// even at an unchanged generation, so the pre-resize sample is stale.
	{
		s := base
		s.retired = vec_ticket(4, 7, 3, 3)
		session_invalidate(&s)
		testing.expect_value(t, s.epoch, u32(5))
		testing.expect_value(t, s.retired.inc, u64(0))
		x := vec_sample(base, 3) // epoch 4 sample
		none_stale(t, s, x, 5)
	}
}

@(test)
session_vectors_traces :: proc(t: ^testing.T) {
	// 20: fence monotonicity over a trace: credit seq 3, invalidate,
	// credit seq 4 at the new epoch, then replay seq 4 (and the seq-3
	// epoch-0 sample) without progress.
	s: Session_State
	testing.expect(t, session_init_state(&s, 2))
	vec_run(t, &s, vec_sample(s, 3, 7, 1), true, true, .Dispatch_Key)
	vec_expect(t, s, 1, 1, 1, 3, false, false)
	session_invalidate(&s)
	stale3: Session_Sample
	{
		tt := vec_ticket(0, 7, 1, 3)
		stale3 = Session_Sample {
			latest = tt, retired = tt, live_gen = 7,
			submitted = 3, finished = 3, completed = 3,
		}
		stale3.stable = true
		stale3.drained = true
		stale3.clean = true
		stale3.active = true
	}
	testing.expect_value(t, session_observe(&s, stale3), Session_Decision.None)
	vec_expect(t, s, 1, 1, 2, 3, false, false)
	vec_run(t, &s, vec_sample(s, 4, 7, 2), true, true, .Dispatch_Key)
	vec_expect(t, s, 2, 2, 3, 4, false, false)
	replay4 := vec_sample(s, 4, 7, 2)
	testing.expect_value(t, session_eligible(s, replay4), false)
	testing.expect_value(t, session_observe(&s, replay4), Session_Decision.None)
	vec_expect(t, s, 2, 2, 3, 4, false, false)

	// 21: failure is absorbing across a later eligible observation.
	s2: Session_State
	testing.expect(t, session_init_state(&s2, 1))
	session_stop(&s2)
	good := vec_sample(Session_State{}, 1, 7, 1)
	testing.expect_value(t, session_observe(&s2, good), Session_Decision.Failed)
	vec_expect(t, s2, 0, 0, 0, 0, false, true)
	session_invalidate(&s2) // no-op once failed
	vec_expect(t, s2, 0, 0, 0, 0, false, true)
}

@(test)
session_vectors_preflight :: proc(t: ^testing.T) {
	// Scalar preflight table (257 and the width boundaries are Odin-side
	// fixed-width cases; the Lean model is over unbounded naturals).
	Case :: struct {
		title, n: int,
		timeout: u32,
		handler_nil, wellformed: bool,
		status: Reading_Session_Status,
	}
	table := []Case {
		{0, 0, 1, false, true, .Incomplete},
		{4096, 256, 60000, false, true, .Incomplete},
		{0, 0, 1000, true, true, .Invalid}, // nil handler, even for zero keys
		{4097, 0, 1000, false, true, .Invalid},
		{-1, 0, 1000, false, true, .Invalid},
		{0, -1, 1000, false, true, .Invalid},
		{0, 257, 1000, false, true, .Overflow},
		{0, 0, 0, false, true, .Invalid},
		{0, 0, 60001, false, true, .Invalid},
		{0, 0, 1000, false, false, .Invalid},
	}
	for c in table {
		st, _ := session_args_check(c.title, c.n, c.timeout, c.handler_nil, c.wellformed)
		testing.expect_value(t, st, c.status)
	}
	// nil panel and invalid key values fail closed before any window.
	noop := proc(user: rawptr, p: ^Panel, key: Reading_Key) -> Error { return .None }
	r := run_reading_session(nil, "t", nil, noop, {}, 1000)
	testing.expect_value(t, r.status, Reading_Session_Status.Invalid)
	testing.expect(t, r.safe && !r.ok)
	// An out-of-range key in a ready panel is rejected before opening.
	f: Fixture
	if !fixture_init(t, &f, "第一章", 1, false) {return}
	defer fixture_destroy(t, &f)
	bad := [1]Reading_Key{Reading_Key(int(Reading_Key.Cancel) + 1)}
	r2 := run_reading_session(&f.p, "t", nil, noop, bad[:], 1000)
	testing.expect_value(t, r2.status, Reading_Session_Status.Invalid)
	testing.expect(t, r2.safe && !r2.ok)
}

@(test)
session_vectors_overflow :: proc(t: ^testing.T) {
	s: Session_State
	testing.expect(t, !session_init_state(&s, 257))
	testing.expect(t, session_init_state(&s, 256))
	// Saturated credits fail instead of wrapping.
	s.credits = max(u32)
	x := vec_sample(s, 4)
	testing.expect_value(t, session_observe(&s, x), Session_Decision.Failed)
	testing.expect(t, s.failed)
	// Saturated epoch fails on invalidation and on key completion.
	s2 := Session_State{n = 1, epoch = max(u32)}
	session_invalidate(&s2)
	testing.expect(t, s2.failed)
	s3 := Session_State{n = 1, epoch = max(u32)}
	testing.expect(t, session_key_done(&s3, true))
	testing.expect(t, s3.failed && s3.cursor == 0)
}

vec_finish_sess :: proc() -> Reading_Session {
	sess: Reading_Session
	_ = session_init_state(&sess.state, 1)
	sess.state.cursor = 1
	sess.state.credits = 2
	sess.state.last_seq = 2
	sess.state.last_gen = 7
	sess.state.closed = true
	sess.close_hooks = 1
	sess.close_reason = .Requested
	sess.drained_final = true
	sess.budget_ns = 60000 * 1_000_000
	sess.start = time.tick_now()
	return sess
}

vec_finish_result :: proc() -> window.Result {
	return window.Result {
		failure = .None,
		reason = .Requested,
		gpu = window.Gpu_Snapshot{submitted = 2, finished = 2, completed = 2, failed = 0, settled = true},
	}
}

@(test)
session_vectors_finish :: proc(t: ^testing.T) {
	// Exact completion: Success, ok and safe reported separately.
	{
		sess := vec_finish_sess()
		r := session_finish(&sess, vec_finish_result(), 7, false)
		testing.expect_value(t, r.status, Reading_Session_Status.Success)
		testing.expect(t, r.ok && r.safe)
		testing.expect_value(t, r.actions, u32(1))
		testing.expect_value(t, r.presentations, u32(2))
		testing.expect_value(t, r.last_sequence, u32(2))
		testing.expect_value(t, r.last_generation, u64(7))
	}
	// Unsafe overrides every other cause, retaining the first error.
	{
		sess := vec_finish_sess()
		sess.cause = .Handler
		sess.gpu_failed_final = 1
		sess.host_err = .Paint
		r := session_finish(&sess, vec_finish_result(), 7, false)
		testing.expect_value(t, r.status, Reading_Session_Status.Unsafe)
		testing.expect(t, !r.ok && !r.safe)
		testing.expect_value(t, r.err, Error.Paint)
	}
	{
		sess := vec_finish_sess()
		sess.quarantined = true
		r := session_finish(&sess, vec_finish_result(), 7, false)
		testing.expect_value(t, r.status, Reading_Session_Status.Unsafe)
		testing.expect_value(t, r.err, Error.GPU)
	}
	// Timely completion that finished after the deadline is Timeout.
	{
		sess := vec_finish_sess()
		sess.timed_out = true
		r := session_finish(&sess, vec_finish_result(), 7, false)
		testing.expect_value(t, r.status, Reading_Session_Status.Timeout)
		testing.expect(t, !r.ok && r.safe)
	}
	// Clean pre-submission device failure is Device and safe.
	{
		sess := vec_finish_sess()
		sess.state.closed = false
		sess.state.cursor = 0
		sess.state.credits = 0
		sess.close_hooks = 0
		res := window.Result{failure = .Renderer, gpu = window.Gpu_Snapshot{settled = true}}
		r := session_finish(&sess, res, 7, true)
		testing.expect_value(t, r.status, Reading_Session_Status.Device)
		testing.expect(t, !r.ok && r.safe)
		testing.expect_value(t, r.err, Error.GPU)
	}
	// A runtime GPU failure is Unsafe even when the counts completed.
	{
		sess := vec_finish_sess()
		res := vec_finish_result()
		res.failure = .Gpu
		res.gpu.failed = 1
		r := session_finish(&sess, res, 7, false)
		testing.expect_value(t, r.status, Reading_Session_Status.Unsafe)
		testing.expect(t, !r.safe)
	}
	// Handler cause maps to Handler and stays safe when teardown is proven.
	{
		sess := vec_finish_sess()
		sess.state.closed = false
		sess.state.failed = true
		sess.cause = .Handler
		sess.host_err = .Invalid
		r := session_finish(&sess, vec_finish_result(), 7, false)
		testing.expect_value(t, r.status, Reading_Session_Status.Handler)
		testing.expect(t, r.safe && !r.ok)
	}
	// Inconsistent Gekko counters fail closed as Unsafe even when every
	// other success condition holds (finished != submitted).
	{
		sess := vec_finish_sess()
		res := vec_finish_result()
		res.gpu.finished = 1
		res.gpu.completed = 1
		r := session_finish(&sess, res, 7, false)
		testing.expect_value(t, r.status, Reading_Session_Status.Unsafe)
		testing.expect(t, !r.ok && !r.safe)
	}
	// completed + failed != finished is likewise Unsafe.
	{
		sess := vec_finish_sess()
		res := vec_finish_result()
		res.gpu.completed = 1
		r := session_finish(&sess, res, 7, false)
		testing.expect_value(t, r.status, Reading_Session_Status.Unsafe)
		testing.expect(t, !r.ok && !r.safe)
	}
	// A failed rich-painter destroy is Unsafe with consistent counters.
	{
		sess := vec_finish_sess()
		sess.painter_destroy_failed = true
		r := session_finish(&sess, vec_finish_result(), 7, false)
		testing.expect_value(t, r.status, Reading_Session_Status.Unsafe)
		testing.expect(t, !r.ok && !r.safe)
	}
}

// Physical quarantine: when rp.painter_destroy fails (a frame is still
// pinned), host_close must retain the text painter and both up bits,
// mark the leak, keep the panel pinned so destroy refuses, and the
// result must be Unsafe. The rich painter is fabricated pinned (one
// Open ledger frame) so no Metal device is needed; the only allocation
// is the one-slot ledger slice, freed below, so tracking stays clean
// without a special quarantine allocator.
@(test)
session_quarantine_painter_retained :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "第一章", 1, false) {return}
	sess: Reading_Session
	testing.expect(t, session_init_state(&sess.state, 0))
	sess.drained_final = true
	sess.budget_ns = 60000 * 1_000_000
	sess.start = time.tick_now()
	h: Host
	h.panel = &f.p
	h.session = &sess
	h.allocator = f.p.allocator
	h.tp = gtext.Painter{ready = true}
	h.painter = rp.Painter{ready = true, allocator = f.p.allocator, tp = &h.tp}
	h.painter.ledger.ready = true
	h.painter.ledger.frames = make([]rp.Ledger_Frame, 1, f.p.allocator)
	h.painter.ledger.frames[0].phase = .Open
	h.painter.ledger.frames[0].gen = 1
	h.up = {.Painter, .Text_Painter}
	f.p.adapters = 1 // run_window_impl pin, retained on quarantine
	f.p.reading = true
	host_close(nil, &h, {}, .Requested)
	// Dependent storage retained: the text painter was not destroyed
	// (gtext.painter_destroy would have zeroed it) and neither up bit
	// was cleared.
	testing.expect(t, h.tp.ready)
	testing.expect(t, .Painter in h.up && .Text_Painter in h.up)
	testing.expect(t, h.leaked && sess.painter_destroy_failed)
	testing.expect(t, sess.frozen && sess.close_hooks == 1)
	// Panel stays pinned: destroy refuses while the adapter pin lives.
	testing.expect_value(t, destroy(&f.p), Error.Busy)
	// Terminal classification is Unsafe, safe reported separately.
	sess.leaked = h.leaked
	r := session_finish(&sess, window.Result{gpu = window.Gpu_Snapshot{settled = true}}, f.p.generation, f.p.dirty)
	testing.expect_value(t, r.status, Reading_Session_Status.Unsafe)
	testing.expect(t, !r.ok && !r.safe)
	// Cleanup of the fabricated pin only; then the panel destroys.
	delete(h.painter.ledger.frames, f.p.allocator)
	f.p.adapters = 0
	fixture_destroy(t, &f)
}

// session_service must preserve .Allocation/.Overflow classification
// (cause stays None so session_finish maps host_err) and must not
// decide at all inside Gekko draw/dispatch.
@(test)
session_service_preserves_allocation :: proc(t: ^testing.T) {
	for c in ([?]struct{e: Error, s: Reading_Session_Status}{{.Allocation, .Allocation}, {.Overflow, .Overflow}}) {
		want_err := c.e
		want_status := c.s
		f: Fixture
		if !fixture_init(t, &f, "x", 1, false) {return}
		defer fixture_destroy(t, &f)
		sess: Reading_Session
		testing.expect(t, session_init_state(&sess.state, 1))
		sess.drained_final = true
		sess.budget_ns = 60000 * 1_000_000
		sess.start = time.tick_now()
		win: window.Window
		win.callbacks = true
		h := Host{panel = &f.p, session = &sess, win = &win, failed = true, err = want_err}
		session_service(&h)
		testing.expect_value(t, sess.cause, Session_Cause.None)
		sess.host_err = want_err
		r := session_finish(&sess, window.Result{gpu = window.Gpu_Snapshot{settled = true}}, f.p.generation, f.p.dirty)
		testing.expect_value(t, r.status, want_status)
		testing.expect(t, r.safe && !r.ok)
	}
	// Inside draw or a callback, or with callbacks off, service is a
	// no-op even on host failure.
	f2: Fixture
	if !fixture_init(t, &f2, "x", 1, false) {return}
	defer fixture_destroy(t, &f2)
	for mode in 0 ..< 3 {
		sess: Reading_Session
		testing.expect(t, session_init_state(&sess.state, 1))
		sess.budget_ns = 60000 * 1_000_000
		sess.start = time.tick_now()
		win: window.Window
		win.callbacks = true
		switch mode {
		case 0: win.in_draw = true
		case 1: win.depth = 1
		case 2: win.callbacks = false
		}
		h := Host{panel = &f2.p, session = &sess, win = &win, failed = true, err = .Paint}
		session_service(&h)
		testing.expect_value(t, sess.cause, Session_Cause.None)
		testing.expect(t, !sess.state.failed)
	}
}

sess_count_handler :: proc(user: rawptr, p: ^Panel, key: Reading_Key) -> Error {
	u := (^int)(user)
	u^ += 1
	return .None
}

sess_vp_count :: proc(user: rawptr, m: window.Metrics, active: bool) -> Viewport {
	u := (^int)(user)
	u^ += 1
	return test_viewport(1, false)
}

// Nested/backpressure refusals, destroy refusal, allocator failure at
// Host startup (partial startup publishes nothing and leaves the panel
// untouched), and nil-session timer/input isolation.
@(test)
session_refusals_and_isolation :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "第一章", 1, false) {return}
	defer fixture_destroy(t, &f)
	keys := [1]Reading_Key{.Next}
	gen0 := f.p.generation
	// Busy-family preflight: busy, pinned, focused, composing,
	// dragging and media-attached panels all refuse a nested run.
	for mode in 0 ..< 6 {
		switch mode {
		case 0: f.p.busy = 1
		case 1: f.p.adapters = 1
		case 2: f.p.focused = true
		case 3: f.p.comp.active = true
		case 4: f.p.dragging = true
		case 5: f.p.media_attached = true
		}
		r := run_reading_session(&f.p, "t", nil, sess_count_handler, keys[:], 1000)
		testing.expect_value(t, r.status, Reading_Session_Status.Busy)
		testing.expect(t, r.safe && !r.ok)
		// destroy() itself refuses only the busy/pinned/media modes;
		// the focused/composing/dragging modes are run-refusals above.
		if mode == 0 || mode == 1 || mode == 5 {
			testing.expect_value(t, destroy(&f.p), Error.Busy)
		}
		f.p.busy = 0
		f.p.adapters = 0
		f.p.focused = false
		f.p.comp.active = false
		f.p.dragging = false
		f.p.media_attached = false
		testing.expect_value(t, f.p.generation, gen0)
	}
	// Allocator failure allocating the Host: Allocation, safe, and no
	// pin or generation change leaked into the panel (partial startup).
	{
		fs := Fail_State{backing = context.allocator, fail_at = 1}
		saved := f.p.allocator
		f.p.allocator = fail_allocator(&fs)
		r := run_reading_session(&f.p, "t", nil, sess_count_handler, keys[:], 1000)
		f.p.allocator = saved
		testing.expect_value(t, r.status, Reading_Session_Status.Allocation)
		testing.expect(t, r.safe && !r.ok)
		testing.expect_value(t, f.p.adapters, 0)
		testing.expect_value(t, f.p.generation, gen0)
	}
	// Nil-session isolation: no service timer is needed, physical keys
	// dispatch normally, and scroll reaches the panel.
	{
		calls := 0
		h := Host{panel = &f.p, active = true, read_key = sess_count_handler}
		h.client = Client{user = &calls}
		testing.expect(t, !timer_needed(&h))
		testing.expect(t, host_read_key(nil, &h, {kind = .Down, key_code = 124}))
		testing.expect_value(t, calls, 1)
		// A live finite session needs the timer; a frozen one does not.
		sess: Reading_Session
		testing.expect(t, session_init_state(&sess.state, 1))
		h.session = &sess
		testing.expect(t, timer_needed(&h))
		// Physical keys are consumed without dispatch in a finite run.
		testing.expect(t, host_read_key(nil, &h, {kind = .Down, key_code = 124}))
		testing.expect_value(t, calls, 1)
		// Scroll is suppressed in a finite run (generation untouched).
		host_scroll(nil, &h, window.Scroll{dy = 3})
		testing.expect_value(t, f.p.generation, gen0)
		sess.frozen = true
		testing.expect(t, !timer_needed(&h))
		h.session = nil
		// Ordinary scroll reaches dispatch (never the key handler).
		host_scroll(nil, &h, window.Scroll{dy = 3})
		testing.expect_value(t, calls, 1)
	}
}

// Reentrant focus/resize during a handler (h.busy) must latch
// interruption for a finite session and must never resample
// mid-handler; an ordinary busy focus defers resampling.
@(test)
session_host_reentrancy :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "第一章", 1, false) {return}
	defer fixture_destroy(t, &f)
	vp_calls := 0
	// Finite, busy, active focus.
	{
		sess: Reading_Session
		testing.expect(t, session_init_state(&sess.state, 1))
		h := Host{panel = &f.p, session = &sess, busy = true, have_metrics = true}
		h.client = Client{user = &vp_calls, viewport = sess_vp_count}
		gen0 := f.p.generation
		host_focus(nil, &h, true)
		testing.expect_value(t, vp_calls, 0)
		testing.expect_value(t, sess.cause, Session_Cause.Interrupted)
		testing.expect(t, sess.state.failed && h.failed && h.active)
		testing.expect_value(t, f.p.generation, gen0)
	}
	// Finite, busy, resize.
	{
		sess: Reading_Session
		testing.expect(t, session_init_state(&sess.state, 1))
		h := Host{panel = &f.p, session = &sess, busy = true, have_metrics = true}
		h.client = Client{user = &vp_calls, viewport = sess_vp_count}
		host_resize(nil, &h, window.Metrics{})
		testing.expect_value(t, vp_calls, 0)
		testing.expect_value(t, sess.cause, Session_Cause.Interrupted)
		testing.expect(t, sess.state.failed && h.failed)
	}
	// Ordinary, busy focus: recorded, not resampled; the next
	// non-busy focus resamples exactly once.
	{
		h := Host{panel = &f.p, busy = true, have_metrics = true}
		h.client = Client{user = &vp_calls, viewport = sess_vp_count}
		host_focus(nil, &h, true)
		testing.expect_value(t, vp_calls, 0)
		testing.expect(t, h.active && !h.failed)
		h.busy = false
		host_focus(nil, &h, true)
		testing.expect_value(t, vp_calls, 1)
	}
}
