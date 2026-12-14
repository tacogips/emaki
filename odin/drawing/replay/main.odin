package main

// Real Odin replay of odin/drawing/drawing.qnt ITF traces.
//
// Each trace runs against a fresh Canvas_Doc. The only inputs are the decoded
// action fields (op and a_*, p_x, p_y); nothing in the expected state is ever
// copied into the implementation. Every row is compared with the document's
// public queries: result status, ordered shape contents (each shape mapped to
// a catalog index only after a full-content match), next ID, selection,
// metadata, camera, probes and history stack depths. Stack contents are
// checked on a second owner that replays the input prefix and then walks undo
// and redo from the boundary, so the document under test is never disturbed.
//
// The catalog below mirrors the table at the top of drawing.qnt.
//
// Memory: values decoded for a step live in the driver's per-step arena.
// Persistent state (documents, input log, previous snapshot) uses
// context.allocator, which `run_cli` wraps in a tracking allocator.

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import drawing ".."
import q "../../../vendor/raven/quint-odin"

KIND_COUNT :: 9
DOC_ID :: 7
DOC_TITLE :: "q"

PTS_ONE := [1]drawing.Pt{{2, 2}}
PTS_THREE := [3]drawing.Pt{{0, 0}, {10, 5}, {4, 12}}

// Colors 0..2 and fills 0..2 of drawing.qnt.
COLORS: [3]drawing.Rgba
FILLS: [3]drawing.Rgba

// Same run-time f32(v) / 255 as Rust Rgba::from_u8, evaluated independently.
u8c :: proc "contextless" (v: u8) -> f32 {
	return f32(v) / 255
}

@(init)
init_palette :: proc "contextless" () {
	COLORS[0] = drawing.Rgba{u8c(136), u8c(192), u8c(208), u8c(255)}
	COLORS[1] = drawing.Rgba{1, 0, 0, 1}
	COLORS[2] = drawing.Rgba{0.5, 0.25, 0, 1}
	FILLS[0] = drawing.Rgba{0, 0, 0, 0}
	FILLS[1] = drawing.Rgba{1, 0, 0, 1}
	FILLS[2] = drawing.Rgba{0, 0.5, 1, 0.25}
}

catalog_kind :: proc(k: int) -> drawing.Shape_Kind {
	switch k {
	case 0:
		return drawing.Freehand{}
	case 1:
		return drawing.Freehand{points = PTS_ONE[:]}
	case 2:
		return drawing.Freehand{points = PTS_THREE[:]}
	case 3:
		return drawing.Rect{{0, 0}, {10, 10}}
	case 4:
		return drawing.Ellipse{{8, 2}, {2, 8}}
	case 5:
		return drawing.Line{{5, 5}, {5, 5}}
	case 6:
		return drawing.Arrow{{12, 3}, {6, -1}}
	case 7:
		return drawing.Text{origin = {1, 1}, w = 4, h = -2, label = "ab"}
	case 8:
		return drawing.Text{origin = {3, 3}, w = 0, h = 0, label = "c"}
	}
	return nil
}

pts_equal :: proc(a, b: []drawing.Pt) -> bool {
	if len(a) != len(b) {
		return false
	}
	for p, i in a {
		if p != b[i] {
			return false
		}
	}
	return true
}

kind_equal :: proc(a, b: drawing.Shape_Kind) -> bool {
	switch x in a {
	case nil:
		return b == nil
	case drawing.Freehand:
		y, ok := b.(drawing.Freehand)
		return ok && pts_equal(x.points, y.points)
	case drawing.Rect:
		y, ok := b.(drawing.Rect)
		return ok && x == y
	case drawing.Ellipse:
		y, ok := b.(drawing.Ellipse)
		return ok && x == y
	case drawing.Line:
		y, ok := b.(drawing.Line)
		return ok && x == y
	case drawing.Arrow:
		y, ok := b.(drawing.Arrow)
		return ok && x == y
	case drawing.Text:
		y, ok := b.(drawing.Text)
		return ok && x.origin == y.origin && x.w == y.w && x.h == y.h && x.label == y.label
	}
	return false
}

kind_index :: proc(kind: drawing.Shape_Kind) -> int {
	for k in 0 ..< KIND_COUNT {
		if kind_equal(kind, catalog_kind(k)) {
			return k
		}
	}
	return -1
}

color_index :: proc(c: drawing.Rgba) -> int {
	for x, i in COLORS {
		if x == c {
			return i
		}
	}
	return -1
}

fill_index :: proc(o: drawing.Opt(drawing.Rgba)) -> int {
	if !o.present {
		return -1
	}
	for x, i in FILLS {
		if x == o.value {
			return i
		}
	}
	return -2
}

// Width in tenths of a pixel, or a sentinel when it is not one.
tenths :: proc(w: f32) -> int {
	t := int(math.round(w * 10))
	if f32(t) / 10 != w {
		return -999
	}
	return t
}

// ---------------------------------------------------------------------------
// Typed action and expected state, decoded by hand (reviewed adapters).

Action :: struct {
	op:    string,
	kind:  int,
	fill:  int,
	id:    u64,
	on:    bool,
	val:   int,
	pan_x: int,
	pan_y: int,
	ids:   []u64,
	px:    int,
	py:    int,
}

Exp_Shape :: struct {
	id:     u64,
	kind:   int,
	stroke: int,
	fill:   int,
	width:  int,
}

Expected :: struct {
	op:            string,
	ok:            bool,
	err:           string,
	res_id:        u64,
	shapes:        []Exp_Shape,
	undo_s:        [][]Exp_Shape,
	redo_s:        [][]Exp_Shape,
	next_id:       u64,
	sel_on:        bool,
	sel_id:        u64,
	tool:          int,
	color:         int,
	width:         int,
	cam_x:         int,
	cam_y:         int,
	cam_z:         int,
	hit_on:        bool,
	hit_id:        u64,
	w2s_x:         int,
	w2s_y:         int,
	s2w_ok:        bool,
	s2w_x:         int,
	s2w_y:         int,
	pre_shapes:    []Exp_Shape,
	pre_undo_len:  int,
	pre_redo_len:  int,
	pre_next:      u64,
	pre_sel_on:    bool,
	pre_sel_id:    u64,
}

VARS := []string {
	"op", "a_kind", "a_fill", "a_id", "a_on", "a_val", "a_pan_x", "a_pan_y", "a_ids", "p_x", "p_y",
	"ok", "err", "res_id", "shapes", "undo_s", "redo_s", "next_id", "sel_on", "sel_id", "tool",
	"color", "width", "cam_x", "cam_y", "cam_z", "hit_on", "hit_id", "w2s_x", "w2s_y", "s2w_ok",
	"s2w_x", "s2w_y", "pre_shapes", "pre_undo_s", "pre_redo_s", "pre_next", "pre_sel_on",
	"pre_sel_id",
}

SHAPE_FIELDS := []string{"id", "kind", "stroke", "fill", "width"}

decode_u64_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []u64, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(u64, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, u64) or_return
	}
	return out, nil
}

decode_shape :: proc(v: q.Value) -> (s: Exp_Shape, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, SHAPE_FIELDS) or_return
	s.id = q.expect_int(q.field_value(rec, "id"), u64) or_return
	s.kind = q.expect_int(q.field_value(rec, "kind"), int) or_return
	s.stroke = q.expect_int(q.field_value(rec, "stroke"), int) or_return
	s.fill = q.expect_int(q.field_value(rec, "fill"), int) or_return
	s.width = q.expect_int(q.field_value(rec, "width"), int) or_return
	return s, nil
}

decode_shapes :: proc(v: q.Value, a: mem.Allocator) -> (out: []Exp_Shape, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(Exp_Shape, len(list), a) or_return
	for item, i in list {
		out[i] = decode_shape(item) or_return
	}
	return out, nil
}

decode_stack :: proc(v: q.Value, a: mem.Allocator) -> (out: [][]Exp_Shape, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice([]Exp_Shape, len(list), a) or_return
	for item, i in list {
		out[i] = decode_shapes(item, a) or_return
	}
	return out, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.kind = q.expect_int(q.field_value(row, "a_kind"), int) or_return
	r.fill = q.expect_int(q.field_value(row, "a_fill"), int) or_return
	r.id = q.expect_int(q.field_value(row, "a_id"), u64) or_return
	r.on = q.expect_bool(q.field_value(row, "a_on")) or_return
	r.val = q.expect_int(q.field_value(row, "a_val"), int) or_return
	r.pan_x = q.expect_int(q.field_value(row, "a_pan_x"), int) or_return
	r.pan_y = q.expect_int(q.field_value(row, "a_pan_y"), int) or_return
	r.ids = decode_u64_list(q.field_value(row, "a_ids"), a) or_return
	r.px = q.expect_int(q.field_value(row, "p_x"), int) or_return
	r.py = q.expect_int(q.field_value(row, "p_y"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	r.err = q.expect_string(q.field_value(row, "err")) or_return
	r.res_id = q.expect_int(q.field_value(row, "res_id"), u64) or_return
	r.shapes = decode_shapes(q.field_value(row, "shapes"), a) or_return
	r.undo_s = decode_stack(q.field_value(row, "undo_s"), a) or_return
	r.redo_s = decode_stack(q.field_value(row, "redo_s"), a) or_return
	r.next_id = q.expect_int(q.field_value(row, "next_id"), u64) or_return
	r.sel_on = q.expect_bool(q.field_value(row, "sel_on")) or_return
	r.sel_id = q.expect_int(q.field_value(row, "sel_id"), u64) or_return
	r.tool = q.expect_int(q.field_value(row, "tool"), int) or_return
	r.color = q.expect_int(q.field_value(row, "color"), int) or_return
	r.width = q.expect_int(q.field_value(row, "width"), int) or_return
	r.cam_x = q.expect_int(q.field_value(row, "cam_x"), int) or_return
	r.cam_y = q.expect_int(q.field_value(row, "cam_y"), int) or_return
	r.cam_z = q.expect_int(q.field_value(row, "cam_z"), int) or_return
	r.hit_on = q.expect_bool(q.field_value(row, "hit_on")) or_return
	r.hit_id = q.expect_int(q.field_value(row, "hit_id"), u64) or_return
	r.w2s_x = q.expect_int(q.field_value(row, "w2s_x"), int) or_return
	r.w2s_y = q.expect_int(q.field_value(row, "w2s_y"), int) or_return
	r.s2w_ok = q.expect_bool(q.field_value(row, "s2w_ok")) or_return
	r.s2w_x = q.expect_int(q.field_value(row, "s2w_x"), int) or_return
	r.s2w_y = q.expect_int(q.field_value(row, "s2w_y"), int) or_return
	r.pre_shapes = decode_shapes(q.field_value(row, "pre_shapes"), a) or_return
	pre_undo := decode_stack(q.field_value(row, "pre_undo_s"), a) or_return
	pre_redo := decode_stack(q.field_value(row, "pre_redo_s"), a) or_return
	r.pre_undo_len = len(pre_undo)
	r.pre_redo_len = len(pre_redo)
	r.pre_next = q.expect_int(q.field_value(row, "pre_next"), u64) or_return
	r.pre_sel_on = q.expect_bool(q.field_value(row, "pre_sel_on")) or_return
	r.pre_sel_id = q.expect_int(q.field_value(row, "pre_sel_id"), u64) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Applying decoded inputs to the production API. Shared by the document under
// test and the second owner that walks the stacks.

Result :: struct {
	ok:  bool,
	err: string, // literal
	id:  u64,
}

summarize :: proc(s: drawing.Shape) -> Exp_Shape {
	return Exp_Shape {
		id = s.id,
		kind = kind_index(s.kind),
		stroke = color_index(s.stroke),
		fill = fill_index(s.fill),
		width = tenths(s.stroke_width),
	}
}

summarize_all :: proc(items: []drawing.Shape, allocator: mem.Allocator) -> []Exp_Shape {
	out := make([]Exp_Shape, len(items), allocator)
	for s, i in items {
		out[i] = summarize(s)
	}
	return out
}

camera_of :: proc(pan_x, pan_y, pct: int) -> drawing.Canvas_Camera {
	return drawing.Canvas_Camera{f32(pan_x), f32(pan_y), f32(pct) / 100}
}

// Returns false for a malformed input or an unexpected production error.
apply_action :: proc(doc: ^drawing.Canvas_Doc, a: Action, res: ^Result) -> bool {
	res^ = Result{true, "none", 0}
	switch a.op {
	case "add":
		if a.kind < 0 || a.kind >= KIND_COUNT || a.fill < -1 || a.fill > 2 {
			return false
		}
		fill: drawing.Opt(drawing.Rgba)
		if a.fill >= 0 {
			fill = {true, FILLS[a.fill]}
		}
		id, err := drawing.add_shape(doc, catalog_kind(a.kind), fill)
		switch err {
		case .None:
			res.id = id
		case .Id_Exhausted:
			res^ = Result{false, "id_exhausted", 0}
		case .Duplicate_Id, .Invalid_Utf8, .Invalid_Data, .Overflow, .Out_Of_Memory:
			return false
		}
	case "delete":
		changed, err := drawing.delete_shape(doc, a.id)
		if err != .None {
			return false
		}
		res.ok = changed
	case "clear":
		changed, err := drawing.clear(doc)
		if err != .None {
			return false
		}
		res.ok = changed
	case "undo":
		res.ok = drawing.undo(doc)
	case "redo":
		res.ok = drawing.redo(doc)
	case "probe":
	case "tool":
		if a.val < 0 || a.val > 5 {
			return false
		}
		doc.tool = drawing.Draw_Tool(a.val)
	case "color":
		if a.val < 0 || a.val > 2 {
			return false
		}
		doc.active_color = COLORS[a.val]
	case "width":
		doc.stroke_width = f32(a.val) / 10
	case "zoom":
		if drawing.set_zoom(&doc.camera, f32(a.val) / 100) != .None {
			return false
		}
	case "camera":
		doc.camera = camera_of(a.pan_x, a.pan_y, a.val)
	case "select":
		doc.selected_id = {}
		if a.on {
			doc.selected_id = {true, a.id}
		}
	case "restore":
		items := make([]drawing.Shape, len(a.ids), context.temp_allocator)
		for id, j in a.ids {
			items[j] = drawing.Shape {
				id           = id,
				kind         = catalog_kind(j % KIND_COUNT),
				stroke       = COLORS[0],
				stroke_width = 2.5,
			}
		}
		fresh: drawing.Canvas_Doc
		err, dup := drawing.canvas_restore(&fresh, DOC_ID, DOC_TITLE, camera_of(a.pan_x, a.pan_y, a.val), items)
		#partial switch err {
		case .None:
			drawing.canvas_destroy(doc)
			doc^ = fresh
			fresh = {}
		case .Duplicate_Id:
			res^ = Result{false, "duplicate", dup}
		case .Id_Exhausted:
			res^ = Result{false, "exhausted", 0}
		case:
			return false
		}
	case:
		return false
	}
	return true
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	doc:         drawing.Canvas_Doc,
	ready:       bool,
	op:          string, // literal from the applied action
	res:         Result,
	probe_x:     int,
	probe_y:     int,
	log:         [dynamic]Action, // applied inputs after init, ids owned
	prev_shapes: []Exp_Shape, // owned: contents before the last step
	prev_next:   u64,
	prev_sel_on: bool,
	prev_sel_id: u64,
	prev_undo:   int,
	prev_redo:   int,
}

op_literal :: proc(op: string) -> string {
	switch op {
	case "add":
		return "add"
	case "delete":
		return "delete"
	case "clear":
		return "clear"
	case "undo":
		return "undo"
	case "redo":
		return "redo"
	case "probe":
		return "probe"
	case "tool":
		return "tool"
	case "color":
		return "color"
	case "width":
		return "width"
	case "zoom":
		return "zoom"
	case "camera":
		return "camera"
	case "select":
		return "select"
	case "restore":
		return "restore"
	}
	return ""
}

capture_pre :: proc(s: ^State) {
	delete(s.prev_shapes)
	s.prev_shapes = summarize_all(drawing.shapes(&s.doc), context.allocator)
	s.prev_next = drawing.next_shape_id(&s.doc)
	s.prev_sel_on = s.doc.selected_id.present
	s.prev_sel_id = s.doc.selected_id.value
	s.prev_undo, s.prev_redo = drawing.history_depths(&s.doc)
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || len(a.ids) != 0 {
		return false
	}
	if drawing.canvas_init(&s.doc, DOC_ID, DOC_TITLE) != .None {
		return false
	}
	s.ready = true
	s.op = "init"
	s.res = Result{true, "none", 0}
	s.probe_x = 0
	s.probe_y = 0
	capture_pre(s)
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	lit := op_literal(a.op)
	if lit == "" {
		return false
	}
	capture_pre(s)
	if !apply_action(&s.doc, a, &s.res) {
		return false
	}
	s.op = lit
	s.probe_x = a.px
	s.probe_y = a.py
	kept := a
	kept.op = lit
	kept.ids = make([]u64, len(a.ids))
	copy(kept.ids, a.ids)
	append(&s.log, kept)
	return true
}

// ---------------------------------------------------------------------------
// Comparison

f32_near :: proc(want, got: f32, exact: bool) -> bool {
	if exact {
		return want == got
	}
	return abs(want - got) <= 1e-5 * max(f32(1), abs(want))
}

check_f32 :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, want, got: f32, exact: bool) -> bool {
	if f32_near(want, got, exact) {
		return true
	}
	append(diffs, q.Field_Diff{name, fmt.tprintf("%v", want), fmt.tprintf("%v", got)})
	return false
}

// Second owner: replay the input prefix, then walk undo and redo from the
// boundary. Snapshots are newest first, matching the stack tops of the model.
walk_stacks :: proc(
	log: []Action,
	undo_out, redo_out: ^[dynamic][]Exp_Shape,
	allocator: mem.Allocator,
) -> bool {
	doc: drawing.Canvas_Doc
	if drawing.canvas_init(&doc, DOC_ID, DOC_TITLE) != .None {
		return false
	}
	defer drawing.canvas_destroy(&doc)
	res: Result
	for a in log {
		if !apply_action(&doc, a, &res) {
			return false
		}
	}
	n := 0
	for drawing.undo(&doc) {
		append(undo_out, summarize_all(drawing.shapes(&doc), allocator))
		n += 1
	}
	for _ in 0 ..< n {
		if !drawing.redo(&doc) {
			return false
		}
	}
	m := 0
	for drawing.redo(&doc) {
		append(redo_out, summarize_all(drawing.shapes(&doc), allocator))
		m += 1
	}
	for _ in 0 ..< m {
		if !drawing.undo(&doc) {
			return false
		}
	}
	u, r := drawing.history_depths(&doc)
	return u == n && r == m
}

// Compare a newest-first walk with a bottom-to-top model stack.
check_stack :: proc(
	diffs: ^[dynamic]q.Field_Diff,
	name: string,
	want: [][]Exp_Shape,
	got: [][]Exp_Shape,
) -> bool {
	ok := true
	if len(want) != len(got) {
		append(diffs, q.Field_Diff{fmt.tprintf("%s length", name), fmt.tprintf("%d", len(want)), fmt.tprintf("%d", len(got))})
		return false
	}
	for k in 0 ..< len(got) {
		w := want[len(want) - 1 - k]
		ok = q.check_list(diffs, fmt.tprintf("%s[top-%d]", name, k), w, got[k]) && ok
	}
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	doc := &s.doc
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "ok", e.ok, s.res.ok) && ok
	ok = q.check_field(diffs, "err", e.err, s.res.err) && ok
	ok = q.check_field(diffs, "res_id", e.res_id, s.res.id) && ok

	ok = q.check_field(diffs, "id", u64(DOC_ID), doc.id) && ok
	ok = q.check_field(diffs, "title", string(DOC_TITLE), doc.title) && ok
	actual := summarize_all(drawing.shapes(doc), context.temp_allocator)
	ok = q.check_list(diffs, "shapes", e.shapes, actual) && ok
	ok = q.check_field(diffs, "next_id", e.next_id, drawing.next_shape_id(doc)) && ok
	ok = q.check_field(diffs, "sel_on", e.sel_on, doc.selected_id.present) && ok
	ok = q.check_field(diffs, "sel_id", e.sel_id, doc.selected_id.value) && ok
	ok = q.check_field(diffs, "tool", e.tool, int(doc.tool)) && ok
	ok = q.check_field(diffs, "color", e.color, color_index(doc.active_color)) && ok
	ok = q.check_field(diffs, "width", e.width, tenths(doc.stroke_width)) && ok
	cam := camera_of(e.cam_x, e.cam_y, e.cam_z)
	ok = q.check_field(diffs, "cam_x", cam.pan_x, doc.camera.pan_x) && ok
	ok = q.check_field(diffs, "cam_y", cam.pan_y, doc.camera.pan_y) && ok
	ok = q.check_field(diffs, "cam_z", cam.zoom, doc.camera.zoom) && ok

	// Depths from the document under test, contents from the second owner.
	undo_n, redo_n := drawing.history_depths(doc)
	ok = q.check_field(diffs, "undo_depth", len(e.undo_s), undo_n) && ok
	ok = q.check_field(diffs, "redo_depth", len(e.redo_s), redo_n) && ok
	undo_walk := make([dynamic][]Exp_Shape, context.temp_allocator)
	redo_walk := make([dynamic][]Exp_Shape, context.temp_allocator)
	if walk_stacks(s.log[:], &undo_walk, &redo_walk, context.temp_allocator) {
		ok = check_stack(diffs, "undo_s", e.undo_s, undo_walk[:]) && ok
		ok = check_stack(diffs, "redo_s", e.redo_s, redo_walk[:]) && ok
	} else {
		append(diffs, q.Field_Diff{"stack walk", "second owner replays the prefix", "failed"})
		ok = false
	}

	// Probes at the input point.
	world := drawing.Pt{f32(s.probe_x), f32(s.probe_y)}
	hit := drawing.hit_test(doc, world)
	ok = q.check_field(diffs, "hit_on", e.hit_on, hit.present) && ok
	ok = q.check_field(diffs, "hit_id", e.hit_id, hit.value) && ok

	exact := e.cam_z != 20 // 0.2 is the only inexact zoom in the model
	w, w_ok := drawing.world_to_screen(doc.camera, world)
	ok = q.check_field(diffs, "w2s_ok", true, w_ok) && ok
	ok = check_f32(diffs, "w2s_x", f32(e.w2s_x) / 100, w.x, exact) && ok
	ok = check_f32(diffs, "w2s_y", f32(e.w2s_y) / 100, w.y, exact) && ok
	screen := drawing.Pt{f32(4 * s.probe_x), f32(4 * s.probe_y)}
	back, back_ok := drawing.screen_to_world(doc.camera, screen)
	ok = q.check_field(diffs, "s2w_ok", e.s2w_ok, back_ok) && ok
	ok = check_f32(diffs, "s2w_x", f32(e.s2w_x), back.x, exact) && ok
	ok = check_f32(diffs, "s2w_y", f32(e.s2w_y), back.y, exact) && ok

	// Witnesses: the model's pre-state must be what the implementation held.
	ok = q.check_list(diffs, "pre_shapes", e.pre_shapes, s.prev_shapes) && ok
	ok = q.check_field(diffs, "pre_next", e.pre_next, s.prev_next) && ok
	ok = q.check_field(diffs, "pre_sel_on", e.pre_sel_on, s.prev_sel_on) && ok
	ok = q.check_field(diffs, "pre_sel_id", e.pre_sel_id, s.prev_sel_id) && ok
	ok = q.check_field(diffs, "pre_undo_depth", e.pre_undo_len, s.prev_undo) && ok
	ok = q.check_field(diffs, "pre_redo_depth", e.pre_redo_len, s.prev_redo) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	for a in s.log {
		delete(a.ids)
	}
	delete(s.log)
	delete(s.prev_shapes)
	if s.ready {
		drawing.canvas_destroy(&s.doc)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "drawing",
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
