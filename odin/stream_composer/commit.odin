// The native owner calls this only after staging its editor and projection.
package stream_composer

import stream "../stream"
import document "../document"
import decisions "./decisions"

// submit_to_stream requires an initially empty internal stream composer and a
// zero selection. On failure, including failure after the first stream commit,
// it restores that invariant without allocating. The caller retains the editor
// and all staged resources until the result is known.
@(private)
submit_to_stream :: proc(s: ^stream.Stream, text: string) -> (u64, bool, stream.Error) {
 assert(len(stream.stream_composer(s)) == 0 && stream.stream_selection(s) == document.selection_cursor(0))
 id, ok, err := stream.stream_submit_text(s, text)
 n := len(stream.stream_composer(s))
 switch decisions.settle_submit(err == .None && ok, n != 0) {
 case .Clear:
   applied, clear_err := stream.stream_edit_composer(s, document.Edit{0, uint(n), ""}, document.selection_cursor(0))
   assert(applied && clear_err == .None)
 case .Publish:
  assert(n == 0)
 case .Discard:
 }
 return id, ok, err
}
