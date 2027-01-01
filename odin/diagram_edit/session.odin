// session.odin: the owning session, transactional batches, history and queries.
//
// State is (D, U, R, g): the published revision D, the undo stack U and redo stack R (top
// first, linked through Revision.link, so moving a revision between stacks allocates nothing)
// and the generation g. Calls on one Session must be serialized. A Session must stay at one
// address between session_init and session_destroy. The session allocator must outlive it.
//
// Ownership: each Revision owns one Region holding its full document and its geometry
// projection. A batch works on private data and builds the new Revision and the owned result
// BEFORE touching the stacks; the commit is a handful of pointer moves plus the checked
// generation increment, so a failure at any earlier point leaves the published state unchanged.
package emaki_diagram_edit

import dg "../diagram"
import "core:mem"

Status :: enum u8 {
	Ok,
	Out_Of_Memory,
	Invalid_Input,
	Generation_Exhausted,
	Geometry,
}

Revision :: struct {
	region: Region,
	doc:    Doc,
	geo:    dg.Diagram_Doc,
	link:   ^Revision,
}

Session :: struct {
	allocator:  mem.Allocator,
	catalog:    ^dg.Shape_Catalog,
	current:    ^Revision,
	undo_top:   ^Revision,
	redo_top:   ^Revision,
	undo_len:   int,
	redo_len:   int,
	generation: u64,
	chunk_size: int, // region chunk size for new revisions and batches; 0 selects the default
}

// A borrowed view of the live session; invalid after the next successful mutation of the
// session (compare `generation`) and after session_destroy.
Snapshot :: struct {
	doc:        ^Doc,
	geo:        ^dg.Diagram_Doc,
	catalog:    ^dg.Shape_Catalog,
	generation: u64,
}

rev_destroy :: proc(a: mem.Allocator, rev: ^Revision) {
	region_free(&rev.region)
	free(rev, a)
}

// Deep-copies `src` into a fresh revision with its projection.
rev_new :: proc(a: mem.Allocator, src: ^Doc, chunk := 0) -> (^Revision, bool) {
	rev, err := new(Revision, a)
	if err != nil {return nil, false}
	region_init(&rev.region, a, chunk)
	ra := region_allocator(&rev.region)
	d, ok := doc_copy(ra, src)
	if !ok {
		rev_destroy(a, rev)
		return nil, false
	}
	rev.doc = d
	geo, gok := project_doc(ra, &rev.doc)
	if !gok {
		rev_destroy(a, rev)
		return nil, false
	}
	rev.geo = geo
	return rev, true
}

free_chain :: proc(a: mem.Allocator, head: ^Revision) {
	n := head
	for n != nil {
		next := n.link
		rev_destroy(a, n)
		n = next
	}
}

// ---------------------------------------------------------------------------------------
// Owned standalone documents
// ---------------------------------------------------------------------------------------

Owned_Doc :: struct {
	region: Region,
	doc:    Doc,
}

// New document: v = 1, one main/Main scene, otherwise empty (Rust DiagramDoc::new).
doc_new :: proc(o: ^Owned_Doc, id, title: string, allocator: mem.Allocator) -> bool {
	o^ = Owned_Doc{}
	region_init(&o.region, allocator)
	ra := region_allocator(&o.region)
	d: Doc
	d.v = 1
	ok: bool
	d.id, ok = cl_str(ra, id)
	if !ok {
		region_free(&o.region)
		return false
	}
	d.title, ok = cl_str(ra, title)
	if !ok {
		region_free(&o.region)
		return false
	}
	scenes, err := make([]Scene, 1, ra)
	if err != nil {
		region_free(&o.region)
		return false
	}
	scenes[0] = Scene {
		id   = "main",
		name = "Main",
	}
	d.scenes = scenes
	o.doc = d
	return true
}

// Independent deep copy (an empty scene list stays empty).
doc_clone :: proc(o: ^Owned_Doc, src: ^Doc, allocator: mem.Allocator) -> bool {
	o^ = Owned_Doc{}
	region_init(&o.region, allocator)
	d, ok := doc_copy(region_allocator(&o.region), src)
	if !ok {
		region_free(&o.region)
		return false
	}
	o.doc = d
	return true
}

doc_destroy :: proc(o: ^Owned_Doc) {
	region_free(&o.region)
	o^ = Owned_Doc{}
}

// ---------------------------------------------------------------------------------------
// Session lifetime and observation
// ---------------------------------------------------------------------------------------

// Deep-copies `full` (borrowed only for this call). `catalog` is borrowed until a successful
// replace_catalog or session_destroy and may be nil (no shapes). On failure `s` is a zero
// value that session_destroy accepts.
session_init :: proc(s: ^Session, full: ^Doc, catalog: ^dg.Shape_Catalog, allocator: mem.Allocator) -> Status {
	s^ = Session{}
	if !doc_validate(full) {return .Invalid_Input}
	rev, ok := rev_new(allocator, full)
	if !ok {return .Out_Of_Memory}
	s.allocator = allocator
	s.catalog = catalog
	s.current = rev
	s.generation = 1
	return .Ok
}

session_destroy :: proc(s: ^Session) {
	if s.current != nil {rev_destroy(s.allocator, s.current)}
	free_chain(s.allocator, s.undo_top)
	free_chain(s.allocator, s.redo_top)
	s^ = Session{}
}

snapshot :: proc(s: ^Session) -> Snapshot {
	return Snapshot{doc = &s.current.doc, geo = &s.current.geo, catalog = s.catalog, generation = s.generation}
}

generation :: proc(s: ^Session) -> u64 {
	return s.generation
}

History_Info :: struct {
	changed:    bool,
	can_undo:   bool,
	can_redo:   bool,
	undo_depth: int,
	redo_depth: int,
	generation: u64,
	status:     Status,
}

history_info :: proc(s: ^Session, changed: bool) -> History_Info {
	return History_Info {
		changed = changed,
		can_undo = s.undo_len > 0,
		can_redo = s.redo_len > 0,
		undo_depth = s.undo_len,
		redo_depth = s.redo_len,
		generation = s.generation,
	}
}

// ---------------------------------------------------------------------------------------
// Batches
// ---------------------------------------------------------------------------------------

// Everything the result owns lives in `region`; one batch_result_destroy releases it for
// success, error and empty results. The result survives later edits and session_destroy while
// its allocator lives. Keep it at one address between apply_batch and destroy.
Batch_Result :: struct {
	region:     Region,
	ok:         bool,
	failure:    Failure, // .None when ok
	error:      Reducer_Error, // valid when failure == .Reducer
	created:    []Created,
	touched:    int,
	can_undo:   bool,
	can_redo:   bool,
	undo_depth: int,
	redo_depth: int,
	generation: u64,
}

batch_result_destroy :: proc(r: ^Batch_Result) {
	region_free(&r.region)
	r^ = Batch_Result{}
}

@(private = "file")
result_reset :: proc(out: ^Batch_Result, backing: mem.Allocator, failure: Failure) {
	// The state fields describe the unchanged published session; keep them exact.
	chunk := out.region.chunk
	keep := out^
	region_free(&out.region)
	out^ = Batch_Result {
		can_undo   = keep.can_undo,
		can_redo   = keep.can_redo,
		undo_depth = keep.undo_depth,
		redo_depth = keep.redo_depth,
		generation = keep.generation,
	}
	region_init(&out.region, backing, chunk)
	out.failure = failure
}

@(private = "file")
result_fill_state :: proc(out: ^Batch_Result, s: ^Session) {
	out.can_undo = s.undo_len > 0
	out.can_redo = s.redo_len > 0
	out.undo_depth = s.undo_len
	out.redo_depth = s.redo_len
	out.generation = s.generation
}

// Copies the diagnostic into the result region; an allocation failure becomes an inline
// Out_Of_Memory failure without any diagnostic.
@(private = "file")
result_set_error :: proc(out: ^Batch_Result, backing: mem.Allocator, e: Reducer_Error) {
	ra := region_allocator(&out.region)
	msg, ok1 := cl_str(ra, e.message)
	field, ok2 := cl_mstr(ra, e.field)
	cands, ok3 := cl_strs(ra, e.candidates)
	if !ok1 || !ok2 || !ok3 {
		result_reset(out, backing, .Out_Of_Memory)
		return
	}
	out.failure = .Reducer
	out.error = Reducer_Error {
		code       = e.code,
		op_index   = e.op_index,
		field      = field,
		message    = msg,
		candidates = cands,
	}
}

@(private = "file")
result_copy_created :: proc(out: ^Batch_Result, c: ^Ctx) -> bool {
	n := len(c.created)
	if n == 0 {return true}
	ra := region_allocator(&out.region)
	arr, err := make([]Created, n, ra)
	if err != nil {return false}
	for i in 0 ..< n {
		name, ok1 := cl_mstr(ra, c.created[i].ref_name)
		id, ok2 := cl_str(ra, c.created[i].id)
		if !ok1 || !ok2 {return false}
		arr[i] = Created{name, id}
	}
	out.created = arr
	return true
}

// Applies the batch atomically as one undo step. Zero ops succeed and change nothing (redo is
// preserved). Any failure, including resource exhaustion, leaves the published document, both
// stacks, the generation, the catalog and all outstanding borrows unchanged.
apply_batch :: proc(s: ^Session, ops: []Reducer_Op, out: ^Batch_Result, result_allocator: mem.Allocator) {
	out^ = Batch_Result{}
	region_init(&out.region, result_allocator, s.chunk_size)
	result_fill_state(out, s)
	if len(ops) == 0 {
		out.ok = true
		return
	}
	if pe, pok := preflight(ops); !pok {
		result_set_error(
			out,
			result_allocator,
			Reducer_Error{code = pe.code, op_index = pe.index, field = pe.field, message = pe.message},
		)
		return
	}

	work: Region
	region_init(&work, s.allocator, s.chunk_size)
	defer region_free(&work)
	c: Ctx
	if !ctx_init(&c, &s.current.doc, s.catalog, region_allocator(&work)) {
		out.failure = .Out_Of_Memory
		return
	}
	if !reduce(&c, ops) {
		if c.fail == .Reducer {
			result_set_error(out, result_allocator, c.err)
		} else {
			out.failure = c.fail
		}
		return
	}

	// Preparation: nothing below touches the published state until the commit.
	if s.generation == max(u64) {
		out.failure = .Generation_Exhausted
		return
	}
	view := ctx_view(&c, &s.current.doc)
	rev, rok := rev_new(s.allocator, &view, s.chunk_size)
	if !rok {
		out.failure = .Out_Of_Memory
		return
	}
	if !result_copy_created(out, &c) {
		rev_destroy(s.allocator, rev)
		result_reset(out, result_allocator, .Out_Of_Memory)
		return
	}
	out.touched = c.touched

	commit_revision(s, rev)
	result_fill_state(out, s)
	out.ok = true
}

@(private)
commit_revision :: proc(s: ^Session, rev: ^Revision) {
	// Commit: infallible pointer transfers and the checked generation update.
	s.current.link = s.undo_top
	s.undo_top = s.current
	s.undo_len += 1
	dead := s.redo_top
	s.redo_top = nil
	s.redo_len = 0
	s.current = rev
	s.generation += 1
	free_chain(s.allocator, dead)
}

// Publishes a validated complete document as one history entry.
replace_document :: proc(s: ^Session, full: ^Doc) -> Status {
	if s.current == nil || full == nil {return .Invalid_Input}
	if s.generation == max(u64) {return .Generation_Exhausted}
	rev, ok := rev_new(s.allocator, full, s.chunk_size)
	if !ok {return .Out_Of_Memory}
	commit_revision(s, rev)
	return .Ok
}

// Gesture clients capture `generation(s)` at press, keep previews outside the session and
// submit one batch at release. A stale token is rejected without touching the session.
apply_batch_if_current :: proc(
	s: ^Session,
	token: u64,
	ops: []Reducer_Op,
	out: ^Batch_Result,
	result_allocator: mem.Allocator,
) {
	if token != s.generation {
		out^ = Batch_Result{}
		region_init(&out.region, result_allocator, s.chunk_size)
		result_fill_state(out, s)
		out.failure = .Stale_Generation
		return
	}
	apply_batch(s, ops, out, result_allocator)
}

undo :: proc(s: ^Session) -> History_Info {
	if s.undo_top == nil {return history_info(s, false)}
	if s.generation == max(u64) {
		info := history_info(s, false)
		info.status = .Generation_Exhausted
		return info
	}
	p := s.undo_top
	s.undo_top = p.link
	s.undo_len -= 1
	s.current.link = s.redo_top
	s.redo_top = s.current
	s.redo_len += 1
	p.link = nil
	s.current = p
	s.generation += 1
	return history_info(s, true)
}

redo :: proc(s: ^Session) -> History_Info {
	if s.redo_top == nil {return history_info(s, false)}
	if s.generation == max(u64) {
		info := history_info(s, false)
		info.status = .Generation_Exhausted
		return info
	}
	n := s.redo_top
	s.redo_top = n.link
	s.redo_len -= 1
	s.current.link = s.undo_top
	s.undo_top = s.current
	s.undo_len += 1
	n.link = nil
	s.current = n
	s.generation += 1
	return history_info(s, true)
}

// Disposes both stacks and keeps the current document. `changed` reports whether either stack
// was populated. The generation is unchanged: no document or catalog revision happened.
clear_history :: proc(s: ^Session) -> History_Info {
	changed := s.undo_len > 0 || s.redo_len > 0
	free_chain(s.allocator, s.undo_top)
	free_chain(s.allocator, s.redo_top)
	s.undo_top = nil
	s.redo_top = nil
	s.undo_len = 0
	s.redo_len = 0
	return history_info(s, changed)
}

// ---------------------------------------------------------------------------------------
// Queries
// ---------------------------------------------------------------------------------------

Lookup_Kind :: enum u8 {
	None,
	Element,
	Connector,
}

Lookup_Result :: struct {
	region:     Region,
	status:     Resolve_Status,
	id:         string, // owned copy when status == .Found
	kind:       Lookup_Kind,
	candidates: []string, // owned copies when status == .Ambiguous
}

lookup_destroy :: proc(r: ^Lookup_Result) {
	region_free(&r.region)
	r^ = Lookup_Result{}
}

// Standalone query: the same resolver as batches without batch refs. Both kinds are searched.
resolve_id :: proc(s: ^Session, query: string, out: ^Lookup_Result, result_allocator: mem.Allocator) {
	out^ = Lookup_Result{}
	region_init(&out.region, result_allocator)
	ra := region_allocator(&out.region)
	d := &s.current.doc
	res := resolve_core(d.elements, d.connectors, nil, query, ra)
	out.status = res.status
	switch res.status {
	case .Found:
		id, ok := cl_str(ra, res.id)
		if !ok {
			out.status = .Out_Of_Memory
			return
		}
		out.id = id
		for e in d.elements {
			if e.id == res.id {
				out.kind = .Element
				return
			}
		}
		out.kind = .Connector
	case .Ambiguous:
		cands, ok := cl_strs(ra, res.candidates)
		if !ok {
			out.status = .Out_Of_Memory
			return
		}
		out.candidates = cands
	case .Not_Found, .Out_Of_Memory:
	}
}

Short_Ids_Result :: struct {
	region: Region,
	ok:     bool,
	pairs:  []Short_Id,
}

short_ids_destroy :: proc(r: ^Short_Ids_Result) {
	region_free(&r.region)
	r^ = Short_Ids_Result{}
}

// Sorted ID-to-prefix pairs over every element and connector (all scenes).
short_ids :: proc(s: ^Session, out: ^Short_Ids_Result, result_allocator: mem.Allocator) {
	out^ = Short_Ids_Result{}
	region_init(&out.region, result_allocator)
	ra := region_allocator(&out.region)
	d := &s.current.doc
	ids, err := make([]string, len(d.elements) + len(d.connectors), ra)
	if err != nil {return}
	for i in 0 ..< len(d.elements) {
		ids[i] = d.elements[i].id
	}
	for i in 0 ..< len(d.connectors) {
		ids[len(d.elements) + i] = d.connectors[i].id
	}
	pairs, ok := short_ids_core(ids, ra)
	if !ok {return}
	out.pairs = pairs
	out.ok = true
}

// ---------------------------------------------------------------------------------------
// Catalog replacement
// ---------------------------------------------------------------------------------------

Stale_Warning :: struct {
	kind:    dg.Warning_Kind,
	el:      string,
	port:    string,
	message: string,
}

Catalog_Result :: struct {
	region:     Region,
	status:     Status,
	warnings:   []Stale_Warning, // connector order, first endpoint warning per connector
	generation: u64,
}

catalog_result_destroy :: proc(r: ^Catalog_Result) {
	region_free(&r.region)
	r^ = Catalog_Result{}
}

@(private = "file")
catalog_fail :: proc(out: ^Catalog_Result, backing: mem.Allocator, st: Status) {
	region_free(&out.region)
	g := out.generation
	chunk := out.region.chunk
	out^ = Catalog_Result{}
	region_init(&out.region, backing, chunk)
	out.generation = g
	out.status = st
}

// Stages routing against the replacement and publishes it only on success: the current
// document and both stacks stay, the generation increases, and stale-port warnings (a successful
// fallback, not an error) are returned. Keep the previous catalog alive until old consumers of
// it are gone. A failed replacement keeps the original borrow.
replace_catalog :: proc(s: ^Session, catalog: ^dg.Shape_Catalog, out: ^Catalog_Result, result_allocator: mem.Allocator) {
	out^ = Catalog_Result{}
	region_init(&out.region, result_allocator, s.chunk_size)
	out.generation = s.generation
	if s.generation == max(u64) {
		out.status = .Generation_Exhausted
		return
	}
	tmp: Region
	region_init(&tmp, s.allocator, s.chunk_size)
	defer region_free(&tmp)
	ta := region_allocator(&tmp)
	ra := region_allocator(&out.region)
	geo := &s.current.geo

	obstacles, e1 := make([]dg.World_Rect, len(geo.elements), ta)
	if e1 != nil {
		catalog_fail(out, result_allocator, .Out_Of_Memory)
		return
	}
	for i in 0 ..< len(geo.elements) {
		obstacles[i] = dg.element_world_aabb(&geo.elements[i], 0.0)
	}
	cap := 2
	for i in 0 ..< len(geo.connectors) {
		cap = max(cap, dg.route_capacity(&geo.connectors[i]))
	}
	buf, e2 := make([][2]f64, cap, ta)
	if e2 != nil {
		catalog_fail(out, result_allocator, .Out_Of_Memory)
		return
	}
	scratch: dg.Eval_Scratch
	dg.eval_scratch_init(&scratch, ta)
	defer dg.eval_scratch_destroy(&scratch)

	found, e3 := make([dynamic]Stale_Warning, 0, 4, ra)
	if e3 != nil {
		catalog_fail(out, result_allocator, .Out_Of_Memory)
		return
	}
	for i in 0 ..< len(geo.connectors) {
		routed, st := dg.route_connector(geo, catalog, &geo.connectors[i], obstacles, &scratch, buf)
		if st == .Out_Of_Memory {
			catalog_fail(out, result_allocator, .Out_Of_Memory)
			return
		}
		if st != .Ok {
			catalog_fail(out, result_allocator, .Geometry)
			return
		}
		w := routed.warning
		if w.kind == .None {continue}
		need, _ := dg.warning_format(w, nil)
		text, terr := make([]byte, need, ra)
		if terr != nil {
			catalog_fail(out, result_allocator, .Out_Of_Memory)
			return
		}
		_, fst := dg.warning_format(w, text)
		el, ok1 := cl_str(ra, w.el)
		port, ok2 := cl_str(ra, w.port)
		if fst != .Ok || !ok1 || !ok2 {
			catalog_fail(out, result_allocator, .Out_Of_Memory)
			return
		}
		if !push(&found, Stale_Warning{kind = w.kind, el = el, port = port, message = string(text)}) {
			catalog_fail(out, result_allocator, .Out_Of_Memory)
			return
		}
	}

	// Commit.
	s.catalog = catalog
	s.generation += 1
	out.generation = s.generation
	out.warnings = found[:]
	out.status = .Ok
}
