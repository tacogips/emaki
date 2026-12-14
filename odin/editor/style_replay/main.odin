package main

// Independent real-engine replay of odin/editor/styles.qnt ITF traces.
//
// Each trace gets a fresh editor.Engine built from the decoded `init` language.
// The only inputs are the decoded action fields; nothing from the expected state
// ever initializes or repairs the engine. Before every step the actual pre-state
// is captured from the engine, the action is dispatched through the public
// operations, and the post-state is derived from engine queries only (bytes ->
// scalar IDs, history views, the decoration store, the transition, the last
// token request). Unknown operations or inputs are rejected.
//
// Memory: values decoded for a step live in the driver's per-step arena. The
// engine, the retained pre-snapshot and the cached request live on
// context.allocator, which run_cli wraps in a tracking allocator. Each batch is
// released right after its tokens are copied; cleanup releases everything.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import editor ".."
import decor "../../decor"
import document "../../document"
import hl "../../highlight"
import q "../../../vendor/raven/quint-odin"

// ---------------------------------------------------------------------------
// Scalar IDs: 0 = "a", 1 = LF, 2 = "é" (C3 A9), 3 = "/", 4 = "*". Else -1.

ids_from_text :: proc(s: string, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, len(s), allocator)
	i := 0
	for i < len(s) {
		switch {
		case s[i] == 'a':
			append(&out, 0)
			i += 1
		case s[i] == '\n':
			append(&out, 1)
			i += 1
		case s[i] == 0xC3 && i + 1 < len(s) && s[i + 1] == 0xA9:
			append(&out, 2)
			i += 2
		case s[i] == '/':
			append(&out, 3)
			i += 1
		case s[i] == '*':
			append(&out, 4)
			i += 1
		case:
			append(&out, -1)
			i += 1
		}
	}
	return out
}

// Builds the UTF-8 text of `ids`; ok is false for an ID outside 0..4.
text_from_ids :: proc(ids: []int, allocator: mem.Allocator) -> (text: string, ok: bool) {
	buf := make([dynamic]u8, 0, len(ids) * 2, allocator)
	for id in ids {
		switch id {
		case 0:
			append(&buf, 'a')
		case 1:
			append(&buf, '\n')
		case 2:
			append(&buf, 0xC3, 0xA9)
		case 3:
			append(&buf, '/')
		case 4:
			append(&buf, '*')
		case:
			delete(buf)
			return "", false
		}
	}
	if len(buf) == 0 {
		delete(buf)
		return "", true
	}
	return string(buf[:]), true
}

// ---------------------------------------------------------------------------
// Snapshots: the engine state in the model's terms.

Snap :: struct {
	text:   [dynamic]int,
	base:   [dynamic]int,
	sa:     int,
	sh:     int,
	dirty:  bool,
	ro:     bool,
	done:   [dynamic]string, // one canonical key per entry, oldest first
	undone: [dynamic]string,
	rev:    int,
	lang:   int,
	marks:  [dynamic]string, // one canonical string per owner, ascending
	fmts:   [dynamic]string,
	drev:   int,
	tkind:  int,
	toldr:  int,
	tnewr:  int,
	tfirst: int,
	tlast:  int,
	tdelta: int,
	tk:     [dynamic]string, // last request, one canonical string per row
	tf:     int,
}

entry_key :: proc(before, after: []int, bsa, bsh, asa, ash: int, allocator: mem.Allocator) -> string {
	return fmt.aprintf("%v|%v|%d|%d|%d|%d", before, after, bsa, bsh, asa, ash, allocator = allocator)
}

stack_keys :: proc(h: ^document.History, done: bool, allocator: mem.Allocator) -> [dynamic]string {
	out := make([dynamic]string, 0, 4, allocator)
	depth := document.history_undo_depth(h) if done else document.history_redo_depth(h)
	for i in 0 ..< depth {
		view: document.History_Entry_View
		ok: bool
		if done {
			view, ok = document.history_undo_at(h, i)
		} else {
			view, ok = document.history_redo_at(h, i)
		}
		if !ok {
			append(&out, fmt.aprintf("<missing>", allocator = allocator))
			continue
		}
		b := ids_from_text(view.before_doc, context.temp_allocator)
		a := ids_from_text(view.after_doc, context.temp_allocator)
		append(
			&out,
			entry_key(
				b[:],
				a[:],
				int(view.before_sel.anchor),
				int(view.before_sel.head),
				int(view.after_sel.anchor),
				int(view.after_sel.head),
				allocator,
			),
		)
	}
	return out
}

// Canonical owner strings "<key>[from-to-w,...]" and "<key>[pos,...]" in the
// store's own table order. Empty owners are visible here, unlike the ordinal API.
marks_keys :: proc(s: ^decor.Decor_Store, allocator: mem.Allocator) -> [dynamic]string {
	out := make([dynamic]string, 0, 2, allocator)
	for o in s.marks {
		b: strings.Builder
		strings.builder_init(&b, context.temp_allocator)
		for m, i in o.marks {
			if i > 0 {
				strings.write_byte(&b, ',')
			}
			_, has_w := m.style.min_width.?
			fmt.sbprintf(&b, "%d-%d-%v", m.from, m.to, has_w)
		}
		append(&out, fmt.aprintf("%s[%s]", string(o.key), strings.to_string(b), allocator = allocator))
	}
	return out
}

fmts_keys :: proc(s: ^decor.Decor_Store, allocator: mem.Allocator) -> [dynamic]string {
	out := make([dynamic]string, 0, 2, allocator)
	for o in s.formats {
		b: strings.Builder
		strings.builder_init(&b, context.temp_allocator)
		for f, i in o.formats {
			if i > 0 {
				strings.write_byte(&b, ',')
			}
			fmt.sbprintf(&b, "%d", f.pos)
		}
		append(&out, fmt.aprintf("%s[%s]", string(o.key), strings.to_string(b), allocator = allocator))
	}
	return out
}

TAG_COMMENT_CODE :: 0
TAG_VARIABLE_CODE :: 1
TAG_OPERATOR_CODE :: 2
TAG_OTHER_CODE :: 9

tag_code :: proc(tag: string) -> int {
	switch tag {
	case hl.TAG_COMMENT:
		return TAG_COMMENT_CODE
	case hl.TAG_VARIABLE:
		return TAG_VARIABLE_CODE
	case hl.TAG_OPERATOR:
		return TAG_OPERATOR_CODE
	}
	return TAG_OTHER_CODE
}

// Retained result of the last request (copied out of the batch).
Request :: struct {
	rows:  [dynamic]string,
	first: int,
}

request_destroy :: proc(r: ^Request) {
	for s in r.rows {
		delete(s)
	}
	delete(r.rows)
	r^ = {}
}

snapshot :: proc(e: ^editor.Engine, req: ^Request, allocator: mem.Allocator) -> Snap {
	s: Snap
	s.text = ids_from_text(editor.engine_text(e), allocator)
	s.base = ids_from_text(editor.engine_clean_baseline(e), allocator)
	sel := editor.engine_selection(e)
	s.sa = int(sel.anchor)
	s.sh = int(sel.head)
	s.dirty = editor.engine_is_dirty(e)
	s.ro = editor.engine_is_read_only(e)
	s.done = stack_keys(editor.engine_history(e), true, allocator)
	s.undone = stack_keys(editor.engine_history(e), false, allocator)
	s.rev = int(editor.engine_revision(e))
	#partial switch editor.engine_language(e) {
	case .PlainText: s.lang = 0
	case .Rust:      s.lang = 1
	case:            s.lang = -1 // not representable in the bounded model
	}
	store := editor.engine_decor(e)
	s.marks = marks_keys(store, allocator)
	s.fmts = fmts_keys(store, allocator)
	s.drev = int(decor.store_revision(store))
	tr := editor.engine_transition(e)
	s.tkind = int(tr.kind)
	s.toldr = int(tr.old_revision)
	s.tnewr = int(tr.new_revision)
	s.tfirst = int(tr.first_line)
	s.tlast = int(tr.last_line)
	s.tdelta = tr.line_delta
	s.tk = make([dynamic]string, 0, len(req.rows), allocator)
	for r in req.rows {
		append(&s.tk, strings.clone(r, allocator))
	}
	s.tf = req.first
	return s
}

snap_destroy :: proc(s: ^Snap) {
	delete(s.text)
	delete(s.base)
	for k in s.done {
		delete(k)
	}
	for k in s.undone {
		delete(k)
	}
	for k in s.marks {
		delete(k)
	}
	for k in s.fmts {
		delete(k)
	}
	for k in s.tk {
		delete(k)
	}
	delete(s.done)
	delete(s.undone)
	delete(s.marks)
	delete(s.fmts)
	delete(s.tk)
	s^ = {}
}

// ---------------------------------------------------------------------------
// Typed action and expected state, decoded by hand (reviewed adapters).

Action :: struct {
	op:  string,
	ev:  int,
	rec: bool,
	f:   int,
	t:   int,
	ins: []int,
	na:  int,
	nh:  int,
	k:   int,
	w:   bool,
	cnt: int,
	lg:  int,
	rf:  int,
	rt:  int,
}

Exp_S :: struct {
	text:   []int,
	sa:     int,
	sh:     int,
	base:   []int,
	dirty:  bool,
	ro:     bool,
	done:   []string,
	undone: []string,
	rev:    int,
	lang:   int,
	marks:  []string,
	fmts:   []string,
	drev:   int,
	tkind:  int,
	toldr:  int,
	tnewr:  int,
	tfirst: int,
	tlast:  int,
	tdelta: int,
	tk:     []string,
	tf:     int,
}

Expected :: struct {
	action: Action,
	st:     Exp_S,
	pre:    Exp_S,
	ok:     bool,
}

VARS := []string{"op", "ev", "rec", "f", "t", "ins", "na", "nh", "k", "w", "cnt", "lg", "rf", "rt", "st", "pre", "ok"}
S_FIELDS := []string {
	"text",
	"sa",
	"sh",
	"base",
	"dirty",
	"ro",
	"done",
	"undone",
	"rev",
	"lang",
	"marks",
	"fmts",
	"drev",
	"tr",
	"tk",
	"tf",
}
ENTRY_FIELDS := []string{"bt", "at", "bsa", "bsh", "asa", "ash"}
MK_FIELDS := []string{"f", "t", "w"}
MO_FIELDS := []string{"k", "ms"}
FO_FIELDS := []string{"k", "ps"}
TR_FIELDS := []string{"kind", "oldr", "newr", "first", "last", "delta"}

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_entries :: proc(v: q.Value, a: mem.Allocator) -> (out: []string, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(string, len(list), a) or_return
	for item, i in list {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, ENTRY_FIELDS) or_return
		bt := decode_int_list(q.field_value(rec, "bt"), a) or_return
		at := decode_int_list(q.field_value(rec, "at"), a) or_return
		bsa := q.expect_int(q.field_value(rec, "bsa"), int) or_return
		bsh := q.expect_int(q.field_value(rec, "bsh"), int) or_return
		asa := q.expect_int(q.field_value(rec, "asa"), int) or_return
		ash := q.expect_int(q.field_value(rec, "ash"), int) or_return
		out[i] = entry_key(bt, at, bsa, bsh, asa, ash, a)
	}
	return out, nil
}

// One canonical string per owner, identical to marks_keys.
decode_marks :: proc(v: q.Value, a: mem.Allocator) -> (out: []string, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(string, len(list), a) or_return
	for item, i in list {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, MO_FIELDS) or_return
		k := q.expect_int(q.field_value(rec, "k"), int) or_return
		ms := q.expect_list(q.field_value(rec, "ms")) or_return
		b: strings.Builder
		strings.builder_init(&b, context.temp_allocator)
		for mv, j in ms {
			mr := q.expect_record(mv) or_return
			q.require_exact_fields(mr, MK_FIELDS) or_return
			f := q.expect_int(q.field_value(mr, "f"), int) or_return
			t := q.expect_int(q.field_value(mr, "t"), int) or_return
			w := q.expect_bool(q.field_value(mr, "w")) or_return
			if j > 0 {
				strings.write_byte(&b, ',')
			}
			fmt.sbprintf(&b, "%d-%d-%v", f, t, w)
		}
		out[i] = fmt.aprintf("%d[%s]", k, strings.to_string(b), allocator = a)
	}
	return out, nil
}

decode_fmts :: proc(v: q.Value, a: mem.Allocator) -> (out: []string, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(string, len(list), a) or_return
	for item, i in list {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, FO_FIELDS) or_return
		k := q.expect_int(q.field_value(rec, "k"), int) or_return
		ps := decode_int_list(q.field_value(rec, "ps"), a) or_return
		b: strings.Builder
		strings.builder_init(&b, context.temp_allocator)
		for p, j in ps {
			if j > 0 {
				strings.write_byte(&b, ',')
			}
			fmt.sbprintf(&b, "%d", p)
		}
		out[i] = fmt.aprintf("%d[%s]", k, strings.to_string(b), allocator = a)
	}
	return out, nil
}

decode_tokens :: proc(v: q.Value, a: mem.Allocator) -> (out: []string, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(string, len(list), a) or_return
	for item, i in list {
		row := decode_int_list(item, a) or_return
		out[i] = fmt.aprintf("%v", row, allocator = a)
	}
	return out, nil
}

decode_snap :: proc(v: q.Value, a: mem.Allocator) -> (s: Exp_S, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	s.text = decode_int_list(q.field_value(rec, "text"), a) or_return
	s.sa = q.expect_int(q.field_value(rec, "sa"), int) or_return
	s.sh = q.expect_int(q.field_value(rec, "sh"), int) or_return
	s.base = decode_int_list(q.field_value(rec, "base"), a) or_return
	s.dirty = q.expect_bool(q.field_value(rec, "dirty")) or_return
	s.ro = q.expect_bool(q.field_value(rec, "ro")) or_return
	s.done = decode_entries(q.field_value(rec, "done"), a) or_return
	s.undone = decode_entries(q.field_value(rec, "undone"), a) or_return
	s.rev = q.expect_int(q.field_value(rec, "rev"), int) or_return
	s.lang = q.expect_int(q.field_value(rec, "lang"), int) or_return
	s.marks = decode_marks(q.field_value(rec, "marks"), a) or_return
	s.fmts = decode_fmts(q.field_value(rec, "fmts"), a) or_return
	s.drev = q.expect_int(q.field_value(rec, "drev"), int) or_return
	tr := q.expect_record(q.field_value(rec, "tr")) or_return
	q.require_exact_fields(tr, TR_FIELDS) or_return
	s.tkind = q.expect_int(q.field_value(tr, "kind"), int) or_return
	s.toldr = q.expect_int(q.field_value(tr, "oldr"), int) or_return
	s.tnewr = q.expect_int(q.field_value(tr, "newr"), int) or_return
	s.tfirst = q.expect_int(q.field_value(tr, "first"), int) or_return
	s.tlast = q.expect_int(q.field_value(tr, "last"), int) or_return
	s.tdelta = q.expect_int(q.field_value(tr, "delta"), int) or_return
	s.tk = decode_tokens(q.field_value(rec, "tk"), a) or_return
	s.tf = q.expect_int(q.field_value(rec, "tf"), int) or_return
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.ev = q.expect_int(q.field_value(row, "ev"), int) or_return
	r.rec = q.expect_bool(q.field_value(row, "rec")) or_return
	r.f = q.expect_int(q.field_value(row, "f"), int) or_return
	r.t = q.expect_int(q.field_value(row, "t"), int) or_return
	r.ins = decode_int_list(q.field_value(row, "ins"), a) or_return
	r.na = q.expect_int(q.field_value(row, "na"), int) or_return
	r.nh = q.expect_int(q.field_value(row, "nh"), int) or_return
	r.k = q.expect_int(q.field_value(row, "k"), int) or_return
	r.w = q.expect_bool(q.field_value(row, "w")) or_return
	r.cnt = q.expect_int(q.field_value(row, "cnt"), int) or_return
	r.lg = q.expect_int(q.field_value(row, "lg"), int) or_return
	r.rf = q.expect_int(q.field_value(row, "rf"), int) or_return
	r.rt = q.expect_int(q.field_value(row, "rt"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_snap(q.field_value(row, "st"), a) or_return
	r.pre = decode_snap(q.field_value(row, "pre"), a) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	e:     editor.Engine,
	ready: bool,
	op:    string, // the op the engine just executed (a literal from the dispatch table)
	ok:    bool, // status derived from the engine's own return value
	pre:   Snap, // captured from the engine before dispatch
	req:   Request, // last token request, copied out of its batch
}

valid_ints :: proc(a: Action) -> bool {
	if a.ev < 0 || a.ev > 5 || a.f < 0 || a.f > 13 || a.t < 0 || a.t > 13 {
		return false
	}
	if a.na < 0 || a.na > 13 || a.nh < 0 || a.nh > 13 || len(a.ins) > 6 {
		return false
	}
	return a.k >= 0 && a.k <= 1 && a.cnt >= 0 && a.cnt <= 2 && a.lg >= 0 && a.lg <= 1 && a.rf >= 0 && a.rf <= 8 && a.rt >= 0 && a.rt <= 8
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	zero := a.ev == 0 && !a.rec && a.f == 0 && a.t == 0 && len(a.ins) == 0 && a.na == 0 && a.nh == 0
	zero = zero && a.k == 0 && !a.w && a.cnt == 0 && a.rf == 0 && a.rt == 0
	if a.op != "init" || !zero || a.lg < 0 || a.lg > 1 {
		return false
	}
	cfg := editor.config_default()
	cfg.language = .Rust if a.lg == 1 else .PlainText
	if editor.engine_init(&s.e, "", cfg, context.allocator) != .None {
		return false
	}
	s.ready = true
	s.op = "init"
	s.ok = true
	s.pre = snapshot(&s.e, &s.req, context.allocator)
	return true
}

owner_key :: proc(k: int) -> string {
	return fmt.tprintf("%d", k)
}

// Encodes a batch as one canonical string per row (from*1000 + to*10 + tag code).
copy_request :: proc(r: ^Request, b: ^hl.Batch) {
	request_destroy(r)
	r.rows = make([dynamic]string, 0, 4)
	r.first = int(b.first)
	rows := len(b.offsets) - 1 if len(b.offsets) > 0 else 0
	for i in 0 ..< rows {
		toks := hl.batch_line(b, uint(i))
		enc := make([dynamic]int, 0, len(toks), context.temp_allocator)
		for tok in toks {
			append(&enc, int(tok.from) * 1000 + int(tok.to) * 10 + tag_code(tok.tag))
		}
		append(&r.rows, fmt.aprintf("%v", enc[:]))
	}
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready || !valid_ints(a) {
		return false
	}
	text, text_ok := text_from_ids(a.ins, context.allocator)
	if !text_ok {
		return false
	}
	defer if len(text) > 0 {
		delete(text)
	}

	snap_destroy(&s.pre)
	s.pre = snapshot(&s.e, &s.req, context.allocator) // actual pre-state witness

	e := &s.e
	applied: bool
	err: editor.Error
	status := true
	switch a.op {
	case "replace":
		edit := document.Edit{uint(a.f), uint(a.t), text}
		sel := document.Selection{uint(a.na), uint(a.nh)}
		applied, err = editor.engine_apply_edit(e, edit, sel, document.User_Event(a.ev), a.rec)
		status = applied
	case "undo":
		applied, err = editor.engine_undo(e)
		status = applied
	case "redo":
		applied, err = editor.engine_redo(e)
		status = applied
	case "set_doc":
		err = editor.engine_set_doc(e, text)
	case "set_marks":
		marks := make([dynamic]decor.Mark, 0, a.cnt, context.temp_allocator)
		for _ in 0 ..< a.cnt {
			style := decor.Mark_Style{}
			if a.w {
				style.min_width = f32(1)
			}
			append(&marks, decor.Mark{from = uint(a.f), to = uint(a.t), style = style})
		}
		err = editor.engine_set_marks(e, owner_key(a.k), marks[:])
	case "set_fmts":
		fmts := make([dynamic]decor.Line_Format, 0, a.cnt, context.temp_allocator)
		for _ in 0 ..< a.cnt {
			append(&fmts, decor.Line_Format{pos = uint(a.f)})
		}
		err = editor.engine_set_line_formats(e, owner_key(a.k), fmts[:])
	case "clear_marks":
		err = editor.engine_clear_marks(e, owner_key(a.k))
	case "clear_fmts":
		err = editor.engine_clear_line_formats(e, owner_key(a.k))
	case "set_language":
		err = editor.engine_set_language(e, hl.Language_Id.Rust if a.lg == 1 else hl.Language_Id.PlainText)
	case "request":
		batch, rerr := editor.engine_tokens_for_lines(e, uint(a.rf), uint(a.rt))
		err = rerr
		if rerr == .None {
			// The model's domain is always exact: neither the batch nor the engine's
			// own status may report an approximation.
			status = !batch.approximate && !editor.engine_highlight_is_approximate(e)
			copy_request(&s.req, &batch)
		}
		hl.batch_destroy(&batch)
	case "catch_up":
		done, cerr := editor.engine_catch_up_highlight(e)
		err = cerr
		status = done && !editor.engine_highlight_is_approximate(e)
	case "set_read_only":
		editor.engine_set_read_only(e, a.rec)
	case:
		return false // unknown operation
	}
	if err != .None {
		return false // the model has no resource errors
	}
	s.op = op_literal(a.op) // static literal: never aliases the step arena
	s.ok = status
	return true
}

// Maps a decoded op name (already accepted by the dispatch switch) to the
// static literal with the same text, so State.op does not point into the
// step's decode arena.
op_literal :: proc(op: string) -> string {
	switch op {
	case "replace":
		return "replace"
	case "undo":
		return "undo"
	case "redo":
		return "redo"
	case "set_doc":
		return "set_doc"
	case "set_marks":
		return "set_marks"
	case "set_fmts":
		return "set_fmts"
	case "clear_marks":
		return "clear_marks"
	case "clear_fmts":
		return "clear_fmts"
	case "set_language":
		return "set_language"
	case "request":
		return "request"
	case "catch_up":
		return "catch_up"
	case "set_read_only":
		return "set_read_only"
	}
	return "" // unreachable: the dispatch switch rejected every other op
}

compare_snap :: proc(diffs: ^[dynamic]q.Field_Diff, prefix: string, e: Exp_S, a: Snap) -> bool {
	ok := true
	name :: proc(prefix, field: string) -> string {
		return fmt.tprintf("%s.%s", prefix, field)
	}
	ok = q.check_list(diffs, name(prefix, "text"), e.text, a.text[:]) && ok
	ok = q.check_field(diffs, name(prefix, "sa"), e.sa, a.sa) && ok
	ok = q.check_field(diffs, name(prefix, "sh"), e.sh, a.sh) && ok
	ok = q.check_list(diffs, name(prefix, "base"), e.base, a.base[:]) && ok
	ok = q.check_field(diffs, name(prefix, "dirty"), e.dirty, a.dirty) && ok
	ok = q.check_field(diffs, name(prefix, "ro"), e.ro, a.ro) && ok
	ok = q.check_list(diffs, name(prefix, "done"), e.done, a.done[:]) && ok
	ok = q.check_list(diffs, name(prefix, "undone"), e.undone, a.undone[:]) && ok
	ok = q.check_field(diffs, name(prefix, "rev"), e.rev, a.rev) && ok
	ok = q.check_field(diffs, name(prefix, "lang"), e.lang, a.lang) && ok
	ok = q.check_list(diffs, name(prefix, "marks"), e.marks, a.marks[:]) && ok
	ok = q.check_list(diffs, name(prefix, "fmts"), e.fmts, a.fmts[:]) && ok
	ok = q.check_field(diffs, name(prefix, "drev"), e.drev, a.drev) && ok
	ok = q.check_field(diffs, name(prefix, "tr.kind"), e.tkind, a.tkind) && ok
	ok = q.check_field(diffs, name(prefix, "tr.oldr"), e.toldr, a.toldr) && ok
	ok = q.check_field(diffs, name(prefix, "tr.newr"), e.tnewr, a.tnewr) && ok
	ok = q.check_field(diffs, name(prefix, "tr.first"), e.tfirst, a.tfirst) && ok
	ok = q.check_field(diffs, name(prefix, "tr.last"), e.tlast, a.tlast) && ok
	ok = q.check_field(diffs, name(prefix, "tr.delta"), e.tdelta, a.tdelta) && ok
	ok = q.check_list(diffs, name(prefix, "tk"), e.tk, a.tk[:]) && ok
	ok = q.check_field(diffs, name(prefix, "tf"), e.tf, a.tf) && ok
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "ok", e.ok, s.ok) && ok
	actual := snapshot(&s.e, &s.req, context.temp_allocator)
	ok = compare_snap(diffs, "st", e.st, actual) && ok
	ok = compare_snap(diffs, "pre", e.pre, s.pre) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	snap_destroy(&s.pre)
	request_destroy(&s.req)
	if s.ready {
		editor.engine_destroy(&s.e)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "styles",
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
