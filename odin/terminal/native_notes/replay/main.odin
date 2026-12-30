package main

// Replay of native_notes/native.qnt ITF traces.
//
// Production decisions. Two production objects decide every transition they own:
//
//   * `terminal_process.Ledger` (stage, key, stop flag, started/released, shutdown) via
//     ledger_start, ledger_take, ledger_stop, ledger_publish, ledger_poll, ledger_release
//     and ledger_shutdown;
//   * `terminal.Session` (the core) for the session phase and identity checks: a start is
//     session_submit of a typed benign line (the returned Request is destroyed, never
//     executed), an application is session_complete, a cancellation is session_cancel, a
//     retirement is session_retire (also for a refused start), a close is session_close.
//     `cancelling`, `closed`, `next_serial`, `gen` and every applied/retired outcome come
//     from the session, never from the expected rows.
//
// What stays a driver mirror (it has no portable production object: it lives in the Darwin
// host, the adapter's worker or the AppKit view): delivery credits and their withdrawal,
// child/signals, native callbacks, GPU frames, input owner, the failed-application counter
// (its give-up decision is terminal_process.held_fails_exhausted) and the per-key
// resolution flags. Their guards are derived only from the
// action inputs, the production ledger and the production session. The Odin host tests
// cover those production halves directly.
//
// Capture is not mirrored: every chunk of the live job is delivered again, in order, to the
// production run_exec through scripted Ops, and its retained bytes and flags are compared.
//
// No process is started, no window is created, nothing touches a shell: the typed lines are
// data handed to the core's decision procedure and the resulting Request is destroyed.

import tp "../../process"
import term "../.."
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import q "../../../../vendor/raven/quint-odin"

CAP :: 4
MAX_GPU :: 2
MAX_REFS :: 2
MAX_MINT :: 2
MAX_CHUNKS :: 128
CHUNKS := [4]string{"", "abc", "XYZ", "de"}

VARS := []string {
	"op", "ok", "in_gen", "in_serial", "in_kind", "in_n", "gen", "next_serial", "stage",
	"key_gen", "key_serial", "key_kind", "stopped", "cancelling", "rej", "minted", "credit",
	"withdrawn", "rejects", "started", "released", "child", "signals", "applied",
	"key_applied", "retired", "key_retired", "retries", "held", "polls", "failed",
	"close_intent", "out", "err", "out_trunc", "err_trunc", "out_omitted", "err_omitted",
	"refs", "gpu",
	"closed", "destroyed", "owner", "failures",
}

Action :: struct {
	op:        string,
	in_gen:    int,
	in_serial: int,
	in_kind:   string,
	in_n:      int,
}

Expected :: struct {
	action:      Action,
	ok:          bool,
	gen:         int,
	next_serial: int,
	stage:       int,
	key_gen:     int,
	key_serial:  int,
	key_kind:    string,
	stopped:     bool,
	cancelling:  bool,
	rej:         bool,
	minted:      int,
	credit:      int,
	withdrawn:   int,
	rejects:     int,
	started:     int,
	released:    int,
	child:       int,
	signals:     int,
	applied:     int,
	key_applied: bool,
	retired:     int,
	key_retired: bool,
	retries:     int,
	held:        bool,
	polls:       int,
	failed:      bool,
	close_intent: bool,
	out:         []int,
	err:         []int,
	out_trunc:   bool,
	err_trunc:   bool,
	out_omitted: int,
	err_omitted: int,
	refs:        int,
	gpu:         int,
	closed:      bool,
	destroyed:   bool,
	owner:       string,
	failures:    int,
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	f :: q.field_value
	r.op = q.expect_string(f(row, "op")) or_return
	r.in_gen = q.expect_int(f(row, "in_gen"), int) or_return
	r.in_serial = q.expect_int(f(row, "in_serial"), int) or_return
	r.in_kind = q.expect_string(f(row, "in_kind")) or_return
	r.in_n = q.expect_int(f(row, "in_n"), int) or_return
	return r, nil
}

decode_ints :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	f :: q.field_value
	i :: proc(row: q.Record, n: string) -> (int, q.Decode_Error) {
		return q.expect_int(q.field_value(row, n), int)
	}
	r.action = decode_action(row, a) or_return
	r.ok = q.expect_bool(f(row, "ok")) or_return
	r.gen = i(row, "gen") or_return
	r.next_serial = i(row, "next_serial") or_return
	r.stage = i(row, "stage") or_return
	r.key_gen = i(row, "key_gen") or_return
	r.key_serial = i(row, "key_serial") or_return
	r.key_kind = q.expect_string(f(row, "key_kind")) or_return
	r.stopped = q.expect_bool(f(row, "stopped")) or_return
	r.cancelling = q.expect_bool(f(row, "cancelling")) or_return
	r.rej = q.expect_bool(f(row, "rej")) or_return
	r.minted = i(row, "minted") or_return
	r.credit = i(row, "credit") or_return
	r.withdrawn = i(row, "withdrawn") or_return
	r.rejects = i(row, "rejects") or_return
	r.started = i(row, "started") or_return
	r.released = i(row, "released") or_return
	r.child = i(row, "child") or_return
	r.signals = i(row, "signals") or_return
	r.applied = i(row, "applied") or_return
	r.key_applied = q.expect_bool(f(row, "key_applied")) or_return
	r.retired = i(row, "retired") or_return
	r.key_retired = q.expect_bool(f(row, "key_retired")) or_return
	r.retries = i(row, "retries") or_return
	r.held = q.expect_bool(f(row, "held")) or_return
	r.polls = i(row, "polls") or_return
	r.failed = q.expect_bool(f(row, "failed")) or_return
	r.close_intent = q.expect_bool(f(row, "close_intent")) or_return
	r.out = decode_ints(f(row, "out"), a) or_return
	r.err = decode_ints(f(row, "err"), a) or_return
	r.out_trunc = q.expect_bool(f(row, "out_trunc")) or_return
	r.err_trunc = q.expect_bool(f(row, "err_trunc")) or_return
	r.out_omitted = i(row, "out_omitted") or_return
	r.err_omitted = i(row, "err_omitted") or_return
	r.refs = i(row, "refs") or_return
	r.gpu = i(row, "gpu") or_return
	r.closed = q.expect_bool(f(row, "closed")) or_return
	r.destroyed = q.expect_bool(f(row, "destroyed")) or_return
	r.owner = q.expect_string(f(row, "owner")) or_return
	r.failures = i(row, "failures") or_return
	return r, nil
}

State :: struct {
	l:           tp.Ledger, // PRODUCTION
	sess:        term.Session, // PRODUCTION
	sess_up:     bool,
	ready:       bool,
	last_key:    tp.Key, // the last key the production ledger accepted
	rej_c:       term.Completion, // the completion of a refused start (host: h.rejected)
	action:      Action, // recorded from the decoded action
	ok:          bool,
	apply_contract: bool,
	apply_calls, expected_apply_calls: int,
	// Every ledger_poll of the step, refused ones included, against the count the state
	// before the action allows.
	poll_calls, expected_poll_calls: int,
	// driver mirrors (see header)
	delivery:    u64,
	minted:      int,
	credit:      int,
	withdrawn:   int,
	rejects:     int,
	rej:         bool,
	child:       int,
	signals:     int,
	applied:     int,
	key_applied: bool,
	retired:     int,
	key_retired: bool,
	retries:     int,
	polls:       int,
	failed:      bool,
	close_intent: bool,
	// The live job's deliveries and what production run_exec retained from them.
	// lifetime: State owns chunks; run_capture lends a slice to one synchronous run_exec.
	chunks:      [MAX_CHUNKS]Chunk,
	nchunks:     int,
	out, err:    [CAP * 4]int,
	nout, nerr:  int,
	out_trunc:   bool,
	err_trunc:   bool,
	out_omitted: int,
	err_omitted: int,
	alloc_failed: bool,
	refs:        int,
	gpu:         int,
	destroyed:   bool,
	owner:       string,
	failures:    int,
}

Chunk :: struct {
	err:  bool,
	text: int,
}

// run_exec's operating system: the recorded chunks arrive one read at a time, in order.
// lifetime: run_capture owns the Feed on its stack and run_exec returns before it ends;
// chunks borrows State.chunks, which no step changes while run_exec reads it.
Feed :: struct {
	chunks:              []Chunk,
	next:                int,
	out_bytes, err_bytes: int, // bytes handed to run_exec, per stream
}

FEED_OUT :: 10
FEED_ERR :: 11

feed_ops :: proc(f: ^Feed) -> tp.Ops {
	return {
		ctx = f,
		spawn = proc(ctx: rawptr, spec: ^tp.Spec) -> (tp.Child, tp.Op_Error) {
			return {4242, FEED_OUT, FEED_ERR}, .None
		},
		read = proc(ctx: rawptr, fd: i32, buf: []u8) -> (int, tp.Read_Status) {
			f := (^Feed)(ctx)
			for f.next < len(f.chunks) && CHUNKS[f.chunks[f.next].text] == "" {f.next += 1}
			if f.next == len(f.chunks) {return 0, .Eof}
			c := f.chunks[f.next]
			if c.err != (fd == FEED_ERR) {return 0, .Would_Block}
			f.next += 1
			n := copy(buf, CHUNKS[c.text])
			if c.err {f.err_bytes += n} else {f.out_bytes += n}
			return n, .Data
		},
		wait = proc(ctx: rawptr, out_fd, err_fd: i32, timeout_ms: i32) -> tp.Wait_Result {return {}},
		peek_exit = proc(ctx: rawptr, pid: i32) -> (bool, bool) {
			f := (^Feed)(ctx)
			return f.next == len(f.chunks), false
		},
		reap = proc(ctx: rawptr, pid: i32) -> tp.Exit_Info {return {reaped = true}},
		signal_group = proc(ctx: rawptr, pid: i32, sig: tp.Signal) -> bool {return true},
		close_fd = proc(ctx: rawptr, fd: i32) {},
		now_ns = proc(ctx: rawptr) -> i64 {return 0},
	}
}

// Runs the deliveries so far through production capture with a stream cap of CAP.
run_capture :: proc(s: ^State) -> bool {
	feed := Feed{chunks = s.chunks[:s.nchunks]}
	ops := feed_ops(&feed)
	spec: tp.Spec
	cfg := tp.Exec_Config{drain_ns = max(i64), step_ms = 1, turn_bytes = 64, max_stream = CAP}
	res := tp.run_exec(&ops, &spec, nil, proc(ctx: rawptr) -> bool {return false}, cfg, context.allocator)
	defer tp.exec_result_destroy(&res)
	if len(res.stdout) > len(s.out) || len(res.stderr) > len(s.err) {return false}
	s.nout, s.nerr = len(res.stdout), len(res.stderr)
	for b, i in res.stdout {s.out[i] = int(b)}
	for b, i in res.stderr {s.err[i] = int(b)}
	s.out_trunc, s.err_trunc, s.alloc_failed = res.stdout_truncated, res.stderr_truncated, res.alloc_failed
	// Delivered minus retained: only a run_exec that drains past the cap matches the model.
	s.out_omitted = feed.out_bytes - len(res.stdout)
	s.err_omitted = feed.err_bytes - len(res.stderr)
	return true
}

// The only ledger_poll boundary of the driver: attempts and successes are counted apart.
poll_call :: proc(s: ^State) {
	s.poll_calls += 1
	if _, _, ok := tp.ledger_poll(&s.l); ok {s.polls += 1}
}

// The host takes a published result once and keeps it until release.
poll_once :: proc(s: ^State) {
	if s.l.stage == .Published {
		poll_call(s)
	}
}

// Attempts the action may make, read from the state before it and from its inputs only. A
// result already held is never polled again. Only a valid Published acceptance polls on apply.
poll_budget :: proc(s: ^State, a: Action) -> int {
	l := &s.l
	if l.stage != .Published {return 0}
	phase := term.session_phase(&s.sess)
	open_key := !resolved(s)
	exact := key_is(s, a.in_gen, a.in_serial) && l.key.kind == kind_of(a.in_kind)
	allowed := false
	switch a.op {
	case "apply":
		allowed = open_key && exact && phase == .Running
	case "retire":
		allowed = open_key && exact && phase == .Cancelling
	case "service_fail":
		allowed = open_key && a.in_kind == "held" && phase != .Closed
	case "release":
		allowed = resolved(s) || phase == .Closed
	}
	return 1 if allowed else 0
}

kind_of :: proc(s: string) -> term.Request_Kind {
	switch s {
	case "run":
		return .Run
	case "cd":
		return .Change_Dir
	}
	return .None
}

kind_name :: proc(k: term.Request_Kind) -> string {
	switch k {
	case .Run:
		return "run"
	case .Change_Dir:
		return "cd"
	case .None:
		return ""
	}
	return ""
}

// model stage number of a production stage: Published and Held are both 3
stage_num :: proc(st: tp.Stage) -> int {
	switch st {
	case .Idle:
		return 0
	case .Queued:
		return 1
	case .Working:
		return 2
	case .Published, .Held:
		return 3
	}
	return -1
}

is_closed :: proc(s: ^State) -> bool {
	return term.session_phase(&s.sess) == .Closed
}

// session_open builds a fresh focused Insert session for one generation. The cwd and
// home are fixed benign strings; nothing is spawned.
session_open :: proc(s: ^State, generation: u64) -> bool {
	cfg := term.Config{cwd = "/", home = "/", generation = generation}
	if term.session_init(&s.sess, cfg) != .None {
		return false
	}
	s.sess_up = true
	term.session_set_focus(&s.sess, true)
	return true
}

session_close_down :: proc(s: ^State) {
	if s.sess_up {
		term.session_destroy(&s.sess)
		s.sess_up = false
	}
}

// set_input replaces the editable tail with `line` (data only; it is never executed).
set_input :: proc(s: ^State, line: string) -> bool {
	p, n := term.session_prompt_start(&s.sess), term.session_len(&s.sess)
	if n > p {
		if st, _ := term.session_replace(&s.sess, p, n, ""); st != .Applied {
			return false
		}
	}
	st, _ := term.session_insert_text(&s.sess, line)
	return st == .Applied
}

// submit_line is the production dispatch decision: type a benign line of the requested
// kind and call session_submit with the next fresh delivery. The returned Request is
// destroyed here, it is never handed to a process.
submit_line :: proc(s: ^State, kind: term.Request_Kind) -> (req: term.Request, ok: bool) {
	line := "echo model" if kind == .Run else "cd /"
	if !set_input(s, line) {
		return {}, false
	}
	s.delivery += 1
	r, st, _ := term.session_submit(&s.sess, s.delivery)
	if st != .Dispatched {
		term.request_destroy(&r)
		return {}, false
	}
	return r, true
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	session_close_down(s)
	s^ = {}
	s.ready = true
	s.action = a
	s.ok = true
	s.apply_contract = true
	s.owner = "ordinary"
	if !session_open(s, 1) {
		return false
	}
	return a.op == "init"
}

key_is :: proc(s: ^State, g, sr: int) -> bool {
	return s.l.key.generation == u64(g) && s.l.key.serial == u64(sr)
}

resolved :: proc(s: ^State) -> bool {
	return s.key_applied || s.key_retired
}

held_or_published :: proc(l: ^tp.Ledger) -> bool {
	return l.stage == .Published || l.stage == .Held
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	s.action = a
	s.ok = false
	s.apply_contract = true
	s.apply_calls = 0
	s.expected_apply_calls = 0
	s.poll_calls = 0
	s.expected_poll_calls = poll_budget(s, a)
	if a.op == "apply" && held_or_published(&s.l) && !resolved(s) {s.expected_apply_calls = 1}
	l := &s.l
	sess := &s.sess
	switch a.op {
	case "mint":
		if s.credit == 0 && !is_closed(s) && s.minted < MAX_MINT {
			s.minted += 1
			s.credit = 1
			s.ok = true
		}
	case "start":
		if s.credit == 1 && !is_closed(s) && s.owner == "ordinary" && !s.rej && l.stage == .Idle {
			req, sok := submit_line(s, kind_of(a.in_kind))
			if sok {
				k := tp.key_of_request(&req)
				term.request_destroy(&req)
				if tp.ledger_start(l, k) == .Accepted {
					s.last_key = k
					s.credit = 0
					s.key_applied, s.key_retired = false, false
					s.retries = 0
					s.nchunks, s.nout, s.nerr = 0, 0, 0
					s.out_trunc, s.err_trunc, s.alloc_failed = false, false, false
					s.out_omitted, s.err_omitted = 0, 0
					s.ok = true
				}
			}
		}
	case "reject_start":
		// Runner.start refused: the session still dispatched (phase Running) but the
		// ledger never saw the key; the host keeps a diagnostic completion for it.
		if s.credit == 1 && !is_closed(s) && s.owner == "ordinary" && !s.rej && l.stage == .Idle {
			req, sok := submit_line(s, kind_of(a.in_kind))
			if sok {
				s.rej_c = term.Completion {
					generation = req.generation,
					serial     = req.serial,
					kind       = req.kind,
					diagnostic = tp.DIAG_WORKER,
				}
				term.request_destroy(&req)
				s.rej = true
				s.retries = 0
				s.rejects += 1
				s.credit = 0
				s.ok = true
			}
		}
	case "take":
		_, s.ok = tp.ledger_take(l)
	case "spawn":
		if l.stage == .Working && s.child == 0 && !l.stop && l.key.kind == .Run {
			s.child = 1
			s.ok = true
		}
	case "signal":
		if s.child == 1 {
			s.signals += 1
			s.ok = true
		}
	case "reap":
		if s.child == 1 {
			s.child = 2
			s.ok = true
		}
	case "capture":
		if l.stage == .Working && a.in_n >= 0 && a.in_n < len(CHUNKS) && (a.in_kind == "out" || a.in_kind == "err") &&
		   s.nchunks < MAX_CHUNKS {
			s.chunks[s.nchunks] = {a.in_kind == "err", a.in_n}
			s.nchunks += 1
			s.ok = run_capture(s)
		}
	case "publish":
		if l.stage == .Working && s.child != 1 {
			s.ok = tp.ledger_publish(l)
		}
	case "fail_spawn":
		if l.stage == .Working && s.child == 0 && l.key.kind == .Run && s.failures < 1 {
			if tp.ledger_publish(l) {
				s.failures += 1
				s.ok = true
			}
		}
	case "cancel":
		// session_cancel moves a Running job (or refused start) to Cancelling; the stop
		// is forwarded separately and may be overtaken by publication.
		_, s.ok = term.session_cancel(sess) // the session alone decides (Running only)
	case "stop":
		// The host forwards a stop only after the session decided (cancel or close).
		phase := term.session_phase(sess)
		if phase == .Cancelling || phase == .Closed {
			s.ok = tp.ledger_stop(l, term.Stop{active = true, generation = u64(a.in_gen), serial = u64(a.in_serial)}) == .Recorded
		}
	case "apply":
		// The running session decides identity, including stale generation and wrong kind.
		if held_or_published(l) && !resolved(s) {
			kind, serial := term.session_live(sess)
			phase := term.session_phase(sess)
			ledger_before := l^
			generation := term.session_generation(sess)
			before, snapshot_err := strings.clone(term.session_text(sess), context.allocator)
			if snapshot_err != nil {
				// Without the snapshot nothing can be said about the session: do not ask it.
				fmt.eprintfln("apply: the session text could not be copied: %v", snapshot_err)
				return false
			}
			defer delete(before)
			c := term.Completion{generation = u64(a.in_gen), serial = u64(a.in_serial), kind = kind_of(a.in_kind)}
			s.apply_calls += 1
			st, err := term.session_complete(sess, c)
			if phase == .Closed {
				s.apply_contract = st == .Closed
			} else if phase != .Running {
				s.apply_contract = st == .Wrong_Phase
			} else if c.generation != generation || c.serial != serial {
				s.apply_contract = st == .Stale
			} else if c.kind != kind {
				s.apply_contract = st == .Wrong_Kind
			} else {
				s.apply_contract = st == .Applied
			}
			s.apply_contract = s.apply_contract && err == .None
			if st != .Applied {
				live_kind, live_serial := term.session_live(sess)
				s.apply_contract = s.apply_contract && term.session_phase(sess) == phase && term.session_generation(sess) == generation && live_kind == kind && live_serial == serial && term.session_text(sess) == before && l^ == ledger_before
			} else {
				poll_once(s)
				s.retries = 0
				s.applied += 1
				s.key_applied = true
				s.ok = true
			}
		}
	case "service_fail":
		// host_service keeps a failed result and counts it; the failure itself is an
		// allocation failure, mirrored here. The give-up decision is production's.
		held := a.in_kind == "held" && held_or_published(l) && !resolved(s)
		if (held || (a.in_kind == "rej" && s.rej)) && !is_closed(s) {
			if held {poll_once(s)}
			s.retries += 1
			if tp.held_fails_exhausted(s.retries) {
				s.failed, s.close_intent = true, true // host_fail: flag and close request
			}
			s.ok = true
		}
	case "retire":
		// host_apply_envelope checks the full identity K before session_retire.
		if held_or_published(l) && !resolved(s) && key_is(s, a.in_gen, a.in_serial) && l.key.kind == kind_of(a.in_kind) {
			if st, _ := term.session_retire(sess, u64(a.in_gen), u64(a.in_serial)); st == .Applied {
				poll_once(s)
				s.retries = 0
				s.retired += 1
				s.key_retired = true
				s.ok = true
			}
		}
	case "complete_rej":
		if s.rej {
			if st, _ := term.session_complete(sess, s.rej_c); st == .Applied {
				s.rej = false
				s.retries = 0
				s.ok = true
			}
		}
	case "retire_rej":
		// A cancelled refused start retires from its own rejection (no envelope exists).
		if s.rej {
			if st, _ := term.session_retire(sess, s.rej_c.generation, s.rej_c.serial); st == .Applied {
				s.rej = false
				s.retries = 0
				s.ok = true
			}
		}
	case "release":
		if held_or_published(l) && (resolved(s) || is_closed(s)) {
			poll_once(s)
			if tp.ledger_release(l, l.key) {
				s.key_applied, s.key_retired = false, false
				s.child = 0
				s.retries = 0
				s.ok = true
			}
		}
	case "new_generation":
		// A new generation is a new session whose serial counter restarts.
		if l.stage == .Idle && term.session_generation(sess) == 1 && !is_closed(s) && !s.rej {
			session_close_down(s)
			if session_open(s, 2) {
				s.ok = true
			}
		}
	case "enter":
		if !s.destroyed && s.refs < MAX_REFS {
			s.refs += 1
			s.ok = true
		}
	case "exit":
		if s.refs > 0 {
			s.refs -= 1
			s.ok = true
		}
	case "submit":
		if !is_closed(s) && s.gpu < MAX_GPU {
			s.gpu += 1
			s.ok = true
		}
	case "finish":
		if s.gpu > 0 {
			s.gpu -= 1
			s.ok = true
		}
	case "own":
		if s.owner == "ordinary" && (a.in_kind == "composing" || a.in_kind == "hop") && !is_closed(s) {
			s.owner = a.in_kind
			s.ok = true
		}
	case "disown":
		if s.owner != "ordinary" {
			s.owner = "ordinary"
			s.ok = true
		}
	case "close":
		tp.ledger_shutdown(l) // production: absorbing flag and a stop for a live key
		term.session_close(sess) // production: phase Closed, authority revoked
		s.owner = "ordinary"
		s.withdrawn += s.credit // an unused credit is withdrawn, never lost
		s.credit = 0
		s.ok = true
	case "destroy":
		if is_closed(s) && s.refs == 0 && s.gpu == 0 && l.stage == .Idle && s.child == 0 {
			s.destroyed = true
			s.ok = true
		}
	case:
		return false // an unknown op is a malformed trace
	}
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	c :: q.check_field
	l := &s.l
	sess := &s.sess
	ok = c(diffs, "op", e.action.op, s.action.op) && ok
	ok = c(diffs, "in_gen", e.action.in_gen, s.action.in_gen) && ok
	ok = c(diffs, "in_serial", e.action.in_serial, s.action.in_serial) && ok
	ok = c(diffs, "in_kind", e.action.in_kind, s.action.in_kind) && ok
	ok = c(diffs, "in_n", e.action.in_n, s.action.in_n) && ok
	ok = c(diffs, "ok", e.ok, s.ok || s.action.op == "init") && ok
	ok = c(diffs, "gen", e.gen, int(term.session_generation(sess))) && ok
	ok = c(diffs, "next_serial", e.next_serial, int(term.session_next_serial(sess))) && ok
	ok = c(diffs, "stage", e.stage, stage_num(l.stage)) && ok
	// The model keeps the last key after release; the driver keeps its own copy of the key
	// the PRODUCTION ledger accepted, and while a key is outstanding the ledger's own key
	// must equal it.
	if l.stage != .Idle {
		ok = c(diffs, "ledger_key_matches", true, l.key == s.last_key) && ok
		kind, serial := term.session_live(sess)
		phase := term.session_phase(sess)
		if !s.rej && (phase == .Running || phase == .Cancelling) {
			ok = c(diffs, "session_live_serial", int(s.last_key.serial), int(serial)) && ok
			ok = c(diffs, "session_live_kind", kind_name(s.last_key.kind), kind_name(kind)) && ok
		}
	}
	ok = c(diffs, "key_gen", e.key_gen, int(s.last_key.generation)) && ok
	ok = c(diffs, "key_serial", e.key_serial, int(s.last_key.serial)) && ok
	ok = c(diffs, "key_kind", e.key_kind, kind_name(s.last_key.kind)) && ok
	ok = c(diffs, "stopped", e.stopped, l.stop) && ok
	ok = c(diffs, "cancelling", e.cancelling, term.session_phase(sess) == .Cancelling) && ok
	ok = c(diffs, "rej", e.rej, s.rej) && ok
	ok = c(diffs, "minted", e.minted, s.minted) && ok
	ok = c(diffs, "credit", e.credit, s.credit) && ok
	ok = c(diffs, "withdrawn", e.withdrawn, s.withdrawn) && ok
	ok = c(diffs, "rejects", e.rejects, s.rejects) && ok
	ok = c(diffs, "started", e.started, int(l.started)) && ok
	ok = c(diffs, "released", e.released, int(l.released)) && ok
	ok = c(diffs, "child", e.child, s.child) && ok
	ok = c(diffs, "signals", e.signals, s.signals) && ok
	ok = c(diffs, "applied", e.applied, s.applied) && ok
	ok = c(diffs, "key_applied", e.key_applied, s.key_applied) && ok
	ok = c(diffs, "retired", e.retired, s.retired) && ok
	ok = c(diffs, "key_retired", e.key_retired, s.key_retired) && ok
	ok = c(diffs, "retries", e.retries, s.retries) && ok
	ok = c(diffs, "held", e.held, l.stage == .Held) && ok
	ok = c(diffs, "polls", e.polls, s.polls) && ok
	ok = c(diffs, "failed", e.failed, s.failed) && ok
	ok = c(diffs, "close_intent", e.close_intent, s.close_intent) && ok
	ok = q.check_list(diffs, "out", e.out, s.out[:s.nout]) && ok
	ok = q.check_list(diffs, "err", e.err, s.err[:s.nerr]) && ok
	ok = c(diffs, "out_trunc", e.out_trunc, s.out_trunc) && ok
	ok = c(diffs, "err_trunc", e.err_trunc, s.err_trunc) && ok
	ok = c(diffs, "out_omitted", e.out_omitted, s.out_omitted) && ok
	ok = c(diffs, "err_omitted", e.err_omitted, s.err_omitted) && ok
	ok = c(diffs, "alloc_failed", false, s.alloc_failed) && ok
	ok = c(diffs, "refs", e.refs, s.refs) && ok
	ok = c(diffs, "gpu", e.gpu, s.gpu) && ok
	ok = c(diffs, "closed", e.closed, is_closed(s)) && ok
	ok = c(diffs, "destroyed", e.destroyed, s.destroyed) && ok
	ok = c(diffs, "owner", e.owner, s.owner) && ok
	ok = c(diffs, "failures", e.failures, s.failures) && ok
	// Production conservation and authority must hold at every step regardless of the
	// expected row: every minted credit is spent, refused, withdrawn or unused.
	ok = c(diffs, "apply_calls", s.expected_apply_calls, s.apply_calls) && ok
	ok = c(diffs, "poll_calls", s.expected_poll_calls, s.poll_calls) && ok
	ok = c(diffs, "apply_contract", true, s.apply_contract) && ok
	ok = c(diffs, "ledger_balanced", true, tp.ledger_balanced(l)) && ok
	ok = c(diffs, "authority", s.minted, int(l.started) + s.rejects + s.credit + s.withdrawn) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	session_close_down(s)
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "native",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	os.exit(q.run_cli(driver))
}
