#+test
package stream_composer

import "core:testing"
import stream "../stream"

// Compare the gate with the stream owner's actual append result over live,
// finished, user and unknown IDs, including invalid UTF-8 and embedded NUL.
@(test)
test_append_gate_agrees_with_stream_owner :: proc(t: ^testing.T) {
	s: stream.Stream
	stream.stream_init(&s)
	defer stream.stream_destroy(&s)
	user, ok, err := submit_to_stream(&s, "user")
	testing.expect(t, ok && err == .None)
	live, e1 := stream.stream_start_stream(&s)
	finished, e2 := stream.stream_start_stream(&s)
	testing.expect(t, e1 == .None && e2 == .None)
	testing.expect(t, stream.stream_finish_by_id(&s, finished))
	ids := [4]u64{user, live, finished, max(u64)}
	chunks := [4]string{"", "猫", "a\x00b", "\xff"}
	for id in ids {
		for chunk in chunks {
			gate, gate_err := assistant_append_target(&s, id, chunk)
			applied, append_err := stream.stream_append_by_id(&s, id, chunk)
			testing.expect(t, gate == applied && gate_err == append_err)
		}
	}
}
