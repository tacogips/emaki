// eval_test.odin: geometry through the existing dg evaluator. The catalog has no evaluator of its
// own; these tests run dg.evaluate_shape on loaded shapes (every built-in, user overrides and
// synthetic curves) and check finiteness, counts, borrowed IDs and guide-driven coordinates.
// Differential comparison with Rust eval::evaluate_shape is the offline oracle in design.md.
#+test
package emaki_diagram_catalog

import dg "../diagram"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:testing"

finite :: proc(x: f64) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

near :: proc(a, b: f64) -> bool {
	return abs(a - b) <= 1.0e-9 * max(1.0, abs(a), abs(b))
}

check_evaluation :: proc(t: ^testing.T, def: ^dg.Shape_Def, el: ^dg.Element, a: mem.Allocator, loc := #caller_location) {
	es: dg.Eval_Scratch
	dg.eval_scratch_init(&es, a)
	defer dg.eval_scratch_destroy(&es)
	ev: dg.Evaluated_Shape
	st := dg.evaluate_shape(def, el, &es, &ev, a, .Full)
	testing.expect_value(t, st, dg.Status.Ok, loc)
	if st != .Ok {return}
	defer dg.evaluated_shape_destroy(&ev)
	testing.expect(t, !ev.missing_shape, "no missing-shape fallback", loc = loc)
	testing.expect_value(t, len(ev.local_paths), len(def.path_lst), loc)
	testing.expect_value(t, len(ev.paths), len(def.path_lst), loc)
	testing.expect_value(t, len(ev.ports), len(def.ports), loc)
	testing.expect_value(t, len(ev.handles), len(def.ah_lst), loc)
	for p, i in ev.ports {
		testing.expect_value(t, p.id, def.ports[i].id, loc)
		testing.expect(t, finite(p.local_x) && finite(p.local_y), "local port finite", loc = loc)
		testing.expect(t, finite(p.world_x) && finite(p.world_y), "world port finite", loc = loc)
	}
	for h in ev.handles {
		testing.expect(t, finite(h.world_x) && finite(h.world_y), "handle finite", loc = loc)
	}
	for tr in ev.text_rects {
		testing.expect(t, finite(tr.center_x) && finite(tr.center_y), "text center finite", loc = loc)
		testing.expect(t, tr.aabb.min_x <= tr.aabb.max_x && tr.aabb.min_y <= tr.aabb.max_y, "text box ordered", loc = loc)
	}
	for path in ev.paths {
		for c in path.cmds {
			testing.expect(t, finite(c.p.x) && finite(c.p.y), "world command finite", loc = loc)
		}
	}
	for path in ev.local_paths {
		for c in path.cmds {
			testing.expect(t, finite(c.p.x) && finite(c.p.y), "local command finite", loc = loc)
		}
	}
	bb := ev.world_aabb
	testing.expect(t, finite(bb.min_x) && finite(bb.min_y) && finite(bb.max_x) && finite(bb.max_y), "aabb finite", loc = loc)
	testing.expect(t, bb.min_x <= bb.max_x && bb.min_y <= bb.max_y, "aabb ordered", loc = loc)
}

evaluate_all :: proc(t: ^testing.T, cat: ^Catalog, a: mem.Allocator) {
	for i in 0 ..< catalog_len(cat) {
		def := &cat.dg_catalog.shapes[i]
		plain := dg.Element {
			shape = def.id,
			w     = def.default_size[0],
			h     = def.default_size[1],
		}
		check_evaluation(t, def, &plain, a)
		moved := dg.Element {
			shape  = def.id,
			x      = 30,
			y      = -12.5,
			w      = 220.5,
			h      = 61.25,
			rot    = 33.5,
			flip_x = true,
		}
		check_evaluation(t, def, &moved, a)
		flipped := dg.Element {
			shape  = def.id,
			x      = -400,
			y      = 15,
			w      = 17,
			h      = 301,
			rot    = -91.25,
			flip_y = true,
		}
		check_evaluation(t, def, &flipped, a)
	}
}

@(test)
every_builtin_evaluates :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)
	res: Load_Result
	testing.expect(t, load_builtin(&res, a), "builtin")
	evaluate_all(t, &res.catalog, a)

	// The untransformed rect: local and world boxes equal the element box.
	rect := get(&res.catalog, "flowchart/rect")
	el := dg.Element {
		shape = rect.id,
		w     = 160,
		h     = 100,
	}
	es: dg.Eval_Scratch
	dg.eval_scratch_init(&es, a)
	ev: dg.Evaluated_Shape
	testing.expect_value(t, dg.evaluate_shape(rect, &el, &es, &ev, a, .Full), dg.Status.Ok)
	testing.expect_value(t, len(ev.local_paths[0].cmds), 5)
	testing.expect(t, near(ev.local_paths[0].cmds[1].p.x, 160) && near(ev.local_paths[0].cmds[1].p.y, 0), "local (160,0)")
	testing.expect(t, near(ev.local_paths[0].cmds[2].p.x, 160) && near(ev.local_paths[0].cmds[2].p.y, 100), "local (160,100)")
	testing.expect(t, near(ev.world_aabb.min_x, 0) && near(ev.world_aabb.max_x, 160), "world x range")
	testing.expect(t, near(ev.world_aabb.min_y, 0) && near(ev.world_aabb.max_y, 100), "world y range")
	testing.expect_value(t, len(ev.ports), 4)
	dg.evaluated_shape_destroy(&ev)
	dg.eval_scratch_destroy(&es)

	load_result_destroy(&res)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
user_overrides_evaluate :: proc(t: ^testing.T) {
	base: Load_Result
	testing.expect(t, load_builtin(&base, context.allocator), "builtin")
	defer load_result_destroy(&base)
	user := lines2(
		`{"k":"shape","v":1,"id":"flowchart/rect","name":"Wide","defaultSize":[300,40],"pathLst":[{"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"lnTo","x":"w","y":"h"},{"op":"close"}]}]}`,
		shape_with("my/curves", "Curves", "10,10", ""),
	)
	cand: Load_Result
	testing.expect(t, expect_ok(t, &base.catalog, user, &cand, 2), "override")
	defer load_result_destroy(&cand)
	evaluate_all(t, &cand.catalog, context.allocator)
	rect := get(&cand.catalog, "flowchart/rect")
	testing.expect_value(t, rect.default_size, [2]f64{300, 40})
	testing.expect_value(t, len(rect.ports), 0)
}

@(test)
fourth_operand_must_be_known :: proc(t: ^testing.T) {
	// Operands beyond the three the evaluator reads are still validated.
	text := `{"k":"shape","v":1,"id":"g/calc","name":"Calc","defaultSize":[160,100],"gdLst":[{"name":"d","op":"max","args":[1,2,3,"unused4"]}],"pathLst":[{"cmds":[]}]}`
	expect_fail(t, nil, text, 1, "gdLst", "unknown or forward guide reference unused4")
}

@(test)
guide_driven_coordinates_checked :: proc(t: ^testing.T) {
	// Fourth (extra) operands are retained and validated like any other.
	text := `{"k":"shape","v":1,"id":"g/calc","name":"Calc","defaultSize":[160,100],"avLst":[{"name":"adj","val":50}],"gdLst":[{"name":"a","op":"val","args":["wd2"]},{"name":"b","op":"+-","args":["a",3,1]},{"name":"c","op":"*/","args":["w","adj",100]},{"name":"d","op":"max","args":["a","c",0,"hd2"]}],"pathLst":[{"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"lnTo","x":"b","y":"c"},{"op":"lnTo","x":"d","y":"nothing"}]}]}`
	res: Load_Result
	testing.expect(t, expect_ok(t, nil, text, &res, 1), "guide shape")
	defer load_result_destroy(&res)
	def := get(&res.catalog, "g/calc")
	testing.expect_value(t, len(def.gd_lst), 4)
	testing.expect_value(t, len(def.gd_lst[3].args), 4)
	testing.expect_value(t, def.gd_lst[1].op, dg.Guide_Op.Add_Sub)
	testing.expect_value(t, def.gd_lst[2].op, dg.Guide_Op.Mul_Div)

	es: dg.Eval_Scratch
	dg.eval_scratch_init(&es, context.allocator)
	defer dg.eval_scratch_destroy(&es)
	el := dg.Element {
		shape = def.id,
		w     = 160,
		h     = 100,
	}
	ev: dg.Evaluated_Shape
	testing.expect_value(t, dg.evaluate_shape(def, &el, &es, &ev, context.allocator, .Local_Only), dg.Status.Ok)
	// w = 16000: a = 8000, b = 8002, c = 16000 * 50 / 100 = 8000, d = max(a, c, 0) = 8000;
	// the unchecked reference "nothing" evaluates to zero. Fixed units are scaled by 0.01.
	cmds := ev.local_paths[0].cmds
	testing.expect(t, near(cmds[1].p.x, 80.02) && near(cmds[1].p.y, 80.0), "b, c")
	testing.expect(t, near(cmds[2].p.x, 80.0) && near(cmds[2].p.y, 0.0), "d, unknown name")
	dg.evaluated_shape_destroy(&ev)

	// An element override replaces the declared adjustment (c = 16000 * 25 / 100).
	adj := []dg.Adj_Entry{{name = "adj", value = 25}}
	el.adj = adj
	testing.expect_value(t, dg.evaluate_shape(def, &el, &es, &ev, context.allocator, .Local_Only), dg.Status.Ok)
	testing.expect(t, near(ev.local_paths[0].cmds[1].p.y, 40.0), "overridden adjustment")
	dg.evaluated_shape_destroy(&ev)
}

@(test)
shadowing_and_duplicate_names_follow_newest_binding :: proc(t: ^testing.T) {
	// Duplicate adjustment names and a guide shadowing a built-in: the newest binding wins.
	text := `{"k":"shape","v":1,"id":"g/sh","name":"S","defaultSize":[100,100],"avLst":[{"name":"adj","val":1},{"name":"adj","val":2}],"gdLst":[{"name":"w","op":"val","args":[500]},{"name":"p","op":"+-","args":["w","adj",0]}],"pathLst":[{"cmds":[{"op":"moveTo","x":"p","y":0}]}]}`
	res: Load_Result
	testing.expect(t, expect_ok(t, nil, text, &res, 1), "shadow shape")
	defer load_result_destroy(&res)
	def := get(&res.catalog, "g/sh")
	es: dg.Eval_Scratch
	dg.eval_scratch_init(&es, context.allocator)
	defer dg.eval_scratch_destroy(&es)
	el := dg.Element {
		shape = def.id,
		w     = 100,
		h     = 100,
	}
	ev: dg.Evaluated_Shape
	testing.expect_value(t, dg.evaluate_shape(def, &el, &es, &ev, context.allocator, .Local_Only), dg.Status.Ok)
	// w is rebound to 500 by the guide; adj resolves to its newest declared value (2).
	testing.expect(t, near(ev.local_paths[0].cmds[0].p.x, (500.0 + 2.0) * 0.01), "newest binding")
	dg.evaluated_shape_destroy(&ev)
}

@(test)
synthetic_curves_arcs_and_both_handle_kinds :: proc(t: ^testing.T) {
	text := `{"k":"shape","v":1,"id":"c/all","name":"All","defaultSize":[80,60],"avLst":[{"name":"adj","val":50000},{"name":"ang","val":2700000}],"gdLst":[{"name":"q","op":"sin","args":[1000,"ang"]}],"ahLst":[{"kind":"xy","gdRefX":"adj","x":"q","y":"vc","minX":"w","maxX":0},{"kind":"polar","gdRefR":"adj","gdRefAng":"ang","cx":"hc","cy":"vc","r":"adj","ang":"ang","minAng":0,"maxAng":21600000}],"textRect":{"l":"w","t":"h","r":0,"b":0},"labelSlots":[{"id":"top","rect":{"l":"w","t":0,"r":0,"b":"vc"}}],"ports":[{"id":"p","x":"hc","y":"vc","dir":5400000,"span":{"x1":"w","y1":"h","x2":0,"y2":0}}],"pathLst":[{"w":200,"h":100,"cmds":[{"op":"moveTo","x":0,"y":50},{"op":"arcTo","wR":100,"hR":50,"stAng":10800000,"swAng":-5400000},{"op":"quadBezTo","cx":100,"cy":0,"x":200,"y":50},{"op":"cubicBezTo","c1x":150,"c1y":120,"c2x":50,"c2y":-20,"x":0,"y":50},{"op":"close"}]},{"fill":"lighten","stroke":false,"cmds":[{"op":"moveTo","x":"w","y":"h"},{"op":"lnTo","x":0,"y":0}]}]}`
	res: Load_Result
	testing.expect(t, expect_ok(t, nil, text, &res, 1), "synthetic shape")
	defer load_result_destroy(&res)
	def := get(&res.catalog, "c/all")
	testing.expect_value(t, len(def.ah_lst), 2)
	_, is_xy := def.ah_lst[0].(dg.Xy_Handle)
	_, is_polar := def.ah_lst[1].(dg.Polar_Handle)
	testing.expect(t, is_xy && is_polar, "both handle kinds")
	evaluate_all(t, &res.catalog, context.allocator)
	// A reversed text rectangle (l > r, t > b) keeps an ordered box.
	es: dg.Eval_Scratch
	dg.eval_scratch_init(&es, context.allocator)
	defer dg.eval_scratch_destroy(&es)
	el := dg.Element {
		shape = def.id,
		w     = 80,
		h     = 60,
	}
	ev: dg.Evaluated_Shape
	testing.expect_value(t, dg.evaluate_shape(def, &el, &es, &ev, context.allocator, .Full), dg.Status.Ok)
	testing.expect(t, len(ev.text_rects) >= 1, "text rectangles")
	dg.evaluated_shape_destroy(&ev)
}

@(test)
guide_validation_core :: proc(t: ^testing.T) {
	// Token table: 17 operators, exact and case sensitive.
	testing.expect_value(t, len(OP_TOKENS), 17)
	for e in OP_TOKENS {
		op, ok := parse_op(e.token)
		testing.expect(t, ok && op == e.op, "token parses")
		testing.expect_value(t, op_token(op), e.token)
	}
	near_misses := [?]string{"", " abs", "abs ", "Abs", "ABS", "*", "/*", "+", "-+", "+*", "?", ":?", "sqrt2", "VAL", "val\n", "mod ", "at", "cat", "sat", "pin1"}
	for m in near_misses {
		_, ok := parse_op(m)
		testing.expect(t, !ok, fmt.tprintf("near miss %q is unknown", m))
	}

	set: Name_Set
	set.items = make([dynamic]string, 0, 8, context.allocator)
	defer delete(set.items)
	// All 41 built-ins are valid operands.
	for b in dg.BUILTIN_NAMES {
		clear(&set.items)
		args := []dg.Coord{dg.coord_var(b)}
		fault, _ := validate_guides(&set, nil, []Raw_Guide{{name = "g", op = "val", args = args}})
		testing.expect_value(t, fault, Guide_Fault.None)
	}
	// Forward, self and unknown references; the operator is checked before the operands.
	check :: proc(set: ^Name_Set, adj: []string, guides: []Raw_Guide) -> (Guide_Fault, string) {
		clear(&set.items)
		return validate_guides(set, adj, guides)
	}
	f1, n1 := check(&set, nil, []Raw_Guide{{name = "a", op = "val", args = []dg.Coord{dg.coord_var("a")}}})
	testing.expect_value(t, f1, Guide_Fault.Unknown_Or_Forward_Reference)
	testing.expect_value(t, n1, "a")
	f2, n2 := check(
		&set,
		nil,
		[]Raw_Guide{{name = "a", op = "val", args = []dg.Coord{dg.coord_var("later")}}, {name = "later", op = "val", args = nil}},
	)
	testing.expect_value(t, f2, Guide_Fault.Unknown_Or_Forward_Reference)
	testing.expect_value(t, n2, "later")
	f3, n3 := check(&set, nil, []Raw_Guide{{name = "a", op = "zz", args = []dg.Coord{dg.coord_var("nope")}}})
	testing.expect_value(t, f3, Guide_Fault.Unknown_Op)
	testing.expect_value(t, n3, "zz")
	// Every variable operand is checked, not only the first three.
	f4, n4 := check(
		&set,
		nil,
		[]Raw_Guide{{name = "a", op = "val", args = []dg.Coord{dg.coord_lit(1), dg.coord_lit(2), dg.coord_lit(3), dg.coord_var("late")}}},
	)
	testing.expect_value(t, f4, Guide_Fault.Unknown_Or_Forward_Reference)
	testing.expect_value(t, n4, "late")
	// A numeric-looking string is a variable, a literal is not.
	f5, _ := check(&set, nil, []Raw_Guide{{name = "a", op = "val", args = []dg.Coord{dg.coord_var("5")}}})
	testing.expect_value(t, f5, Guide_Fault.Unknown_Or_Forward_Reference)
	f6, _ := check(&set, nil, []Raw_Guide{{name = "a", op = "val", args = []dg.Coord{dg.coord_lit(5)}}})
	testing.expect_value(t, f6, Guide_Fault.None)
	// Shadowing, repeated names, adjustment names and earlier same-name bindings are fine.
	f7, _ := check(
		&set,
		[]string{"adj", "adj"},
		[]Raw_Guide {
			{name = "w", op = "val", args = []dg.Coord{dg.coord_var("w")}},
			{name = "w", op = "+-", args = []dg.Coord{dg.coord_var("w"), dg.coord_var("adj"), dg.coord_lit(0)}},
			{name = "adj", op = "val", args = []dg.Coord{dg.coord_var("adj")}},
		},
	)
	testing.expect_value(t, f7, Guide_Fault.None)
	testing.expect_value(t, len(set.items), 41 + 1) // built-ins plus adj; guides w and adj repeat existing names
	testing.expect(t, name_set_contains(&set, "adj"), "adj in final set")
	testing.expect(t, name_set_contains(&set, "7cd8"), "builtin in final set")
	// No arguments and zero arity are accepted.
	f8, _ := check(&set, nil, []Raw_Guide{{name = "z", op = "?:", args = nil}})
	testing.expect_value(t, f8, Guide_Fault.None)
	// Handle references check against the final set only.
	handles := []dg.Adjust_Handle{dg.Xy_Handle{x = dg.coord_var("z"), y = dg.coord_lit(0), max_y = dg.coord_var("missing")}}
	name, bad := first_unknown_handle_ref(&set, handles)
	testing.expect(t, bad, "unknown handle reference")
	testing.expect_value(t, name, "missing")
	ok_handles := []dg.Adjust_Handle{dg.Polar_Handle{cx = dg.coord_var("z"), cy = dg.coord_lit(1), r = dg.coord_var("hc"), ang = dg.coord_lit(0)}}
	_, bad2 := first_unknown_handle_ref(&set, ok_handles)
	testing.expect(t, !bad2, "known handle references")
}
