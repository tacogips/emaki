#+build darwin
package emaki_document_file

import "base:runtime"
import "core:c"
import "core:strings"

// Selects the established order of parent checks, metadata observation and verification.
Publish_Order :: enum u8 {
	Document, // check the named parent in each guard, then verify bytes before metadata
	Confined, // walk the named parent around publication, verify metadata before bytes
}

// lifetime: the caller retains dirfd, owns the NUL-terminated leaf and baseline,
// and keeps parent_data alive through the synchronous parent checks.
Publication :: struct {
	dirfd:                  c.int,
	leaf:                   cstring,
	parent, expected:       Ident,
	baseline:               string,
	max_bytes:              i64,
	create:                 bool, // exclusive rename with no prior destination
	order:                  Publish_Order,
	require_dir_group:      bool,
	verify_staged:          bool,
	sync_before_verify:     bool,
	parent_data:            rawptr,
	named_parent_same:      proc(user: rawptr) -> bool,
}

Publish_Failure :: enum u8 {
	None, Parent, Changed, Allocation, Metadata, Name, Create, Write, Sync, Inspect,
	Group_Flags, Close, Staged_Metadata, Staged_Open, Staged_Bytes, Rename, Conflict, Post_Rename,
}

Publish_Result :: struct {
	ident:   Ident, // valid only on success
	failure: Publish_Failure,
	residue: bool, // rollback could not remove the staged name
}

@(private)
parent_matches :: proc(fd: c.int, want: Ident) -> bool {
	st: Stat
	return sys_fstat(fd, &st) == 0 && dir_same(ident_of(st), want)
}

// lifetime: publish's caller owns p's descriptor, bytes, and hooks.
// The destination must still be the file that was last read or written: same parent,
// same identity (device, inode, size, modification and change times) before and after
// reading, and exactly the baseline bytes.
@(private = "file")
guard :: proc(p: Publication, hooks: ^File_Hooks, allocator: runtime.Allocator) -> Publish_Failure {
	if !parent_matches(p.dirfd, p.parent) ||
	   (p.order == .Document && !p.named_parent_same(p.parent_data)) {
		return .Parent
	}
	fd := sys_openat(p.dirfd, p.leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
	if fd < 0 {
		return .Changed // deleted, replaced by a link or unreadable: fail closed
	}
	defer sys_close(fd)
	st1: Stat
	if sys_fstat(fd, &st1) != 0 || !is_regular(st1) || ident_of(st1) != p.expected {
		return .Changed
	}
	if hooks.meta != nil {
		hooks.meta(hooks.user, .Existing, &st1.gid, &st1.flags)
	}
	if !metadata_supported(fd, st1) {
		return .Metadata
	}
	if p.require_dir_group && st1.gid != p.parent.gid {
		// A replacement is created in the directory and takes its group: that would change
		// the file's ownership.
		return .Metadata
	}
	if i64(len(p.baseline)) != st1.size {
		return .Changed
	}
	d, rerr := read_exact(fd, st1.size, p.max_bytes, allocator)
	if rerr != .None {
		return .Allocation if rerr == .Allocation else .Changed
	}
	defer delete(d, allocator)
	if string(d) != p.baseline {
		return .Changed
	}
	st2: Stat
	// The confined file session compares with the authorization identity. The document
	// host compares with its first stat, including any metadata injected by its hook.
	want := p.expected if p.order == .Confined else ident_of(st1)
	if sys_fstat(fd, &st2) != 0 || ident_of(st2) != want {
		return .Changed
	}
	return .None
}

// Writes every byte, retrying interrupted and short writes.
// lifetime: the publisher owns fd and borrows hooks and data from its caller.
@(private = "file")
write_all :: proc(hooks: ^File_Hooks, fd: c.int, data: string) -> bool {
	off := 0
	for off < len(data) {
		remaining := len(data) - off
		n: int
		if hooks.write != nil {
			n = hooks.write(hooks.user, fd, raw_data(data[off:]), remaining)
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

// lifetime: the publisher owns fd and borrows hooks from its caller.
@(private = "file")
full_sync :: proc(hooks: ^File_Hooks, fd: c.int) -> bool {
	if hooks.fail_fsync {
		return false
	}
	if sys_fcntl(fd, F_FULLFSYNC) == 0 {
		return true
	}
	return sys_fsync(fd) == 0
}

// lifetime: the returned name points into the caller's buffer.
@(private = "file")
stage_name :: proc(leaf: cstring, buf: []u8) -> (name: cstring, ok: bool) {
	rnd: [8]u8
	sys_random(&rnd[0], len(rnd))
	hex := "0123456789abcdef"
	sb := strings.builder_from_bytes(buf)
	strings.write_string(&sb, ".")
	strings.write_string(&sb, string(leaf))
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

// Staged identity and contents before the rename. The caller rolls the sibling back on refusal.
@(private = "file")
check_staged :: proc(p: Publication, allocator: runtime.Allocator, tmp: cstring, tst: Stat, dest_mode: u16, current: string) -> Publish_Failure {
	// Staged identity: exactly the proposed size, one link, the destination's owner, group and
	// permission bits and no file flags. Anything else would be lost or changed by installing it.
	if tst.size != i64(len(current)) || tst.nlink != 1 || tst.uid != p.expected.uid || tst.gid != p.expected.gid || tst.mode & 0o7777 != dest_mode || tst.flags != 0 {
		return .Staged_Metadata
	}
	// Staged contents: reread through the sibling name, same inode, same bytes.
	{
		sfd := sys_openat(p.dirfd, tmp, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
		if sfd < 0 {
			return .Staged_Open
		}
		sst: Stat
		sdata: []u8
		serr := File_Error.Io
		if sys_fstat(sfd, &sst) == 0 && sst.dev == tst.dev && sst.ino == tst.ino {
			sdata, serr = read_exact(sfd, sst.size, p.max_bytes, allocator)
		}
		sys_close(sfd)
		same := serr == .None && string(sdata) == current
		if sdata != nil {
			delete(sdata, allocator)
		}
		if !same {
			return .Staged_Bytes
		}
	}
	return .None
}

// Removes only the sibling created here. Document hosts report any remaining sibling.
@(private = "file")
roll_back :: proc(p: Publication, hooks: ^File_Hooks, tmp: cstring, failure: Publish_Failure) -> Publish_Result {
	if p.order == .Confined {
		sys_unlinkat(p.dirfd, tmp, 0)
		return {failure = failure}
	}
	residue := hooks.fail_unlink || (sys_unlinkat(p.dirfd, tmp, 0) != 0 && errno() != E_NOENT)
	return {failure = failure, residue = residue}
}

// Atomically publish staged bytes. A failure after rename always reports Post_Rename.
// lifetime: the caller owns p's descriptor and bytes, data, and hooks until return.
publish :: proc(p: Publication, data: string, hooks: ^File_Hooks, allocator: runtime.Allocator) -> Publish_Result {
	if p.order == .Confined && !parent_matches(p.dirfd, p.parent) {
		return {failure = .Parent}
	}
	if !p.create {
		if g := guard(p, hooks, allocator); g != .None {return {failure = g}}
	}
	mode: u16 = 0o644 if p.create else p.expected.mode & 0o777
	name_buf: [256]u8
	tmp, ok := stage_name(p.leaf, name_buf[:])
	if !ok {return {failure = .Name}}
	tfd := sys_openat(p.dirfd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, c.int(0o600))
	if tfd < 0 {return {failure = .Create}}

	tst: Stat
	failure := write_staged(p, hooks, tfd, mode, data, &tst)
	closed := sys_close(tfd) == 0
	if failure != .None {return roll_back(p, hooks, tmp, failure)}
	if !closed {return roll_back(p, hooks, tmp, .Close)}
	if p.verify_staged {
		if check := check_staged(p, allocator, tmp, tst, mode, data); check != .None {
			return roll_back(p, hooks, tmp, check)
		}
	}
	if hooks.before_rename != nil {hooks.before_rename(hooks.user)}
	if !p.create {
		if g := guard(p, hooks, allocator); g != .None {return roll_back(p, hooks, tmp, g)}
	} else if hooks.fail_rename {
		// Exclusive creation refuses the injected rename failure before walking the parent.
		return roll_back(p, hooks, tmp, .Rename)
	}
	if p.order == .Confined && !p.named_parent_same(p.parent_data) {
		return roll_back(p, hooks, tmp, .Parent)
	}
	if rename_err := rename_staged(p, hooks, tmp); rename_err != .None {
		return roll_back(p, hooks, tmp, rename_err)
	}
	if hooks.after_rename != nil {hooks.after_rename(hooks.user)}
	if hooks.fail_verify {return {failure = .Post_Rename}}

	ident, verified := verify_publication(p, hooks, tst, data, allocator)
	if !verified {return {failure = .Post_Rename}}
	return {ident = ident}
}

// lifetime: publish owns tfd and tst and closes tfd before rollback or publication.
@(private = "file")
write_staged :: proc(p: Publication, hooks: ^File_Hooks, tfd: c.int, mode: u16, data: string, tst: ^Stat) -> Publish_Failure {
	if hooks.fail_stage || !write_all(hooks, tfd, data) {return .Write}
	if sys_fchmod(tfd, mode) != 0 || !full_sync(hooks, tfd) {return .Sync}
	if sys_fstat(tfd, tst) != 0 {return .Inspect}
	if hooks.meta != nil {hooks.meta(hooks.user, .Staged, &tst.gid, &tst.flags)}
	if !p.create && !p.verify_staged && (tst.gid != p.expected.gid || tst.flags != 0) {
		return .Group_Flags
	}
	return .None
}

// lifetime: tmp points into publish's local name buffer.
@(private = "file")
rename_staged :: proc(p: Publication, hooks: ^File_Hooks, tmp: cstring) -> Publish_Failure {
	if p.create {
		if sys_renameatx(p.dirfd, tmp, p.dirfd, p.leaf, RENAME_EXCL) == 0 {return .None}
		return .Conflict if errno() == E_EXIST else .Rename
	}
	if hooks.fail_rename || sys_renameat(p.dirfd, tmp, p.dirfd, p.leaf) != 0 {return .Rename}
	return .None
}

// Both callers require the installed inode, ordinary metadata and bytes. The confined
// session checks the inode and calls the metadata hook before reading, and holds the
// descriptor through the final parent walk. The document host observes metadata after
// read_destination has verified a stable snapshot and closed its descriptor.
// lifetime: publish owns the staged identity and borrows p, hooks and data from its caller.
@(private = "file")
verify_publication :: proc(p: Publication, hooks: ^File_Hooks, tst: Stat, data: string, allocator: runtime.Allocator) -> (Ident, bool) {
	if p.sync_before_verify && !full_sync(hooks, p.dirfd) {return {}, false}
	if p.order == .Confined {
		fd := sys_openat(p.dirfd, p.leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
		if fd < 0 {return {}, false}
		defer sys_close(fd)
		st, again: Stat
		if sys_fstat(fd, &st) != 0 || !is_regular(st) || st.dev != tst.dev || st.ino != tst.ino {
			return {}, false
		}
		ident := ident_of(st)
		if !published_metadata_matches(hooks, ident, tst) {return {}, false}
		bytes, err := read_exact(fd, st.size, p.max_bytes, allocator)
		if err != .None {return {}, false}
		defer delete(bytes, allocator)
		if string(bytes) != data || sys_fstat(fd, &again) != 0 || ident_of(again) != ident {
			return {}, false
		}
		if !full_sync(hooks, p.dirfd) || !p.named_parent_same(p.parent_data) {return {}, false}
		return ident, true
	}
	bytes, ident, err := read_destination(p.dirfd, p.leaf, p.max_bytes, allocator)
	if err != .None {return {}, false}
	defer delete(bytes, allocator)
	if !published_metadata_matches(hooks, ident, tst) ||
	   ident.dev != tst.dev || ident.ino != tst.ino || string(bytes) != data {
		return {}, false
	}
	if !p.sync_before_verify && !full_sync(hooks, p.dirfd) {return {}, false}
	return ident, true
}

@(private = "file")
published_metadata_matches :: proc(hooks: ^File_Hooks, ident: Ident, staged: Stat) -> bool {
	seen := ident
	if hooks.meta != nil {hooks.meta(hooks.user, .Published, &seen.gid, &seen.flags)}
	return seen.gid == staged.gid && seen.flags == staged.flags && seen.uid == staged.uid &&
	       seen.mode == staged.mode && seen.nlink == 1
}
