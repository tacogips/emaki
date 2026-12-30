#+build darwin
#+private
package ffmpeg_source

// Private Darwin process operations. A child is a direct posix_spawn of an
// absolute path with fixed argv, a minimal environment, a fresh process group,
// null stdin and stderr, one stdout pipe and every other descriptor closed.
// One serialized owner reads, signals and reaps each child.

import "core:sync"
import "core:sys/posix"
import "core:time"
import "core:unicode/utf8"
import mp "../media_playback"
import spawn_attrs "../../vendor/gekko/spawn_attrs"

foreign import libc "system:System"

Pollfd :: struct {
	fd:      i32,
	events:  i16,
	revents: i16,
}

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "proc_pid_rusage")
	c_pid_rusage :: proc(pid: i32, flavor: i32, buffer: rawptr) -> i32 ---
	@(link_name = "pipe")
	c_pipe :: proc(fds: ^[2]i32) -> i32 ---
	@(link_name = "fcntl")
	c_fcntl :: proc(fd: i32, cmd: i32, #c_vararg args: ..any) -> i32 ---
	@(link_name = "read")
	c_read :: proc(fd: i32, buf: rawptr, n: uint) -> int ---
	@(link_name = "close")
	c_close :: proc(fd: i32) -> i32 ---
	@(link_name = "poll")
	c_poll :: proc(fds: [^]Pollfd, n: u32, timeout: i32) -> i32 ---
	@(link_name = "waitpid")
	c_waitpid :: proc(pid: i32, status: ^i32, options: i32) -> i32 ---
	@(link_name = "killpg")
	c_killpg :: proc(pgrp: i32, sig: i32) -> i32 ---
	@(link_name = "access")
	c_access :: proc(path: cstring, mode: i32) -> i32 ---
	@(link_name = "__error")
	c_errno :: proc() -> ^i32 ---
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
}

F_SETFD :: i32(2)
F_GETFL :: i32(3)
F_SETFL :: i32(4)
FD_CLOEXEC :: i32(1)
O_NONBLOCK :: i32(0x0004)
O_RDONLY :: i32(0x0000)
O_WRONLY :: i32(0x0001)
POLLIN :: i16(0x0001)
EINTR :: i32(4)
EAGAIN :: i32(35)
SIGKILL :: i32(9)
WNOHANG :: i32(1)
X_OK :: i32(1)

POLL_SLICE_MS :: i32(10)
VIDEO_LIMIT :: i64(1) << 30

// No inherited report, proxy or locale settings reach the tools.
@(private = "file")
spawn_env := [?]cstring{"LC_ALL=C", "HOME=/var/empty", nil}

// Diagnostic record of children that could not be reaped. Any entry is a hard
// lifecycle failure; see Stats.unresolved.
unresolved_pids: [16]i32
unresolved_count: u64

// ---------------------------------------------------------------------------
// Paths

PATH_BUF :: mp.MAX_PATH_BYTES + 1

// cpath accepts only bounded absolute UTF-8 paths without NUL.
cpath :: proc(buf: ^[PATH_BUF]u8, s: string) -> (cstring, bool) {
	if len(s) == 0 || len(s) > mp.MAX_PATH_BYTES || s[0] != '/' || !utf8.valid_string(s) {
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

// stat follows links, so a linked installation of a tool is accepted.
@(private = "file")
regular_size :: proc(path: cstring) -> (i64, bool) {
	info: posix.stat_t
	if posix.stat(path, &info) != .OK || !posix.S_ISREG(info.st_mode) {
		return 0, false
	}
	return i64(info.st_size), true
}

video_path_ok :: proc(path: string, limit := VIDEO_LIMIT) -> bool {
	buf: [PATH_BUF]u8
	c, ok := cpath(&buf, path)
	if !ok {
		return false
	}
	size, regular := regular_size(c)
	return regular && size >= 1 && size <= limit
}

tool_path_ok :: proc(path: string) -> bool {
	buf: [PATH_BUF]u8
	c, ok := cpath(&buf, path)
	if !ok {
		return false
	}
	_, regular := regular_size(c)
	return regular && c_access(c, X_OK) == 0
}

// ---------------------------------------------------------------------------
// Arguments

ARG_BYTES :: 2 * PATH_BUF + 1024
ARG_COUNT :: 40

// Pointers refer into text, so an Args value must not be copied after a push.
Args :: struct {
	text:     [ARG_BYTES]u8,
	used:     int,
	ptrs:     [ARG_COUNT]cstring,
	count:    int,
	overflow: bool,
}

args_push :: proc(a: ^Args, values: ..string) {
	for s in values {
		if a.count >= ARG_COUNT - 1 || len(s) >= ARG_BYTES - a.used {
			a.overflow = true
			return
		}
		start := a.used
		for i in 0 ..< len(s) {
			a.text[start + i] = s[i]
		}
		a.text[start + len(s)] = 0
		a.ptrs[a.count] = cstring(raw_data(a.text[start:]))
		a.count += 1
		a.used += len(s) + 1
	}
}

// ---------------------------------------------------------------------------
// Children

Child :: struct {
	pid:             i32,
	fd:              i32, // read end of stdout, -1 once closed
	owned:           bool, // true from spawn until the single successful reap
	exit:            Exit,
	group_signalled: bool,
	memory_sample:   time.Tick,
	over_memory:     bool,
}

@(private = "file")
close_counted :: proc(p: ^Provider, fd: i32) {
	c_close(fd)
	sync.atomic_add(&p.counters.pipes_closed, 1)
}

@(private = "file")
configure_pipe :: proc(fds: [2]i32) -> bool {
	// Descriptors below 3 would collide with the standard stream actions.
	if fds[0] < 3 || fds[1] < 3 {
		return false
	}
	if c_fcntl(fds[0], F_SETFD, FD_CLOEXEC) != 0 || c_fcntl(fds[1], F_SETFD, FD_CLOEXEC) != 0 {
		return false
	}
	flags := c_fcntl(fds[0], F_GETFL)
	return flags >= 0 && c_fcntl(fds[0], F_SETFL, flags | O_NONBLOCK) == 0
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

@(private = "file")
launch :: proc(args: ^Args, out: i32) -> (pid: i32, ok: bool) {
	return launch_with({spawn_attrs.attrs_init, spawn_attrs.attrs_borrow, spawn_attrs.attrs_destroy, c_spawn}, args, out)
}

@(private)
launch_with :: proc(seam: Spawn_Seam, args: ^Args, out: i32) -> (pid: i32, ok: bool) {
	fa: rawptr
	if c_fa_init(&fa) != 0 {
		return 0, false
	}
	defer c_fa_destroy(&fa)
	attrs: spawn_attrs.Attrs // stays at this address until the launch returns
	if seam.init(&attrs, spawn_attrs.DEFAULT_CONFIG) != {} {
		return 0, false
	}
	// A destroy failure says nothing about a spawned child: its PID is still returned.
	defer _ = seam.destroy(&attrs)
	if c_fa_addopen(&fa, 0, "/dev/null", O_RDONLY, 0) != 0 ||
	   c_fa_adddup2(&fa, out, 1) != 0 ||
	   c_fa_addopen(&fa, 2, "/dev/null", O_WRONLY, 0) != 0 {
		return 0, false
	}
	attr, berr := seam.borrow(&attrs)
	if berr != {} {
		return 0, false
	}
	if seam.launch(&pid, args.ptrs[0], &fa, attr, raw_data(args.ptrs[:]), raw_data(spawn_env[:])) != 0 {
		return 0, false
	}
	return pid, true
}

child_spawn :: proc(p: ^Provider, args: ^Args) -> (Child, bool) {
	if args.overflow || args.count == 0 {
		return {}, false
	}
	// Recheck before launch because an installation may have been replaced.
	if p.input == .Common && !mach_executable(string(args.ptrs[0])) {
		return {}, false
	}
	fds: [2]i32
	if c_pipe(&fds) != 0 {
		return {}, false
	}
	sync.atomic_add(&p.counters.pipes_opened, 2)
	pid := i32(0)
	ok := configure_pipe(fds)
	if ok {
		pid, ok = launch(args, fds[1])
	}
	close_counted(p, fds[1])
	if !ok {
		close_counted(p, fds[0])
		return {}, false
	}
	sync.atomic_add(&p.counters.spawned, 1)
	return Child{pid = pid, fd = fds[0], owned = true}, true
}

@(private = "file")
close_pipe :: proc(p: ^Provider, c: ^Child) {
	if c.fd >= 0 {
		close_counted(p, c.fd)
		c.fd = -1
	}
}

@(private = "file")
record_unresolved :: proc(p: ^Provider, pid: i32) {
	n := sync.atomic_add(&unresolved_count, 1)
	sync.atomic_store(&unresolved_pids[n % len(unresolved_pids)], pid)
	sync.atomic_add(&p.counters.unresolved, 1)
}

// Non-blocking status. The first terminal answer releases ownership, so this
// never waits on a recycled pid.
@(private = "file")
poll_exit :: proc(p: ^Provider, c: ^Child) {
	for c.owned {
		// Common mode observes a natural exit before reaping. The PID
		// still identifies this group when we send its last signal.
		if p.input == .Common && !c.group_signalled {
			info: posix.siginfo_t
			if posix.waitid(.P_PID, posix.id_t(c.pid), &info, {.EXITED, .NOHANG, .NOWAIT}) != 0 {
				err := posix.errno()
				if err == .EINTR {continue}
				if err == .ECHILD {
					c.owned = false
					c.exit = .Failure
					record_unresolved(p, c.pid)
				}
				// Otherwise keep ownership so timeout or close can kill and reap.
				return
			}
			if info.si_pid == 0 {return}
			stop_group(c)
		}
		status: i32
		rc := c_waitpid(c.pid, &status, WNOHANG)
		if rc == 0 {
			return
		}
		if rc == c.pid {
			c.owned = false
			c.exit = .Success if status == 0 else .Failure
			sync.atomic_add(&p.counters.reaped, 1)
			return
		}
		if c_errno()^ == EINTR {
			continue
		}
		// Someone else consumed the status. That is not a clean reap.
		c.owned = false
		c.exit = .Failure
		record_unresolved(p, c.pid)
	}
}

@(private = "file")
stop_group :: proc(c: ^Child) {
	if !c.group_signalled {
		c_killpg(c.pid, SIGKILL)
		c.group_signalled = true
	}
}

// child_terminate closes the pipe, kills a still owned child and reaps it
// within the reap deadline. A missed deadline is recorded and never counted as
// a reap.
child_terminate :: proc(p: ^Provider, c: ^Child) {
	close_pipe(p, c)
	if !c.owned || c.pid <= 1 {
		return
	}
	stop_group(c)
	start := time.tick_now()
	for {
		poll_exit(p, c)
		if !c.owned {
			return
		}
		if time.tick_since(start) >= p.reap_timeout {
			record_unresolved(p, c.pid)
			return
		}
		time.sleep(time.Millisecond)
	}
}

// child_step makes bounded progress: one poll slice and read, or one status
// check after end of output. Returns true on a read or poll error.
child_step :: proc(p: ^Provider, c: ^Child, dst: []u8, got: ^int) -> bool {
	if c.fd < 0 {
		poll_exit(p, c)
		if c.owned {
			time.sleep(time.Millisecond)
		}
		return false
	}
	fds := [1]Pollfd{{fd = c.fd, events = POLLIN}}
	rc := c_poll(&fds[0], 1, POLL_SLICE_MS)
	if rc < 0 {
		return c_errno()^ != EINTR
	}
	if rc == 0 {
		return false
	}
	room := len(dst) - got^
	n := c_read(c.fd, raw_data(dst[got^:]), uint(room))
	if n > 0 {
		got^ += n
		return false
	}
	if n == 0 {
		close_pipe(p, c)
		return false
	}
	e := c_errno()^
	return e != EINTR && e != EAGAIN
}


// Darwin rusage_info_v2 is a UUID followed by eighteen 64-bit counters.
RUsage_V2 :: struct {
	uuid:     [16]u8,
	counters: [18]u64,
}
#assert(size_of(RUsage_V2) == 160)

child_over_memory :: proc(p: ^Provider, c: ^Child) -> bool {
	if p.memory_limit == 0 || !c.owned || c.pid <= 1 || c.over_memory {
		return c.over_memory
	}
	now := time.tick_now()
	if c.memory_sample != {} && time.tick_diff(c.memory_sample, now) < 20 * time.Millisecond {
		return false
	}
	c.memory_sample = now
	info: RUsage_V2
	RUSAGE_INFO_V2 :: i32(2)
	PHYS_FOOTPRINT :: 7
	if c_pid_rusage(c.pid, RUSAGE_INFO_V2, &info) == 0 {
		c.over_memory = info.counters[PHYS_FOOTPRINT] > p.memory_limit
	}
	return c.over_memory
}
