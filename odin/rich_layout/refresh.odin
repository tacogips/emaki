#+build darwin
package rich_layout

// Selection and scroll refresh. A command build keeps, beside its slabs, the
// unrounded measurements that only the line loop can compute. A pure selection
// or scroll change then rebuilds the geometry from them without segmenting,
// wrapping or shaping any line. The y values replay the additions of the line
// loop in the same order, so the result equals a cold build bit for bit.

import c "../rich_commands"

// One entry per row. Every range indexes a Measures buffer.
@(private)
Row_Measure :: struct {
	// Paragraph stack height at the segment (or block) top, and the heights of
	// the earlier rows of that segment.
	stack_h, hsf:       f32,
	stops:              [2]int, // final display offset -> x map
	bounds:             [2]int, // source/display boundaries, shared by a segment
	glyphs, runs:       [2]int, // only rows with RTL runs
	fixed_bg:           int,    // highlight rectangles below the selection
	has_rtl, last:      bool,
	lead_bg:            bool,   // the segment's line background precedes this row
}

// Vertical geometry measured while shaping one piece. Ascent is independent
// of the face table's index, which a staged edit can remap.
@(private)
Piece_Measure :: struct {
	ordinates: [2]f32,
	ascent: f64,
}

// Every block or preview box, visible or not, in emission order.
@(private)
Box_Measure :: struct {
	line:    uint,
	stack_h: f32,
	top:     Content_Top,
	id:      u64,
	x, w, h: i32,
}

// lifetime: owned by the Plan_Data that holds it, released by measures_destroy
// with that data. Immutable after the build, so a refresh reads it in place and
// publication moves it to the new data.
@(private)
Measures :: struct {
	rows:       [dynamic]Row_Measure,
	boxes:      [dynamic]Box_Measure,
	stops:      [dynamic]Stop,
	bounds:     [dynamic]Boundary,
	pen_bounds: [dynamic]Piece_Measure, // parallel to pieces
	row_glyphs: [dynamic]Row_Glyph,
	row_runs:   [dynamic]Row_Run,
	order:      [dynamic]Run_Key,
	// Id and start of every logical line, the frame block table. A line ends
	// one byte before the next start, the last one at the end of the body.
	lines:      [dynamic]Block_Ref,
	complete:   bool,
	edit:       Edit_Inputs,
}

@(private)
measures_init :: proc(m: ^Measures, a: A) {
	m^ = {}
	m.rows = make([dynamic]Row_Measure, 0, 0, a)
	m.boxes = make([dynamic]Box_Measure, 0, 0, a)
	m.stops = make([dynamic]Stop, 0, 0, a)
	m.bounds = make([dynamic]Boundary, 0, 0, a)
	m.pen_bounds = make([dynamic]Piece_Measure, 0, 0, a)
	m.row_glyphs = make([dynamic]Row_Glyph, 0, 0, a)
	m.row_runs = make([dynamic]Row_Run, 0, 0, a)
	m.order = make([dynamic]Run_Key, 0, 0, a)
	m.lines = make([dynamic]Block_Ref, 0, 0, a)
	edit_inputs_init(&m.edit, a)
}

@(private)
measures_destroy :: proc(m: ^Measures) {
	delete(m.rows)
	delete(m.boxes)
	delete(m.stops)
	delete(m.bounds)
	delete(m.pen_bounds)
	delete(m.row_glyphs)
	delete(m.row_runs)
	delete(m.order)
	delete(m.lines)
	edit_inputs_destroy(&m.edit)
	m^ = {}
}

// append_all reports both allocator failure and a partial append as false.
@(private)
append_all :: proc(out: ^[dynamic]$T, src: []T) -> bool {
	before := len(out)
	when ODIN_TEST {before_cap := cap(out)}
	_, err := append(out, ..src)
	when ODIN_TEST {note_slab_growth(out, before_cap)}
	return err == nil && len(out) == before + len(src)
}

// The row's final x map, and for a row with RTL runs its glyph extents.
@(private)
capture_measure :: proc(m: ^Measures, row: Row_Measure, xmap: []Stop, native: ^Native_Row) -> bool {
	entry := row
	entry.stops = {len(m.stops), len(m.stops) + len(xmap)}
	if !append_all(&m.stops, xmap) {
		return false
	}
	entry.has_rtl = native.has_rtl
	if native.has_rtl {
		entry.glyphs = {len(m.row_glyphs), len(m.row_glyphs) + len(native.glyphs)}
		entry.runs = {len(m.row_runs), len(m.row_runs) + len(native.runs)}
		// order and runs are parallel, so one range serves both.
		if len(native.order) != len(native.runs) || !append_all(&m.row_glyphs, native.glyphs[:]) ||
		   !append_all(&m.row_runs, native.runs[:]) || !append_all(&m.order, native.order[:]) {
			return false
		}
	}
	return push(&m.rows, entry)
}

// stage_refreshed_commands stages a pure selection or scroll change from the
// retained measurements. Only the caller can know that nothing else changed:
// text, spans, blocks, elements, previews, formats, marks, font, wrap
// and viewport origin must be those of the owner's build. Text, revision, mark, wrap
// and viewport are checked here; a mismatch is Invalid_Data and stages nothing.
// The caller keeps owner pinned and exclusive until discard or commit.
// lifetime: owner owns the borrowed document, measures and text, and owns the
// selection when its placement inputs are unchanged.
stage_refreshed_commands :: proc(pending: ^Pending_Build, owner: ^Plan, stamp: u64, w: ^Workspace, commands: ^c.Rich_Commands, options: Options) -> Error {
	if pending == nil || pending.source != nil || pending.data.ready || owner == nil || w == nil || !w.ready || commands == nil {
		return .Invalid_Data
	}
	when ODIN_TEST {w.audit_passes += 1}
	data := content(commands)
	if owner.revision == max(u64) {
		return .Overflow
	}
	if !owner.live || !owner.data.ready || owner.revision != stamp || !owner.invalidated ||
	   owner.allocator.procedure != w.allocator.procedure || owner.allocator.data != w.allocator.data ||
	   owner.data.text != data.text {
		return .Invalid_Data
	}
	src := &owner.data
	inputs := layout_inputs(data, options)
	old := src.view.inputs
	m := &src.measures
	if !m.complete || len(m.rows) != len(src.rows) || len(m.pen_bounds) != len(src.pieces) ||
	   len(src.offsets) != len(src.rows) ||
	   len(m.lines) != len(src.heights) || !prefix_tables_valid(src) ||
	   old.doc_version != inputs.doc_version || old.marked != inputs.marked ||
	   ((old.viewport != inputs.viewport || old.wrap_width != inputs.wrap_width) && !width_free(src, data, options)) ||
	   old.wrap != inputs.wrap || old.font_key != inputs.font_key ||
	   old.fold_version != inputs.fold_version {
		return .Invalid_Data
	}
	when ODIN_TEST {
		w.audit.compared += len(data.text)
		audit_inputs(w, data)
	}
	if err := validate(data, options); err != .None {
		return err
	}
	stage: Plan_Data
	plan_data_init(&stage, w.allocator)
	placement := selection_placement(data, options)
	previous := src.selection_part.placement
	when ODIN_TEST && #config(RICH_LAYOUT_SCROLL_IGNORE_SELECTION_COLOR_CONTROL, false) {
		placement.color = previous.color
	}
	// Backgrounds publish the original colour bits, including signed zero.
	borrow := placement.selection == previous.selection && placement.cursor == previous.cursor &&
		placement.stroke == previous.stroke &&
		transmute([4]u32)placement.color == transmute([4]u32)previous.color
	err := stage_retained_frame(&stage, w, src, inputs, options, placement, borrow)
	if err != .None {
		plan_data_destroy(&stage, w.allocator)
		return err
	}
	pending^ = Pending_Build{data = stage, allocator = w.allocator, source = owner, stamp = stamp, revoked = true, carries_measures = true, borrows_document = true, borrows_selection = borrow}
	return .None
}

@(private)
BAR_CARET_STROKE :: f32(2)

PAINT_CARET_BAR :: BAR_CARET_STROKE

@(private)
selection_placement :: proc(data: Content, options: Options) -> Selection_Placement {
	stroke := BAR_CARET_STROKE if options.cursor == .Bar else options.font.size * 0.6
	color := DEFAULT_SELECTION if options.palette == nil else options.palette.selection
	return {data.selection, options.cursor, stroke, color}
}

// lifetime: src owns the document and any reused selection. Stage owns its
// frame lists and the replacement selection when the placement changes.
@(private)
stage_retained_frame :: proc(stage: ^Plan_Data, w: ^Workspace, src: ^Plan_Data, inputs: Inputs,
	options: Options, placement: Selection_Placement, borrows_selection: bool) -> Error {
	part := &src.selection_part
	if !borrows_selection {
		part = &stage.selection_part
		if err := build_selection_part(part, w, src, placement, options); err != .None {return err}
	}
	when ODIN_TEST {
		before := w.audit
	}
	err := publish_frame(stage, src, part, src.text, inputs, src.measures.pen_bounds[:], src.measures.boxes[:], &w.audit)
	when ODIN_TEST {
		after := w.audit
		w.audit.rows += after.clip_probes - before.clip_probes + after.clip_end_probes - before.clip_end_probes +
			after.clip_scanned - before.clip_scanned + after.clip_candidates - before.clip_candidates +
			after.paint_probes - before.paint_probes + after.published_rows - before.published_rows
		control := #config(EDIT_BENCH_SCROLL_COPY_CONTROL, false) if borrows_selection else #config(EDIT_BENCH_ARROW_COPY_CONTROL, false)
		if control {
			one: [1]Row
			copied := copy(one[:], src.rows[:min(1, len(src.rows))])
			w.audit.slab += copied
			w.audit.slab_bytes += copied * size_of(Row)
		}
	}
	return err
}

// Reposition copied rows of an edited document and compute their selection.
// lifetime: m and the cold selection of the fresh rows are borrowed for this call.
@(private)
place_edited_rows :: proc(stage: ^Plan_Data, w: ^Workspace, data: Content, options: Options, m: ^Measures,
	fresh_rows: [2]int, fresh: ^Selection_Part) -> Error {
	part := &stage.selection_part
	part.placement = selection_placement(data, options)
	line_top: Content_Top
	row_next, fresh_next := 0, 0
	for height, line in stage.heights {
		first := row_next
		for row_next < len(stage.rows) && stage.rows[row_next].visual.line == uint(line) {row_next += 1}
		if err := selection_markers(w, stage.rows[first:row_next]); err != .None {return err}
		owner := caret_owner(data.selection.head, w.markers[:])
		marker_index: uint
		for index in first ..< row_next {
			row := &stage.rows[index]
			if fresh_rows[0] <= index && index < fresh_rows[1] {
				if fresh_next < len(fresh.rows) && fresh.rows[fresh_next].row == index {
					entry := fresh.rows[fresh_next]
					start := len(part.rects)
					if !append_all(&part.rects, fresh.rects[entry.rects[0]:entry.rects[1]]) ||
					   !record_selection_row(part, index, start) {return .Out_Of_Memory}
					fresh_next += 1
				}
				continue
			}
			when ODIN_TEST {w.audit.rows += 1}
			rm := m.rows[index]
			top, top_err := offset_top(line_top, f64(rm.stack_h) + f64(rm.hsf))
			if top_err != .None {return top_err}
			row.content_top = top
			span := stage.offsets[index].fixed
			for i in span[0] ..< span[1] {stage.fixed_backgrounds[i].top = top}
			if rm.lead_bg {
				lead, lead_err := offset_top(line_top, f64(rm.stack_h))
				if lead_err != .None {return lead_err}
				stage.fixed_backgrounds[span[0]].top = lead
			}
			if err := place_selection_row(part, row, index, m, options, owner, marker_index); err != .None {return err}
			if row.block.present {marker_index += 1}
		}
		next, err := offset_top(line_top, f64(height))
		if err != .None {return err}
		line_top = next
	}
	return .None if row_next == len(stage.rows) else .Invalid_Data
}

// lifetime: w owns the marker scratch, and the current layout owns rows.
@(private)
selection_markers :: proc(w: ^Workspace, rows: []Row) -> Error {
	clear(&w.markers)
	for row in rows {
		when ODIN_TEST {w.audit.markers += 1}
		if row.block.present && !push(&w.markers, row.segment) {return .Out_Of_Memory}
	}
	return .None
}

// lifetime: part owns the output. Row and m belong to the active layout.
@(private)
place_selection_row :: proc(part: ^Selection_Part, row: ^Row, index: int, m: ^Measures,
	options: Options, owner: Owner, marker_index: uint) -> Error {
	anchor, head := part.placement.selection.anchor, part.placement.selection.head
	selection := R{min(anchor, head), max(anchor, head)}
	collapsed := anchor == head
	start := len(part.rects)
	if row.block.present {
		rect := place_box(row.visual.box, 0)
		if selection.from < row.segment.to && row.segment.from < selection.to &&
		   !push(&part.rects, Rect{f32(rect.x), 0, f32(rect.w), f32(rect.h)}) {return .Out_Of_Memory}
		edge_matches := (owner.kind == .Marker_Start || owner.kind == .Marker_End) && owner.index == marker_index
		if edge_matches && collapsed {
			edge := Edge.Start if owner.kind == .Marker_Start else Edge.End
			record_caret(part, index, marker_caret_local(rect, edge, part.placement.stroke))
		}
	} else {
		rm := m.rows[index]
		expanded := Expanded_Tabs{boundaries = m.bounds[rm.bounds[0]:rm.bounds[1]]}
		stops := m.stops[rm.stops[0]:rm.stops[1]]
		if !collapsed {
			if shown, hit := display_range_for_row(expanded, row.segment.from, selection, row.display); hit {
				if rm.has_rtl {
					source := Run_Source{m.row_glyphs[rm.glyphs[0]:rm.glyphs[1]], m.row_runs[rm.runs[0]:rm.runs[1]], m.order[rm.runs[0]:rm.runs[1]]}
					if !push_run_rects(&part.rects, source, shown, row.origin_x, 0, row.height) {return .Out_Of_Memory}
				} else {
					left, right := x_for_stops(stops, shown.from), x_for_stops(stops, shown.to)
					if !push(&part.rects, Rect{row.origin_x + left, 0, right - left, row.height}) {return .Out_Of_Memory}
				}
			}
		} else if owner.kind == .Text {
			if shown, has := caret_in_row(expanded, row.segment.from, head, row.display, rm.last); has {
				record_caret(part, index, caret_local_rect(options, row.origin_x + x_for_stops(stops, shown), row.height), options.cursor == .Bar)
			}
		}
	}
	return .None if record_selection_row(part, index, start) else .Out_Of_Memory
}

@(private)
width_free :: proc(src: ^Plan_Data, data: Content, options: Options) -> bool {
	old, new := src.view.inputs, options.inputs
	if old.wrap || new.wrap || old.viewport.x != new.viewport.x || old.viewport.y != new.viewport.y ||
	   len(data.elements) > 0 || len(options.previews) > 0 || len(src.measures.boxes) > 0 {return false}
	for block in data.blocks {
		if block.layout.align != .Left {return false}
	}
	for format in options.formats {
		if format.style.background != nil {return false}
	}
	return true
}

@(private)
text_row_box :: proc(row: Row, inputs: Inputs) -> Row_Box {
	box := row.visual.box
	if !inputs.wrap && !row.block.present {box.w = sat_i32(f32(max(inputs.viewport.w, 0)))}
	return box
}
