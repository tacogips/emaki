#+build darwin
package emaki_window_commands

import "core:mem"
import win "../diagram_window"

// Runs one request line through production dispatch on `h` and returns the response line
// (without a terminator). The reply and its decoded value are destroyed before returning; the
// returned text is owned by `allocator` unless `owned` is false (the static fallback).
// Blank and malformed lines are ordinary decode errors and never stop a stream.
process_line :: proc(h: ^win.Host, line: []u8, allocator: mem.Allocator) -> (resp: string, owned: bool) {
	rep: Reply
	defer reply_destroy(&rep)
	execute(h, string(line), &rep, allocator, allocator)
	return reply_line(&rep, allocator, allocator)
}

// The host can take no further command: a latched failure or a closing lifecycle.
host_fatal :: proc(h: ^win.Host) -> bool {
	return h.failed || h.lc.failed || h.lc.phase != .Live
}
