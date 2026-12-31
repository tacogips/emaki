#+build darwin
package rich_layout

// Selection and scroll refresh. A command build keeps, beside its slabs, the
// unrounded measurements that only the line loop can compute. A pure selection
// or scroll change then rebuilds the geometry from them without segmenting,
// wrapping or shaping any line. The y values replay the additions of the line
// loop in the same order, so the result equals a cold build bit for bit.

import "core:strings"
import c "../rich_commands"

// One entry per row. Every range indexes a Measures buffer.
@(private)
Row_Measure :: struct {
	// Paragraph stack height at the segment (or block) top, and the heights of
	// the earlier rows of that segment.
	stack_h, hsf:       f32,
	// baseline = row_y + center + ascent.
	center, ascent:     f32,
	stops:              [2]int, // final display offset -> x map
	bounds:             [2]int, // source/display boundaries, shared by a segment
	glyphs, runs:       [2]int, // only rows with RTL runs
	fixed_bg:           int,    // highlight rectangles below the selection
	has_rtl, last:      bool,
	lead_bg:            bool,   // the segment's line background precedes this row
}

// Every block or preview box, visible or not, in emission order.
@(private)
Box_Measure :: struct {
	line:    uint,
	stack_h: f32,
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
	piece_y:    [dynamic]f32, // parallel to pieces
	glyph_y:    [dynamic]f32, // parallel to glyphs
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
	m.piece_y = make([dynamic]f32, 0, 0, a)
	m.glyph_y = make([dynamic]f32, 0, 0, a)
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
	delete(m.piece_y)
	delete(m.glyph_y)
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
// text, spans, blocks, elements, previews, formats, marks, font, cursor, wrap
// and viewport must be those of the owner's build. Text, revision, mark, wrap
// and viewport are checked here; a mismatch is Invalid_Data and stages nothing.
// The caller keeps owner pinned and exclusive until discard or commit.
// lifetime: owner owns the text, indexes and measurements borrowed by pending.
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
	if !m.complete || len(m.rows) != len(src.rows) || len(m.piece_y) != len(src.pieces) ||
	   len(m.glyph_y) != len(src.glyphs) || len(src.offsets) != len(src.rows) ||
	   len(m.lines) != len(src.heights) || !prefix_tables_valid(src) ||
	   old.doc_version != inputs.doc_version || old.marked != inputs.marked || old.viewport != inputs.viewport ||
	   old.wrap != inputs.wrap || old.wrap_width != inputs.wrap_width || old.font_key != inputs.font_key ||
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
	err := refresh_stage(&stage, w, data, options, inputs, src)
	if err != .None {
		plan_data_destroy(&stage, w.allocator)
		return err
	}
	pending^ = Pending_Build{data = stage, allocator = w.allocator, source = owner, stamp = stamp, revoked = true, carries_measures = true}
	return .None
}

@(private)
refresh_stage :: proc(stage: ^Plan_Data, w: ^Workspace, data: Content, options: Options, inputs: Inputs, src: ^Plan_Data) -> Error {
	a := w.allocator
	if !append_all(&stage.rows, src.rows[:]) || !append_all(&stage.offsets, src.offsets[:]) ||
	   !append_all(&stage.pieces, src.pieces[:]) || !append_all(&stage.piece_glyphs, src.piece_glyphs[:]) ||
	   !append_all(&stage.glyphs, src.glyphs[:]) || !append_all(&stage.positions, src.positions[:]) ||
	   !append_all(&stage.runs, src.runs[:]) || !append_all(&stage.ime_stops, src.ime_stops[:]) ||
	   !append_all(&stage.ime_glyphs, src.ime_glyphs[:]) || !append_all(&stage.heights, src.heights[:]) ||
	   !append_all(&stage.line_offsets, src.line_offsets[:]) || !append_all(&stage.details, src.details[:]) ||
	   !append_all(&stage.face_ascents, src.face_ascents[:]) {
		return .Out_Of_Memory
	}
	stage.total_height = src.total_height
	when ODIN_TEST {
		copied := [?]struct {count, bytes_per_element: int}{
			{len(src.rows), size_of(Row)},
			{len(src.offsets), size_of(Row_Offsets)},
			{len(src.pieces), size_of(Piece)},
			{len(src.piece_glyphs), size_of([2]int)},
			{len(src.glyphs), size_of(Glyph)},
			{len(src.positions), size_of(Position)},
			{len(src.runs), size_of(Geom_Run)},
			{len(src.ime_stops), size_of(Ime_Stop)},
			{len(src.ime_glyphs), size_of(Ime_Glyph)},
			{len(src.heights), size_of(f32)},
			{len(src.line_offsets), size_of(f32)},
			{len(src.details), size_of(Face_Detail)},
			{len(src.faces), size_of(Face)},
			{len(src.face_ascents), size_of(f64)},
		}
		for slab in copied {
			w.audit.slab += slab.count
			w.audit.slab_bytes += slab.count * slab.bytes_per_element
		}
	}
	for face in src.faces {
		name := ""
		if len(face.postscript_name) > 0 {
			cloned, err := strings.clone(face.postscript_name, a)
			if err != nil {
				return .Out_Of_Memory
			}
			name = cloned
		}
		if !push(&stage.faces, Face{name, face.size}) {
			if len(name) > 0 {
				delete(name, a)
			}
			return .Out_Of_Memory
		}
	}

	if err := place_retained_rows(stage, w, data, options, inputs, &src.measures, src.rects[:], src.backgrounds[:], true); err != .None {
		return err
	}
	return publish_slices(stage, src.text, inputs, &w.audit)
}

// The caller supplies the old paint geometry, and stage owns its rows and
// their offsets. Frame-dependent rectangles are recreated in document order.
// lifetime: m and the source arrays are borrowed until placement finishes.
@(private)
place_retained_rows :: proc(stage: ^Plan_Data, w: ^Workspace, data: Content, options: Options, inputs: Inputs,
	m: ^Measures, old_rects: []Rect, old_backgrounds: []Background, audit_refresh: bool, fresh_rows := [2]int{}) -> Error {
	selection := R{min(data.selection.anchor, data.selection.head), max(data.selection.anchor, data.selection.head)}
	collapsed := data.selection.anchor == data.selection.head
	color := DEFAULT_SELECTION
	if options.palette != nil {
		color = options.palette.selection
	}
	stroke := f32(2)
	if options.cursor != .Bar {
		stroke = options.font.size * 0.6
	}

	line_y := f32(inputs.viewport.y) - inputs.scroll_y
	row_next, box_next, bg_next := 0, 0, 0
	for height, line in stage.heights {
		when ODIN_TEST {if audit_refresh {w.audit.lines += 1}}
		for box_next < len(m.boxes) && m.boxes[box_next].line == uint(line) {
			box := m.boxes[box_next]
			when ODIN_TEST {w.audit.boxes += 1}
			rect := IRect{box.x, sat_i32(floor32(line_y + box.stack_h)), box.w, box.h}
			if clipped, visible := clipped_media(rect, inputs.viewport); visible {
				if !push(&stage.media, Media{box.id, clipped}) || !push(&stage.raw_media, Media{box.id, rect}) {
					return .Out_Of_Memory
				}
			}
			box_next += 1
		}

		first := row_next
		for row_next < len(stage.rows) && stage.rows[row_next].visual.line == uint(line) {
			row_next += 1
		}
		clear(&w.markers)
		for row in stage.rows[first:row_next] {
			when ODIN_TEST {w.audit.markers += 1}
			if row.block.present && !push(&w.markers, row.segment) {
				return .Out_Of_Memory
			}
		}
		owner := caret_owner(data.selection.head, w.markers[:])

		marker_index: uint
		for index in first ..< row_next {
			rm := m.rows[index]
			row := &stage.rows[index]
			off := &stage.offsets[index]
			old := off^
			off.background = len(stage.backgrounds)
			if fresh_rows[0] <= index && index < fresh_rows[1] {
				// The builder already used this frame's selection and y.
				// Put the window's rectangles into the new row order.
				bg_end := bg_next + rm.fixed_bg + (1 if rm.lead_bg else 0) + old.selection[1] - old.selection[0]
				if !append_all(&stage.rects, old_rects[old.selection[0]:old.marked[1]]) ||
				   !append_all(&stage.backgrounds, old_backgrounds[bg_next:bg_end]) {return .Out_Of_Memory}
				delta := len(stage.rects) - old.marked[1]
				off.selection = rebase_pair(old.selection, delta)
				off.marked = rebase_pair(old.marked, delta)
				bg_next = bg_end
				continue
			}
			row.caret = {}
			when ODIN_TEST {w.audit.rows += 1}
			if row.block.present {
				top := line_y + rm.stack_h
				row.y = top
				row.baseline = top + row.height
				row.visual.rect.y = sat_i32(floor32(top))
				rect := row.visual.rect
				start := len(stage.rects)
				off.marked = {start, start}
				off.selection = {start, start}
				box := Rect{f32(rect.x), f32(rect.y), f32(rect.w), f32(rect.h)}
				if selection.from < row.segment.to && row.segment.from < selection.to {
					if !push(&stage.rects, box) || !push(&stage.backgrounds, Background{box, color}) {
						return .Out_Of_Memory
					}
					off.selection[1] = len(stage.rects)
				}
				bg_next += old.selection[1] - old.selection[0]
				edge_matches := (owner.kind == .Marker_Start || owner.kind == .Marker_End) && owner.index == marker_index
				if edge_matches && collapsed {
					edge := Edge.Start if owner.kind == .Marker_Start else Edge.End
					row.caret = {true, marker_caret_rect(rect, edge, stroke)}
				}
				marker_index += 1
				continue
			}

			row_y := line_y + rm.stack_h + rm.hsf
			row.y = row_y
			row.baseline = row_y + rm.center + rm.ascent
			off.paint = {f64(row.baseline), f64(row.baseline)}
			row.visual.rect.y = sat_i32(floor32(row_y))
			for &run in stage.runs[old.runs[0]:old.runs[1]] {
				run.rect.y = row.visual.rect.y
			}
			for p in old.pieces[0] ..< old.pieces[1] {
				piece := &stage.pieces[p]
				piece.origin.y = row.baseline - m.piece_y[p] - piece.rise
				span := stage.piece_glyphs[p]
				ascent := stage.face_ascents[stage.glyphs[span[0]].face]
				include_paint_decoration(&off.paint, piece.style, row.baseline, piece.rise, ascent)
				when ODIN_TEST {w.audit.glyphs += span[1] - span[0]}
				for g in span[0] ..< span[1] {
					stage.glyphs[g].origin.y = row.baseline - m.glyph_y[g] - piece.rise
					y := f64(stage.glyphs[g].origin.y)
					include_paint_y(&off.paint, y, y)
				}
			}

			expanded := Expanded_Tabs{boundaries = m.bounds[rm.bounds[0]:rm.bounds[1]]}
			stops := m.stops[rm.stops[0]:rm.stops[1]]
			start := len(stage.rects)
			if selection.from < selection.to {
				if shown, hit := display_range_for_row(expanded, row.segment.from, selection, row.display); hit {
					if rm.has_rtl {
						source := Run_Source{m.row_glyphs[rm.glyphs[0]:rm.glyphs[1]], m.row_runs[rm.runs[0]:rm.runs[1]], m.order[rm.runs[0]:rm.runs[1]]}
						if !push_run_rects(&stage.rects, source, shown, row.origin_x, row_y, row.height) {
							return .Out_Of_Memory
						}
					} else {
						left, right := x_for_stops(stops, shown.from), x_for_stops(stops, shown.to)
						if !push(&stage.rects, Rect{row.origin_x + left, row_y, right - left, row.height}) {
							return .Out_Of_Memory
						}
					}
				}
			}
			off.selection = {start, len(stage.rects)}
			off.marked = {len(stage.rects), len(stage.rects)}
			for marked in old_rects[old.marked[0]:old.marked[1]] {
				rect := marked
				rect.y = row_y
				if !push(&stage.rects, rect) {
					return .Out_Of_Memory
				}
			}
			off.marked[1] = len(stage.rects)

			// Painter order: line background, highlights, selection.
			kept := rm.fixed_bg + (1 if rm.lead_bg else 0)
			if kept > len(old_backgrounds) - bg_next {
				return .Invalid_Data
			}
			for n in 0 ..< kept {
				background := old_backgrounds[bg_next]
				background.rect.y = line_y + rm.stack_h if rm.lead_bg && n == 0 else row_y
				if !push(&stage.backgrounds, background) {
					return .Out_Of_Memory
				}
				bg_next += 1
			}
			bg_next += old.selection[1] - old.selection[0]
			for rect in stage.rects[off.selection[0]:off.selection[1]] {
				if !push(&stage.backgrounds, Background{rect, color}) {
					return .Out_Of_Memory
				}
			}

			if collapsed && owner.kind == .Text {
				if shown, has := caret_in_row(expanded, row.segment.from, data.selection.head, row.display, rm.last); has {
					row.caret = {true, caret_rect(options, row.origin_x + x_for_stops(stops, shown), row_y, row.height)}
				}
			}
		}
		line_y += height
	}
	if row_next != len(stage.rows) || box_next != len(m.boxes) || bg_next != len(old_backgrounds) {
		return .Invalid_Data
	}
	return .None
}
