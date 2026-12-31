#+test
package document

import "core:testing"

@(test)
plain_history_accepts_edit_entries :: proc(t: ^testing.T) {
	h, projection: History
	history_init(&h)
	defer history_destroy(&h)
	defer history_destroy(&projection)
	entry: History_Entry
	defer entry_destroy(&entry)
	if !testing.expect_value(t, edit_entry_init(&entry, 2, "z", "😀", {3, 2}, {6, 6}), Error.None) do return
	if !testing.expect_value(t, history_push(&h, &entry), Error.None) do return
	if !testing.expect_value(t, history_clone_projection(&projection, &h), Error.None) do return
	found, err := history_undo(&h, &entry)
	if !testing.expect(t, found && err == .None) do return
	e := edit_entry_view(&entry)
	testing.expect(t, e.from == 2 && e.removed == "z" && e.inserted == "😀" && e.bytes == 133)
	expect, ok := edit_history_undo_at(&projection, 0)
	testing.expect(t, ok && expect.from == e.from && expect.inserted == e.inserted)
	testing.expect(t, projection.done[0].edits != entry.edits)
}
