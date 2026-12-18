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
import av "../../media_playback/avfoundation"
import "../../media_playback/platform"
import fg "../../media_playback/fixture_gen"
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

start :: proc(s: ^mp.Session, producer: ^Producer, store: ^rich.Rich_Store, id: u64, decoded: bool) {
	src := mp.Source{ctx = producer, probe = probe, open = open}
	if decoded {
		src = platform.source(.Prefer_Native if producer.direct else .Software)
	}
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

run :: proc(f: ^gt.Fixture, direct: bool, path := "clip.mov", decoded := false) {
	av.reset_counters()
	vs.reset_counters()
	pb.reset_counters()
	producer := Producer{direct = direct}
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	check(rich.buffer_init(&buf, "clip") == .None, "buffer")
	defer rich.buffer_destroy(&buf)
	id, e := rich.append_element(&store, &buf, .Block, rich.Video{src = path}, rich.clamp_metrics(320,200,200))
	check(e == .None, "video")
	s: mp.Session
	start(&s, &producer, &store, id, decoded)
	b: vs.Bridge
	check(vs.init(&b, &s, gt.renderer(f), 1, context.allocator) == .Ok, "bridge")
	size := [2]int{2,2}
	if decoded {size = {64,64}}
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
		if key.route != route {fmt.eprintln("unexpected route", key)}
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
			start(&s, &producer, &store, id, decoded)
			check(!vs.current(&b, key) && !mp.display_current(&s, key.stamp), "address reuse")
		}
		check(gt.wait(&k) == .Ok, "completed")
		got, status := gt.take_bgra(&k)
		check(status == .Ok, "readback")
		if decoded {
			check(len(got) == 64*64*4, "decoded size")
			for y in 0 ..< 64 {
				for x in 0 ..< 64 {
					base := 4*(64*y+x)
					check(got[base+3] == 255, "opaque alpha")
					if x%32 == 16 && y%32 == 16 {
						rgb := quadrants[2*(y/32)+x/32]
						for ch in 0 ..< 3 {
							check(abs(int(got[base+ch])-int(rgb[2-ch])) <= 48, "AVC quadrant")
						}
					}
				}
			}
		} else {
			check(slice.equal(got, expected[:]), "BGRA readback")
		}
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
			check(v.scratch_allocs == 4 && v.swizzles == 4 && p.upload_calls == 4 && p.upload_bytes == u64(16*size[0]*size[1]), "software control")
		}
	}
	if decoded {check_decoder(direct)}
	fmt.printfln("PASS decoded=%v route=%v frames=4 readbacks=3 discards=1 uploads=%d locks=%d events=%d", decoded, route, p.upload_calls, p.locks, v.event_count)
}

quadrants := [4][3]u8{{230,30,30},{30,200,30},{30,30,230},{230,230,30}}

main :: proc() {
	f: gt.Fixture
	check(gt.init(&f) == .Ok, "device")
	defer gt.destroy(&f)
	ordered_cases(&f,true)
	ordered_cases(&f,false)
	guard_cases(&f, true)
	guard_cases(&f, false)
	run(&f, true)
	run(&f, false)
	region_cases(&f, true, false)
	region_cases(&f, false, false)
	region_cases(&f, false, true)
	if len(os.args) == 2 {
		path := os.args[1]
		frames: [4]fg.Frame_Spec
		for &frame, i in frames {
			frame = {pts_value = i64(i)*100, quad = quadrants, marker = {30,230,230}}
		}
		ok, why := fg.write_clip(path, {w = 64, h = 64, timescale = 1000, frames = frames[:], end_value = 400})
		check(ok, why)
		initial := av.native_balance()
		check_repeat(path, false)
		check_repeat(path, true)
		run(&f, true, path, true)
		run(&f, false, path, true)
		region_cases(&f, true, false, path)
		region_cases(&f, false, false, path)
		moving_regions(&f,path)
		check(av.native_balance() == initial, "AVFoundation release")
	}
}

// At 20 Hz one 10 Hz sample yields two independently releasable originals.
check_repeat :: proc(path: string, scaled: bool) {
	av.reset_counters()
	src := platform.source()
	token, ce := mp.cancel_new(context.allocator)
	check(ce == .None, "cancel")
	defer mp.cancel_free(token)
	out := mp.Output{rate = {true, 20}}
	if scaled {
		out.w = {true, 32}
		out.h = {true, 32}
	}
	info, pe := src.probe(src.ctx, path, out, token)
	check(pe == .None, "probe")
	stream, oe := src.open(src.ctx, path, info, 0, token)
	check(oe == .None, "reader")
	a := stream.next(stream.ctx, token)
	b := stream.next(stream.ctx, token)
	stream.close(stream.ctx)
	check(a.kind == .Frame && b.kind == .Frame, "repeat")
	check(a.frame.slot == 0 && b.frame.slot == 1 && a.frame.pts_ms == 0 && b.frame.pts_ms == 50, "grid")
	when av.COUNTERS {
		check(a.frame.backing_serial != 0 && a.frame.backing_serial == b.frame.backing_serial, "same serial")
		check(a.frame.emission_id > 0 && a.frame.emission_id < b.frame.emission_id, "distinct emissions")
	}
	check(a.frame.token == b.frame.token && a.frame.token != nil, "shared backing")
	check(mp.validate_payload(a.frame, info.w, info.h) == .None, "first")
	if scaled {
		check(a.frame.kind == .RGBA && a.frame.reason == .Transform && info.w == 32 && info.h == 32, "scaled fallback")
	} else {
		check(a.frame.kind == .Native && a.frame.native.handle == b.frame.native.handle, "direct repeat")
	}
	mp.release_frame(&a.frame)
	check(mp.validate_payload(b.frame, info.w, info.h) == .None, "second after close")
	if scaled {
		check(b.frame.bytes[0] > 180 && b.frame.bytes[3] == 255, "scaled opaque red")
	} else {
		check(av.native_balance() == 1, "only retained image remains")
	}
	mp.release_frame(&b.frame)
	check(av.native_balance() == 0, "last release")
	check_decoder(!scaled)
	when av.COUNTERS {
		c := av.counters()
		check(c.emissions == 2 && c.backings_made == 1, "one backing two emissions")
	}
	fmt.printfln("PASS repeat scaled=%v slots=2 backing=1 live=0", scaled)
}

check_decoder :: proc(direct: bool) {
	c := av.counters()
	when av.COUNTERS {
		check(c.emissions > 0 && c.emissions == c.emission_drops, "provider releases")
		check(c.backings_made > 0 && c.backings_made == c.backings_freed, "backings freed")
		check(c.retained == c.released && c.storage_errors == 0 && c.cv_live_bytes == 0, "image release")
		check(c.rgba_allocs == c.rgba_frees && c.rgba_live_bytes == 0, "RGBA release")
		check(c.event_count > 0 && c.event_overflow == 0, "decoder event count")
		hist: [av.Event_Kind]u64
		for i in 0 ..< c.event_count {
			e, ok := av.event_at(i)
			check(ok && e.stream_id > 0, "decoder gap")
			hist[e.kind] += 1
			if e.kind == .Evidence {
				check(e.index < e.count && av.opaque_avc(e.evidence), "opaque evidence")
			}
			if e.kind == .Emit {
				check(e.emission_id > 0 && e.backing_serial > 0 && e.image != 0, "emit evidence")
			}
		}
		check(hist[.SampleIn] > 0 && hist[.SampleIn] == hist[.SampleOut], "sample balance")
		check(hist[.Retain] == c.retained && hist[.Release] == c.released, "retain history")
		check(hist[.Emit] == c.emissions && hist[.Drop] == c.emission_drops, "emit history")
		check(hist[.Convert] == c.conversions, "convert history")
		if direct {
			check(hist[.Evidence] > 0 && c.retained == c.backings_made && c.cv_peak_bytes > 0, "native proof")
			check(c.locks == 0 && c.unlocks == 0 && c.base_reads == 0 && c.conversions == 0 &&
			      c.swizzles == 0 && c.row_copies == 0 && c.rgba_allocs == 0, "native CPU work")
		} else {
			check(c.retained == 0 && c.locks == c.backings_made && c.locks == c.unlocks &&
			      c.locks == c.base_reads && c.locks == c.conversions && c.locks == c.swizzles &&
			      c.locks == c.rgba_allocs && c.rgba_peak_bytes > 0, "software control")
		}
		fmt.printfln("decoder direct=%v samples=%d backings=%d locks=%d conversions=%d retained=%d released=%d",
		             direct, hist[.SampleIn], c.backings_made, c.locks, c.conversions, c.retained, c.released)
	} else {
		_, found := av.event_at(0)
		check(c == av.Counters{} && !found, "disabled counters")
	}
}
