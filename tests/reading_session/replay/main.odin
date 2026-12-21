#+build darwin
package main

// Replay adapter for tests/reading_session/session.qnt against the real
// production transitions in odin/rich_editor: session_init_state,
// session_on_encode, session_on_retire, session_on_abandon,
// session_invalidate, session_observe, session_key_done and the Frames
// slot machine (frames_reserve/encoded/confirm/complete/reconcile,
// display_wake, frames_drained). Only decoded op inputs reach those
// procedures. The Gekko counters, panel generation/damage acknowledgement,
// focus/viewport/metrics samples and the close hook are host stubs driven
// by the same inputs the window adapter would observe; they are never
// populated from expected fields. Every observable in session.qnt is
// compared after init and after each step.

import "core:mem"
import "core:os"
import re "../../../odin/rich_editor"
import q "../../../vendor/raven/quint-odin"

BUDGET :: 6

VARS := []string{"op", "i1", "i2", "f1", "f2", "x"}
W_FIELDS := []string{"n", "cursor", "credits", "epoch", "lastSeq", "closed", "failed", "cause", "latest", "retired"}
TICKET_FIELDS := []string{"ep", "gen", "inc", "seq"}
PAIR_FIELDS := []string{"a", "b"}
SLOT_FIELDS := []string{"st", "ep", "gen", "inc", "seq"}
X_FIELDS := []string {
	"w", "slots", "submitted", "finished", "completed", "failedCnt",
	"gen", "acked", "dirty", "pending", "deferred", "valid", "active",
	"seenActive", "metricsOk", "ticks", "timedOut", "closeReq",
	"closeHooks", "closeReason", "frozen", "nextInc", "hostFailed",
}

Action :: struct {
	op:     string,
	i1, i2: int,
	f1, f2: bool,
}

Ticket_Obs :: struct {
	ep, gen, inc, seq: int,
}

Slot_Obs :: struct {
	st, ep, gen, inc, seq: int,
}

Expected :: struct {
	act:         Action,
	n, cursor, credits, epoch, last_seq: int,
	closed, failed: bool,
	cause:       int,
	latest, retired: Ticket_Obs,
	slot_a, slot_b: Slot_Obs,
	submitted, finished, completed, failed_cnt: int,
	gen, acked: int,
	dirty, pending, deferred, valid, active, seen_active, metrics_ok: bool,
	ticks:       int,
	timed_out, close_req: bool,
	close_hooks, close_reason: int,
	frozen:      bool,
	next_inc:    int,
	host_failed: bool,
}

decode_ticket :: proc(v: q.Value) -> (t: Ticket_Obs, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, TICKET_FIELDS) or_return
	t.ep = q.expect_int(q.field_value(rec, "ep"), int) or_return
	t.gen = q.expect_int(q.field_value(rec, "gen"), int) or_return
	t.inc = q.expect_int(q.field_value(rec, "inc"), int) or_return
	t.seq = q.expect_int(q.field_value(rec, "seq"), int) or_return
	return t, nil
}

decode_slot :: proc(v: q.Value) -> (s: Slot_Obs, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, SLOT_FIELDS) or_return
	s.st = q.expect_int(q.field_value(rec, "st"), int) or_return
	s.ep = q.expect_int(q.field_value(rec, "ep"), int) or_return
	s.gen = q.expect_int(q.field_value(rec, "gen"), int) or_return
	s.inc = q.expect_int(q.field_value(rec, "inc"), int) or_return
	s.seq = q.expect_int(q.field_value(rec, "seq"), int) or_return
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.i1 = q.expect_int(q.field_value(row, "i1"), int) or_return
	r.i2 = q.expect_int(q.field_value(row, "i2"), int) or_return
	r.f1 = q.expect_bool(q.field_value(row, "f1")) or_return
	r.f2 = q.expect_bool(q.field_value(row, "f2")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.act = decode_action(row, a) or_return
	x := q.expect_record(q.field_value(row, "x")) or_return
	q.require_exact_fields(x, X_FIELDS) or_return
	ws := q.expect_record(q.field_value(x, "w")) or_return
	q.require_exact_fields(ws, W_FIELDS) or_return
	r.n = q.expect_int(q.field_value(ws, "n"), int) or_return
	r.cursor = q.expect_int(q.field_value(ws, "cursor"), int) or_return
	r.credits = q.expect_int(q.field_value(ws, "credits"), int) or_return
	r.epoch = q.expect_int(q.field_value(ws, "epoch"), int) or_return
	r.last_seq = q.expect_int(q.field_value(ws, "lastSeq"), int) or_return
	r.closed = q.expect_bool(q.field_value(ws, "closed")) or_return
	r.failed = q.expect_bool(q.field_value(ws, "failed")) or_return
	r.cause = q.expect_int(q.field_value(ws, "cause"), int) or_return
	r.latest = decode_ticket(q.field_value(ws, "latest")) or_return
	r.retired = decode_ticket(q.field_value(ws, "retired")) or_return
	pair := q.expect_record(q.field_value(x, "slots")) or_return
	q.require_exact_fields(pair, PAIR_FIELDS) or_return
	r.slot_a = decode_slot(q.field_value(pair, "a")) or_return
	r.slot_b = decode_slot(q.field_value(pair, "b")) or_return
	r.submitted = q.expect_int(q.field_value(x, "submitted"), int) or_return
	r.finished = q.expect_int(q.field_value(x, "finished"), int) or_return
	r.completed = q.expect_int(q.field_value(x, "completed"), int) or_return
	r.failed_cnt = q.expect_int(q.field_value(x, "failedCnt"), int) or_return
	r.gen = q.expect_int(q.field_value(x, "gen"), int) or_return
	r.acked = q.expect_int(q.field_value(x, "acked"), int) or_return
	r.dirty = q.expect_bool(q.field_value(x, "dirty")) or_return
	r.pending = q.expect_bool(q.field_value(x, "pending")) or_return
	r.deferred = q.expect_bool(q.field_value(x, "deferred")) or_return
	r.valid = q.expect_bool(q.field_value(x, "valid")) or_return
	r.active = q.expect_bool(q.field_value(x, "active")) or_return
	r.seen_active = q.expect_bool(q.field_value(x, "seenActive")) or_return
	r.metrics_ok = q.expect_bool(q.field_value(x, "metricsOk")) or_return
	r.ticks = q.expect_int(q.field_value(x, "ticks"), int) or_return
	r.timed_out = q.expect_bool(q.field_value(x, "timedOut")) or_return
	r.close_req = q.expect_bool(q.field_value(x, "closeReq")) or_return
	r.close_hooks = q.expect_int(q.field_value(x, "closeHooks"), int) or_return
	r.close_reason = q.expect_int(q.field_value(x, "closeReason"), int) or_return
	r.frozen = q.expect_bool(q.field_value(x, "frozen")) or_return
	r.next_inc = q.expect_int(q.field_value(x, "nextInc"), int) or_return
	r.host_failed = q.expect_bool(q.field_value(x, "hostFailed")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state: production Session_State + Frames, host stubs
// beside them. The run-owned Reading_Session is package-private in
// production, so the replay keeps the same stub fields it needs
// (cause as an int code, seen_active/frozen/timed_out/close_hooks)
// beside the real production Session_State it drives.

// Cause codes mirror the production Session_Cause order.
CAUSE_NONE :: 0
CAUSE_HANDLER :: 1
CAUSE_TIMEOUT :: 2
CAUSE_INTERRUPTED :: 3
CAUSE_HOST :: 4
CAUSE_DEVICE :: 5

Rs_Stub :: struct {
	state:       re.Session_State,
	cause:       int,
	seen_active: bool,
	frozen:      bool,
	timed_out:   bool,
	close_hooks: int,
}

State :: struct {
	rs:           Rs_Stub,
	frames:       re.Frames,
	slot_ep:      [2]u32, // epoch captured at encode (Host_Slot.epoch in production)
	submitted, finished, completed, failed_cnt: u32, // Gekko gpu_snapshot stub
	gen, acked:   u64, // panel stub
	dirty, pending, valid, active_slot, metrics_ok: bool,
	ticks:        int,
	close_req:    bool,
	close_reason: int,
	host_failed:  bool,
	op:           string,
	last_act:     Action,
}

cause_code :: proc(c: int) -> int {
	return c
}

slot_state_code :: proc(s: re.Slot_State) -> int {
	switch s {
	case .Free: return 0
	case .Encoded: return 1
	case .Submitted: return 2
	case .Reserved: return 3 // transient inside host_draw; never observable here
	}
	return -1
}

reset_blank :: proc(s: ^State) {
	s^ = State{op = "init", metrics_ok = false}
}

apply_init_op :: proc(s: ^State, n: int) -> bool {
	reset_blank(s)
	if !re.session_init_state(&s.rs.state, u32(n)) {
		return false
	}
	s.gen = 1
	s.dirty = true
	s.pending = true
	s.valid = true
	s.metrics_ok = true
	return true
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.i1 != 0 || a.i2 != 0 || a.f1 || a.f2 {
		return false
	}
	reset_blank(s)
	s.last_act = a
	return true
}

latch :: proc(s: ^State, c: int) {
	// Mirrors the production session_latch: sets cause once, fails state.
	if s.rs.cause == CAUSE_NONE {
		s.rs.cause = c
	}
	s.rs.state.failed = true
}

slot_ticket :: proc(s: ^State, i: int) -> re.Session_Ticket {
	sl := s.frames.slots[i]
	return re.Session_Ticket{epoch = s.slot_ep[i], gen = sl.gen, inc = sl.inc, seq = sl.seq}
}

wake_fresh :: proc(s: ^State) {
	if re.display_wake(&s.frames, s.valid, s.dirty, true) {
		s.pending = true
	}
}

any_encoded :: proc(s: ^State) -> bool {
	return s.frames.slots[0].state == .Encoded || s.frames.slots[1].state == .Encoded
}

apply_encode :: proc(s: ^State, a: Action) -> bool {
	if a.i2 != 0 || a.f2 {
		return false
	}
	if s.rs.state.failed || s.rs.frozen || !s.pending || any_encoded(s) {
		return true
	}
	if re.frames_occupied(&s.frames) >= re.SLOT_COUNT {
		_, _ = re.frames_reserve(&s.frames) // production: retains deferred demand
		s.pending = false
		return true
	}
	if a.f1 { // transient pressure
		s.pending = false
		if re.frames_occupied(&s.frames) > 0 {
			s.frames.deferred = true
		} else {
			latch(s, CAUSE_HOST)
			s.host_failed = true
		}
		return true
	}
	idx, reserved := re.frames_reserve(&s.frames)
	if !reserved {
		s.pending = false
		return true
	}
	seq := s.submitted + 1
	if !re.frames_encoded(&s.frames, idx, seq, s.gen) {
		return false
	}
	s.slot_ep[idx] = s.rs.state.epoch
	re.session_on_encode(&s.rs.state, re.Session_Ticket{epoch = s.slot_ep[idx], gen = s.gen, inc = s.frames.slots[idx].inc, seq = seq})
	s.pending = false
	return true
}

apply_commit :: proc(s: ^State, a: Action) -> bool {
	if a.i2 != 0 || a.f1 || a.f2 {
		return false
	}
	sl := s.frames.slots[a.i1]
	if sl.state != .Encoded {
		return true
	}
	s.submitted = sl.seq
	_, _ = re.frames_reconcile(&s.frames, s.submitted)
	return true
}

apply_retire :: proc(s: ^State, a: Action, ok: bool) -> bool {
	if a.i2 != 0 || a.f1 || a.f2 {
		return false
	}
	i := a.i1
	sl := s.frames.slots[i]
	if sl.state == .Free {
		return true
	}
	t := slot_ticket(s, i)
	was_encoded := sl.state == .Encoded
	if !re.frames_confirm(&s.frames, i, sl.inc) {
		return false
	}
	if re.frames_complete(&s.frames, i, sl.inc) != .Done {
		return false
	}
	s.slot_ep[i] = 0
	s.finished += 1
	if was_encoded {
		s.submitted = t.seq // completion proves the buffer committed
	}
	if ok {
		s.completed += 1
		// frame_finished acknowledgement semantics on the panel stub.
		if t.gen == s.gen {
			s.dirty = false
			s.acked = t.gen
		}
		re.session_on_retire(&s.rs.state, t, true)
	} else {
		s.failed_cnt += 1
		re.session_on_retire(&s.rs.state, t, false)
		latch(s, CAUSE_DEVICE)
		s.host_failed = true
	}
	return true
}

apply_abandon :: proc(s: ^State, a: Action) -> bool {
	if a.i2 != 0 || a.f1 || a.f2 {
		return false
	}
	i := a.i1
	if s.frames.slots[i].state != .Encoded {
		return true
	}
	t := slot_ticket(s, i)
	_, abandoned := re.frames_reconcile(&s.frames, s.submitted)
	if i not_in abandoned {
		return false
	}
	re.session_on_abandon(&s.rs.state, t)
	s.slot_ep[i] = 0
	s.frames.deferred = true // reconcile rearm in the production adapter
	return true
}

apply_tick :: proc(s: ^State, a: Action) -> bool {
	if a.i1 != 0 || a.f2 || a.i2 < 0 || a.i2 > 1 {
		return false
	}
	s.ticks += 1
	st := &s.rs.state
	if st.failed || s.rs.frozen {
		return true
	}
	if s.host_failed || s.failed_cnt > 0 {
		latch(s, CAUSE_DEVICE if s.failed_cnt > 0 else CAUSE_HOST)
		s.close_req = true
		return true
	}
	if !s.active_slot && s.rs.seen_active {
		latch(s, CAUSE_INTERRUPTED)
		s.host_failed = true
		s.close_req = true
		return true
	}
	if s.ticks >= BUDGET {
		s.rs.timed_out = true
		latch(s, CAUSE_TIMEOUT)
		s.close_req = true
		return true
	}
	if !s.rs.seen_active || !s.active_slot {
		return true
	}
	sample := re.Session_Sample {
		latest    = st.latest,
		retired   = st.retired,
		live_gen  = s.gen,
		submitted = s.submitted,
		finished  = s.finished,
		completed = s.completed,
		errors    = s.failed_cnt,
		stable    = s.metrics_ok && s.valid,
		drained   = re.frames_drained(&s.frames),
		clean     = !s.dirty && s.acked == s.gen && s.valid && !s.frames.deferred && !s.pending,
		eligible  = s.active_slot, // the model slot is unattended eligibility
		fatal     = s.host_failed,
	}
	switch re.session_observe(st, sample) {
	case .Request_Close:
		s.close_req = true
	case .Failed:
		latch(s, CAUSE_HOST)
		s.close_req = true
	case .Dispatch_Key:
		if !re.session_key_done(st, a.f1) {
			return false
		}
		if !a.f1 {
			latch(s, CAUSE_HANDLER)
			s.close_req = true
		} else if !st.failed {
			if a.i2 == 1 {
				s.gen += 1
				s.dirty = true
			}
			wake_fresh(s)
		}
	case .None:
	}
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	s.op = ""
	switch a.op {
	case "init":
		if a.i2 != 0 || a.f1 || a.f2 || a.i1 < 0 || a.i1 > 2 {
			return false
		}
		if !apply_init_op(s, a.i1) {
			return false
		}
	case "encode":
		if a.i1 < 0 || a.i1 > 1 {
			return false
		}
		if !apply_encode(s, a) {
			return false
		}
	case "commit":
		if a.i1 < 0 || a.i1 > 1 || !apply_commit(s, a) {
			return false
		}
	case "retire_ok":
		if a.i1 < 0 || a.i1 > 1 || !apply_retire(s, a, true) {
			return false
		}
	case "retire_err":
		if a.i1 < 0 || a.i1 > 1 || !apply_retire(s, a, false) {
			return false
		}
	case "abandon":
		if a.i1 < 0 || a.i1 > 1 || !apply_abandon(s, a) {
			return false
		}
	case "demand":
		if a.i1 != 0 || a.i2 != 0 {
			return false
		}
		s.valid = a.f2
		if re.display_wake(&s.frames, a.f2, s.dirty, a.f1) {
			s.pending = true
		}
	case "invalidate":
		if a.i1 != 0 || a.f1 || a.f2 || (a.i2 != 0 && a.i2 != 1) {
			return false
		}
		if !s.rs.state.failed && !s.rs.state.closed && !s.rs.frozen {
			re.session_invalidate(&s.rs.state)
			if a.i2 == 1 {
				s.gen += 1
				s.dirty = true
			}
			wake_fresh(s)
		}
	case "focus":
		if a.i1 != 0 || a.i2 != 0 || a.f2 {
			return false
		}
		s.active_slot = a.f1
		if a.f1 {
			s.rs.seen_active = true
		} else if s.rs.seen_active && !s.rs.state.closed && !s.rs.frozen {
			latch(s, CAUSE_INTERRUPTED)
			s.host_failed = true
		}
	case "viewport":
		if a.i1 != 0 || a.i2 != 0 || a.f2 {
			return false
		}
		s.valid = a.f1
		if !a.f1 {
			s.frames.deferred = false
		}
	case "metrics":
		if a.i1 != 0 || a.i2 != 0 || a.f2 {
			return false
		}
		s.metrics_ok = a.f1
	case "tick":
		if !apply_tick(s, a) {
			return false
		}
	case "close_hook":
		if a.i2 != 0 || a.f1 || a.f2 || a.i1 < 0 || a.i1 > 2 {
			return false
		}
		if s.rs.close_hooks < 1 && !(a.i1 == 1 && !s.close_req) && (a.i1 == 1 || a.i1 == 2) {
			s.rs.close_hooks += 1
			s.rs.frozen = true
			s.close_reason = a.i1
			if a.i1 == 2 && !s.rs.state.closed {
				latch(s, CAUSE_INTERRUPTED)
			}
		}
	case:
		return false
	}
	s.op = a.op
	s.last_act = a
	return true
}

ticket_obs :: proc(t: re.Session_Ticket) -> Ticket_Obs {
	return Ticket_Obs{ep = int(t.epoch), gen = int(t.gen), inc = int(t.inc), seq = int(t.seq)}
}

slot_obs :: proc(s: ^State, i: int) -> Slot_Obs {
	sl := s.frames.slots[i]
	return Slot_Obs {
		st = slot_state_code(sl.state),
		ep = int(s.slot_ep[i]),
		gen = int(sl.gen),
		inc = int(sl.inc),
		seq = int(sl.seq),
	}
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	st := s.rs.state
	ok = q.check_field(diffs, "op", e.act.op, s.op) && ok
	ok = q.check_field(diffs, "i1", e.act.i1, last_i1(s)) && ok
	ok = q.check_field(diffs, "i2", e.act.i2, last_i2(s)) && ok
	ok = q.check_field(diffs, "f1", e.act.f1, last_f1(s)) && ok
	ok = q.check_field(diffs, "f2", e.act.f2, last_f2(s)) && ok
	ok = q.check_field(diffs, "x.w.n", e.n, int(st.n)) && ok
	ok = q.check_field(diffs, "x.w.cursor", e.cursor, int(st.cursor)) && ok
	ok = q.check_field(diffs, "x.w.credits", e.credits, int(st.credits)) && ok
	ok = q.check_field(diffs, "x.w.epoch", e.epoch, int(st.epoch)) && ok
	ok = q.check_field(diffs, "x.w.lastSeq", e.last_seq, int(st.last_seq)) && ok
	ok = q.check_field(diffs, "x.w.closed", e.closed, st.closed) && ok
	ok = q.check_field(diffs, "x.w.failed", e.failed, st.failed) && ok
	ok = q.check_field(diffs, "x.w.cause", e.cause, cause_code(s.rs.cause)) && ok
	ok = q.check_field(diffs, "x.w.latest.ep", e.latest.ep, ticket_obs(st.latest).ep) && ok
	ok = q.check_field(diffs, "x.w.latest.gen", e.latest.gen, ticket_obs(st.latest).gen) && ok
	ok = q.check_field(diffs, "x.w.latest.inc", e.latest.inc, ticket_obs(st.latest).inc) && ok
	ok = q.check_field(diffs, "x.w.latest.seq", e.latest.seq, ticket_obs(st.latest).seq) && ok
	ok = q.check_field(diffs, "x.w.retired.ep", e.retired.ep, ticket_obs(st.retired).ep) && ok
	ok = q.check_field(diffs, "x.w.retired.gen", e.retired.gen, ticket_obs(st.retired).gen) && ok
	ok = q.check_field(diffs, "x.w.retired.inc", e.retired.inc, ticket_obs(st.retired).inc) && ok
	ok = q.check_field(diffs, "x.w.retired.seq", e.retired.seq, ticket_obs(st.retired).seq) && ok
	a0 := slot_obs(s, 0)
	a1 := slot_obs(s, 1)
	ok = q.check_field(diffs, "x.slots.a.st", e.slot_a.st, a0.st) && ok
	ok = q.check_field(diffs, "x.slots.a.ep", e.slot_a.ep, a0.ep) && ok
	ok = q.check_field(diffs, "x.slots.a.gen", e.slot_a.gen, a0.gen) && ok
	ok = q.check_field(diffs, "x.slots.a.inc", e.slot_a.inc, a0.inc) && ok
	ok = q.check_field(diffs, "x.slots.a.seq", e.slot_a.seq, a0.seq) && ok
	ok = q.check_field(diffs, "x.slots.b.st", e.slot_b.st, a1.st) && ok
	ok = q.check_field(diffs, "x.slots.b.ep", e.slot_b.ep, a1.ep) && ok
	ok = q.check_field(diffs, "x.slots.b.gen", e.slot_b.gen, a1.gen) && ok
	ok = q.check_field(diffs, "x.slots.b.inc", e.slot_b.inc, a1.inc) && ok
	ok = q.check_field(diffs, "x.slots.b.seq", e.slot_b.seq, a1.seq) && ok
	ok = q.check_field(diffs, "x.submitted", e.submitted, int(s.submitted)) && ok
	ok = q.check_field(diffs, "x.finished", e.finished, int(s.finished)) && ok
	ok = q.check_field(diffs, "x.completed", e.completed, int(s.completed)) && ok
	ok = q.check_field(diffs, "x.failedCnt", e.failed_cnt, int(s.failed_cnt)) && ok
	ok = q.check_field(diffs, "x.gen", e.gen, int(s.gen)) && ok
	ok = q.check_field(diffs, "x.acked", e.acked, int(s.acked)) && ok
	ok = q.check_field(diffs, "x.dirty", e.dirty, s.dirty) && ok
	ok = q.check_field(diffs, "x.pending", e.pending, s.pending) && ok
	ok = q.check_field(diffs, "x.deferred", e.deferred, s.frames.deferred) && ok
	ok = q.check_field(diffs, "x.valid", e.valid, s.valid) && ok
	ok = q.check_field(diffs, "x.active", e.active, s.active_slot) && ok
	ok = q.check_field(diffs, "x.seenActive", e.seen_active, s.rs.seen_active) && ok
	ok = q.check_field(diffs, "x.metricsOk", e.metrics_ok, s.metrics_ok) && ok
	ok = q.check_field(diffs, "x.ticks", e.ticks, s.ticks) && ok
	ok = q.check_field(diffs, "x.timedOut", e.timed_out, s.rs.timed_out) && ok
	ok = q.check_field(diffs, "x.closeReq", e.close_req, s.close_req) && ok
	ok = q.check_field(diffs, "x.closeHooks", e.close_hooks, s.rs.close_hooks) && ok
	ok = q.check_field(diffs, "x.closeReason", e.close_reason, s.close_reason) && ok
	ok = q.check_field(diffs, "x.frozen", e.frozen, s.rs.frozen) && ok
	ok = q.check_field(diffs, "x.nextInc", e.next_inc, int(s.frames.next_inc) + 1) && ok
	ok = q.check_field(diffs, "x.hostFailed", e.host_failed, s.host_failed) && ok
	return ok
}

// The last applied action inputs, recorded by the driver wrappers below.
last_i1 :: proc(s: ^State) -> int { return s.last_act.i1 }
last_i2 :: proc(s: ^State) -> int { return s.last_act.i2 }
last_f1 :: proc(s: ^State) -> bool { return s.last_act.f1 }
last_f2 :: proc(s: ^State) -> bool { return s.last_act.f2 }

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	s^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name           = "reading-session",
		decode_action  = decode_action,
		decode_expected = decode_expected,
		apply_init     = apply_init_wrap,
		apply_step     = apply_step_wrap,
		compare        = compare,
		action_name    = action_name,
		cleanup        = cleanup,
	}
}

apply_init_wrap :: proc(s: ^State, a: Action) -> bool {
	return apply_init(s, a)
}

apply_step_wrap :: proc(s: ^State, a: Action) -> bool {
	return apply_step(s, a)
}

main :: proc() {
	os.exit(q.run_cli(driver()))
}
