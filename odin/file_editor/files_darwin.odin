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

O_RDONLY :: c.int(0x0000)
O_WRONLY :: c.int(0x0001)
O_NONBLOCK :: c.int(0x0004)
O_NOFOLLOW :: c.int(0x0100)
O_CREAT :: c.int(0x0200)
O_EXCL :: c.int(0x0800)
O_DIRECTORY :: c.int(0x100000)
O_CLOEXEC :: c.int(0x1000000)
F_FULLFSYNC :: c.int(51)
F_DUPFD_CLOEXEC :: c.int(67)
RENAME_EXCL :: c.uint(0x4)
E_INTR :: c.int(4)
E_NOENT :: c.int(2)
E_EXIST :: c.int(17)
E_NOTDIR :: c.int(20)
E_NOTSUP :: c.int(45)
E_LOOP :: c.int(62)
S_IFMT :: u16(0o170000)
S_IFREG :: u16(0o100000)
S_IFDIR :: u16(0o040000)
ACL_TYPE_EXTENDED :: c.int(0x100)
PC_CASE_SENSITIVE :: c.int(11)

MAX_FILE_BYTES :: 1 << 28 // 256 MiB
MAX_PATH_BYTES :: 1023
MAX_NAME_BYTES :: 200 // leaves room for the staging prefix and suffix under NAME_MAX

@(private = "file")
Timespec :: struct {
	sec:  c.long,
	nsec: c.long,
}

// Darwin `struct stat` with 64-bit inodes.
@(private = "file")
Stat :: struct {
	dev:     i32,
	mode:    u16,
	nlink:   u16,
	ino:     u64,
	uid:     u32,
	gid:     u32,
	rdev:    i32,
	atim:    Timespec,
	mtim:    Timespec,
	ctim:    Timespec,
	btim:    Timespec,
	size:    i64,
	blocks:  i64,
	blksize: i32,
	flags:   u32,
	gen:     u32,
	lspare:  i32,
	qspare:  [2]i64,
}
#assert(size_of(Stat) == 144)

when ODIN_ARCH == .amd64 {
	FSTAT_SYMBOL :: "fstat$INODE64"
} else {
	FSTAT_SYMBOL :: "fstat"
}

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "os_unfair_lock_lock")
	sys_unfair_lock :: proc(lock: ^u32) ---
	@(link_name = "os_unfair_lock_unlock")
	sys_unfair_unlock :: proc(lock: ^u32) ---
	@(link_name = "open")
	sys_open :: proc(path: cstring, flags: c.int, #c_vararg args: ..any) -> c.int ---
	@(link_name = "openat")
	sys_openat :: proc(dirfd: c.int, path: cstring, flags: c.int, #c_vararg args: ..any) -> c.int ---
	@(link_name = "close")
	sys_close :: proc(fd: c.int) -> c.int ---
	@(link_name = "read")
	sys_read :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = "write")
	sys_write :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = "fsync")
	sys_fsync :: proc(fd: c.int) -> c.int ---
	@(link_name = "fcntl")
	sys_fcntl :: proc(fd: c.int, cmd: c.int, #c_vararg args: ..any) -> c.int ---
	@(link_name = "fchmod")
	sys_fchmod :: proc(fd: c.int, mode: u16) -> c.int ---
	@(link_name = "renameat")
	sys_renameat :: proc(from_fd: c.int, from: cstring, to_fd: c.int, to: cstring) -> c.int ---
	@(link_name = "renameatx_np")
	sys_renameatx :: proc(from_fd: c.int, from: cstring, to_fd: c.int, to: cstring, flags: c.uint) -> c.int ---
	@(link_name = "unlinkat")
	sys_unlinkat :: proc(fd: c.int, path: cstring, flags: c.int) -> c.int ---
	@(link_name = "flistxattr")
	sys_flistxattr :: proc(fd: c.int, names: rawptr, size: c.size_t, options: c.int) -> c.ssize_t ---
	@(link_name = "acl_get_fd_np")
	sys_acl_get_fd :: proc(fd: c.int, kind: c.int) -> rawptr ---
	@(link_name = "acl_free")
	sys_acl_free :: proc(obj: rawptr) -> c.int ---
	@(link_name = "fpathconf")
	sys_fpathconf :: proc(fd: c.int, name: c.int) -> c.long ---
	@(link_name = "geteuid")
	sys_geteuid :: proc() -> u32 ---
	@(link_name = "getpid")
	sys_getpid :: proc() -> c.int ---
	@(link_name = "arc4random_buf")
	sys_random :: proc(buf: rawptr, n: c.size_t) ---
	@(link_name = "__error")
	sys_errno_location :: proc() -> ^c.int ---
	@(link_name = FSTAT_SYMBOL)
	sys_fstat :: proc(fd: c.int, st: ^Stat) -> c.int ---
}

@(private = "file")
errno :: proc() -> c.int {
	return sys_errno_location()^
}

// Identity of one directory entry as observed through a descriptor.
@(private)
Ident :: struct {
	dev:   i32,
	ino:   u64,
	size:  i64,
	mtim:  [2]i64,
	ctim:  [2]i64,
	mode:  u16,
	uid:   u32,
	gid:   u32,
	flags: u32, // BSD file flags (UF_*, SF_*)
	nlink: u16,
}

@(private = "file")
ident_of :: proc(st: Stat) -> Ident {
	return Ident {
		st.dev,
		st.ino,
		st.size,
		{i64(st.mtim.sec), i64(st.mtim.nsec)},
		{i64(st.ctim.sec), i64(st.ctim.nsec)},
		st.mode,
		st.uid,
		st.gid,
		st.flags,
		st.nlink,
	}
}

@(private = "file")
is_regular :: proc(st: Stat) -> bool {
	return st.mode & S_IFMT == S_IFREG
}

@(private = "file")
dir_same :: proc(a, b: Ident) -> bool {
	return a.dev == b.dev && a.ino == b.ino
}

// ---------------------------------------------------------------------------
// Paths

// valid_component accepts one exact UTF-8 name: no NUL, no dot traversal.
@(private)
valid_component :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > MAX_NAME_BYTES || name == "." || name == ".." {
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
	switch errno() {
	case E_NOENT:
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
	fd = sys_open(to_cstr(buf[:], root), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
	if fd < 0 {
		return -1, .Not_Found
	}
	return fd, .None
}

@(private)
close_fd :: proc(fd: c.int) {
	if fd >= 0 {
		sys_close(fd)
	}
}

// open_parent walks every directory component below the root without following links.
// The returned descriptor is owned by the caller. `leaf` points into `leaf_buf`.
@(private = "file")
open_parent :: proc(root_fd: c.int, rel: string, leaf_buf: []u8) -> (dirfd: c.int, leaf: cstring, err: Error) {
	cur := sys_fcntl(root_fd, F_DUPFD_CLOEXEC, c.int(0))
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
			sys_close(cur)
			return -1, nil, .Invalid_Path
		}
		cbuf: [MAX_NAME_BYTES + 1]u8
		next := sys_openat(cur, to_cstr(cbuf[:], comp), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
		sys_close(cur)
		if next < 0 {
			return -1, nil, errno_error()
		}
		cur = next
	}
	if !valid_component(rest) {
		sys_close(cur)
		return -1, nil, .Invalid_Path
	}
	return cur, to_cstr(leaf_buf, rest), .None
}

// ---------------------------------------------------------------------------
// Probe and read

@(private)
Probe :: struct {
	exists: bool,
	ident:  Ident,
	dir:    Ident,
}

// probe_target records the parent and leaf identity. A missing leaf is not an error.
@(private)
probe_target :: proc(root_fd: c.int, rel: string) -> (p: Probe, err: Error) {
	leaf_buf: [MAX_NAME_BYTES + 1]u8
	dirfd, leaf, perr := open_parent(root_fd, rel, leaf_buf[:])
	if perr != .None {
		return {}, perr
	}
	defer sys_close(dirfd)
	dst: Stat
	if sys_fstat(dirfd, &dst) != 0 {
		return {}, .Io
	}
	p.dir = ident_of(dst)
	fd := sys_openat(dirfd, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
	if fd < 0 {
		switch errno() {
		case E_NOENT:
			return p, .None
		case E_LOOP:
			return {}, .Symlink
		}
		return {}, .Io
	}
	defer sys_close(fd)
	st: Stat
	if sys_fstat(fd, &st) != 0 {
		return {}, .Io
	}
	if !is_regular(st) {
		return {}, .Not_Regular
	}
	p.exists = true
	p.ident = ident_of(st)
	return p, .None
}

// probe_same compares what a confirmation must not change: the parent directory itself, not its
// times (an unrelated sibling moves them), whether the leaf exists and its full identity.
@(private)
probe_same :: proc(a, b: Probe) -> bool {
	return a.exists == b.exists && dir_same(a.dir, b.dir) && a.ident == b.ident
}

// same_destination reports whether saving to `rel`, probed as `cand`, may write the bound leaf
// `bound` below `bound_dir`. Spellings of one existing file share an inode. When neither entry
// exists, the names are compared under the directory's normalization and case rules. A probe error
// is not an absence, so then only the names can answer.
@(private)
same_destination :: proc(root_fd: c.int, rel: string, cand: Probe, bound: string, bound_dir: Ident) -> bool {
	if rel == bound {
		return true
	}
	cur, err := probe_target(root_fd, bound)
	known := err == .None
	if !dir_same(cand.dir, bound_dir) && !(known && dir_same(cand.dir, cur.dir)) {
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
	leaf_buf: [MAX_NAME_BYTES + 1]u8
	dirfd, _, err := open_parent(root_fd, rel, leaf_buf[:])
	if err != .None {
		return true
	}
	defer sys_close(dirfd)
	return sys_fpathconf(dirfd, PC_CASE_SENSITIVE) != 1
}

@(private = "file")
read_exact :: proc(fd: c.int, size: i64, allocator: runtime.Allocator) -> (data: []u8, err: Error) {
	if size < 0 || size > MAX_FILE_BYTES {
		return nil, .Too_Large
	}
	buf, aerr := make([]u8, int(size), allocator)
	if aerr != nil {
		return nil, .Allocation
	}
	total := int(size)
	got := 0
	for got < total {
		n := sys_read(fd, raw_data(buf[got:]), c.size_t(total - got))
		if n < 0 {
			if errno() == E_INTR {
				continue
			}
			delete(buf, allocator)
			return nil, .Read
		}
		if n == 0 {
			delete(buf, allocator)
			return nil, .Changed // shorter than its recorded size
		}
		got += int(n)
	}
	extra: [1]u8
	for {
		n := sys_read(fd, &extra[0], 1)
		if n < 0 && errno() == E_INTR {
			continue
		}
		if n != 0 {
			delete(buf, allocator)
			return nil, .Changed // grew while it was read
		}
		break
	}
	return buf, .None
}

// read_target reads the leaf only when parent and leaf still match the captured
// identities, both before and after the data. Contents are returned unvalidated.
@(private)
read_target :: proc(
	root_fd: c.int,
	rel: string,
	want_dir, want: Ident,
	allocator: runtime.Allocator,
) -> (
	data: []u8,
	err: Error,
) {
	leaf_buf: [MAX_NAME_BYTES + 1]u8
	dirfd, leaf, perr := open_parent(root_fd, rel, leaf_buf[:])
	if perr != .None {
		return nil, perr
	}
	defer sys_close(dirfd)
	dst: Stat
	if sys_fstat(dirfd, &dst) != 0 || !dir_same(ident_of(dst), want_dir) {
		return nil, .Replaced
	}
	fd := sys_openat(dirfd, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
	if fd < 0 {
		switch errno() {
		case E_NOENT:
			return nil, .Changed
		case E_LOOP:
			return nil, .Symlink
		}
		return nil, .Io
	}
	defer sys_close(fd)
	st1: Stat
	if sys_fstat(fd, &st1) != 0 {
		return nil, .Io
	}
	if !is_regular(st1) {
		return nil, .Not_Regular
	}
	if ident_of(st1) != want {
		return nil, .Changed
	}
	d, rerr := read_exact(fd, st1.size, allocator)
	if rerr != .None {
		return nil, rerr
	}
	st2: Stat
	if sys_fstat(fd, &st2) != 0 || ident_of(st2) != want {
		delete(d, allocator)
		return nil, .Changed
	}
	return d, .None
}

// ---------------------------------------------------------------------------
// Write

// Extended attributes that carry no user data may be dropped by a replacement.
@(private = "file")
xattr_allowed :: proc(name: string) -> bool {
	return name == "com.apple.provenance" || name == "com.apple.lastuseddate#PS"
}

@(private = "file")
metadata_supported :: proc(fd: c.int, st: Stat) -> bool {
	// File flags belong to the inode, so a replacement would drop them.
	if st.nlink != 1 || st.uid != sys_geteuid() || (st.mode & 0o7000) != 0 || st.flags != 0 {
		return false
	}
	buf: [4096]u8
	n := sys_flistxattr(fd, &buf[0], len(buf), 0)
	if n < 0 {
		if errno() != E_NOTSUP {
			return false
		}
	} else if n > 0 {
		names := string(buf[:int(n)])
		for len(names) > 0 {
			end := strings.index_byte(names, 0)
			if end < 0 || !xattr_allowed(names[:end]) {
				return false
			}
			names = names[end + 1:]
		}
	}
	if acl := sys_acl_get_fd(fd, ACL_TYPE_EXTENDED); acl != nil {
		sys_acl_free(acl)
		return false
	}
	return true
}

// Plan describes one publication. For a replacement `expect` is the identity captured
// at authorization and `expect_bytes` the bytes that must still be on disk. A creation
// has no expectations and relies on a no-replace rename.
@(private)
Plan :: struct {
	rel:          string,
	dir:          Ident,
	replace:      bool,
	expect:       Ident,
	expect_bytes: string,
}

@(private = "file")
guard :: proc(dirfd: c.int, leaf: cstring, p: Plan, f: ^Faults, allocator: runtime.Allocator) -> Error {
	pst: Stat
	if sys_fstat(dirfd, &pst) != 0 || !dir_same(ident_of(pst), p.dir) {
		return .Replaced
	}
	fd := sys_openat(dirfd, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
	if fd < 0 {
		return .Changed
	}
	defer sys_close(fd)
	st1: Stat
	if sys_fstat(fd, &st1) != 0 || !is_regular(st1) || ident_of(st1) != p.expect {
		return .Changed
	}
	if f.meta != nil {
		f.meta(f.user, .Existing, &st1.gid, &st1.flags)
	}
	if !metadata_supported(fd, st1) {
		return .Unsupported_Metadata
	}
	if i64(len(p.expect_bytes)) != st1.size {
		return .Changed
	}
	d, rerr := read_exact(fd, st1.size, allocator)
	if rerr != .None {
		return .Allocation if rerr == .Allocation else .Changed
	}
	defer delete(d, allocator)
	if string(d) != p.expect_bytes {
		return .Changed
	}
	st2: Stat
	if sys_fstat(fd, &st2) != 0 || ident_of(st2) != p.expect {
		return .Changed
	}
	return .None
}

@(private = "file")
write_all :: proc(f: ^Faults, fd: c.int, data: string) -> bool {
	off := 0
	for off < len(data) {
		remaining := len(data) - off
		n: int
		if f.write != nil {
			n = f.write(f.user, i32(fd), raw_data(data[off:]), remaining)
		} else {
			n = int(sys_write(fd, raw_data(data[off:]), c.size_t(remaining)))
		}
		if n < 0 {
			if errno() == E_INTR {
				continue
			}
			return false
		}
		if n == 0 {
			return false
		}
		off += n
	}
	return true
}

@(private = "file")
full_sync :: proc(f: ^Faults, fd: c.int) -> bool {
	if f.fail_fsync {
		return false
	}
	if sys_fcntl(fd, F_FULLFSYNC) == 0 {
		return true
	}
	return sys_fsync(fd) == 0
}

@(private = "file")
stage_name :: proc(leaf: string, buf: []u8) -> (name: cstring, ok: bool) {
	rnd: [8]u8
	sys_random(&rnd[0], len(rnd))
	hex := "0123456789abcdef"
	sb := strings.builder_from_bytes(buf)
	strings.write_string(&sb, ".")
	strings.write_string(&sb, leaf)
	strings.write_string(&sb, ".emaki-")
	pid := u32(sys_getpid())
	for i := 28; i >= 0; i -= 4 {
		strings.write_byte(&sb, hex[(pid >> uint(i)) & 0xF])
	}
	strings.write_byte(&sb, '-')
	for b in rnd {
		strings.write_byte(&sb, hex[b >> 4])
		strings.write_byte(&sb, hex[b & 0xF])
	}
	strings.write_string(&sb, ".tmp")
	if len(sb.buf) >= len(buf) {
		return nil, false
	}
	buf[len(sb.buf)] = 0
	return cstring(raw_data(buf)), true
}

// Rewalk the named path: an open descriptor alone can refer to a moved directory.
@(private)
named_parent_same :: proc(root_fd: c.int, rel: string, want: Ident) -> bool {
	buf: [MAX_NAME_BYTES + 1]u8
	fd, _, err := open_parent(root_fd, rel, buf[:])
	if err != .None {return false}
	defer sys_close(fd)
	st: Stat
	return sys_fstat(fd, &st) == 0 && dir_same(ident_of(st), want)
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
	ident: Ident,
	err: Error,
) {
	if len(data) > MAX_FILE_BYTES {
		return {}, .Too_Large
	}
	leaf_buf: [MAX_NAME_BYTES + 1]u8
	dirfd, leaf, perr := open_parent(root_fd, p.rel, leaf_buf[:])
	if perr != .None {
		return {}, perr
	}
	defer sys_close(dirfd)
	pst: Stat
	if sys_fstat(dirfd, &pst) != 0 || !dir_same(ident_of(pst), p.dir) {
		return {}, .Replaced
	}
	if p.replace {
		if g := guard(dirfd, leaf, p, f, allocator); g != .None {
			return {}, g
		}
	}
	mode: u16 = p.expect.mode & 0o777 if p.replace else 0o644
	name_buf: [256]u8
	tmp, tok := stage_name(string(leaf), name_buf[:])
	if !tok {
		return {}, .Invalid_Path
	}
	tfd := sys_openat(dirfd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, c.int(0o600))
	if tfd < 0 {
		return {}, .Write
	}
	cleanup :: proc(dirfd: c.int, tmp: cstring) {
		sys_unlinkat(dirfd, tmp, 0)
	}
	if f.fail_stage || !write_all(f, tfd, data) {
		sys_close(tfd)
		cleanup(dirfd, tmp)
		return {}, .Write
	}
	if sys_fchmod(tfd, mode) != 0 || !full_sync(f, tfd) {
		sys_close(tfd)
		cleanup(dirfd, tmp)
		return {}, .Write
	}
	tst: Stat
	if sys_fstat(tfd, &tst) != 0 {
		sys_close(tfd)
		cleanup(dirfd, tmp)
		return {}, .Write
	}
	if f.meta != nil {
		f.meta(f.user, .Staged, &tst.gid, &tst.flags)
	}
	// The sibling takes its group from the directory. Installing it must not change the group or flags.
	if p.replace && (tst.gid != p.expect.gid || tst.flags != 0) {
		sys_close(tfd)
		cleanup(dirfd, tmp)
		return {}, .Unsupported_Metadata
	}
	if sys_close(tfd) != 0 {
		cleanup(dirfd, tmp)
		return {}, .Write
	}
	if f.before_rename != nil {
		f.before_rename(f.user)
	}
	if p.replace {
		if g := guard(dirfd, leaf, p, f, allocator); g != .None {
			cleanup(dirfd, tmp)
			return {}, g
		}
		if !named_parent_same(root_fd, p.rel, p.dir) {
			cleanup(dirfd, tmp)
			return {}, .Replaced
		}
		if f.fail_rename || sys_renameat(dirfd, tmp, dirfd, leaf) != 0 {
			cleanup(dirfd, tmp)
			return {}, .Write
		}
	} else {
		if f.fail_rename {
			cleanup(dirfd, tmp)
			return {}, .Write
		}
		if !named_parent_same(root_fd, p.rel, p.dir) {
			cleanup(dirfd, tmp)
			return {}, .Replaced
		}
		if sys_renameatx(dirfd, tmp, dirfd, leaf, RENAME_EXCL) != 0 {
			e := errno()
			cleanup(dirfd, tmp)
			if e == E_EXIST {
				return {}, .Conflict
			}
			return {}, .Write
		}
	}
	// From here the destination may have changed on disk.
	if f.after_rename != nil {
		f.after_rename(f.user)
	}
	if f.fail_verify {
		return {}, .Post_Publish
	}
	vfd := sys_openat(dirfd, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
	if vfd < 0 {
		return {}, .Post_Publish
	}
	defer sys_close(vfd)
	vst: Stat
	if sys_fstat(vfd, &vst) != 0 || !is_regular(vst) || vst.dev != tst.dev || vst.ino != tst.ino {
		return {}, .Post_Publish
	}
	seen := vst
	if f.meta != nil {
		f.meta(f.user, .Published, &seen.gid, &seen.flags)
	}
	if seen.gid != tst.gid || seen.flags != tst.flags || seen.uid != tst.uid || seen.mode != tst.mode || seen.nlink != 1 {
		return {}, .Post_Publish
	}
	d, rerr := read_exact(vfd, vst.size, allocator)
	if rerr != .None {
		return {}, .Post_Publish
	}
	defer delete(d, allocator)
	vst2: Stat
	if string(d) != data || sys_fstat(vfd, &vst2) != 0 || ident_of(vst2) != ident_of(vst) {
		return {}, .Post_Publish
	}
	if !full_sync(f, dirfd) || !named_parent_same(root_fd, p.rel, p.dir) {
		return {}, .Post_Publish
	}
	return ident_of(vst2), .None
}
