#+build darwin
package main

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import "../../../vendor/gekko/ime"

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

PASTEBOARD_TYPE :: "public.utf8-plain-text"

ns_string :: proc(s: string) -> ^NS.String {
	return NS.String.alloc()->initWithBytes(raw_data(s), NS.UInteger(len(s)), NS.UTF8StringEncoding)
}

ns_release :: proc(o: rawptr) {
	if o != nil {
		(^NS.Object)(o)->release()
	}
}

system_clipboard :: proc() -> Clipboard {
	return Clipboard{ctx = nil, write = sys_write, read = sys_read, release = sys_release}
}

@(private = "file")
sys_write :: proc(ctx: rawptr, s: string) -> bool {
	NS.scoped_autoreleasepool()
	pb := (^NS.Object)(AK.Pasteboard.generalPasteboard())
	if pb == nil {
		return false
	}
	str := ns_string(s)
	typ := ns_string(PASTEBOARD_TYPE)
	defer {
		ns_release(str)
		ns_release(typ)
	}
	if str == nil || typ == nil {
		return false
	}
	intrinsics.objc_send(NS.Integer, pb, "clearContents")
	return intrinsics.objc_send(bool, pb, "setString:forType:", str, typ)
}

@(private = "file")
sys_read :: proc(ctx: rawptr, allocator: runtime.Allocator) -> (string, bool) {
	NS.scoped_autoreleasepool()
	pb := (^NS.Object)(AK.Pasteboard.generalPasteboard())
	if pb == nil {
		return "", false
	}
	typ := ns_string(PASTEBOARD_TYPE)
	defer ns_release(typ)
	if typ == nil {
		return "", false
	}
	obj := intrinsics.objc_send(^NS.Object, pb, "stringForType:", typ)
	if obj == nil {
		return "", false
	}
	out, err := ime.ns_to_utf8(rawptr(obj), allocator)
	if err != .None {
		return "", false
	}
	return string(out), true
}

@(private = "file")
sys_release :: proc(ctx: rawptr, data: string, allocator: runtime.Allocator) {
	delete(data, allocator)
}
