package main

// Real Odin replay of odin/highlight/highlight.qnt ITF traces against the
// incremental highlighter (emaki_highlight) running on a real
// document.Document.
//
// Inputs only: the decoded action fields (op, in_a, in_b, in_ins, in_n, in_code,
// in_from, in_to) drive the implementation. Nothing in the expected state is
// ever copied into the actual observation. Row-level model edits are mapped to
// real byte edits on the Document (replacement, insertion before a row, append
// after the last row, deletion with the adjoining LF); (f, g, d) come from
// edit_prepare / invalidate_after_edit on that Document.
//
// Observables: the ordered live and stale tables, cursor and its state,
// changed_through, furthest, the last request status, the returned batch, work
// (sequential transitions, from the actual hit+miss counters), pending, the
// pre-action witnesses (captured from the actual tables before each action)
// and the current / preceding documents (read back from the actual Documents;
// the previous one is an independent clone taken before each edit).
//
// References: all expected states and tokens are recomputed from row 0 with the
// uncached emaki_highlight.tokenize_line in this runner only. Exact batches are
// compared to that full fold, approximate batches to a local scan from the actual
// cursor, every live boundary and the cursor to the fold, and everything modeled
// to the ITF state. A deliberate mismatch is available at compile time:
//   odin build odin/highlight/replay -define:MUTANT=cursor|live|stale|tokens|mark
// and must make the replay fail (see implementation.md).
//
// Memory: values decoded for a step live in the driver's per-step arena. All
// persistent state uses context.allocator, which run_cli wraps in a tracking
// allocator. cleanup releases every owner on every exit path.

import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import hl ".."
import document "../../document"
import q "../../../vendor/raven/quint-odin"

MUTANT :: #config(MUTANT, "")

// Must mirror highlight.qnt. K and B come from the init action (cfg_k, cfg_b),
// whose allowed pairs are the model's CFGS; the replay rejects any other pair.
MAX_ROWS :: 8
CACHE_CAPACITY :: 8 // small on purpose: eviction must not change results

ROW_TEXT := [3]string{"x", "/*", "*/"}

Pair :: struct {
	k, v: int,
}

Action :: struct {
	cfg_k:  int,
	cfg_b:  int,
	op:     string,
	a, b:   int,
	ins:    []int,
	n:      int,
	code:   int,
	from:   int,
	to:     int,
}

Expected :: struct {
	cfg_k:        int,
	cfg_b:        int,
	mark:         int,
	mark_st:      int,
	pre_mark:     int,
	op:           string,
	in_a:         int,
	in_b:         int,
	in_ins:       []int,
	in_n:         int,
	in_code:      int,
	in_from:      int,
	in_to:        int,
	doc:          []int,
	prev_doc:     []int,
	shift:        int,
	edit_f:       int,
	live:         []Pair,
	stale:        []Pair,
	changed:      int,
	cursor:       int,
	cstate:       int,
	requested:    int,
	furthest:     int,
	approx:       bool,
	ret_states:   []int,
	ret_exact:    bool,
	ret_from:     int,
	pending:      bool,
	work:         int,
	pre_live:     []Pair,
	pre_stale:    []Pair,
	pre_cursor:   int,
	pre_cstate:   int,
	pre_furthest: int,
	pre_approx:   bool,
}

VARS := []string {
	"cfg_k",
	"cfg_b",
	"mark",
	"mark_st",
	"pre_mark",
	"op",
	"in_a",
	"in_b",
	"in_ins",
	"in_n",
	"in_code",
	"in_from",
	"in_to",
	"doc",
	"prev_doc",
	"shift",
	"edit_f",
	"live",
	"stale",
	"changed",
	"cursor",
	"cstate",
	"requested",
	"furthest",
	"approx",
	"ret_states",
	"ret_exact",
	"ret_from",
	"pending",
	"work",
	"pre_live",
	"pre_stale",
	"pre_cursor",
	"pre_cstate",
	"pre_furthest",
	"pre_approx",
}

// ---------------------------------------------------------------------------
// Decoding (reviewed adapters)

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_pairs :: proc(v: q.Value, a: mem.Allocator) -> (out: []Pair, err: q.Decode_Error) {
	m := q.expect_map(v) or_return
	out = q.alloc_slice(Pair, len(m), a) or_return
	for entry, i in m {
		out[i].k = q.expect_int(entry.key, int) or_return
		out[i].v = q.expect_int(entry.value, int) or_return
	}
	slice.sort_by(out, proc(x, y: Pair) -> bool {return x.k < y.k})
	return out, nil
}

// Only the action inputs are read here.
decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.cfg_k = q.expect_int(q.field_value(row, "cfg_k"), int) or_return
	r.cfg_b = q.expect_int(q.field_value(row, "cfg_b"), int) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.a =q.expect_int(q.field_value(row, "in_a"), int) or_return
	r.b = q.expect_int(q.field_value(row, "in_b"), int) or_return
	r.ins = decode_int_list(q.field_value(row, "in_ins"), a) or_return
	r.n = q.expect_int(q.field_value(row, "in_n"), int) or_return
	r.code = q.expect_int(q.field_value(row, "in_code"), int) or_return
	r.from = q.expect_int(q.field_value(row, "in_from"), int) or_return
	r.to = q.expect_int(q.field_value(row, "in_to"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.cfg_k = q.expect_int(q.field_value(row, "cfg_k"), int) or_return
	r.cfg_b = q.expect_int(q.field_value(row, "cfg_b"), int) or_return
	r.mark = q.expect_int(q.field_value(row, "mark"), int) or_return
	r.mark_st = q.expect_int(q.field_value(row, "mark_st"), int) or_return
	r.pre_mark = q.expect_int(q.field_value(row, "pre_mark"), int) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.in_a =q.expect_int(q.field_value(row, "in_a"), int) or_return
	r.in_b = q.expect_int(q.field_value(row, "in_b"), int) or_return
	r.in_ins = decode_int_list(q.field_value(row, "in_ins"), a) or_return
	r.in_n = q.expect_int(q.field_value(row, "in_n"), int) or_return
	r.in_code = q.expect_int(q.field_value(row, "in_code"), int) or_return
	r.in_from = q.expect_int(q.field_value(row, "in_from"), int) or_return
	r.in_to = q.expect_int(q.field_value(row, "in_to"), int) or_return
	r.doc = decode_int_list(q.field_value(row, "doc"), a) or_return
	r.prev_doc = decode_int_list(q.field_value(row, "prev_doc"), a) or_return
	r.shift = q.expect_int(q.field_value(row, "shift"), int) or_return
	r.edit_f = q.expect_int(q.field_value(row, "edit_f"), int) or_return
	r.live = decode_pairs(q.field_value(row, "live"), a) or_return
	r.stale = decode_pairs(q.field_value(row, "stale"), a) or_return
	r.changed = q.expect_int(q.field_value(row, "changed"), int) or_return
	r.cursor = q.expect_int(q.field_value(row, "cursor"), int) or_return
	r.cstate = q.expect_int(q.field_value(row, "cstate"), int) or_return
	r.requested = q.expect_int(q.field_value(row, "requested"), int) or_return
	r.furthest = q.expect_int(q.field_value(row, "furthest"), int) or_return
	r.approx = q.expect_bool(q.field_value(row, "approx")) or_return
	r.ret_states = decode_int_list(q.field_value(row, "ret_states"), a) or_return
	r.ret_exact = q.expect_bool(q.field_value(row, "ret_exact")) or_return
	r.ret_from = q.expect_int(q.field_value(row, "ret_from"), int) or_return
	r.pending = q.expect_bool(q.field_value(row, "pending")) or_return
	r.work = q.expect_int(q.field_value(row, "work"), int) or_return
	r.pre_live = decode_pairs(q.field_value(row, "pre_live"), a) or_return
	r.pre_stale = decode_pairs(q.field_value(row, "pre_stale"), a) or_return
	r.pre_cursor = q.expect_int(q.field_value(row, "pre_cursor"), int) or_return
	r.pre_cstate = q.expect_int(q.field_value(row, "pre_cstate"), int) or_return
	r.pre_furthest = q.expect_int(q.field_value(row, "pre_furthest"), int) or_return
	r.pre_approx = q.expect_bool(q.field_value(row, "pre_approx")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	ready:          bool,
	h:              hl.Highlighter,
	stride:         int, // cfg_k from the init action
	budget:         int, // cfg_b from the init action
	doc:            document.Document,
	prev:           document.Document, // clone taken before the latest edit
	op:             string,
	in_a:           int,
	in_b:           int,
	in_ins:         [dynamic]int,
	in_n:           int,
	in_code:        int,
	in_from:        int,
	in_to:          int,
	shift:          int,
	edit_f:         int,
	ret_states:     [dynamic]int,
	ret_exact:      bool,
	ret_from:       int,
	pending:        bool,
	work:           int,
	pre_live:       [dynamic]Pair,
	pre_stale:      [dynamic]Pair,
	pre_cursor:     int,
	pre_cstate:     int,
	pre_furthest:   int,
	pre_approx:     bool,
	pre_mark:       int,
	// Runner-level reference checks of the last action.
	tokens_ok:      bool,
	batch_shape_ok: bool,
}

// Depth of a model-visible state; false if it is not a plain BlockComment state.
depth_of :: proc(st: hl.Tokenizer_State) -> (depth: int, ok: bool) {
	ok = st.kind == .BlockComment && len(st.stack) == 0 && !st.expect_key && !st.in_fence
	return int(st.depth), ok
}

// Row kinds read back from an actual document; false if a row is unknown.
doc_kinds :: proc(doc: ^document.Document, allocator := context.allocator) -> (rows: [dynamic]int, ok: bool) {
	rows = make([dynamic]int, 0, 8, allocator)
	ok = true
	if !doc.ready {
		return rows, false
	}
	n := document.document_line_count(doc)
	for i in 0 ..< n {
		switch document.document_line_text(doc, i) {
		case "x":
			append(&rows, 0)
		case "/*":
			append(&rows, 1)
		case "*/":
			append(&rows, 2)
		case:
			ok = false
			append(&rows, -1)
		}
	}
	return rows, ok
}

// Ordered live or stale table read from the actual highlighter.
read_table :: proc(h: ^hl.Highlighter, stale: bool, allocator := context.allocator) -> (out: [dynamic]Pair, ok: bool) {
	out = make([dynamic]Pair, 0, 8, allocator)
	ok = true
	count := hl.highlighter_stale_count(h) if stale else hl.highlighter_checkpoint_count(h)
	for i in 0 ..< count {
		line: uint
		st: hl.Tokenizer_State
		found: bool
		if stale {
			line, st, found = hl.highlighter_stale_at(h, i)
		} else {
			line, st, found = hl.highlighter_checkpoint_at(h, i)
		}
		d, dok := depth_of(st)
		if !found || !dok {
			ok = false
		}
		append(&out, Pair{int(line), d})
	}
	return out, ok
}

// Uncached from-row-zero fold: states[i] enters row i (N + 1 entries).
reference_states :: proc(doc: ^document.Document) -> (states: [dynamic]hl.Tokenizer_State, ok: bool) {
	ok = true
	states = make([dynamic]hl.Tokenizer_State, 0, 9, context.allocator)
	append(&states, hl.start_state(.Rust))
	n := document.document_line_count(doc)
	for i in 0 ..< n {
		tokens, next, err := hl.tokenize_line(.Rust, document.document_line_text(doc, i), states[i])
		hl.tokens_destroy(&tokens)
		if err != .None {
			ok = false
			append(&states, hl.start_state(.Rust))
			continue
		}
		append(&states, next)
	}
	return states, ok
}

destroy_states :: proc(states: ^[dynamic]hl.Tokenizer_State) {
	for &s in states {
		hl.state_destroy(&s)
	}
	delete(states^)
	states^ = nil
}

// Whether `got` equals the uncached tokenization of `text` from `state`; also
// returns the next state (an owner).
row_matches :: proc(got: []hl.Line_Token, text: string, state: hl.Tokenizer_State) -> (next: hl.Tokenizer_State, ok: bool) {
	want, nxt, err := hl.tokenize_line(.Rust, text, state)
	defer hl.tokens_destroy(&want)
	if err != .None {
		return {}, false
	}
	ok = len(want) == len(got)
	if ok {
		for i in 0 ..< len(want) {
			if want[i] != got[i] {
				ok = false
				break
			}
		}
	}
	return nxt, ok
}

release_ret :: proc(s: ^State) {
	delete(s.ret_states)
	s.ret_states = nil
}

capture_pre :: proc(s: ^State) {
	delete(s.pre_live)
	delete(s.pre_stale)
	s.pre_live, _ = read_table(&s.h, false)
	s.pre_stale, _ = read_table(&s.h, true)
	line, st := hl.highlighter_cursor(&s.h)
	s.pre_cursor = int(line)
	s.pre_cstate, _ = depth_of(st)
	s.pre_furthest = int(hl.highlighter_furthest(&s.h))
	s.pre_approx = s.h.approximate
	s.pre_mark = -1
	if mline, _, mok := hl.highlighter_bookmark(&s.h); mok {
		s.pre_mark = int(mline)
	}
}

begin_action :: proc(s: ^State, op: string) {
	release_ret(s)
	delete(s.in_ins)
	s.in_ins = nil
	s.op = op
	s.in_a, s.in_b, s.in_n, s.in_code, s.in_from, s.in_to = 0, 0, 0, 0, 0, 0
	s.ret_exact = false
	s.ret_from = 0
	s.pending = false
	s.work = 0
	s.tokens_ok = true
	s.batch_shape_ok = true
}

rows_to_text :: proc(rows: []int, allocator := context.temp_allocator) -> (text: string, ok: bool) {
	sb := strings.builder_make(allocator)
	for r, i in rows {
		if r < 0 || r > 2 {
			return "", false
		}
		if i > 0 {
			strings.write_byte(&sb, '\n')
		}
		strings.write_string(&sb, ROW_TEXT[r])
	}
	return strings.to_string(sb), true
}

// ---------------------------------------------------------------------------
// Actions

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.n < 1 || a.n > MAX_ROWS || a.code < 0 {
		return false
	}
	if a.a != 0 || a.b != 0 || len(a.ins) != 0 || a.from != 0 || a.to != 0 {
		return false
	}
	limit := 1
	for _ in 0 ..< a.n {
		limit *= 3
	}
	if a.code >= limit {
		return false
	}
	rows := make([dynamic]int, 0, a.n, context.temp_allocator)
	c := a.code
	for _ in 0 ..< a.n {
		append(&rows, c % 3)
		c /= 3
	}
	text, tok := rows_to_text(rows[:])
	if !tok || document.document_init(&s.doc, text) != .None {
		return false
	}
	if document.document_clone(&s.prev, &s.doc) != .None {
		document.document_destroy(&s.doc)
		return false
	}
	// Only the model's configurations are accepted (CFGS in highlight.qnt).
	cfg_ok := false
	for pair in ([?][2]int{{2, 1}, {4, 1}, {4, 2}, {2, 2}}) {
		if a.cfg_k == pair[0] && a.cfg_b == pair[1] {
			cfg_ok = true
		}
	}
	if !cfg_ok {
		document.document_destroy(&s.doc)
		document.document_destroy(&s.prev)
		return false
	}
	opts := hl.Options{uint(a.cfg_k), uint(a.cfg_b), CACHE_CAPACITY}
	if hl.highlighter_init(&s.h, .Rust, opts) != .None {
		document.document_destroy(&s.doc)
		document.document_destroy(&s.prev)
		return false
	}
	s.stride = a.cfg_k
	s.budget = a.cfg_b
	s.ready = true
	begin_action(s, "init")
	s.in_n = a.n
	s.in_code = a.code
	s.shift = 0
	s.edit_f = 0
	// Model: the pre witnesses of the initial state are the initial state.
	capture_pre(s)
	return true
}

// Maps a row-level model edit onto a real byte edit of the document.
make_byte_edit :: proc(doc: ^document.Document, a, b: int, ins: []int) -> (edit: document.Edit, ok: bool) {
	n := int(document.document_line_count(doc))
	k := len(ins)
	if a < 0 || b < a || b > n || (b == a && k == 0) {
		return {}, false
	}
	joined, jok := rows_to_text(ins)
	if !jok {
		return {}, false
	}
	if b > a && k > 0 {
		from := document.document_line_range(doc, uint(a)).from
		to := document.document_line_range(doc, uint(b - 1)).to
		return document.edit_make(from, to, joined), true
	}
	if b > a {
		if b < n {
			from := document.document_line_range(doc, uint(a)).from
			to := document.document_line_range(doc, uint(b)).from
			return document.edit_make(from, to, ""), true
		}
		if a == 0 {
			return {}, false // would empty the document
		}
		from := document.document_line_range(doc, uint(a - 1)).to
		to := document.document_line_range(doc, uint(n - 1)).to
		return document.edit_make(from, to, ""), true
	}
	if a < n {
		from := document.document_line_range(doc, uint(a)).from
		text := strings.concatenate({joined, "\n"}, context.temp_allocator)
		return document.edit_make(from, from, text), true
	}
	end := document.document_line_range(doc, uint(n - 1)).to
	text := strings.concatenate({"\n", joined}, context.temp_allocator)
	return document.edit_make(end, end, text), true
}

do_edit :: proc(s: ^State, a: Action) -> bool {
	edit, ok := make_byte_edit(&s.doc, a.a, a.b, a.ins)
	if !ok {
		return false
	}
	capture_pre(s)
	begin_action(s, "edit")
	s.in_a, s.in_b = a.a, a.b
	for r in a.ins {
		append(&s.in_ins, r)
	}
	// Independent witness of the document before the edit.
	witness: document.Document
	if document.document_clone(&witness, &s.doc) != .None {
		return false
	}
	info := hl.edit_prepare(&s.doc, edit)
	applied, aerr := document.document_apply_edit(&s.doc, edit)
	if !applied || aerr != .None {
		document.document_destroy(&witness)
		return false
	}
	if hl.invalidate_after_edit(&s.h, &s.doc, info) != .None {
		document.document_destroy(&witness)
		return false
	}
	document.document_destroy(&s.prev)
	s.prev = witness
	s.shift = int(document.document_line_count(&s.doc)) - int(info.old_line_count)
	s.edit_f = int(info.first_line)
	return true
}

do_request :: proc(s: ^State, a: Action) -> bool {
	n := int(document.document_line_count(&s.doc))
	if a.from < 0 || a.from > a.to || a.to > n {
		return false
	}
	capture_pre(s)
	begin_action(s, "request")
	s.in_from, s.in_to = a.from, a.to
	s.ret_from = a.from

	before := s.h.lines_tokenized + s.h.cache_hits
	batch, err := hl.tokens_for_lines(&s.h, &s.doc, uint(a.from), uint(a.to))
	if err != .None {
		return false
	}
	defer hl.batch_destroy(&batch)
	after := s.h.lines_tokenized + s.h.cache_hits
	s.work = int(after - before) - (a.to - a.from) // advance steps only
	s.ret_exact = !batch.approximate

	rows := a.to - a.from
	shape := batch.first == uint(a.from) && len(batch.offsets) == rows + 1 && batch.approximate == s.h.approximate
	if shape {
		shape = batch.offsets[0] == 0 && batch.offsets[rows] == uint(len(batch.tokens))
	}
	s.batch_shape_ok = shape

	// Reference entry state of the first requested row.
	full, fok := reference_states(&s.doc)
	defer destroy_states(&full)
	if !fok {
		s.tokens_ok = false
	}
	state: hl.Tokenizer_State
	if batch.approximate {
		_, cur := hl.highlighter_cursor(&s.h) // the actual advanced cursor
		cloned, cerr := hl.state_clone(cur, context.allocator)
		if cerr != .None {
			return false
		}
		state = cloned
	} else {
		cloned, cerr := hl.state_clone(full[a.from], context.allocator)
		if cerr != .None {
			return false
		}
		state = cloned
	}
	for i in a.from ..< a.to {
		d, dok := depth_of(state)
		if !dok {
			s.tokens_ok = false
		}
		append(&s.ret_states, d)
		got := hl.batch_line(&batch, uint(i - a.from))
		next, rok := row_matches(got, document.document_line_text(&s.doc, uint(i)), state)
		if !rok {
			s.tokens_ok = false
		}
		hl.state_destroy(&state)
		state = next
	}
	hl.state_destroy(&state)
	return true // the batch shape and tokens are reported by compare
}

do_catch_up :: proc(s: ^State, a: Action) -> bool {
	capture_pre(s)
	begin_action(s, "catch_up")
	before := s.h.lines_tokenized + s.h.cache_hits
	pending, err := hl.catch_up(&s.h, &s.doc)
	if err != .None {
		return false
	}
	s.pending = pending
	s.work = int(s.h.lines_tokenized + s.h.cache_hits - before)
	return true
}

do_reset :: proc(s: ^State, a: Action) -> bool {
	capture_pre(s)
	begin_action(s, "reset")
	hl.reset(&s.h)
	// Model: the document becomes its own predecessor.
	witness: document.Document
	if document.document_clone(&witness, &s.doc) != .None {
		return false
	}
	document.document_destroy(&s.prev)
	s.prev = witness
	s.shift = 0
	s.edit_f = 0
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	switch a.op {
	case "edit":
		return do_edit(s, a)
	case "request":
		return do_request(s, a)
	case "catch_up":
		return do_catch_up(s, a)
	case "reset":
		return do_reset(s, a)
	}
	return false // unknown input (including a second "init")
}

// ---------------------------------------------------------------------------
// Comparison

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "cfg_k", e.cfg_k, int(s.h.options.checkpoint_every)) && ok
	ok = q.check_field(diffs, "cfg_b", e.cfg_b, int(s.h.options.max_lines_per_frame)) && ok
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "in_a", e.in_a, s.in_a) && ok
	ok = q.check_field(diffs, "in_b", e.in_b, s.in_b) && ok
	ok = q.check_list(diffs, "in_ins", e.in_ins, s.in_ins[:]) && ok
	ok = q.check_field(diffs, "in_n", e.in_n, s.in_n) && ok
	ok = q.check_field(diffs, "in_code", e.in_code, s.in_code) && ok
	ok = q.check_field(diffs, "in_from", e.in_from, s.in_from) && ok
	ok = q.check_field(diffs, "in_to", e.in_to, s.in_to) && ok

	rows, rok := doc_kinds(&s.doc, context.temp_allocator)
	prev, pok := doc_kinds(&s.prev, context.temp_allocator)
	ok = q.check_field(diffs, "doc_rows_known", true, rok && pok) && ok
	ok = q.check_list(diffs, "doc", e.doc, rows[:]) && ok
	ok = q.check_list(diffs, "prev_doc", e.prev_doc, prev[:]) && ok
	ok = q.check_field(diffs, "shift", e.shift, s.shift) && ok
	ok = q.check_field(diffs, "edit_f", e.edit_f, s.edit_f) && ok

	live, lok := read_table(&s.h, false, context.temp_allocator)
	stale, sok := read_table(&s.h, true, context.temp_allocator)
	ok = q.check_field(diffs, "tables_model_visible", true, lok && sok) && ok
	cur_line, cur_st := hl.highlighter_cursor(&s.h)
	cur_depth, cur_ok := depth_of(cur_st)
	ok = q.check_field(diffs, "cursor_model_visible", true, cur_ok) && ok

	cursor := int(cur_line)
	if MUTANT == "cursor" {
		cursor += 1
	}
	if MUTANT == "live" && len(live) > 1 {
		_ = pop(&live)
	}
	if MUTANT == "stale" && len(stale) > 0 {
		stale[0].v += 1
	}
	ok = q.check_list(diffs, "live", e.live, live[:]) && ok
	ok = q.check_list(diffs, "stale", e.stale, stale[:]) && ok
	ok = q.check_field(diffs, "changed", e.changed, int(hl.highlighter_changed_through(&s.h))) && ok
	ok = q.check_field(diffs, "cursor", e.cursor, cursor) && ok
	ok = q.check_field(diffs, "cstate", e.cstate, cur_depth) && ok
	ok = q.check_field(diffs, "requested", e.requested, int(s.h.requested)) && ok
	ok = q.check_field(diffs, "furthest", e.furthest, int(hl.highlighter_furthest(&s.h))) && ok
	ok = q.check_field(diffs, "approx", e.approx, s.h.approximate) && ok

	// The bookmark: its line (-1 when none) and its model-visible state.
	mark_line, mark_depth := -1, 0
	mline, mst, mok := hl.highlighter_bookmark(&s.h)
	if mok {
		d, dok := depth_of(mst)
		mark_line, mark_depth = int(mline), d
		ok = q.check_field(diffs, "bookmark_model_visible", true, dok) && ok
	}
	if MUTANT == "mark" {
		mark_line += 1
	}
	ok = q.check_field(diffs, "mark", e.mark, mark_line) && ok
	ok = q.check_field(diffs, "mark_st", e.mark_st, mark_depth) && ok
	ok = q.check_field(diffs, "pre_mark", e.pre_mark, s.pre_mark) && ok

	ok = q.check_list(diffs, "ret_states", e.ret_states, s.ret_states[:]) && ok
	ok = q.check_field(diffs, "ret_exact", e.ret_exact, s.ret_exact) && ok
	ok = q.check_field(diffs, "ret_from", e.ret_from, s.ret_from) && ok
	ok = q.check_field(diffs, "pending", e.pending, s.pending) && ok
	ok = q.check_field(diffs, "work", e.work, s.work) && ok
	ok = q.check_list(diffs, "pre_live", e.pre_live, s.pre_live[:]) && ok
	ok = q.check_list(diffs, "pre_stale", e.pre_stale, s.pre_stale[:]) && ok
	ok = q.check_field(diffs, "pre_cursor", e.pre_cursor, s.pre_cursor) && ok
	ok = q.check_field(diffs, "pre_cstate", e.pre_cstate, s.pre_cstate) && ok
	ok = q.check_field(diffs, "pre_furthest", e.pre_furthest, s.pre_furthest) && ok
	ok = q.check_field(diffs, "pre_approx", e.pre_approx, s.pre_approx) && ok

	// Runner-level references, independent of the ITF state.
	full, fok := reference_states(&s.doc)
	defer destroy_states(&full)
	ok = q.check_field(diffs, "reference_fold", true, fok) && ok
	live_exact := true
	for i in 0 ..< hl.highlighter_checkpoint_count(&s.h) {
		line, st, found := hl.highlighter_checkpoint_at(&s.h, i)
		if !found || int(line) >= len(full) || int(line) % s.stride != 0 || !hl.state_equal(st, full[line]) {
			live_exact = false
		}
	}
	ok = q.check_field(diffs, "live_equals_fold", true, live_exact) && ok
	cursor_exact := int(cur_line) < len(full) && hl.state_equal(cur_st, full[cur_line])
	ok = q.check_field(diffs, "cursor_equals_fold", true, cursor_exact) && ok
	// The bookmark, when present, is the exact state at its row.
	mark_exact := !mok || (int(mline) < len(full) && hl.state_equal(mst, full[mline]))
	ok = q.check_field(diffs, "bookmark_equals_fold", true, mark_exact) && ok
	tokens_ok := s.tokens_ok
	if MUTANT == "tokens" && s.op == "request" && s.in_to > s.in_from {
		tokens_ok = false
	}
	ok = q.check_field(diffs, "batch_tokens_match_reference", true, tokens_ok) && ok
	ok = q.check_field(diffs, "batch_shape", true, s.batch_shape_ok) && ok
	// Sequential work of one action never exceeds the configured budget.
	ok = q.check_field(diffs, "work_within_budget", true, s.work >= 0 && s.work <= s.budget) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	delete(s.in_ins)
	delete(s.ret_states)
	delete(s.pre_live)
	delete(s.pre_stale)
	if s.ready {
		hl.highlighter_destroy(&s.h)
		document.document_destroy(&s.doc)
		document.document_destroy(&s.prev)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "highlight_incremental",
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
