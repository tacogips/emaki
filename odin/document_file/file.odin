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
RENAME_EXCL :: c.uint(0x4)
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
	@(link_name = "renameatx_np")
	sys_renameatx :: proc(from_fd: c.int, from: cstring, to_fd: c.int, to: cstring, flags: c.uint) -> c.int ---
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

// Test injection points. The zero value runs the real system calls.
// lifetime: the installing host owns user and keeps it alive until all saves return.
File_Hooks :: struct {
	user:             rawptr,
	write:            proc(user: rawptr, fd: c.int, buf: rawptr, n: int) -> int, // may return fewer bytes
	before_rename:    proc(user: rawptr), // after staging, before the second guard
	after_rename:     proc(user: rawptr), // after publication, before verification
	fail_stage:       bool,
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
@(private)
xattr_allowed :: proc(name: string) -> bool {
	return name == "com.apple.provenance" || name == "com.apple.lastuseddate#PS"
}

@(private)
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

Save_Outcome :: struct {
	err:    File_Error,
	detail: string, // static
	residue: bool, // a rollback could not remove its temporary sibling, which may remain
}

// The warning that replaces a refusal's text when its sibling could not be removed. Static,
// and short enough for a host status line.
@(private)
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
	// lifetime: fs owns the descriptor, path, and callback data for this synchronous call.
	p := Publication{
		dirfd = fs.dirfd, leaf = fs.base, parent = fs.dir_ident, expected = fs.ident,
		baseline = baseline, max_bytes = fs.policy.max_bytes,
		require_dir_group = fs.policy.require_dir_group, verify_staged = fs.policy.verify_staged,
		sync_before_verify = fs.policy.sync_before_verify, parent_data = fs,
		named_parent_same = save_parent_same,
	}
	result := publish(p, current, &fs.hooks, fs.allocator)
	out := Save_Outcome{residue = result.residue}
	switch result.failure {
	case .None:
		fs.ident = result.ident
		return {err = .None, detail = "saved"}
	case .Parent: out.err = .Parent
	case .Changed, .Allocation: out.err = .External_Change
	case .Metadata: out.err = .Unsupported_Metadata
	case .Name: out.err, out.detail = .Usage, "file name too long for a temporary sibling"
	case .Create: out.err, out.detail = .Io, "cannot create a temporary sibling"
	case .Write: out.err, out.detail = .Io, "write failed; the destination is unchanged"
	case .Sync: out.err, out.detail = .Io, "sync failed; the destination is unchanged"
	case .Inspect: out.err, out.detail = .Io, "cannot inspect the staged file"
	case .Group_Flags: out.err, out.detail = .Unsupported_Metadata, "the staged file would change the group or flags; the destination is unchanged"
	case .Close: out.err, out.detail = .Io, "close failed; the destination is unchanged"
	case .Staged_Metadata: out.err, out.detail = .Unsupported_Metadata, "the staged file would change ownership or permissions; the destination is unchanged"
	case .Staged_Open: out.err, out.detail = .Io, "cannot reopen the staged file; the destination is unchanged"
	case .Staged_Bytes: out.err, out.detail = .Io, "the staged file does not hold the proposed bytes; the destination is unchanged"
	case .Rename, .Conflict: out.err, out.detail = .Io, "rename failed; the destination is unchanged"
	case .Post_Rename:
		fs.save_disabled = true
		return {err = .Post_Rename, detail = file_error_text(.Post_Rename)}
	}
	if out.residue {
		out.detail = residue_text(out.err)
	} else if out.detail == "" {
		out.detail = error_text(fs.policy, out.err)
	}
	return out
}

// lifetime: file_save's caller owns the File_State. The opened descriptor is local.
@(private)
save_parent_same :: proc(user: rawptr) -> bool {
	fs := (^File_State)(user)
	pfd := open_parent(fs.policy, string(fs.dir_path), fs.dir_path)
	if pfd < 0 {return false}
	defer sys_close(pfd)
	return parent_matches(pfd, fs.dir_ident)
}
