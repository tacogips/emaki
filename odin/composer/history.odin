// Package composer builds composite editor and stream transitions.
package composer

import document "../document"
import stream "../stream"

// submit_history transfers a draft into history. The stream composer is private
// scratch: even when entry allocation fails it must be empty at the boundary.
@(private)
submit_history :: proc(history: ^stream.Stream, text: string) -> (id: u64, ok: bool, err: stream.Error) {
	id, ok, err = stream.stream_submit_text(history, text)
	if !ok || err != .None {
		scratch := stream.stream_composer(history)
		if len(scratch) > 0 {
			applied, clear_err := stream.stream_edit_composer(history, document.Edit{0, uint(len(scratch)), ""}, document.selection_cursor(0))
			assert(applied && clear_err == .None)
		}
	}
	return
}

// Entry content borrows controller storage and expires on mutation or destroy.
History_Entry :: stream.Entry_View
History_Snapshot :: struct {
 history: stream.Stream,
}

controller_history_count :: proc(c: ^Controller) -> uint {
 assert(c.ready)
 return stream.stream_count(&c.history)
}
controller_history_entry_at :: proc(c: ^Controller, index: uint) -> (History_Entry, bool) {
 assert(c.ready)
 return stream.stream_entry_at(&c.history, index)
}
controller_history_entry_by_id :: proc(c: ^Controller, id: u64) -> (History_Entry, bool) {
 assert(c.ready)
 return stream.stream_entry_by_id(&c.history, id)
}

// Snapshot owns a deep copy; destroy it before reusing its storage. Its allocator
// must outlive it. Entry content remains borrowed until snapshot destruction.
controller_snapshot :: proc(c: ^Controller, dst: ^History_Snapshot, allocator := context.allocator) -> stream.Error {
 assert(c.ready)
 return stream.stream_snapshot(&dst.history, &c.history, allocator)
}
history_snapshot_destroy :: proc(snapshot: ^History_Snapshot) {
 stream.stream_destroy(&snapshot.history)
}
history_snapshot_count :: proc(snapshot: ^History_Snapshot) -> uint {
 return stream.stream_count(&snapshot.history)
}
history_snapshot_entry_at :: proc(snapshot: ^History_Snapshot, index: uint) -> (History_Entry, bool) {
 return stream.stream_entry_at(&snapshot.history, index)
}
history_snapshot_entry_by_id :: proc(snapshot: ^History_Snapshot, id: u64) -> (History_Entry, bool) {
 return stream.stream_entry_by_id(&snapshot.history, id)
}
controller_start_stream :: proc(c: ^Controller) -> (u64, stream.Error) {
 assert(c.ready)
 return stream.stream_start_stream(&c.history)
}
controller_append_by_id :: proc(c: ^Controller, id: u64, chunk: string) -> (bool, stream.Error) {
 assert(c.ready)
 return stream.stream_append_by_id(&c.history, id, chunk)
}
controller_finish_by_id :: proc(c: ^Controller, id: u64) -> bool {
 assert(c.ready)
 return stream.stream_finish_by_id(&c.history, id)
}
