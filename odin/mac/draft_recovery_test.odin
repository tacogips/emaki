#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"

import "../document"
import "../editor"
import "../metalview"
import "../recovery"
import rh "../recovery_host"
import ime "../../vendor/gekko/ime"
import msync "sync"

@(test)
mac_mark_recovery_coordinates :: proc(t: ^testing.T) {
	cases := [?]struct {from, to: uint, effective: string}{
		{0, 0, "かなabc"}, {1, 1, "aかなbc"}, {3, 3, "abcかな"}, {1, 2, "aかなc"},
	}
	for c in cases {
		h := Host{allocator = context.allocator}
		if !testing.expect_value(t, editor.engine_init(&h.eng, "abc", editor.config_default()), editor.Error.None) do return
		defer editor.engine_destroy(&h.eng)
		editor.engine_set_selection(&h.eng, {c.from, c.to})
		msync.init(&h.sync, &h.eng, &h.sess)
		defer msync.destroy(&h.sync)
		if !testing.expect_value(t, msync.start(&h.sync, {}), ime.Error.None) do return
		defer ime.session_destroy(&h.sess)
		mark_err, marked := msync.native_mark(&h.sync, "かな", {2, 0}, ime.MISSING)
		if !testing.expect(t, marked && mark_err == .None) do return
		snapshot: recovery.Snapshot
		if !testing.expect_value(t, code_recovery_capture(&h, &snapshot, context.allocator), recovery.Capture.Ready) do return
		defer recovery.snapshot_destroy(&snapshot, context.allocator)
		testing.expect_value(t, snapshot.committed, "abc")
		testing.expect_value(t, snapshot.marked, "かな")
		testing.expect_value(t, snapshot.mark_from, int(c.from))
		testing.expect_value(t, snapshot.mark_to, int(c.to))
		testing.expect(t, msync.composing(&h.sync))
		testing.expect_value(t, editor.engine_text(&h.eng), c.effective)
	}
}

@(test)
mac_recovery_save_transaction :: proc(t: ^testing.T) {
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if root == "" do return
	dir, err := os.make_directory_temp(root, "mac-save-XXXXXX", context.temp_allocator)
	if !testing.expect_value(t, err, nil) do return
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/doc.txt", dir)
	if !testing.expect_value(t, os.write_entire_file(path, "seed"), nil) do return
	for uncertain in ([2]bool{true, false}) {
		testing.expect_value(t, os.write_entire_file(path, "seed"), nil)
		h := Host{allocator = context.allocator}
		name := "uncertain" if uncertain else "committed"
		rh.guard_open(&h.recovery.guard, {base = dir, below = name})
		defer rh.guard_close(&h.recovery.guard)
		if !testing.expect(t, host_load(&h, {mode = .Edit, path = path})) do return
		defer {
			editor.engine_destroy(&h.eng)
			file_state_destroy(&h.fs)
			delete(h.path)
		}
		_, edit_err := editor.engine_apply_edit(&h.eng, document.Edit{4, 4, "x"}, {5, 5}, .Input_Type, true)
		if !testing.expect_value(t, edit_err, editor.Error.None) do return
		if !testing.expect_value(t, recovery.flush(&h.recovery.guard.keeper, 2_000_000_000), recovery.Error.None) do return
		h.fs.hooks.fail_verify = uncertain
		testing.expect(t, do_save(&h))
		h.fs.hooks.fail_verify = false
		if !testing.expect_value(t, recovery.flush(&h.recovery.guard.keeper, 2_000_000_000), recovery.Error.None) do return
		key := h.recovery.key.document
		testing.expect(t, rh.guard_close(&h.recovery.guard))
		reader: recovery.Store
		if !testing.expect_value(t, recovery.open(&reader, dir, name), recovery.Error.None) do return
		defer recovery.close(&reader)
		found, read_err := recovery.find(&reader, "text", key, 1)
		defer recovery.found_destroy(&found)
		testing.expect_value(t, read_err, recovery.Error.None)
		testing.expect_value(t, found.total, 1 if uncertain else 0)
	}
}

@(test)
mac_recovery_process :: proc(t: ^testing.T) {
	mode := os.get_env("EMAKI_RECOVERY_CASE", context.temp_allocator)
	if mode == "" do return
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	h := Host{allocator = context.allocator}
	rh.guard_open(&h.recovery.guard, {base = root, below = "records"})
	defer rh.guard_close(&h.recovery.guard)
	if !testing.expect(t, host_load(&h, {mode = .Edit})) do return
	defer editor.engine_destroy(&h.eng)
	_, err := editor.engine_insert_text(&h.eng, "aé日\n")
	if !testing.expect_value(t, err, editor.Error.None) do return
	if mode == "fatal" {
		host_close(nil, &h, {}, .Requested)
		return
	}
	fmt.println("RECOVERY_READY")
	start := time.tick_now()
	for time.tick_since(start) < 8 * time.Second {
		recovery.tick(&h.recovery.guard.keeper, i64(time.tick_since(start)))
		time.sleep(100 * time.Millisecond)
	}
	testing.expect(t, false, "the parent never killed its child")
}

@(test)
restore_on_first_start :: proc(t: ^testing.T) {
	restore_fixture(t, false, false, false)
}

@(test)
restore_marked_copy :: proc(t: ^testing.T) {
	restore_fixture(t, true, false, false)
}

@(test)
restore_waits :: proc(t: ^testing.T) {
	restore_fixture(t, false, true, false)
}

@(test)
restore_pending_released :: proc(t: ^testing.T) {
	restore_fixture(t, false, false, true)
}

@(private = "file")
restore_fixture :: proc(t: ^testing.T, marked, wait, close_pending: bool) {
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if !testing.expect(t, root != "") {return}
	dir, err := os.make_directory_temp(root, "hand4-restore-XXXXXX", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/doc.json", dir)
	if !testing.expect_value(t, os.write_entire_file(path, "seed"), nil) {return}
	{
		writer := Host{allocator = context.allocator}
		rh.guard_open(&writer.recovery.guard, {base = dir, below = "records"})
		if !testing.expect(t, host_load(&writer, {mode = .Edit, path = path})) {
			rh.guard_close(&writer.recovery.guard)
			return
		}
		defer {
			rh.guard_close(&writer.recovery.guard)
			editor.engine_destroy(&writer.eng)
			file_state_destroy(&writer.fs)
			delete(writer.path)
		}
		editor.engine_set_selection(&writer.eng, document.selection_cursor(4))
		_, edit_err := editor.engine_insert_text(&writer.eng, "!")
		if !testing.expect_value(t, edit_err, editor.Error.None) {return}
		if marked {
			msync.init(&writer.sync, &writer.eng, &writer.sess)
			defer msync.destroy(&writer.sync)
			if !testing.expect_value(t, msync.start(&writer.sync, {}), ime.Error.None) {return}
			defer ime.session_destroy(&writer.sess)
			mark_err, ok := msync.native_mark(&writer.sync, "かな", {0, 1}, ime.MISSING)
			if !testing.expect(t, ok && mark_err == .None) {return}
			if !testing.expect_value(t, recovery.flush(&writer.recovery.guard.keeper, 2_000_000_000), recovery.Error.None) {return}
		} else {
			if !testing.expect_value(t, recovery.flush(&writer.recovery.guard.keeper, 2_000_000_000), recovery.Error.None) {return}
		}
	}

	h := Host{allocator = context.allocator}
	asks := 0
	// lifetime: the fixture's counter outlives the recovery guard.
	rh.guard_open(&h.recovery.guard, {base = dir, below = "records", user = &asks,
		ask = proc(user: rawptr, _: rh.Question, _: rh.Facts) -> rh.Answer {
			(^int)(user)^ += 1
			return .Restore
		}})
	defer rh.guard_close(&h.recovery.guard)
	if !testing.expect(t, host_load(&h, {mode = .Edit, path = path})) {return}
	defer {
		recovery.record_destroy(&h.recovery.pending)
		editor.engine_destroy(&h.eng)
		file_state_destroy(&h.fs)
		delete(h.path)
	}
	h.view.ready, h.view.eng = true, &h.eng
	if !testing.expect_value(t, metalview.syntax_bind(&h.view, h.path), metalview.Error.None) {return}
	msync.init(&h.sync, &h.eng, &h.sess)
	defer msync.destroy(&h.sync)
	if !testing.expect_value(t, msync.start(&h.sync, {}), ime.Error.None) {return}
	defer ime.session_destroy(&h.sess)
	if !testing.expect_value(t, recovery.flush(&h.recovery.guard.keeper, 2_000_000_000), recovery.Error.None) {return}
	code_recovery_offer(&h)
	code_recovery_offer(&h)
	if !testing.expect_value(t, asks, 1) {return}
	if close_pending {
		host_close(nil, &h, {}, .Requested)
		testing.expect_value(t, h.recovery.pending.ref.len, 0)
		return
	}
	if wait {
		mark_err, ok := msync.native_mark(&h.sync, "unsettled", {0, 0}, ime.MISSING)
		if !testing.expect(t, ok && mark_err == .None) {return}
		before := editor.engine_text(&h.eng)
		code_recovery_apply(&h)
		testing.expect_value(t, editor.engine_text(&h.eng), before)
		testing.expect_value(t, h.recovery.guard.message, rh.WAITING)
		_, _ = msync.native_cancel(&h.sync)
		if !testing.expect_value(t, recovery.flush(&h.recovery.guard.keeper, 2_000_000_000), recovery.Error.None) {return}
	}
	code_recovery_apply(&h)
	testing.expect_value(t, editor.engine_text(&h.eng), "seed!かな" if marked else "seed!")
	undone, undo_err := editor.engine_undo(&h.eng)
	testing.expect(t, undone && undo_err == .None)
	testing.expect_value(t, editor.engine_text(&h.eng), "seed")
}
