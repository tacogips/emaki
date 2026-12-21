#+build darwin
// Package fixture is the synthetic host and the real temporary filesystem shared by the
// file_editor tests and the Quint replay driver. It never opens a dialog. Every callback
// returns a scripted value and records itself in the log.
package fixture

import "core:c"
import "core:strings"
import fe "../../../odin/file_editor"

foreign import libc "system:System"

O_RDONLY :: c.int(0x0000)
O_WRONLY :: c.int(0x0001)
O_CREAT :: c.int(0x0200)
O_TRUNC :: c.int(0x0400)
O_DIRECTORY :: c.int(0x100000)

Dirent :: struct {
	ino:    u64,
	seek:   u64,
	reclen: u16,
	namlen: u16,
	kind:   u8,
	name:   [1024]u8,
}

when ODIN_ARCH == .amd64 {
	READDIR_SYMBOL :: "readdir$INODE64"
} else {
	READDIR_SYMBOL :: "readdir"
}

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "mkdtemp")
	c_mkdtemp :: proc(template: [^]u8) -> cstring ---
	@(link_name = "getenv")
	c_getenv :: proc(name: cstring) -> cstring ---
	@(link_name = "open")
	c_open :: proc(path: cstring, flags: c.int, #c_vararg args: ..any) -> c.int ---
	@(link_name = "close")
	c_close :: proc(fd: c.int) -> c.int ---
	@(link_name = "read")
	c_read :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = "write")
	c_write :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = "ftruncate")
	c_ftruncate :: proc(fd: c.int, size: i64) -> c.int ---
	@(link_name = "unlink")
	c_unlink :: proc(path: cstring) -> c.int ---
	@(link_name = "rmdir")
	c_rmdir :: proc(path: cstring) -> c.int ---
	@(link_name = "mkdir")
	c_mkdir :: proc(path: cstring, mode: u16) -> c.int ---
	@(link_name = "symlink")
	c_symlink :: proc(target, link: cstring) -> c.int ---
	@(link_name = "link")
	c_link :: proc(existing, created: cstring) -> c.int ---
	@(link_name = "mkfifo")
	c_mkfifo :: proc(path: cstring, mode: u16) -> c.int ---
	@(link_name = "rename")
	c_rename :: proc(from, to: cstring) -> c.int ---
	@(link_name = "opendir")
	c_opendir :: proc(path: cstring) -> rawptr ---
	@(link_name = READDIR_SYMBOL)
	c_readdir :: proc(dir: rawptr) -> ^Dirent ---
	@(link_name = "closedir")
	c_closedir :: proc(dir: rawptr) -> c.int ---
	@(link_name = "realpath")
	c_realpath :: proc(path: cstring, out: [^]u8) -> cstring ---
}

// ---------------------------------------------------------------------------
// Filesystem helpers. Paths are plain strings, converted through a stack buffer.

@(private)
cpath :: proc(buf: []u8, path: string) -> cstring {
	n := min(len(path), len(buf) - 1)
	copy(buf[:n], path)
	buf[n] = 0
	return cstring(raw_data(buf))
}

// make_root creates a fresh private directory below TMPDIR and returns its resolved path.
make_root :: proc(allocator := context.allocator) -> (root: string, ok: bool) {
	base := string(c_getenv("TMPDIR")) if c_getenv("TMPDIR") != nil else "/tmp"
	tmpl: [1100]u8
	text := strings.concatenate({strings.trim_right(base, "/"), "/fe.XXXXXX"}, context.temp_allocator)
	copy(tmpl[:], text)
	if c_mkdtemp(raw_data(tmpl[:])) == nil {
		return "", false
	}
	resolved: [1100]u8
	if c_realpath(cstring(raw_data(tmpl[:])), raw_data(resolved[:])) == nil {
		return "", false
	}
	return strings.clone(string(cstring(raw_data(resolved[:]))), allocator), true
}

join :: proc(a, b: string, allocator := context.temp_allocator) -> string {
	return strings.concatenate({a, "/", b}, allocator)
}

put :: proc(root, rel: string, data: string) -> bool {
	buf: [1100]u8
	fd := c_open(cpath(buf[:], join(root, rel)), O_WRONLY | O_CREAT | O_TRUNC, c.int(0o644))
	if fd < 0 {
		return false
	}
	defer c_close(fd)
	off := 0
	for off < len(data) {
		remaining := len(data) - off
		n := c_write(fd, raw_data(data[off:]), c.size_t(remaining))
		if n <= 0 {
			return false
		}
		off += int(n)
	}
	return true
}

// put_sparse creates a file of `size` zero bytes without writing them.
put_sparse :: proc(root, rel: string, size: i64) -> bool {
	buf: [1100]u8
	fd := c_open(cpath(buf[:], join(root, rel)), O_WRONLY | O_CREAT | O_TRUNC, c.int(0o644))
	if fd < 0 {
		return false
	}
	defer c_close(fd)
	return c_ftruncate(fd, size) == 0
}

// get returns the bytes of a regular file, or ok = false when it cannot be read.
get :: proc(root, rel: string, allocator := context.temp_allocator) -> (data: string, ok: bool) {
	buf: [1100]u8
	fd := c_open(cpath(buf[:], join(root, rel)), O_RDONLY)
	if fd < 0 {
		return "", false
	}
	defer c_close(fd)
	out := make([dynamic]u8, 0, 64, allocator)
	chunk: [4096]u8
	for {
		n := c_read(fd, &chunk[0], len(chunk))
		if n < 0 {
			return "", false
		}
		if n == 0 {
			break
		}
		append(&out, ..chunk[:int(n)])
	}
	return string(out[:]), true
}

exists :: proc(root, rel: string) -> bool {
	buf: [1100]u8
	fd := c_open(cpath(buf[:], join(root, rel)), O_RDONLY | 0x100 | 0x4) // NOFOLLOW NONBLOCK
	if fd < 0 {
		return false
	}
	c_close(fd)
	return true
}

mkdir :: proc(root, rel: string) -> bool {
	buf: [1100]u8
	return c_mkdir(cpath(buf[:], join(root, rel)), 0o755) == 0
}

remove :: proc(root, rel: string) -> bool {
	buf: [1100]u8
	return c_unlink(cpath(buf[:], join(root, rel))) == 0
}

symlink :: proc(root, target, rel: string) -> bool {
	a, b: [1100]u8
	return c_symlink(cpath(a[:], target), cpath(b[:], join(root, rel))) == 0
}

hard_link :: proc(root, existing, rel: string) -> bool {
	a, b: [1100]u8
	return c_link(cpath(a[:], join(root, existing)), cpath(b[:], join(root, rel))) == 0
}

fifo :: proc(root, rel: string) -> bool {
	buf: [1100]u8
	return c_mkfifo(cpath(buf[:], join(root, rel)), 0o644) == 0
}

rename :: proc(root, from, to: string) -> bool {
	a, b: [1100]u8
	return c_rename(cpath(a[:], join(root, from)), cpath(b[:], join(root, to))) == 0
}

// names lists the entries of a directory (excluding . and ..) in sorted order.
names :: proc(root, rel: string, allocator := context.temp_allocator) -> []string {
	buf: [1100]u8
	path := root if rel == "" else join(root, rel)
	d := c_opendir(cpath(buf[:], path))
	out := make([dynamic]string, 0, 8, allocator)
	if d == nil {
		return out[:]
	}
	defer c_closedir(d)
	for {
		e := c_readdir(d)
		if e == nil {
			break
		}
		name := strings.clone(string(cstring(&e.name[0])), allocator)
		if name != "." && name != ".." {
			append(&out, name)
		}
	}
	for i in 1 ..< len(out) {
		for j := i; j > 0 && out[j - 1] > out[j]; j -= 1 {
			out[j - 1], out[j] = out[j], out[j - 1]
		}
	}
	return out[:]
}

// remove_tree deletes a directory and everything below it. Links are removed, not followed.
remove_tree :: proc(path: string) {
	buf: [1100]u8
	d := c_opendir(cpath(buf[:], path))
	if d != nil {
		list := make([dynamic]string, 0, 8, context.temp_allocator)
		kinds := make([dynamic]u8, 0, 8, context.temp_allocator)
		for {
			e := c_readdir(d)
			if e == nil {
				break
			}
			name := strings.clone(string(cstring(&e.name[0])), context.temp_allocator)
			if name != "." && name != ".." {
				append(&list, name)
				append(&kinds, e.kind)
			}
		}
		c_closedir(d)
		for name, i in list {
			child := join(path, name)
			if kinds[i] == 4 { 	// DT_DIR
				remove_tree(child)
			} else {
				c_unlink(cpath(buf[:], child))
			}
		}
	}
	c_rmdir(cpath(buf[:], path))
}

// ---------------------------------------------------------------------------
// Synthetic host

Fixture :: struct {
	log:         [dynamic]string,
	titles:      [dynamic]string,
	open_pick:   fe.Pick,
	save_pick:   fe.Pick,
	open_ok:     fe.Choice,
	save_ok:     fe.Choice,
	overwrite:   fe.Choice,
	discard:     fe.Choice,
	title_ok:    bool,
	// Optional hooks run inside the named callback, for reentry and interleaving tests.
	on_discard:  proc(f: ^Fixture),
	on_open_ok:  proc(f: ^Fixture),
	on_save_ok:  proc(f: ^Fixture),
	on_pick:     proc(f: ^Fixture),
	user:        rawptr,
}

fixture_init :: proc(f: ^Fixture) {
	f^ = {}
	f.title_ok = true
	f.open_ok, f.save_ok, f.overwrite, f.discard = .Accept, .Accept, .Accept, .Accept
}

fixture_destroy :: proc(f: ^Fixture) {
	for l in f.log {
		delete(l)
	}
	for t in f.titles {
		delete(t)
	}
	delete(f.log)
	delete(f.titles)
	f^ = {}
}

note :: proc(f: ^Fixture, parts: ..string) {
	append(&f.log, strings.concatenate(parts))
}

count :: proc(f: ^Fixture, entry: string) -> int {
	n := 0
	for l in f.log {
		if l == entry {
			n += 1
		}
	}
	return n
}

// calls joins the log with commas for compact whole-order comparison.
calls :: proc(f: ^Fixture) -> string {
	return strings.join(f.log[:], ",", context.temp_allocator)
}

clear_log :: proc(f: ^Fixture) {
	for l in f.log {
		delete(l)
	}
	clear(&f.log)
}

@(private)
cb_pick_open :: proc(user: rawptr) -> fe.Pick {
	f := (^Fixture)(user)
	note(f, "pick_open")
	if f.on_pick != nil {
		f.on_pick(f)
	}
	return f.open_pick
}

@(private)
cb_pick_save :: proc(user: rawptr, suggested: string) -> fe.Pick {
	f := (^Fixture)(user)
	note(f, "pick_save:", suggested)
	if f.on_pick != nil {
		f.on_pick(f)
	}
	return f.save_pick
}

@(private)
cb_open_ok :: proc(user: rawptr, path: string) -> fe.Choice {
	f := (^Fixture)(user)
	note(f, "confirm_open:", path)
	if f.on_open_ok != nil {
		f.on_open_ok(f)
	}
	return f.open_ok
}

@(private)
cb_save_ok :: proc(user: rawptr, path: string) -> fe.Choice {
	f := (^Fixture)(user)
	note(f, "confirm_save:", path)
	if f.on_save_ok != nil {
		f.on_save_ok(f)
	}
	return f.save_ok
}

@(private)
cb_overwrite :: proc(user: rawptr, path: string) -> fe.Choice {
	f := (^Fixture)(user)
	note(f, "confirm_overwrite:", path)
	return f.overwrite
}

@(private)
cb_discard :: proc(user: rawptr) -> fe.Choice {
	f := (^Fixture)(user)
	note(f, "confirm_discard")
	if f.on_discard != nil {
		f.on_discard(f)
	}
	return f.discard
}

@(private)
cb_title :: proc(user: rawptr, title: string) -> bool {
	f := (^Fixture)(user)
	append(&f.titles, strings.clone(title))
	return f.title_ok
}

host_of :: proc(f: ^Fixture) -> fe.Host {
	return fe.Host {
		user = f,
		pick_open_path = cb_pick_open,
		pick_save_path = cb_pick_save,
		confirm_open_path = cb_open_ok,
		confirm_save_path = cb_save_ok,
		confirm_overwrite = cb_overwrite,
		confirm_discard = cb_discard,
		set_title = cb_title,
	}
}

pick :: proc(path: string) -> fe.Pick {
	return fe.Pick{path = path, status = .Picked}
}

cancelled :: proc() -> fe.Pick {
	return fe.Pick{status = .Cancelled}
}
