#+test
#+build darwin
package emaki_drawing_window

// File-safety tests in disposable synthetic sandboxes below the Raven output directory. Nothing outside the
// sandbox is created, read or modified. Positive cases compare saved bytes and reopen the
// result independently; negative controls cover conflicts, links, special files, failed
// reads, injected faults and the absence of writes on load and close.

import "core:os"
import "core:strings"
import "core:testing"
import d "../drawing"
import c "../rich_codec"
import window "../../vendor/gekko/window"

EXPECTED_AFTER_SAVE_PREFIX :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"drawing-window-smoke-v1","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":1,"shapes":[{"fill":{"a":0.18,`
EXPECTED_AFTER_SAVE_SUFFIX :: `"kind":{"a":{"x":40,"y":48},"b":{"x":160,"y":112},"kind":"rect"},"stroke":{"a":1,"b":0.8156863,"g":0.7529412,"r":0.53333336},"strokeWidth":2.5}],"title":"Edit"},{"camera":{"panX":2,"panY":-4,"zoom":1.5},"id":2,"shapes":[],"title":"Keep"}]}`

// A sandbox holding the frozen fixture, unwritten by the host until an explicit Save.
fixture_sandbox :: proc(t: ^testing.T) -> (dir, path: string, ok: bool) {
	dir = sandbox_make()
	testing.expect(t, dir != "", "the sandbox directory is created below the Raven output directory")
	if dir == "" {
		return "", "", false
	}
	path = sandbox_path(dir, "fixture.json")
	ok = write_new(path, SMOKE_FIXTURE)
	testing.expect(t, ok, "the fixture is written")
	return
}

// The fixture bytes with `old` replaced in temporary storage. A missing token or refused
// storage is a setup failure: nothing may be written from the result.
substitute :: proc(t: ^testing.T, src, old, new: string) -> (string, bool) {
	out, changed := strings.replace(src, old, new, 1, context.temp_allocator)
	return out, testing.expect(t, changed, "setup: fixture substitution")
}

draw_one_rect :: proc(h: ^Host) {
	press_ctl(h, .Rect)
	drag_rect(h, 40, 48, 160, 112)
}

@(test)
test_file_edit_save_and_reopen :: proc(t: ^testing.T) {
	dir, path, ok := fixture_sandbox(t)
	if !ok {return}
	defer sandbox_remove(dir, "fixture.json")
	h, hok := host_make_file(path, false)
	testing.expect(t, hok)
	if !hok {return}
	defer host_free(h)
	// Loading wrote nothing and kept the first canvas live.
	got, _ := read_back(path)
	testing.expect_value(t, got, SMOKE_FIXTURE)
	testing.expect_value(t, len(shapes_of(h)), 0)
	testing.expect_value(t, host_canvas(h).id, u64(1))
	testing.expect(t, h.fs.has_path && h.lc.clean)
	// The Save button is disabled while clean.
	press_ctl(h, .Save)
	testing.expect(t, h.lc.baseline == 1)
	// Edit, then save with Cmd-S.
	draw_one_rect(h)
	testing.expect(t, !h.lc.clean && host_can_save(h))
	got, _ = read_back(path)
	testing.expect_value(t, got, SMOKE_FIXTURE)
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	testing.expect_value(t, status_text(h), "saved")
	testing.expect(t, h.lc.baseline == 2 && h.lc.clean)
	got, _ = read_back(path)
	testing.expect(t, strings.has_prefix(got, `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"drawing-window-smoke-v1","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":1,"shapes":[{"fill":{"a":0.18,`))
	testing.expect(t, strings.has_suffix(got, `{"camera":{"panX":2,"panY":-4,"zoom":1.5},"id":2,"shapes":[],"title":"Keep"}]}`))
	testing.expect(t, strings.contains(got, `"kind":{"a":{"x":40,"y":48},"b":{"x":160,"y":112},"kind":"rect"}`))
	testing.expect(t, strings.contains(got, `"strokeWidth":2.5}`))
	// Independent reopen: decode into a separate owner and compare fields.
	env: c.Doc_Envelope
	defer c.destroy(&env)
	testing.expect_value(t, c.decode(&env, got).code, c.Error.None)
	v := c.view(&env)
	testing.expect_value(t, len(v.canvases), 2)
	testing.expect_value(t, len(d.shapes(&v.canvases[0])), 1)
	testing.expect_value(t, v.canvases[1].title, "Keep")
	// A second edit and save advances again; the dirty state follows undo.
	press_ctl(h, .Undo)
	testing.expect(t, !h.lc.clean)
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	testing.expect(t, h.lc.baseline == 3 && h.lc.clean)
	reread, _ := read_back(path)
	testing.expect(t, reread == SMOKE_FIXTURE, "saving the undone document restores the original bytes")
	testing.expect_value(t, h.io_calls, 3)
}

// The smoke run's independent reopen, exercised over a private fixture without a window.
@(test)
test_file_smoke_reopen_helper :: proc(t: ^testing.T) {
	dir, path, ok := fixture_sandbox(t)
	if !ok {return}
	defer sandbox_remove(dir, "fixture.json")
	h, hok := host_make_file(path, false)
	testing.expect(t, hok)
	if !hok {return}
	defer host_free(h)
	draw_one_rect(h)
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	h.smoke.added_a, h.smoke.added_b = {40, 48}, {160, 112}
	testing.expect(t, smoke_reopen_ok(h))
	h.smoke.added_b = {161, 112}
	testing.expect(t, !smoke_reopen_ok(h), "a different rectangle is refused")
	h.smoke.added_b = {160, 112}
	got, _ := read_back(path)
	changed, made := substitute(t, got, "Keep", "Kept")
	if !made {return}
	testing.expect(t, overwrite(path, changed))
	testing.expect(t, !smoke_reopen_ok(h), "a file that is not the saved identity is refused")
}

@(test)
test_file_save_conflict_keeps_edits_and_disk :: proc(t: ^testing.T) {
	dir, path, ok := fixture_sandbox(t)
	if !ok {return}
	defer sandbox_remove(dir, "fixture.json")
	h, hok := host_make_file(path, false)
	if !hok {
		testing.expect(t, false)
		return
	}
	defer host_free(h)
	draw_one_rect(h)
	// A concurrent writer changes the file in place with identical size: same-size bytes.
	changed, made := substitute(t, SMOKE_FIXTURE, "Edit", "Edix")
	if !made {return}
	testing.expect(t, overwrite(path, changed))
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	got, _ := read_back(path)
	testing.expect_value(t, got, changed)
	testing.expect(t, !h.lc.clean && h.lc.baseline == 1 && !h.lc.save_off)
	testing.expect(t, strings.contains(status_text(h), "changed"), "the conflict is explained")
	testing.expect(t, h.lc.phase == .Live, "the editor stays open")
}

@(test)
test_file_save_faults_never_publish_a_baseline :: proc(t: ^testing.T) {
	dir, path, ok := fixture_sandbox(t)
	if !ok {return}
	defer sandbox_remove(dir, "fixture.json")
	h, hok := host_make_file(path, false)
	if !hok {
		testing.expect(t, false)
		return
	}
	defer host_free(h)
	draw_one_rect(h)
	h.fs.hooks.fail_fsync = true
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	got, _ := read_back(path)
	testing.expect_value(t, got, SMOKE_FIXTURE)
	testing.expect(t, !h.lc.clean && h.lc.baseline == 1 && !h.lc.save_off)
	h.fs.hooks.fail_fsync = false
	h.fs.hooks.fail_rename = true
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	got, _ = read_back(path)
	testing.expect_value(t, got, SMOKE_FIXTURE)
	testing.expect(t, !h.lc.clean && h.lc.baseline == 1)
	h.fs.hooks.fail_rename = false
	// A fault after the rename marks the disk uncertain, stays dirty and disables Save.
	h.fs.hooks.fail_verify = true
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	testing.expect(t, h.lc.save_off && !h.lc.clean && h.lc.baseline == 1)
	h.fs.hooks.fail_verify = false
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	testing.expect_value(t, lc_save_begin(&h.lc), Save_Auth.Disabled)
	ok2, why := lc_invariants(&h.lc)
	testing.expectf(t, ok2, "%s", why)
}

@(test)
test_file_failed_read_creates_and_writes_nothing :: proc(t: ^testing.T) {
	dir := sandbox_make()
	testing.expect(t, dir != "")
	if dir == "" {return}
	defer sandbox_remove(dir)
	missing := sandbox_path(dir, "absent.json")
	h, h_err := host_make(.File, false)
	assert(h_err == nil)
	defer host_free(h)
	testing.expect(t, !host_open_path(h, missing))
	testing.expect(t, .Doc not_in h.up && h.lc.phase == .Destroyed, "no document and no save authority")
	_, rok := read_back(missing)
	testing.expect(t, !rok, "a missing file is never created")
	// Garbage bytes are refused read-only as well, and stay byte for byte.
	bad := sandbox_path(dir, "bad.json")
	testing.expect(t, write_new(bad, "not a document"))
	defer sandbox_remove(dir, "bad.json")
	for ro in ([?]bool{false, true}) {
		hb, hb_err := host_make(.File, ro)
		assert(hb_err == nil)
		testing.expect(t, !host_open_path(hb, bad))
		testing.expect_value(t, hb.io_calls, 1)
		host_free(hb)
	}
	got, _ := read_back(bad)
	testing.expect_value(t, got, "not a document")
	// A lossy writable open is refused with the read-only hint; read-only opens it.
	lossy := sandbox_path(dir, "lossy.json")
	body, made := substitute(t, SMOKE_FIXTURE, `"zoom":1}`, `"zoom":1.0}`)
	if !made {return}
	testing.expect(t, write_new(lossy, body))
	defer sandbox_remove(dir, "lossy.json")
	hw, hw_err := host_make(.File, false)
	assert(hw_err == nil)
	testing.expect(t, !host_open_path(hw, lossy))
	testing.expect(t, strings.contains(diag_text(hw), "--read-only"))
	host_free(hw)
	hr, ok := host_make_file(lossy, true)
	testing.expect(t, ok)
	if ok {
		testing.expect(t, !hr.lc.editable)
		_ = key(hr, window.KEY_S, {.Command})
		testing.expect_value(t, hr.io_calls, 1)
		testing.expect(t, host_close_intent(hr))
		host_free(hr)
	}
	got, _ = read_back(lossy)
	testing.expect_value(t, got, body)
}

@(test)
test_file_open_rejects_links_and_special_files :: proc(t: ^testing.T) {
	dir, path, ok := fixture_sandbox(t)
	if !ok {return}
	link := sandbox_path(dir, "link.json")
	hard := sandbox_path(dir, "hard.json")
	fifo := sandbox_path(dir, "fifo")
	sub := sandbox_path(dir, "sub")
	via := sandbox_path(dir, "via")
	defer sandbox_remove(dir, "fixture.json", "link.json", "hard.json", "fifo", "via")
	testing.expect_value(t, sys_symlink(cstr("fixture.json"), cstr(link)), 0)
	fs: File_State
	data, err := file_open(&fs, link, context.allocator, false)
	testing.expect_value(t, err, File_Error.Symlink)
	testing.expect(t, data == nil)
	file_state_destroy(&fs)
	testing.expect_value(t, sys_mkfifo(cstr(fifo), 0o600), 0)
	_, err = file_open(&fs, fifo, context.allocator, false)
	testing.expect_value(t, err, File_Error.Not_Regular)
	file_state_destroy(&fs)
	// A symbolic link in the parent path is not traversed.
	testing.expect_value(t, sys_symlink(cstr("."), cstr(via)), 0)
	_, err = file_open(&fs, sandbox_path(via, "fixture.json"), context.allocator, false)
	testing.expect_value(t, err, File_Error.Parent)
	file_state_destroy(&fs)
	_ = sub
	// A hard link is refused for writing and allowed read-only.
	testing.expect_value(t, sys_link(cstr(path), cstr(hard)), 0)
	data, err = file_open(&fs, path, context.allocator, true)
	testing.expect_value(t, err, File_Error.Unsupported_Metadata)
	file_state_destroy(&fs)
	hh, hh_err := host_make(.File, false)
	assert(hh_err == nil)
	testing.expect(t, !host_open_path(hh, path))
	host_free(hh)
	data, err = file_open(&fs, path, context.allocator, false)
	testing.expect_value(t, err, File_Error.None)
	delete(data)
	file_state_destroy(&fs)
}

@(test)
test_file_ordinary_close_and_teardown_write_nothing :: proc(t: ^testing.T) {
	dir, path, ok := fixture_sandbox(t)
	if !ok {return}
	defer sandbox_remove(dir, "fixture.json")
	before := fs_ident_of(t, path)
	h, hok := host_make_file(path, false)
	if !hok {
		testing.expect(t, false)
		return
	}
	testing.expect(t, host_close_intent(h))
	host_free(h)
	after := fs_ident_of(t, path)
	testing.expect(t, before == after, "identity, size and times are unchanged after load and close")
	// A dirty session discarded explicitly never writes either.
	h2, hok2 := host_make_file(path, false)
	if !hok2 {
		testing.expect(t, false)
		return
	}
	h2.ask = proc(h: ^Host, can_save: bool) -> Close_Choice {return .Discard}
	draw_one_rect(h2)
	testing.expect(t, !host_close_intent(h2))
	host_run_decision(h2)
	testing.expect(t, h2.lc.phase == .Stopping)
	host_free(h2)
	testing.expect(t, fs_ident_of(t, path) == before)
	got, _ := read_back(path)
	testing.expect_value(t, got, SMOKE_FIXTURE)
}

fs_ident_of :: proc(t: ^testing.T, path: string) -> Ident {
	fs: File_State
	fs.dirfd = -1
	defer file_state_destroy(&fs)
	data, err := file_open(&fs, path, context.allocator, false)
	testing.expect_value(t, err, File_Error.None)
	delete(data)
	return fs.ident
}

@(test)
test_file_save_through_a_replaced_parent_is_refused :: proc(t: ^testing.T) {
	dir, path, ok := fixture_sandbox(t)
	if !ok {return}
	defer sandbox_remove(dir, "fixture.json")
	h, hok := host_make_file(path, false)
	if !hok {
		testing.expect(t, false)
		return
	}
	defer host_free(h)
	draw_one_rect(h)
	// Corrupt the retained parent identity: the guard must fail closed before any write.
	h.fs.dir_ident.ino += 1
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	got, _ := read_back(path)
	testing.expect_value(t, got, SMOKE_FIXTURE)
	testing.expect(t, !h.lc.clean && h.lc.baseline == 1)
}

@(test)
test_file_save_warns_about_a_stranded_temporary :: proc(t: ^testing.T) {
	dir, path, ok := fixture_sandbox(t)
	if !ok {return}
	// The leftovers carry random names: remove them before the directory.
	defer sandbox_remove(dir, "fixture.json")
	defer remove_temporaries(dir)
	h, hok := host_make_file(path, false)
	if !hok {
		testing.expect(t, false)
		return
	}
	defer host_free(h)
	draw_one_rect(h)
	h.fs.hooks.fail_unlink = true
	h.fs.hooks.fail_fsync = true
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	testing.expectf(t, strings.contains(status_text(h), ".tmp"), "I/O fault: %q", status_text(h))
	h.fs.hooks.fail_fsync = false
	changed, replaced := strings.replace(SMOKE_FIXTURE, "Edit", "Edix", 1, context.temp_allocator)
	if !testing.expect(t, replaced && changed != SMOKE_FIXTURE, "the outside edit differs from the fixture") {
		return
	}
	hook := Residue_Hook{path = path, body = changed}
	h.fs.hooks.user = &hook
	h.fs.hooks.before_rename = overwrite_hook
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	if !testing.expect(t, hook.written, "the hook overwrites the destination") {
		return
	}
	testing.expectf(t, strings.contains(status_text(h), ".tmp"), "second guard: %q", status_text(h))
	got, _ := read_back(path)
	testing.expect_value(t, got, changed)
	testing.expect_value(t, string(h.doc.raw), SMOKE_FIXTURE)
	testing.expect(t, !h.lc.clean && h.lc.baseline == 1 && !h.lc.save_off)
	testing.expect_value(t, remove_temporaries(dir), 2)
}

Residue_Hook :: struct {
	path, body: string,
	written:    bool,
}

overwrite_hook :: proc(user: rawptr) {
	hook := (^Residue_Hook)(user)
	hook.written = overwrite(hook.path, hook.body)
}

// Removes every file but the fixture and returns how many there were.
remove_temporaries :: proc(dir: string) -> (n: int) {
	infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		return -1
	}
	for info in infos {
		if info.name != "fixture.json" && os.remove(info.fullpath) == nil {
			n += 1
		}
	}
	return
}
