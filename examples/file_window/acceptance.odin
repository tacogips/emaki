#+build darwin
package main

// Hidden acceptance run. It drives the same window, menu items, text client methods and
// delegate messages as a human launch, with injected decisions. Nothing is ordered in,
// activated or read from the pasteboard. Disk bytes are read independently with libc.

import "core:c"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import editor "emaki:editor"
import fe "emaki:file_editor"
import fw "emaki:file_window"

foreign import libc "system:System"

@(default_calling_convention = "c")
foreign libc {
	open :: proc(path: cstring, flags: c.int, #c_vararg args: ..any) -> c.int ---
	close :: proc(fd: c.int) -> c.int ---
	read :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	write :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	fcntl :: proc(fd: c.int, cmd: c.int, #c_vararg args: ..any) -> c.int ---
}

F_GETPATH :: c.int(50)
JAPANESE :: "日本語 ✓ 🎉"

// The one owner of everything a window can reach: the windows, the injected decisions and
// the failing allocator's state. The package and AppKit keep these addresses, so they have
// static storage. run_acceptance closes any window a failed check left open.
Harness :: struct {
	window:   fw.File_Window,
	second:   fw.File_Window, // only for the refused second open
	script:   Script,
	failing:  Failing,
	checks:   int,
	failures: int,
}

harness: Harness

expect :: proc(ok: bool, what: string, loc := #caller_location) {
	harness.checks += 1
	if !ok {
		harness.failures += 1
		fmt.eprintfln("acceptance: FAILED %s (line %d)", what, loc.line)
	}
}

// ---------------------------------------------------------------------------
// Injected decisions

Script :: struct {
	log:         [dynamic]string,
	open_path:   string, // empty cancels
	save_path:   string, // empty cancels
	discard:     fe.Choice,
	open_ok:     fe.Choice,
	save_ok:     fe.Choice,
	overwrite:   fe.Choice,
	fail_pick:   bool,
	nested:      bool,
	nested_seen: int,
}

note :: proc(s: ^Script, parts: ..string) {
	append(&s.log, strings.concatenate(parts))
}

// Returns the prompts since the last call, in order.
prompts :: proc(s: ^Script) -> string {
	out := strings.join(s.log[:], ",", context.temp_allocator)
	for entry in s.log {
		delete(entry)
	}
	clear(&s.log)
	return out
}

pick_open :: proc(user: rawptr) -> fe.Pick {
	s := (^Script)(user)
	note(s, "pick_open")
	if s.nested {
		w := &harness.window
		before := w.vetoes
		fw.window_invoke(w, .New)
		fw.window_invoke(w, .Close)
		expect(w.vetoes == before + 2, "nested actions are vetoed")
		expect(fw.window_destroy(w) == .Busy, "destroy inside a callback is refused")
		s.nested_seen += 1
	}
	if s.fail_pick {
		return fe.Pick{status = .Failed}
	}
	if len(s.open_path) == 0 {
		return fe.Pick{status = .Cancelled}
	}
	return fe.Pick{path = s.open_path, status = .Picked}
}

pick_save :: proc(user: rawptr, suggested: string) -> fe.Pick {
	s := (^Script)(user)
	note(s, "pick_save:", suggested)
	if len(s.save_path) == 0 {
		return fe.Pick{status = .Cancelled}
	}
	return fe.Pick{path = s.save_path, status = .Picked}
}

confirm_open :: proc(user: rawptr, path: string) -> fe.Choice {
	s := (^Script)(user)
	note(s, "confirm_open:", path)
	return s.open_ok
}

confirm_save :: proc(user: rawptr, path: string) -> fe.Choice {
	s := (^Script)(user)
	note(s, "confirm_save:", path)
	return s.save_ok
}

confirm_overwrite :: proc(user: rawptr, path: string) -> fe.Choice {
	s := (^Script)(user)
	note(s, "confirm_overwrite:", path)
	return s.overwrite
}

confirm_discard :: proc(user: rawptr) -> fe.Choice {
	s := (^Script)(user)
	note(s, "discard")
	return s.discard
}

choices :: proc() -> fw.Choices {
	return fw.Choices {
		user = &harness.script,
		pick_open = pick_open,
		pick_save = pick_save,
		confirm_open_path = confirm_open,
		confirm_save_path = confirm_save,
		confirm_overwrite = confirm_overwrite,
		confirm_discard = confirm_discard,
	}
}

// ---------------------------------------------------------------------------
// Independent filesystem observation

cpath :: proc(buf: []u8, path: string) -> cstring {
	n := copy(buf[:len(buf) - 1], path)
	buf[n] = 0
	return cstring(raw_data(buf))
}

join :: proc(root, name: string) -> string {
	return strings.concatenate({root, "/", name}, context.temp_allocator)
}

disk :: proc(path: string) -> string {
	buf: [1100]u8
	fd := open(cpath(buf[:], path), 0)
	if fd < 0 {
		return "<unreadable>"
	}
	defer close(fd)
	out := make([dynamic]u8, 0, 256, context.temp_allocator)
	chunk: [512]u8
	for {
		n := read(fd, &chunk[0], len(chunk))
		if n <= 0 {
			break
		}
		append(&out, ..chunk[:int(n)])
	}
	return string(out[:])
}

replace_externally :: proc(path, data: string) -> bool {
	buf: [1100]u8
	fd := open(cpath(buf[:], path), 0x0001 | 0x0400) // write only, truncate
	if fd < 0 {
		return false
	}
	defer close(fd)
	return int(write(fd, raw_data(data), c.size_t(len(data)))) == len(data)
}

// Open descriptors whose path lies inside the private directory.
descriptors_under :: proc(root: string) -> int {
	count := 0
	for fd in 0 ..< 1024 {
		path: [1024]u8
		if fcntl(c.int(fd), F_GETPATH, &path[0]) == 0 {
			if strings.has_prefix(string(cstring(&path[0])), root) {
				count += 1
			}
		}
	}
	return count
}

// ---------------------------------------------------------------------------
// Helpers

open_window :: proc(root: string, argv: []string) -> fw.Open_Error {
	return fw.window_open(&harness.window, fw.Options{root = root, argv = argv, hidden = true, choices = choices()})
}

// Ends a window that a failed check left open, with consent to discard its private fixture.
// A passing run has already destroyed every window, so this adds no check.
close_owned :: proc(w: ^fw.File_Window) {
	if w.phase == .Live {
		harness.failing.left = max(int)
		harness.script.nested = false
		harness.script.discard = .Accept
		fw.window_unmark(w)
		fw.window_invoke(w, .Close)
	}
	if fw.window_destroy(w) != .None {
		expect(false, "owned window closed at exit")
	}
}

invoke :: proc(w: ^fw.File_Window, command: fw.Command) {
	expect(fw.window_invoke(w, command), "menu action delivered")
	fw.window_pump(w, false)
	expect(fw.window_unseen(w), "window stays unseen")
}

live_bytes :: proc(w: ^fw.File_Window) -> string {
	return editor.engine_text(fe.session_engine(&w.session))
}

// Control, engine and title agree.
shows :: proc(w: ^fw.File_Window, text, title: string, loc := #caller_location) {
	expect(fw.window_text(w) == text, "control text", loc)
	expect(live_bytes(w) == text, "engine text", loc)
	expect(fw.window_title(w) == title, "native title", loc)
}

finish :: proc(w: ^fw.File_Window, root: string, loc := #caller_location) {
	expect(w.phase == .Closing && w.stop, "close approved", loc)
	expect(w.close_notifications == 1, "one native close notification", loc)
	expect(fw.window_destroy(w) == .None, "destroy", loc)
	expect(w.releases == 1, "released once", loc)
	expect(fw.window_destroy(w) == .None && w.releases == 1, "repeated destroy is inert", loc)
	expect(fw.window_handles_clear(w), "no native handle owned", loc)
	expect(fw.window_delegate_released(w), "delegate deallocated", loc)
	expect(descriptors_under(root) == 0, "no descriptor left", loc)
}

// ---------------------------------------------------------------------------
// Scenario

journey :: proc(root: string) {
	note_file := join(root, "note.txt")
	other := join(root, "other.txt")
	existing := join(root, "existing.txt")
	sibling := join(root, "sibling.txt")
	created := join(root, "new.txt")

	s := &harness.script
	w := &harness.window
	expect(open_window(root, os.args) == .None, "open hidden window")
	if w.phase != .Live || harness.failures != 0 {
		return
	}
	expect(fw.window_unseen(w) && fw.window_attached(w), "real unseen window with attached text view")
	expect(descriptors_under(root) > 0, "the session holds its root")
	shows(w, "one\n", "note.txt — emaki")
	expect(strings.contains(fw.window_status(w), root), "the restriction is shown")
	keys := [fw.Command]string{.New = "n", .Open = "o", .Save = "s", .Save_As = "S", .Close = "w", .Quit = "q"}
	for key, command in keys {
		expect(fw.window_key_equivalent(w, command) == key, "key equivalent")
	}
	expect(fw.window_open(&harness.second, fw.Options{root = root, hidden = true}) == .Busy, "one window at a time")

	// Committed input reaches the engine and the title.
	fw.window_select_all(w)
	fw.window_insert(w, JAPANESE)
	shows(w, JAPANESE, "note.txt • — emaki")
	expect(w.text_notifications > 0, "text delegate notified")
	// The control counts UTF-16 units and the engine counts UTF-8 bytes.
	cursor := editor.engine_selection(fe.session_engine(&w.session))
	expect(cursor.anchor == uint(len(JAPANESE)) && cursor.head == cursor.anchor, "engine cursor in bytes")
	expect(disk(note_file) == "one\n", "typing writes nothing")

	// Refusals keep everything.
	s.discard = .Decline
	invoke(w, .New)
	expect(prompts(s) == "discard", "dirty New asks first")
	invoke(w, .Open)
	expect(prompts(s) == "discard", "dirty Open asks before the picker")
	s.discard = .Accept
	s.open_path = ""
	invoke(w, .Open)
	expect(prompts(s) == "discard,pick_open", "cancelled Open")
	s.save_path = ""
	invoke(w, .Save_As)
	expect(prompts(s) == "pick_save:note.txt", "cancelled Save As")
	s.discard = .Decline
	invoke(w, .Close)
	expect(prompts(s) == "discard" && w.phase == .Live && w.close_notifications == 0, "dirty close refused")
	invoke(w, .Quit)
	expect(prompts(s) == "discard" && w.phase == .Live && !w.stop, "dirty quit refused")
	shows(w, JAPANESE, "note.txt • — emaki")
	expect(disk(note_file) == "one\n" && fw.window_attached(w), "window stays usable")

	// Save, then an external change.
	invoke(w, .Save)
	expect(prompts(s) == "", "bound save does not ask")
	expect(disk(note_file) == JAPANESE, "literal saved bytes")
	shows(w, JAPANESE, "note.txt — emaki")
	expect(replace_externally(note_file, "external\n"), "external replacement")
	fw.window_insert(w, "!")
	edited := JAPANESE + "!"
	invoke(w, .Save)
	expect(w.last.err == .Changed, "conflict reported")
	expect(strings.contains(fw.window_status(w), fe.error_text(.Changed)), "conflict shown")
	expect(disk(note_file) == "external\n", "external bytes intact")
	shows(w, edited, "note.txt • — emaki")

	// Save As over an existing file needs overwrite consent.
	s.save_path = existing
	s.save_ok = .Accept
	s.overwrite = .Decline
	invoke(w, .Save_As)
	wanted := strings.concatenate(
		{"pick_save:note.txt,confirm_save:", existing, ",confirm_overwrite:", existing},
		context.temp_allocator,
	)
	expect(prompts(s) == wanted, "Save As prompt order")
	expect(disk(existing) == "keep\n", "declined overwrite writes nothing")
	shows(w, edited, "note.txt • — emaki")
	s.overwrite = .Accept
	invoke(w, .Save_As)
	expect(prompts(s) == wanted, "approved overwrite prompt order")
	expect(disk(existing) == edited, "overwritten bytes")
	expect(disk(sibling) == "sibling\n" && disk(note_file) == "external\n", "other files untouched")
	shows(w, edited, "existing.txt — emaki")

	// New and an untitled Save.
	invoke(w, .New)
	expect(prompts(s) == "", "clean New does not ask")
	shows(w, "", "Untitled — emaki")
	fw.window_insert(w, "fresh")
	shows(w, "fresh", "Untitled • — emaki")
	s.save_path = created
	invoke(w, .Save)
	wanted = strings.concatenate({"pick_save:untitled.txt,confirm_save:", created}, context.temp_allocator)
	expect(prompts(s) == wanted, "untitled Save uses Save As")
	expect(disk(created) == "fresh", "created file")
	shows(w, "fresh", "new.txt — emaki")

	// Picked and named opens.
	s.open_path = other
	invoke(w, .Open)
	expect(prompts(s) == "pick_open", "clean Open")
	shows(w, "other\n", "other.txt — emaki")
	wanted = strings.concatenate({"confirm_open:", created}, context.temp_allocator)
	s.open_ok = .Decline
	expect(!fw.window_open_dropped(w, created), "named open refused")
	expect(prompts(s) == wanted, "named open asks")
	shows(w, "other\n", "other.txt — emaki")
	s.open_ok = .Accept
	expect(fw.window_open_dropped(w, created), "named open accepted")
	expect(prompts(s) == wanted, "named open asks again")
	shows(w, "fresh", "new.txt — emaki")

	// Quit commits the composition before asking. Save commits the next one to disk.
	fw.window_mark(w, "にほん")
	expect(fw.window_has_marked(w), "composition is marked")
	expect(live_bytes(w) == "fresh", "marked text is not committed")
	s.discard = .Decline
	invoke(w, .Quit)
	expect(prompts(s) == "discard" && w.phase == .Live, "marked Quit asks after committing")
	expect(!fw.window_has_marked(w), "Quit committed the composition")
	shows(w, "にほんfresh", "new.txt • — emaki")
	fw.window_select(w, 0, 3)
	fw.window_insert(w, "日本")
	shows(w, "日本fresh", "new.txt • — emaki")
	fw.window_mark(w, "テ")
	invoke(w, .Save)
	expect(!fw.window_has_marked(w), "Save committed the composition")
	expect(disk(created) == "日本テfresh", "committed text is synchronized before Save")
	shows(w, "日本テfresh", "new.txt — emaki")

	// Reentry from inside a dialog callback.
	s.nested = true
	s.open_path = ""
	invoke(w, .Open)
	s.nested = false
	expect(s.nested_seen == 1 && prompts(s) == "pick_open" && w.phase == .Live, "nested run")

	// Callback failures never approve.
	fw.window_insert(w, "y")
	dirty := strings.clone(fw.window_text(w), context.temp_allocator)
	s.discard = .Failed
	invoke(w, .New)
	expect(w.last.err == .Callback_Failed && live_bytes(w) == dirty, "failed discard vetoes")
	invoke(w, .Close)
	expect(w.phase == .Live, "failed discard vetoes close")
	s.discard = .Accept
	s.fail_pick = true
	invoke(w, .Open)
	s.fail_pick = false
	expect(w.last.err == .Callback_Failed && live_bytes(w) == dirty, "failed picker keeps the document")
	prompts(s)

	// Approved discard, then a clean close without a prompt.
	invoke(w, .New)
	expect(prompts(s) == "discard", "discard approval")
	shows(w, "", "Untitled — emaki")
	s.open_path = created
	invoke(w, .Open)
	prompts(s)
	invoke(w, .Close)
	expect(prompts(s) == "", "clean close does not ask")
	finish(w, root)
	expect(!fw.window_invoke(w, .New), "no action after release")

	// A fresh owner reopens from disk. A dirty close with consent discards.
	argv := []string{"file-window", "new.txt"}
	expect(open_window(root, argv) == .None, "reopen")
	shows(w, "日本テfresh", "new.txt — emaki")
	expect(w.releases == 0 && w.close_notifications == 0, "fresh owner")
	expect(fw.window_destroy(w) == .Not_Closed && w.phase == .Live, "destroy needs an approved close")
	fw.window_insert(w, "z")
	s.discard = .Accept
	invoke(w, .Close)
	expect(prompts(s) == "discard", "dirty close consent")
	finish(w, root)
	expect(disk(created) == "日本テfresh", "discard writes nothing")

	// Bad initial selections leave a usable untitled window.
	for name, index in ([]string{"missing.txt", "/etc/hosts"}) {
		args := []string{"file-window", name}
		expect(open_window(root, args) == .None, "open with a bad file")
		shows(w, "", "Untitled — emaki")
		reason: fe.Error = .Not_Found if index == 0 else .Not_Permitted
		expect(strings.contains(fw.window_status(w), fe.error_text(reason)), "startup error shown")
		invoke(w, .Close)
		finish(w, root)
	}
}

// ---------------------------------------------------------------------------
// Allocation failure and repeated cycles

Failing :: struct {
	backing: mem.Allocator,
	left:    int,
}

failing_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	f := (^Failing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.left <= 0 && size > 0 {
			return nil, .Out_Of_Memory
		}
		f.left -= 1
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

lifetimes :: proc(root: string, track: ^mem.Tracking_Allocator) {
	argv := []string{"file-window", "other.txt"}
	s := &harness.script
	w := &harness.window
	baseline := len(track.allocation_map)
	refused := 0
	complete := false
	for limit in 0 ..< 200 {
		harness.failing = Failing {
			backing = context.allocator,
			left    = limit,
		}
		allocator := mem.Allocator{failing_proc, &harness.failing}
		options := fw.Options {
			root          = root,
			argv          = argv,
			hidden        = true,
			choices       = choices(),
			map_allocator = context.allocator,
		}
		err := fw.window_open(&harness.window, options, allocator)
		if err != .None {
			refused += 1
			expect(err == .Session, "allocation failure is a session failure")
			expect(w.phase == .Released && fw.window_handles_clear(w), "partial construction unwound")
		} else {
			complete = fe.session_startup_error(&w.session) == .None && fw.window_title(w) == "other.txt — emaki"
			expect(fw.window_invoke(w, .Close), "close after partial failure")
			expect(w.phase == .Closing && fw.window_destroy(w) == .None, "destroy after partial failure")
		}
		expect(len(track.allocation_map) == baseline, "no tracked allocation left")
		expect(descriptors_under(root) == 0, "no descriptor left after failure")
		if complete || harness.failures != 0 {
			break
		}
	}
	expect(refused > 0 && complete, "allocation sweep reached success")
	fmt.printfln("acceptance: allocation sweep refused=%d", refused)

	for _ in 0 ..< 5 {
		expect(open_window(root, argv) == .None, "cycle open")
		invoke(w, .Close)
		finish(w, root)
		expect(len(track.allocation_map) == baseline, "cycle leaves no allocation")
	}
	prompts(s)
}

run_acceptance :: proc(track: ^mem.Tracking_Allocator) -> bool {
	buf: [1024]u8
	root, ok := fw.launch_directory(buf[:])
	if !ok {
		return false
	}
	harness.script = Script{discard = .Decline, open_ok = .Decline, save_ok = .Decline, overwrite = .Decline}
	journey(root)
	if harness.failures == 0 {
		signature_bytes(root)
	}
	if harness.failures == 0 {
		bounded_sync(root)
	}
	if harness.failures == 0 {
		lifetimes(root, track)
	}
	close_owned(&harness.window)
	close_owned(&harness.second)
	prompts(&harness.script)
	delete(harness.script.log)
	harness.script = {}
	fmt.printfln("acceptance: checks=%d failures=%d", harness.checks, harness.failures)
	if harness.failures == 0 {
		fmt.println("acceptance: ok")
	}
	return harness.failures == 0
}
