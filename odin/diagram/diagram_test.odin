// diagram_test.odin: fixtures transcribed from the inline Rust tests of camera.rs, spatial.rs,
// port.rs, routing.rs, hit_test.rs, eval.rs, formula.rs and model.rs, plus f64 numerical checks.
// Randomized oracle comparisons are in oracle_test.odin and allocator checks in alloc_test.odin.
#+test
package diagram

import "core:fmt"
import "core:math"
import "core:testing"

qnan :: proc() -> f64 {
	return transmute(f64)(u64(0x7FF8000000000000))
}

near :: proc(a, b: f64, abs_tol := 1e-9, rel_tol := 1e-12) -> bool {
	return abs(a - b) <= abs_tol + rel_tol * max(abs(a), abs(b))
}

mk_el :: proc(id, shape, z: string, x, y, w, h, rot: f64) -> Element {
	return Element{id = id, shape = shape, z = z, x = x, y = y, w = w, h = h, rot = rot}
}

free_conn :: proc(routing: Routing_Kind) -> Connector {
	return Connector{id = "c", from = Free_Endpoint{{0, 0}}, to = Free_Endpoint{{100, 0}}, routing = routing, z = "a"}
}

// ---------------------------------------------------------------------------------------
// camera.rs
// ---------------------------------------------------------------------------------------

@(test)
camera_zoom_anchor :: proc(t: ^testing.T) {
	c := camera_make(-123, 234, 10000)
	p := Fp_Pt{-87, 134}
	for z in ([3]u32{500, 10000, 160000}) {
		testing.expect_value(t, camera_screen_to_world(c, p), camera_screen_to_world(camera_zoom_at(c, p, z), p))
	}
}

@(test)
camera_defaults_and_clamp :: proc(t: ^testing.T) {
	d := camera_default()
	testing.expect_value(t, d, Diagram_Camera{0, 0, 10000})
	testing.expect_value(t, camera_make(1, 2, 0).zoom, u32(MIN_ZOOM))
	testing.expect_value(t, camera_make(1, 2, 999999).zoom, u32(MAX_ZOOM))
	// Truncation toward zero: (v - pan) * zoom / 10000.
	c := camera_make(0, 0, 5000)
	testing.expect_value(t, camera_world_to_screen(c, Fp_Pt{-3, 3}), Fp_Pt{-1, 1})
	testing.expect_value(t, camera_screen_to_world(c, Fp_Pt{-3, 3}), Fp_Pt{-6, 6})
}

@(test)
camera_fit_min_zoom_and_margin :: proc(t: ^testing.T) {
	// Huge bounds cannot fit: the zoom stays at the minimum.
	f := camera_fit_to_bounds(Fp_Rect{0, 0, 10_000_000, 10_000_000}, 800, 600, 10)
	testing.expect_value(t, f.zoom, u32(MIN_ZOOM))
	// Margin larger than the viewport gives zero usable extent: still clamped to the minimum.
	g := camera_fit_to_bounds(Fp_Rect{0, 0, 100, 100}, 10, 10, 50)
	testing.expect_value(t, g.zoom, u32(MIN_ZOOM))
	// Degenerate bounds use extent 1.
	h := camera_fit_to_bounds(Fp_Rect{5, 5, 5, 5}, 100, 100, 0)
	testing.expect_value(t, h.zoom, u32(MAX_ZOOM))
}

@(test)
camera_f64_transforms :: proc(t: ^testing.T) {
	c := camera_from_f64(12.34, -5.67, 2.5)
	testing.expect_value(t, c, Diagram_Camera{1234, -567, 25000})
	sx, sy := camera_world_to_screen_f64(c, 22.34, 4.33)
	testing.expect(t, near(sx, 25.0) && near(sy, 25.0), "world to screen")
	wx, wy := camera_screen_to_world_f64(c, sx, sy)
	testing.expect(t, near(wx, 22.34) && near(wy, 4.33), "round trip")
	x, y, r, b := camera_visible_world_rect(c, 100, 50)
	testing.expect(t, near(x, 12.34) && near(y, -5.67) && near(r, 12.34 + 40) && near(b, -5.67 + 20), "visible rect")
	// NaN converts to zero like Rust `as`.
	testing.expect_value(t, camera_from_f64(qnan(), 0, 1).pan_x, i64(0))
}

// ---------------------------------------------------------------------------------------
// port.rs
// ---------------------------------------------------------------------------------------

@(test)
port_flip_involution_and_span :: proc(t: ^testing.T) {
	p := flip_local(7, 9, true, true, -5, 12)
	testing.expect_value(t, p, Fp_Pt{11 - 0, -4}) // 2*3 - (-5), 2*4 - 12
	testing.expect_value(t, flip_local(7, 9, true, true, p.x, p.y), Fp_Pt{-5, 12})
	testing.expect_value(t, lerp_span(10, -10, -10, 10, 5000), Fp_Pt{0, 0})
	testing.expect_value(t, lerp_span(10, -10, -10, 10, 0), Fp_Pt{10, -10})
	testing.expect_value(t, lerp_span(10, -10, -10, 10, 10000), Fp_Pt{-10, 10})
	testing.expect_value(t, transform_port(0, 0, 10, 10, 5_400_000, false, false, 10, 5), Fp_Pt{5, 10})
	testing.expect_value(t, transform_dir(0, 5_400_000, false, false), i64(5_400_000))
	// Euclidean remainder, X reflection about half a turn then Y negation.
	testing.expect_value(t, transform_dir(0, -1, false, false), i64(FULL_CIRCLE - 1))
	testing.expect_value(t, transform_dir(1_000, 0, true, true), i64(FULL_CIRCLE - (10_800_000 - 1_000)))
}

@(test)
port_trig_tables_match_f64 :: proc(t: ^testing.T) {
	for k in 0 ..< 91 {
		want := math.round(1e6 * math.sin(f64(k) * math.PI / 180.0))
		testing.expect(t, abs(f64(SIN_QUARTER[k]) - want) <= 1.0, "sine table entry")
	}
	for k in 0 ..< 65 {
		want := math.atan(f64(k) / 64.0) * 180.0 / math.PI * 60000.0
		testing.expect(t, abs(f64(ATAN_TABLE[k]) - want) <= 1.5, "atan table entry")
	}
	for a := i64(-30_000_000); a <= 30_000_000; a += 7_919 {
		s := f64(sin_fixed(a)) / 1e6
		c := f64(cos_fixed(a)) / 1e6
		rad := f64(a) / 60000.0 * math.PI / 180.0
		testing.expectf(t, abs(s - math.sin(rad)) < 5e-5, "sin %v", a)
		testing.expectf(t, abs(c - math.cos(rad)) < 5e-5, "cos %v", a)
	}
	testing.expect_value(t, sin_fixed(0), i64(0))
	testing.expect_value(t, sin_fixed(5_400_000), i64(1_000_000))
	testing.expect_value(t, cos_fixed(0), i64(1_000_000))
	testing.expect_value(t, sin_fixed(10_800_000), i64(0))
	testing.expect_value(t, sin_fixed(16_200_000), i64(-1_000_000))
}

@(test)
port_inverse_transform_roundtrips :: proc(t: ^testing.T) {
	// Continuous inverse of the f64 world transform recovers local coordinates.
	el := Element{x = 10, y = 20, w = 100, h = 60, rot = 33.5, flip_x = true, flip_y = false}
	for lx := 0.0; lx <= 100.0; lx += 12.5 {
		for ly := 0.0; ly <= 60.0; ly += 7.5 {
			wx, wy := element_world(&el, lx, ly)
			x, y := inverse_transform_f64(el.x, el.y, el.w, el.h, el.rot, el.flip_x, el.flip_y, wx, wy)
			testing.expect(t, near(x, lx, 1e-9) && near(y, ly, 1e-9), "inverse")
		}
	}
}

// ---------------------------------------------------------------------------------------
// formula.rs (typed guide operations)
// ---------------------------------------------------------------------------------------

@(test)
formula_contract :: proc(t: ^testing.T) {
	testing.expect_value(t, eval_op(.Cat2, 7, 0, 0), i64(7))
	testing.expect_value(t, eval_op(.Sat2, 7, 0, 0), i64(0))
	testing.expect_value(t, eval_op(.Cat2, 1, min(i64), 0), i64(-1))
	testing.expect_value(t, eval_op(.Sat2, 1, 0, min(i64)), i64(-1))
	testing.expect_value(t, eval_op(.Sqrt, -5, 0, 0), i64(0))
	testing.expect_value(t, eval_op(.Mul_Div, 5, 7, 0), i64(0))
	testing.expect_value(t, eval_op(.Pin, 9, 5, 1), i64(9))
}

@(test)
formula_operators :: proc(t: ^testing.T) {
	Case :: struct {
		op:         Guide_Op,
		x, y, z, e: i64,
	}
	cases := [?]Case {
		{.Mul_Div, 6, 7, 3, 14},
		{.Add_Sub, 6, 7, 3, 10},
		{.Add_Div, 6, 7, 3, 4},
		{.If_Else, -1, 7, 3, 3},
		{.Abs, -6, 0, 0, 6},
		{.At2, 1, 0, 0, 0},
		{.Cat2, 10, 3, 4, 6},
		{.Cos, 10, 0, 0, 10},
		{.Max, 2, 3, 0, 3},
		{.Min, 2, 3, 0, 2},
		{.Mod, 3, 4, 0, 5},
		{.Pin, 1, 5, 3, 3},
		{.Sat2, 10, 3, 4, 8},
		{.Sin, 10, 5_400_000, 0, 10},
		{.Sqrt, 15, 0, 0, 3},
		{.Tan, 10, 0, 0, 0},
		{.Val, -7, 0, 0, -7},
	}
	for c in cases {
		testing.expect_value(t, eval_op(c.op, c.x, c.y, c.z), c.e)
	}
	// Integer square root is exact over the whole u128 range.
	for n in ([?]u128{0, 1, 2, 3, 4, 15, 16, 17, 1 << 64, (1 << 64) - 1, max(u128), 1 << 127}) {
		r := isqrt_u128(n)
		testing.expect(t, r * r <= n, "isqrt lower")
		if r < (1 << 64) - 1 {testing.expect(t, (r + 1) * (r + 1) > n, "isqrt upper")}
	}
	// atan2 octants against f64.
	for x := i64(-50); x <= 50; x += 7 {
		for y := i64(-50); y <= 50; y += 9 {
			if x == 0 && y == 0 {continue}
			got := f64(atan2_fixed(x, y))
			want := math.atan2(f64(y), f64(x)) * 180.0 / math.PI * 60000.0
			testing.expect(t, abs(got - want) < 2500.0, "atan2")
		}
	}
}

@(test)
formula_guides_env :: proc(t: ^testing.T) {
	// a = val(wd2); b = a + 3 - 1 with w = 10, h = 20 fixed units.
	guides := []Guide_Def {
		{name = "a", op = .Val, args = []Coord{coord_var("wd2")}},
		{name = "b", op = .Add_Sub, args = []Coord{coord_var("a"), coord_lit(3), coord_lit(1)}},
	}
	def := Shape_Def{id = "g", gd_lst = guides}
	el := Element{w = 0.1, h = 0.2}
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	testing.expect_value(t, env_build(&es, &def, &el), Status.Ok)
	testing.expect_value(t, coord_value(coord_var("b"), es.vars[:], 10, 20), i64(7))
	// A guide named like a builtin shadows it; an unknown name is zero.
	testing.expect_value(t, coord_value(coord_var("nope"), es.vars[:], 10, 20), i64(0))
	testing.expect_value(t, coord_value(coord_var("7cd8"), es.vars[:], 10, 20), i64(18_900_000))
	testing.expect_value(t, coord_value(coord_var("ssd32"), es.vars[:], 640, 320), i64(10))
}

// ---------------------------------------------------------------------------------------
// model.rs
// ---------------------------------------------------------------------------------------

@(test)
model_style_inheritance_and_cycle :: proc(t: ^testing.T) {
	styles := []Style_Class {
		{id = "parent", extends = "child", style = Visual_Style{stroke_width = 3.0}},
		{id = "child", extends = "parent", style = Visual_Style{}},
	}
	doc := Diagram_Doc{styles = styles}
	// Child has no width, parent supplies it despite the cycle.
	testing.expect_value(t, resolved_stroke_width(&doc, nil, "child", nil), 3.0)
	// Inline overrides everything; missing class falls back to defaults then one.
	testing.expect_value(t, resolved_stroke_width(&doc, nil, "child", Visual_Style{stroke_width = 5.0}), 5.0)
	testing.expect_value(t, resolved_stroke_width(&doc, nil, "missing", nil), 1.0)
	testing.expect_value(t, resolved_stroke_width(&doc, Visual_Style{stroke_width = 2.0}, nil, nil), 2.0)
	// Explicit zero is a present value, distinct from absence.
	testing.expect_value(t, resolved_stroke_width(&doc, nil, nil, Visual_Style{stroke_width = 0.0}), 0.0)
	testing.expect_value(t, doc_default_scene_id(&doc), "main")
	doc.scenes = []Scene{{id = "s1"}, {id = "s2"}}
	testing.expect_value(t, doc_default_scene_id(&doc), "s1")
}

@(test)
model_quantize :: proc(t: ^testing.T) {
	v, ok := quantize_pos(0.12345)
	testing.expect(t, ok && v == 1235, "rounds half away")
	_, ok = quantize_pos(qnan())
	testing.expect(t, !ok, "nan")
	_, ok = quantize_pos(-0.1)
	testing.expect(t, !ok, "negative")
	_, ok = quantize_pos(1.1)
	testing.expect(t, !ok, "above one")
}

// ---------------------------------------------------------------------------------------
// spatial.rs
// ---------------------------------------------------------------------------------------

@(test)
spatial_boundaries_updates_invalid :: proc(t: ^testing.T) {
	idx: Spatial_Index
	index_init(&idx, context.allocator)
	defer index_destroy(&idx)
	qs: Query_Scratch
	scratch_init(&qs, context.allocator)
	defer scratch_destroy(&qs)
	out: [8]string

	_, st := index_upsert(&idx, "a", "1", rect_from_xywh(-256, 0, 512, 0))
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, scratch_ensure(&qs, &idx), Status.Ok)
	n, _ := index_query_point(&idx, -256, 0, 0, &qs, out[:])
	testing.expect(t, n == 1 && out[0] == "a", "left edge")
	n, _ = index_query_point(&idx, 256, 0, 0, &qs, out[:])
	testing.expect(t, n == 1 && out[0] == "a", "right edge cell")

	// Regression: removing the last old occupant must not delete a bucket
	// staged for the replacement.
	_, st = index_upsert(&idx, "a", "1", rect_from_xywh(1, 0, 2, 2))
	testing.expect_value(t, st, Status.Ok)
	n, _ = index_query_point(&idx, 2, 1, 0, &qs, out[:])
	testing.expect(t, n == 1 && out[0] == "a")
	index_upsert(&idx, "a", "1", rect_from_xywh(1000, 0, 2, 2))
	n, _ = index_query_point(&idx, 0, 0, 0, &qs, out[:])
	testing.expect_value(t, n, 0)
	// Invalid rectangles never replace or remove anything.
	stored, _ := index_upsert(&idx, "bad", "0", World_Rect{qnan(), 0, 1, 1})
	testing.expect(t, !stored, "nan rect ignored")
	stored, _ = index_upsert(&idx, "bad-width", "0", rect_from_xywh(0, 0, qnan(), 1))
	testing.expect(t, !stored, "nan width ignored")
	stored, _ = index_upsert(&idx, "a", "9", World_Rect{2, 2, 1, 1})
	testing.expect(t, !stored, "reversed rect ignored")
	e, found := index_get(&idx, "a")
	testing.expect(t, found && e.z == "1" && e.rect.min_x == 1000, "old entry survives an invalid upsert")
	n, st = index_query_point(&idx, math.INF_F64, 0, 0, &qs, out[:])
	testing.expect(t, n == 0 && st == .Ok, "infinite point")
	n, _ = index_query_point(&idx, 1000, 0, -1, &qs, out[:])
	testing.expect_value(t, n, 0)
	testing.expect_value(t, index_len(&idx), 1)
	testing.expect(t, index_remove(&idx, "a"), "remove present")
	testing.expect(t, !index_remove(&idx, "a"), "remove absent")
	testing.expect(t, index_is_empty(&idx), "empty")
	n, _ = index_query_point(&idx, 1000, 0, 0, &qs, out[:])
	testing.expect_value(t, n, 0)
	_, has_bounds := index_content_bounds(&idx)
	testing.expect(t, !has_bounds, "no bounds when empty")
}

@(test)
spatial_empty_ids_and_ordering :: proc(t: ^testing.T) {
	idx: Spatial_Index
	index_init(&idx, context.allocator)
	defer index_destroy(&idx)
	qs: Query_Scratch
	scratch_init(&qs, context.allocator)
	defer scratch_destroy(&qs)
	r := rect_from_xywh(0, 0, 10, 10)
	// Empty IDs and z are preserved; order is bytewise (z, id), never numeric.
	index_upsert(&idx, "", "", r)
	index_upsert(&idx, "b", "10", r)
	index_upsert(&idx, "a", "9", r)
	index_upsert(&idx, "c", "10", r)
	index_upsert(&idx, "é", "10", r)
	scratch_ensure(&qs, &idx)
	out: [8]string
	n, st := index_query_rect(&idx, r, &qs, out[:])
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, n, 5)
	want := [5]string{"", "b", "c", "é", "a"}
	for i in 0 ..< 5 {
		testing.expect_value(t, out[i], want[i])
	}
	// A short buffer reports the required size and copies nothing.
	short: [2]string
	n, st = index_query_rect(&idx, r, &qs, short[:])
	testing.expect(t, n == 5 && st == .Insufficient_Space && short[0] == "", "insufficient space")
	// Scratch built for a smaller index is detected, not overrun.
	small: Query_Scratch
	scratch_init(&small, context.allocator)
	defer scratch_destroy(&small)
	_, st = index_query_rect(&idx, r, &small, out[:])
	testing.expect_value(t, st, Status.Scratch_Too_Small)
	// Bounds are the componentwise union.
	index_upsert(&idx, "far", "0", rect_from_xywh(-500, 40, 1, 1))
	b, ok := index_content_bounds(&idx)
	testing.expect(t, ok && b.min_x == -500 && b.max_x == 10 && b.min_y == 0 && b.max_y == 41, "union bounds")
}

@(test)
spatial_ordinary_and_oversized_cells :: proc(t: ^testing.T) {
	// 64 x 64 = 4096 cells is ordinary; 4097 x 1 is oversized; both stay queryable.
	idx: Spatial_Index
	index_init(&idx, context.allocator)
	defer index_destroy(&idx)
	qs: Query_Scratch
	scratch_init(&qs, context.allocator)
	defer scratch_destroy(&qs)
	_, ok := cells_for(rect_from_xywh(0, 0, 64 * 256 - 1, 64 * 256 - 1))
	testing.expect(t, ok, "4096 cells")
	_, ok = cells_for(rect_from_xywh(0, 0, 64 * 256, 64 * 256 - 1))
	testing.expect(t, !ok, "65 x 64 cells")
	_, ok = cells_for(rect_from_xywh(0, 0, 4097 * 256 - 1, 0))
	testing.expect(t, !ok, "4097 x 1 cells")
	_, ok = cells_for(rect_from_xywh(0, 0, 4096 * 256 - 1, 0))
	testing.expect(t, ok, "4096 x 1 cells")
	// Negative coordinates floor: -0.5 is cell -1, and the high edge belongs to its own cell.
	rg, _ := cells_for(rect_from_xywh(-0.5, -256, 0.5, 256))
	testing.expect_value(t, rg, Cell_Range{-1, -1, 0, 0})
	// i32 overflow of a cell index is oversized rather than wrapped.
	_, ok = cells_for(rect_from_xywh(0, 0, 3e12, 1))
	testing.expect(t, !ok, "i32 range")

	index_upsert(&idx, "big", "0", rect_from_xywh(0, 0, 64 * 256 - 1, 64 * 256 - 1))
	index_upsert(&idx, "wide", "1", rect_from_xywh(-100000, 5, 4097 * 256, 1))
	index_upsert(&idx, "tiny", "2", rect_from_xywh(300, 300, 1, 1))
	scratch_ensure(&qs, &idx)
	out: [8]string
	n, _ := index_query_point(&idx, 300.5, 300.5, 0, &qs, out[:])
	testing.expect(t, n == 2 && out[0] == "big" && out[1] == "tiny", "ordinary query includes oversized-free entries")
	n, _ = index_query_point(&idx, 20000, 5.5, 0, &qs, out[:])
	testing.expect(t, n == 1 && out[0] == "wide", "oversized entry reachable from a distant cell")
	n, _ = index_query_rect(&idx, rect_from_xywh(-1e20, -1e20, 2e20, 2e20), &qs, out[:])
	testing.expect_value(t, n, 3)
}

lcg_next :: proc(seed: ^u64) -> f64 {
	seed^ = seed^ * 6364136223846793005 + 1
	return f64((seed^ >> 32) % 4000) - 2000.0
}

@(test)
spatial_matches_brute_force_seed7 :: proc(t: ^testing.T) {
	idx: Spatial_Index
	index_init(&idx, context.allocator)
	defer index_destroy(&idx)
	rows := make([dynamic]Model_Row)
	defer {
		for r in rows {delete(r.id)}
		for r in rows {delete(r.z)}
		delete(rows)
	}
	seed: u64 = 7
	for i in 0 ..< 300 {
		x := lcg_next(&seed)
		y := lcg_next(&seed)
		w := 0.0 if i % 9 == 0 else abs(lcg_next(&seed))
		h := 0.0 if i % 11 == 0 else abs(lcg_next(&seed))
		id := fmt.aprintf("id%03d", i)
		z := fmt.aprintf("%d", i % 7)
		r := rect_from_xywh(x, y, w, h)
		index_upsert(&idx, id, z, r)
		append(&rows, Model_Row{id, z, r})
	}
	huge := rect_from_xywh(-1e20, -1e20, 2e20, 2e20)
	index_upsert(&idx, "huge", "0", huge)
	append(&rows, Model_Row{fmt.aprintf("huge"), fmt.aprintf("0"), huge})
	qs: Query_Scratch
	scratch_init(&qs, context.allocator)
	defer scratch_destroy(&qs)
	testing.expect_value(t, scratch_ensure(&qs, &idx), Status.Ok)
	out := make([]string, 400)
	defer delete(out)
	for _ in 0 ..< 100 {
		qx := lcg_next(&seed)
		qy := lcg_next(&seed)
		qw := abs(lcg_next(&seed))
		qh := abs(lcg_next(&seed))
		q := rect_from_xywh(qx, qy, qw, qh)
		want := brute_force_ids(rows[:], q)
		defer delete(want)
		n, st := index_query_rect(&idx, q, &qs, out)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, n, len(want))
		if n == len(want) {
			for i in 0 ..< n {
				testing.expect_value(t, out[i], want[i])
			}
		}
	}
	n, _ := index_query_rect(&idx, rect_from_xywh(-1e21, -1e21, 2e21, 2e21), &qs, out)
	testing.expect_value(t, n, 301)
}

// ---------------------------------------------------------------------------------------
// routing.rs
// ---------------------------------------------------------------------------------------

route_points :: proc(doc: ^Diagram_Doc, cat: ^Shape_Catalog, c: ^Connector, obs: []World_Rect, es: ^Eval_Scratch, buf: [][2]f64) -> ([][2]f64, Routed_Connector) {
	r, st := route_connector(doc, cat, c, obs, es, buf)
	assert(st == .Ok)
	return buf[:r.count], r
}

@(test)
routing_straight_manual_and_obstacles :: proc(t: ^testing.T) {
	doc := Diagram_Doc{}
	cat := Shape_Catalog{}
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	buf: [8][2]f64
	conn := free_conn(.Straight)
	pts, _ := route_points(&doc, &cat, &conn, nil, &es, buf[:])
	testing.expect(t, len(pts) == 2 && pts[0] == {0, 0} && pts[1] == {100, 0}, "straight")
	// Straight keeps equal endpoints.
	same := Connector{from = Free_Endpoint{{3, 4}}, to = Free_Endpoint{{3, 4}}}
	pts, _ = route_points(&doc, &cat, &same, nil, &es, buf[:])
	testing.expect(t, len(pts) == 2, "equal endpoints")

	conn.routing = .Manual
	conn.waypoints = [][2]f64{{0.5, 10.0}}
	pts, _ = route_points(&doc, &cat, &conn, nil, &es, buf[:])
	testing.expect(t, len(pts) == 3 && pts[1] == {50, 10}, "manual waypoint")
	// Capacity: waypoint count + 2; a short buffer is reported, not overrun.
	tiny: [2][2]f64
	r, st := route_connector(&doc, &cat, &conn, nil, &es, tiny[:])
	testing.expect(t, st == .Insufficient_Space && r.count == 3, "manual capacity")
	// Coincident manual centers use the raw offset.
	zero := Connector{from = Free_Endpoint{{5, 5}}, to = Free_Endpoint{{5, 5}}, routing = .Manual, waypoints = [][2]f64{{1, 2}}}
	pts, _ = route_points(&doc, &cat, &zero, nil, &es, buf[:])
	testing.expect(t, pts[1] == {6, 7}, "zero-length frame")

	conn.routing = .Orthogonal
	conn.avoid = true
	conn.axis = .Vertical
	conn.waypoints = nil
	obstacle := rect_from_xywh(40, -5, 20, 10)
	obs := [1]World_Rect{obstacle}
	pts, _ = route_points(&doc, &cat, &conn, obs[:], &es, buf[:])
	testing.expect(t, !route_collision(pts, obs[:]), "vertical axis avoids obstacle")
	conn.axis = .Auto
	auto: [6][2]f64
	pts1, _ := route_points(&doc, &cat, &conn, obs[:], &es, buf[:])
	copy(auto[:], pts1)
	n1 := len(pts1)
	testing.expect(t, !route_collision(pts1, obs[:]), "auto avoids obstacle")
	pts2, _ := route_points(&doc, &cat, &conn, obs[:], &es, buf[:])
	testing.expect(t, len(pts2) == n1, "deterministic length")
	for i in 0 ..< n1 {
		testing.expect(t, pts2[i] == auto[i], "deterministic points")
	}
}

@(test)
routing_orthogonal_shapes :: proc(t: ^testing.T) {
	doc := Diagram_Doc{}
	cat := Shape_Catalog{}
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	buf: [8][2]f64
	// Horizontal with default bend: mid x = 50, then the duplicate stubs collapse.
	c := Connector{from = Free_Endpoint{{0, 0}}, to = Free_Endpoint{{100, 40}}, routing = .Orthogonal}
	pts, r := route_points(&doc, &cat, &c, nil, &es, buf[:])
	want := [4][2]f64{{0, 0}, {50, 0}, {50, 40}, {100, 40}}
	testing.expect_value(t, len(pts), 4)
	if len(pts) == 4 {
		for i in 0 ..< 4 {
			testing.expect(t, pts[i] == want[i], "horizontal bend")
		}
	}
	testing.expect_value(t, r.start_dir, [2]f64{-1, 0})
	testing.expect_value(t, r.end_dir, [2]f64{1, 0})
	// Vertical axis, bend 0.25 and lane 2: mid y = 0 + 40 * 0.25 + 24.
	c.axis = .Vertical
	c.bend = 0.25
	c.lane = 2.0
	pts, _ = route_points(&doc, &cat, &c, nil, &es, buf[:])
	testing.expect(t, len(pts) == 4 && pts[1] == {0, 34} && pts[2] == {100, 34}, "vertical bend and lane")
	// Bend and lane clamp.
	c.bend = 5.0
	c.lane = -3.0
	c.axis = .Horizontal
	pts, _ = route_points(&doc, &cat, &c, nil, &es, buf[:])
	testing.expect(t, pts[1] == {100, 0}, "bend clamps to one")
	// Label: half the cumulative length plus the offset.
	c.bend = nil
	c.lane = nil
	c.label_offset = [2]f64{1, 2}
	_, r = route_points(&doc, &cat, &c, nil, &es, buf[:])
	// Route (0,0) (50,0) (50,40) (100,40): length 140, half is 70, which is (50,20) plus offset.
	testing.expect(t, near(r.label_pos.x, 51) && near(r.label_pos.y, 22), "label at half length plus offset")
	testing.expect(t, rect_valid(r.aabb), "aabb valid")
	// Coincident endpoints collapse to one point, directions fall back to (1,0)/(−1,0).
	d := Connector{from = Free_Endpoint{{7, 7}}, to = Free_Endpoint{{7, 7}}, routing = .Orthogonal}
	pts, r = route_points(&doc, &cat, &d, nil, &es, buf[:])
	testing.expect(t, len(pts) == 1, "collapsed")
	testing.expect_value(t, r.start_dir, [2]f64{-1, 0})
	testing.expect_value(t, r.end_dir, [2]f64{1, 0})
}

@(test)
routing_blocked_keeps_last_primary :: proc(t: ^testing.T) {
	// A wall that blocks every candidate leaves the last primary candidate (offset -192).
	doc := Diagram_Doc{}
	cat := Shape_Catalog{}
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	buf: [8][2]f64
	c := Connector {
		from    = Free_Endpoint{{0, 0}},
		to      = Free_Endpoint{{100, 40}},
		routing = .Orthogonal,
		axis    = .Horizontal,
		avoid   = true,
	}
	wall := [1]World_Rect{rect_from_xywh(-1000, -1000, 2000, 2000)}
	pts, _ := route_points(&doc, &cat, &c, wall[:], &es, buf[:])
	// Interior points a=(0,0) and b=(100,40) lie inside the wall; the primary mid is 50 - 192.
	found := false
	for p in pts {
		if p.x == -142 {found = true}
	}
	testing.expect(t, found, "fallback is the last primary candidate")
}


@(test)
routing_spanned_port_and_missing_port :: proc(t: ^testing.T) {
	shapes := []Shape_Def{Shape_Def {
		id = "s",
		default_size = {100, 100},
		ports = []Port_Def {
			{id = "p", x = coord_var("w"), y = coord_var("vc"), dir = coord_lit(0), span = Port_Span{coord_var("w"), coord_lit(0), coord_var("w"), coord_var("h")}},
		},
		path_lst = []Path_Def{{}},
	}}
	cat := Shape_Catalog{shapes}
	els := []Element{mk_el("e", "s", "a", 0, 0, 100, 100, 90)}
	doc := Diagram_Doc{elements = els}
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	ep := Attached_Endpoint{el = "e", port = "p", pos = 0.25}
	r, st := resolve_endpoint(&doc, &cat, ep, &es)
	testing.expect_value(t, st, Status.Ok)
	testing.expect(t, r.pt == {75, 100}, "quarter span of a rotated site")
	testing.expect(t, r.has_dir && abs(r.dir.x) < 1e-9 && abs(r.dir.y - 1) < 1e-9, "rotated normal")
	testing.expect_value(t, r.warning.kind, Warning_Kind.None)
	// Without a position the declared site is used.
	r, _ = resolve_endpoint(&doc, &cat, Attached_Endpoint{el = "e", port = "p"}, &es)
	testing.expect(t, r.pt == {50, 100}, "declared site")

	buf: [8][2]f64
	conn := free_conn(.Orthogonal)
	conn.from = ep
	pts, _ := route_points(&doc, &cat, &conn, nil, &es, buf[:])
	testing.expect(t, near(pts[1].x, 75) && near(pts[1].y, 120), "stub 20 along the normal")
	conn.routing = .Manual
	conn.to = Free_Endpoint{{150, 50}}
	conn.waypoints = [][2]f64{{0.5, 10.0}}
	pts, _ = route_points(&doc, &cat, &conn, nil, &es, buf[:])
	testing.expect(t, pts[1] == {100, 60}, "manual waypoint relative to element centers")

	empty := Shape_Catalog{}
	r, _ = resolve_endpoint(&doc, &empty, ep, &es)
	testing.expect(t, r.pt == {50, 50} && !r.has_dir, "missing shape uses the center")
	testing.expect_value(t, r.warning.kind, Warning_Kind.Missing_Shape_Or_Port)
	text: [64]u8
	n, _ := warning_format(r.warning, text[:])
	testing.expect_value(t, string(text[:n]), "missing shape or port e.p")
	// Missing element: origin plus message; invalid position: center fallback.
	r, _ = resolve_endpoint(&doc, &cat, Attached_Endpoint{el = "zz", port = "p"}, &es)
	testing.expect(t, r.pt == {0, 0} && r.warning.kind == .Missing_Element, "missing element")
	n, _ = warning_format(r.warning, text[:])
	testing.expect_value(t, string(text[:n]), "missing element zz")
	r, _ = resolve_endpoint(&doc, &cat, Attached_Endpoint{el = "e", port = "p", pos = 1.5}, &es)
	testing.expect(t, r.pt == {50, 50} && r.warning.kind == .Missing_Shape_Or_Port, "invalid position")
	r, _ = resolve_endpoint(&doc, &cat, Attached_Endpoint{el = "e", port = "nope"}, &es)
	testing.expect(t, r.pt == {50, 50} && r.warning.kind == .Missing_Shape_Or_Port, "missing port")
	// Start warning wins.
	bad := Connector{from = Attached_Endpoint{el = "zz", port = "p"}, to = Attached_Endpoint{el = "e", port = "x"}}
	_, rc := route_points(&doc, &cat, &bad, nil, &es, buf[:])
	testing.expect_value(t, rc.warning.kind, Warning_Kind.Missing_Element)
	short: [4]u8
	_, st = warning_format(r.warning, short[:])
	testing.expect_value(t, st, Status.Insufficient_Space)
}

@(test)
routing_arrowhead_kinds_have_geometry :: proc(t: ^testing.T) {
	out: [ARROW_MAX_CMDS]Eval_Cmd
	kinds := [?]Arrowhead_Kind{.Arrow, .Triangle, .Dot, .Open, .Diamond, .Diamond_Open, .Circle, .Bar, .Crow_Foot}
	for k in kinds {
		res, st := arrowhead_geometry(k, {0, 0}, {1, 0}, 1.0, out[:])
		testing.expect(t, st == .Ok && res.present && res.count > 0, "geometry")
		testing.expect_value(t, res.count, arrow_capacity(k))
	}
	res, st := arrowhead_geometry(.None, {0, 0}, {1, 0}, 1.0, out[:])
	testing.expect(t, st == .Ok && !res.present && res.count == 0, "none is absent")
	// Fill flags: Arrow, Triangle, Dot and Diamond fill; their open twins do not.
	filled := [?]bool{true, true, true, false, true, false, false, false, false}
	for k, i in kinds {
		res, _ = arrowhead_geometry(k, {0, 0}, {1, 0}, 1.0, out[:])
		testing.expect_value(t, res.filled, filled[i])
	}
	// Triangle: tip then two back corners 8 units back, 4 units to the sides.
	res, _ = arrowhead_geometry(.Arrow, {10, 10}, {2, 0}, 1.0, out[:])
	testing.expect(t, out[0].kind == .Move_To && out[0].p == {10, 10}, "tip")
	testing.expect(t, near(out[1].p.x, 2) && near(out[1].p.y, 14), "left corner")
	testing.expect(t, near(out[2].p.x, 2) && near(out[2].p.y, 6), "right corner")
	testing.expect_value(t, out[3].kind, Eval_Cmd_Kind.Close)
	// Width scales the head: 4 * width above the minimum of 8.
	arrowhead_geometry(.Arrow, {0, 0}, {1, 0}, 5.0, out[:])
	testing.expect(t, near(out[1].p.x, -20), "scaled by stroke width")
	// Crow foot adds a separate stem; Bar spans the tip.
	arrowhead_geometry(.Crow_Foot, {0, 0}, {1, 0}, 1.0, out[:])
	testing.expect(t, out[3].kind == .Move_To && out[3].p == {0, 0} && out[4].kind == .Line_To, "crow stem")
	// Too little space is reported with the required count.
	small: [2]Eval_Cmd
	res, st = arrowhead_geometry(.Circle, {0, 0}, {1, 0}, 1.0, small[:])
	testing.expect(t, st == .Insufficient_Space && res.count == ARROW_MAX_CMDS, "capacity")
}

// ---------------------------------------------------------------------------------------
// hit_test.rs and eval.rs
// ---------------------------------------------------------------------------------------

@(test)
hit_polygon_and_segment_distance :: proc(t: ^testing.T) {
	diamond := [4][2]f64{{50, 0}, {100, 50}, {50, 100}, {0, 50}}
	testing.expect(t, point_in_polygon_evenodd(50, 50, diamond[:]), "inside")
	testing.expect(t, !point_in_polygon_evenodd(5, 5, diamond[:]), "outside")
	testing.expect(t, !point_in_polygon_evenodd(0, 0, nil), "empty polygon")
	two := [2][2]f64{{0, 0}, {10, 10}}
	testing.expect(t, !point_in_polygon_evenodd(1, 1, two[:]), "fewer than three points")
	testing.expect_value(t, point_to_segment_dist(5, 3, 0, 0, 10, 0), 3.0)
	testing.expect_value(t, point_to_segment_dist(13, 4, 0, 0, 10, 0), 5.0)
	testing.expect_value(t, point_to_segment_dist(3, 4, 0, 0, 0, 0), 5.0)
	// Strict crossings: a point exactly on a vertex row toggles once, not twice.
	tri := [3][2]f64{{0, 0}, {10, 0}, {5, 10}}
	testing.expect(t, point_in_polygon_evenodd(5, 5, tri[:]), "triangle interior")
	testing.expect(t, !point_in_polygon_evenodd(5, 11, tri[:]), "above the apex")
}


pc :: proc(kind: Path_Cmd_Kind, a, b: i64) -> Path_Cmd {
	c: Path_Cmd
	c.kind = kind
	c.c[0] = coord_lit(a)
	c.c[1] = coord_lit(b)
	return c
}

hit_el :: proc(t: ^testing.T, def: ^Shape_Def, el: ^Element, sw, wx, wy: f64) -> bool {
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	ev: Evaluated_Shape
	st := evaluate_shape(def, el, &es, &ev, context.allocator, .Local_Only)
	testing.expect_value(t, st, Status.Ok)
	defer evaluated_shape_destroy(&ev)
	return hit_test_element(el, &ev, sw, wx, wy, 1.0)
}

@(test)
hit_element_diamond_rotated_and_open :: proc(t: ^testing.T) {
	diamond_cmds := []Path_Cmd{pc(.Move_To, 50, 0), pc(.Ln_To, 100, 50), pc(.Ln_To, 50, 100), pc(.Ln_To, 0, 50), Path_Cmd{kind = .Close}}
	d := Shape_Def{id = "p", default_size = {100, 100}, path_lst = []Path_Def{{w = 100, h = 100, fill = .Norm, no_stroke = true, cmds = diamond_cmds}}}
	el := mk_el("e", "p", "a", 0, 0, 100, 100, 0)
	testing.expect(t, hit_el(t, &d, &el, 0.0, 50, 50), "diamond center")
	testing.expect(t, !hit_el(t, &d, &el, 0.0, 5, 5), "diamond corner outside")

	rect_cmds := []Path_Cmd{pc(.Move_To, 0, 0), pc(.Ln_To, 100, 0), pc(.Ln_To, 100, 100), pc(.Ln_To, 0, 100), Path_Cmd{kind = .Close}}
	r := Shape_Def{id = "p", default_size = {100, 100}, path_lst = []Path_Def{{w = 100, h = 100, fill = .Norm, no_stroke = true, cmds = rect_cmds}}}
	rot := mk_el("e", "p", "a", 0, 0, 100, 100, 45)
	testing.expect(t, hit_el(t, &r, &rot, 1.0, 50, 50), "rotated rectangle center")
	testing.expect(t, !hit_el(t, &r, &rot, 1.0, 0, 0), "rotated rectangle corner")

	line_cmds := []Path_Cmd{pc(.Move_To, 0, 0), pc(.Ln_To, 100, 0)}
	l := Shape_Def{id = "p", default_size = {100, 100}, path_lst = []Path_Def{{w = 100, h = 100, fill = .None, no_stroke = false, cmds = line_cmds}}}
	vert := mk_el("e", "p", "a", 0, 0, 100, 100, 90)
	testing.expect(t, hit_el(t, &l, &vert, 1.0, 98, 50), "rotated open stroke")
	testing.expect(t, !hit_el(t, &l, &vert, 1.0, 50, 50), "away from the stroke")
	// Locked and zoomed tolerance: 6 screen pixels at zoom 1 reach 6 world units.
	testing.expect(t, hit_el(t, &l, &vert, 1.0, 94.5, 50), "slop 6")
	testing.expect(t, !hit_el(t, &l, &vert, 1.0, 93.5, 50), "beyond slop")
}

@(test)
eval_polar_handle_forward_and_inverse :: proc(t: ^testing.T) {
	def := Shape_Def {
		id = "polar",
		av_lst = []Adjust_Value{{"radius", 2000}, {"angle", 0}},
		ah_lst = []Adjust_Handle {
			Polar_Handle {
				gd_ref_r = "radius",
				gd_ref_ang = "angle",
				cx = coord_var("hc"),
				cy = coord_var("vc"),
				r = coord_var("radius"),
				ang = coord_var("angle"),
				min_r = coord_lit(0),
				max_r = coord_lit(5000),
				min_ang = coord_lit(0),
				max_ang = coord_lit(21600000),
			},
		},
		path_lst = []Path_Def{{}},
	}
	el := Element{id = "e", shape = "polar", x = 10, y = 20, w = 100, h = 100, rot = 90, flip_x = true, z = "a"}
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	ev: Evaluated_Shape
	testing.expect_value(t, evaluate_shape(&def, &el, &es, &ev, context.allocator), Status.Ok)
	defer evaluated_shape_destroy(&ev)
	ex, ey := element_world(&el, 70, 50)
	testing.expect(t, abs(ev.handles[0].world_x - ex) < 1e-8 && abs(ev.handles[0].world_y - ey) < 1e-8, "handle position")
	tx, ty := element_world(&el, 50, 80)
	adj := make([dynamic]Adj_Entry)
	defer delete(adj)
	testing.expect_value(t, drag_adjust_handle(&def, &el, 0, tx, ty, &es, &adj, context.allocator), Status.Ok)
	testing.expect_value(t, len(adj), 2)
	// Sorted by name: angle, radius.
	testing.expect(t, adj[0].name == "angle" && abs(adj[0].value - 5400000) <= 21, "angle")
	testing.expect(t, adj[1].name == "radius" && abs(adj[1].value - 3000) <= 1, "radius")
	// An unknown handle keeps the adjustments intact.
	el.adj = []Adj_Entry{{"radius", 123}}
	testing.expect_value(t, drag_adjust_handle(&def, &el, 9, 0, 0, &es, &adj, context.allocator), Status.Ok)
	testing.expect(t, len(adj) == 1 && adj[0].value == 123, "unknown handle")
}

@(test)
eval_reversed_xy_and_polar_bounds :: proc(t: ^testing.T) {
	def := Shape_Def {
		id = "d",
		av_lst = []Adjust_Value{{"a", 0}},
		gd_lst = []Guide_Def{{name = "reversed", op = .Add_Sub, args = []Coord{coord_var("w"), coord_lit(0), coord_var("a")}}},
		ah_lst = []Adjust_Handle {
			Xy_Handle{gd_ref_x = "a", x = coord_var("reversed"), y = coord_lit(0), min_x = coord_lit(0), max_x = coord_lit(10000)},
			Polar_Handle{gd_ref_ang = "a", cx = coord_var("hc"), cy = coord_var("vc"), r = coord_lit(2000), ang = coord_var("a"), min_ang = coord_lit(0), max_ang = coord_lit(5400000)},
		},
		path_lst = []Path_Def{{}},
	}
	el := mk_el("e", "d", "a", 0, 0, 100, 100, 0)
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	adj := make([dynamic]Adj_Entry)
	defer delete(adj)
	testing.expect_value(t, drag_adjust_handle(&def, &el, 0, 75, 0, &es, &adj, context.allocator), Status.Ok)
	testing.expect(t, len(adj) == 1 && adj[0].value == 2500, "reversed expression bisects downward")
	angle := to_radians(-10.0)
	drag_adjust_handle(&def, &el, 1, 50 + 20 * math.cos(angle), 50 + 20 * math.sin(angle), &es, &adj, context.allocator)
	testing.expect(t, len(adj) == 1 && adj[0].value == 0, "angle outside the interval picks the nearer wrap")
}

@(test)
eval_preserves_cubic_and_closes_before_arc :: proc(t: ^testing.T) {
	cubic := Path_Cmd {
		kind = .Cubic_Bez_To,
		c = {coord_lit(20), coord_lit(10), coord_lit(30), coord_lit(10), coord_lit(40), coord_lit(10)},
	}
	arc := Path_Cmd {
		kind = .Arc_To,
		c = {coord_lit(10), coord_lit(10), coord_lit(0), coord_lit(5400000), {}, {}},
	}
	cmds := []Path_Cmd{pc(.Move_To, 10, 10), cubic, Path_Cmd{kind = .Close}, arc}
	def := Shape_Def{id = "p", default_size = {100, 100}, path_lst = []Path_Def{{w = 100, h = 100, fill = .Norm, no_stroke = false, cmds = cmds}}}
	el := mk_el("e", "p", "a", 0, 0, 100, 100, 90)
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	ev: Evaluated_Shape
	testing.expect_value(t, evaluate_shape(&def, &el, &es, &ev, context.allocator), Status.Ok)
	defer evaluated_shape_destroy(&ev)
	testing.expect_value(t, ev.paths[0].cmds[1].kind, Eval_Cmd_Kind.Cubic_To)
	a := ev.local_paths[0].cmds[3]
	testing.expect(t, a.kind == .Arc_To && abs(a.center.x) < 1e-8 && abs(a.center.y - 10) < 1e-8, "arc starts from the subpath start after close")
	// World arcs become sampled lines: ceil(16 * 90 degrees / 90 degrees) samples, where the
	// radians conversion may round the quarter turn one ulp above pi/2 (17 samples).
	lines := 0
	for c in ev.paths[0].cmds {
		if c.kind == .Line_To {lines += 1}
	}
	testing.expect(t, lines == 16 || lines == 17, "sampled arc lines")
	// Local contours: closed cubic contour, then one open arc contour.
	testing.expect_value(t, len(ev.local_paths[0].contours), 2)
	testing.expect(t, ev.local_paths[0].contours[0].closed && !ev.local_paths[0].contours[1].closed, "contour flags")
	testing.expect_value(t, arc_samples(math.PI / 2), 16)
	testing.expect_value(t, arc_samples(0), 1)
	testing.expect_value(t, arc_samples(1e9), 4096)
}

@(test)
eval_missing_shape_and_text_rects :: proc(t: ^testing.T) {
	el := mk_el("e", "none", "a", 10, 20, 100, 50, 0)
	ev: Evaluated_Shape
	testing.expect_value(t, fallback_shape(&el, &ev, context.allocator), Status.Ok)
	defer evaluated_shape_destroy(&ev)
	testing.expect(t, ev.missing_shape && len(ev.ports) == 0 && len(ev.handles) == 0, "marked, no ports")
	testing.expect(t, ev.local_paths[0].fill == .None && ev.local_paths[0].stroke, "stroked unfilled")
	testing.expect(t, len(ev.text_rects) == 1 && ev.text_rects[0].slot == "main", "main text box")
	testing.expect(t, near(ev.text_rects[0].center_x, 60) && near(ev.text_rects[0].center_y, 45), "center")
	testing.expect(t, ev.world_aabb == World_Rect{10, 20, 110, 70}, "bounds")
	// Element bounds: rotated extrema expanded by half the stroke width.
	rot := mk_el("r", "x", "a", 0, 0, 100, 100, 45)
	b := element_world_aabb(&rot, 2.0)
	half := 50.0 * math.SQRT_TWO
	testing.expect(t, near(b.min_x, 50 - half - 1.0) && near(b.max_x, 50 + half + 1.0), "rotated bounds plus stroke")
	b0 := element_world_aabb(&rot, -4.0)
	testing.expect(t, near(b0.min_x, 50 - half), "negative stroke width ignored")
	// Non-finite geometry falls back to the xywh box (which itself is invalid).
	bad := mk_el("b", "x", "a", 1, 2, math.INF_F64, 3, 0)
	testing.expect(t, !rect_valid(element_world_aabb(&bad, 0)), "invalid input stays invalid")
}

@(test)
eval_empty_shape_yields_no_paths :: proc(t: ^testing.T) {
	def := Shape_Def {
		id = "e",
		text_rect = Text_Rect_Def{coord_lit(0), coord_lit(0), coord_var("w"), coord_var("h")},
	}
	el := mk_el("e", "e", "a", 0, 0, 100, 100, 0)
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	ev: Evaluated_Shape
	testing.expect_value(t, evaluate_shape(&def, &el, &es, &ev, context.allocator), Status.Ok)
	defer evaluated_shape_destroy(&ev)
	testing.expect(t, len(ev.paths) == 0 && !ev.missing_shape, "known empty path stays empty")
	testing.expect(t, len(ev.text_rects) == 1 && ev.text_rects[0].slot == "main", "text rect used when slots are empty")
	testing.expect(t, near(ev.text_rects[0].center_x, 50), "text center")
}

@(test)
hit_scene_order_and_marquee :: proc(t: ^testing.T) {
	els := []Element {
		mk_el("a", "missing", "1", 0, 0, 100, 100, 0),
		mk_el("b", "missing", "2", 0, 0, 100, 100, 0),
		mk_el("c", "missing", "3", 0, 0, 100, 100, 0),
	}
	els[2].hidden = true
	doc := Diagram_Doc{elements = els}
	cat := Shape_Catalog{}
	ps: Prepared_Scene
	testing.expect_value(t, scene_build(&ps, &doc, &cat, "main", context.allocator), Status.Ok)
	defer scene_destroy(&ps)
	qs: Query_Scratch
	scratch_init(&qs, context.allocator)
	defer scratch_destroy(&qs)
	testing.expect_value(t, scene_scratch_ensure(&ps, &qs), Status.Ok)
	hit, st := scene_hit_point(&ps, &qs, 0, 50, 1.0)
	testing.expect(t, st == .Ok && hit.kind == .Element && hit.id == "b", "topmost visible element")
	// Interior of an unfilled fallback box is not hittable.
	hit, _ = scene_hit_point(&ps, &qs, 50, 50, 1.0)
	testing.expect_value(t, hit.kind, Hit_Kind.None)
	out: [4]string
	n, _ := scene_marquee(&ps, &qs, rect_from_xywh(0, 0, 10, 10), out[:])
	testing.expect(t, n == 2 && out[0] == "a" && out[1] == "b", "marquee ascending, hidden excluded")
	n, st = scene_marquee(&ps, &qs, rect_from_xywh(0, 0, 10, 10), out[:1])
	testing.expect(t, n == 2 && st == .Insufficient_Space, "marquee capacity")
	other: Prepared_Scene
	testing.expect_value(t, scene_build(&other, &doc, &cat, "other", context.allocator), Status.Ok)
	defer scene_destroy(&other)
	scene_scratch_ensure(&other, &qs)
	n, _ = scene_marquee(&other, &qs, rect_from_xywh(0, 0, 10, 10), out[:])
	testing.expect_value(t, n, 0)
}

@(test)
hit_connector_and_priority :: proc(t: ^testing.T) {
	// A connector crossing an element: the higher (z, id) wins; an element and connector with the
	// same ID share one index entry and the element is tried first.
	els := []Element{mk_el("e", "missing", "1", 0, 0, 100, 100, 0)}
	conns := []Connector {
		{id = "k", from = Free_Endpoint{{-50, 50}}, to = Free_Endpoint{{150, 50}}, z = "2"},
		{id = "e", from = Free_Endpoint{{0, 200}}, to = Free_Endpoint{{100, 200}}, z = "0"},
	}
	doc := Diagram_Doc{elements = els, connectors = conns}
	cat := Shape_Catalog{}
	ps: Prepared_Scene
	testing.expect_value(t, scene_build(&ps, &doc, &cat, "main", context.allocator), Status.Ok)
	defer scene_destroy(&ps)
	qs: Query_Scratch
	scratch_init(&qs, context.allocator)
	defer scratch_destroy(&qs)
	scene_scratch_ensure(&ps, &qs)
	hit, _ := scene_hit_point(&ps, &qs, 50, 52, 1.0)
	testing.expect(t, hit.kind == .Connector && hit.id == "k", "connector above the element")
	hit, _ = scene_hit_point(&ps, &qs, 50, 60, 1.0)
	testing.expect_value(t, hit.kind, Hit_Kind.None)
	// The connector "e" replaced the element's index entry (same ID), so the entry bounds are the
	// connector's: the element is not reachable inside its own box, but at the connector the
	// element is tried first (it misses) and then the connector with the same ID matches.
	hit, _ = scene_hit_point(&ps, &qs, 50, 200, 1.0)
	testing.expect(t, hit.kind == .Connector && hit.id == "e", "same ID falls through to the connector")
}

@(test)
hit_selection_handles_and_rotation :: proc(t: ^testing.T) {
	el := mk_el("e", "p", "a", 0, 0, 100, 60, 0)
	hs := selection_handles_world(&el, 2.0)
	testing.expect(t, hs.resize[0] == {0, 0} && hs.resize[2] == {100, 0} && hs.resize[4] == {100, 60}, "clockwise from Nw")
	testing.expect(t, near(hs.rotate.x, 50) && near(hs.rotate.y, -12), "24 screen pixels above the top center")
	adjust := []Evaluated_Handle{{index = 3, world_x = 0, world_y = 0}}
	// Adjustment handles win over a resize handle at the same spot, then rotate, then resize.
	h := hit_selection_handles(&el, adjust, 2.0, 0, 0)
	testing.expect(t, h.kind == .Adjust && h.index == 3, "adjust first")
	h = hit_selection_handles(&el, nil, 2.0, 0, 0)
	testing.expect(t, h.kind == .Resize && h.index == int(Resize_Handle.Nw), "resize")
	h = hit_selection_handles(&el, nil, 2.0, 50, -12)
	testing.expect_value(t, h.kind, Selection_Hit_Kind.Rotate)
	h = hit_selection_handles(&el, nil, 2.0, 100 + 4.0, 0)
	testing.expect(t, h.kind == .Resize && h.index == int(Resize_Handle.Ne), "radius 8 / zoom")
	h = hit_selection_handles(&el, nil, 2.0, 100 + 4.1, 0)
	testing.expect_value(t, h.kind, Selection_Hit_Kind.None)
	el.locked = true
	h = hit_selection_handles(&el, nil, 2.0, 0, 0)
	testing.expect_value(t, h.kind, Selection_Hit_Kind.None)

	// Rotation: original plus the pointer angle delta; shift snaps to 15 degrees, half steps
	// away from zero.
	el.locked = false
	start := rotate_start_angle(&el, 100, 30)
	testing.expect(t, near(start, 0), "pointer to the right")
	got := rotate_drag_degrees(&el, start, 50, 80, false)
	testing.expect(t, near(got, 90), "quarter turn")
	// Pointer angle unchanged: only the original rotation remains, so 7.5 is an exact half step.
	el.rot = 7.5
	testing.expect_value(t, rotate_drag_degrees(&el, 0, 100, 30, true), 15.0)
	el.rot = -7.5
	testing.expect_value(t, rotate_drag_degrees(&el, 0, 100, 30, true), -15.0)
	el.rot = 7.4
	testing.expect_value(t, rotate_drag_degrees(&el, 0, 100, 30, true), 0.0)
}

@(test)
hit_port_snapping :: proc(t: ^testing.T) {
	shapes := []Shape_Def {
		Shape_Def {
			id = "s",
			ports = []Port_Def {
				{id = "left", x = coord_lit(0), y = coord_var("vc")},
				{id = "right", x = coord_var("w"), y = coord_var("vc"), span = Port_Span{coord_var("w"), coord_lit(0), coord_var("w"), coord_var("h")}},
			},
			path_lst = []Path_Def{{}},
		},
	}
	cat := Shape_Catalog{shapes}
	els := []Element{mk_el("a", "s", "1", 0, 0, 100, 100, 0), mk_el("b", "s", "2", 100, 0, 100, 100, 0), mk_el("h", "s", "3", 300, 0, 100, 100, 0)}
	els[2].hidden = true
	doc := Diagram_Doc{elements = els}
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	// a.right and b.left coincide at (100, 50): the last tied site wins (b.left).
	snap, st := snap_port(&doc, &cat, 1.0, 101, 50, &es)
	testing.expect(t, st == .Ok && snap.found && snap.el == "b" && snap.port == "left" && snap.pt == {100, 50}, "last tie wins")
	// Distance <= 12 / zoom inclusive; just beyond misses and keeps the free point.
	snap, _ = snap_port(&doc, &cat, 2.0, 106, 50, &es)
	testing.expect(t, snap.found, "inclusive radius 6 at zoom 2")
	snap, _ = snap_port(&doc, &cat, 2.0, 106.5, 50, &es)
	testing.expect(t, !snap.found, "outside the radius")
	// Hidden elements and span ports snap to their declared site.
	snap, _ = snap_port(&doc, &cat, 1.0, 300, 50, &es)
	testing.expect(t, !snap.found, "hidden element ignored")
	snap, _ = snap_port(&doc, &cat, 1.0, 200, 50, &es)
	testing.expect(t, snap.found && snap.el == "b" && snap.port == "right" && snap.pt == {200, 50}, "span port uses its site")
}
