#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:testing"
import "../document"
import "../editor"
import ime "../../vendor/gekko/ime"
import msync "sync"

@(test)
save_commits_mark :: proc(t: ^testing.T) {
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if root == "" {return}
	dir, err := os.make_directory_temp(root, "mac-mark-save-XXXXXX", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/doc.txt", dir)
	if !testing.expect_value(t, os.write_entire_file(path, "seed"), nil) {return}

	h := Host{allocator = context.allocator}
	if !testing.expect(t, host_load(&h, {mode = .Edit, path = path})) {return}
	defer delete(h.path)
	defer file_state_destroy(&h.fs)
	defer editor.engine_destroy(&h.eng)
	editor.engine_set_selection(&h.eng, document.selection_cursor(4))
	// lifetime: h owns the engine and session until the synchronization is destroyed.
	msync.init(&h.sync, &h.eng, &h.sess)
	defer msync.destroy(&h.sync)
	if !testing.expect_value(t, msync.start(&h.sync, {}), ime.Error.None) {return}
	defer ime.session_destroy(&h.sess)
	mark_err, marked := msync.native_mark(&h.sync, "かな", {0, 1}, ime.MISSING)
	if !testing.expect(t, marked && mark_err == .None) {return}

	testing.expect(t, do_save(&h))
	data, read_err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, read_err, nil)
	testing.expect_value(t, string(data), "seedかな")
	testing.expect(t, !msync.composing(&h.sync) && !h.dirty)
	testing.expect_value(t, editor.engine_selection(&h.eng), document.selection_cursor(10))
}

@(test)
refused_save_keeps_mark :: proc(t: ^testing.T) {
	h := Host{allocator = context.allocator}
	if !testing.expect(t, host_load(&h, {mode = .Edit})) {return}
	defer editor.engine_destroy(&h.eng)
	// lifetime: h owns the engine and session until the synchronization is destroyed.
	msync.init(&h.sync, &h.eng, &h.sess)
	defer msync.destroy(&h.sync)
	if !testing.expect_value(t, msync.start(&h.sync, {}), ime.Error.None) {return}
	defer ime.session_destroy(&h.sess)
	mark_err, marked := msync.native_mark(&h.sync, "かな", {0, 1}, ime.MISSING)
	if !testing.expect(t, marked && mark_err == .None) {return}
	testing.expect(t, do_save(&h))
	testing.expect(t, msync.composing(&h.sync))
	testing.expect_value(t, string(h.status[:h.status_len]), "scratch buffer: pass a file to save")
}
