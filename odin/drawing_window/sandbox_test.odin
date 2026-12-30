#+test
#+build darwin
package emaki_drawing_window

// Test-only helpers for disposable synthetic sandboxes. Every file a test creates lives in
// a unique directory below the test output root. No test touches a path outside it.

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"

foreign import libc_extra "system:System"

@(default_calling_convention = "c")
foreign libc_extra {
	@(link_name = "symlink")
	sys_symlink :: proc(target: cstring, path: cstring) -> c.int ---
	@(link_name = "link")
	sys_link :: proc(existing: cstring, path: cstring) -> c.int ---
	@(link_name = "mkfifo")
	sys_mkfifo :: proc(path: cstring, mode: u16) -> c.int ---
	@(link_name = "unlink")
	sys_unlink :: proc(path: cstring) -> c.int ---
	@(link_name = "rmdir")
	sys_rmdir :: proc(path: cstring) -> c.int ---
}

O_TRUNC :: c.int(0x0400)

cstr :: proc(s: string) -> cstring {
	cs, _ := strings.clone_to_cstring(s, context.temp_allocator)
	return cs
}

// Creates a fresh 0700 sandbox directory and returns its resolved path (temp allocated).
sandbox_make :: proc() -> string {
	root := test_root()
	if root == "" {return ""}
	rnd: [4]u8
	sys_random(&rnd[0], len(rnd))
	dir := fmt.tprintf("%s/drawing-window-test-%02x%02x%02x%02x", root, rnd[0], rnd[1], rnd[2], rnd[3])
	if sys_mkdir(cstr(dir), 0o700) != 0 {
		return ""
	}
	return dir
}

sandbox_path :: proc(dir, name: string) -> string {
	return fmt.tprintf("%s/%s", dir, name)
}

// Creates a new file exclusively with the given mode and bytes.
write_new :: proc(path, data: string, mode: u16 = 0o600) -> bool {
	fd := sys_open(cstr(path), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, c.int(mode))
	if fd < 0 {
		return false
	}
	ok := true
	off := 0
	for off < len(data) {
		n := sys_write(fd, raw_data(data[off:]), c.size_t(int(len(data)) - off))
		if n <= 0 {
			ok = false
			break
		}
		off += int(n)
	}
	if sys_fchmod(fd, mode) != 0 {
		ok = false
	}
	sys_close(fd)
	return ok
}

// Overwrites an existing file in place (an uncooperative concurrent writer).
overwrite :: proc(path, data: string) -> bool {
	fd := sys_open(cstr(path), O_WRONLY | O_TRUNC | O_CLOEXEC)
	if fd < 0 {
		return false
	}
	ok := true
	off := 0
	for off < len(data) {
		n := sys_write(fd, raw_data(data[off:]), c.size_t(int(len(data)) - off))
		if n <= 0 {
			ok = false
			break
		}
		off += int(n)
	}
	sys_close(fd)
	return ok
}

// Independent read through the no-follow open path (temp allocated copy).
read_back :: proc(path: string) -> (string, bool) {
	fs: File_State
	fs.dirfd = -1
	defer file_state_destroy(&fs)
	data, err := file_open(&fs, path, context.allocator, false)
	if err != .None {
		return "", false
	}
	defer delete(data)
	s, aerr := strings.clone(string(data), context.temp_allocator)
	return s, aerr == nil
}

sandbox_remove :: proc(dir: string, names: ..string) {
	for n in names {
		_ = sys_unlink(cstr(sandbox_path(dir, n)))
	}
	_ = sys_rmdir(cstr(dir))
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
