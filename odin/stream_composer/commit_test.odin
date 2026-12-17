#+test
package stream_composer

import "base:runtime"
import "core:testing"
import document "../document"
import stream "../stream"

Fail_Allocator :: struct {
 backing: runtime.Allocator,
 calls, fail_at: int,
}

fail_alloc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
 f := cast(^Fail_Allocator)data
 #partial switch mode {
 case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
  n := f.calls
  f.calls += 1
  if n >= f.fail_at { return nil, .Out_Of_Memory }
 }
 return f.backing.procedure(f.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
test_submit_restores_internal_draft_under_persistent_allocation_failure :: proc(t: ^testing.T) {
 for fail_at in 0..<3 {
  f := Fail_Allocator{backing = context.allocator, fail_at = fail_at}
  s: stream.Stream
  stream.stream_init(&s, runtime.Allocator{procedure = fail_alloc, data = &f})
  id, ok, err := submit_to_stream(&s, "猫\x00x")
  testing.expect(t, id == 0 && !ok && err == .Out_Of_Memory)
  testing.expect(t, stream.stream_count(&s) == 0 && stream.stream_next_id(&s) == 0)
  testing.expect(t, stream.stream_composer(&s) == "" && stream.stream_selection(&s) == document.selection_cursor(0))
  testing.expect(t, stream.stream_is_well_formed(&s))
  f.fail_at = max(int)
  id, ok, err = submit_to_stream(&s, "猫\x00x")
  entry, found := stream.stream_entry_by_id(&s, id)
  testing.expect(t, ok && err == .None && id == 0 && found && entry.content == "猫\x00x" && entry.role == .User && !entry.streaming)
  stream.stream_destroy(&s)
 }
}

// A failed submit must preserve existing entries even when the submitted bytes
// borrow an entry owned by the same stream. Reacquire the borrow after retry:
// successful submission may grow the entry table.
@(test)
test_submit_borrowed_history_survives_failure_and_retry :: proc(t: ^testing.T) {
 for offset in 0..<3 {
  f := Fail_Allocator{backing = context.allocator, fail_at = max(int)}
  s: stream.Stream
  stream.stream_init(&s, runtime.Allocator{procedure = fail_alloc, data = &f})
  id, ok, err := submit_to_stream(&s, "先\x00tail")
  testing.expect(t, id == 0 && ok && err == .None)
  before, found := stream.stream_entry_by_id(&s, 0)
  testing.expect(t, found)
  f.fail_at = f.calls + offset
  id, ok, err = submit_to_stream(&s, before.content)
  if err == .Out_Of_Memory {
   testing.expect(t, !ok && stream.stream_count(&s) == 1 && stream.stream_next_id(&s) == 1)
   testing.expect(t, stream.stream_composer(&s) == "" && stream.stream_selection(&s) == document.selection_cursor(0))
   before, found = stream.stream_entry_by_id(&s, 0)
   testing.expect(t, found && before.content == "先\x00tail")
   f.fail_at = max(int)
   id, ok, err = submit_to_stream(&s, before.content)
  }
  testing.expect(t, ok && err == .None && id == 1)
  first, first_found := stream.stream_entry_by_id(&s, 0)
  second, second_found := stream.stream_entry_by_id(&s, 1)
  testing.expect(t, first_found && second_found && first.content == "先\x00tail" && second.content == "先\x00tail")
  testing.expect(t, stream.stream_count(&s) == 2 && stream.stream_is_well_formed(&s))
  stream.stream_destroy(&s)
 }
}

// The second commit can fail after the private draft has been written.
@(test)
test_second_commit_failure_clears_private_draft :: proc(t: ^testing.T) {
 f := Fail_Allocator{backing = context.allocator, fail_at = 1}
 s: stream.Stream
 stream.stream_init(&s, runtime.Allocator{procedure = fail_alloc, data = &f})
 defer stream.stream_destroy(&s)
 _, ok, err := submit_to_stream(&s, "rollback")
 testing.expect(t, !ok && err == .Out_Of_Memory)
 testing.expect(t, stream.stream_composer(&s) == "", "private draft must be cleared")
 testing.expect(t, stream.stream_count(&s) == 0 && stream.stream_next_id(&s) == 0)
}
