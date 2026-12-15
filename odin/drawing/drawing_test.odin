#+test
package drawing

// Tests for the drawing canvas: fixtures transcribed from the Rust tests of
// canvas.rs, every box and camera rule, the numeric and ID boundaries, deep
// ownership, allocation-failure atomicity and a randomized differential run
// against a snapshot-stack reference that mirrors the Rust implementation.

import "base:runtime"
import "core:math"
import "core:mem"
import "core:testing"

// ---------------------------------------------------------------------------
// Helpers

nan_f32 :: proc() -> f32 {
	return transmute(f32)u32(0x7FC00000)
}

inf_f32 :: proc() -> f32 {
	return transmute(f32)u32(0x7F800000)
}

new_doc :: proc(t: ^testing.T, title := "t") -> (c: Canvas_Doc) {
	testing.expect_value(t, canvas_init(&c, 1, title), Error.None)
	return c
}

is_zero :: proc(c: ^Canvas_Doc) -> bool {
	s := &c.store
	if s.ready || c.id != 0 || len(c.title) != 0 {
		return false
	}
	return s.items == nil && s.edits == nil && s.count == 0 && s.next_id == 0
}

// Independent of the production default: f32(v) / 255 evaluated in f32.
test_u8c :: proc(v: u8) -> f32 {
	return f32(v) / 255
}

rect :: proc(x0, y0, x1, y1: f32) -> Shape_Kind {
	return Rect{{x0, y0}, {x1, y1}}
}

add :: proc(t: ^testing.T, c: ^Canvas_Doc, kind: Shape_Kind, fill := Opt(Rgba){}) -> u64 {
	id, err := add_shape(c, kind, fill)
	testing.expect_value(t, err, Error.None)
	return id
}

ids_of :: proc(c: ^Canvas_Doc) -> []u64 {
	view := shapes(c)
	out := make([]u64, len(view), context.temp_allocator)
	for s, i in view {
		out[i] = s.id
	}
	return out
}

expect_ids :: proc(t: ^testing.T, c: ^Canvas_Doc, want: []u64, loc := #caller_location) {
	got := ids_of(c)
	ok := len(got) == len(want)
	if ok {
		for id, i in want {
			ok = ok && got[i] == id
		}
	}
	testing.expectf(t, ok, "ids: want %v got %v", want, got, loc = loc)
}

expect_depths :: proc(t: ^testing.T, c: ^Canvas_Doc, undo_n, redo_n: int, loc := #caller_location) {
	u, r := history_depths(c)
	testing.expectf(t, u == undo_n && r == redo_n, "depths: want %d/%d got %d/%d", undo_n, redo_n, u, r, loc = loc)
}

hit :: proc(c: ^Canvas_Doc, x, y: f32) -> (id: u64, present: bool) {
	h := hit_test(c, Pt{x, y})
	return h.value, h.present
}

expect_hit :: proc(t: ^testing.T, c: ^Canvas_Doc, x, y: f32, want: Opt(u64), loc := #caller_location) {
	got := hit_test(c, Pt{x, y})
	testing.expectf(t, got == want, "hit (%v,%v): want %v got %v", x, y, want, got, loc = loc)
}

restore_with_ids :: proc(ids: []u64, allocator := context.allocator) -> (c: Canvas_Doc, err: Error, dup: u64) {
	items := make([]Shape, len(ids), context.temp_allocator)
	for id, i in ids {
		items[i] = Shape {
			id           = id,
			kind         = Freehand{},
			stroke_width = 1,
		}
	}
	err, dup = canvas_restore(&c, 9, "r", camera_default(), items, allocator)
	return
}

payload_ptr :: proc(kind: Shape_Kind) -> rawptr {
	#partial switch k in kind {
	case Freehand:
		return raw_data(k.points)
	case Text:
		return raw_data(k.label)
	}
	return nil
}

kind_equal :: proc(a, b: Shape_Kind) -> bool {
	switch x in a {
	case nil:
		return b == nil
	case Freehand:
		y, ok := b.(Freehand)
		if !ok || len(x.points) != len(y.points) {
			return false
		}
		for p, i in x.points {
			if p != y.points[i] {
				return false
			}
		}
		return true
	case Rect:
		y, ok := b.(Rect)
		return ok && x == y
	case Ellipse:
		y, ok := b.(Ellipse)
		return ok && x == y
	case Line:
		y, ok := b.(Line)
		return ok && x == y
	case Arrow:
		y, ok := b.(Arrow)
		return ok && x == y
	case Text:
		y, ok := b.(Text)
		return ok && x.origin == y.origin && x.w == y.w && x.h == y.h && x.label == y.label
	}
	return false
}

// A snapshot of everything observable, including payload pointers.
Snap :: struct {
	headers: []Shape, // shallow copy of the list headers
	deep:    []Shape, // payload contents cloned
	base:    rawptr,
	undo_n:  int,
	redo_n:  int,
	next:    u64,
	sel:     Opt(u64),
}

snap_of :: proc(c: ^Canvas_Doc) -> (s: Snap) {
	view := shapes(c)
	s.headers = make([]Shape, len(view), context.temp_allocator)
	copy(s.headers, view)
	s.deep = make([]Shape, len(view), context.temp_allocator)
	for sh, i in view {
		s.deep[i] = sh
		#partial switch k in sh.kind {
		case Freehand:
			pts := make([]Pt, len(k.points), context.temp_allocator)
			copy(pts, k.points)
			s.deep[i].kind = Freehand{pts}
		case Text:
			b := make([]u8, len(k.label), context.temp_allocator)
			copy(b, transmute([]u8)k.label)
			s.deep[i].kind = Text{k.origin, k.w, k.h, string(b)}
		}
	}
	s.base = raw_data(view)
	s.undo_n, s.redo_n = history_depths(c)
	s.next = next_shape_id(c)
	s.sel = c.selected_id
	return
}

snap_equal :: proc(a, b: Snap) -> bool {
	if len(a.headers) != len(b.headers) || a.base != b.base || a.undo_n != b.undo_n || a.redo_n != b.redo_n {
		return false
	}
	if a.next != b.next || a.sel != b.sel {
		return false
	}
	for h, i in a.headers {
		o := b.headers[i]
		if h.id != o.id || h.stroke != o.stroke || h.fill != o.fill || h.stroke_width != o.stroke_width {
			return false
		}
		if payload_ptr(h.kind) != payload_ptr(o.kind) || !kind_equal(a.deep[i].kind, b.deep[i].kind) {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// canvas.rs tests

@(test)
canvas_restore_ids :: proc(t: ^testing.T) {
	source := new_doc(t, "source")
	defer canvas_destroy(&source)
	for _ in 0 ..< 7 {
		add(t, &source, Freehand{})
	}
	view := shapes(&source)
	items := [2]Shape{view[2], view[6]}

	restored: Canvas_Doc
	err, _ := canvas_restore(&restored, 1, "restored", source.camera, items[:])
	testing.expect_value(t, err, Error.None)
	defer canvas_destroy(&restored)
	testing.expect_value(t, add(t, &restored, Freehand{}), u64(8))

	twice := [2]Shape{items[0], items[0]}
	dup_doc: Canvas_Doc
	dup: u64
	err, dup = canvas_restore(&dup_doc, 1, "", source.camera, twice[:])
	testing.expect_value(t, err, Error.Duplicate_Id)
	testing.expect_value(t, dup, u64(3))
	testing.expect(t, is_zero(&dup_doc), "failed restore leaves the output zero")

	big := items[0]
	big.id = max(u64)
	max_doc: Canvas_Doc
	err, _ = canvas_restore(&max_doc, 1, "", source.camera, []Shape{big})
	testing.expect_value(t, err, Error.Id_Exhausted)
	testing.expect(t, is_zero(&max_doc), "exhausted restore leaves the output zero")

	empty: Canvas_Doc
	err, _ = canvas_restore(&empty, 1, "", source.camera, nil)
	testing.expect_value(t, err, Error.None)
	defer canvas_destroy(&empty)
	testing.expect_value(t, add(t, &empty, Freehand{}), u64(1))
}

@(test)
hit_test_excludes_outside_bbox :: proc(t: ^testing.T) {
	c := new_doc(t, "test")
	defer canvas_destroy(&c)
	id := add(t, &c, rect(0, 0, 10, 10))
	expect_hit(t, &c, 10, 5, {true, id})
	expect_hit(t, &c, 12, 5, {})
}

@(test)
canvas_add_hit_test_and_undo_redo :: proc(t: ^testing.T) {
	c := new_doc(t, "Sketch")
	defer canvas_destroy(&c)
	id := add(t, &c, rect(10, 10, 100, 60))
	expect_hit(t, &c, 50, 30, {true, id})
	expect_hit(t, &c, 200, 200, {})
	testing.expect(t, undo(&c))
	testing.expect_value(t, len(shapes(&c)), 0)
	testing.expect(t, redo(&c))
	testing.expect_value(t, len(shapes(&c)), 1)
}

// ---------------------------------------------------------------------------
// Identity and restoration

@(test)
restore_id_cases :: proc(t: ^testing.T) {
	c, err, _ := restore_with_ids([]u64{3, 7})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, next_shape_id(&c), u64(8))
	expect_ids(t, &c, []u64{3, 7})
	canvas_destroy(&c)

	// unsorted with zero: order is preserved, next follows the maximum
	c, err, _ = restore_with_ids([]u64{5, 0, 2})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, next_shape_id(&c), u64(6))
	expect_ids(t, &c, []u64{5, 0, 2})
	canvas_destroy(&c)

	c, err, _ = restore_with_ids([]u64{0})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, next_shape_id(&c), u64(1))
	canvas_destroy(&c)

	// first repeated occurrence in input order, even after the maximum ID
	dup: u64
	c, err, dup = restore_with_ids([]u64{max(u64), 3, 3})
	testing.expect_value(t, err, Error.Duplicate_Id)
	testing.expect_value(t, dup, u64(3))
	testing.expect(t, is_zero(&c), "zero on failure")

	// multiple groups: the least second index wins
	_, err, dup = restore_with_ids([]u64{1, 2, 2, 1})
	testing.expect_value(t, err, Error.Duplicate_Id)
	testing.expect_value(t, dup, u64(2))
	_, err, dup = restore_with_ids([]u64{2, 1, 1, 2})
	testing.expect_value(t, err, Error.Duplicate_Id)
	testing.expect_value(t, dup, u64(1))
	_, err, dup = restore_with_ids([]u64{4, 9, 4, 9, 9})
	testing.expect_value(t, dup, u64(4))
	_, err, dup = restore_with_ids([]u64{0, 5, 0})
	testing.expect_value(t, err, Error.Duplicate_Id)
	testing.expect_value(t, dup, u64(0))
	_, err, dup = restore_with_ids([]u64{7, 7, 7})
	testing.expect_value(t, dup, u64(7))
	_, err, dup = restore_with_ids([]u64{1 << 60, 5, 1 << 60})
	testing.expect_value(t, dup, u64(1 << 60))

	// the maximum ID alone is exhausted; without a duplicate it is not a duplicate
	_, err, _ = restore_with_ids([]u64{max(u64)})
	testing.expect_value(t, err, Error.Id_Exhausted)
	_, err, _ = restore_with_ids([]u64{1, max(u64)})
	testing.expect_value(t, err, Error.Id_Exhausted)
	_, err, _ = restore_with_ids([]u64{max(u64), 1})
	testing.expect_value(t, err, Error.Id_Exhausted)
}

@(test)
id_space_edges :: proc(t: ^testing.T) {
	// M - 1 is a valid last shape; next becomes M, the exhausted state
	c, err, _ := restore_with_ids([]u64{max(u64) - 1})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, next_shape_id(&c), max(u64))
	before := snap_of(&c)
	_, aerr := add_shape(&c, Freehand{}, {})
	testing.expect_value(t, aerr, Error.Id_Exhausted)
	testing.expect(t, snap_equal(before, snap_of(&c)), "failed add leaves the document untouched")
	canvas_destroy(&c)

	// M - 2: issue M - 1 once, then fail unchanged, also after undo and redo
	c, err, _ = restore_with_ids([]u64{max(u64) - 2})
	testing.expect_value(t, err, Error.None)
	defer canvas_destroy(&c)
	testing.expect_value(t, add(t, &c, Freehand{}), max(u64) - 1)
	testing.expect_value(t, next_shape_id(&c), max(u64))
	after_add := snap_of(&c)
	id, aerr2 := add_shape(&c, Freehand{}, {})
	testing.expect_value(t, id, u64(0))
	testing.expect_value(t, aerr2, Error.Id_Exhausted)
	testing.expect(t, snap_equal(after_add, snap_of(&c)), "unchanged")
	testing.expect(t, undo(&c))
	_, aerr2 = add_shape(&c, Freehand{}, {})
	testing.expect_value(t, aerr2, Error.Id_Exhausted)
	expect_depths(t, &c, 0, 1)
	testing.expect(t, redo(&c))
	expect_ids(t, &c, []u64{max(u64) - 2, max(u64) - 1})

	// restore starts a new lifetime and may reuse IDs absent from the saved list
	d, derr, _ := restore_with_ids([]u64{2})
	testing.expect_value(t, derr, Error.None)
	defer canvas_destroy(&d)
	testing.expect_value(t, add(t, &d, Freehand{}), u64(3))
}

@(test)
init_defaults :: proc(t: ^testing.T) {
	c := new_doc(t, "héllo")
	defer canvas_destroy(&c)
	testing.expect_value(t, c.id, u64(1))
	testing.expect_value(t, c.title, "héllo")
	testing.expect_value(t, c.tool, Draw_Tool.Pen)
	testing.expect_value(t, c.active_color, Rgba{test_u8c(136), test_u8c(192), test_u8c(208), test_u8c(255)})
	testing.expect_value(t, c.stroke_width, f32(2.5))
	testing.expect_value(t, c.camera, Canvas_Camera{0, 0, 1})
	testing.expect_value(t, c.selected_id, Opt(u64){})
	testing.expect_value(t, next_shape_id(&c), u64(1))
	expect_depths(t, &c, 0, 0)
	testing.expect_value(t, len(shapes(&c)), 0)
}

// ---------------------------------------------------------------------------
// Boxes and hit testing

@(test)
bbox_rules :: proc(t: ^testing.T) {
	box, ok := bbox_from_corners({5, 7}, {1, 9})
	testing.expect(t, ok)
	testing.expect_value(t, box, BBox{1, 7, 5, 9})
	_, ok = bbox_from_corners({nan_f32(), 0}, {1, 1})
	testing.expect(t, !ok)
	_, ok = bbox_from_corners({0, 0}, {inf_f32(), 1})
	testing.expect(t, !ok)

	// kinds
	box, ok = bbox(Freehand{})
	testing.expect(t, !ok)
	pts := [3]Pt{{0, 0}, {10, 5}, {4, 12}}
	box, ok = bbox(Freehand{points = pts[:]})
	testing.expect_value(t, box, BBox{0, 0, 10, 12})
	single := [1]Pt{{2, 3}}
	box, ok = bbox(Freehand{points = single[:]})
	testing.expect_value(t, box, BBox{2, 3, 2, 3})
	bad_tail := [2]Pt{{0, 0}, {nan_f32(), 1}}
	_, ok = bbox(Freehand{points = bad_tail[:]})
	testing.expect(t, !ok)
	box, ok = bbox(Ellipse{{8, 2}, {2, 8}})
	testing.expect_value(t, box, BBox{2, 2, 8, 8})
	box, ok = bbox(Line{{5, 5}, {5, 5}})
	testing.expect_value(t, box, BBox{5, 5, 5, 5})
	box, ok = bbox(Arrow{{12, 3}, {6, -1}})
	testing.expect_value(t, box, BBox{6, -1, 12, 3})
	_, ok = bbox(nil)
	testing.expect(t, !ok)

	// text runs from the origin to origin + (w, h), without normalization
	box, ok = bbox(Text{origin = {1, 1}, w = 4, h = -2})
	testing.expect(t, ok)
	testing.expect_value(t, box, BBox{1, 1, 5, -1})
	box, ok = bbox(Text{origin = {3, 3}})
	testing.expect_value(t, box, BBox{3, 3, 3, 3})
	big := f32(math.F32_MAX)
	_, ok = bbox(Text{origin = {big, 0}, w = big})
	testing.expect(t, !ok, "overflowing sum has no usable box")
	_, ok = bbox(Text{origin = {0, -big}, h = -big})
	testing.expect(t, !ok)
	_, ok = bbox(Text{origin = {0, 0}, w = nan_f32()})
	testing.expect(t, !ok)
}

@(test)
bbox_contains_rules :: proc(t: ^testing.T) {
	b := BBox{0, 0, 10, 10}
	for p in ([?]Pt{{0, 0}, {10, 10}, {0, 10}, {10, 0}, {5, 5}}) {
		testing.expect(t, bbox_contains(b, p, 0), "inclusive edges and corners")
	}
	for p in ([?]Pt{{-0.001, 5}, {10.001, 5}, {5, -0.001}, {5, 10.001}}) {
		testing.expect(t, !bbox_contains(b, p, 0), "just outside")
	}
	testing.expect(t, bbox_contains(b, {-1, 5}, 1))
	testing.expect(t, !bbox_contains(b, {-1.5, 5}, 1))
	testing.expect(t, bbox_contains(b, {5, 5}, -0.5), "negative pad keeps interior")
	testing.expect(t, !bbox_contains(b, {0.25, 5}, -0.5), "negative pad shrinks")
	testing.expect(t, bbox_contains(b, {0.5, 5}, -0.5))
	// inverted extents never contain, a negative pad cannot repair them, a positive can
	inv := BBox{1, 1, 5, -1}
	testing.expect(t, !bbox_contains(inv, {3, 0}, 0))
	testing.expect(t, bbox_contains(inv, {3, 0}, 1.5))
	// nonfinite inputs and padded results
	testing.expect(t, !bbox_contains(b, {nan_f32(), 0}, 0))
	testing.expect(t, !bbox_contains(b, {0, 0}, nan_f32()))
	testing.expect(t, !bbox_contains(b, {0, 0}, inf_f32()))
	testing.expect(t, !bbox_contains(BBox{0, 0, math.F32_MAX, 1}, {1, 0}, math.F32_MAX))
	testing.expect(t, !bbox_contains(BBox{nan_f32(), 0, 1, 1}, {0, 0}, 0))
	// signed zero
	neg_zero := transmute(f32)u32(0x80000000)
	testing.expect(t, bbox_contains(BBox{0, 0, 0, 0}, {neg_zero, neg_zero}, 0))
	// subnormals compare exactly
	tiny := transmute(f32)u32(1)
	testing.expect(t, bbox_contains(BBox{0, 0, tiny, tiny}, {tiny, 0}, 0))
	testing.expect(t, !bbox_contains(BBox{0, 0, 0, 0}, {tiny, 0}, 0))
}

@(test)
hit_kinds_and_skips :: proc(t: ^testing.T) {
	c := new_doc(t)
	defer canvas_destroy(&c)
	a := add(t, &c, rect(0, 0, 10, 10))
	e := add(t, &c, Ellipse{{8, 2}, {2, 8}})
	l := add(t, &c, Line{{5, 5}, {5, 5}})
	r := add(t, &c, Arrow{{12, 3}, {6, -1}})
	empty := add(t, &c, Freehand{})
	one := [1]Pt{{2, 2}}
	f1 := add(t, &c, Freehand{points = one[:]})
	expect_hit(t, &c, 10, 5, {true, a})
	expect_hit(t, &c, 2, 2, {true, f1})
	three := [3]Pt{{0, 0}, {10, 5}, {4, 12}}
	f3 := add(t, &c, Freehand{points = three[:]})
	tinv := add(t, &c, Text{origin = {1, 1}, w = 4, h = -2, label = "x"})
	tzero := add(t, &c, Text{origin = {3, 3}, label = "y"})
	_ = empty
	_ = tinv
	expect_hit(t, &c, 10, 5, {true, f3})
	expect_hit(t, &c, 12, 4, {})
	expect_hit(t, &c, 12, 3, {true, r})
	expect_hit(t, &c, 2, 8, {true, f3}) // freehand (0..10 x 0..12) is above the ellipse
	expect_hit(t, &c, 2, 2, {true, f3})
	expect_hit(t, &c, 10, 12, {true, f3})
	expect_hit(t, &c, 3, 0, {true, f3}) // inverted text never hits
	expect_hit(t, &c, 3, 3, {true, tzero})
	expect_hit(t, &c, 5, 5, {true, f3})
	_ = e
	_ = l
	expect_hit(t, &c, 99, 99, {})
	// nonfinite probes never hit
	expect_hit(t, &c, nan_f32(), 5, {})
	expect_hit(t, &c, 5, inf_f32(), {})
}

@(test)
hit_overlap_prefers_later_shape :: proc(t: ^testing.T) {
	// restored order, not the numeric ID, decides: lower ID on top
	items := [3]Shape {
		{id = 30, kind = Freehand{}, stroke_width = 1},
		{id = 10, kind = rect(0, 0, 10, 10), stroke_width = 1},
		{id = 5, kind = Ellipse{{2, 2}, {8, 8}}, stroke_width = 1},
	}
	c: Canvas_Doc
	err, _ := canvas_restore(&c, 1, "", camera_default(), items[:])
	testing.expect_value(t, err, Error.None)
	defer canvas_destroy(&c)
	expect_hit(t, &c, 5, 5, {true, 5})
	expect_hit(t, &c, 1, 1, {true, 10})
	expect_hit(t, &c, 20, 20, {}) // empty stroke at the bottom is skipped
	changed, derr := delete_shape(&c, 5)
	testing.expect(t, changed && derr == .None)
	expect_hit(t, &c, 5, 5, {true, 10})
	testing.expect(t, undo(&c))
	expect_hit(t, &c, 5, 5, {true, 5})
	// ID zero is a present hit, distinct from absence
	zero_items := [1]Shape{{id = 0, kind = rect(0, 0, 1, 1), stroke_width = 1}}
	z: Canvas_Doc
	zerr, _ := canvas_restore(&z, 1, "", camera_default(), zero_items[:])
	testing.expect_value(t, zerr, Error.None)
	defer canvas_destroy(&z)
	expect_hit(t, &z, 0.5, 0.5, {true, 0})
	expect_hit(t, &z, 5, 5, {})
}

@(test)
overflow_text_is_storable_but_never_hit :: proc(t: ^testing.T) {
	c := new_doc(t)
	defer canvas_destroy(&c)
	big := f32(math.F32_MAX)
	id := add(t, &c, Text{origin = {big, 0}, w = big, h = 1, label = "o"})
	testing.expect_value(t, id, u64(1))
	expect_hit(t, &c, big, 0.5, {})
	items := [1]Shape{{id = 4, kind = Text{origin = {big, 0}, w = big}, stroke_width = 1}}
	r: Canvas_Doc
	err, _ := canvas_restore(&r, 1, "", camera_default(), items[:])
	testing.expect_value(t, err, Error.None)
	canvas_destroy(&r)
}

// ---------------------------------------------------------------------------
// History

@(test)
history_semantics :: proc(t: ^testing.T) {
	c := new_doc(t)
	defer canvas_destroy(&c)
	a := add(t, &c, rect(0, 0, 10, 10))
	b := add(t, &c, Ellipse{{0, 0}, {5, 5}})
	d := add(t, &c, Line{{1, 1}, {2, 2}})
	expect_ids(t, &c, []u64{a, b, d})
	expect_depths(t, &c, 3, 0)

	// delete the middle shape, selection cleared on exact match only
	c.selected_id = {true, b}
	changed, err := delete_shape(&c, b)
	testing.expect(t, changed && err == .None)
	expect_ids(t, &c, []u64{a, d})
	testing.expect_value(t, c.selected_id, Opt(u64){})
	expect_depths(t, &c, 4, 0)
	c.selected_id = {true, d}
	changed, err = delete_shape(&c, 99)
	testing.expect(t, !changed && err == .None)
	expect_depths(t, &c, 4, 0)
	testing.expect_value(t, c.selected_id, Opt(u64){true, d})

	// undo restores the original position; selection is never repaired
	testing.expect(t, undo(&c))
	expect_ids(t, &c, []u64{a, b, d})
	testing.expect_value(t, c.selected_id, Opt(u64){true, d})
	expect_depths(t, &c, 3, 1)
	// no-ops keep the pending redo
	changed, err = delete_shape(&c, 99)
	testing.expect(t, !changed)
	expect_depths(t, &c, 3, 1)
	testing.expect(t, redo(&c))
	expect_ids(t, &c, []u64{a, d})

	// clear: nonempty clears selection, empty is a no-op
	changed, err = clear(&c)
	testing.expect(t, changed && err == .None)
	testing.expect_value(t, c.selected_id, Opt(u64){})
	expect_ids(t, &c, []u64{})
	expect_depths(t, &c, 5, 0)
	changed, err = clear(&c)
	testing.expect(t, !changed && err == .None)
	expect_depths(t, &c, 5, 0)

	// unwind everything and replay everything
	for _ in 0 ..< 5 {
		testing.expect(t, undo(&c), "undo available")
	}
	expect_ids(t, &c, []u64{})
	expect_depths(t, &c, 0, 5)
	testing.expect(t, !undo(&c))
	expect_depths(t, &c, 0, 5)
	for _ in 0 ..< 5 {
		testing.expect(t, redo(&c))
	}
	expect_ids(t, &c, []u64{})
	expect_depths(t, &c, 5, 0)
	testing.expect(t, !redo(&c))

	// the same shapes come back after clear is undone
	testing.expect(t, undo(&c))
	expect_ids(t, &c, []u64{a, d})
	k, ok := bbox(shapes(&c)[0].kind)
	testing.expect(t, ok)
	testing.expect_value(t, k, BBox{0, 0, 10, 10})

	// metadata changes survive traversal and create no history
	c.tool = .Arrow
	c.active_color = Rgba{1, 0, 0, 1}
	c.stroke_width = 7
	c.camera = Canvas_Camera{3, 4, 2}
	expect_depths(t, &c, 4, 1)
	testing.expect(t, redo(&c))
	testing.expect_value(t, c.tool, Draw_Tool.Arrow)
	testing.expect_value(t, c.camera, Canvas_Camera{3, 4, 2})
	testing.expect(t, undo(&c))

	// branching after undo discards redo; fresh ID continues from the counter
	nid, aerr := add_shape(&c, rect(0, 0, 1, 1), {true, Rgba{0, 0, 0, 0}})
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, nid, u64(4))
	expect_depths(t, &c, 5, 0)
	last := shapes(&c)[len(shapes(&c)) - 1]
	testing.expect_value(t, last.stroke, Rgba{1, 0, 0, 1})
	testing.expect_value(t, last.stroke_width, f32(7))
	testing.expect_value(t, last.fill, Opt(Rgba){true, Rgba{0, 0, 0, 0}})
	testing.expect(t, !redo(&c))
}

@(test)
undo_never_reuses_ids :: proc(t: ^testing.T) {
	c := new_doc(t)
	defer canvas_destroy(&c)
	a := add(t, &c, rect(0, 0, 1, 1))
	testing.expect(t, undo(&c))
	b := add(t, &c, rect(0, 0, 1, 1))
	testing.expect_value(t, a, u64(1))
	testing.expect_value(t, b, u64(2))
	testing.expect_value(t, next_shape_id(&c), u64(3))
}

@(test)
add_applies_defaults_and_width_floor :: proc(t: ^testing.T) {
	c := new_doc(t)
	defer canvas_destroy(&c)
	add(t, &c, rect(0, 0, 1, 1))
	c.stroke_width = 0.25
	add(t, &c, rect(0, 0, 1, 1))
	c.stroke_width = -3
	add(t, &c, rect(0, 0, 1, 1))
	c.stroke_width = 9.5
	add(t, &c, rect(0, 0, 1, 1), {true, Rgba{0, 0, 0, 0}})
	view := shapes(&c)
	testing.expect_value(t, view[0].stroke_width, f32(2.5))
	testing.expect_value(t, view[1].stroke_width, f32(1))
	testing.expect_value(t, view[2].stroke_width, f32(1))
	testing.expect_value(t, view[3].stroke_width, f32(9.5))
	testing.expect_value(t, view[0].fill, Opt(Rgba){})
	testing.expect_value(t, view[3].fill.present, true) // transparent black is present
	// every tool adds any kind
	for tool in Draw_Tool {
		c.tool = tool
		add(t, &c, Arrow{{0, 0}, {1, 1}})
	}
	testing.expect_value(t, len(shapes(&c)), 10)
}

// ---------------------------------------------------------------------------
// Camera

@(test)
camera_rules :: proc(t: ^testing.T) {
	cam := camera_default()
	testing.expect_value(t, cam, Canvas_Camera{0, 0, 1})
	for want in ([?][2]f32{{0.1, 0.2}, {0.2, 0.2}, {1, 1}, {4, 4}, {5, 4}, {-1, 0.2}, {0, 0.2}}) {
		testing.expect_value(t, set_zoom(&cam, want[0]), Error.None)
		testing.expect_value(t, cam.zoom, want[1])
	}
	cam.zoom = 2
	for bad in ([?]f32{nan_f32(), inf_f32(), -inf_f32()}) {
		testing.expect_value(t, set_zoom(&cam, bad), Error.Invalid_Data)
		testing.expect_value(t, cam.zoom, f32(2))
	}
	testing.expect_value(t, set_zoom(&cam, math.F32_MAX), Error.None)
	testing.expect_value(t, cam.zoom, f32(4))

	cam = Canvas_Camera{10, -4, 2}
	s, ok := world_to_screen(cam, {13, 1})
	testing.expect(t, ok)
	testing.expect_value(t, s, Pt{6, 10})
	w, ok2 := screen_to_world(cam, s)
	testing.expect(t, ok2)
	testing.expect_value(t, w, Pt{13, 1})

	// fractional: tolerance only for the inexact round trip
	cam = Canvas_Camera{0.5, -0.25, 0.2}
	p := Pt{3.3, -7.1}
	s, ok = world_to_screen(cam, p)
	testing.expect_value(t, s, Pt{(p.x - cam.pan_x) * cam.zoom, (p.y - cam.pan_y) * cam.zoom})
	w, ok2 = screen_to_world(cam, s)
	testing.expect(t, ok && ok2)
	testing.expect(t, abs(w.x - p.x) < 1e-5 && abs(w.y - p.y) < 1e-5)
	testing.expect_value(t, w, Pt{s.x / cam.zoom + cam.pan_x, s.y / cam.zoom + cam.pan_y})
}

@(test)
camera_degenerate_zoom_and_nonfinite :: proc(t: ^testing.T) {
	// restored zero zoom: forward is defined, inverse is not
	zero := Canvas_Camera{3, 4, 0}
	s, ok := world_to_screen(zero, {9, 9})
	testing.expect(t, ok)
	testing.expect_value(t, s, Pt{0, 0})
	w, ok2 := screen_to_world(zero, {9, 9})
	testing.expect(t, !ok2)
	testing.expect_value(t, w, Pt{})
	neg_zero := Canvas_Camera{0, 0, transmute(f32)u32(0x80000000)}
	_, ok2 = screen_to_world(neg_zero, {1, 1})
	testing.expect(t, !ok2)

	// negative zoom is preserved and used
	neg := Canvas_Camera{1, 1, -2}
	s, ok = world_to_screen(neg, {2, 3})
	testing.expect_value(t, s, Pt{-2, -4})
	w, ok2 = screen_to_world(neg, s)
	testing.expect_value(t, w, Pt{2, 3})

	// nonfinite inputs, intermediates and results fail with a zero payload
	big := f32(math.F32_MAX)
	tiny := transmute(f32)u32(1)
	cases := [?]Canvas_Camera{{nan_f32(), 0, 1}, {0, inf_f32(), 1}, {0, 0, nan_f32()}, {0, 0, -inf_f32()}}
	for cam in cases {
		o, k := world_to_screen(cam, {1, 1})
		testing.expect(t, !k && o == Pt{})
		o, k = screen_to_world(cam, {1, 1})
		testing.expect(t, !k && o == Pt{})
	}
	o, k := world_to_screen(Canvas_Camera{0, 0, 1}, {nan_f32(), 0})
	testing.expect(t, !k && o == Pt{})
	o, k = world_to_screen(Canvas_Camera{-big, 0, 1}, {big, 0})
	testing.expect(t, !k, "difference overflows")
	o, k = world_to_screen(Canvas_Camera{0, 0, 4}, {big, 0})
	testing.expect(t, !k, "product overflows")
	o, k = screen_to_world(Canvas_Camera{0, 0, tiny}, {1, 0})
	testing.expect(t, !k, "quotient overflows")
	o, k = screen_to_world(Canvas_Camera{big, 0, 1}, {big, 0})
	testing.expect(t, !k, "sum overflows")
	testing.expect_value(t, o, Pt{})
	// signed zero and subnormal probes are finite and fine
	_, k = world_to_screen(Canvas_Camera{0, 0, 1}, {tiny, transmute(f32)u32(0x80000000)})
	testing.expect(t, k)
}

// ---------------------------------------------------------------------------
// Numeric and encoding validation

@(test)
add_rejects_invalid_values :: proc(t: ^testing.T) {
	c := new_doc(t)
	defer canvas_destroy(&c)
	add(t, &c, rect(0, 0, 1, 1))
	undo(&c)
	before := snap_of(&c)
	nan := nan_f32()
	inf := inf_f32()
	bad_pts := [2]Pt{{0, 0}, {0, inf}}
	bad_kinds := [?]Shape_Kind {
		nil,
		Freehand{points = bad_pts[:]},
		Rect{{nan, 0}, {1, 1}},
		Ellipse{{0, 0}, {1, -inf}},
		Line{{0, 0}, {inf, 1}},
		Arrow{{0, nan}, {1, 1}},
		Text{origin = {nan, 0}},
		Text{w = inf},
		Text{h = nan},
	}
	for k in bad_kinds {
		_, err := add_shape(&c, k, {})
		testing.expect_value(t, err, Error.Invalid_Data)
		testing.expect(t, snap_equal(before, snap_of(&c)), "rejected add leaves everything, including redo")
	}
	_, err := add_shape(&c, Text{label = "\xff"}, {})
	testing.expect_value(t, err, Error.Invalid_Utf8)
	_, err = add_shape(&c, Text{label = "\xed\xa0\x80"}, {}) // surrogate
	testing.expect_value(t, err, Error.Invalid_Utf8)
	_, err = add_shape(&c, Text{label = "\xc0\x80"}, {}) // overlong NUL
	testing.expect_value(t, err, Error.Invalid_Utf8)
	_, err = add_shape(&c, rect(0, 0, 1, 1), {true, Rgba{0, nan, 0, 0}})
	testing.expect_value(t, err, Error.Invalid_Data)
	// an absent fill's payload is ignored even when nonfinite
	_, err = add_shape(&c, rect(0, 0, 1, 1), {false, Rgba{nan, 0, 0, 0}})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, shapes(&c)[0].fill, Opt(Rgba){})
	undo(&c)
	testing.expect_value(t, next_shape_id(&c), u64(3))
	c.active_color = Rgba{0, 0, inf, 1}
	_, err = add_shape(&c, rect(0, 0, 1, 1), {})
	testing.expect_value(t, err, Error.Invalid_Data)
	c.active_color = Rgba{0, 0, 0, 1}
	c.stroke_width = nan
	_, err = add_shape(&c, rect(0, 0, 1, 1), {})
	testing.expect_value(t, err, Error.Invalid_Data)
	c.stroke_width = -inf
	_, err = add_shape(&c, rect(0, 0, 1, 1), {})
	testing.expect_value(t, err, Error.Invalid_Data)
	testing.expect_value(t, next_shape_id(&c), u64(3))
}

@(test)
restore_rejects_invalid_values :: proc(t: ^testing.T) {
	nan := nan_f32()
	inf := inf_f32()
	good := Shape {
		id           = 1,
		kind         = rect(0, 0, 1, 1),
		stroke       = {0, 0, 0, 1},
		stroke_width = 1,
	}
	check :: proc(t: ^testing.T, s: Shape, cam: Canvas_Camera, title: string, want: Error, loc := #caller_location) {
		c: Canvas_Doc
		items := [1]Shape{s}
		err, _ := canvas_restore(&c, 1, title, cam, items[:])
		testing.expect_value(t, err, want, loc = loc)
		if want == .None {
			canvas_destroy(&c)
		} else {
			testing.expect(t, is_zero(&c), "zero output on error", loc = loc)
		}
	}
	check(t, good, camera_default(), "ok", .None)
	s := good
	s.kind = nil
	check(t, s, camera_default(), "", .Invalid_Data)
	s = good
	s.kind = Rect{{nan, 0}, {0, 0}}
	check(t, s, camera_default(), "", .Invalid_Data)
	pts := [2]Pt{{0, 0}, {inf, 0}}
	s.kind = Freehand{points = pts[:]}
	check(t, s, camera_default(), "", .Invalid_Data)
	s.kind = Text{w = nan}
	check(t, s, camera_default(), "", .Invalid_Data)
	s.kind = Text{h = inf}
	check(t, s, camera_default(), "", .Invalid_Data)
	s.kind = Text{label = "\xfe"}
	check(t, s, camera_default(), "", .Invalid_Utf8)
	s = good
	s.stroke = {0, nan, 0, 1}
	check(t, s, camera_default(), "", .Invalid_Data)
	s = good
	s.fill = {true, {0, 0, inf, 0}}
	check(t, s, camera_default(), "", .Invalid_Data)
	s = good
	s.fill = {false, {nan, nan, nan, nan}}
	check(t, s, camera_default(), "", .None) // absent payload ignored
	s.stroke_width = nan
	check(t, s, camera_default(), "", .Invalid_Data)
	s = good
	s.stroke_width = -4 // stored widths are preserved verbatim
	check(t, s, camera_default(), "", .None)
	check(t, good, Canvas_Camera{nan, 0, 1}, "", .Invalid_Data)
	check(t, good, Canvas_Camera{0, inf, 1}, "", .Invalid_Data)
	check(t, good, Canvas_Camera{0, 0, nan}, "", .Invalid_Data)
	check(t, good, Canvas_Camera{0, 0, -4}, "ok", .None) // negative zoom is preserved
	check(t, good, camera_default(), "bad\xc3", .Invalid_Utf8)
}

@(test)
restore_preserves_values_verbatim :: proc(t: ^testing.T) {
	pts := [2]Pt{{-1.5, 2}, {3, 4}}
	neg_zero := transmute(f32)u32(0x80000000)
	items := [3]Shape {
		{id = 1 << 60, kind = Freehand{points = pts[:]}, stroke = {0.1, 0.2, 0.3, 0.4}, fill = {true, {0, 0, 0, 0}}, stroke_width = -2},
		{id = (1 << 53) + 1, kind = Text{origin = {1, 2}, w = -3, h = 0, label = "日本a\x00b"}, stroke_width = 0.5},
		{id = 0, kind = Arrow{{neg_zero, 0}, {1, 1}}, fill = {false, {9, 9, 9, 9}}, stroke_width = 1e30},
	}
	cam := Canvas_Camera{-2.5, 7, -0.0}
	c: Canvas_Doc
	err, _ := canvas_restore(&c, max(u64), "タイトル\x00z", cam, items[:])
	testing.expect_value(t, err, Error.None)
	defer canvas_destroy(&c)
	testing.expect_value(t, c.id, max(u64))
	testing.expect_value(t, c.title, "タイトル\x00z")
	testing.expect_value(t, c.camera, cam)
	testing.expect_value(t, c.tool, Draw_Tool.Pen)
	testing.expect_value(t, next_shape_id(&c), (1 << 60) + 1)
	view := shapes(&c)
	testing.expect_value(t, len(view), 3)
	for s, i in view {
		testing.expect_value(t, s.id, items[i].id)
		testing.expect(t, kind_equal(s.kind, items[i].kind), "kind verbatim")
		testing.expect_value(t, s.stroke, items[i].stroke)
		testing.expect_value(t, s.stroke_width, items[i].stroke_width)
	}
	testing.expect_value(t, view[0].fill, Opt(Rgba){true, {0, 0, 0, 0}})
	testing.expect_value(t, view[2].fill, Opt(Rgba){}) // absent fill is zeroed
	label := view[1].kind.(Text).label
	testing.expect_value(t, len(label), 9)
	expect_depths(t, &c, 0, 0)
}

// ---------------------------------------------------------------------------
// Ownership

@(test)
sources_are_deep_copied :: proc(t: ^testing.T) {
	buf := [4]u8{'a', 'b', 'c', 'd'}
	pts := [2]Pt{{1, 2}, {3, 4}}
	c := new_doc(t)
	defer canvas_destroy(&c)
	add(t, &c, Text{origin = {0, 0}, w = 1, h = 1, label = string(buf[:])})
	add(t, &c, Freehand{points = pts[:]})
	mem.set(&buf, 0xAA, len(buf))
	pts = {{-9, -9}, {-9, -9}}
	view := shapes(&c)
	testing.expect_value(t, view[0].kind.(Text).label, "abcd")
	testing.expect(t, raw_data(view[0].kind.(Text).label) != raw_data(buf[:]))
	got := view[1].kind.(Freehand).points
	testing.expect_value(t, len(got), 2)
	testing.expect_value(t, got[0], Pt{1, 2})
	testing.expect_value(t, got[1], Pt{3, 4})

	// restore copies the title, labels and points as well
	title := [3]u8{'x', 'y', 'z'}
	lab := [2]u8{'o', 'k'}
	items := [1]Shape{{id = 1, kind = Text{label = string(lab[:])}, stroke_width = 1}}
	r: Canvas_Doc
	err, _ := canvas_restore(&r, 1, string(title[:]), camera_default(), items[:])
	testing.expect_value(t, err, Error.None)
	defer canvas_destroy(&r)
	mem.set(&title, 0, len(title))
	mem.set(&lab, 0, len(lab))
	testing.expect_value(t, r.title, "xyz")
	testing.expect_value(t, shapes(&r)[0].kind.(Text).label, "ok")
}

@(test)
add_from_live_view_and_aliased_inputs :: proc(t: ^testing.T) {
	pts := [2]Pt{{1, 1}, {2, 2}}
	c := new_doc(t)
	defer canvas_destroy(&c)
	add(t, &c, Freehand{points = pts[:]})
	add(t, &c, Text{label = "alias", w = 1, h = 1})
	// the kind borrows storage owned by this very document, repeatedly, across growth
	for _ in 0 ..< 20 {
		add(t, &c, shapes(&c)[0].kind)
		add(t, &c, shapes(&c)[1].kind)
	}
	view := shapes(&c)
	testing.expect_value(t, len(view), 42)
	seen := make(map[rawptr]bool, 64, context.temp_allocator)
	for s in view {
		p := payload_ptr(s.kind)
		testing.expect(t, p != nil && !(p in seen), "each shape owns separate storage")
		seen[p] = true
		#partial switch k in s.kind {
		case Text:
			testing.expect_value(t, k.label, "alias")
		case Freehand:
			testing.expect_value(t, len(k.points), 2)
			testing.expect_value(t, k.points[1], Pt{2, 2})
		}
	}
	// the same label string in two shapes is two copies
	label := "same"
	a := add(t, &c, Text{label = label})
	b := add(t, &c, Text{label = label})
	_ = a
	_ = b
	n := len(shapes(&c))
	testing.expect(t, raw_data(shapes(&c)[n - 1].kind.(Text).label) != raw_data(shapes(&c)[n - 2].kind.(Text).label))

	// restore with aliased item storage
	items := [2]Shape{{id = 1, kind = Freehand{points = pts[:]}, stroke_width = 1}, {id = 2, kind = Freehand{points = pts[:]}, stroke_width = 1}}
	r: Canvas_Doc
	err, _ := canvas_restore(&r, 1, "", camera_default(), items[:])
	testing.expect_value(t, err, Error.None)
	defer canvas_destroy(&r)
	testing.expect(t, payload_ptr(shapes(&r)[0].kind) != payload_ptr(shapes(&r)[1].kind))
}

@(test)
utf8_and_title_validation :: proc(t: ^testing.T) {
	c: Canvas_Doc
	testing.expect_value(t, canvas_init(&c, 1, "bad\xff"), Error.Invalid_Utf8)
	testing.expect(t, is_zero(&c))
	testing.expect_value(t, canvas_init(&c, 1, "nul\x00in\x00title"), Error.None)
	testing.expect_value(t, len(c.title), 12)
	canvas_destroy(&c)
	testing.expect(t, is_zero(&c), "destroy resets the owner")
	canvas_destroy(&c) // safe on zero
	// all the encoded forms round trip byte for byte
	d := new_doc(t, "")
	defer canvas_destroy(&d)
	for label in ([?]string{"", "ascii", "é", "日本語", "😀", "a\x00b", "\xef\xbf\xbd"}) {
		add(t, &d, Text{label = label})
	}
	view := shapes(&d)
	for label, i in ([?]string{"", "ascii", "é", "日本語", "😀", "a\x00b", "\xef\xbf\xbd"}) {
		testing.expect_value(t, view[i].kind.(Text).label, label)
	}
}

@(test)
replacement_handshake :: proc(t: ^testing.T) {
	old := new_doc(t, "old")
	add(t, &old, rect(0, 0, 1, 1))
	items := [1]Shape{{id = 5, kind = Freehand{}, stroke_width = 1}}
	fresh: Canvas_Doc
	err, _ := canvas_restore(&fresh, 3, "new", camera_default(), items[:])
	testing.expect_value(t, err, Error.None)
	canvas_destroy(&old)
	old = fresh
	fresh = {}
	defer canvas_destroy(&old)
	testing.expect_value(t, old.title, "new")
	testing.expect_value(t, next_shape_id(&old), u64(6))
	testing.expect(t, is_zero(&fresh))
}

// ---------------------------------------------------------------------------
// Allocation failure injection

Fail_Alloc :: struct {
	inner:       runtime.Allocator,
	count:       int,
	fail_at:     int, // fail the n-th allocating call (1-based), 0 = never
	always_fail: bool,
	failed:      bool,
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
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(f: ^Fail_Alloc) -> runtime.Allocator {
	return runtime.Allocator{procedure = fail_proc, data = f}
}

@(test)
fail_every_allocation_in_init :: proc(t: ^testing.T) {
	for n in 1 ..< 8 {
		f := Fail_Alloc{inner = context.allocator, fail_at = n}
		c: Canvas_Doc
		err := canvas_init(&c, 1, "a title", fail_allocator(&f))
		if f.failed {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, is_zero(&c))
		} else {
			testing.expect_value(t, err, Error.None)
			canvas_destroy(&c)
			break
		}
	}
}

@(test)
fail_every_allocation_in_restore :: proc(t: ^testing.T) {
	pts := [3]Pt{{0, 0}, {1, 1}, {2, 2}}
	items := [5]Shape {
		{id = 9, kind = Freehand{points = pts[:]}, stroke_width = 1},
		{id = 3, kind = Text{label = "label"}, stroke_width = 1},
		{id = 4, kind = rect(0, 0, 1, 1), stroke_width = 1},
		{id = 12, kind = Text{label = "more"}, stroke_width = 1},
		{id = 1, kind = Freehand{points = pts[:2]}, stroke_width = 1},
	}
	finished := false
	for n in 1 ..< 64 {
		f := Fail_Alloc{inner = context.allocator, fail_at = n}
		c: Canvas_Doc
		err, _ := canvas_restore(&c, 1, "restored title", camera_default(), items[:], fail_allocator(&f))
		if f.failed {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, is_zero(&c), "zero on failure")
		} else {
			testing.expect_value(t, err, Error.None)
			expect_ids(t, &c, []u64{9, 3, 4, 12, 1})
			testing.expect_value(t, next_shape_id(&c), u64(13))
			canvas_destroy(&c)
			finished = true
			break
		}
	}
	testing.expect(t, finished, "an allocation-free run was reached")
	// the ID check itself allocates; failing it is reported as Out_Of_Memory
	f := Fail_Alloc{inner = context.allocator, always_fail = true}
	c: Canvas_Doc
	err, _ := canvas_restore(&c, 1, "", camera_default(), items[:], fail_allocator(&f))
	testing.expect_value(t, err, Error.Out_Of_Memory)
	testing.expect(t, is_zero(&c))
}

// Run op with the n-th allocation failing for n = 1, 2, ... until it succeeds;
// every failed attempt must leave the document bit-identical.
fail_each :: proc(
	t: ^testing.T,
	setup: proc(t: ^testing.T, c: ^Canvas_Doc),
	op: proc(c: ^Canvas_Doc) -> Error,
	loc := #caller_location,
) {
	finished := false
	for n in 1 ..< 64 {
		f := Fail_Alloc{inner = context.allocator}
		c: Canvas_Doc
		testing.expect_value(t, canvas_init(&c, 1, "title", fail_allocator(&f)), Error.None, loc = loc)
		setup(t, &c)
		f.count = 0
		f.fail_at = n
		before := snap_of(&c)
		err := op(&c)
		if f.failed {
			testing.expect_value(t, err, Error.Out_Of_Memory, loc = loc)
			testing.expect(t, snap_equal(before, snap_of(&c)), "failed edit changed the document", loc = loc)
		} else {
			testing.expect_value(t, err, Error.None, loc = loc)
			canvas_destroy(&c)
			finished = true
			break
		}
		canvas_destroy(&c)
	}
	testing.expect(t, finished, "reached a run without injected failure", loc = loc)
}

fill_to_capacity :: proc(t: ^testing.T, c: ^Canvas_Doc) {
	// four adds fill both the list and the history buffers (capacity 4)
	for i in 0 ..< 4 {
		pts := make([]Pt, 2)
		defer delete(pts)
		pts[1] = {f32(i), 1}
		add(t, c, Freehand{points = pts[:]})
	}
}

@(test)
fail_every_allocation_in_add :: proc(t: ^testing.T) {
	// growth of both buffers plus the payload clone
	fail_each(t, fill_to_capacity, proc(c: ^Canvas_Doc) -> Error {
		_, err := add_shape(c, Text{label = "growth"}, {})
		return err
	})
	// no growth needed, pruning a redo suffix with owned payloads
	fail_each(
		t,
		proc(t: ^testing.T, c: ^Canvas_Doc) {
			fill_to_capacity(t, c)
			undo(c)
			undo(c)
		},
		proc(c: ^Canvas_Doc) -> Error {
			_, err := add_shape(c, Text{label = "branch"}, {})
			return err
		},
	)
}

@(test)
fail_every_allocation_in_delete_and_clear :: proc(t: ^testing.T) {
	fail_each(t, fill_to_capacity, proc(c: ^Canvas_Doc) -> Error {
		_, err := delete_shape(c, 2)
		return err
	})
	fail_each(t, fill_to_capacity, proc(c: ^Canvas_Doc) -> Error {
		_, err := clear(c)
		return err
	})
	fail_each(
		t,
		proc(t: ^testing.T, c: ^Canvas_Doc) {
			fill_to_capacity(t, c)
			clear(c)
			undo(c)
			delete_shape(c, 1)
			undo(c)
		},
		proc(c: ^Canvas_Doc) -> Error {
			_, err := clear(c)
			return err
		},
	)
}

@(test)
undo_redo_do_not_allocate :: proc(t: ^testing.T) {
	f := Fail_Alloc{inner = context.allocator}
	c: Canvas_Doc
	testing.expect_value(t, canvas_init(&c, 1, "t", fail_allocator(&f)), Error.None)
	defer canvas_destroy(&c)
	for i in 0 ..< 6 {
		pts := [1]Pt{{f32(i), 0}}
		add(t, &c, Freehand{points = pts[:]})
	}
	delete_shape(&c, 3)
	clear(&c)
	f.always_fail = true // from here on any allocation fails
	f.count = 0
	for undo(&c) {}
	expect_depths(t, &c, 0, 8)
	expect_ids(t, &c, []u64{})
	for redo(&c) {}
	expect_depths(t, &c, 8, 0)
	for undo(&c) {}
	// interleave deeply, including the clear and the delete
	testing.expect(t, redo(&c) && redo(&c) && redo(&c) && redo(&c))
	testing.expect(t, undo(&c) && undo(&c) && redo(&c))
	testing.expect_value(t, f.count, 0)
	f.always_fail = false
}

// ---------------------------------------------------------------------------
// Randomized differential run against a snapshot-stack reference (the Rust shape)

Ref_Shape :: struct {
	id:  u64,
	key: int,
}

Ref_Doc :: struct {
	shapes: [dynamic]Ref_Shape,
	undo:   [dynamic][]Ref_Shape,
	redo:   [dynamic][]Ref_Shape,
	next:   u64,
	sel:    Opt(u64),
}

ref_snapshot :: proc(r: ^Ref_Doc) -> []Ref_Shape {
	out := make([]Ref_Shape, len(r.shapes))
	copy(out, r.shapes[:])
	return out
}

ref_destroy :: proc(r: ^Ref_Doc) {
	for s in r.undo {
		delete(s)
	}
	for s in r.redo {
		delete(s)
	}
	delete(r.undo)
	delete(r.redo)
	delete(r.shapes)
}

// Kinds by key: boxes (k, k)-(k + 6, k + 6), a freehand and a text with payloads.
kind_for_key :: proc(key: int) -> Shape_Kind {
	@(static) pts: [3]Pt = {{0, 0}, {8, 4}, {3, 9}}
	switch key % 4 {
	case 0:
		return rect(f32(key % 8), f32(key % 8), f32(key % 8 + 6), f32(key % 8 + 6))
	case 1:
		return Freehand{points = pts[:]}
	case 2:
		return Text{origin = {f32(key % 8), 1}, w = 5, h = 3, label = "random"}
	}
	return Line{{f32(key % 8 + 6), 0}, {0, f32(key % 8)}}
}

@(test)
differential_against_snapshot_reference :: proc(t: ^testing.T) {
	c := new_doc(t)
	defer canvas_destroy(&c)
	ref := Ref_Doc {
		next = 1,
	}
	defer ref_destroy(&ref)
	state := u64(0x9E3779B97F4A7C15)
	rnd :: proc(s: ^u64) -> u64 {
		s^ ~= s^ << 13
		s^ ~= s^ >> 7
		s^ ~= s^ << 17
		return s^
	}
	for step in 0 ..< 4000 {
		r := rnd(&state)
		switch r % 11 {
		case 0, 1, 2, 3:
			key := int((r >> 8) % 64)
			id, err := add_shape(&c, kind_for_key(key), {})
			testing.expect_value(t, err, Error.None)
			append(&ref.undo, ref_snapshot(&ref))
			for s in ref.redo {
				delete(s)
			}
			clear_dynamic_array(&ref.redo)
			testing.expect_value(t, id, ref.next)
			append(&ref.shapes, Ref_Shape{ref.next, key})
			ref.next += 1
		case 4, 5:
			target := u64((r >> 8) % u64(ref.next + 1))
			changed, err := delete_shape(&c, target)
			testing.expect_value(t, err, Error.None)
			exists := false
			for s in ref.shapes {
				exists = exists || s.id == target
			}
			testing.expect_value(t, changed, exists)
			if exists {
				append(&ref.undo, ref_snapshot(&ref))
				for s in ref.redo {
					delete(s)
				}
				clear_dynamic_array(&ref.redo)
				kept := make([dynamic]Ref_Shape, context.temp_allocator)
				for s in ref.shapes {
					if s.id != target {
						append(&kept, s)
					}
				}
				clear_dynamic_array(&ref.shapes)
				append(&ref.shapes, ..kept[:])
				if ref.sel.present && ref.sel.value == target {
					ref.sel = {}
				}
			}
		case 6:
			changed, err := clear(&c)
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, changed, len(ref.shapes) > 0)
			if len(ref.shapes) > 0 {
				append(&ref.undo, ref_snapshot(&ref))
				for s in ref.redo {
					delete(s)
				}
				clear_dynamic_array(&ref.redo)
				clear_dynamic_array(&ref.shapes)
				ref.sel = {}
			}
		case 7, 8:
			did := undo(&c)
			testing.expect_value(t, did, len(ref.undo) > 0)
			if len(ref.undo) > 0 {
				prev := pop(&ref.undo)
				append(&ref.redo, ref_snapshot(&ref))
				clear_dynamic_array(&ref.shapes)
				append(&ref.shapes, ..prev)
				delete(prev)
			}
		case 9:
			did := redo(&c)
			testing.expect_value(t, did, len(ref.redo) > 0)
			if len(ref.redo) > 0 {
				next := pop(&ref.redo)
				append(&ref.undo, ref_snapshot(&ref))
				clear_dynamic_array(&ref.shapes)
				append(&ref.shapes, ..next)
				delete(next)
			}
		case 10:
			id := u64((r >> 8) % u64(ref.next + 1))
			c.selected_id = {true, id}
			ref.sel = {true, id}
		}
		// compare everything observable
		view := shapes(&c)
		if len(view) != len(ref.shapes) {
			testing.fail_now(t, "list length diverged")
		}
		for s, i in view {
			if s.id != ref.shapes[i].id || !kind_equal(s.kind, kind_for_key(ref.shapes[i].key)) {
				testing.fail_now(t, "shape diverged")
			}
		}
		u, rd := history_depths(&c)
		if u != len(ref.undo) || rd != len(ref.redo) || next_shape_id(&c) != ref.next || c.selected_id != ref.sel {
			testing.fail_now(t, "counters diverged")
		}
		if step % 16 == 0 {
			px := f32(int((r >> 20) % 16) - 2)
			py := f32(int((r >> 30) % 16) - 2)
			want: Opt(u64)
			for i := len(ref.shapes) - 1; i >= 0; i -= 1 {
				box, ok := bbox(kind_for_key(ref.shapes[i].key))
				if ok && bbox_contains(box, {px, py}, 0) {
					want = {true, ref.shapes[i].id}
					break
				}
			}
			testing.expect_value(t, hit_test(&c, {px, py}), want)
		}
	}
}
