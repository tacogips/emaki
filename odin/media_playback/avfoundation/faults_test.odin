#+build darwin
#+test
package avfoundation

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:sync"
import "core:testing"
import mp ".."
import fg "../fixture_gen"

@(private)
decoder_faults: [Decoder_Fault]int

@(private = "file")
check_drain :: proc(t: ^testing.T) {
	testing.expect_value(t, native_balance(), 0)
	c := counters()
	testing.expect_value(t, c.live_readers, 0)
	testing.expect_value(t, c.retained, c.released)
	testing.expect_value(t, c.emissions, c.emission_drops)
	testing.expect_value(t, c.backings_made, c.backings_freed)
	testing.expect_value(t, c.rgba_allocs, c.rgba_frees)
	testing.expect_value(t, c.locks, c.unlocks)
	testing.expect(t, c.cv_live_bytes == 0 && c.rgba_live_bytes == 0 && c.event_overflow == 0 && c.storage_errors == 0)
	hist: [Event_Kind]int
	for i in 0 ..< c.event_count {
		e, ok := event_at(i)
		testing.expect(t, ok)
		hist[e.kind] += 1
	}
	testing.expect_value(t, hist[.SampleIn], hist[.SampleOut])
}

@(private = "file")
decode_trial :: proc(t: ^testing.T, path: string, mode: Output_Mode, want: mp.Error, cancel_at := -1) {
	token, ce := mp.cancel_new(context.allocator)
	if !testing.expect_value(t, ce, mp.Error.None) {return}
	defer mp.cancel_free(token)
	src := source_with_mode(mode)
	info, pe := src.probe(src.ctx, path, {rate = {true, 10}}, token)
	if !testing.expect_value(t, pe, mp.Error.None) {return}
	stream, err := src.open(src.ctx, path, info, 0, token)
	if err != .None {
		testing.expect_value(t, err, want)
		testing.expect(t, stream.ctx == nil)
		return
	}
	defer stream.close(stream.ctx)
	for i in 0 ..< 5 {
		if i == cancel_at {
			testing.expect(t, mp.cancel_latch(token))
			testing.expect(t, mp.service_claim(token))
		}
		item := stream.next(stream.ctx, token)
		if i == cancel_at {
			testing.expect_value(t, item.kind, mp.Item_Kind.Cancelled)
			return
		}
		if want != .None {
			testing.expect_value(t, item.kind, mp.Item_Kind.Failure)
			testing.expect_value(t, item.err, want)
			next := stream.next(stream.ctx, token)
			testing.expect(t, next.kind == .Failure && next.err == want)
			return
		}
		if i == 4 {
			testing.expect(t, item.kind == .EOF && stream.next(stream.ctx, token).kind == .EOF)
			return
		}
		if !testing.expect(t, item.kind == .Frame && item.frame.slot == u64(i)) {return}
		testing.expect_value(t, mp.validate_payload(item.frame, info.w, info.h), mp.Error.None)
		mp.release_frame(&item.frame)
	}
}

@(test)
test_decoder_failure_recovery :: proc(t: ^testing.T) {
	sync.mutex_lock(&counter_test_lock)
	defer sync.mutex_unlock(&counter_test_lock)
	defer reset_counters()
	defer decoder_faults = {}
	exe, err := os.get_executable_path(context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	path := fmt.tprintf("%s.%d.mov", exe, os.get_pid())
	frames: [4]fg.Frame_Spec
	for &f, i in frames {
		f.pts_value = 100*i64(i)
		f.marker = {u8(i*50), 90, 200}
	}
	ok, why := fg.write_clip(path, {w = 64, h = 64, timescale = 1000, frames = frames[:], end_value = 400})
	if !testing.expectf(t, ok, "fixture: %s", why) {return}
	defer testing.expect(t, os.remove(path) == nil)
	for point in Decoder_Fault {
		reset_counters()
		mode := Output_Mode.Prefer_Native
		want := mp.Error.Decode
		nth := 1
		switch point {
		case .Settings: want = .Open
		case .State, .Shared, .Cell, .Backing: want = .Allocation
		case .Read: nth = 2 // fail with the previous sample held
		case .Retain:
		case .Pixels: mode, want = .Software, .Allocation
		case .Lock, .Base, .Convert, .Unlock: mode = .Software
		}
		decoder_faults[point] = nth
		decode_trial(t, path, mode, want)
		testing.expectf(t, decoder_faults[point] == 0, "unreached fault %v", point)
		check_drain(t)
		when COUNTERS {
			c := counters()
			if point == .Retain {testing.expect_value(t, c.retained, u64(1))}
			if point == .Unlock {testing.expect_value(t, c.unlocks, u64(1))}
		}
		reset_counters()
		decode_trial(t, path, mode, .None)
		check_drain(t)
	}
	for i in 0 ..< 2 {
		reset_counters()
		decode_trial(t, path, .Prefer_Native, .None, i)
		check_drain(t)
	}
	// A pre-existing registration forces Protocol after startReading. The
	// rejected cell is released and rollback tears down only the new reader.
	reset_counters()
	{
		token, ce := mp.cancel_new(context.allocator)
		if !testing.expect_value(t, ce, mp.Error.None) {return}
		defer mp.cancel_free(token)
		incumbent := mp.Interrupt{}
		if !testing.expect_value(t, mp.register_interrupt(token, incumbent), mp.Error.None) {return}
		defer mp.unregister_interrupt(token, incumbent)
		src := source()
		info, pe := src.probe(src.ctx, path, {rate = {true, 10}}, token)
		if !testing.expect_value(t, pe, mp.Error.None) {return}
		diag: Observed
		stream, oe := open_impl(.Software, path, info, 0, token, &diag)
		testing.expect(t, oe == .Open && stream.ctx == nil, "registration protocol rolls back started reader")
		testing.expect(t, intrinsics.atomic_load(&diag.starts) == 1 && intrinsics.atomic_load(&diag.closes) == 1, "rollback closes started reader once")
		check_drain(t)
	}
}
