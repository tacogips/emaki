// flowchart_contract_test.odin: the bundled flowchart asset contract of the Rust
// `tests/flowchart_library.rs`, checked against the embedded asset through the real loader
// and the real dg evaluator. Expected values come from the Rust test, not from this package.
#+test
package emaki_diagram_catalog

import dg "../diagram"
import "core:strings"
import "core:testing"

@(private = "file")
LIBRARY :: #load("assets/flowchart.shapes.jsonl", string)

@(private = "file")
has_handles :: proc(id: string) -> bool {
	switch id {
	case "rounded-rect", "parallelogram", "cylinder", "hexagon", "triangle", "arrow":
		return true
	}
	return false
}

@(test)
bundled_shapes_load_and_evaluate :: proc(t: ^testing.T) {
	res: Load_Result
	testing.expect(t, load_builtin(&res, context.allocator), "builtin")
	defer load_result_destroy(&res)
	cat := &res.catalog
	testing.expect_value(t, catalog_len(cat), 11)

	sizes := [3][2]f64{{0, 0}, {40, 40}, {300, 120}} // zero selects the default size
	for short in BUILTIN_IDS {
		id := short
		def := get(cat, id)
		testing.expect(t, def != nil, "required shape")
		if def == nil {continue}
		testing.expect(t, len(def.ports) >= 3, id)
		for p, i in def.ports {
			for q in def.ports[i + 1:] {
				testing.expect(t, p.id != q.id, "port ids are unique")
			}
		}
		short_id := strings.trim_prefix(id, "flowchart/")
		if has_handles(short_id) {
			testing.expect(t, len(def.ah_lst) > 0, id)
		}
		tr, has_tr := def.text_rect.?
		testing.expect(t, has_tr, "text rect present")
		_ = tr

		for size in sizes {
			el := dg.Element {
				shape = def.id,
				w     = size[0] == 0 ? def.default_size[0] : size[0],
				h     = size[1] == 0 ? def.default_size[1] : size[1],
			}
			es: dg.Eval_Scratch
			dg.eval_scratch_init(&es, context.allocator)
			ev: dg.Evaluated_Shape
			st := dg.evaluate_shape(def, &el, &es, &ev, context.allocator, .Full)
			testing.expect_value(t, st, dg.Status.Ok)
			if st == .Ok {
				testing.expect(t, !ev.missing_shape, "no missing-shape fallback")
				testing.expect_value(t, len(ev.ports), len(def.ports))
				testing.expect_value(t, len(ev.handles), len(def.ah_lst))
				testing.expect(t, len(ev.text_rects) >= 1, "text rect evaluated")
				for r in ev.text_rects {
					testing.expect(t, r.aabb.min_x < r.aabb.max_x && r.aabb.min_y < r.aabb.max_y, id)
				}
				if short_id == "rounded-rect" {
					for p in ev.ports {
						testing.expect(t, p.has_span, "inset span on every port")
					}
				}
				dg.evaluated_shape_destroy(&ev)
			}
			dg.eval_scratch_destroy(&es)
		}
	}

	// The rounded-rect port spans are inset by the corner radius on both ends. The endpoints
	// are resolved through dg.resolve_endpoint at pos 0 and 1 and compared with an
	// independently computed radius, min(w, h) * 16667 / 100000 from the asset's adj value.
	rr := get(cat, "flowchart/rounded-rect")
	for p in rr.ports {
		_, ok := p.span.?
		testing.expect(t, ok, "rounded-rect port span")
	}
	ox, oy := 10.0, 20.0
	for size in sizes {
		w := size[0] == 0 ? rr.default_size[0] : size[0]
		h := size[1] == 0 ? rr.default_size[1] : size[1]
		radius := min(w, h) * 16667.0 / 100000.0
		doc := dg.Diagram_Doc {
			elements = []dg.Element{{id = "e", shape = rr.id, x = ox, y = oy, w = w, h = h}},
		}
		es: dg.Eval_Scratch
		dg.eval_scratch_init(&es, context.allocator)
		defer dg.eval_scratch_destroy(&es)
		// Each case is the port, the expected point at pos 0 and the expected point at pos 1.
		Case :: struct {
			port:   string,
			at0:    [2]f64,
			at1:    [2]f64,
		}
		cases := [4]Case {
			{"n", {ox + radius, oy}, {ox + w - radius, oy}},
			{"s", {ox + radius, oy + h}, {ox + w - radius, oy + h}},
			{"w", {ox, oy + radius}, {ox, oy + h - radius}},
			{"e", {ox + w, oy + radius}, {ox + w, oy + h - radius}},
		}
		for c in cases {
			for pos, k in ([2]f64{0.0, 1.0}) {
				want := k == 0 ? c.at0 : c.at1
				r, st := dg.resolve_endpoint(&doc, &cat.dg_catalog, dg.Attached_Endpoint{el = "e", port = c.port, pos = pos}, &es)
				testing.expect_value(t, st, dg.Status.Ok)
				testing.expect(t, r.warning.kind == .None, c.port)
				// World coordinates are quantized to 1/100 of a unit.
				testing.expectf(t, abs(r.pt.x - want.x) < 0.0101 && abs(r.pt.y - want.y) < 0.0101, "port %s pos %v size %vx%v got %v want %v", c.port, pos, w, h, r.pt, want)
			}
		}
	}

	// The cylinder keeps one filled stroked path and one unfilled stroked path.
	cyl := get(cat, "flowchart/cylinder")
	filled, outline := false, false
	for p in cyl.path_lst {
		if p.fill == .Norm && !p.no_stroke {filled = true}
		if p.fill == .None && !p.no_stroke {outline = true}
	}
	testing.expect(t, filled, "cylinder filled stroked path")
	testing.expect(t, outline, "cylinder unfilled stroked path")
}

// A coordinate resolves when it is a literal, an adjustment or guide name, or a built-in
// variable. dg.coord_value maps every other name to zero, so the Rust unknown-variable panic
// needs this explicit check.
@(private = "file")
coord_resolves :: proc(def: ^dg.Shape_Def, c: dg.Coord) -> bool {
	if !c.is_var {return true}
	for a in def.av_lst {
		if a.name == c.name {return true}
	}
	for g in def.gd_lst {
		if g.name == c.name {return true}
	}
	_, ok := dg.builtin_var(c.name, 10000, 10000)
	return ok
}

@(private = "file")
maybe_resolves :: proc(def: ^dg.Shape_Def, c: Maybe(dg.Coord)) -> bool {
	v, ok := c.?
	return !ok || coord_resolves(def, v)
}

@(test)
bundled_shape_expressions_all_resolve :: proc(t: ^testing.T) {
	res: Load_Result
	testing.expect(t, load_builtin(&res, context.allocator), "builtin")
	defer load_result_destroy(&res)
	for id in BUILTIN_IDS {
		def := get(&res.catalog, id)
		if def == nil {
			testing.expect(t, false, id)
			continue
		}
		good := true
		for g in def.gd_lst {
			for a in g.args {good &&= coord_resolves(def, a)}
		}
		tr, _ := def.text_rect.?
		good &&= coord_resolves(def, tr.l) && coord_resolves(def, tr.t) && coord_resolves(def, tr.r) && coord_resolves(def, tr.b)
		for s in def.label_slots {
			r := s.rect
			good &&= coord_resolves(def, r.l) && coord_resolves(def, r.t) && coord_resolves(def, r.r) && coord_resolves(def, r.b)
		}
		for p in def.ports {
			good &&= coord_resolves(def, p.x) && coord_resolves(def, p.y) && maybe_resolves(def, p.dir)
			if sp, has := p.span.?; has {
				good &&= coord_resolves(def, sp.x1) && coord_resolves(def, sp.y1) && coord_resolves(def, sp.x2) && coord_resolves(def, sp.y2)
			}
		}
		for h in def.ah_lst {
			switch hh in h {
			case dg.Xy_Handle:
				good &&= coord_resolves(def, hh.x) && coord_resolves(def, hh.y)
				good &&= maybe_resolves(def, hh.min_x) && maybe_resolves(def, hh.max_x)
				good &&= maybe_resolves(def, hh.min_y) && maybe_resolves(def, hh.max_y)
			case dg.Polar_Handle:
				good &&= coord_resolves(def, hh.cx) && coord_resolves(def, hh.cy)
				good &&= coord_resolves(def, hh.r) && coord_resolves(def, hh.ang)
				good &&= maybe_resolves(def, hh.min_r) && maybe_resolves(def, hh.max_r)
				good &&= maybe_resolves(def, hh.min_ang) && maybe_resolves(def, hh.max_ang)
			}
		}
		for path in def.path_lst {
			for cmd in path.cmds {
				for c in cmd.c {good &&= coord_resolves(def, c)}
			}
		}
		testing.expectf(t, good, "%s has an unresolved variable", id)
	}

	// The checker rejects an unknown name and accepts a built-in.
	probe := dg.Shape_Def{}
	testing.expect(t, !coord_resolves(&probe, dg.coord_var("nope_not_a_var")), "unknown name is rejected")
	testing.expect(t, coord_resolves(&probe, dg.coord_var("w")), "built-in w resolves")
}

@(test)
custom_file_can_be_reloaded :: proc(t: ^testing.T) {
	base: Load_Result
	testing.expect(t, load_builtin(&base, context.allocator), "builtin")
	defer load_result_destroy(&base)

	line: string
	rest := LIBRARY
	for l in strings.split_lines_iterator(&rest) {
		if strings.contains(l, `"id":"flowchart/rect"`) {
			line = l
			break
		}
	}
	testing.expect(t, len(line) > 0, "rectangle row")
	custom, _ := strings.replace_all(line, "flowchart/rect", "custom/badge", context.allocator)
	defer delete(custom)

	cand: Load_Result
	testing.expect(t, expect_ok(t, &base.catalog, custom, &cand, 1), "reload")
	defer load_result_destroy(&cand)
	testing.expect(t, get(&cand.catalog, "custom/badge") != nil, "custom shape")
	testing.expect_value(t, catalog_len(&cand.catalog), 12)
	// The base snapshot is unchanged by the merge.
	testing.expect(t, get(&base.catalog, "custom/badge") == nil, "base untouched")
	testing.expect_value(t, catalog_len(&base.catalog), 11)
}
