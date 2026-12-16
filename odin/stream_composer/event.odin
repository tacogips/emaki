package stream_composer

import "base:runtime"

// Event text passed to a sink is borrowed for the duration of the callback.
// clone_event provides independent storage that survives the composer.
Event :: struct {
	id:   u64,
	text: string,
}

Error :: enum u8 {
	None, Busy, Closed, Invalid, Unsupported, Overflow, Allocation, Native,
	Layout, Paint, Clipboard,
}

clone_event :: proc(e: Event, allocator: runtime.Allocator) -> (Event, Error) {
	if len(e.text) == 0 {
		return Event{id = e.id}, .None
	}
	bytes, err := make([]u8, len(e.text), allocator)
	if err != nil {
		return {}, .Allocation
	}
	copy(bytes, transmute([]u8)e.text)
	return Event{id = e.id, text = string(bytes)}, .None
}

// Only pass a successfully cloned event and the same allocator to this call.
// Clearing the value makes repeated destruction of that value harmless.
destroy_event :: proc(e: ^Event, allocator: runtime.Allocator) {
	if e == nil { return }
	if len(e.text) != 0 {
		delete(transmute([]u8)e.text, allocator)
	}
	e^ = {}
}
