package main

// Real Odin replay of odin/bento_grid/grid.qnt ITF traces.
//
// Each state is decoded strictly: the exact field set, JSON types, integer
// ranges, list lengths, enum tags, canonical unused inputs and the operation
// order (one init first, never again). Only the op name and its inputs drive
// execution: the replay keeps one emaki_bento_grid.Grid across steps, calls
// the public operations, and then observes every field of the resulting state
// through the public API (catalog, rows, hidden ids, revision, tokens, metrics
// preset, session, committed cells, preview cells, ghost). The previous-state
// witness is taken from the actual grid before the call. Expected values are
// read separately and compared by `compare`; nothing expected is ever copied
// into the actual state. The grid is released on every exit path, and
// q.run_cli runs everything under a tracking allocator.
//
// Replay establishes semantic consistency with the model, not authenticity: a
// self-consistent alternate legal history is accepted.

import "core:mem"
import "core:os"
import bg ".."
import q "../../../vendor/raven/quint-odin"

CAPACITY :: 4
LIMIT :: 6
MAX_LIST :: 16
MAX_ABS :: 1_000_000

In_Exp :: struct {
	id, anchor, kind, x, y, metric, rev, tok: i64,
	cat:                                      []i64,
	raw:                                      [][]i64,
	ids:                                      []i64,
}

Sess_Exp :: struct {
	act:                                      bool,
	mode, drag, tok, rev:                     i64,
	has_t:                                    bool,
	tk, ta, px, py, gx, gy, sw, sh:           i64,
}

Cell_Exp :: struct {
	id, x, y, w, h, ph: i64,
}

Prev_Exp :: struct {
	cat:                    []i64,
	rows:                   [][]i64,
	hid:                    []i64,
	rev:                    i64,
	act:                    bool,
	tok, drag, issued:      i64,
}

Action :: struct {
	op:  string,
	inp: In_Exp,
}

Expected :: struct {
	op:      string,
	inp:     In_Exp,
	status:  int,
	changed: bool,
	cat:     []i64,
	rows:    [][]i64,
	hid:     []i64,
	rev:     i64,
	issued:  i64,
	metric:  i64,
	sess:    Sess_Exp,
	cells:   []Cell_Exp,
	pcells:  []Cell_Exp,
	ghost:   []i64,
	prev:    Prev_Exp,
}

VARS := []string{"op", "inp", "status", "changed", "cat", "rows", "hid", "rev", "issued", "metric", "sess", "cells", "pcells", "ghost", "prev"}
IN_FIELDS := []string{"id", "anchor", "kind", "x", "y", "metric", "rev", "tok", "cat", "raw", "ids"}
SESS_FIELDS := []string{"act", "mode", "drag", "tok", "rev", "hasT", "tk", "ta", "px", "py", "gx", "gy", "sw", "sh"}
CELL_FIELDS := []string{"id", "x", "y", "w", "h", "ph"}
PREV_FIELDS := []string{"cat", "rows", "hid", "rev", "act", "tok", "drag", "issued"}

// ---------------------------------------------------------------------------
// Strict decoding

decode_i64_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []i64, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(i64, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, i64) or_return
	}
	return out, nil
}

decode_rows :: proc(v: q.Value, a: mem.Allocator) -> (out: [][]i64, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice([]i64, len(list), a) or_return
	for item, i in list {
		out[i] = decode_i64_list(item, a) or_return
	}
	return out, nil
}

decode_in :: proc(v: q.Value, a: mem.Allocator) -> (r: In_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.id = q.expect_int(q.field_value(rec, "id"), i64) or_return
	r.anchor = q.expect_int(q.field_value(rec, "anchor"), i64) or_return
	r.kind = q.expect_int(q.field_value(rec, "kind"), i64) or_return
	r.x = q.expect_int(q.field_value(rec, "x"), i64) or_return
	r.y = q.expect_int(q.field_value(rec, "y"), i64) or_return
	r.metric = q.expect_int(q.field_value(rec, "metric"), i64) or_return
	r.rev = q.expect_int(q.field_value(rec, "rev"), i64) or_return
	r.tok = q.expect_int(q.field_value(rec, "tok"), i64) or_return
	r.cat = decode_i64_list(q.field_value(rec, "cat"), a) or_return
	r.raw = decode_rows(q.field_value(rec, "raw"), a) or_return
	r.ids = decode_i64_list(q.field_value(rec, "ids"), a) or_return
	return r, nil
}

decode_sess :: proc(v: q.Value) -> (r: Sess_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, SESS_FIELDS) or_return
	r.act = q.expect_bool(q.field_value(rec, "act")) or_return
	r.mode = q.expect_int(q.field_value(rec, "mode"), i64) or_return
	r.drag = q.expect_int(q.field_value(rec, "drag"), i64) or_return
	r.tok = q.expect_int(q.field_value(rec, "tok"), i64) or_return
	r.rev = q.expect_int(q.field_value(rec, "rev"), i64) or_return
	r.has_t = q.expect_bool(q.field_value(rec, "hasT")) or_return
	r.tk = q.expect_int(q.field_value(rec, "tk"), i64) or_return
	r.ta = q.expect_int(q.field_value(rec, "ta"), i64) or_return
	r.px = q.expect_int(q.field_value(rec, "px"), i64) or_return
	r.py = q.expect_int(q.field_value(rec, "py"), i64) or_return
	r.gx = q.expect_int(q.field_value(rec, "gx"), i64) or_return
	r.gy = q.expect_int(q.field_value(rec, "gy"), i64) or_return
	r.sw = q.expect_int(q.field_value(rec, "sw"), i64) or_return
	r.sh = q.expect_int(q.field_value(rec, "sh"), i64) or_return
	return r, nil
}

decode_cells :: proc(v: q.Value, a: mem.Allocator) -> (out: []Cell_Exp, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(Cell_Exp, len(list), a) or_return
	for item, i in list {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, CELL_FIELDS) or_return
		out[i].id = q.expect_int(q.field_value(rec, "id"), i64) or_return
		out[i].x = q.expect_int(q.field_value(rec, "x"), i64) or_return
		out[i].y = q.expect_int(q.field_value(rec, "y"), i64) or_return
		out[i].w = q.expect_int(q.field_value(rec, "w"), i64) or_return
		out[i].h = q.expect_int(q.field_value(rec, "h"), i64) or_return
		out[i].ph = q.expect_int(q.field_value(rec, "ph"), i64) or_return
	}
	return out, nil
}

decode_prev :: proc(v: q.Value, a: mem.Allocator) -> (r: Prev_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, PREV_FIELDS) or_return
	r.cat = decode_i64_list(q.field_value(rec, "cat"), a) or_return
	r.rows = decode_rows(q.field_value(rec, "rows"), a) or_return
	r.hid = decode_i64_list(q.field_value(rec, "hid"), a) or_return
	r.rev = q.expect_int(q.field_value(rec, "rev"), i64) or_return
	r.act = q.expect_bool(q.field_value(rec, "act")) or_return
	r.tok = q.expect_int(q.field_value(rec, "tok"), i64) or_return
	r.drag = q.expect_int(q.field_value(rec, "drag"), i64) or_return
	r.issued = q.expect_int(q.field_value(rec, "issued"), i64) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp"), a) or_return
	r.status = q.expect_int(q.field_value(row, "status"), int) or_return
	r.changed = q.expect_bool(q.field_value(row, "changed")) or_return
	r.cat = decode_i64_list(q.field_value(row, "cat"), a) or_return
	r.rows = decode_rows(q.field_value(row, "rows"), a) or_return
	r.hid = decode_i64_list(q.field_value(row, "hid"), a) or_return
	r.rev = q.expect_int(q.field_value(row, "rev"), i64) or_return
	r.issued = q.expect_int(q.field_value(row, "issued"), i64) or_return
	r.metric = q.expect_int(q.field_value(row, "metric"), i64) or_return
	r.sess = decode_sess(q.field_value(row, "sess")) or_return
	r.cells = decode_cells(q.field_value(row, "cells"), a) or_return
	r.pcells = decode_cells(q.field_value(row, "pcells"), a) or_return
	r.ghost = decode_i64_list(q.field_value(row, "ghost"), a) or_return
	r.prev = decode_prev(q.field_value(row, "prev"), a) or_return
	return r, nil
}

// decode_action reads the whole row so a malformed expectation is rejected,
// but only the op and its inputs are kept for execution.
decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	e := decode_expected(row, a) or_return
	return Action{op = e.op, inp = e.inp}, nil
}

// ---------------------------------------------------------------------------
// Input validation: ranges, lengths, enum tags and canonical unused inputs.

in_range :: proc(v: i64, lo, hi: i64) -> bool {
	return v >= lo && v <= hi
}

ids_ok :: proc(l: []i64) -> bool {
	if len(l) > MAX_LIST {
		return false
	}
	for v in l {
		if !in_range(v, 0, MAX_ABS) {
			return false
		}
	}
	return true
}

// valid_input checks the shape of an op's inputs. Fields an op does not use
// must hold the canonical zero or empty value.
valid_input :: proc(op: string, in_: In_Exp) -> bool {
	scalars := [?]i64{in_.id, in_.anchor, in_.kind, in_.x, in_.y, in_.metric, in_.rev, in_.tok}
	for v in scalars {
		if !in_range(v, 0, MAX_ABS) {
			return false
		}
	}
	if !ids_ok(in_.cat) || !ids_ok(in_.ids) || len(in_.raw) > MAX_LIST {
		return false
	}
	for r in in_.raw {
		if !ids_ok(r) {
			return false
		}
	}
	// Mark the fields each op uses; everything else must be canonical.
	used_id, used_anchor, used_kind, used_xy, used_metric, used_rev, used_tok, used_lists: bool
	switch op {
	case "load":
		used_lists = true
	case "vis":
		used_id, used_kind, used_rev = true, true, true
		if in_.kind > 1 {
			return false
		}
	case "drop":
		used_id, used_anchor, used_kind, used_rev = true, true, true, true
		if in_.kind > 3 {
			return false
		}
	case "metrics":
		used_metric, used_rev = true, true
		if in_.metric > 3 {
			return false
		}
	case "begin_ptr":
		used_xy, used_rev = true, true
	case "begin_kb":
		used_id, used_rev = true, true
	case "move_ptr", "commit_ptr":
		used_xy, used_rev, used_tok = true, true, true
	case "move_kb":
		used_anchor, used_kind, used_rev, used_tok = true, true, true, true
		if in_.kind > 3 {
			return false
		}
	case "commit_kb", "cancel":
		used_rev, used_tok = true, true
	case:
		return false
	}
	if !used_id && in_.id != 0 {
		return false
	}
	if !used_anchor && in_.anchor != 0 {
		return false
	}
	if !used_kind && in_.kind != 0 {
		return false
	}
	if !used_xy && (in_.x != 0 || in_.y != 0) {
		return false
	}
	if !used_metric && in_.metric != 0 {
		return false
	}
	if !used_rev && in_.rev != 0 {
		return false
	}
	if !used_tok && in_.tok != 0 {
		return false
	}
	if !used_lists && (len(in_.cat) != 0 || len(in_.raw) != 0 || len(in_.ids) != 0) {
		return false
	}
	return true
}

// ---------------------------------------------------------------------------
// Implementation state and observation

Prev_Obs :: struct {
	cat:                []i64,
	rows:               []i64, // [len, ids..., len, ids..., ...]
	hid:                []i64,
	rev:                i64,
	act:                bool,
	tok, drag, issued:  i64,
}

State :: struct {
	ready:   bool,
	g:       bg.Grid,
	op:      string,
	inp:     In_Exp,
	status:  int,
	changed: bool,
	prev:    Prev_Obs,
}

// The four metric presets of the model.
PRESETS := [4]bg.Metrics {
	{x = 10, y = 20, width = 208, min_column_width = 100, column_gap = 8, row_gap = 6},
	{x = 10, y = 20, width = 207, min_column_width = 100, column_gap = 8, row_gap = 6},
	{x = 10, y = 20, width = 208, min_column_width = 100, column_gap = 8, row_gap = 6, force_single = true},
	bg.DEFAULT_METRICS,
}

// f2i converts an exactly integral finite float; anything else becomes a
// sentinel that can never equal a modeled value.
f2i :: proc(f: f32) -> i64 {
	if f != f || f - f != 0 || f > 1.0e9 || f < -1.0e9 {
		return min(i64)
	}
	v := i64(f)
	if f32(v) != f {
		return min(i64)
	}
	return v
}

observe_cat :: proc(g: ^bg.Grid) -> []i64 {
	n := bg.grid_len(g)
	ids := make([]u64, n, context.temp_allocator)
	_, _ = bg.grid_catalog(g, ids)
	out := make([]i64, n, context.temp_allocator)
	for id, i in ids {
		out[i] = i64(id)
	}
	return out
}

observe_rows :: proc(g: ^bg.Grid) -> []i64 {
	n := bg.grid_len(g)
	ids := make([]u64, n, context.temp_allocator)
	lens := make([]u8, n, context.temp_allocator)
	nids, nrows, _ := bg.grid_rows(g, ids, lens)
	out := make([]i64, nids + nrows, context.temp_allocator)
	w, p := 0, 0
	for r in 0 ..< nrows {
		l := int(lens[r])
		out[w] = i64(l)
		w += 1
		for _ in 0 ..< l {
			out[w] = i64(ids[p])
			w += 1
			p += 1
		}
	}
	return out
}

observe_hidden :: proc(g: ^bg.Grid) -> []i64 {
	out := make([dynamic]i64, context.temp_allocator)
	ids := observe_cat(g)
	for id in ids {
		visible, known := bg.grid_visibility(g, u64(id))
		if known && !visible {
			append(&out, id)
		}
	}
	return out[:]
}

encode_rows_exp :: proc(rows: [][]i64) -> []i64 {
	out := make([dynamic]i64, context.temp_allocator)
	for r in rows {
		append(&out, i64(len(r)))
		for v in r {
			append(&out, v)
		}
	}
	return out[:]
}

encode_cells_exp :: proc(cells: []Cell_Exp) -> []i64 {
	out := make([]i64, 6 * len(cells), context.temp_allocator)
	for c, i in cells {
		out[6 * i] = c.id
		out[6 * i + 1] = c.x
		out[6 * i + 2] = c.y
		out[6 * i + 3] = c.w
		out[6 * i + 4] = c.h
		out[6 * i + 5] = c.ph
	}
	return out
}

encode_cells :: proc(cells: []bg.Cell) -> []i64 {
	out := make([]i64, 6 * len(cells), context.temp_allocator)
	for c, i in cells {
		out[6 * i] = i64(c.id)
		out[6 * i + 1] = f2i(c.rect.x)
		out[6 * i + 2] = f2i(c.rect.y)
		out[6 * i + 3] = f2i(c.rect.w)
		out[6 * i + 4] = f2i(c.rect.h)
		out[6 * i + 5] = 1 if c.placeholder else 0
	}
	return out
}

observe_metric :: proc(g: ^bg.Grid) -> i64 {
	m := bg.grid_metrics(g)
	for p, i in PRESETS {
		if p == m {
			return i64(i)
		}
	}
	return -1
}

observe_sess :: proc(g: ^bg.Grid) -> Sess_Exp {
	s := bg.grid_session_state(g)
	return Sess_Exp {
		act = s.active,
		mode = i64(s.modality),
		drag = i64(s.dragged),
		tok = i64(s.token),
		rev = i64(s.revision),
		has_t = s.has_target,
		tk = i64(s.target.kind),
		ta = i64(s.target.anchor),
		px = f2i(s.point[0]),
		py = f2i(s.point[1]),
		gx = f2i(s.grab[0]),
		gy = f2i(s.grab[1]),
		sw = f2i(s.size[0]),
		sh = f2i(s.size[1]),
	}
}

// snapshot observes the grid before an operation: the previous-state witness.
snapshot :: proc(g: ^bg.Grid) -> Prev_Obs {
	s := bg.grid_session_state(g)
	return Prev_Obs {
		cat = observe_cat(g),
		rows = observe_rows(g),
		hid = observe_hidden(g),
		rev = i64(bg.grid_revision(g)),
		act = s.active,
		tok = i64(s.token),
		drag = i64(s.dragged),
		issued = i64(bg.grid_tokens_issued(g)),
	}
}

contains :: proc(l: []i64, v: i64) -> bool {
	for x in l {
		if x == v {
			return true
		}
	}
	return false
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || st.ready {
		return false
	}
	// init takes no inputs at all.
	in_ := a.inp
	if in_.id != 0 || in_.anchor != 0 || in_.kind != 0 || in_.x != 0 || in_.y != 0 || in_.metric != 0 || in_.rev != 0 || in_.tok != 0 {
		return false
	}
	if len(in_.cat) != 0 || len(in_.raw) != 0 || len(in_.ids) != 0 {
		return false
	}
	if bg.grid_init(&st.g, bg.Config{ids = CAPACITY, counter_limit = LIMIT}) != .Ok {
		return false
	}
	st.ready = true
	st.op = "init"
	st.inp = a.inp
	st.status = 0
	st.changed = false
	st.prev = {}
	return true
}

do_load :: proc(st: ^State, in_: In_Exp) -> bg.Outcome {
	items := make([dynamic]bg.Item, context.temp_allocator)
	seen := make([dynamic]i64, context.temp_allocator)
	for id in in_.cat {
		h := f32(10)
		if !contains(seen[:], id) {
			h = f32(10 * (1 + len(seen) % 5))
			append(&seen, id)
		}
		append(&items, bg.Item{u64(id), h})
	}
	flat := make([dynamic]u64, context.temp_allocator)
	ends := make([dynamic]int, context.temp_allocator)
	for row in in_.raw {
		for id in row {
			append(&flat, u64(id))
		}
		append(&ends, len(flat))
	}
	hidden := make([]u64, len(in_.ids), context.temp_allocator)
	for id, i in in_.ids {
		hidden[i] = u64(id)
	}
	return bg.grid_load(&st.g, items[:], bg.Raw_Rows{flat[:], ends[:]}, hidden)
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready || a.op == "init" {
		return false
	}
	if !valid_input(a.op, a.inp) {
		return false
	}
	g := &st.g
	in_ := a.inp
	rev := u64(in_.rev)
	tok := u64(in_.tok)
	st.prev = snapshot(g)
	st.op = a.op
	st.inp = in_
	st.status = 0
	st.changed = false

	out: bg.Outcome
	switch a.op {
	case "load":
		out = do_load(st, in_)
	case "vis":
		out = bg.grid_set_visible(g, rev, u64(in_.id), in_.kind == 1)
	case "drop":
		out = bg.grid_drop(g, rev, u64(in_.id), bg.Placement{bg.Placement_Kind(in_.kind), u64(in_.anchor)})
	case "metrics":
		out = bg.grid_set_metrics(g, rev, PRESETS[in_.metric])
	case "begin_ptr":
		_, s := bg.grid_begin_pointer(g, rev, f32(in_.x), f32(in_.y))
		out = bg.Outcome{s, false}
	case "begin_kb":
		_, s := bg.grid_begin_keyboard(g, rev, u64(in_.id))
		out = bg.Outcome{s, false}
	case "move_ptr":
		targeted, s := bg.grid_move_pointer(g, rev, tok, f32(in_.x), f32(in_.y))
		out = bg.Outcome{s, targeted && s == .Ok}
	case "move_kb":
		s := bg.grid_move_keyboard(g, rev, tok, u64(in_.anchor), bg.Direction(in_.kind))
		out = bg.Outcome{s, s == .Ok}
	case "commit_ptr":
		out = bg.grid_commit_pointer(g, rev, tok, f32(in_.x), f32(in_.y))
	case "commit_kb":
		out = bg.grid_commit_keyboard(g, rev, tok)
	case "cancel":
		out = bg.Outcome{bg.grid_cancel(g, rev, tok), false}
	case:
		return false
	}
	st.status = int(out.status)
	st.changed = out.changed
	return true
}

// ---------------------------------------------------------------------------
// Comparison

compare_in :: proc(diffs: ^[dynamic]q.Field_Diff, e, x: In_Exp) -> bool {
	ok := q.check_field(diffs, "inp.id", e.id, x.id)
	ok = q.check_field(diffs, "inp.anchor", e.anchor, x.anchor) && ok
	ok = q.check_field(diffs, "inp.kind", e.kind, x.kind) && ok
	ok = q.check_field(diffs, "inp.x", e.x, x.x) && ok
	ok = q.check_field(diffs, "inp.y", e.y, x.y) && ok
	ok = q.check_field(diffs, "inp.metric", e.metric, x.metric) && ok
	ok = q.check_field(diffs, "inp.rev", e.rev, x.rev) && ok
	ok = q.check_field(diffs, "inp.tok", e.tok, x.tok) && ok
	ok = q.check_list(diffs, "inp.cat", e.cat, x.cat) && ok
	ok = q.check_list(diffs, "inp.raw", encode_rows_exp(e.raw), encode_rows_exp(x.raw)) && ok
	ok = q.check_list(diffs, "inp.ids", e.ids, x.ids) && ok
	return ok
}

compare_sess :: proc(diffs: ^[dynamic]q.Field_Diff, e, x: Sess_Exp) -> bool {
	ok := q.check_field(diffs, "sess.act", e.act, x.act)
	ok = q.check_field(diffs, "sess.mode", e.mode, x.mode) && ok
	ok = q.check_field(diffs, "sess.drag", e.drag, x.drag) && ok
	ok = q.check_field(diffs, "sess.tok", e.tok, x.tok) && ok
	ok = q.check_field(diffs, "sess.rev", e.rev, x.rev) && ok
	ok = q.check_field(diffs, "sess.hasT", e.has_t, x.has_t) && ok
	ok = q.check_field(diffs, "sess.tk", e.tk, x.tk) && ok
	ok = q.check_field(diffs, "sess.ta", e.ta, x.ta) && ok
	ok = q.check_field(diffs, "sess.px", e.px, x.px) && ok
	ok = q.check_field(diffs, "sess.py", e.py, x.py) && ok
	ok = q.check_field(diffs, "sess.gx", e.gx, x.gx) && ok
	ok = q.check_field(diffs, "sess.gy", e.gy, x.gy) && ok
	ok = q.check_field(diffs, "sess.sw", e.sw, x.sw) && ok
	ok = q.check_field(diffs, "sess.sh", e.sh, x.sh) && ok
	return ok
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	g := &st.g
	ok := q.check_field(diffs, "op", e.op, st.op)
	ok = compare_in(diffs, e.inp, st.inp) && ok
	ok = q.check_field(diffs, "status", e.status, st.status) && ok
	ok = q.check_field(diffs, "changed", e.changed, st.changed) && ok
	ok = q.check_list(diffs, "cat", e.cat, observe_cat(g)) && ok
	ok = q.check_list(diffs, "rows", encode_rows_exp(e.rows), observe_rows(g)) && ok
	ok = q.check_list(diffs, "hid", e.hid, observe_hidden(g)) && ok
	ok = q.check_field(diffs, "rev", e.rev, i64(bg.grid_revision(g))) && ok
	ok = q.check_field(diffs, "issued", e.issued, i64(bg.grid_tokens_issued(g))) && ok
	ok = q.check_field(diffs, "metric", e.metric, observe_metric(g)) && ok
	ok = compare_sess(diffs, e.sess, observe_sess(g)) && ok

	_, committed, _, _ := bg.grid_committed(g)
	ok = q.check_list(diffs, "cells", encode_cells_exp(e.cells), encode_cells(committed)) && ok
	view := bg.grid_view(g)
	preview := encode_cells(nil)
	if view.dragging && view.has_target {
		preview = encode_cells(view.cells)
	}
	ok = q.check_list(diffs, "pcells", encode_cells_exp(e.pcells), preview) && ok
	ghost := make([]i64, 0, context.temp_allocator)
	if view.has_ghost {
		ghost = make([]i64, 4, context.temp_allocator)
		ghost[0] = f2i(view.ghost.x)
		ghost[1] = f2i(view.ghost.y)
		ghost[2] = f2i(view.ghost.w)
		ghost[3] = f2i(view.ghost.h)
	}
	ok = q.check_list(diffs, "ghost", e.ghost, ghost) && ok

	// Previous-state witnesses come from the actual prior grid.
	p := st.prev
	ok = q.check_list(diffs, "prev.cat", e.prev.cat, p.cat) && ok
	ok = q.check_list(diffs, "prev.rows", encode_rows_exp(e.prev.rows), p.rows) && ok
	ok = q.check_list(diffs, "prev.hid", e.prev.hid, p.hid) && ok
	ok = q.check_field(diffs, "prev.rev", e.prev.rev, p.rev) && ok
	ok = q.check_field(diffs, "prev.act", e.prev.act, p.act) && ok
	ok = q.check_field(diffs, "prev.tok", e.prev.tok, p.tok) && ok
	ok = q.check_field(diffs, "prev.drag", e.prev.drag, p.drag) && ok
	ok = q.check_field(diffs, "prev.issued", e.prev.issued, p.issued) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	if st.ready {
		bg.grid_destroy(&st.g)
	}
	st^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "emaki_bento_grid",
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
