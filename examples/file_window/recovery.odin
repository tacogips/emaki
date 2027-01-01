#+build darwin
package main

import "base:runtime"
import "core:fmt"
import "core:time"
import ed "emaki:editor"
import fe "emaki:file_editor"
import fw "emaki:file_window"
import r "emaki:recovery"
import rh "emaki:recovery_host"

recovery_window: fw.File_Window
// lifetime: the hidden window borrows this guard until teardown.
recovery_guard: rh.Guard

// lifetime: the caller pins guard until the window is destroyed and closes it afterwards.
recovery_hooks :: proc(guard: ^rh.Guard) -> fw.Recovery_Hooks {
	if !rh.guard_on(guard) do return {}
	return {
		keeper = &guard.keeper,
		user = guard,
		pick = proc(user: rawptr, key: r.Key, baseline: string, unchanged: bool,
		            allocator: runtime.Allocator) -> (r.Record, bool) {
			document: Maybe(r.Digest)
			if !key.untitled do document = key.document
			return rh.pick(cast(^rh.Guard)user, key.kind, document, baseline, unchanged, allocator)
		},
		may_close = proc(user: rawptr) -> bool { return rh.may_close(cast(^rh.Guard)user) },
		end = proc(user: rawptr) { rh.end(cast(^rh.Guard)user) },
		note = proc(user: rawptr) -> (string, bool) { return rh.note(cast(^rh.Guard)user) },
		message = proc(user: rawptr, text: string) { (cast(^rh.Guard)user).message = text },
	}
}

run_recovery_check :: proc(mode, root: string) -> bool {
	w := &recovery_window
	args := [2]string{"file-window", "source.txt"}
	choices := fw.Choices{confirm_discard = proc(_: rawptr) -> fe.Choice { return .Accept }}
	choice := rh.Answer.Restore if mode == "restore" || mode == "restore-empty" else rh.Answer.Later
	// lifetime: the deferred guard close joins and releases the question callback before choice expires.
	cfg := rh.Config{base = root, below = "records", user = rawptr(&choice),
		ask = proc(user: rawptr, question: rh.Question, facts: rh.Facts) -> rh.Answer {
			if question == .Changed_File && !facts.file_changed do return .Later
			return (^rh.Answer)(user)^
		}}
	guard := &recovery_guard
	rh.guard_open(guard, cfg)
	defer _ = rh.guard_close(guard)
	if fw.window_open(w, {root = root, argv = args[:], hidden = true, choices = choices, recovery = recovery_hooks(guard)}) != .None do return false
	defer {
		// The fixture has already exercised its end path. Release the hidden Cocoa
		// window without turning test cleanup into a user decision to discard.
		r.owner_unbind(&guard.keeper, w.recovery.id)
		w.recovery = {}
		if fw.window_has_marked(w) do fw.window_unmark(w)
		_ = fw.window_invoke(w, .Close)
		_ = fw.window_destroy(w)
	}
	fw.window_pump(w, false)
	switch mode {
	case "restore", "restore-empty":
		e := fe.session_engine(&w.session)
		expected := "" if mode == "restore-empty" else "aé日\n"
		if ed.engine_text(e) != expected || !fe.session_dirty(&w.session) do return false
		return true
	case "marked":
		fw.window_select(w, 3, 1) // after the emoji, over b
		fw.window_mark(w, "仮")
		fw.window_mark(w, "かな")
		if !fw.window_has_marked(w) do return false
		if r.flush(&guard.keeper, 2_000_000_000) != .None do return false
		return fw.window_has_marked(w) && fw.window_text(w) == "a😀かな"
	case "save":
		fw.window_select_all(w)
		fw.window_insert(w, "aé日\n")
		if r.flush(&guard.keeper, 2_000_000_000) != .None do return false
		if !fw.window_invoke(w, .Save) || fe.session_dirty(&w.session) do return false
		return r.flush(&guard.keeper, 2_000_000_000) == .None
	case "kill", "fatal", "empty":
		fw.window_select_all(w)
		fw.window_insert(w, "" if mode == "empty" else "aé日\n")
		if mode != "kill" {
			w.stop = true
			fw.window_run(w)
			status, err := r.owner_status(&guard.keeper, w.recovery.id)
			return err == .None && status == .Kept
		}
		fmt.println("RECOVERY_READY")
		start := time.tick_now()
		for time.tick_since(start) < 8 * time.Second do fw.window_pump(w, true)
		return false
	}
	return false
}
