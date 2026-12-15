// round2_test.odin: R1 findings 1, 3 and 4: full style resolution, exact result state on
// allocator errors, Rust command_api fixtures and the acceptance-matrix negatives.
#+test
package emaki_diagram_edit

import dg "../diagram"
import "core:math"
import "core:mem"
import "core:testing"

ex :: proc(key: string, bytes: []byte) -> Extra_Entry {
	return Extra_Entry{key, Opaque{bytes}}
}

opaque_is :: proc(m: Maybe(Opaque), want: []byte) -> bool {
	o, has := m.?
	return has && string(o.bytes) == string(want)
}

// ---------------------------------------------------------------------------------------
// Finding 1: default_scene_id and resolve_style
// ---------------------------------------------------------------------------------------

@(test)
default_scene_id_matches_rust :: proc(t: ^testing.T) {
	o: Owned_Doc
	testing.expect(t, doc_new(&o, "d", "T", context.allocator), "doc")
	defer doc_destroy(&o)
	testing.expect_value(t, doc_default_scene_id(&o.doc), "main")
	alt := Doc{scenes = []Scene{{id = "alt", name = "A"}, {id = "second", name = "B"}}}
	testing.expect_value(t, doc_default_scene_id(&alt), "alt")
	empty := Doc{}
	testing.expect_value(t, doc_default_scene_id(&empty), "main")
}

@(test)
style_inheritance_and_cycle_matches_rust :: proc(t: ^testing.T) {
	// model.rs model_style_inheritance_and_cycle.
	d := Doc {
		styles = []Style_Class {
			{id = "parent", extends = "child", style = Visual_Style{fill = "red"}},
			{id = "child", extends = "parent", style = Visual_Style{stroke = "blue"}},
		},
	}
	r: Style_Result
	doc_resolve_style(&d, nil, "child", Visual_Style{fill = "green"}, &r, context.allocator)
	defer style_result_destroy(&r)
	testing.expect(t, r.ok, "ok")
	fill, _ := r.style.fill.?
	stroke, _ := r.style.stroke.?
	testing.expect_value(t, fill, "green")
	testing.expect_value(t, stroke, "blue")
}

@(test)
style_resolution_layers_presence_and_extra :: proc(t: ^testing.T) {
	b1, b2, b3, b4, b5 := []byte{1}, []byte{2}, []byte{3}, []byte{4}, []byte{5}
	d := Doc {
		styles = []Style_Class {
			// Duplicate id: Rust `find` takes the first one.
			{id = "root", style = Visual_Style{opacity = 0.5, dash = Opaque{b1}, extra = []Extra_Entry{ex("b", b2), ex("c", b2)}}},
			{id = "root", style = Visual_Style{fill = "shadowed"}},
			{
				id = "mid",
				extends = "root",
				style = Visual_Style{stroke_dash_array = []f64{1, 2}, opacity = 0.0, extra = []Extra_Entry{ex("c", b3)}},
			},
			{id = "dangling", extends = "nowhere", style = Visual_Style{font_size = 9.0}},
		},
	}
	defaults := Visual_Style {
		stroke_width = 2.0,
		font_family = "mono",
		fill = "default",
		extra = []Extra_Entry{ex("a", b1), ex("c", b1)},
	}
	inline := Visual_Style {
		font_weight = Opaque{b5},
		fill = "",
		extra = []Extra_Entry{ex("d", b4)},
	}
	r: Style_Result
	doc_resolve_style(&d, defaults, "mid", inline, &r, context.allocator)
	defer style_result_destroy(&r)
	testing.expect(t, r.ok, "ok")
	st := r.style
	fill, has_fill := st.fill.?
	testing.expect(t, has_fill && fill == "", "an explicit empty inline string is present and replaces")
	op, has_op := st.opacity.?
	testing.expect(t, has_op && op == 0.0, "an explicit zero in a descendant replaces the ancestor")
	sw, _ := st.stroke_width.?
	testing.expect_value(t, sw, 2.0)
	ff, _ := st.font_family.?
	testing.expect_value(t, ff, "mono")
	da, _ := st.stroke_dash_array.?
	testing.expect(t, len(da) == 2 && da[0] == 1 && da[1] == 2, "dash array from mid")
	testing.expect(t, opaque_is(st.dash, b1), "opaque from root")
	testing.expect(t, opaque_is(st.font_weight, b5), "opaque from inline")
	_, has_size := st.font_size.?
	testing.expect(t, !has_size, "an unrelated class does not leak")
	// Extras: defaults a,c; root b,c; mid c; inline d  =>  a,b,c,d with c from mid.
	testing.expect_value(t, len(st.extra), 4)
	keys := [4]string{"a", "b", "c", "d"}
	vals := [4][]byte{b1, b2, b3, b4}
	for i in 0 ..< 4 {
		testing.expect(t, st.extra[i].key == keys[i] && string(st.extra[i].value.bytes) == string(vals[i]), "merged extra by key, later layer wins")
	}
	// The result is independent of the document and arguments.
	testing.expect(t, raw_data(st.extra) != raw_data(defaults.extra), "own copy")

	// Missing class, no class, and an unknown dangling parent.
	m: Style_Result
	doc_resolve_style(&d, defaults, "missing", nil, &m, context.allocator)
	defer style_result_destroy(&m)
	mw, _ := m.style.stroke_width.?
	_, mfill := m.style.opacity.?
	testing.expect(t, m.ok && mw == 2.0 && !mfill && len(m.style.extra) == 2, "defaults only")
	n: Style_Result
	doc_resolve_style(&d, nil, nil, nil, &n, context.allocator)
	defer style_result_destroy(&n)
	testing.expect(t, n.ok && n.style.fill == nil && len(n.style.extra) == 0, "empty")
	dg2: Style_Result
	doc_resolve_style(&d, nil, "dangling", nil, &dg2, context.allocator)
	defer style_result_destroy(&dg2)
	sz, _ := dg2.style.font_size.?
	testing.expect_value(t, sz, 9.0)
}

@(test)
style_chain_has_no_depth_cap_and_terminates_on_cycles :: proc(t: ^testing.T) {
	N :: 700
	styles := make([]Style_Class, N, context.allocator)
	defer delete(styles)
	names := make([]string, N, context.allocator)
	defer delete(names)
	buf := make([]u8, N * 8, context.allocator)
	defer delete(buf)
	for i in 0 ..< N {
		n := i
		for k := 7; k >= 0; k -= 1 {
			buf[i * 8 + k] = u8('a' + n % 26)
			n /= 26
		}
		names[i] = string(buf[i * 8:i * 8 + 8])
	}
	for i in 0 ..< N {
		parent: Maybe(string)
		if i + 1 < N {parent = names[i + 1]}
		styles[i] = Style_Class {
			id      = names[i],
			extends = parent,
		}
	}
	styles[N - 1].style.fill = "deep" // only the farthest ancestor supplies it
	d := Doc {
		styles = styles,
	}
	r: Style_Result
	doc_resolve_style(&d, nil, names[0], nil, &r, context.allocator)
	defer style_result_destroy(&r)
	fill, _ := r.style.fill.?
	testing.expect_value(t, fill, "deep")
	// Close the loop: still terminates and still yields the same value.
	styles[N - 1].extends = names[0]
	c: Style_Result
	doc_resolve_style(&d, nil, names[0], nil, &c, context.allocator)
	defer style_result_destroy(&c)
	cfill, _ := c.style.fill.?
	testing.expect_value(t, cfill, "deep")
}

@(test)
style_resolution_allocation_faults_are_clean :: proc(t: ^testing.T) {
	b1 := []byte{1}
	d := Doc {
		styles = []Style_Class {
			{id = "p", style = Visual_Style{fill = "x", extra = []Extra_Entry{ex("k", b1)}}},
			{id = "c", extends = "p", style = Visual_Style{stroke = "y", stroke_dash_array = []f64{3}}},
		},
	}
	clean := false
	for n in 1 ..< 500 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
			fail_at = n,
		}
		r: Style_Result
		doc_resolve_style(&d, Visual_Style{font_family = "f"}, "c", Visual_Style{extra = []Extra_Entry{ex("z", b1)}}, &r, fault_allocator(&fault))
		if r.ok {
			testing.expect(t, !fault.hit, "clean result implies no fault")
			testing.expect_value(t, len(r.style.extra), 2)
			clean = true
		} else {
			testing.expect(t, fault.hit && r.style.fill == nil && len(r.style.extra) == 0, "failure leaves a zero style")
		}
		style_result_destroy(&r)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if clean {break}
	}
	testing.expect(t, clean, "the sweep reached a clean run")
}

// ---------------------------------------------------------------------------------------
// Finding 3: exact result state on allocator errors
// ---------------------------------------------------------------------------------------

@(test)
result_state_is_exact_on_result_allocator_errors :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	// History: two batches committed, one undone => undo 1, redo 1, generation 4.
	seed := run(&s, []Reducer_Op{Add_Element{id = "abcdef-one", shape = "rect", x = 0, y = 0}, Add_Element{id = "abcdef-two", shape = "rect", x = 9, y = 9}})
	defer batch_result_destroy(&seed)
	seed2 := run(&s, []Reducer_Op{Add_Element{id = "other", shape = "rect", x = 1, y = 1}})
	defer batch_result_destroy(&seed2)
	undo(&s)
	testing.expect(t, s.undo_len == 1 && s.redo_len == 1, "history shape")
	gen := generation(&s)

	failing := []Reducer_Op{Move_Elements{ids = []string{"abcdef"}, dx = 1, dy = 1}} // ambiguous prefix
	succeeding := []Reducer_Op{Add_Element{ref_name = "a", shape = "rect", x = 5, y = 5}, Add_Element{ref_name = "b", shape = "rect", x = 6, y = 6}}

	for pass in 0 ..< 2 {
		ops := failing if pass == 0 else succeeding
		clean := false
		saw_oom := false
		for n in 1 ..< 200 {
			track: mem.Tracking_Allocator
			mem.tracking_allocator_init(&track, context.allocator)
			fault := Fault {
				backing = mem.tracking_allocator(&track),
				fail_at = n,
			}
			res: Batch_Result
			apply_batch(&s, ops, &res, fault_allocator(&fault))
			if fault.hit {
				saw_oom = true
				testing.expect(t, !res.ok, "an allocator error is never ok")
				testing.expect_value(t, res.failure, Failure.Out_Of_Memory)
				testing.expect_value(t, len(res.created), 0)
				testing.expect_value(t, res.touched, 0)
				testing.expect_value(t, len(res.error.candidates), 0)
				testing.expect_value(t, res.error.message, "")
				testing.expect(t, res.error.op_index == nil && res.error.field == nil, "no diagnostic")
				// The state fields describe the unchanged session exactly.
				testing.expect_value(t, res.generation, gen)
				testing.expect_value(t, res.undo_depth, 1)
				testing.expect_value(t, res.redo_depth, 1)
				testing.expect(t, res.can_undo && res.can_redo, "can_undo/can_redo preserved")
				testing.expect_value(t, generation(&s), gen)
			} else {
				clean = true
			}
			batch_result_destroy(&res)
			testing.expect_value(t, len(track.allocation_map), 0)
			testing.expect_value(t, len(track.bad_free_array), 0)
			mem.tracking_allocator_destroy(&track)
			if clean {break}
			testing.expect(t, s.undo_len == 1 && s.redo_len == 1, "stacks unchanged by result-side failures")
		}
		testing.expect(t, saw_oom && clean, "the sweep saw failures and reached a clean run")
		if pass == 0 {
			// The clean failing run carries the full diagnostic.
			res := run(&s, failing)
			testing.expect_value(t, res.error.code, Error_Code.Ambiguous_Id)
			testing.expect_value(t, len(res.error.candidates), 2)
			idx, _ := res.error.op_index.?
			testing.expect_value(t, idx, 0)
			testing.expect_value(t, res.generation, gen)
			batch_result_destroy(&res)
		}
	}
}

// ---------------------------------------------------------------------------------------
// Finding 4: Rust command_api fixture and acceptance matrix
// ---------------------------------------------------------------------------------------

// command_api.rs: a rectangle shape with one port "p" at (10, 20).
port_p_fixture :: proc(f: ^Fixture) {
	fixture_init(f, false)
	f.ports[0] = dg.Port_Def {
		id = "p",
		x  = dg.coord_lit(10),
		y  = dg.coord_lit(20),
	}
	f.shapes[0].ports = f.ports[:1]
}

@(test)
wire_ops_round_trip_and_execute :: proc(t: ^testing.T) {
	fx: Fixture
	port_p_fixture(&fx)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	ops := []Reducer_Op {
		Add_Element{id = "element-one", ref_name = "a", shape = "rect", x = 1, y = 2, flip_x = true, flip_y = false},
		Add_Element{id = "element-two", ref_name = "b", shape = "rect", x = 30, y = 40},
		Update_Element{id = "a", flip_y = true},
		Move_Elements{ids = []string{"a"}, dx = 1, dy = 2},
		Add_Connector {
			id = "connector-one",
			ref_name = "c",
			from = Attached_Ep{el = "a", port = "p"},
			to = Attached_Ep{el = "b", port = "p"},
			label_pos = 0.5,
			label_offset = [2]f64{1, 2},
		},
		Update_Connector{id = "c", to = Free_Ep{pt = {5, 6}}, label_pos = 0.25, label_offset = [2]f64{3, 4}},
		Delete_Connectors{ids = []string{"c"}},
		Upsert_Style{id = "style", style = Visual_Style{fill = "red"}},
		Delete_Style{id = "style"},
		Set_Scene_Meta{scene = "main", name = "Changed"},
		Delete_Elements{ids = []string{"b"}, mode = .Detach},
	}
	// All ten operation tags appear.
	seen: [10]bool
	for op in ops {
		#partial switch _ in op {
		case Add_Element: seen[0] = true
		case Update_Element: seen[1] = true
		case Move_Elements: seen[2] = true
		case Delete_Elements: seen[3] = true
		case Add_Connector: seen[4] = true
		case Update_Connector: seen[5] = true
		case Delete_Connectors: seen[6] = true
		case Upsert_Style: seen[7] = true
		case Delete_Style: seen[8] = true
		case Set_Scene_Meta: seen[9] = true
		}
	}
	for v in seen {testing.expect(t, v, "every op tag is exercised")}
	res := run(&s, ops)
	defer batch_result_destroy(&res)
	testing.expect(t, res.ok, "batch applies")
	testing.expect_value(t, len(res.created), 3)
	testing.expect_value(t, res.created[0].id, "element-one")
	testing.expect_value(t, res.created[1].id, "element-two")
	testing.expect_value(t, res.created[2].id, "connector-one")
	testing.expect_value(t, res.touched, 11)
	testing.expect_value(t, res.undo_depth, 1)
	d := &s.current.doc
	testing.expect_value(t, len(d.elements), 1)
	testing.expect_value(t, len(d.connectors), 0)
	testing.expect_value(t, len(d.styles), 0)
	testing.expect_value(t, d.scenes[0].name, "Changed")
	e := d.elements[0]
	testing.expect(t, e.id == "element-one" && e.flip_x && e.flip_y && e.x == 2 && e.y == 4, "element state")
}

@(test)
update_connector_partial_updates_keep_the_rest :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	setup := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "a", shape = "rect", x = 0, y = 0},
			Add_Element{id = "b", shape = "rect", x = 300, y = 0},
			Add_Connector {
				id = "k",
				from = Attached_Ep{el = "a", port = "r"},
				to = Attached_Ep{el = "b", port = "l"},
				label = "keep",
				waypoints = [][2]f64{{1, 1}},
				bend = 7.0,
				z = "3",
			},
		},
	)
	defer batch_result_destroy(&setup)
	testing.expect(t, setup.ok, "setup")

	// Replace the catalog with one that has no ports: both endpoints are stale, with one warning per route.
	bare: Fixture
	fixture_init(&bare, false)
	rep: Catalog_Result
	replace_catalog(&s, &bare.catalog, &rep, context.allocator)
	defer catalog_result_destroy(&rep)
	testing.expect_value(t, len(rep.warnings), 1)

	// Only the label position, offset and heads change; stale endpoints stay untouched.
	r1 := run(&s, []Reducer_Op{Update_Connector{id = "k", label_pos = 0.25, label_offset = [2]f64{3, 4}, heads = dg.Arrowheads{end = dg.Arrowhead_Kind.Crow_Foot}}})
	defer batch_result_destroy(&r1)
	testing.expect(t, r1.ok, "stale endpoints are not revalidated when not supplied")
	c := s.current.doc.connectors[0]
	lp, _ := c.label_pos.?
	lo, _ := c.label_offset.?
	label, _ := c.label.?
	bend, _ := c.bend.?
	testing.expect(t, lp == 0.25 && lo == [2]f64{3, 4} && label == "keep" && bend == 7.0 && c.z == "3", "unsupplied fields intact")
	testing.expect(t, len(c.waypoints) == 1 && c.heads.end == dg.Arrowhead_Kind.Crow_Foot, "waypoints kept, heads replaced")
	att, is_att := c.from.(Attached_Ep)
	testing.expect(t, is_att && att.el == "a" && att.port == "r", "stale from untouched")

	// Supplying `to` validates only `to`; the new endpoint replaces it, `from` stays.
	r2 := run(&s, []Reducer_Op{Update_Connector{id = "k", to = Free_Ep{pt = {5, 6}}, label = "new"}})
	defer batch_result_destroy(&r2)
	testing.expect(t, r2.ok, "free endpoint accepted")
	c = s.current.doc.connectors[0]
	_, to_free := c.to.(Free_Ep)
	att, is_att = c.from.(Attached_Ep)
	label, _ = c.label.?
	lp, _ = c.label_pos.?
	testing.expect(t, to_free && is_att && att.port == "r" && label == "new" && lp == 0.25, "partial update")
	// Supplying a stale `from` is rejected with the field path and op index.
	r3 := run(&s, []Reducer_Op{Update_Connector{id = "k", from = Attached_Ep{el = "a", port = "r"}}})
	defer batch_result_destroy(&r3)
	testing.expect_value(t, r3.error.code, Error_Code.Invalid_Port)
	f3, _ := r3.error.field.?
	testing.expect_value(t, f3, "from.port")
}

@(test)
detach_spanned_port_with_flip_rotation_guides_and_adjustments :: proc(t: ^testing.T) {
	// Shape "g" is 100 x 50. Guide gx = w * adj1 / 100000 with adj1 = 25000 puts the span start
	// at x = 25; the span runs along the top edge from (gx, 0) to (r, 0).
	av := [1]dg.Adjust_Value{{name = "adj1", val = 25000}}
	gd := [1]dg.Guide_Def{{name = "gx", op = .Mul_Div, args = []dg.Coord{dg.coord_var("w"), dg.coord_var("adj1"), dg.coord_lit(100000)}}}
	cmds := [2]dg.Path_Cmd{{kind = .Move_To}, {kind = .Close}}
	paths := [1]dg.Path_Def{{w = i64(100), h = i64(50), cmds = cmds[:]}}
	ports := [1]dg.Port_Def {
		{
			id = "gp",
			x = dg.coord_var("gx"),
			y = dg.coord_lit(0),
			span = dg.Port_Span{dg.coord_var("gx"), dg.coord_lit(0), dg.coord_var("r"), dg.coord_lit(0)},
		},
	}
	shapes := [1]dg.Shape_Def{{id = "g", default_size = {100, 50}, av_lst = av[:], gd_lst = gd[:], ports = ports[:], path_lst = paths[:]}}
	catalog := dg.Shape_Catalog {
		shapes = shapes[:],
	}
	o: Owned_Doc
	testing.expect(t, doc_new(&o, "doc", "T", context.allocator), "doc")
	defer doc_destroy(&o)
	s: Session
	testing.expect_value(t, session_init(&s, &o.doc, &catalog, context.allocator), Status.Ok)
	defer session_destroy(&s)

	Case :: struct {
		rot:          f64,
		flip_x:       bool,
		flip_y:       bool,
		adj1:         f64,
		pos:          f64,
	}
	cases := [?]Case{{90, true, false, 25000, 0.5}, {30, false, true, 25000, 0.25}, {-45, true, true, 50000, 1.0}, {180, false, false, 10000, 0.0}}
	for cs, i in cases {
		ex_, ey_ := 10.0, 20.0
		w, h := 100.0, 50.0
		ops := []Reducer_Op {
			Add_Element{id = "a", shape = "g", x = ex_, y = ey_, rot = cs.rot, flip_x = cs.flip_x, flip_y = cs.flip_y, adj = []dg.Adj_Entry{{"adj1", i64(cs.adj1)}}},
			Add_Connector{id = "k", from = Attached_Ep{el = "a", port = "gp", pos = cs.pos}, to = Free_Ep{pt = {500, 500}}},
		}
		setup := run(&s, ops)
		testing.expect(t, setup.ok, "setup")
		batch_result_destroy(&setup)
		det := run(&s, []Reducer_Op{Delete_Elements{ids = []string{"a"}, mode = .Detach}})
		testing.expect(t, det.ok, "detach")
		batch_result_destroy(&det)
		got, is_free := s.current.doc.connectors[0].from.(Free_Ep)
		testing.expect(t, is_free, "detached")

		// Independent world point: local point on the span, flip about the centre, rotate
		// clockwise (screen coordinates) about the centre, then translate.
		start_x := w * cs.adj1 / 100000.0
		lx := start_x + (w - start_x) * cs.pos
		ly := 0.0
		if cs.flip_x {lx = w - lx}
		if cs.flip_y {ly = h - ly}
		dx, dy := lx - w / 2, ly - h / 2
		rad := cs.rot * math.PI / 180.0
		wx := ex_ + w / 2 + dx * math.cos(rad) - dy * math.sin(rad)
		wy := ey_ + h / 2 + dx * math.sin(rad) + dy * math.cos(rad)
		testing.expectf(t, math.abs(got.pt.x - wx) < 1e-2 && math.abs(got.pt.y - wy) < 1e-2, "case %d: got %v want (%v, %v)", i, got.pt, wx, wy)
		// Fresh document for the next case.
		undo(&s)
		undo(&s)
	}
}

@(test)
preflight_and_validation_negatives :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	base := run(&s, []Reducer_Op{Add_Element{id = "a", shape = "rect", x = 0, y = 0}, Add_Element{id = "b", shape = "rect", x = 100, y = 0}})
	batch_result_destroy(&base)

	expect_fail :: proc(t: ^testing.T, s: ^Session, ops: []Reducer_Op, code: Error_Code, index: int, field: string, loc := #caller_location) {
		res := run(s, ops)
		defer batch_result_destroy(&res)
		testing.expect_value(t, res.failure, Failure.Reducer, loc)
		testing.expect_value(t, res.error.code, code, loc)
		idx, _ := res.error.op_index.?
		testing.expect_value(t, idx, index, loc)
		f, _ := res.error.field.?
		testing.expect_value(t, f, field, loc)
	}
	nil_op := Reducer_Op(nil)
	expect_fail(t, &s, []Reducer_Op{Move_Elements{ids = []string{"a"}}, nil_op},.Invalid_Value, 1, "op")
	expect_fail(t, &s, []Reducer_Op{Add_Connector{id = "x", to = Free_Ep{pt = {1, 1}}}}, .Missing_Field, 0, "from")
	expect_fail(t, &s, []Reducer_Op{Add_Connector{id = "x", from = Free_Ep{pt = {1, 1}}}}, .Missing_Field, 0, "to")
	unsorted := []dg.Adj_Entry{{"b", 1}, {"a", 2}}
	dup := []dg.Adj_Entry{{"a", 1}, {"a", 2}}
	expect_fail(t, &s, []Reducer_Op{Add_Element{shape = "rect", adj = unsorted}}, .Invalid_Value, 0, "adj")
	expect_fail(t, &s, []Reducer_Op{Update_Element{id = "a", adj = dup}}, .Invalid_Value, 0, "adj")
	expect_fail(t, &s, []Reducer_Op{Add_Element{shape = "rect", labels = []Label_Entry{{"z", "1"}, {"a", "2"}}}}, .Invalid_Value, 0, "labels")
	expect_fail(t, &s, []Reducer_Op{Upsert_Style{id = "s", style = Visual_Style{extra = []Extra_Entry{ex("b", nil), ex("a", nil)}}}}, .Invalid_Value, 0, "style")
	expect_fail(t, &s, []Reducer_Op{Add_Connector{id = "x", from = Attached_Ep{el = "a", port = "r", extra = []Extra_Entry{ex("k", nil), ex("k", nil)}}, to = Free_Ep{pt = {1, 1}}}}, .Invalid_Value, 0, "from")
	// Validation order and size checks.
	expect_fail(t, &s, []Reducer_Op{Add_Element{shape = "rect", h = 0.0}}, .Invalid_Geometry, 0, "h")
	expect_fail(t, &s, []Reducer_Op{Update_Element{id = "a", w = -1.0}}, .Invalid_Geometry, 0, "w")
	expect_fail(t, &s, []Reducer_Op{Update_Element{id = "a", h = math.nan_f64()}}, .Invalid_Geometry, 0, "h")
	expect_fail(t, &s, []Reducer_Op{Add_Connector{id = "a", from = Attached_Ep{el = "a", port = "nope"}, to = Free_Ep{pt = {0, 0}}}}, .Invalid_Port, 0, "from.port")
	expect_fail(t, &s, []Reducer_Op{Add_Connector{id = "a", from = Free_Ep{pt = {0, 0}}, to = Attached_Ep{el = "zzz", port = "r"}}}, .Not_Found, 0, "to.el")
	expect_fail(t, &s, []Reducer_Op{Add_Connector{id = "a", from = Free_Ep{pt = {0, 0}}, to = Free_Ep{pt = {0, 0}}}}, .Duplicate_Id, 0, "id")
	expect_fail(t, &s, []Reducer_Op{Set_Scene_Meta{scene = "nope", name = "x"}}, .Not_Found, 0, "scene")
	testing.expect_value(t, len(s.current.doc.elements), 2)

	// doc_validate: nil endpoint and cross-kind duplicate ids.
	good := Doc {
		v = 1,
		scenes = []Scene{{id = "main", name = "M"}},
		elements = []Element{{id = "x", shape = "rect", w = 1, h = 1}},
		connectors = []Connector{{id = "c", from = Free_Ep{}, to = Free_Ep{}}},
	}
	testing.expect(t, doc_validate(&good), "valid document")
	nil_ep := good
	nil_ep.connectors = []Connector{{id = "c", from = Free_Ep{}}}
	testing.expect(t, !doc_validate(&nil_ep), "nil endpoint rejected")
	cross := good
	cross.connectors = []Connector{{id = "x", from = Free_Ep{}, to = Free_Ep{}}}
	testing.expect(t, !doc_validate(&cross), "element and connector sharing an id rejected")
}

@(test)
upsert_keeps_class_extra_and_scene_meta_on_sceneless_import :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	payload := []byte{9, 8, 7}
	src := Doc {
		v = 1,
		styles = []Style_Class{{id = "s", style = Visual_Style{fill = "old"}, extra = []Extra_Entry{ex("future", payload)}}},
	}
	s: Session
	testing.expect_value(t, session_init(&s, &src, &fx.catalog, context.allocator), Status.Ok)
	defer session_destroy(&s)
	up := run(&s, []Reducer_Op{Upsert_Style{id = "s", style = Visual_Style{fill = "new"}}})
	defer batch_result_destroy(&up)
	testing.expect(t, up.ok, "upsert")
	cls := s.current.doc.styles[0]
	fill, _ := cls.style.fill.?
	testing.expect(t, fill == "new" && len(cls.extra) == 1 && string(cls.extra[0].value.bytes) == string(payload), "class extra preserved on replacement")
	testing.expect(t, raw_data(cls.extra[0].value.bytes) != raw_data(payload), "owned copy")
	// A document without scenes has nothing for Set_Scene_Meta to target.
	sm := run(&s, []Reducer_Op{Set_Scene_Meta{name = "x"}})
	defer batch_result_destroy(&sm)
	testing.expect_value(t, sm.error.code, Error_Code.Not_Found)
	f, _ := sm.error.field.?
	testing.expect_value(t, f, "scene")
}

@(test)
resolve_id_kinds_and_short_exact_ids :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	setup := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "short", shape = "rect", x = 0, y = 0},
			Add_Element{id = "abcdef-element", shape = "rect", x = 0, y = 0},
			Add_Connector{id = "abcxyz-connector", from = Free_Ep{pt = {0, 0}}, to = Free_Ep{pt = {1, 1}}},
		},
	)
	defer batch_result_destroy(&setup)
	testing.expect(t, setup.ok, "setup")
	check :: proc(t: ^testing.T, s: ^Session, q: string, status: Resolve_Status, kind: Lookup_Kind, id: string, loc := #caller_location) {
		r: Lookup_Result
		resolve_id(s, q, &r, context.allocator)
		defer lookup_destroy(&r)
		testing.expect_value(t, r.status, status, loc)
		if status == .Found {
			testing.expect_value(t, r.id, id, loc)
			testing.expect_value(t, r.kind, kind, loc)
		}
	}
	check(t, &s, "short", .Found, .Element, "short") // an exact id shorter than six bytes
	check(t, &s, "shor", .Not_Found, .Element, "") // a short non-exact prefix is not accepted
	check(t, &s, "abcdef", .Found, .Element, "abcdef-element")
	check(t, &s, "abcxyz", .Found, .Connector, "abcxyz-connector")
	check(t, &s, "abc", .Not_Found, .Element, "")
	check(t, &s, "zzzzzzz", .Not_Found, .Element, "")
}

@(test)
undo_redo_report_generation_exhaustion_without_changing_state :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	r1 := run(&s, []Reducer_Op{Add_Element{id = "a", shape = "rect", x = 0, y = 0}})
	batch_result_destroy(&r1)
	r2 := run(&s, []Reducer_Op{Add_Element{id = "b", shape = "rect", x = 0, y = 0}})
	batch_result_destroy(&r2)
	undo(&s) // one undo and one redo entry
	s.generation = max(u64)
	before := capture(&s)
	defer doc_destroy(&before)
	u := undo(&s)
	testing.expect_value(t, u.status, Status.Generation_Exhausted)
	testing.expect(t, !u.changed, "undo reports no change")
	rd := redo(&s)
	testing.expect_value(t, rd.status, Status.Generation_Exhausted)
	testing.expect(t, !rd.changed, "redo reports no change")
	testing.expect(t, doc_equal(&s.current.doc, &before.doc) && s.undo_len == 1 && s.redo_len == 1 && generation(&s) == max(u64), "state unchanged")
}

@(test)
marquee_z_order_and_hidden_locked_with_prepared_scene :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	setup := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "low", shape = "rect", x = 0, y = 0, z = "1"},
			Add_Element{id = "high", shape = "rect", x = 0, y = 0, z = "2"},
			Add_Element{id = "hid", shape = "rect", x = 0, y = 0, z = "9"},
			Update_Element{id = "hid", hidden = true},
			Add_Element{id = "far", shape = "rect", x = 1000, y = 1000},
		},
	)
	defer batch_result_destroy(&setup)
	testing.expect(t, setup.ok, "setup")
	// A hidden element is skipped by hit testing: the highest visible z wins.
	kind, id := hit_at(&s, 50, 25)
	testing.expect(t, kind == .Element && id == "high", "z order, hidden skipped")
	// Equal z across kinds: the connector (inserted last) and the element tie by stable order.
	tie := run(&s, []Reducer_Op{Update_Element{id = "high", z = "5"}, Add_Connector{id = "k", from = Free_Ep{pt = {0, 25}}, to = Free_Ep{pt = {100, 25}}, z = "5"}})
	defer batch_result_destroy(&tie)
	testing.expect(t, tie.ok, "tie setup")
	kind, id = hit_at(&s, 50, 25)
	testing.expect(t, (kind == .Element && id == "high") || (kind == .Connector && id == "k"), "one of the tied records wins deterministically")
	kind2, id2 := hit_at(&s, 50, 25)
	testing.expect(t, kind2 == kind && id2 == id, "stable tie-break")

	// Marquee over the projection: ascending ids, hidden excluded, far element outside.
	snap := snapshot(&s)
	ps: dg.Prepared_Scene
	testing.expect_value(t, dg.scene_build(&ps, snap.geo, snap.catalog, "main", context.allocator), dg.Status.Ok)
	defer dg.scene_destroy(&ps)
	qs: dg.Query_Scratch
	dg.scratch_init(&qs, context.allocator)
	defer dg.scratch_destroy(&qs)
	testing.expect_value(t, dg.scene_scratch_ensure(&ps, &qs), dg.Status.Ok)
	out: [8]string
	n, mst := dg.scene_marquee(&ps, &qs, dg.rect_from_xywh(-10, -10, 200, 100), out[:])
	testing.expect_value(t, mst, dg.Status.Ok)
	got_hidden, got_far := false, false
	for i in 0 ..< n {
		if out[i] == "hid" {got_hidden = true}
		if out[i] == "far" {got_far = true}
	}
	testing.expect(t, n >= 2 && !got_hidden && !got_far, "marquee selects visible elements inside the rectangle")
}
