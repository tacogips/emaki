#+build darwin
package file_editor

// Confined Darwin file IO. Every path is a relative, exact component list below a
// retained root descriptor. Parents are walked with O_NOFOLLOW directory opens, so no
// link can redirect an operation. Nothing here decides authorization. The session
// supplies identities captured from earlier probes and this layer only compares them.

import "base:runtime"
import "core:c"
import "core:strings"
import "core:unicode/utf8"
import df "../document_file"

foreign import libc "system:System"

// Darwin os_unfair_lock is a zero-initialized uint32_t (OS_UNFAIR_LOCK_INIT).
// The lock protects issuance across all sessions, including reused storage.
@(private = "file")
ticket_lock: u32
@(private = "file")
ticket_serial: u64

@(private)
next_save_ticket :: proc() -> u64 {
	sys_unfair_lock(&ticket_lock)
	defer sys_unfair_unlock(&ticket_lock)
	if ticket_serial == max(u64) {return 0}
	ticket_serial += 1
	return ticket_serial
}

F_DUPFD_CLOEXEC :: c.int(67)
E_NOTDIR :: c.int(20)
E_LOOP :: c.int(62)
PC_CASE_SENSITIVE :: c.int(11)

MAX_FILE_BYTES :: 1 << 28 // 256 MiB
MAX_PATH_BYTES :: 1023

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "os_unfair_lock_lock")
	sys_unfair_lock :: proc(lock: ^u32) ---
	@(link_name = "os_unfair_lock_unlock")
	sys_unfair_unlock :: proc(lock: ^u32) ---
	@(link_name = "fpathconf")
	sys_fpathconf :: proc(fd: c.int, name: c.int) -> c.long ---
}

// ---------------------------------------------------------------------------
// Paths

// valid_component accepts one exact UTF-8 name: no NUL, no dot traversal.
@(private)
valid_component :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > df.MAX_NAME_BYTES || name == "." || name == ".." {
		return false
	}
	if !utf8.valid_string(name) || strings.contains_rune(name, 0) {
		return false
	}
	return !strings.contains_rune(name, '/')
}

// rel_path confines `abs` to `root`. The result borrows `abs`. A prefix lookalike such
// as /rootx fails because the separator after the root is required.
@(private)
rel_path :: proc(root, abs: string) -> (rel: string, err: Error) {
	if len(abs) == 0 || abs[0] != '/' || len(abs) > MAX_PATH_BYTES || strings.contains_rune(abs, 0) {
		return "", .Invalid_Path
	}
	if !utf8.valid_string(abs) {
		return "", .Invalid_Path
	}
	if root == "/" {
		rel = abs[1:]
	} else {
		if len(abs) <= len(root) + 1 || !strings.has_prefix(abs, root) || abs[len(root)] != '/' {
			return "", .Not_Permitted
		}
		rel = abs[len(root) + 1:]
	}
	rest := rel
	for len(rest) > 0 {
		i := strings.index_byte(rest, '/')
		comp := rest if i < 0 else rest[:i]
		if !valid_component(comp) {
			return "", .Invalid_Path
		}
		if i < 0 {
			break
		}
		rest = rest[i + 1:]
		if len(rest) == 0 {
			return "", .Invalid_Path // trailing separator names a directory
		}
	}
	if len(rel) == 0 {
		return "", .Invalid_Path
	}
	return rel, .None
}

@(private = "file")
to_cstr :: proc(buf: []u8, s: string) -> cstring {
	copy(buf, s)
	buf[len(s)] = 0
	return cstring(raw_data(buf))
}

@(private = "file")
errno_error :: proc() -> Error {
	switch df.errno() {
	case df.E_NOENT:
		return .Not_Found
	case E_LOOP, E_NOTDIR:
		return .Alias
	}
	return .Io
}

// open_root retains a descriptor for the trusted absolute directory.
@(private)
open_root :: proc(root: string) -> (fd: c.int, err: Error) {
	if len(root) == 0 || root[0] != '/' || len(root) > MAX_PATH_BYTES || strings.contains_rune(root, 0) {
		return -1, .Invalid_Path
	}
	buf: [MAX_PATH_BYTES + 1]u8
	fd = df.sys_open(to_cstr(buf[:], root), df.O_RDONLY | df.O_DIRECTORY | df.O_CLOEXEC)
	if fd < 0 {
		return -1, .Not_Found
	}
	return fd, .None
}

@(private)
close_fd :: proc(fd: c.int) {
	if fd >= 0 {
		df.sys_close(fd)
	}
}

// open_parent walks every directory component below the root without following links.
// The returned descriptor is owned by the caller. `leaf` points into `leaf_buf`.
@(private = "file")
open_parent :: proc(root_fd: c.int, rel: string, leaf_buf: []u8) -> (dirfd: c.int, leaf: cstring, err: Error) {
	cur := df.sys_fcntl(root_fd, F_DUPFD_CLOEXEC, c.int(0))
	if cur < 0 {
		return -1, nil, .Io
	}
	rest := rel
	for {
		i := strings.index_byte(rest, '/')
		if i < 0 {
			break
		}
		comp := rest[:i]
		rest = rest[i + 1:]
		if !valid_component(comp) {
			df.sys_close(cur)
			return -1, nil, .Invalid_Path
		}
		cbuf: [df.MAX_NAME_BYTES + 1]u8
		next := df.sys_openat(cur, to_cstr(cbuf[:], comp), df.O_RDONLY | df.O_DIRECTORY | df.O_NOFOLLOW | df.O_CLOEXEC)
		df.sys_close(cur)
		if next < 0 {
			return -1, nil, errno_error()
		}
		cur = next
	}
	if !valid_component(rest) {
		df.sys_close(cur)
		return -1, nil, .Invalid_Path
	}
	return cur, to_cstr(leaf_buf, rest), .None
}

// ---------------------------------------------------------------------------
// Probe and read

@(private)
Probe :: struct {
	exists: bool,
	ident:  df.Ident,
	dir:    df.Ident,
}

// probe_target records the parent and leaf identity. A missing leaf is not an error.
@(private)
probe_target :: proc(root_fd: c.int, rel: string) -> (p: Probe, err: Error) {
	leaf_buf: [df.MAX_NAME_BYTES + 1]u8
	dirfd, leaf, perr := open_parent(root_fd, rel, leaf_buf[:])
	if perr != .None {
		return {}, perr
	}
	defer df.sys_close(dirfd)
	dst: df.Stat
	if df.sys_fstat(dirfd, &dst) != 0 {
		return {}, .Io
	}
	p.dir = df.ident_of(dst)
	fd := df.sys_openat(dirfd, leaf, df.O_RDONLY | df.O_NOFOLLOW | df.O_NONBLOCK | df.O_CLOEXEC)
	if fd < 0 {
		switch df.errno() {
		case df.E_NOENT:
			return p, .None
		case E_LOOP:
			return {}, .Symlink
		}
		return {}, .Io
	}
	defer df.sys_close(fd)
	st: df.Stat
	if df.sys_fstat(fd, &st) != 0 {
		return {}, .Io
	}
	if !df.is_regular(st) {
		return {}, .Not_Regular
	}
	p.exists = true
	p.ident = df.ident_of(st)
	return p, .None
}

// probe_same compares what a confirmation must not change: the parent directory itself, not its
// times (an unrelated sibling moves them), whether the leaf exists and its full identity.
@(private)
probe_same :: proc(a, b: Probe) -> bool {
	return a.exists == b.exists && df.dir_same(a.dir, b.dir) && a.ident == b.ident
}

// same_destination reports whether saving to `rel`, probed as `cand`, may write the bound leaf
// `bound` below `bound_dir`. Spellings of one existing file share an inode. When neither entry
// exists, the names are compared under the directory's normalization and case rules. A probe error
// is not an absence, so then only the names can answer.
@(private)
same_destination :: proc(root_fd: c.int, rel: string, cand: Probe, bound: string, bound_dir: df.Ident) -> bool {
	if rel == bound {
		return true
	}
	cur, err := probe_target(root_fd, bound)
	known := err == .None
	if !df.dir_same(cand.dir, bound_dir) && !(known && df.dir_same(cand.dir, cur.dir)) {
		return false
	}
	if known && cur.exists {
		return cand.exists && cand.ident.dev == cur.ident.dev && cand.ident.ino == cur.ident.ino
	}
	if known && cand.exists {
		return false
	}
	a, b := rel[strings.last_index_byte(rel, '/') + 1:], bound[strings.last_index_byte(bound, '/') + 1:]
	return names_equivalent(a, b, folds_case(root_fd, rel))
}

// Whether the directory of `rel` ignores case. A volume that cannot say is taken to ignore it.
@(private = "file")
folds_case :: proc(root_fd: c.int, rel: string) -> bool {
	leaf_buf: [df.MAX_NAME_BYTES + 1]u8
	dirfd, _, err := open_parent(root_fd, rel, leaf_buf[:])
	if err != .None {
		return true
	}
	defer df.sys_close(dirfd)
	return sys_fpathconf(dirfd, PC_CASE_SENSITIVE) != 1
}

// read_target reads the leaf only when parent and leaf still match the captured
// identities, both before and after the data. Contents are returned unvalidated.
@(private)
read_target :: proc(
	root_fd: c.int,
	rel: string,
	want_dir, want: df.Ident,
	allocator: runtime.Allocator,
) -> (
	data: []u8,
	err: Error,
) {
	leaf_buf: [df.MAX_NAME_BYTES + 1]u8
	dirfd, leaf, perr := open_parent(root_fd, rel, leaf_buf[:])
	if perr != .None {
		return nil, perr
	}
	defer df.sys_close(dirfd)
	dst: df.Stat
	if df.sys_fstat(dirfd, &dst) != 0 || !df.dir_same(df.ident_of(dst), want_dir) {
		return nil, .Replaced
	}
	fd := df.sys_openat(dirfd, leaf, df.O_RDONLY | df.O_NOFOLLOW | df.O_NONBLOCK | df.O_CLOEXEC)
	if fd < 0 {
		switch df.errno() {
		case df.E_NOENT:
			return nil, .Changed
		case E_LOOP:
			return nil, .Symlink
		}
		return nil, .Io
	}
	defer df.sys_close(fd)
	st1: df.Stat
	if df.sys_fstat(fd, &st1) != 0 {
		return nil, .Io
	}
	if !df.is_regular(st1) {
		return nil, .Not_Regular
	}
	if df.ident_of(st1) != want {
		return nil, .Changed
	}
	d, rerr := df.read_exact(fd, st1.size, MAX_FILE_BYTES, allocator)
	if rerr != .None {
		#partial switch rerr {
		case .Too_Large: return nil, .Too_Large
		case .Allocation: return nil, .Allocation
		case .Io: return nil, .Read
		}
		return nil, .Changed
	}
	st2: df.Stat
	if df.sys_fstat(fd, &st2) != 0 || df.ident_of(st2) != want {
		delete(d, allocator)
		return nil, .Changed
	}
	return d, .None
}

// ---------------------------------------------------------------------------
// Write

// Plan describes one publication. For a replacement `expect` is the identity captured
// at authorization and `expect_bytes` the bytes that must still be on disk. A creation
// has no expectations and relies on a no-replace rename.
@(private)
Plan :: struct {
	rel:          string,
	dir:          df.Ident,
	replace:      bool,
	expect:       df.Ident,
	expect_bytes: string,
}

// Rewalk the named path: an open descriptor alone can refer to a moved directory.
@(private)
named_parent_same :: proc(root_fd: c.int, rel: string, want: df.Ident) -> bool {
	buf: [df.MAX_NAME_BYTES + 1]u8
	fd, _, err := open_parent(root_fd, rel, buf[:])
	if err != .None {return false}
	defer df.sys_close(fd)
	st: df.Stat
	return df.sys_fstat(fd, &st) == 0 && df.dir_same(df.ident_of(st), want)
}

// publish_target stages the bytes beside the destination and publishes them. Before the
// rename any failure leaves the destination unchanged and removes only this call's
// staging entry. After the rename any failure is .Post_Publish.
@(private)
publish_target :: proc(
	root_fd: c.int,
	p: Plan,
	data: string,
	f: ^Faults,
	allocator: runtime.Allocator,
) -> (
	ident: df.Ident,
	err: Error,
) {
	if len(data) > MAX_FILE_BYTES {
		return {}, .Too_Large
	}
	leaf_buf: [df.MAX_NAME_BYTES + 1]u8
	dirfd, leaf, perr := open_parent(root_fd, p.rel, leaf_buf[:])
	if perr != .None {
		return {}, perr
	}
	defer df.sys_close(dirfd)
	// lifetime: the root is borrowed from the session; the parent descriptor and the
	// leaf buffer stay live through publication, as does the callback's stack context.
	Parent_Walk :: struct {
		root_fd:  c.int,
		rel:      string,
		expected: df.Ident,
	}
	walk := Parent_Walk{root_fd, p.rel, p.dir}
	out := df.publish({
		dirfd = dirfd, leaf = leaf, parent = p.dir, expected = p.expect, baseline = p.expect_bytes,
		max_bytes = MAX_FILE_BYTES, create = !p.replace, order = .Confined,
		parent_data = &walk,
		named_parent_same = proc(user: rawptr) -> bool {
			w := (^Parent_Walk)(user)
			return named_parent_same(w.root_fd, w.rel, w.expected)
		},
	}, data, f, allocator)
	switch out.failure {
	case .None: return out.ident, .None
	case .Parent: return {}, .Replaced
	case .Changed: return {}, .Changed
	case .Allocation: return {}, .Allocation
	case .Metadata, .Group_Flags, .Staged_Metadata: return {}, .Unsupported_Metadata
	case .Name: return {}, .Invalid_Path
	case .Conflict: return {}, .Conflict
	case .Post_Rename: return {}, .Post_Publish
	case .Create, .Write, .Sync, .Inspect, .Close, .Staged_Open, .Staged_Bytes, .Rename:
		return {}, .Write
	}
	return {}, .Write
}
