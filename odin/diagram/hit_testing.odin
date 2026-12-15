// hit_testing.odin: point-in-shape and segment-distance primitives, the prepared scene (spatial
// index, flattened element contours, hit routes) with allocation-free point hits and marquee,
// and the canvas caller helpers (selection handles, port snapping, rotation snapping)
// that design.md asks to keep reusable (hit_test.rs, command.rs::rebuild, diagram_canvas).
//
// Ownership. Prepared_Scene owns its index, evaluated contours, routes and lookup arrays
// (allocator given to scene_build; one scene_destroy). It BORROWS the document and catalog: both
// must outlive the scene and stay unchanged. Rebuild a fresh scene on any document or catalog
// change and swap it in only when the build succeeded. Camera changes never need a rebuild:
// zoom enters only as an argument of the hit procedures.
package diagram

import "core:math"
import "core:mem"

HIT_SLOP_PX :: 6.0
HANDLE_RADIUS_PX :: 8.0
ROTATE_HANDLE_OFFSET_PX :: 24.0
SNAP_RADIUS_PX :: 12.0
ROTATE_SNAP_DEGREES :: 15.0

// Even-odd rule with strict ray crossings. Fewer than three points never contain anything.
point_in_polygon_evenodd :: proc "contextless" (x, y: f64, poly: [][2]f64) -> bool {
	if len(poly) < 3 {return false}
	inside := false
	previous := poly[len(poly) - 1]
	for current in poly {
		if (current.y > y) != (previous.y > y) && x < (previous.x - current.x) * (y - current.y) / (previous.y - current.y) + current.x {
			inside = !inside
		}
		previous = current
	}
	return inside
}

// Distance to a finite segment by clamped projection; a zero-length segment is a point.
point_to_segment_dist :: proc "contextless" (px, py, ax, ay, bx, by: f64) -> f64 {
	dx := bx - ax
	dy := by - ay
	length_squared := dx * dx + dy * dy
	if length_squared == 0.0 {return hypot(px - ax, py - ay)}
	t := rclamp(((px - ax) * dx + (py - ay) * dy) / length_squared, 0.0, 1.0)
	return hypot(px - (ax + t * dx), py - (ay + t * dy))
}

// Hit test of one element against its local contours (from an Evaluated_Shape built in either
// mode). No allocation. `zoom` is the floating camera zoom.
hit_test_element :: proc "contextless" (el: ^Element, shape: ^Evaluated_Shape, stroke_width, wx, wy, zoom: f64) -> bool {
	slop := rmax(rmax(stroke_width, 0.0) / 2.0, HIT_SLOP_PX / rmax(zoom, 0.000001))
	x, y := inverse_transform_f64(el.x, el.y, el.w, el.h, el.rot, el.flip_x, el.flip_y, wx, wy)
	if x < -slop || y < -slop || x > el.w + slop || y > el.h + slop {return false}
	for pi in 0 ..< len(shape.local_paths) {
		path := &shape.local_paths[pi]
		inside := false
		for con in path.contours {
			pts := path.points[con.start:con.start + con.count]
			if path.fill != .None && con.closed && point_in_polygon_evenodd(x, y, pts) {
				inside = !inside
			}
			if path.stroke {
				for i in 0 ..< len(pts) - 1 {
					if point_to_segment_dist(x, y, pts[i].x, pts[i].y, pts[i + 1].x, pts[i + 1].y) <= slop {return true}
				}
				if con.closed && len(pts) > 1 {
					first := pts[0]
					last := pts[len(pts) - 1]
					if point_to_segment_dist(x, y, first.x, first.y, last.x, last.y) <= slop {return true}
				}
			}
		}
		if inside {return true}
	}
	return false
}

// Inclusive polyline test used for connector hits: consecutive segments only.
polyline_hit :: proc "contextless" (pts: [][2]f64, wx, wy, tolerance: f64) -> bool {
	for i in 0 ..< len(pts) - 1 {
		if point_to_segment_dist(wx, wy, pts[i].x, pts[i].y, pts[i + 1].x, pts[i + 1].y) <= tolerance {return true}
	}
	return false
}

// ---------------------------------------------------------------------------------------
// Prepared scene.
// ---------------------------------------------------------------------------------------

Hit_Kind :: enum u8 {
	None,
	Element,
	Connector,
}

// The ID is borrowed from the document.
Hit_Result :: struct {
	kind: Hit_Kind,
	id:   string,
}

Prepared_Element :: struct {
	doc_index:    int,
	shape:        Evaluated_Shape,
	stroke_width: f64,
}

Prepared_Connector :: struct {
	doc_index:    int,
	first, count: int, // range in Prepared_Scene.hit_points
	stroke_width: f64,
}

Prepared_Scene :: struct {
	allocator:  mem.Allocator,
	doc:        ^Diagram_Doc,
	catalog:    ^Shape_Catalog,
	scene_id:   string,
	// Every element (zero-stroke bounds, routed against all elements) and every connector.
	index:      Spatial_Index,
	// Visible requested-scene items only, in document order.
	elements:   [dynamic]Prepared_Element,
	connectors: [dynamic]Prepared_Connector,
	hit_points: [dynamic][2]f64, // connector routes against visible scene elements only
	slot_elem:  [dynamic]i32, // index slot -> first matching visible scene element, or -1
	slot_conn:  [dynamic]i32, // index slot -> first matching scene connector, or -1
	warnings:   [dynamic]Route_Warning, // stale-port warnings of the index routes
}

scene_destroy :: proc(ps: ^Prepared_Scene) {
	for &pe in ps.elements {
		evaluated_shape_destroy(&pe.shape)
	}
	delete(ps.elements)
	delete(ps.connectors)
	delete(ps.hit_points)
	delete(ps.slot_elem)
	delete(ps.slot_conn)
	delete(ps.warnings)
	index_destroy(&ps.index)
	ps^ = Prepared_Scene{}
}

@(private = "file")
scene_init_arrays :: proc(ps: ^Prepared_Scene, allocator: mem.Allocator) {
	ps.allocator = allocator
	index_init(&ps.index, allocator)
	ps.elements, _ = make([dynamic]Prepared_Element, 0, 0, allocator)
	ps.connectors, _ = make([dynamic]Prepared_Connector, 0, 0, allocator)
	ps.hit_points, _ = make([dynamic][2]f64, 0, 0, allocator)
	ps.slot_elem, _ = make([dynamic]i32, 0, 0, allocator)
	ps.slot_conn, _ = make([dynamic]i32, 0, 0, allocator)
	ps.warnings, _ = make([dynamic]Route_Warning, 0, 0, allocator)
}

// Builds the scene for `scene_id`. On any failure everything built so far is released and
// `ps` is the zero value. `ps` must be zero or destroyed: it is overwritten without release.
scene_build :: proc(ps: ^Prepared_Scene, doc: ^Diagram_Doc, catalog: ^Shape_Catalog, scene_id: string, allocator: mem.Allocator) -> Status {
	ps^ = Prepared_Scene{}
	scene_init_arrays(ps, allocator)
	ps.doc = doc
	ps.catalog = catalog
	ps.scene_id = scene_id

	es: Eval_Scratch
	eval_scratch_init(&es, allocator)
	defer eval_scratch_destroy(&es)

	fail :: proc(ps: ^Prepared_Scene, st: Status) -> Status {
		scene_destroy(ps)
		return st
	}

	// Index: every element with zero-stroke bounds.
	all_obs, e1 := make([]World_Rect, len(doc.elements), allocator)
	if e1 != nil {return fail(ps, .Out_Of_Memory)}
	defer delete(all_obs, allocator)
	for i in 0 ..< len(doc.elements) {
		el := &doc.elements[i]
		all_obs[i] = element_world_aabb(el, 0.0)
		_, st := index_upsert(&ps.index, el.id, el.z, all_obs[i])
		if st != .Ok {return fail(ps, st)}
	}
	// Index: every connector routed against all elements.
	cap := 2
	for i in 0 ..< len(doc.connectors) {
		cap = max(cap, route_capacity(&doc.connectors[i]))
	}
	buf, e2 := make([][2]f64, cap, allocator)
	if e2 != nil {return fail(ps, .Out_Of_Memory)}
	defer delete(buf, allocator)
	for i in 0 ..< len(doc.connectors) {
		c := &doc.connectors[i]
		routed, st := route_connector(doc, catalog, c, all_obs, &es, buf)
		if st != .Ok {return fail(ps, st)}
		_, ust := index_upsert(&ps.index, c.id, c.z, routed.aabb)
		if ust != .Ok {return fail(ps, ust)}
		if routed.warning.kind != .None {
			if _, err := append(&ps.warnings, routed.warning); err != nil {return fail(ps, .Out_Of_Memory)}
		}
	}

	// Visible elements of the requested scene: obstacles for hit routes and hit shapes.
	scene_obs, e3 := make([dynamic]World_Rect, 0, len(doc.elements), allocator)
	if e3 != nil {return fail(ps, .Out_Of_Memory)}
	defer delete(scene_obs)
	for i in 0 ..< len(doc.elements) {
		el := &doc.elements[i]
		if el.hidden || !element_in_scene(doc, el.scene, scene_id) {continue}
		append(&scene_obs, all_obs[i])
		def := catalog_get(catalog, el.shape)
		pe: Prepared_Element
		pe.doc_index = i
		st: Status
		if def != nil {
			st = evaluate_shape(def, el, &es, &pe.shape, allocator, .Local_Only)
		} else {
			st = fallback_shape(el, &pe.shape, allocator, .Local_Only)
		}
		if st != .Ok {return fail(ps, st)}
		defaults: Maybe(Visual_Style)
		if def != nil {defaults = def.style_defaults}
		pe.stroke_width = resolved_stroke_width(doc, defaults, el.class, el.style)
		if _, err := append(&ps.elements, pe); err != nil {
			evaluated_shape_destroy(&pe.shape)
			return fail(ps, .Out_Of_Memory)
		}
	}
	// Connector hit routes against the visible scene elements only.
	for i in 0 ..< len(doc.connectors) {
		c := &doc.connectors[i]
		if !element_in_scene(doc, c.scene, scene_id) {continue}
		routed, st := route_connector(doc, catalog, c, scene_obs[:], &es, buf)
		if st != .Ok {return fail(ps, st)}
		first := len(ps.hit_points)
		for p in buf[:routed.count] {
			if _, err := append(&ps.hit_points, p); err != nil {return fail(ps, .Out_Of_Memory)}
		}
		pc := Prepared_Connector{i, first, routed.count, resolved_stroke_width(doc, nil, c.class, c.style)}
		if _, err := append(&ps.connectors, pc); err != nil {return fail(ps, .Out_Of_Memory)}
	}

	// Slot lookup tables.
	slots := index_slot_count(&ps.index)
	if resize(&ps.slot_elem, slots) != nil {return fail(ps, .Out_Of_Memory)}
	if resize(&ps.slot_conn, slots) != nil {return fail(ps, .Out_Of_Memory)}
	for i in 0 ..< slots {
		ps.slot_elem[i] = -1
		ps.slot_conn[i] = -1
	}
	for k in 0 ..< len(ps.elements) {
		el := &doc.elements[ps.elements[k].doc_index]
		if h, ok := index_handle(&ps.index, el.id); ok && ps.slot_elem[h] < 0 {
			ps.slot_elem[h] = i32(k)
		}
	}
	for k in 0 ..< len(ps.connectors) {
		c := &doc.connectors[ps.connectors[k].doc_index]
		if h, ok := index_handle(&ps.index, c.id); ok && ps.slot_conn[h] < 0 {
			ps.slot_conn[h] = i32(k)
		}
	}
	return .Ok
}

// Sizes a query scratch for the scene's index. Call once after scene_build.
scene_scratch_ensure :: proc(ps: ^Prepared_Scene, qs: ^Query_Scratch) -> Status {
	return scratch_ensure(qs, &ps.index)
}

// Topmost visible item at a world point: candidates in descending (z, id) order; for each the
// first visible matching scene element, then the matching scene connector with the same ID.
// Locked items remain hittable. Allocation free.
scene_hit_point :: proc "contextless" (ps: ^Prepared_Scene, qs: ^Query_Scratch, wx, wy, zoom: f64) -> (Hit_Result, Status) {
	slop := HIT_SLOP_PX / rmax(zoom, 0.000001)
	hs, st := index_query_point_handles(&ps.index, wx, wy, slop, qs)
	if st != .Ok {return {}, st}
	for i := len(hs) - 1; i >= 0; i -= 1 {
		h := hs[i]
		if ps.slot_elem[h] >= 0 {
			pe := &ps.elements[ps.slot_elem[h]]
			el := &ps.doc.elements[pe.doc_index]
			if hit_test_element(el, &pe.shape, pe.stroke_width, wx, wy, zoom) {
				return Hit_Result{.Element, el.id}, .Ok
			}
		}
		if ps.slot_conn[h] >= 0 {
			pc := &ps.connectors[ps.slot_conn[h]]
			tolerance := rmax(slop, pc.stroke_width / 2.0)
			pts := ps.hit_points[pc.first:pc.first + pc.count]
			if polyline_hit(pts, wx, wy, tolerance) {
				return Hit_Result{.Connector, ps.doc.connectors[pc.doc_index].id}, .Ok
			}
		}
	}
	return Hit_Result{}, .Ok
}

// Visible scene element IDs whose indexed bounds intersect `rect`, ascending by (z, id).
// `count` is the required size; a smaller `out` gives .Insufficient_Space.
scene_marquee :: proc "contextless" (ps: ^Prepared_Scene, qs: ^Query_Scratch, rect: World_Rect, out: []string) -> (count: int, status: Status) {
	hs, st := index_query_rect_handles(&ps.index, rect, qs)
	if st != .Ok {return 0, st}
	n := 0
	for h in hs {
		if ps.slot_elem[h] >= 0 {n += 1}
	}
	if n > len(out) {return n, .Insufficient_Space}
	k := 0
	for h in hs {
		if ps.slot_elem[h] >= 0 {
			out[k] = ps.doc.elements[ps.elements[ps.slot_elem[h]].doc_index].id
			k += 1
		}
	}
	return n, .Ok
}

// ---------------------------------------------------------------------------------------
// Standalone hits against a caller-owned Spatial_Index (hit_test.rs::hit_test_point and
// marquee_select). The supplied index is authoritative for candidates and their order; the
// document supplies visibility, scene membership and geometry. Use these when the caller keeps
// its own index (previews, custom bounds); use Prepared_Scene for repeated frames.
// ---------------------------------------------------------------------------------------

// Reusable temporaries of hit_test_point. Owned by the caller: init once, destroy once. Buffers
// only grow, so steady-state calls allocate nothing except the transient Evaluated_Shape of
// each candidate element, which is created and destroyed (on `allocator`) within the call;
// give it an arena or temp allocator to avoid heap churn.
Hit_Scratch :: struct {
	allocator: mem.Allocator,
	es:        Eval_Scratch,
	obstacles: [dynamic]World_Rect,
	route:     [dynamic][2]f64,
}

hit_scratch_init :: proc(hs: ^Hit_Scratch, allocator: mem.Allocator) {
	hs^ = Hit_Scratch{}
	hs.allocator = allocator
	eval_scratch_init(&hs.es, allocator)
	hs.obstacles, _ = make([dynamic]World_Rect, 0, 0, allocator)
	hs.route, _ = make([dynamic][2]f64, 0, 0, allocator)
}

hit_scratch_destroy :: proc(hs: ^Hit_Scratch) {
	eval_scratch_destroy(&hs.es)
	delete(hs.obstacles)
	delete(hs.route)
	hs^ = Hit_Scratch{}
}

// First visible element of `scene_id` with this ID (Rust `find`).
@(private = "file")
find_scene_element :: proc "contextless" (doc: ^Diagram_Doc, id, scene_id: string) -> ^Element {
	for i in 0 ..< len(doc.elements) {
		el := &doc.elements[i]
		if el.id == id && !el.hidden && element_in_scene(doc, el.scene, scene_id) {return el}
	}
	return nil
}

@(private = "file")
find_scene_connector :: proc "contextless" (doc: ^Diagram_Doc, id, scene_id: string) -> ^Connector {
	for i in 0 ..< len(doc.connectors) {
		c := &doc.connectors[i]
		if c.id == id && element_in_scene(doc, c.scene, scene_id) {return c}
	}
	return nil
}

// Topmost visible item at a world point using the caller's `spatial` index: candidates in
// descending (z, id) order; per candidate the first visible matching scene element, then the
// first matching scene connector with that ID (routed against the visible scene elements).
// `qs` must be sized for `spatial` (scratch_ensure). The returned ID is borrowed from `doc`.
hit_test_point :: proc(
	doc: ^Diagram_Doc,
	catalog: ^Shape_Catalog,
	spatial: ^Spatial_Index,
	scene_id: string,
	wx, wy, zoom: f64,
	qs: ^Query_Scratch,
	hs: ^Hit_Scratch,
) -> (
	Hit_Result,
	Status,
) {
	slop := HIT_SLOP_PX / rmax(zoom, 0.000001)
	cands, st := index_query_point_handles(spatial, wx, wy, slop, qs)
	if st != .Ok {return {}, st}
	obstacles_ready := false
	for i := len(cands) - 1; i >= 0; i -= 1 {
		id := index_entry(spatial, cands[i]).id
		if el := find_scene_element(doc, id, scene_id); el != nil {
			def := catalog_get(catalog, el.shape)
			ev: Evaluated_Shape
			est: Status
			if def != nil {
				est = evaluate_shape(def, el, &hs.es, &ev, hs.allocator, .Local_Only)
			} else {
				est = fallback_shape(el, &ev, hs.allocator, .Local_Only)
			}
			if est != .Ok {return {}, est}
			defaults: Maybe(Visual_Style)
			if def != nil {defaults = def.style_defaults}
			sw := resolved_stroke_width(doc, defaults, el.class, el.style)
			hit := hit_test_element(el, &ev, sw, wx, wy, zoom)
			evaluated_shape_destroy(&ev)
			if hit {return Hit_Result{.Element, el.id}, .Ok}
		}
		if c := find_scene_connector(doc, id, scene_id); c != nil {
			if !obstacles_ready {
				clear(&hs.obstacles)
				for k in 0 ..< len(doc.elements) {
					o := &doc.elements[k]
					if o.hidden || !element_in_scene(doc, o.scene, scene_id) {continue}
					if _, err := append(&hs.obstacles, element_world_aabb(o, 0.0)); err != nil {return {}, .Out_Of_Memory}
				}
				obstacles_ready = true
			}
			need := max(2, route_capacity(c))
			if len(hs.route) < need {
				if resize(&hs.route, need) != nil {return {}, .Out_Of_Memory}
			}
			routed, rst := route_connector(doc, catalog, c, hs.obstacles[:], &hs.es, hs.route[:])
			if rst != .Ok {return {}, rst}
			tolerance := rmax(slop, resolved_stroke_width(doc, nil, c.class, c.style) / 2.0)
			if polyline_hit(hs.route[:routed.count], wx, wy, tolerance) {
				return Hit_Result{.Connector, c.id}, .Ok
			}
		}
	}
	return Hit_Result{}, .Ok
}

// Visible scene element IDs whose bounds in the caller's `spatial` index intersect `rect`,
// ascending by (z, id). `count` is the required size; a smaller `out` gives
// .Insufficient_Space. Allocation free; IDs are borrowed from `doc`.
marquee_select :: proc "contextless" (doc: ^Diagram_Doc, spatial: ^Spatial_Index, scene_id: string, rect: World_Rect, qs: ^Query_Scratch, out: []string) -> (count: int, status: Status) {
	hs, st := index_query_rect_handles(spatial, rect, qs)
	if st != .Ok {return 0, st}
	n := 0
	for h in hs {
		if find_scene_element(doc, index_entry(spatial, h).id, scene_id) != nil {n += 1}
	}
	if n > len(out) {return n, .Insufficient_Space}
	k := 0
	for h in hs {
		if el := find_scene_element(doc, index_entry(spatial, h).id, scene_id); el != nil {
			out[k] = el.id
			k += 1
		}
	}
	return n, .Ok
}

// ---------------------------------------------------------------------------------------
// Canvas caller helpers.
// ---------------------------------------------------------------------------------------

Resize_Handle :: enum u8 {
	Nw,
	N,
	Ne,
	E,
	Se,
	S,
	Sw,
	W,
}

Selection_Handles :: struct {
	resize: [8][2]f64, // clockwise from Nw, indexed by Resize_Handle
	rotate: [2]f64,
}

// Rotated box handles without flips; the rotation handle sits 24 screen pixels beyond the top
// center.
selection_handles_world :: proc "contextless" (el: ^Element, zoom: f64) -> Selection_Handles {
	rad := to_radians(el.rot)
	s := math.sin(rad)
	c := math.cos(rad)
	cx := el.x + el.w / 2.0
	cy := el.y + el.h / 2.0
	x := el.w / 2.0
	y := el.h / 2.0
	offset := ROTATE_HANDLE_OFFSET_PX / rmax(zoom, math.F64_EPSILON)
	T :: proc "contextless" (cx, cy, c, s, x, y: f64) -> [2]f64 {
		return {cx + x * c - y * s, cy + x * s + y * c}
	}
	return Selection_Handles {
		resize = {
			T(cx, cy, c, s, -x, -y),
			T(cx, cy, c, s, 0.0, -y),
			T(cx, cy, c, s, x, -y),
			T(cx, cy, c, s, x, 0.0),
			T(cx, cy, c, s, x, y),
			T(cx, cy, c, s, 0.0, y),
			T(cx, cy, c, s, -x, y),
			T(cx, cy, c, s, -x, 0.0),
		},
		rotate = T(cx, cy, c, s, 0.0, -y - offset),
	}
}

Selection_Hit_Kind :: enum u8 {
	None,
	Adjust, // index = adjustment handle index
	Rotate,
	Resize, // index = Resize_Handle
}

Selection_Hit :: struct {
	kind:  Selection_Hit_Kind,
	index: int,
}

// Single unlocked selected element: adjustment handles first (declaration order), then the
// rotation handle, then resize handles clockwise from Nw, all within 8 / zoom of the pointer.
// `adjust_handles` are the element's evaluated handles (empty when its shape is unknown).
// Precondition: zoom > 0 (the camera clamps it); zoom 0 gives an infinite radius, as in Rust.
hit_selection_handles :: proc "contextless" (el: ^Element, adjust_handles: []Evaluated_Handle, zoom: f64, wx, wy: f64) -> Selection_Hit {
	if el.locked {return {}}
	radius := HANDLE_RADIUS_PX / zoom
	for h in adjust_handles {
		if hypot(wx - h.world_x, wy - h.world_y) <= radius {return Selection_Hit{.Adjust, h.index}}
	}
	handles := selection_handles_world(el, zoom)
	if hypot(wx - handles.rotate.x, wy - handles.rotate.y) <= radius {return Selection_Hit{.Rotate, 0}}
	for p, i in handles.resize {
		if hypot(wx - p.x, wy - p.y) <= radius {return Selection_Hit{.Resize, i}}
	}
	return {}
}

// Angle in degrees from the element center to the pointer; remember it when a rotation starts.
rotate_start_angle :: proc "contextless" (el: ^Element, wx, wy: f64) -> f64 {
	cx := el.x + el.w / 2.0
	cy := el.y + el.h / 2.0
	return to_degrees(math.atan2(wy - cy, wx - cx))
}

// Original rotation plus the current pointer angle minus the starting one; `snap` rounds to the
// nearest 15 degrees (ties away from zero, so negative half steps round outward).
rotate_drag_degrees :: proc "contextless" (orig: ^Element, start_angle, wx, wy: f64, snap: bool) -> f64 {
	cx := orig.x + orig.w / 2.0
	cy := orig.y + orig.h / 2.0
	angle := to_degrees(math.atan2(wy - cy, wx - cx))
	rot := orig.rot + angle - start_angle
	if snap {rot = round_half_away(rot / ROTATE_SNAP_DEGREES) * ROTATE_SNAP_DEGREES}
	return rot
}

Port_Snap :: struct {
	found:    bool,
	el, port: string, // borrowed from the document and catalog
	pt:       [2]f64,
}

// Nearest declared port of a visible default-scene element within 12 / zoom of `p`. A tie
// replaces the earlier site (last wins). Snaps to the evaluated site even for span ports.
// Precondition: zoom > 0.
snap_port :: proc(doc: ^Diagram_Doc, catalog: ^Shape_Catalog, zoom: f64, px, py: f64, s: ^Eval_Scratch) -> (Port_Snap, Status) {
	best := Port_Snap{}
	d := SNAP_RADIUS_PX / zoom
	default_scene := doc_default_scene_id(doc)
	for i in 0 ..< len(doc.elements) {
		el := &doc.elements[i]
		if el.hidden || !element_in_scene(doc, el.scene, default_scene) {continue}
		def := catalog_get(catalog, el.shape)
		if def == nil {continue}
		if len(def.ports) == 0 {continue}
		if env_build(s, def, el) != .Ok {return {}, .Out_Of_Memory}
		w100 := fp100(el.w)
		h100 := fp100(el.h)
		rot := element_rot60k(el)
		for j in 0 ..< len(def.ports) {
			site := &def.ports[j]
			lx := coord_value(site.x, s.vars[:], w100, h100)
			ly := coord_value(site.y, s.vars[:], w100, h100)
			w := transform_port(fp100(el.x), fp100(el.y), w100, h100, rot, el.flip_x, el.flip_y, sat_i64(f64(lx)), sat_i64(f64(ly)))
			pt := [2]f64{f64(w.x) / 100.0, f64(w.y) / 100.0}
			candidate := hypot(px - pt.x, py - pt.y)
			if candidate <= d {
				d = candidate
				best = Port_Snap{true, el.id, site.id, pt}
			}
		}
	}
	return best, .Ok
}
