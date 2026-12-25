#+test
package terminal_process

import "core:testing"
import term ".."

// Deterministic doubles: no process, descriptor or thread is created by these tests.

Script :: struct {
	spawn_error:  Op_Error,
	out_data:     []u8,
	err_data:     []u8,
	out_off:      int,
	err_off:      int,
	chunk:        int,
	hold_until_wait: bool,
	peer_alive: bool,
	peer_alive_at_reap: bool,
	out_hold:     bool, // never reaches EOF (an inherited writer)
	exit_at_ns:   i64, // -1: exits only after a signal
	exit_on_term: bool,
	exit_on_kill: bool,
	peek_fail:    bool,
	wait_fail:    bool,
	waits:        int,
	reap_fail:    bool,
	exit_code:    int,
	now:          i64,
	exited:       bool,
	spawns:       int,
	reaps:        int,
	closes:       int,
	signals:      [8]Signal,
	signal_times: [8]i64,
	nsignals:     int,
	reaped_at:    int, // number of signals sent before the reap
	stop_after:   int, // stopped() turns true after this many calls; -1 never
	stop_calls:   int,
}

script_ops :: proc(s: ^Script) -> Ops {
	return Ops {
		ctx = s,
		spawn = proc(ctx: rawptr, spec: ^Spec) -> (Child, Op_Error) {
			s := (^Script)(ctx)
			if s.spawn_error != .None {
				return {}, s.spawn_error
			}
			s.spawns += 1
			return Child{4242, 10, 11}, .None
		},
		read = proc(ctx: rawptr, fd: i32, buf: []u8) -> (int, Read_Status) {
			s := (^Script)(ctx)
			data, off := s.out_data, &s.out_off
			if fd == 11 {
				data, off = s.err_data, &s.err_off
			}
			if off^ >= len(data) {
				if fd == 10 && (s.out_hold || (s.hold_until_wait && s.waits == 0)) {
					return 0, .Would_Block
				}
				return 0, .Eof
			}
			n := min(len(buf), len(data) - off^, s.chunk if s.chunk > 0 else 4096)
			copy(buf[:n], data[off^:off^ + n])
			off^ += n
			return n, .Data
		},
		wait = proc(ctx: rawptr, out_fd, err_fd: i32, timeout_ms: i32) -> Wait_Result {
			s := (^Script)(ctx)
			s.now += i64(timeout_ms) * 1_000_000
			s.waits += 1
			if s.wait_fail && s.waits >= 3 {s.exited = true}
			return Wait_Result{failed = s.wait_fail}
		},
		peek_exit = proc(ctx: rawptr, pid: i32) -> (bool, bool) {
			s := (^Script)(ctx)
			if s.peek_fail {
				return false, true
			}
			if !s.exited && s.exit_at_ns >= 0 && s.now >= s.exit_at_ns {
				s.exited = true
			}
			return s.exited, false
		},
		reap = proc(ctx: rawptr, pid: i32) -> Exit_Info {
			s := (^Script)(ctx)
			s.reaps += 1
			s.reaped_at = s.nsignals
			s.peer_alive_at_reap = s.peer_alive
			return Exit_Info{code = s.exit_code, reaped = !s.reap_fail}
		},
		signal_group = proc(ctx: rawptr, pid: i32, sig: Signal) -> bool {
			s := (^Script)(ctx)
			if s.nsignals < len(s.signals) {
				s.signals[s.nsignals] = sig
				s.signal_times[s.nsignals] = s.now
			}
			s.nsignals += 1
			if sig == .Kill {s.peer_alive = false}
			if (sig == .Term && s.exit_on_term) || (sig == .Kill && s.exit_on_kill) {
				s.exited = true
			}
			return true
		},
		close_fd = proc(ctx: rawptr, fd: i32) {
			s := (^Script)(ctx)
			s.closes += 1
		},
		now_ns = proc(ctx: rawptr) -> i64 {
			s := (^Script)(ctx)
			return s.now
		},
	}
}

script_stopped :: proc(ctx: rawptr) -> bool {
	s := (^Script)(ctx)
	s.stop_calls += 1
	return s.stop_after >= 0 && s.stop_calls > s.stop_after
}

run_script :: proc(s: ^Script, cfg := DEFAULT_EXEC_CONFIG) -> Exec_Result {
	ops := script_ops(s)
	spec := Spec{"/bin/sh", {"sh", "-c", "fixed"}, "/", .Sanitized}
	return run_exec(&ops, &spec, s, script_stopped, cfg, context.allocator)
}

@(test)
exec_collects_both_streams_in_order :: proc(t: ^testing.T) {
	s := Script {
		out_data   = transmute([]u8)string("hello\n"),
		err_data   = transmute([]u8)string("oops\n"),
		chunk      = 2,
		exit_at_ns = 0,
		stop_after = -1,
	}
	res := run_script(&s)
	defer exec_result_destroy(&res)
	testing.expect(t, res.spawned)
	testing.expect_value(t, string(res.stdout[:]), "hello\n")
	testing.expect_value(t, string(res.stderr[:]), "oops\n")
	testing.expect(t, !res.stdout_truncated && !res.stderr_truncated)
	testing.expect_value(t, s.reaps, 1)
	testing.expect_value(t, s.closes, 2)
	testing.expect_value(t, s.nsignals, 0)
}

@(test)
exec_caps_each_stream_and_keeps_draining :: proc(t: ^testing.T) {
	big := make([]u8, term.MAX_STREAM_BYTES + 5000)
	defer delete(big)
	for i in 0 ..< len(big) {
		big[i] = 'x'
	}
	s := Script {
		out_data   = big,
		err_data   = big,
		chunk      = 16 * 1024,
		exit_at_ns = 0,
		stop_after = -1,
	}
	res := run_script(&s)
	defer exec_result_destroy(&res)
	testing.expect_value(t, len(res.stdout), term.MAX_STREAM_BYTES)
	testing.expect_value(t, len(res.stderr), term.MAX_STREAM_BYTES)
	testing.expect(t, res.stdout_truncated && res.stderr_truncated)
	testing.expect_value(t, s.out_off, len(big)) // the excess was drained, not retained
	testing.expect_value(t, s.err_off, len(big))
}

@(test)
exec_spawn_failure_has_nothing_to_reap :: proc(t: ^testing.T) {
	for e in ([?]Op_Error{.Setup, .Spawn, .Cwd}) {
		s := Script {
			spawn_error = e,
			stop_after  = -1,
		}
		res := run_script(&s)
		testing.expect(t, !res.spawned)
		testing.expect_value(t, res.spawn_error, e)
		testing.expect_value(t, s.reaps, 0)
		testing.expect_value(t, s.nsignals, 0)
		exec_result_destroy(&res)
	}
}

@(test)
exec_stop_before_spawn_never_spawns :: proc(t: ^testing.T) {
	s := Script {
		stop_after = 0,
	}
	res := run_script(&s)
	defer exec_result_destroy(&res)
	testing.expect(t, res.stopped)
	testing.expect_value(t, s.spawns, 0)
	testing.expect_value(t, s.reaps, 0)
}

@(test)
exec_stop_after_spawn_terms_then_kills_after_grace :: proc(t: ^testing.T) {
	s := Script {
		exit_at_ns   = -1,
		exit_on_kill = true,
		out_hold     = true,
		stop_after   = 1, // the pre-spawn check passes; the first loop turn sees the stop
	}
	res := run_script(&s)
	defer exec_result_destroy(&res)
	testing.expect(t, res.stopped && res.term_sent && res.kill_sent)
	testing.expect_value(t, s.nsignals, 2)
	testing.expect_value(t, s.signals[0], Signal.Term)
	testing.expect_value(t, s.signals[1], Signal.Kill)
	testing.expect(t, s.signal_times[1] - s.signal_times[0] >= DEFAULT_EXEC_CONFIG.term_grace_ns, "KILL waited for the grace period")
	testing.expect_value(t, s.reaps, 1)
	testing.expect_value(t, s.reaped_at, 2) // every signal precedes the reap
	testing.expect_value(t, s.spawns, 1)
	testing.expect(t, s.waits > 1)
	testing.expect_value(t, s.closes, 2)
	testing.expect(t, res.drain_cut && res.stdout_truncated && !res.stderr_truncated)
}

@(test)
exec_term_exit_still_cleans_group_after_grace :: proc(t: ^testing.T) {
	s := Script{exit_at_ns = -1, exit_on_term = true, stop_after = 1, peer_alive = true}
	cfg := DEFAULT_EXEC_CONFIG
	cfg.drain_ns = 1_000_000
	res := run_script(&s, cfg)
	defer exec_result_destroy(&res)
	testing.expect(t, res.term_sent && res.kill_sent)
	testing.expect_value(t, s.nsignals, 2)
	testing.expect_value(t, s.signals[0], Signal.Term)
	testing.expect_value(t, s.signals[1], Signal.Kill)
	testing.expect(t, s.signal_times[1] - s.signal_times[0] >= cfg.term_grace_ns)
	testing.expect(t, !res.drain_cut && !res.stdout_truncated && !res.stderr_truncated)
	testing.expect_value(t, s.reaps, 1)
	testing.expect_value(t, s.reaped_at, 2)
	testing.expect(t, !s.peer_alive_at_reap)
	testing.expect_value(t, s.closes, 2)
}

@(test)
exec_stop_observed_during_exit_drain_cleans_group :: proc(t: ^testing.T) {
	s := Script{exit_at_ns = 0, out_hold = true, stop_after = 2, peer_alive = true}
	cfg := DEFAULT_EXEC_CONFIG
	cfg.drain_ns = 10_000_000
	res := run_script(&s, cfg)
	defer exec_result_destroy(&res)
	testing.expect(t, res.stopped && res.term_sent && res.kill_sent && res.drain_cut)
	testing.expect_value(t, s.nsignals, 2)
	testing.expect_value(t, s.signals[0], Signal.Term)
	testing.expect_value(t, s.signals[1], Signal.Kill)
	testing.expect(t, s.signal_times[1] - s.signal_times[0] >= cfg.term_grace_ns)
	testing.expect_value(t, s.reaps, 1)
	testing.expect(t, res.stdout_truncated && !res.stderr_truncated)
	testing.expect_value(t, s.reaped_at, 2)
	testing.expect(t, !s.peer_alive_at_reap)
	testing.expect_value(t, s.closes, 2)
}

@(test)
exec_small_capture_drains_both_streams :: proc(t: ^testing.T) {
	s := Script{out_data = transmute([]u8)string("abcdef"), err_data = transmute([]u8)string("uvwxyz"), chunk = 2, exit_at_ns = 0, stop_after = -1}
	cfg := Exec_Config{turn_bytes = 2, step_ms = 1, max_stream = 2, drain_ns = 250_000_000}
	res := run_script(&s, cfg)
	defer exec_result_destroy(&res)
	testing.expect_value(t, string(res.stdout[:]), "ab")
	testing.expect_value(t, string(res.stderr[:]), "uv")
	testing.expect(t, res.stdout_truncated && res.stderr_truncated)
	testing.expect_value(t, s.out_off, len(s.out_data))
	testing.expect_value(t, s.err_off, len(s.err_data))
	testing.expect_value(t, s.reaps, 1)
}

@(test)
exec_inherited_writer_is_cut_after_drain :: proc(t: ^testing.T) {
	s := Script {
		out_data   = transmute([]u8)string("partial"),
		out_hold   = true,
		exit_at_ns = 0,
		stop_after = -1,
	}
	res := run_script(&s)
	defer exec_result_destroy(&res)
	testing.expect(t, res.drain_cut)
	testing.expect(t, res.stdout_truncated && !res.stderr_truncated)
	testing.expect_value(t, string(res.stdout[:]), "partial")
	testing.expect(t, s.now >= DEFAULT_EXEC_CONFIG.drain_ns)
	testing.expect_value(t, s.signals[0], Signal.Kill) // group cleared before the single reap
	testing.expect_value(t, s.reaps, 1)
	testing.expect_value(t, s.reaped_at, 1)
}

@(test)
exec_failed_exit_observation_still_cleans_up :: proc(t: ^testing.T) {
	s := Script {
		peek_fail  = true,
		out_hold   = true,
		stop_after = -1,
	}
	res := run_script(&s)
	defer exec_result_destroy(&res)
	testing.expect(t, res.kill_sent)
	testing.expect_value(t, s.reaps, 1)
	testing.expect_value(t, s.closes, 2)
}

@(test)
ledger_allows_one_outstanding_key :: proc(t: ^testing.T) {
	l: Ledger
	k1 := Key{1, 7, .Run}
	k2 := Key{2, 7, .Run} // same serial, newer generation
	testing.expect_value(t, ledger_start(&l, k1), Start_Status.Accepted)
	testing.expect_value(t, ledger_start(&l, k2), Start_Status.Busy)
	testing.expect_value(t, ledger_start(&l, Key{}), Start_Status.Invalid)
	testing.expect(t, ledger_balanced(&l))
	_, took := ledger_take(&l)
	testing.expect(t, took)
	_, again := ledger_take(&l)
	testing.expect(t, !again)
	testing.expect(t, ledger_publish(&l))
	testing.expect(t, !ledger_publish(&l))
	_, _, got := ledger_poll(&l)
	testing.expect(t, got)
	_, _, twice := ledger_poll(&l)
	testing.expect(t, !twice)
	testing.expect(t, !ledger_release(&l, k2))
	testing.expect(t, ledger_release(&l, k1))
	testing.expect(t, !ledger_release(&l, k1))
	testing.expect(t, ledger_balanced(&l))
	testing.expect_value(t, ledger_start(&l, k2), Start_Status.Accepted)
}

@(test)
ledger_stop_matrix :: proc(t: ^testing.T) {
	l: Ledger
	k := Key{3, 9, .Change_Dir}
	stop := term.Stop{true, 3, 9}
	testing.expect_value(t, ledger_stop(&l, stop), Stop_Status.Stale) // idle
	ledger_start(&l, k)
	testing.expect_value(t, ledger_stop(&l, term.Stop{true, 4, 9}), Stop_Status.Stale) // generation
	testing.expect_value(t, ledger_stop(&l, term.Stop{true, 3, 8}), Stop_Status.Stale) // serial
	testing.expect_value(t, ledger_stop(&l, term.Stop{}), Stop_Status.Stale) // inactive
	testing.expect_value(t, ledger_stop(&l, stop), Stop_Status.Recorded) // queued
	ledger_take(&l)
	testing.expect_value(t, ledger_stop(&l, stop), Stop_Status.Recorded) // working
	ledger_publish(&l)
	testing.expect_value(t, ledger_stop(&l, stop), Stop_Status.Late) // published
	_, stopped, _ := ledger_poll(&l)
	testing.expect(t, stopped)
	testing.expect_value(t, ledger_stop(&l, stop), Stop_Status.Late) // held
	ledger_release(&l, k)
	testing.expect_value(t, ledger_stop(&l, stop), Stop_Status.Stale)
	ledger_start(&l, Key{3, 10, .Run}) // a stop never carries to the next key
	testing.expect(t, !l.stop)
}

@(test)
ledger_shutdown_is_absorbing :: proc(t: ^testing.T) {
	l: Ledger
	ledger_start(&l, Key{1, 1, .Run})
	ledger_shutdown(&l)
	testing.expect(t, l.stop)
	ledger_take(&l)
	ledger_publish(&l)
	testing.expect(t, ledger_discard_published(&l))
	testing.expect_value(t, ledger_start(&l, Key{1, 2, .Run}), Start_Status.Shutdown)
	testing.expect(t, ledger_balanced(&l))
}

@(test)
ledger_conservation_over_every_short_event_sequence :: proc(t: ^testing.T) {
	// Exhaustive over all event strings of length 6 from a 7-event alphabet.
	k := Key{1, 1, .Run}
	for code in 0 ..< 7 * 7 * 7 * 7 * 7 * 7 {
		l: Ledger
		c := code
		for _ in 0 ..< 6 {
			switch c % 7 {
			case 0:
				ledger_start(&l, k)
			case 1:
				ledger_take(&l)
			case 2:
				ledger_stop(&l, term.Stop{true, 1, 1})
			case 3:
				ledger_publish(&l)
			case 4:
				ledger_poll(&l)
			case 5:
				ledger_release(&l, k)
			case 6:
				ledger_discard_published(&l)
			}
			c /= 7
			if !ledger_balanced(&l) || ledger_live(&l) > 1 {
				testing.fail_now(t, "ledger conservation broken")
			}
			if l.stage == .Idle && l.stop {
				testing.fail_now(t, "stop leaked into an idle slot")
			}
		}
	}
}

respond_echo :: proc(user: rawptr, key: Key, command, cwd, path: string) -> Fake_Response {
	switch key.kind {
	case .Change_Dir:
		return Fake_Response{cwd = "/fixed/dir"}
	case .Run, .None:
		return Fake_Response{stdout = "fake output\n", stderr = "fake error\n"}
	}
	return {}
}

@(test)
fake_runner_follows_the_ledger :: proc(t: ^testing.T) {
	f: Fake_Runner
	fake_init(&f, respond_echo)
	defer fake_destroy(&f)
	r := fake_runner(&f)
	req := term.Request {
		kind       = .Run,
		generation = 1,
		serial     = 1,
		command    = "echo hi",
		cwd        = "/tmp",
		allocator  = context.allocator,
	}
	testing.expect_value(t, r.start(r.ctx, &req), Start_Status.Accepted)
	testing.expect_value(t, r.start(r.ctx, &req), Start_Status.Busy)
	env, ok := r.poll(r.ctx)
	testing.expect(t, ok)
	testing.expect_value(t, env.stdout, "fake output\n")
	testing.expect_value(t, len(f.calls), 1)
	testing.expect_value(t, f.calls[0].command, "echo hi")
	_, again := r.poll(r.ctx)
	testing.expect(t, !again)
	late := r.cancel(r.ctx, term.Stop{true, 1, 1})
	testing.expect_value(t, late, Stop_Status.Late)
	r.release(r.ctx, &env)
	testing.expect_value(t, f.releases, 1)
	testing.expect_value(t, f.ledger.stage, Stage.Idle)
}

@(test)
fake_runner_cancel_first_publishes_a_stopped_envelope :: proc(t: ^testing.T) {
	f: Fake_Runner
	fake_init(&f, respond_echo)
	defer fake_destroy(&f)
	r := fake_runner(&f)
	req := term.Request{kind = .Run, generation = 1, serial = 5, command = "x", cwd = "/", allocator = context.allocator}
	r.start(r.ctx, &req)
	testing.expect_value(t, r.cancel(r.ctx, term.Stop{true, 9, 5}), Stop_Status.Stale)
	testing.expect_value(t, r.cancel(r.ctx, term.Stop{true, 1, 5}), Stop_Status.Recorded)
	env, ok := r.poll(r.ctx)
	testing.expect(t, ok && env.stopped)
	testing.expect_value(t, env.stdout, "")
	r.release(r.ctx, &env)
}

// A stale or duplicated envelope copy shares payload pointers with an envelope that was
// already freed: releasing it must neither free again nor count (R2-6b).
@(test)
fake_release_ignores_stale_and_duplicate_copies :: proc(t: ^testing.T) {
	f: Fake_Runner
	fake_init(&f, respond_echo)
	defer fake_destroy(&f)
	r := fake_runner(&f)
	req := term.Request {
		kind       = .Run,
		generation = 1,
		serial     = 1,
		command    = "echo hi",
		cwd        = "/tmp",
		allocator  = context.allocator,
	}
	testing.expect_value(t, r.start(r.ctx, &req), Start_Status.Accepted)
	env, ok := r.poll(r.ctx)
	testing.expect(t, ok)
	stale := Envelope {
		generation = 1,
		serial     = 99, // another key
		kind       = .Run,
		allocator  = context.allocator,
	}
	r.release(r.ctx, &stale)
	testing.expect_value(t, f.releases, 0)
	testing.expect_value(t, f.ledger.stage, Stage.Held) // the held key is untouched
	dup := env // a duplicate copy taken before the release
	r.release(r.ctx, &env)
	testing.expect_value(t, f.releases, 1)
	r.release(r.ctx, &dup) // the key is no longer held: no double free, no count
	testing.expect_value(t, f.releases, 1)
	testing.expect_value(t, f.ledger.stage, Stage.Idle)
}
