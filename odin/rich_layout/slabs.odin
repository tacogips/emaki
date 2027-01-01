#+build darwin
package rich_layout

// Workspace keeps sizes only. The next candidate owns all reserved storage.
@(private)
Whole_Counts :: struct {
	valid: bool,
	text_len: int,
	faces: int,
	face_ascents: int,
	details: int,
	rows: int,
	heights: int,
	line_offsets: int,
	visible: int,
	media: int,
	raw_media: int,
	backgrounds: int,
	fixed_backgrounds: int,
	pieces: int,
	piece_glyphs: int,
	glyphs: int,
	positions: int,
	marked_rects, selection_rects, selection_rows: int,
	runs: int,
	vis_runs: int,
	ime_stops: int,
	ime_glyphs: int,
	offsets: int,
	vis_offsets: int,
	scalar_bytes: int,
	scalar_units: int,
	measure_rows: int,
	measure_boxes: int,
	measure_stops: int,
	measure_bounds: int,
	measure_pen_bounds: int,
	measure_row_glyphs: int,
	measure_row_runs: int,
	measure_order: int,
	edit_starts: int,
	edit_spans: int,
	edit_marks: int,
	edit_tokens: int,
	edit_token_lines: int,
	edit_formats: int,
	edit_blocks: int,
	edit_names: int,
	measure_lines: int,
}

@(private)
whole_counts :: proc(stage: ^Plan_Data) -> Whole_Counts {
	return {
		valid = true,
		text_len = len(stage.text),
		faces = len(stage.faces),
		face_ascents = len(stage.face_ascents),
		details = len(stage.details),
		rows = len(stage.rows),
		heights = len(stage.heights),
		line_offsets = len(stage.line_offsets),
		visible = len(stage.visible),
		media = len(stage.media),
		raw_media = len(stage.raw_media),
		backgrounds = len(stage.backgrounds),
		fixed_backgrounds = len(stage.fixed_backgrounds),
		pieces = len(stage.pieces),
		piece_glyphs = len(stage.piece_glyphs),
		glyphs = len(stage.glyphs),
		positions = len(stage.positions),
		marked_rects = len(stage.marked_rects),
		selection_rects = len(stage.selection_part.rects),
		selection_rows = len(stage.selection_part.rows),
		runs = len(stage.runs),
		vis_runs = len(stage.vis_runs),
		ime_stops = len(stage.ime_stops),
		ime_glyphs = len(stage.ime_glyphs),
		offsets = len(stage.offsets),
		vis_offsets = len(stage.vis_offsets),
		scalar_bytes = len(stage.scalar_bytes),
		scalar_units = len(stage.scalar_units),
		measure_rows = len(stage.measures.rows),
		measure_boxes = len(stage.measures.boxes),
		measure_stops = len(stage.measures.stops),
		measure_bounds = len(stage.measures.bounds),
		measure_pen_bounds = len(stage.measures.pen_bounds),
		measure_row_glyphs = len(stage.measures.row_glyphs),
		measure_row_runs = len(stage.measures.row_runs),
		measure_order = len(stage.measures.order),
		edit_starts = len(stage.measures.edit.starts),
		edit_spans = len(stage.measures.edit.spans),
		edit_marks = len(stage.measures.edit.marks),
		edit_tokens = len(stage.measures.edit.tokens),
		edit_token_lines = len(stage.measures.edit.token_lines),
		edit_formats = len(stage.measures.edit.formats),
		edit_blocks = len(stage.measures.edit.blocks),
		edit_names = len(stage.measures.edit.names),
		measure_lines = len(stage.measures.lines),
	}
}

@(private)
reserve_whole :: proc(stage: ^Plan_Data, counts: Whole_Counts, text_len: int, capture: bool) -> bool {
	when ODIN_TEST {
		if whole_reserve_disabled {return true}
	}
	previous := counts.text_len
	if !counts.valid || text_len < previous - previous / 2 || text_len - previous > previous {
		return true
	}
	scalar_limit := min(text_len, max(int) - 1) + 1
	return reserve_slab(&stage.faces, counts.faces) &&
	       reserve_slab(&stage.face_ascents, counts.face_ascents) &&
	       reserve_slab(&stage.details, counts.details) &&
	       reserve_slab(&stage.rows, counts.rows) &&
	       reserve_slab(&stage.heights, counts.heights) &&
	       reserve_slab(&stage.line_offsets, counts.line_offsets) &&
	       reserve_slab(&stage.visible, counts.visible) &&
	       reserve_slab(&stage.media, counts.media) &&
	       reserve_slab(&stage.raw_media, counts.raw_media) &&
	       reserve_slab(&stage.backgrounds, counts.backgrounds) &&
	       reserve_slab(&stage.fixed_backgrounds, counts.fixed_backgrounds) &&
	       reserve_slab(&stage.pieces, counts.pieces) &&
	       reserve_slab(&stage.piece_glyphs, counts.piece_glyphs) &&
	       reserve_slab(&stage.glyphs, counts.glyphs) &&
	       reserve_slab(&stage.positions, counts.positions) &&
	       reserve_slab(&stage.marked_rects, counts.marked_rects) &&
	       reserve_slab(&stage.selection_part.rects, counts.selection_rects) &&
	       reserve_slab(&stage.selection_part.rows, counts.selection_rows) &&
	       reserve_slab(&stage.runs, counts.runs) &&
	       reserve_slab(&stage.vis_runs, counts.vis_runs) &&
	       reserve_slab(&stage.ime_stops, counts.ime_stops) &&
	       reserve_slab(&stage.ime_glyphs, counts.ime_glyphs) &&
	       reserve_slab(&stage.offsets, counts.offsets) &&
	       reserve_slab(&stage.vis_offsets, counts.vis_offsets) &&
	       reserve_slab(&stage.scalar_bytes, counts.scalar_bytes, scalar_limit) &&
	       reserve_slab(&stage.scalar_units, counts.scalar_units, scalar_limit) &&
	       (!capture || reserve_measures(&stage.measures, counts))
}

// An uncaptured plan leaves all measurement storage empty.
@(private)
reserve_measures :: proc(measures: ^Measures, counts: Whole_Counts) -> bool {
	return reserve_slab(&measures.rows, counts.measure_rows) &&
	       reserve_slab(&measures.boxes, counts.measure_boxes) &&
	       reserve_slab(&measures.stops, counts.measure_stops) &&
	       reserve_slab(&measures.bounds, counts.measure_bounds) &&
	       reserve_slab(&measures.pen_bounds, counts.measure_pen_bounds) &&
	       reserve_slab(&measures.row_glyphs, counts.measure_row_glyphs) &&
	       reserve_slab(&measures.row_runs, counts.measure_row_runs) &&
	       reserve_slab(&measures.order, counts.measure_order) &&
	       reserve_slab(&measures.lines, counts.measure_lines) &&
	       reserve_slab(&measures.edit.names, counts.edit_names, counts.edit_names) &&
	       reserve_slab(&measures.edit.blocks, counts.edit_blocks) &&
	       reserve_slab(&measures.edit.formats, counts.edit_formats) &&
	       reserve_slab(&measures.edit.token_lines, counts.edit_token_lines) &&
	       reserve_slab(&measures.edit.tokens, counts.edit_tokens) &&
	       reserve_slab(&measures.edit.marks, counts.edit_marks) &&
	       reserve_slab(&measures.edit.spans, counts.edit_spans) &&
	       reserve_slab(&measures.edit.starts, counts.edit_starts)
}

// Each slab starts at length zero. Appends initialize its live elements before
// any read, so reservation can skip zeroing the unused capacity.
@(private)
reserve_slab :: proc(slab: ^[dynamic]$T, count: int, limit := max(int)) -> bool {
	slack := count / 8 + 16
	capacity := count + min(slack, max(int) - count)
	return non_zero_reserve(slab, min(capacity, limit)) == nil
}

when ODIN_TEST {
	@(private, thread_local)
	whole_reserve_disabled: bool
}
