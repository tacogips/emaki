#+build darwin
package main

// External consumer of the public file_editor API. It imports only exported procedures
// through the emaki collection and drives a session with synthetic host callbacks over a
// private real temporary directory. It opens no dialog and needs no desktop session.
//
//   odin run examples/file_editor -collection:emaki=odin -vet
//
// Walk-through: open a file named on the command line, edit Japanese text, veto a dirty
// close, save, close and reopen the exact bytes in a fresh session. A tracking allocator
// proves the run leaves nothing behind. A real native app must supply its own dialogs,
// event serialization, IME, rendering, title delivery and a vetoable window close hook.

import "core:c"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "emaki:editor"
import fe "emaki:file_editor"

foreign import libc "system:System"

@(default_calling_convention = "c")
foreign libc {
	mkdtemp :: proc(template: [^]u8) -> cstring ---
	getenv :: proc(name: cstring) -> cstring ---
	open :: proc(path: cstring, flags: c.int, #c_vararg args: ..any) -> c.int ---
	close :: proc(fd: c.int) -> c.int ---
	read :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	write :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	unlink :: proc(path: cstring) -> c.int ---
	rmdir :: proc(path: cstring) -> c.int ---
	realpath :: proc(path: cstring, out: [^]u8) -> cstring ---
}

failures := 0

check :: proc(ok: bool, what: string, loc := #caller_location) {
	if !ok {
		failures += 1
		fmt.eprintfln("example: FAILED %s (line %d)", what, loc.line)
	}
}

Host_State :: struct {
	discard: fe.Choice,
	asked:   int,
}

host_discard :: proc(user: rawptr) -> fe.Choice {
	h := (^Host_State)(user)
	h.asked += 1
	return h.discard
}

host_save_path :: proc(user: rawptr, suggested: string) -> fe.Pick {
	return fe.Pick{status = .Cancelled}
}

cstr :: proc(buf: []u8, s: string) -> cstring {
	copy(buf, s)
	buf[len(s)] = 0
	return cstring(raw_data(buf))
}

slurp :: proc(path: string) -> string {
	buf: [1100]u8
	fd := open(cstr(buf[:], path), 0)
	if fd < 0 {
		return "<unreadable>"
	}
	defer close(fd)
	out: [dynamic]u8
	defer delete(out)
	chunk: [512]u8
	for {
		n := read(fd, &chunk[0], len(chunk))
		if n <= 0 {
			break
		}
		append(&out, ..chunk[:int(n)])
	}
	return strings.clone(string(out[:]), context.temp_allocator)
}

run :: proc() {
	tmp := string(getenv("TMPDIR")) if getenv("TMPDIR") != nil else "/tmp"
	tmpl: [1100]u8
	copy(tmpl[:], strings.concatenate({strings.trim_right(tmp, "/"), "/fe-example.XXXXXX"}, context.temp_allocator))
	if mkdtemp(raw_data(tmpl[:])) == nil {
		check(false, "private directory")
		return
	}
	resolved: [1100]u8
	if realpath(cstring(raw_data(tmpl[:])), raw_data(resolved[:])) == nil {
		check(false, "realpath")
		return
	}
	root := strings.clone(string(cstring(raw_data(resolved[:]))), context.temp_allocator)
	file := strings.concatenate({root, "/note.txt"}, context.temp_allocator)
	buf: [1100]u8
	fd := open(cstr(buf[:], file), 0x0001 | 0x0200, c.int(0o644)) // write only, create
	seed := "日本語 ✓ 🎉\n"
	write(fd, raw_data(seed), c.size_t(len(seed)))
	close(fd)
	defer {
		unlink(cstr(buf[:], file))
		rmdir(cstr(buf[:], root))
	}

	state := Host_State {
		discard = .Decline,
	}
	host := fe.Host {
		user           = &state,
		confirm_discard = host_discard,
		pick_save_path = host_save_path,
	}
	s: fe.Session
	cfg := fe.Config {
		root = root,
		cwd  = root,
		argv = {"example", "note.txt"},
		host = host,
	}
	check(fe.session_init(&s, cfg) == .None, "session_init")
	check(fe.session_startup_error(&s) == .None, "startup open")
	e := fe.session_engine(&s)
	check(editor.engine_text(e) == seed, "opened text is the exact file")
	check(!fe.session_dirty(&s), "opening is clean")
	check(fe.session_title(&s) == "note.txt — emaki", "title")

	// Edit: replace the second scalar and keep typing.
	editor.engine_set_selection(e, {3, 6})
	applied, err := editor.engine_insert_text(e, "X")
	check(applied && err == .None, "edit applied")
	fe.session_sync(&s)
	check(fe.session_dirty(&s), "edit is dirty")

	// A dirty close needs consent. Decline, then save, then close without asking.
	out := fe.dispatch(&s, fe.Cmd_Close{})
	check(out.kind == .Vetoed && out.close == .Denied, "dirty close vetoed")
	check(state.asked == 1, "the guard asked once")
	out = fe.dispatch(&s, fe.Cmd_Save{})
	check(out.kind == .Done && out.status == "Saved", "save")
	check(slurp(file) == "日X語 ✓ 🎉\n", "saved bytes")
	out = fe.dispatch(&s, fe.Cmd_Close{})
	check(out.kind == .Done && out.close == .Approved, "clean close approved")
	check(state.asked == 1, "a clean close never asks")
	check(fe.session_destroy(&s) == .None, "destroy")
	check(fe.session_destroy(&s) == .None, "destroy twice")

	// A fresh session reads the saved bytes back.
	s2: fe.Session
	check(fe.session_init(&s2, cfg) == .None, "second session")
	check(editor.engine_text(fe.session_engine(&s2)) == "日X語 ✓ 🎉\n", "reopened bytes")
	check(fe.session_destroy(&s2) == .None, "destroy second")
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	run()
	free_all(context.temp_allocator)
	leaks := len(track.allocation_map)
	bad := len(track.bad_free_array)
	mem.tracking_allocator_destroy(&track)
	if failures == 0 && leaks == 0 && bad == 0 {
		fmt.println("example: ok")
	}
	fmt.printfln("example: leaks=%d bad_frees=%d", leaks, bad)
	if failures != 0 || leaks != 0 || bad != 0 {
		os.exit(1)
	}
}
