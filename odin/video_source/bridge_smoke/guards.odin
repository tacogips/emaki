#+build darwin
package main

import "base:intrinsics"
import "core:fmt"
import "core:slice"
import "core:thread"
import vs "../"
import mp "../../media_playback"
import "../../rich"
import gt "../../../vendor/gekko/gputest"
import pb "../../../vendor/gekko/pixel_buffer"

Ownership_Check :: struct {
	bridge: ^vs.Bridge,
	key: vs.Receipt,
	ok: bool,
}

reject_foreign :: proc(b: ^vs.Bridge, key: vs.Receipt) -> bool {
	st, published := vs.poll(b, key)
	return st == .Owner && !published && !vs.current(b, key) &&
	       vs.encode(b, nil, nil).gpu == .Owner && vs.discarded(b, key) == .Owner &&
	       vs.destroy(b) == .Owner
}

check_thread :: proc(th: ^thread.Thread) {
	p := (^Ownership_Check)(th.data)
	p.ok = reject_foreign(p.bridge, p.key)
}

// Reject a real staging call, then simulate refusal after successful staging.
// Only return the receipt once the host has definitively discarded the command.
guard_cases :: proc(f: ^gt.Fixture, direct: bool) {
	vs.reset_counters()
	pb.reset_counters()
	producer := Producer{direct = direct}
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	check(rich.buffer_init(&buf, "clip") == .None, "guard buffer")
	defer rich.buffer_destroy(&buf)
	id, e := rich.append_element(&store, &buf, .Block, rich.Video{src = "clip.mov"}, rich.clamp_metrics(320,200,200))
	check(e == .None, "guard video")
	s: mp.Session
	start(&s, &producer, &store, id, false)
	b: vs.Bridge
	r := gt.renderer(f)
	check(vs.init(&b, &s, r, 1, context.allocator) == .Ok, "guard init")
	check(vs.init(&b, &s, r, 1, context.allocator) == .Busy, "double init")
	size := [2]int{2,2}
	color: gt.Color
	check(gt.make_color(f, &color, size, .Shared) == .Ok, "guard target")
	defer gt.release_color(&color)
	last: vs.Receipt
	for turn in 0 ..< 3 {
		k: gt.Command
		check(gt.begin(f, &k, &color, size) == .Ok, "guard begin")
		_, opened := gt.open(&k, .Clear, {})
		check(opened == .Ok && gt.end(&k) == .Ok, "guard clear")
		res := vs.encode(&b, gt.handle(&k), gt.target(&color))
		check(res.playback.kind == .OK && res.gpu == .Ok && res.cleanup == .Ok && res.phase == .Bound, "guard bound")
		key := res.receipt
		if turn == 0 {
			clone := b
			check(reject_foreign(&clone, key), "copied bridge")
			p := Ownership_Check{&b, key, false}
			th := thread.create(check_thread)
			th.data = &p
			thread.start(th)
			thread.join(th)
			thread.destroy(th)
			check(p.ok, "foreign thread")
		} else {
			st, publish := vs.poll(&b, last)
			check(st == .Stale && !publish && vs.discarded(&b, last) == .Stale, "old generation")
		}
		last = key
		if turn == 0 {
			check(gt.stage_bgra(&k, {3,2}) == .Bad_Input, "reject mismatched size")
		} else {
			check(gt.stage_bgra(&k, size) == .Ok, "guard stage")
		}
		check(vs.current(&b, key) && vs.destroy(&b) == .Busy && !mp.snapshot(&s).consumer_held, "guard debt")
		st, published := vs.poll(&b, key)
		check(st == .Pending && !published, "guard pending")
		if turn < 2 {
			check(gt.discard(&k) == .Ok, "host discard")
			check(vs.discarded(&b, key) == .Ok && !vs.current(&b, key), "return receipt")
			dup, again := vs.poll(&b, key)
			check(dup == .Duplicate && !again, "no publication on discard")
			continue
		}
		check(gt.commit(&k) == .Ok && gt.wait(&k) == .Ok, "guard reuse")
		bytes, read := gt.take_bgra(&k)
		check(read == .Ok && slice.equal(bytes, expected[:]), "guard pixels")
		delete(bytes)
		check(gt.close(&k) == .Ok, "guard close")
		done, allowed := vs.poll(&b, key)
		check(done == .Ok && allowed, "guard publish")
	}
	check(vs.destroy(&b) == .Ok && vs.init(&b, &s, r, 1, context.allocator) == .Ok, "guard reinit")
	st, publish := vs.poll(&b, last)
	check(st == .Owner && !publish && vs.destroy(&b) == .Ok, "old owner")
	stop(&s)
	check(intrinsics.atomic_load(&producer.made) == intrinsics.atomic_load(&producer.released), "guard producer balance")
	v, p := vs.counters(), pb.counters()
	when vs.COUNTERS {
		check(v.consumer_acquires == 3 && v.consumer_drops == 3 && v.tickets_live == 0 &&
		      v.scratch_allocs == v.scratch_frees && v.controls_made == v.controls_freed &&
		      v.scratch_live_bytes == 0 && v.upload_live_bytes == 0, "guard balance")
	} else {
		_, present := vs.event_at(0)
		check(v == {} && !present, "disabled bridge counters")
	}
	when pb.COUNTERS {
		check(p.input_retained == 3 && p.input_released == 3 && p.command_retained == 3 && p.command_released == 3, "guard pool balance")
	} else {check(p == {}, "disabled pool counters")}
	fmt.printfln("PASS guards direct=%v discards=2 readbacks=1", direct)
}
