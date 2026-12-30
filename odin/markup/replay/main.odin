#+build darwin
package main

// Replay of odin/markup/markup.qnt ITF traces against the production parser.
//
// The only inputs to the implementation are the decoded action fields (op and a1). The source
// is rebuilt solely from those operations: init and reset empty it, append adds the fixed
// literal of token a1. After the initial state and every step the whole source is parsed through
// the public package with Limits{depth = 2}, and the observables are compared with the model:
// the error, the line and byte counters, every block's kind, line and byte start (paragraphs
// included: their anchor starts at the first contributing byte of the line), every request's syntax, placement,
// line, anchor start and body span, and the ordered image targets. Nothing from the expected
// state is ever copied into the implementation. A failed parse must leave no output at all.
//
// Strict decoding: every record must have exactly the declared fields; unknown, missing,
// ill-typed and out-of-domain values fail decoding; an unknown operation or token is rejected.
// The quint-odin driver runs under a tracking allocator, so a leak fails the replay. A mismatch
// prints "<path> step <n> action <name> kind <KIND>" first (the raven quint shrink format).
//
// A coverage line is printed on success and enforced by check.py.

import "core:fmt"
import "core:mem"
import "core:os"
import markup ".."
import q "../../../vendor/raven/quint-odin"

DEPTH :: 2

TOKENS := [13]string {
	"\n", "p\n", "![](a)\n", "![](b)\n", "\\![](c)\n", "`![](c)`\n", "$`x`\n", "```text\n", "```typ\n", "::: typ\n",
	"::: note\n", "```\n", ":::\n",
}

Action :: struct {
	op: string,
	a1: int,
}

Blk :: struct {
	k, lo, ln: int,
}

Req :: struct {
	syn, pl, ln, alo, blo, bhi: int,
}

Expected :: struct {
	op, err:  string,
	n, off:   int,
	mode:     int,
	failed:   bool,
	vis:      []Blk,
	reqs:     []Req,
	tg:       []int,
}

VARS := []string{"m", "op", "a1", "err"}
M_FIELDS := []string {
	"n", "off", "mode", "dep", "ty", "olo", "oln", "obody", "prev", "failed", "orph", "blocks", "reqs", "tg", "vis",
}

bad :: proc(what: string) -> q.Decode_Error {
	return q.Decode_Fault{.Type_Mismatch, what, 0}
}

int_of :: proc(row: q.Record, name: string) -> (int, q.Decode_Error) {
	return q.expect_int(q.field_value(row, name), int)
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.a1 = int_of(row, "a1") or_return
	switch r.op {
	case "init", "reset", "assert":
		if r.a1 != 0 {
			return r, bad("a1 must be 0 for this operation")
		}
	case "append":
		if r.a1 < 0 || r.a1 >= len(TOKENS) {
			return r, bad("token out of domain")
		}
	case:
		return r, bad("unknown operation")
	}
	return r, nil
}

decode_blocks :: proc(v: q.Value, a: mem.Allocator) -> (out: []Blk, err: q.Decode_Error) {
	l := q.expect_list(v) or_return
	out = q.alloc_slice(Blk, len(l), a) or_return
	for item, i in l {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, {"k", "lo", "ln"}) or_return
		out[i].k = int_of(rec, "k") or_return
		out[i].lo = int_of(rec, "lo") or_return
		out[i].ln = int_of(rec, "ln") or_return
		if out[i].k < 0 || out[i].k > 7 {
			return nil, bad("block kind out of domain")
		}
	}
	return out, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.err = q.expect_string(q.field_value(row, "err")) or_return
	if r.err != "none" && r.err != "depth" {
		return r, bad("unknown error name")
	}
	m := q.expect_record(q.field_value(row, "m")) or_return
	q.require_exact_fields(m, M_FIELDS) or_return
	r.n = int_of(m, "n") or_return
	r.off = int_of(m, "off") or_return
	r.mode = int_of(m, "mode") or_return
	r.failed = q.expect_bool(q.field_value(m, "failed")) or_return
	if r.n < 0 || r.off < 0 || r.mode < 0 || r.mode > 3 {
		return r, bad("counter out of domain")
	}
	r.vis = decode_blocks(q.field_value(m, "vis"), a) or_return
	reqs := q.expect_list(q.field_value(m, "reqs")) or_return
	r.reqs = q.alloc_slice(Req, len(reqs), a) or_return
	for item, i in reqs {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, {"syn", "pl", "ln", "alo", "blo", "bhi"}) or_return
		r.reqs[i].syn = int_of(rec, "syn") or_return
		r.reqs[i].pl = int_of(rec, "pl") or_return
		r.reqs[i].ln = int_of(rec, "ln") or_return
		r.reqs[i].alo = int_of(rec, "alo") or_return
		r.reqs[i].blo = int_of(rec, "blo") or_return
		r.reqs[i].bhi = int_of(rec, "bhi") or_return
	}
	tg := q.expect_list(q.field_value(m, "tg")) or_return
	r.tg = q.alloc_slice(int, len(tg), a) or_return
	for item, i in tg {
		r.tg[i] = q.expect_int(item, int) or_return
		if r.tg[i] != 0 && r.tg[i] != 1 {
			return r, bad("target out of domain")
		}
	}
	return r, nil
}

// ---------------------------------------------------------------------------
// Coverage

Coverage :: struct {
	states, inits, appends, asserts, resets:      int,
	exposed, suppressed, typed_close, untyped_close: int,
	inline_math, depth_errors, failed_states:      int,
	modes:                                         [4]int,
}

cov: Coverage

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	src:         [dynamic]u8,
	doc:         markup.Document,
	err:         markup.Error,
	prev_tg:     int,
	prev_typed:  int,
	prev_untyped_codes: int,
	last_tok:    int, // the token of the last append, else -1
}

forget :: proc(s: ^State) {
	s.prev_tg, s.prev_typed, s.prev_untyped_codes = 0, 0, 0
}

reparse :: proc(s: ^State) {
	markup.destroy(&s.doc)
	limits := markup.DEFAULT_LIMITS
	limits.depth = DEPTH
	doc, err := markup.parse(string(s.src[:]), context.allocator, .Djot, limits)
	s.doc = doc
	s.err = err
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	clear(&s.src)
	forget(s)
	s.last_tok = -1
	reparse(s)
	cov.inits += 1
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	s.last_tok = -1
	switch a.op {
	case "reset":
		clear(&s.src)
		forget(s)
		cov.resets += 1
	case "append":
		if a.a1 < 0 || a.a1 >= len(TOKENS) {
			return false
		}
		append(&s.src, TOKENS[a.a1])
		s.last_tok = a.a1
		cov.appends += 1
	case "assert":
		cov.asserts += 1
		return true
	case:
		return false
	}
	reparse(s)
	return true
}

// ---------------------------------------------------------------------------
// Comparison

target_id :: proc(t: string) -> int {
	switch t {
	case "a":
		return 0
	case "b":
		return 1
	}
	return -1
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	cov.states += 1
	cov.modes[e.mode] += 1
	got_err := "none"
	switch s.err {
	case .None:
	case .Depth_Limit:
		got_err = "depth"
	case .Invalid_Limits, .Source_Limit, .Invalid_UTF8, .Output_Limit, .Out_Of_Memory, .Bad_Index:
		got_err = fmt.tprintf("%v", s.err)
	}
	ok = q.check_field(diffs, "err", e.err, got_err) && ok
	ok = q.check_field(diffs, "failed", e.failed, s.err != .None) && ok
	ok = q.check_field(diffs, "bytes", e.off, len(s.src)) && ok
	ok = q.check_field(diffs, "lines", e.n, markup.lf_count(string(s.src[:]))) && ok
	if s.err != .None {
		cov.failed_states += 1
		if s.err == .Depth_Limit {
			cov.depth_errors += 1
		}
		ok = q.check_field(diffs, "blocks/len", 0, len(markup.blocks(&s.doc))) && ok
		ok = q.check_field(diffs, "requests/len", 0, len(markup.requests(&s.doc))) && ok
		ok = q.check_field(diffs, "targets/len", 0, len(markup.image_targets(&s.doc))) && ok
		ok = q.check_field(diffs, "vis/len", 0, len(e.vis)) && ok
		forget(s)
		return ok
	}

	bs := markup.blocks(&s.doc)
	if !q.check_field(diffs, "blocks/len", len(e.vis), len(bs)) {
		ok = false
	} else {
		for b, i in bs {
			ok = q.check_field(diffs, fmt.tprintf("blocks[%d]/kind", i), e.vis[i].k, int(b.kind)) && ok
			ok = q.check_field(diffs, fmt.tprintf("blocks[%d]/line", i), e.vis[i].ln, b.at.line) && ok
			ok = q.check_field(diffs, fmt.tprintf("blocks[%d]/lo", i), e.vis[i].lo, b.at.bytes.lo) && ok
		}
	}

	rs := markup.requests(&s.doc)
	typed, inline_math := 0, 0
	if !q.check_field(diffs, "requests/len", len(e.reqs), len(rs)) {
		ok = false
	} else {
		for r, i in rs {
			x := e.reqs[i]
			ok = q.check_field(diffs, fmt.tprintf("requests[%d]/syntax", i), x.syn, int(r.syntax)) && ok
			ok = q.check_field(diffs, fmt.tprintf("requests[%d]/placement", i), x.pl, int(r.placement)) && ok
			ok = q.check_field(diffs, fmt.tprintf("requests[%d]/line", i), x.ln, r.at.line) && ok
			ok = q.check_field(diffs, fmt.tprintf("requests[%d]/at", i), x.alo, r.at.bytes.lo) && ok
			ok = q.check_field(diffs, fmt.tprintf("requests[%d]/body.lo", i), x.blo, r.body.lo) && ok
			ok = q.check_field(diffs, fmt.tprintf("requests[%d]/body.hi", i), x.bhi, r.body.hi) && ok
			if x.syn == 1 {
				typed += 1
			} else if x.syn == 4 {
				inline_math += 1
			}
		}
	}

	ts := markup.image_targets(&s.doc)
	if !q.check_field(diffs, "targets/len", len(e.tg), len(ts)) {
		ok = false
	} else {
		for t, i in ts {
			ok = q.check_field(diffs, fmt.tprintf("targets[%d]", i), e.tg[i], target_id(t)) && ok
		}
	}

	// Independent consistency: each image block carries exactly one target, in order.
	image_blocks := 0
	for b in bs {
		if b.kind == .Image {
			if image_blocks < len(ts) {
				ok = q.check_field(diffs, "image block target", ts[image_blocks], b.target) && ok
			}
			image_blocks += 1
		}
	}
	ok = q.check_field(diffs, "image blocks == targets", len(ts), image_blocks) && ok

	// Coverage, derived from the observed production state.
	if len(ts) > s.prev_tg {
		cov.exposed += 1
	} else if s.last_tok >= 2 && s.last_tok <= 5 {
		cov.suppressed += 1 // an image-shaped line that added no target
	}
	s.prev_tg = len(ts)
	if typed > s.prev_typed {
		cov.typed_close += 1
	}
	s.prev_typed = typed
	codes := 0
	for b in bs {
		if b.kind == .Code {
			codes += 1
		}
	}
	if e.mode == 0 && codes > s.prev_untyped_codes {
		cov.untyped_close += 1
	}
	s.prev_untyped_codes = codes if e.mode == 0 else s.prev_untyped_codes
	if inline_math > 0 {
		cov.inline_math += 1
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	markup.destroy(&s.doc)
	delete(s.src)
	s^ = {}
}

// All runner work and deferred cleanup happen inside this returning procedure,
// under the tracking allocator installed by main.
run_replay :: proc() -> int {
	driver := q.Driver(State, Expected, Action) {
		name            = "markup",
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
			"coverage: states=%d inits=%d appends=%d asserts=%d resets=%d exposed=%d suppressed=%d " +
			"typed_close=%d untyped_close=%d inline_math=%d depth_errors=%d failed_states=%d " +
			"mode0=%d mode1=%d mode2=%d mode3=%d",
			cov.states, cov.inits, cov.appends, cov.asserts, cov.resets, cov.exposed, cov.suppressed, cov.typed_close,
			cov.untyped_close, cov.inline_math, cov.depth_errors, cov.failed_states, cov.modes[0], cov.modes[1],
			cov.modes[2], cov.modes[3],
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
