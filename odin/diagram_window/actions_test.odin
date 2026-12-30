#+build darwin
#+test
package emaki_diagram_window

// The native action menu that replaces the Rust toolbar, driven through the production
// selection callback on a headless host. Reload notifications and strict open diagnostics
// use private synthetic library files.

import "core:strings"
import "core:testing"
import edit "../diagram_edit"
import input "../diagram_input"
import watch "../diagram_watch"
import window "../../vendor/gekko/window"

menu_has :: proc(h: ^Host, key: string) -> bool {
	for e in h.menu.entries {
		if e.key == key {return true}
	}
	return false
}

@(test)
menu_routes_tools_shapes_and_connectors_by_stable_key :: proc(t: ^testing.T) {
	f: Lib_Fake
	fake_one(&f, lib_line("custom/rect"))
	h, ok := lib_host(&f, LIB_DOC)
	if !testing.expect(t, ok) {return}
	defer host_free(h)
	id, mok := host_action_menu(h)
	testing.expect(t, mok && id != 0)
	testing.expect(t, menu_has(h, "shape:custom/rect") && menu_has(h, "shape:flowchart/rect"))
	for k in ([]string{"select", "straight", "orthogonal", "flip_h", "flip_v", "undo", "redo", "zoom_out", "zoom_in", "fit"}) {
		testing.expectf(t, menu_has(h, k), "entry %s", k)
	}
	// A nondefault catalog shape inserts that shape.
	testing.expect_value(t, host_action_invoke(h, id, "shape:custom/rect"), Action_Result.Done)
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Insert)
	testing.expect_value(t, h.ctrl.tool_shape, "custom/rect")
	before := count_of(h)
	ptr(h, .Down, 20, 200)
	ptr(h, .Drag, 100, 260)
	ptr(h, .Up, 100, 260)
	testing.expect_value(t, count_of(h), before + 1)
	added := edit.snapshot(&h.sess).doc.elements[before]
	testing.expect_value(t, added.shape, "custom/rect")
	// Select resets the tool and cancels a drag in progress.
	testing.expect_value(t, host_action_invoke(h, id, "orthogonal"), Action_Result.Done)
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Connect_Orthogonal)
	ptr(h, .Down, 140, 90)
	ptr(h, .Drag, 170, 90)
	gen0 := gen_of(h)
	testing.expect_value(t, host_action_invoke(h, id, "select"), Action_Result.Done)
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Select)
	ptr(h, .Up, 300, 90)
	testing.expect_value(t, gen_of(h), gen0)
	expect_lc(t, h, "menu tools")
}

@(test)
menu_connector_entries_create_both_routings :: proc(t: ^testing.T) {
	h := open_or_fail(t, TWO_BOXES)
	if h == nil {return}
	defer host_free(h)
	id, _ := host_action_menu(h)
	testing.expect_value(t, host_action_invoke(h, id, "straight"), Action_Result.Done)
	ptr(h, .Down, 140, 90)
	ptr(h, .Drag, 170, 90)
	ptr(h, .Up, 200, 90)
	testing.expect_value(t, host_action_invoke(h, id, "orthogonal"), Action_Result.Done)
	ptr(h, .Down, 90, 140)
	ptr(h, .Drag, 150, 150)
	ptr(h, .Up, 250, 140)
	doc := edit.snapshot(&h.sess).doc
	testing.expect_value(t, len(doc.connectors), 2)
	straight, ortho := 0, 0
	for c in doc.connectors {
		if c.routing == .Straight {straight += 1}
		if c.routing == .Orthogonal {ortho += 1}
	}
	testing.expect_value(t, straight, 1)
	testing.expect_value(t, ortho, 1)
}

@(test)
menu_flip_undo_redo_and_zoom_share_the_key_paths :: proc(t: ^testing.T) {
	h := open_or_fail(t, ZOOM_BOXES)
	if h == nil {return}
	defer host_free(h)
	id, _ := host_action_menu(h)
	// With no selection a flip changes nothing.
	gen0 := gen_of(h)
	_ = host_action_invoke(h, id, "flip_h")
	testing.expect_value(t, gen_of(h), gen0)
	// Select all, flip each axis separately, undo and redo.
	testing.expect(t, press(h, window.KEY_A, {.Command}))
	red := func_flip(h, "red")
	testing.expect_value(t, host_action_invoke(h, id, "flip_h"), Action_Result.Done)
	after_h := func_flip(h, "red")
	testing.expect(t, after_h[0] != red[0] && after_h[1] == red[1], "flip h toggles only the horizontal flag")
	testing.expect_value(t, host_action_invoke(h, id, "flip_v"), Action_Result.Done)
	after_v := func_flip(h, "red")
	testing.expect(t, after_v[0] == after_h[0] && after_v[1] != after_h[1], "flip v toggles only the vertical flag")
	testing.expect_value(t, host_action_invoke(h, id, "undo"), Action_Result.Done)
	testing.expect_value(t, func_flip(h, "red"), after_h)
	testing.expect_value(t, host_action_invoke(h, id, "redo"), Action_Result.Done)
	testing.expect_value(t, func_flip(h, "red"), after_v)
	testing.expect_value(t, host_action_invoke(h, id, "undo"), Action_Result.Done)
	testing.expect_value(t, host_action_invoke(h, id, "undo"), Action_Result.Done)
	testing.expect(t, h.lc.clean, "undo back to the baseline is clean")

	// Camera: factors and the 24 point margin match the key tests.
	testing.expect_value(t, host_action_invoke(h, id, "zoom_in"), Action_Result.Done)
	testing.expect_value(t, input.controller_camera(&h.ctrl).zoom, u32(12500))
	testing.expect_value(t, host_action_invoke(h, id, "zoom_out"), Action_Result.Done)
	testing.expect_value(t, input.controller_camera(&h.ctrl).zoom, u32(10000))
	testing.expect_value(t, host_action_invoke(h, id, "fit"), Action_Result.Done)
	testing.expect_value(t, input.controller_camera(&h.ctrl).zoom, u32(7040))
	expect_lc(t, h, "menu flips")
}

func_flip :: proc(h: ^Host, id: string) -> [2]bool {
	for el in edit.snapshot(&h.sess).doc.elements {
		if el.id == id {return {el.flip_x, el.flip_y}}
	}
	return {}
}

@(test)
read_only_menu_hides_editing_and_rejects_direct_calls :: proc(t: ^testing.T) {
	h := open_or_fail(t, ZOOM_BOXES, true)
	if h == nil {return}
	defer host_free(h)
	id, _ := host_action_menu(h)
	for k in ([]string{"straight", "orthogonal", "flip_h", "flip_v", "undo", "redo", "shape:flowchart/rect"}) {
		testing.expectf(t, !menu_has(h, k), "hidden %s", k)
	}
	for k in ([]string{"select", "zoom_out", "zoom_in", "fit"}) {
		testing.expectf(t, menu_has(h, k), "kept %s", k)
	}
	gen0 := gen_of(h)
	testing.expect_value(t, host_action_invoke(h, id, "flip_h"), Action_Result.Read_Only)
	testing.expect_value(t, host_action_invoke(h, id, "shape:flowchart/rect"), Action_Result.Read_Only)
	testing.expect_value(t, host_action_invoke(h, id, "nonsense"), Action_Result.Unknown)
	testing.expect_value(t, gen_of(h), gen0)
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Select)
	testing.expect_value(t, host_action_invoke(h, id, "zoom_in"), Action_Result.Done)
}

@(test)
menu_entries_go_stale_on_reload_removal_and_teardown :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, SMOKE_FIXTURE)
	if !testing.expect(t, ok) {return}
	defer host_free(h)
	id, _ := host_action_menu(h)
	testing.expect_value(t, host_action_invoke(h, id, "shape:custom/rect"), Action_Result.Done)
	// Replace the library: the old menu is stale even though the key could come back.
	f.bytes[0] = lib_line("custom/other")
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Select) // removal reset Insert to Select
	testing.expect_value(t, host_action_invoke(h, id, "shape:custom/rect"), Action_Result.Stale)
	testing.expect_value(t, host_action_invoke(h, id, "select"), Action_Result.Stale)
	f.bytes[0] = base
	testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, host_action_invoke(h, id, "shape:custom/rect"), Action_Result.Stale)
	id2, _ := host_action_menu(h)
	testing.expect(t, id2 != id)
	testing.expect_value(t, host_action_invoke(h, id2, "shape:custom/rect"), Action_Result.Done)
	// A nested invocation inside the guard is refused.
	h.busy = true
	testing.expect_value(t, host_action_invoke(h, id2, "fit"), Action_Result.Busy)
	h.busy = false
	// A failed host accepts nothing.
	h.failed = true
	testing.expect_value(t, host_action_invoke(h, id2, "fit"), Action_Result.Not_Live)
	h.failed = false
	testing.expect_value(t, h.menu.id, id2)
	action_menu_release(h)
	testing.expect_value(t, host_action_invoke(h, id2, "fit"), Action_Result.Stale)
}

// ---- LibrariesReloaded ----------------------------------------------------------------------------

Reload_Log :: struct {
	h:      ^Host,
	calls:  int,
	epochs: [8]u64,
	counts: [8]int,
	nested: Action_Result,
	title:  string,
}

reload_log_hook :: proc(data: rawptr, epoch: u64, count: int) {
	l := (^Reload_Log)(data)
	if l.calls < len(l.epochs) {
		l.epochs[l.calls] = epoch
		l.counts[l.calls] = count
	}
	l.calls += 1
	// The hook runs inside the guard: a nested action is refused.
	l.nested = host_action_invoke(l.h, l.h.menu.id, "fit")
}

@(test)
libraries_reloaded_reports_epoch_and_total_shape_count :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	if !testing.expect(t, ok) {return}
	defer host_free(h)
	log := Reload_Log{h = h}
	h.on_reloaded = Reloaded_Hook{data = &log, call = reload_log_hook}
	builtin := len(shape_defs(h)) - 1 // one library shape on top of the builtins
	testing.expect_value(t, log.calls, 0) // initial load never notifies
	epoch0 := h.binding.catalog_epoch

	// Skipped (not due) and unchanged ticks never notify.
	testing.expect_value(t, tick(h, INTERVAL - 1), Reload_Outcome.Skipped)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Unchanged)
	testing.expect_value(t, log.calls, 0)

	// Same count replacement.
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Rect Two"`)
	testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, log.calls, 1)
	testing.expect_value(t, log.counts[0], builtin + 1)
	testing.expect(t, log.epochs[0] > epoch0)
	testing.expect_value(t, log.epochs[0], h.binding.catalog_epoch)
	testing.expect_value(t, log.nested, Action_Result.Busy) // the hook runs inside the guard

	// One more shape.
	f.bytes[0] = strings.concatenate({base, lib_line("custom/two")}, context.temp_allocator)
	testing.expect_value(t, tick(h, 3 * INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, log.calls, 2)
	testing.expect_value(t, log.counts[1], builtin + 2)
	testing.expect(t, log.epochs[1] > log.epochs[0])

	// A rejected reload and a failing parse never notify and keep the count.
	f.bytes[0] = "not json\n"
	testing.expect_value(t, tick(h, 4 * INTERVAL), Reload_Outcome.Failed)
	testing.expect_value(t, log.calls, 2)

	// A live menu is released by the reload, and the hook still sees the guard.
	id, _ := host_action_menu(h)
	testing.expect(t, id != 0)
	f.bytes[0] = base
	testing.expect_value(t, tick(h, 5 * INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, log.calls, 3)
	testing.expect_value(t, log.counts[2], builtin + 1)
	testing.expect_value(t, h.menu.id, u64(0))
	testing.expect_value(t, host_action_invoke(h, id, "fit"), Action_Result.Stale)

	// After stop nothing is delivered.
	host_watch_stop(h)
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Late"`)
	testing.expect_value(t, tick(h, 6 * INTERVAL), Reload_Outcome.Skipped)
	testing.expect_value(t, log.calls, 3)
}

@(test)
reload_diagnostic_reaches_the_title_and_clears_on_repair :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	if !testing.expect(t, ok) {return}
	defer host_free(h)
	f.bytes[0] = "not json\n"
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Failed)
	text := watch.diag_string(&h.libs.diag)
	testing.expect(t, strings.has_prefix(text, "parse: source 1 (lib.jsonl) line 1:"), text)
	status := string(h.status[:h.status_len]) // the status slot keeps at most 96 bytes
	testing.expect(t, strings.has_prefix(status, "libraries: parse: source 1 (lib.jsonl) line 1:"), status)
	// A repair that differs from the committed library publishes and clears the diagnostic. Restoring
	// the committed bytes exactly was observed as Unchanged, so the repair edits the name.
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Repaired"`)
	testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, string(h.status[:h.status_len]), "libraries reloaded")
}

// ---- strict open over private synthetic files --------------------------------------------------------

LIB_FILE_DOC :: LIB_DOC

@(test)
strict_open_reports_the_first_library_diagnostic_and_recovers_after_repair :: proc(t: ^testing.T) {
	fx := fixture_make("libopen")
	defer fixture_destroy(fx)
	doc := fixture_path(fx, "d.jsonl")
	lib := fixture_path(fx, "lib.jsonl")
	testing.expect(t, write_file(doc, LIB_FILE_DOC))

	// Missing library: the open fails with the first diagnostic and nothing remains.
	h, h_err := host_make(false)
	assert(h_err == nil)
	testing.expect(t, !host_open_path(h, doc, {lib}))
	msg := strings.clone(diag_text(h), context.temp_allocator)
	testing.expect(t, strings.has_prefix(msg, "read: source 1 ("), msg)
	testing.expect(t, strings.contains(msg, "file not found"), msg)
	testing.expect(t, h.win == nil && .Controller not_in h.up && h.display_requests == 0)
	host_free(h)

	// Malformed library.
	testing.expect(t, write_file(lib, "not json\n"))
	h, h_err = host_make(false)
	assert(h_err == nil)
	testing.expect(t, !host_open_path(h, doc, {lib}))
	msg = strings.clone(diag_text(h), context.temp_allocator)
	testing.expect(t, strings.has_prefix(msg, "parse: source 1 ("), msg)
	testing.expect(t, strings.contains(msg, "line 1:"), msg)
	host_free(h)

	// Incompatible library: the document needs custom/rect.
	testing.expect(t, write_file(lib, lib_line("custom/other")))
	h, h_err = host_make(false)
	assert(h_err == nil)
	testing.expect(t, !host_open_path(h, doc, {lib}))
	msg = strings.clone(diag_text(h), context.temp_allocator)
	testing.expect(t, strings.contains(msg, "libraries: missing shape"), msg)
	host_free(h)

	// Repaired file: a clean reopen with no diagnostic.
	testing.expect(t, write_file(lib, lib_line("custom/rect")))
	h, h_err = host_make(false)
	assert(h_err == nil)
	if !testing.expect(t, host_open_path(h, doc, {lib}), diag_text(h)) {
		host_free(h)
		return
	}
	defer host_free(h)
	testing.expect_value(t, diag_text(h), "")
	testing.expect(t, host_single_authority(h))
}

// ---- real file reload through the default reader -------------------------------------------------------

@(test)
default_reader_reload_notifies_with_the_added_shape_count :: proc(t: ^testing.T) {
	fx := fixture_make("libreload")
	defer fixture_destroy(fx)
	doc := fixture_path(fx, "d.jsonl")
	lib := fixture_path(fx, "lib.jsonl")
	testing.expect(t, write_file(doc, LIB_FILE_DOC))
	testing.expect(t, write_file(lib, lib_line("custom/rect")))
	h, h_err := host_make(false)
	assert(h_err == nil)
	h.fake_clock = true
	if !testing.expect(t, host_open_path(h, doc, {lib}), diag_text(h)) {
		host_free(h)
		return
	}
	defer host_free(h)
	host_resize(nil, h, HEADLESS_METRICS)
	log := Reload_Log{h = h}
	h.on_reloaded = Reloaded_Hook{data = &log, call = reload_log_hook}
	base := len(shape_defs(h))
	testing.expect(t, write_file(lib, strings.concatenate({lib_line("custom/rect"), lib_line("custom/extra")}, context.temp_allocator)))
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, log.calls, 1)
	testing.expect_value(t, log.counts[0], base + 1)
	testing.expect_value(t, log.epochs[0], h.binding.catalog_epoch)
}
