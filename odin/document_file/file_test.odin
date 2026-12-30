#+build darwin
#+test
package emaki_document_file

// The transaction under each named rule, over private fixtures below the Raven output directory: conflicts,
// short writes, injected failures, the disabled state, descriptors and residue.

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

LIMIT :: 1 << 20
OPEN_PARENT :: Policy{max_bytes = LIMIT}
STRICT :: Policy {
	max_bytes            = LIMIT,
	walk_parent_nofollow = true,
	require_dir_group    = true,
	verify_staged        = true,
	sync_before_verify   = true,
	metadata_text        = "strict metadata text",
}

// Open descriptors of this process. Tests run on one thread here (see the task).
descriptors :: proc() -> (n: int) {
	for fd in 0 ..< 256 {
		st: Stat
		if sys_fstat(c.int(fd), &st) == 0 {
			n += 1
		}
	}
	return
}

entries :: proc(dir: string) -> int {
	infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	return -1 if err != nil else len(infos)
}

contents :: proc(path: string) -> string {
	data, err := os.read_entire_file(path, context.temp_allocator)
	return "<unreadable>" if err != nil else string(data)
}

put :: proc(path, data: string) -> bool {
	return os.write_entire_file(path, transmute([]u8)data) == nil
}

sandbox :: proc(t: ^testing.T, name: string) -> (dir, path: string, ok: bool) {
	root := test_root()
	if !testing.expect(t, root != "") {return "", "", false}
	dir = fmt.tprintf("%s/document-file-%s-%d", root, name, sys_getpid())
	os.make_directory(dir)
	path = fmt.tprintf("%s/doc.txt", dir)
	ok = put(path, "one\n")
	testing.expect(t, ok, "the fixture is written")
	return
}

sandbox_done :: proc(dir: string) {
	os.remove(fmt.tprintf("%s/doc.txt", dir))
	os.remove(dir)
}

one_byte :: proc(user: rawptr, fd: c.int, buf: rawptr, n: int) -> int {
	return int(sys_write(fd, buf, 1))
}

no_progress :: proc(user: rawptr, fd: c.int, buf: rawptr, n: int) -> int {
	return 0
}

interfere :: proc(user: rawptr) {
	put((^string)(user)^, "other\n")
}

exercise :: proc(t: ^testing.T, policy: Policy, name: string) {
	dir, path, ok := sandbox(t, name)
	if !ok {
		return
	}
	defer sandbox_done(dir)
	before := descriptors()

	fs: File_State
	data, err := file_open(&fs, path, policy)
	testing.expect_value(t, err, File_Error.None)
	if err != .None {
		return
	}
	testing.expect_value(t, string(data), "one\n")
	delete(data)

	refused :: proc(t: ^testing.T, fs: ^File_State, dir, path: string, baseline: string, want: File_Error) {
		out := file_save(fs, "two\n", baseline)
		testing.expect_value(t, out.err, want)
		testing.expect_value(t, contents(path), "one\n")
		testing.expect_value(t, entries(dir), 1)
		testing.expect(t, !fs.save_disabled)
	}
	refused(t, &fs, dir, path, "stale\n", .External_Change)
	fs.hooks.write = no_progress
	refused(t, &fs, dir, path, "one\n", .Io)
	fs.hooks.write = nil
	fs.hooks.fail_fsync = true
	refused(t, &fs, dir, path, "one\n", .Io)
	fs.hooks.fail_fsync = false
	fs.hooks.fail_rename = true
	refused(t, &fs, dir, path, "one\n", .Io)
	fs.hooks.fail_rename = false

	// Short writes are completed and the new identity becomes the baseline.
	fs.hooks.write = one_byte
	testing.expect_value(t, file_save(&fs, "two\n", "one\n").err, File_Error.None)
	testing.expect_value(t, contents(path), "two\n")
	fs.hooks.write = nil

	// A change between staging and rename is caught by the second guard.
	target := path
	fs.hooks.before_rename = interfere
	fs.hooks.user = &target
	testing.expect_value(t, file_save(&fs, "three\n", "two\n").err, File_Error.External_Change)
	testing.expect_value(t, contents(path), "other\n")
	testing.expect_value(t, entries(dir), 1)
	fs.hooks.before_rename = nil

	// After an unverified replacement every further save is disabled.
	file_state_destroy(&fs)
	data, err = file_open(&fs, path, policy)
	testing.expect_value(t, err, File_Error.None)
	delete(data)
	fs.hooks.fail_verify = true
	testing.expect_value(t, file_save(&fs, "four\n", "other\n").err, File_Error.Post_Rename)
	testing.expect(t, fs.save_disabled)
	testing.expect_value(t, file_save(&fs, "five\n", "four\n").err, File_Error.Disabled)
	testing.expect_value(t, contents(path), "four\n")
	testing.expect_value(t, entries(dir), 1)

	file_state_destroy(&fs)
	testing.expect_value(t, descriptors(), before)
}

@(test)
test_parent_as_given_policy :: proc(t: ^testing.T) {
	exercise(t, OPEN_PARENT, "open")
}

@(test)
test_strict_policy :: proc(t: ^testing.T) {
	exercise(t, STRICT, "strict")
}

@(test)
test_policies_differ_where_named :: proc(t: ^testing.T) {
	dir, path, ok := sandbox(t, "differ")
	if !ok {
		return
	}
	defer sandbox_done(dir)
	before := descriptors()
	testing.expect_value(t, error_text(STRICT, .Unsupported_Metadata), "strict metadata text")
	testing.expect_value(t, error_text(OPEN_PARENT, .Unsupported_Metadata), file_error_text(.Unsupported_Metadata))

	// A parent reached through a symbolic link: followed as given, refused by the walk.
	link := fmt.tprintf("%s-link", dir)
	target := strings.concatenate({dir[strings.last_index_byte(dir, '/') + 1:]}, context.temp_allocator)
	testing.expect(t, os.symlink(target, link) == nil)
	defer os.remove(link)
	through := fmt.tprintf("%s/doc.txt", link)
	fs: File_State
	data, err := file_open(&fs, through, OPEN_PARENT)
	testing.expect_value(t, err, File_Error.None)
	delete(data)
	file_state_destroy(&fs)
	data, err = file_open(&fs, through, STRICT)
	testing.expect_value(t, err, File_Error.Parent)
	testing.expect(t, data == nil && !fs.has_path)

	// The size limit is the policy's own.
	data, err = file_open(&fs, path, Policy{max_bytes = 3})
	testing.expect_value(t, err, File_Error.Too_Large)
	testing.expect(t, data == nil && !fs.has_path)
	testing.expect_value(t, descriptors(), before)
}

// A rollback whose unlink fails keeps the primary error, says that the sibling may remain and
// leaves the destination, the baseline and the ability to save as they were.
exercise_residue :: proc(t: ^testing.T, policy: Policy, name: string) {
	dir, path, ok := sandbox(t, name)
	if !ok {
		return
	}
	defer sandbox_done(dir)
	before := descriptors()
	fs: File_State
	data, err := file_open(&fs, path, policy)
	testing.expect_value(t, err, File_Error.None)
	if err != .None {
		return
	}
	delete(data)

	// Returns after removing the leftover, which the transaction must not retry.
	stranded :: proc(t: ^testing.T, fs: ^File_State, out: Save_Outcome, want: File_Error, dir, path, disk: string) {
		testing.expect_value(t, out.err, want)
		testing.expect(t, out.residue, "the leftover is reported")
		testing.expectf(t, strings.contains(out.detail, ".tmp"), "the warning names the sibling: %q", out.detail)
		testing.expect(t, len(out.detail) <= 96, "the warning fits a host status line")
		testing.expect_value(t, contents(path), disk)
		testing.expect(t, !fs.save_disabled, "a failure before the rename blocks nothing")
		testing.expect_value(t, entries(dir), 2)
		infos, lerr := os.read_all_directory_by_path(dir, context.temp_allocator)
		testing.expect(t, lerr == nil)
		for info in infos {
			if info.name != "doc.txt" {
				testing.expect(t, os.remove(info.fullpath) == nil)
			}
		}
	}
	fs.hooks.fail_unlink = true
	fs.hooks.write = no_progress
	stranded(t, &fs, file_save(&fs, "two\n", "one\n"), .Io, dir, path, "one\n")
	fs.hooks.write = nil
	fs.hooks.fail_fsync = true
	stranded(t, &fs, file_save(&fs, "two\n", "one\n"), .Io, dir, path, "one\n")
	fs.hooks.fail_fsync = false
	fs.hooks.fail_rename = true
	stranded(t, &fs, file_save(&fs, "two\n", "one\n"), .Io, dir, path, "one\n")
	fs.hooks.fail_rename = false
	target := path
	fs.hooks.before_rename = interfere
	fs.hooks.user = &target
	stranded(t, &fs, file_save(&fs, "two\n", "one\n"), .External_Change, dir, path, "other\n")
	fs.hooks.before_rename = nil

	// A rollback that does remove its sibling reports nothing.
	fs.hooks.fail_unlink = false
	file_state_destroy(&fs)
	data, err = file_open(&fs, path, policy)
	testing.expect_value(t, err, File_Error.None)
	delete(data)
	fs.hooks.fail_rename = true
	out := file_save(&fs, "two\n", "other\n")
	testing.expect(t, out.err == .Io && !out.residue)
	testing.expect_value(t, entries(dir), 1)

	file_state_destroy(&fs)
	testing.expect_value(t, descriptors(), before)
}

@(test)
test_failed_rollback_is_reported :: proc(t: ^testing.T) {
	exercise_residue(t, OPEN_PARENT, "residue-open")
	exercise_residue(t, STRICT, "residue-strict")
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
