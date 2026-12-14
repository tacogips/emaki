// routing.odin: connector endpoint resolution, routing and arrowhead geometry (routing.rs).
//
// No allocation: routes are written into a caller-provided point buffer whose required size is
// route_capacity (straight 2, manual waypoints + 2, orthogonal at most 6). Endpoint evaluation
// uses the caller's Eval_Scratch (amortized). Warnings are a tag plus borrowed IDs, formatted on
// request into caller storage.
package diagram

import "core:math"

PORT_STUB :: 20.0
LANE_STEP :: 12.0
ARROW_MAX_CMDS :: 17 // closed 16-sample ring: move + 15 lines + close

Warning_Kind :: enum u8 {
	None,
	Missing_Element, // "missing element {el}"
	Missing_Shape_Or_Port, // "missing shape or port {el}.{port}"
}

// IDs are borrowed from the document.
Route_Warning :: struct {
	kind:     Warning_Kind,
	el, port: string,
}

// Writes the Rust message text into `buf`. Returns the required length; when `buf` is shorter
// nothing is written and the status is .Insufficient_Space.
warning_format :: proc "contextless" (w: Route_Warning, buf: []byte) -> (required: int, status: Status) {
	prefix: string
	switch w.kind {
	case .None:
		return 0, .Ok
	case .Missing_Element:
		prefix = "missing element "
		required = len(prefix) + len(w.el)
	case .Missing_Shape_Or_Port:
		prefix = "missing shape or port "
		required = len(prefix) + len(w.el) + 1 + len(w.port)
	}
	if len(buf) < required {return required, .Insufficient_Space}
	n := 0
	for i in 0 ..< len(prefix) {
		buf[n] = prefix[i]
		n += 1
	}
	for i in 0 ..< len(w.el) {
		buf[n] = w.el[i]
		n += 1
	}
	if w.kind == .Missing_Shape_Or_Port {
		buf[n] = '.'
		n += 1
		for i in 0 ..< len(w.port) {
			buf[n] = w.port[i]
			n += 1
		}
	}
	return required, .Ok
}

Resolved_Endpoint :: struct {
	pt:      [2]f64,
	has_dir: bool,
	dir:     [2]f64, // outward unit normal when has_dir
	warning: Route_Warning,
}

// Free endpoints keep their point. Attached endpoints use the first element with that ID,
// independent of visibility and scene. See design.md "Ports and snapping".
resolve_endpoint :: proc(doc: ^Diagram_Doc, catalog: ^Shape_Catalog, ep: Endpoint, s: ^Eval_Scratch) -> (Resolved_Endpoint, Status) {
	switch e in ep {
	case nil:
		return Resolved_Endpoint{}, .Ok
	case Free_Endpoint:
		return Resolved_Endpoint{pt = e.pt}, .Ok
	case Attached_Endpoint:
		el := doc_find_element(doc, e.el)
		if el == nil {
			return Resolved_Endpoint{warning = Route_Warning{.Missing_Element, e.el, ""}}, .Ok
		}
		fallback := Resolved_Endpoint {
			pt      = {el.x + el.w / 2.0, el.y + el.h / 2.0},
			warning = Route_Warning{.Missing_Shape_Or_Port, e.el, e.port},
		}
		def := catalog_get(catalog, el.shape)
		if def == nil {return fallback, .Ok}
		site: ^Port_Def
		for i in 0 ..< len(def.ports) {
			if def.ports[i].id == e.port {
				site = &def.ports[i]
				break
			}
		}
		if site == nil {return fallback, .Ok}
		if env_build(s, def, el) != .Ok {return {}, .Out_Of_Memory}
		w100 := fp100(el.w)
		h100 := fp100(el.h)
		vars := s.vars[:]
		lx, ly: i64
		pos, has_pos := e.pos.?
		span, has_span := site.span.?
		if has_pos && has_span {
			q, ok := quantize_pos(pos)
			if !ok {return fallback, .Ok}
			p := lerp_span(
				coord_value(span.x1, vars, w100, h100),
				coord_value(span.y1, vars, w100, h100),
				coord_value(span.x2, vars, w100, h100),
				coord_value(span.y2, vars, w100, h100),
				q,
			)
			lx, ly = p.x, p.y
		} else {
			lx = coord_value(site.x, vars, w100, h100)
			ly = coord_value(site.y, vars, w100, h100)
		}
		rot := element_rot60k(el)
		p := transform_port(fp100(el.x), fp100(el.y), w100, h100, rot, el.flip_x, el.flip_y, lx, ly)
		d: i64
		if dc, has := site.dir.?; has {d = coord_value(dc, vars, w100, h100)}
		dir := transform_dir(d, rot, el.flip_x, el.flip_y)
		a := to_radians(f64(dir) / 60000.0)
		return Resolved_Endpoint{pt = {f64(p.x) / 100.0, f64(p.y) / 100.0}, has_dir = true, dir = {math.cos(a), math.sin(a)}}, .Ok
	}
	return Resolved_Endpoint{}, .Ok
}

normalized :: proc "contextless" (v: [2]f64) -> [2]f64 {
	n := hypot(v.x, v.y)
	if n > 0.0 {return {v.x / n, v.y / n}}
	return {1.0, 0.0}
}

@(private = "file")
add_scaled :: #force_inline proc "contextless" (p, d: [2]f64, n: f64) -> [2]f64 {
	return {p.x + d.x * n, p.y + d.y * n}
}

// Closed obstacle test of the axis-aligned segments of `points` (consecutive pairs). Vertical
// is checked first (|dx| < 1e-9, using the first point's x), then horizontal; oblique
// segments never collide.
route_collision :: proc "contextless" (points: [][2]f64, obstacles: []World_Rect) -> bool {
	for i in 0 ..< len(points) - 1 {
		a := points[i]
		b := points[i + 1]
		for r in obstacles {
			if abs(a.x - b.x) < 1e-9 {
				if a.x >= r.min_x && a.x <= r.max_x && rmin(a.y, b.y) <= r.max_y && rmax(a.y, b.y) >= r.min_y {return true}
			} else if abs(a.y - b.y) < 1e-9 {
				if a.y >= r.min_y && a.y <= r.max_y && rmin(a.x, b.x) <= r.max_x && rmax(a.x, b.x) >= r.min_x {return true}
			}
		}
	}
	return false
}

@(private = "file")
endpoint_center :: proc "contextless" (doc: ^Diagram_Doc, ep: Endpoint, fallback: [2]f64) -> [2]f64 {
	switch e in ep {
	case nil:
		return {0, 0}
	case Free_Endpoint:
		return e.pt
	case Attached_Endpoint:
		el := doc_find_element(doc, e.el)
		if el == nil {return fallback}
		return {el.x + el.w / 2.0, el.y + el.h / 2.0}
	}
	return fallback
}

// Point at the cumulative-length fraction (clamped to [0, 1]); zero-length segments are skipped
// and the last point is the fallback.
mid_point :: proc "contextless" (points: [][2]f64, fraction: f64) -> [2]f64 {
	total := 0.0
	for i in 0 ..< len(points) - 1 {
		total += hypot(points[i + 1].x - points[i].x, points[i + 1].y - points[i].y)
	}
	left := total * rclamp(fraction, 0.0, 1.0)
	for i in 0 ..< len(points) - 1 {
		d := [2]f64{points[i + 1].x - points[i].x, points[i + 1].y - points[i].y}
		length := hypot(d.x, d.y)
		if left <= length && length > 0.0 {
			return add_scaled(points[i], d, left / length)
		}
		left -= length
	}
	if len(points) > 0 {return points[len(points) - 1]}
	return {0, 0}
}

Routed_Connector :: struct {
	count:     int, // points written (or required when status is Insufficient_Space)
	start_dir: [2]f64,
	end_dir:   [2]f64,
	label_pos: [2]f64,
	aabb:      World_Rect,
	warning:   Route_Warning, // the start warning wins over the end warning
}

// Points the route can need before cleanup.
route_capacity :: proc "contextless" (conn: ^Connector) -> int {
	switch conn.routing {
	case .Straight:
		return 2
	case .Manual:
		return len(conn.waypoints) + 2
	case .Orthogonal:
		return 6
	}
	return 6
}

@(private = "file")
ortho_build :: #force_inline proc "contextless" (start, a, b, end: [2]f64, horizontal: bool, mid: f64) -> [6][2]f64 {
	if horizontal {return {start, a, {mid, a.y}, {mid, b.y}, b, end}}
	return {start, a, {a.x, mid}, {b.x, mid}, b, end}
}

// Resolves both endpoints and writes the route into `out`. `obstacles` are closed boxes used
// only by orthogonal routes with avoid enabled.
route_connector :: proc(
	doc: ^Diagram_Doc,
	catalog: ^Shape_Catalog,
	conn: ^Connector,
	obstacles: []World_Rect,
	s: ^Eval_Scratch,
	out: [][2]f64,
) -> (
	Routed_Connector,
	Status,
) {
	need := route_capacity(conn)
	if len(out) < need {return Routed_Connector{count = need}, .Insufficient_Space}
	from, st1 := resolve_endpoint(doc, catalog, conn.from, s)
	if st1 != .Ok {return {}, st1}
	to, st2 := resolve_endpoint(doc, catalog, conn.to, s)
	if st2 != .Ok {return {}, st2}
	start := from.pt
	end := to.pt
	along := normalized({end.x - start.x, end.y - start.y})
	n := 0
	switch conn.routing {
	case .Straight:
		out[0] = start
		out[1] = end
		n = 2
	case .Manual:
		fc := endpoint_center(doc, conn.from, start)
		tc := endpoint_center(doc, conn.to, end)
		delta := [2]f64{tc.x - fc.x, tc.y - fc.y}
		length := hypot(delta.x, delta.y)
		out[0] = start
		n = 1
		for wp in conn.waypoints {
			u := wp[0]
			v := wp[1]
			if length < 1e-9 {
				out[n] = {fc.x + u, fc.y + v}
			} else {
				out[n] = {fc.x + delta.x * u - delta.y * v / length, fc.y + delta.y * u + delta.x * v / length}
			}
			n += 1
		}
		out[n] = end
		n += 1
	case .Orthogonal:
		a := start
		if from.has_dir {a = add_scaled(start, from.dir, PORT_STUB)}
		b := end
		if to.has_dir {b = add_scaled(end, to.dir, PORT_STUB)}
		horizontal: bool
		switch conn.axis {
		case .Horizontal:
			horizontal = true
		case .Vertical:
			horizontal = false
		case .Auto:
			horizontal = abs(b.x - a.x) >= abs(b.y - a.y)
		}
		bend_v := 0.5
		if v, ok := conn.bend.?; ok {bend_v = v}
		bend := rclamp(bend_v, 0.0, 1.0)
		lane_v := 0.0
		if v, ok := conn.lane.?; ok {lane_v = v}
		lane := rclamp(lane_v, 0.0, 8.0) * LANE_STEP
		base: f64
		if horizontal {
			base = a.x + (b.x - a.x) * bend
		} else {
			base = a.y + (b.y - a.y) * bend
		}
		base += lane
		route := ortho_build(start, a, b, end, horizontal, base)
		avoid := false
		if v, ok := conn.avoid.?; ok {avoid = v}
		if avoid {
			for step in 1 ..= 32 {
				if !route_collision(route[1:5], obstacles) {break}
				sign := 1.0 if step % 2 == 1 else -1.0
				offset := f64((step + 1) / 2) * LANE_STEP * sign
				route = ortho_build(start, a, b, end, horizontal, base + offset)
			}
			if route_collision(route[1:5], obstacles) {
				alt: f64
				if horizontal {
					alt = a.y + (b.y - a.y) * bend
				} else {
					alt = a.x + (b.x - a.x) * bend
				}
				alt += lane
				for step in 0 ..= 32 {
					sign := 1.0 if step % 2 == 1 else -1.0
					offset := f64((step + 1) / 2) * LANE_STEP * sign
					cand := ortho_build(start, a, b, end, !horizontal, alt + offset)
					if !route_collision(cand[1:5], obstacles) {
						route = cand
						break
					}
				}
			}
		}
		// Collapse consecutive points closer than 1e-9 on both axes, keeping the first.
		out[0] = route[0]
		n = 1
		for i in 1 ..< 6 {
			if abs(route[i].x - out[n - 1].x) < 1e-9 && abs(route[i].y - out[n - 1].y) < 1e-9 {continue}
			out[n] = route[i]
			n += 1
		}
	}
	pts := out[:n]
	r := Routed_Connector{}
	r.count = n
	r.start_dir = {-along.x, -along.y}
	for i in 0 ..< n - 1 {
		if pts[i].x != pts[i + 1].x || pts[i].y != pts[i + 1].y {
			r.start_dir = normalized({pts[i].x - pts[i + 1].x, pts[i].y - pts[i + 1].y})
			break
		}
	}
	r.end_dir = along
	for i := n - 2; i >= 0; i -= 1 {
		if pts[i].x != pts[i + 1].x || pts[i].y != pts[i + 1].y {
			r.end_dir = normalized({pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y})
			break
		}
	}
	frac := 0.5
	if v, ok := conn.label_pos.?; ok {frac = v}
	r.label_pos = mid_point(pts, frac)
	if off, ok := conn.label_offset.?; ok {
		r.label_pos.x += off[0]
		r.label_pos.y += off[1]
	}
	box, ok := rect_from_points(pts)
	if !ok {box = rect_from_xywh(0, 0, 0, 0)}
	r.aabb = box
	r.warning = from.warning
	if r.warning.kind == .None {r.warning = to.warning}
	return r, .Ok
}

// ---------------------------------------------------------------------------------------
// Arrowheads.
// ---------------------------------------------------------------------------------------

Arrowhead_Result :: struct {
	present: bool, // false for Arrowhead_Kind.None
	filled:  bool,
	count:   int, // commands written, or required when status is Insufficient_Space
}

arrow_capacity :: proc "contextless" (kind: Arrowhead_Kind) -> int {
	switch kind {
	case .None:
		return 0
	case .Arrow, .Triangle:
		return 4
	case .Open, .Bar:
		return 3 if kind == .Open else 2
	case .Diamond, .Diamond_Open:
		return 5
	case .Dot, .Circle:
		return ARROW_MAX_CMDS
	case .Crow_Foot:
		return 5
	}
	return 0
}

@(private = "file")
emit_line :: proc "contextless" (out: []Eval_Cmd, n: ^int, pts: [][2]f64, close: bool) {
	for p, i in pts {
		kind := Eval_Cmd_Kind.Move_To if i == 0 else Eval_Cmd_Kind.Line_To
		out[n^] = Eval_Cmd{kind = kind, p = p}
		n^ += 1
	}
	if close {
		out[n^] = Eval_Cmd{kind = .Close}
		n^ += 1
	}
}

// Arrowhead drawing commands at `tip` pointing along `dir`, scaled by max(8, 4 * max(1, width)).
// Command order follows routing.rs::arrowhead_geometry.
arrowhead_geometry :: proc "contextless" (kind: Arrowhead_Kind, tip, dir: [2]f64, stroke_width: f64, out: []Eval_Cmd) -> (Arrowhead_Result, Status) {
	if kind == .None {return Arrowhead_Result{}, .Ok}
	need := arrow_capacity(kind)
	if len(out) < need {return Arrowhead_Result{present = true, count = need}, .Insufficient_Space}
	d := normalized(dir)
	nrm := [2]f64{-d.y, d.x}
	size := rmax(rmax(stroke_width, 1.0) * 4.0, 8.0)
	P :: proc "contextless" (tip, d, nrm: [2]f64, size, back, side: f64) -> [2]f64 {
		return {tip.x - d.x * back * size + nrm.x * side * size, tip.y - d.y * back * size + nrm.y * side * size}
	}
	filled := kind == .Arrow || kind == .Triangle || kind == .Dot || kind == .Diamond
	n := 0
	switch kind {
	case .Arrow, .Triangle:
		pts := [3][2]f64{tip, P(tip, d, nrm, size, 1.0, 0.5), P(tip, d, nrm, size, 1.0, -0.5)}
		emit_line(out, &n, pts[:], true)
	case .Open:
		pts := [3][2]f64{P(tip, d, nrm, size, 1.0, 0.5), tip, P(tip, d, nrm, size, 1.0, -0.5)}
		emit_line(out, &n, pts[:], false)
	case .Diamond, .Diamond_Open:
		pts := [4][2]f64{tip, P(tip, d, nrm, size, 0.5, 0.5), P(tip, d, nrm, size, 1.0, 0.0), P(tip, d, nrm, size, 0.5, -0.5)}
		emit_line(out, &n, pts[:], true)
	case .Dot, .Circle:
		pts: [16][2]f64
		for i in 0 ..< 16 {
			a := math.TAU * f64(i) / 16.0
			pts[i] = P(tip, d, nrm, size, 0.5 + 0.5 * math.cos(a), 0.5 * math.sin(a))
		}
		emit_line(out, &n, pts[:], true)
	case .Bar:
		pts := [2][2]f64{P(tip, d, nrm, size, 0.0, 0.5), P(tip, d, nrm, size, 0.0, -0.5)}
		emit_line(out, &n, pts[:], false)
	case .Crow_Foot:
		v := [3][2]f64{P(tip, d, nrm, size, 1.0, 0.5), tip, P(tip, d, nrm, size, 1.0, -0.5)}
		emit_line(out, &n, v[:], false)
		stem := [2][2]f64{tip, P(tip, d, nrm, size, 1.0, 0.0)}
		emit_line(out, &n, stem[:], false)
	case .None:
	}
	return Arrowhead_Result{present = true, filled = filled, count = n}, .Ok
}
