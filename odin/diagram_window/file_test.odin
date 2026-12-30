#+build darwin
#+test
package emaki_diagram_window

// File safety: isolated fixture directories under the Raven output directory, real files, real descriptors.

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import window "../../vendor/gekko/window"

foreign import libc_t "system:System"

@(default_calling_convention = "c")
foreign libc_t {
	@(link_name = "symlink")
	sys_symlink :: proc(target: cstring, linkpath: cstring) -> c.int ---
	@(link_name = "link")
	sys_link :: proc(existing: cstring, newpath: cstring) -> c.int ---
	@(link_name = "unlink")
	sys_unlink :: proc(path: cstring) -> c.int ---
	@(link_name = "rmdir")
	sys_rmdir :: proc(path: cstring) -> c.int ---
	@(link_name = "rename")
	sys_rename :: proc(from: cstring, to: cstring) -> c.int ---
	@(link_name = "opendir")
	sys_opendir :: proc(path: cstring) -> rawptr ---
	@(link_name = "readdir")
	sys_readdir :: proc(dir: rawptr) -> rawptr ---
	@(link_name = "closedir")
	sys_closedir :: proc(dir: rawptr) -> c.int ---
}

O_TRUNC :: c.int(0x0400)
DIRENT_NAME_OFFSET :: 21 // struct dirent with 64-bit inodes: d_name

Fixture :: struct {
	dir: string, // allocated from the temp allocator
}

fixture_make :: proc(name: string) -> Fixture {
	root := test_root()
	if root == "" {panic("could not resolve test output directory")}
	dir := fmt.tprintf("%s/diagram-window-fixture-%s-%d", root, name, int(sys_getpid()))
	cdir := strings.clone_to_cstring(dir, context.temp_allocator)
	fx := Fixture{dir}
	fixture_clear(fx) // leftovers of an interrupted earlier run
	_ = sys_mkdir(cdir, 0o755)
	return fx
}

fixture_path :: proc(fx: Fixture, name: string) -> string {
	return fmt.tprintf("%s/%s", fx.dir, name)
}

cpath :: proc(s: string) -> cstring {
	return strings.clone_to_cstring(s, context.temp_allocator)
}

dir_entries :: proc(dir: string) -> [dynamic]string {
	out := make([dynamic]string, 0, 8, context.temp_allocator)
	d := sys_opendir(cpath(dir))
	if d == nil {
		return out
	}
	for {
		ent := sys_readdir(d)
		if ent == nil {
			break
		}
		name := string(cstring(&([^]u8)(ent)[DIRENT_NAME_OFFSET]))
		if name == "." || name == ".." {
			continue
		}
		copy_name, _ := strings.clone(name, context.temp_allocator)
		append(&out, copy_name)
	}
	sys_closedir(d)
	return out
}

fixture_clear :: proc(fx: Fixture) {
	for name in dir_entries(fx.dir) {
		p := cpath(fixture_path(fx, name))
		if sys_unlink(p) != 0 {
			_ = sys_rmdir(p)
		}
	}
}

fixture_destroy :: proc(fx: Fixture) {
	fixture_clear(fx)
	_ = sys_rmdir(cpath(fx.dir))
}

write_file :: proc(path: string, data: string) -> bool {
	fd := sys_open(cpath(path), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, c.int(0o644))
	if fd < 0 {
		return false
	}
	defer sys_close(fd)
	off := 0
	for off < len(data) {
		n := sys_write(fd, raw_data(data[off:]), c.size_t(len(data[off:])))
		if n <= 0 {
			return false
		}
		off += int(n)
	}
	return true
}

read_file :: proc(path: string) -> (data: string, ok: bool) {
	fd := sys_open(cpath(path), O_RDONLY | O_CLOEXEC)
	if fd < 0 {
		return "", false
	}
	defer sys_close(fd)
	st: Stat
	if sys_fstat(fd, &st) != 0 {
		return "", false
	}
	buf, err := read_exact(fd, st.size, context.temp_allocator)
	if err != .None {
		return "", false
	}
	return string(buf), true
}

entry_count :: proc(fx: Fixture) -> int {
	return len(dir_entries(fx.dir))
}

// Opens `path` into `fs`. Returns the exact bytes (temp allocated) the way the host keeps them.
open_fs :: proc(t: ^testing.T, fs: ^File_State, path: string) -> string {
	data, err := file_open(fs, path)
	if !testing.expect_value(t, err, File_Error.None) {
		return ""
	}
	s, _ := strings.clone(string(data), context.temp_allocator)
	delete(data)
	return s
}

@(test)
open_and_successive_saves_replace_atomically :: proc(t: ^testing.T) {
	fx := fixture_make("succ")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, "one\n"))
	fs: File_State
	defer file_state_destroy(&fs)
	disk := open_fs(t, &fs, path)
	testing.expect_value(t, disk, "one\n")
	out := file_save(&fs, "two\n", disk)
	testing.expect_value(t, out.err, File_Error.None)
	got, _ := read_file(path)
	testing.expect_value(t, got, "two\n")
	testing.expect_value(t, entry_count(fx), 1) // no temporary left
	out = file_save(&fs, "three three\n", "two\n") // the baseline is the last verified replacement
	testing.expect_value(t, out.err, File_Error.None)
	got, _ = read_file(path)
	testing.expect_value(t, got, "three three\n")
	testing.expect_value(t, entry_count(fx), 1)
}

@(test)
same_size_external_edit_is_a_conflict :: proc(t: ^testing.T) {
	fx := fixture_make("same")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, "aaaa\n"))
	fs: File_State
	defer file_state_destroy(&fs)
	disk := open_fs(t, &fs, path)
	testing.expect(t, write_file(path, "bbbb\n")) // same size, different bytes
	out := file_save(&fs, "mine\n", disk)
	testing.expect_value(t, out.err, File_Error.External_Change)
	got, _ := read_file(path)
	testing.expect_value(t, got, "bbbb\n")
	testing.expect_value(t, entry_count(fx), 1)
}

@(test)
inode_replacement_and_removal_are_conflicts :: proc(t: ^testing.T) {
	fx := fixture_make("inode")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	other := fixture_path(fx, "other")
	testing.expect(t, write_file(path, "same\n"))
	fs: File_State
	defer file_state_destroy(&fs)
	disk := open_fs(t, &fs, path)
	testing.expect(t, write_file(other, "same\n")) // identical bytes, new inode
	testing.expect_value(t, sys_rename(cpath(other), cpath(path)), c.int(0))
	out := file_save(&fs, "mine\n", disk)
	testing.expect_value(t, out.err, File_Error.External_Change)
	got, _ := read_file(path)
	testing.expect_value(t, got, "same\n")
	testing.expect_value(t, sys_unlink(cpath(path)), c.int(0))
	out = file_save(&fs, "mine\n", disk)
	testing.expect_value(t, out.err, File_Error.External_Change)
	_, exists := read_file(path)
	testing.expect(t, !exists, "a removed file is not recreated")
	testing.expect_value(t, entry_count(fx), 0)
}

@(test)
symlink_special_and_invalid_files_are_rejected_at_open :: proc(t: ^testing.T) {
	fx := fixture_make("kinds")
	defer fixture_destroy(fx)
	target := fixture_path(fx, "target")
	testing.expect(t, write_file(target, "x\n"))
	testing.expect_value(t, sys_symlink(cpath("target"), cpath(fixture_path(fx, "link"))), c.int(0))
	fs: File_State
	_, err := file_open(&fs, fixture_path(fx, "link"))
	testing.expect_value(t, err, File_Error.Symlink)
	file_state_destroy(&fs)
	testing.expect_value(t, sys_mkdir(cpath(fixture_path(fx, "sub")), 0o755), c.int(0))
	_, err = file_open(&fs, fixture_path(fx, "sub"))
	testing.expect_value(t, err, File_Error.Not_Regular)
	file_state_destroy(&fs)
	testing.expect(t, write_file(fixture_path(fx, "bad"), "\xff\xfe"))
	_, err = file_open(&fs, fixture_path(fx, "bad"))
	testing.expect_value(t, err, File_Error.Invalid_UTF8)
	file_state_destroy(&fs)
	_, err = file_open(&fs, fixture_path(fx, "missing"))
	testing.expect_value(t, err, File_Error.Not_Found)
	file_state_destroy(&fs)
	_, err = file_open(&fs, fixture_path(fx, "no-parent/missing"))
	testing.expect_value(t, err, File_Error.Parent)
	file_state_destroy(&fs)
}

@(test)
hard_links_are_refused_on_save :: proc(t: ^testing.T) {
	fx := fixture_make("hard")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, "x\n"))
	testing.expect_value(t, sys_link(cpath(path), cpath(fixture_path(fx, "twin"))), c.int(0))
	fs: File_State
	defer file_state_destroy(&fs)
	disk := open_fs(t, &fs, path)
	out := file_save(&fs, "y\n", disk)
	testing.expect_value(t, out.err, File_Error.Unsupported_Metadata)
	got, _ := read_file(path)
	testing.expect_value(t, got, "x\n")
	testing.expect_value(t, entry_count(fx), 2)
}

short_write :: proc(user: rawptr, fd: c.int, buf: rawptr, n: int) -> int {
	return int(sys_write(fd, buf, 1)) // one byte per call
}

@(test)
short_writes_are_completed :: proc(t: ^testing.T) {
	fx := fixture_make("short")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, "x\n"))
	fs: File_State
	defer file_state_destroy(&fs)
	disk := open_fs(t, &fs, path)
	fs.hooks.write = short_write
	out := file_save(&fs, "a longer replacement\n", disk)
	testing.expect_value(t, out.err, File_Error.None)
	got, _ := read_file(path)
	testing.expect_value(t, got, "a longer replacement\n")
}

@(test)
sync_and_rename_failures_leave_the_destination_untouched :: proc(t: ^testing.T) {
	fx := fixture_make("fail")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, "keep\n"))
	fs: File_State
	defer file_state_destroy(&fs)
	disk := open_fs(t, &fs, path)
	fs.hooks.fail_fsync = true
	out := file_save(&fs, "new\n", disk)
	testing.expect_value(t, out.err, File_Error.Io)
	fs.hooks.fail_fsync = false
	fs.hooks.fail_rename = true
	out = file_save(&fs, "new\n", disk)
	testing.expect_value(t, out.err, File_Error.Io)
	fs.hooks.fail_rename = false
	got, _ := read_file(path)
	testing.expect_value(t, got, "keep\n")
	testing.expect_value(t, entry_count(fx), 1) // only the owned temporaries were removed
	// A later save with the same baseline still works.
	out = file_save(&fs, "new\n", disk)
	testing.expect_value(t, out.err, File_Error.None)
}

touch_external :: proc(user: rawptr) {
	path := (^string)(user)^
	_ = write_file(path, "external!\n")
}

@(test)
second_guard_catches_a_change_before_the_rename :: proc(t: ^testing.T) {
	fx := fixture_make("guard2")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, "orig\n"))
	fs: File_State
	defer file_state_destroy(&fs)
	disk := open_fs(t, &fs, path)
	p := path
	fs.hooks.user = &p
	fs.hooks.before_rename = touch_external
	out := file_save(&fs, "mine\n", disk)
	testing.expect_value(t, out.err, File_Error.External_Change)
	got, _ := read_file(path)
	testing.expect_value(t, got, "external!\n")
	testing.expect_value(t, entry_count(fx), 1) // our temporary was cleaned up, nothing else touched
}

@(test)
uncertain_replacement_disables_further_saves :: proc(t: ^testing.T) {
	fx := fixture_make("uncertain")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, "orig\n"))
	fs: File_State
	defer file_state_destroy(&fs)
	disk := open_fs(t, &fs, path)
	fs.hooks.fail_verify = true
	out := file_save(&fs, "new\n", disk)
	testing.expect_value(t, out.err, File_Error.Post_Rename)
	testing.expect(t, fs.save_disabled)
	out = file_save(&fs, "newer\n", "new\n")
	testing.expect_value(t, out.err, File_Error.Disabled)
	got, _ := read_file(path)
	testing.expect_value(t, got, "new\n")
}

// ---- the host over a real file ---------------------------------------------------------------

JSONL_WITH_EXTRA :: `{"k":"doc","v":1,"id":"d","title":"図形","libraries":["flowchart"]}` + "\n" + `{"k":"el","id":"box","shape":"flowchart/rect","x":40,"y":40,"w":100,"h":100,"z":"a","style":{"fill":"#ff0000"},"extra":{"語":"検索"}}` + "\n"

host_over_file :: proc(t: ^testing.T, path: string, read_only := false) -> ^Host {
	h, h_err := host_make(read_only)
	assert(h_err == nil)
	if !testing.expect(t, host_open_path(h, path), diag_text(h)) {
		host_free(h)
		return nil
	}
	host_resize(nil, h, HEADLESS_METRICS)
	return h
}

@(test)
host_save_round_trips_and_undo_returns_to_clean :: proc(t: ^testing.T) {
	fx := fixture_make("hostsave")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, JSONL_WITH_EXTRA))
	h := host_over_file(t, path)
	if h == nil {return}
	defer host_free(h)
	testing.expect(t, h.lc.clean)
	original_canon, _ := strings.clone(h.canon, context.temp_allocator)
	drag_box(h, 90, 210)
	testing.expect(t, !h.lc.clean)
	// Nothing is written without an explicit save.
	got, _ := read_file(path)
	testing.expect_value(t, got, JSONL_WITH_EXTRA)
	testing.expect(t, press(h, window.KEY_S, {.Command}))
	got, _ = read_file(path)
	testing.expect(t, got != JSONL_WITH_EXTRA)
	testing.expect(t, strings.contains(got, "検索"), "unknown supported fields survive the round trip")
	testing.expect_value(t, got, h.disk)
	testing.expect_value(t, h.lc.baseline, u64(2))
	testing.expect(t, h.lc.clean)
	// Undo makes the document differ from the new baseline; saving again restores the content.
	testing.expect(t, press(h, window.KEY_Z, {.Command}))
	testing.expect(t, !h.lc.clean)
	testing.expect(t, press(h, window.KEY_S, {.Command}))
	got, _ = read_file(path)
	testing.expect_value(t, got, original_canon)
	testing.expect_value(t, h.lc.baseline, u64(3))
	testing.expect(t, h.lc.clean)
	testing.expect_value(t, entry_count(fx), 1)
	expect_lc(t, h, "saves")
}

@(test)
host_save_conflict_keeps_edits_and_baseline :: proc(t: ^testing.T) {
	fx := fixture_make("hostconflict")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, JSONL_WITH_EXTRA))
	h := host_over_file(t, path)
	if h == nil {return}
	defer host_free(h)
	drag_box(h, 90, 210)
	testing.expect(t, write_file(path, JSONL_WITH_EXTRA + "\n")) // another writer
	testing.expect(t, press(h, window.KEY_S, {.Command}))
	got, _ := read_file(path)
	testing.expect_value(t, got, JSONL_WITH_EXTRA + "\n")
	testing.expect_value(t, h.lc.baseline, u64(1))
	testing.expect_value(t, x_of(h, "box"), 160.0)
	testing.expect(t, !h.lc.clean)
	testing.expect_value(t, h.disk, JSONL_WITH_EXTRA)
	testing.expect_value(t, entry_count(fx), 1)
	testing.expect(t, !h.lc.save_off, "a conflict is recoverable")
}

@(test)
host_uncertain_replacement_disables_saving_until_reopen :: proc(t: ^testing.T) {
	fx := fixture_make("hostuncertain")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, JSONL_WITH_EXTRA))
	h := host_over_file(t, path)
	if h == nil {return}
	defer host_free(h)
	drag_box(h, 90, 210)
	h.fs.hooks.fail_verify = true
	testing.expect(t, press(h, window.KEY_S, {.Command}))
	testing.expect(t, h.lc.save_off)
	testing.expect_value(t, h.lc.baseline, u64(1))
	h.fs.hooks.fail_verify = false
	io0 := h.io_calls
	testing.expect(t, press(h, window.KEY_S, {.Command}))
	testing.expect_value(t, h.io_calls, io0) // the second attempt never reaches the file
	testing.expect_value(t, x_of(h, "box"), 160.0)
}

@(test)
host_read_only_and_close_never_write :: proc(t: ^testing.T) {
	fx := fixture_make("hostro")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, JSONL_WITH_EXTRA))
	h := host_over_file(t, path, true)
	if h == nil {return}
	drag_box(h, 90, 210)
	testing.expect(t, press(h, window.KEY_S, {.Command}))
	got, _ := read_file(path)
	testing.expect_value(t, got, JSONL_WITH_EXTRA)
	testing.expect_value(t, h.io_calls, 1) // only the open
	host_free(h)
	// An edited, unsaved writable host never writes at teardown either.
	h2 := host_over_file(t, path)
	if h2 == nil {return}
	drag_box(h2, 90, 210)
	lc_close(&h2.lc)
	host_free(h2)
	got, _ = read_file(path)
	testing.expect_value(t, got, JSONL_WITH_EXTRA)
}

@(test)
replacement_keeps_group_and_flags :: proc(t: ^testing.T) {
	Drift :: struct {
		phase: Meta_Phase,
		gid:   bool,
	}
	Case :: struct {
		phase: Meta_Phase,
		gid:   bool,
		want:  File_Error,
	}
	for c in ([]Case {
		{.Existing, false, .Unsupported_Metadata},
		{.Staged, true, .Unsupported_Metadata},
		{.Staged, false, .Unsupported_Metadata},
		{.Published, true, .Post_Rename},
		{.Published, false, .Post_Rename},
	}) {
		fx := fixture_make("meta")
		defer fixture_destroy(fx)
		path := fixture_path(fx, "a.jsonl")
		testing.expect(t, write_file(path, "one\n"))
		fs: File_State
		defer file_state_destroy(&fs)
		disk := open_fs(t, &fs, path)
		drift := Drift{c.phase, c.gid}
		fs.hooks.user = &drift
		fs.hooks.meta = proc(user: rawptr, phase: Meta_Phase, gid, flags: ^u32) {
			d := (^Drift)(user)
			if phase != d.phase {
				return
			}
			if d.gid {
				gid^ += 1
			} else {
				flags^ |= 0x8000 // UF_HIDDEN
			}
		}
		out := file_save(&fs, "mine\n", disk)
		testing.expect_value(t, out.err, c.want)
		testing.expect_value(t, fs.save_disabled, c.want == .Post_Rename)
		got, _ := read_file(path)
		testing.expect_value(t, got, "mine\n" if c.want == .Post_Rename else "one\n")
		testing.expect_value(t, entry_count(fx), 1)
	}
	// A normal replacement still works.
	fx := fixture_make("meta-ok")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, "one\n"))
	fs: File_State
	defer file_state_destroy(&fs)
	disk := open_fs(t, &fs, path)
	testing.expect_value(t, file_save(&fs, "mine\n", disk).err, File_Error.None)
}

@(test)
host_save_warns_about_a_stranded_temporary :: proc(t: ^testing.T) {
	fx := fixture_make("hostresidue")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, JSONL_WITH_EXTRA))
	h := host_over_file(t, path)
	if h == nil {return}
	defer host_free(h)
	drag_box(h, 90, 210)
	h.fs.hooks.fail_unlink = true
	h.fs.hooks.fail_fsync = true
	testing.expect(t, press(h, window.KEY_S, {.Command}))
	testing.expectf(t, strings.contains(string(h.save_fail[:h.save_fail_len]), ".tmp"), "I/O fault: %q", string(h.save_fail[:h.save_fail_len]))
	testing.expect_value(t, entry_count(fx), 2)
	h.fs.hooks.fail_fsync = false
	p := path
	h.fs.hooks.user = &p
	h.fs.hooks.before_rename = touch_external
	testing.expect(t, press(h, window.KEY_S, {.Command}))
	testing.expectf(t, strings.contains(string(h.save_fail[:h.save_fail_len]), ".tmp"), "second guard: %q", string(h.save_fail[:h.save_fail_len]))
	got, _ := read_file(path)
	testing.expect_value(t, got, "external!\n")
	testing.expect_value(t, h.disk, JSONL_WITH_EXTRA)
	testing.expect_value(t, h.lc.baseline, u64(1))
	testing.expect(t, !h.lc.clean && !h.lc.save_off)
	testing.expect_value(t, entry_count(fx), 3)
}

// The returned path belongs to the test's temporary allocator.
@(private = "file")
test_root :: proc() -> string {
	dir := os.get_env("RAVEN_OUTPUT_DIR", context.temp_allocator)
	if dir == "" {
		system, err := os.temp_directory(context.temp_allocator)
		if err != nil {return ""}
		dir = system
	}
	// Resolve links before handing the fixture to the no-follow file APIs.
	root, err := os.get_absolute_path(dir, context.temp_allocator)
	return "" if err != nil else root
}
