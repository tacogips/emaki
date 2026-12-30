package main

// Independent real-session replay of odin/hop/session.qnt ITF traces.
//
// Every trace gets a fresh hop.Session and document built only from decoded
// action inputs (op, ikind, idoc, isc). Nothing from the expected state
// initializes or repairs the session. The typed dispatch calls the production
// operations (session_start, session_feed, session_cancel) and mirrors the host
// contract of controller.odin: a Jump collapses the host selection, a bump stands
// in for any document mutation by changing the generation the host supplies. After
// init and every action the post-state is observed from the session and compared
// with phase, kind, doc, generation, query, ranked targets, live targets, untyped
// suffix digits, label depth, consumed depth, the result, the selection and the
// revision.
//
// Scalar ids: 0 'a', 1 'b', 2 'c', 3 'x', 4 ' ', 5 'z', 6 a surrogate (invalid).
// Key alphabet "abc", also used by start_rust_abc under the Rust policy. Documents:
// see session.qnt (ids 0..4).
//
// Memory: values decoded for a step live in the driver's per-step arena. The
// session and document use context.allocator, wrapped by run_cli in a tracking
// allocator; cleanup releases everything.

import "core:mem"
import "core:os"
import "../../document"
import q "../../../vendor/raven/quint-odin"
import hop "../session"

// Document 5 is 28 words "x x ... x " for the Rust policy and its 27 targets.
DOCS := [6]string{
	"a b c d e f",
	"ab\ncd\nef",
	"xy ab",
	"a a a a a a a a a a a a",
	"a b c d e",
	"x x x x x x x " + "x x x x x x x " + "x x x x x x x " + "x x x x x x x ", // 4 * 7 words
}
// Under the Rust policy keys are ids 100 + the index in hop.DEFAULT_KEYS and the session
// kind is reported as 3 (Word) or 4 (Line). Bounded sessions keep the alphabet KEYS.
RUST_KEY_BASE :: 100
KEYS :: "abc"
SCALARS := [7]rune{'a', 'b', 'c', 'x', ' ', 'z', 0xD800}
MAX_REV :: 3

VARS := []string{"op", "ikind", "idoc", "isc", "s", "rev", "fresh"}
S_FIELDS := []string{"phase", "kind", "doc", "gen", "q", "typed", "tl", "sel", "res", "dp", "us", "lv", "sf"}
RES_FIELDS := []string{"k", "b", "why"}

Action :: struct {
	op:    string,
	ikind: int,
	idoc:  int,
	isc:   int,
}

// Observable session state. `sf` is flattened: each live label's suffix digits
// followed by -1.
Obs :: struct {
	phase:   int,
	kind:    int,
	doc:     int,
	gen:     int,
	q:       int,
	tl:      []int,
	sel:     int,
	res_k:   int,
	res_b:   int,
	res_why: int,
	dp:      int,
	us:      int,
	lv:      []int,
	sf:      []int,
}

Expected :: struct {
	action: Action,
	rev:    int,
	fresh:  bool,
	st:     Obs,
}

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

// A list of int lists, flattened with -1 terminators.
decode_nested :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	outer := q.expect_list(v) or_return
	flat := make([dynamic]int, 0, 8, a)
	for item in outer {
		inner := q.expect_list(item) or_return
		for x in inner {
			append(&flat, q.expect_int(x, int) or_return)
		}
		append(&flat, -1)
	}
	return flat[:], nil
}

decode_state :: proc(v: q.Value, a: mem.Allocator) -> (s: Obs, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	s.phase = q.expect_int(q.field_value(rec, "phase"), int) or_return
	s.kind = q.expect_int(q.field_value(rec, "kind"), int) or_return
	s.doc = q.expect_int(q.field_value(rec, "doc"), int) or_return
	s.gen = q.expect_int(q.field_value(rec, "gen"), int) or_return
	s.q = q.expect_int(q.field_value(rec, "q"), int) or_return
	_ = decode_int_list(q.field_value(rec, "typed"), a) or_return // validated, not compared
	s.tl = decode_int_list(q.field_value(rec, "tl"), a) or_return
	s.sel = q.expect_int(q.field_value(rec, "sel"), int) or_return
	res := q.expect_record(q.field_value(rec, "res")) or_return
	q.require_exact_fields(res, RES_FIELDS) or_return
	s.res_k = q.expect_int(q.field_value(res, "k"), int) or_return
	s.res_b = q.expect_int(q.field_value(res, "b"), int) or_return
	s.res_why = q.expect_int(q.field_value(res, "why"), int) or_return
	s.dp = q.expect_int(q.field_value(rec, "dp"), int) or_return
	s.us = q.expect_int(q.field_value(rec, "us"), int) or_return
	s.lv = decode_int_list(q.field_value(rec, "lv"), a) or_return
	s.sf = decode_nested(q.field_value(rec, "sf"), a) or_return
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.ikind = q.expect_int(q.field_value(row, "ikind"), int) or_return
	r.idoc = q.expect_int(q.field_value(row, "idoc"), int) or_return
	r.isc = q.expect_int(q.field_value(row, "isc"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.rev = q.expect_int(q.field_value(row, "rev"), int) or_return
	r.fresh = q.expect_bool(q.field_value(row, "fresh")) or_return
	r.st = decode_state(q.field_value(row, "s"), a) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	ses:     hop.Session,
	doc:     document.Document,
	ses_up:  bool,
	doc_up:  bool,
	rev:     int,
	sel:     int,
	res_k:   int,
	res_b:   int,
	res_why: int,
	cur_doc: int,
	query:   int, // Char query id while the session is active, else 0
	op:      string, // a literal from the dispatch table
	fresh:   bool,
}

why_code :: proc(r: hop.Cancel_Reason) -> int {
	switch r {
	case .None:
		return 0
	case .Empty:
		return 1
	case .Miss:
		return 2
	case .Requested:
		return 3
	case .Stale:
		return 4
	case .Invalid_Input:
		return 5
	case .Idle:
		return 6
	}
	return -1
}

record :: proc(s: ^State, r: hop.Result) {
	s.res_b = 0
	s.res_why = 0
	switch r.kind {
	case .Pending:
		s.res_k = 0
	case .Jump:
		s.res_k = 1
		s.res_b = int(r.byte)
		s.sel = int(r.byte)
	case .Cancel:
		s.res_k = 2
		s.res_why = why_code(r.reason)
	}
	if hop.session_phase(&s.ses) == .Idle {
		s.query = 0
	}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.ikind != 0 || a.idoc != 0 || a.isc != 0 {
		return false
	}
	if document.document_init(&s.doc, "", context.allocator) != .None {
		return false
	}
	s.doc_up = true
	if hop.session_init(&s.ses, KEYS, context.allocator) != .None {
		return false
	}
	s.ses_up = true
	s.res_k = 3
	s.fresh = true
	s.op = "init"
	return true
}

scan_for_doc :: proc() -> hop.Scan {
	return hop.Scan{head = 0, row_from = 0, row_to = max(uint)}
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	rust_key := a.isc >= RUST_KEY_BASE && a.isc < RUST_KEY_BASE + len(hop.DEFAULT_KEYS)
	if !s.ses_up || !s.doc_up || a.ikind < 0 || a.ikind > 2 || a.idoc < 0 || a.idoc > 5 || a.isc < 0 || (a.isc > 6 && !rust_key) {
		return false
	}
	s.op = ""
	s.fresh = true
	switch a.op {
	case "start", "start_rust", "start_rust_abc":
		custom := a.op == "start_rust_abc"
		rust := custom || a.op == "start_rust"
		if a.isc != 0 || (rust && a.ikind > 1) || (custom && a.ikind != 0) || ((!rust || custom) && a.idoc > 4) {
			return false
		}
		// A different policy or alphabet needs a fresh owner. The new session starts
		// Idle, exactly the state that start replaces.
		keys := hop.DEFAULT_KEYS if rust && !custom else KEYS
		policy: hop.Label_Policy = .Rust if rust else .Bounded
		if policy != s.ses.policy || len(keys) != hop.session_radix(&s.ses) {
			hop.session_destroy(&s.ses)
			s.ses_up = false
			if hop.session_init(&s.ses, keys, context.allocator, policy) != .None {
				return false
			}
			s.ses_up = true
		}
		document.document_destroy(&s.doc)
		s.doc_up = false
		if document.document_init(&s.doc, DOCS[a.idoc], context.allocator) != .None {
			return false
		}
		s.doc_up = true
		s.cur_doc = a.idoc
		res, err := hop.session_start(&s.ses, &s.doc, hop.Kind(a.ikind), scan_for_doc(), u64(s.rev))
		if err != .None {
			return false
		}
		s.query = 0
		record(s, res)
		s.op = "start_rust_abc" if custom else "start_rust" if rust else "start"
	case "feed":
		if a.ikind != 0 || a.idoc != 0 {
			return false
		}
		before := hop.session_phase(&s.ses)
		s.fresh = before == .Idle || s.ses.generation == u64(s.rev)
		default_keys := hop.DEFAULT_KEYS
		scalar := rune(default_keys[a.isc - RUST_KEY_BASE]) if rust_key else SCALARS[a.isc]
		res, err := hop.session_feed(&s.ses, &s.doc, scalar, u64(s.rev))
		if err != .None {
			return false
		}
		if before == .Await_Query {
			s.query = a.isc
		}
		record(s, res)
		s.op = "feed"
	case "cancel":
		if a.ikind != 0 || a.idoc != 0 || a.isc != 0 {
			return false
		}
		if hop.session_phase(&s.ses) != .Idle {
			hop.session_cancel(&s.ses)
			record(s, hop.Result{kind = .Cancel, reason = .Requested})
		}
		s.op = "cancel"
	case "bump":
		if a.ikind != 0 || a.idoc != 0 || a.isc != 0 || s.rev >= MAX_REV {
			return false
		}
		s.rev += 1
		s.op = "bump"
	case:
		return false
	}
	return true
}

key_id :: proc(r: rune, rust: bool) -> int {
	if rust {
		for k, i in hop.DEFAULT_KEYS {
			if k == r {
				return RUST_KEY_BASE + i
			}
		}
		return -2
	}
	switch r {
	case 'a':
		return 0
	case 'b':
		return 1
	case 'c':
		return 2
	}
	return -2
}

// The model reports kind 0..2 for Bounded, 3..4 for Rust over the default alphabet
// and 5 for Rust over KEYS.
kind_base :: proc(s: ^State) -> int {
	if s.ses.policy != .Rust {
		return 0
	}
	return 5 if hop.session_radix(&s.ses) == len(KEYS) else 3
}

observe :: proc(s: ^State, allocator: mem.Allocator) -> Obs {
	o: Obs
	o.phase = int(hop.session_phase(&s.ses))
	o.kind = int(hop.session_kind(&s.ses)) + kind_base(s)
	o.doc = s.cur_doc
	o.gen = int(s.ses.generation)
	o.q = s.query
	o.sel = s.sel
	o.res_k = s.res_k
	o.res_b = s.res_b
	o.res_why = s.res_why
	depth, used := hop.session_depth(&s.ses)
	o.dp = int(depth)
	o.us = int(used)
	tl := make([dynamic]int, 0, len(s.ses.targets), allocator)
	if o.phase == 2 {
		for t in s.ses.targets {
			append(&tl, int(t.byte))
		}
	}
	o.tl = tl[:]
	lv := make([dynamic]int, 0, 8, allocator)
	sf := make([dynamic]int, 0, 8, allocator)
	for i in 0 ..< hop.session_count(&s.ses) {
		t, _ := hop.session_target(&s.ses, i)
		append(&lv, int(t.byte))
		for r in hop.session_suffix(&s.ses, i) {
			append(&sf, key_id(r, kind_base(s) == 3))
		}
		append(&sf, -1)
	}
	o.lv = lv[:]
	o.sf = sf[:]
	return o
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "rev", e.rev, s.rev) && ok
	ok = q.check_field(diffs, "fresh", e.fresh, s.fresh) && ok
	a := observe(s, context.temp_allocator)
	x := e.st
	ok = q.check_field(diffs, "s.phase", x.phase, a.phase) && ok
	ok = q.check_field(diffs, "s.kind", x.kind, a.kind) && ok
	ok = q.check_field(diffs, "s.doc", x.doc, a.doc) && ok
	ok = q.check_field(diffs, "s.gen", x.gen, a.gen) && ok
	ok = q.check_field(diffs, "s.q", x.q, a.q) && ok
	ok = q.check_list(diffs, "s.tl", x.tl, a.tl) && ok
	ok = q.check_field(diffs, "s.sel", x.sel, a.sel) && ok
	ok = q.check_field(diffs, "s.res.k", x.res_k, a.res_k) && ok
	ok = q.check_field(diffs, "s.res.b", x.res_b, a.res_b) && ok
	ok = q.check_field(diffs, "s.res.why", x.res_why, a.res_why) && ok
	ok = q.check_field(diffs, "s.dp", x.dp, a.dp) && ok
	ok = q.check_field(diffs, "s.us", x.us, a.us) && ok
	ok = q.check_list(diffs, "s.lv", x.lv, a.lv) && ok
	ok = q.check_list(diffs, "s.sf", x.sf, a.sf) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	if s.ses_up {
		hop.session_destroy(&s.ses)
	}
	if s.doc_up {
		document.document_destroy(&s.doc)
	}
	s^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "hop",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
		cleanup = cleanup,
	}
}

main :: proc() {
	os.exit(q.run_cli(driver()))
}
