package main

// Replay of native_notes/native.qnt ITF traces.
//
// Production decisions. The job slot (stage, key, stop, started, released, shutdown)
// is the PRODUCTION `terminal_process.Ledger`, driven through ledger_start, ledger_take,
// ledger_stop, ledger_publish, ledger_poll, ledger_release and ledger_shutdown. The
// observed stage, key, stop flag and counters come from that ledger, never from the
// expected rows. The model's generation, delivery credits, child, capture, callback,
// frame, owner and application/retirement bookkeeping have no portable production
// object (they live in the Darwin host, adapter and view, which need AppKit or a real
// process). They are mirrored here by independently written driver counters whose
// guards are derived only from the action inputs and from the production ledger; this
// is declared in native_notes/review.md and covered by the Odin host tests.
//
// No process is started, no window is created, nothing touches a shell.

import tp "../../process"
import term "../.."
import "core:mem"
import "core:os"
import q "../../../../vendor/raven/quint-odin"

CAP :: 4
MAX_GPU :: 2
MAX_REFS :: 2
MAX_MINT :: 2

VARS := []string {
	"op", "ok", "in_gen", "in_serial", "in_kind", "in_n", "gen", "next_serial", "stage",
	"key_gen", "key_serial", "key_kind", "stopped", "minted", "credit", "started",
	"released", "child", "signals", "applied", "key_applied", "retired", "key_retired",
	"captured", "dropped", "refs", "gpu", "closed", "destroyed", "owner", "failures",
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
	minted:      int,
	credit:      int,
	started:     int,
	released:    int,
	child:       int,
	signals:     int,
	applied:     int,
	key_applied: bool,
	retired:     int,
	key_retired: bool,
	captured:    int,
	dropped:     int,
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
	r.minted = i(row, "minted") or_return
	r.credit = i(row, "credit") or_return
	r.started = i(row, "started") or_return
	r.released = i(row, "released") or_return
	r.child = i(row, "child") or_return
	r.signals = i(row, "signals") or_return
	r.applied = i(row, "applied") or_return
	r.key_applied = q.expect_bool(f(row, "key_applied")) or_return
	r.retired = i(row, "retired") or_return
	r.key_retired = q.expect_bool(f(row, "key_retired")) or_return
	r.captured = i(row, "captured") or_return
	r.dropped = i(row, "dropped") or_return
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
	ready:       bool,
	last_key:    tp.Key, // the last key the production ledger accepted
	action:      Action, // recorded from the decoded action
	ok:          bool,
	// driver mirrors (see header)
	gen:         int,
	next_serial: int,
	minted:      int,
	credit:      int,
	child:       int,
	signals:     int,
	applied:     int,
	key_applied: bool,
	retired:     int,
	key_retired: bool,
	captured:    int,
	dropped:     int,
	refs:        int,
	gpu:         int,
	closed:      bool,
	destroyed:   bool,
	owner:       string,
	failures:    int,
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

apply_init :: proc(s: ^State, a: Action) -> bool {
	s^ = {}
	s.ready = true
	s.action = a
	s.ok = true
	s.gen, s.next_serial, s.owner = 1, 1, "ordinary"
	return a.op == "init"
}

key_is :: proc(s: ^State, g, sr: int) -> bool {
	return s.l.key.generation == u64(g) && s.l.key.serial == u64(sr)
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	s.action = a
	s.ok = false
	l := &s.l
	switch a.op {
	case "mint":
		if s.credit == 0 && !s.closed && s.minted < MAX_MINT {
			s.minted += 1
			s.credit = 1
			s.ok = true
		}
	case "start":
		if s.credit == 1 && !s.closed && s.owner == "ordinary" {
			k := tp.Key{u64(s.gen), u64(s.next_serial), kind_of(a.in_kind)}
			if tp.ledger_start(l, k) == .Accepted {
				s.last_key = k
				s.credit = 0
				s.next_serial += 1
				s.key_applied, s.key_retired = false, false
				s.captured, s.dropped = 0, 0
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
			s.child = 0
			s.ok = true
		}
	case "capture":
		if l.stage == .Working && a.in_n >= 0 && a.in_n <= 3 {
			room := CAP - s.captured
			take := min(a.in_n, room)
			s.captured += take
			s.dropped += a.in_n - take
			s.ok = true
		}
	case "publish":
		if l.stage == .Working && s.child == 0 {
			s.ok = tp.ledger_publish(l)
		}
	case "fail_spawn":
		if l.stage == .Working && s.child == 0 && l.key.kind == .Run && s.failures < 1 {
			if tp.ledger_publish(l) {
				s.failures += 1
				s.ok = true
			}
		}
	case "stop":
		s.ok = tp.ledger_stop(l, term.Stop{active = true, generation = u64(a.in_gen), serial = u64(a.in_serial)}) == .Recorded
	case "apply":
		// The host applies a result only for the exact key of a published, unstopped
		// envelope while open (host_apply_envelope). Polling moves Published to Held.
		if (l.stage == .Published || l.stage == .Held) && !l.stop && !s.key_applied && !s.closed &&
		   key_is(s, a.in_gen, a.in_serial) && l.key.kind == kind_of(a.in_kind) {
			if l.stage == .Published {
				tp.ledger_poll(l)
			}
			s.applied += 1
			s.key_applied = true
			s.ok = true
		}
	case "retire":
		if s.key_applied && !s.key_retired && key_is(s, a.in_gen, a.in_serial) && l.key.kind == kind_of(a.in_kind) {
			s.retired += 1
			s.key_retired = true
			s.ok = true
		}
	case "release":
		if l.stage == .Published {
			tp.ledger_poll(l)
		}
		if l.stage == .Held {
			s.ok = tp.ledger_release(l, l.key)
		}
	case "new_generation":
		if l.stage == .Idle && s.gen == 1 && !s.closed {
			s.gen, s.next_serial = 2, 1
			s.ok = true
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
		if !s.closed && s.gpu < MAX_GPU {
			s.gpu += 1
			s.ok = true
		}
	case "finish":
		if s.gpu > 0 {
			s.gpu -= 1
			s.ok = true
		}
	case "own":
		if s.owner == "ordinary" && (a.in_kind == "composing" || a.in_kind == "hop") && !s.closed {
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
		s.closed = true
		s.owner = "ordinary"
		s.credit = 0
		s.ok = true
	case "destroy":
		if s.closed && s.refs == 0 && s.gpu == 0 && l.stage == .Idle && s.child == 0 {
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
	ok = c(diffs, "op", e.action.op, s.action.op) && ok
	ok = c(diffs, "in_gen", e.action.in_gen, s.action.in_gen) && ok
	ok = c(diffs, "in_serial", e.action.in_serial, s.action.in_serial) && ok
	ok = c(diffs, "in_kind", e.action.in_kind, s.action.in_kind) && ok
	ok = c(diffs, "in_n", e.action.in_n, s.action.in_n) && ok
	ok = c(diffs, "ok", e.ok, s.ok || s.action.op == "init") && ok
	ok = c(diffs, "gen", e.gen, s.gen) && ok
	ok = c(diffs, "next_serial", e.next_serial, s.next_serial) && ok
	ok = c(diffs, "stage", e.stage, stage_num(l.stage)) && ok
	// The model keeps the last key after release; the driver keeps its own copy of the key
	// the PRODUCTION ledger accepted, and while a key is outstanding the ledger's own key
	// must equal it.
	if l.stage != .Idle {
		ok = c(diffs, "ledger_key_matches", true, l.key == s.last_key) && ok
	}
	ok = c(diffs, "key_gen", e.key_gen, int(s.last_key.generation)) && ok
	ok = c(diffs, "key_serial", e.key_serial, int(s.last_key.serial)) && ok
	ok = c(diffs, "key_kind", e.key_kind, kind_name(s.last_key.kind)) && ok
	ok = c(diffs, "stopped", e.stopped, l.stop) && ok
	ok = c(diffs, "minted", e.minted, s.minted) && ok
	ok = c(diffs, "credit", e.credit, s.credit) && ok
	ok = c(diffs, "started", e.started, int(l.started)) && ok
	ok = c(diffs, "released", e.released, int(l.released)) && ok
	ok = c(diffs, "child", e.child, s.child) && ok
	ok = c(diffs, "signals", e.signals, s.signals) && ok
	ok = c(diffs, "applied", e.applied, s.applied) && ok
	ok = c(diffs, "key_applied", e.key_applied, s.key_applied) && ok
	ok = c(diffs, "retired", e.retired, s.retired) && ok
	ok = c(diffs, "key_retired", e.key_retired, s.key_retired) && ok
	ok = c(diffs, "captured", e.captured, s.captured) && ok
	ok = c(diffs, "dropped", e.dropped, s.dropped) && ok
	ok = c(diffs, "refs", e.refs, s.refs) && ok
	ok = c(diffs, "gpu", e.gpu, s.gpu) && ok
	ok = c(diffs, "closed", e.closed, s.closed) && ok
	ok = c(diffs, "destroyed", e.destroyed, s.destroyed) && ok
	ok = c(diffs, "owner", e.owner, s.owner) && ok
	ok = c(diffs, "failures", e.failures, s.failures) && ok
	// Production conservation must hold at every step regardless of the expected row.
	ok = c(diffs, "ledger_balanced", true, tp.ledger_balanced(l)) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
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
