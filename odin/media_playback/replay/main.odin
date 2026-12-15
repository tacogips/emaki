package main

// External replay of odin/media_playback/lifecycle.qnt ITF traces.
//
// Only the operation inputs (op, in_n) are read from a trace step. Every transition runs
// through the PUBLIC manual-executor API of odin/media_playback, the same take_work,
// job_advance, job_event and deliver procedures that the threaded executor and pump use,
// against a real rich.Video row in a real rich.Rich_Store, a scripted source (five 2x2
// frames at 10 Hz, 500 ms) and a scripted clock. The expected state is never copied into
// the implementation; compare only appends diffs.
//
// Compared after init and after every step:
//   session: phase, binding and request generations, current/active/pending identities,
//   next sequence, display slot, last acknowledged slot, outcome, recovery count, lease
//   balance; rich row: tag, resume tag while Loading, position, last slot, exactness; the
//   Ack of the latest delivery; provider release balance (frames created - released);
//   a second Video row with the same source stays untouched.
//
// stdout ends with one COVERAGE line that check.py parses.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:sort"
import "core:strings"
import mp ".."
import "../../rich"
import q "../../../vendor/raven/quint-odin"

RATE :: 10
LAST_SLOT :: 4

PROBE_INFO :: mp.Info {
	w           = 2,
	h           = 2,
	rate        = RATE,
	duration_ms = 500,
}

Action :: struct {
	op: string,
	n:  int,
}

Expected :: struct {
	phase:     string,
	bgen:      int,
	rgen:      int,
	cur:       int,
	seq:       int,
	shown:     int,
	last_ack:  int,
	outcome:   string,
	recovery:  int,
	leases:    int,
	pb:        string,
	resume:    string,
	pos:       int,
	last_slot: int,
	exact:     bool,
	accepted:  bool,
	pend_id:   int,
	active_id: int,
	have_ev:   bool,
	look:      string,
}

Serve_Mode :: enum {
	Normal,
	Late,
	Drop,
	Fail,
}

State :: struct {
	started:   bool,
	destroyed: bool,
	store:     rich.Rich_Store,
	text:      rich.Text_Buffer,
	vid:       u64,
	vid2:      u64,
	sess:      mp.Session,
	pix:       [16]u8,
	// executor
	job:       mp.Job,
	have_job:  bool,
	act:       mp.Action,
	rd_next:   u64,
	clock:     u64,
	fail_armed: bool,
	drop_done: bool,
	// observations of the replay itself
	last_ev:   mp.Event,
	have_ev:   bool,
	accepted:  bool,
	created:   int,
	released:  int,
	look_buf:  [32]u8,
	look:      string,
}

// ---------------------------------------------------------------------------
// Coverage (package level so run_cli's per-trace states aggregate)

cov_ops: map[string]int
cov_phase: map[string]int
cov_pb: map[string]int
cov_transitions: int
cov_accepted: int
cov_rejected: int
cov_recovery: int
cov_late_show: int
cov_late_drop: int
cov_stale: int
cov_duplicate: int

// Coverage storage uses the heap allocator, outside run_cli's leak tracking.
cov_bump :: proc(m: ^map[string]int, key: string) {
	heap := runtime.heap_allocator()
	if m^ == nil {
		m^ = make(map[string]int, 16, heap)
	}
	if key in m^ {
		m[key] += 1
		return
	}
	m[strings.clone(key, heap)] = 1
}

print_coverage :: proc() {
	dump :: proc(label: string, m: map[string]int) {
		keys := make([dynamic]string, 0, len(m), context.temp_allocator)
		for k in m {
			append(&keys, k)
		}
		sort.quick_sort(keys[:])
		b := strings.builder_make(context.temp_allocator)
		for k, i in keys {
			if i > 0 {
				strings.write_string(&b, ",")
			}
			fmt.sbprintf(&b, "%s:%d", k, m[k])
		}
		fmt.printfln("COVERAGE-%s %s", label, strings.to_string(b))
	}
	dump("ops", cov_ops)
	dump("phases", cov_phase)
	dump("pb", cov_pb)
	fmt.printfln(
		"COVERAGE transitions=%d accepted=%d rejected=%d recovery=%d late_show=%d late_drop=%d stale=%d duplicate=%d",
		cov_transitions,
		cov_accepted,
		cov_rejected,
		cov_recovery,
		cov_late_show,
		cov_late_drop,
		cov_stale,
		cov_duplicate,
	)
}

// ---------------------------------------------------------------------------
// Decoding

get_int :: proc(r: q.Record, name: string) -> (result: int, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	return q.expect_int(v, int)
}

get_bool :: proc(r: q.Record, name: string) -> (result: bool, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	return q.expect_bool(v)
}

get_str :: proc(r: q.Record, name: string, a: mem.Allocator) -> (result: string, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	s := q.expect_string(v) or_return
	return fmt.aprintf("%s", s, allocator = a), {}
}

get_rec :: proc(r: q.Record, name: string) -> (result: q.Record, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	return q.expect_record(v)
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (act: Action, err: q.Decode_Error) {
	act.op = get_str(row, "op", a) or_return
	act.n = get_int(row, "in_n") or_return
	return act, {}
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (e: Expected, err: q.Decode_Error) {
	s := get_rec(row, "s") or_return
	e.phase = get_str(s, "phase", a) or_return
	e.bgen = get_int(s, "bgen") or_return
	e.rgen = get_int(s, "rgen") or_return
	e.cur = get_int(s, "cur") or_return
	e.seq = get_int(s, "seq") or_return
	e.shown = get_int(s, "shown") or_return
	e.last_ack = get_int(s, "lastAck") or_return
	e.outcome = get_str(s, "outcome", a) or_return
	e.recovery = get_int(s, "recovery") or_return
	e.leases = get_int(s, "leases") or_return
	e.pb = get_str(s, "pb", a) or_return
	e.resume = get_str(s, "resume", a) or_return
	e.pos = get_int(s, "pos") or_return
	e.last_slot = get_int(s, "lastSlot") or_return
	e.exact = get_bool(s, "exact") or_return
	e.accepted = get_bool(s, "accepted") or_return
	pend := get_rec(s, "pend") or_return
	e.pend_id = get_int(pend, "id") or_return
	active := get_rec(s, "active") or_return
	e.active_id = get_int(active, "id") or_return
	e.have_ev = get_bool(s, "haveEv") or_return
	e.look = get_str(s, "look", a) or_return
	return e, {}
}

// ---------------------------------------------------------------------------
// Scripted source (only needed to satisfy the session contract; the replay is the executor)

stub_probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	return PROBE_INFO, .None
}

stub_open :: proc(ctx: rawptr, path: string, info: mp.Info, start: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	return {}, .Open
}

count_release :: proc(tok: rawptr) {
	c := cast(^int)tok
	c^ += 1
}

// ---------------------------------------------------------------------------
// Names

phase_name :: proc(p: mp.Phase) -> string {
	switch p {
	case .Detached:
		return "Detached"
	case .Probing:
		return "Probing"
	case .Idle:
		return "Idle"
	case .Decoding:
		return "Decoding"
	case .Unavailable:
		return "Unavailable"
	case .Disposed:
		return "Disposed"
	}
	return "?"
}

tag_name :: proc(t: rich.Playback_State) -> string {
	switch t {
	case .Unloaded:
		return "Unloaded"
	case .Loading:
		return "Loading"
	case .Ready:
		return "Ready"
	case .Playing:
		return "Playing"
	case .Paused:
		return "Paused"
	case .Ended:
		return "Ended"
	case .Unavailable:
		return "Unavailable"
	}
	return "?"
}

outcome_name :: proc(k: mp.Outcome_Kind) -> string {
	switch k {
	case .None:
		return "none"
	case .Stopped:
		return "stopped"
	case .Failed:
		return "failed"
	case .Ended:
		return "ended"
	}
	return "?"
}

// ---------------------------------------------------------------------------
// Executor

deliver_event :: proc(s: ^State, ev: ^mp.Event) -> mp.Ack {
	saved := ev^
	saved.frame = {}
	s.last_ev = saved
	s.have_ev = true
	ack := mp.deliver(&s.sess, ev)
	s.accepted = ack.accepted
	return ack
}

read_one :: proc(s: ^State, j: ^mp.Job, mode: Serve_Mode) {
	if s.fail_armed {
		s.fail_armed = false
		s.act = mp.job_advance(j, mp.Input{kind = .Item, item = .Failure, err = .Decode, elapsed_ms = s.clock}, nil)
		return
	}
	if s.rd_next <= LAST_SLOT {
		slot := s.rd_next
		pts, _ := mp.grid_ms(slot, RATE)
		origin, _ := mp.grid_ms(j.request.start_slot, RATE)
		due := pts - origin if pts > origin else 0
		// Arrive one millisecond early so the Wait/Wake path runs; a late frame arrives one
		// resolution step and a millisecond after its due time.
		elapsed := max(s.clock, due - 1 if due > 0 else 0)
		if mode == .Late && slot == LAST_SLOT {
			elapsed = max(elapsed, due + 101)
		}
		// Drop: the first frame read by this serve arrives late (unpinned, pin already consumed),
		// so the reducer looks ahead and releases it once a valid newer frame arrives.
		if mode == .Drop && !s.drop_done {
			s.drop_done = true
			elapsed = max(elapsed, due + 101)
		}
		s.clock = elapsed
		frame := mp.Frame {
			slot   = slot,
			pts_ms = pts,
			w      = 2,
			h      = 2,
			stride = 8,
			bytes  = s.pix[:],
			token  = &s.released,
			release = count_release,
		}
		s.created += 1
		s.rd_next += 1
		releases_before := s.released
		was_lookahead := j.drive.mode == .Lookahead
		candidate := j.drive.candidate
		s.act = mp.job_advance(j, mp.Input{kind = .Item, item = .Frame, slot = slot, pts_ms = pts, elapsed_ms = elapsed}, &frame)
		// job_advance consumes Release internally. It can return Show for the
		// successor in the very same call. Count only an actual release.
		replaced := !j.drive.candidate.present || j.drive.candidate.value != candidate.value
		if was_lookahead && candidate.present && replaced && s.released == releases_before + 1 {
			s.look = fmt.bprintf(s.look_buf[:], "release:%d", candidate.value)
			cov_late_drop += 1
		}
		return
	}
	// job_advance performs Release actions itself, so a dropped candidate is recognised by
	// the candidate slot recorded before the call.
	was_lookahead := j.drive.mode == .Lookahead
	candidate := j.drive.candidate
	s.act = mp.job_advance(j, mp.Input{kind = .Item, item = .EOF, elapsed_ms = s.clock}, nil)
	if was_lookahead && candidate.present {
		if s.act.kind == .Show {
			s.look = fmt.bprintf(s.look_buf[:], "show:%d", s.act.slot)
			cov_late_show += 1
		} else {
			s.look = fmt.bprintf(s.look_buf[:], "release:%d", candidate.value)
		}
	}
}

serve :: proc(s: ^State, mode: Serve_Mode) -> bool {
	if !s.have_job {
		return false
	}
	j := &s.job
	snap := mp.snapshot(&s.sess)
	stale := j.id.request_gen != snap.current.request_gen || j.id.binding_gen != snap.current.binding_gen
	if stale {
		cov_stale += 1
	}
	if j.kind == .Probe {
		ev: mp.Event
		if mode == .Fail {
			ev = mp.job_event(j, mp.Info{}, .Probe)
		} else {
			ev = mp.job_event(j, PROBE_INFO, .None)
		}
		deliver_event(s, &ev)
		mp.job_release(j)
		s.have_job = false
		return true
	}
	if mode == .Fail {
		s.fail_armed = true
	}
	for _ in 0 ..< 1000 {
		switch s.act.kind {
		case .None:
			s.act = mp.job_advance(j, mp.Input{kind = .Start}, nil)
		case .Open:
			s.rd_next = s.act.slot
			s.act = mp.job_advance(j, mp.Input{kind = .Opened, elapsed_ms = s.clock}, nil)
		case .Read:
			read_one(s, j, mode)
		case .Wait:
			s.clock = max(s.clock, j.drive.due_ms)
			s.act = mp.job_advance(j, mp.Input{kind = .Wake, elapsed_ms = s.clock}, nil)
		case .Release, .Close:
			s.act = mp.job_advance(j, mp.Input{kind = .Done, elapsed_ms = s.clock}, nil)
		case .Show:
			ev := mp.job_event(j, mp.Info{}, .None)
			ack := deliver_event(s, &ev)
			s.act = mp.job_advance(j, mp.Input{kind = .Ack, accepted = ack.accepted, elapsed_ms = s.clock}, nil)
			if !stale {
				return true
			}
		case .Finish:
			ev := mp.job_event(j, mp.Info{}, .None)
			deliver_event(s, &ev)
			mp.job_release(j)
			s.have_job = false
			s.act = {}
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------------------
// Applying inputs

apply_init :: proc(s: ^State, a: Action) -> bool {
	s^ = {}
	s.started = true
	for i in 0 ..< len(s.pix) {
		s.pix[i] = 255 if i % 4 == 3 else u8(i * 16)
	}
	rich.store_init(&s.store)
	if rich.buffer_init(&s.text, "clip") != .None {
		return false
	}
	metrics := rich.clamp_metrics(64, 48, 48)
	id1, e1 := rich.append_element(&s.store, &s.text, .Block, rich.Video{src = "local.mov"}, metrics)
	id2, e2 := rich.append_element(&s.store, &s.text, .Block, rich.Video{src = "local.mov"}, metrics)
	_, e3 := rich.append_element(&s.store, &s.text, .Block, rich.Image{src = "a.png", alt = "a"}, metrics)
	if e1 != .None || e2 != .None || e3 != .None {
		return false
	}
	s.vid, s.vid2 = id1, id2
	src := mp.Source {
		probe = stub_probe,
		open  = stub_open,
	}
	if mp.session_init_manual(&s.sess, src, mp.Output{}, context.allocator) != .None {
		return false
	}
	// A non-video element must be rejected by bind.
	if mp.bind(&s.sess, &s.store, 3) == .None {
		return false
	}
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	cov_transitions += 1
	cov_bump(&cov_ops, a.op)
	switch a.op {
	case "bind":
		snap := mp.snapshot(&s.sess)
		if snap.phase == .Detached {
			if mp.bind(&s.sess, &s.store, s.vid) != .None {
				return false
			}
		} else if snap.phase == .Disposed {
			if mp.bind(&s.sess, &s.store, s.vid) != .Protocol {
				return false
			}
		}
	case "take":
		j, st := mp.take_work(&s.sess)
		if st.kind == .OK {
			s.job = j
			s.have_job = true
			s.act = {}
			s.rd_next = 0
			s.clock = 0
			s.fail_armed = false
		}
	case "serve":
		return serve(s, .Normal)
	case "serveLate":
		return serve(s, .Late)
	case "serveDrop":
		s.drop_done = false
		return serve(s, .Drop)
	case "fail":
		return serve(s, .Fail)
	case "redeliver":
		if !s.have_ev {
			return false
		}
		ev := s.last_ev
		ack := mp.deliver(&s.sess, &ev)
		s.accepted = ack.accepted
		cov_duplicate += 1
	case "play":
		mp.play(&s.sess)
	case "pause":
		mp.pause(&s.sess)
	case "seek":
		mp.seek_ms(&s.sess, u64(a.n) * 100)
	case "step":
		mp.step(&s.sess, .Forward if a.n == 0 else .Backward)
	case "cancel":
		mp.cancel(&s.sess)
	case "dispose":
		mp.dispose(&s.sess)
	case "join":
		st := mp.join_destroy(&s.sess)
		if st.kind == .OK {
			s.destroyed = true
		}
	case:
		return false
	}
	return true
}

// ---------------------------------------------------------------------------
// Comparison

compare_state :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	cov_bump(&cov_phase, e.phase)
	cov_bump(&cov_pb, e.pb)
	if e.accepted {
		cov_accepted += 1
	} else {
		cov_rejected += 1
	}
	if e.recovery > 0 {
		cov_recovery += 1
	}

	view, found := rich.playback(&s.store, s.vid)
	ok = q.check_field(diffs, "row.found", true, found) && ok
	ok = q.check_field(diffs, "pb", e.pb, tag_name(view.state)) && ok
	if view.state == .Loading {
		ok = q.check_field(diffs, "resume", e.resume, tag_name(view.resume_state)) && ok
	}
	ok = q.check_field(diffs, "pos", e.pos, int(view.position_slot)) && ok
	ok = q.check_field(diffs, "lastSlot", e.last_slot, int(view.last_slot)) && ok
	ok = q.check_field(diffs, "exact", e.exact, view.last_slot_exact) && ok

	view2, found2 := rich.playback(&s.store, s.vid2)
	ok = q.check_field(diffs, "row2.found", true, found2) && ok
	ok = q.check_field(diffs, "row2.state", "Unloaded", tag_name(view2.state)) && ok
	ok = q.check_field(diffs, "row2.pos", 0, int(view2.position_slot)) && ok

	ok = q.check_field(diffs, "accepted", e.accepted, s.accepted) && ok
	ok = q.check_field(diffs, "haveEv", e.have_ev, s.have_ev) && ok
	ok = q.check_field(diffs, "look", e.look, s.look) && ok
	ok = q.check_field(diffs, "provider_outstanding", e.leases, s.created - s.released) && ok

	if s.destroyed {
		ok = q.check_field(diffs, "phase", e.phase, "Destroyed") && ok
		return ok
	}
	snap := mp.snapshot(&s.sess)
	ok = q.check_field(diffs, "phase", e.phase, phase_name(snap.phase)) && ok
	ok = q.check_field(diffs, "bgen", e.bgen, int(snap.binding_gen)) && ok
	ok = q.check_field(diffs, "rgen", e.rgen, int(snap.request_gen)) && ok
	ok = q.check_field(diffs, "cur", e.cur, int(snap.current.request_gen)) && ok
	ok = q.check_field(diffs, "pend", e.pend_id, int(snap.pending.request_gen)) && ok
	ok = q.check_field(diffs, "active", e.active_id, int(snap.active.request_gen)) && ok
	ok = q.check_field(diffs, "seq", e.seq, int(snap.sequence)) && ok
	ok = q.check_field(diffs, "shown.present", e.shown >= 0, snap.shown_slot.present) && ok
	if e.shown >= 0 {
		ok = q.check_field(diffs, "shown", e.shown, int(snap.shown_slot.value)) && ok
	}
	ok = q.check_field(diffs, "lastAck.present", e.last_ack >= 0, snap.last_ack.present) && ok
	if e.last_ack >= 0 {
		ok = q.check_field(diffs, "lastAck", e.last_ack, int(snap.last_ack.value)) && ok
	}
	ok = q.check_field(diffs, "outcome", e.outcome, outcome_name(snap.outcome.kind)) && ok
	ok = q.check_field(diffs, "recovery", e.recovery, int(snap.recovery_count)) && ok
	ok = q.check_field(diffs, "leases", e.leases, int(snap.lease_balance)) && ok
	return ok
}

cleanup :: proc(s: ^State) {
	if !s.started {
		return
	}
	if !s.destroyed {
		if s.have_job {
			mp.job_release(&s.job)
			s.have_job = false
		}
		mp.dispose(&s.sess)
		_ = mp.join_destroy(&s.sess)
	}
	rich.buffer_destroy(&s.text)
	rich.store_destroy(&s.store)
	s.started = false
}

action_name :: proc(a: Action) -> string {
	return a.op
}

driver_init :: proc(s: ^State, a: Action) -> bool {
	return a.op == "init" && apply_init(s, a)
}

driver_step :: proc(s: ^State, a: Action) -> bool {
	return a.op != "init" && apply_step(s, a)
}

main :: proc() {
	d := q.Driver(State, Expected, Action) {
		name            = "media_playback",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = driver_init,
		apply_step      = driver_step,
		compare         = compare_state,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	code := q.run_cli(d)
	print_coverage()
	os.exit(code)
}
