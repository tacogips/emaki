#+build darwin
package main

import "core:fmt"
import "core:mem"
import "core:os"
import av "../../media_playback/avfoundation"
import mp "../../media_playback"
import "../../rich"
import d "../decisions"
import q "../../../vendor/raven/quint-odin"

Action :: struct {op: string, arg: int}

Sample :: struct {
	refs, released: int,
	pixels: [4]u8,
}

release :: proc(token: rawptr) {
	s := (^Sample)(token)
	s.released += 1
	_ = av.backing_drop(&s.refs)
}

State :: struct {
	text: rich.Text_Buffer,
	store: rich.Rich_Store,
	vid: u64,
	session: mp.Session,
	session_ids: [2]u64,
	epoch, req: int,
	samples: [2]Sample,
	job: mp.Job,
	event: mp.Event,
	active: bool,
	display: mp.Display_Stamp,
	shown: int,
	held: mp.Frame,
	disposed, joined, closed: bool,
	slots: [2]d.Slot,
	stamps: [2]mp.Display_Stamp,
	keys: [2]int,
	submitted: [2]bool,
	emitted, acquired, retains, retired, rollbacks, publications, pool: int,
	accepted, published, retained_first: bool,
	status: string,
}

frame_key :: proc(st: ^State, f: mp.Frame) -> int {
	if f.release == nil {return 0}
	for id, i in st.session_ids {
		if id == f.stamp.session_id && id != 0 {
			return ((i+1)*100 + int(f.stamp.id.request_gen))*10 + int(f.backing_serial)
		}
	}
	return -1
}

probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	return {}, .Protocol
}

open :: proc(ctx: rawptr, path: string, info: mp.Info, start: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	return {}, .Protocol
}

start :: proc(st: ^State) -> bool {
	if st.epoch >= 2 {return false}
	if mp.session_init_manual(&st.session, {probe = probe, open = open}, {}, context.allocator) != .None {return false}
	st.session_ids[st.epoch] = mp.session_id(&st.session)
	st.epoch += 1
	st.disposed, st.joined = false, false
	for &sample in st.samples {
		if sample.refs != 0 {return false}
		sample.refs = 1
	}
	if mp.bind(&st.session, &st.store, st.vid) != .None {return false}
	job, status := mp.take_work(&st.session)
	if status.kind != .OK {return false}
	defer mp.job_release(&job)
	ev := mp.job_event(&job, {w = 1, h = 1, rate = 10, duration_ms = 100}, .None)
	ack := mp.deliver(&st.session, &ev)
	st.req = int(mp.snapshot(&st.session).request_gen)
	return ack.accepted && st.session_ids[0] != st.session_ids[1]
}

initialize :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || a.arg != 0 {return false}
	st^ = {status = "Ok"}
	rich.store_init(&st.store)
	if rich.buffer_init(&st.text, "fixture") != .None {return false}
	id, err := rich.append_element(&st.store, &st.text, .Block, rich.Video{src = "one.mov"}, rich.clamp_metrics(64,48,48))
	st.vid = id
	return err == .None && start(st)
}

emit :: proc(st: ^State, sample: int) -> bool {
	if st.active || sample < 1 || sample > 2 {return false}
	j, status := mp.take_work(&st.session)
	if status.kind != .OK {return false}
	st.job, st.active = j, true
	if mp.job_advance(&st.job, {kind = .Start}, nil).kind != .Open {return false}
	if mp.job_advance(&st.job, {kind = .Opened}, nil).kind != .Read {return false}
	b := &st.samples[sample-1]
	if b.refs <= 0 {return false}
	av.backing_emit_add(&b.refs)
	st.emitted += 1
	f := mp.Frame{w = 1, h = 1, stride = 4, bytes = b.pixels[:], token = b,
	              backing_serial = u64(sample), emission_id = u64(st.emitted), release = release}
	act := mp.job_advance(&st.job, {kind = .Item, item = .Frame}, &f)
	if act.kind != .Show {return false}
	st.event = mp.job_event(&st.job, {}, .None)
	return st.event.kind == .Show && st.event.frame.release != nil
}

deliver :: proc(st: ^State) -> bool {
	if !st.active {return false}
	ev := &st.event
	sample := ev.frame.backing_serial
	ack := mp.deliver(&st.session, ev)
	st.accepted = ack.accepted
	if ack.accepted {
		st.display = {mp.session_id(&st.session), ack.id, ack.sequence, 0}
		st.shown = (st.epoch*100+int(ack.id.request_gen))*10 + int(sample)
	} else {
		st.status = "Stale"
	}
	act := mp.job_advance(&st.job, {kind = .Ack, accepted = ack.accepted}, nil)
	// A paused seek to the estimated last slot probes for one more item.
	if act.kind == .Read {act = mp.job_advance(&st.job, {kind = .Item, item = .EOF}, nil)}
	if act.kind == .Close {act = mp.job_advance(&st.job, {kind = .Done}, nil)}
	if act.kind == .Finish {
		end := mp.job_event(&st.job, {}, .None)
		_ = mp.deliver(&st.session, &end)
	} else if ack.accepted {
		return false
	}
	mp.job_release(&st.job)
	st.active = false
	st.event = {}
	if ack.accepted {st.status = "Show"}
	return true
}

stamp :: proc(s: mp.Display_Stamp) -> d.Stamp {
	return {s.session_id, s.id.binding_gen, s.id.request_gen, s.sequence, s.slot}
}

encode :: proc(st: ^State, mode: int) -> bool {
	if st.held.release == nil || st.closed || st.disposed {return false}
	if d.preflight(true, st.pool, 2) == .Full {
		st.status = "Full"
		return true
	}
	f := &st.held
	defer mp.release_frame(f)
	if !mp.display_current(&st.session, f.stamp) {
		st.status = "Stale"
		return true
	}
	i := 0 if st.slots[0].phase == .Vacant else 1
	imported := d.import_effect(st.slots[i].generation+1, stamp(f.stamp), 1, mode != 1)
	if mode == 1 {
		st.rollbacks += 1
		st.status = "Mapping"
		return imported.phase == .Vacant
	}
	if st.slots[i].phase != .Vacant {return false}
	st.pool += 1
	st.retains += 1
	st.retained_first = mp.snapshot(&st.session).consumer_held && f.release != nil
	st.stamps[i] = f.stamp
	st.keys[i] = frame_key(st, f^)
	st.slots[i] = imported
	st.slots[i].phase = d.draw_effect(imported.phase, mode != 2)
	if mode == 2 {
		if d.cancel_effect(.Ready, false).retired {return false}
		st.status = "Ready"
	} else {
		st.status = "Bound"
	}
	return true
}

command :: proc(st: ^State, a: Action) -> bool {
	i := a.arg
	if i < 0 || i > 1 {return false}
	slot := &st.slots[i]
	r := d.Receipt{1,slot.generation,u32(i),stamp(st.stamps[i]),1}
	switch a.op {
	case "forgeStamp": r.stamp.sequence += 1
	case "forgeRoute": r.route = 2
	case "oldGeneration": r.generation -= 1
	}
	gate := d.receipt_gate(1, st.slots[:], r, .Discard if a.op == "cancel" else .Poll)
	if gate != .Ok {
		if gate != .Stale {return false}
		st.status = "Stale"
		return true
	}
	current := mp.display_current(&st.session, st.stamps[i])
	e: d.Poll_Effect
	switch a.op {
	case "submit":
		if !current || st.submitted[i] {return false}
		st.submitted[i] = true
		return true
	case "reject":
		if st.submitted[i] {return false}
		st.status = "Refused"
		return true
	case "cancel":
		e = d.cancel_effect(slot.phase, !st.submitted[i])
		if st.submitted[i] {st.status = "Phase"}
	case "pending", "complete", "error":
		obs := d.Poll_Result.Pending
		if a.op == "pending" {
			st.status = "Pending"
		} else if !st.submitted[i] {
			return false
		} else if a.op == "error" {
			obs, st.status = .GPU_Error, "GPU_Error"
		} else {
			obs = .Ok
		}
		e = d.poll_effect(slot.phase, obs, current)
	case: return false
	}
	if e.publishable {
		st.published = true
		st.publications += 1
		st.status = "Publish"
	}
	slot.phase = e.phase
	if e.retired {
		st.pool -= 1
		st.retired += 1
		st.submitted[i] = false
		st.keys[i] = 0
	}
	return true
}
step :: proc(st: ^State, a: Action) -> bool {
	st.status = "Ok"
	st.accepted, st.published, st.retained_first = false, false, false
	switch a.op {
	case "invalidRow", "seek", "deliver", "acquire", "drop", "dispose", "join", "restart", "close":
		if a.arg != 0 {return false}
	case "emit": return emit(st, a.arg)
	case "encode": return a.arg >= 0 && a.arg <= 2 && encode(st, a.arg)
	case "submit", "reject", "cancel", "pending", "complete", "error", "forgeStamp", "forgeRoute", "oldGeneration":
		return command(st, a)
	case: return false
	}
	switch a.op {
	case "invalidRow":
		items := rich.elements(&st.store)
		if len(items) != 1 {return false}
		row := [1]rich.Rich_Element{items[0]}
		row[0].media = rich.Video{src = "other.mov"}
		if rich.replace_elements(&st.store, rich.buffer_text(&st.text), row[:]) != .None {return false}
		before := mp.snapshot(&st.session)
		if mp.display_current(&st.session, st.display) {return false}
		after := mp.snapshot(&st.session)
		if before.phase != after.phase || before.lease_balance != after.lease_balance ||
		   before.current != after.current || before.sequence != after.sequence {return false}
		row[0].media = rich.Video{src = "one.mov"}
		if rich.replace_elements(&st.store, rich.buffer_text(&st.text), row[:]) != .None {return false}
		st.status = "Stale"
	case "seek":
		if mp.seek_ms(&st.session, 0).kind != .OK {return false}
		st.req = int(mp.snapshot(&st.session).request_gen)
	case "deliver": return deliver(st)
	case "acquire":
		f, status := mp.acquire_frame(&st.session)
		#partial switch status.kind {
		case .OK:
			st.held = f
			st.acquired += 1
			if f.stamp.id.binding_gen != 1 || f.stamp.sequence != 1 || f.stamp.slot != 0 || f.stamp != st.display || !mp.display_current(&st.session, f.stamp) {return false}
		case .Busy: st.status = "Busy"
		case .Empty: st.status = "Empty"
		case: return false
		}
	case "drop":
		if st.held.release == nil {return false}
		mp.release_frame(&st.held)
	case "dispose":
		if st.disposed {return false}
		mp.dispose(&st.session)
		st.disposed, st.shown = true, 0
		for &sample in st.samples {_ = av.backing_drop(&sample.refs)}
	case "join":
		#partial switch mp.join_destroy(&st.session).kind {
		case .OK: st.joined = true
		case .Busy: st.status = "Busy"
		case: return false
		}
	case "restart": return st.joined && !st.closed && start(st)
	case "close":
		if !st.joined {return false}
		if st.pool > 0 {st.status = "Busy"} else {st.closed = true}
	}
	return true
}

cleanup :: proc(st: ^State) {
	if st.vid == 0 {return}
	mp.release_frame(&st.held)
	if st.active {
		mp.release_frame(&st.event.frame)
		mp.job_release(&st.job)
	}
	if !st.joined {
		mp.dispose(&st.session)
		_ = mp.join_destroy(&st.session)
	}
	if !st.disposed {
		for &sample in st.samples {_ = av.backing_drop(&sample.refs)}
	}
	rich.buffer_destroy(&st.text)
	rich.store_destroy(&st.store)
}

name :: proc(a: Action) -> string {return a.op}

main :: proc() {
	driver := q.Driver(State, Expected, Action){
		name = "video_source", decode_action = decode_action, decode_expected = decode_expected,
		apply_init = initialize, apply_step = step, compare = compare, cleanup = cleanup, action_name = name,
	}
	os.exit(q.run_cli(driver))
}

get_int :: proc(r: q.Record, name: string) -> (result: int, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	return q.expect_int(v, int)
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

Expected :: struct {
	s_epoch, s_req, s_mail, s_shown, s_valid, s_held, s_disposed, s_joined, s_closed, s_emitted, s_acquired, s_retains, s_retired, s_rollbacks, s_publications: int,
	v_outstanding, v_refs1, v_refs2, v_originals, v_releases, v_leases, v_poolRefs, v_accepted, v_published, v_retainedFirst: int,
	a_gen, a_phase, a_stamp, a_submitted: int,
	b_gen, b_phase, b_stamp, b_submitted: int,
	status: string,
}

decode_action :: proc(row: q.Record, alloc: mem.Allocator) -> (a: Action, err: q.Decode_Error) {
	a.op = get_str(row, "op", alloc) or_return
	a.arg = get_int(row, "arg") or_return
	return a, {}
}

decode_expected :: proc(row: q.Record, alloc: mem.Allocator) -> (e: Expected, err: q.Decode_Error) {
	s := get_rec(row, "s") or_return
	v := get_rec(row, "v") or_return
	a := get_rec(s, "a") or_return
	b := get_rec(s, "b") or_return
	e.s_epoch = get_int(s, "epoch") or_return
	e.s_req = get_int(s, "req") or_return
	e.s_mail = get_int(s, "mail") or_return
	e.s_shown = get_int(s, "shown") or_return
	e.s_valid = get_int(s, "valid") or_return
	e.s_held = get_int(s, "held") or_return
	e.s_disposed = get_int(s, "disposed") or_return
	e.s_joined = get_int(s, "joined") or_return
	e.s_closed = get_int(s, "closed") or_return
	e.s_emitted = get_int(s, "emitted") or_return
	e.s_acquired = get_int(s, "acquired") or_return
	e.s_retains = get_int(s, "retains") or_return
	e.s_retired = get_int(s, "retired") or_return
	e.s_rollbacks = get_int(s, "rollbacks") or_return
	e.s_publications = get_int(s, "publications") or_return
	e.v_outstanding = get_int(v, "outstanding") or_return
	e.v_refs1 = get_int(v, "refs1") or_return
	e.v_refs2 = get_int(v, "refs2") or_return
	e.v_originals = get_int(v, "originals") or_return
	e.v_releases = get_int(v, "releases") or_return
	e.v_leases = get_int(v, "leases") or_return
	e.v_poolRefs = get_int(v, "poolRefs") or_return
	e.v_accepted = get_int(v, "accepted") or_return
	e.v_published = get_int(v, "published") or_return
	e.v_retainedFirst = get_int(v, "retainedFirst") or_return
	e.a_gen = get_int(a, "gen") or_return
	e.a_phase = get_int(a, "phase") or_return
	e.a_stamp = get_int(a, "stamp") or_return
	e.a_submitted = get_int(a, "submitted") or_return
	e.b_gen = get_int(b, "gen") or_return
	e.b_phase = get_int(b, "phase") or_return
	e.b_stamp = get_int(b, "stamp") or_return
	e.b_submitted = get_int(b, "submitted") or_return
	e.status = get_str(v, "status", alloc) or_return
	return e, {}
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	snap := mp.snapshot(&st.session)
	mail := 0
	if st.active {mail = (st.epoch*100 + int(st.event.id.request_gen))*10 + int(st.event.frame.backing_serial)}
	if !q.check_field(diffs, "v.outstanding", e.v_outstanding, int(st.slots[0].phase != .Vacant) + int(st.slots[1].phase != .Vacant)) {return false}
	ok := q.check_field(diffs, "status", e.status, st.status)
	ok = q.check_field(diffs, "s.epoch", e.s_epoch, st.epoch) && ok
	ok = q.check_field(diffs, "s.req", e.s_req, st.req) && ok
	ok = q.check_field(diffs, "s.mail", e.s_mail, mail) && ok
	ok = q.check_field(diffs, "s.shown", e.s_shown, st.shown) && ok
	ok = q.check_field(diffs, "s.valid", e.s_valid, int(mp.display_current(&st.session, st.display))) && ok
	ok = q.check_field(diffs, "s.held", e.s_held, frame_key(st, st.held)) && ok
	ok = q.check_field(diffs, "s.disposed", e.s_disposed, int(st.disposed)) && ok
	ok = q.check_field(diffs, "s.joined", e.s_joined, int(st.joined)) && ok
	ok = q.check_field(diffs, "s.closed", e.s_closed, int(st.closed)) && ok
	ok = q.check_field(diffs, "s.emitted", e.s_emitted, st.emitted) && ok
	ok = q.check_field(diffs, "s.acquired", e.s_acquired, st.acquired) && ok
	ok = q.check_field(diffs, "s.retains", e.s_retains, st.retains) && ok
	ok = q.check_field(diffs, "s.retired", e.s_retired, st.retired) && ok
	ok = q.check_field(diffs, "s.rollbacks", e.s_rollbacks, st.rollbacks) && ok
	ok = q.check_field(diffs, "s.publications", e.s_publications, st.publications) && ok
	ok = q.check_field(diffs, "v.refs1", e.v_refs1, st.samples[0].refs) && ok
	ok = q.check_field(diffs, "v.refs2", e.v_refs2, st.samples[1].refs) && ok
	ok = q.check_field(diffs, "v.originals", e.v_originals, int(snap.occupied_slots)) && ok
	ok = q.check_field(diffs, "v.releases", e.v_releases, st.samples[0].released + st.samples[1].released) && ok
	ok = q.check_field(diffs, "v.leases", e.v_leases, int(snap.lease_balance)) && ok
	ok = q.check_field(diffs, "v.poolRefs", e.v_poolRefs, st.pool) && ok
	ok = q.check_field(diffs, "v.accepted", e.v_accepted, int(st.accepted)) && ok
	ok = q.check_field(diffs, "v.published", e.v_published, int(st.published)) && ok
	ok = q.check_field(diffs, "v.retainedFirst", e.v_retainedFirst, int(st.retained_first)) && ok
	ok = q.check_field(diffs, "a.gen", e.a_gen, int(st.slots[0].generation)) && ok
	ok = q.check_field(diffs, "a.phase", e.a_phase, int(st.slots[0].phase)) && ok
	ok = q.check_field(diffs, "a.stamp", e.a_stamp, st.keys[0]) && ok
	ok = q.check_field(diffs, "a.submitted", e.a_submitted, int(st.submitted[0])) && ok
	ok = q.check_field(diffs, "b.gen", e.b_gen, int(st.slots[1].generation)) && ok
	ok = q.check_field(diffs, "b.phase", e.b_phase, int(st.slots[1].phase)) && ok
	ok = q.check_field(diffs, "b.stamp", e.b_stamp, st.keys[1]) && ok
	ok = q.check_field(diffs, "b.submitted", e.b_submitted, int(st.submitted[1])) && ok
	return ok
}
