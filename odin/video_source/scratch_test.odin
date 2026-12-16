#+build darwin
#+test
package video_source

import "core:testing"
import "core:sync"
import "core:thread"
import mp "../media_playback"

Creation :: enum { Inline_Failure, Failure, Nil_Success, Owned_Failure }
creation: Creation

fake_create :: proc "c" (
	a: rawptr, w, h: uint, format: u32, base: rawptr, pitch: uint,
	release, refcon, attrs: rawptr, out: ^rawptr,
) -> i32 {
	switch creation {
	case .Inline_Failure: release_bytes(refcon, base)
	case .Failure:
	case .Nil_Success: return 0
	case .Owned_Failure:
		_ = CVPixelBufferCreateWithBytes(a, w, h, format, base, pitch, release, refcon, attrs, out)
	}
	return -1
}

release_on_worker :: proc(buf: rawptr) {
	CFRelease(buf)
}

@(test)
test_creator_and_callback_ownership :: proc(t: ^testing.T) {
	sync.mutex_lock(&counter_test_lock)
	defer sync.mutex_unlock(&counter_test_lock)
	reset_counters()
	data := [4]u8{13, 33, 61, 255}
	// A packed RGBA frame may omit its optional size_bytes field.
	f := mp.Frame{w = 1, h = 1, stride = 4, bytes = data[:], release = release_on_worker}
	testing.expect_value(t, mp.validate_payload(f, 1, 1), .None)
	for mode in Creation {
		creation = mode
		buf, st := stage(f, fake_create)
		testing.expect(t, st == .Mapping && buf == nil)
		when COUNTERS {
			c := counters()
			testing.expect(t, c.scratch_frees == u64(mode)+1 && c.controls_freed == c.controls_made)
			testing.expect(t, c.scratch_live == 0 && c.scratch_live_bytes == 0)
		}
	}
	buf, st := stage(f)
	testing.expect(t, st == .Ok && buf != nil)
	if buf == nil {return}
	when COUNTERS {
		testing.expect_value(t, counters().scratch_live_bytes, u64(4))
	}
	worker := thread.create_and_start_with_data(buf, release_on_worker)
	thread.join(worker)
	thread.destroy(worker)
	c := counters()
	when COUNTERS {
		testing.expect(t, c.scratch_live_bytes == 0 && c.scratch_peak_bytes == 4)
		testing.expect(t, c.controls_made == 5 && c.controls_freed == 5)
		testing.expect(t, c.scratch_allocs == 5 && c.scratch_frees == 5)
	} else {
		testing.expect_value(t, c, Counters{})
		_, present := event_at(0)
		testing.expect(t, !present)
	}
}
