package main

// Real Odin replay of odin/protocol/protocol.qnt ITF traces.
//
// Two independent engines are created through the public API only: one is fed
// the typed command (direct), the other the canonical bytes produced by
// protocol.encode (coded). The only inputs taken from a trace row are the
// decoded action fields (op and `inp`). Token indices are converted to byte
// offsets by scanning the ACTUAL engine text, never the expected state. Every
// observation (text, selection, revision, rich rows, history depth, canvas,
// entries, composer, result, issued ID and changed groups) is read back through
// protocol.snapshot / protocol.Result and compared with the model record for
// both `st` and the pre-state witness. A trace row is never copied into either
// engine. Borrowed trace rows expire at the end of the step.
//
// Environment: PROTOCOL_TAMPER=id|patch perturbs one expected value so that the
// comparison is demonstrated to detect it (the run must then fail).

import "core:fmt"
import "core:os"
import "core:strings"
import protocol ".."
import lasso "../../lasso"
import rich "../../rich"
import q "../../../vendor/raven/quint-odin"

// ---- model catalog (written by hand in protocol.qnt) ---------------------

TOK_TEXT := [5]string{"a", "漢", "b", "￼", "\n"}
TOK_WIDTH := [5]int{1, 3, 1, 3, 1}
CHUNK := [2]string{"a", "b"}
DURATION :: 100

// Lasso fixtures. The model derives outcomes from the fixture table in
// protocol.qnt; this file only builds the real commands for the same indices.
// Crop identity (box number 1..5) is recovered from the observed crop box.
LASSO_BOXES := [6]lasso.Box{
	{},
	{10, 10, 20, 20},
	{30, 30, 40, 40},
	{50, 50, 60, 60},
	{70, 70, 80, 80},
	{90, 90, 95, 95},
}
LASSO_FAR := lasso.Box{500, 500, 510, 510}
LASSO_SQUARE := [4]lasso.Point{{0, 0}, {100, 0}, {100, 100}, {0, 100}}

// ---- typed decoding --------------------------------------------------------

In_Exp :: struct {
	a, h, k, id, t, anchor, idx, top, fx: int,
}

Lz_Exp :: struct {
	has:       bool,
	lo, hi:    int,
	text:      []int,
	media:     []int,
	crop:      int,
}

Tok_Exp :: struct {
	k, id: int,
}

Pair_Exp :: struct {
	key, value: int,
}

Entry_Exp :: struct {
	id, role: int,
	content:  []int,
	streaming: bool,
}

St_Exp :: struct {
	doc:       []Tok_Exp,
	sa, sh, rev: int,
	undo_len, redo_len: int,
	next_id:   int,
	seeks:     []Pair_Exp,
	scroll:    int,
	lz:        Lz_Exp,
	shapes:    []int,
	next_cid:  int,
	cundo_len, credo_len: int,
	entries:   []Entry_Exp,
	next_sid:  int,
	draft:     []int,
	has_nav:   bool,
	nav, mode: int,
}

Res_Exp :: struct {
	issued:  bool,
	dom, rid: int,
	groups:  []int,
	fail:    bool,
}

Action :: struct {
	op:  string,
	inp: In_Exp,
}

Expected :: struct {
	op:  string,
	inp: In_Exp,
	st:  St_Exp,
	pre: St_Exp,
	res: Res_Exp,
}

VARS := []string{"op", "inp", "st", "pre", "res"}
IN_FIELDS := []string{"a", "h", "k", "id", "t", "anchor", "idx", "top", "fx"}
RES_FIELDS := []string{"issued", "dom", "rid", "groups", "fail"}

decode_ints :: proc(v: q.Value, allocator: type_of(context.allocator)) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), allocator) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

req :: proc(r: q.Record, name: string) -> (q.Value, q.Decode_Error) {
	return q.require_field(r, name)
}

req_int :: proc(r: q.Record, name: string) -> (out: int, err: q.Decode_Error) {
	v := req(r, name) or_return
	return q.expect_int(v, int)
}

decode_in :: proc(v: q.Value) -> (r: In_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.a = req_int(rec, "a") or_return
	r.h = req_int(rec, "h") or_return
	r.k = req_int(rec, "k") or_return
	r.id = req_int(rec, "id") or_return
	r.t = req_int(rec, "t") or_return
	r.anchor = req_int(rec, "anchor") or_return
	r.idx = req_int(rec, "idx") or_return
	r.top = req_int(rec, "top") or_return
	r.fx = req_int(rec, "fx") or_return
	return r, nil
}

decode_lz :: proc(v: q.Value, a: type_of(context.allocator)) -> (r: Lz_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	r.has = q.expect_bool(req(rec, "has") or_return) or_return
	r.lo = req_int(rec, "lo") or_return
	r.hi = req_int(rec, "hi") or_return
	r.text = decode_ints(req(rec, "text") or_return, a) or_return
	r.media = decode_ints(req(rec, "media") or_return, a) or_return
	r.crop = req_int(rec, "crop") or_return
	return r, nil
}

decode_res :: proc(v: q.Value, a: type_of(context.allocator)) -> (r: Res_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, RES_FIELDS) or_return
	r.issued = q.expect_bool(req(rec, "issued") or_return) or_return
	r.dom = req_int(rec, "dom") or_return
	r.rid = req_int(rec, "rid") or_return
	r.groups = decode_ints(req(rec, "groups") or_return, a) or_return
	r.fail = q.expect_bool(req(rec, "fail") or_return) or_return
	return r, nil
}

list_len :: proc(r: q.Record, name: string) -> (out: int, err: q.Decode_Error) {
	list := q.expect_list(req(r, name) or_return) or_return
	return len(list), nil
}

decode_st :: proc(v: q.Value, a: type_of(context.allocator)) -> (r: St_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	doc := q.expect_list(req(rec, "doc") or_return) or_return
	r.doc = q.alloc_slice(Tok_Exp, len(doc), a) or_return
	for item, i in doc {
		tr := q.expect_record(item) or_return
		r.doc[i].k = req_int(tr, "k") or_return
		r.doc[i].id = req_int(tr, "id") or_return
	}
	r.sa = req_int(rec, "sa") or_return
	r.sh = req_int(rec, "sh") or_return
	r.rev = req_int(rec, "rev") or_return
	r.undo_len = list_len(rec, "undo") or_return
	r.redo_len = list_len(rec, "redo") or_return
	r.next_id = req_int(rec, "next_id") or_return
	m := q.expect_map(req(rec, "seeks") or_return) or_return
	r.seeks = q.alloc_slice(Pair_Exp, len(m), a) or_return
	for entry, i in m {
		r.seeks[i].key = q.expect_int(entry.key, int) or_return
		r.seeks[i].value = q.expect_int(entry.value, int) or_return
	}
	r.scroll = req_int(rec, "scroll") or_return
	r.lz = decode_lz(req(rec, "lz") or_return, a) or_return
	r.shapes = decode_ints(req(rec, "shapes") or_return, a) or_return
	r.next_cid = req_int(rec, "next_cid") or_return
	r.cundo_len = list_len(rec, "cundo") or_return
	r.credo_len = list_len(rec, "credo") or_return
	entries := q.expect_list(req(rec, "entries") or_return) or_return
	r.entries = q.alloc_slice(Entry_Exp, len(entries), a) or_return
	for item, i in entries {
		er := q.expect_record(item) or_return
		r.entries[i].id = req_int(er, "id") or_return
		r.entries[i].role = req_int(er, "role") or_return
		r.entries[i].content = decode_ints(req(er, "content") or_return, a) or_return
		r.entries[i].streaming = q.expect_bool(req(er, "streaming") or_return) or_return
	}
	r.next_sid = req_int(rec, "next_sid") or_return
	r.draft = decode_ints(req(rec, "draft") or_return, a) or_return
	r.has_nav = q.expect_bool(req(rec, "has_nav") or_return) or_return
	r.nav = req_int(rec, "nav") or_return
	r.mode = req_int(rec, "mode") or_return
	return r, nil
}

decode_action :: proc(row: q.Record, a: type_of(context.allocator)) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: type_of(context.allocator)) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	r.st = decode_st(q.field_value(row, "st"), a) or_return
	r.pre = decode_st(q.field_value(row, "pre"), a) or_return
	r.res = decode_res(q.field_value(row, "res"), a) or_return
	return r, nil
}

// ---- observation of a real engine --------------------------------------------

Elem_Obs :: struct {
	id, pos, vp: int,
}

Entry_Obs :: struct {
	id, role:  int,
	content:   []int,
	streaming: bool,
}

// Obs is a deep copy (context.allocator) of everything the model describes.
Obs :: struct {
	kinds:     []int,
	ids:       []int,
	sa, sh:    int,
	rev:       int,
	undo_len, redo_len: int,
	elems:     []Elem_Obs,
	next_id:   int,
	shapes:    []int,
	next_cid:  int,
	cundo, credo: int,
	entries:   []Entry_Obs,
	next_sid:  int,
	draft:     []int,
	has_nav:   bool,
	nav, mode: int,
	scroll:    int,
	lz_has:    bool,
	lz_lo, lz_hi, lz_crop: int,
	lz_text, lz_media: []int,
}

obs_destroy :: proc(o: ^Obs) {
	delete(o.lz_text)
	delete(o.lz_media)
	delete(o.kinds)
	delete(o.ids)
	delete(o.elems)
	delete(o.shapes)
	for e in o.entries {
		delete(e.content)
	}
	delete(o.entries)
	delete(o.draft)
	o^ = {}
}

kind_of :: proc(r: rune) -> int {
	switch r {
	case 'a':
		return 0
	case '漢':
		return 1
	case 'b':
		return 2
	case '￼':
		return 3
	case '\n':
		return 4
	}
	return -1
}

// Token kinds of a text fragment (used for the stored lasso text).
kinds_of :: proc(text: string) -> []int {
	out := make([dynamic]int)
	for r in text {
		append(&out, kind_of(r))
	}
	return out[:]
}

// Box number 1..5 of an observed crop (0 when it matches no fixture box).
crop_id :: proc(b: lasso.Box) -> int {
	for fb, i in LASSO_BOXES {
		if i > 0 && fb == b {
			return i
		}
	}
	return 0
}

chunk_of :: proc(s: string) -> int {
	switch s {
	case "a":
		return 0
	case "b":
		return 1
	}
	return -1
}

// Byte offset -> token index by scanning the text (offs has one more entry).
token_index :: proc(offs: []int, byte_off: uint) -> int {
	for o, i in offs {
		if uint(o) == byte_off {
			return i
		}
	}
	return -1
}

observe :: proc(e: ^protocol.Engine) -> (o: Obs) {
	s := protocol.snapshot(e)
	kinds := make([dynamic]int)
	offs := make([dynamic]int)
	defer delete(offs)
	for r, i in s.text {
		append(&kinds, kind_of(r))
		append(&offs, i)
	}
	append(&offs, len(s.text))
	o.kinds = kinds[:]
	o.ids = make([]int, len(o.kinds))
	o.sa = token_index(offs[:], s.selection.anchor)
	o.sh = token_index(offs[:], s.selection.head)
	o.rev = int(s.revision)
	o.undo_len = s.history.undo
	o.redo_len = s.history.redo
	o.elems = make([]Elem_Obs, len(s.elements))
	for el, i in s.elements {
		vp := -1
		if v, ok := el.media.(rich.Video); ok {
			vp = int(v.position_ms)
		}
		o.elems[i] = Elem_Obs{int(el.id), int(el.pos), vp}
		if ti := token_index(offs[:], el.pos); ti >= 0 && ti < len(o.ids) {
			o.ids[ti] = int(el.id)
		}
	}
	o.next_id = int(s.rich_next_id)
	o.shapes = make([]int, len(s.shapes))
	for sh, i in s.shapes {
		o.shapes[i] = int(sh.id)
	}
	o.next_cid = int(s.canvas_next_id)
	o.cundo = s.canvas_undo
	o.credo = s.canvas_redo
	o.entries = make([]Entry_Obs, int(s.entry_count))
	for i in 0 ..< s.entry_count {
		row, _ := protocol.snapshot_entry(e, i)
		content := make([]int, len(row.content))
		for j in 0 ..< len(row.content) {
			content[j] = chunk_of(row.content[j:j + 1])
		}
		o.entries[i] = Entry_Obs{int(row.id), int(row.role), content, row.streaming}
	}
	o.next_sid = int(s.entries_next_id)
	o.draft = make([]int, len(s.composer))
	for j in 0 ..< len(s.composer) {
		o.draft[j] = chunk_of(s.composer[j:j + 1])
	}
	if s.nav.present {
		o.has_nav = true
		o.nav = int(s.nav.value)
	}
	o.mode = int(s.mode)
	o.scroll = int(s.scroll)
	o.lz_text = make([]int, 0)
	o.lz_media = make([]int, 0)
	if s.has_lasso {
		o.lz_has = true
		o.lz_crop = crop_id(s.lasso.crop)
		if len(s.lasso.ranges) > 0 {
			o.lz_lo = int(s.lasso.ranges[0].from)
			o.lz_hi = int(s.lasso.ranges[0].to)
		}
		delete(o.lz_text)
		o.lz_text = kinds_of(s.lasso.text)
		delete(o.lz_media)
		o.lz_media = make([]int, len(s.lasso.media))
		for m, i in s.lasso.media {
			o.lz_media[i] = int(m)
		}
	}
	return o
}

// full_dump serializes every field of protocol.Snapshot and every entry row.
// It is a deep copy in the temp allocator, so it survives later dispatches.
full_dump :: proc(e: ^protocol.Engine) -> string {
	s := protocol.snapshot(e)
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "text=%q rev=%d hist=%v sel=%v selected=%q scroll=%v ", s.text, s.revision, s.history, s.selection, s.selected, s.scroll)
	fmt.sbprintf(&b, "elements=%v rich_next=%d shapes=%v cnext=%d cundo=%d credo=%d ", s.elements, s.rich_next_id, s.shapes, s.canvas_next_id, s.canvas_undo, s.canvas_redo)
	fmt.sbprintf(&b, "composer=%q csel=%v nav=%v mode=%v count=%d enext=%d ", s.composer, s.composer_selection, s.nav, s.mode, s.entry_count, s.entries_next_id)
	for i in 0 ..< s.entry_count {
		row, _ := protocol.snapshot_entry(e, i)
		fmt.sbprintf(&b, "row[%d]=%d,%v,%q,%v ", i, row.id, row.role, row.content, row.streaming)
	}
	if s.has_lasso {
		fmt.sbprintf(&b, "lasso=%v|%q|%v|%v|%v", s.lasso.ranges, s.lasso.text, s.lasso.media, s.lasso.crop, s.lasso.has_crop)
	} else {
		fmt.sbprintf(&b, "lasso=none")
	}
	return strings.to_string(b)
}

// ---- implementation state -------------------------------------------------------

OPS := [?]string{"init", "ins", "delb", "delf", "sel", "undo", "redo", "elem", "seek", "cadd", "cdel", "cundo", "credo", "cins", "submit", "start", "append", "finish", "nav", "scroll", "lasso"}

// Canonical tag (1..20) of each op, to report coverage per tag.
OP_TAG := [?]int{0, 1, 2, 3, 4, 5, 6, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 7, 20}

// Counters reported at the end (per-tag classification, separate from Lean).
Stats :: struct {
	changed, missed, errored: [len(OPS)]int,
	steps, max_depth:        int,
}
stats: Stats

State :: struct {
	direct, coded: protocol.Engine,
	pre:           Obs,
	ready:         bool,
	op:            string,
	inp:           In_Exp,
	res:           protocol.Result,
	coded_res:     protocol.Result,
	err, coded_err: protocol.Error,
}

op_index :: proc(op: string) -> int {
	for name, i in OPS {
		if name == op {
			return i
		}
	}
	return -1
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	if protocol.engine_init(&st.direct, "") != .None {
		return false
	}
	if protocol.engine_init(&st.coded, "") != .None {
		protocol.engine_destroy(&st.direct)
		return false
	}
	st.pre = observe(&st.direct)
	st.ready = true
	st.op = "init"
	st.inp = {}
	st.res = {}
	st.coded_res = {}
	st.err, st.coded_err = .None, .None
	return true
}

// Token index -> byte offset in the actual text (past the end clamps to len).
token_offset :: proc(text: string, idx: int) -> uint {
	n := 0
	for _, i in text {
		if n == idx {
			return uint(i)
		}
		n += 1
	}
	return uint(len(text))
}

command_for :: proc(e: ^protocol.Engine, a: Action) -> (cmd: protocol.Command, ok: bool) {
	text := protocol.snapshot(e).text
	in_ := a.inp
	switch a.op {
	case "ins":
		if in_.k < 0 || in_.k >= len(TOK_TEXT) {
			return nil, false
		}
		return protocol.Insert_Text{TOK_TEXT[in_.k]}, true
	case "delb":
		return protocol.Delete_Backward{}, true
	case "delf":
		return protocol.Delete_Forward{}, true
	case "sel":
		return protocol.Set_Selection{token_offset(text, in_.a), token_offset(text, in_.h)}, true
	case "undo":
		return protocol.Undo{}, true
	case "redo":
		return protocol.Redo{}, true
	case "elem":
		return protocol.Insert_Element{token_offset(text, in_.anchor), rich.Video{src = "v", duration_ms = DURATION}}, true
	case "seek":
		return protocol.Seek_Video{u64(in_.id), u64(in_.t)}, true
	case "cadd":
		return protocol.Canvas_Add_Rect{0, 0, 1, 1}, true
	case "cdel":
		return protocol.Canvas_Delete{u64(in_.id)}, true
	case "cundo":
		return protocol.Canvas_Undo{}, true
	case "credo":
		return protocol.Canvas_Redo{}, true
	case "cins":
		if in_.k < 0 || in_.k >= len(CHUNK) {
			return nil, false
		}
		return protocol.Composer_Insert{CHUNK[in_.k]}, true
	case "submit":
		return protocol.Submit{}, true
	case "start":
		return protocol.Start_Stream{}, true
	case "append":
		if in_.k < 0 || in_.k >= len(CHUNK) {
			return nil, false
		}
		return protocol.Append_Stream{u64(in_.id), CHUNK[in_.k]}, true
	case "finish":
		return protocol.Finish_Stream{u64(in_.id)}, true
	case "nav":
		return protocol.Navigate_History{uint(in_.idx)}, true
	case "scroll":
		return protocol.Scroll_To{i64(in_.top)}, true
	case "lasso":
		return lasso_command(text, in_.fx)
	}
	return nil, false
}

// Real commands for fixture indices 0..6 (see the table in protocol.qnt).
// Backing arrays are package storage: they live until the process exits, which
// covers the command's single use. `text` is the engine text at this step and
// converts token indices of the fixtures to byte offsets.
lasso_poly: [4]lasso.Point
lasso_targets: [4]protocol.Lasso_Target

lasso_command :: proc(text: string, fx: int) -> (cmd: protocol.Command, ok: bool) {
	lasso_poly = LASSO_SQUARE
	span :: proc(text: string, f, t: int, box: lasso.Box) -> protocol.Lasso_Target {
		return protocol.Lasso_Target{box, protocol.Text_Span{0, token_offset(text, f), token_offset(text, t)}}
	}
	switch fx {
	case 0:
		lasso_targets[0] = span(text, 0, 2, LASSO_FAR)
		return protocol.Lasso_Select{lasso_poly[:], lasso_targets[:1]}, true
	case 1:
		lasso_targets[0] = span(text, 0, 2, LASSO_BOXES[1])
		return protocol.Lasso_Select{lasso_poly[:2], lasso_targets[:1]}, true
	case 2:
		lasso_targets[0] = span(text, 0, 2, LASSO_BOXES[1])
		return protocol.Lasso_Select{lasso_poly[:], lasso_targets[:1]}, true
	case 3:
		lasso_targets[0] = span(text, 0, 2, LASSO_BOXES[2])
		return protocol.Lasso_Select{lasso_poly[:], lasso_targets[:1]}, true
	case 4:
		lasso_targets[0] = span(text, 1, 3, LASSO_BOXES[3])
		lasso_targets[1] = protocol.Lasso_Target{LASSO_BOXES[3], protocol.Media_Element{1}}
		lasso_targets[2] = span(text, 2, 4, LASSO_BOXES[3])
		return protocol.Lasso_Select{lasso_poly[:], lasso_targets[:3]}, true
	case 5:
		lasso_targets[0] = protocol.Lasso_Target{LASSO_BOXES[5], protocol.Text_Span{7, 0, 1}}
		return protocol.Lasso_Select{lasso_poly[:], lasso_targets[:1]}, true
	case 6:
		lasso_targets[0] = protocol.Lasso_Target{LASSO_BOXES[4], protocol.Media_Element{1}}
		return protocol.Lasso_Select{lasso_poly[:], lasso_targets[:1]}, true
	}
	return nil, false
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {
		return false
	}
	idx := op_index(a.op)
	if idx <= 0 {
		return false // unknown input (and "init" after the first row)
	}
	obs_destroy(&st.pre)
	st.pre = observe(&st.direct)
	cmd, ok := command_for(&st.direct, a)
	if !ok {
		return false
	}
	st.op = a.op
	st.inp = a.inp
	st.res, st.err = protocol.dispatch(&st.direct, cmd)
	enc: protocol.Encoded
	defer protocol.encoded_destroy(&enc)
	if eerr := protocol.encode(cmd, &enc); eerr != .None {
		st.coded_res, st.coded_err = {}, eerr
	} else {
		st.coded_res, st.coded_err = protocol.dispatch_encoded(&st.coded, enc.bytes)
	}
	stats.steps += 1
	switch {
	case st.err != .None:
		stats.errored[idx] += 1
	case st.res.patch.groups == {} && !st.res.issued.present:
		stats.missed[idx] += 1
	case:
		stats.changed[idx] += 1
	}
	stats.max_depth = max(stats.max_depth, st.pre.undo_len)
	return true
}

// ---- comparison -------------------------------------------------------------------

fname :: proc(pfx, f: string) -> string {
	return fmt.tprintf("%s.%s", pfx, f)
}

widths_before :: proc(doc: []Tok_Exp, i: int) -> int {
	n := 0
	for t in doc[:i] {
		n += TOK_WIDTH[t.k]
	}
	return n
}

seek_value :: proc(e: St_Exp, id: int) -> int {
	for p in e.seeks {
		if p.key == id {
			return p.value
		}
	}
	return 0
}

compare_obs :: proc(diffs: ^[dynamic]q.Field_Diff, pfx: string, o: Obs, e: St_Exp) -> bool {
	ok := true
	exp_kinds := make([]int, len(e.doc), context.temp_allocator)
	exp_ids := make([]int, len(e.doc), context.temp_allocator)
	exp_elems := make([dynamic]Elem_Obs, context.temp_allocator)
	for t, i in e.doc {
		exp_kinds[i] = t.k
		exp_ids[i] = t.id
		if t.id > 0 {
			append(&exp_elems, Elem_Obs{t.id, widths_before(e.doc, i), seek_value(e, t.id)})
		}
	}
	ok = q.check_list(diffs, fname(pfx, "doc"), exp_kinds, o.kinds) && ok
	ok = q.check_list(diffs, fname(pfx, "doc.ids"), exp_ids, o.ids) && ok
	ok = q.check_field(diffs, fname(pfx, "sa"), e.sa, o.sa) && ok
	ok = q.check_field(diffs, fname(pfx, "sh"), e.sh, o.sh) && ok
	ok = q.check_field(diffs, fname(pfx, "rev"), e.rev, o.rev) && ok
	ok = q.check_field(diffs, fname(pfx, "undo"), e.undo_len, o.undo_len) && ok
	ok = q.check_field(diffs, fname(pfx, "redo"), e.redo_len, o.redo_len) && ok
	ok = q.check_field(diffs, fname(pfx, "elems.len"), len(exp_elems), len(o.elems)) && ok
	for i in 0 ..< min(len(exp_elems), len(o.elems)) {
		// Rows are compared as a set because the engine keeps issue order while
		// the model lists markers in text order.
		found := false
		for actual in o.elems {
			if actual == exp_elems[i] {
				found = true
			}
		}
		ok = q.check_field(diffs, fmt.tprintf("%s.elem[id=%d]", pfx, exp_elems[i].id), true, found) && ok
	}
	ok = q.check_field(diffs, fname(pfx, "next_id"), e.next_id, o.next_id) && ok
	ok = q.check_list(diffs, fname(pfx, "shapes"), e.shapes, o.shapes) && ok
	ok = q.check_field(diffs, fname(pfx, "next_cid"), e.next_cid, o.next_cid) && ok
	ok = q.check_field(diffs, fname(pfx, "cundo"), e.cundo_len, o.cundo) && ok
	ok = q.check_field(diffs, fname(pfx, "credo"), e.credo_len, o.credo) && ok
	ok = q.check_field(diffs, fname(pfx, "entries.len"), len(e.entries), len(o.entries)) && ok
	for i in 0 ..< min(len(e.entries), len(o.entries)) {
		label := fmt.tprintf("%s.entries[%d]", pfx, i)
		ok = q.check_field(diffs, fname(label, "id"), e.entries[i].id, o.entries[i].id) && ok
		ok = q.check_field(diffs, fname(label, "role"), e.entries[i].role, o.entries[i].role) && ok
		ok = q.check_field(diffs, fname(label, "streaming"), e.entries[i].streaming, o.entries[i].streaming) && ok
		ok = q.check_list(diffs, fname(label, "content"), e.entries[i].content, o.entries[i].content) && ok
	}
	ok = q.check_field(diffs, fname(pfx, "next_sid"), e.next_sid, o.next_sid) && ok
	ok = q.check_list(diffs, fname(pfx, "draft"), e.draft, o.draft) && ok
	ok = q.check_field(diffs, fname(pfx, "has_nav"), e.has_nav, o.has_nav) && ok
	ok = q.check_field(diffs, fname(pfx, "nav"), e.nav, o.nav) && ok
	ok = q.check_field(diffs, fname(pfx, "mode"), e.mode, o.mode) && ok
	ok = q.check_field(diffs, fname(pfx, "scroll"), e.scroll, o.scroll) && ok
	ok = q.check_field(diffs, fname(pfx, "lz.has"), e.lz.has, o.lz_has) && ok
	ok = q.check_field(diffs, fname(pfx, "lz.lo"), e.lz.lo, o.lz_lo) && ok
	ok = q.check_field(diffs, fname(pfx, "lz.hi"), e.lz.hi, o.lz_hi) && ok
	ok = q.check_field(diffs, fname(pfx, "lz.crop"), e.lz.crop, o.lz_crop) && ok
	ok = q.check_list(diffs, fname(pfx, "lz.text"), e.lz.text, o.lz_text) && ok
	ok = q.check_list(diffs, fname(pfx, "lz.media"), e.lz.media, o.lz_media) && ok
	return ok
}

group_list :: proc(g: protocol.Groups) -> []int {
	out := make([dynamic]int, context.temp_allocator)
	for x in protocol.Group {
		if x in g {
			append(&out, int(x))
		}
	}
	return out[:]
}

compare_res :: proc(diffs: ^[dynamic]q.Field_Diff, pfx: string, res: protocol.Result, err: protocol.Error, e: Res_Exp, rev: int) -> bool {
	ok := true
	// A refused command (the lasso fixture naming an unavailable block) returns
	// a zero Result: no ID, no groups, no revision.
	want_err := protocol.Error.Missing_Block if e.fail else protocol.Error.None
	ok = q.check_field(diffs, fname(pfx, "err"), want_err, err) && ok
	if e.fail {
		ok = q.check_field(diffs, fname(pfx, "result"), protocol.Result{}, res) && ok
		return ok
	}
	ok = q.check_field(diffs, fname(pfx, "issued"), e.issued, res.issued.present) && ok
	if e.issued {
		ok = q.check_field(diffs, fname(pfx, "dom"), e.dom, int(res.issued.domain)) && ok
		ok = q.check_field(diffs, fname(pfx, "rid"), e.rid, int(res.issued.id)) && ok
	}
	ok = q.check_list(diffs, fname(pfx, "groups"), e.groups, group_list(res.patch.groups)) && ok
	ok = q.check_field(diffs, fname(pfx, "revision"), rev, int(res.patch.revision)) && ok
	return ok
}

compare :: proc(st: ^State, e_in: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	e := e_in
	tamper := os.get_env_alloc("PROTOCOL_TAMPER", context.temp_allocator)
	if tamper == "id" {
		e.res.rid += 1
		e.res.issued = e.res.issued || st.res.issued.present
	} else if tamper == "top" && st.op == "scroll" {
		e.inp.top ~= 1
	} else if tamper == "fx" && st.op == "lasso" {
		e.inp.fx ~= 1
	} else if tamper == "patch" {
		list := make([dynamic]int, context.temp_allocator)
		append(&list, ..e.res.groups)
		append(&list, 7)
		e.res.groups = list[:]
	}
	ok := true
	ok = q.check_field(diffs, "op", e.op, st.op) && ok
	ok = q.check_field(diffs, "inp.a", e.inp.a, st.inp.a) && ok
	ok = q.check_field(diffs, "inp.h", e.inp.h, st.inp.h) && ok
	ok = q.check_field(diffs, "inp.k", e.inp.k, st.inp.k) && ok
	ok = q.check_field(diffs, "inp.id", e.inp.id, st.inp.id) && ok
	ok = q.check_field(diffs, "inp.t", e.inp.t, st.inp.t) && ok
	ok = q.check_field(diffs, "inp.anchor", e.inp.anchor, st.inp.anchor) && ok
	ok = q.check_field(diffs, "inp.idx", e.inp.idx, st.inp.idx) && ok
	ok = q.check_field(diffs, "inp.top", e.inp.top, st.inp.top) && ok
	ok = q.check_field(diffs, "inp.fx", e.inp.fx, st.inp.fx) && ok
	post_direct := observe(&st.direct)
	defer obs_destroy(&post_direct)
	post_coded := observe(&st.coded)
	defer obs_destroy(&post_coded)
	ok = compare_obs(diffs, "st.direct", post_direct, e.st) && ok
	ok = compare_obs(diffs, "st.coded", post_coded, e.st) && ok
	ok = compare_obs(diffs, "pre", st.pre, e.pre) && ok
	// The complete public snapshot (including fields the model does not
	// describe: selected text, composer selection, rich media payloads, shape
	// geometry, history trims, lasso crop) must be identical between the direct
	// and the coded engine after every step.
	ok = q.check_field(diffs, "direct==coded.snapshot", full_dump(&st.direct), full_dump(&st.coded)) && ok
	if st.op != "init" {
		ok = compare_res(diffs, "res.direct", st.res, st.err, e.res, e.st.rev) && ok
		ok = compare_res(diffs, "res.coded", st.coded_res, st.coded_err, e.res, e.st.rev) && ok
		ok = q.check_field(diffs, "direct==coded.result", st.res, st.coded_res) && ok
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	if st.ready {
		protocol.engine_destroy(&st.direct)
		protocol.engine_destroy(&st.coded)
		obs_destroy(&st.pre)
	}
	st^ = {}
}

report :: proc() {
	fmt.printfln("protocol replay: %d steps, max history depth %d", stats.steps, stats.max_depth)
	covered := 0
	for name, i in OPS {
		if i == 0 {
			continue
		}
		if stats.changed[i] > 0 {
			covered += 1
		}
		fmt.printfln(
			"  tag %2d %-8s changed=%d missed=%d errored=%d",
			OP_TAG[i],
			name,
			stats.changed[i],
			stats.missed[i],
			stats.errored[i],
		)
	}
	fmt.printfln("  tags with a real effect: %d of 20", covered)
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "emaki_protocol",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	code := q.run_cli(driver)
	report()
	os.exit(code)
}
