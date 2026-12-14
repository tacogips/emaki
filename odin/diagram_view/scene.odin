#+build darwin
package emaki_diagram_view

import "base:runtime"
import "core:strings"
import dg "../diagram"

Item_Ref :: struct {
	connector: bool,
	index:     int, // into doc.elements or doc.connectors
}

// The view-owned index of CONSERVATIVE PAINT BOUNDS of every visible item of one scene.
// The hit scene's zero-width element boxes and obstacle routes cannot bound strokes, heads
// or labels, so this index is separate. It holds world-space overhang only: curve control
// hulls, full ellipse bounds of arcs, stroke joins and caps, routed geometry, arrowheads and
// ports/handles. Overhang of fixed SCREEN size (selection handles, ports, 200 x 24 label
// boxes) is covered at query time by expanding the query rectangle by SCREEN_PAD_PT / zoom.
// Ranks (z, id) are bytewise, ascending, unique across both kinds.
Scene :: struct {
	allocator:    runtime.Allocator,
	revision:     u64,
	scene_id:     string, // owned
	index:        dg.Spatial_Index,
	slots:        [dynamic]Item_Ref, // slot handle -> item
	qs:           dg.Query_Scratch,
	sidecar:      Sidecar,
	n_elements:   int, // document sizes at build time, to detect an unrevised edit
	n_connectors: int,
	items:        int,
	bytes:        u64,
}

scene_destroy :: proc(s: ^Scene) {
	if s == nil {return}
	dg.index_destroy(&s.index)
	dg.scratch_destroy(&s.qs)
	delete(s.slots)
	sidecar_destroy(&s.sidecar)
	if len(s.scene_id) > 0 {delete(s.scene_id, s.allocator)}
	s^ = {}
}

@(private)
stroke_pad :: proc(sw, miter: f64) -> f64 {
	return abs(sw) / 2.0 * max(miter, 1.5)
}

@(private)
rect_add_point :: proc(r: ^dg.World_Rect, have: ^bool, x, y: f64) {
	pr := dg.rect_from_xywh(x, y, 0, 0)
	if have^ {
		r^ = dg.rect_union(r^, pr)
	} else {
		r^ = pr
		have^ = true
	}
}

// Conservative world bounds of one evaluated element, before the stroke pad.
@(private)
shape_paint_bounds :: proc(el: ^dg.Element, shape: ^dg.Evaluated_Shape) -> (r: dg.World_Rect, ok: bool) {
	have := false
	for &p in shape.paths {
		for cmd in p.cmds {
			switch cmd.kind {
			case .Move_To, .Line_To:
				rect_add_point(&r, &have, cmd.p.x, cmd.p.y)
			case .Quad_To:
				rect_add_point(&r, &have, cmd.c1.x, cmd.c1.y)
				rect_add_point(&r, &have, cmd.p.x, cmd.p.y)
			case .Cubic_To:
				rect_add_point(&r, &have, cmd.c1.x, cmd.c1.y)
				rect_add_point(&r, &have, cmd.c2.x, cmd.c2.y)
				rect_add_point(&r, &have, cmd.p.x, cmd.p.y)
			case .Arc_To, .Close:
			}
		}
	}
	// Full ellipse bounds: the bounding circle of every local arc, mapped to the world.
	for &p in shape.local_paths {
		for cmd in p.cmds {
			if cmd.kind != .Arc_To {continue}
			wx, wy := dg.element_world(el, cmd.center.x, cmd.center.y)
			rad := max(abs(cmd.radii.x), abs(cmd.radii.y))
			rect_add_point(&r, &have, wx - rad, wy - rad)
			rect_add_point(&r, &have, wx + rad, wy + rad)
		}
	}
	for &p in shape.ports {
		rect_add_point(&r, &have, p.world_x, p.world_y)
	}
	for &h in shape.handles {
		rect_add_point(&r, &have, h.world_x, h.world_y)
	}
	for &t in shape.text_rects {
		rect_add_point(&r, &have, t.aabb.min_x, t.aabb.min_y)
		rect_add_point(&r, &have, t.aabb.max_x, t.aabb.max_y)
	}
	// The element box itself (selection outline and handles) and the evaluated bounds.
	box := dg.element_world_aabb(el, 0)
	rect_add_point(&r, &have, box.min_x, box.min_y)
	rect_add_point(&r, &have, box.max_x, box.max_y)
	// The missing-shape fallback label is drawn in the unrotated box (build_element).
	if shape.missing_shape {
		rect_add_point(&r, &have, el.x, el.y)
		rect_add_point(&r, &have, el.x + el.w, el.y + el.h)
	}
	rect_add_point(&r, &have, shape.world_aabb.min_x, shape.world_aabb.min_y)
	rect_add_point(&r, &have, shape.world_aabb.max_x, shape.world_aabb.max_y)
	return r, have && dg.rect_valid(r)
}

// Builds the scene candidate. On any error `s` still owns what was built: call
// `scene_destroy`. `s` must be a zero value.
scene_build :: proc(s: ^Scene, in_: ^Prepare_Input, limits: Limits, a: runtime.Allocator) -> Error {
	s^ = {}
	s.allocator = a
	s.revision = in_.scene_revision
	doc := in_.doc
	scene_id := in_.scene_id
	if len(scene_id) == 0 {scene_id = dg.doc_default_scene_id(doc)}
	sid, serr := strings.clone(scene_id, a)
	if serr != nil {return .Allocation}
	s.scene_id = sid
	s.n_elements = len(doc.elements)
	s.n_connectors = len(doc.connectors)
	dg.index_init(&s.index, a)
	dg.scratch_init(&s.qs, a)
	s.slots = make([dynamic]Item_Ref, 0, 0, a)
	if e := sidecar_build(&s.sidecar, in_.sidecar, limits, a); e != .None {return e}

	es: dg.Eval_Scratch
	dg.eval_scratch_init(&es, a)
	defer dg.eval_scratch_destroy(&es)
	route_buf := make([dynamic][2]f64, 0, 8, a)
	defer delete(route_buf)

	insert :: proc(sc: ^Scene, id, z: string, rect: dg.World_Rect, ref: Item_Ref) -> Error {
		if !dg.rect_valid(rect) {return .Bad_Input}
		if _, dup := dg.index_get(&sc.index, id); dup {return .Bad_Input}
		stored, ist := dg.index_upsert(&sc.index, id, z, rect)
		if ist != .Ok {return .Allocation}
		if !stored {return .Bad_Input}
		h, found := dg.index_handle(&sc.index, id)
		if !found {return .Bad_Input}
		for len(sc.slots) <= int(h) {
			if _, aerr := append(&sc.slots, Item_Ref{}); aerr != nil {return .Allocation}
		}
		sc.slots[h] = ref
		sc.items += 1
		return .None
	}

	for i in 0 ..< len(doc.elements) {
		el := &doc.elements[i]
		if el.hidden || !dg.element_in_scene(doc, el.scene, scene_id) {continue}
		if s.items >= limits.items {return .Limit}
		if !dg.is_finite(el.x) || !dg.is_finite(el.y) || !dg.is_finite(el.w) || !dg.is_finite(el.h) || !dg.is_finite(el.rot) {
			return .Bad_Input
		}
		def := dg.catalog_get(in_.catalog, el.shape)
		shape: dg.Evaluated_Shape
		st: dg.Status
		if def == nil {
			st = dg.fallback_shape(el, &shape, a, .Full)
		} else {
			st = dg.evaluate_shape(def, el, &es, &shape, a, .Full)
		}
		if st != .Ok {return .Allocation}
		bounds, bok := shape_paint_bounds(el, &shape)
		dg.evaluated_shape_destroy(&shape)
		if !bok {return .Bad_Input}
		defaults: Maybe(dg.Visual_Style)
		if def != nil {defaults = def.style_defaults}
		sw := dg.resolved_stroke_width(doc, defaults, el.class, el.style)
		fields := resolve_fields(doc, &s.sidecar, el.shape, def != nil, el.class, el.id, false)
		miter := 4.0
		if m, ok := fields.miter_limit.?; ok {miter = m}
		if !dg.is_finite(sw) || !dg.is_finite(miter) {return .Bad_Input}
		rect := dg.rect_expand(bounds, stroke_pad(sw, miter))
		if e := insert(s, el.id, el.z, rect, Item_Ref{false, i}); e != .None {return e}
	}
	for i in 0 ..< len(doc.connectors) {
		conn := &doc.connectors[i]
		if !dg.element_in_scene(doc, conn.scene, scene_id) {continue}
		if s.items >= limits.items {return .Limit}
		need := dg.route_capacity(conn)
		if resize(&route_buf, need) != nil {return .Allocation}
		routed, st := dg.route_connector(doc, in_.catalog, conn, nil, &es, route_buf[:])
		if st != .Ok {return .Geometry}
		if routed.count < 1 || routed.count > need {return .Geometry}
		pts := route_buf[:routed.count]
		box, bok := dg.rect_from_points(pts)
		if !bok {return .Bad_Input}
		// The label anchor moves with `label_offset` independently of the shaft.
		if !dg.is_finite(routed.label_pos.x) || !dg.is_finite(routed.label_pos.y) {return .Bad_Input}
		box = dg.rect_union(box, dg.rect_from_xywh(routed.label_pos.x, routed.label_pos.y, 0, 0))
		sw := dg.resolved_stroke_width(doc, nil, conn.class, conn.style)
		fields := resolve_fields(doc, &s.sidecar, "", false, conn.class, conn.id, true)
		miter := 4.0
		if m, ok := fields.miter_limit.?; ok {miter = m}
		if !dg.is_finite(sw) || !dg.is_finite(miter) {return .Bad_Input}
		head := max(max(sw, 1.0) * 4.0, 8.0) * 2.0
		rect := dg.rect_expand(box, stroke_pad(sw, miter) + head)
		if e := insert(s, conn.id, conn.z, rect, Item_Ref{true, i}); e != .None {return e}
	}
	if dg.scratch_ensure(&s.qs, &s.index) != .Ok {return .Allocation}
	// Checked: every term is bounded by `limits.items`, but the sum is still verified.
	b1, ok1 := checked_mul(u64(len(s.slots)), size_of(Item_Ref))
	b2, ok2 := checked_mul(u64(dg.index_slot_count(&s.index)), 128)
	b3, ok3 := checked_add(s.sidecar.bytes, b1)
	b4, ok4 := checked_add(b3, b2)
	if !(ok1 && ok2 && ok3 && ok4) || b4 > limits.retained_bytes {return .Limit}
	s.bytes = b4
	return .None
}

// Handles of the items whose paint bounds meet the world rectangle, ascending by (z, id)
// bytes. The slice is borrowed from the scene's query scratch until the next query.
scene_query :: proc(s: ^Scene, rect: dg.World_Rect) -> ([]u32, Error) {
	handles, st := dg.index_query_rect_handles(&s.index, rect, &s.qs)
	if st != .Ok {return nil, .Allocation}
	return handles, .None
}
