package main

// External consumer of media_playback. It drives a threaded Session over a
// scripted frame source against a real rich store and real rich.Video
// elements. It imports only the parent package, rich and core packages: no
// native video library, GPU API or UI toolkit.
//
// Obligations demonstrated here:
//   * every acquired frame is released exactly once after its last reader;
//   * the owner keeps pumping, or cancels, before the store goes away;
//   * dispose is a pure detach; the store may be destroyed right after it;
//   * join_destroy runs off the owner thread and is retried while Busy.

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:thread"
import "core:time"
import mp ".."
import "../../rich"

FRAME_W :: 2
FRAME_H :: 2

Scripted :: struct {
	info:     mp.Info,
	last:     u64,
	made:     int,
	released: int,
	opens:    int,
	closes:   int,
}

Rec :: struct {
	src:   ^Scripted,
	bytes: []u8,
}

Stream_State :: struct {
	src:  ^Scripted,
	next: u64,
}

check :: proc(ok: bool, msg: string, loc := #caller_location) {
	if !ok {
		fmt.eprintfln("CONSUMER FAIL: %s (%v)", msg, loc)
		os.exit(1)
	}
	fmt.printfln("CONSUMER PASS %s", msg)
}

probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	return (cast(^Scripted)ctx).info, .None
}

open :: proc(ctx: rawptr, path: string, info: mp.Info, start: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	src := cast(^Scripted)ctx
	st, err := new(Stream_State)
	if err != nil {
		return {}, .Allocation
	}
	st.src = src
	st.next = start
	intrinsics.atomic_add(&src.opens, 1)
	return mp.Stream{ctx = st, next = next, close = close}, .None
}

close :: proc(ctx: rawptr) {
	st := cast(^Stream_State)ctx
	intrinsics.atomic_add(&st.src.closes, 1)
	free(st)
}

release :: proc(token: rawptr) {
	rec := cast(^Rec)token
	src := rec.src
	delete(rec.bytes)
	free(rec)
	intrinsics.atomic_add(&src.released, 1)
}

next :: proc(ctx: rawptr, c: ^mp.Cancel) -> mp.Item {
	st := cast(^Stream_State)ctx
	if mp.cancelled(c) {
		return mp.Item{kind = .Cancelled}
	}
	if st.next > st.src.last {
		return mp.Item{kind = .EOF}
	}
	slot := st.next
	st.next += 1
	rec, rerr := new(Rec)
	if rerr != nil {
		return mp.Item{kind = .Failure, err = .Allocation}
	}
	bytes, berr := make([]u8, FRAME_W * FRAME_H * 4)
	if berr != nil {
		free(rec)
		return mp.Item{kind = .Failure, err = .Allocation}
	}
	for i in 0 ..< len(bytes) {
		bytes[i] = u8(slot)
	}
	rec.src = st.src
	rec.bytes = bytes
	pts, _ := mp.grid_ms(slot, st.src.info.rate)
	intrinsics.atomic_add(&st.src.made, 1)
	return mp.Item {
		kind = .Frame,
		frame = mp.Frame {
			slot = slot,
			pts_ms = pts,
			w = FRAME_W,
			h = FRAME_H,
			stride = FRAME_W * 4,
			bytes = bytes,
			token = rec,
			release = release,
		},
	}
}

Acquired :: struct {
	acquired, released: int,
}

// take_frame acquires the display frame, checks its pixels encode slot and
// releases it after the last read.
take_frame :: proc(s: ^mp.Session, want_slot: u64, acq: ^Acquired) {
	f, st := mp.acquire_frame(s)
	check(st.kind == .OK, "acquire_frame")
	acq.acquired += 1
	check(f.slot == want_slot, "frame slot")
	check(len(f.bytes) == FRAME_W * FRAME_H * 4 && f.stride == FRAME_W * 4, "frame layout")
	check(f.bytes[0] == u8(want_slot) && f.bytes[len(f.bytes) - 1] == u8(want_slot), "frame pixels")
	// A second acquire while held is Busy and never copies.
	_, st2 := mp.acquire_frame(s)
	check(st2.kind == .Busy, "second acquire is Busy")
	mp.release_frame(&f)
	acq.released += 1
	check(f.release == nil, "release zeroes the frame")
}

pump_until :: proc(s: ^mp.Session, pred: proc(sn: mp.Snapshot) -> bool) -> bool {
	for _ in 0 ..< 10000 {
		_ = mp.pump(s)
		if pred(mp.snapshot(s)) {
			return true
		}
		time.sleep(time.Millisecond)
	}
	return false
}

idle :: proc(sn: mp.Snapshot) -> bool {
	return sn.phase == .Idle
}

view :: proc(store: ^rich.Rich_Store, id: u64) -> rich.Playback_View {
	v, ok := rich.playback(store, id)
	check(ok, "playback row present")
	return v
}

copy_items :: proc(store: ^rich.Rich_Store) -> []rich.Rich_Element {
	els := rich.elements(store)
	items := make([]rich.Rich_Element, len(els))
	copy(items, els)
	return items
}

Join_Job :: struct {
	s:      ^mp.Session,
	status: mp.Status,
	tries:  int,
}

join_proc :: proc(data: rawptr) {
	j := cast(^Join_Job)data
	for {
		j.status = mp.join_destroy(j.s)
		j.tries += 1
		if j.status.kind != .Busy {
			return
		}
		time.sleep(time.Millisecond)
	}
}

main :: proc() {
	src := Scripted {
		info = mp.Info{w = FRAME_W, h = FRAME_H, rate = 20, duration_ms = 500},
		last = 9,
	}
	acq: Acquired

	// A real store with two same-path videos and a non-video.
	store: rich.Rich_Store
	rich.store_init(&store)
	buf: rich.Text_Buffer
	check(rich.buffer_init(&buf, "clip") == .None, "buffer_init")
	m := rich.clamp_metrics(320, 200, 200)
	id_a, e1 := rich.append_element(&store, &buf, .Block, rich.Video{src = "clip.mov"}, m)
	check(e1 == .None, "append video a")
	id_b, e2 := rich.append_element(&store, &buf, .Block, rich.Video{src = "clip.mov"}, m)
	check(e2 == .None, "append video b")
	id_img, e3 := rich.append_element(&store, &buf, .Block, rich.Image{src = "a.png"}, m)
	check(e3 == .None, "append image")
	check(id_a != id_b && id_b != id_img, "distinct element ids")

	s: mp.Session
	check(mp.session_init(&s, mp.Source{ctx = &src, probe = probe, open = open}, {}, context.allocator) == .None, "session_init")
	check(mp.bind(&s, &store, id_img) == .Invalid_Element, "non-video rejected")
	check(mp.play(&s).kind == .Not_Ready, "transport before bind")
	b_before := view(&store, id_b)
	check(mp.bind(&s, &store, id_a) == .None, "bind")

	// probe
	check(pump_until(&s, idle), "probe completes")
	v := view(&store, id_a)
	check(v.state == .Ready && v.rate == 20 && v.last_slot == 9, "probe loaded the row")
	check(mp.snapshot(&s).binding_gen == 1, "binding generation")

	// seek: exact first frame
	check(mp.seek_ms(&s, 200).kind == .OK, "seek")
	check(view(&store, id_a).state == .Loading, "seek enters Loading")
	check(pump_until(&s, idle), "seek completes")
	v = view(&store, id_a)
	check(v.state == .Ready && v.position_slot == 4, "seek presented slot 4")
	take_frame(&s, 4, &acq)

	// step
	check(mp.step(&s, .Forward).kind == .OK, "step forward")
	check(pump_until(&s, idle), "step completes")
	check(view(&store, id_a).position_slot == 5, "stepped to 5")
	take_frame(&s, 5, &acq)
	check(mp.step(&s, .Backward).kind == .OK, "step backward")
	check(pump_until(&s, idle), "step back completes")
	check(view(&store, id_a).position_slot == 4, "stepped back to 4")

	// play, then pause mid-stream; the display stays and playing intent clears
	check(mp.play(&s).kind == .OK, "play")
	played := false
	for _ in 0 ..< 10000 {
		_ = mp.pump(&s)
		sn := mp.snapshot(&s)
		if sn.shown_slot.present && sn.shown_slot.value >= 6 {
			played = true
			break
		}
		time.sleep(time.Millisecond)
	}
	check(played, "playback advanced")
	check(mp.pause(&s).kind == .OK, "pause")
	v = view(&store, id_a)
	check(v.state == .Paused, "paused row")
	check(mp.snapshot(&s).phase == .Idle, "pause retires work")
	paused_slot := v.position_slot
	check(paused_slot >= 6 && paused_slot <= 9, "paused at a presented slot")
	for _ in 0 ..< 20 {
		_ = mp.pump(&s) // late events are stale and cannot change the row
		time.sleep(time.Millisecond)
	}
	check(view(&store, id_a).position_slot == paused_slot, "no stale publication after pause")
	take_frame(&s, paused_slot, &acq)

	// natural end
	check(mp.seek_ms(&s, 0).kind == .OK, "seek to start")
	check(pump_until(&s, idle), "seek 0 completes")
	check(mp.play(&s).kind == .OK, "play to end")
	check(pump_until(&s, idle), "playback ends")
	v = view(&store, id_a)
	check(v.state == .Ended && v.position_slot == 9 && v.last_slot == 9 && v.last_slot_exact, "natural end")
	sn := mp.snapshot(&s)
	check(sn.outcome.kind == .Ended && sn.outcome.last.present && sn.outcome.last.value == 9, "ended outcome")
	take_frame(&s, 9, &acq)

	// the sibling video row never changed
	check(view(&store, id_b) == b_before, "second row unchanged")

	// row relocation: replace_elements moves the row; the binding survives
	text := rich.buffer_text(&buf)
	items := copy_items(&store)
	check(rich.replace_elements(&store, text, items) == .None, "replace_elements")
	delete(items)
	check(mp.seek_ms(&s, 0).kind == .OK, "seek after relocation")
	check(pump_until(&s, idle), "seek after relocation completes")
	check(view(&store, id_a).position_slot == 0, "relocated row updated")

	// row removal: the next command detects it and detaches without writing
	items = copy_items(&store)
	kept := make([dynamic]rich.Rich_Element)
	for it in items {
		if it.id != id_a {
			append(&kept, it)
		}
	}
	check(rich.replace_elements(&store, text, kept[:]) == .None, "remove element")
	delete(kept)
	delete(items)
	check(mp.play(&s).kind == .Stale, "removed row is stale")
	check(mp.snapshot(&s).phase == .Detached, "detached after removal")

	// rebind the sibling, start playing, then dispose while Loading and tear
	// the store down at once; join off the owner thread.
	check(mp.bind(&s, &store, id_b) == .None, "rebind sibling")
	check(mp.snapshot(&s).binding_gen == 2, "second binding generation")
	check(pump_until(&s, idle), "sibling probe completes")
	check(mp.seek_ms(&s, 100).kind == .OK, "sibling seek")
	check(pump_until(&s, idle), "sibling seek completes")
	held, hst := mp.acquire_frame(&s)
	check(hst.kind == .OK, "hold a frame across teardown")
	acq.acquired += 1
	check(mp.play(&s).kind == .OK, "sibling play")
	check(mp.cancel(&s).kind == .OK, "cancel settles Loading")
	check(view(&store, id_b).state == .Paused, "cancel restored the row")
	check(mp.play(&s).kind == .OK, "play again")
	mp.dispose(&s)
	check(mp.pump(&s).kind == .Disposed, "pump after dispose")
	rich.buffer_destroy(&buf)
	rich.store_destroy(&store) // the session no longer references the store

	job := Join_Job {
		s = &s,
	}
	th := thread.create_and_start_with_data(&job, join_proc)
	check(th != nil, "join thread")
	time.sleep(5 * time.Millisecond)
	mp.release_frame(&held) // last reader done; join may now finish
	acq.released += 1
	thread.join(th)
	thread.destroy(th)
	check(job.status.kind == .OK, "join_destroy succeeded")
	check(s.impl == nil, "session storage released")

	made := intrinsics.atomic_load(&src.made)
	released := intrinsics.atomic_load(&src.released)
	check(made > 0 && made == released, "every provider frame released exactly once")
	check(intrinsics.atomic_load(&src.opens) == intrinsics.atomic_load(&src.closes), "every stream closed")
	check(acq.acquired == acq.released, "every acquired frame released")
	fmt.printfln("CONSUMER OK frames=%d releases=%d", acq.acquired, acq.released)
}
