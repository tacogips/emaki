#+build darwin
package rich_layout

// Plan, Workspace and the public view types. A Plan owns every slab its View
// borrows; build stages a fresh Plan_Data and commits it by swap, so a failed
// build leaves the previous plan and every borrow of it untouched.

import "core:slice"
import dec "../decor"
import d "../document"
import h "../highlight"
import r "../rich"
import tc "../text_cache"
import t "../typography"

// A preview adds height after the visual rows of its source line. Its
// one-based ordinal is the media provider ID. It consumes no document bytes.
Line_Preview :: struct {
	at: uint,
	height: f32,
}

Options :: struct {
	previews: []Line_Preview,
	inputs:     Inputs,
	font:       t.Text_Style_Spec,
	cursor:     Cursor,
	foreground: Color,
	palette:    ^dec.Palette,
	tokens:     [][]h.Line_Token,
	formats:    []dec.Resolved_Line_Format,
	marks:      []dec.Mark,
}

Glyph :: struct {
	id:      u16,
	face:    uint,
	bytes:   R,
	display: R,
	pen:     Point, // x in view coordinates, y up from the baseline before rise
	advance: Point,
}

Face :: struct {
	postscript_name: string,
	size:            f32,
}

Piece :: struct {
	display: R,
	pen:     Point, // x in view coordinates, y up from the baseline before rise
	style:   Style,
	glyphs:  []Glyph,
	rtl:     bool,
	rise:    f32,
}

Position :: struct {
	offset:    uint,
	units:     uint,
	x:         f32,
	secondary: bool,
}

Row :: struct {
	visual:                       Row_Visual,
	ime:                          Row_Ime,
	segment:                      R,
	display:                      R,
	content_top:                   Content_Top,
	height, origin_x:              f32,
	column:                        [2]f32,
	baseline_offset:               [2]f32, // center, then ascent; round in that order
	pieces:                       []Piece,
	positions:                    []Position,
	marked_local:                 []Rect,
	block:                        r.Opt(u64),
}

Background :: struct {
	rect:  Rect,
	color: Color,
}

Row_Caret :: struct {
	row: int,
	rect: Rect,
	bar: bool,
}

View :: struct {
	// lifetime: the plan owns these selection slices until the next publication.
	selection_rows:        []Selection_Row,
	selection_rects:       []Rect,
	caret:                 Maybe(Row_Caret),
	text:                  string,
	translation:           f64,
	inputs:                Inputs,
	faces:                 []Face,
	// lifetime: the plan owns the published rows. Consumers keep this slice intact.
	rows:                  []Row,
	paint_reach:           Maybe(Paint_Reach),
	// Native ascents in faces order. Empty for manually assembled views.
	face_ascents:          []f64,
	heights:               []f32,
	line_offsets:          []f32,
	total_height:          f32,
	visible:               []Visual_Row,
	media, raw_media:      []Media,
	backgrounds:           []Background,
	// Exact identity of each entry of `faces`, same length and order. Empty only
	// for a View assembled by hand, which then resolves by name and size.
	details:               []Face_Detail,
}

Hit :: struct {
	row:      uint,
	position: Position,
	media:    r.Opt(u64),
}

// Offsets of one row's items inside the plan slabs, used only until the slices
// are finalized after the last slab has stopped growing. A retained refresh
// reads the piece, run, selection and marked ranges again.
@(private)
Row_Offsets :: struct {
	pieces, positions, marked:   [2]int,
	runs, ime_stops, ime_glyphs:            [2]int,
	fixed:                                [2]int
}

// The owner moves this group as one value when it commits a frame-only stage.
@(private)
Document_Slabs :: struct {
	faces: [dynamic]Face,
	face_ascents: [dynamic]f64,
	details: [dynamic]Face_Detail,
	rows: [dynamic]Row,
	heights: [dynamic]f32,
	line_offsets: [dynamic]f32,
	total_height: f32,
	fixed_backgrounds: [dynamic]Background_Source,
	row_index: Frame_Row_Index,
	pieces: [dynamic]Piece,
	piece_glyphs: [dynamic][2]int,
	glyphs: [dynamic]Glyph,
	positions: [dynamic]Position,
	marked_rects: [dynamic]Rect,
	runs: [dynamic]Row_Run_Geometry,
	ime_stops: [dynamic]Ime_Stop,
	ime_glyphs: [dynamic]Ime_Glyph,
	offsets: [dynamic]Row_Offsets,
}

@(private)
Selection_Placement :: struct {
	selection: d.Selection,
	cursor: Cursor,
	stroke: f32,
	color: Color,
}

Selection_Row :: struct {
	row: int,
	rects: [2]int,
}

@(private)
Selection_Part :: struct {
	placement: Selection_Placement,
	rects: [dynamic]Rect,
	rows: [dynamic]Selection_Row,
	caret: Maybe(Row_Caret),
	caret_distance: f64,
}

// lifetime: the caller owns part and supplies its allocator.
@(private)
selection_part_init :: proc(part: ^Selection_Part, a: A) {
	part^ = {}
	part.rects.allocator = a
	part.rows.allocator = a
}

@(private)
selection_part_destroy :: proc(part: ^Selection_Part) {
	delete(part.rects)
	delete(part.rows)
	part^ = {}
}

// lifetime: part belongs to the plan or stage that is building the selection.
@(private)
record_selection_row :: proc(part: ^Selection_Part, row, first: int) -> bool {
	end := len(part.rects)
	return first == end || push(&part.rows, Selection_Row{row, {first, end}})
}

// lifetime: the plan or stage owns part for this call.
@(private)
record_caret :: #force_inline proc(part: ^Selection_Part, row: int, rect: Rect, bar := false) -> Error {
	when ODIN_TEST {
		prior, present := part.caret.?
		if present && prior != (Row_Caret{row, rect, bar}) {return .Invalid_Data}
	}
	part.caret = Row_Caret{row, rect, bar}
	part.caret_distance = abs(f64(rect.y)) + abs(f64(rect.h)) + 1
	return .None
}

@(private)
Plan_Data :: struct {
	using document: Document_Slabs,
	selection_part: Selection_Part,
	view: View,
	viewport_rows: [2]int, // half-open frame range in document order
	visible: [dynamic]Visual_Row,
	media: [dynamic]Media,
	raw_media: [dynamic]Media,
	backgrounds: [dynamic]Background,
	vis_runs: [dynamic]Geom_Run,
	vis_offsets: [dynamic][2]int,
	text: string,
	measures: Measures,
	scalar_bytes: [dynamic]uint,
	scalar_units: [dynamic]uint,
	ready: bool,
}

// Plan is a move-only owner; the zero value is an absent plan.
Plan :: struct {
	allocator: A,
	data:      Plan_Data,
	live:      bool,
	// Publication stamp of this owner and its revocation. See surface.odin.
	revision:    u64,
	invalidated: bool,
	// Body bytes scanned by line queries; test builds only.
	audit_scanned: int,
}

// Pending_Build is move-only. The caller keeps source pinned and exclusive
// until pending_discard or pending_commit. Its view expires at either call.
Pending_Build :: struct {
 data: Plan_Data,
 allocator: A,
 // lifetime: source owns the borrowed text, scalar tables, measurements and,
 // for a retained refresh, its document and optionally its selection until
 // discard or commit.
 source: ^Plan,
 stamp: u64,
 revoked: bool,
 // The source's immutable measurements move to the published data at commit.
 carries_measures: bool,
 borrows_document, borrows_selection: bool,
 // Edited stages own their new text and prefix tables.
 owns_text: bool,
}

pending_view :: proc(pending: ^Pending_Build) -> View {
 if pending == nil || pending.source == nil {return {}}
 return pending.data.view
}

pending_discard :: proc(pending: ^Pending_Build) {
 if pending == nil {return}
 plan_data_destroy(&pending.data, pending.allocator)
 pending^ = {}
}

// Commit validates everything before transferring ownership.
pending_commit :: proc(pending: ^Pending_Build, owner: ^Plan) -> Error {
 if pending == nil || owner == nil || pending.source != owner || !pending.data.ready ||
    !owner.live || !owner.data.ready || owner.revision != pending.stamp ||
    owner.invalidated != pending.revoked || owner.allocator.procedure != pending.allocator.procedure ||
    owner.allocator.data != pending.allocator.data {return .Invalid_Data}
 if owner.revision == max(u64) {return .Overflow}
 old, old_allocator := owner.data, owner.allocator
 if !pending.owns_text {
  pending.data.text, pending.data.scalar_bytes, pending.data.scalar_units = old.text, old.scalar_bytes, old.scalar_units
  old.text, old.scalar_bytes, old.scalar_units = "", nil, nil
 }
 if pending.carries_measures {
  measures_destroy(&pending.data.measures)
  pending.data.measures, old.measures = old.measures, {}
 }
 if pending.borrows_document {
  pending.data.document, old.document = old.document, {}
  when ODIN_TEST && #config(RICH_LAYOUT_SCROLL_OMIT_ROWS_CONTROL, false) {
   old.rows, pending.data.rows = pending.data.rows, nil
  }
 }
 if pending.borrows_selection {
  when ODIN_TEST && #config(RICH_LAYOUT_FREE_BORROWED_SELECTION_CONTROL, false) {
   freed := old.selection_part
   selection_part_destroy(&freed)
  }
  pending.data.selection_part, old.selection_part = old.selection_part, {}
 } else {
  when ODIN_TEST && #config(RICH_LAYOUT_KEEP_OLD_SELECTION_CONTROL, false) {
   pending.data.selection_part, old.selection_part = old.selection_part, pending.data.selection_part
  }
 }
 owner.data, owner.allocator = pending.data, pending.allocator
 owner.revision += 1
 owner.invalidated = false
 pending^ = {}
 plan_data_destroy(&old, old_allocator)
 return .None
}

@(private)
Work_Audit_Base :: struct {
	head_probes, head_rows:                                  int,
	clip_probes, clip_end_probes, clip_scanned:              int,
	clip_candidates, clip_visible, clip_runs, paint_probes: int,
	lines, markers, boxes, rows, glyphs, slab:               int,
	compared, validated, utf16:                              int,
}

// Work of one editor event, counted only by test builds and owned by the
// Workspace. Search probes and candidates are observed visits; lines to slab
// count the materialization of the full output; compared, validated and utf16
// are input lengths handed to linear routines, not observed visits.
when ODIN_TEST {
	Work_Audit :: struct {
		using work: Work_Audit_Base,
		slab_bytes, published_rows, shifted_rows: int,
	}
} else {
	Work_Audit :: Work_Audit_Base
}

// Workspace holds reusable scratch capacity only. Each build starts logically
// empty; nothing here survives as semantic state.
Workspace :: struct {
	audit_bytes, audit_decodes, audit_lines, audit_passes, audit_tables: int,
	audit_editor_pass_lines: [2]int,
	audit_height_visits, audit_height_index_reads: int,
	audit: Work_Audit,
	allocator:    A,
	whole_counts: Whole_Counts,
	fonts:        Native_Fonts,
	seg:          Native_Segment,
	anchors:      [dynamic]Anchor,
	anchor_elems: [dynamic]uint,
	stops:        [dynamic]Stop,
	row_stops:    [dynamic]Stop,
	breaks:       [dynamic]uint,
	whitespace:   [dynamic]uint,
	gaps:         [dynamic]uint,
	fragment_edges: [dynamic]uint,
	boundaries:   [dynamic]uint,
	marker_edges: [dynamic]uint,
	markers:      [dynamic]R,
	tokens:       [dynamic]h.Line_Token,
	seg_spans:    [dynamic]r.Rich_Span,
	seg_marks:    [dynamic]dec.Mark,
	candidates:   [dynamic]uint,
	row_plans:    [dynamic]Row_Plan,
	run_ends:     [dynamic]uint,
	piece_xs:     [dynamic]Stop,
	starts:       [dynamic]uint,
	ranges:       [dynamic]R,
	bg_items:     [dynamic]Bg_Item,
	extent_rects: [dynamic]Rect,
	frame_pens: [dynamic]Piece_Measure,
	frame_boxes: [dynamic]Box_Measure,
	spans_sweep:  Sweep,
	marks_sweep:  Sweep,
	cache:        Text_Store, // shaping and wrap cache of the editor path
	cache_alloc:  A,
	sc:           Seg_Cache,
	ready:        bool,
}

@(private)
Row_Plan :: struct {
	from, to:     uint,
	height:       f32,
	visible_width: f32,
	spacing:      f32,
	has_spacing:  bool,
}

@(private)
Bg_Item :: struct {
	row:   uint,
	order: uint,
	bytes: R,
	color: Color,
}

// A reusable sweep over [from, to) intervals: events are sorted once and the
// active ordinals are kept ordered, so the candidates overlapping a segment
// are found in time proportional to their number.
@(private)
Sweep :: struct {
	events: [dynamic]Event,
	active: Active_Set,
	next:   int,
}

@(private)
sweep_init :: proc(sw: ^Sweep, a: A) {
	sw.events = make([dynamic]Event, 0, 0, a)
	sw.active.items = make([dynamic]uint, 0, 0, a)
	sw.next = 0
}

@(private)
sweep_destroy :: proc(sw: ^Sweep) {
	delete(sw.events)
	delete(sw.active.items)
	sw^ = {}
}

@(private)
sweep_reset :: proc(sw: ^Sweep) {
	clear(&sw.events)
	clear(&sw.active.items)
	sw.next = 0
}

@(private)
sweep_add :: proc(sw: ^Sweep, ordinal, from, to: uint) -> bool {
	if from >= to {
		return true
	}
	return push(&sw.events, Event{from, ordinal, true}) && push(&sw.events, Event{to, ordinal, false})
}

@(private)
sweep_seal :: proc(sw: ^Sweep) -> bool {
	slice.sort_by(sw.events[:], event_less)
	err := reserve(&sw.active.items, len(sw.events) / 2)
	return err == nil
}

// sweep_collect appends the ordinals of every interval overlapping
// [from, to) in ascending order. Calls must have non-decreasing `from`.
@(private)
sweep_collect :: proc(sw: ^Sweep, from, to: uint, out: ^[dynamic]uint) -> bool {
	for sw.next < len(sw.events) && sw.events[sw.next].pos <= from {
		event := sw.events[sw.next]
		sw.next += 1
		if event.open {
			if !active_insert(&sw.active, event.ordinal) {
				return false
			}
		} else {
			active_remove(&sw.active, event.ordinal)
		}
	}
	first := len(out)
	for ordinal in sw.active.items {
		if !push(out, ordinal) {
			return false
		}
	}
	for index := sw.next; index < len(sw.events) && sw.events[index].pos < to; index += 1 {
		if sw.events[index].open && !push(out, sw.events[index].ordinal) {
			return false
		}
	}
	slice.sort(out[first:])
	return true
}

@(private)
plan_data_init :: proc(stage: ^Plan_Data, a: A) {
	stage^ = {}
	stage.faces = make([dynamic]Face, 0, 0, a)
	stage.face_ascents = make([dynamic]f64, 0, 0, a)
	stage.details = make([dynamic]Face_Detail, 0, 0, a)
	stage.rows = make([dynamic]Row, 0, 0, a)
	stage.heights = make([dynamic]f32, 0, 0, a)
	stage.line_offsets = make([dynamic]f32, 0, 0, a)
	stage.visible = make([dynamic]Visual_Row, 0, 0, a)
	stage.media = make([dynamic]Media, 0, 0, a)
	stage.raw_media = make([dynamic]Media, 0, 0, a)
	stage.backgrounds = make([dynamic]Background, 0, 0, a)
	stage.fixed_backgrounds = make([dynamic]Background_Source, 0, 0, a)
	stage.pieces = make([dynamic]Piece, 0, 0, a)
	stage.piece_glyphs = make([dynamic][2]int, 0, 0, a)
	stage.glyphs = make([dynamic]Glyph, 0, 0, a)
	stage.positions = make([dynamic]Position, 0, 0, a)
	stage.marked_rects = make([dynamic]Rect, 0, 0, a)
	selection_part_init(&stage.selection_part, a)
	stage.runs = make([dynamic]Row_Run_Geometry, 0, 0, a)
	stage.vis_runs = make([dynamic]Geom_Run, 0, 0, a)
	stage.ime_stops = make([dynamic]Ime_Stop, 0, 0, a)
	stage.ime_glyphs = make([dynamic]Ime_Glyph, 0, 0, a)
	stage.offsets = make([dynamic]Row_Offsets, 0, 0, a)
	measures_init(&stage.measures, a)
	stage.vis_offsets = make([dynamic][2]int, 0, 0, a)
	stage.scalar_bytes = make([dynamic]uint, 0, 0, a)
	stage.scalar_units = make([dynamic]uint, 0, 0, a)
	stage.ready = true
}

// plan_data_destroy frees every slab. `a` is the allocator the data was staged
// with; face names are owned strings of that allocator.
@(private)
plan_data_destroy :: proc(stage: ^Plan_Data, a: A) {
	if !stage.ready {
		return
	}
	for face in stage.faces {
		if len(face.postscript_name) > 0 {
			delete(face.postscript_name, a)
		}
	}
	if len(stage.text) > 0 {
		delete(stage.text, a)
	}
	delete(stage.faces)
	delete(stage.face_ascents)
	delete(stage.details)
	delete(stage.rows)
	delete(stage.heights)
	delete(stage.line_offsets)
	delete(stage.visible)
	delete(stage.media)
	delete(stage.raw_media)
	delete(stage.backgrounds)
	delete(stage.fixed_backgrounds)
	delete(stage.pieces)
	delete(stage.piece_glyphs)
	delete(stage.glyphs)
	delete(stage.positions)
	delete(stage.marked_rects)
	selection_part_destroy(&stage.selection_part)
	delete(stage.runs)
	delete(stage.vis_runs)
	delete(stage.ime_stops)
	delete(stage.ime_glyphs)
	delete(stage.offsets)
	measures_destroy(&stage.measures)
	delete(stage.vis_offsets)
	delete(stage.scalar_bytes)
	delete(stage.scalar_units)
	stage^ = {}
}

plan_destroy :: proc(p: ^Plan) {
	if p == nil {
		return
	}
	plan_data_destroy(&p.data, p.allocator)
	p^ = {}
}

// publish_candidate moves a fully built candidate into the live owner. A failed
// publication leaves both owners unchanged. The caller retains the candidate
// until this operation succeeds and destroys it after an unsuccessful attempt.
publish_candidate :: proc(p, candidate: ^Plan) -> Error {
	if p == nil || candidate == nil || p == candidate || !candidate.live || candidate.invalidated {
		return .Invalid_Data
	}
	if p.revision == max(u64) {
		return .Overflow
	}
	old, old_allocator, was_live := p.data, p.allocator, p.live
	p.data, p.allocator, p.live = candidate.data, candidate.allocator, true
	candidate.data, candidate.allocator, candidate.live = {}, {}, false
	p.revision += 1
	p.invalidated = false
	if was_live {
		plan_data_destroy(&old, old_allocator)
	}
	return .None
}

// workspace_init prepares scratch capacity. `a` must be a live freeing
// allocator that reports failures and outlives the workspace and its plans.
workspace_init :: proc(w: ^Workspace, a: A) -> Error {
	return workspace_init_with_cache(w, a, a, tc.DEFAULT_BUDGET)
}

// workspace_init_with_cache is workspace_init with explicit storage for the
// shaping and wrap cache. `store_allocator` backs every cache allocation
// (entries, keys, index, candidates) and must outlive the workspace; budget 0
// disables admission. Partial initialisation is unwound on failure.
workspace_init_with_cache :: proc(w: ^Workspace, a: A, store_allocator: A, budget: u64) -> Error {
	if w == nil || a.procedure == nil || store_allocator.procedure == nil {
		return .Invalid_Data
	}
	// A live workspace owns retained nodes and CoreFoundation handles.
	if w.ready {
		return .Invalid_Data
	}
	w^ = {}
	w.cache_alloc = store_allocator
	w.allocator = a
	native_segment_init(&w.seg, a)
	w.anchors = make([dynamic]Anchor, 0, 0, a)
	w.anchor_elems = make([dynamic]uint, 0, 0, a)
	w.stops = make([dynamic]Stop, 0, 0, a)
	w.row_stops = make([dynamic]Stop, 0, 0, a)
	w.breaks = make([dynamic]uint, 0, 0, a)
	w.whitespace = make([dynamic]uint, 0, 0, a)
	w.gaps = make([dynamic]uint, 0, 0, a)
	w.fragment_edges = make([dynamic]uint, 0, 0, a)
	w.boundaries = make([dynamic]uint, 0, 0, a)
	w.marker_edges = make([dynamic]uint, 0, 0, a)
	w.markers = make([dynamic]R, 0, 0, a)
	w.tokens = make([dynamic]h.Line_Token, 0, 0, a)
	w.seg_spans = make([dynamic]r.Rich_Span, 0, 0, a)
	w.seg_marks = make([dynamic]dec.Mark, 0, 0, a)
	w.candidates = make([dynamic]uint, 0, 0, a)
	w.row_plans = make([dynamic]Row_Plan, 0, 0, a)
	w.run_ends = make([dynamic]uint, 0, 0, a)
	w.piece_xs = make([dynamic]Stop, 0, 0, a)
	w.starts = make([dynamic]uint, 0, 0, a)
	w.ranges = make([dynamic]R, 0, 0, a)
	w.bg_items = make([dynamic]Bg_Item, 0, 0, a)
	w.extent_rects = make([dynamic]Rect, 0, 0, a)
	w.frame_pens = make([dynamic]Piece_Measure, 0, 0, a)
	w.frame_boxes = make([dynamic]Box_Measure, 0, 0, a)
	sweep_init(&w.spans_sweep, a)
	sweep_init(&w.marks_sweep, a)
	w.sc.cand_rows = make([dynamic]Layout_Row, 0, 0, store_allocator)
	w.sc.cand_faces = make([dynamic]Native_Face, 0, 0, store_allocator)
	w.sc.shape_map = make([dynamic]u32, 0, 0, a)
	w.sc.layout_map = make([dynamic]u32, 0, 0, a)
	w.ready = true
	status := tc.init(&w.cache, store_allocator, budget, shape_entry_destroy, layout_entry_destroy, shape_entry_cost, layout_entry_cost)
	if status != .Ok {
		workspace_destroy(w)
		if status == .Exhausted {
			return .Overflow
		}
		return .Invalid_Data
	}
	return .None
}

// workspace_cache_clear drops every cached entry. Call it between builds
// after a provider or font environment change. Plans, the epoch and the
// cumulative diagnostics are kept.
workspace_cache_clear :: proc(w: ^Workspace) -> Error {
	if w == nil || !w.ready {
		return .Invalid_Data
	}
	if w.cache.ready {
		tc.clear_all(&w.cache)
	}
	return .None
}

// workspace_cache_stats returns a value snapshot of the cache diagnostics.
workspace_cache_stats :: proc(w: ^Workspace) -> tc.Stats {
	if w == nil || !w.ready {
		return {}
	}
	return tc.stats(&w.cache)
}

workspace_destroy :: proc(w: ^Workspace) {
	if w == nil || !w.ready {
		return
	}
	candidate_discard(w)
	delete(w.sc.cand_rows)
	delete(w.sc.cand_faces)
	delete(w.sc.shape_map)
	delete(w.sc.layout_map)
	if w.cache.ready {
		tc.destroy(&w.cache)
	}
	native_fonts_destroy(&w.fonts)
	native_segment_destroy(&w.seg)
	delete(w.anchors)
	delete(w.anchor_elems)
	delete(w.stops)
	delete(w.row_stops)
	delete(w.breaks)
	delete(w.whitespace)
	delete(w.gaps)
	delete(w.fragment_edges)
	delete(w.boundaries)
	delete(w.marker_edges)
	delete(w.markers)
	delete(w.tokens)
	delete(w.seg_spans)
	delete(w.seg_marks)
	delete(w.candidates)
	delete(w.row_plans)
	delete(w.run_ends)
	delete(w.piece_xs)
	delete(w.starts)
	delete(w.ranges)
	delete(w.bg_items)
	delete(w.extent_rects)
	delete(w.frame_pens)
	delete(w.frame_boxes)
	sweep_destroy(&w.spans_sweep)
	sweep_destroy(&w.marks_sweep)
	w^ = {}
}

view :: proc(p: ^Plan) -> View {
	if p == nil || !p.live {
		return {}
	}
	return p.data.view
}
