// eval.odin: evaluation of shape geometry (eval.rs): guide environment, local and world
// paths, flattened contours, ports, adjustment handles, text rectangles, element bounds and the
// adjustment-handle inverse.
//
// Ownership. An Evaluated_Shape owns its arrays (allocator given at evaluate time) and
// borrows strings (port IDs, slot IDs) from the Shape_Def. evaluated_shape_destroy frees it.
// Evaluation never leaves a partial result: on failure the output is destroyed and
// .Out_Of_Memory is returned. Eval_Scratch holds the guide environment and is reused across
// calls (its growth is amortized; after warm-up evaluation does not allocate for it).
package diagram

import "core:math"
import "core:mem"

Env_Var :: struct {
	name:  string,
	value: i64,
}

Eval_Scratch :: struct {
	allocator: mem.Allocator,
	vars:      [dynamic]Env_Var,
}

eval_scratch_init :: proc(s: ^Eval_Scratch, allocator: mem.Allocator) {
	s.allocator = allocator
	s.vars, _ = make([dynamic]Env_Var, 0, 0, allocator)
}

eval_scratch_destroy :: proc(s: ^Eval_Scratch) {
	delete(s.vars)
	s^ = Eval_Scratch{}
}

// Names resolve against earlier environment entries (latest wins), then the 41 built-ins,
// then zero.
coord_value :: proc "contextless" (c: Coord, vars: []Env_Var, w100, h100: i64) -> i64 {
	if !c.is_var {return c.lit}
	for i := len(vars) - 1; i >= 0; i -= 1 {
		if vars[i].name == c.name {return vars[i].value}
	}
	if v, ok := builtin_var(c.name, w100, h100); ok {return v}
	return 0
}

// Rebuilds s.vars for (def, el): declared adjustment defaults overridden by matching element
// values, then ordered guides.
env_build :: proc(s: ^Eval_Scratch, def: ^Shape_Def, el: ^Element) -> Status {
	clear(&s.vars)
	if reserve(&s.vars, len(def.av_lst) + len(def.gd_lst)) != nil {return .Out_Of_Memory}
	w100 := fp100(el.w)
	h100 := fp100(el.h)
	for av in def.av_lst {
		v := av.val
		if o, ok := adj_find(el.adj, av.name); ok {v = o}
		append(&s.vars, Env_Var{av.name, v})
	}
	for g in def.gd_lst {
		args: [3]i64
		for i in 0 ..< 3 {
			if i < len(g.args) {args[i] = coord_value(g.args[i], s.vars[:], w100, h100)}
		}
		append(&s.vars, Env_Var{g.name, eval_op(g.op, args[0], args[1], args[2])})
	}
	return .Ok
}

// ---------------------------------------------------------------------------------------
// Element transform and bounds.
// ---------------------------------------------------------------------------------------

// Local (x, y) to world: subtract half size, reflect, rotate by degrees, add the center.
element_world :: proc "contextless" (el: ^Element, x, y: f64) -> (f64, f64) {
	lx := x - el.w / 2.0
	ly := y - el.h / 2.0
	if el.flip_x {lx = -lx}
	if el.flip_y {ly = -ly}
	rad := to_radians(el.rot)
	s := math.sin(rad)
	c := math.cos(rad)
	return el.x + el.w / 2.0 + lx * c - ly * s, el.y + el.h / 2.0 + lx * s + ly * c
}

// Extrema of the four transformed corners (fallback: the unrotated xywh box on invalid points),
// expanded by half the non-negative stroke width.
element_world_aabb :: proc "contextless" (el: ^Element, stroke_width: f64) -> World_Rect {
	pts: [4][2]f64
	pts[0].x, pts[0].y = element_world(el, 0, 0)
	pts[1].x, pts[1].y = element_world(el, el.w, 0)
	pts[2].x, pts[2].y = element_world(el, el.w, el.h)
	pts[3].x, pts[3].y = element_world(el, 0, el.h)
	r, ok := rect_from_points(pts[:])
	if !ok {r = rect_from_xywh(el.x, el.y, el.w, el.h)}
	return rect_expand(r, rmax(stroke_width, 0.0) / 2.0)
}

element_rot60k :: #force_inline proc "contextless" (el: ^Element) -> i64 {
	return sat_i64(round_half_away(el.rot * 60000.0))
}

// ---------------------------------------------------------------------------------------
// Evaluated geometry.
// ---------------------------------------------------------------------------------------

Eval_Cmd_Kind :: enum u8 {
	Move_To,
	Line_To,
	Quad_To,
	Cubic_To,
	Arc_To,
	Close,
}

// p: endpoint of every drawing command (arc end). c1: quad control or cubic first control;
// c2: cubic second control. Arc fields: radii, center, start_rad, sweep_rad.
Eval_Cmd :: struct {
	kind:      Eval_Cmd_Kind,
	p:         [2]f64,
	c1, c2:    [2]f64,
	radii:     [2]f64,
	center:    [2]f64,
	start_rad: f64,
	sweep_rad: f64,
}

Contour :: struct {
	start, count: int, // range in Evaluated_Path.points
	closed:       bool,
}

Evaluated_Path :: struct {
	fill:     Path_Fill,
	stroke:   bool,
	cmds:     [dynamic]Eval_Cmd,
	// Local paths only: flattened once, reused by every hit test.
	points:   [dynamic][2]f64,
	contours: [dynamic]Contour,
}

Evaluated_Port :: struct {
	id:                       string, // borrowed from the shape
	local_x, local_y:         f64,
	world_x, world_y:         f64,
	dir_deg:                  f64,
	has_span:                 bool,
}

Evaluated_Handle :: struct {
	index:            int,
	world_x, world_y: f64,
}

Evaluated_Text_Rect :: struct {
	slot:                 string, // borrowed from the shape, or "main"
	center_x, center_y:   f64,
	aabb:                 World_Rect,
}

Eval_Mode :: enum u8 {
	Full, // world paths, ports, handles, text rectangles
	Local_Only, // local paths and contours only (what hit testing needs)
}

Evaluated_Shape :: struct {
	allocator:     mem.Allocator,
	paths:         [dynamic]Evaluated_Path,
	local_paths:   [dynamic]Evaluated_Path,
	ports:         [dynamic]Evaluated_Port,
	handles:       [dynamic]Evaluated_Handle,
	text_rects:    [dynamic]Evaluated_Text_Rect,
	world_aabb:    World_Rect,
	missing_shape: bool,
}

evaluated_shape_init :: proc(e: ^Evaluated_Shape, allocator: mem.Allocator) {
	e^ = Evaluated_Shape{}
	e.allocator = allocator
	e.paths, _ = make([dynamic]Evaluated_Path, 0, 0, allocator)
	e.local_paths, _ = make([dynamic]Evaluated_Path, 0, 0, allocator)
	e.ports, _ = make([dynamic]Evaluated_Port, 0, 0, allocator)
	e.handles, _ = make([dynamic]Evaluated_Handle, 0, 0, allocator)
	e.text_rects, _ = make([dynamic]Evaluated_Text_Rect, 0, 0, allocator)
}

@(private = "file")
path_free :: proc(p: ^Evaluated_Path) {
	delete(p.cmds)
	delete(p.points)
	delete(p.contours)
}

evaluated_shape_destroy :: proc(e: ^Evaluated_Shape) {
	for &p in e.paths {
		path_free(&p)
	}
	for &p in e.local_paths {
		path_free(&p)
	}
	delete(e.paths)
	delete(e.local_paths)
	delete(e.ports)
	delete(e.handles)
	delete(e.text_rects)
	e^ = Evaluated_Shape{}
}

@(private = "file")
path_init :: proc(p: ^Evaluated_Path, fill: Path_Fill, stroke: bool, allocator: mem.Allocator) {
	p^ = Evaluated_Path{}
	p.fill = fill
	p.stroke = stroke
	p.cmds, _ = make([dynamic]Eval_Cmd, 0, 0, allocator)
	p.points, _ = make([dynamic][2]f64, 0, 0, allocator)
	p.contours, _ = make([dynamic]Contour, 0, 0, allocator)
}

@(private = "file")
push_cmd :: proc(a: ^[dynamic]Eval_Cmd, c: Eval_Cmd, ok: ^bool) {
	if !ok^ {return}
	if _, err := append(a, c); err != nil {ok^ = false}
}

@(private = "file")
push_pt :: proc(a: ^[dynamic][2]f64, p: [2]f64, ok: ^bool) {
	if !ok^ {return}
	if _, err := append(a, p); err != nil {ok^ = false}
}

@(private = "file")
push_contour :: proc(a: ^[dynamic]Contour, c: Contour, ok: ^bool) {
	if !ok^ {return}
	if _, err := append(a, c); err != nil {ok^ = false}
}

// Number of line samples for an arc: ceil(16 * |sweep| / (pi/2)) clamped to [1, 4096].
arc_samples :: proc "contextless" (sweep_rad: f64) -> int {
	n := sat_count(math.ceil(abs(sweep_rad) / (math.PI / 2.0) * 16.0))
	if n < 1 {n = 1}
	if n > 4096 {n = 4096}
	return int(n)
}

// Flattens commands into contours: Move flushes an open contour, Close flushes a closed one and
// trailing points stay open. 16 equal parameter steps per Bezier. Returns false on allocation
// failure (the arrays are then partially filled and must be discarded).
flatten_cmds :: proc(cmds: []Eval_Cmd, pts: ^[dynamic][2]f64, cons: ^[dynamic]Contour) -> bool {
	ok := true
	cur := [2]f64{0, 0}
	start := len(pts)
	for c in cmds {
		switch c.kind {
		case .Move_To:
			if len(pts) > start {
				push_contour(cons, Contour{start, len(pts) - start, false}, &ok)
				start = len(pts)
			}
			cur = c.p
			push_pt(pts, cur, &ok)
		case .Line_To:
			cur = c.p
			push_pt(pts, cur, &ok)
		case .Quad_To:
			p := cur
			for i in 1 ..= 16 {
				t := f64(i) / 16.0
				u := 1.0 - t
				push_pt(
					pts,
					[2]f64 {
						u * u * p.x + 2.0 * u * t * c.c1.x + t * t * c.p.x,
						u * u * p.y + 2.0 * u * t * c.c1.y + t * t * c.p.y,
					},
					&ok,
				)
			}
			cur = c.p
		case .Cubic_To:
			p := cur
			for i in 1 ..= 16 {
				t := f64(i) / 16.0
				u := 1.0 - t
				push_pt(
					pts,
					[2]f64 {
						u * u * u * p.x + 3.0 * u * u * t * c.c1.x + 3.0 * u * t * t * c.c2.x + t * t * t * c.p.x,
						u * u * u * p.y + 3.0 * u * u * t * c.c1.y + 3.0 * u * t * t * c.c2.y + t * t * t * c.p.y,
					},
					&ok,
				)
			}
			cur = c.p
		case .Arc_To:
			n := arc_samples(c.sweep_rad)
			for i in 1 ..= n {
				a := c.start_rad + c.sweep_rad * f64(i) / f64(n)
				push_pt(pts, [2]f64{c.center.x + c.radii.x * math.cos(a), c.center.y + c.radii.y * math.sin(a)}, &ok)
			}
			cur = c.p
		case .Close:
			if len(pts) > start {
				cur = pts[start]
				push_contour(cons, Contour{start, len(pts) - start, true}, &ok)
				start = len(pts)
			}
		}
		if !ok {return false}
	}
	if len(pts) > start {
		push_contour(cons, Contour{start, len(pts) - start, false}, &ok)
	}
	return ok
}

@(private = "file")
text_rect_eval :: proc(slot: string, rect: Text_Rect_Def, vars: []Env_Var, el: ^Element, w100, h100: i64) -> Evaluated_Text_Rect {
	l := f64(coord_value(rect.l, vars, w100, h100)) / 100.0
	t := f64(coord_value(rect.t, vars, w100, h100)) / 100.0
	r := f64(coord_value(rect.r, vars, w100, h100)) / 100.0
	b := f64(coord_value(rect.b, vars, w100, h100)) / 100.0
	cx, cy := element_world(el, (l + r) / 2.0, (t + b) / 2.0)
	pts: [4][2]f64
	pts[0].x, pts[0].y = element_world(el, l, t)
	pts[1].x, pts[1].y = element_world(el, r, t)
	pts[2].x, pts[2].y = element_world(el, r, b)
	pts[3].x, pts[3].y = element_world(el, l, b)
	box, ok := rect_from_points(pts[:])
	if !ok {box = rect_from_xywh(el.x, el.y, el.w, el.h)}
	return Evaluated_Text_Rect{slot, cx, cy, box}
}

@(private = "file")
map_cmd_to_world :: proc(el: ^Element, c: Eval_Cmd) -> Eval_Cmd {
	m := c
	switch c.kind {
	case .Move_To, .Line_To:
		m.p.x, m.p.y = element_world(el, c.p.x, c.p.y)
	case .Quad_To:
		m.c1.x, m.c1.y = element_world(el, c.c1.x, c.c1.y)
		m.p.x, m.p.y = element_world(el, c.p.x, c.p.y)
	case .Cubic_To:
		m.c1.x, m.c1.y = element_world(el, c.c1.x, c.c1.y)
		m.c2.x, m.c2.y = element_world(el, c.c2.x, c.c2.y)
		m.p.x, m.p.y = element_world(el, c.p.x, c.p.y)
	case .Arc_To, .Close:
	}
	return m
}

// World commands of one local path: controls and endpoints are transformed, arcs become
// sampled lines, Close is kept.
@(private = "file")
world_path_build :: proc(el: ^Element, local: ^Evaluated_Path, out: ^Evaluated_Path) -> bool {
	ok := true
	for c in local.cmds {
		if c.kind == .Arc_To {
			n := arc_samples(c.sweep_rad)
			for i in 1 ..= n {
				a := c.start_rad + c.sweep_rad * f64(i) / f64(n)
				x := c.center.x + c.radii.x * math.cos(a)
				y := c.center.y + c.radii.y * math.sin(a)
				wx, wy := element_world(el, x, y)
				push_cmd(&out.cmds, Eval_Cmd{kind = .Line_To, p = {wx, wy}}, &ok)
			}
		} else {
			push_cmd(&out.cmds, map_cmd_to_world(el, c), &ok)
		}
		if !ok {return false}
	}
	return ok
}

// Evaluates `def` for `el`. `out` is initialized here and owned by the caller on .Ok; on
// failure it is already destroyed.
evaluate_shape :: proc(
	def: ^Shape_Def,
	el: ^Element,
	s: ^Eval_Scratch,
	out: ^Evaluated_Shape,
	allocator: mem.Allocator,
	mode := Eval_Mode.Full,
) -> Status {
	evaluated_shape_init(out, allocator)
	if env_build(s, def, el) != .Ok {
		evaluated_shape_destroy(out)
		return .Out_Of_Memory
	}
	vars := s.vars[:]
	w100 := fp100(el.w)
	h100 := fp100(el.h)
	val :: #force_inline proc "contextless" (c: Coord, vars: []Env_Var, w100, h100: i64) -> f64 {
		return f64(coord_value(c, vars, w100, h100))
	}
	ok := true
	if reserve(&out.local_paths, len(def.path_lst)) != nil {ok = false}
	for path in def.path_lst {
		if !ok {break}
		sx := 0.01
		sy := 0.01
		if w, has := path.w.?; has && w != 0 {sx = el.w / f64(w)}
		if h, has := path.h.?; has && h != 0 {sy = el.h / f64(h)}
		lp: Evaluated_Path
		path_init(&lp, path.fill, !path.no_stroke, allocator)
		cur := [2]f64{0, 0}
		start := cur
		for cmd in path.cmds {
			c := Eval_Cmd{}
			switch cmd.kind {
			case .Move_To:
				cur = {val(cmd.c[0], vars, w100, h100) * sx, val(cmd.c[1], vars, w100, h100) * sy}
				start = cur
				c = Eval_Cmd{kind = .Move_To, p = cur}
			case .Ln_To:
				cur = {val(cmd.c[0], vars, w100, h100) * sx, val(cmd.c[1], vars, w100, h100) * sy}
				c = Eval_Cmd{kind = .Line_To, p = cur}
			case .Quad_Bez_To:
				cur = {val(cmd.c[2], vars, w100, h100) * sx, val(cmd.c[3], vars, w100, h100) * sy}
				c = Eval_Cmd{kind = .Quad_To, p = cur, c1 = {val(cmd.c[0], vars, w100, h100) * sx, val(cmd.c[1], vars, w100, h100) * sy}}
			case .Cubic_Bez_To:
				cur = {val(cmd.c[4], vars, w100, h100) * sx, val(cmd.c[5], vars, w100, h100) * sy}
				c = Eval_Cmd {
					kind = .Cubic_To,
					p = cur,
					c1 = {val(cmd.c[0], vars, w100, h100) * sx, val(cmd.c[1], vars, w100, h100) * sy},
					c2 = {val(cmd.c[2], vars, w100, h100) * sx, val(cmd.c[3], vars, w100, h100) * sy},
				}
			case .Arc_To:
				rx := val(cmd.c[0], vars, w100, h100) * sx
				ry := val(cmd.c[1], vars, w100, h100) * sy
				a := to_radians(val(cmd.c[2], vars, w100, h100) / 60000.0)
				sweep := to_radians(val(cmd.c[3], vars, w100, h100) / 60000.0)
				center := [2]f64{cur.x - rx * math.cos(a), cur.y - ry * math.sin(a)}
				cur = {center.x + rx * math.cos(a + sweep), center.y + ry * math.sin(a + sweep)}
				c = Eval_Cmd {
					kind      = .Arc_To,
					p         = cur,
					radii     = {rx, ry},
					center    = center,
					start_rad = a,
					sweep_rad = sweep,
				}
			case .Close:
				cur = start
				c = Eval_Cmd{kind = .Close}
			}
			push_cmd(&lp.cmds, c, &ok)
			if !ok {break}
		}
		if ok {ok = flatten_cmds(lp.cmds[:], &lp.points, &lp.contours)}
		if !ok {
			path_free(&lp)
			break
		}
		append(&out.local_paths, lp) // capacity reserved
	}
	if !ok {
		evaluated_shape_destroy(out)
		return .Out_Of_Memory
	}
	out.world_aabb = element_world_aabb(el, 0.0)
	if mode == .Local_Only {return .Ok}

	// World paths.
	if reserve(&out.paths, len(out.local_paths)) != nil {ok = false}
	for i in 0 ..< len(out.local_paths) {
		if !ok {break}
		lp := &out.local_paths[i]
		wp: Evaluated_Path
		path_init(&wp, lp.fill, lp.stroke, allocator)
		if !world_path_build(el, lp, &wp) {
			path_free(&wp)
			ok = false
			break
		}
		append(&out.paths, wp)
	}
	// Ports.
	rot := element_rot60k(el)
	if ok && reserve(&out.ports, len(def.ports)) != nil {ok = false}
	if ok {
		for p in def.ports {
			px := coord_value(p.x, vars, w100, h100)
			py := coord_value(p.y, vars, w100, h100)
			// Preserve the i64 -> f64 -> i64 conversion of the evaluated port list.
			w := transform_port(fp100(el.x), fp100(el.y), w100, h100, rot, el.flip_x, el.flip_y, sat_i64(f64(px)), sat_i64(f64(py)))
			d: i64
			if dc, has := p.dir.?; has {d = coord_value(dc, vars, w100, h100)}
			_, has_span := p.span.?
			append(
				&out.ports,
				Evaluated_Port {
					id = p.id,
					local_x = f64(px) / 100.0,
					local_y = f64(py) / 100.0,
					world_x = f64(w.x) / 100.0,
					world_y = f64(w.y) / 100.0,
					dir_deg = f64(transform_dir(d, rot, el.flip_x, el.flip_y)) / 60000.0,
					has_span = has_span,
				},
			)
		}
	}
	// Handles.
	if ok && reserve(&out.handles, len(def.ah_lst)) != nil {ok = false}
	if ok {
		for h, index in def.ah_lst {
			x, y: f64
			switch hh in h {
			case Xy_Handle:
				x = val(hh.x, vars, w100, h100) / 100.0
				y = val(hh.y, vars, w100, h100) / 100.0
			case Polar_Handle:
				a := to_radians(val(hh.ang, vars, w100, h100) / 60000.0)
				x = val(hh.cx, vars, w100, h100) / 100.0 + val(hh.r, vars, w100, h100) / 100.0 * math.cos(a)
				y = val(hh.cy, vars, w100, h100) / 100.0 + val(hh.r, vars, w100, h100) / 100.0 * math.sin(a)
			}
			wx, wy := element_world(el, x, y)
			append(&out.handles, Evaluated_Handle{index, wx, wy})
		}
	}
	// Text rectangles: slots, or the single main rectangle when there are no slots.
	if ok {
		count := len(def.label_slots)
		tr, has_tr := def.text_rect.?
		if count == 0 && has_tr {count = 1}
		if reserve(&out.text_rects, count) != nil {ok = false}
		if ok {
			for slot in def.label_slots {
				append(&out.text_rects, text_rect_eval(slot.id, slot.rect, vars, el, w100, h100))
			}
			if len(def.label_slots) == 0 && has_tr {
				append(&out.text_rects, text_rect_eval("main", tr, vars, el, w100, h100))
			}
		}
	}
	if !ok {
		evaluated_shape_destroy(out)
		return .Out_Of_Memory
	}
	return .Ok
}

// Marked, closed, stroked, unfilled box with a main text box, no ports and no handles. Used
// when the catalog has no definition for the element's shape.
fallback_shape :: proc(el: ^Element, out: ^Evaluated_Shape, allocator: mem.Allocator, mode := Eval_Mode.Full) -> Status {
	evaluated_shape_init(out, allocator)
	out.missing_shape = true
	local: Evaluated_Path
	path_init(&local, .None, true, allocator)
	ok := true
	push_cmd(&local.cmds, Eval_Cmd{kind = .Move_To, p = {0, 0}}, &ok)
	push_cmd(&local.cmds, Eval_Cmd{kind = .Line_To, p = {el.w, 0}}, &ok)
	push_cmd(&local.cmds, Eval_Cmd{kind = .Line_To, p = {el.w, el.h}}, &ok)
	push_cmd(&local.cmds, Eval_Cmd{kind = .Line_To, p = {0, el.h}}, &ok)
	push_cmd(&local.cmds, Eval_Cmd{kind = .Close}, &ok)
	if ok {ok = flatten_cmds(local.cmds[:], &local.points, &local.contours)}
	if !ok {
		path_free(&local)
		evaluated_shape_destroy(out)
		return .Out_Of_Memory
	}
	aabb := element_world_aabb(el, 0.0)
	out.world_aabb = aabb
	if mode == .Local_Only {
		if _, err := append(&out.local_paths, local); err != nil {
			path_free(&local)
			evaluated_shape_destroy(out)
			return .Out_Of_Memory
		}
		return .Ok
	}
	wp: Evaluated_Path
	path_init(&wp, .None, true, allocator)
	if !world_path_build(el, &local, &wp) {
		path_free(&wp)
		path_free(&local)
		evaluated_shape_destroy(out)
		return .Out_Of_Memory
	}
	cx, cy := element_world(el, el.w / 2.0, el.h / 2.0)
	_, e1 := append(&out.local_paths, local)
	_, e2 := append(&out.paths, wp)
	_, e3 := append(&out.text_rects, Evaluated_Text_Rect{"main", cx, cy, aabb})
	if e1 != nil || e2 != nil || e3 != nil {
		// Whatever was appended is owned by `out`; free the rest by hand.
		if e1 != nil {path_free(&local)}
		if e2 != nil {path_free(&wp)}
		evaluated_shape_destroy(out)
		return .Out_Of_Memory
	}
	return .Ok
}

// ---------------------------------------------------------------------------------------
// Adjustment handle inverse (drag_adjust_handle).
// ---------------------------------------------------------------------------------------

// Sets name to value keeping the array sorted ascending by name bytes. False on allocation
// failure (the array is unchanged).
adj_set :: proc(arr: ^[dynamic]Adj_Entry, name: string, value: i64) -> bool {
	pos := len(arr^)
	for i in 0 ..< len(arr^) {
		c := str_cmp(arr^[i].name, name)
		if c == 0 {
			arr^[i].value = value
			return true
		}
		if c > 0 {
			pos = i
			break
		}
	}
	if _, err := append(arr, Adj_Entry{}); err != nil {return false}
	for i := len(arr^) - 1; i > pos; i -= 1 {
		arr^[i] = arr^[i - 1]
	}
	arr^[pos] = Adj_Entry{name, value}
	return true
}

@(private = "file")
Drag_Target :: struct {
	name:        Maybe(string),
	expr:        Coord,
	min, max:    Maybe(Coord),
	target:      f64,
	default_max: i64,
}

// Solves the handle's guide references for the world pointer (wx, wy). `result` must be an
// initialized dynamic array; it is cleared and receives the element's adjustments plus the
// solved ones, sorted by name. Reversed limits are swapped, endpoints clamp, monotone
// expressions (either direction) are bisected for at most 20 steps, returning the low bound.
// An unknown handle index leaves the adjustments intact. `allocator` backs a temporary probe.
drag_adjust_handle :: proc(
	def: ^Shape_Def,
	el: ^Element,
	handle_idx: int,
	wx, wy: f64,
	s: ^Eval_Scratch,
	result: ^[dynamic]Adj_Entry,
	allocator: mem.Allocator,
) -> Status {
	clear(result)
	for e in el.adj {
		if _, err := append(result, e); err != nil {return .Out_Of_Memory}
	}
	if handle_idx < 0 || handle_idx >= len(def.ah_lst) {return .Ok}
	px, py := inverse_transform_f64(el.x, el.y, el.w, el.h, el.rot, el.flip_x, el.flip_y, wx, wy)
	if env_build(s, def, el) != .Ok {return .Out_Of_Memory}
	w100 := fp100(el.w)
	h100 := fp100(el.h)
	targets: [2]Drag_Target
	switch h in def.ah_lst[handle_idx] {
	case Xy_Handle:
		targets[0] = Drag_Target{h.gd_ref_x, h.x, h.min_x, h.max_x, px * 100.0, 100000}
		targets[1] = Drag_Target{h.gd_ref_y, h.y, h.min_y, h.max_y, py * 100.0, 100000}
	case Polar_Handle:
		dx := px * 100.0 - f64(coord_value(h.cx, s.vars[:], w100, h100))
		dy := py * 100.0 - f64(coord_value(h.cy, s.vars[:], w100, h100))
		lo := 0.0
		hi := 21600000.0
		if c, ok := h.min_ang.?; ok {lo = f64(coord_value(c, s.vars[:], w100, h100))}
		if c, ok := h.max_ang.?; ok {hi = f64(coord_value(c, s.vars[:], w100, h100))}
		raw := to_degrees(math.atan2(dy, dx)) * 60000.0
		base := lo + rem_euclid_f64(raw - lo, 21600000.0)
		previous := base - 21600000.0
		distance :: proc "contextless" (a, lo, hi: f64) -> f64 {
			if a < lo {return lo - a}
			if a > hi {return a - hi}
			return 0.0
		}
		angle := base
		if distance(previous, lo, hi) < distance(base, lo, hi) {angle = previous}
		targets[0] = Drag_Target{h.gd_ref_r, h.r, h.min_r, h.max_r, hypot(dx, dy), 100000}
		targets[1] = Drag_Target{h.gd_ref_ang, h.ang, h.min_ang, h.max_ang, angle, 21600000}
	}

	probe, perr := make([dynamic]Adj_Entry, 0, len(result^) + 2, allocator)
	if perr != nil {return .Out_Of_Memory}
	defer delete(probe)
	for t in targets {
		name, has := t.name.?
		if !has {continue}
		clear(&probe)
		for e in result^ {
			if _, err := append(&probe, e); err != nil {return .Out_Of_Memory}
		}
		probe_el := el^
		probe_el.adj = probe[:]
		if env_build(s, def, &probe_el) != .Ok {return .Out_Of_Memory}
		lo := i64(0)
		hi := t.default_max
		if c, ok := t.min.?; ok {lo = coord_value(c, s.vars[:], w100, h100)}
		if c, ok := t.max.?; ok {hi = coord_value(c, s.vars[:], w100, h100)}
		if lo > hi {lo, hi = hi, lo}

		sample :: proc(
			v: i64,
			name: string,
			expr: Coord,
			def: ^Shape_Def,
			probe: ^[dynamic]Adj_Entry,
			probe_el: ^Element,
			s: ^Eval_Scratch,
			w100, h100: i64,
		) -> (
			f64,
			bool,
		) {
			if !adj_set(probe, name, v) {return 0, false}
			probe_el.adj = probe[:]
			if env_build(s, def, probe_el) != .Ok {return 0, false}
			return f64(coord_value(expr, s.vars[:], w100, h100)), true
		}

		low_value, ok1 := sample(lo, name, t.expr, def, &probe, &probe_el, s, w100, h100)
		if !ok1 {return .Out_Of_Memory}
		high_value, ok2 := sample(hi, name, t.expr, def, &probe, &probe_el, s, w100, h100)
		if !ok2 {return .Out_Of_Memory}
		increasing := low_value <= high_value
		target := t.target
		if (increasing && target <= low_value) || (!increasing && target >= low_value) {
			if !adj_set(result, name, lo) {return .Out_Of_Memory}
			continue
		}
		if (increasing && target >= high_value) || (!increasing && target <= high_value) {
			if !adj_set(result, name, hi) {return .Out_Of_Memory}
			continue
		}
		for _ in 0 ..< 20 {
			if lo >= hi {break}
			mid := lo + (hi - lo) / 2
			sampled, ok3 := sample(mid, name, t.expr, def, &probe, &probe_el, s, w100, h100)
			if !ok3 {return .Out_Of_Memory}
			if (increasing && sampled < target) || (!increasing && sampled > target) {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		if !adj_set(result, name, lo) {return .Out_Of_Memory}
	}
	return .Ok
}
