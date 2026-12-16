#+build darwin
package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:time"
import vs "../"
import mp "../../media_playback"
import "../../rich"
import gt "../../../vendor/gekko/gputest"
import pb "../../../vendor/gekko/pixel_buffer"

expected := [16]u8{123,44,19,255, 47,0,22,255, 9,81,171,255, 88,63,0,255}

check :: proc(ok: bool, msg: string) {
	if !ok {
		fmt.eprintfln("FAIL %s bridge=%v pool=%v", msg, vs.counters(), pb.counters())
		os.exit(1)
	}
}

pump :: proc(s: ^mp.Session) {
	for _ in 0 ..< 10000 {
		_ = mp.pump(s)
		if mp.snapshot(s).phase == .Idle {return}
		time.sleep(time.Millisecond)
	}
	check(false, "playback deadline")
}

start :: proc(s: ^mp.Session, producer: ^Producer, store: ^rich.Rich_Store, id: u64) {
	src := mp.Source{ctx = producer, probe = probe, open = open}
	check(mp.session_init(s, src, {}, context.allocator) == .None, "init")
	check(mp.bind(s, store, id) == .None, "bind")
	pump(s)
	check(mp.seek_ms(s, 0).kind == .OK, "seek")
	pump(s)
}

stop :: proc(s: ^mp.Session) {
	mp.dispose(s)
	for _ in 0 ..< 10000 {
		if mp.join_destroy(s).kind == .OK {return}
		time.sleep(time.Millisecond)
	}
	check(false, "join deadline")
}

run :: proc(f: ^gt.Fixture, direct: bool) {
	vs.reset_counters()
	pb.reset_counters()
	producer := Producer{direct = direct}
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	check(rich.buffer_init(&buf, "clip") == .None, "buffer")
	defer rich.buffer_destroy(&buf)
	id, e := rich.append_element(&store, &buf, .Block, rich.Video{src = "clip.mov"}, rich.clamp_metrics(320,200,200))
	check(e == .None, "video")
	s: mp.Session
	start(&s, &producer, &store, id)
	b: vs.Bridge
	check(vs.init(&b, &s, gt.renderer(f), 1, context.allocator) == .Ok, "bridge")
	size := [2]int{2,2}
	route := vs.Route.Native_Direct if direct else vs.Route.Software_Copy
	for turn in 0 ..< 4 {
		color: gt.Color
		check(gt.make_color(f, &color, size, .Shared) == .Ok, "target")
		defer gt.release_color(&color)
		k: gt.Command
		check(gt.begin(f, &k, &color, size) == .Ok, "begin")
		_, opened := gt.open(&k, .Clear, {})
		check(opened == .Ok && gt.end(&k) == .Ok, "clear")
		cmd, target := gt.handle(&k), gt.target(&color)
		r := vs.encode(&b, cmd, target)
		check(r.playback.kind == .OK && r.gpu == .Ok && r.cleanup == .Ok && r.phase == .Bound, "bound")
		key := r.receipt
		check(key.route == route && vs.current(&b, key), "current")
		check(!mp.snapshot(&s).consumer_held, "no session consumer debt")
		stale := key
		stale.stamp.id.binding_gen += 1
		check(!vs.current(&b, stale) && vs.discarded(&b, stale) == .Stale, "binding generation")
		check(vs.destroy(&b) == .Busy, "busy")
		check(vs.encode(&b, nil, target).gpu == .Input, "input before full")
		check(vs.encode(&b, cmd, target).gpu == .Full, "full")
		pending, published := vs.poll(&b, key)
		check(pending == .Pending && !published, "not enqueued")
		if turn == 1 {
			check(gt.discard(&k) == .Ok && vs.discarded(&b, key) == .Ok, "discard")
			check(vs.discarded(&b, key) == .Duplicate, "double discard")
			continue
		}
		check(gt.stage_bgra(&k, size) == .Ok && vs.current(&b, key) && gt.commit(&k) == .Ok, "submit")
		if turn == 2 {
			check(mp.seek_ms(&s, 0).kind == .OK && !vs.current(&b, key), "replacement")
			pump(&s)
		}
		if turn == 3 {
			stop(&s)
			start(&s, &producer, &store, id)
			check(!vs.current(&b, key) && !mp.display_current(&s, key.stamp), "address reuse")
		}
		check(gt.wait(&k) == .Ok, "completed")
		got, status := gt.take_bgra(&k)
		check(status == .Ok && slice.equal(got, expected[:]), "BGRA readback")
		delete(got)
		check(gt.close(&k) == .Ok, "close")
		done, allowed := vs.poll(&b, key)
		check(done == .Ok && allowed == (turn == 0), "publish once only if current")
		dup, again := vs.poll(&b, key)
		check(dup == .Duplicate && !again, "duplicate")
	}
	check(vs.destroy(&b) == .Ok && vs.destroy(&b) == .Ok, "destroy")
	stop(&s)
	check(intrinsics.atomic_load(&producer.made) == intrinsics.atomic_load(&producer.released), "provider release")
	v, p := vs.counters(), pb.counters()
	when vs.COUNTERS {
		check(v.consumer_acquires == 4 && v.consumer_drops == 4 && v.tickets_live == 0 && v.tickets_peak == 1, "lease accounting")
		check(v.scratch_allocs == v.scratch_frees && v.controls_made == v.controls_freed && v.scratch_live_bytes == 0 &&
		      v.upload_live_bytes == 0 && v.event_overflow == 0 && v.event_count > 0, "scratch accounting")
		for i in 0 ..< v.event_count {
			_, ok := vs.event_at(i)
			check(ok, "event gap")
		}
		if direct {
			check(v.scratch_allocs == 0 && v.swizzles == 0 && v.row_copies == 0 &&
			      p.wrapper_made == 4 && p.base_reads == 0 && p.upload_calls == 0 && p.locks == 0, "direct path")
		} else {
			check(v.scratch_allocs == 4 && v.swizzles == 4 && p.upload_calls == 4 && p.upload_bytes == 64, "software control")
		}
	}
	fmt.printfln("PASS route=%v frames=4 readbacks=3 discards=1 uploads=%d locks=%d events=%d", route, p.upload_calls, p.locks, v.event_count)
}

main :: proc() {
	f: gt.Fixture
	check(gt.init(&f) == .Ok, "device")
	defer gt.destroy(&f)
	run(&f, true)
	run(&f, false)
}
