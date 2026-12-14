package main

// Real Odin replay of odin/drawing_input/input.qnt ITF traces.
//
// Each trace runs against a fresh document (id 7, title "q") and a fresh
// controller. The only inputs applied to production are the decoded fields of
// `row.inp` (op, button, token, position, arg, on, bad). Expected tokens,
// geometry and state are never fed to the code. Every row is compared with the
// public surface only: the dispatch Result, input.state, input.preview,
// input.world, and the document's public fields and queries.
//
// The model keeps shapes as {id, kind, a, b, pts, stroke, fill, width}; the
// replay maps each production shape to that form (exact integer coordinates,
// swatch indices, tenths) and compares the ordered contents. Stack contents are
// checked on a second binding that replays the input prefix, is detached, and
// then walks drawing's undo and redo in both directions; the primary owner is
// never disturbed. The token counter is private to the controller and is
// checked through the tokens it issues.
//
// Memory: values decoded for a step live in the driver's per-step arena.
// Persistent state (documents, controllers, input log, previous snapshot) uses
// context.allocator, which `run_cli` wraps in a tracking allocator.

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import input ".."
import dr "../../drawing"
import q "../../../vendor/raven/quint-odin"

DOC_ID :: 7
DOC_TITLE :: "q"
INEXACT :: -1_000_000_007

SWATCH: [3]dr.Rgba
PREVIEW_ALPHA :: f32(0.85)
FILL_ALPHA :: f32(0.18)

// Same run-time f32(v) / 255 as Rust Rgba::from_u8, evaluated independently.
u8c :: proc "contextless" (v: u8) -> f32 {
	return f32(v) / 255
}

@(init)
init_palette :: proc "contextless" () {
	SWATCH[0] = dr.Rgba{u8c(136), u8c(192), u8c(208), u8c(255)}
	SWATCH[1] = dr.Rgba{u8c(163), u8c(190), u8c(140), u8c(255)}
	SWATCH[2] = dr.Rgba{u8c(191), u8c(97), u8c(106), u8c(255)}
}

nan_f32 :: proc() -> f32 {
	return transmute(f32)u32(0x7FC00000)
}

// ---------------------------------------------------------------------------
// Typed action and expected row, decoded by hand (reviewed adapters).

Pt :: struct {
	x, y: int,
}

Action :: struct {
	op:     string,
	button: int,
	tok:    u64,
	pos:    Pt,
	arg:    int,
	on:     bool,
	bad:    bool,
}

Exp_Shape :: struct {
	id:     u64,
	kind:   int,
	a, b:   Pt,
	pts:    []Pt,
	stroke: int,
	fill:   int,
	width:  int,
}

Exp_Doc :: struct {
	shapes:  []Exp_Shape,
	undo_s:  [][]Exp_Shape,
	redo_s:  [][]Exp_Shape,
	next_id: u64,
	sel_on:  bool,
	sel_id:  u64,
	tool:    int,
	color:   int,
	width:   int,
	cx, cy:  int,
	cz:      int,
	zexact:  bool,
}

Exp_Ctl :: struct {
	editable: bool,
	b_on:     bool,
	ox, oy:   int,
	counter:  u64,
	left:     u64,
	middle:   u64,
	start:    Pt,
	cur:      Pt,
	path:     []Pt,
	prev:     Pt,
}

Exp_Out :: struct {
	changed:  bool,
	redraw:   bool,
	focus:    bool,
	added_on: bool,
	added:    u64,
	err:      string,
}

Exp_Prev :: struct {
	on:    bool,
	kind:  int,
	a, b:  Pt,
	pts:   []Pt,
	color: int,
	width: int,
}

Exp_Wp :: struct {
	chk, ok: bool,
	x, y:    int,
}

Expected :: struct {
	op:      string,
	out:     Exp_Out,
	doc:     Exp_Doc,
	ctl:     Exp_Ctl,
	pre_doc: Exp_Doc,
	pre_ctl: Exp_Ctl,
	pv:      Exp_Prev,
	wp:      Exp_Wp,
}

VARS := []string{"row"}
ROW_FIELDS := []string{"inp", "out", "doc", "ctl", "pre_doc", "pre_ctl", "pv", "wp"}
INP_FIELDS := []string{"op", "button", "tok", "pos", "arg", "on", "bad"}
SHAPE_FIELDS := []string{"id", "kind", "a", "b", "pts", "stroke", "fill", "width"}
DOC_FIELDS := []string {
	"shapes", "undo_s", "redo_s", "next_id", "sel_on", "sel_id", "tool", "color", "width", "cx", "cy",
	"cz", "zexact",
}
CTL_FIELDS := []string{"editable", "b_on", "ox", "oy", "counter", "left", "middle", "start", "cur", "path", "prev"}
OUT_FIELDS := []string{"changed", "redraw", "focus", "added_on", "added", "err"}
PREV_FIELDS := []string{"on", "kind", "a", "b", "pts", "color", "width"}
WP_FIELDS := []string{"chk", "ok", "x", "y"}

decode_pt :: proc(v: q.Value) -> (p: Pt, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, []string{"x", "y"}) or_return
	p.x = q.expect_int(q.field_value(rec, "x"), int) or_return
	p.y = q.expect_int(q.field_value(rec, "y"), int) or_return
	return p, nil
}

decode_pts :: proc(v: q.Value, a: mem.Allocator) -> (out: []Pt, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(Pt, len(list), a) or_return
	for item, k in list {
		out[k] = decode_pt(item) or_return
	}
	return out, nil
}

decode_shape :: proc(v: q.Value, a: mem.Allocator) -> (s: Exp_Shape, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, SHAPE_FIELDS) or_return
	s.id = q.expect_int(q.field_value(rec, "id"), u64) or_return
	s.kind = q.expect_int(q.field_value(rec, "kind"), int) or_return
	s.a = decode_pt(q.field_value(rec, "a")) or_return
	s.b = decode_pt(q.field_value(rec, "b")) or_return
	s.pts = decode_pts(q.field_value(rec, "pts"), a) or_return
	s.stroke = q.expect_int(q.field_value(rec, "stroke"), int) or_return
	s.fill = q.expect_int(q.field_value(rec, "fill"), int) or_return
	s.width = q.expect_int(q.field_value(rec, "width"), int) or_return
	return s, nil
}

decode_shapes :: proc(v: q.Value, a: mem.Allocator) -> (out: []Exp_Shape, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(Exp_Shape, len(list), a) or_return
	for item, k in list {
		out[k] = decode_shape(item, a) or_return
	}
	return out, nil
}

decode_stack :: proc(v: q.Value, a: mem.Allocator) -> (out: [][]Exp_Shape, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice([]Exp_Shape, len(list), a) or_return
	for item, k in list {
		out[k] = decode_shapes(item, a) or_return
	}
	return out, nil
}

decode_doc :: proc(v: q.Value, a: mem.Allocator) -> (r: Exp_Doc, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, DOC_FIELDS) or_return
	r.shapes = decode_shapes(q.field_value(rec, "shapes"), a) or_return
	r.undo_s = decode_stack(q.field_value(rec, "undo_s"), a) or_return
	r.redo_s = decode_stack(q.field_value(rec, "redo_s"), a) or_return
	r.next_id = q.expect_int(q.field_value(rec, "next_id"), u64) or_return
	r.sel_on = q.expect_bool(q.field_value(rec, "sel_on")) or_return
	r.sel_id = q.expect_int(q.field_value(rec, "sel_id"), u64) or_return
	r.tool = q.expect_int(q.field_value(rec, "tool"), int) or_return
	r.color = q.expect_int(q.field_value(rec, "color"), int) or_return
	r.width = q.expect_int(q.field_value(rec, "width"), int) or_return
	r.cx = q.expect_int(q.field_value(rec, "cx"), int) or_return
	r.cy = q.expect_int(q.field_value(rec, "cy"), int) or_return
	r.cz = q.expect_int(q.field_value(rec, "cz"), int) or_return
	r.zexact = q.expect_bool(q.field_value(rec, "zexact")) or_return
	return r, nil
}

decode_ctl :: proc(v: q.Value, a: mem.Allocator) -> (r: Exp_Ctl, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, CTL_FIELDS) or_return
	r.editable = q.expect_bool(q.field_value(rec, "editable")) or_return
	r.b_on = q.expect_bool(q.field_value(rec, "b_on")) or_return
	r.ox = q.expect_int(q.field_value(rec, "ox"), int) or_return
	r.oy = q.expect_int(q.field_value(rec, "oy"), int) or_return
	r.counter = q.expect_int(q.field_value(rec, "counter"), u64) or_return
	r.left = q.expect_int(q.field_value(rec, "left"), u64) or_return
	r.middle = q.expect_int(q.field_value(rec, "middle"), u64) or_return
	r.start = decode_pt(q.field_value(rec, "start")) or_return
	r.cur = decode_pt(q.field_value(rec, "cur")) or_return
	r.path = decode_pts(q.field_value(rec, "path"), a) or_return
	r.prev = decode_pt(q.field_value(rec, "prev")) or_return
	return r, nil
}

decode_out :: proc(v: q.Value) -> (r: Exp_Out, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, OUT_FIELDS) or_return
	r.changed = q.expect_bool(q.field_value(rec, "changed")) or_return
	r.redraw = q.expect_bool(q.field_value(rec, "redraw")) or_return
	r.focus = q.expect_bool(q.field_value(rec, "focus")) or_return
	r.added_on = q.expect_bool(q.field_value(rec, "added_on")) or_return
	r.added = q.expect_int(q.field_value(rec, "added"), u64) or_return
	r.err = q.expect_string(q.field_value(rec, "err")) or_return
	return r, nil
}

decode_prev :: proc(v: q.Value, a: mem.Allocator) -> (r: Exp_Prev, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, PREV_FIELDS) or_return
	r.on = q.expect_bool(q.field_value(rec, "on")) or_return
	r.kind = q.expect_int(q.field_value(rec, "kind"), int) or_return
	r.a = decode_pt(q.field_value(rec, "a")) or_return
	r.b = decode_pt(q.field_value(rec, "b")) or_return
	r.pts = decode_pts(q.field_value(rec, "pts"), a) or_return
	r.color = q.expect_int(q.field_value(rec, "color"), int) or_return
	r.width = q.expect_int(q.field_value(rec, "width"), int) or_return
	return r, nil
}

decode_wp :: proc(v: q.Value) -> (r: Exp_Wp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, WP_FIELDS) or_return
	r.chk = q.expect_bool(q.field_value(rec, "chk")) or_return
	r.ok = q.expect_bool(q.field_value(rec, "ok")) or_return
	r.x = q.expect_int(q.field_value(rec, "x"), int) or_return
	r.y = q.expect_int(q.field_value(rec, "y"), int) or_return
	return r, nil
}

decode_inp :: proc(v: q.Value) -> (r: Action, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, INP_FIELDS) or_return
	r.op = q.expect_string(q.field_value(rec, "op")) or_return
	r.button = q.expect_int(q.field_value(rec, "button"), int) or_return
	r.tok = q.expect_int(q.field_value(rec, "tok"), u64) or_return
	r.pos = decode_pt(q.field_value(rec, "pos")) or_return
	r.arg = q.expect_int(q.field_value(rec, "arg"), int) or_return
	r.on = q.expect_bool(q.field_value(rec, "on")) or_return
	r.bad = q.expect_bool(q.field_value(rec, "bad")) or_return
	return r, nil
}

row_record :: proc(row: q.Record) -> (rec: q.Record, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	rec = q.expect_record(q.field_value(row, "row")) or_return
	q.require_exact_fields(rec, ROW_FIELDS) or_return
	return rec, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	rec := row_record(row) or_return
	return decode_inp(q.field_value(rec, "inp"))
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	rec := row_record(row) or_return
	inp := decode_inp(q.field_value(rec, "inp")) or_return
	r.op = inp.op
	r.out = decode_out(q.field_value(rec, "out")) or_return
	r.doc = decode_doc(q.field_value(rec, "doc"), a) or_return
	r.ctl = decode_ctl(q.field_value(rec, "ctl"), a) or_return
	r.pre_doc = decode_doc(q.field_value(rec, "pre_doc"), a) or_return
	r.pre_ctl = decode_ctl(q.field_value(rec, "pre_ctl"), a) or_return
	r.pv = decode_prev(q.field_value(rec, "pv"), a) or_return
	r.wp = decode_wp(q.field_value(rec, "wp")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Production -> model mapping (exact or a sentinel)

f2i :: proc(f: f32) -> int {
	if !(abs(f) < 1e9) {
		return INEXACT
	}
	r := int(math.round(f))
	if f32(r) != f {
		return INEXACT
	}
	return r
}

pt_of :: proc(p: dr.Pt) -> Pt {
	return Pt{f2i(p.x), f2i(p.y)}
}

pt_is :: proc(want: Pt, got: dr.Pt) -> bool {
	return f32(want.x) == got.x && f32(want.y) == got.y
}

// Width in tenths of a pixel, or a sentinel when it is not one.
tenths :: proc(w: f32) -> int {
	if !(abs(w) < 1e8) {
		return INEXACT
	}
	t := int(math.round(w * 10))
	if f32(t) / 10 != w {
		return INEXACT
	}
	return t
}

swatch_index :: proc(c: dr.Rgba, alpha: f32) -> int {
	for s, k in SWATCH {
		if c == (dr.Rgba{s[0], s[1], s[2], alpha}) {
			return k
		}
	}
	return -1
}

fill_index :: proc(o: dr.Opt(dr.Rgba)) -> int {
	if !o.present {
		return -1
	}
	k := swatch_index(o.value, FILL_ALPHA)
	if k < 0 {
		return -2
	}
	return k
}

kind_tag :: proc(kind: dr.Shape_Kind) -> int {
	switch _ in kind {
	case dr.Freehand:
		return 0
	case dr.Rect:
		return 1
	case dr.Ellipse:
		return 2
	case dr.Line:
		return 3
	case dr.Arrow:
		return 4
	case dr.Text:
		return -1
	case nil:
		return -1
	}
	return -1
}

corners :: proc(kind: dr.Shape_Kind) -> (a, b: dr.Pt) {
	switch k in kind {
	case dr.Rect:
		return k.a, k.b
	case dr.Ellipse:
		return k.a, k.b
	case dr.Line:
		return k.a, k.b
	case dr.Arrow:
		return k.a, k.b
	case dr.Freehand:
		if len(k.points) > 0 {
			return k.points[0], k.points[len(k.points)-1]
		}
	case dr.Text, nil:
	}
	return {}, {}
}

points_of :: proc(kind: dr.Shape_Kind) -> []dr.Pt {
	if f, ok := kind.(dr.Freehand); ok {
		return f.points
	}
	return nil
}

map_pts :: proc(src: []dr.Pt, a: mem.Allocator) -> []Pt {
	out := make([]Pt, len(src), a)
	for p, k in src {
		out[k] = pt_of(p)
	}
	return out
}

summarize :: proc(s: dr.Shape, a: mem.Allocator) -> Exp_Shape {
	r := Exp_Shape {
		id     = s.id,
		kind   = kind_tag(s.kind),
		stroke = swatch_index(s.stroke, SWATCH[0][3]),
		fill   = fill_index(s.fill),
		width  = tenths(s.stroke_width),
	}
	ca, cb := corners(s.kind)
	r.a = pt_of(ca)
	r.b = pt_of(cb)
	r.pts = map_pts(points_of(s.kind), a)
	return r
}

summarize_all :: proc(items: []dr.Shape, a: mem.Allocator) -> []Exp_Shape {
	out := make([]Exp_Shape, len(items), a)
	for s, k in items {
		out[k] = summarize(s, a)
	}
	return out
}

pts_equal :: proc(a, b: []Pt) -> bool {
	if len(a) != len(b) {
		return false
	}
	for p, k in a {
		if p != b[k] {
			return false
		}
	}
	return true
}

shape_equal :: proc(a, b: Exp_Shape) -> bool {
	return a.id == b.id && a.kind == b.kind && a.a == b.a && a.b == b.b && pts_equal(a.pts, b.pts) &&
		a.stroke == b.stroke && a.fill == b.fill && a.width == b.width
}

check_shapes :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, want, got: []Exp_Shape) -> bool {
	equal := len(want) == len(got)
	if equal {
		for s, k in want {
			if !shape_equal(s, got[k]) {
				equal = false
				break
			}
		}
	}
	if equal {
		return true
	}
	append(diffs, q.Field_Diff{name, fmt.tprintf("%v", want), fmt.tprintf("%v", got)})
	return false
}

// Compare a newest-first walk with a bottom-to-top model stack.
check_stack :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, want: [][]Exp_Shape, got: [][]Exp_Shape) -> bool {
	if len(want) != len(got) {
		append(diffs, q.Field_Diff{fmt.tprintf("%s length", name), fmt.tprintf("%d", len(want)), fmt.tprintf("%d", len(got))})
		return false
	}
	ok := true
	for k in 0 ..< len(got) {
		ok = check_shapes(diffs, fmt.tprintf("%s[top-%d]", name, k), want[len(want) - 1 - k], got[k]) && ok
	}
	return ok
}

check_pt :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, want: Pt, got: dr.Pt) -> bool {
	if pt_is(want, got) {
		return true
	}
	append(diffs, q.Field_Diff{name, fmt.tprintf("%v", want), fmt.tprintf("%v", got)})
	return false
}

check_pts :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, want: []Pt, got: []dr.Pt) -> bool {
	equal := len(want) == len(got)
	if equal {
		for p, k in want {
			if !pt_is(p, got[k]) {
				equal = false
				break
			}
		}
	}
	if equal {
		return true
	}
	append(diffs, q.Field_Diff{name, fmt.tprintf("%v", want), fmt.tprintf("%v", got)})
	return false
}

err_name :: proc(e: dr.Error) -> string {
	switch e {
	case .None:
		return "none"
	case .Invalid_Data:
		return "invalid"
	case .Duplicate_Id:
		return "duplicate_id"
	case .Id_Exhausted:
		return "id_exhausted"
	case .Invalid_Utf8:
		return "invalid_utf8"
	case .Overflow:
		return "overflow"
	case .Out_Of_Memory:
		return "out_of_memory"
	}
	return "unknown"
}

// ---------------------------------------------------------------------------
// Applying decoded inputs to the production API. Shared by the binding under
// test and the second binding that walks the stacks.

op_literal :: proc(op: string) -> string {
	switch op {
	case "init":
		return "init"
	case "rebind":
		return "rebind"
	case "bounds":
		return "bounds"
	case "editable":
		return "editable"
	case "tool":
		return "tool"
	case "color":
		return "color"
	case "thin":
		return "thin"
	case "thick":
		return "thick"
	case "undo":
		return "undo"
	case "redo":
		return "redo"
	case "zoom_out":
		return "zoom_out"
	case "zoom_in":
		return "zoom_in"
	case "down":
		return "down"
	case "move":
		return "move"
	case "up":
		return "up"
	case "cancel":
		return "cancel"
	case "focus_lost":
		return "focus_lost"
	}
	return ""
}

button_of :: proc(b: int) -> (input.Button, bool) {
	switch b {
	case 0:
		return .Left, true
	case 1:
		return .Middle, true
	}
	return .Left, false
}

// Returns false for a malformed input (never for a production error).
apply_action :: proc(doc: ^dr.Canvas_Doc, ctl: ^input.Controller, a: Action, res: ^input.Result) -> bool {
	res^ = {}
	pos := dr.Pt{f32(a.pos.x), f32(a.pos.y)}
	wire := pos // the position actually sent: NaN when the model says bad
	if a.bad {
		wire.x = nan_f32()
	}
	cmd: input.Command
	switch a.op {
	case "rebind":
		if a.arg <= 0 {
			return false
		}
		input.destroy(ctl)
		doc.camera = dr.Canvas_Camera{pos.x, pos.y, f32(a.arg) / 100}
		return input.init(ctl, doc, a.on) == .None
	case "bounds":
		if a.bad {
			cmd = input.Set_Bounds{{true, input.Bounds{pos, dr.Pt{0, 10}}}}
		} else if a.on {
			cmd = input.Set_Bounds{{true, input.Bounds{pos, dr.Pt{200, 200}}}}
		} else {
			cmd = input.Set_Bounds{}
		}
	case "editable":
		cmd = input.Set_Editable{a.on}
	case "tool":
		switch a.arg {
		case 0 ..= 5:
			cmd = input.Set_Tool{dr.Draw_Tool(u8(a.arg))}
		case 9:
			cmd = input.Set_Tool{transmute(dr.Draw_Tool)u8(9)}
		case:
			return false
		}
	case "color":
		switch a.arg {
		case 0 ..= 2:
			cmd = input.Set_Color{input.Swatch(u8(a.arg))}
		case 7:
			cmd = input.Set_Color{transmute(input.Swatch)u8(7)}
		case:
			return false
		}
	case "thin":
		cmd = input.Toolbar{.Thin}
	case "thick":
		cmd = input.Toolbar{.Thick}
	case "undo":
		cmd = input.Toolbar{.Undo}
	case "redo":
		cmd = input.Toolbar{.Redo}
	case "zoom_out":
		cmd = input.Toolbar{.Zoom_Out}
	case "zoom_in":
		cmd = input.Toolbar{.Zoom_In}
	case "down":
		b, ok := button_of(a.button)
		if !ok {
			return false
		}
		cmd = input.Down{b, wire}
	case "move":
		cmd = input.Move{a.tok, wire}
	case "up":
		b, ok := button_of(a.button)
		if !ok {
			return false
		}
		cmd = input.Up{b, a.tok, wire}
	case "cancel":
		cmd = input.Cancel{}
	case "focus_lost":
		cmd = input.Focus_Lost{}
	case:
		return false
	}
	res^ = input.dispatch(ctl, cmd)
	return true
}

// ---------------------------------------------------------------------------
// Implementation state

Pre :: struct {
	shapes:   []Exp_Shape, // owned (shapes and their points)
	next:     u64,
	sel:      dr.Opt(u64),
	undo:     int,
	redo:     int,
	tool:     int,
	color:    int,
	width:    int,
	camera:   dr.Canvas_Camera,
	st:       input.State, // path is replaced by the owned copy below
	path:     []dr.Pt, // owned
}

State :: struct {
	doc:   dr.Canvas_Doc,
	ctl:   input.Controller,
	ready: bool,
	op:    string, // literal from the applied action
	res:   input.Result,
	pos:   Pt, // probe position
	log:   [dynamic]Action, // applied inputs after init (literal ops)
	pre:   Pre,
}

free_summary :: proc(items: []Exp_Shape) {
	for s in items {
		delete(s.pts)
	}
	delete(items)
}

release_pre :: proc(p: ^Pre) {
	free_summary(p.shapes)
	delete(p.path)
	p^ = {}
}

capture_pre :: proc(s: ^State) {
	release_pre(&s.pre)
	p := &s.pre
	p.shapes = summarize_all(dr.shapes(&s.doc), context.allocator)
	p.next = dr.next_shape_id(&s.doc)
	p.sel = s.doc.selected_id
	p.undo, p.redo = dr.history_depths(&s.doc)
	p.tool = int(s.doc.tool)
	p.color = swatch_index(s.doc.active_color, SWATCH[0][3])
	p.width = tenths(s.doc.stroke_width)
	p.camera = s.doc.camera
	p.st = input.state(&s.ctl)
	p.path = make([]dr.Pt, len(p.st.path))
	copy(p.path, p.st.path)
	p.st.path = nil
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	if dr.canvas_init(&s.doc, DOC_ID, DOC_TITLE) != .None {
		return false
	}
	if input.init(&s.ctl, &s.doc, true) != .None {
		dr.canvas_destroy(&s.doc)
		return false
	}
	s.ready = true
	s.op = "init"
	s.res = {}
	s.pos = {}
	capture_pre(s)
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	lit := op_literal(a.op)
	if lit == "" || lit == "init" {
		return false
	}
	capture_pre(s)
	if !apply_action(&s.doc, &s.ctl, a, &s.res) {
		return false
	}
	s.op = lit
	s.pos = a.pos
	kept := a
	kept.op = lit
	append(&s.log, kept)
	return true
}

// ---------------------------------------------------------------------------
// Comparison

cam_equal :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, e: Exp_Doc, got: dr.Canvas_Camera) -> bool {
	ok := true
	wx := f32(e.cx)
	wy := f32(e.cy)
	wz := f32(e.cz) / 100
	if wx != got.pan_x {
		append(diffs, q.Field_Diff{fmt.tprintf("%s.pan_x", name), fmt.tprintf("%v", wx), fmt.tprintf("%v", got.pan_x)})
		ok = false
	}
	if wy != got.pan_y {
		append(diffs, q.Field_Diff{fmt.tprintf("%s.pan_y", name), fmt.tprintf("%v", wy), fmt.tprintf("%v", got.pan_y)})
		ok = false
	}
	// Exact zooms are decoded bit for bit; the toolbar lattice outside them is
	// compared within an f32 accumulation tolerance.
	near := wz == got.zoom || (!e.zexact && abs(wz - got.zoom) <= 1e-5 * max(f32(1), abs(wz)))
	if !near {
		append(diffs, q.Field_Diff{fmt.tprintf("%s.zoom", name), fmt.tprintf("%v", wz), fmt.tprintf("%v", got.zoom)})
		ok = false
	}
	return ok
}

// Second binding: replay the input prefix, detach, then walk undo and redo from
// the boundary. Snapshots are newest first, matching the stack tops of the model.
walk_stacks :: proc(log: []Action, undo_out, redo_out: ^[dynamic][]Exp_Shape, allocator: mem.Allocator) -> bool {
	doc: dr.Canvas_Doc
	if dr.canvas_init(&doc, DOC_ID, DOC_TITLE) != .None {
		return false
	}
	ctl: input.Controller
	defer dr.canvas_destroy(&doc)
	defer input.destroy(&ctl) // runs first: controller before document
	if input.init(&ctl, &doc, true) != .None {
		return false
	}
	res: input.Result
	for a in log {
		if !apply_action(&doc, &ctl, a, &res) {
			return false
		}
	}
	input.destroy(&ctl) // detach before touching drawing history directly
	n := 0
	for dr.undo(&doc) {
		append(undo_out, summarize_all(dr.shapes(&doc), allocator))
		n += 1
	}
	for _ in 0 ..< n {
		if !dr.redo(&doc) {
			return false
		}
	}
	m := 0
	for dr.redo(&doc) {
		append(redo_out, summarize_all(dr.shapes(&doc), allocator))
		m += 1
	}
	for _ in 0 ..< m {
		if !dr.undo(&doc) {
			return false
		}
	}
	u, r := dr.history_depths(&doc)
	return u == n && r == m
}

compare_doc_state :: proc(
	diffs: ^[dynamic]q.Field_Diff,
	prefix: string,
	e: Exp_Doc,
	shapes_got: []Exp_Shape,
	undo_n, redo_n: int,
	next_id: u64,
	sel: dr.Opt(u64),
	tool, color, width: int,
	camera: dr.Canvas_Camera,
) -> bool {
	ok := true
	ok = check_shapes(diffs, fmt.tprintf("%sshapes", prefix), e.shapes, shapes_got) && ok
	ok = q.check_field(diffs, fmt.tprintf("%snext_id", prefix), e.next_id, next_id) && ok
	ok = q.check_field(diffs, fmt.tprintf("%sundo_depth", prefix), len(e.undo_s), undo_n) && ok
	ok = q.check_field(diffs, fmt.tprintf("%sredo_depth", prefix), len(e.redo_s), redo_n) && ok
	ok = q.check_field(diffs, fmt.tprintf("%ssel_on", prefix), e.sel_on, sel.present) && ok
	ok = q.check_field(diffs, fmt.tprintf("%ssel_id", prefix), e.sel_id, sel.value) && ok
	ok = q.check_field(diffs, fmt.tprintf("%stool", prefix), e.tool, tool) && ok
	ok = q.check_field(diffs, fmt.tprintf("%scolor", prefix), e.color, color) && ok
	ok = q.check_field(diffs, fmt.tprintf("%swidth", prefix), e.width, width) && ok
	ok = cam_equal(diffs, fmt.tprintf("%scamera", prefix), e, camera) && ok
	return ok
}

compare_ctl :: proc(
	diffs: ^[dynamic]q.Field_Diff,
	prefix: string,
	e: Exp_Ctl,
	st: input.State,
	path: []dr.Pt,
) -> bool {
	ok := true
	ok = q.check_field(diffs, fmt.tprintf("%seditable", prefix), e.editable, st.editable) && ok
	ok = q.check_field(diffs, fmt.tprintf("%sbounds_present", prefix), e.b_on, st.bounds.present) && ok
	if !st.bounds.present {
		// Absent bounds carry no stale payload.
		zero := st.bounds.value == input.Bounds{}
		ok = q.check_field(diffs, fmt.tprintf("%sbounds_zero_payload", prefix), true, zero) && ok
	}
	if e.b_on && st.bounds.present {
		ok = check_pt(diffs, fmt.tprintf("%sbounds_origin", prefix), Pt{e.ox, e.oy}, st.bounds.value.origin) && ok
		ok = check_pt(diffs, fmt.tprintf("%sbounds_size", prefix), Pt{200, 200}, st.bounds.value.size) && ok
	}
	ok = q.check_field(diffs, fmt.tprintf("%sleft", prefix), e.left, st.left) && ok
	ok = q.check_field(diffs, fmt.tprintf("%smiddle", prefix), e.middle, st.middle) && ok
	ok = check_pt(diffs, fmt.tprintf("%sstart", prefix), e.start, st.start) && ok
	ok = check_pt(diffs, fmt.tprintf("%scurrent", prefix), e.cur, st.current) && ok
	ok = check_pts(diffs, fmt.tprintf("%spath", prefix), e.path, path) && ok
	ok = check_pt(diffs, fmt.tprintf("%sprevious", prefix), e.prev, st.previous) && ok
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	doc := &s.doc
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok

	// Result: events, added ID, error.
	res := s.res
	ok = q.check_field(diffs, "changed", e.out.changed, .Changed in res.events) && ok
	ok = q.check_field(diffs, "redraw", e.out.redraw, .Redraw in res.events) && ok
	ok = q.check_field(diffs, "focus", e.out.focus, .Request_Focus in res.events) && ok
	ok = q.check_field(diffs, "added_on", e.out.added_on, res.added_id.present) && ok
	ok = q.check_field(diffs, "added", e.out.added, res.added_id.value) && ok
	ok = q.check_field(diffs, "err", e.out.err, err_name(res.err)) && ok

	// Document identity and metadata.
	ok = q.check_field(diffs, "doc.id", u64(DOC_ID), doc.id) && ok
	ok = q.check_field(diffs, "doc.title", string(DOC_TITLE), doc.title) && ok
	actual := summarize_all(dr.shapes(doc), context.temp_allocator)
	undo_n, redo_n := dr.history_depths(doc)
	ok = compare_doc_state(
		diffs, "", e.doc, actual, undo_n, redo_n, dr.next_shape_id(doc), doc.selected_id,
		int(doc.tool), swatch_index(doc.active_color, SWATCH[0][3]), tenths(doc.stroke_width), doc.camera,
	) && ok

	// Stack contents from the second binding.
	undo_walk := make([dynamic][]Exp_Shape, context.temp_allocator)
	redo_walk := make([dynamic][]Exp_Shape, context.temp_allocator)
	if walk_stacks(s.log[:], &undo_walk, &redo_walk, context.temp_allocator) {
		ok = check_stack(diffs, "undo_s", e.doc.undo_s, undo_walk[:]) && ok
		ok = check_stack(diffs, "redo_s", e.doc.redo_s, redo_walk[:]) && ok
	} else {
		append(diffs, q.Field_Diff{"stack walk", "second binding replays the prefix", "failed"})
		ok = false
	}

	// Controller state (the token counter is private and checked through tokens).
	st := input.state(&s.ctl)
	ok = compare_ctl(diffs, "ctl.", e.ctl, st, st.path) && ok

	// Preview.
	pv, pv_ok := input.preview(&s.ctl)
	ok = q.check_field(diffs, "preview_on", e.pv.on, pv_ok) && ok
	if !pv_ok {
		// A failed query returns the zero preview.
		zero := pv.kind == nil && pv.stroke == dr.Rgba{} && !pv.fill.present && pv.fill.value == dr.Rgba{} &&
			pv.stroke_width == 0
		ok = q.check_field(diffs, "preview_zero_payload", true, zero) && ok
	}
	if e.pv.on && pv_ok {
		ok = q.check_field(diffs, "preview_kind", e.pv.kind, kind_tag(pv.kind)) && ok
		col := SWATCH[0]
		if e.pv.color >= 0 && e.pv.color < len(SWATCH) {
			col = SWATCH[e.pv.color]
		}
		want_stroke := dr.Rgba{col[0], col[1], col[2], PREVIEW_ALPHA}
		ok = q.check_field(diffs, "preview_stroke", want_stroke, pv.stroke) && ok
		ok = q.check_field(diffs, "preview_fill_present", false, pv.fill.present) && ok
		ok = q.check_field(diffs, "preview_width", e.pv.width, tenths(pv.stroke_width)) && ok
		if e.pv.kind == 0 {
			ok = check_pts(diffs, "preview_points", e.pv.pts, points_of(pv.kind)) && ok
			// The borrow is the controller's own path storage.
			same_store := raw_data(points_of(pv.kind)) == raw_data(st.path)
			ok = q.check_field(diffs, "preview_borrows_path", true, same_store) && ok
		} else {
			pa, pb := corners(pv.kind)
			ok = check_pt(diffs, "preview_a", e.pv.a, pa) && ok
			ok = check_pt(diffs, "preview_b", e.pv.b, pb) && ok
		}
	}

	// World probe at the input position.
	if e.wp.chk {
		probe := dr.Pt{f32(s.pos.x), f32(s.pos.y)}
		w, w_ok := input.world(&s.ctl, probe)
		ok = q.check_field(diffs, "world_ok", e.wp.ok, w_ok) && ok
		if e.wp.ok && w_ok {
			ok = check_pt(diffs, "world", Pt{e.wp.x, e.wp.y}, w) && ok
		}
	}

	// Witnesses: the model's pre-state must be what the implementation held.
	p := &s.pre
	ok = compare_doc_state(
		diffs, "pre.", e.pre_doc, p.shapes, p.undo, p.redo, p.next, p.sel, p.tool, p.color, p.width, p.camera,
	) && ok
	ok = compare_ctl(diffs, "pre.ctl.", e.pre_ctl, p.st, p.path) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	delete(s.log)
	release_pre(&s.pre)
	input.destroy(&s.ctl) // controller before document
	if s.ready {
		dr.canvas_destroy(&s.doc)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "drawing_input",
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
