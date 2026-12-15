#+build darwin
package main

import "base:runtime"
import "core:strings"
import pb "../../../vendor/gekko/pasteboard"

// Clipboard is the injectable pasteboard. Tests and smoke use Mem_Clipboard only; the
// interactive application alone wires the system pasteboard. Operations are synchronous
// and run on the main thread. `read` returns an owned copy that the caller frees with
// `release`; a callback may run arbitrary host code, so callers recheck the selection
// and revision afterwards.
Clipboard :: struct {
	ctx:     rawptr,
	write:   proc(ctx: rawptr, s: string) -> bool,
	read:    proc(ctx: rawptr, allocator: runtime.Allocator) -> (data: string, ok: bool),
	release: proc(ctx: rawptr, data: string, allocator: runtime.Allocator),
}

// A memory pasteboard with failure injection and an optional reentrant callback that
// runs between the operation and its return (to model a clipboard callback that
// mutates the document).
Mem_Clipboard :: struct {
	data:        string, // owned by `allocator`
	allocator:   runtime.Allocator,
	writes:      int,
	reads:       int,
	releases:    int,
	fail_write:  bool,
	fail_read:   bool,
	on_op:       proc(user: rawptr),
	on_op_user:  rawptr,
}

mem_clipboard :: proc(m: ^Mem_Clipboard) -> Clipboard {
	return Clipboard{ctx = m, write = mem_write, read = mem_read, release = mem_release}
}

mem_clipboard_destroy :: proc(m: ^Mem_Clipboard) {
	delete(m.data, m.allocator)
	m.data = ""
}

@(private = "file")
mem_write :: proc(ctx: rawptr, s: string) -> bool {
	m := (^Mem_Clipboard)(ctx)
	m.writes += 1
	if m.on_op != nil {
		m.on_op(m.on_op_user)
	}
	if m.fail_write {
		return false
	}
	c, err := strings.clone(s, m.allocator)
	if err != nil {
		return false
	}
	delete(m.data, m.allocator)
	m.data = c
	return true
}

@(private = "file")
mem_read :: proc(ctx: rawptr, allocator: runtime.Allocator) -> (string, bool) {
	m := (^Mem_Clipboard)(ctx)
	m.reads += 1
	if m.on_op != nil {
		m.on_op(m.on_op_user)
	}
	if m.fail_read || len(m.data) == 0 {
		return "", false
	}
	c, err := strings.clone(m.data, allocator)
	if err != nil {
		return "", false
	}
	return c, true
}

@(private = "file")
mem_release :: proc(ctx: rawptr, data: string, allocator: runtime.Allocator) {
	m := (^Mem_Clipboard)(ctx)
	m.releases += 1
	delete(data, allocator)
}

// ---------------------------------------------------------------------------
// System pasteboard (interactive application only)

system_clipboard :: proc() -> Clipboard {
	return Clipboard{ctx = nil, write = sys_write, read = sys_read, release = sys_release}
}

@(private = "file")
sys_write :: proc(ctx: rawptr, s: string) -> bool {
	return pb.write_text(s) == .None
}

@(private = "file")
sys_read :: proc(ctx: rawptr, allocator: runtime.Allocator) -> (string, bool) {
	data, present, err := pb.read_text(allocator)
	return string(data), present && err == .None
}

@(private = "file")
sys_release :: proc(ctx: rawptr, data: string, allocator: runtime.Allocator) {
	delete(data, allocator)
}
