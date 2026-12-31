#+build darwin
#+private
package typeset

// Private Darwin process and scratch file primitives. Nothing here is
// exported. The compiler is started by direct posix_spawn of an absolute path
// with an explicit argv and environment, a fresh process group, every other
// descriptor closed in the child and standard streams on /dev/null. The parent
// working directory is never changed.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:time"
import spawn_attrs "../../vendor/gekko/spawn_attrs"

foreign import libc "system:System"

when ODIN_ARCH == .amd64 {
	@(private = "file")
	LSTAT_SYMBOL :: "lstat$INODE64"
	@(private = "file")
	FSTAT_SYMBOL :: "fstat$INODE64"
	@(private = "file")
	OPENDIR_SYMBOL :: "opendir$INODE64"
	@(private = "file")
	READDIR_SYMBOL :: "readdir$INODE64"
} else {
	@(private = "file")
	LSTAT_SYMBOL :: "lstat"
	@(private = "file")
	FSTAT_SYMBOL :: "fstat"
	@(private = "file")
	OPENDIR_SYMBOL :: "opendir"
	@(private = "file")
	READDIR_SYMBOL :: "readdir"
}

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "mkdir")
	c_mkdir :: proc(path: cstring, mode: u16) -> i32 ---
	@(link_name = "rmdir")
	c_rmdir :: proc(path: cstring) -> i32 ---
	@(link_name = "unlink")
	c_unlink :: proc(path: cstring) -> i32 ---
	// Link creation is used only by the fault tests that plant links in output.
	@(link_name = "symlink")
	c_symlink :: proc(target: cstring, path: cstring) -> i32 ---
	@(link_name = "realpath")
	c_realpath :: proc(path: cstring, resolved: [^]u8) -> cstring ---
	@(link_name = "proc_pid_rusage")
	c_pid_rusage :: proc(pid: i32, flavor: i32, buffer: rawptr) -> i32 ---
	@(link_name = "link")
	c_link :: proc(existing: cstring, path: cstring) -> i32 ---
	@(link_name = "open")
	c_open :: proc(path: cstring, flags: i32, #c_vararg args: ..any) -> i32 ---
	@(link_name = "close")
	c_close :: proc(fd: i32) -> i32 ---
	@(link_name = "read")
	c_read :: proc(fd: i32, buf: rawptr, n: uint) -> int ---
	@(link_name = "write")
	c_write :: proc(fd: i32, buf: rawptr, n: uint) -> int ---
	@(link_name = LSTAT_SYMBOL)
	c_lstat :: proc(path: cstring, buf: ^Stat) -> i32 ---
	@(link_name = FSTAT_SYMBOL)
	c_fstat :: proc(fd: i32, buf: ^Stat) -> i32 ---
	@(link_name = OPENDIR_SYMBOL)
	c_opendir :: proc(path: cstring) -> rawptr ---
	@(link_name = READDIR_SYMBOL)
	c_readdir :: proc(dir: rawptr) -> [^]u8 ---
	@(link_name = "closedir")
	c_closedir :: proc(dir: rawptr) -> i32 ---
	@(link_name = "waitpid")
	c_waitpid :: proc(pid: i32, status: ^i32, options: i32) -> i32 ---
	@(link_name = "killpg")
	c_killpg :: proc(pgrp: i32, sig: i32) -> i32 ---
	@(link_name = "kill")
	c_kill :: proc(pid, sig: i32) -> i32 ---
	@(link_name = "pipe")
	c_pipe :: proc(fds: ^[2]i32) -> i32 ---
	@(link_name = "fcntl")
	c_fcntl :: proc(fd, cmd: i32, #c_vararg args: ..any) -> i32 ---
	@(link_name = "posix_spawn_file_actions_adddup2")
	c_fa_adddup2 :: proc(fa: ^rawptr, from, to: i32) -> i32 ---
	@(link_name = "__error")
	c_errno :: proc() -> ^i32 ---
	@(link_name = "getpid")
	c_getpid :: proc() -> i32 ---
	@(link_name = "posix_spawn")
	c_spawn :: proc(pid: ^i32, path: cstring, fa: ^rawptr, attr: ^rawptr, argv: [^]cstring, envp: [^]cstring) -> i32 ---
	@(link_name = "posix_spawn_file_actions_init")
	c_fa_init :: proc(fa: ^rawptr) -> i32 ---
	@(link_name = "posix_spawn_file_actions_destroy")
	c_fa_destroy :: proc(fa: ^rawptr) -> i32 ---
	@(link_name = "posix_spawn_file_actions_addopen")
	c_fa_addopen :: proc(fa: ^rawptr, fd: i32, path: cstring, oflag: i32, mode: u16) -> i32 ---
	@(link_name = "posix_spawn_file_actions_addchdir_np")
	c_fa_addchdir :: proc(fa: ^rawptr, path: cstring) -> i32 ---
}

O_RDONLY :: i32(0x0000)
@(private = "file")
O_WRONLY :: i32(0x0001)
O_NONBLOCK :: i32(0x0004)
@(private = "file")
O_CREAT :: i32(0x0200)
@(private = "file")
O_EXCL :: i32(0x0800)
O_NOFOLLOW :: i32(0x0100)
O_CLOEXEC :: i32(0x01000000)
S_IFMT :: u16(0o170000)
S_IFREG :: u16(0o100000)
@(private = "file")
S_IFDIR :: u16(0o040000)
EINTR :: i32(4)
@(private = "file")
EEXIST :: i32(17)
@(private = "file")
EIO :: i32(5)
@(private = "file")
ENOENT :: i32(2)
@(private = "file")
ELOOP :: i32(62)
@(private = "file")
EOPNOTSUPP :: i32(102)
@(private = "file")
SIGKILL :: i32(9)
WNOHANG :: i32(1)

PATH_CAP :: 1024

cpath :: proc(buf: ^[PATH_CAP]u8, s: string) -> (c: cstring, ok: bool) {
	if len(s) == 0 || len(s) >= PATH_CAP {
		return nil, false
	}
	for i in 0 ..< len(s) {
		if s[i] == 0 {
			return nil, false
		}
		buf[i] = s[i]
	}
	buf[len(s)] = 0
	return cstring(raw_data(buf[:])), true
}

close_fd :: proc(fd: i32) {
	// Count only a confirmed close, so a failure surfaces in stats_balanced.
	if c_close(fd) == 0 do bump(&g_stats.fds_closed)
}

pid_for_names :: proc() -> u32 {
	return u32(c_getpid())
}

// Exclusive mode 0700 directory. False if it exists or cannot be made.
fs_mkdir :: proc(path: string) -> (ok: bool, exists: bool) {
	buf: [PATH_CAP]u8
	c := cpath(&buf, path) or_return
	if c_mkdir(c, 0o700) == 0 {
		return true, false
	}
	return false, c_errno()^ == EEXIST
}

// Layout of the Darwin 64-bit-inode stat ABI used by both syscall symbols.
Stat_Time :: struct {
	seconds, nanoseconds: i64,
}

Stat :: struct {
	device: i32,
	mode, nlink: u16,
	inode: u64,
	uid, gid: u32,
	rdev: i32,
	accessed, modified, changed, created: Stat_Time,
	size: u64,
	blocks: i64,
	block_size: i32,
	flags, generation: u32,
	spare: i32,
	reserved: [2]i64,
}

#assert(size_of(Stat) == 144)
#assert(offset_of(Stat, modified) == 48)
#assert(offset_of(Stat, changed) == 64)
#assert(offset_of(Stat, size) == 96)

// Creates a new regular file with mode 0600, never following a link.
fs_write_new :: proc(path: string, data: []u8) -> bool {
	buf: [PATH_CAP]u8
	c := cpath(&buf, path) or_return
	fd := c_open(c, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, u32(0o600))
	if fd < 0 {
		return false
	}
	bump(&g_stats.fds_opened)
	defer close_fd(fd)
	off := 0
	for off < len(data) {
		remaining := len(data) - off
		n := c_write(fd, raw_data(data[off:]), uint(remaining))
		if n < 0 {
			if c_errno()^ == EINTR {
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

Read_Error :: enum {
	None,
	Missing,
	Not_Regular, // a link, directory or special file
	Linked, // more than one hard link
	Oversized,
	Short,
	Long, // data beyond the recorded size
	Oom,
	Transient, // the file could not be read, or was unlinked under the descriptor
}

// Reads one private regular file whose size is checked before any read and
// whose EOF is verified exactly. limit is the largest admissible size.
fs_read_regular :: proc(path: string, limit: u64, a: runtime.Allocator, faults := Io_Faults{}) -> (data: []u8, err: Read_Error) {
	buf: [PATH_CAP]u8
	c, ok := cpath(&buf, path)
	if !ok {
		return nil, .Missing
	}
	fd: i32 = -1
	if faults.step == .Open {
		c_errno()^ = EIO
	} else if faults.step == .Open_Missing {
		c_errno()^ = ENOENT
	} else {
		fd = c_open(c, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
	}
	if fd < 0 {
		// A link or a socket is what the output really is; anything else may pass.
		switch c_errno()^ {
		case ENOENT:
			return nil, .Missing
		case ELOOP, EOPNOTSUPP:
			return nil, .Not_Regular
		}
		return nil, .Transient
	}
	bump(&g_stats.fds_opened)
	defer close_fd(fd)
	st: Stat
	if faults.step == .Stat || c_fstat(fd, &st) != 0 {
		return nil, .Transient
	}
	if faults.links_set {
		st.nlink = faults.links
	}
	if st.mode & S_IFMT != S_IFREG {
		return nil, .Not_Regular
	}
	if st.nlink == 0 {
		return nil, .Transient
	}
	if st.nlink != 1 {
		return nil, .Linked
	}
	if st.size > limit || st.size == 0 {
		return nil, .Oversized
	}
	out, merr := make([]u8, int(st.size), a)
	if merr != nil {
		return nil, .Oom
	}
	off := 0
	for off < len(out) {
		remaining := len(out) - off
		n := -1
		if faults.step == .Read {
			c_errno()^ = EIO
		} else if faults.step == .Read_Eof {
			n = 0
		} else {
			n = c_read(fd, raw_data(out[off:]), uint(remaining))
		}
		if n < 0 {
			if c_errno()^ == EINTR {
				continue
			}
			delete(out, a)
			return nil, .Transient
		}
		if n == 0 {
			delete(out, a)
			return nil, .Short
		}
		off += n
	}
	extra: [1]u8
	for {
		n := -1
		if faults.step == .Probe {
			c_errno()^ = EIO
		} else if faults.step == .Probe_Byte {
			n = 1
		} else {
			n = c_read(fd, &extra[0], 1)
		}
		if n < 0 && c_errno()^ == EINTR {
			continue
		}
		if n != 0 {
			delete(out, a)
			return nil, .Transient if n < 0 else .Long
		}
		break
	}
	return out, .None
}

LIST_CAP :: 64
NAME_CAP :: 48

// A bounded directory listing. Overflow records entries that did not fit.
Dir_List :: struct {
	count:    int,
	names:    [LIST_CAP][NAME_CAP]u8,
	lens:     [LIST_CAP]int,
	overflow: bool,
	failed:   bool,
}

list_name :: proc(l: ^Dir_List, i: int) -> string {
	return string(l.names[i][:l.lens[i]])
}

fs_list :: proc(path: string, l: ^Dir_List, faults := Io_Faults{}) {
	l^ = {}
	buf: [PATH_CAP]u8
	c, ok := cpath(&buf, path)
	if !ok {
		l.failed = true
		return
	}
	d := c_opendir(c)
	if d == nil {
		l.failed = true
		return
	}
	for {
		// A nil entry is the end of the directory only when errno stays zero.
		c_errno()^ = 0
		ent := c_readdir(d)
		if ent == nil {
			if faults.list_after != "" {
				c_errno()^ = EIO
			}
			l.failed = c_errno()^ != 0
			break
		}
		namlen := int(ent[18]) | int(ent[19]) << 8
		name := ent[21:21 + namlen]
		if (namlen == 1 && name[0] == '.') || (namlen == 2 && name[0] == '.' && name[1] == '.') {
			continue
		}
		if faults.list_after != "" && !strings.has_prefix(string(name), faults.list_after) {
			continue
		}
		if l.count >= LIST_CAP || namlen > NAME_CAP {
			l.overflow = true
			continue
		}
		for k in 0 ..< namlen {
			l.names[l.count][k] = name[k]
		}
		l.lens[l.count] = namlen
		l.count += 1
	}
	c_closedir(d)
}

Entry_Kind :: enum {
	Missing,
	Regular,
	Directory,
	Other, // link, device or any other file type
}

fs_kind :: proc(path: string) -> (kind: Entry_Kind, nlink: int, size: u64) {
	kind, nlink, size, _ = fs_inspect(path)
	return
}

// Like fs_kind, but only ENOENT confirms that an entry is missing: any other
// inspection failure reports ok = false.
@(private = "file")
fs_inspect :: proc(path: string, faults := Io_Faults{}) -> (kind: Entry_Kind, nlink: int, size: u64, ok: bool) {
	buf: [PATH_CAP]u8
	c, pok := cpath(&buf, path)
	if !pok {
		return .Missing, 0, 0, false
	}
	st: Stat
	rc: i32 = -1
	if faults.lstat {
		c_errno()^ = EIO
	} else {
		rc = c_lstat(c, &st)
	}
	if rc != 0 {
		return .Missing, 0, 0, c_errno()^ == ENOENT
	}
	switch st.mode & S_IFMT {
	case S_IFREG:
		return .Regular, int(st.nlink), st.size, true
	case S_IFDIR:
		return .Directory, int(st.nlink), st.size, true
	}
	return .Other, int(st.nlink), st.size, true
}

// Removes exactly the tree below path, never following a link, to a bounded
// depth. Reports whether nothing is left behind.
fs_remove_tree :: proc(path: string, depth := 0, faults := Io_Faults{}) -> bool {
	if depth > 6 {
		return false
	}
	kind, _, _, inspected := fs_inspect(path, faults)
	if !inspected {
		return false
	}
	buf: [PATH_CAP]u8
	c, ok := cpath(&buf, path)
	if !ok {
		return false
	}
	switch kind {
	case .Missing:
		return true
	case .Regular, .Other:
		return c_unlink(c) == 0
	case .Directory:
		// Stream the directory so entry count and name length are bounded
		// only by PATH_CAP. Unlinking while reading may skip entries, so
		// repeat passes while each one makes progress.
		for {
			d := c_opendir(c)
			if d == nil {
				return false
			}
			seen := 0
			removed := 0
			for {
				ent := c_readdir(d)
				if ent == nil {
					break
				}
				namlen := int(ent[18]) | int(ent[19]) << 8
				name := ent[21:21 + namlen]
				if (namlen == 1 && name[0] == '.') || (namlen == 2 && name[0] == '.' && name[1] == '.') {
					continue
				}
				seen += 1
				child_buf: [PATH_CAP]u8
				child := join_into(&child_buf, path, string(name))
				if child != "" && fs_remove_tree(child, depth + 1) {
					removed += 1
				}
			}
			c_closedir(d)
			if seen == 0 {
				return c_rmdir(c) == 0
			}
			if removed == 0 {
				return false
			}
		}
	}
	return false
}

// Joins dir and name into the caller's buffer.
join_into :: proc(buf: ^[PATH_CAP]u8, dir, name: string) -> string {
	if len(dir) + 1 + len(name) >= PATH_CAP {
		return ""
	}
	n := 0
	for i in 0 ..< len(dir) {
		buf[n] = dir[i]
		n += 1
	}
	buf[n] = '/'
	n += 1
	for i in 0 ..< len(name) {
		buf[n] = name[i]
		n += 1
	}
	return string(buf[:n])
}

// ---------------------------------------------------------------------------
// Child ownership

Child :: struct {
	pid:   i32,
	life:  i32, // parent-owned write end, -1 when absent
	owned: bool, // true from spawn until the single successful reap
	reaped: bool, // the wait for this pid confirmed it, not merely that ownership ended
	wait:      Wait_Proc, // nil for waitpid
	wait_data: rawptr,
}

Poll :: enum {
	Running,
	Exited,
	Signaled,
	Failed,
}

// The attribute owner calls and the launch, replaced by test doubles. vendor/gekko/spawn_attrs owns
// the Darwin attribute ABI; file actions, argv, environment, launch and reap stay here.
@(private)
Spawn_Seam :: struct {
	init:    proc(attrs: ^spawn_attrs.Attrs, config: spawn_attrs.Config) -> spawn_attrs.Error,
	borrow:  proc(attrs: ^spawn_attrs.Attrs) -> (^rawptr, spawn_attrs.Error),
	destroy: proc(attrs: ^spawn_attrs.Attrs) -> spawn_attrs.Error,
	launch:  proc "c" (pid: ^i32, path: cstring, fa: ^rawptr, attr: ^rawptr, argv: [^]cstring, envp: [^]cstring) -> i32,
}

// Direct launch. argv[0] is the executable path itself. env holds KEY=VALUE.
// Standard error goes to the new private file err_path, or nowhere.
proc_spawn :: proc(exe: string, argv, env: []string, cwd: string, a: runtime.Allocator, err_path := "", lifeline := false) -> (child: Child = Child{life = -1}, ok: bool) {
	seam := Spawn_Seam{spawn_attrs.attrs_init, spawn_attrs.attrs_borrow, spawn_attrs.attrs_destroy, c_spawn}
	return proc_spawn_with(seam, exe, argv, env, cwd, a, err_path, lifeline)
}

@(private)
proc_spawn_with :: proc(seam: Spawn_Seam, exe: string, argv, env: []string, cwd: string, a: runtime.Allocator, err_path := "", lifeline := false) -> (child: Child = Child{life = -1}, ok: bool) {
	exe_b, cwd_b, err_b: [PATH_CAP]u8
	exe_c := cpath(&exe_b, exe) or_return
	cwd_c := cpath(&cwd_b, cwd) or_return
	err_c := cstring("/dev/null")
	err_flags := O_WRONLY
	if err_path != "" {
		err_c = cpath(&err_b, err_path) or_return
		err_flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW
	}

	// Argument and environment strings with their NUL terminators.
	total := 0
	for s in argv {
		total += len(s) + 1
	}
	for s in env {
		total += len(s) + 1
	}
	text, terr := make([]u8, total, a)
	if terr != nil {
		return Child{life = -1}, false
	}
	defer delete(text, a)
	ptrs, perr := make([]cstring, len(argv) + len(env) + 2, a)
	if perr != nil {
		return Child{life = -1}, false
	}
	defer delete(ptrs, a)
	off := 0
	argc := 0
	for s in argv {
		if len(s) == 0 {
			return Child{life = -1}, false
		}
		for i in 0 ..< len(s) {
			if s[i] == 0 {
				return Child{life = -1}, false
			}
			text[off + i] = s[i]
		}
		text[off + len(s)] = 0
		ptrs[argc] = cstring(raw_data(text[off:]))
		argc += 1
		off += len(s) + 1
	}
	ptrs[argc] = nil
	envc := argc + 1
	for s in env {
		for i in 0 ..< len(s) {
			if s[i] == 0 {
				return Child{life = -1}, false
			}
			text[off + i] = s[i]
		}
		text[off + len(s)] = 0
		ptrs[envc] = cstring(raw_data(text[off:]))
		envc += 1
		off += len(s) + 1
	}
	ptrs[envc] = nil

	fa: rawptr
	if c_fa_init(&fa) != 0 {
		return Child{life = -1}, false
	}
	defer c_fa_destroy(&fa)
	attrs: spawn_attrs.Attrs // stays at this address until the launch returns
	if seam.init(&attrs, spawn_attrs.DEFAULT_CONFIG) != {} {
		return Child{life = -1}, false
	}
	// A destroy failure says nothing about a spawned child: its PID is still returned.
	defer _ = seam.destroy(&attrs)
	if c_fa_addopen(&fa, 0, "/dev/null", O_RDONLY, 0) != 0 ||
	   c_fa_addopen(&fa, 1, "/dev/null", O_WRONLY, 0) != 0 ||
	   c_fa_addopen(&fa, 2, err_c, err_flags, 0o600) != 0 ||
	   c_fa_addchdir(&fa, cwd_c) != 0 {
		return Child{life = -1}, false
	}
	life_read, life_write: i32 = -1, -1
	defer if life_read >= 0 { close_fd(life_read) }
	defer if life_write >= 0 { close_fd(life_write) }
	if lifeline {
		pipe_fds: [2]i32
		if c_pipe(&pipe_fds) != 0 do return Child{life = -1}, false
		bump(&g_stats.fds_opened)
		bump(&g_stats.fds_opened)
		defer close_fd(pipe_fds[0])
		life_write = pipe_fds[1]
		F_SETFD :: 2
		FD_CLOEXEC :: i32(1)
		F_DUPFD_CLOEXEC :: 67
		if c_fcntl(life_write, F_SETFD, FD_CLOEXEC) < 0 ||
		   c_fcntl(pipe_fds[0], F_SETFD, FD_CLOEXEC) < 0 {
			return Child{life = -1}, false
		}
		life_read = c_fcntl(pipe_fds[0], F_DUPFD_CLOEXEC, i32(10))
		if life_read < 0 do return Child{life = -1}, false
		bump(&g_stats.fds_opened)
		if c_fa_adddup2(&fa, life_read, 3) != 0 do return Child{life = -1}, false
	}
	attr, berr := seam.borrow(&attrs)
	if berr != {} {
		return Child{life = -1}, false
	}
	pid: i32
	if seam.launch(&pid, exe_c, &fa, attr, raw_data(ptrs[:argc + 1]), raw_data(ptrs[argc + 1:envc + 1])) != 0 {
		return Child{life = -1}, false
	}
	bump(&g_stats.launches)
	endpoint := life_write
	life_write = -1
	return Child{pid = pid, owned = true, life = endpoint}, true
}

// waitpid and its errno, or the child's test double.
@(private = "file")
wait_child :: proc(c: ^Child, status: ^i32, options: i32) -> (rc: i32, err: i32) {
	if c.wait != nil {
		return c.wait(c.wait_data, c.pid, status, options)
	}
	rc = c_waitpid(c.pid, status, options)
	if rc < 0 {
		err = c_errno()^
	}
	return
}

// Release the parent's write end once. This also tells the watcher to exit.
proc_close_life :: proc(c: ^Child) {
	if c.life >= 0 {
		close_fd(c.life)
		c.life = -1
	}
}

ECHILD :: i32(10)
REAP_WAIT_MS :: 2000

proc_poll :: proc(c: ^Child) -> (state: Poll, code: int) {
	if !c.owned do return .Failed, 0
	status: i32
	rc, err := wait_child(c, &status, WNOHANG)
	if rc == 0 || (rc < 0 && err == EINTR) do return .Running, 0
	if rc == c.pid {
		c.owned, c.reaped = false, true
		proc_close_life(c)
		bump(&g_stats.reaped)
		sig := int(status & 0x7f)
		if sig == 0 do return .Exited, int((status >> 8) & 0xff)
		return .Signaled, sig
	}
	if err == ECHILD {
		c.owned = false
		proc_close_life(c)
	}
	return .Failed, 0
}

// Only an owned PID is signalled. The wait is bounded even if interrupted.
proc_kill_reap :: proc(c: ^Child) -> bool {
	if !c.owned || c.pid <= 1 do return c.reaped
	c_kill(c.pid, SIGKILL)
	c_killpg(c.pid, SIGKILL)
	bump(&g_stats.killed)
	start := time.tick_now()
	for polls := 0; ; polls += 1 {
		state, _ := proc_poll(c)
		if c.reaped do return true
		if !c.owned do return false
		if state == .Failed || time.tick_since(start) >= REAP_WAIT_MS * time.Millisecond {
			unresolved_add(c.pid)
			c.owned = false
			proc_close_life(c)
			return false
		}
		remaining := REAP_WAIT_MS * time.Millisecond - time.tick_since(start)
		if remaining > 0 {
			time.sleep(min(remaining, time.Millisecond if polls < 20 else 5 * time.Millisecond))
		}
	}
}

@(private = "file")
unresolved_lock: sync.Mutex
@(private = "file")
unresolved: [16]i32

@(private = "file")
unresolved_add :: proc(pid: i32) {
	sync.mutex_lock(&unresolved_lock)
	defer sync.mutex_unlock(&unresolved_lock)
	for &slot in unresolved {
		if slot == 0 {
			slot = pid
			return
		}
	}
}

unresolved_sweep :: proc() -> int {
	sync.mutex_lock(&unresolved_lock)
	defer sync.mutex_unlock(&unresolved_lock)
	left := 0
	for &pid in unresolved {
		if pid == 0 do continue
		status: i32
		rc := c_waitpid(pid, &status, WNOHANG)
		if rc == pid {
			bump(&g_stats.reaped)
			pid = 0
		} else if rc < 0 && c_errno()^ == ECHILD {
			pid = 0
		} else {
			left += 1
		}
	}
	return left
}

// The path of an existing file with every link resolved, in buf.
fs_real :: proc(path: string, buf: ^[PATH_CAP]u8) -> (real: string, ok: bool) {
	in_buf: [PATH_CAP]u8
	c := cpath(&in_buf, path) or_return
	if c_realpath(c, raw_data(buf[:])) == nil {
		return "", false
	}
	for i in 0 ..< PATH_CAP {
		if buf[i] == 0 {
			return string(buf[:i]), true
		}
	}
	return "", false
}

// A new symbolic link at path that points at target.
fs_link :: proc(target, path: string) -> bool {
	target_buf, path_buf: [PATH_CAP]u8
	t := cpath(&target_buf, target) or_return
	p := cpath(&path_buf, path) or_return
	return c_symlink(t, p) == 0
}

// struct rusage_info_v2 of <sys/resource.h>: the UUID and eighteen counters.
RUsage_V2 :: struct {
	uuid:     [16]u8,
	counters: [18]u64,
}
#assert(size_of(RUsage_V2) == 160)

RUSAGE_INFO_V2 :: i32(2)
@(private = "file")
PHYS_FOOTPRINT :: 7

// Physical memory footprint of a process that is owned and not yet reaped.
child_footprint :: proc(pid: i32) -> (bytes: u64, ok: bool) {
	info: RUsage_V2
	if pid <= 1 || c_pid_rusage(pid, RUSAGE_INFO_V2, &info) != 0 {
		return 0, false
	}
	return info.counters[PHYS_FOOTPRINT], true
}
