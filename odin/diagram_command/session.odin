// session.odin: the headless diagram session (command.rs DiagramSession).
//
// State is (D, U, R, K, C, I, g): the published full document D, undo stack U and redo stack R
// (diagram_edit revision chains, top first), the borrowed catalog K, the camera C, the spatial
// index I of a prepared default scene and the edit generation g.
//
// Invariants (see design.md and Command.lean):
//   * I always describes (D, K): every scene is built from the revision it will be published
//     with and the catalog it will be published with, before anything is published.
//   * A call publishes exactly once, through `commit`, which contains only infallible pointer
//     transfers, a checked-in-advance generation value and destruction of retired data.
//   * Failure anywhere before `commit` leaves D, U, R, K, C, I, g and every borrow unchanged.
//
// Calls on one Session must be serialized and must not be re-entered. A Session stays at one
// address from session_init to session_destroy, and its allocator outlives it. The catalog is
// borrowed until a successful replace_catalog or session_destroy.
package emaki_diagram_command

import dg "../diagram"
import cat "../diagram_catalog"
import edit "../diagram_edit"
import io "../diagram_io"
import "core:mem"

Session :: struct {
	allocator: mem.Allocator,
	ed:        edit.Session,
	catalog:   ^cat.Catalog,
	camera:    dg.Diagram_Camera,
	scene:     dg.Prepared_Scene, // prepared default scene; its `index` is I
	live:      bool,
}

// Prepared scene for one revision. On failure `ps` is the zero value.
build_scene :: proc(ps: ^dg.Prepared_Scene, rev: ^edit.Revision, view: ^dg.Shape_Catalog, a: mem.Allocator) -> Status {
	return map_dg_status(dg.scene_build(ps, &rev.geo, view, edit.doc_default_scene_id(&rev.doc), a))
}

// Validates and deep-copies `doc` (borrowed only for this call), stages the initial scene and
// only then exposes the session. On failure `s` is a zero value that session_destroy accepts.
session_init :: proc(s: ^Session, doc: ^edit.Doc, catalog: ^cat.Catalog, allocator: mem.Allocator) -> Status {
	s^ = Session{}
	st := edit.session_init(&s.ed, doc, cat.view(catalog), allocator)
	if st != .Ok {
		s^ = Session{}
		return map_edit_status(st)
	}
	bst := build_scene(&s.scene, s.ed.current, cat.view(catalog), allocator)
	if bst != .Ok {
		edit.session_destroy(&s.ed)
		s^ = Session{}
		return bst
	}
	s.allocator = allocator
	s.catalog = catalog
	s.camera = dg.camera_default()
	s.live = true
	return .Ok
}

// Parses JSONL (io.parse_doc_jsonl) and initializes the session from the result, destroying
// the parse result before returning. A parse failure fills `diag` (line, field and text are
// the io diagnostic, kept apart from command errors; release with io.err_destroy) and returns
// Invalid_Input, Out_Of_Memory or Capacity. A parsed document can still fail edit validation
// (for example duplicate item IDs): that is Invalid_Input with an empty `diag`.
from_jsonl :: proc(s: ^Session, text: string, catalog: ^cat.Catalog, allocator: mem.Allocator, diag: ^io.Jsonl_Error) -> Status {
	s^ = Session{}
	diag^ = io.Jsonl_Error{}
	pr: io.Parse_Result
	io.parse_doc_jsonl(text, &pr, allocator)
	defer io.parse_result_destroy(&pr)
	if !pr.ok {
		diag^ = pr.err
		pr.err = io.Jsonl_Error{}
		#partial switch diag.status {
		case .Out_Of_Memory:
			return .Out_Of_Memory
		case .Capacity:
			return .Capacity
		}
		return .Invalid_Input
	}
	return session_init(s, &pr.doc.doc, catalog, allocator)
}

// Releases the prepared scene before the revisions it borrows. Safe on a zero value.
session_destroy :: proc(s: ^Session) {
	if s.live {dg.scene_destroy(&s.scene)}
	edit.session_destroy(&s.ed)
	s^ = Session{}
}

// ---------------------------------------------------------------------------------------
// Read-only borrows. They expire at the next generation change or destruction; camera-only
// calls keep them valid.
// ---------------------------------------------------------------------------------------

session_doc :: proc(s: ^Session) -> ^edit.Doc {
	return &s.ed.current.doc
}

session_snapshot :: proc(s: ^Session) -> edit.Snapshot {
	return edit.snapshot(&s.ed)
}

session_catalog :: proc(s: ^Session) -> ^cat.Catalog {
	return s.catalog
}

session_spatial :: proc(s: ^Session) -> ^dg.Spatial_Index {
	return &s.scene.index
}

session_camera :: proc(s: ^Session) -> dg.Diagram_Camera {
	return s.camera
}

session_generation :: proc(s: ^Session) -> u64 {
	return s.ed.generation
}

can_undo :: proc(s: ^Session) -> bool {
	return edit.history_info(&s.ed, false).can_undo
}

can_redo :: proc(s: ^Session) -> bool {
	return edit.history_info(&s.ed, false).can_redo
}

// ---------------------------------------------------------------------------------------
// Staged mutations
// ---------------------------------------------------------------------------------------

Pending_Kind :: enum u8 {
	None,
	Apply,
	Undo,
	Redo,
	Camera,
}

// Everything a mutation prepared and `commit` publishes. Zero is empty. pending_discard
// releases the candidate scene before the candidate revision.
Pending :: struct {
	kind:      Pending_Kind,
	tmp:       edit.Session, // Apply: private session holding the candidate revision
	scene:     dg.Prepared_Scene,
	has_scene: bool,
	camera:    dg.Diagram_Camera,
}

pending_discard :: proc(p: ^Pending) {
	if p.has_scene {dg.scene_destroy(&p.scene)}
	if p.kind == .Apply {edit.session_destroy(&p.tmp)}
	p^ = Pending{}
}

// Resolved view of the state one call works on: the edit session, catalog, camera and the
// scene whose index describes the current revision. For an owned Session every field points
// into it (scene = the cached scene). For a borrowed call `ed` and `camera` are the external
// owners and `scene` is a local entry scene that dies with the call. A Call is private to one
// dispatch: it is never stored and holds no ownership of ed, camera or catalog.
@(private = "package")
Call :: struct {
	ed:        ^edit.Session,
	catalog:   ^cat.Catalog,
	camera:    ^dg.Diagram_Camera,
	scene:     ^dg.Prepared_Scene,
	allocator: mem.Allocator,
}

@(private = "package")
call_owned :: proc(s: ^Session) -> Call {
	return Call{ed = &s.ed, catalog = s.catalog, camera = &s.camera, scene = &s.scene, allocator = s.allocator}
}

// The single accessor through which dispatch reaches the edit session (owned or borrowed).
@(private = "package")
call_ed :: proc(c: ^Call) -> ^edit.Session {
	return c.ed
}

swap_scene :: proc(c: ^Call, p: ^Pending) {
	old := c.scene^
	c.scene^ = p.scene
	p.scene = dg.Prepared_Scene{}
	p.has_scene = false
	dg.scene_destroy(&old)
}

// Publishes a prepared mutation. Only infallible steps: pointer moves between the stacks,
// installing the already checked generation, swapping the scene and freeing retired data.
commit :: proc(s: ^Call, p: ^Pending) {
	ed := call_ed(s)
	switch p.kind {
	case .None:
	case .Camera:
		s.camera^ = p.camera
	case .Apply:
		tmp := &p.tmp
		cand := tmp.current
		tmp.current = nil
		cand.link = nil
		ed.current.link = ed.undo_top
		ed.undo_top = ed.current
		ed.undo_len += 1
		dead := ed.redo_top
		ed.redo_top = nil
		ed.redo_len = 0
		ed.current = cand
		ed.generation = tmp.generation
		swap_scene(s, p)
		edit.free_chain(ed.allocator, dead)
		edit.session_destroy(tmp) // the private copy of the old document and nothing else
	case .Undo:
		_ = edit.undo(ed)
		swap_scene(s, p)
	case .Redo:
		_ = edit.redo(ed)
		swap_scene(s, p)
	}
	p^ = Pending{}
}

// Replaces the catalog and keeps D, U, R and C. The replacement scene is built first against
// the current revision; edit.replace_catalog then validates routing and publishes, after which
// only the scene swap remains. On failure the old catalog stays borrowed and nothing changes.
replace_catalog :: proc(s: ^Session, catalog: ^cat.Catalog, out: ^Reload_Result, result_allocator: mem.Allocator) {
	out^ = Reload_Result{}
	view := cat.view(catalog)
	// the exhausted counter is reported before any scene is built
	if s.ed.generation == max(u64) {
		out.status = .Generation_Exhausted
		out.generation = s.ed.generation
		return
	}
	ns: dg.Prepared_Scene
	if st := build_scene(&ns, s.ed.current, view, s.allocator); st != .Ok {
		out.status = st
		out.generation = s.ed.generation
		return
	}
	edit.replace_catalog(&s.ed, view, &out.inner, result_allocator)
	if out.inner.status != .Ok {
		dg.scene_destroy(&ns)
		out.status = map_edit_status(out.inner.status)
		out.generation = out.inner.generation
		edit.catalog_result_destroy(&out.inner)
		return
	}
	old := s.scene
	s.scene = ns
	dg.scene_destroy(&old)
	s.catalog = catalog
	out.status = .Ok
	out.generation = out.inner.generation
	out.warnings = out.inner.warnings
}
