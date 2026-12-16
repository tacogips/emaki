#+test
package stream_composer

import "core:testing"
import document "../document"
import stream "../stream"

// A failed or empty submission must not consume an ID or alter prior history.
@(test)
test_submit_preserves_history_across_empty_and_invalid_input :: proc(t: ^testing.T) {
 s: stream.Stream
 stream.stream_init(&s)
 defer stream.stream_destroy(&s)
 id, ok, err := submit_to_stream(&s, "first")
 testing.expect(t, id == 0 && ok && err == .None)
 _, ok, err = submit_to_stream(&s, "")
 testing.expect(t, !ok && err == .None)
 _, ok, err = submit_to_stream(&s, "\xff")
 testing.expect(t, !ok && err == .Invalid_Utf8)
 entry, found := stream.stream_entry_by_id(&s, 0)
 testing.expect(t, found && entry.content == "first" && stream.stream_count(&s) == 1 && stream.stream_next_id(&s) == 1)
 testing.expect(t, stream.stream_composer(&s) == "" && stream.stream_selection(&s) == document.selection_cursor(0))
 id, ok, err = submit_to_stream(&s, " \n猫")
 entry, found = stream.stream_entry_by_id(&s, id)
 testing.expect(t, ok && err == .None && id == 1 && found && entry.content == " \n猫" && stream.stream_count(&s) == 2)
}
