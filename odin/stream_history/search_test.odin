#+test
package emaki_stream_history

import "core:testing"
import "../stream"

@(test)
hits_by_hand :: proc(t: ^testing.T) {
	h: stream.Stream
	stream.stream_init(&h)
	defer stream.stream_destroy(&h)
	for value in ([2]string{"abab", "xaba"}) {
		id, err := stream.stream_start_stream(&h)
		if !testing.expect_value(t, err, stream.Error.None) {return}
		ok, aerr := stream.stream_append_by_id(&h, id, value)
		if !testing.expect(t, ok && aerr == .None) {return}
		_ = stream.stream_finish_by_id(&h, id)
	}
	testing.expect_value(t, count_hits(&h, "aba"), 2)
	testing.expect_value(t, count_hits(&h, "a"), 4)
	testing.expect_value(t, count_hits(&h, "b\nx"), 0)
	testing.expect_value(t, count_hits(&h, ""), 0)
	testing.expect_value(t, count_hits(&h, "A"), 0)
	hits: [dynamic][2]int
	defer delete(hits)
	for bounds in ([2][2]int{{0, 2}, {2, 4}}) {
		clear(&hits)
		if !testing.expect(t, hits_in("abab", 0, bounds[0], bounds[1], "aba", &hits)) {return}
		if !testing.expect_value(t, len(hits), 1) {return}
		testing.expect_value(t, hits[0], [2]int{0, 3})
	}
}
