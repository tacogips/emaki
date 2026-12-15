// reducer_test.odin: Rust-fixture translations, identity, atomicity, history, geometry and
// integration checks for the typed reducer, session and projection.
#+test
package emaki_diagram_edit

import dg "../diagram"
import "core:math"
import "core:mem"
import "core:testing"

// ---------------------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------------------

// Shapes "rect" (100x50) and "box" (100x100). Ports: "r" right middle, "l" left middle and
// "top" (a spanned port along the top edge). Without ports the shapes have none.
Fixture :: struct {
	cmds: [5]dg.Path_Cmd,
	paths: [1]dg.Path_Def,
	ports:   [3]dg.Port_Def,
	shapes:  [2]dg.Shape_Def,
	catalog: dg.Shape_Catalog,
}

fixture_init :: proc(f: ^Fixture, with_ports: bool) {
	// Geometry hit tests use the filled outline, not the catalog bounds.
	lo, hi := dg.coord_lit(0), dg.coord_lit(100)
	f.cmds = {
		{kind = .Move_To, c = {lo, lo, {}, {}, {}, {}}},
		{kind = .Ln_To, c = {hi, lo, {}, {}, {}, {}}},
		{kind = .Ln_To, c = {hi, hi, {}, {}, {}, {}}},
		{kind = .Ln_To, c = {lo, hi, {}, {}, {}, {}}},
		{kind = .Close},
	}
	f.paths[0] = {w = i64(100), h = i64(100), fill = .Norm, cmds = f.cmds[:]}
	f.ports[0] = dg.Port_Def {
		id = "r",
		x  = dg.coord_var("r"),
		y  = dg.coord_var("vc"),
	}
	f.ports[1] = dg.Port_Def {
		id = "l",
		x  = dg.coord_lit(0),
		y  = dg.coord_var("vc"),
	}
	f.ports[2] = dg.Port_Def {
		id   = "top",
		x    = dg.coord_var("hc"),
		y    = dg.coord_lit(0),
		span = dg.Port_Span{dg.coord_lit(0), dg.coord_lit(0), dg.coord_var("r"), dg.coord_lit(0)},
	}
	n := 3 if with_ports else 0
	f.shapes[0] = dg.Shape_Def {
		id           = "rect",
		default_size = {100, 50},
		ports        = f.ports[:n],
		path_lst     = f.paths[:],
	}
	f.shapes[1] = dg.Shape_Def {
		id           = "box",
		default_size = {100, 100},
		ports        = f.ports[:n],
		path_lst     = f.paths[:],
	}
	f.catalog = dg.Shape_Catalog {
		shapes = f.shapes[:],
	}
}

make_session :: proc(s: ^Session, f: ^Fixture, a: mem.Allocator) -> bool {
	o: Owned_Doc
	if !doc_new(&o, "doc", "Title", context.allocator) {return false}
	defer doc_destroy(&o)
	return session_init(s, &o.doc, &f.catalog, a) == .Ok
}

capture :: proc(s: ^Session) -> Owned_Doc {
	o: Owned_Doc
	ok := doc_clone(&o, &s.current.doc, context.allocator)
	assert(ok)
	return o
}

run :: proc(s: ^Session, ops: []Reducer_Op) -> Batch_Result {
	res: Batch_Result
	apply_batch(s, ops, &res, context.allocator)
	return res
}

hit_at :: proc(s: ^Session, x, y: f64) -> (dg.Hit_Kind, string) {
	snap := snapshot(s)
	ps: dg.Prepared_Scene
	if dg.scene_build(&ps, snap.geo, snap.catalog, "main", context.allocator) != .Ok {return .None, ""}
	defer dg.scene_destroy(&ps)
	qs: dg.Query_Scratch
	dg.scratch_init(&qs, context.allocator)
	defer dg.scratch_destroy(&qs)
	if dg.scene_scratch_ensure(&ps, &qs) != .Ok {return .None, ""}
	hit, st := dg.scene_hit_point(&ps, &qs, x, y, 1.0)
	if st != .Ok {return .None, ""}
	return hit.kind, hit.id
}

// ---------------------------------------------------------------------------------------
// Field tables, identity and prefixes
// ---------------------------------------------------------------------------------------

@(test)
known_fields_match_rust :: proc(t: ^testing.T) {
	testing.expect_value(t, len(known_op_fields("add_element")), 17)
	testing.expect_value(t, len(known_op_fields("update_element")), 18)
	testing.expect_value(t, len(known_op_fields("move_elements")), 4)
	testing.expect_value(t, len(known_op_fields("delete_elements")), 3)
	testing.expect_value(t, len(known_op_fields("add_connector")), 19)
	testing.expect_value(t, len(known_op_fields("update_connector")), 17)
	testing.expect_value(t, len(known_op_fields("delete_connectors")), 2)
	testing.expect_value(t, len(known_op_fields("upsert_style")), 4)
	testing.expect_value(t, len(known_op_fields("delete_style")), 2)
	testing.expect_value(t, len(known_op_fields("set_scene_meta")), 4)
	add := known_op_fields("add_element")
	has_ref, has_flip := false, false
	for f in add {
		has_ref = has_ref || f == "ref"
		has_flip = has_flip || f == "flipX"
	}
	testing.expect(t, has_ref && has_flip, "ref and flipX spellings")
	testing.expect(t, known_op_fields("unknown") == nil, "unknown tag has no table")
}

@(test)
short_ids_and_resolution :: proc(t: ^testing.T) {
	reg: Region
	region_init(&reg, context.allocator)
	defer region_free(&reg)
	a := region_allocator(&reg)

	pairs, ok := short_ids_core([]string{"unique-id", "abcdef-two", "abcdef-one", "abcdef-one"}, a)
	testing.expect(t, ok && len(pairs) == 3, "sorted and deduplicated")
	testing.expect_value(t, pairs[0].prefix, "abcdef-o")
	testing.expect_value(t, pairs[1].prefix, "abcdef-t")
	testing.expect_value(t, pairs[2].prefix, "unique")

	els := []Element{{id = "abcdef-one"}, {id = "abcdef-two"}, {id = "unique-id"}}
	r := resolve_core(els, nil, nil, "abcde", a)
	testing.expect_value(t, r.status, Resolve_Status.Not_Found)
	r = resolve_core(els, nil, nil, "abcdef", a)
	testing.expect_value(t, r.status, Resolve_Status.Ambiguous)
	testing.expect(t, len(r.candidates) == 2 && r.candidates[0] == "abcdef-one" && r.candidates[1] == "abcdef-two", "all candidates sorted")
	r = resolve_core(els, nil, nil, "abcdef-o", a)
	testing.expect(t, r.status == .Found && r.id == "abcdef-one", "unique prefix")
	r = resolve_core(els, nil, nil, "unique", a)
	testing.expect(t, r.status == .Found && r.id == "unique-id", "unique id by prefix")
	refs := []Ref_Binding{{"abcdef-one", "unique-id"}}
	r = resolve_core(els, nil, refs, "abcdef-one", a)
	testing.expect(t, r.status == .Found && r.id == "unique-id", "a ref shadows a literal id")

	// An ID that prefixes another still resolves exactly, and so does its display prefix.
	nested := []Element{{id = "abcdefg"}, {id = "abcdefgh"}}
	r = resolve_core(nested, nil, nil, "abcdefg", a)
	testing.expect(t, r.status == .Found && r.id == "abcdefg", "exact beats prefix")
	np, nok := short_ids_core([]string{"abcdefg", "abcdefgh"}, a)
	testing.expect(t, nok, "short ids")
	for p in np {
		rr := resolve_core(nested, nil, nil, p.prefix, a)
		testing.expect(t, rr.status == .Found && rr.id == p.id, "display prefix resolves to its id")
	}

	// Both kinds are searched together; short queries match only exactly.
	conns := []Connector{{id = "abcdef-2"}}
	r = resolve_core([]Element{{id = "abcdef-1"}}, conns, nil, "abcdef", a)
	testing.expect_value(t, r.status, Resolve_Status.Ambiguous)
	r = resolve_core(els, nil, nil, "abc", a)
	testing.expect_value(t, r.status, Resolve_Status.Not_Found)

	// Prefixes break only at UTF-8 character boundaries (three-byte characters here).
	mb, mok := short_ids_core([]string{"日本語", "日本x"}, a)
	testing.expect(t, mok && len(mb) == 2, "multibyte pair")
	for p in mb {
		if p.id == "日本語" {testing.expect_value(t, p.prefix, "日本語")}
		if p.id == "日本x" {testing.expect_value(t, p.prefix, "日本x")}
	}
}

// ---------------------------------------------------------------------------------------
// End to end: edits, projection, history and real geometry
// ---------------------------------------------------------------------------------------

@(test)
session_end_to_end :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	testing.expect_value(t, generation(&s), u64(1))

	ops := []Reducer_Op {
		Add_Element{ref_name = "a", shape = "rect", x = 0, y = 0},
		Add_Element{ref_name = "b", shape = "rect", x = 300, y = 0},
		Add_Connector{ref_name = "c", from = Attached_Ep{el = "a", port = "r"}, to = Attached_Ep{el = "b", port = "l"}},
		Move_Elements{ids = []string{"a"}, dx = 0, dy = 0},
	}
	res := run(&s, ops)
	defer batch_result_destroy(&res)
	testing.expect(t, res.ok && res.failure == .None, "batch applied")
	testing.expect_value(t, len(res.created), 3)
	testing.expect_value(t, res.created[0].id, "diagram-00000001")
	testing.expect_value(t, res.created[1].id, "diagram-00000002")
	testing.expect_value(t, res.created[2].id, "diagram-00000003")
	testing.expect_value(t, res.touched, 4)
	testing.expect(t, res.can_undo && !res.can_redo, "one undo entry")
	testing.expect_value(t, res.generation, u64(2))

	d := &s.current.doc
	testing.expect_value(t, len(d.elements), 2)
	testing.expect_value(t, len(d.connectors), 1)
	from, is_att := d.connectors[0].from.(Attached_Ep)
	testing.expect(t, is_att && from.el == "diagram-00000001", "ref resolved to the full id")
	// The default size came from the catalog and the projection matches the full record.
	testing.expect_value(t, d.elements[0].w, 100.0)
	testing.expect_value(t, d.elements[0].h, 50.0)
	snap := snapshot(&s)
	testing.expect_value(t, len(snap.geo.elements), 2)
	testing.expect_value(t, snap.geo.elements[1].x, 300.0)
	testing.expect_value(t, snap.geo.connectors[0].id, d.connectors[0].id)

	// Real geometry: element body, then the straight connector between the two ports.
	kind, id := hit_at(&s, 50, 25)
	testing.expect(t, kind == .Element && id == "diagram-00000001", "element hit")
	kind, id = hit_at(&s, 200, 25)
	testing.expect(t, kind == .Connector && id == "diagram-00000003", "connector hit")
	kind, _ = hit_at(&s, 200, 400)
	testing.expect_value(t, kind, dg.Hit_Kind.None)

	after := capture(&s)
	defer doc_destroy(&after)
	info := undo(&s)
	testing.expect(t, info.changed && !info.can_undo && info.can_redo, "undo")
	testing.expect_value(t, info.generation, u64(3))
	testing.expect_value(t, len(s.current.doc.elements), 0)
	kind, _ = hit_at(&s, 50, 25)
	testing.expect_value(t, kind, dg.Hit_Kind.None)
	info = redo(&s)
	testing.expect(t, info.changed && info.can_undo && !info.can_redo, "redo")
	testing.expect(t, doc_equal(&s.current.doc, &after.doc), "redo restores the committed document")
	kind, id = hit_at(&s, 50, 25)
	testing.expect(t, kind == .Element && id == "diagram-00000001", "geometry after redo")
	info = redo(&s)
	testing.expect(t, !info.changed, "redo unavailable")
}

@(test)
failing_batch_leaves_state_unchanged :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	first := run(&s, []Reducer_Op{Add_Element{id = "e1", shape = "rect", x = 1, y = 2}})
	defer batch_result_destroy(&first)
	testing.expect(t, first.ok, "setup")
	undo(&s) // leaves a redo entry that a failure must not clear
	before := capture(&s)
	defer doc_destroy(&before)
	gen := generation(&s)

	bad := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "e2", shape = "rect", x = 0, y = 0},
			Add_Element{id = "e3", shape = "rect", x = 0, y = 0},
			Add_Connector{from = Attached_Ep{el = "e2", port = "r"}, to = Attached_Ep{el = "e3", port = "nope"}},
		},
	)
	defer batch_result_destroy(&bad)
	testing.expect(t, !bad.ok && bad.failure == .Reducer, "failed")
	testing.expect_value(t, bad.error.code, Error_Code.Invalid_Port)
	idx, _ := bad.error.op_index.?
	testing.expect_value(t, idx, 2)
	fld, _ := bad.error.field.?
	testing.expect_value(t, fld, "to.port")
	testing.expect_value(t, bad.error.message, "port not found")
	testing.expect_value(t, len(bad.error.candidates), 0)
	testing.expect(t, doc_equal(&s.current.doc, &before.doc), "document unchanged")
	testing.expect_value(t, generation(&s), gen)
	testing.expect_value(t, s.undo_len, 0)
	testing.expect_value(t, s.redo_len, 1)

	// The first failing code wins: invalid shape before size before duplicate id.
	multi := run(
		&s,
		[]Reducer_Op{Add_Element{id = "e1", shape = "missing", x = 0, y = 0, w = -1.0}},
	)
	defer batch_result_destroy(&multi)
	testing.expect_value(t, multi.error.code, Error_Code.Invalid_Shape)
	size := run(&s, []Reducer_Op{Add_Element{shape = "rect", x = 0, y = 0, w = 0.0}})
	defer batch_result_destroy(&size)
	testing.expect_value(t, size.error.code, Error_Code.Invalid_Geometry)
	sfld, _ := size.error.field.?
	testing.expect_value(t, sfld, "w")
	// e1 exists only in the redo revision, so a duplicate needs it to be re-added first.
	redo(&s)
	dup := run(&s, []Reducer_Op{Add_Element{id = "e1", shape = "rect", x = 0, y = 0}})
	defer batch_result_destroy(&dup)
	testing.expect_value(t, dup.error.code, Error_Code.Duplicate_Id)
	// A missing scene fails with scene as the field; a wrong kind reports element not found.
	scene := run(&s, []Reducer_Op{Set_Scene_Meta{scene = "nope", name = "x"}})
	defer batch_result_destroy(&scene)
	testing.expect_value(t, scene.error.code, Error_Code.Not_Found)
	kind := run(&s, []Reducer_Op{Delete_Connectors{ids = []string{"e1"}}})
	defer batch_result_destroy(&kind)
	testing.expect_value(t, kind.error.message, "connector not found")
	testing.expect_value(t, len(kind.error.candidates), 0)
}

@(test)
prefix_ids_in_batches :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	setup := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "abcdef-one", shape = "rect", x = 0, y = 0},
			Add_Element{id = "abcdef-two", shape = "rect", x = 0, y = 0},
		},
	)
	defer batch_result_destroy(&setup)
	testing.expect(t, setup.ok, "setup")

	ambiguous := run(&s, []Reducer_Op{Move_Elements{ids = []string{"abcdef"}, dx = 1}})
	defer batch_result_destroy(&ambiguous)
	testing.expect_value(t, ambiguous.error.code, Error_Code.Ambiguous_Id)
	testing.expect_value(t, ambiguous.error.message, "could not resolve ID: abcdef")
	testing.expect_value(t, len(ambiguous.error.candidates), 2)
	testing.expect_value(t, ambiguous.error.candidates[0], "abcdef-one")
	miss := run(&s, []Reducer_Op{Move_Elements{ids = []string{"abcde"}, dx = 1}})
	defer batch_result_destroy(&miss)
	testing.expect_value(t, miss.error.code, Error_Code.Not_Found)
	fld, _ := miss.error.field.?
	testing.expect_value(t, fld, "ids")
	ok := run(&s, []Reducer_Op{Move_Elements{ids = []string{"abcdef-o", "abcdef-one"}, dx = 5, dy = 0}})
	defer batch_result_destroy(&ok)
	testing.expect(t, ok.ok, "unique prefix and exact id resolve")
	testing.expect_value(t, ok.touched, 2) // duplicates count per occurrence
	testing.expect_value(t, s.current.doc.elements[0].x, 10.0)

	// Refs: rebinding wins, deletion leaves the binding in place and the stale ref then fails.
	refs := run(
		&s,
		[]Reducer_Op {
			Add_Element{ref_name = "n", id = "first-id", shape = "rect", x = 0, y = 0},
			Add_Element{ref_name = "n", id = "second-id", shape = "rect", x = 0, y = 0},
			Update_Element{id = "n", x = 42.0},
			Delete_Elements{ids = []string{"n"}},
		},
	)
	defer batch_result_destroy(&refs)
	testing.expect(t, refs.ok, "refs")
	testing.expect_value(t, len(refs.created), 2) // created ids survive deletion in the result
	testing.expect_value(t, refs.created[1].id, "second-id")
	stale := run(
		&s,
		[]Reducer_Op {
			Add_Element{ref_name = "m", id = "third-id", shape = "rect", x = 0, y = 0},
			Delete_Elements{ids = []string{"m"}},
			Move_Elements{ids = []string{"m"}, dx = 1},
		},
	)
	defer batch_result_destroy(&stale)
	testing.expect_value(t, stale.error.message, "element not found")
	sidx, _ := stale.error.op_index.?
	testing.expect_value(t, sidx, 2)

	// Generated ids reuse gaps, including inside a batch.
	gaps := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "diagram-00000001", shape = "rect", x = 0, y = 0},
			Add_Element{shape = "rect", x = 0, y = 0},
			Add_Element{shape = "rect", x = 0, y = 0},
		},
	)
	defer batch_result_destroy(&gaps)
	testing.expect(t, gaps.ok, "gaps")
	testing.expect_value(t, gaps.created[1].id, "diagram-00000002")
	testing.expect_value(t, gaps.created[2].id, "diagram-00000003")
}

@(test)
delete_modes_use_real_port_geometry :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	setup := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "a", shape = "rect", x = 10, y = 20},
			Add_Element{id = "b", shape = "rect", x = 400, y = 0},
			Add_Connector{id = "k", from = Attached_Ep{el = "a", port = "r", extra = []Extra_Entry{{"future", Opaque{[]byte{1, 2}}}}}, to = Attached_Ep{el = "b", port = "l"}},
			Add_Connector{id = "self", from = Attached_Ep{el = "a", port = "r"}, to = Attached_Ep{el = "a", port = "l"}},
			Move_Elements{ids = []string{"a"}, dx = 5, dy = 0},
		},
	)
	defer batch_result_destroy(&setup)
	testing.expect(t, setup.ok, "setup")

	// Detach keeps the actual world points: right-middle (115, 45) and left-middle (15, 45).
	det := run(&s, []Reducer_Op{Delete_Elements{ids = []string{"a"}, mode = .Detach}})
	defer batch_result_destroy(&det)
	testing.expect(t, det.ok, "detach")
	testing.expect_value(t, len(s.current.doc.connectors), 2)
	f0, is_free := s.current.doc.connectors[0].from.(Free_Ep)
	testing.expect(t, is_free && f0.pt == [2]f64{115, 45}, "detached from point")
	testing.expect_value(t, len(f0.extra), 0) // a fresh endpoint has no extras
	_, to_att := s.current.doc.connectors[0].to.(Attached_Ep)
	testing.expect(t, to_att, "unaffected endpoint keeps its attachment")
	sf, sf_free := s.current.doc.connectors[1].from.(Free_Ep)
	st, st_free := s.current.doc.connectors[1].to.(Free_Ep)
	testing.expect(t, sf_free && st_free && sf.pt == [2]f64{115, 45} && st.pt == [2]f64{15, 45}, "self loop detached on both ends")

	undo(&s)
	casc := run(&s, []Reducer_Op{Delete_Elements{ids = []string{"a"}}})
	defer batch_result_destroy(&casc)
	testing.expect(t, casc.ok, "cascade")
	testing.expect_value(t, len(s.current.doc.connectors), 0)
	testing.expect_value(t, len(s.current.doc.elements), 1)
	testing.expect_value(t, casc.touched, 1)
}

@(test)
endpoint_validation_and_shape_change :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	setup := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "a", shape = "rect", x = 0, y = 0},
			Add_Element{id = "b", shape = "box", x = 0, y = 0},
		},
	)
	defer batch_result_destroy(&setup)
	testing.expect(t, setup.ok, "setup")

	check := proc(t: ^testing.T, s: ^Session, pos: Maybe(f64), port: string, code: Maybe(Error_Code), field: string) {
		res := run(&s^, []Reducer_Op{Add_Connector{from = Attached_Ep{el = "a", port = port, pos = pos}, to = Free_Ep{pt = {1, 1}}}})
		defer batch_result_destroy(&res)
		if want, has := code.?; has {
			testing.expect_value(t, res.error.code, want)
			fld, _ := res.error.field.?
			testing.expect_value(t, fld, field)
		} else {
			testing.expect(t, res.ok, "accepted")
			undo(s)
		}
	}
	check(t, &s, 0.5, "top", nil, "")
	check(t, &s, 0.0, "top", nil, "")
	check(t, &s, 1.0, "top", nil, "")
	check(t, &s, 1.5, "top", Error_Code.Invalid_Port, "from.pos")
	check(t, &s, -0.1, "top", Error_Code.Invalid_Port, "from.pos")
	check(t, &s, 0.5, "r", Error_Code.Invalid_Port, "from.pos") // point-only port
	check(t, &s, nil, "r", nil, "")
	check(t, &s, nil, "missing", Error_Code.Invalid_Port, "from.port")
	nan := math.nan_f64()
	check(t, &s, nan, "top", Error_Code.Invalid_Port, "from.pos")

	// The original f64 position is stored, not the quantized one.
	res := run(&s, []Reducer_Op{Add_Connector{id = "k", from = Attached_Ep{el = "a", port = "top", pos = 0.12345}, to = Attached_Ep{el = "b", port = "r"}}})
	defer batch_result_destroy(&res)
	testing.expect(t, res.ok, "quantized position accepted")
	att, _ := s.current.doc.connectors[0].from.(Attached_Ep)
	stored, has_pos := att.pos.?
	testing.expect(t, has_pos && stored == 0.12345, "the supplied position is stored unquantized")
	q, qok := dg.quantize_pos(0.12345)
	testing.expect(t, qok && q == 1235, "0.12345 quantizes to 1235")

	// Changing a shape revalidates attachments; resubmitting the same shape does not.
	same := run(&s, []Reducer_Op{Update_Element{id = "a", shape = "rect", x = 3.0}})
	defer batch_result_destroy(&same)
	testing.expect(t, same.ok, "same shape")
	// A second catalog entry with no ports invalidates the attachment on a real shape change.
	nofx: Fixture
	fixture_init(&nofx, false)
	rep: Catalog_Result
	replace_catalog(&s, &nofx.catalog, &rep, context.allocator)
	defer catalog_result_destroy(&rep)
	testing.expect_value(t, rep.status, Status.Ok)
	testing.expect_value(t, len(rep.warnings), 1)
	testing.expect_value(t, rep.warnings[0].message, "missing shape or port a.top")
	other := run(&s, []Reducer_Op{Update_Element{id = "a", shape = "box"}})
	defer batch_result_destroy(&other)
	testing.expect_value(t, other.error.code, Error_Code.Invalid_Port)
	moved := run(&s, []Reducer_Op{Move_Elements{ids = []string{"b"}, dx = 1, dy = 1}})
	defer batch_result_destroy(&moved)
	testing.expect(t, moved.ok, "unrelated edits succeed with stale ports")
}

@(test)
style_cycles_and_scene_meta :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	good := run(
		&s,
		[]Reducer_Op {
			Upsert_Style{id = "a", extends = "missing", style = Visual_Style{fill = "red"}},
			Upsert_Style{id = "b", extends = "a", style = Visual_Style{stroke_width = 3.0}},
		},
	)
	defer batch_result_destroy(&good)
	testing.expect(t, good.ok, "dangling parent terminates")
	closing := run(&s, []Reducer_Op{Upsert_Style{id = "missing", extends = "b", style = Visual_Style{}}})
	defer batch_result_destroy(&closing)
	testing.expect_value(t, closing.error.code, Error_Code.Cycle_Detected)
	self := run(&s, []Reducer_Op{Upsert_Style{id = "z", extends = "z", style = Visual_Style{}}})
	defer batch_result_destroy(&self)
	testing.expect_value(t, self.error.code, Error_Code.Cycle_Detected)
	fld, _ := self.error.field.?
	testing.expect_value(t, fld, "extends")

	// An upsert replaces style and extends (clearing the parent) and keeps class extras.
	clear_parent := run(&s, []Reducer_Op{Upsert_Style{id = "b", style = Visual_Style{stroke = "blue"}}})
	defer batch_result_destroy(&clear_parent)
	testing.expect(t, clear_parent.ok, "clear parent")
	b := s.current.doc.styles[1]
	stroke, has_stroke := b.style.stroke.?
	_, has_width := b.style.stroke_width.?
	testing.expect(t, b.extends == nil && !has_width && has_stroke && stroke == "blue", "replaced whole style")
	del := run(&s, []Reducer_Op{Delete_Style{id = "a"}, Delete_Style{id = "nope"}})
	defer batch_result_destroy(&del)
	testing.expect_value(t, del.error.code, Error_Code.Not_Found)
	testing.expect_value(t, del.error.message, "style not found")
	testing.expect_value(t, len(s.current.doc.styles), 2)

	// A chain longer than the geometry helper's 256-class limit is still checked.
	chain := make([]Reducer_Op, 300, context.allocator)
	defer delete(chain)
	names := make([]string, 300, context.allocator)
	defer delete(names)
	buf := make([]u8, 300 * 8, context.allocator)
	defer delete(buf)
	for i in 0 ..< 300 {
		name := string(buf[i * 8:i * 8 + 8])
		n := i
		for k := 7; k >= 0; k -= 1 {
			buf[i * 8 + k] = u8('a' + n % 26)
			n /= 26
		}
		names[i] = name
	}
	for i in 0 ..< 300 {
		parent: Maybe(string)
		if i > 0 {parent = names[i - 1]}
		chain[i] = Upsert_Style{id = names[i], extends = parent, style = Visual_Style{}}
	}
	long := run(&s, chain)
	defer batch_result_destroy(&long)
	testing.expect(t, long.ok, "long acyclic chain")
	close := run(&s, []Reducer_Op{Upsert_Style{id = names[0], extends = names[299], style = Visual_Style{}}})
	defer batch_result_destroy(&close)
	testing.expect_value(t, close.error.code, Error_Code.Cycle_Detected)

	// Scene selection: first scene by default, exact scene when given, NotFound otherwise.
	meta := run(&s, []Reducer_Op{Set_Scene_Meta{name = "Renamed", routing = Scene_Routing{routing = .Orthogonal, avoid = true}}})
	defer batch_result_destroy(&meta)
	testing.expect(t, meta.ok, "scene meta")
	testing.expect_value(t, s.current.doc.scenes[0].name, "Renamed")
	sr, has_routing := s.current.doc.scenes[0].routing.?
	avoid, has_avoid := sr.avoid.?
	testing.expect(t, has_routing && sr.routing == .Orthogonal && has_avoid && avoid, "routing replaced whole")
}

@(test)
history_semantics :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	none := undo(&s)
	testing.expect(t, !none.changed && !none.can_undo && !none.can_redo, "undo on empty")
	testing.expect_value(t, none.generation, u64(1))
	empty := run(&s, nil)
	defer batch_result_destroy(&empty)
	testing.expect(t, empty.ok && !empty.can_undo && empty.generation == 1, "empty batch")

	r1 := run(&s, []Reducer_Op{Add_Element{id = "a", shape = "rect", x = 0, y = 0}})
	defer batch_result_destroy(&r1)
	// An equal-value edit and an empty id list each still make one undo entry.
	r2 := run(&s, []Reducer_Op{Move_Elements{ids = []string{"a"}, dx = 0, dy = 0}})
	defer batch_result_destroy(&r2)
	r3 := run(&s, []Reducer_Op{Delete_Connectors{ids = []string{}}})
	defer batch_result_destroy(&r3)
	testing.expect(t, r1.ok && r2.ok && r3.ok && r3.touched == 0, "three entries")
	testing.expect_value(t, s.undo_len, 3)
	undo(&s)
	undo(&s)
	testing.expect_value(t, s.redo_len, 2)

	// The empty batch and a failing batch preserve redo; a successful one disposes it.
	again := run(&s, nil)
	defer batch_result_destroy(&again)
	testing.expect_value(t, s.redo_len, 2)
	bad := run(&s, []Reducer_Op{Delete_Style{id = "nope"}})
	defer batch_result_destroy(&bad)
	testing.expect_value(t, s.redo_len, 2)
	gen := generation(&s)
	branch := run(&s, []Reducer_Op{Update_Element{id = "a", hidden = true}})
	defer batch_result_destroy(&branch)
	testing.expect(t, branch.ok && s.redo_len == 0 && s.undo_len == 2, "branch")
	testing.expect_value(t, generation(&s), gen + 1)

	// Clear keeps the document and the generation; its changed flag reflects the stacks.
	undo(&s)
	gen = generation(&s)
	cleared := clear_history(&s)
	testing.expect(t, cleared.changed && !cleared.can_undo && !cleared.can_redo, "clear")
	testing.expect_value(t, generation(&s), gen)
	testing.expect(t, !clear_history(&s).changed, "second clear changes nothing")
	testing.expect_value(t, len(s.current.doc.elements), 1)

	// A gesture that captured an old generation is rejected untouched.
	token := generation(&s)
	other := run(&s, []Reducer_Op{Update_Element{id = "a", x = 9.0}})
	defer batch_result_destroy(&other)
	stale: Batch_Result
	apply_batch_if_current(&s, token, []Reducer_Op{Update_Element{id = "a", x = 99.0}}, &stale, context.allocator)
	defer batch_result_destroy(&stale)
	testing.expect_value(t, stale.failure, Failure.Stale_Generation)
	testing.expect_value(t, s.current.doc.elements[0].x, 9.0)
}

@(test)
generation_exhaustion_is_checked_before_publication :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	s.generation = max(u64)
	before := capture(&s)
	defer doc_destroy(&before)
	res := run(&s, []Reducer_Op{Add_Element{id = "a", shape = "rect", x = 0, y = 0}})
	defer batch_result_destroy(&res)
	testing.expect_value(t, res.failure, Failure.Generation_Exhausted)
	testing.expect(t, doc_equal(&s.current.doc, &before.doc) && s.undo_len == 0, "unchanged")
	rep: Catalog_Result
	replace_catalog(&s, &fx.catalog, &rep, context.allocator)
	defer catalog_result_destroy(&rep)
	testing.expect_value(t, rep.status, Status.Generation_Exhausted)
	testing.expect_value(t, generation(&s), max(u64))
}

@(test)
catalog_replacement_and_detach_fallback :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	setup := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "a", shape = "box", x = 10, y = 20},
			Add_Connector{id = "k", from = Attached_Ep{el = "a", port = "r"}, to = Free_Ep{pt = {500, 500}}},
		},
	)
	defer batch_result_destroy(&setup)
	testing.expect(t, setup.ok, "setup")
	undo_before := s.undo_len
	gen := generation(&s)

	bare: Fixture
	fixture_init(&bare, false)
	rep: Catalog_Result
	replace_catalog(&s, &bare.catalog, &rep, context.allocator)
	defer catalog_result_destroy(&rep)
	testing.expect_value(t, rep.status, Status.Ok)
	testing.expect_value(t, len(rep.warnings), 1)
	testing.expect_value(t, rep.warnings[0].message, "missing shape or port a.r")
	testing.expect_value(t, generation(&s), gen + 1)
	testing.expect_value(t, s.undo_len, undo_before) // both stacks and the document stay

	// Same-shape edits and moves succeed without a port; history needs no catalog lookup.
	mv := run(&s, []Reducer_Op{Move_Elements{ids = []string{"a"}, dx = 0, dy = 0}, Update_Element{id = "a", shape = "box", z = "5"}})
	defer batch_result_destroy(&mv)
	testing.expect(t, mv.ok, "unrelated edits")
	// The stale endpoint detaches to the element center (10 + 50, 20 + 50).
	det := run(&s, []Reducer_Op{Delete_Elements{ids = []string{"a"}, mode = .Detach}})
	defer batch_result_destroy(&det)
	testing.expect(t, det.ok, "detach")
	pt, is_free := s.current.doc.connectors[0].from.(Free_Ep)
	testing.expect(t, is_free && pt.pt == [2]f64{60, 70}, "center fallback")
	undo(&s)
	_, back := s.current.doc.connectors[0].from.(Attached_Ep)
	testing.expect(t, back, "undo restores the attachment")
	redo(&s)
	pt2, is_free2 := s.current.doc.connectors[0].from.(Free_Ep)
	testing.expect(t, is_free2 && pt2.pt == [2]f64{60, 70}, "redo restores the detach")
}

// ---------------------------------------------------------------------------------------
// Fidelity: unknown payloads, extras and independence from the import buffers
// ---------------------------------------------------------------------------------------

@(test)
snapshot_is_lossless_and_independent :: proc(t: ^testing.T) {
	payload := make([]byte, 5, context.allocator)
	defer delete(payload)
	copy(payload, []byte{0, 0xff, 7, 8, 9})
	text := make([]byte, 4, context.allocator)
	defer delete(text)
	copy(text, "keep")
	extras := make([]Extra_Entry, 2, context.allocator)
	defer delete(extras)
	extras[0] = Extra_Entry{"alpha", Opaque{payload}}
	extras[1] = Extra_Entry{"beta", Opaque{}}
	dash := make([]f64, 2, context.allocator)
	defer delete(dash)
	dash[0], dash[1] = 4, 2
	scenes := make([]Scene, 1, context.allocator)
	defer delete(scenes)
	scenes[0] = Scene{id = "s1", name = string(text), kind = "", extra = extras}
	unknown := make([]Unknown_Record, 1, context.allocator)
	defer delete(unknown)
	unknown[0] = Unknown_Record{kind = "future", data = extras}
	styles := make([]Style_Class, 1, context.allocator)
	defer delete(styles)
	styles[0] = Style_Class {
		id = "cls",
		style = Visual_Style{stroke_dash_array = dash, dash = Opaque{payload}, font_weight = Opaque{payload}, extra = extras},
		extra = extras,
	}
	src := Doc {
		v               = 7,
		id              = "doc",
		title           = string(text),
		libraries       = []string{"lib"},
		styles          = styles,
		scenes          = scenes,
		unknown_records = unknown,
		extra           = extras,
	}
	expected: Owned_Doc
	testing.expect(t, doc_clone(&expected, &src, context.allocator), "expected clone")
	defer doc_destroy(&expected)

	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect_value(t, session_init(&s, &src, &fx.catalog, context.allocator), Status.Ok)
	defer session_destroy(&s)
	// Poison every source buffer after import: the session must not alias any of them.
	for i in 0 ..< len(payload) {payload[i] = 0xAA}
	for i in 0 ..< len(text) {text[i] = 'X'}
	dash[0] = -1
	testing.expect(t, doc_equal(&s.current.doc, &expected.doc), "import is independent of the source")
	_, has_dash := s.current.doc.styles[0].style.stroke_dash_array.?
	testing.expect(t, has_dash, "present dash array")
	kind_text, has_kind := s.current.doc.scenes[0].kind.?
	testing.expect(t, has_kind && kind_text == "", "present empty string stays present")

	// Edits keep unknown payloads; undo and redo restore whole documents; export outlives the session.
	res := run(&s, []Reducer_Op{Add_Element{id = "e", shape = "rect", x = 1, y = 1}})
	defer batch_result_destroy(&res)
	testing.expect(t, res.ok, "edit")
	testing.expect(t, eq_extra(s.current.doc.extra, expected.doc.extra), "document extras survive edits")
	testing.expect(t, eq_extra(s.current.doc.unknown_records[0].data, expected.doc.unknown_records[0].data), "unknown record survives")
	undo(&s)
	testing.expect(t, doc_equal(&s.current.doc, &expected.doc), "undo restores the import")
	redo(&s)
	exported := capture(&s)
	session_destroy(&s)
	defer doc_destroy(&exported)
	testing.expect_value(t, len(exported.doc.elements), 1)
	testing.expect_value(t, exported.doc.v, u32(7))

	// Structure checks at the typed boundary.
	bad := src
	bad.extra = []Extra_Entry{{"b", {}}, {"a", {}}}
	var2: Session
	testing.expect_value(t, session_init(&var2, &bad, &fx.catalog, context.allocator), Status.Invalid_Input)
	session_destroy(&var2)
}

@(test)
projection_matches_full_records :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	res := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "b-el", shape = "rect", x = 3, y = 4, w = 10.0, h = 20.0, rot = 30.0, flip_x = true, adj = []dg.Adj_Entry{{"a", 1}, {"b", 2}}, class = "c", style = Visual_Style{stroke_width = 2.0}, labels = []Label_Entry{{"main", "hi"}}, z = "z1"},
			Add_Element{id = "a-el", shape = "box", x = 0, y = 0, scene = "other"},
			Add_Connector{id = "con", from = Free_Ep{pt = {1, 2}}, to = Free_Ep{pt = {3, 4}}, routing = dg.Routing_Kind.Manual, axis = dg.Routing_Axis.Vertical, bend = 0.5, lane = 2.0, avoid = false, waypoints = [][2]f64{{1, 1}}, heads = dg.Arrowheads{end = dg.Arrowhead_Kind.Crow_Foot}, label = "l", label_pos = 0.3, label_offset = [2]f64{1, 2}, z = "z0"},
			Update_Element{id = "b-el", hidden = true, locked = true, name = "nm"},
		},
	)
	defer batch_result_destroy(&res)
	testing.expect(t, res.ok, "batch")
	d := &s.current.doc
	g := &s.current.geo
	testing.expect_value(t, len(g.elements), len(d.elements))
	for i in 0 ..< len(d.elements) {
		e := d.elements[i]
		ge := g.elements[i]
		testing.expect(t, e.id == ge.id && e.scene == ge.scene && e.shape == ge.shape && e.x == ge.x && e.y == ge.y, "identity fields")
		testing.expect(t, e.w == ge.w && e.h == ge.h && e.rot == ge.rot && e.flip_x == ge.flip_x && e.flip_y == ge.flip_y && e.z == ge.z, "geometry fields")
		testing.expect(t, len(e.adj) == len(ge.adj) && e.class == ge.class && e.hidden == ge.hidden && e.locked == ge.locked, "metadata fields")
	}
	nm, has_nm := d.elements[0].name.?
	testing.expect(t, has_nm && nm == "nm", "name patched")
	testing.expect_value(t, len(d.elements[0].labels), 1)
	testing.expect_value(t, len(g.elements[0].adj), 2)
	sw, has_sw := g.elements[0].style.?
	sw_value, has_sw_value := sw.stroke_width.?
	testing.expect(t, has_sw && has_sw_value && sw_value == 2.0, "style stroke width projected")
	gc := g.connectors[0]
	c := d.connectors[0]
	testing.expect(t, gc.routing == .Manual && gc.axis == .Vertical && gc.bend == c.bend && gc.lane == c.lane && gc.avoid == c.avoid, "route fields")
	head, has_head := gc.heads.end.?
	testing.expect(t, len(gc.waypoints) == 1 && has_head && head == .Crow_Foot && gc.label_pos == c.label_pos && gc.label_offset == c.label_offset && gc.z == c.z, "label and head fields")
	lbl, has_lbl := d.connectors[0].label.?
	testing.expect(t, has_lbl && lbl == "l", "connector label kept in the full view")
	// Scene filtering through the real geometry code.
	snap := snapshot(&s)
	ps: dg.Prepared_Scene
	testing.expect_value(t, dg.scene_build(&ps, snap.geo, snap.catalog, "other", context.allocator), dg.Status.Ok)
	defer dg.scene_destroy(&ps)
	testing.expect_value(t, len(ps.elements), 1)
}

// ---------------------------------------------------------------------------------------
// Rust oracle scenarios (tests/lean_oracle.rs): 260 seeded ten-step cases with independent
// expected records and depths, including fractional coordinates the Rust dump truncates.
// ---------------------------------------------------------------------------------------

oracle_fixture :: proc(f: ^Fixture, with_ports: bool) {
	// Shapes "1" and "2" with a spanned port "1" and a point-only port "2".
	f.ports[0] = dg.Port_Def {
		id   = "1",
		x    = dg.coord_lit(10),
		y    = dg.coord_lit(20),
		span = dg.Port_Span{dg.coord_lit(0), dg.coord_lit(20), dg.coord_lit(20), dg.coord_lit(20)},
	}
	f.ports[1] = dg.Port_Def {
		id = "2",
		x  = dg.coord_lit(5),
		y  = dg.coord_lit(5),
	}
	n := 2 if with_ports else 0
	f.shapes[0] = dg.Shape_Def{id = "1", default_size = {100, 100}, ports = f.ports[:n]}
	f.shapes[1] = dg.Shape_Def{id = "2", default_size = {100, 100}, ports = f.ports[:n]}
	f.catalog = dg.Shape_Catalog{shapes = f.shapes[:]}
}

@(test)
oracle_scenarios :: proc(t: ^testing.T) {
	with_ports: Fixture
	oracle_fixture(&with_ports, true)
	without: Fixture
	oracle_fixture(&without, false)
	seed: u64 = 0x1234_5678_9abc_def0
	compared := 0
	for i in 0 ..< 260 {
		seed ~= seed << 13
		seed ~= seed >> 7
		seed ~= seed << 17
		x := f64(i64(seed % 100) - 50)
		y := f64(i64((seed >> 8) % 100) - 50)
		if i % 3 == 0 {
			x += 0.25
			y -= 0.75
		}
		s: Session
		testing.expect(t, make_session(&s, &with_ports, context.allocator), "session")
		{
			// 1: two elements.
			r := run(&s, []Reducer_Op{Add_Element{id = "1", shape = "1", x = x, y = y, w = 100.0, h = 100.0}, Add_Element{id = "2", shape = "1", x = 0, y = 0, w = 100.0, h = 100.0}})
			ok1 := r.ok && len(s.current.doc.elements) == 2 && s.undo_len == 1 && s.current.doc.elements[0].x == x && s.current.doc.elements[0].y == y
			batch_result_destroy(&r)
			// 2: a connector from the spanned port to a free point.
			r = run(&s, []Reducer_Op{Add_Connector{id = "3", from = Attached_Ep{el = "1", port = "1", pos = 0.25}, to = Free_Ep{pt = {30, 40}}}})
			ok2 := r.ok && len(s.current.doc.connectors) == 1 && s.undo_len == 2
			batch_result_destroy(&r)
			// 3: five sub-operations in one atomic batch.
			r = run(
				&s,
				[]Reducer_Op {
					Update_Connector{id = "3", from = Attached_Ep{el = "1", port = "1", pos = 0.25}, to = Free_Ep{pt = {31, 41}}},
					Delete_Connectors{ids = []string{"3"}},
					Upsert_Style{id = "9", style = Visual_Style{}},
					Delete_Style{id = "9"},
					Add_Connector{id = "3", from = Attached_Ep{el = "1", port = "1", pos = 0.25}, to = Free_Ep{pt = {30, 40}}},
				},
			)
			ok3 := r.ok && len(s.current.doc.connectors) == 1 && s.undo_len == 3 && len(s.current.doc.styles) == 0 && r.touched == 5
			batch_result_destroy(&r)
			// 4: an invalid port in the second operation rolls back the move.
			r = run(&s, []Reducer_Op{Move_Elements{ids = []string{"2"}, dx = 7, dy = 8}, Add_Connector{id = "4", from = Attached_Ep{el = "2", port = "2", pos = 0.25}, to = Free_Ep{pt = {0, 0}}}})
			idx, _ := r.error.op_index.?
			ok4 := !r.ok && r.error.code == .Invalid_Port && idx == 1 && s.undo_len == 3 && s.current.doc.elements[1].x == 0 && s.current.doc.elements[1].y == 0
			batch_result_destroy(&r)
			// 5: a shape change to a catalog entry with the same ports.
			r = run(&s, []Reducer_Op{Update_Element{id = "1", shape = "2"}})
			ok5 := r.ok && s.current.doc.elements[0].shape == "2" && s.undo_len == 4
			batch_result_destroy(&r)
			// 6: the catalog loses its ports; history and document stay, one stale warning.
			rep: Catalog_Result
			replace_catalog(&s, &without.catalog, &rep, context.allocator)
			ok6 := rep.status == .Ok && len(rep.warnings) == 1 && s.undo_len == 4
			catalog_result_destroy(&rep)
			// 7: a move without ports.
			r = run(&s, []Reducer_Op{Move_Elements{ids = []string{"2"}, dx = 7, dy = 8}})
			ok7 := r.ok && s.current.doc.elements[1].x == 7 && s.current.doc.elements[1].y == 8 && s.undo_len == 5
			batch_result_destroy(&r)
			// 8: delete element "1" by alternating mode.
			detach := i % 2 == 1
			r = run(&s, []Reducer_Op{Delete_Elements{ids = []string{"1"}, mode = .Detach if detach else .Cascade}})
			ok8 := r.ok && len(s.current.doc.elements) == 1 && s.undo_len == 6
			if detach {
				fr, is_free := s.current.doc.connectors[0].from.(Free_Ep)
				ok8 = ok8 && len(s.current.doc.connectors) == 1 && is_free && fr.pt == [2]f64{x + 50, y + 50}
			} else {
				ok8 = ok8 && len(s.current.doc.connectors) == 0
			}
			batch_result_destroy(&r)
			// 9: undo restores the attachment; 10: redo repeats step 8.
			u := undo(&s)
			_, attached := s.current.doc.connectors[0].from.(Attached_Ep)
			ok9 := u.changed && u.undo_depth == 5 && u.redo_depth == 1 && len(s.current.doc.elements) == 2 && attached
			rd := redo(&s)
			ok10 := rd.changed && rd.undo_depth == 6 && rd.redo_depth == 0 && len(s.current.doc.elements) == 1
			all_ok := ok1 && ok2 && ok3 && ok4 && ok5 && ok6 && ok7 && ok8 && ok9 && ok10
			testing.expect(t, all_ok, "scenario step failed")
			compared += 10
		}
		session_destroy(&s)
	}
	testing.expect_value(t, compared, 2600)
}
