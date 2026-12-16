#+test
package stream_composer

import "core:testing"
import stream "../stream"

// Rejected staged edits must leave the published history and next ID intact.
@(test)
history_rejected_edits_preserve_published_state :: proc(t: ^testing.T) {
	h: History
	history_init(&h, context.allocator)
	defer history_destroy(&h)
	check_change(t, &h, {kind = .Start})
	check_change(t, &h, {kind = .Append, index = 0, chunk = "猫\nfirst"})
	before_count, before_total, before_bytes := h.count, h.total, h.bytes
	before_id := stream.stream_next_id(&h.store)
	for change in ([4]History_Update{
		{kind = .Append, index = 0, chunk = "\xff"},
		{kind = .Append, index = 1, chunk = "missing"},
		{kind = .Submit, chunk = ""},
		{kind = .Finish, index = 0, chunk = "unexpected"},
	}) {
		u := change
		testing.expect_value(t, history_stage(&h, &u), Error.Invalid)
		testing.expect(t, h.count == before_count && h.total == before_total && h.bytes == before_bytes)
		testing.expect_value(t, stream.stream_next_id(&h.store), before_id)
		check_history(t, &h)
	}
	check_change(t, &h, {kind = .Append, index = 0, chunk = "\nretry"})
}
