#+build darwin
package main

import "core:fmt"
import "core:time"
import mp "../../media_playback"
import av "../../media_playback/avfoundation"
import v "../validation"
import vs ".."
import gt "../../../vendor/gekko/gputest"
import gpu "../../../vendor/gekko/gpu"
import pb "../../../vendor/gekko/pixel_buffer"

// Observe the actual worker close, not just the change in UI phase.
wait_closed :: proc(s: ^mp.Session) {
	for _ in 0 ..< 15000 {
		_ = mp.pump(s)
		state := mp.snapshot(s)
		if state.phase == .Idle && state.active == {} && state.pending == {} &&
		   av.native_balance() == 1 && state.shown_slot.present {
			c := av.counters()
			v.check(c.live_readers == 0 && c.retained == c.released+1 && c.event_overflow == 0, "paused reader ownership")
			in_count, out_count: u64
			for i in 0 ..< c.event_count {
				e, ok := av.event_at(i)
				v.check(ok, "missing sample event after close")
				if e.kind == .SampleIn {in_count += 1}
				if e.kind == .SampleOut {out_count += 1}
			}
			v.check(in_count > 0 && in_count == out_count, "paused sample balance")
			return
		}
		time.sleep(time.Millisecond)
	}
	v.check(false, "stream still owns native resources")
}

pause_active :: proc(f: ^gt.Fixture, bridge: ^vs.Bridge, s: ^mp.Session, clip: v.Clip) {
	v.check(mp.play(s).kind == .OK, "start for pause")
	for _ in 0 ..< 15000 {
		_ = mp.pump(s)
		snap := mp.snapshot(s)
		if snap.phase == .Decoding && snap.active != {} && snap.shown_slot.present {
			v.check(mp.pause(s).kind == .OK, "pause during play")
			wait_closed(s)
			before, st := mp.acquire_frame(s)
			v.check(st.kind == .OK && before.slot == snap.shown_slot.value, "paused image")
			serial := before.backing_serial
			mp.release_frame(&before)
			flight: Flight
			begin(&flight, f, bridge, clip.size)
			v.check(flight.result.info.backing_serial == serial && serial != 0, "paused backing")
			v.check(gt.commit(&flight.cmd) == .Ok, "submit paused")
			finish(&flight, bridge, clip, true)
			fmt.println("PASS active pause, worker closed, reacquired")
			return
		}
		time.sleep(time.Millisecond)
	}
	v.check(false, "no active displayed frame")
}

// After disposal a new bridge import is forbidden, but the consumer's
// existing frame is still live. Sample it directly via a public Gekko pool.
read_held :: proc(f: ^gt.Fixture, bridge: ^vs.Bridge, held: mp.Frame, clip: v.Clip) {
	r := gt.renderer(f)
	color: gt.Color
	k: gt.Command
	v.check(gt.make_color(f, &color, clip.size, .Shared) == .Ok, "held target")
	defer gt.release_color(&color)
	v.check(gt.begin(f, &k, &color, clip.size) == .Ok, "held command")
	_, opened := gt.open(&k, .Clear, {})
	v.check(opened == .Ok && gt.end(&k) == .Ok, "held clear")
	cmd, target := gt.handle(&k), gt.target(&color)
	pre := pb.counters()
	bridge_pre := vs.counters()
	veto := vs.encode(bridge, cmd, target)
	post := pb.counters()
	bridge_post := vs.counters()
	v.check(veto.playback.kind == .Disposed && veto.phase == .Vacant &&
	        post.mapping_attempts == pre.mapping_attempts && post.input_retained == pre.input_retained &&
	        post.encoder_begins == pre.encoder_begins && post.upload_calls == pre.upload_calls &&
	        bridge_post.acquire_calls == bridge_pre.acquire_calls && bridge_post.draw_calls == bridge_pre.draw_calls &&
	        bridge_post.event_count == bridge_pre.event_count, "disposed veto before GPU work")
	v.check(held.kind == .Native && rawptr(held.native.handle) != nil &&
	        mp.validate_payload(held, held.w, held.h) == .None, "held native payload after disposal")
	pool: pb.Pool
	v.check(pb.init(&pool, r, 1) == .Ok, "held pool")
	_, missing := pb.acquire(&pool, nil)
	v.check(missing == .Input, "nil source")
	source := pb.Buffer(rawptr(held.native.handle))
	img, st := pb.acquire(&pool, source)
	v.check(st == .Ok && img.path == .Direct, "held import")
	_, full := pb.acquire(&pool, source)
	v.check(full == .Full, "held full")
	bad: gt.Diagnostic_Pass
	v.check(gt.make_diagnostic_pass(f, &bad, clip.size, .RGBA) == .Ok, "incompatible target")
	v.check(pb.draw(&pool, img.ticket, r, cmd, gt.diagnostic_target(&bad), .Straight) == .Target, "target refusal")
	v.check(gt.release_diagnostic_pass(&bad) == .Ok, "release diagnostic")
	unbound: gpu.Renderer
	v.check(pb.draw(&pool, img.ticket, &unbound, cmd, target, .Straight) == .Device, "unbound device")
	v.check(pb.draw(&pool, img.ticket, r, cmd, target, .Straight) == .Ok, "held draw")
	v.check(gt.stage_bgra(&k, clip.size) == .Ok && gt.commit(&k) == .Ok && gt.wait(&k) == .Ok, "held submit")
	bytes, read := gt.take_bgra(&k)
	defer delete(bytes)
	v.check(read == .Ok && v.check_pixels(bytes, clip.size, clip, int(held.slot)), "held pixels")
	v.check(gt.close(&k) == .Ok && pb.poll(&pool, img.ticket) == .Ok && pb.destroy(&pool) == .Ok, "held release")
	fmt.println("PASS disposed veto, held pixels, input/full/target/unbound device")
}
