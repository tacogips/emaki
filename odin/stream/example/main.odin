package main

// Public-API walk-through to compare with the Rust unit test in
// emaki-gpui/src/kit/stream_composer.rs (submit_and_stream_use_distinct_ids):
//
//   submit "hi"  -> id 0, start -> id 1, append "a", finish, append "b" (late,
//   ignored), append to 99 (unknown, ignored).
//
// Only exported procedures are used. Expected output:
//
//   (0, User, "hi", false)
//   (1, Assistant, "a", false)
//   next_id=2 composer=""
//
// Run: odin run odin/stream/example -out:"$(raven home --create)/stream-example"

import "core:fmt"
import "core:os"
import stream ".."

role_name :: proc(r: stream.Role) -> string {
	switch r {
	case .System:
		return "System"
	case .User:
		return "User"
	case .Assistant:
		return "Assistant"
	}
	return "?"
}

main :: proc() {
	if !run() {
		os.exit(1)
	}
}

run :: proc() -> bool {
	s: stream.Stream
	stream.stream_init(&s)
	defer stream.stream_destroy(&s)

	// The consumer's submit: replace the draft with the text, then submit.
	id0, ok, err := stream.stream_submit_text(&s, "hi")
	if err != .None || !ok || id0 != 0 {
		fmt.eprintln("submit failed:", err)
		return false
	}
	id1, serr := stream.stream_start_stream(&s)
	if serr != .None || id1 != 1 {
		fmt.eprintln("start failed:", serr)
		return false
	}

	// The late chunk and the unknown id are ignored, not errors.
	steps := [?]struct {
		id:     u64,
		chunk:  string,
		finish: bool,
	}{{1, "a", false}, {1, "", true}, {1, "b", false}, {99, "ignored", false}}
	for step in steps {
		if step.finish {
			stream.stream_finish_by_id(&s, step.id)
			continue
		}
		_, aerr := stream.stream_append_by_id(&s, step.id, step.chunk)
		if aerr != .None {
			fmt.eprintln("append failed:", aerr)
			return false
		}
	}

	for i in 0 ..< stream.stream_count(&s) {
		view, _ := stream.stream_entry_at(&s, i)
		fmt.printfln("(%d, %s, %q, %v)", view.id, role_name(view.role), view.content, view.streaming)
	}
	fmt.printfln("next_id=%d composer=%q", stream.stream_next_id(&s), stream.stream_composer(&s))
	return true
}
