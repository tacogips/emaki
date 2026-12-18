#+build darwin
package main

// Reader-guard consumer: real threaded playback through the AVFoundation
// provider over a locally generated two-second clip, in both Software and
// Prefer_Native modes. It executes 100 accepted seek transitions with
// observed native reads, rapid supersession under read pressure, a bounded
// hook inside an admitted read interval, play/pause/resume and disposal
// during a read. All diagnostics come from the opt-in observed source
// (actual copy entry/exit, cancel sites, callbacks and ownership counters),
// never constants. No UI focus is required.

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import mp "../.."
import rich "../../../rich"
import av "../../avfoundation"
import fg "../../fixture_gen"

total_seeks: int
total_reads: int
total_overlap: int
total_leaked: int

check :: proc(ok: bool, msg: string, loc := #caller_location) {
	if !ok {
		fmt.eprintfln("CONSUMER FAIL: %s (%v)", msg, loc)
		os.exit(1)
	}
	fmt.printfln("CONSUMER PASS %s", msg)
}

now_ms :: proc() -> u64 {
	return u64(time.tick_now()._nsec / 1_000_000)
}

atomic_get :: proc(p: ^int) -> int {
	return intrinsics.atomic_load(p)
}

wait_idle :: proc(s: ^mp.Session) -> mp.Snapshot {
	deadline := now_ms() + 20_000
	for now_ms() < deadline {
		_ = mp.pump(s)
		sn := mp.snapshot(s)
		if sn.phase == .Idle {
			return sn
		}
		time.sleep(time.Millisecond)
	}
	check(false, "session did not settle to Idle within 20s")
	return {}
}

acquire_valid :: proc(s: ^mp.Session, diag: ^av.Observed, want_slot: u64) -> mp.Frame {
	deadline := now_ms() + 20_000
	for now_ms() < deadline {
		_ = mp.pump(s)
		f, st := mp.acquire_frame(s)
		if st.kind == .OK {
			check(f.slot == want_slot, "acquired frame slot")
			check(mp.validate_payload(f, f.w, f.h) == .None, "acquired frame payload valid")
			if diag.mode == .Software {
				check(f.kind == .RGBA, "software frame kind")
			} else {
				check(f.kind == .Native && f.native.handle != nil && f.native.surface, "native frame kind and surface")
			}
			if f.kind == .RGBA {
				check(len(f.bytes) == int(f.w) * 4 * int(f.h) && f.stride == int(f.w) * 4, "RGBA frame layout")
				alpha_ok := true
				for i := 3; i < len(f.bytes); i += 4 {
					if f.bytes[i] != 255 {
						alpha_ok = false
					}
				}
				check(alpha_ok, "RGBA alpha opaque")
			}
			return f
		}
		time.sleep(time.Millisecond)
	}
	check(false, "acquire_frame timed out")
	return {}
}

settled_seek :: proc(s: ^mp.Session, diag: ^av.Observed, target: u64, seeks: ^int) {
	before := mp.snapshot(s)
	reads_before := atomic_get(&diag.reads)
	check(mp.seek_ms(s, target * 100).kind == .OK, "seek_ms accepted")
	seeks^ += 1
	sn := wait_idle(s)
	check(sn.request_gen != before.request_gen, "settled seek changed request generation")
	check(atomic_get(&diag.reads) > reads_before, "settled seek observed native reads")
	f := acquire_valid(s, diag, target)
	check(f.stamp.slot == target, "fresh frame stamp slot")
	check(f.stamp.id.request_gen == sn.request_gen, "fresh frame stamp generation")
	// Sequence numbers restart for each request; identity establishes freshness.
	check(f.stamp.sequence > 0, "fresh frame sequence is nonzero")
	mp.release_frame(&f)
}

rapid_pair :: proc(s: ^mp.Session, diag: ^av.Observed, a, b: u64, seeks: ^int) {
	before := mp.snapshot(s)
	reads_before := atomic_get(&diag.reads)
	check(mp.seek_ms(s, a * 100).kind == .OK, "rapid seek A accepted")
	seeks^ += 1
	check(a != b, "rapid targets distinct")
	check(mp.seek_ms(s, b * 100).kind == .OK, "rapid seek B accepted")
	seeks^ += 1
	sn := wait_idle(s)
	check(sn.request_gen != before.request_gen, "rapid pair changed request generation")
	check(atomic_get(&diag.reads) > reads_before, "rapid pair observed native reads")
	f := acquire_valid(s, diag, b)
	check(f.stamp.slot == b && f.stamp.id.request_gen == sn.request_gen, "rapid pair fresh frame")
	check(f.stamp.sequence > 0, "rapid pair sequence is nonzero")
	mp.release_frame(&f)
}

wait_observed :: proc(p: ^int, above: int, what: string) {
	deadline := now_ms() + 20_000
	for now_ms() < deadline {
		if atomic_get(p) > above {
			return
		}
		time.sleep(time.Millisecond)
	}
	check(false, what)
}

next_target :: proc(prev: u64, step: u64) -> u64 {
	return (prev + step) % 20
}

run_mode :: proc(mode: av.Output_Mode, label: string, path: string) {
	fmt.printfln("mode %s", label)
	diag, derr := new(av.Observed)
	check(derr == nil, "observed diagnostics allocated")
	src := av.observed_source(diag, mode)
	native_before := av.native_balance()
	when av.COUNTERS {av.reset_counters()}

	store: rich.Rich_Store
	rich.store_init(&store)
	buf: rich.Text_Buffer
	check(rich.buffer_init(&buf, "clip") == .None, "buffer_init")
	m := rich.clamp_metrics(320, 200, 200)
	id, e1 := rich.append_element(&store, &buf, .Block, rich.Video{src = path}, m)
	check(e1 == .None && id != 0, "video element")

	s: mp.Session
	out := mp.Output{rate = rich.Opt(u32){true, 10}}
	check(mp.session_init(&s, src, out, context.allocator) == .None, "session_init")
	check(mp.bind(&s, &store, id) == .None, "bind")
	_ = wait_idle(&s)

	seeks := 0
	prev: u64 = 19

	// 8 settled seeks.
	for _ in 0 ..< 8 {
		prev = next_target(prev, 7)
		settled_seek(&s, diag, prev, &seeks)
	}
	// One settled seek to slot 2, then play / pause / resume / pause.
	prev = 2
	settled_seek(&s, diag, prev, &seeks)
	check(mp.play(&s).kind == .OK, "play")
	{
		deadline := now_ms() + 20_000
		advanced := false
		for now_ms() < deadline {
			_ = mp.pump(&s)
			sn := mp.snapshot(&s)
			if sn.shown_slot.present && sn.shown_slot.value >= 6 {
				advanced = true
				break
			}
			time.sleep(time.Millisecond)
		}
		check(advanced, "playback advanced under reads")
	}
	check(mp.pause(&s).kind == .OK, "pause during playback")
	_ = wait_idle(&s)
	row, found := rich.playback(&store, id)
	check(found && row.state == .Paused, "row paused")
	paused_slot := row.position_slot
	check(mp.play(&s).kind == .OK, "resume")
	{
		deadline := now_ms() + 20_000
		advanced := false
		for now_ms() < deadline {
			_ = mp.pump(&s)
			sn := mp.snapshot(&s)
			if sn.shown_slot.present && sn.shown_slot.value > paused_slot {
				advanced = true
				break
			}
			time.sleep(time.Millisecond)
		}
		check(advanced, "resumed playback advanced")
	}
	check(mp.pause(&s).kind == .OK, "second pause")
	_ = wait_idle(&s)
	row, found = rich.playback(&store, id)
	check(found && row.state == .Paused, "row paused again")

	// 15 rapid supersession pairs (30 seeks), no settling between pair members.
	for _ in 0 ..< 15 {
		a := next_target(prev, 7)
		b := next_target(a, 5)
		rapid_pair(&s, diag, a, b, &seeks)
		prev = b
	}
	// 7 more settled seeks.
	for _ in 0 ..< 7 {
		prev = next_target(prev, 7)
		settled_seek(&s, diag, prev, &seeks)
	}

	// Hook pressure: park the worker inside an admitted read, force a
	// replacement seek, wait for the cooperative signal, then resume. The
	// admitted copy finishes cooperatively and is discarded; the replacement
	// settles, and the old stream's owner close cancels it while Reading.
	{
		intrinsics.atomic_store(&diag.hook_armed, 1)
		stops_before := atomic_get(&diag.stop_published)
		t1 := next_target(prev, 7)
		check(mp.seek_ms(&s, t1 * 100).kind == .OK, "hook seek accepted")
		seeks += 1
		check(sync.sema_wait_with_timeout(&diag.hook_entered, 20 * time.Second), "hook entered before copy")
		t2 := next_target(t1, 5)
		before_replacement := mp.snapshot(&s)
		check(mp.seek_ms(&s, t2 * 100).kind == .OK, "replacement seek accepted")
		seeks += 1
		wait_observed(&diag.stop_published, stops_before, "cooperative signal published during admitted read")
		sync.sema_post(&diag.hook_resume)
		sn := wait_idle(&s)
		f := acquire_valid(&s, diag, t2)
		check(sn.request_gen != before_replacement.request_gen, "replacement changed request generation")
		check(f.stamp.id.request_gen == sn.request_gen && f.stamp.sequence > 0, "replacement fresh frame")
		mp.release_frame(&f)
		prev = t2
	}

	// One more settled seek.
	prev = next_target(prev, 7)
	settled_seek(&s, diag, prev, &seeks)

	// Dispose during an admitted read: park before copy, dispose, resume.
	{
		intrinsics.atomic_store(&diag.hook_armed, 1)
		stops_before := atomic_get(&diag.stop_published)
		t := next_target(prev, 7)
		check(mp.seek_ms(&s, t * 100).kind == .OK, "dispose-hook seek accepted")
		seeks += 1
		check(sync.sema_wait_with_timeout(&diag.hook_entered, 20 * time.Second), "dispose hook entered")
		mp.dispose(&s)
		wait_observed(&diag.stop_published, stops_before, "dispose signal published during admitted read")
		sync.sema_post(&diag.hook_resume)
		joined := false
		deadline := now_ms() + 20_000
		for now_ms() < deadline {
			if mp.join_destroy(&s).kind == .OK {
				joined = true
				break
			}
			time.sleep(time.Millisecond)
		}
		check(joined, "joined after dispose during read")
	}

	check(seeks == 50, "exactly 50 seeks in this mode")

	reads := atomic_get(&diag.reads)
	overlap := atomic_get(&diag.overlap)
	leaked := atomic_get(&diag.live_samples)
	// Balance: every term is checked individually; leaked is their signed sum.
	imbalance := 0
	imbalance += atomic_get(&diag.live_samples)
	imbalance += atomic_get(&diag.starts) - atomic_get(&diag.closes)
	imbalance += atomic_get(&diag.retains) - atomic_get(&diag.img_releases)
	imbalance += atomic_get(&diag.emissions) - atomic_get(&diag.emission_drops)
	imbalance += av.native_balance() - native_before
	leaked = imbalance
	check(atomic_get(&diag.live_samples) == 0, "no live samples leaked")
	check(atomic_get(&diag.starts) == atomic_get(&diag.closes) && atomic_get(&diag.starts) > 0, "starts and closes balanced")
	check(atomic_get(&diag.retains) == atomic_get(&diag.img_releases), "image retains and releases balanced")
	if mode == .Prefer_Native {check(atomic_get(&diag.retains) > 0, "native images retained")}
	check(atomic_get(&diag.emissions) == atomic_get(&diag.emission_drops) && atomic_get(&diag.emissions) > 0, "emissions and drops balanced")
	check(av.native_balance() == native_before, "native balance restored")
	check(overlap == 0, "zero overlaps")
	check(atomic_get(&diag.wrong_thread) == 0, "zero wrong-thread native calls")
	check(atomic_get(&diag.cancels_in_read) == 0, "no native cancel during a read")
	check(atomic_get(&diag.copy_entries) == atomic_get(&diag.copy_exits) && atomic_get(&diag.copy_entries) > 0, "copy entries and exits balanced")
	check(reads > 0, "nonzero observed sample reads")
	check(atomic_get(&diag.callbacks) >= 1, "callback entries observed")
	check(atomic_get(&diag.stop_published) >= 1, "stop publication observed")
	check(atomic_get(&diag.handle_drops) >= 1, "handle drops observed")
	check(atomic_get(&diag.cancelled_returns) >= 1, "cancelled returns observed")
	check(atomic_get(&diag.cancels_reading) >= 1, "early native close cancellation while reading observed")
	check(atomic_get(&diag.cancelled_samples) > 0, "cancelled non-nil sample discarded")
	stack_size := atomic_get(&diag.stack_size)
	stack_remaining := atomic_get(&diag.stack_remaining)
	check(stack_size > 0 && stack_remaining > 0 && stack_remaining <= stack_size, "worker stack measured near copy")
	fmt.printfln("worker stack bytes=%d minimum_remaining=%d", stack_size, stack_remaining)
	when av.COUNTERS {
		c := av.counters()
		check(c.storage_errors == 0 && c.event_overflow == 0 && c.live_readers == 0, "detailed storage and reader counters clean")
		check(c.retained == c.released && c.emissions == c.emission_drops && c.backings_made == c.backings_freed && c.rgba_allocs == c.rgba_frees && c.locks == c.unlocks && c.cv_live_bytes == 0 && c.rgba_live_bytes == 0, "detailed ownership counters balanced")
		ins, outs: u64
		for i in 0 ..< c.event_count {
			e, ok := av.event_at(i)
			check(ok, "detailed event published")
			if e.kind == .SampleIn {ins += 1}
			if e.kind == .SampleOut {outs += 1}
		}
		check(ins > 0 && ins == outs, "detailed sample events balanced")
	}
	check(leaked == 0, "zero leaked")

	total_seeks += seeks
	total_reads += reads
	total_overlap += overlap
	total_leaked += leaked
	free(diag)
	rich.buffer_destroy(&buf)
	rich.store_destroy(&store)
}

main :: proc() {
	if len(os.args) < 2 || len(os.args[1]) == 0 || os.args[1][0] != '/' {
		fmt.eprintln("usage: consumer <fresh absolute fixture directory>")
		os.exit(2)
	}
	dir := os.args[1]
	path, _ := strings.concatenate({dir, "/clip.mov"})
	frames := make([]fg.Frame_Spec, 20)
	for i in 0 ..< 20 {
		c := [3]u8{u8(i * 37), u8(i*91 + 40), u8(230 - i * 7)}
		c2 := [3]u8{u8(255 - i * 29), c[1], c[0]}
		frames[i] = fg.Frame_Spec {
			pts_value = i64(i) * 100,
			quad      = {c, c2, c2, c},
			marker    = {u8(i * 53), 90, 200},
		}
	}
	spec := fg.Spec{w = 64, h = 48, timescale = 1000, frames = frames, end_value = 2000, rotation = 0}
	ok, why := fg.write_clip(path, spec)
	check(ok, fmt.tprintf("fixture clip written (%s)", why))
	delete(frames)

	run_mode(.Software, "Software", path)
	run_mode(.Prefer_Native, "Prefer_Native", path)

	check(total_seeks == 100, "exactly 100 seeks across modes")
	check(total_overlap == 0 && total_leaked == 0 && total_reads > 0, "consumer totals")
	fmt.printfln("READER_GUARD_CONSUMER_OK seeks=%d reads=%d overlap=%d leaked=%d", total_seeks, total_reads, total_overlap, total_leaked)
}
