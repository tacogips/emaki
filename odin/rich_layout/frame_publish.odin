#+build darwin
package rich_layout

// A background is emitted in document order. A block selection uses the
// placed integer top, while line and text backgrounds use the projected top.
@(private)
Background_Source :: struct {
	rect: Rect,
	color: Color,
	top: Content_Top,
	placed: bool,
}

@(private)
Frame_Row_Index :: struct {
	sorted: bool,
	max_height: i32,
	paint_distance: f64,
}

// Bind slices only for newly populated document slabs. A frame may reuse a
// document whose slices and index are already bound.
// lifetime: stage owns the slabs and text remains pinned until publication.
@(private)
publish_slices :: proc(stage: ^Plan_Data, text: string, inputs: Inputs,
	pens: []Piece_Measure, boxes: []Box_Measure, audit: ^Work_Audit) -> Error {
	for &piece, index in stage.pieces {
		span := stage.piece_glyphs[index]
		piece.glyphs = stage.glyphs[span[0]:span[1]]
	}
	row_index := Frame_Row_Index{sorted = true}
	for &row, index in stage.rows {
		off := stage.offsets[index]
		row.visual.runs = stage.runs[off.runs[0]:off.runs[1]]
		row.ime = {stage.ime_stops[off.ime_stops[0]:off.ime_stops[1]], stage.ime_glyphs[off.ime_glyphs[0]:off.ime_glyphs[1]]}
		row.pieces = stage.pieces[off.pieces[0]:off.pieces[1]]
		row.positions = stage.positions[off.positions[0]:off.positions[1]]
		row.selection_local = stage.rects[off.selection[0]:off.selection[1]]
		row.marked_local = stage.rects[off.marked[0]:off.marked[1]]
		if index > 0 && stage.rows[index - 1].content_top > row.content_top {
			row_index.sorted = false
		}
		row_index.max_height = max(row_index.max_height, row.visual.box.h)
		row_index.paint_distance = max(row_index.paint_distance, row_paint_distance(&row, pens[off.pieces[0]:off.pieces[1]]))
	}
	stage.row_index = row_index
	return publish_frame(stage, stage, text, inputs, pens, boxes, audit)
}

// Bounds every intermediate paint ordinate by its distance from the row top,
// before f32 rounding. A large operand (even one cancelled later) disables the
// search through the frame-level guard.
@(private = "file")
row_paint_distance :: proc(row: ^Row, pens: []Piece_Measure) -> f64 {
	baseline := abs(f64(row.baseline_offset[0])) + abs(f64(row.baseline_offset[1]))
	height := abs(f64(row.height))
	result := max(baseline + 3, height, abs(f64(row.caret_local.value.y)) + abs(f64(row.caret_local.value.h)) + 1)
	for piece, index in row.pieces {
		measure := pens[index]
		rise := abs(f64(piece.rise))
		distance := baseline + rise + max(abs(f64(measure.ordinates[0])), abs(f64(measure.ordinates[1])))
		if piece.style.strike.present {
			thickness := abs(f64(piece.style.strike.value.thickness))
			distance = max(distance, baseline + rise + 0.35 * abs(measure.ascent) + thickness)
		}
		if piece.style.underline.present {
			distance = max(distance, max(height, baseline + 1) + abs(f64(piece.style.underline.value.thickness)))
		}
		if !(distance <= f64(1 << 32)) {return max(f64)}
		result = max(result, distance)
	}
	return result if result <= f64(1 << 32) else max(f64)
}

@(private = "file")
placed_row_top :: proc(top: Content_Top, translation: f64) -> i32 {
	return sat_i32(floor32(project_top(top, translation)))
}

// On a sorted document both f32 projection and integer placement preserve
// order. The same search takes integer thresholds without loss through f64.
@(private = "file")
frame_top_search :: proc(rows: []Row, translation, threshold: f64, placed, strict: bool, probes: ^int) -> int {
	lo, hi := 0, len(rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		when ODIN_TEST {probes^ += 1}
		top := f64(placed_row_top(rows[mid].content_top, translation)) if placed else f64(project_top(rows[mid].content_top, translation))
		if top < threshold || (strict && top == threshold) {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

@(private)
viewport_row_range :: proc(doc: ^Plan_Data, inputs: Inputs, translation: f64, audit: ^Work_Audit) -> [2]int {
	rows := doc.rows[:]
	bottom := add_i32(inputs.viewport.y, inputs.viewport.h)
	first, end := len(rows), 0
	if doc.row_index.sorted {
		earliest := i64(inputs.viewport.y) - i64(doc.row_index.max_height)
		start := frame_top_search(rows, translation, f64(earliest), true, false, &audit.clip_probes)
		end = frame_top_search(rows, translation, f64(bottom), true, false, &audit.clip_end_probes)
		for i in start ..< len(rows) {
			when ODIN_TEST {audit.clip_scanned += 1}
			if add_i32(placed_row_top(rows[i].content_top, translation), rows[i].visual.box.h) > inputs.viewport.y {
				first = i
				break
			}
		}
	} else {
		for row, i in rows {
			when ODIN_TEST {audit.clip_scanned += 1}
			y := placed_row_top(row.content_top, translation)
			if add_i32(y, row.visual.box.h) > inputs.viewport.y {first = min(first, i)}
			if y < bottom {end = i + 1}
		}
	}
	return {first, max(first, end)}
}

@(private)
frame_paint_candidates :: proc(doc: ^Plan_Data, translation, top, bottom: f64, audit: ^Work_Audit) -> [2]int {
	rows := doc.rows[:]
	if len(rows) == 0 || !doc.row_index.sorted {return {0, len(rows)}}
	magnitude := max(abs(f64(project_top(rows[0].content_top, translation))),
	                 abs(f64(project_top(rows[len(rows) - 1].content_top, translation))))
	limit := magnitude + doc.row_index.paint_distance
	// At most four f32 additions/subtractions (baseline, pen and rise).
	// Allow eight relative ulps plus one point for flooring a marker top.
	// Outside this guard saturation and the old unbounded-extent sentinel
	// must be evaluated by the full walk.
	distance := doc.row_index.paint_distance + limit / (1 << 20) + 1
	if !(magnitude + distance < f64(max(i32))) {return {0, len(rows)}}
	first := frame_top_search(rows, translation, top - distance, false, false, &audit.paint_probes)
	end := frame_top_search(rows, translation, bottom + distance, false, true, &audit.paint_probes)
	return {first, max(first, end)}
}

// lifetime: doc owns the bound slabs until the pending frame is discarded or
// takes ownership at commit. Pens and boxes are borrowed for this call only.
// Stage owns its frame lists.
@(private)
publish_frame :: proc(stage, doc: ^Plan_Data, text: string, inputs: Inputs,
	pens: []Piece_Measure, boxes: []Box_Measure, audit: ^Work_Audit) -> Error {
	translation := frame_translation(inputs)
	margin := PAINT_GUTTER_MARGIN
	for face in doc.faces {
		margin = max(margin, PAINT_GLYPH_REACH * f64(face.size))
	}
	paint_top := f64(inputs.viewport.y) - margin - 1
	paint_bottom := f64(inputs.viewport.y) + f64(inputs.viewport.h) + margin + 1
	paint_first, paint_end := len(doc.rows), 0
	paint_rows := frame_paint_candidates(doc, translation, paint_top, paint_bottom, audit)
	for index in paint_rows[0] ..< paint_rows[1] {
		when ODIN_TEST {audit.published_rows += 1}
		row := &doc.rows[index]
		span := doc.offsets[index].pieces
		extent := paint_extent(row, pens[span[0]:span[1]], project_top(row.content_top, translation))
		if extent.bottom >= paint_top && extent.top <= paint_bottom {
			paint_first = min(paint_first, index)
			paint_end = index + 1
		}
	}

	stage.viewport_rows = viewport_row_range(doc, inputs, translation, audit)
	for index in stage.viewport_rows[0] ..< stage.viewport_rows[1] {
		row := &doc.rows[index]
		when ODIN_TEST {audit.clip_candidates += 1}
		y := placed_row_top(row.content_top, translation)
		clipped := intersect(place_box(row.visual.box, y), inputs.viewport)
		if is_empty(clipped) {continue}
		start := len(stage.vis_runs)
		for run in row.visual.runs {
			when ODIN_TEST {audit.clip_runs += 1}
			visible := intersect(place_box(run.box, y), inputs.viewport)
			if !is_empty(visible) && !push(&stage.vis_runs, Geom_Run{run.bytes, visible, run.composing}) {
				return .Out_Of_Memory
			}
		}
		visual := Visual_Row{row.visual.line, row.visual.wrap_index, row.visual.bytes, clipped, nil}
		when ODIN_TEST {audit.clip_visible += 1}
		if !push(&stage.visible, visual) || !push(&stage.vis_offsets, [2]int{start, len(stage.vis_runs)}) {
			return .Out_Of_Memory
		}
	}
	for &row, index in stage.visible {
		span := stage.vis_offsets[index]
		row.runs = stage.vis_runs[span[0]:span[1]]
	}

	for box in boxes {
		when ODIN_TEST {audit.boxes += 1}
		rect := IRect{box.x, sat_i32(floor32(project_top(box.top, translation))), box.w, box.h}
		if clipped, visible := clipped_media(rect, inputs.viewport); visible {
			if !push(&stage.media, Media{box.id, clipped}) || !push(&stage.raw_media, Media{box.id, rect}) {
				return .Out_Of_Memory
			}
		}
	}
	for item in doc.background_sources {
		top := project_top(item.top, translation)
		rect := item.rect
		rect.y = f32(sat_i32(floor32(top))) if item.placed else top
		if !push(&stage.backgrounds, Background{rect, item.color}) {return .Out_Of_Memory}
	}

	stage.view = {
		text = text,
		translation = translation,
		inputs = inputs,
		faces = doc.faces[:],
		face_ascents = doc.face_ascents[:],
		rows = doc.rows[:],
		paint_reach = Paint_Reach{rows = {paint_first, max(paint_first, paint_end)}, margin = margin,
			viewport = inputs.viewport, row_count = len(doc.rows)},
		heights = doc.heights[:],
		line_offsets = doc.line_offsets[:],
		total_height = doc.total_height,
		visible = stage.visible[:],
		media = stage.media[:],
		raw_media = stage.raw_media[:],
		backgrounds = stage.backgrounds[:],
		details = doc.details[:],
	}
	return .None
}
