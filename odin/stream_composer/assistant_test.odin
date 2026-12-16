#+test
package stream_composer

import "core:testing"
import stream "../stream"

@(test)
test_assistant_target_gates :: proc(t: ^testing.T) {
	s: stream.Stream
	stream.stream_init(&s)
	defer stream.stream_destroy(&s)
	user, ok, err := submit_to_stream(&s, "hello")
	testing.expect(t, ok && err == .None)
	a, aerr := stream.stream_start_stream(&s)
	b, berr := stream.stream_start_stream(&s)
	testing.expect(t, aerr == .None && berr == .None)
	targets := [2]u64{user, max(u64)}
	for id in targets {
		live, e := assistant_append_target(&s, id, "猫")
		testing.expect(t, !live && e == .None && !assistant_finish_target(&s, id))
		live, e = assistant_append_target(&s, id, "\xff")
		testing.expect(t, !live && e == .Invalid_Utf8)
	}
	live, e := assistant_append_target(&s, a, "")
	testing.expect(t, live && e == .None && assistant_finish_target(&s, a))
	testing.expect(t, stream.stream_finish_by_id(&s, a))
	live, e = assistant_append_target(&s, a, "later")
	testing.expect(t, !live && e == .None && !assistant_finish_target(&s, a))
	testing.expect(t, assistant_finish_target(&s, b))
	testing.expect(t, stream.stream_count(&s) == 3 && stream.stream_next_id(&s) == 3)
}
