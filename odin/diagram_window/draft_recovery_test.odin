#+test
#+build darwin
package emaki_diagram_window

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

import edit "../diagram_edit"
import "../recovery"
import rh "../recovery_host"

@(test)
diagram_recovery_process :: proc(t: ^testing.T) {
	mode := os.get_env("EMAKI_RECOVERY_CASE", context.temp_allocator)
	if mode == "" do return
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	path := fmt.tprintf("%s/diagram.jsonl", root)
	if !testing.expect_value(t, os.write_entire_file(path, SMOKE_FIXTURE), nil) do return
	h, alloc_err := host_make(false)
	if !testing.expect_value(t, alloc_err, nil) do return
	defer host_free(h)
	if !testing.expect(t, host_open_path(h, path)) do return
	rh.guard_open(&h.recovery.guard, {base = root, below = "records"})
	defer diagram_recovery_close(h)
	diagram_recovery_bind(h)
	body, copied := strings.replace_all(SMOKE_FIXTURE, "\"Smoke\"", "\"aé日\\n\"")
	if !testing.expect(t, copied && body != "") do return
	defer delete(body)
	record := recovery.Record{committed = body}
	if !testing.expect(t, diagram_restore(h, &record)) do return
	if mode == "fatal" {
		host_close(nil, h, {}, .Requested)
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
diagram_restore_undo_and_redo :: proc(t: ^testing.T) {
	h, ok := host_make_open(SMOKE_FIXTURE, false)
	if !testing.expect(t, ok) do return
	defer host_free(h)
	record := recovery.Record{committed = JOURNEY_FIXTURE}
	if !testing.expect(t, diagram_restore(h, &record)) do return
	testing.expect_value(t, edit.snapshot(&h.sess).doc.title, "Zoom")
	_ = edit.undo(&h.sess)
	testing.expect_value(t, edit.snapshot(&h.sess).doc.title, "Smoke")
	_ = edit.redo(&h.sess)
	testing.expect_value(t, edit.snapshot(&h.sess).doc.title, "Zoom")
	current := edit.snapshot(&h.sess)
	h.sess.generation = max(u64)
	testing.expect_value(t, edit.replace_document(&h.sess, current.doc), edit.Status.Generation_Exhausted)
	testing.expect_value(t, edit.snapshot(&h.sess).doc, current.doc)
}

@(test)
diagram_keeps_open_label :: proc(t: ^testing.T) {
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if root == "" do return
	dir, err := os.make_directory_temp(root, "label-XXXXXX", context.temp_allocator)
	if !testing.expect_value(t, err, nil) do return
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/diagram.jsonl", dir)
	if !testing.expect_value(t, os.write_entire_file(path, SMOKE_FIXTURE), nil) do return
	h, alloc_err := host_make(false)
	if !testing.expect_value(t, alloc_err, nil) do return
	defer host_free(h)
	if !testing.expect(t, host_open_path(h, path), diag_text(h)) do return
	host_resize(nil, h, HEADLESS_METRICS)
	rh.guard_open(&h.recovery.guard, {base = dir, below = "records"})
	defer diagram_recovery_close(h)
	diagram_recovery_bind(h)
	ptr(h, .Down, 90, 90, 2)
	ptr(h, .Up, 90, 90, 2)
	if !testing.expect(t, h.ctrl.draft.active) do return
	testing.expect(t, press(h, 0, {}, "abc123"))
	for phase in 0..<2 {
		if phase == 1 {
			baseline := h.lc.baseline
			host_save(h)
			testing.expect(t, h.lc.baseline > baseline && h.ctrl.draft.active)
			bytes, read_err := os.read_entire_file_from_path(path, context.temp_allocator)
			testing.expect_value(t, read_err, nil)
			testing.expect(t, !strings.contains(string(bytes), "abc123"))
		}
		if !testing.expect_value(t, recovery.flush(&h.recovery.guard.keeper, 5_000_000_000), recovery.Error.None) do return
		entries, read_err := os.read_all_directory_by_path(fmt.tprintf("%s/records", dir), context.temp_allocator)
		if !testing.expect_value(t, read_err, nil) do return
		kept := false
		for entry in entries {
			if !strings.has_prefix(entry.name, "rec-") do continue
			bytes, body_err := os.read_entire_file_from_path(fmt.tprintf("%s/records/%s", dir, entry.name), context.temp_allocator)
			if !testing.expect_value(t, body_err, nil) do return
			kept ||= strings.contains(string(bytes), "abc123")
		}
		testing.expect(t, kept, "open label must be kept before and after saving")
	}
}
