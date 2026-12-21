#+build darwin

package main

import mp ".."
import "../../rich"
import "../avfoundation"
import "core:fmt"
import "core:os"
import "core:slice"

// Reject malformed non-frame items without leaking an attached payload.
checked_next :: proc(stream: mp.Stream, token: ^mp.Cancel) -> mp.Item {
	item := stream.next(stream.ctx, token)
	if item.kind != .Frame && item.frame.release != nil {
		mp.release_frame(&item.frame)
		item.kind = .Invalid
	}
	return item
}

B_Reference :: struct {
	pixels: []u8,
	pts_ms: u64,
}

// Decode the reference frames in order, independently of any playback job.
// Copies outlive the provider frames and can be compared with acquired frames.
b_reference_frames :: proc(src: mp.Source, path: string, info: mp.Info) -> (reference: [2]B_Reference, ok: bool) {
	token, err := mp.cancel_new(context.allocator)
	if err != .None { return {}, false }
	defer mp.cancel_free(token)
	stream, open_err := src.open(src.ctx, path, info, 0, token)
	if open_err != .None { return {}, false }
	defer stream.close(stream.ctx)
	ok = true
	for i in 0 ..< 3 {
		item := checked_next(stream, token)
		if item.kind != .Frame { ok = false; break }
		frame := item.frame
		expected_pts, _ := mp.grid_ms(u64(i), 3)
		valid := frame.slot == u64(i) && frame.pts_ms == expected_pts && frame.w == 100 && frame.h == 60 && frame_ok(frame, PERM_R0, i)
		if valid && i > 0 {
			reference[i - 1] = {make([]u8, len(frame.bytes)), frame.pts_ms}
			copy(reference[i - 1].pixels, frame.bytes)
		}
		mp.release_frame(&item.frame)
		if !valid { ok = false; break }
	}
	ok = ok && !slice.equal(reference[0].pixels, reference[1].pixels)
	if !ok {
		fmt.eprintln("B reference: sequential frames missing, invalid, or indistinguishable")
		for &frame in reference {
			delete(frame.pixels)
			frame = {}
		}
	}
	return
}

B_Drive :: struct {
	job: mp.Job,
	stream: mp.Stream,
	action: mp.Action,
	elapsed: u64,
}

b_advance :: proc(d: ^B_Drive, input: mp.Input, frame: ^mp.Frame = nil) {
	incoming := input
	incoming.elapsed_ms = d.elapsed
	d.action = mp.job_advance(&d.job, incoming, frame)
}

b_open :: proc(d: ^B_Drive, expected: u64) -> bool {
	b_advance(d, {kind = .Start})
	if d.action.kind != .Open || d.action.slot != expected { return false }
	job := &d.job
	stream, err := job.source.open(job.source.ctx, job.path, job.request.info, d.action.slot, job.token)
	if err == .None { d.stream = stream }
	b_advance(d, {kind = .Opened, err = err})
	return err == .None && d.action.kind == .Read
}

b_read :: proc(d: ^B_Drive, expected: mp.Item_Kind) -> bool {
	if d.action.kind != .Read { return false }
	item := checked_next(d.stream, d.job.token)
	b_advance(d, {kind = .Item, item = item.kind, err = item.err}, &item.frame)
	return item.kind == expected
}

b_close :: proc(d: ^B_Drive, s: ^mp.Session) {
	for mp.service_interrupt(s).kind == .OK {}
	if d.stream.close != nil {
		d.stream.close(d.stream.ctx)
		d.stream = {}
	}
}

b_release :: proc(d: ^B_Drive, s: ^mp.Session) {
	// A job left owning a stream exited early. Retire it before closing.
	if d.stream.close != nil {
		mp.dispose(s)
		b_close(d, s)
	}
	mp.job_release(&d.job)
}

b_show :: proc(
	d: ^B_Drive, s: ^mp.Session, store: ^rich.Rich_Store,
	id, slot, sequence: u64, reference: B_Reference = {},
) -> (stamp: mp.Display_Stamp, ok: bool) {
	if !b_read(d, .Frame) { return }
	for waits := 0; d.action.kind == .Wait; waits += 1 {
		if waits == 1000 || d.action.wait_ms == 0 { return }
		// Decode latency cannot make a frame late. Advance to the next deadline
		// using only the production scheduler's requested wait slices.
		d.elapsed += d.action.wait_ms
		b_advance(d, {kind = .Wake})
	}
	if d.action.kind != .Show || d.action.slot != slot { return }
	before := mp.snapshot(s)
	if before.current != d.job.id || before.active != d.job.id || before.sequence != sequence { return }
	event := mp.job_event(&d.job, {}, .None)
	ack := mp.deliver(s, &event)
	if event.kind != .Show || event.id != d.job.id || event.sequence != sequence ||
	   !ack.accepted || ack.status.kind != .OK || !ack.status.display_changed ||
	   ack.id != event.id || ack.sequence != sequence { return }

	view, found := rich.playback(store, id)
	snap := mp.snapshot(s)
	if !found || view.state != .Playing || view.rate != 3 || view.position_slot != slot ||
	   snap.sequence != sequence + 1 || !snap.shown_slot.present || snap.shown_slot.value != slot ||
	   !snap.last_ack.present || snap.last_ack.value != slot || snap.consumer_held { return }

	frame, status := mp.acquire_frame(s)
	if status.kind != .OK { return }
	stamp = frame.stamp
	pts, err := mp.grid_ms(slot, 3)
	ok = err == .None && frame.slot == slot && frame.pts_ms == pts &&
	     frame.w == 100 && frame.h == 60 && frame_ok(frame, PERM_R0, int(slot)) &&
	     stamp.id == event.id && stamp.sequence == sequence && stamp.slot == slot &&
	     mp.display_current(s, stamp)
	if ok && reference.pixels != nil {
		ok = frame.pts_ms == reference.pts_ms && slice.equal(frame.bytes, reference.pixels)
	}
	mp.release_frame(&frame)
	ok = ok && !mp.snapshot(s).consumer_held
	return
}

b_probe :: proc(s: ^mp.Session, store: ^rich.Rich_Store, id: u64) -> bool {
	job, status := mp.take_work(s)
	if status.kind != .OK { return false }
	info, err := job.source.probe(job.source.ctx, job.path, job.output, job.token)
	event := mp.job_event(&job, info, err)
	ack := mp.deliver(s, &event)
	mp.job_release(&job)
	view, found := rich.playback(store, id)
	return err == .None && ack.accepted && ack.status.kind == .OK &&
	       found && view.state == .Ready && view.rate == 3 && mp.snapshot(s).phase == .Idle &&
	       info.w == 100 && info.h == 60 && info.duration_ms == 2000
}

B_Paused :: struct {
	slot: u64,
	stamp: mp.Display_Stamp,
	resume_id: mp.Identity,
	initial_ok, paused_ok: bool,
}

b_pause_and_queue :: proc(
	s: ^mp.Session, store: ^rich.Rich_Store, id: u64, reference: B_Reference,
) -> (result: B_Paused) {
	if mp.play(s).kind != .OK { return }
	job, status := mp.take_work(s)
	if status.kind != .OK { return }
	d := B_Drive{job = job}
	defer b_release(&d, s)
	snap := mp.snapshot(s)
	if job.id.binding_gen == 0 || job.id.request_gen == 0 || snap.current != job.id ||
	   snap.active != job.id || !job.request.playing || job.request.start_slot != 0 ||
	   !b_open(&d, 0) { return }
	zero, shown_zero := b_show(&d, s, store, id, 0, 1)
	if !shown_zero { return }
	b_advance(&d, {kind = .Ack, accepted = true})
	one, shown_one := b_show(&d, s, store, id, 1, 2, reference)
	if !shown_one || mp.display_current(s, zero) { return }
	result.initial_ok = true

	// Pause before advancing the outstanding Show. Its lease was delivered
	// and the consumer released its reference, so Cancel acknowledges it.
	if mp.pause(s).kind != .OK { return }
	view, found := rich.playback(store, id)
	ms, err := mp.grid_ms(view.position_slot, view.rate)
	snap = mp.snapshot(s)
	if !found || view.state != .Paused || view.rate != 3 || view.position_slot != 1 ||
	   err != .None || ms != 333 || snap.phase != .Idle || snap.active != job.id ||
	   !mp.cancelled(job.token) || snap.current != {} || snap.pending != {} ||
	   snap.sequence != 0 || !snap.shown_slot.present || snap.shown_slot.value != 1 ||
	   !snap.last_ack.present || snap.last_ack.value != 1 || snap.consumer_held { return }
	result.slot, result.stamp, result.paused_ok = view.position_slot, one, true

	if mp.play(s).kind != .OK { return }
	snap = mp.snapshot(s)
	if mp.display_current(s, one) || snap.current.binding_gen != job.id.binding_gen ||
	   snap.current.request_gen <= job.id.request_gen || snap.active != job.id ||
	   snap.pending != snap.current || snap.sequence != 1 { return }
	_, busy := mp.take_work(s)
	if busy.kind == .OK {
		// Both jobs would now claim the same session ownership record.
		fmt.eprintln("B resume staging: took pending work while the retired job was active")
		os.exit(2)
	}
	if busy.kind != .Busy { return }
	b_advance(&d, {kind = .Cancel, accepted = true})
	if d.action.kind != .Close { return }
	b_close(&d, s)
	b_advance(&d, {kind = .Done})
	if d.action.kind != .Finish || d.action.outcome.kind != .Stopped { return }

	event := mp.job_event(&d.job, {}, .None)
	ack := mp.deliver(s, &event)
	after := mp.snapshot(s)
	view, found = rich.playback(store, id)
	if ack.accepted || ack.status.kind != .Stale || ack.status.display_changed ||
	   after.current != snap.current || after.pending != snap.pending ||
	   after.active != job.id || after.sequence != snap.sequence ||
	   !found || view.state != .Loading || view.rate != 3 || view.position_slot != result.slot { return }
	result.resume_id = snap.current
	return
}

b_resume :: proc(
	s: ^mp.Session, store: ^rich.Rich_Store, id: u64, paused: B_Paused, reference: [2]B_Reference,
) -> (pixels_ok, ended: bool) {
	if paused.resume_id.request_gen == 0 || mp.snapshot(s).active != {} { return }
	job, status := mp.take_work(s)
	if status.kind != .OK { return }
	d := B_Drive{job = job}
	defer b_release(&d, s)
	snap := mp.snapshot(s)
	if job.id != paused.resume_id || job.id != snap.current || job.id != snap.active ||
	   !job.request.playing { return }
	if job.request.start_slot != paused.slot {
		fmt.eprintf("B resume request: expected slot %v, actual slot %v\n", paused.slot, job.request.start_slot)
		return
	}
	if !b_open(&d, paused.slot) { return }
	for slot := paused.slot; slot <= 5; slot += 1 {
		expected: B_Reference
		if slot <= 2 {
			expected = reference[slot - 1]
			if len(expected.pixels) == 0 { return }
		}
		_, shown := b_show(&d, s, store, id, slot, slot - paused.slot + 1, expected)
		if !shown || mp.display_current(s, paused.stamp) { return }
		if slot == 2 { pixels_ok = true }
		b_advance(&d, {kind = .Ack, accepted = true})
	}
	if !b_read(&d, .EOF) || d.action.kind != .Close { return }
	b_close(&d, s)
	b_advance(&d, {kind = .Done})
	if d.action.kind != .Finish { return }
	event := mp.job_event(&d.job, {}, .None)
	ack := mp.deliver(s, &event)
	view, found := rich.playback(store, id)
	snap = mp.snapshot(s)
	ended = ack.accepted && ack.status.kind == .OK && ack.id == job.id &&
	        ack.sequence == event.sequence && event.sequence == 6 &&
	        event.outcome.kind == .Ended && event.outcome.last.present && event.outcome.last.value == 5 &&
	        found && view.state == .Ended && view.rate == 3 && view.position_slot == 5 &&
	        view.last_slot == 5 && view.last_slot_exact && snap.phase == .Idle &&
	        snap.current == {} && snap.pending == {} && snap.active == job.id && snap.sequence == 0 &&
	        snap.shown_slot.present && snap.shown_slot.value == 5 &&
	        snap.last_ack.present && snap.last_ack.value == 5 && !snap.consumer_held
	return
}

b_session_smoke :: proc(path: string, reference: [2]B_Reference) {
	balance := avfoundation.native_balance()
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	if rich.buffer_init(&buf, "x") != .None { check(false, "B manual: buffer"); return }
	defer rich.buffer_destroy(&buf)
	id, err := rich.append_element(&store, &buf, .Block, rich.Video{src = path}, rich.clamp_metrics(100, 60, 60))
	if err != .None { check(false, "B manual: element"); return }
	s: mp.Session
	if mp.session_init_manual(&s, avfoundation.source(), rate_out(3), context.allocator) != .None {
		check(false, "B manual: init")
		return
	}
	probed := mp.bind(&s, &store, id) == .None && b_probe(&s, &store, id)
	check(probed, "B manual: probe")
	paused: B_Paused
	if probed { paused = b_pause_and_queue(&s, &store, id, reference[0]) }
	check(paused.paused_ok, "B session: paused slot 1")
	pixels_ok, ended := b_resume(&s, &store, id, paused, reference)
	check(pixels_ok, "B session: resumed pixels")
	check(paused.initial_ok, "B manual: initial open slot")

	mp.dispose(&s)
	for mp.service_interrupt(&s).kind == .OK {}
	snap := mp.snapshot(&s)
	clear := snap.occupied_slots == 0 && snap.lease_balance == 0 && !snap.consumer_held &&
	         snap.current == {} && snap.pending == {} && snap.active == {}
	ready := mp.join_ready(&s)
	joined := clear && ready && mp.join_destroy(&s).kind == .OK
	balanced := avfoundation.native_balance() == balance
	if pixels_ok { check(ended && joined && balanced, "B session: exact end") }
	check(joined && balanced, "B manual: probe cleanup")
	if !joined || !balanced {
		fmt.eprintf("B cleanup: snapshot=%v ready=%v joined=%v native_before=%v native_after=%v\n",
		            snap, ready, joined, balance, avfoundation.native_balance())
		os.exit(2)
	}
}
