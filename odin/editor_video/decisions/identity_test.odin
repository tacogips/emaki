#+test
package editor_video_decisions

import "core:testing"

@(test)
identity_exhaustion_and_authority :: proc(t: ^testing.T) {
	counter := Identity_Counter{last = max(u64)-1}
	id, ok := issue_identity(&counter)
	testing.expect(t, ok && id == max(u64))
	id, ok = issue_identity(&counter)
	testing.expect(t, !ok && id == 0 && counter.exhausted && counter.last == max(u64))
	id, ok = issue_identity(&counter)
	testing.expect(t, !ok && id == 0 && counter.last == max(u64))
	testing.expect(t, current_identity(1, 2, .Live, 1, 2))
	testing.expect(t, current_identity(1, 2, .Failed, 1, 2))
	testing.expect(t, !current_identity(1, 2, .Draining, 1, 2))
	testing.expect(t, !current_identity(1, 2, .Live, 1, 3))
	testing.expect(t, !current_identity(1, 2, .Live, 3, 2))
	testing.expect(t, !current_identity(0, 2, .Live, 0, 2))
}
