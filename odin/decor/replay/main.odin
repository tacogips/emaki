package main

import "core:slice"

// Real Odin replay of odin/decor/decor.qnt ITF traces.
//
// Inputs come only from the decoded action fields (op, owner, input marks and
// formats, edit bytes, window, and for "init" the document tokens). The real
// document and decor store apply them: the document applies each edit first and
// only an accepted edit maps the store, exactly as a caller must. Nothing in the
// expected state is ever copied into the implementation. After every step the
// driver compares the actual text, revision, key presence, per-owner lists,
// canonical all-marks rows, resolved line rows, indexed viewport queries and the
// witness copies of the pre-state with the trace.
//
// The model's tokens are rendered here from a separate table (TOKEN_TEXT) and
// styles come from a separate catalog (mark_style / fmt_style); both mirror the
// header of decor.qnt. A style that matches no catalog entry reports -1.
//
// Memory: values decoded for a step live in the driver arena and are never
// retained. All persistent state uses context.allocator, which `run_cli` wraps in
// a tracking allocator. Scratch (text, observations) uses context.temp_allocator,
// freed at the start of the next step. A negative control runs before the
// driver: it proves the comparison rejects a wrong bias and a reversed owner
// order.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import decor ".."
import document "../../document"
import q "../../../vendor/raven/quint-odin"

OWNERS := [3]string{"z", "a", "ab"}
TOKEN_TEXT := [5]string{"a", "猫", "🙂", "\n", "é"}

RED :: decor.Rgba{1, 0, 0, 1}
BLUE :: decor.Rgba{0, 0, 1, 1}
GREEN :: decor.Rgba{0, 1, 0, 1}

// ---------------------------------------------------------------------------
// Catalogs (mirror the model's style ids)

mark_style :: proc(id: int) -> (s: decor.Mark_Style, ok: bool) {
	switch id {
	case 0:
		s.color = RED
	case 1:
		s.color = BLUE
		s.min_width = f32(4)
	case 2:
		s.weight = decor.Font_Weight.Bold
		s.opacity = f32(0.5)
	case 3:
		s.background = BLUE
		s.underline = decor.Underline{GREEN, 2}
		s.strike = RED
		s.font_style = decor.Font_Style.Italic
	case:
		return {}, false
	}
	return s, true
}

mark_style_id :: proc(st: decor.Mark_Style) -> int {
	for id in 0 ..< 4 {
		cat, _ := mark_style(id)
		if cat == st {
			return id
		}
	}
	return -1
}

fmt_style :: proc(id: int) -> (s: decor.Line_Format_Style, ok: bool) {
	switch id {
	case 0:
		s.color = RED
	case 1:
		s.gutter_marker = decor.Gutter_Marker{"▎", BLUE}
		s.bar_width = f32(2)
	case 2:
		s.gutter_marker = decor.Gutter_Marker{"", GREEN}
		s.opacity = f32(0)
		s.weight = decor.Font_Weight.Normal
	case:
		return {}, false
	}
	return s, true
}

fmt_style_id :: proc(st: decor.Line_Format_Style) -> int {
	for id in 0 ..< 3 {
		cat, _ := fmt_style(id)
		if cat == st {
			return id
		}
	}
	return -1
}

owner_index :: proc(name: string) -> int {
	for n, i in OWNERS {
		if n == name {
			return i
		}
	}
	return -1
}

render_tokens :: proc(toks: []int, a: mem.Allocator) -> (text: string, ok: bool) {
	b := strings.builder_make(a)
	for t in toks {
		if t < 0 || t >= len(TOKEN_TEXT) {
			return "", false
		}
		strings.write_string(&b, TOKEN_TEXT[t])
	}
	return strings.to_string(b), true
}

// ---------------------------------------------------------------------------
// Typed action and expected state, decoded by hand (reviewed adapters)

Mark_In :: struct {
	f, t, st: int,
}

Fmt_In :: struct {
	pos, st: int,
}

Action :: struct {
	op:       string,
	owner:    int,
	in_marks: []Mark_In,
	in_fmts:  []Fmt_In,
	ef, et:   int,
	ins:      []int,
	qlo, qhi: int,
	doc:      []int, // the initial document (init rows only)
}

Expected :: struct {
	op, status:                           string,
	owner, ef, et, qlo, qhi, rev:         int,
	doc:                                  []int,
	m_has, f_has, m_list, f_list:         []int,
	all_marks, lines:                     []int,
	q_spans, q_points, first_fmt:         []int,
	pre_rev:                              int,
	pre_doc:                              []int,
	pre_m_has, pre_f_has:                 []int,
	pre_m_list, pre_f_list:               []int,
	pre_fresh:                            bool,
}

VARS := []string {
	"op",
	"owner",
	"in_marks",
	"in_fmts",
	"ef",
	"et",
	"ins",
	"qlo",
	"qhi",
	"doc",
	"rev",
	"m_has",
	"m_list",
	"f_has",
	"f_list",
	"status",
	"all_marks",
	"lines",
	"q_spans",
	"q_points",
	"first_fmt",
	"pre_rev",
	"pre_doc",
	"pre_m_has",
	"pre_m_list",
	"pre_f_has",
	"pre_f_list",
	"pre_fresh",
}

rec_int :: proc(rec: q.Record, name: string) -> (int, q.Decode_Error) {
	return q.expect_int(q.field_value(rec, name), int)
}

decode_ints :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

// Booleans become 0/1 so lists compare with check_list.
decode_bools :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		b := q.expect_bool(item) or_return
		out[i] = 1 if b else 0
	}
	return out, nil
}

// List of {f, t, st} -> [f, t, st, ...] and list of {pos, st} -> [pos, st, ...].
decode_flat :: proc(v: q.Value, a: mem.Allocator, keys: []string) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	acc := make([dynamic]int, 0, 16, a)
	for item in list {
		rec := q.expect_record(item) or_return
		for k in keys {
			append(&acc, rec_int(rec, k) or_return)
		}
	}
	return acc[:], nil
}

// List of owner lists -> [len, entries..., len, entries...].
decode_nested :: proc(v: q.Value, a: mem.Allocator, keys: []string) -> (out: []int, err: q.Decode_Error) {
	outer := q.expect_list(v) or_return
	acc := make([dynamic]int, 0, 16, a)
	for lst in outer {
		items := q.expect_list(lst) or_return
		append(&acc, len(items))
		for item in items {
			rec := q.expect_record(item) or_return
			for k in keys {
				append(&acc, rec_int(rec, k) or_return)
			}
		}
	}
	return acc[:], nil
}

MARK_KEYS := []string{"f", "t", "st"}
FMT_KEYS := []string{"pos", "st"}
ROW_KEYS := []string{"o", "f", "t", "st"}
LINE_KEYS := []string{"line", "st"}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.owner = q.expect_int(q.field_value(row, "owner"), int) or_return
	r.ef = q.expect_int(q.field_value(row, "ef"), int) or_return
	r.et = q.expect_int(q.field_value(row, "et"), int) or_return
	r.qlo = q.expect_int(q.field_value(row, "qlo"), int) or_return
	r.qhi = q.expect_int(q.field_value(row, "qhi"), int) or_return
	r.ins = decode_ints(q.field_value(row, "ins"), a) or_return
	r.doc = decode_ints(q.field_value(row, "doc"), a) or_return

	marks := q.expect_list(q.field_value(row, "in_marks")) or_return
	r.in_marks = q.alloc_slice(Mark_In, len(marks), a) or_return
	for item, i in marks {
		rec := q.expect_record(item) or_return
		r.in_marks[i] = Mark_In{rec_int(rec, "f") or_return, rec_int(rec, "t") or_return, rec_int(rec, "st") or_return}
	}
	fmts := q.expect_list(q.field_value(row, "in_fmts")) or_return
	r.in_fmts = q.alloc_slice(Fmt_In, len(fmts), a) or_return
	for item, i in fmts {
		rec := q.expect_record(item) or_return
		r.in_fmts[i] = Fmt_In{rec_int(rec, "pos") or_return, rec_int(rec, "st") or_return}
	}
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.status = q.expect_string(q.field_value(row, "status")) or_return
	r.owner = q.expect_int(q.field_value(row, "owner"), int) or_return
	r.ef = q.expect_int(q.field_value(row, "ef"), int) or_return
	r.et = q.expect_int(q.field_value(row, "et"), int) or_return
	r.qlo = q.expect_int(q.field_value(row, "qlo"), int) or_return
	r.qhi = q.expect_int(q.field_value(row, "qhi"), int) or_return
	r.rev = q.expect_int(q.field_value(row, "rev"), int) or_return
	r.doc = decode_ints(q.field_value(row, "doc"), a) or_return
	r.m_has = decode_bools(q.field_value(row, "m_has"), a) or_return
	r.f_has = decode_bools(q.field_value(row, "f_has"), a) or_return
	r.m_list = decode_nested(q.field_value(row, "m_list"), a, MARK_KEYS) or_return
	r.f_list = decode_nested(q.field_value(row, "f_list"), a, FMT_KEYS) or_return
	r.all_marks = decode_flat(q.field_value(row, "all_marks"), a, ROW_KEYS) or_return
	r.lines = decode_flat(q.field_value(row, "lines"), a, LINE_KEYS) or_return
	r.q_spans = decode_ints(q.field_value(row, "q_spans"), a) or_return
	r.q_points = decode_ints(q.field_value(row, "q_points"), a) or_return
	r.first_fmt = decode_ints(q.field_value(row, "first_fmt"), a) or_return
	r.pre_rev = q.expect_int(q.field_value(row, "pre_rev"), int) or_return
	r.pre_doc = decode_ints(q.field_value(row, "pre_doc"), a) or_return
	r.pre_m_has = decode_bools(q.field_value(row, "pre_m_has"), a) or_return
	r.pre_f_has = decode_bools(q.field_value(row, "pre_f_has"), a) or_return
	r.pre_m_list = decode_nested(q.field_value(row, "pre_m_list"), a, MARK_KEYS) or_return
	r.pre_f_list = decode_nested(q.field_value(row, "pre_f_list"), a, FMT_KEYS) or_return
	r.pre_fresh = q.expect_bool(q.field_value(row, "pre_fresh")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Observation of the real implementation

// Everything flat, as ints, so lists compare with check_list.
Observed :: struct {
	rev:                    int,
	doc_text:               string,
	m_has, f_has:           []int,
	m_list, f_list:         []int,
	fresh:                  bool,
}

State :: struct {
	doc:    document.Document,
	store:  decor.Decor_Store,
	idx:    decor.Decor_Index,
	ready:  bool,
	gen:    u64,
	op:     string, // static literal
	status: string, // static literal
	spans:  [dynamic]uint,
	points: [dynamic]uint,
	pre:    Observed, // owned by context.allocator
}

observe :: proc(s: ^State, a: mem.Allocator) -> Observed {
	o: Observed
	o.rev = int(s.store.revision)
	o.doc_text = strings.clone(document.document_text(&s.doc), a)
	h1 := make([dynamic]int, 0, 3, a)
	h2 := make([dynamic]int, 0, 3, a)
	l1 := make([dynamic]int, 0, 16, a)
	l2 := make([dynamic]int, 0, 16, a)
	n := document.document_len(&s.doc)
	o.fresh = true
	for owner in OWNERS {
		append(&h1, 1 if decor.store_has_marks_owner(&s.store, owner) else 0)
		append(&h2, 1 if decor.store_has_formats_owner(&s.store, owner) else 0)
		ms, _ := decor.store_owner_marks(&s.store, owner)
		append(&l1, len(ms))
		for m in ms {
			append(&l1, int(m.from), int(m.to), mark_style_id(m.style))
			if m.from > m.to || m.to > n {
				o.fresh = false
			}
		}
		fs, _ := decor.store_owner_formats(&s.store, owner)
		append(&l2, len(fs))
		for f in fs {
			append(&l2, int(f.pos), fmt_style_id(f.style))
			if f.pos > n {
				o.fresh = false
			}
		}
	}
	o.m_has = h1[:]
	o.f_has = h2[:]
	o.m_list = l1[:]
	o.f_list = l2[:]
	return o
}

observed_clone :: proc(o: Observed) -> Observed {
	return Observed {
		rev      = o.rev,
		doc_text = strings.clone(o.doc_text),
		m_has    = slice.clone(o.m_has, context.allocator) or_else nil,
		f_has    = slice.clone(o.f_has, context.allocator) or_else nil,
		m_list   = slice.clone(o.m_list, context.allocator) or_else nil,
		f_list   = slice.clone(o.f_list, context.allocator) or_else nil,
		fresh    = o.fresh,
	}
}

observed_destroy :: proc(o: ^Observed) {
	delete(o.doc_text)
	delete(o.m_has)
	delete(o.f_has)
	delete(o.m_list)
	delete(o.f_list)
	o^ = {}
}

// Canonical all-marks rows [owner, from, to, style, ...] from the real iterator.
marks_rows :: proc(store: ^decor.Decor_Store, a: mem.Allocator) -> []int {
	out := make([dynamic]int, 0, 16, a)
	it := decor.store_marks_iter(store)
	for {
		owner, m, ok := decor.mark_iter_next(&it)
		if !ok {
			break
		}
		append(&out, owner_index(owner), int(m.from), int(m.to), mark_style_id(m.style))
	}
	return out[:]
}

// check_marks is the one comparison used for all-marks rows, by the driver and
// by the negative control.
check_marks :: proc(diffs: ^[dynamic]q.Field_Diff, expected, actual: []int) -> bool {
	return q.check_list(diffs, "all_marks", expected, actual)
}

// ---------------------------------------------------------------------------
// Implementation steps

refresh :: proc(s: ^State, lo, hi: int) -> bool {
	if lo < 0 || hi < 0 {
		return false
	}
	if decor.index_prepare(&s.idx, &s.store, &s.doc, s.gen) != .None {
		return false
	}
	if decor.index_query_spans(&s.idx, &s.store, &s.doc, s.gen, uint(lo), uint(hi), &s.spans) != .None {
		return false
	}
	return decor.index_query_points(&s.idx, &s.store, &s.doc, s.gen, uint(lo), uint(hi), true, &s.points) == .None
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	text, ok := render_tokens(a.doc, context.temp_allocator)
	if !ok {
		return false
	}
	if document.document_init(&s.doc, text, context.allocator) != .None {
		return false
	}
	if decor.store_init(&s.store, context.allocator) != .None {
		document.document_destroy(&s.doc)
		return false
	}
	decor.index_init(&s.idx, context.allocator)
	s.spans = make([dynamic]uint, 0, 8)
	s.points = make([dynamic]uint, 0, 8)
	s.ready = true
	s.gen = 1
	s.op = "init"
	s.status = "ok"
	s.pre = observe(s, context.allocator)
	return refresh(s, a.qlo, a.qhi)
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	free_all(context.temp_allocator)
	observed_destroy(&s.pre)
	s.pre = observed_clone(observe(s, context.temp_allocator))
	n := document.document_len(&s.doc)
	switch a.op {
	case "set_marks":
		if a.owner < 0 || a.owner >= len(OWNERS) {
			return false
		}
		marks := make([]decor.Mark, len(a.in_marks), context.temp_allocator)
		for m, i in a.in_marks {
			st, ok := mark_style(m.st)
			if !ok || m.f < 0 || m.t < 0 {
				return false
			}
			marks[i] = decor.Mark{uint(m.f), uint(m.t), st}
		}
		if decor.store_set_marks(&s.store, OWNERS[a.owner], marks, n) != .None {
			return false
		}
		s.op = "set_marks"
		s.status = "ok"
	case "set_fmts":
		if a.owner < 0 || a.owner >= len(OWNERS) {
			return false
		}
		fmts := make([]decor.Line_Format, len(a.in_fmts), context.temp_allocator)
		for f, i in a.in_fmts {
			st, ok := fmt_style(f.st)
			if !ok || f.pos < 0 {
				return false
			}
			fmts[i] = decor.Line_Format{uint(f.pos), st}
		}
		if decor.store_set_line_formats(&s.store, OWNERS[a.owner], fmts, n) != .None {
			return false
		}
		s.op = "set_fmts"
		s.status = "ok"
	case "clear_marks", "clear_fmts":
		if a.owner < 0 || a.owner >= len(OWNERS) {
			return false
		}
		before := s.store.revision
		err: decor.Error
		if a.op == "clear_marks" {
			err = decor.store_clear_marks(&s.store, OWNERS[a.owner])
			s.op = "clear_marks"
		} else {
			err = decor.store_clear_line_formats(&s.store, OWNERS[a.owner])
			s.op = "clear_fmts"
		}
		if err != .None {
			return false
		}
		s.status = "ok" if s.store.revision != before else "noop"
	case "edit":
		text, ok := render_tokens(a.ins, context.temp_allocator)
		if !ok || a.ef < 0 || a.et < 0 {
			return false
		}
		e := document.Edit{uint(a.ef), uint(a.et), text}
		applied, derr := document.document_apply_edit(&s.doc, e)
		if derr != .None {
			return false
		}
		s.op = "edit"
		if applied {
			// Only an accepted edit maps the store, in old coordinates.
			if decor.store_map_through_edit(&s.store, e) != .None {
				return false
			}
			s.status = "ok"
		} else {
			s.status = "rejected"
		}
	case "reset":
		text, ok := render_tokens(a.ins, context.temp_allocator)
		if !ok {
			return false
		}
		document.document_destroy(&s.doc)
		if document.document_init(&s.doc, text, context.allocator) != .None {
			return false
		}
		s.op = "reset"
		s.status = "ok"
	case:
		return false // unknown input
	}
	s.gen += 1 // the document may have changed: new generation
	return refresh(s, a.qlo, a.qhi)
}

// ---------------------------------------------------------------------------
// Comparison

ordinals :: proc(src: [dynamic]uint, a: mem.Allocator) -> []int {
	out := make([]int, len(src), a)
	for v, i in src {
		out[i] = int(v)
	}
	return out
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ta := context.temp_allocator
	o := observe(s, ta)
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "status", e.status, s.status) && ok
	ok = q.check_field(diffs, "rev", e.rev, o.rev) && ok
	want_text, tok := render_tokens(e.doc, ta)
	ok = tok && ok
	ok = q.check_field(diffs, "doc", want_text, o.doc_text) && ok
	ok = q.check_list(diffs, "m_has", e.m_has, o.m_has) && ok
	ok = q.check_list(diffs, "f_has", e.f_has, o.f_has) && ok
	ok = q.check_list(diffs, "m_list", e.m_list, o.m_list) && ok
	ok = q.check_list(diffs, "f_list", e.f_list, o.f_list) && ok
	ok = check_marks(diffs, e.all_marks, marks_rows(&s.store, ta)) && ok

	// Resolved rows [line, style, ...] with independent marker strings.
	res, rerr := decor.store_resolve_line_formats(&s.store, &s.doc, ta)
	ok = rerr == .None && ok
	lines := make([dynamic]int, 0, 16, ta)
	for row in res.rows {
		append(&lines, int(row.line), fmt_style_id(row.style))
	}
	ok = q.check_list(diffs, "lines", e.lines, lines[:]) && ok

	// Indexed viewport queries and the first whole format on every line.
	ok = q.check_list(diffs, "q_spans", e.q_spans, ordinals(s.spans, ta)) && ok
	ok = q.check_list(diffs, "q_points", e.q_points, ordinals(s.points, ta)) && ok
	first := make([dynamic]int, 0, 8, ta)
	for line in 0 ..< document.document_line_count(&s.doc) {
		hit, found, ferr := decor.index_line_format(&s.idx, &s.store, &s.doc, s.gen, line)
		ok = ferr == .None && ok
		append(&first, int(hit.ordinal) if found else -1)
	}
	ok = q.check_list(diffs, "first_fmt", e.first_fmt, first[:]) && ok

	// Witness copies of the pre-state captured from the real implementation.
	pre_text, pok := render_tokens(e.pre_doc, ta)
	ok = pok && ok
	ok = q.check_field(diffs, "pre_rev", e.pre_rev, s.pre.rev) && ok
	ok = q.check_field(diffs, "pre_doc", pre_text, s.pre.doc_text) && ok
	ok = q.check_list(diffs, "pre_m_has", e.pre_m_has, s.pre.m_has) && ok
	ok = q.check_list(diffs, "pre_f_has", e.pre_f_has, s.pre.f_has) && ok
	ok = q.check_list(diffs, "pre_m_list", e.pre_m_list, s.pre.m_list) && ok
	ok = q.check_list(diffs, "pre_f_list", e.pre_f_list, s.pre.f_list) && ok
	ok = q.check_field(diffs, "pre_fresh", e.pre_fresh, s.pre.fresh) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	if s.ready {
		decor.index_destroy(&s.idx)
		decor.store_destroy(&s.store)
		document.document_destroy(&s.doc)
	}
	delete(s.spans)
	delete(s.points)
	observed_destroy(&s.pre)
	s^ = {}
}

// ---------------------------------------------------------------------------
// Negative control

// negative_control runs a real edit and confirms that the all-marks comparison
// accepts the true rows and rejects both a wrong bias (start Before, end After)
// and a reversed owner order. A comparison that cannot tell them apart would let
// those bugs through the replay.
negative_control :: proc() -> bool {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	doc: document.Document
	if document.document_init(&doc, "a猫🙂\nb") != .None {
		return false
	}
	store: decor.Decor_Store
	if decor.store_init(&store) != .None {
		return false
	}
	st, _ := mark_style(0)
	_ = decor.store_set_marks(&store, OWNERS[0], []decor.Mark{{1, 4, st}}, 10) // "z"
	_ = decor.store_set_marks(&store, OWNERS[1], []decor.Mark{{1, 4, st}}, 10) // "a"
	e := document.Edit{1, 1, "🙂"}
	applied, _ := document.document_apply_edit(&doc, e)
	if !applied || decor.store_map_through_edit(&store, e) != .None {
		return false
	}
	actual := marks_rows(&store, context.temp_allocator)
	good := []int{1, 5, 8, 0, 0, 5, 8, 0} // "a" first, then "z"; start After, end Before
	wrong_bias := []int{1, 1, 8, 0, 0, 1, 8, 0}
	reversed := []int{0, 5, 8, 0, 1, 5, 8, 0}
	diffs: [dynamic]q.Field_Diff
	accepts_good := check_marks(&diffs, good, actual)
	rejects_bias := !check_marks(&diffs, wrong_bias, actual)
	rejects_order := !check_marks(&diffs, reversed, actual)
	return accepts_good && rejects_bias && rejects_order
}

main :: proc() {
	if !negative_control() {
		fmt.eprintln("decor replay: negative control failed to detect a wrong bias or reversed owner order")
		os.exit(2)
	}
	driver := q.Driver(State, Expected, Action) {
		name            = "decor",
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
