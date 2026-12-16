package main

// Real Odin replay of odin/terminal/terminal.qnt ITF traces.
//
// Every trace runs against a fresh production Session built through the public
// API only (session_init, session_set_focus, ...). The only inputs are the decoded
// action fields (op, input); nothing in the expected state is ever copied into the
// implementation. The post-state and the pre-state witnesses are observed from the
// actual session: bytes, offsets, mode, focus, owner, phase, tokens, history, draft,
// spans and counters. No command is executed: the "runner" is the trace itself,
// which delivers completions with fixture outputs.
//
// Offsets in the model are relative to B, the first prompt start of a fresh session
// (the banner is protected scrollback below B). The driver adds B to every offset it
// passes to the core and subtracts it from every offset it observes.
//
// Fixture strings mirror the table at the top of terminal.qnt; the model's byte
// lists are NOT consulted here, so a wrong fixture on either side shows up as a
// state mismatch.

import term ".."
import "../../vim"
import "core:mem"
import "core:os"
import q "../../../vendor/raven/quint-odin"

GENERATION :: u64(7)

FIX := [8]string{"", "a", "é", "あ", "😀", "a\n", "\xff", "  "}
OUT_RAW := [4]string{"", "ok\n", "é", "\x1b[31mr\x1b[0m"}

VARS := []string {
	"op",
	"input",
	"ok",
	"emitted",
	"doc",
	"p",
	"anchor",
	"selHead",
	"focused",
	"mode",
	"owner",
	"phase",
	"live",
	"next_serial",
	"issued",
	"accepted",
	"hist",
	"browse",
	"draft",
	"spans",
	"last_del",
	"pre_doc",
	"pre_p",
	"pre_anchor",
	"pre_head",
	"pre_phase",
	"pre_live",
	"pre_issued",
	"pre_accepted",
	"pre_hist",
	"pre_spans",
}

Action :: struct {
	op:    string,
	input: []int,
}

Expected :: struct {
	op:           string,
	input:        []int,
	ok:           bool,
	emitted:      bool,
	doc:          []int,
	p:            int,
	anchor:       int,
	head:         int,
	focused:      bool,
	mode:         string,
	owner:        string,
	phase:        string,
	live:         int,
	next_serial:  int,
	issued:       int,
	accepted:     int,
	hist:         [][]int,
	browse:       int,
	draft:        []int,
	spans:        []int,
	last_del:     int,
	pre_doc:      []int,
	pre_p:        int,
	pre_anchor:   int,
	pre_head:     int,
	pre_phase:    string,
	pre_live:     int,
	pre_issued:   int,
	pre_accepted: int,
	pre_hist:     [][]int,
	pre_spans:    []int,
}

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_int_lists :: proc(v: q.Value, a: mem.Allocator) -> (out: [][]int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice([]int, len(list), a) or_return
	for item, i in list {
		out[i] = decode_int_list(item, a) or_return
	}
	return out, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.input = decode_int_list(q.field_value(row, "input"), a) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	f :: q.field_value
	r.op = q.expect_string(f(row, "op")) or_return
	r.input = decode_int_list(f(row, "input"), a) or_return
	r.ok = q.expect_bool(f(row, "ok")) or_return
	r.emitted = q.expect_bool(f(row, "emitted")) or_return
	r.doc = decode_int_list(f(row, "doc"), a) or_return
	r.p = q.expect_int(f(row, "p"), int) or_return
	r.anchor = q.expect_int(f(row, "anchor"), int) or_return
	r.head = q.expect_int(f(row, "selHead"), int) or_return
	r.focused = q.expect_bool(f(row, "focused")) or_return
	r.mode = q.expect_string(f(row, "mode")) or_return
	r.owner = q.expect_string(f(row, "owner")) or_return
	r.phase = q.expect_string(f(row, "phase")) or_return
	r.live = q.expect_int(f(row, "live"), int) or_return
	r.next_serial = q.expect_int(f(row, "next_serial"), int) or_return
	r.issued = q.expect_int(f(row, "issued"), int) or_return
	r.accepted = q.expect_int(f(row, "accepted"), int) or_return
	r.hist = decode_int_lists(f(row, "hist"), a) or_return
	r.browse = q.expect_int(f(row, "browse"), int) or_return
	r.draft = decode_int_list(f(row, "draft"), a) or_return
	r.spans = decode_int_list(f(row, "spans"), a) or_return
	r.last_del = q.expect_int(f(row, "last_del"), int) or_return
	r.pre_doc = decode_int_list(f(row, "pre_doc"), a) or_return
	r.pre_p = q.expect_int(f(row, "pre_p"), int) or_return
	r.pre_anchor = q.expect_int(f(row, "pre_anchor"), int) or_return
	r.pre_head = q.expect_int(f(row, "pre_head"), int) or_return
	r.pre_phase = q.expect_string(f(row, "pre_phase")) or_return
	r.pre_live = q.expect_int(f(row, "pre_live"), int) or_return
	r.pre_issued = q.expect_int(f(row, "pre_issued"), int) or_return
	r.pre_accepted = q.expect_int(f(row, "pre_accepted"), int) or_return
	r.pre_hist = decode_int_lists(f(row, "pre_hist"), a) or_return
	r.pre_spans = decode_int_list(f(row, "pre_spans"), a) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	s:            term.Session,
	ready:        bool,
	base:         uint, // B
	op:           string, // from the action (a literal)
	input:        [dynamic]int,
	ok:           bool,
	emitted:      bool,
	req:          term.Request, // the last dispatched request, owned
	has_req:      bool,
	// witnesses observed from the real session before the step
	pre_doc:      [dynamic]int,
	pre_p:        int,
	pre_anchor:   int,
	pre_head:     int,
	pre_phase:    string,
	pre_live:     int,
	pre_issued:   int,
	pre_accepted: int,
	pre_hist:     [dynamic]int, // flattened: len, bytes...
	pre_spans:    [dynamic]int,
}

phase_name :: proc(p: term.Phase) -> string {
	switch p {
	case .Ready:
		return "ready"
	case .Running:
		return "running"
	case .Cancelling:
		return "cancelling"
	case .Closed:
		return "closed"
	}
	return "?"
}

owner_name :: proc(o: term.Owner) -> string {
	switch o {
	case .Ordinary:
		return "ordinary"
	case .Hop:
		return "hop"
	case .Composing:
		return "composing"
	}
	return "?"
}

mode_name :: proc(m: vim.Mode) -> string {
	#partial switch m {
	case .Insert:
		return "insert"
	case .Normal:
		return "normal"
	}
	return "other"
}

rel :: proc(s: ^State, off: uint) -> int {
	return int(off) - int(s.base)
}

doc_ints :: proc(s: ^State, allocator: mem.Allocator) -> [dynamic]int {
	text := term.session_text(&s.s)
	out := make([dynamic]int, 0, len(text), allocator)
	for i in int(s.base) ..< len(text) {
		append(&out, int(text[i]))
	}
	return out
}

hist_flat :: proc(s: ^State, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, 16, allocator)
	n := term.session_history_len(&s.s)
	for i in 0 ..< n {
		e, _ := term.session_history_at(&s.s, i)
		append(&out, len(e))
		for j in 0 ..< len(e) {
			append(&out, int(e[j]))
		}
	}
	return out
}

flatten_expected :: proc(h: [][]int, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, 16, allocator)
	for e in h {
		append(&out, len(e))
		for b in e {
			append(&out, b)
		}
	}
	return out
}

spans_ints :: proc(s: ^State, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, 8, allocator)
	for sp in term.session_spans(&s.s) {
		append(&out, rel(s, sp.from))
		append(&out, rel(s, sp.to))
		// The bounded model emits only plain indexed red. Compare the
		// entire pen independently of the decoder and diagnostic helpers.
		red := term.Pen{fg = {kind = .Indexed, index = 1}}
		append(&out, 1 if sp.pen == red else 0)
	}
	return out
}

live_serial :: proc(s: ^State) -> int {
	kind, serial := term.session_live(&s.s)
	if kind == .None {
		return 0
	}
	return int(serial)
}

capture_pre :: proc(s: ^State) {
	delete(s.pre_doc)
	delete(s.pre_hist)
	delete(s.pre_spans)
	s.pre_doc = doc_ints(s, context.allocator)
	s.pre_p = rel(s, term.session_prompt_start(&s.s))
	sel := term.session_selection(&s.s)
	s.pre_anchor = rel(s, sel.anchor)
	s.pre_head = rel(s, sel.head)
	s.pre_phase = phase_name(term.session_phase(&s.s))
	s.pre_live = live_serial(s)
	s.pre_issued = int(term.session_issued(&s.s))
	s.pre_accepted = int(term.session_accepted(&s.s))
	s.pre_hist = hist_flat(s, context.allocator)
	s.pre_spans = spans_ints(s, context.allocator)
}

release_request :: proc(s: ^State) {
	if s.has_req {
		term.request_destroy(&s.req)
		s.has_req = false
	}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || len(a.input) != 0 {
		return false
	}
	cfg := term.Config {
		cwd        = "/work/proj",
		home       = "/home/u",
		generation = GENERATION,
	}
	if term.session_init(&s.s, cfg, context.allocator) != .None {
		return false
	}
	s.ready = true
	term.session_set_focus(&s.s, true)
	s.base = term.session_prompt_start(&s.s)
	s.op = "init"
	clear(&s.input)
	s.ok = true
	s.emitted = false
	s.pre_doc = make([dynamic]int, 0, 4)
	s.pre_hist = make([dynamic]int, 0, 4)
	s.pre_spans = make([dynamic]int, 0, 4)
	capture_pre(s)
	return true
}

fixture :: proc(i: int) -> (string, bool) {
	if i < 0 || i >= len(FIX) {
		return "", false
	}
	return FIX[i], true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	capture_pre(s)
	in_ := a.input
	b := s.base
	s.op = a.op
	clear(&s.input)
	for v in in_ {
		append(&s.input, v)
	}
	s.ok = false
	s.emitted = false
	c := &s.s

	need :: proc(in_: []int, n: int) -> bool {
		return len(in_) == n
	}

	switch a.op {
	case "focus":
		if !need(in_, 1) || in_[0] < 0 || in_[0] > 1 {
			return false
		}
		s.ok = term.session_set_focus(c, in_[0] == 1).changed
	case "type":
		if !need(in_, 1) {
			return false
		}
		text, good := fixture(in_[0])
		if !good {
			return false
		}
		st, err := term.session_insert_text(c, text)
		s.ok = st == .Applied && err == .None
	case "replace":
		if !need(in_, 3) || in_[0] < 0 || in_[1] < 0 {
			return false
		}
		text, good := fixture(in_[2])
		if !good {
			return false
		}
		st, err := term.session_replace(c, b + uint(in_[0]), b + uint(in_[1]), text)
		s.ok = st == .Applied && err == .None
	case "select":
		if !need(in_, 2) || in_[0] < 0 || in_[1] < 0 {
			return false
		}
		s.ok = term.session_select(c, b + uint(in_[0]), b + uint(in_[1])).changed
	case "backspace":
		if !need(in_, 0) {
			return false
		}
		st, err := term.session_backspace(c)
		s.ok = st == .Applied && err == .None
	case "mode":
		if !need(in_, 1) {
			return false
		}
		switch in_[0] {
		case 0:
			s.ok = term.session_enter_normal(c)
		case 1:
			s.ok = term.session_enter_insert(c, false)
		case 2:
			s.ok = term.session_enter_insert(c, true)
		case:
			return false
		}
	case "history":
		if !need(in_, 1) || in_[0] < 0 || in_[0] > 1 {
			return false
		}
		changed, err := term.session_history_step(c, -1 if in_[0] == 0 else 1)
		s.ok = changed && err == .None
	case "submit":
		if !need(in_, 1) || in_[0] < 0 {
			return false
		}
		req, status, err := term.session_submit(c, u64(in_[0]))
		if err != .None {
			return false
		}
		#partial switch status {
		case .Dispatched:
			release_request(s)
			s.req = req
			s.has_req = true
			s.ok = true
			s.emitted = true
		case .Empty:
			s.ok = true
		case .Cleared, .Local_Error:
			return false // outside the model: no fixture can produce them
		}
	case "complete":
		if !need(in_, 3) || in_[0] < 0 || in_[2] < 0 || in_[2] >= len(OUT_RAW) {
			return false
		}
		kind: term.Request_Kind
		switch in_[1] {
		case 1:
			kind = .Run
		case 2:
			kind = .Change_Dir
		case:
			return false
		}
		comp := term.Completion {
			generation = GENERATION,
			serial     = u64(in_[0]),
			kind       = kind,
			stdout     = OUT_RAW[in_[2]],
		}
		st, err := term.session_complete(c, comp)
		s.ok = st == .Applied && err == .None
		if s.ok {
			release_request(s)
		}
	case "cancel":
		if !need(in_, 0) {
			return false
		}
		stop, changed := term.session_cancel(c)
		s.ok = changed
		s.emitted = stop.active
	case "retire":
		if !need(in_, 1) || in_[0] < 0 {
			return false
		}
		st, err := term.session_retire(c, GENERATION, u64(in_[0]))
		s.ok = st == .Applied && err == .None
		if s.ok {
			release_request(s)
		}
	case "close":
		if !need(in_, 0) {
			return false
		}
		was_open := term.session_phase(c) != .Closed
		stop := term.session_close(c)
		s.ok = was_open
		s.emitted = stop.active
	case "begin":
		if !need(in_, 1) {
			return false
		}
		switch in_[0] {
		case 1:
			s.ok = term.session_begin_owner(c, .Hop)
		case 2:
			s.ok = term.session_begin_owner(c, .Composing)
		case:
			return false
		}
	case "end":
		if !need(in_, 0) {
			return false
		}
		s.ok = term.session_end_owner(c)
	case "jump":
		if !need(in_, 2) || in_[0] < 0 || in_[1] < 0 || in_[1] > 1 {
			return false
		}
		rev := term.session_revision(c) + u64(in_[1])
		s.ok = term.session_jump(c, b + uint(in_[0]), rev) == .Applied
	case:
		return false // unknown input
	}
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	c := &s.s
	ok := true
	ta := context.temp_allocator
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_list(diffs, "input", e.input, s.input[:]) && ok
	ok = q.check_field(diffs, "ok", e.ok, s.ok) && ok
	ok = q.check_field(diffs, "emitted", e.emitted, s.emitted) && ok

	doc := doc_ints(s, ta)
	ok = q.check_list(diffs, "doc", e.doc, doc[:]) && ok
	ok = q.check_field(diffs, "p", e.p, rel(s, term.session_prompt_start(c))) && ok
	sel := term.session_selection(c)
	ok = q.check_field(diffs, "anchor", e.anchor, rel(s, sel.anchor)) && ok
	ok = q.check_field(diffs, "selHead", e.head, rel(s, sel.head)) && ok
	ok = q.check_field(diffs, "focused", e.focused, term.session_focused(c)) && ok
	ok = q.check_field(diffs, "mode", e.mode, mode_name(term.session_mode(c))) && ok
	ok = q.check_field(diffs, "owner", e.owner, owner_name(term.session_owner(c))) && ok
	ok = q.check_field(diffs, "phase", e.phase, phase_name(term.session_phase(c))) && ok
	ok = q.check_field(diffs, "live", e.live, live_serial(s)) && ok
	ok = q.check_field(diffs, "next_serial", e.next_serial, int(term.session_next_serial(c))) && ok
	ok = q.check_field(diffs, "issued", e.issued, int(term.session_issued(c))) && ok
	ok = q.check_field(diffs, "accepted", e.accepted, int(term.session_accepted(c))) && ok

	hist := hist_flat(s, ta)
	exp_hist := flatten_expected(e.hist, ta)
	ok = q.check_list(diffs, "hist", exp_hist[:], hist[:]) && ok
	browsing, idx := term.session_history_browse(c)
	browse := int(idx) if browsing else -1
	ok = q.check_field(diffs, "browse", e.browse, browse) && ok
	draft := make([dynamic]int, 0, 4, ta)
	for ch in transmute([]u8)term.session_draft(c) {
		append(&draft, int(ch))
	}
	ok = q.check_list(diffs, "draft", e.draft, draft[:]) && ok
	spans := spans_ints(s, ta)
	ok = q.check_list(diffs, "spans", e.spans, spans[:]) && ok
	ok = q.check_field(diffs, "last_del", e.last_del, int(term.session_last_delivery(c))) && ok

	ok = q.check_list(diffs, "pre_doc", e.pre_doc, s.pre_doc[:]) && ok
	ok = q.check_field(diffs, "pre_p", e.pre_p, s.pre_p) && ok
	ok = q.check_field(diffs, "pre_anchor", e.pre_anchor, s.pre_anchor) && ok
	ok = q.check_field(diffs, "pre_head", e.pre_head, s.pre_head) && ok
	ok = q.check_field(diffs, "pre_phase", e.pre_phase, s.pre_phase) && ok
	ok = q.check_field(diffs, "pre_live", e.pre_live, s.pre_live) && ok
	ok = q.check_field(diffs, "pre_issued", e.pre_issued, s.pre_issued) && ok
	ok = q.check_field(diffs, "pre_accepted", e.pre_accepted, s.pre_accepted) && ok
	exp_pre_hist := flatten_expected(e.pre_hist, ta)
	ok = q.check_list(diffs, "pre_hist", exp_pre_hist[:], s.pre_hist[:]) && ok
	ok = q.check_list(diffs, "pre_spans", e.pre_spans, s.pre_spans[:]) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	release_request(s)
	delete(s.input)
	delete(s.pre_doc)
	delete(s.pre_hist)
	delete(s.pre_spans)
	if s.ready {
		term.session_close(&s.s)
		term.session_destroy(&s.s)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "terminal",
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
