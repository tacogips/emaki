package main

// Replay of odin/typeset/typeset.qnt ITF traces against the production publication machine
// typeset.flight_step, through the public package only.
//
// The only inputs to the implementation are the decoded action fields (op, ok, kind, w, h, n).
// The model's expected state is only ever compared with what the implementation reports and is
// never copied into it. After the initial state and every step the phase, verdict, ownership,
// scratch, refusal and publication flags, the launch, reap and attempt counters and the three
// running totals are compared.
//
// Strict decoding: every record must have exactly the declared fields. Unknown, missing and
// ill-typed values fail decoding. An operation that carries an input it does not use is rejected,
// as is an operation that the production machine does not enable. The quint-odin driver runs under
// a tracking allocator, so a leak fails the replay. A mismatch prints
// "<path> step <n> action <name> kind <KIND>" first (the raven quint shrink format).
//
// A coverage line is printed on success and enforced by check.py.

import "core:fmt"
import "core:mem"
import "core:os"
import typeset ".."
import q "../../../vendor/raven/quint-odin"

Action :: struct {
	op:   string,
	ok:   bool,
	kind: int,
	w, h: u64,
	n:    u64,
}

Expected :: struct {
	phase, verdict:                int,
	owned, scratch, bad, published: bool,
	launches, reaps, lost, attempts: int,
	pages, pixels, bytes, total:           u64,
}

VARS := []string{"f", "op", "aok", "akind", "aw", "ah", "an"}
F_FIELDS := []string {
	"phase", "verdict", "owned", "scratch", "bad", "published", "launches", "reaps", "lost", "attempts", "pages", "pixels", "bytes", "total",
}

bad_value :: proc(what: string) -> q.Decode_Error {
	return q.Decode_Fault{.Type_Mismatch, what, 0}
}

int_of :: proc(row: q.Record, name: string) -> (int, q.Decode_Error) {
	return q.expect_int(q.field_value(row, name), int)
}

u64_of :: proc(row: q.Record, name: string) -> (u64, q.Decode_Error) {
	return q.expect_int(q.field_value(row, name), u64)
}

bool_of :: proc(row: q.Record, name: string) -> (bool, q.Decode_Error) {
	return q.expect_bool(q.field_value(row, name))
}

op_of :: proc(name: string) -> (typeset.Op, bool) {
	switch name {
	case "prepare":
		return .Prepare, true
	case "launch":
		return .Launch, true
	case "exit":
		return .Exit, true
	case "abort":
		return .Abort, true
	case "reap":
		return .Reap, true
	case "page":
		return .Page, true
	case "validate":
		return .Validate, true
	case "cleanup":
		return .Cleanup, true
	case "publish":
		return .Publish, true
	case "retry":
		return .Retry, true
	}
	return {}, false
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.ok = bool_of(row, "aok") or_return
	r.kind = int_of(row, "akind") or_return
	r.w = u64_of(row, "aw") or_return
	r.h = u64_of(row, "ah") or_return
	r.n = u64_of(row, "an") or_return
	if r.op == "init" {
		if !r.ok || r.kind != 0 || r.w != 0 || r.h != 0 || r.n != 0 {
			return r, bad_value("init carries no inputs")
		}
		return r, nil
	}
	op, known := op_of(r.op)
	if !known {
		return r, bad_value("unknown operation")
	}
	uses_ok := op == .Prepare || op == .Launch || op == .Exit || op == .Page || op == .Validate || op == .Cleanup
	uses_kind := op == .Exit || op == .Abort || op == .Reap || op == .Page
	if !uses_ok && !r.ok {
		return r, bad_value("ok is unused and must be true")
	}
	if !uses_kind && r.kind != 0 {
		return r, bad_value("kind is unused and must be 0")
	}
	if r.kind < 0 || r.kind > 2 || (op != .Abort && r.kind > 1) {
		return r, bad_value("kind out of domain")
	}
	if op != .Page && (r.w != 0 || r.h != 0 || (op != .Validate && r.n != 0)) {
		return r, bad_value("page inputs are unused and must be 0")
	}
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	f := q.expect_record(q.field_value(row, "f")) or_return
	q.require_exact_fields(f, F_FIELDS) or_return
	r.phase = int_of(f, "phase") or_return
	r.verdict = int_of(f, "verdict") or_return
	r.owned = bool_of(f, "owned") or_return
	r.scratch = bool_of(f, "scratch") or_return
	r.bad = bool_of(f, "bad") or_return
	r.published = bool_of(f, "published") or_return
	r.launches = int_of(f, "launches") or_return
	r.reaps = int_of(f, "reaps") or_return
	r.lost = int_of(f, "lost") or_return
	r.attempts = int_of(f, "attempts") or_return
	r.pages = u64_of(f, "pages") or_return
	r.total = u64_of(f, "total") or_return
	r.pixels = u64_of(f, "pixels") or_return
	r.bytes = u64_of(f, "bytes") or_return
	if r.phase < 0 || r.phase > 8 || r.verdict < 0 || r.verdict > 5 {
		return r, bad_value("phase or verdict out of domain")
	}
	return r, nil
}

// ---------------------------------------------------------------------------
// Coverage

Coverage :: struct {
	states, inits, steps:            int,
	ops:                             [10]int,
	phases:                          [9]int,
	verdicts:                        [6]int,
	refused_pages, admitted_pages:   int,
	failed_steps_ok:                 int,
	max_pages, retries:              int,
}

cov: Coverage

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	f:       typeset.Flight,
	started: bool,
	last_op: typeset.Op,
	was_bad: bool,
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	s^ = {}
	s.started = true
	cov.inits += 1
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	op, known := op_of(a.op)
	if !known || !s.started {
		return false
	}
	action := typeset.Action {
		op   = op,
		ok   = a.ok,
		kind = u8(a.kind),
		w    = a.w,
		h    = a.h,
		n    = a.n,
	}
	next, enabled := typeset.flight_step(s.f, action)
	if !enabled {
		return false
	}
	s.was_bad = s.f.bad
	s.last_op = op
	s.f = next
	cov.steps += 1
	cov.ops[int(op)] += 1
	return true
}

// ---------------------------------------------------------------------------
// Comparison

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	cov.states += 1
	cov.phases[e.phase] += 1
	cov.verdicts[e.verdict] += 1
	f := s.f
	ok := q.check_field(diffs, "phase", e.phase, int(f.phase))
	ok = q.check_field(diffs, "verdict", e.verdict, int(f.verdict)) && ok
	ok = q.check_field(diffs, "owned", e.owned, f.owned) && ok
	ok = q.check_field(diffs, "scratch", e.scratch, f.scratch) && ok
	ok = q.check_field(diffs, "bad", e.bad, f.bad) && ok
	ok = q.check_field(diffs, "published", e.published, f.published) && ok
	ok = q.check_field(diffs, "launches", e.launches, f.launches) && ok
	ok = q.check_field(diffs, "reaps", e.reaps, f.reaps) && ok
	ok = q.check_field(diffs, "lost", e.lost, f.lost) && ok
	ok = q.check_field(diffs, "attempts", e.attempts, f.attempts) && ok
	ok = q.check_field(diffs, "total", e.total, f.total) && ok
	ok = q.check_field(diffs, "pages", e.pages, f.totals.pages) && ok
	ok = q.check_field(diffs, "pixels", e.pixels, f.totals.pixels) && ok
	ok = q.check_field(diffs, "bytes", e.bytes, f.totals.bytes) && ok
	if s.last_op == .Page && cov.steps > 0 {
		if f.bad && !s.was_bad {
			cov.refused_pages += 1
		} else if !f.bad {
			cov.admitted_pages += 1
		}
	}
	if s.last_op == .Retry {
		cov.retries += 1
	}
	if int(f.totals.pages) > cov.max_pages {
		cov.max_pages = int(f.totals.pages)
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	s^ = {}
}

// All runner work happens inside this returning procedure, under the tracking allocator
// installed by main.
run_replay :: proc() -> int {
	driver := q.Driver(State, Expected, Action) {
		name            = "typeset",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	code := q.run_cli(driver)
	if code == 0 {
		fmt.printfln(
			"typeset_replay: states=%d inits=%d steps=%d published=%d cancelled=%d worker_failed=%d invalid=%d " +
			"temporary=%d retries=%d refused_pages=%d admitted_pages=%d max_pages=%d " +
			"prepare=%d launch=%d exit=%d abort=%d reap=%d page=%d validate=%d cleanup=%d publish=%d retry=%d",
			cov.states, cov.inits, cov.steps, cov.ops[int(typeset.Op.Publish)], cov.verdicts[5], cov.verdicts[2],
			cov.verdicts[4], cov.verdicts[3], cov.retries, cov.refused_pages, cov.admitted_pages, cov.max_pages,
			cov.ops[0], cov.ops[1], cov.ops[2], cov.ops[3], cov.ops[4], cov.ops[5], cov.ops[6], cov.ops[7], cov.ops[8],
			cov.ops[9],
		)
	}
	return code
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	outer := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	code := run_replay()
	context.allocator = outer
	leaks := len(track.allocation_map)
	bads := len(track.bad_free_array)
	fmt.printfln("replay: tracker leaks=%d bad_frees=%d", leaks, bads)
	mem.tracking_allocator_destroy(&track)
	if leaks != 0 || bads != 0 {
		code = 1
	}
	os.exit(code)
}
