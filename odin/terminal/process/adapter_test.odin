#+test
#+build darwin
package terminal_process

import "core:strings"
import "core:testing"
import "core:time"
import term ".."

@(private = "file")
pwd_argv := [1]string{"pwd"}

// The adapter tests use a real worker thread and wake pipe but never a child process:
// execution is replaced by the Script double. The opt-in fixture tests at the end run
// only fixed, benign executables (printf, pwd) and require -define:TERMINAL_FIXTURES=true.

TERMINAL_FIXTURES :: #config(TERMINAL_FIXTURES, false)

wait_envelope :: proc(r: Runner, limit: time.Duration = 5 * time.Second) -> (env: Envelope, ok: bool) {
	start := time.tick_now()
	for time.tick_diff(start, time.tick_now()) < limit {
		if e, got := r.poll(r.ctx); got {
			return e, true
		}
		time.sleep(time.Millisecond)
	}
	return {}, false
}

@(test)
adapter_rejects_partial_execution_config_before_acquisition :: proc(t: ^testing.T) {
	configs := [?]Exec_Config{
		{max_stream = 1},
		{turn_bytes = 1, max_stream = 1},
		{step_ms = 1, max_stream = 1},
		{turn_bytes = -1, step_ms = 1},
		{turn_bytes = 1, step_ms = -1},
	}
	for cfg in configs {
		s := Script{stop_after = -1}
		ops := script_ops(&s)
		a: Adapter
		ok := adapter_init(&a, Adapter_Config{exec = cfg, ops = &ops})
		testing.expect(t, !ok)
		if ok { _ = adapter_destroy(&a) }
		testing.expect_value(t, a.stats.fds_opened, u64(0))
		testing.expect_value(t, a.stats.workers, u64(0))
	}
}

@(test)
adapter_reports_wait_and_reap_failures :: proc(t: ^testing.T) {
	for scenario in 0 ..< 6 {
		s := Script{exit_at_ns = 0, stop_after = -1}
		switch scenario {
		case 0: s.exit_at_ns = -1; s.out_hold = true; s.wait_fail = true
		case 1: s.reap_fail = true
		case 2: s.exit_code = 7
		case 3: s.exit_at_ns = -1; s.out_hold = true; s.wait_fail = true; s.reap_fail = true
		case 4: s.exit_at_ns = 20_000_000; s.hold_until_wait = true
		}
		ops := script_ops(&s)
		a: Adapter
		if !testing.expect(t, adapter_init(&a, Adapter_Config{ops = &ops})) {return}
		r := adapter_runner(&a)
		req := term.Request{kind = .Run, generation = 1, serial = 1, command = "x", cwd = "/", allocator = context.allocator}
		testing.expect_value(t, r.start(r.ctx, &req), Start_Status.Accepted)
		env, ok := wait_envelope(r)
		if testing.expect(t, ok) {
			completion := envelope_completion(&env)
			switch scenario {
			case 0: testing.expect_value(t, completion.diagnostic, DIAG_WAIT)
			case 1, 3: testing.expect_value(t, completion.diagnostic, DIAG_REAP)
			case 2, 4, 5: testing.expect_value(t, completion.diagnostic, "")
			}
			r.release(r.ctx, &env)
		}
		r.shutdown(r.ctx)
		testing.expect(t, adapter_destroy(&a))
		testing.expect_value(t, s.reaps, 1)
		testing.expect_value(t, s.closes, 2)
		testing.expect_value(t, a.stats.envelopes, u64(1))
		testing.expect_value(t, a.stats.envelopes_freed, u64(1))
		testing.expect_value(t, s.nsignals, s.reaped_at)
		if scenario == 1 || scenario == 5 {testing.expect_value(t, s.waits, 0)}
		if s.wait_fail {
			testing.expect_value(t, s.waits, 1)
			testing.expect_value(t, s.signals[0], Signal.Kill)
			testing.expect_value(t, s.reaped_at, 1)
		} else {
			testing.expect_value(t, s.nsignals, 0)
		}
	}
}

@(test)
adapter_runs_one_job_and_releases_everything :: proc(t: ^testing.T) {
	s := Script {
		out_data   = transmute([]u8)string("from double\n"),
		exit_at_ns = 0,
		stop_after = -1,
	}
	ops := script_ops(&s)
	a: Adapter
	if !testing.expect(t, adapter_init(&a, Adapter_Config{ops = &ops})) {
		return
	}
	r := adapter_runner(&a)
	req := term.Request {
		kind       = .Run,
		generation = 1,
		serial     = 1,
		command    = "never executed",
		cwd        = "/",
		allocator  = context.allocator,
	}
	testing.expect_value(t, r.start(r.ctx, &req), Start_Status.Accepted)
	testing.expect_value(t, r.start(r.ctx, &req), Start_Status.Busy)
	env, ok := wait_envelope(r)
	if testing.expect(t, ok, "worker published one envelope") {
		testing.expect_value(t, env.stdout, "from double\n")
		testing.expect_value(t, env.serial, u64(1))
		testing.expect(t, !env.stopped)
		_, second := r.poll(r.ctx)
		testing.expect(t, !second, "one terminal delivery")
		r.release(r.ctx, &env)
	}
	testing.expect(t, r.shutdown(r.ctx))
	testing.expect(t, r.shutdown(r.ctx), "shutdown is idempotent")
	testing.expect_value(t, r.start(r.ctx, &req), Start_Status.Unavailable)
	testing.expect(t, adapter_destroy(&a), "no worker, descriptor, envelope or request outstanding")
	testing.expect_value(t, s.spawns, 1)
	testing.expect_value(t, s.reaps, 1)
}

@(test)
adapter_cancel_before_spawn_publishes_a_stopped_envelope :: proc(t: ^testing.T) {
	// Cancel via the adapter ledger at the spec boundary, after take and
	// before the worker checks its stop flag. No timing assumptions.
	cancel_at_spec :: proc(user: rawptr, job: ^Job) -> Spec {
		adapter_cancel(user, term.Stop{true, job.key.generation, job.key.serial})
		return Spec{"/bin/pwd", pwd_argv[:], job.cwd, .Sanitized}
	}
	s := Script{stop_after = -1}
	ops := script_ops(&s)
	a: Adapter
	cfg := Adapter_Config{ops = &ops, spec_for = cancel_at_spec, spec_user = &a}
	if !testing.expect(t, adapter_init(&a, cfg)) {
		return
	}
	r := adapter_runner(&a)
	req := term.Request{kind = .Run, generation = 2, serial = 4, command = "x", cwd = "/", allocator = context.allocator}
	r.start(r.ctx, &req)
	env, ok := wait_envelope(r)
	if testing.expect(t, ok) {
		testing.expect(t, env.stopped)
		testing.expect_value(t, env.stdout, "")
		r.release(r.ctx, &env)
	}
	// Late, stale: harmless.
	testing.expect_value(t, r.cancel(r.ctx, term.Stop{true, 2, 4}), Stop_Status.Stale)
	r.shutdown(r.ctx)
	testing.expect(t, adapter_destroy(&a))
	testing.expect_value(t, s.spawns, 0)
}

@(test)
adapter_shutdown_with_unpolled_result_frees_it :: proc(t: ^testing.T) {
	s := Script {
		out_data   = transmute([]u8)string("never polled"),
		exit_at_ns = 0,
		stop_after = -1,
	}
	ops := script_ops(&s)
	a: Adapter
	if !testing.expect(t, adapter_init(&a, Adapter_Config{ops = &ops})) {
		return
	}
	r := adapter_runner(&a)
	req := term.Request{kind = .Run, generation = 1, serial = 1, command = "x", cwd = "/", allocator = context.allocator}
	r.start(r.ctx, &req)
	time.sleep(50 * time.Millisecond)
	r.shutdown(r.ctx)
	testing.expect(t, adapter_destroy(&a), "the unpolled envelope was discarded exactly once")
}

@(test)
adapter_rejects_invalid_requests :: proc(t: ^testing.T) {
	s := Script{stop_after = -1}
	ops := script_ops(&s)
	a: Adapter
	if !testing.expect(t, adapter_init(&a, Adapter_Config{ops = &ops})) {
		return
	}
	defer {
		a_ok := adapter_destroy(&a)
		testing.expect(t, a_ok)
	}
	r := adapter_runner(&a)
	none := term.Request{kind = .None, cwd = "/", allocator = context.allocator}
	nocwd := term.Request{kind = .Run, command = "x", allocator = context.allocator}
	nocmd := term.Request{kind = .Run, cwd = "/", allocator = context.allocator}
	testing.expect_value(t, r.start(r.ctx, &none), Start_Status.Invalid)
	testing.expect_value(t, r.start(r.ctx, &nocwd), Start_Status.Invalid)
	testing.expect_value(t, r.start(r.ctx, &nocmd), Start_Status.Invalid)
	testing.expect_value(t, a.ledger.stage, Stage.Idle)
	r.shutdown(r.ctx)
}

@(test)
adapter_change_dir_failure_reports_without_a_process :: proc(t: ^testing.T) {
	s := Script{stop_after = -1}
	ops := script_ops(&s)
	a: Adapter
	if !testing.expect(t, adapter_init(&a, Adapter_Config{ops = &ops})) {
		return
	}
	r := adapter_runner(&a)
	req := term.Request {
		kind       = .Change_Dir,
		generation = 1,
		serial     = 1,
		command    = "cd /definitely/not/a/directory",
		cwd        = "/",
		path       = "/definitely/not/a/directory/emaki-terminal-test",
		allocator  = context.allocator,
	}
	r.start(r.ctx, &req)
	env, ok := wait_envelope(r)
	if testing.expect(t, ok) {
		testing.expect_value(t, env.cwd, "")
		testing.expect(t, strings.has_prefix(env.diagnostic, "cd: "), env.diagnostic)
		testing.expect(t, strings.contains(env.diagnostic, "No such file"))
		r.release(r.ctx, &env)
	}
	r.shutdown(r.ctx)
	testing.expect(t, adapter_destroy(&a))
	testing.expect_value(t, s.spawns, 0)
}

@(test)
resolve_dir_is_literal :: proc(t: ^testing.T) {
	// No expansion: a tilde or variable is just a (nonexistent) name.
	for p in ([?]string{"~", "$HOME", "*", "", "a\x00b"}) {
		c, err := resolve_dir("/", p, context.allocator)
		testing.expect(t, err != .None, p)
		testing.expect_value(t, c, "")
	}
	root, err := resolve_dir("/", "/", context.allocator)
	defer delete(root)
	testing.expect_value(t, err, Dir_Error.None)
	testing.expect_value(t, root, "/")
	dots, derr := resolve_dir("/", "..", context.allocator) // relative to the cwd argument
	defer delete(dots)
	testing.expect_value(t, derr, Dir_Error.None)
	testing.expect_value(t, dots, "/")
}

// ---------------------------------------------------------------------------
// Opt-in fixtures: fixed benign executables, literal argv, sanitized environment.

when TERMINAL_FIXTURES {
	@(private = "file")
	printf_argv := [3]string{"printf", "%s\n", "fixture-output"}

	fixture_spec :: proc(user: rawptr, job: ^Job) -> Spec {
		if job.command == "fixture-printf" {
			return Spec{"/usr/bin/printf", printf_argv[:], job.cwd, .Sanitized}
		}
		return Spec{"/bin/pwd", pwd_argv[:], job.cwd, .Sanitized}
	}

	foreign import libc_t "system:System"

	@(private = "file")
	foreign libc_t {
		@(link_name = "mkdtemp")
		t_mkdtemp :: proc(template: [^]u8) -> [^]u8 ---
		@(link_name = "chmod")
		t_chmod :: proc(path: cstring, mode: u16) -> i32 ---
		@(link_name = "rmdir")
		t_rmdir :: proc(path: cstring) -> i32 ---
		@(link_name = "getenv")
		t_getenv :: proc(name: cstring) -> cstring ---
	}

	// POSIX cd needs search permission only: an execute-only (0111) directory is valid and
	// a regular file is not a directory. Both results depend on reading st_mode from the
	// correct struct stat layout (R2-4).
	@(test)
	resolve_dir_accepts_execute_only_directories_and_rejects_files :: proc(t: ^testing.T) {
		base := "/tmp"
		if e := t_getenv("TMPDIR"); e != nil && len(string(e)) > 0 {
			base = string(e)
		}
		path := strings.concatenate({strings.trim_right(base, "/"), "/xonly.XXXXXXXX"}, context.temp_allocator)
		buf := make([]u8, len(path) + 1, context.temp_allocator)
		copy(buf, path)
		if !testing.expect(t, t_mkdtemp(raw_data(buf)) != nil) {
			return
		}
		dir := cstring(raw_data(buf))
		defer t_rmdir(dir)
		defer t_chmod(dir, 0o700) // restored first so rmdir can run
		testing.expect_value(t, t_chmod(dir, 0o111), 0)
		got, err := resolve_dir("/", string(dir), context.allocator)
		defer delete(got)
		testing.expect_value(t, err, Dir_Error.None)
		testing.expect(t, len(got) > 0)
		f, ferr := resolve_dir("/", "/etc/hosts", context.allocator)
		defer delete(f)
		testing.expect_value(t, ferr, Dir_Error.Not_Directory)
	}

	@(test)
	fixture_printf_and_pwd_run_in_two_independent_directories :: proc(t: ^testing.T) {
		a: Adapter
		if !testing.expect(t, adapter_init(&a, Adapter_Config{env = .Sanitized, spec_for = fixture_spec})) {
			return
		}
		r := adapter_runner(&a)
		for dir, i in ([?]string{"/", "/usr"}) {
			req := term.Request {
				kind       = .Run,
				generation = 1,
				serial     = u64(i + 1),
				command    = "fixture-pwd",
				cwd        = dir,
				allocator  = context.allocator,
			}
			r.start(r.ctx, &req)
			env, ok := wait_envelope(r, 10 * time.Second)
			if testing.expect(t, ok) {
				testing.expect_value(t, strings.trim_space(env.stdout), dir)
				r.release(r.ctx, &env)
			}
		}
		req := term.Request{kind = .Run, generation = 1, serial = 3, command = "fixture-printf", cwd = "/", allocator = context.allocator}
		r.start(r.ctx, &req)
		env, ok := wait_envelope(r, 10 * time.Second)
		if testing.expect(t, ok) {
			testing.expect_value(t, env.stdout, "fixture-output\n")
			r.release(r.ctx, &env)
		}
		r.shutdown(r.ctx)
		testing.expect(t, adapter_destroy(&a))
		testing.expect_value(t, stats_outstanding(&a.stats), u64(0))
	}
}
