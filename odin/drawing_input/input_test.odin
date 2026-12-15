#+test
package drawing_input

// Focused tests for the drawing input controller: the nine Rust regressions of
// draw_canvas.rs, capture/permission safety, the numeric guards, allocation
// failure atomicity and the linear Pen storage bound.

import "base:runtime"
import "core:math"
import "core:testing"
import d "../drawing"

A :: d.Pt{0, 0}
B :: d.Pt{10, 5}
C :: d.Pt{4, 3}

nan_f32 :: proc() -> f32 {
	return transmute(f32)u32(0x7FC00000)
}

inf_f32 :: proc() -> f32 {
	return transmute(f32)u32(0x7F800000)
}

// ---------------------------------------------------------------------------
// Allocator instruments

Fail_Alloc :: struct {
	inner:       runtime.Allocator,
	count:       int,
	fail_at:     int, // fail the n-th allocating call (1-based), 0 = never
	always_fail: bool,
	bytes:       int,
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.always_fail || f.count == f.fail_at {
			return nil, .Out_Of_Memory
		}
		f.bytes += size
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(f: ^Fail_Alloc) -> runtime.Allocator {
	return runtime.Allocator{procedure = fail_proc, data = f}
}

// ---------------------------------------------------------------------------
// Rig

Rig :: struct {
	doc: d.Canvas_Doc,
	c:   Controller,
}

setup :: proc(
	t: ^testing.T,
	r: ^Rig,
	with_bounds := true,
	ctrl_alloc := context.allocator,
	doc_alloc := context.allocator,
	loc := #caller_location,
) {
	testing.expect_value(t, d.canvas_init(&r.doc, 1, "t", doc_alloc), d.Error.None, loc = loc)
	testing.expect_value(t, init(&r.c, &r.doc, true, ctrl_alloc), d.Error.None, loc = loc)
	if with_bounds {
		send(t, &r.c, Set_Bounds{{true, Bounds{{0, 0}, {100, 100}}}}, loc)
	}
}

teardown :: proc(r: ^Rig) {
	destroy(&r.c)
	d.canvas_destroy(&r.doc)
}

send :: proc(t: ^testing.T, c: ^Controller, cmd: Command, loc := #caller_location) -> Result {
	r := dispatch(c, cmd)
	testing.expect_value(t, r.err, d.Error.None, loc = loc)
	return r
}

use_tool :: proc(t: ^testing.T, r: ^Rig, tl: d.Draw_Tool) {
	send(t, &r.c, Set_Tool{tl})
}

// Full left gesture; returns the up result.
drag :: proc(t: ^testing.T, r: ^Rig, from, to: d.Pt, via: []d.Pt = nil, loc := #caller_location) -> Result {
	send(t, &r.c, Down{.Left, from}, loc)
	tok := state(&r.c).left
	for p in via {
		send(t, &r.c, Move{tok, p}, loc)
	}
	send(t, &r.c, Move{tok, to}, loc)
	return send(t, &r.c, Up{.Left, tok, to}, loc)
}

shape_count :: proc(r: ^Rig) -> int {
	return len(d.shapes(&r.doc))
}

Snap :: struct {
	editable:     bool,
	bounds:       d.Opt(Bounds),
	left, middle: u64,
	counter:      u64,
	start:        d.Pt,
	current:      d.Pt,
	previous:     d.Pt,
	path_ptr:     rawptr,
	path:         []d.Pt,
	used:         int,
	next_id:      u64,
	undo, redo:   int,
	shapes:       int,
	camera:       d.Canvas_Camera,
	tl:           d.Draw_Tool,
	width:        f32,
	color:        d.Rgba,
	selected:     d.Opt(u64),
}

snap :: proc(r: ^Rig) -> Snap {
	s := state(&r.c)
	out := Snap {
		editable = s.editable,
		bounds   = s.bounds,
		left     = s.left,
		middle   = s.middle,
		counter  = r.c.counter,
		start    = s.start,
		current  = s.current,
		previous = s.previous,
		path_ptr = raw_data(s.path),
		used     = r.c.used,
		next_id  = d.next_shape_id(&r.doc),
		shapes   = shape_count(r),
		camera   = r.doc.camera,
		tl       = r.doc.tool,
		width    = r.doc.stroke_width,
		color    = r.doc.active_color,
		selected = r.doc.selected_id,
	}
	out.undo, out.redo = d.history_depths(&r.doc)
	out.path = make([]d.Pt, len(s.path), context.temp_allocator)
	copy(out.path, s.path)
	return out
}

same :: proc(t: ^testing.T, a, b: Snap, loc := #caller_location) {
	ok := a.editable == b.editable && a.bounds == b.bounds && a.left == b.left && a.middle == b.middle &&
	      a.counter == b.counter && a.start == b.start && a.current == b.current &&
	      a.previous == b.previous && a.path_ptr == b.path_ptr && a.used == b.used &&
	      a.next_id == b.next_id && a.undo == b.undo && a.redo == b.redo && a.shapes == b.shapes &&
	      a.camera == b.camera && a.tl == b.tl && a.width == b.width && a.color == b.color &&
	      a.selected == b.selected && len(a.path) == len(b.path)
	if ok {
		for p, i in a.path {
			if p != b.path[i] {
				ok = false
			}
		}
	}
	testing.expect(t, ok, "state changed by a failing or ignored command", loc = loc)
}

// Run-time f32 addition, never folded by the compiler.
zoom_in_from :: proc(z: f32) -> f32 {
	return z + ZOOM_STEP
}

kind_points :: proc(s: d.Shape) -> []d.Pt {
	f, ok := s.kind.(d.Freehand)
	if !ok {
		return nil
	}
	return f.points
}

pts_equal :: proc(a, b: []d.Pt) -> bool {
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

// ---------------------------------------------------------------------------
// Rust regressions on the standalone conversion

@(test)
rust_rectangle_bounds_normalize_both_drag_directions :: proc(t: ^testing.T) {
	for pair in ([2][2]d.Pt{{A, B}, {B, A}}) {
		kind, err := gesture_to_shape(.Rect, pair[0], pair[1], nil)
		testing.expect_value(t, err, d.Error.None)
		r, ok := kind.(d.Rect)
		testing.expect(t, ok && r.a == pair[0] && r.b == pair[1])
		box, bok := d.bbox(kind)
		testing.expect_value(t, bok, true)
		testing.expect_value(t, box, d.BBox{0, 0, 10, 5})
	}
}

@(test)
rust_zero_size_rect_and_ellipse_are_rejected :: proc(t: ^testing.T) {
	for tl in ([2]d.Draw_Tool{.Rect, .Ellipse}) {
		for e in ([3]d.Pt{A, {0, 5}, {10, 0}}) {
			kind, err := gesture_to_shape(tl, A, e, nil)
			testing.expect_value(t, err, d.Error.None)
			testing.expect(t, kind == nil)
		}
	}
}

@(test)
rust_pen_requires_two_points :: proc(t: ^testing.T) {
	k0, e0 := gesture_to_shape(.Pen, A, B, nil)
	testing.expect(t, k0 == nil && e0 == .None)
	one := []d.Pt{A}
	k1, e1 := gesture_to_shape(.Pen, A, B, one)
	testing.expect(t, k1 == nil && e1 == .None)
}

@(test)
rust_pen_preserves_points_in_order :: proc(t: ^testing.T) {
	pts := []d.Pt{A, C, B}
	kind, err := gesture_to_shape(.Pen, A, B, pts)
	testing.expect_value(t, err, d.Error.None)
	f, ok := kind.(d.Freehand)
	testing.expect(t, ok && pts_equal(f.points, pts))
}

@(test)
rust_line_and_arrow_preserve_endpoints :: proc(t: ^testing.T) {
	k, _ := gesture_to_shape(.Line, A, B, nil)
	l, lok := k.(d.Line)
	testing.expect(t, lok && l.a == A && l.b == B)
	k, _ = gesture_to_shape(.Arrow, A, B, nil)
	a, aok := k.(d.Arrow)
	testing.expect(t, aok && a.a == A && a.b == B)
	// Coincident endpoints are still shapes.
	k, _ = gesture_to_shape(.Line, A, A, nil)
	testing.expect(t, k != nil)
	k, _ = gesture_to_shape(.Arrow, A, A, nil)
	testing.expect(t, k != nil)
}

@(test)
rust_select_creates_no_shape :: proc(t: ^testing.T) {
	k, err := gesture_to_shape(.Select, A, B, nil)
	testing.expect(t, k == nil && err == .None)
	// Through dispatch as well: a Select gesture never adds.
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	use_tool(t, &r,.Select)
	res := send(t, &r.c, Down{.Left, B})
	testing.expect_value(t, res.events, Events{.Request_Focus, .Redraw})
	testing.expect_value(t, state(&r.c).left, u64(0))
	testing.expect_value(t, shape_count(&r), 0)
}

@(test)
rust_one_gesture_is_one_undo_and_redo :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	use_tool(t, &r,.Rect)
	before := shape_count(&r)
	res := drag(t, &r, A, B)
	testing.expect_value(t, res.events, Events{.Changed, .Redraw})
	testing.expect_value(t, res.added_id, d.Opt(u64){true, 1})
	testing.expect_value(t, shape_count(&r), before + 1)
	u := send(t, &r.c, Toolbar{.Undo})
	testing.expect_value(t, u.events, Events{.Changed, .Redraw})
	testing.expect_value(t, shape_count(&r), before)
	u = send(t, &r.c, Toolbar{.Undo})
	testing.expect_value(t, u.events, Events{.Redraw})
	rd := send(t, &r.c, Toolbar{.Redo})
	testing.expect_value(t, rd.events, Events{.Changed, .Redraw})
	testing.expect_value(t, shape_count(&r), before + 1)
	testing.expect_value(t, d.shapes(&r.doc)[0].id, u64(1))
	testing.expect_value(t, d.next_shape_id(&r.doc), u64(2))
}

@(test)
rust_read_only_rejects_edits_but_accepts_pan_and_zoom :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	use_tool(t, &r,.Rect)
	send(t, &r.c, Set_Editable{false})
	before := snap(&r)
	// Every edit control is ignored.
	for cmd in ([?]Command{Set_Tool{.Line}, Set_Color{.Red}, Toolbar{.Thin}, Toolbar{.Thick}, Toolbar{.Undo}, Toolbar{.Redo}}) {
		res := send(t, &r.c, cmd)
		testing.expect_value(t, res, Result{})
	}
	same(t, before, snap(&r))
	// Focus-only left press.
	res := send(t, &r.c, Down{.Left, A})
	testing.expect_value(t, res.events, Events{.Request_Focus})
	same(t, before, snap(&r))
	// Pan and zoom still work.
	send(t, &r.c, Down{.Middle, {10, 10}})
	tok := state(&r.c).middle
	testing.expect(t, tok != 0)
	res = send(t, &r.c, Move{tok, {14, 6}})
	testing.expect_value(t, res.events, Events{.Redraw})
	testing.expect_value(t, r.doc.camera.pan_x, f32(-4))
	testing.expect_value(t, r.doc.camera.pan_y, f32(4))
	res = send(t, &r.c, Toolbar{.Zoom_In})
	testing.expect_value(t, res.events, Events{.Redraw})
	testing.expect_value(t, r.doc.camera.zoom, zoom_in_from(1))
}

@(test)
rust_camera_round_trip_with_pan_and_zoom :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r, false)
	defer teardown(&r)
	r.doc.camera = {3, -5, 2}
	_, ok := world(&r.c, {12.5, -8})
	testing.expect_value(t, ok, false) // no bounds
	send(t, &r.c, Set_Bounds{{true, Bounds{{0, 0}, {240, 240}}}})
	w, ok2 := world(&r.c, {12.5, -8})
	testing.expect_value(t, ok2, true)
	testing.expect_value(t, w, d.Pt{9.25, -9})
	back, bok := d.world_to_screen(r.doc.camera, w)
	testing.expect(t, bok && abs(back.x - 12.5) < 1e-6 && abs(back.y + 8) < 1e-6)
	// Origin (100,50) uses window (112.5,42).
	send(t, &r.c, Set_Bounds{{true, Bounds{{100, 50}, {240, 240}}}})
	w, ok2 = world(&r.c, {112.5, 42})
	testing.expect_value(t, ok2, true)
	testing.expect_value(t, w, d.Pt{9.25, -9})
}

// ---------------------------------------------------------------------------
// Tools, preview, committed style

@(test)
corners_preview_and_commit_style :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	use_tool(t, &r,.Rect)
	send(t, &r.c, Set_Color{.Red})
	red := d.Rgba{channel(191), channel(97), channel(106), channel(255)}
	testing.expect_value(t, r.doc.active_color, red)
	send(t, &r.c, Down{.Left, B})
	tok := state(&r.c).left
	_, pv := preview(&r.c)
	testing.expect_value(t, pv, false) // zero size so far
	send(t, &r.c, Move{tok, A})
	p, ok := preview(&r.c)
	testing.expect_value(t, ok, true)
	testing.expect_value(t, p.stroke, d.Rgba{red[0], red[1], red[2], PREVIEW_ALPHA})
	testing.expect_value(t, p.fill.present, false)
	testing.expect_value(t, p.stroke_width, f32(2.5))
	rr, rok := p.kind.(d.Rect)
	testing.expect(t, rok && rr.a == B && rr.b == A)
	// Style changes apply live.
	send(t, &r.c, Toolbar{.Thick})
	p, _ = preview(&r.c)
	testing.expect_value(t, p.stroke_width, f32(3.5))
	send(t, &r.c, Up{.Left, tok, A})
	s := d.shapes(&r.doc)[0]
	testing.expect_value(t, s.stroke, red)
	testing.expect_value(t, s.fill, d.Opt(d.Rgba){true, d.Rgba{red[0], red[1], red[2], FILL_ALPHA}})
	testing.expect_value(t, s.stroke_width, f32(3.5))
	_, pv = preview(&r.c)
	testing.expect_value(t, pv, false)
	// Ellipse also gets a fill; Line does not.
	use_tool(t, &r,.Ellipse)
	drag(t, &r, A, B)
	testing.expect_value(t, d.shapes(&r.doc)[1].fill.present, true)
	use_tool(t, &r,.Line)
	drag(t, &r, A, A)
	testing.expect_value(t, d.shapes(&r.doc)[2].fill.present, false)
	// Zero-size rectangle commits nothing but completes with a Redraw.
	use_tool(t, &r,.Rect)
	res := drag(t, &r, A, {0, 7})
	testing.expect_value(t, res, Result{events = {.Redraw}})
	testing.expect_value(t, shape_count(&r), 3)
	testing.expect_value(t, state(&r.c).left, u64(0))
}

@(test)
pen_run_semantics :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	// Down A, up A: no shape.
	send(t, &r.c, Down{.Left, A})
	tok := state(&r.c).left
	testing.expect_value(t, len(state(&r.c).path), 1)
	_, pv := preview(&r.c)
	testing.expect_value(t, pv, false)
	res := send(t, &r.c, Up{.Left, tok, A})
	testing.expect_value(t, res.events, Events{.Redraw})
	testing.expect_value(t, shape_count(&r), 0)
	// Down A, up B: two samples.
	res = drag(t, &r, A, B)
	testing.expect_value(t, res.events, Events{.Changed, .Redraw})
	testing.expect(t, pts_equal(kind_points(d.shapes(&r.doc)[0]), []d.Pt{A, B}))
	// [A, A, A, C, B]: moves retained, equal up suppressed.
	send(t, &r.c, Down{.Left, A})
	tok = state(&r.c).left
	send(t, &r.c, Move{tok, A})
	send(t, &r.c, Move{tok, A})
	send(t, &r.c, Move{tok, C})
	send(t, &r.c, Move{tok, B})
	st := state(&r.c)
	testing.expect_value(t, st.current, B)
	testing.expect_value(t, st.start, A)
	testing.expect(t, pts_equal(st.path, []d.Pt{A, A, A, C, B}))
	p, ok := preview(&r.c)
	testing.expect_value(t, ok, true)
	f, fok := p.kind.(d.Freehand)
	testing.expect(t, fok && pts_equal(f.points, st.path) && raw_data(f.points) == raw_data(st.path))
	send(t, &r.c, Up{.Left, tok, B})
	testing.expect(t, pts_equal(kind_points(d.shapes(&r.doc)[1]), []d.Pt{A, A, A, C, B}))
	// Distinct up appends.
	send(t, &r.c, Down{.Left, A})
	tok = state(&r.c).left
	send(t, &r.c, Move{tok, C})
	send(t, &r.c, Up{.Left, tok, B})
	testing.expect(t, pts_equal(kind_points(d.shapes(&r.doc)[2]), []d.Pt{A, C, B}))
	testing.expect_value(t, len(state(&r.c).path), 0)
	// A repeated up cannot add again.
	res = send(t, &r.c, Up{.Left, tok, B})
	testing.expect_value(t, res, Result{})
	testing.expect_value(t, shape_count(&r), 3)
}

@(test)
tools_run_select_and_selection :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	use_tool(t, &r,.Rect)
	drag(t, &r, {0, 0}, {10, 10})
	use_tool(t, &r,.Ellipse)
	drag(t, &r, {5, 5}, {20, 20})
	use_tool(t, &r,.Select)
	before_select := r.c.counter
	// Topmost containing shape wins; edges are inclusive.
	send(t, &r.c, Down{.Left, {6, 6}})
	testing.expect_value(t, r.doc.selected_id, d.Opt(u64){true, 2})
	send(t, &r.c, Down{.Left, {10, 0}})
	testing.expect_value(t, r.doc.selected_id, d.Opt(u64){true, 1})
	// Miss clears; no capture was ever taken.
	res := send(t, &r.c, Down{.Left, {50, 50}})
	testing.expect_value(t, res.events, Events{.Request_Focus, .Redraw})
	testing.expect_value(t, r.doc.selected_id.present, false)
	testing.expect_value(t, state(&r.c).left, u64(0))
	testing.expect_value(t, r.c.counter, before_select) // Select never issues a token
	// Stale selection survives undo.
	send(t, &r.c, Down{.Left, {6, 6}})
	send(t, &r.c, Toolbar{.Undo})
	testing.expect_value(t, r.doc.selected_id, d.Opt(u64){true, 2})
}

@(test)
line_and_arrow_gestures :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	use_tool(t, &r,.Line)
	drag(t, &r, A, B)
	use_tool(t, &r,.Arrow)
	drag(t, &r, A, A)
	shp := d.shapes(&r.doc)
	l, lok := shp[0].kind.(d.Line)
	testing.expect(t, lok && l.a == A && l.b == B)
	a, aok := shp[1].kind.(d.Arrow)
	testing.expect(t, aok && a.a == A && a.b == A)
}

// ---------------------------------------------------------------------------
// History

@(test)
history_branch_and_redo_pruning :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	for _ in 0 ..< 3 {
		drag(t, &r, A, B, []d.Pt{C})
	}
	testing.expect_value(t, d.next_shape_id(&r.doc), u64(4))
	send(t, &r.c, Toolbar{.Undo})
	send(t, &r.c, Toolbar{.Undo})
	u, rd := d.history_depths(&r.doc)
	testing.expect_value(t, u, 1)
	testing.expect_value(t, rd, 2)
	// New gesture prunes redo and does not rewind IDs.
	res := drag(t, &r, B, A)
	testing.expect_value(t, res.added_id, d.Opt(u64){true, 4})
	_, rd = d.history_depths(&r.doc)
	testing.expect_value(t, rd, 0)
	redo := send(t, &r.c, Toolbar{.Redo})
	testing.expect_value(t, redo.events, Events{.Redraw})
	testing.expect_value(t, shape_count(&r), 2)
}

@(test)
history_drops_live_draft :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	drag(t, &r, A, B)
	send(t, &r.c, Down{.Left, A})
	tok := state(&r.c).left
	send(t, &r.c, Move{tok, C})
	res := send(t, &r.c, Toolbar{.Undo})
	testing.expect_value(t, res.events, Events{.Changed, .Redraw})
	testing.expect_value(t, state(&r.c).left, u64(0))
	// The late up carries a stale token and is silent.
	testing.expect_value(t, send(t, &r.c, Up{.Left, tok, B}), Result{})
	testing.expect_value(t, shape_count(&r), 0)
	// Empty history still redraws, and still drops a draft.
	send(t, &r.c, Down{.Left, A})
	res = send(t, &r.c, Toolbar{.Undo})
	_ = res
	testing.expect_value(t, state(&r.c).left, u64(0))
}

// ---------------------------------------------------------------------------
// Capture safety

@(test)
capture_cancel_focus_and_reenable :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	// Disable mid-pen, re-enable, late up with the old token.
	send(t, &r.c, Down{.Left, A})
	old := state(&r.c).left
	send(t, &r.c, Move{old, C})
	res := send(t, &r.c, Set_Editable{false})
	testing.expect_value(t, res.events, Events{.Redraw})
	testing.expect_value(t, state(&r.c).left, u64(0))
	testing.expect_value(t, send(t, &r.c, Set_Editable{false}), Result{})
	send(t, &r.c, Set_Editable{true})
	testing.expect_value(t, send(t, &r.c, Up{.Left, old, B}), Result{})
	testing.expect_value(t, shape_count(&r), 0)
	// A fresh down gets a new token; the old up still cannot terminate it.
	send(t, &r.c, Down{.Left, A})
	fresh := state(&r.c).left
	testing.expect(t, fresh != old && fresh != 0)
	testing.expect_value(t, send(t, &r.c, Up{.Left, old, B}), Result{})
	testing.expect_value(t, state(&r.c).left, fresh)
	testing.expect_value(t, send(t, &r.c, Move{old, B}), Result{})
	// Cancel and focus loss.
	res = send(t, &r.c, Cancel{})
	testing.expect_value(t, res.events, Events{.Redraw})
	testing.expect_value(t, send(t, &r.c, Cancel{}), Result{})
	testing.expect_value(t, send(t, &r.c, Focus_Lost{}), Result{})
	send(t, &r.c, Down{.Left, A})
	res = send(t, &r.c, Focus_Lost{})
	testing.expect_value(t, res.events, Events{.Redraw})
	testing.expect_value(t, len(state(&r.c).path), 0)
	// Tokens are never reused after cancel.
	send(t, &r.c, Down{.Left, A})
	testing.expect(t, state(&r.c).left > fresh)
}

@(test)
capture_middle_priority_and_independence :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	use_tool(t, &r,.Line)
	send(t, &r.c, Down{.Left, A})
	lt := state(&r.c).left
	// Middle down: silent, no focus, no redraw, works without bounds too.
	res := send(t, &r.c, Down{.Middle, {20, 20}})
	testing.expect_value(t, res, Result{})
	mt := state(&r.c).middle
	testing.expect(t, mt != 0 && mt != lt)
	testing.expect_value(t, send(t, &r.c, Down{.Middle, {1, 1}}), Result{}) // duplicate
	testing.expect_value(t, state(&r.c).middle, mt)
	// While middle is active, moves go to middle only.
	testing.expect_value(t, send(t, &r.c, Move{lt, B}), Result{})
	res = send(t, &r.c, Move{mt, {22, 18}})
	testing.expect_value(t, res.events, Events{.Redraw})
	testing.expect_value(t, r.doc.camera.pan_x, f32(-2))
	testing.expect_value(t, r.doc.camera.pan_y, f32(2))
	testing.expect_value(t, state(&r.c).start, A) // world sample fixed
	// Left up during pan commits with the current camera.
	res = send(t, &r.c, Up{.Left, lt, {30, 30}})
	testing.expect_value(t, res.events, Events{.Changed, .Redraw})
	testing.expect_value(t, state(&r.c).middle, mt)
	ln, _ := d.shapes(&r.doc)[0].kind.(d.Line)
	testing.expect_value(t, ln.a, A)
	testing.expect_value(t, ln.b, d.Pt{28, 32})
	// Mismatched and repeated middle ups.
	testing.expect_value(t, send(t, &r.c, Up{.Middle, mt + 1, A}), Result{})
	testing.expect_value(t, send(t, &r.c, Up{.Middle, lt, A}), Result{})
	testing.expect_value(t, send(t, &r.c, Up{.Middle, mt, A}), Result{})
	testing.expect_value(t, state(&r.c).middle, u64(0))
	testing.expect_value(t, send(t, &r.c, Up{.Middle, mt, A}), Result{})
	// Middle survives cancel only as cleared; pan persists.
	send(t, &r.c, Down{.Middle, A})
	send(t, &r.c, Cancel{})
	testing.expect_value(t, state(&r.c).middle, u64(0))
	testing.expect_value(t, r.doc.camera.pan_x, f32(-2))
}

@(test)
capture_without_bounds_and_layout_change :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r, false)
	defer teardown(&r)
	res := send(t, &r.c, Down{.Left, A})
	testing.expect_value(t, res, Result{events = {.Request_Focus}})
	testing.expect_value(t, state(&r.c).left, u64(0))
	send(t, &r.c, Set_Bounds{{true, Bounds{{10, 10}, {50, 50}}}})
	use_tool(t, &r,.Line)
	send(t, &r.c, Down{.Left, {12, 14}})
	tok := state(&r.c).left
	testing.expect_value(t, state(&r.c).start, d.Pt{2, 4})
	// Absent bounds: moves are ignored, a release falls back to current.
	send(t, &r.c, Move{tok, {20, 20}})
	testing.expect_value(t, state(&r.c).current, d.Pt{10, 10})
	send(t, &r.c, Set_Bounds{})
	testing.expect_value(t, send(t, &r.c, Move{tok, {99, 99}}), Result{})
	testing.expect_value(t, state(&r.c).left, tok) // capture survives layout loss
	res = send(t, &r.c, Up{.Left, tok, {99, 99}})
	testing.expect_value(t, res.events, Events{.Changed, .Redraw})
	ln, _ := d.shapes(&r.doc)[0].kind.(d.Line)
	testing.expect_value(t, ln.b, d.Pt{10, 10})
	// Existing world samples stay fixed across zoom changes.
	send(t, &r.c, Set_Bounds{{true, Bounds{{0, 0}, {100, 100}}}})
	send(t, &r.c, Down{.Left, {10, 10}})
	tok = state(&r.c).left
	send(t, &r.c, Toolbar{.Zoom_In})
	testing.expect_value(t, state(&r.c).start, d.Pt{10, 10})
	// Outside release is accepted without clamping.
	send(t, &r.c, Up{.Left, tok, {500, 500}})
	ln, _ = d.shapes(&r.doc)[1].kind.(d.Line)
	testing.expect_value(t, ln.b.x, f32(500) / zoom_in_from(1))
}

@(test)
tool_switch_during_drag_drops_draft_but_same_tool_keeps_it :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	send(t, &r.c, Down{.Left, A})
	tok := state(&r.c).left
	res := send(t, &r.c, Set_Tool{.Pen})
	testing.expect_value(t, res.events, Events{.Redraw})
	testing.expect_value(t, state(&r.c).left, tok)
	send(t, &r.c, Set_Color{.Green})
	send(t, &r.c, Toolbar{.Thin})
	testing.expect_value(t, state(&r.c).left, tok)
	res = send(t, &r.c, Set_Tool{.Rect})
	testing.expect_value(t, res.events, Events{.Redraw})
	testing.expect_value(t, state(&r.c).left, u64(0))
	testing.expect_value(t, send(t, &r.c, Up{.Left, tok, B}), Result{})
	testing.expect_value(t, shape_count(&r), 0)
}

// ---------------------------------------------------------------------------
// Toolbar, camera

@(test)
toolbar_swatches_width_and_zoom_limits :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	for tl in d.Draw_Tool {
		res := send(t, &r.c, Set_Tool{tl})
		testing.expect_value(t, res.events, Events{.Redraw})
		testing.expect_value(t, r.doc.tool, tl)
	}
	send(t, &r.c, Set_Color{.Cyan})
	testing.expect_value(t, r.doc.active_color, d.Rgba{channel(136), channel(192), channel(208), channel(255)})
	send(t, &r.c, Set_Color{.Green})
	testing.expect_value(t, r.doc.active_color, d.Rgba{channel(163), channel(190), channel(140), channel(255)})
	testing.expect_value(t, channel(255), f32(1))
	for _ in 0 ..< 30 {
		send(t, &r.c, Toolbar{.Thick})
	}
	testing.expect_value(t, r.doc.stroke_width, f32(20))
	res := send(t, &r.c, Toolbar{.Thick})
	testing.expect_value(t, res.events, Events{.Redraw}) // redraw even when clamped
	for _ in 0 ..< 30 {
		send(t, &r.c, Toolbar{.Thin})
	}
	testing.expect_value(t, r.doc.stroke_width, f32(1))
	// Fractional default width: 2.5 -> 1.5 -> 1.
	r.doc.stroke_width = 2.5
	send(t, &r.c, Toolbar{.Thin})
	testing.expect_value(t, r.doc.stroke_width, f32(1.5))
	// Zoom: isolated steps and both clamps, pan untouched.
	r.doc.camera = {7, 8, 1}
	send(t, &r.c, Toolbar{.Zoom_In})
	testing.expect_value(t, r.doc.camera.zoom, zoom_in_from(1))
	for _ in 0 ..< 40 {
		send(t, &r.c, Toolbar{.Zoom_In})
	}
	testing.expect_value(t, r.doc.camera.zoom, f32(4))
	res = send(t, &r.c, Toolbar{.Zoom_In})
	testing.expect_value(t, res.events, Events{.Redraw})
	for _ in 0 ..< 40 {
		send(t, &r.c, Toolbar{.Zoom_Out})
	}
	testing.expect_value(t, r.doc.camera.zoom, f32(0.2))
	testing.expect_value(t, r.doc.camera.pan_x, f32(7))
	testing.expect_value(t, r.doc.camera.pan_y, f32(8))
}

@(test)
set_bounds_validation :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	before := snap(&r)
	big := f32(3e38)
	bad := [?]Bounds {
		{{0, 0}, {0, 10}},
		{{0, 0}, {10, -1}},
		{{nan_f32(), 0}, {10, 10}},
		{{0, inf_f32()}, {10, 10}},
		{{0, 0}, {nan_f32(), 10}},
		{{big, 0}, {big, 10}}, // far edge overflows
		{{1e8, 0}, {1, 10}}, // far edge equals origin after rounding
	}
	for b in bad {
		res := dispatch(&r.c, Set_Bounds{{true, b}})
		testing.expect_value(t, res, Result{err = .Invalid_Data})
	}
	same(t, before, snap(&r))
	// Absent clears layout only.
	send(t, &r.c, Down{.Left, A})
	mid := snap(&r)
	send(t, &r.c, Set_Bounds{})
	after := snap(&r)
	testing.expect_value(t, after.bounds.present, false)
	testing.expect_value(t, after.left, mid.left)
}

@(test)
numeric_failures_preserve_state :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	send(t, &r.c, Down{.Left, A})
	tok := state(&r.c).left
	send(t, &r.c, Move{tok, C})
	before := snap(&r)
	nan := nan_f32()
	inf := inf_f32()
	big := f32(3e38)
	cmds := [?]Command {
		Down{.Left, {nan, 0}},
		Down{.Middle, {0, inf}},
		Move{tok, {0, -inf}},
		Move{0, {nan, 0}},
		Up{.Left, tok, {inf, 0}},
		Up{.Middle, 0, {0, nan}},
	}
	for cmd in cmds {
		res := dispatch(&r.c, cmd)
		testing.expect_value(t, res, Result{err = .Invalid_Data})
	}
	same(t, before, snap(&r))
	// Invalid tags.
	bad_tool := transmute(d.Draw_Tool)u8(9)
	bad_swatch := transmute(Swatch)u8(7)
	bad_action := transmute(Action)u8(77)
	bad_button := transmute(Button)u8(4)
	for cmd in ([?]Command{Set_Tool{bad_tool}, Set_Color{bad_swatch}, Toolbar{bad_action}, Down{bad_button, A}, Up{bad_button, tok, A}}) {
		testing.expect_value(t, dispatch(&r.c, cmd), Result{err = .Invalid_Data})
	}
	testing.expect_value(t, dispatch(&r.c, nil), Result{err = .Invalid_Data})
	same(t, before, snap(&r))
	// Subtraction overflow against a far origin.
	send(t, &r.c, Set_Bounds{{true, Bounds{{big, 0}, {1e37, 10}}}})
	before = snap(&r)
	testing.expect_value(t, dispatch(&r.c, Move{tok, {-big, 0}}), Result{err = .Invalid_Data})
	testing.expect_value(t, dispatch(&r.c, Up{.Left, tok, {-big, 0}}), Result{err = .Invalid_Data})
	same(t, before, snap(&r))
	_, ok := world(&r.c, {-big, 0})
	testing.expect_value(t, ok, false)
	// World addition overflow.
	send(t, &r.c, Set_Bounds{{true, Bounds{{0, 0}, {10, 10}}}})
	r.doc.camera = {big, 0, 1}
	_, ok = world(&r.c, {big, 0})
	testing.expect_value(t, ok, false)
	// Quotient overflow with tiny zoom.
	r.doc.camera = {0, 0, 1e-30}
	_, ok = world(&r.c, {1e10, 0})
	testing.expect_value(t, ok, false)
	_, ok = world(&r.c, {nan, 0})
	testing.expect_value(t, ok, false)
	// Retry still works after errors: the original token finishes the gesture.
	r.doc.camera = d.camera_default()
	res := send(t, &r.c, Up{.Left, tok, B})
	testing.expect_value(t, res.events, Events{.Changed, .Redraw})
}

@(test)
pan_failures_are_atomic :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	big := f32(3e38)
	r.doc.camera = {big, 0, 1}
	send(t, &r.c, Down{.Middle, {0, 0}})
	tok := state(&r.c).middle
	before := snap(&r)
	// pan_x - (-3e38) overflows: neither axis may change.
	res := dispatch(&r.c, Move{tok, {-big, 5}})
	testing.expect_value(t, res, Result{err = .Invalid_Data})
	same(t, before, snap(&r))
	// Quotient overflow: dx / zoom with tiny zoom.
	r.doc.camera = {0, 0, 1e-30}
	before = snap(&r)
	res = dispatch(&r.c, Move{tok, {1e10, 1}})
	testing.expect_value(t, res, Result{err = .Invalid_Data})
	same(t, before, snap(&r))
	// Delta overflow.
	r.doc.camera = {0, 0, 1}
	send(t, &r.c, Up{.Middle, tok, A})
	send(t, &r.c, Down{.Middle, {big, 0}})
	tok = state(&r.c).middle
	before = snap(&r)
	res = dispatch(&r.c, Move{tok, {-big, 0}})
	testing.expect_value(t, res, Result{err = .Invalid_Data})
	same(t, before, snap(&r))
}

// ---------------------------------------------------------------------------
// Token exhaustion, init, destroy

@(test)
token_exhaustion_is_refused_before_mutation :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	r.c.counter = max(u64)
	before := snap(&r)
	testing.expect_value(t, dispatch(&r.c, Down{.Left, A}), Result{err = .Overflow})
	testing.expect_value(t, dispatch(&r.c, Down{.Middle, A}), Result{err = .Overflow})
	same(t, before, snap(&r))
	use_tool(t, &r,.Select) // Select needs no token
	send(t, &r.c, Down{.Left, A})
	use_tool(t, &r,.Pen)
	r.c.counter = max(u64) - 1
	send(t, &r.c, Down{.Left, A})
	testing.expect_value(t, state(&r.c).left, max(u64))
	testing.expect_value(t, dispatch(&r.c, Down{.Middle, A}), Result{err = .Overflow})
	// Cancel never resets the counter.
	send(t, &r.c, Cancel{})
	testing.expect_value(t, r.c.counter, max(u64))
	testing.expect_value(t, dispatch(&r.c, Down{.Left, A}), Result{err = .Overflow})
}

@(test)
init_validation_and_destroy :: proc(t: ^testing.T) {
	c: Controller
	testing.expect_value(t, init(&c, nil, true), d.Error.Invalid_Data)
	testing.expect(t, !c.ready)
	zero: d.Canvas_Doc
	testing.expect_value(t, init(&c, &zero, true), d.Error.Invalid_Data)
	doc: d.Canvas_Doc
	testing.expect_value(t, d.canvas_init(&doc, 1, "t"), d.Error.None)
	defer d.canvas_destroy(&doc)
	doc.camera.zoom = 0
	testing.expect_value(t, init(&c, &doc, true), d.Error.Invalid_Data)
	doc.camera.zoom = -1
	testing.expect_value(t, init(&c, &doc, true), d.Error.Invalid_Data)
	doc.camera = {nan_f32(), 0, 1}
	testing.expect_value(t, init(&c, &doc, true), d.Error.Invalid_Data)
	doc.camera = {0, 0, 1}
	doc.stroke_width = inf_f32()
	testing.expect_value(t, init(&c, &doc, true), d.Error.Invalid_Data)
	doc.stroke_width = 2.5
	doc.active_color[2] = nan_f32()
	testing.expect_value(t, init(&c, &doc, true), d.Error.Invalid_Data)
	doc.active_color = {0, 0, 0, 1}
	doc.tool = transmute(d.Draw_Tool)u8(8)
	testing.expect_value(t, init(&c, &doc, true), d.Error.Invalid_Data)
	doc.tool = .Pen
	// Zoom outside toolbar limits is preserved.
	doc.camera.zoom = 9
	testing.expect_value(t, init(&c, &doc, false), d.Error.None)
	testing.expect_value(t, doc.camera.zoom, f32(9))
	st := state(&c)
	testing.expect(t, !st.editable && st.left == 0 && st.middle == 0 && st.path == nil && !st.bounds.present)
	// Dispatch on a destroyed controller is rejected; destroy is repeatable.
	destroy(&c)
	destroy(&c)
	testing.expect_value(t, dispatch(&c, Cancel{}), Result{err = .Invalid_Data})
	_, wok := world(&c, A)
	testing.expect_value(t, wok, false)
	_, pok := preview(&c)
	testing.expect_value(t, pok, false)
	// Rebind after destroy, with allocated storage released by destroy.
	testing.expect_value(t, init(&c, &doc, true), d.Error.None)
	send(t, &c, Set_Bounds{{true, Bounds{{0, 0}, {10, 10}}}})
	send(t, &c, Down{.Left, A})
	destroy(&c)
	testing.expect(t, !c.ready && c.doc == nil && raw_data(c.buf) == nil && c.counter == 0 && c.left == 0 && c.middle == 0 && c.used == 0)
}

// ---------------------------------------------------------------------------
// Storage

@(test)
capacity_growth_rules :: proc(t: ^testing.T) {
	n, e := next_capacity_in(0, 0, POINT_LIMIT)
	testing.expect(t, n == 8 && e == .None)
	n, e = next_capacity_in(8, 8, POINT_LIMIT)
	testing.expect(t, n == 16 && e == .None)
	n, e = next_capacity_in(10, 10, 15)
	testing.expect(t, n == 15 && e == .None) // saturates
	n, e = next_capacity_in(15, 15, 15)
	testing.expect_value(t, e, d.Error.Overflow)
	_, e = next_capacity_in(8, max(int), POINT_LIMIT)
	testing.expect_value(t, e, d.Error.Overflow)
	_, e = next_capacity_in(POINT_LIMIT, POINT_LIMIT, POINT_LIMIT)
	testing.expect_value(t, e, d.Error.Overflow)
	n, e = next_capacity_in(POINT_LIMIT / 2 + 1, POINT_LIMIT / 2 + 1, POINT_LIMIT)
	testing.expect(t, n == POINT_LIMIT && e == .None)
	testing.expect(t, POINT_LIMIT * size_of(d.Pt) <= max(int))
	n, e = next_capacity_in(0, 0, 3)
	testing.expect(t, n == 3 && e == .None)
}

@(test)
pen_storage_is_linear_over_many_moves :: proc(t: ^testing.T) {
	f := Fail_Alloc{inner = context.allocator}
	r: Rig
	setup(t, &r, true, fail_allocator(&f))
	defer teardown(&r)
	// Zoom 1, bounds 100x100: use coordinates in [0, 100).
	send(t, &r.c, Down{.Left, A})
	tok := state(&r.c).left
	N :: 100_000
	for i in 0 ..< N {
		p := d.Pt{f32(i % 100), f32((i / 100) % 100)}
		send(t, &r.c, Move{tok, p})
		_, ok := preview(&r.c)
		if !ok {
			testing.fail_now(t, "preview vanished")
		}
	}
	testing.expect_value(t, len(state(&r.c).path), N + 1)
	testing.expect(t, f.count <= 20, "allocation count must be logarithmic")
	testing.expect(t, f.bytes <= 4 * (N + 1) * size_of(d.Pt), "copied bytes must be linear")
	f.count = 0
	res := send(t, &r.c, Up{.Left, tok, {98, 99}})
	testing.expect_value(t, res.events, Events{.Changed, .Redraw})
	testing.expect(t, f.count <= 1)
	testing.expect_value(t, len(kind_points(d.shapes(&r.doc)[0])), N + 2)
	// Reuse after commit: no allocation for a short stroke, old stroke intact.
	f.count = 0
	drag(t, &r, A, B)
	testing.expect_value(t, f.count, 0)
	testing.expect_value(t, len(kind_points(d.shapes(&r.doc)[0])), N + 2)
	send(t, &r.c, Toolbar{.Undo})
	send(t, &r.c, Toolbar{.Undo})
	send(t, &r.c, Toolbar{.Redo})
	testing.expect_value(t, len(kind_points(d.shapes(&r.doc)[0])), N + 2)
}

@(test)
allocation_failure_at_pen_down_move_and_up :: proc(t: ^testing.T) {
	f := Fail_Alloc{inner = context.allocator}
	r: Rig
	setup(t, &r, true, fail_allocator(&f))
	defer teardown(&r)
	// Down: first allocation fails.
	before := snap(&r)
	f.always_fail = true
	res := dispatch(&r.c, Down{.Left, A})
	testing.expect_value(t, res, Result{err = .Out_Of_Memory}) // not even focus
	same(t, before, snap(&r))
	f.always_fail = false
	send(t, &r.c, Down{.Left, A})
	tok := state(&r.c).left
	// Fill to capacity (8 points), then fail growth on the next move.
	for i in 1 ..< 8 {
		send(t, &r.c, Move{tok, {f32(i), 0}})
	}
	testing.expect_value(t, len(state(&r.c).path), 8)
	before = snap(&r)
	f.always_fail = true
	res = dispatch(&r.c, Move{tok, {50, 0}})
	testing.expect_value(t, res, Result{err = .Out_Of_Memory})
	same(t, before, snap(&r))
	_, pok := preview(&r.c)
	testing.expect_value(t, pok, true)
	// Up at capacity with a distinct end also fails atomically.
	res = dispatch(&r.c, Up{.Left, tok, {60, 0}})
	testing.expect_value(t, res, Result{err = .Out_Of_Memory})
	same(t, before, snap(&r))
	testing.expect_value(t, shape_count(&r), 0)
	// Retry exactly once, allocation restored.
	f.always_fail = false
	res = send(t, &r.c, Up{.Left, tok, {60, 0}})
	testing.expect_value(t, res.events, Events{.Changed, .Redraw})
	testing.expect_value(t, len(kind_points(d.shapes(&r.doc)[0])), 9)
	testing.expect_value(t, send(t, &r.c, Up{.Left, tok, {60, 0}}), Result{})
	testing.expect_value(t, shape_count(&r), 1)
}

@(test)
allocation_failure_inside_drawing_add :: proc(t: ^testing.T) {
	failures := 0
	for n in 1 ..< 6 {
		df := Fail_Alloc{inner = context.allocator}
		r: Rig
		setup(t, &r, true, context.allocator, fail_allocator(&df))
		send(t, &r.c, Down{.Left, A})
		tok := state(&r.c).left
		send(t, &r.c, Move{tok, C})
		before := snap(&r)
		df.count = 0
		df.fail_at = n
		res := dispatch(&r.c, Up{.Left, tok, B})
		if res.err != .None {
			failures += 1
			testing.expect_value(t, res, Result{err = .Out_Of_Memory})
			same(t, before, snap(&r))
			testing.expect_value(t, shape_count(&r), 0)
			df.fail_at = 0
			res = send(t, &r.c, Up{.Left, tok, B}) // retry with the original token
		}
		testing.expect_value(t, res.events, Events{.Changed, .Redraw})
		testing.expect_value(t, shape_count(&r), 1)
		testing.expect_value(t, d.next_shape_id(&r.doc), u64(2))
		testing.expect_value(t, state(&r.c).left, u64(0))
		teardown(&r)
	}
	testing.expect(t, failures >= 1, "the first drawing allocation must fail at least once")
}

@(test)
id_exhaustion_preserves_draft :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	// Restore a document whose next ID is max(u64): add must fail cleanly.
	destroy(&r.c)
	d.canvas_destroy(&r.doc)
	items := []d.Shape{{id = max(u64) - 1, kind = d.Line{A, B}, stroke = {0, 0, 0, 1}, stroke_width = 1}}
	err, _ := d.canvas_restore(&r.doc, 1, "t", d.camera_default(), items)
	testing.expect_value(t, err, d.Error.None)
	testing.expect_value(t, init(&r.c, &r.doc, true), d.Error.None)
	send(t, &r.c, Set_Bounds{{true, Bounds{{0, 0}, {100, 100}}}})
	send(t, &r.c, Down{.Left, A})
	tok := state(&r.c).left
	send(t, &r.c, Move{tok, C})
	before := snap(&r)
	res := dispatch(&r.c, Up{.Left, tok, B})
	testing.expect_value(t, res, Result{err = .Id_Exhausted})
	same(t, before, snap(&r))
	send(t, &r.c, Cancel{})
	testing.expect_value(t, len(state(&r.c).path), 0)
}

@(test)
gesture_to_shape_rejects_invalid_geometry :: proc(t: ^testing.T) {
	nan := nan_f32()
	inf := inf_f32()
	k, e := gesture_to_shape(.Line, {nan, 0}, B, nil)
	testing.expect(t, k == nil && e == .Invalid_Data)
	k, e = gesture_to_shape(.Line, A, {0, inf}, nil)
	testing.expect(t, k == nil && e == .Invalid_Data)
	k, e = gesture_to_shape(.Select, A, B, []d.Pt{{math.F32_MAX, -inf}})
	testing.expect(t, k == nil && e == .Invalid_Data)
	k, e = gesture_to_shape(transmute(d.Draw_Tool)u8(6), A, B, nil)
	testing.expect(t, k == nil && e == .Invalid_Data)
}

@(test)
readonly_left_down_does_not_capture_even_after_zoom :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	send(t, &r.c, Set_Editable{false})
	send(t, &r.c, Down{.Left, A})
	testing.expect_value(t, state(&r.c).left, u64(0))
	// Pan across a disable: middle taken while editable survives Set_Editable{false}.
	send(t, &r.c, Set_Editable{true})
	send(t, &r.c, Down{.Middle, {5, 5}})
	mt := state(&r.c).middle
	send(t, &r.c, Set_Editable{false})
	testing.expect_value(t, state(&r.c).middle, mt)
	send(t, &r.c, Move{mt, {6, 6}})
	testing.expect_value(t, r.doc.camera.pan_x, f32(-1))
}

// ---------------------------------------------------------------------------
// Acceptance-matrix cases of design.md that need a restored document, a
// nonopaque style, the opposite acquisition order and a disabled allocator.

// Rebinds the rig to a document restored from items.
restore_rig :: proc(t: ^testing.T, r: ^Rig, items: []d.Shape, loc := #caller_location) {
	destroy(&r.c)
	d.canvas_destroy(&r.doc)
	err, _ := d.canvas_restore(&r.doc, 1, "t", d.camera_default(), items)
	testing.expect_value(t, err, d.Error.None, loc = loc)
	testing.expect_value(t, init(&r.c, &r.doc, true), d.Error.None, loc = loc)
	send(t, &r.c, Set_Bounds{{true, Bounds{{0, 0}, {100, 100}}}}, loc)
}

@(test)
select_hits_restored_zero_id_text_empty_path_and_ellipse_corner :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	black := d.Rgba{0, 0, 0, 1}
	items := []d.Shape {
		{id = 5, kind = d.Rect{{0, 0}, {10, 10}}, stroke = black, stroke_width = 1},
		{id = 3, kind = d.Freehand{points = nil}, stroke = black, stroke_width = 1},
		{id = 4, kind = d.Text{origin = {20, 0}, w = 10, h = 10, label = "t"}, stroke = black, stroke_width = 1},
		{id = 0, kind = d.Ellipse{{5, 5}, {15, 15}}, stroke = black, stroke_width = 1}, // top, ID zero
	}
	restore_rig(t, &r, items)
	use_tool(t, &r, .Select)
	counter := r.c.counter
	// Overlap: the later shape (ID zero) wins over the Rect underneath.
	send(t, &r.c, Down{.Left, {6, 6}})
	testing.expect_value(t, r.doc.selected_id, d.Opt(u64){true, 0})
	// The Ellipse corner is inclusive (its box is [5,15]^2).
	send(t, &r.c, Down{.Left, {15, 15}})
	testing.expect_value(t, r.doc.selected_id, d.Opt(u64){true, 0})
	// Only the Rect contains this point.
	send(t, &r.c, Down{.Left, {2, 2}})
	testing.expect_value(t, r.doc.selected_id, d.Opt(u64){true, 5})
	// Text hits through its box; the empty Freehand has no box and is never hit.
	send(t, &r.c, Down{.Left, {25, 5}})
	testing.expect_value(t, r.doc.selected_id, d.Opt(u64){true, 4})
	send(t, &r.c, Down{.Left, {0, 0}})
	testing.expect_value(t, r.doc.selected_id, d.Opt(u64){true, 5})
	// A miss clears the selection. No capture or token was ever taken.
	send(t, &r.c, Down{.Left, {50, 50}})
	testing.expect_value(t, r.doc.selected_id.present, false)
	testing.expect_value(t, state(&r.c).left, u64(0))
	testing.expect_value(t, r.c.counter, counter)
	testing.expect_value(t, shape_count(&r), 4)
	testing.expect_value(t, d.next_shape_id(&r.doc), u64(6))
}

@(test)
nonopaque_style_preview_fill_and_stroke_alpha :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r, false)
	defer teardown(&r)
	destroy(&r.c)
	r.doc.active_color = d.Rgba{0.25, 0.5, 0.75, 0.5}
	testing.expect_value(t, init(&r.c, &r.doc, true), d.Error.None)
	send(t, &r.c, Set_Bounds{{true, Bounds{{0, 0}, {100, 100}}}})
	use_tool(t, &r, .Rect)
	send(t, &r.c, Down{.Left, A})
	tok := state(&r.c).left
	send(t, &r.c, Move{tok, B})
	// Preview replaces the alpha (it is not multiplied) and has no fill.
	p, ok := preview(&r.c)
	testing.expect_value(t, ok, true)
	testing.expect_value(t, p.stroke, d.Rgba{0.25, 0.5, 0.75, PREVIEW_ALPHA})
	testing.expect_value(t, p.fill.present, false)
	send(t, &r.c, Up{.Left, tok, B})
	// The committed stroke keeps the original alpha; the fill replaces it by 0.18.
	s := d.shapes(&r.doc)[0]
	testing.expect_value(t, s.stroke, d.Rgba{0.25, 0.5, 0.75, 0.5})
	testing.expect_value(t, s.fill, d.Opt(d.Rgba){true, d.Rgba{0.25, 0.5, 0.75, FILL_ALPHA}})
	// Ellipse commits the same fill; Line has none.
	use_tool(t, &r, .Ellipse)
	drag(t, &r, A, B)
	testing.expect_value(t, d.shapes(&r.doc)[1].fill, d.Opt(d.Rgba){true, d.Rgba{0.25, 0.5, 0.75, FILL_ALPHA}})
	testing.expect_value(t, d.shapes(&r.doc)[1].stroke, d.Rgba{0.25, 0.5, 0.75, 0.5})
	use_tool(t, &r, .Line)
	drag(t, &r, A, B)
	testing.expect_value(t, d.shapes(&r.doc)[2].fill.present, false)
}

@(test)
middle_before_left_then_left_resumes_after_middle_release :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	use_tool(t, &r, .Line)
	send(t, &r.c, Down{.Middle, {20, 20}})
	mt := state(&r.c).middle
	testing.expect(t, mt != 0)
	res := send(t, &r.c, Down{.Left, {4, 4}})
	lt := state(&r.c).left
	testing.expect(t, lt != 0 && lt != mt && lt > mt)
	testing.expect_value(t, res.events, Events{.Request_Focus, .Redraw})
	testing.expect_value(t, state(&r.c).start, d.Pt{4, 4})
	// While the pan is active a move with the left token is ignored.
	before := snap(&r)
	res = send(t, &r.c, Move{lt, {8, 8}})
	testing.expect_value(t, res, Result{})
	same(t, before, snap(&r))
	// The pan moves only the camera; the left draft is untouched.
	send(t, &r.c, Move{mt, {24, 20}})
	testing.expect_value(t, r.doc.camera.pan_x, f32(-4))
	testing.expect_value(t, r.doc.camera.pan_y, f32(0))
	testing.expect_value(t, state(&r.c).left, lt)
	testing.expect_value(t, state(&r.c).current, d.Pt{4, 4})
	// Releasing the middle button ends the pan and leaves the left capture.
	send(t, &r.c, Up{.Middle, mt, {24, 20}})
	testing.expect_value(t, state(&r.c).middle, u64(0))
	testing.expect_value(t, state(&r.c).left, lt)
	// Drawing resumes with the original token and the moved camera.
	send(t, &r.c, Move{lt, {8, 8}})
	testing.expect_value(t, state(&r.c).current, d.Pt{4, 8})
	res = send(t, &r.c, Up{.Left, lt, {12, 8}})
	testing.expect_value(t, res.events, Events{.Changed, .Redraw})
	l, lok := d.shapes(&r.doc)[0].kind.(d.Line)
	testing.expect(t, lok && l.a == d.Pt{4, 4} && l.b == d.Pt{8, 8})
}

@(test)
cancel_after_allocation_failure_with_allocations_disabled :: proc(t: ^testing.T) {
	f := Fail_Alloc{inner = context.allocator}
	r: Rig
	setup(t, &r, true, fail_allocator(&f))
	defer teardown(&r)
	send(t, &r.c, Down{.Left, A})
	tok := state(&r.c).left
	for i in 1 ..< 8 {
		send(t, &r.c, Move{tok, {f32(i), 0}}) // fill the 8-point buffer
	}
	before := snap(&r)
	f.always_fail = true
	res := dispatch(&r.c, Move{tok, {50, 0}}) // growth fails
	testing.expect_value(t, res, Result{err = .Out_Of_Memory})
	same(t, before, snap(&r))
	// Cancel needs no allocation: it succeeds while every allocation still fails.
	f.count = 0
	res = dispatch(&r.c, Cancel{})
	testing.expect_value(t, res, Result{events = {.Redraw}})
	testing.expect_value(t, f.count, 0)
	testing.expect_value(t, state(&r.c).left, u64(0))
	testing.expect_value(t, len(state(&r.c).path), 0)
	_, pok := preview(&r.c)
	testing.expect_value(t, pok, false)
	testing.expect_value(t, shape_count(&r), 0)
	// The old token is stale and a fresh gesture works once allocation returns.
	f.always_fail = false
	res = send(t, &r.c, Up{.Left, tok, {60, 0}})
	testing.expect_value(t, res, Result{})
	testing.expect_value(t, shape_count(&r), 0)
	res = drag(t, &r, A, B)
	testing.expect_value(t, res.events, Events{.Changed, .Redraw})
	testing.expect_value(t, shape_count(&r), 1)
}
