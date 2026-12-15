package main

// Real Odin replay of odin/strip/strip.qnt ITF traces.
//
// Each trace runs against a fresh emaki_strip.Strip created with
// context.allocator (which run_cli wraps in a tracking allocator), outside the
// per-step decode arena. The only decoded inputs are the op name, the `inp`
// record and, for the init row, the configuration (gap, minw, center) of the
// initial `st`. Everything else in the row is expected output: the status,
// ordered events, complete post-state and geometry are read back from the real
// Strip through its public queries and compared. Nothing expected is copied
// into the implementation. Unknown ops, malformed rows and out-of-range
// inputs are rejected. The Strip is released on every exit path (cleanup).
//
// Compared per row: op, every input field, status, the exact event sequence,
// configuration, mode, camera, focus (index, presence and pane ID), every
// column's stored width, maximize flag, active index and pane IDs, per-column
// resolved width and edges, strip width, visible order at the camera interval
// and the overview extent, position and visible order. `pre` is a model-side
// witness used by the Quint invariant and is only required to be present.

import "core:fmt"
import "core:mem"
import "core:os"
import strip ".."
import q "../../../vendor/raven/quint-odin"

// ---------------------------------------------------------------------------
// Typed decoding (reviewed adapters)

Spec_Exp :: struct {
	fixed: bool,
	a:     u64,
	b:     u64,
}

In_Exp :: struct {
	pane:   u64,
	spec:   Spec_Exp,
	step:   i64,
	idx:    u64,
	cam:    u64,
	zoom:   u32,
	center: int,
	right:  bool,
	vp:     u64,
}

Col_Exp :: struct {
	ids:  []u64,
	act:  u64,
	spec: Spec_Exp,
	mx:   bool,
}

St_Exp :: struct {
	cols:   []Col_Exp,
	focus:  u64,
	cam:    u64,
	center: int,
	ov:     bool,
	zoom:   u32,
	gap:    u64,
	minw:   u64,
}

Ev_Exp :: struct {
	k:    int,
	col:  u64,
	has:  bool,
	pane: u64,
	x:    u64,
	zoom: u32,
}

Geo_Exp :: struct {
	widths: []u64,
	lefts:  []u64,
	rights: []u64,
	total:  u64,
	vis:    []u64,
	ext:    u64,
	ovpos:  u64,
	ovvis:  []u64,
}

Cfg :: struct {
	gap:    u64,
	minw:   u64,
	center: int,
}

Action :: struct {
	op:  string,
	inp: In_Exp,
	cfg: Cfg, // only meaningful for the init row
}

Expected :: struct {
	op:     string,
	inp:    In_Exp,
	st:     St_Exp,
	evs:    []Ev_Exp,
	geo:    Geo_Exp,
	status: int,
}

VARS := []string{"op", "inp", "st", "pre", "evs", "geo", "status"}
IN_FIELDS := []string{"pane", "spec", "step", "idx", "cam", "zoom", "center", "right", "vp"}
SPEC_FIELDS := []string{"fixed", "a", "b"}
COL_FIELDS := []string{"ids", "act", "spec", "mx"}
ST_FIELDS := []string{"cols", "focus", "cam", "center", "ov", "zoom", "gap", "minw"}
EV_FIELDS := []string{"k", "col", "has", "pane", "x", "zoom"}
GEO_FIELDS := []string{"widths", "lefts", "rights", "total", "vis", "ext", "ovpos", "ovvis"}

decode_u64_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []u64, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(u64, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, u64) or_return
	}
	return out, nil
}

decode_spec :: proc(v: q.Value) -> (r: Spec_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, SPEC_FIELDS) or_return
	r.fixed = q.expect_bool(q.field_value(rec, "fixed")) or_return
	r.a = q.expect_int(q.field_value(rec, "a"), u64) or_return
	r.b = q.expect_int(q.field_value(rec, "b"), u64) or_return
	return r, nil
}

decode_in :: proc(v: q.Value) -> (r: In_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.pane = q.expect_int(q.field_value(rec, "pane"), u64) or_return
	r.spec = decode_spec(q.field_value(rec, "spec")) or_return
	r.step = q.expect_int(q.field_value(rec, "step"), i64) or_return
	r.idx = q.expect_int(q.field_value(rec, "idx"), u64) or_return
	r.cam = q.expect_int(q.field_value(rec, "cam"), u64) or_return
	r.zoom = q.expect_int(q.field_value(rec, "zoom"), u32) or_return
	r.center = q.expect_int(q.field_value(rec, "center"), int) or_return
	r.right = q.expect_bool(q.field_value(rec, "right")) or_return
	r.vp = q.expect_int(q.field_value(rec, "vp"), u64) or_return
	return r, nil
}

decode_st :: proc(v: q.Value, a: mem.Allocator) -> (r: St_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, ST_FIELDS) or_return
	list := q.expect_list(q.field_value(rec, "cols")) or_return
	r.cols = q.alloc_slice(Col_Exp, len(list), a) or_return
	for item, i in list {
		cr := q.expect_record(item) or_return
		q.require_exact_fields(cr, COL_FIELDS) or_return
		r.cols[i].ids = decode_u64_list(q.field_value(cr, "ids"), a) or_return
		r.cols[i].act = q.expect_int(q.field_value(cr, "act"), u64) or_return
		r.cols[i].spec = decode_spec(q.field_value(cr, "spec")) or_return
		r.cols[i].mx = q.expect_bool(q.field_value(cr, "mx")) or_return
	}
	r.focus = q.expect_int(q.field_value(rec, "focus"), u64) or_return
	r.cam = q.expect_int(q.field_value(rec, "cam"), u64) or_return
	r.center = q.expect_int(q.field_value(rec, "center"), int) or_return
	r.ov = q.expect_bool(q.field_value(rec, "ov")) or_return
	r.zoom = q.expect_int(q.field_value(rec, "zoom"), u32) or_return
	r.gap = q.expect_int(q.field_value(rec, "gap"), u64) or_return
	r.minw = q.expect_int(q.field_value(rec, "minw"), u64) or_return
	return r, nil
}

decode_evs :: proc(v: q.Value, a: mem.Allocator) -> (out: []Ev_Exp, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(Ev_Exp, len(list), a) or_return
	for item, i in list {
		er := q.expect_record(item) or_return
		q.require_exact_fields(er, EV_FIELDS) or_return
		out[i].k = q.expect_int(q.field_value(er, "k"), int) or_return
		out[i].col = q.expect_int(q.field_value(er, "col"), u64) or_return
		out[i].has = q.expect_bool(q.field_value(er, "has")) or_return
		out[i].pane = q.expect_int(q.field_value(er, "pane"), u64) or_return
		out[i].x = q.expect_int(q.field_value(er, "x"), u64) or_return
		out[i].zoom = q.expect_int(q.field_value(er, "zoom"), u32) or_return
	}
	return out, nil
}

decode_geo :: proc(v: q.Value, a: mem.Allocator) -> (r: Geo_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, GEO_FIELDS) or_return
	r.widths = decode_u64_list(q.field_value(rec, "widths"), a) or_return
	r.lefts = decode_u64_list(q.field_value(rec, "lefts"), a) or_return
	r.rights = decode_u64_list(q.field_value(rec, "rights"), a) or_return
	r.total = q.expect_int(q.field_value(rec, "total"), u64) or_return
	r.vis = decode_u64_list(q.field_value(rec, "vis"), a) or_return
	r.ext = q.expect_int(q.field_value(rec, "ext"), u64) or_return
	r.ovpos = q.expect_int(q.field_value(rec, "ovpos"), u64) or_return
	r.ovvis = decode_u64_list(q.field_value(rec, "ovvis"), a) or_return
	return r, nil
}

decode_cfg :: proc(v: q.Value) -> (r: Cfg, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, ST_FIELDS) or_return
	r.gap = q.expect_int(q.field_value(rec, "gap"), u64) or_return
	r.minw = q.expect_int(q.field_value(rec, "minw"), u64) or_return
	r.center = q.expect_int(q.field_value(rec, "center"), int) or_return
	return r, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	r.cfg = decode_cfg(q.field_value(row, "st")) or_return
	_ = q.expect_record(q.field_value(row, "pre")) or_return // witness: presence and shape only
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	r.st = decode_st(q.field_value(row, "st"), a) or_return
	r.evs = decode_evs(q.field_value(row, "evs"), a) or_return
	r.geo = decode_geo(q.field_value(row, "geo"), a) or_return
	r.status = q.expect_int(q.field_value(row, "status"), int) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

Op :: enum u8 {
	Init,
	Insert,
	Close,
	Focus_Step,
	Focus_Col,
	Pane_Step,
	Swap,
	Cycle,
	Max_Toggle,
	Consume,
	Expel,
	Center,
	Overview,
	Set_Cam,
	Open,
}

OP_NAMES := [Op]string {
	.Init       = "init",
	.Insert     = "insert",
	.Close      = "close",
	.Focus_Step = "focusStep",
	.Focus_Col  = "focusCol",
	.Pane_Step  = "paneStep",
	.Swap       = "swap",
	.Cycle      = "cycle",
	.Max_Toggle = "maxToggle",
	.Consume    = "consume",
	.Expel      = "expel",
	.Center     = "center",
	.Overview   = "overview",
	.Set_Cam    = "setCam",
	.Open       = "open",
}

op_from_name :: proc(name: string) -> (Op, bool) {
	for n, op in OP_NAMES {
		if n == name {
			return op, true
		}
	}
	return .Init, false
}

State :: struct {
	s:     strip.Strip, // the real owner under test
	ready: bool,
	op:    Op,
	inp:   In_Exp, // the decoded inputs that were dispatched
	res:   strip.Result,
	vp:    u64,
}

center_from_int :: proc(c: int) -> (strip.Center_Mode, bool) {
	if c < 0 || c > 2 {
		return .Never, false
	}
	return strip.Center_Mode(c), true
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || st.ready {
		return false
	}
	center, ok := center_from_int(a.cfg.center)
	if !ok {
		return false
	}
	cfg := strip.Config {
		min_width = a.cfg.minw,
		gap       = a.cfg.gap,
		center    = center,
	}
	if strip.init(&st.s, cfg, context.allocator) != .Ok {
		return false
	}
	st.ready = true
	st.op = .Init
	st.inp = a.inp
	st.res = {}
	st.vp = a.inp.vp
	return true
}

spec_of :: proc(s: Spec_Exp) -> (strip.Width_Spec, bool) {
	if s.fixed {
		return strip.fixed_width(s.a), true
	}
	if s.a > u64(max(u32)) || s.b > u64(max(u32)) {
		return {}, false
	}
	return strip.proportion(u32(s.a), u32(s.b)), true
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {
		return false
	}
	op, known := op_from_name(a.op)
	if !known || op == .Init {
		return false
	}
	in_ := a.inp
	cmd: strip.Command
	switch op {
	case .Init:
		return false
	case .Insert:
		spec, ok := spec_of(in_.spec)
		if !ok {
			return false
		}
		cmd = strip.cmd_insert_column_after(in_.pane, spec)
	case .Close:
		cmd = strip.cmd_close_pane(in_.pane)
	case .Focus_Step:
		cmd = strip.cmd_focus_step(in_.step)
	case .Focus_Col:
		cmd = strip.cmd_focus_column(in_.idx)
	case .Pane_Step:
		cmd = strip.cmd_focus_pane_step(in_.step)
	case .Swap:
		cmd = strip.cmd_swap_columns(in_.right)
	case .Cycle:
		cmd = strip.cmd_cycle_width_preset()
	case .Max_Toggle:
		cmd = strip.cmd_toggle_maximize()
	case .Consume:
		cmd = strip.cmd_consume_right_into_focused()
	case .Expel:
		cmd = strip.cmd_expel_active_from_focused()
	case .Center:
		center, ok := center_from_int(in_.center)
		if !ok {
			return false
		}
		cmd = strip.cmd_set_center_mode(center)
	case .Overview:
		cmd = strip.cmd_toggle_overview(in_.zoom)
	case .Set_Cam:
		cmd = strip.cmd_set_camera_x(in_.cam)
	case .Open:
		spec, ok := spec_of(in_.spec)
		if !ok {
			return false
		}
		cmd = strip.cmd_open_adjacent(in_.pane, spec)
	}
	st.op = op
	st.inp = in_
	st.vp = in_.vp
	st.res = strip.apply(&st.s, cmd, in_.vp)
	return true
}

// ---------------------------------------------------------------------------
// Comparison

fname :: proc(pfx, f: string) -> string {
	return fmt.tprintf("%s.%s", pfx, f)
}

status_code :: proc(s: strip.Status) -> int {
	#partial switch s {
	case .Ok:
		return 0
	case .Duplicate_Pane:
		return 1
	}
	return 100 + int(s)
}

// Visible indexes at [start, end) through the public cursor; an invalid
// interval yields nothing (the model returns the empty list for a >= b).
visible_list :: proc(s: ^strip.Strip, vp, start, end: u64) -> []u64 {
	out := make([dynamic]u64, context.temp_allocator)
	c, ok := strip.visible_columns(s, vp, start, end)
	if ok {
		for sp in strip.cursor_next(&c) {
			append(&out, sp.index)
		}
	}
	return out[:]
}

sat_add :: proc(a, b: u64) -> u64 {
	if a > max(u64) - b {
		return max(u64)
	}
	return a + b
}

compare_spec :: proc(diffs: ^[dynamic]q.Field_Diff, pfx: string, e: Spec_Exp, w: strip.Width_Spec) -> bool {
	ok := q.check_field(diffs, fname(pfx, "fixed"), e.fixed, w.kind == .Fixed)
	if w.kind == .Fixed {
		ok = q.check_field(diffs, fname(pfx, "a"), e.a, w.fixed) && ok
		ok = q.check_field(diffs, fname(pfx, "b"), e.b, u64(0)) && ok
	} else {
		ok = q.check_field(diffs, fname(pfx, "a"), e.a, u64(w.num)) && ok
		ok = q.check_field(diffs, fname(pfx, "b"), e.b, u64(w.den)) && ok
	}
	return ok
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	s := &st.s
	ok = q.check_field(diffs, "op", e.op, OP_NAMES[st.op]) && ok
	ok = q.check_field(diffs, "inp.pane", e.inp.pane, st.inp.pane) && ok
	ok = compare_spec_input(diffs, e.inp.spec, st.inp.spec) && ok
	ok = q.check_field(diffs, "inp.step", e.inp.step, st.inp.step) && ok
	ok = q.check_field(diffs, "inp.idx", e.inp.idx, st.inp.idx) && ok
	ok = q.check_field(diffs, "inp.cam", e.inp.cam, st.inp.cam) && ok
	ok = q.check_field(diffs, "inp.zoom", e.inp.zoom, st.inp.zoom) && ok
	ok = q.check_field(diffs, "inp.center", e.inp.center, st.inp.center) && ok
	ok = q.check_field(diffs, "inp.right", e.inp.right, st.inp.right) && ok
	ok = q.check_field(diffs, "inp.vp", e.inp.vp, st.inp.vp) && ok
	ok = q.check_field(diffs, "status", e.status, status_code(st.res.status)) && ok

	// Ordered events.
	ok = q.check_field(diffs, "evs.count", len(e.evs), st.res.count) && ok
	for i in 0 ..< min(len(e.evs), st.res.count) {
		a := st.res.events[i]
		x := e.evs[i]
		lbl := fmt.tprintf("evs[%d]", i)
		code: int
		switch a.kind {
		case .Layout_Changed:
			code = 0
		case .Focus_Changed:
			code = 1
		case .Camera_Target:
			code = 2
		case .Mode_Changed:
			code = 3
		case .Pane_Removed:
			code = 4
		}
		ok = q.check_field(diffs, fname(lbl, "k"), x.k, code) && ok
		ok = q.check_field(diffs, fname(lbl, "col"), x.col, a.column) && ok
		ok = q.check_field(diffs, fname(lbl, "has"), x.has, a.has_pane) && ok
		ok = q.check_field(diffs, fname(lbl, "pane"), x.pane, a.pane) && ok
		ok = q.check_field(diffs, fname(lbl, "x"), x.x, a.camera_x) && ok
		ok = q.check_field(diffs, fname(lbl, "zoom"), x.zoom, a.mode.zoom_pct) && ok
	}

	// Post-state through the public queries.
	snap, live := strip.snapshot(s)
	ok = q.check_field(diffs, "st.live", true, live) && ok
	if !live {
		return false
	}
	ok = q.check_field(diffs, "st.gap", e.st.gap, snap.gap) && ok
	ok = q.check_field(diffs, "st.minw", e.st.minw, snap.min_width) && ok
	ok = q.check_field(diffs, "st.center", e.st.center, int(snap.center)) && ok
	ok = q.check_field(diffs, "st.ov", e.st.ov, snap.mode.kind == .Overview) && ok
	ok = q.check_field(diffs, "st.zoom", e.st.zoom, snap.mode.zoom_pct) && ok
	ok = q.check_field(diffs, "st.cam", e.st.cam, snap.camera_x) && ok
	ok = q.check_field(diffs, "st.focus", e.st.focus, snap.focus_column) && ok
	ok = q.check_field(diffs, "st.ncols", u64(len(e.st.cols)), snap.columns) && ok
	// Focus presence and ID come from the expected columns, not the actual ones.
	want_has := len(e.st.cols) > 0 && e.st.focus < u64(len(e.st.cols))
	ok = q.check_field(diffs, "st.has_focus_pane", want_has, snap.has_focus_pane) && ok
	if want_has {
		fc := e.st.cols[e.st.focus]
		if fc.act < u64(len(fc.ids)) {
			ok = q.check_field(diffs, "st.focus_pane", fc.ids[fc.act], snap.focus_pane) && ok
		}
	} else {
		// An empty strip reports a zero focus pane.
		ok = q.check_field(diffs, "st.focus_pane", u64(0), snap.focus_pane) && ok
	}
	for c, i in e.st.cols {
		lbl := fmt.tprintf("st.cols[%d]", i)
		info, cok := strip.column_at(s, u64(i))
		ok = q.check_field(diffs, fname(lbl, "present"), true, cok) && ok
		if !cok {
			continue
		}
		ok = compare_spec(diffs, fname(lbl, "spec"), c.spec, info.width) && ok
		ok = q.check_field(diffs, fname(lbl, "mx"), c.mx, info.maximized) && ok
		ok = q.check_field(diffs, fname(lbl, "act"), c.act, info.active) && ok
		ok = q.check_field(diffs, fname(lbl, "npanes"), u64(len(c.ids)), info.panes) && ok
		got := make([]u64, info.panes, context.temp_allocator)
		for j in 0 ..< info.panes {
			id, pok := strip.pane_at(s, u64(i), j)
			if !pok {
				ok = q.check_field(diffs, fname(lbl, "pane_present"), true, false) && ok
			}
			got[j] = id
		}
		ok = q.check_list(diffs, fname(lbl, "ids"), c.ids, got) && ok
		for id, j in c.ids {
			loc, fok := strip.find_pane(s, id)
			if !fok || loc.column != u64(i) || loc.index != u64(j) {
				ok = q.check_field(diffs, fname(lbl, "find_pane"), true, false) && ok
			}
		}
	}
	_, past := strip.column_at(s, u64(len(e.st.cols)))
	ok = q.check_field(diffs, "st.past_end", false, past) && ok

	// Geometry at the step's viewport.
	vp := st.vp
	n := len(e.st.cols)
	widths := make([]u64, n, context.temp_allocator)
	lefts := make([]u64, n, context.temp_allocator)
	rights := make([]u64, n, context.temp_allocator)
	for i in 0 ..< n {
		widths[i], _ = strip.column_width(s, u64(i), vp)
		lefts[i] = strip.col_left(s, u64(i), vp)
		rights[i] = strip.col_right(s, u64(i), vp)
	}
	ok = q.check_list(diffs, "geo.widths", e.geo.widths, widths) && ok
	ok = q.check_list(diffs, "geo.lefts", e.geo.lefts, lefts) && ok
	ok = q.check_list(diffs, "geo.rights", e.geo.rights, rights) && ok
	ok = q.check_field(diffs, "geo.total", e.geo.total, strip.strip_width(s, vp)) && ok
	ok = q.check_list(diffs, "geo.vis", e.geo.vis, visible_list(s, vp, snap.camera_x, sat_add(snap.camera_x, vp))) && ok

	ext: u64
	ovpos: u64
	ovvis: []u64
	if snap.mode.kind == .Overview {
		ext = strip.overview_extent(vp, snap.mode.zoom_pct)
		ovpos = strip.overview_initial_position(s, vp, snap.mode.zoom_pct)
		a0, b0 := strip.overview_range(s, vp, snap.mode.zoom_pct, ovpos)
		ovvis = visible_list(s, vp, a0, b0)
	}
	ok = q.check_field(diffs, "geo.ext", e.geo.ext, ext) && ok
	ok = q.check_field(diffs, "geo.ovpos", e.geo.ovpos, ovpos) && ok
	ok = q.check_list(diffs, "geo.ovvis", e.geo.ovvis, ovvis) && ok
	return ok
}

compare_spec_input :: proc(diffs: ^[dynamic]q.Field_Diff, e, a: Spec_Exp) -> bool {
	ok := q.check_field(diffs, "inp.spec.fixed", e.fixed, a.fixed)
	ok = q.check_field(diffs, "inp.spec.a", e.a, a.a) && ok
	ok = q.check_field(diffs, "inp.spec.b", e.b, a.b) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	if st.ready {
		strip.release(&st.s)
	}
	st^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "emaki_strip",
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
