#+build darwin
package terminal_process

// Darwin implementation of Ops, directory resolution and descriptor accounting.
//
// Fixed-width Darwin ABI: pid_t, int and fds are i32; posix_spawn_file_actions_t and
// posix_spawnattr_t are opaque pointers; sigset_t is u32; siginfo_t is 128 bytes with
// si_pid at byte 12. The parent working directory is never changed, not even
// temporarily: the child cwd is a spawn file action.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode/utf8"

foreign import libc "system:System"

Pollfd :: struct {
	fd:      i32,
	events:  i16,
	revents: i16,
}

@(private = "file")
POLLIN :: i16(0x0001)
@(private = "file")
POLLERR :: i16(0x0008)
@(private = "file")
POLLHUP :: i16(0x0010)
@(private = "file")
POLLNVAL :: i16(0x0020)

@(private = "file")
F_SETFD :: i32(2)
@(private = "file")
F_GETFL :: i32(3)
@(private = "file")
F_SETFL :: i32(4)
@(private = "file")
FD_CLOEXEC :: i32(1)
@(private = "file")
O_NONBLOCK :: i32(0x0004)

@(private = "file")
EINTR :: i32(4)
@(private = "file")
ECHILD :: i32(10)
@(private = "file")
EAGAIN :: i32(35)
@(private = "file")
ENOENT :: i32(2)
@(private = "file")
EACCES :: i32(13)
@(private = "file")
ENOTDIR :: i32(20)

@(private = "file")
SPAWN_SETPGROUP :: i16(0x0002)
@(private = "file")
SPAWN_SETSIGDEF :: i16(0x0004)
@(private = "file")
SPAWN_SETSIGMASK :: i16(0x0008)
@(private = "file")
SPAWN_CLOEXEC_DEFAULT :: i16(0x4000)

@(private = "file")
SIGKILL :: i32(9)
@(private = "file")
SIGTERM :: i32(15)

@(private = "file")
P_PID :: u32(1)
@(private = "file")
WNOHANG :: i32(0x0001)
@(private = "file")
WEXITED :: i32(0x0004)
@(private = "file")
WNOWAIT :: i32(0x0020)

@(private = "file")
X_OK :: i32(1)
@(private = "file")
S_IFMT :: u16(0o170000)
@(private = "file")
S_IFDIR :: u16(0o040000)
PATH_MAX :: 1024

when ODIN_ARCH == .amd64 {
	@(private = "file")
	STAT_SYMBOL :: "stat$INODE64"
} else {
	@(private = "file")
	STAT_SYMBOL :: "stat"
}

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "pipe")
	c_pipe :: proc(fds: ^[2]i32) -> i32 ---
	@(link_name = "fcntl")
	c_fcntl :: proc(fd: i32, cmd: i32, #c_vararg args: ..any) -> i32 ---
	@(link_name = "read")
	c_read :: proc(fd: i32, buf: rawptr, n: uint) -> int ---
	@(link_name = "write")
	c_write :: proc(fd: i32, buf: rawptr, n: uint) -> int ---
	@(link_name = "close")
	c_close :: proc(fd: i32) -> i32 ---
	@(link_name = "poll")
	c_poll :: proc(fds: [^]Pollfd, n: u32, timeout: i32) -> i32 ---
	@(link_name = "waitpid")
	c_waitpid :: proc(pid: i32, status: ^i32, options: i32) -> i32 ---
	@(link_name = "waitid")
	c_waitid :: proc(idtype: u32, id: u32, info: rawptr, options: i32) -> i32 ---
	@(link_name = "killpg")
	c_killpg :: proc(pgrp: i32, sig: i32) -> i32 ---
	@(link_name = "access")
	c_access :: proc(path: cstring, mode: i32) -> i32 ---
	@(link_name = "realpath")
	c_realpath :: proc(path: cstring, resolved: [^]u8) -> [^]u8 ---
	// On Darwin amd64 bare "stat" is the legacy 32-bit-inode struct (st_mode at byte 8);
	// "stat$INODE64" has the same layout as arm64's "stat" (st_dev i32 @0, st_mode u16 @4).
	@(link_name = STAT_SYMBOL)
	c_stat :: proc(path: cstring, buf: rawptr) -> i32 ---
	@(link_name = "__error")
	c_errno :: proc() -> ^i32 ---
	@(link_name = "_NSGetEnviron")
	c_environ :: proc() -> ^[^]cstring ---
	@(link_name = "posix_spawn")
	c_spawn :: proc(pid: ^i32, path: cstring, fa: ^rawptr, attr: ^rawptr, argv: [^]cstring, envp: [^]cstring) -> i32 ---
	@(link_name = "posix_spawn_file_actions_init")
	c_fa_init :: proc(fa: ^rawptr) -> i32 ---
	@(link_name = "posix_spawn_file_actions_destroy")
	c_fa_destroy :: proc(fa: ^rawptr) -> i32 ---
	@(link_name = "posix_spawn_file_actions_addopen")
	c_fa_addopen :: proc(fa: ^rawptr, fd: i32, path: cstring, oflag: i32, mode: u16) -> i32 ---
	@(link_name = "posix_spawn_file_actions_adddup2")
	c_fa_adddup2 :: proc(fa: ^rawptr, fd: i32, newfd: i32) -> i32 ---
	@(link_name = "posix_spawn_file_actions_addchdir_np")
	c_fa_addchdir :: proc(fa: ^rawptr, path: cstring) -> i32 ---
	@(link_name = "posix_spawnattr_init")
	c_attr_init :: proc(attr: ^rawptr) -> i32 ---
	@(link_name = "posix_spawnattr_destroy")
	c_attr_destroy :: proc(attr: ^rawptr) -> i32 ---
	@(link_name = "posix_spawnattr_setflags")
	c_attr_setflags :: proc(attr: ^rawptr, flags: i16) -> i32 ---
	@(link_name = "posix_spawnattr_setpgroup")
	c_attr_setpgroup :: proc(attr: ^rawptr, pgroup: i32) -> i32 ---
	@(link_name = "posix_spawnattr_setsigmask")
	c_attr_setsigmask :: proc(attr: ^rawptr, mask: ^u32) -> i32 ---
	@(link_name = "posix_spawnattr_setsigdefault")
	c_attr_setsigdefault :: proc(attr: ^rawptr, mask: ^u32) -> i32 ---
}

// Descriptor and child accounting: acquired = released + live for each resource.
Stats :: struct {
	fds_opened:    u64,
	fds_closed:    u64,
	children:      u64,
	reaped:        u64,
	workers:       u64,
	workers_joined: u64,
	envelopes:     u64,
	envelopes_freed: u64,
	requests:      u64,
	requests_freed: u64,
}

stat_add :: proc(p: ^u64) {
	sync.atomic_add(p, 1)
}

// stats_outstanding is zero when every acquired resource has been released.
stats_outstanding :: proc(s: ^Stats) -> u64 {
	n := u64(0)
	n += sync.atomic_load(&s.fds_opened) - sync.atomic_load(&s.fds_closed)
	n += sync.atomic_load(&s.children) - sync.atomic_load(&s.reaped)
	n += sync.atomic_load(&s.workers) - sync.atomic_load(&s.workers_joined)
	n += sync.atomic_load(&s.envelopes) - sync.atomic_load(&s.envelopes_freed)
	n += sync.atomic_load(&s.requests) - sync.atomic_load(&s.requests_freed)
	return n
}

Darwin_State :: struct {
	wake_r: i32,
	wake_w: i32,
	origin: time.Tick,
	stats:  ^Stats,
}

// Create the wake pipe (self-pipe). Both ends close-on-exec; the read end nonblocking.
darwin_state_init :: proc(st: ^Darwin_State, stats: ^Stats) -> bool {
	st^ = {-1, -1, time.tick_now(), stats}
	fds: [2]i32
	if c_pipe(&fds) != 0 {
		return false
	}
	stat_add(&stats.fds_opened)
	stat_add(&stats.fds_opened)
	if !set_cloexec(fds[0]) || !set_cloexec(fds[1]) || !set_nonblock(fds[0]) || !set_nonblock(fds[1]) {
		c_close(fds[0])
		c_close(fds[1])
		stat_add(&stats.fds_closed)
		stat_add(&stats.fds_closed)
		return false
	}
	st.wake_r, st.wake_w = fds[0], fds[1]
	return true
}

darwin_state_destroy :: proc(st: ^Darwin_State) {
	if st.wake_r >= 0 {
		c_close(st.wake_r)
		stat_add(&st.stats.fds_closed)
	}
	if st.wake_w >= 0 {
		c_close(st.wake_w)
		stat_add(&st.stats.fds_closed)
	}
	st.wake_r, st.wake_w = -1, -1
}

// Wake the worker from any thread. A full pipe already guarantees a pending wake.
darwin_wake :: proc(st: ^Darwin_State) {
	if st.wake_w >= 0 {
		b := u8(1)
		c_write(st.wake_w, &b, 1)
	}
}

@(private = "file")
set_cloexec :: proc(fd: i32) -> bool {
	return c_fcntl(fd, F_SETFD, FD_CLOEXEC) == 0
}

@(private = "file")
set_nonblock :: proc(fd: i32) -> bool {
	fl := c_fcntl(fd, F_GETFL)
	if fl < 0 {
		return false
	}
	return c_fcntl(fd, F_SETFL, fl | O_NONBLOCK) == 0
}

darwin_ops :: proc(st: ^Darwin_State) -> Ops {
	return Ops {
		ctx = st,
		spawn = darwin_spawn,
		read = darwin_read,
		wait = darwin_wait,
		peek_exit = darwin_peek_exit,
		reap = darwin_reap,
		signal_group = darwin_signal,
		close_fd = darwin_close,
		now_ns = darwin_now,
	}
}

@(private = "file")
SANITIZED_ENV := [?]cstring{"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C", "HOME=/var/empty", nil}

// The launch call, replaced by a test double.
@(private)
Launch_Proc :: proc "c" (pid: ^i32, path: cstring, fa: ^rawptr, attr: ^rawptr, argv: [^]cstring, envp: [^]cstring) -> i32

@(private = "file")
darwin_spawn :: proc(ctx: rawptr, spec: ^Spec) -> (c: Child, e: Op_Error) {
	return darwin_spawn_with(ctx, spec, runtime.heap_allocator(), c_spawn)
}

@(private)
darwin_spawn_with :: proc(ctx: rawptr, spec: ^Spec, heap: runtime.Allocator, launch: Launch_Proc) -> (c: Child, e: Op_Error) {
	st := (^Darwin_State)(ctx)
	if len(spec.path) == 0 || len(spec.argv) == 0 || len(spec.cwd) == 0 || spec.cwd[0] != '/' {
		return {}, .Setup
	}
	outp := [2]i32{-1, -1}
	errp := [2]i32{-1, -1}
	opened := 0
	pipes_ok := true
	if c_pipe(&outp) != 0 {
		pipes_ok = false
	} else {
		stat_add(&st.stats.fds_opened)
		stat_add(&st.stats.fds_opened)
		opened += 2
		if c_pipe(&errp) != 0 {
			pipes_ok = false
		} else {
			stat_add(&st.stats.fds_opened)
			stat_add(&st.stats.fds_opened)
			opened += 2
		}
	}
	child_ends_closed := false
	fa: rawptr
	attr: rawptr
	fa_up, attr_up := false, false
	argv: []cstring // one owned clone per argument, then the nil terminator
	path_c, cwd_c: cstring
	defer {
		if fa_up {
			c_fa_destroy(&fa)
		}
		if attr_up {
			c_attr_destroy(&attr)
		}
		for a in argv {
			delete(a, heap) // nil for the terminator and the slots not yet cloned
		}
		delete(argv, heap)
		delete(path_c, heap)
		delete(cwd_c, heap)
		if e != .None {
			// Roll back every descriptor still open, in order.
			for fd in ([4]i32{outp[0], outp[1], errp[0], errp[1]}) {
				if fd >= 0 {
					c_close(fd)
					stat_add(&st.stats.fds_closed)
				}
			}
		}
	}
	if !pipes_ok {
		return {}, .Setup
	}
	// Distinct descriptors above stdio, close-on-exec, read ends nonblocking.
	for fd in ([4]i32{outp[0], outp[1], errp[0], errp[1]}) {
		if fd < 3 || !set_cloexec(fd) {
			return {}, .Setup
		}
	}
	if !set_nonblock(outp[0]) || !set_nonblock(errp[0]) {
		return {}, .Setup
	}

	perr, cerr: runtime.Allocator_Error
	path_c, perr = strings.clone_to_cstring(spec.path, heap)
	cwd_c, cerr = strings.clone_to_cstring(spec.cwd, heap)
	if perr != nil || cerr != nil || path_c == nil || cwd_c == nil {
		return {}, .Setup
	}
	// Every slot, the terminator included, exists before the first clone.
	if len(spec.argv) >= max(int) / size_of(cstring) {
		return {}, .Setup
	}
	aerr: runtime.Allocator_Error
	argv, aerr = make([]cstring, len(spec.argv) + 1, heap)
	if aerr != nil {
		return {}, .Setup
	}
	for a, i in spec.argv {
		cs, err := strings.clone_to_cstring(a, heap)
		if err != nil || cs == nil {
			return {}, .Setup
		}
		argv[i] = cs
	}

	if c_fa_init(&fa) != 0 {
		return {}, .Setup
	}
	fa_up = true
	if c_attr_init(&attr) != 0 {
		return {}, .Setup
	}
	attr_up = true
	if c_fa_addopen(&fa, 0, "/dev/null", 0, 0) != 0 || // stdin at EOF
	   c_fa_adddup2(&fa, outp[1], 1) != 0 ||
	   c_fa_adddup2(&fa, errp[1], 2) != 0 {
		return {}, .Setup
	}
	if c_fa_addchdir(&fa, cwd_c) != 0 {
		return {}, .Cwd
	}
	sigdef := u32(0xFFFFFFFF)
	sigmask := u32(0)
	if c_attr_setflags(&attr, SPAWN_SETPGROUP | SPAWN_CLOEXEC_DEFAULT | SPAWN_SETSIGDEF | SPAWN_SETSIGMASK) != 0 ||
	   c_attr_setpgroup(&attr, 0) != 0 ||
	   c_attr_setsigdefault(&attr, &sigdef) != 0 ||
	   c_attr_setsigmask(&attr, &sigmask) != 0 {
		return {}, .Setup
	}

	envp: [^]cstring
	switch spec.env {
	case .Inherit:
		envp = c_environ()^
	case .Sanitized:
		envp = raw_data(SANITIZED_ENV[:])
	}
	pid: i32
	if rc := launch(&pid, path_c, &fa, &attr, raw_data(argv[:]), envp); rc != 0 {
		return {}, .Spawn
	}
	stat_add(&st.stats.children)
	// The parent keeps only the read ends. The write ends belong to the child now.
	c_close(outp[1])
	c_close(errp[1])
	stat_add(&st.stats.fds_closed)
	stat_add(&st.stats.fds_closed)
	outp[1], errp[1] = -1, -1
	child_ends_closed = true
	_ = child_ends_closed
	_ = opened
	return Child{pid, outp[0], errp[0]}, .None
}

@(private = "file")
darwin_read :: proc(ctx: rawptr, fd: i32, buf: []u8) -> (n: int, s: Read_Status) {
	if len(buf) == 0 {
		return 0, .Would_Block
	}
	for {
		r := c_read(fd, raw_data(buf), uint(len(buf)))
		if r > 0 {
			return int(r), .Data
		}
		if r == 0 {
			return 0, .Eof
		}
		e := c_errno()^
		if e == EINTR {
			continue
		}
		if e == EAGAIN {
			return 0, .Would_Block
		}
		return 0, .Error
	}
}

@(private = "file")
darwin_wait :: proc(ctx: rawptr, out_fd, err_fd: i32, timeout_ms: i32) -> (r: Wait_Result) {
	st := (^Darwin_State)(ctx)
	fds: [3]Pollfd
	n := 0
	oi, ei, wi := -1, -1, -1
	if out_fd >= 0 {
		oi = n
		fds[n] = Pollfd{out_fd, POLLIN, 0}
		n += 1
	}
	if err_fd >= 0 {
		ei = n
		fds[n] = Pollfd{err_fd, POLLIN, 0}
		n += 1
	}
	if st.wake_r >= 0 {
		wi = n
		fds[n] = Pollfd{st.wake_r, POLLIN, 0}
		n += 1
	}
	if n == 0 {
		time.sleep(time.Duration(timeout_ms) * time.Millisecond)
		return
	}
	rc := c_poll(&fds[0], u32(n), timeout_ms)
	if rc < 0 {
		if c_errno()^ != EINTR {
			r.failed = true
			time.sleep(2 * time.Millisecond) // never spin on a persistent failure
		}
		return
	}
	ready := POLLIN | POLLHUP | POLLERR | POLLNVAL
	if oi >= 0 && fds[oi].revents & ready != 0 {
		r.out_ready = true
	}
	if ei >= 0 && fds[ei].revents & ready != 0 {
		r.err_ready = true
	}
	if wi >= 0 && fds[wi].revents & ready != 0 {
		r.woke = true
		scratch: [64]u8
		for {
			if c_read(st.wake_r, &scratch[0], len(scratch)) <= 0 {
				break
			}
		}
	}
	return
}

@(private = "file")
darwin_peek_exit :: proc(ctx: rawptr, pid: i32) -> (exited: bool, failed: bool) {
	info: [16]u64 // siginfo_t, 128 bytes
	for {
		rc := c_waitid(P_PID, u32(pid), &info, WEXITED | WNOHANG | WNOWAIT)
		if rc == 0 {
			words := (^[32]i32)(&info)
			return words[3] == pid, false // si_pid is set only when a child changed state
		}
		if c_errno()^ == EINTR {
			continue
		}
		return false, true
	}
}

@(private = "file")
darwin_reap :: proc(ctx: rawptr, pid: i32) -> (info: Exit_Info) {
	st := (^Darwin_State)(ctx)
	status: i32
	for {
		rc := c_waitpid(pid, &status, 0)
		if rc == pid {
			break
		}
		if rc < 0 && c_errno()^ == EINTR {
			continue
		}
		return // ECHILD or an unexpected failure: never reaped by us
	}
	stat_add(&st.stats.reaped)
	info.reaped = true
	sig := int(status & 0x7f)
	if sig == 0 {
		info.code = int((status >> 8) & 0xff)
	} else if sig != 0x7f {
		info.signal = sig
	}
	return
}

@(private = "file")
darwin_signal :: proc(ctx: rawptr, pid: i32, sig: Signal) -> bool {
	if pid <= 1 {
		return false // never signal init, the caller's group or a bogus identity
	}
	s := SIGTERM if sig == .Term else SIGKILL
	return c_killpg(pid, s) == 0
}

@(private = "file")
darwin_close :: proc(ctx: rawptr, fd: i32) {
	st := (^Darwin_State)(ctx)
	if fd >= 0 {
		c_close(fd)
		stat_add(&st.stats.fds_closed)
	}
}

@(private = "file")
darwin_now :: proc(ctx: rawptr) -> i64 {
	st := (^Darwin_State)(ctx)
	return i64(time.tick_diff(st.origin, time.tick_now()))
}

// ---------------------------------------------------------------------------
// Directory resolution (Change_Dir), off the UI thread

Dir_Error :: enum u8 {
	None,
	Empty,
	Too_Long,
	Invalid_Text,
	Not_Found,
	Not_Directory,
	No_Access,
}

// resolve_dir resolves `path` literally against the absolute `cwd`: no `~`, variable or
// glob expansion, no process-wide chdir. It canonicalizes, requires a directory with
// search access and returns an absolute UTF-8 path owned by `allocator`.
resolve_dir :: proc(cwd, path: string, allocator: runtime.Allocator) -> (canon: string, err: Dir_Error) {
	if len(path) == 0 {
		return "", .Empty
	}
	for i in 0 ..< len(path) {
		if path[i] == 0 {
			return "", .Invalid_Text
		}
	}
	if !utf8.valid_string(path) {
		return "", .Invalid_Text
	}
	joined: string
	if path[0] == '/' {
		joined = path
	} else {
		if len(cwd) == 0 || cwd[0] != '/' {
			return "", .Invalid_Text
		}
		sep := "" if cwd[len(cwd) - 1] == '/' else "/"
		b, merr := strings.concatenate({cwd, sep, path}, allocator)
		if merr != nil {
			return "", .Too_Long
		}
		joined = b
	}
	defer if path[0] != '/' {
		delete(joined, allocator)
	}
	if len(joined) >= PATH_MAX {
		return "", .Too_Long
	}
	c := strings.clone_to_cstring(joined, allocator)
	if c == nil {
		return "", .Too_Long
	}
	defer delete(c, allocator)
	buf: [PATH_MAX]u8
	if c_realpath(c, raw_data(buf[:])) == nil {
		switch c_errno()^ {
		case ENOTDIR:
			return "", .Not_Directory
		case EACCES:
			return "", .No_Access
		case:
			return "", .Not_Found
		}
	}
	n := 0
	for n < PATH_MAX && buf[n] != 0 {
		n += 1
	}
	if n == 0 || n >= PATH_MAX || buf[0] != '/' {
		return "", .Invalid_Text
	}
	resolved := string(buf[:n])
	if !utf8.valid_string(resolved) {
		return "", .Invalid_Text
	}
	rc := strings.clone_to_cstring(resolved, allocator)
	if rc == nil {
		return "", .Too_Long
	}
	defer delete(rc, allocator)
	// POSIX cd needs a directory with search permission, not read permission: an
	// execute-only (0111) directory is valid. With the 64-bit-inode symbol selected above
	// (STAT_SYMBOL) st_mode (u16) sits at byte 4 on both Darwin architectures; the buffer
	// exceeds the 144-byte structure.
	st: [256]u8
	if c_stat(rc, raw_data(st[:])) != 0 {
		switch c_errno()^ {
		case ENOTDIR:
			return "", .Not_Directory
		case EACCES:
			return "", .No_Access
		case:
			return "", .Not_Found
		}
	}
	mode := u16(st[4]) | u16(st[5]) << 8
	if mode & S_IFMT != S_IFDIR {
		return "", .Not_Directory
	}
	if c_access(rc, X_OK) != 0 {
		return "", .No_Access
	}
	out, cerr := strings.clone(resolved, allocator)
	if cerr != nil {
		return "", .Too_Long
	}
	return out, .None
}

dir_error_text :: proc(e: Dir_Error) -> string {
	switch e {
	case .None:
		return ""
	case .Empty:
		return "empty path"
	case .Too_Long:
		return "path too long"
	case .Invalid_Text:
		return "invalid path"
	case .Not_Found:
		return "No such file or directory"
	case .Not_Directory:
		return "Not a directory"
	case .No_Access:
		return "Permission denied"
	}
	return "failed"
}
