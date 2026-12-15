package terminal_process

import "base:runtime"
import term ".."

// Fake_Runner is the deterministic, process-free Runner used by the smoke run, the app
// callback tests and the replay harness. It creates no thread, no descriptor and no
// child, and it consults only the responder callback. It follows the same ledger as the
// production adapter so the host sees the same stage sequence.

Fake_Response :: struct {
	stdout:           string, // borrowed until the call returns; copied into the envelope
	stderr:           string,
	diagnostic:       string,
	cwd:              string,
	stdout_truncated: bool,
	stderr_truncated: bool,
	polls_before:     int, // polls that return nothing before the envelope is published
	hold:             bool, // never completes by itself; only a stop ends it
}

Fake_Respond :: proc(user: rawptr, key: Key, command, cwd, path: string) -> Fake_Response

Fake_Call :: struct {
	key:     Key,
	command: string, // owned copies
	cwd:     string,
	path:    string,
}

Fake_Runner :: struct {
	allocator: runtime.Allocator,
	respond:   Fake_Respond,
	user:      rawptr,
	ledger:    Ledger,
	response:  Fake_Response,
	owned:     [4]string, // response strings copied at start; freed at publish
	polls:     int,
	pending:   int, // remaining empty polls
	env:       Envelope,
	calls:     [dynamic]Fake_Call,
	starts:    int,
	cancels:   int,
	releases:  int,
	shutdowns: int,
	stale:     int,
	late:      int,
	reject:    Start_Status, // when not Accepted, start returns it without effect
	ready:     bool,
}

fake_init :: proc(f: ^Fake_Runner, respond: Fake_Respond, user: rawptr = nil, allocator := context.allocator) {
	f^ = {}
	f.allocator = allocator
	f.respond = respond
	f.user = user
	f.calls = make([dynamic]Fake_Call, 0, 0, allocator)
	f.ready = true
}

fake_destroy :: proc(f: ^Fake_Runner) {
	if !f.ready {
		return
	}
	for &c in f.calls {
		delete(c.command, f.allocator)
		delete(c.cwd, f.allocator)
		delete(c.path, f.allocator)
	}
	delete(f.calls)
	fake_drop_response(f)
	if f.ledger.stage == .Published {
		envelope_free(&f.env)
	}
	f^ = {}
}

fake_runner :: proc(f: ^Fake_Runner) -> Runner {
	return Runner {
		ctx = f,
		start = fake_start,
		poll = fake_poll,
		cancel = fake_cancel,
		release = fake_release,
		shutdown = fake_shutdown,
	}
}

@(private = "file")
fake_clone :: proc(s: string, a: runtime.Allocator) -> (out: string, ok: bool) {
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
fake_drop_response :: proc(f: ^Fake_Runner) {
	for i in 0 ..< len(f.owned) {
		delete(f.owned[i], f.allocator)
		f.owned[i] = ""
	}
	f.response = {}
}

fake_start :: proc(ctx: rawptr, req: ^term.Request) -> Start_Status {
	f := (^Fake_Runner)(ctx)
	if f.reject != .Accepted {
		return f.reject
	}
	if req == nil || req.kind == .None {
		return .Invalid
	}
	key := key_of_request(req)
	call := Fake_Call{key = key}
	ok1, ok2, ok3: bool
	call.command, ok1 = fake_clone(req.command, f.allocator)
	call.cwd, ok2 = fake_clone(req.cwd, f.allocator)
	call.path, ok3 = fake_clone(req.path, f.allocator)
	free_call := proc(f: ^Fake_Runner, c: ^Fake_Call) {
		delete(c.command, f.allocator)
		delete(c.cwd, f.allocator)
		delete(c.path, f.allocator)
	}
	if !(ok1 && ok2 && ok3) {
		free_call(f, &call)
		return .Out_Of_Memory
	}
	st := ledger_start(&f.ledger, key)
	if st != .Accepted {
		free_call(f, &call)
		return st
	}
	if _, err := append(&f.calls, call); err != nil {
		free_call(f, &call)
		f.ledger.stage = .Idle // roll the accepted start back
		f.ledger.started -= 1
		return .Out_Of_Memory
	}
	f.starts += 1
	ledger_take(&f.ledger)
	resp := f.respond(f.user, key, call.command, call.cwd, call.path) if f.respond != nil else Fake_Response{}
	// Copy the response now so a later poll never reads borrowed storage.
	f.response = resp
	f.owned[0], _ = fake_clone(resp.stdout, f.allocator)
	f.owned[1], _ = fake_clone(resp.stderr, f.allocator)
	f.owned[2], _ = fake_clone(resp.diagnostic, f.allocator)
	f.owned[3], _ = fake_clone(resp.cwd, f.allocator)
	f.pending = resp.polls_before
	return .Accepted
}

fake_poll :: proc(ctx: rawptr) -> (env: Envelope, ok: bool) {
	f := (^Fake_Runner)(ctx)
	f.polls += 1
	if f.ledger.stage == .Working {
		stopped := f.ledger.stop
		if !stopped {
			if f.response.hold {
				return {}, false
			}
			if f.pending > 0 {
				f.pending -= 1
				return {}, false
			}
		}
		e := Envelope {
			generation = f.ledger.key.generation,
			serial     = f.ledger.key.serial,
			kind       = f.ledger.key.kind,
			stopped    = stopped,
			allocator  = f.allocator,
		}
		if !stopped {
			e.stdout, e.stderr, e.diagnostic, e.cwd = f.owned[0], f.owned[1], f.owned[2], f.owned[3]
			f.owned = {} // moved into the envelope
			e.stdout_truncated = f.response.stdout_truncated
			e.stderr_truncated = f.response.stderr_truncated
		}
		fake_drop_response(f)
		f.env = e
		ledger_publish(&f.ledger)
	}
	_, _, got := ledger_poll(&f.ledger)
	if got {
		env = f.env
		f.env = {}
	}
	return env, got
}

fake_cancel :: proc(ctx: rawptr, stop: term.Stop) -> Stop_Status {
	f := (^Fake_Runner)(ctx)
	f.cancels += 1
	st := ledger_stop(&f.ledger, stop)
	#partial switch st {
	case .Stale:
		f.stale += 1
	case .Late:
		f.late += 1
	}
	return st
}

fake_release :: proc(ctx: rawptr, env: ^Envelope) {
	f := (^Fake_Runner)(ctx)
	if env == nil || env.kind == .None {
		return
	}
	// The ledger decides first (as adapter_release does): a stale or duplicated copy shares
	// payload pointers with an envelope already freed and must not be freed or counted.
	k := envelope_key(env)
	if ledger_release(&f.ledger, k) {
		envelope_free(env)
		f.releases += 1
	}
}

fake_shutdown :: proc(ctx: rawptr) -> bool {
	f := (^Fake_Runner)(ctx)
	f.shutdowns += 1
	ledger_shutdown(&f.ledger)
	if f.ledger.stage == .Working {
		// The fake worker retires immediately: the stopped envelope is published and
		// discarded, as the production adapter does for an unpolled result.
		fake_drop_response(f)
		f.ledger.stage = .Idle
		f.ledger.key = {}
		f.ledger.stop = false
		f.ledger.released += 1
	}
	if ledger_discard_published(&f.ledger) {
		envelope_free(&f.env)
	}
	return true
}
