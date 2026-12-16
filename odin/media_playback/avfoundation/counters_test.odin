#+build darwin
#+test
package avfoundation

import "core:testing"
import "core:sync"

// Protect the shared instrumentation even when a caller uses the parallel test runner.
@(private)
counter_test_lock: sync.Mutex

@(test)
test_publication_bounds :: proc(t: ^testing.T) {
	sync.mutex_lock(&counter_test_lock)
	defer sync.mutex_unlock(&counter_test_lock)
	reset_counters()
	defer reset_counters()
	_, before := event_at(0)
	testing.expect(t, !before)
	when COUNTERS {
		first, ok := reserve_id()
		testing.expect(t, ok && first != 0)
		for i in 0 ..< u64(N)+1 {
			record({stream_id = first, sample = uintptr(i+1)}, .Evidence)
		}
		c := counters()
		testing.expect(t, c.event_count == N+1 && c.event_overflow == 1)
		head, published_head := event_at(0)
		last, published_last := event_at(N-1)
		_, beyond := event_at(N)
		testing.expect(t, published_head && published_last && !beyond)
		testing.expect(t, head.sample == 1 && last.sample == N)
		reset_counters()
		_, stale := event_at(0)
		next, more := reserve_id()
		testing.expect(t, !stale && more && next > first)
	} else {
		record({stream_id = 1}, .SampleIn)
		testing.expect(t, counters() == Counters{})
	}
}

@(test)
test_image_ownership :: proc(t: ^testing.T) {
	sync.mutex_lock(&counter_test_lock)
	defer sync.mutex_unlock(&counter_test_lock)
	when COUNTERS {
		reset_counters()
		defer reset_counters()
		e := Event{image = 42, data_size = 512}
		record(e, .SampleIn)
		record(e, .Retain)
		record(e, .Retain)
		record(e, .SampleOut)
		record(e, .Release)
		testing.expect_value(t, counters().cv_live_bytes, u64(512))
		record(e, .SampleOut)
		e.data_size = 64
		record(e, .Release)
		testing.expect_value(t, counters().storage_errors, u64(2))
		testing.expect_value(t, counters().cv_live_bytes, u64(512))
		e.data_size = 512
		record(e, .Release)
		e.data_size = 64
		record(e, .SampleIn)
		testing.expect_value(t, counters().cv_live_bytes, u64(64))
		record(e, .SampleOut)
		testing.expect_value(t, counters().cv_live_bytes, u64(0))
		testing.expect_value(t, counters().cv_peak_bytes, u64(512))
		for i in 0 ..< len(images.entries) {
			record({image = uintptr(i+1), data_size = 4}, .SampleIn)
		}
		record({image = 999, data_size = 4}, .SampleIn)
		testing.expect_value(t, counters().storage_errors, u64(3))
		for i in 0 ..< len(images.entries) {
			record({image = uintptr(i+1), data_size = 4}, .SampleOut)
		}
		testing.expect_value(t, counters().cv_live_bytes, u64(0))
		testing.expect_value(t, images.used, 0)
		record({image = 1, data_size = max(u64)}, .SampleIn)
		record({image = 2, data_size = 1}, .SampleIn)
		testing.expect_value(t, counters().storage_errors, u64(4))
		testing.expect_value(t, images.used, 1)
		record({image = 1, data_size = max(u64)}, .SampleOut)
		testing.expect_value(t, counters().cv_live_bytes, u64(0))
		testing.expect_value(t, images.used, 0)
	}
}
