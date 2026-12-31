#+build darwin
package main

import "core:fmt"
import "core:time"
import ed "emaki:editor"
import fe "emaki:file_editor"
import fw "emaki:file_window"
import r "emaki:recovery"
import rh "emaki:recovery_host"

recovery_window: fw.File_Window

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
	if fw.window_open(w, {root = root, argv = args[:], hidden = true, choices = choices, recovery = cfg}) != .None do return false
	defer {
		_ = rh.guard_close(&w.recovery.guard)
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
		if r.flush(&w.recovery.guard.keeper, 2_000_000_000) != .None do return false
		return fw.window_has_marked(w) && fw.window_text(w) == "a😀かな"
	case "save":
		fw.window_select_all(w)
		fw.window_insert(w, "aé日\n")
		if r.flush(&w.recovery.guard.keeper, 2_000_000_000) != .None do return false
		if !fw.window_invoke(w, .Save) || fe.session_dirty(&w.session) do return false
		return r.flush(&w.recovery.guard.keeper, 2_000_000_000) == .None
	case "kill", "fatal", "empty":
		fw.window_select_all(w)
		fw.window_insert(w, "" if mode == "empty" else "aé日\n")
		if mode != "kill" {
			w.stop = true
			fw.window_run(w)
			status, err := r.owner_status(&w.recovery.guard.keeper, w.recovery.id)
			return err == .None && status == .Kept
		}
		fmt.println("RECOVERY_READY")
		start := time.tick_now()
		for time.tick_since(start) < 8 * time.Second do fw.window_pump(w, true)
		return false
	}
	return false
}
