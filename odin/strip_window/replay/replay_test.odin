#+test
#+build darwin
package main

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import q "../../../vendor/raven/quint-odin"

// Scripted checks of the replay adapter itself, independent of any Quint trace: typed inputs
// drive the production lifecycle and host, and the actual snapshot is read back. The last two
// tests are the mutation checks: a corrupted expectation, and a corrupted implementation
// state, must each fail the comparison on the very step they appear.

fresh :: proc(t: ^testing.T, s: ^State) -> bool {
	ok := apply_init(s, Action{op = "init"})
	testing.expect(t, ok, "init")
	return ok
}

step :: proc(t: ^testing.T, s: ^State, a: Action, want_ok: bool) {
	testing.expect(t, apply_step(s, a), "action accepted by the adapter")
	testing.expect_value(t, s.ok, want_ok)
}

@(test)
test_valid_inputs_rejects_malformed :: proc(t: ^testing.T) {
	testing.expect(t, valid_inputs(Action{op = "change", a = 2}))
	testing.expect(t, valid_inputs(Action{op = "busy"}))
	testing.expect(t, !valid_inputs(Action{op = "busy", b = true}), "unused flag must be reset")
	testing.expect(t, !valid_inputs(Action{op = "nope"}))
	testing.expect(t, !valid_inputs(Action{op = "change", a = 3}), "range bound")
	testing.expect(t, !valid_inputs(Action{op = "tick", a = 1}), "unused field must be reset")
	testing.expect(t, !valid_inputs(Action{op = "begin", a = 0}), "sequence starts at one")
	testing.expect(t, !valid_inputs(Action{op = "cancel", a = 2}), "slot bound")
	testing.expect(t, !valid_inputs(Action{op = "complete", a = 1, c = -1}), "incarnation bound")
	testing.expect(t, valid_inputs(Action{op = "complete", a = 1, c = 7, b = true}))
}

@(test)
test_wake_after_capacity_publication :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
	step(t, &s, Action{op = "reconcile", a = 1}, true)
	step(t, &s, Action{op = "change", a = 0}, true)
	step(t, &s, Action{op = "begin", a = 2, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 1, b = true}, true)
	step(t, &s, Action{op = "reconcile", a = 2}, true)
	step(t, &s, Action{op = "change", a = 2}, true)
	step(t, &s, Action{op = "begin", a = 3, b = true}, false) // both slots busy
	testing.expect(t, snapshot(&s).deferred)
	step(t, &s, Action{op = "complete", a = 0, c = 1, b = true}, true)
	step(t, &s, Action{op = "tick"}, true)
	snap := snapshot(&s)
	testing.expect_value(t, snap.wakes, 1)
	testing.expect(t, snap.req)
	step(t, &s, Action{op = "begin", a = 3, b = true}, true)
	testing.expect_value(t, snapshot(&s).slots[0].ser, 3)
}

@(test)
test_busy_draw_retains_damage_and_tick_wakes :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "busy"}, true) // the real nested-draw path
	snap := snapshot(&s)
	testing.expect(t, snap.deferred && !snap.req)
	testing.expect_value(t, snap.demand, 1)
	step(t, &s, Action{op = "change", a = 0}, false) // coalesces: no second request
	snap = snapshot(&s)
	testing.expect(t, snap.deferred && !snap.req)
	testing.expect_value(t, snap.demand, 2)
	step(t, &s, Action{op = "tick"}, true)
	snap = snapshot(&s)
	testing.expect(t, snap.req && !snap.deferred)
	testing.expect_value(t, snap.wakes, 1)
	step(t, &s, Action{op = "close"}, true)
	step(t, &s, Action{op = "busy"}, false) // a closing window retains nothing
	testing.expect(t, !snapshot(&s).deferred)
}

@(test)
test_resize_suspends_and_resumes :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "resize", b = false}, false)
	snap := snapshot(&s)
	testing.expect(t, snap.susp && !snap.req)
	step(t, &s, Action{op = "change", a = 0}, false)
	testing.expect(t, !snapshot(&s).req)
	step(t, &s, Action{op = "resize", b = true}, true)
	snap = snapshot(&s)
	testing.expect(t, !snap.susp && snap.req)
}

@(test)
test_close_with_pending_work_drains_then_destroys :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
	step(t, &s, Action{op = "close"}, true)
	step(t, &s, Action{op = "change", a = 0}, false)
	step(t, &s, Action{op = "drain"}, false) // the encoded frame is still unresolved
	step(t, &s, Action{op = "reconcile", a = 0}, true) // never committed: abandoned
	testing.expect_value(t, snapshot(&s).released, 1)
	step(t, &s, Action{op = "drain"}, true)
	step(t, &s, Action{op = "teardown"}, true)
	testing.expect_value(t, snapshot(&s).phase, 0)
	step(t, &s, Action{op = "init"}, true)
	testing.expect_value(t, snapshot(&s).phase, 1)
}

@(test)
test_stale_completion_ignored :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
	step(t, &s, Action{op = "reconcile", a = 1}, true)
	step(t, &s, Action{op = "complete", a = 0, c = 9, b = true}, false) // another incarnation
	testing.expect_value(t, snapshot(&s).created, 1)
	testing.expect_value(t, snapshot(&s).released, 0)
	step(t, &s, Action{op = "change", a = 1}, true)
	step(t, &s, Action{op = "complete", a = 0, c = 1, b = true}, true)
	snap := snapshot(&s)
	testing.expect_value(t, snap.ack, 1)
	testing.expect(t, snap.ack < snap.demand)
	step(t, &s, Action{op = "complete", a = 0, c = 1, b = true}, false) // duplicate
}

// Out-of-order use is a malformed action, not a model rejection.
@(test)
test_reopen_requires_teardown :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	testing.expect(t, !apply_step(&s, Action{op = "init"}), "init while live")
	testing.expect(t, !apply_step(&s, Action{op = "bogus"}), "unknown op")
}

// Mutation check 1: a deliberately corrupted expectation must fail on that step.
@(test)
test_corrupted_expectation_fails :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "change", a = 0}, false) // the first request is outstanding
	exp := Expected{action = Action{op = "change", a = 0}, st = snapshot(&s), ok = false}
	diffs := make([dynamic]q.Field_Diff, context.temp_allocator)
	testing.expect(t, compare(&s, exp, &diffs), "unmodified expectation matches")
	testing.expect_value(t, len(diffs), 0)

	exp.st.demand += 1
	clear(&diffs)
	testing.expect(t, !compare(&s, exp, &diffs), "a corrupted demand fails")
	testing.expect(t, len(diffs) >= 1)

	exp.st.demand -= 1
	exp.st.released += 1
	clear(&diffs)
	testing.expect(t, !compare(&s, exp, &diffs), "a corrupted release count fails")
}

// Mutation check 2: a corrupted implementation is detected against a correct expectation, by
// the field comparison and by the independent invariant.
@(test)
test_corrupted_implementation_fails :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "begin", a = 1, b = true}, true)
	step(t, &s, Action{op = "prepare", b = true}, true)
	step(t, &s, Action{op = "encode", a = 0, b = true}, true)
	exp := Expected{action = Action{op = "encode", a = 0, b = true}, st = snapshot(&s), ok = true}
	diffs := make([dynamic]q.Field_Diff, context.temp_allocator)
	testing.expect(t, compare(&s, exp, &diffs), "the real state matches")

	s.h.lc.created -= 1 // a lost release obligation
	clear(&diffs)
	testing.expect(t, !compare(&s, exp, &diffs), "a dropped obligation is detected")
	s.h.lc.created += 1

	s.h.lc.slots[1] = s.h.lc.slots[0] // a duplicated incarnation
	clear(&diffs)
	testing.expect(t, !compare(&s, exp, &diffs), "a duplicate incarnation is detected")
	s.h.lc.slots[1] = {}
}

// ---- controller-facing scenarios on the real scenario host ------------------------------------------

@(test)
test_wheel_deadlines_literal :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s) {return}
	defer cleanup(&s)

	step(t, &s, Action{op = "wheel", c = 10}, true)
	testing.expect_value(t, snapshot(&s).dl, 160)
	testing.expect_value(t, snapshot(&s).arms, 1)
	step(t, &s, Action{op = "wheel", c = 40}, true)
	testing.expect_value(t, snapshot(&s).dl, 190)
	step(t, &s, Action{op = "stale", c = 160}, true) // the superseded token has no effect
	testing.expect_value(t, snapshot(&s).svc, 0)
	step(t, &s, Action{op = "timer", c = 160}, true) // early: kept and re-armed
	testing.expect_value(t, snapshot(&s).dl, 190)
	step(t, &s, Action{op = "timer", c = 189}, true)
	step(t, &s, Action{op = "timer", c = 190}, true) // due: one settlement
	snap := snapshot(&s)
	testing.expect_value(t, snap.dl, 0)
	testing.expect_value(t, snap.svc, 3)
	testing.expect_value(t, snap.cancels, 1)
	step(t, &s, Action{op = "timer", c = 190}, false) // duplicate: nothing pending
	testing.expect_value(t, snapshot(&s).svc, 3)
}

@(test)
test_release_variants_decide_replay_delivery :: proc(t: ^testing.T) {
	// 0: an unmoved click replays once.
	s: State
	if !fresh(t, &s) {return}
	step(t, &s, Action{op = "rdown", c = 5}, true)
	testing.expect(t, snapshot(&s).cap)
	step(t, &s, Action{op = "rup", a = 0, c = 6}, true)
	snap := snapshot(&s)
	testing.expect(t, !snap.cap)
	testing.expect_value(t, snap.rep, 1)
	// 4: a pixel-only resize latched with the release drops the click, counted.
	step(t, &s, Action{op = "rdown", c = 20}, true)
	step(t, &s, Action{op = "rup", a = 4, c = 30}, true)
	snap = snapshot(&s)
	testing.expect_value(t, snap.rep, 1)
	testing.expect_value(t, snap.rdrop, 1)
	step(t, &s, Action{op = "sdraw", c = 40}, true)
	// 3: a blur latched with the release comes first: nothing is delivered, window inactive.
	step(t, &s, Action{op = "rdown", c = 50}, true)
	step(t, &s, Action{op = "rup", a = 3, c = 60}, true)
	snap = snapshot(&s)
	testing.expect_value(t, snap.rep, 1)
	testing.expect(t, !snap.act && !snap.cap)
	cleanup(&s)

	// 1: motion beyond the threshold is a pan, never a click.
	if !fresh(t, &s) {return}
	step(t, &s, Action{op = "rdown", c = 5}, true)
	step(t, &s, Action{op = "rup", a = 1, c = 6}, true)
	testing.expect_value(t, snapshot(&s).rep, 0)
	cleanup(&s)

	// 5: a close latched with the release discards the release.
	if !fresh(t, &s) {return}
	defer cleanup(&s)
	step(t, &s, Action{op = "rdown", c = 5}, true)
	step(t, &s, Action{op = "rup", a = 5, c = 6}, true)
	snap = snapshot(&s)
	testing.expect(t, !snap.sl)
	testing.expect_value(t, snap.rep, 0)
	testing.expect_value(t, snap.rdrop, 0)
}

@(test)
test_scenario_inputs_are_validated :: proc(t: ^testing.T) {
	testing.expect(t, valid_inputs(Action{op = "wheel", c = 10}))
	testing.expect(t, !valid_inputs(Action{op = "wheel", c = -1}))
	testing.expect(t, !valid_inputs(Action{op = "wheel", a = 1, c = 10}), "unused field must be reset")
	testing.expect(t, valid_inputs(Action{op = "rup", a = 5, c = 1}))
	testing.expect(t, !valid_inputs(Action{op = "rup", a = 6, c = 1}))
	testing.expect(t, !valid_inputs(Action{op = "timer", b = true, c = 1}))
}

// ---- ITF-level mutation checks ------------------------------------------------------------------------
//
// Hand-derived expected rows (never taken from the implementation) are decoded from real ITF
// text and replayed through q.replay_trace. Mutating one expected field must fail with
// State_Mismatch at exactly that row and field, carrying the expected and the actual value.

Row :: struct {
	op:  string,
	a:   int,
	c:   int,
	b:   bool,
	st:  Exp_S,
	ok:  bool,
}

opened :: proc() -> Exp_S {
	return Exp_S{phase = 1, gen = 1, dsc = 1, demand = 1, next_inc = 1, req = true, pg = 1, sl = true, act = true}
}

// init, begin(seq 1), prepare, encode(slot 0): the first published frame.
good_rows :: proc() -> [4]Row {
	s0 := opened()
	s1 := s0
	s1.req = false
	s1.slots[0] = Slot_E{ss = 1, inc = 1, seq = 1, ser = 1}
	s1.next_inc = 2
	s2 := s1
	s2.has_prep = true
	s2.pgen = 1
	s2.pdsc = 1
	s3 := s2
	s3.slots[0].ss = 2
	s3.slots[0].sub = true
	s3.created = 1
	return [4]Row {
		{op = "init", st = s0, ok = true},
		{op = "begin", a = 1, b = true, st = s1, ok = true},
		{op = "prepare", b = true, st = s2, ok = true},
		{op = "encode", a = 0, b = true, st = s3, ok = true},
	}
}

write_state :: proc(sb: ^strings.Builder, e: Exp_S) {
	fmt.sbprintf(
		sb,
		`{{"phase":%d,"gen":%d,"dsc":%d,"demand":%d,"ack":%d,"hasPrep":%t,"pgen":%d,"pdsc":%d,"slots":[`,
		e.phase, e.gen, e.dsc, e.demand, e.ack, e.has_prep, e.pgen, e.pdsc,
	)
	for sl, i in e.slots {
		if i > 0 {
			strings.write_string(sb, ",")
		}
		fmt.sbprintf(sb, `{{"ss":%d,"inc":%d,"seq":%d,"ser":%d,"sub":%t}}`, sl.ss, sl.inc, sl.seq, sl.ser, sl.sub)
	}
	fmt.sbprintf(
		sb,
		`],"nextInc":%d,"created":%d,"released":%d,"cacheWait":%d,"deferred":%t,"req":%t,"susp":%t,"wakes":%d,"failed":%t,"pinned":%t,"violation":%t,"pg":%d,`,
		e.next_inc, e.created, e.released, e.cache_wait, e.deferred, e.req, e.susp, e.wakes, e.failed, e.pinned, e.violation, e.pg,
	)
	fmt.sbprintf(
		sb,
		`"dl":%d,"arms":%d,"cancels":%d,"svc":%d,"cap":%t,"rep":%d,"rdrop":%d,"sl":%t,"act":%t,"tm":%d}}`,
		e.dl, e.arms, e.cancels, e.svc, e.cap, e.rep, e.rdrop, e.sl, e.act, e.tm,
	)
}

trace_json :: proc(rows: [4]Row) -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, `{"#meta":{"source":"hand-derived from window.qnt"},"vars":["op","a","c","b","st","ok"],"states":[`)
	for r, i in rows {
		if i > 0 {
			strings.write_string(&sb, ",\n")
		}
		fmt.sbprintf(&sb, `{{"#meta":{{"index":%d}},"op":"%s","a":%d,"c":%d,"b":%t,"st":`, i, r.op, r.a, r.c, r.b)
		write_state(&sb, r.st)
		fmt.sbprintf(&sb, `,"ok":%t}}`, r.ok)
	}
	strings.write_string(&sb, "]}")
	return strings.to_string(sb)
}

run_trace :: proc(t: ^testing.T, src: string) -> (ok: bool, f: q.Failure, track: ^mem.Tracking_Allocator) {
	track = new(mem.Tracking_Allocator)
	mem.tracking_allocator_init(track, context.allocator)
	context.allocator = mem.tracking_allocator(track)
	tr: q.Trace
	err := q.parse_trace(&tr, transmute([]byte)src, context.allocator)
	testing.expectf(t, err == nil, "trace should parse: %s", q.error_string(err))
	if err != nil {
		return false, {}, track
	}
	ok = q.replay_trace(driver(), &tr, "inline.itf.json", &f)
	q.destroy_trace(&tr)
	return
}

finish :: proc(t: ^testing.T, f: ^q.Failure, track: ^mem.Tracking_Allocator) {
	backing := track.backing
	context.allocator = mem.tracking_allocator(track)
	q.destroy_failure(f)
	testing.expectf(t, len(track.allocation_map) == 0, "%d leaked allocations", len(track.allocation_map))
	testing.expectf(t, len(track.bad_free_array) == 0, "%d bad frees", len(track.bad_free_array))
	mem.tracking_allocator_destroy(track)
	free(track, backing)
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "window",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
		cleanup = cleanup,
	}
}

@(test)
test_good_hand_derived_trace_replays_without_leaks :: proc(t: ^testing.T) {
	ok, f, track := run_trace(t, trace_json(good_rows()))
	testing.expectf(t, ok, "failure: kind %v step %d diffs %v", f.kind, f.step, f.diffs)
	finish(t, &f, track)
}

Mutation :: struct {
	row:      int,
	field:    string,
	expected: string,
	actual:   string,
	mutate:   proc(r: ^[4]Row),
}

@(test)
test_mutated_rows_fail_at_the_intended_row_and_field :: proc(t: ^testing.T) {
	cases := [?]Mutation {
		// The init row: identity, counters, flags and every scenario field.
		{0, "st.ack", "1", "0", proc(r: ^[4]Row) {r[0].st.ack = 1}},
		{0, "st.req", "false", "true", proc(r: ^[4]Row) {r[0].st.req = false}},
		{0, "st.nextInc", "7", "1", proc(r: ^[4]Row) {r[0].st.next_inc = 7}},
		{0, "st.slots[1].inc", "3", "0", proc(r: ^[4]Row) {r[0].st.slots[1].inc = 3}},
		{0, "st.sl", "false", "true", proc(r: ^[4]Row) {r[0].st.sl = false}},
		{0, "st.act", "false", "true", proc(r: ^[4]Row) {r[0].st.act = false}},
		{0, "st.dl", "160", "0", proc(r: ^[4]Row) {r[0].st.dl = 160}},
		{0, "st.cap", "true", "false", proc(r: ^[4]Row) {r[0].st.cap = true}},
		// Later rows: slot identity, optional prepared stamp, counters, the result flag.
		{1, "st.slots[0].inc", "5", "1", proc(r: ^[4]Row) {r[1].st.slots[0].inc = 5}},
		{1, "st.slots[0].seq", "2", "1", proc(r: ^[4]Row) {r[1].st.slots[0].seq = 2}},
		{1, "st.slots[0].ser", "3", "1", proc(r: ^[4]Row) {r[1].st.slots[0].ser = 3}},
		{1, "st.hasPrep", "true", "false", proc(r: ^[4]Row) {r[1].st.has_prep = true}},
		{1, "ok", "false", "true", proc(r: ^[4]Row) {r[1].ok = false}},
		{1, "st.rep", "1", "0", proc(r: ^[4]Row) {r[1].st.rep = 1}},
		{2, "st.hasPrep", "false", "true", proc(r: ^[4]Row) {r[2].st.has_prep = false}},
		{2, "st.pgen", "0", "1", proc(r: ^[4]Row) {r[2].st.pgen = 0}},
		{2, "st.arms", "1", "0", proc(r: ^[4]Row) {r[2].st.arms = 1}},
		{3, "st.created", "0", "1", proc(r: ^[4]Row) {r[3].st.created = 0}},
		{3, "st.slots[0].sub", "false", "true", proc(r: ^[4]Row) {r[3].st.slots[0].sub = false}},
		{3, "st.slots[0].ss", "3", "2", proc(r: ^[4]Row) {r[3].st.slots[0].ss = 3}},
		{3, "st.rdrop", "2", "0", proc(r: ^[4]Row) {r[3].st.rdrop = 2}},
	}
	for c in cases {
		rows := good_rows()
		c.mutate(&rows)
		ok, f, track := run_trace(t, trace_json(rows))
		testing.expectf(t, !ok, "mutation of %s at row %d replayed clean", c.field, c.row)
		testing.expect_value(t, f.kind, q.Failure_Kind.State_Mismatch)
		testing.expect_value(t, f.step, c.row)
		found := false
		for d in f.diffs {
			if d.field == c.field {
				found = true
				testing.expect_value(t, d.expected, c.expected)
				testing.expect_value(t, d.actual, c.actual)
			}
		}
		testing.expectf(t, found, "no diff for %s at row %d", c.field, c.row)
		finish(t, &f, track)
	}
}

@(test)
test_malformed_rows_are_rejected_with_the_right_kind :: proc(t: ^testing.T) {
	good := strings.clone(trace_json(good_rows()))
	defer delete(good)
	Bad :: struct {
		from, to: string,
		kind:     q.Failure_Kind,
		step:     int,
	}
	cases := [?]Bad {
		{`"dl":0,`, ``, .Decode, 0}, // a missing field
		{`"tm":0}`, `"tm":0,"extra":1}`, .Decode, 0}, // an extra field
		{`"cap":false`, `"cap":0`, .Decode, 0}, // a wrong type
		{`"op":"prepare"`, `"op":"bogus"`, .Action_Rejected, 2}, // an unknown tag
		{`"op":"prepare"`, `"op":"init"`, .Action_Rejected, 2}, // repeated init while live
		{`"op":"encode","a":0`, `"op":"encode","a":9`, .Action_Rejected, 3}, // a slot out of range
	}
	for c in cases {
		src, _ := strings.replace(good, c.from, c.to, 1, context.temp_allocator)
		testing.expectf(t, src != good, "the mutation %q applied", c.from)
		ok, f, track := run_trace(t, src)
		testing.expectf(t, !ok, "malformed trace (%s) replayed clean", c.from)
		testing.expect_value(t, f.kind, c.kind)
		testing.expect_value(t, f.step, c.step)
		finish(t, &f, track)
	}
}
