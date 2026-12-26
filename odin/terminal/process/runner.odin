package terminal_process

import "base:runtime"
import term ".."

// Envelope is the one terminal result of a job. All strings are owned by `allocator`
// except a diagnostic marked static. The host borrows it as a term.Completion and then
// calls Runner.release exactly once.
Envelope :: struct {
	generation:       u64,
	serial:           u64,
	kind:             term.Request_Kind,
	stdout:           string,
	stderr:           string,
	diagnostic:       string,
	cwd:              string,
	stdout_truncated: bool,
	stderr_truncated: bool,
	stopped:          bool, // the job ended because a stop was recorded (retirement certificate)
	static_diag:      bool, // diagnostic is a literal, not owned
	allocator:        runtime.Allocator,
}

envelope_key :: proc(e: ^Envelope) -> Key {
	return Key{e.generation, e.serial, e.kind}
}

// envelope_completion borrows the envelope for term.session_complete.
envelope_completion :: proc(e: ^Envelope) -> term.Completion {
	return term.Completion {
		generation = e.generation,
		serial = e.serial,
		kind = e.kind,
		stdout = e.stdout,
		stderr = e.stderr,
		diagnostic = e.diagnostic,
		cwd = e.cwd,
		stdout_truncated = e.stdout_truncated,
		stderr_truncated = e.stderr_truncated,
	}
}

// envelope_free releases every owned string once and zeroes the record.
envelope_free :: proc(e: ^Envelope) {
	a := e.allocator
	if a.procedure != nil {
		delete(e.stdout, a)
		delete(e.stderr, a)
		if !e.static_diag {
			delete(e.diagnostic, a)
		}
		delete(e.cwd, a)
	}
	e^ = {}
}

// Runner is the injectable job interface. `ctx` outlives every call. All procedures run
// on the host (main) thread and never block.
//
//   start    copies the immutable fields of `req` before it returns. The host always
//            calls term.request_destroy on the original afterwards.
//   poll     nonblocking; transfers at most one envelope to the caller.
//   cancel   records a stop for the exact key; never waits. Late and stale are harmless.
//   release  returns a polled envelope exactly once.
//   shutdown requests stop, wakes and joins the worker. Idempotent. False on failure.
Runner :: struct {
	ctx:      rawptr,
	start:    proc(ctx: rawptr, req: ^term.Request) -> Start_Status,
	poll:     proc(ctx: rawptr) -> (env: Envelope, ok: bool),
	cancel:   proc(ctx: rawptr, stop: term.Stop) -> Stop_Status,
	release:  proc(ctx: rawptr, env: ^Envelope),
	shutdown: proc(ctx: rawptr) -> bool,
}

runner_valid :: proc(r: Runner) -> bool {
	return r.start != nil && r.poll != nil && r.cancel != nil && r.release != nil && r.shutdown != nil
}

// A polled or refused result that cannot be applied is retried MAX_HELD_FAILS times.
MAX_HELD_FAILS :: 64

// held_fails_exhausted decides from one result's failure count whether to give up on it.
held_fails_exhausted :: proc(fails: int) -> bool {
	return fails > MAX_HELD_FAILS
}

// Static diagnostics that need no allocation, so even exhaustion can terminate a job.
DIAG_OOM :: "[out of memory]"
DIAG_SPAWN :: "[could not start the command]"
DIAG_SETUP :: "[could not prepare the command]"
DIAG_WAIT :: "[could not wait for the command]"
DIAG_REAP :: "[could not confirm command cleanup]"
DIAG_WORKER :: "[worker unavailable]"
