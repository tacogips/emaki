#+build darwin
#+test
package main

// File transaction tests on isolated generated fixtures under the Raven output directory (never smoke).

import "../editor"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

foreign import libc_test "system:System"

when ODIN_ARCH == .amd64 {
	READDIR_SYMBOL :: "readdir$INODE64"
} else {
	READDIR_SYMBOL :: "readdir"
}

Dirent :: struct {
	ino:     u64,
	seekoff: u64,
	reclen:  u16,
	namlen:  u16,
	kind:    u8,
	name:    [1024]u8,
}

@(default_calling_convention = "c")
foreign libc_test {
	@(link_name = "symlink")
	sys_symlink :: proc(target: cstring, path: cstring) -> c.int ---
	@(link_name = "link")
	sys_link :: proc(existing: cstring, path: cstring) -> c.int ---
	@(link_name = "unlink")
	sys_unlink :: proc(path: cstring) -> c.int ---
	@(link_name = "rename")
	sys_rename :: proc(from, to: cstring) -> c.int ---
	@(link_name = "opendir")
	sys_opendir :: proc(path: cstring) -> rawptr ---
	@(link_name = "closedir")
	sys_closedir :: proc(dir: rawptr) -> c.int ---
	@(link_name = READDIR_SYMBOL)
	sys_readdir :: proc(dir: rawptr) -> ^Dirent ---
	@(link_name = "chmod")
	sys_chmod :: proc(path: cstring, mode: u16) -> c.int ---
}

// Each test owns a newly created directory even under parallel execution.
fixture_dir :: proc() -> string {
	root := test_root()
	if root == "" {panic("could not resolve test output directory")}
	dir, err := os.make_directory_temp(root, "mac-file-test-*", context.temp_allocator)
	if err != nil {panic("could not create file test fixture")}
	return dir
}

fx_path :: proc(dir, name: string) -> string {
	return fmt.tprintf("%s/%s", dir, name)
}

fx_write :: proc(path: string, data: string, mode: u16 = 0o644) -> bool {
	cp := strings.clone_to_cstring(path, context.temp_allocator)
	fd := sys_open(cp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, c.int(mode))
	if fd < 0 {
		return false
	}
	defer sys_close(fd)
	off := 0
	for off < len(data) {
		n := sys_write(fd, raw_data(data[off:]), c.size_t(int(len(data)) - off))
		if n <= 0 {
			return false
		}
		off += int(n)
	}
	sys_chmod(cp, mode)
	return true
}

fx_overwrite :: proc(path: string, data: string) -> bool {
	cp := strings.clone_to_cstring(path, context.temp_allocator)
	sys_unlink(cp)
	return fx_write(path, data)
}

fx_read :: proc(path: string) -> (string, bool) {
	cp := strings.clone_to_cstring(path, context.temp_allocator)
	fd := sys_open(cp, O_RDONLY | O_CLOEXEC)
	if fd < 0 {
		return "", false
	}
	defer sys_close(fd)
	st: Stat
	if sys_fstat(fd, &st) != 0 {
		return "", false
	}
	buf := make([]u8, int(st.size), context.temp_allocator)
	got := 0
	for got < len(buf) {
		n := sys_read(fd, raw_data(buf[got:]), c.size_t(int(len(buf)) - got))
		if n <= 0 {
			return "", false
		}
		got += int(n)
	}
	return string(buf), true
}

fx_mode :: proc(path: string) -> u16 {
	cp := strings.clone_to_cstring(path, context.temp_allocator)
	fd := sys_open(cp, O_RDONLY | O_CLOEXEC)
	if fd < 0 {
		return 0
	}
	defer sys_close(fd)
	st: Stat
	sys_fstat(fd, &st)
	return st.mode & 0o7777
}

fx_names :: proc(dir: string) -> [dynamic]string {
	out := make([dynamic]string, 0, 8, context.temp_allocator)
	cp := strings.clone_to_cstring(dir, context.temp_allocator)
	d := sys_opendir(cp)
	if d == nil {
		return out
	}
	defer sys_closedir(d)
	for {
		e := sys_readdir(d)
		if e == nil {
			break
		}
		name := strings.clone_from_cstring(cstring(&e.name[0]), context.temp_allocator)
		if name != "." && name != ".." {
			append(&out, name)
		}
	}
	return out
}

opened :: proc(t: ^testing.T, fs: ^File_State, path: string) -> (data: string, ok: bool) {
	b, err := file_open(fs, path)
	if !testing.expectf(t, err == .None, "open: %v", err) {
		return "", false
	}
	return string(b), true
}

@(test)
test_split_path :: proc(t: ^testing.T) {
	d, b, ok := split_path("a/b/c.txt")
	testing.expect(t, ok && d == "a/b" && b == "c.txt")
	d, b, ok = split_path("c.txt")
	testing.expect(t, ok && d == "." && b == "c.txt")
	d, b, ok = split_path("/c.txt")
	testing.expect(t, ok && d == "/" && b == "c.txt")
	_, _, ok = split_path("a/")
	testing.expect(t, !ok)
	_, _, ok = split_path("")
	testing.expect(t, !ok)
	_, _, ok = split_path("a/..")
	testing.expect(t, !ok)
}

@(test)
test_open_rejections :: proc(t: ^testing.T) {
	dir := fixture_dir()
	bad := fx_path(dir, "bad.txt")
	testing.expect(t, fx_write(bad, "ok\xff"))
	fs: File_State
	_, err := file_open(&fs, bad)
	testing.expect_value(t, err, File_Error.Invalid_UTF8)
	testing.expect(t, !fs.has_path) // partial state released

	good := fx_path(dir, "good.txt")
	testing.expect(t, fx_write(good, "x"))
	link := fx_path(dir, "link.txt")
	testing.expect(t, sys_symlink(strings.clone_to_cstring("good.txt", context.temp_allocator), strings.clone_to_cstring(link, context.temp_allocator)) == 0)
	_, err = file_open(&fs, link)
	testing.expect_value(t, err, File_Error.Symlink)

	_, err = file_open(&fs, dir) // a directory
	testing.expect(t, err != .None)
	_, err = file_open(&fs, fx_path(dir, "missing.txt"))
	testing.expect_value(t, err, File_Error.Not_Found)
	_, err = file_open(&fs, fx_path(fx_path(dir, "nodir"), "x.txt"))
	testing.expect_value(t, err, File_Error.Parent)
}

@(test)
test_round_trip_preserves_bytes_and_mode :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	original := "\xEF\xBB\xBFa\r\nb\x00c\n"
	testing.expect(t, fx_write(p, original, 0o640))
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	testing.expect_value(t, data, original)
	next := "\xEF\xBB\xBFa\r\nB\x00c\n!"
	out := file_save(&fs, next, original)
	testing.expect_value(t, out.err, File_Error.None)
	got, rok := fx_read(p)
	testing.expect(t, rok)
	testing.expect_value(t, got, next)
	testing.expect_value(t, fx_mode(p), u16(0o640))
	names := fx_names(dir)
	testing.expect_value(t, len(names), 1) // no temporary left behind
	// a second save from the new baseline works and the refreshed identity is accepted
	out = file_save(&fs, "again", next)
	testing.expect_value(t, out.err, File_Error.None)
	got, _ = fx_read(p)
	testing.expect_value(t, got, "again")
}

@(test)
test_short_writes_are_completed :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	testing.expect(t, fx_write(p, "base"))
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	Calls :: struct {
		n: int,
	}
	calls: Calls
	fs.hooks.user = &calls
	fs.hooks.write = proc(user: rawptr, fd: c.int, buf: rawptr, n: int) -> int {
		(^Calls)(user).n += 1
		return int(sys_write(fd, buf, c.size_t(min(n, 3))))
	}
	next := "a longer document body"
	out := file_save(&fs, next, "base")
	testing.expect_value(t, out.err, File_Error.None)
	testing.expect(t, calls.n > 1)
	got, _ := fx_read(p)
	testing.expect_value(t, got, next)
}

@(test)
test_stale_baseline_with_matching_size_is_refused :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	testing.expect(t, fx_write(p, "aaaa"))
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	// Another writer replaces the content with the same size. The identity changes.
	testing.expect(t, fx_overwrite(p, "bbbb"))
	out := file_save(&fs, "mine", "aaaa")
	testing.expect_value(t, out.err, File_Error.External_Change)
	got, _ := fx_read(p)
	testing.expect_value(t, got, "bbbb")
	// Even if the identity were refreshed, the baseline bytes still differ.
	d, ident, rerr := read_destination(fs.dirfd, fs.base, context.allocator)
	testing.expect_value(t, rerr, File_Error.None)
	delete(d)
	fs.ident = ident
	out = file_save(&fs, "mine", "aaaa")
	testing.expect_value(t, out.err, File_Error.External_Change)
	got, _ = fx_read(p)
	testing.expect_value(t, got, "bbbb")
	testing.expect_value(t, len(fx_names(dir)), 1)
}

@(test)
test_missing_and_swapped_destination :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	testing.expect(t, fx_write(p, "one"))
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	other := fx_path(dir, "other.txt")
	testing.expect(t, fx_write(other, "one")) // identical bytes, different inode
	testing.expect(t, sys_rename(strings.clone_to_cstring(other, context.temp_allocator), strings.clone_to_cstring(p, context.temp_allocator)) == 0)
	out := file_save(&fs, "mine", "one")
	testing.expect_value(t, out.err, File_Error.External_Change)
	got, _ := fx_read(p)
	testing.expect_value(t, got, "one")
	testing.expect_value(t, sys_unlink(strings.clone_to_cstring(p, context.temp_allocator)), 0)
	out = file_save(&fs, "mine", "one")
	testing.expect_value(t, out.err, File_Error.External_Change)
	testing.expect_value(t, len(fx_names(dir)), 0)
}

@(test)
test_change_between_stage_and_rename_is_caught :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	testing.expect(t, fx_write(p, "one"))
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	Ctx :: struct {
		path: string,
	}
	ctx := Ctx{p}
	fs.hooks.user = &ctx
	fs.hooks.before_rename = proc(user: rawptr) {
		c := (^Ctx)(user)
		fx_overwrite(c.path, "two")
	}
	out := file_save(&fs, "mine", "one")
	testing.expect_value(t, out.err, File_Error.External_Change)
	got, _ := fx_read(p)
	testing.expect_value(t, got, "two")
	testing.expect_value(t, len(fx_names(dir)), 1) // only the owned temporary was removed
}

@(test)
test_rename_failure_leaves_destination :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	testing.expect(t, fx_write(p, "one"))
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	fs.hooks.fail_rename = true
	out := file_save(&fs, "mine", "one")
	testing.expect_value(t, out.err, File_Error.Io)
	got, _ := fx_read(p)
	testing.expect_value(t, got, "one")
	testing.expect_value(t, len(fx_names(dir)), 1)
	testing.expect(t, !fs.save_disabled)
	fs.hooks.fail_rename = false
	out = file_save(&fs, "mine", "one")
	testing.expect_value(t, out.err, File_Error.None) // an explicit retry works
}

@(test)
test_post_rename_failure_disables_saves :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	testing.expect(t, fx_write(p, "one"))
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	fs.hooks.fail_verify = true
	out := file_save(&fs, "mine", "one")
	testing.expect_value(t, out.err, File_Error.Post_Rename)
	testing.expect(t, fs.save_disabled)
	got, _ := fx_read(p)
	testing.expect_value(t, got, "mine") // replacement did happen
	fs.hooks.fail_verify = false
	out = file_save(&fs, "again", "mine")
	testing.expect_value(t, out.err, File_Error.Disabled)
	got, _ = fx_read(p)
	testing.expect_value(t, got, "mine")
}

@(test)
test_hard_link_is_unsupported_metadata :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	testing.expect(t, fx_write(p, "one"))
	// A second name for the inode would be silently detached by a rename replacement.
	testing.expect_value(
		t,
		sys_link(strings.clone_to_cstring(p, context.temp_allocator), strings.clone_to_cstring(fx_path(dir, "alias.txt"), context.temp_allocator)),
		0,
	)
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	out := file_save(&fs, "mine", "one")
	testing.expect_value(t, out.err, File_Error.Unsupported_Metadata)
	got, _ := fx_read(p)
	testing.expect_value(t, got, "one")
	testing.expect_value(t, len(fx_names(dir)), 2) // no temporary left behind
}

@(test)
test_special_mode_bits_are_unsupported_metadata :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	testing.expect(t, fx_write(p, "one", 0o644))
	// setgid (sticky is refused by macOS for ordinary users); skip when the platform
	// or the file's group does not allow the bit.
	if sys_chmod(strings.clone_to_cstring(p, context.temp_allocator), 0o2644) != 0 {
		return
	}
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	out := file_save(&fs, "mine", "one")
	testing.expect_value(t, out.err, File_Error.Unsupported_Metadata)
	got, _ := fx_read(p)
	testing.expect_value(t, got, "one")
	testing.expect_value(t, len(fx_names(dir)), 1)
}

@(test)
test_parent_directory_replacement_is_refused :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "sub/doc.txt")
	sub := fx_path(dir, "sub")
	testing.expect_value(t, sys_mkdir(strings.clone_to_cstring(sub, context.temp_allocator), 0o755), 0)
	testing.expect(t, fx_write(p, "one"))
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	moved := fx_path(dir, "moved")
	testing.expect_value(t, sys_rename(strings.clone_to_cstring(sub, context.temp_allocator), strings.clone_to_cstring(moved, context.temp_allocator)), 0)
	testing.expect_value(t, sys_mkdir(strings.clone_to_cstring(sub, context.temp_allocator), 0o755), 0)
	testing.expect(t, fx_write(p, "one")) // look-alike file in the replacement directory
	out := file_save(&fs, "mine", "one")
	testing.expect_value(t, out.err, File_Error.Parent)
	got, _ := fx_read(p)
	testing.expect_value(t, got, "one")
	got, _ = fx_read(fx_path(moved, "doc.txt"))
	testing.expect_value(t, got, "one")
}

@(test)
test_fsync_failure_leaves_destination :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	testing.expect(t, fx_write(p, "one"))
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	fs.hooks.fail_fsync = true
	out := file_save(&fs, "mine", "one")
	testing.expect_value(t, out.err, File_Error.Io)
	got, _ := fx_read(p)
	testing.expect_value(t, got, "one")
	testing.expect_value(t, len(fx_names(dir)), 1) // staged temporary removed
	testing.expect(t, !fs.save_disabled)
	fs.hooks.fail_fsync = false
	out = file_save(&fs, "mine", "one")
	testing.expect_value(t, out.err, File_Error.None)
}

@(test)
test_saved_mode_has_no_special_bits :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	testing.expect(t, fx_write(p, "one", 0o600))
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	out := file_save(&fs, "mine", "one")
	testing.expect_value(t, out.err, File_Error.None)
	testing.expect_value(t, fx_mode(p), u16(0o600))
}

@(test)
test_scratch_has_no_destination :: proc(t: ^testing.T) {
	fs: File_State
	fs.dirfd = -1
	out := file_save(&fs, "x", "")
	testing.expect_value(t, out.err, File_Error.No_Destination)
}

@(test)
test_replacement_keeps_group_and_flags :: proc(t: ^testing.T) {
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
		dir := fixture_dir()
		p := fx_path(dir, "doc.txt")
		testing.expect(t, fx_write(p, "one"))
		fs: File_State
		data, ok := opened(t, &fs, p)
		if !ok {
			return
		}
		defer file_state_destroy(&fs)
		defer delete(data)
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
		out := file_save(&fs, "mine", "one")
		testing.expect_value(t, out.err, c.want)
		testing.expect_value(t, fs.save_disabled, c.want == .Post_Rename)
		got, _ := fx_read(p)
		testing.expect_value(t, got, "mine" if c.want == .Post_Rename else "one")
		testing.expect_value(t, len(fx_names(dir)), 1) // only the destination remains
	}
	// A normal replacement still works.
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	testing.expect(t, fx_write(p, "one"))
	fs: File_State
	data, ok := opened(t, &fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&fs)
	defer delete(data)
	testing.expect_value(t, file_save(&fs, "mine", "one").err, File_Error.None)
}

// do_save rebuilds its message from the error class, so a leftover sibling needs its own path.
@(test)
test_save_reports_a_stranded_temporary :: proc(t: ^testing.T) {
	dir := fixture_dir()
	p := fx_path(dir, "doc.txt")
	if !testing.expect(t, fx_write(p, "one\n")) {
		return
	}
	h, herr := new(Host)
	if !testing.expectf(t, h != nil && herr == nil, "host allocation: %v", herr) {
		return
	}
	defer free(h)
	h.allocator = context.allocator
	if !testing.expect_value(t, editor.engine_init(&h.eng, "one\n", editor.config_default()), editor.Error.None) {
		return
	}
	defer editor.engine_destroy(&h.eng)
	data, ok := opened(t, &h.fs, p)
	if !ok {
		return
	}
	defer file_state_destroy(&h.fs)
	delete(data)
	h.path = p
	applied, ierr := editor.engine_insert_text(&h.eng, "x")
	if !testing.expect(t, applied && ierr == .None) {
		return
	}
	h.fs.hooks.fail_rename = true
	h.fs.hooks.fail_unlink = true
	testing.expect(t, do_save(h))
	testing.expectf(t, strings.contains(string(h.status[:h.status_len]), ".tmp"), "status %q", string(h.status[:h.status_len]))
	got, _ := fx_read(p)
	testing.expect_value(t, got, "one\n")
	testing.expect(t, h.dirty && !h.fs.save_disabled)
	testing.expect_value(t, len(fx_names(dir)), 2)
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
