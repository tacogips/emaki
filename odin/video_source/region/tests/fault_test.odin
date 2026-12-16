#+build darwin
#+test
package video_source

import "base:intrinsics"
import "core:slice"
import "core:testing"
import "core:time"
import mp "../media_playback"
import "../rich"
import gt "../../vendor/gekko/gputest"
import pb "../../vendor/gekko/pixel_buffer"

Fault_Source :: struct { issued, released: int }
Fault_Stream :: struct { source: ^Fault_Source, sent: bool }
Fault_Frame :: struct { source: ^Fault_Source, pixels: [16]u8 }

region_fault_open :: proc(ctx: rawptr, path: string, info: mp.Info, start: u64, cancel: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	stream := new(Fault_Stream)
	stream.source = (^Fault_Source)(ctx)
	return {ctx = stream, next = fault_next, close = fault_close}, .None
}

fault_close :: proc(ctx: rawptr) { free((^Fault_Stream)(ctx)) }

fault_next :: proc(ctx: rawptr, cancel: ^mp.Cancel) -> mp.Item {
	stream := (^Fault_Stream)(ctx)
	if stream.sent { return {kind = .EOF} }
	stream.sent = true
	t := new(Fault_Frame)
	t.source = stream.source
	t.pixels = {17,23,31,255, 229,12,40,255, 91,8,225,255, 56,141,8,255}
	id := u64(intrinsics.atomic_add(&t.source.issued, 1) + 1)
	return {kind = .Frame, frame = {w = 2, h = 2, stride = 8, bytes = t.pixels[:], reason = .Requested,
	        backing_serial = id, emission_id = id, token = t, release = region_fault_release}}
}

region_fault_release :: proc(ctx: rawptr) {
	t := (^Fault_Frame)(ctx)
	intrinsics.atomic_add(&t.source.released, 1)
	free(t)
}

fault_idle :: proc(s: ^mp.Session) -> bool {
	start := time.tick_now()
	for time.tick_since(start) < 10*time.Second {
		_ = mp.pump(s)
		if mp.snapshot(s).phase == .Idle { return true }
		time.sleep(time.Millisecond)
	}
	return false
}

@(test)
region_import_failure_recovery :: proc(t: ^testing.T) {
	producer: Fault_Source
	src := mp.Source{ctx = &producer, open = region_fault_open}
	src.probe = proc(ctx: rawptr, path: string, out: mp.Output, cancel: ^mp.Cancel) -> (mp.Info, mp.Error) {
		return {w = 2, h = 2, rate = 10, duration_ms = 100}, .None
	}
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	if !testing.expect_value(t, rich.buffer_init(&buf, "fault"), .None) { return }
	defer rich.buffer_destroy(&buf)
	id, err := rich.append_element(&store, &buf, .Block, rich.Video{src = "test.mov"}, rich.clamp_metrics(320,200,200))
	if !testing.expect_value(t, err, .None) { return }
	session: mp.Session
	if !testing.expect_value(t, mp.session_init(&session, src, {}, context.allocator), .None) { return }
	defer {
		if mp.session_id(&session) != 0 { fault_stop(t, &session) }
		testing.expect(t, producer.issued > 0 && producer.issued == producer.released)
	}
	if !testing.expect(t, mp.bind(&session, &store, id) == .None && fault_idle(&session) &&
	                   mp.seek_ms(&session, 0).kind == .OK && fault_idle(&session)) { return }
	f: gt.Fixture
	if !testing.expect_value(t, gt.init(&f), .Ok) { return }
	defer testing.expect_value(t, gt.destroy(&f), .Ok)
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(&f, &color, {2,2}, .Shared), .Ok) { return }
	defer testing.expect_value(t, gt.release_color(&color), .Ok)
	b: Bridge
	if !testing.expect_value(t, init(&b, &session, gt.renderer(&f), 2, context.allocator), .Ok) { return }
	defer testing.expect_value(t, destroy(&b), .Ok)
	defer region_faults = {}
	defer refusal = {}
	all := pb.Pixel_Rect{0,0,2,2}
	visible := pb.Region{all, all, .Identity}
	for failure in 0..<4 {
		for refuse in 0..<2 {
			k: gt.Command
			if !testing.expect_value(t, gt.begin(&f, &k, &color, {2,2}), .Ok) { return }
			_, opened := gt.open(&k, .Clear, {0,0,0,1})
			testing.expect(t, opened == .Ok && gt.end(&k) == .Ok)
			sibling, bound := encode_region(&b, b.renderer, gt.handle(&k), gt.target(&color), visible)
			if !testing.expect(t, bound && sibling.phase == .Bound && current(&b, sibling.receipt)) { return }
			at := sibling.receipt.ticket.slot
			other := 1-at
			saved, record_before := b.slots[at], b.records[at]
			gen := b.slots[other].generation
			refusal[.Cancel] = refuse
			region := visible
			switch failure {
			case 0: region.clip = {0,0,0,2}
			case 1: refusal[.Draw] = 1
			case 2: region_faults.path = 1
			case 3: region_faults.size = 1
			}
			before, pre := counters(), pb.counters()
			res, encoded := encode_region(&b, b.renderer, gt.handle(&k), gt.target(&color), region)
			after, post := counters(), pb.counters()
			want := [4]pb.Status{.Ok, .Encoding, .Mapping, .Dimensions}
			testing.expect(t, !encoded && res.playback.kind == .OK && res.gpu == want[failure] && region_faults == {} && refusal == {})
			testing.expect(t, b.slots[other].generation == gen+1 && !b.busy && b.used == 1+refuse)
			testing.expect(t, after.consumer_acquires == before.consumer_acquires+1 && after.consumer_drops == before.consumer_drops+1)
			testing.expect(t, post.upload_bytes == pre.upload_bytes+16 && post.draw_requests == pre.draw_requests &&
			               post.encoder_begins == pre.encoder_begins && post.command_retained == pre.command_retained)
			if refuse == 1 {
				r := res.receipt
				testing.expect(t, res.cleanup == .Phase && res.phase == .Ready && r.ticket.slot == other &&
				               r.ticket.generation == gen+1 && b.records[other].ticket == r.ticket && !current(&b, r))
				st, publish := poll(&b, r)
				testing.expect(t, st == .Phase && !publish && b.used == 2 && destroy(&b) == .Busy)
				testing.expect_value(t, discarded(&b, r), .Ok)
				testing.expect_value(t, discarded(&b, r), .Duplicate)
			} else {
				testing.expect(t, res.cleanup == .Ok && res.phase == .Vacant && res.receipt == {})
			}
			testing.expect(t, b.slots[other].phase == .Vacant && b.records[other] == {} && b.used == 1)
			testing.expect(t, b.slots[at] == saved && b.records[at] == record_before && current(&b, sibling.receipt))
			testing.expect_value(t, gt.discard(&k), .Ok)
			testing.expect_value(t, discarded(&b, sibling.receipt), .Ok)
			testing.expect(t, !b.busy && b.used == 0 && counters().tickets_live == 0 && counters().upload_live_bytes == 0)
		}
	}

	fault_preflight(t, &b, &f, &color, visible)

	// Reuse the same pool after the refusals. Seek to the same PTS, then
	// stop the provider on the next submission. Both obsolete copies must
	// remain readable without publishing either one as the current frame.
	for turn in 0..<3 {
		k: gt.Command
		if !testing.expect_value(t, gt.begin(&f, &k, &color, {2,2}), .Ok) { return }
		_, opened := gt.open(&k, .Clear, {0,0,0,1})
		testing.expect(t, opened == .Ok && gt.end(&k) == .Ok)
		res, encoded := encode_region(&b, b.renderer, gt.handle(&k), gt.target(&color), visible)
		if !testing.expect(t, encoded && res.phase == .Bound && current(&b, res.receipt)) {
			gt.discard(&k)
			return
		}
		testing.expect_value(t, gt.stage_bgra(&k, {2,2}), .Ok)
		if !testing.expect_value(t, gt.commit(&k), .Ok) { return }
		if turn == 1 {
			testing.expect_value(t, mp.seek_ms(&session, 0).kind, .OK)
			testing.expect(t, !current(&b, res.receipt) && b.used == 1 && destroy(&b) == .Busy)
			testing.expect(t, fault_idle(&session) && !current(&b, res.receipt))
		} else if turn == 2 {
			fault_stop(t, &session)
			testing.expect(t, producer.issued == producer.released && !current(&b, res.receipt))
			testing.expect(t, b.used == 1 && destroy(&b) == .Busy)
		}
		testing.expect_value(t, gt.wait(&k), .Ok)
		data, status := gt.take_bgra(&k)
		defer delete(data)
		want := [16]u8{31,23,17,255, 40,12,229,255, 225,8,91,255, 8,141,56,255}
		testing.expect(t, status == .Ok && slice.equal(data, want[:]))
		testing.expect_value(t, gt.close(&k), .Ok)
		if turn == 2 {
			// Reuse the same session address while the old ticket still owns
			// its texture. The bridge must reject the new lifetime before
			// consulting playback, even when it has no display yet.
			probe: gt.Command
			if !testing.expect_value(t, gt.begin(&f, &probe, &color, {2,2}), .Ok) { return }
			before, pre := counters(), pb.counters()
			gone, drew := encode_region(&b, b.renderer, gt.handle(&probe), gt.target(&color), visible)
			testing.expect(t, !drew && gone.playback.kind == .Disposed && gone.receipt == {})
			testing.expect_value(t, mp.session_init(&session, src, {}, context.allocator), .None)
			testing.expect(t, mp.session_id(&session) != 0 && mp.session_id(&session) != b.identity)
			replaced, bound := encode_region(&b, b.renderer, gt.handle(&probe), gt.target(&color), visible)
			testing.expect(t, !bound && replaced.playback.kind == .Stale && replaced.receipt == {})
			testing.expect(t, !current(&b, res.receipt) && b.used == 1 && !b.busy)
			testing.expect(t, counters() == before && pb.counters() == pre)
			testing.expect_value(t, gt.discard(&probe), .Ok)
		}
		st, publish := poll(&b, res.receipt)
		testing.expect(t, st == .Ok && publish == (turn == 0) && b.used == 0 && !b.busy)
	}
}

fault_stop :: proc(t: ^testing.T, session: ^mp.Session) {
	mp.dispose(session)
	start := time.tick_now()
	for mp.join_destroy(session).kind != .OK {
		if time.tick_since(start) >= 10*time.Second { testing.fail_now(t, "join deadline") }
		time.sleep(time.Millisecond)
	}
}

// Check precedence using a real held playback lease and two live imports.
// All rejected operations must leave the command and both slots reusable.
fault_preflight :: proc(t: ^testing.T, b: ^Bridge, f: ^gt.Fixture, color: ^gt.Color, region: pb.Region) {
	k: gt.Command
	if !testing.expect_value(t, gt.begin(f, &k, color, {2,2}), .Ok) { return }
	_, opened := gt.open(&k, .Clear, {0,0,0,1})
	testing.expect(t, opened == .Ok && gt.end(&k) == .Ok)
	cmd, target := gt.handle(&k), gt.target(color)
	before, pre := counters(), pb.counters()
	slots, records := b.slots, b.records
	held, status := mp.acquire_frame(b.session)
	if !testing.expect_value(t, status.kind, .OK) {
		gt.discard(&k)
		return
	}
	busy, drew := encode_region(b, b.renderer, cmd, target, region)
	testing.expect(t, !drew && busy.playback.kind == .Busy && busy.gpu == .Ok && busy.receipt == {})
	testing.expect(t, mp.snapshot(b.session).consumer_held && b.used == 0 && !b.busy)
	mp.release_frame(&held)
	testing.expect(t, !mp.snapshot(b.session).consumer_held && b.slots == slots && b.records == records)
	testing.expect(t, counters() == before && pb.counters() == pre)

	first, a := encode_region(b, b.renderer, cmd, target, region)
	second, z := encode_region(b, b.renderer, cmd, target, region)
	testing.expect(t, a && z && b.used == 2 && first.receipt.ticket.slot != second.receipt.ticket.slot)
	before, pre = counters(), pb.counters()
	slots, records = b.slots, b.records
	for i in 0..<4 {
		r, c, dst := b.renderer, cmd, target
		switch i {
		case 0: r = nil
		case 1: c = nil
		case 2: dst = nil
		}
		result, encoded := encode_region(b, r, c, dst, region)
		want := i == 3 ? pb.Status.Full : pb.Status.Input
		testing.expect(t, !encoded && result.gpu == want && result.phase == .Vacant && result.receipt == {})
		testing.expect(t, !b.busy && b.used == 2 && b.slots == slots && b.records == records)
		testing.expect(t, counters() == before && pb.counters() == pre)
	}
	testing.expect(t, current(b, first.receipt) && current(b, second.receipt))
	testing.expect_value(t, gt.discard(&k), .Ok)
	testing.expect_value(t, discarded(b, second.receipt), .Ok)
	testing.expect(t, b.used == 1 && current(b, first.receipt))
	testing.expect_value(t, discarded(b, first.receipt), .Ok)
	testing.expect(t, b.used == 0 && counters().tickets_live == 0 && counters().upload_live_bytes == 0)
}
