package terminal_process

import "base:runtime"
import term ".."

// The execution loop is written against `Ops` so the pipe pressure, escalation, spawn
// failure and reap races can be exercised with deterministic doubles. The Darwin
// implementation of Ops is in darwin.odin.

Env_Policy :: enum u8 {
	Inherit, // the interactive adapter: the user's command sees the user's environment
	Sanitized, // fixtures: a fixed minimal environment
}

Op_Error :: enum u8 {
	None,
	Setup, // pipe, descriptor or spawn-attribute preparation failed
	Spawn, // posix_spawn refused
	Cwd, // the child-local working directory could not be set up
}

Spec :: struct {
	path: string, // absolute executable path
	argv: []string, // argv[0] included; literal, never interpolated
	cwd:  string, // absolute, applied child-locally
	env:  Env_Policy,
}

// A spawned child. `pid` doubles as its process group id. Descriptors are -1 once closed.
Child :: struct {
	pid:    i32,
	out_fd: i32,
	err_fd: i32,
}

Read_Status :: enum u8 {
	Data,
	Would_Block,
	Eof,
	Error,
}

Wait_Result :: struct {
	out_ready: bool,
	err_ready: bool,
	woke:      bool,
	failed:    bool,
}

Signal :: enum u8 {
	Term,
	Kill,
}

Exit_Info :: struct {
	code:   int,
	signal: int, // nonzero when the child was killed by a signal
	reaped: bool,
}

Ops :: struct {
	ctx:          rawptr,
	spawn:        proc(ctx: rawptr, spec: ^Spec) -> (c: Child, e: Op_Error),
	// One nonblocking read. Interrupted calls are retried inside.
	read:         proc(ctx: rawptr, fd: i32, buf: []u8) -> (n: int, st: Read_Status),
	// Wait up to timeout_ms for readable data on either descriptor (-1 skips it) or the
	// wake descriptor. A wake byte is consumed.
	wait:         proc(ctx: rawptr, out_fd, err_fd: i32, timeout_ms: i32) -> Wait_Result,
	// Observe exit without surrendering the process identity (no reap).
	peek_exit:    proc(ctx: rawptr, pid: i32) -> (exited: bool, failed: bool),
	// Reap the direct child once. Called only after peek_exit reported exit or a kill.
	reap:         proc(ctx: rawptr, pid: i32) -> Exit_Info,
	signal_group: proc(ctx: rawptr, pid: i32, sig: Signal) -> bool,
	close_fd:     proc(ctx: rawptr, fd: i32),
	now_ns:       proc(ctx: rawptr) -> i64,
}

// Nondefault configurations require positive step_ms and turn_bytes; zero capture,
// grace and drain values remain meaningful.
Exec_Config :: struct {
	term_grace_ns: i64, // TERM before KILL
	drain_ns:      i64, // post-exit drain for inherited writers
	step_ms:       i32, // longest single wait
	turn_bytes:    int, // read budget per stream per turn
	max_stream:    int, // retained bytes per stream
}

DEFAULT_EXEC_CONFIG :: Exec_Config {
	term_grace_ns = 250_000_000,
	drain_ns      = 250_000_000,
	step_ms       = 20,
	turn_bytes    = 64 * 1024,
	max_stream    = term.MAX_STREAM_BYTES,
}

Exec_Result :: struct {
	stdout:           [dynamic]u8,
	stderr:           [dynamic]u8,
	stdout_truncated: bool,
	stderr_truncated: bool,
	spawned:          bool,
	spawn_error:      Op_Error,
	stopped:          bool, // a stop was observed before the job ended
	term_sent:        bool,
	kill_sent:        bool,
	drain_cut:        bool, // a stream was cut off after exit
	exit:             Exit_Info,
	signals_sent:     int,
	alloc_failed:     bool,
	wait_failed:      bool,
}

exec_result_destroy :: proc(r: ^Exec_Result) {
	delete(r.stdout)
	delete(r.stderr)
	r^ = {}
}

// Append at most the remaining capacity; the excess is dropped and flagged. The caller
// keeps draining so a full pipe never blocks the child.
@(private)
capture :: proc(buf: ^[dynamic]u8, truncated: ^bool, alloc_failed: ^bool, data: []u8, cap: int) {
	room := cap - len(buf)
	take := min(len(data), max(room, 0))
	if take < len(data) {
		truncated^ = true
	}
	if take > 0 {
		if _, err := append(buf, ..data[:take]); err != nil {
			alloc_failed^ = true
			truncated^ = true
		}
	}
}

// run_exec runs one job to completion. The returned buffers use `allocator`, which must
// be thread-safe. `stopped` is polled and is the only input from other threads.
//
// Order (design.md section 3): stop is checked before spawn, immediately after the child
// identity exists and on every turn. TERM goes to the group, KILL follows after the
// grace period. Exit is observed without reaping so group signals stay safe; the
// direct child is reaped exactly once at the end and the group is never signaled
// afterwards.
run_exec :: proc(
	ops: ^Ops,
	spec: ^Spec,
	stop_ctx: rawptr,
	stopped: proc(ctx: rawptr) -> bool,
	cfg: Exec_Config,
	allocator: runtime.Allocator,
) -> (res: Exec_Result) {
	res.stdout = make([dynamic]u8, 0, 0, allocator)
	res.stderr = make([dynamic]u8, 0, 0, allocator)
	if stopped(stop_ctx) {
		res.stopped = true
		return
	}
	child, serr := ops.spawn(ops.ctx, spec)
	if serr != .None {
		res.spawn_error = serr
		return
	}
	res.spawned = true
	out_fd, err_fd := child.out_fd, child.err_fd
	exited := false
	forced := false
	term_at, exit_at: i64
	scratch: [16 * 1024]u8

	for {
		now := ops.now_ns(ops.ctx)
		if !res.stopped && stopped(stop_ctx) {
			res.stopped = true
		}
		if res.stopped && !res.term_sent && !res.kill_sent {
			res.term_sent = true
			term_at = now
			if ops.signal_group(ops.ctx, child.pid, .Term) {
				res.signals_sent += 1
			}
		}
		if res.term_sent && !res.kill_sent && now - term_at >= cfg.term_grace_ns {
			res.kill_sent = true
			if ops.signal_group(ops.ctx, child.pid, .Kill) {
				res.signals_sent += 1
			}
		}
		if !exited {
			done, failed := ops.peek_exit(ops.ctx, child.pid)
			if failed {
				// A failed observation still enters cleanup: kill the group while the
				// identity is certainly ours, then fall through to the blocking reap.
				if !res.kill_sent {
					res.kill_sent = true
					if ops.signal_group(ops.ctx, child.pid, .Kill) {
						res.signals_sent += 1
					}
				}
				exited = true
				forced = true
				exit_at = now
			} else if done {
				exited = true
				exit_at = now
			}
		}

		// Fair, bounded reads: each stream gets at most turn_bytes per turn.
		for s in 0 ..< 2 {
			fd := out_fd if s == 0 else err_fd
			if fd < 0 {
				continue
			}
			spent := 0
			for spent < cfg.turn_bytes {
				n, st := ops.read(ops.ctx, fd, scratch[:])
				if st == .Data && n > 0 {
					spent += n
					if s == 0 {
						capture(&res.stdout, &res.stdout_truncated, &res.alloc_failed, scratch[:n], cfg.max_stream)
					} else {
						capture(&res.stderr, &res.stderr_truncated, &res.alloc_failed, scratch[:n], cfg.max_stream)
					}
					continue
				}
				if st == .Would_Block {
					break
				}
				// Eof, a read error or an empty Data reply close the stream.
				ops.close_fd(ops.ctx, fd)
				if st == .Error {
					if s == 0 {
						res.stdout_truncated = true
					} else {
						res.stderr_truncated = true
					}
				}
				if s == 0 {
					out_fd = -1
				} else {
					err_fd = -1
				}
				break
			}
		}

		if exited && (forced || (out_fd < 0 && err_fd < 0 && (!res.term_sent || res.kill_sent))) {
			break
		}
		if exited && (out_fd >= 0 || err_fd >= 0) && now - exit_at >= cfg.drain_ns {
			// An inherited writer keeps a pipe open. Cut and flag, then clear the group
			// while the unreaped leader still pins its identity.
			if out_fd >= 0 {
				res.stdout_truncated = true
			}
			if err_fd >= 0 {
				res.stderr_truncated = true
			}
			res.drain_cut = true
			if res.term_sent && !res.kill_sent {
				if out_fd >= 0 {ops.close_fd(ops.ctx, out_fd); out_fd = -1}
				if err_fd >= 0 {ops.close_fd(ops.ctx, err_fd); err_fd = -1}
				continue
			}
			if !res.kill_sent {
				res.kill_sent = true
				if ops.signal_group(ops.ctx, child.pid, .Kill) {
					res.signals_sent += 1
				}
			}
			break
		}

		// Wait only if no stream still has pending data: a short wait keeps the loop
		// responsive to stop, wake and exit even when the pipes are quiet.
		wait := ops.wait(ops.ctx, out_fd, err_fd, cfg.step_ms)
		if wait.failed {
			res.wait_failed = true
			if !res.kill_sent {
				res.kill_sent = true
				if ops.signal_group(ops.ctx, child.pid, .Kill) {res.signals_sent += 1}
			}
			break
		}
	}

	if out_fd >= 0 {
		ops.close_fd(ops.ctx, out_fd)
	}
	if err_fd >= 0 {
		ops.close_fd(ops.ctx, err_fd)
	}
	res.exit = ops.reap(ops.ctx, child.pid)
	return
}
