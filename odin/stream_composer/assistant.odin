package stream_composer

import "core:unicode/utf8"
import stream "../stream"
import decisions "./decisions"

// These gates are used before staging projection changes. Invalid UTF-8 is
// rejected even when the target is stale, matching stream_append_by_id.
@(private)
assistant_append_target :: proc(s: ^stream.Stream, id: u64, chunk: string) -> (bool, stream.Error) {
	if !utf8.valid_string(chunk) {
		return false, .Invalid_Utf8
	}
	entry, found := stream.stream_entry_by_id(s, id)
	return decisions.live(found, entry.role == .Assistant, entry.streaming), .None
}

@(private)
assistant_finish_target :: proc(s: ^stream.Stream, id: u64) -> bool {
	entry, found := stream.stream_entry_by_id(s, id)
	return decisions.live(found, entry.role == .Assistant, entry.streaming)
}
