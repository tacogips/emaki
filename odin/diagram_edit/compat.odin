// compat.odin: checked catalog replacement for hot reload of external shape libraries.
//
// catalog_validate checks that every revision the session can reach (current, undo top to
// bottom, redo top to bottom) stays usable against a candidate catalog. It never mutates the
// session. catalog_stage / catalog_stage_restore / catalog_stage_commit let the host assemble a
// presenter against the candidate through the ordinary snapshot while keeping exact rollback
// information in a token. No revision, history link, document byte or batch result changes.
//
// The existing replace_catalog is unchanged: it checks current routing only and accepts
// stale-port warnings. The checks here are stricter by design (see odin/diagram_watch/design.md).
package emaki_diagram_edit

import dg "../diagram"
import "core:mem"

Compat_Code :: enum u8 {
	Ok,
	Missing_Shape, // an element names a shape the candidate does not define
	Missing_Adjustment, // a stored adjustment name is not declared by the shape
	Bad_Label, // a label key is not a slot (or "main") of the shape
	Missing_Element, // an attached endpoint names an absent element
	Missing_Port, // an attached endpoint names an undeclared port
	Stale_Port, // routing fell back with a warning
	Geometry, // evaluation or routing rejected the geometry
	Allocation, // scratch allocation failed
}

Compat_Stack :: enum u8 {
	Current,
	Undo,
	Redo,
}

// `id` borrows from the session revision and is valid until the next session mutation.
Compat_Report :: struct {
	code:  Compat_Code,
	stack: Compat_Stack,
	depth: int, // position from the top of the stack, zero for current
	id:    string,
}

// A deterministic semantic conflict (as opposed to a resource failure that may succeed later).
compat_is_semantic :: proc(code: Compat_Code) -> bool {
	switch code {
	case .Ok, .Allocation, .Geometry:
		return false
	case .Missing_Shape, .Missing_Adjustment, .Bad_Label, .Missing_Element, .Missing_Port, .Stale_Port:
		return true
	}
	return false
}

@(private = "file")
label_key_ok :: proc(def: ^dg.Shape_Def, key: string) -> bool {
	if len(def.label_slots) > 0 {
		for slot in def.label_slots {
			if slot.id == key {return true}
		}
		return false
	}
	if _, has := def.text_rect.?; has {
		return key == "main"
	}
	return false
}

@(private = "file")
fail :: proc(rep: ^Compat_Report, code: Compat_Code, stack: Compat_Stack, depth: int, id: string) -> bool {
	rep^ = Compat_Report {
		code  = code,
		stack = stack,
		depth = depth,
		id    = id,
	}
	return false
}

// One bounded scratch reused for every revision of a validation: a Region and the evaluator
// scratch that allocates from it. Keep it at one address while in use.
@(private = "file")
Compat_Scratch :: struct {
	region:  Region,
	scratch: dg.Eval_Scratch,
}

@(private = "file")
compat_scratch_init :: proc(c: ^Compat_Scratch, backing: mem.Allocator, chunk: int) {
	region_init(&c.region, backing, chunk)
	dg.eval_scratch_init(&c.scratch, region_allocator(&c.region))
}

// Forgets everything the previous revision allocated; keeps one chunk.
@(private = "file")
compat_scratch_reset :: proc(c: ^Compat_Scratch) {
	dg.eval_scratch_destroy(&c.scratch)
	region_reset(&c.region)
	dg.eval_scratch_init(&c.scratch, region_allocator(&c.region))
}

@(private = "file")
compat_scratch_destroy :: proc(c: ^Compat_Scratch) {
	dg.eval_scratch_destroy(&c.scratch)
	region_free(&c.region)
}

@(private = "file")
rev_compat :: proc(
	sc: ^Compat_Scratch,
	doc: ^Doc,
	geo: ^dg.Diagram_Doc,
	catalog: ^dg.Shape_Catalog,
	stack: Compat_Stack,
	depth: int,
	rep: ^Compat_Report,
) -> bool {
	compat_scratch_reset(sc)
	// Names, adjustments and labels first: pure lookups.
	for i in 0 ..< len(doc.elements) {
		el := &doc.elements[i]
		def := dg.catalog_get(catalog, el.shape)
		if def == nil {return fail(rep, .Missing_Shape, stack, depth, el.id)}
		for a in el.adj {
			found := false
			for av in def.av_lst {
				if av.name == a.name {
					found = true
					break
				}
			}
			if !found {return fail(rep, .Missing_Adjustment, stack, depth, el.id)}
		}
		for lab in el.labels {
			if !label_key_ok(def, lab.key) {return fail(rep, .Bad_Label, stack, depth, el.id)}
		}
	}
	// Endpoint references.
	for i in 0 ..< len(geo.connectors) {
		conn := &geo.connectors[i]
		for k in 0 ..< 2 {
			ep := conn.from
			if k == 1 {ep = conn.to}
			att, is_att := ep.(dg.Attached_Endpoint)
			if !is_att {continue}
			target := dg.doc_find_element(geo, att.el)
			if target == nil {return fail(rep, .Missing_Element, stack, depth, conn.id)}
			def := dg.catalog_get(catalog, target.shape)
			if def == nil {return fail(rep, .Missing_Shape, stack, depth, target.id)}
			port_found := false
			for p in def.ports {
				if p.id == att.port {
					port_found = true
					break
				}
			}
			if !port_found {return fail(rep, .Missing_Port, stack, depth, conn.id)}
		}
	}
	// Evaluation and routing against bounded private scratch.
	ta := region_allocator(&sc.region)
	scratch := &sc.scratch
	for i in 0 ..< len(geo.elements) {
		el := &geo.elements[i]
		def := dg.catalog_get(catalog, el.shape)
		if def == nil {return fail(rep, .Missing_Shape, stack, depth, el.id)}
		ev: dg.Evaluated_Shape
		st := dg.evaluate_shape(def, el, scratch, &ev, ta)
		if st == .Out_Of_Memory {return fail(rep, .Allocation, stack, depth, el.id)}
		if st != .Ok {return fail(rep, .Geometry, stack, depth, el.id)}
		dg.evaluated_shape_destroy(&ev)
	}
	if len(geo.connectors) == 0 {return true}
	obstacles, e1 := make([]dg.World_Rect, len(geo.elements), ta)
	if e1 != nil {return fail(rep, .Allocation, stack, depth, "")}
	for i in 0 ..< len(geo.elements) {
		obstacles[i] = dg.element_world_aabb(&geo.elements[i], 0.0)
	}
	cap := 2
	for i in 0 ..< len(geo.connectors) {
		cap = max(cap, dg.route_capacity(&geo.connectors[i]))
	}
	buf, e2 := make([][2]f64, cap, ta)
	if e2 != nil {return fail(rep, .Allocation, stack, depth, "")}
	for i in 0 ..< len(geo.connectors) {
		conn := &geo.connectors[i]
		routed, st := dg.route_connector(geo, catalog, conn, obstacles, scratch, buf)
		if st == .Out_Of_Memory {return fail(rep, .Allocation, stack, depth, conn.id)}
		if st != .Ok {return fail(rep, .Geometry, stack, depth, conn.id)}
		if routed.warning.kind != .None {return fail(rep, .Stale_Port, stack, depth, conn.id)}
	}
	return true
}

// Whether every reachable revision stays valid against `catalog`. Reads only. On false `rep`
// describes the first failure in the order current, undo (top first), redo (top first).
catalog_validate :: proc(s: ^Session, catalog: ^dg.Shape_Catalog, rep: ^Compat_Report) -> bool {
	rep^ = Compat_Report{}
	if catalog == nil {
		rep.code = .Missing_Shape
		return false
	}
	sc: Compat_Scratch
	compat_scratch_init(&sc, s.allocator, s.chunk_size)
	defer compat_scratch_destroy(&sc)
	if !rev_compat(&sc, &s.current.doc, &s.current.geo, catalog, .Current, 0, rep) {return false}
	depth := 0
	for cur := s.undo_top; cur != nil; cur = cur.link {
		if !rev_compat(&sc, &cur.doc, &cur.geo, catalog, .Undo, depth, rep) {return false}
		depth += 1
	}
	depth = 0
	for cur := s.redo_top; cur != nil; cur = cur.link {
		if !rev_compat(&sc, &cur.doc, &cur.geo, catalog, .Redo, depth, rep) {return false}
		depth += 1
	}
	return true
}

// The same checks for a parsed document that has no session yet, so a startup document can be
// refused before edit.session_init takes ownership of anything. A structurally invalid document
// passes here: session_init reports that with its own status. `rep.id` is cleared because the
// projection it borrowed from is freed on return; callers use code, stack and depth.
catalog_validate_doc :: proc(
	doc: ^Doc,
	catalog: ^dg.Shape_Catalog,
	allocator: mem.Allocator,
	rep: ^Compat_Report,
) -> bool {
	rep^ = Compat_Report{}
	if catalog == nil {
		rep.code = .Missing_Shape
		return false
	}
	if !doc_validate(doc) {return true}
	proj: Region
	region_init(&proj, allocator, 0)
	defer region_free(&proj)
	geo, ok := project_doc(region_allocator(&proj), doc)
	if !ok {
		rep.code = .Allocation
		return false
	}
	sc: Compat_Scratch
	compat_scratch_init(&sc, allocator, 0)
	defer compat_scratch_destroy(&sc)
	if !rev_compat(&sc, doc, &geo, catalog, .Current, 0, rep) {
		rep.id = ""
		return false
	}
	return true
}

// Rollback information for a staged catalog: exactly the previous pointer and generation.
Catalog_Token :: struct {
	active:     bool,
	catalog:    ^dg.Shape_Catalog,
	generation: u64,
}

// Installs `catalog` and generation + 1 so a presenter can be assembled against the candidate
// through snapshot. Refused (and nothing changes) when a token is already active, the catalog is
// nil or the generation is at its maximum.
catalog_stage :: proc(s: ^Session, catalog: ^dg.Shape_Catalog, tok: ^Catalog_Token) -> bool {
	if tok.active || catalog == nil || s.generation == max(u64) {return false}
	tok^ = Catalog_Token {
		active     = true,
		catalog    = s.catalog,
		generation = s.generation,
	}
	s.catalog = catalog
	s.generation += 1
	return true
}

// Undoes catalog_stage exactly. Consumes the token. False when no token is active.
catalog_stage_restore :: proc(s: ^Session, tok: ^Catalog_Token) -> bool {
	if !tok.active {return false}
	s.catalog = tok.catalog
	s.generation = tok.generation
	tok^ = Catalog_Token{}
	return true
}

// Keeps the staged catalog and generation. Consumes the token once.
catalog_stage_commit :: proc(s: ^Session, tok: ^Catalog_Token) -> bool {
	if !tok.active || s.generation != tok.generation + 1 {return false}
	tok^ = Catalog_Token{}
	return true
}
