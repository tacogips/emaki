#+build darwin
package terminal_process

// The production adapter: one joinable worker, a one-slot ledger and a mailbox with one
// result envelope. Every lock hold is short; the lock is never held across native work,
// a callback or the join.
//
// Acquisition order (released in reverse): wake pipe, worker thread. A partial init rolls
// back through the same flags.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import term ".."

Spec_For :: proc(user: rawptr, job: ^Job) -> Spec

// Job is the immutable copy of one request. Strings are owned by the adapter heap
// allocator and freed by the worker once the job is finished.
Job :: struct {
	key:     Key,
	command: string,
	cwd:     string,
	path:    string,
}

Adapter_Config :: struct {
	// Zero disables the process-wide fail-stop policy for library consumers.
	shutdown_deadline: time.Duration,
	exec:      Exec_Config,
	env:       Env_Policy,
	// Fixture hook: replace the default `/bin/sh -c command` with a fixed executable.
	// Never wired by the interactive application.
	spec_for:  Spec_For,
	spec_user: rawptr,
	// Injected double; nil selects the Darwin implementation.
	ops:       ^Ops,
}

Up :: enum u8 {
	Wake,
	Worker,
}

Adapter :: struct {
	heap:    runtime.Allocator,
	mu:      sync.Mutex,
	cv:      sync.Cond,
	ledger:  Ledger,
	job:     Job,
	env:     Envelope, // the published envelope (valid while stage is Published)
	cfg:     Adapter_Config,
	dstate:  Darwin_State,
	dops:    Ops,
	ops:     ^Ops,
	stats:   Stats,
	worker:  ^thread.Thread,
	shutdown_watch: Shutdown_Watch,
	up:      bit_set[Up;u8],
	sh_argv: [3]string,
	ready:   bool,
}

@(private = "file")
heap_clone :: proc(s: string, a: runtime.Allocator) -> (out: string, ok: bool) {
	if len(s) == 0 {
		return "", true
	}
	buf, err := make([]u8, len(s), a)
	if err != nil {
		return "", false
	}
	copy(buf, transmute([]u8)s)
	return string(buf), true
}

@(private = "file")
job_free :: proc(j: ^Job, a: runtime.Allocator) {
	delete(j.command, a)
	delete(j.cwd, a)
	delete(j.path, a)
	j^ = {}
}

// adapter_init initializes `a` in place. It never copies a live Adapter.
adapter_init :: proc(a: ^Adapter, cfg: Adapter_Config) -> bool {
	ensure(!a.ready, "adapter already initialized")
	a^ = {}
	a.heap = runtime.heap_allocator()
	a.cfg = cfg
	if a.cfg.exec == {} {
		a.cfg.exec = DEFAULT_EXEC_CONFIG
	}
	ok := false
	defer if !ok {
		adapter_rollback(a)
	}
	if !darwin_state_init(&a.dstate, &a.stats) {
		return false
	}
	a.up += {.Wake}
	a.dops = darwin_ops(&a.dstate)
	a.ops = cfg.ops if cfg.ops != nil else &a.dops
	t := thread.create(worker_main)
	if t == nil {
		return false
	}
	t.data = a
	a.worker = t
	stat_add(&a.stats.workers)
	a.up += {.Worker}
	thread.start(t)
	a.ready = true
	ok = true
	return true
}

@(private = "file")
adapter_rollback :: proc(a: ^Adapter) {
	if .Worker in a.up {
		adapter_stop_worker(a)
	}
	if .Wake in a.up {
		darwin_state_destroy(&a.dstate)
		a.up -= {.Wake}
	}
}

@(private = "file")
adapter_stop_worker :: proc(a: ^Adapter) {
	sync.mutex_lock(&a.mu)
	ledger_shutdown(&a.ledger)
	sync.cond_broadcast(&a.cv)
	sync.mutex_unlock(&a.mu)
	darwin_wake(&a.dstate)
	if a.worker != nil {
		thread.join(a.worker)
		thread.destroy(a.worker)
		a.worker = nil
		stat_add(&a.stats.workers_joined)
	}
	a.up -= {.Worker}
}

// adapter_destroy requires adapter_shutdown (it performs it when still needed). It
// reports whether every acquired resource has been released.
adapter_destroy :: proc(a: ^Adapter) -> bool {
	if !a.ready {
		return true
	}
	adapter_shutdown_impl(a)
	if .Wake in a.up {
		darwin_state_destroy(&a.dstate)
		a.up -= {.Wake}
	}
	clean := stats_outstanding(&a.stats) == 0
	a.ready = false
	return clean
}

adapter_runner :: proc(a: ^Adapter) -> Runner {
	return Runner {
		ctx = a,
		start = adapter_start,
		poll = adapter_poll,
		cancel = adapter_cancel,
		release = adapter_release,
		shutdown = adapter_shutdown,
	}
}

adapter_start :: proc(ctx: rawptr, req: ^term.Request) -> Start_Status {
	a := (^Adapter)(ctx)
	if req == nil || req.kind == .None || req.cwd == "" {
		return .Invalid
	}
	if req.kind == .Run && req.command == "" {
		return .Invalid
	}
	if .Worker not_in a.up {
		return .Unavailable
	}
	job := Job {
		key = key_of_request(req),
	}
	ok1, ok2, ok3: bool
	job.command, ok1 = heap_clone(req.command, a.heap)
	job.cwd, ok2 = heap_clone(req.cwd, a.heap)
	job.path, ok3 = heap_clone(req.path, a.heap)
	if !(ok1 && ok2 && ok3) {
		job_free(&job, a.heap)
		return .Out_Of_Memory
	}
	sync.mutex_lock(&a.mu)
	st := ledger_start(&a.ledger, job.key)
	if st == .Accepted {
		a.job = job
		stat_add(&a.stats.requests)
		sync.cond_signal(&a.cv)
	}
	sync.mutex_unlock(&a.mu)
	if st != .Accepted {
		job_free(&job, a.heap)
	}
	return st
}

adapter_poll :: proc(ctx: rawptr) -> (env: Envelope, ok: bool) {
	a := (^Adapter)(ctx)
	sync.mutex_lock(&a.mu)
	_, _, got := ledger_poll(&a.ledger)
	if got {
		env = a.env
		a.env = {}
	}
	sync.mutex_unlock(&a.mu)
	return env, got
}

adapter_cancel :: proc(ctx: rawptr, stop: term.Stop) -> Stop_Status {
	a := (^Adapter)(ctx)
	sync.mutex_lock(&a.mu)
	st := ledger_stop(&a.ledger, stop)
	sync.mutex_unlock(&a.mu)
	if st == .Recorded {
		darwin_wake(&a.dstate)
	}
	return st
}

adapter_release :: proc(ctx: rawptr, env: ^Envelope) {
	a := (^Adapter)(ctx)
	if env == nil || env.kind == .None {
		return
	}
	// The ledger decides first: only the currently held key is released. A stale or
	// duplicated copy shares payload pointers with an envelope that was already freed, so
	// it must neither free them again nor count as a freed envelope.
	k := envelope_key(env)
	sync.mutex_lock(&a.mu)
	released := ledger_release(&a.ledger, k)
	sync.mutex_unlock(&a.mu)
	if released {
		envelope_free(env)
		stat_add(&a.stats.envelopes_freed)
	}
}

adapter_shutdown :: proc(ctx: rawptr) -> bool {
	a := (^Adapter)(ctx)
	adapter_shutdown_impl(a)
	return true
}

@(private = "file")
adapter_shutdown_impl :: proc(a: ^Adapter) {
	if .Worker not_in a.up {return}
	// Arm before taking the first lock. Disarm only after mailbox disposal.
	watch := shutdown_arm(&a.shutdown_watch, a.cfg.shutdown_deadline)
	defer shutdown_disarm(&a.shutdown_watch, watch)
	adapter_stop_worker(a)
	sync.mutex_lock(&a.mu)
	if ledger_discard_published(&a.ledger) {
		envelope_free(&a.env)
		stat_add(&a.stats.envelopes_freed)
	}
	if a.ledger.stage == .Queued {
		// Unreachable once the worker has drained, kept as a leak guard.
		job_free(&a.job, a.heap)
		stat_add(&a.stats.requests_freed)
		a.ledger.stage = .Idle
		a.ledger.released += 1
	}
	sync.mutex_unlock(&a.mu)
}

// ---------------------------------------------------------------------------
// Worker

@(private = "file")
adapter_stopped :: proc(ctx: rawptr) -> bool {
	a := (^Adapter)(ctx)
	sync.mutex_lock(&a.mu)
	defer sync.mutex_unlock(&a.mu)
	return a.ledger.stop
}

@(private = "file")
worker_main :: proc(t: ^thread.Thread) {
	a := (^Adapter)(t.data)
	for {
		sync.mutex_lock(&a.mu)
		for a.ledger.stage != .Queued && !a.ledger.shutdown {
			sync.cond_wait(&a.cv, &a.mu)
		}
		key, took := ledger_take(&a.ledger)
		sync.mutex_unlock(&a.mu)
		if !took {
			when ODIN_TEST && #config(TERMINAL_FIXTURES, false) {
				fixture_wait_for_shutdown(a)
			}
			return // shutdown with nothing queued
		}
		env := run_job(a, key)
		job_free(&a.job, a.heap)
		stat_add(&a.stats.requests_freed)
		stat_add(&a.stats.envelopes)
		sync.mutex_lock(&a.mu)
		a.env = env
		published := ledger_publish(&a.ledger)
		sync.mutex_unlock(&a.mu)
		if !published {
			// Impossible by the ledger invariant; free rather than leak.
			envelope_free(&env)
			stat_add(&a.stats.envelopes_freed)
		}
	}
}

@(private = "file")
clip_scalars :: proc(s: string, limit: int) -> string {
	if len(s) <= limit {
		return s
	}
	n := limit
	for n > 0 && !utf8.rune_start(s[n]) {
		n -= 1
	}
	return s[:n]
}

@(private = "file")
run_job :: proc(a: ^Adapter, key: Key) -> (env: Envelope) {
	env.generation = key.generation
	env.serial = key.serial
	env.kind = key.kind
	env.allocator = a.heap
	switch key.kind {
	case .None:
		env.diagnostic, env.static_diag = DIAG_SETUP, true
	case .Change_Dir:
		if adapter_stopped(a) {
			env.stopped = true
			return
		}
		canon, derr := resolve_dir(a.job.cwd, a.job.path, a.heap)
		if derr == .None {
			env.cwd = canon
		} else {
			path := clip_scalars(a.job.path, 512)
			msg, merr := strings.concatenate({"cd: ", path, ": ", dir_error_text(derr)}, a.heap)
			if merr == nil {
				env.diagnostic = msg
			} else {
				env.diagnostic, env.static_diag = DIAG_OOM, true
			}
		}
		if adapter_stopped(a) {
			env.stopped = true
		}
	case .Run:
		spec: Spec
		if a.cfg.spec_for != nil {
			spec = a.cfg.spec_for(a.cfg.spec_user, &a.job)
		} else {
			a.sh_argv = {"sh", "-c", a.job.command}
			spec = Spec{"/bin/sh", a.sh_argv[:], a.job.cwd, a.cfg.env}
		}
		res := run_exec(a.ops, &spec, a, adapter_stopped, a.cfg.exec, a.heap)
		defer exec_result_destroy(&res)
		if res.stopped {
			env.stopped = true // content of a stopped job is discarded
			return
		}
		if !res.spawned {
			switch res.spawn_error {
			case .Spawn:
				env.diagnostic, env.static_diag = DIAG_SPAWN, true
			case .None, .Setup, .Cwd:
				env.diagnostic, env.static_diag = DIAG_SETUP, true
			}
			return
		}
		// Move the captured buffers: the dynamic arrays were allocated with a.heap.
		env.stdout = string(res.stdout[:])
		env.stderr = string(res.stderr[:])
		res.stdout = {}
		res.stderr = {}
		env.stdout_truncated = res.stdout_truncated
		env.stderr_truncated = res.stderr_truncated
		if res.alloc_failed {
			env.diagnostic, env.static_diag = DIAG_OOM, true
		}
	}
	return
}
