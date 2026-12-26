#+build darwin
package emaki_document_file

// The one file transaction for an opened document, shared by the text editor and the
// diagram and drawing windows. Each host keeps its own baseline bytes and names its rules
// in a Policy.
//
// Open: an existing regular file is opened through a retained parent-directory
// descriptor and an owned basename. Final symlinks, special files, invalid UTF-8,
// incomplete reads and unstable identity or stat data across the read are rejected.
// BOM, NUL, CRLF and the final newline are preserved because bytes are never decoded
// beyond a UTF-8 validity check.
//
// Save (only on a deliberate command): guard, stage a unique exclusive sibling at
// restrictive permissions, write everything with short-write and EINTR handling, sync,
// guard again immediately before a same-directory atomic rename, then verify the
// published inode, bytes and metadata, sync the directory and only then report success.
// The destination is never truncated. A noncooperating writer can still race the final
// check and the rename, so a cooperating writer should use coordinated access.
// Replacement also changes the inode, so hard links, ACLs and extended attributes that
// matter are refused instead of silently lost.

import "base:runtime"
import "core:c"
import "core:strings"
import "core:unicode/utf8"

foreign import libc "system:System"

O_RDONLY :: c.int(0x0000)
O_WRONLY :: c.int(0x0001)
O_NONBLOCK :: c.int(0x0004)
O_NOFOLLOW :: c.int(0x0100)
O_CREAT :: c.int(0x0200)
O_EXCL :: c.int(0x0800)
O_DIRECTORY :: c.int(0x100000)
O_CLOEXEC :: c.int(0x1000000)
F_FULLFSYNC :: c.int(51)
E_INTR :: c.int(4)
E_NOENT :: c.int(2)
E_EXIST :: c.int(17)
E_NOTSUP :: c.int(45)
S_IFMT :: u16(0o170000)
S_IFREG :: u16(0o100000)
S_IFDIR :: u16(0o040000)
ACL_TYPE_EXTENDED :: c.int(0x100)

MAX_NAME_BYTES :: 200 // leaves room for the temporary prefix and suffix under NAME_MAX

Timespec :: struct {
	sec:  c.long,
	nsec: c.long,
}

// Darwin `struct stat` with 64-bit inodes (144 bytes on arm64 and on amd64 through
// the `$INODE64` entry point).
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
	@(link_name = "unlinkat")
	sys_unlinkat :: proc(fd: c.int, path: cstring, flags: c.int) -> c.int ---
	@(link_name = "mkdir")
	sys_mkdir :: proc(path: cstring, mode: u16) -> c.int ---
	@(link_name = "flistxattr")
	sys_flistxattr :: proc(fd: c.int, names: rawptr, size: c.size_t, options: c.int) -> c.ssize_t ---
	@(link_name = "acl_get_fd_np")
	sys_acl_get_fd :: proc(fd: c.int, kind: c.int) -> rawptr ---
	@(link_name = "acl_free")
	sys_acl_free :: proc(obj: rawptr) -> c.int ---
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

errno :: proc() -> c.int {
	return sys_errno_location()^
}

File_Error :: enum u8 {
	None,
	Usage, // empty or malformed path
	Parent, // parent directory missing, unreadable or replaced
	Not_Found,
	Symlink, // the final component is a symbolic link
	Not_Regular,
	Too_Large,
	Invalid_UTF8,
	Incomplete, // short read or an unexpected extra byte
	Unstable, // identity or stat data changed during the read
	Unsupported_Metadata, // hard links, ACL, protected extended attributes, foreign owner
	External_Change, // the destination no longer matches the last known disk bytes
	Io,
	Disabled, // smoke, or saves disabled after an unverified replacement
	No_Destination, // scratch buffer
	Post_Rename, // replacement may have occurred; saves are disabled pending reopen
	Allocation,
}

file_error_text :: proc(e: File_Error) -> string {
	switch e {
	case .None:
		return "ok"
	case .Usage:
		return "invalid path"
	case .Parent:
		return "parent directory changed or unavailable"
	case .Not_Found:
		return "file not found"
	case .Symlink:
		return "refusing a symbolic link"
	case .Not_Regular:
		return "not a regular file"
	case .Too_Large:
		return "file too large"
	case .Invalid_UTF8:
		return "file is not valid UTF-8"
	case .Incomplete:
		return "incomplete read"
	case .Unstable:
		return "file changed while reading"
	case .Unsupported_Metadata:
		return "file has metadata that replacement would lose (hard link, ACL, extended attributes, file flags or group)"
	case .External_Change:
		return "file changed on disk; reopen before saving"
	case .Io:
		return "I/O error"
	case .Disabled:
		return "saving is disabled"
	case .No_Destination:
		return "scratch buffer has no file"
	case .Post_Rename:
		return "replacement may have occurred but could not be verified; reopen before saving"
	case .Allocation:
		return "out of memory"
	}
	return "unknown"
}

Ident :: struct {
	dev:   i32,
	ino:   u64,
	size:  i64,
	mtim:  Timespec,
	ctim:  Timespec,
	mode:  u16,
	uid:   u32,
	gid:   u32,
	flags: u32, // BSD file flags (UF_*, SF_*)
	nlink: u16,
}

ident_of :: proc(st: Stat) -> Ident {
	return Ident{st.dev, st.ino, st.size, st.mtim, st.ctim, st.mode, st.uid, st.gid, st.flags, st.nlink}
}

is_regular :: proc(st: Stat) -> bool {
	return st.mode & S_IFMT == S_IFREG
}

// Which observed metadata the meta hook may change.
Meta_Phase :: enum u8 {
	Existing, // the destination, in the guard before a replacement
	Staged, // the staged sibling before the rename
	Published, // the destination after the rename
}

// What one host asks of the transaction. file_open stores it in the File_State, so the
// later save applies the same rules.
Policy :: struct {
	max_bytes:             i64,
	walk_parent_nofollow:  bool, // open the parent component by component, following no link
	require_dir_group:     bool, // a destination outside its directory's group is refused
	verify_staged:         bool, // check the staged identity and reread it before the rename
	sync_before_verify:    bool, // sync the parent before the published file is verified
	metadata_text:         string, // static text for Unsupported_Metadata, empty for the default
}

error_text :: proc(p: Policy, e: File_Error) -> string {
	if e == .Unsupported_Metadata && len(p.metadata_text) > 0 {
		return p.metadata_text
	}
	return file_error_text(e)
}

// Test injection points. All default to nil (the real system call).
File_Hooks :: struct {
	user:             rawptr,
	write:            proc(user: rawptr, fd: c.int, buf: rawptr, n: int) -> int, // may return fewer bytes
	before_rename:    proc(user: rawptr), // after staging, before the second guard
	fail_rename:      bool,
	fail_unlink:      bool, // the rollback cannot remove the temporary sibling
	fail_verify:      bool, // fail the post-rename verification
	fail_fsync:       bool,
	meta:             proc(user: rawptr, phase: Meta_Phase, gid, flags: ^u32), // synthetic drift
}

// lifetime: dir_path and base are owned by the state and released with allocator by
// file_state_destroy, which also closes dirfd. Both exist only while has_path is set.
File_State :: struct {
	policy:        Policy,
	allocator:     runtime.Allocator,
	has_path:      bool,
	dirfd:         c.int,
	dir_path:      cstring, // owned
	base:          cstring, // owned
	dir_ident:     Ident,
	ident:         Ident, // last known disk identity of the destination
	save_disabled: bool,
	hooks:         File_Hooks,
}

file_state_destroy :: proc(fs: ^File_State) {
	if fs.has_path {
		if fs.dirfd >= 0 {
			sys_close(fs.dirfd)
		}
		if fs.dir_path != nil {
			delete(fs.dir_path, fs.allocator)
		}
		if fs.base != nil {
			delete(fs.base, fs.allocator)
		}
	}
	fs^ = {}
	fs.dirfd = -1
}

// Splits at the last slash. The directory part is never normalized or resolved.
split_path :: proc(path: string) -> (dir, base: string, ok: bool) {
	if len(path) == 0 || strings.contains_rune(path, 0) {
		return "", "", false
	}
	i := strings.last_index_byte(path, '/')
	switch {
	case i < 0:
		dir, base = ".", path
	case i == 0:
		dir, base = "/", path[1:]
	case:
		dir, base = path[:i], path[i + 1:]
	}
	if len(base) == 0 || base == "." || base == ".." || len(base) > MAX_NAME_BYTES {
		return "", "", false
	}
	return dir, base, true
}

dir_same :: proc(a, b: Ident) -> bool {
	return a.dev == b.dev && a.ino == b.ino
}

// Reads exactly `size` bytes and then requires end-of-file. EINTR is retried.
read_exact :: proc(fd: c.int, size, max_bytes: i64, allocator: runtime.Allocator) -> (data: []u8, err: File_Error) {
	if size < 0 || size > max_bytes {
		return nil, .Too_Large
	}
	buf, aerr := make([]u8, int(size), allocator)
	if aerr != nil {
		return nil, .Allocation
	}
	got := 0
	for got < len(buf) {
		n := sys_read(fd, raw_data(buf[got:]), c.size_t(int(len(buf)) - got))
		if n < 0 {
			if errno() == E_INTR {
				continue
			}
			delete(buf, allocator)
			return nil, .Io
		}
		if n == 0 {
			delete(buf, allocator)
			return nil, .Incomplete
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
			if n < 0 {
				return nil, File_Error.Incomplete
			}
			return nil, File_Error.Unstable // the file grew while it was read
		}
		break
	}
	return buf, .None
}

// Opens and reads the destination without following a final link. The identity is
// read before and after the data and must agree. strict also refuses protected metadata.
read_destination :: proc(
	dirfd: c.int,
	base: cstring,
	max_bytes: i64,
	allocator: runtime.Allocator,
	strict := false,
) -> (
	data: []u8,
	ident: Ident,
	err: File_Error,
) {
	fd := sys_openat(dirfd, base, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
	if fd < 0 {
		switch errno() {
		case E_NOENT:
			return nil, {}, .Not_Found
		case 62: // ELOOP: a symbolic link was refused by O_NOFOLLOW
			return nil, {}, .Symlink
		}
		return nil, {}, .Io
	}
	defer sys_close(fd)
	st1: Stat
	if sys_fstat(fd, &st1) != 0 {
		return nil, {}, .Io
	}
	if !is_regular(st1) {
		return nil, {}, .Not_Regular
	}
	if strict && !metadata_supported(fd, st1) {
		return nil, {}, .Unsupported_Metadata
	}
	d, rerr := read_exact(fd, st1.size, max_bytes, allocator)
	if rerr != .None {
		return nil, {}, rerr
	}
	st2: Stat
	if sys_fstat(fd, &st2) != 0 {
		delete(d, allocator)
		return nil, {}, .Io
	}
	if ident_of(st1) != ident_of(st2) {
		delete(d, allocator)
		return nil, {}, .Unstable
	}
	return d, ident_of(st1), .None
}

// Opens `dir` component by component with no-follow directory opens relative to the
// previous descriptor, so no symbolic link is traversed. `..` is refused. Returns -1 on any
// failure; the caller owns a positive descriptor.
open_dir_nofollow :: proc(dir: string) -> c.int {
	rest := dir
	cur: c.int
	if len(dir) > 0 && dir[0] == '/' {
		cur = sys_open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
		rest = dir[1:]
	} else {
		cur = sys_open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
	}
	if cur < 0 {
		return -1
	}
	for len(rest) > 0 {
		comp: string
		if i := strings.index_byte(rest, '/'); i < 0 {
			comp = rest
			rest = ""
		} else {
			comp = rest[:i]
			rest = rest[i + 1:]
		}
		if len(comp) == 0 || comp == "." {
			continue
		}
		if comp == ".." || len(comp) > MAX_NAME_BYTES {
			sys_close(cur)
			return -1
		}
		cc, aerr := strings.clone_to_cstring(comp, context.temp_allocator)
		if aerr != nil {
			sys_close(cur)
			return -1
		}
		next := sys_openat(cur, cc, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
		sys_close(cur)
		if next < 0 {
			return -1
		}
		cur = next
	}
	return cur
}

open_parent :: proc(p: Policy, dir: string, dir_c: cstring) -> c.int {
	if p.walk_parent_nofollow {
		return open_dir_nofollow(dir)
	}
	return sys_open(dir_c, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
}

// Opens `path`, returning owned validated bytes (the caller frees them after the engine
// copied them) and the retained state.
file_open :: proc(
	fs: ^File_State,
	path: string,
	policy: Policy,
	allocator := context.allocator,
	strict := false,
) -> (
	data: []u8,
	err: File_Error,
) {
	fs^ = {}
	fs.dirfd = -1
	fs.allocator = allocator
	fs.policy = policy
	dir, base, ok := split_path(path)
	if !ok {
		return nil, .Usage
	}
	dir_c, derr := strings.clone_to_cstring(dir, allocator)
	if derr != nil {
		return nil, .Allocation
	}
	base_c, berr := strings.clone_to_cstring(base, allocator)
	if berr != nil {
		delete(dir_c, allocator)
		return nil, .Allocation
	}
	dirfd := open_parent(policy, dir, dir_c)
	if dirfd < 0 {
		delete(dir_c, allocator)
		delete(base_c, allocator)
		return nil, .Parent
	}
	fs.has_path = true
	fs.dirfd = dirfd
	fs.dir_path = dir_c
	fs.base = base_c
	defer if err != .None {
		file_state_destroy(fs)
	}
	dst: Stat
	if sys_fstat(dirfd, &dst) != 0 || dst.mode & S_IFMT != S_IFDIR {
		return nil, .Parent
	}
	fs.dir_ident = ident_of(dst)
	bytes, ident, rerr := read_destination(dirfd, base_c, policy.max_bytes, allocator, strict)
	if rerr != .None {
		return nil, rerr
	}
	if !utf8.valid_string(string(bytes)) {
		delete(bytes, allocator)
		return nil, .Invalid_UTF8
	}
	fs.ident = ident
	return bytes, .None
}

// ---------------------------------------------------------------------------
// Save

// Extended attributes that carry no user data worth preserving may be dropped by a
// replacement. Anything else is refused.
xattr_allowed :: proc(name: string) -> bool {
	return name == "com.apple.provenance" || name == "com.apple.lastuseddate#PS"
}

metadata_supported :: proc(fd: c.int, st: Stat) -> bool {
	// Setuid, setgid and sticky bits are protected metadata the replacement cannot carry.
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
			if end < 0 {
				return false
			}
			if !xattr_allowed(names[:end]) {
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

// The destination must still be the file that was last read or written: same parent,
// same identity (device, inode, size, modification and change times) before and after
// reading, and exactly the baseline bytes.
guard :: proc(fs: ^File_State, baseline: string) -> File_Error {
	pst: Stat
	if sys_fstat(fs.dirfd, &pst) != 0 || !dir_same(ident_of(pst), fs.dir_ident) {
		return .Parent
	}
	// The original path is opened again: a replaced directory, or under the no-follow walk a
	// component replaced by a symbolic link, is refused.
	pfd := open_parent(fs.policy, string(fs.dir_path), fs.dir_path)
	if pfd < 0 {
		return .Parent
	}
	pst2: Stat
	same_parent := sys_fstat(pfd, &pst2) == 0 && dir_same(ident_of(pst2), fs.dir_ident)
	sys_close(pfd)
	if !same_parent {
		return .Parent
	}
	fd := sys_openat(fs.dirfd, fs.base, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
	if fd < 0 {
		return .External_Change // deleted, replaced by a link or unreadable: fail closed
	}
	defer sys_close(fd)
	st1: Stat
	if sys_fstat(fd, &st1) != 0 || !is_regular(st1) || ident_of(st1) != fs.ident {
		return .External_Change
	}
	if fs.hooks.meta != nil {
		fs.hooks.meta(fs.hooks.user, .Existing, &st1.gid, &st1.flags)
	}
	if !metadata_supported(fd, st1) {
		return .Unsupported_Metadata
	}
	if fs.policy.require_dir_group && st1.gid != fs.dir_ident.gid {
		// A replacement is created in the directory and takes its group: that would change
		// the file's ownership.
		return .Unsupported_Metadata
	}
	if i64(len(baseline)) != st1.size {
		return .External_Change
	}
	d, rerr := read_exact(fd, st1.size, fs.policy.max_bytes, fs.allocator)
	if rerr != .None {
		return .External_Change
	}
	defer delete(d, fs.allocator)
	if string(d) != baseline {
		return .External_Change
	}
	st2: Stat
	if sys_fstat(fd, &st2) != 0 || ident_of(st2) != ident_of(st1) {
		return .External_Change
	}
	return .None
}

// Writes every byte, retrying interrupted and short writes.
write_all :: proc(fs: ^File_State, fd: c.int, data: string) -> bool {
	off := 0
	for off < len(data) {
		remaining := len(data) - off
		n: int
		if fs.hooks.write != nil {
			n = fs.hooks.write(fs.hooks.user, fd, raw_data(data[off:]), remaining)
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

full_sync :: proc(fs: ^File_State, fd: c.int) -> bool {
	if fs.hooks.fail_fsync {
		return false
	}
	if sys_fcntl(fd, F_FULLFSYNC) == 0 {
		return true
	}
	return sys_fsync(fd) == 0
}

temp_name :: proc(fs: ^File_State, buf: []u8) -> (name: cstring, ok: bool) {
	rnd: [8]u8
	sys_random(&rnd[0], len(rnd))
	hex := "0123456789abcdef"
	sb := strings.builder_from_bytes(buf)
	strings.write_string(&sb, ".")
	strings.write_string(&sb, string(fs.base))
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

Save_Outcome :: struct {
	err:    File_Error,
	detail: string, // static
	residue: bool, // a rollback could not remove its temporary sibling, which may remain
}

// Staged identity and contents before the rename. The caller rolls the sibling back on refusal.
check_staged :: proc(fs: ^File_State, tmp: cstring, tst: Stat, dest_mode: u16, current: string) -> (Save_Outcome, bool) {
	// Staged identity: exactly the proposed size, one link, the destination's owner, group and
	// permission bits and no file flags. Anything else would be lost or changed by installing it.
	if tst.size != i64(len(current)) || tst.nlink != 1 || tst.uid != fs.ident.uid || tst.gid != fs.ident.gid || tst.mode & 0o7777 != dest_mode || tst.flags != 0 {
		return {err = .Unsupported_Metadata, detail = "the staged file would change ownership or permissions; the destination is unchanged"}, false
	}
	// Staged contents: reread through the sibling name, same inode, same bytes.
	{
		sfd := sys_openat(fs.dirfd, tmp, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
		if sfd < 0 {
			return {err = .Io, detail = "cannot reopen the staged file; the destination is unchanged"}, false
		}
		sst: Stat
		sdata: []u8
		serr := File_Error.Io
		if sys_fstat(sfd, &sst) == 0 && sst.dev == tst.dev && sst.ino == tst.ino {
			sdata, serr = read_exact(sfd, sst.size, fs.policy.max_bytes, fs.allocator)
		}
		sys_close(sfd)
		same := serr == .None && string(sdata) == current
		if sdata != nil {
			delete(sdata, fs.allocator)
		}
		if !same {
			return {err = .Io, detail = "the staged file does not hold the proposed bytes; the destination is unchanged"}, false
		}
	}
	return {}, true
}

// The warning that replaces a refusal's text when its sibling could not be removed. Static,
// and short enough for a host status line.
residue_text :: proc(e: File_Error) -> string {
	#partial switch e {
	case .External_Change:
		return "file changed on disk; a .tmp sibling may remain beside it"
	case .Parent:
		return "parent directory changed; a .tmp sibling may remain"
	case .Unsupported_Metadata:
		return "metadata would be lost, not saved; a .tmp sibling may remain"
	}
	return "not saved; a .tmp sibling may remain beside the file"
}

// Removes the sibling this call created and returns the refusal. The name is tried once:
// after a failure nothing proves it still names our file.
roll_back :: proc(fs: ^File_State, tmp: cstring, refusal: Save_Outcome) -> Save_Outcome {
	out := refusal
	if fs.hooks.fail_unlink || (sys_unlinkat(fs.dirfd, tmp, 0) != 0 && errno() != E_NOENT) {
		out.residue = true
		out.detail = residue_text(out.err)
	}
	return out
}

// Saves `current` over the destination if it still holds exactly `baseline`.
// On success `fs.ident` describes the new file and the caller marks the engine clean.
// A failure before the rename leaves the destination untouched and removes only the
// temporary this call created; if that removal fails the outcome says so in `residue`.
file_save :: proc(fs: ^File_State, current, baseline: string) -> Save_Outcome {
	if fs.save_disabled {
		return {err = .Disabled, detail = "saving is disabled until the file is reopened"}
	}
	if !fs.has_path {
		return {err = .No_Destination, detail = "scratch buffer has no destination"}
	}
	if i64(len(current)) > fs.policy.max_bytes {
		return {err = .Too_Large, detail = "document exceeds the supported file size"}
	}
	if g := guard(fs, baseline); g != .None {
		return {err = g, detail = error_text(fs.policy, g)}
	}
	// Preserve ordinary permission bits of the file being replaced.
	// guard just proved the destination still has the recorded identity, so its mode is
	// fs.ident.mode; special bits are refused by metadata_supported.
	dest_mode := fs.ident.mode & 0o777
	name_buf: [256]u8
	tmp, tok := temp_name(fs, name_buf[:])
	if !tok {
		return {err = .Usage, detail = "file name too long for a temporary sibling"}
	}
	tfd := sys_openat(fs.dirfd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, c.int(0o600))
	if tfd < 0 {
		return {err = .Io, detail = "cannot create a temporary sibling"}
	}
	// From here the temporary exists and is ours; only this call removes it.
	if !write_all(fs, tfd, current) {
		sys_close(tfd)
		return roll_back(fs, tmp, {err = .Io, detail = "write failed; the destination is unchanged"})
	}
	if sys_fchmod(tfd, dest_mode) != 0 || !full_sync(fs, tfd) {
		sys_close(tfd)
		return roll_back(fs, tmp, {err = .Io, detail = "sync failed; the destination is unchanged"})
	}
	tst: Stat
	if sys_fstat(tfd, &tst) != 0 {
		sys_close(tfd)
		return roll_back(fs, tmp, {err = .Io, detail = "cannot inspect the staged file"})
	}
	if fs.hooks.meta != nil {
		fs.hooks.meta(fs.hooks.user, .Staged, &tst.gid, &tst.flags)
	}
	// The sibling takes its group from the directory. Installing it must not change the group or flags.
	if !fs.policy.verify_staged && (tst.gid != fs.ident.gid || tst.flags != 0) {
		sys_close(tfd)
		return roll_back(fs, tmp, {err = .Unsupported_Metadata, detail = "the staged file would change the group or flags; the destination is unchanged"})
	}
	if sys_close(tfd) != 0 {
		return roll_back(fs, tmp, {err = .Io, detail = "close failed; the destination is unchanged"})
	}
	if fs.policy.verify_staged {
		if outcome, ok := check_staged(fs, tmp, tst, dest_mode, current); !ok {
			return roll_back(fs, tmp, outcome)
		}
	}
	if fs.hooks.before_rename != nil {
		fs.hooks.before_rename(fs.hooks.user)
	}
	// The guard repeats immediately before the rename.
	if g := guard(fs, baseline); g != .None {
		return roll_back(fs, tmp, {err = g, detail = error_text(fs.policy, g)})
	}
	if fs.hooks.fail_rename || sys_renameat(fs.dirfd, tmp, fs.dirfd, fs.base) != 0 {
		return roll_back(fs, tmp, {err = .Io, detail = "rename failed; the destination is unchanged"})
	}
	// From here replacement may have occurred. Any failure disables further saves.
	fail :: proc(fs: ^File_State) -> Save_Outcome {
		fs.save_disabled = true
		return {err = .Post_Rename, detail = "replacement may have occurred but could not be verified; reopen before saving"}
	}
	if fs.hooks.fail_verify {
		return fail(fs)
	}
	// Under this policy the rename is made durable first, then reopened and verified.
	if fs.policy.sync_before_verify && !full_sync(fs, fs.dirfd) {
		return fail(fs)
	}
	d, ident, rerr := read_destination(fs.dirfd, fs.base, fs.policy.max_bytes, fs.allocator)
	if rerr != .None {
		return fail(fs)
	}
	defer delete(d, fs.allocator)
	seen := ident
	if fs.hooks.meta != nil {
		fs.hooks.meta(fs.hooks.user, .Published, &seen.gid, &seen.flags)
	}
	if seen.gid != tst.gid || seen.flags != tst.flags || seen.uid != tst.uid || seen.mode != tst.mode || seen.nlink != 1 {
		return fail(fs)
	}
	if ident.dev != tst.dev || ident.ino != tst.ino || string(d) != current {
		return fail(fs)
	}
	if !fs.policy.sync_before_verify && !full_sync(fs, fs.dirfd) {
		return fail(fs)
	}
	fs.ident = ident
	return {err = .None, detail = "saved"}
}
