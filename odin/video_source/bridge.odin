#+build darwin
package video_source

import "base:runtime"
import "core:sync"
import mp "../media_playback"
import "../../vendor/gekko/gpu"
import pb "../../vendor/gekko/pixel_buffer"
import d "decisions"

Route :: enum u8 { None, Native_Direct, Software_Copy }
Phase :: d.Phase
Receipt :: struct {
	ticket: pb.Ticket,
	stamp: mp.Display_Stamp,
	route: Route,
}
Frame_Info :: struct {
	w, h: u32,
	slot, pts_ms, size_bytes, backing_serial, emission_id: u64,
	stride: int,
	reason: mp.Fallback_Reason,
}
Result :: struct {
	playback: mp.Status,
	gpu, cleanup: pb.Status,
	phase: Phase,
	receipt: Receipt,
	info: Frame_Info,
}

// Bind one stable address to one playback lifetime. The owner serializes
// playback, encoding and submission. Destruction is refused while work is live.
Bridge :: struct {
	self: ^Bridge,
	thread: int,
	busy: bool,
	session: ^mp.Session,
	identity, owner: u64,
	renderer: ^gpu.Renderer,
	pool: pb.Pool,
	capacity, used: int,
	slots: [16]d.Slot,
	records: [16]Event,
	reservation: Reservation,
}

@(private)
guard :: proc(b: ^Bridge) -> pb.Status {
	if b == nil || (b.self != nil && (b.self != b || b.thread != int(sync.current_thread_id()))) {return .Owner}
	if b.busy {return .Busy}
	if b.self == nil {return .Closed}
	return .Ok
}

init :: proc(b: ^Bridge, s: ^mp.Session, r: ^gpu.Renderer, capacity: int, a: runtime.Allocator) -> pb.Status {
	st := guard(b)
	if st == .Ok {return .Busy}
	if st != .Closed {return st}
	id := mp.session_id(s)
	if id == 0 || mp.snapshot(s).phase == .Disposed {return .Input}
	b^ = {self = b, thread = int(sync.current_thread_id()), busy = true}
	st = pb.init(&b.pool, r, capacity, a)
	if st != .Ok {
		b^ = {}
		return st
	}
	b.session, b.identity, b.renderer, b.capacity = s, id, r, capacity
	b.busy = false
	return .Ok
}

destroy :: proc(b: ^Bridge) -> pb.Status {
	st := guard(b)
	if st == .Closed {return .Ok}
	if st != .Ok {return st}
	if b.used != 0 {return .Busy}
	b.busy = true
	st = pb.destroy(&b.pool)
	if st == .Ok {b^ = {}} else {b.busy = false}
	return st
}

@(private)
stamp_key :: proc(s: mp.Display_Stamp) -> d.Stamp {
	return {session = s.session_id, binding = s.id.binding_gen, request = s.id.request_gen, sequence = s.sequence, slot = s.slot}
}

@(private)
gate :: proc(b: ^Bridge, r: Receipt, op: d.Operation) -> pb.Status {
	t := r.ticket
	key := d.Receipt{t.owner, t.generation, t.slot, stamp_key(r.stamp), u8(r.route)}
	switch d.receipt_gate(b.owner, b.slots[:b.capacity], key, op) {
	case .Owner: return .Owner
	case .Stale: return .Stale
	case .Duplicate: return .Duplicate
	case .Phase: return .Phase
	case .Ok: return .Ok
	}
	return .Stale
}

@(private)
fresh :: proc(b: ^Bridge, s: mp.Display_Stamp) -> bool {
	return b.identity == mp.session_id(b.session) && mp.display_current(b.session, s)
}

current :: proc(b: ^Bridge, r: Receipt) -> bool {
	if guard(b) != .Ok {return false}
	b.busy = true
	defer b.busy = false
	return gate(b, r, .Current) == .Ok && fresh(b, r.stamp)
}

@(private)
retire :: proc(b: ^Bridge, i: u32) {
	b.slots[i] = {generation = b.slots[i].generation}
	b.used -= 1
	sub(&counts.tickets_live)
	e := b.records[i]
	if e.path == .Copy {sub(&counts.upload_live_bytes, u64(e.info.w)*u64(e.info.h)*4)}
	b.records[i] = {}
	if b.capacity == 1 {b.reservation = {}}
}

@(private)
cancel :: proc(b: ^Bridge, t: pb.Ticket) -> (pb.Status, d.Poll_Effect) {
	add(&counts.cancels)
	st := pb.Status.Phase
	if !refuse(.Cancel) {st = pb.cancel(&b.pool, t)}
	effect := d.cancel_effect(b.slots[t.slot].phase, st == .Ok)
	record(b.records[t.slot], .Cancel, effect.phase, st)
	if effect.retired {retire(b, t.slot)}
	return st, effect
}

discarded :: proc(b: ^Bridge, r: Receipt) -> pb.Status {
	if st := guard(b); st != .Ok {return st}
	b.busy = true
	defer b.busy = false
	if st := gate(b, r, .Discard); st != .Ok {return st}
	st, _ := cancel(b, r.ticket)
	return st
}

poll :: proc(b: ^Bridge, r: Receipt) -> (pb.Status, bool) {
	if st := guard(b); st != .Ok {return st, false}
	b.busy = true
	defer b.busy = false
	if st := gate(b, r, .Poll); st != .Ok {return st, false}
	i := r.ticket.slot
	add(&counts.polls)
	st := pb.poll(&b.pool, r.ticket)
	obs := d.Poll_Result.Other_Error
	#partial switch st {
	case .Ok: obs = .Ok
	case .GPU_Error: obs = .GPU_Error
	case .Pending: obs = .Pending
	}
	effect := d.poll_effect(b.slots[i].phase, obs, st == .Ok && fresh(b, r.stamp))
	record(b.records[i], .Poll, effect.phase, st)
	if effect.retired {retire(b, i)}
	return st, effect.publishable
}

@(private)
drop :: proc(f: ^mp.Frame, event: Event, phase: Phase) {
	if f.release == nil {return}
	mp.release_frame(f)
	add(&counts.consumer_drops)
	record(event, .ConsumerDrop, phase, .Ok)
}

// Only a Bound result followed by a current() check in this same owner turn
// may be submitted. Poll to completion before publication or target reuse.
encode :: proc(b: ^Bridge, cmd: ^gpu.Command, target: ^gpu.Target) -> (res: Result) {
	res, _ = encode_impl(b, nil, cmd, target, nil)
	return
}

// A successful skip returns encoded=false and does not create command debt.
encode_region :: proc(b: ^Bridge, renderer: ^gpu.Renderer, cmd: ^gpu.Command, target: ^gpu.Target, region: pb.Region) -> (result: Result, encoded: bool) {
	value := region
	return encode_impl(b, renderer, cmd, target, &value)
}

@(private)
encode_impl :: proc(b: ^Bridge, renderer: ^gpu.Renderer, cmd: ^gpu.Command, target: ^gpu.Target, region: ^pb.Region) -> (res: Result, encoded: bool) {
	res.gpu = guard(b)
	if res.gpu != .Ok {return}
	b.busy = true
	defer b.busy = false
	pre := d.preflight(cmd != nil && target != nil && (region == nil || renderer != nil), b.used, b.capacity)
	if pre == .Input {res.gpu = .Input; return}
	if pre == .Full {res.gpu = .Full; return}
	img: pb.Image
	want: pb.Path
	res, img, want = import_current(b, nil)
	if res.phase != .Ready {return}
	e := b.records[img.ticket.slot]
	// Override observations only after recording the real import and its debts.
	when ODIN_TEST {
		if region != nil && region_faults.path > 0 {
			region_faults.path -= 1
			if want == .Direct {img.path = .Copy} else {img.path = .Direct}
		}
		if region != nil && region_faults.size > 0 {
			region_faults.size -= 1
			img.size[0] = -1
		}
	}
	should_cancel, drew := false, false
	switch {
	case img.path != want: res.gpu = .Mapping
	case img.size != [2]int{int(res.info.w), int(res.info.h)}: res.gpu = .Dimensions
	case region != nil && renderer != b.renderer: res.gpu = .Device
	case:
		add(&counts.draw_calls)
		drew = true
		if refuse(.Draw) {
			res.gpu = .Encoding
		} else if region == nil {
			res.gpu = pb.draw(&b.pool, img.ticket, b.renderer, cmd, target, .Straight)
			encoded = res.gpu == .Ok
		} else {
			res.gpu, encoded = pb.draw_region(&b.pool, img.ticket, b.renderer, cmd, target, .Straight, region^)
		}
		if region == nil {res.phase = d.draw_effect(res.phase, res.gpu == .Ok)}
	}
	if region != nil {
		effect := d.region_effect(res.phase, res.gpu == .Ok, encoded)
		res.phase, encoded, should_cancel = effect.phase, effect.bound, effect.cancel
	} else {
		should_cancel = res.gpu != .Ok
	}
	b.slots[img.ticket.slot].phase = res.phase
	if drew {record(e, .Draw, res.phase, res.gpu)}
	if should_cancel {
		effect: d.Poll_Effect
		res.cleanup, effect = cancel(b, img.ticket)
		res.phase = effect.phase
		if effect.retired {
			res.receipt = {}
		}
	}
	return
}

// Both render paths transfer the decoder lease into the pool before checking
// imported geometry. A successful import always returns a recorded receipt.
@(private)
import_current :: proc(b: ^Bridge, expected: ^mp.Display_Stamp) -> (res: Result, img: pb.Image, want: pb.Path) {
	id := mp.session_id(b.session)
	if id == 0 || mp.snapshot(b.session).phase == .Disposed {
		res.playback.kind = .Disposed
		return
	}
	if id != b.identity {res.playback.kind = .Stale; return}
	f, st := mp.acquire_frame(b.session)
	res.playback = st
	if st.kind != .OK {return}
	add(&counts.consumer_acquires)
	res.info = {f.w, f.h, f.slot, f.pts_ms, f.size_bytes, f.backing_serial, f.emission_id, f.stride, f.reason}
	e := Event{info = res.info, stamp = f.stamp}
	defer drop(&f, e, res.phase)
	if (expected != nil && f.stamp != expected^) || !fresh(b, f.stamp) {res.playback.kind = .Stale; return}
	if err := mp.validate_payload(f, f.w, f.h); err != .None {
		res.playback = {kind = .Failed, err = err}
		return
	}
	if f.w > 16384 || f.h > 16384 || (f.kind == .RGBA && f.stride > 65536) {
		res.gpu = .Dimensions
		return
	}
	buf := rawptr(f.native.handle)
	route, policy := Route.Native_Direct, pb.Policy.Direct_Only
	want = .Direct
	if f.kind == .RGBA {
		route, want, policy = .Software_Copy, .Copy, .Allow_Copy
		buf, res.gpu = stage(f)
		if res.gpu != .Ok {return}
	}
	e.image = uintptr(buf)
	record(e, .BeforeAcquire, .Vacant, .Ok)
	add(&counts.acquire_calls)
	status := pb.Status.Mapping
	if !refuse(.Acquire) {img, status = pb.acquire(&b.pool, pb.Buffer(buf), policy)}
	res.gpu = status
	e.ticket, e.path = img.ticket, img.path
	if status == .Ok {
		t := img.ticket
		b.owner = t.owner
		b.slots[t.slot] = d.import_effect(t.generation, stamp_key(f.stamp), u8(route), status == .Ok)
		b.records[t.slot] = e
		b.used += 1
		charge(&counts.tickets_live, &counts.tickets_peak, 1)
		if img.path == .Copy {charge(&counts.upload_live_bytes, &counts.upload_peak_bytes, u64(f.w)*u64(f.h)*4)}
		res.phase = .Ready
		res.receipt = {t, f.stamp, route}
	}
	record(e, .AfterAcquire, res.phase, status)
	if route == .Software_Copy {CFRelease(buf)}
	drop(&f, e, res.phase)
	if status != .Ok {return}
	return
}
