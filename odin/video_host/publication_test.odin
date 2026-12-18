#+build darwin
#+test
package video_host

import "core:testing"

// The composer skips placeholders. Its first receipt may refer to
// the second frozen placement, even with the same decoded frame number.
@(test)
published_receipts_follow_session_and_sequence :: proc(t: ^testing.T) {
	h: Host
	h.frozen_count = 2
	h.frozen[0] = {id = 7, slot = 0}
	h.frozen[1] = {id = 8, slot = 1, incarnation = 3, decoded = true,
	               stamp = {session_id = 91, sequence = 11, slot = 4}}
	h.issued[0] = true
	h.issued_stamp[0] = h.frozen[1].stamp
	copy_published(&h)
	testing.expect_value(t, h.published_count, 1)
	testing.expect_value(t, h.published[0], Published_Place{
		id = 8, slot = 1, incarnation = 3, stamp = h.frozen[1].stamp,
	})
	h.issued_stamp[0].session_id += 1
	copy_published(&h)
	testing.expect_value(t, h.published_count, 0)
	h.issued_stamp[0] = h.frozen[1].stamp
	h.issued_stamp[0].sequence -= 1
	copy_published(&h)
	testing.expect_value(t, h.published_count, 0)
	h.issued_stamp[0] = h.frozen[1].stamp
	h.issued[0] = false
	copy_published(&h)
	testing.expect_value(t, h.published_count, 0)
}
