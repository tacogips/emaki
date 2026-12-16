#+build darwin
#+test
package avfoundation

import "core:testing"

@(test)
test_publication_bounds :: proc(t: ^testing.T) {
	reset_counters()
	defer reset_counters()
	_, before := event_at(0)
	testing.expect(t, !before)
	when COUNTERS {
		first, ok := reserve_id()
		testing.expect(t, ok && first != 0)
		for i in 0 ..< u64(N)+1 {
			record({stream_id = first, sample = uintptr(i+1)}, .SampleIn)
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
