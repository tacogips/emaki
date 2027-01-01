#+build darwin
package rich_layout

import "core:strings"
import "core:unicode/utf8"
import c "../rich_commands"

// Stage an edit against the invalidated publication. Whole_Build leaves
// pending empty and asks the caller to use the normal command build. As with
// refresh, the caller pins the owner exclusively through commit or discard.
// lifetime: the caller owns owner, w, and commands. Pending owns its new slabs.
stage_edited_commands :: proc(pending: ^Pending_Build, owner: ^Plan, stamp: u64, w: ^Workspace, commands: ^c.Rich_Commands, options: Options) -> Error {
	cache: ^Text_Store
	if w != nil && w.ready && w.cache.ready {cache = &w.cache}
	return stage_edited(pending, owner, stamp, w, commands, options, cache)
}

@(private)
stage_edited :: proc(pending: ^Pending_Build, owner: ^Plan, stamp: u64, w: ^Workspace,
	commands: ^c.Rich_Commands, options: Options, cache: ^Text_Store) -> Error {
	if pending == nil || pending.source != nil || pending.data.ready || owner == nil ||
	   w == nil || !w.ready || commands == nil {return .Invalid_Data}
	if owner.revision == max(u64) {return .Overflow}
	if !owner.live || !owner.data.ready || owner.revision != stamp || !owner.invalidated ||
	   owner.allocator.procedure != w.allocator.procedure || owner.allocator.data != w.allocator.data {
		return .Invalid_Data
	}
	return stage_edited_content(pending, owner, stamp, w, content(commands), options, cache)
}

// lifetime: the caller holds the validated stage owners and the source of data.
@(private)
stage_edited_content :: proc(pending: ^Pending_Build, owner: ^Plan, stamp: u64, w: ^Workspace,
	data: Content, options: Options, cache: ^Text_Store) -> Error {
	src := &owner.data
	win, reuse := edit_window(src, data, options)
	if !reuse {return .Whole_Build}
	// The text comparison matched both retained ends against validated text
	// and cut them at line boundaries. Input-only edits matched every byte.
	changed := ""
	if win.head <= uint(len(src.text)) {changed = data.text[win.head:win.new_tail]}
	when ODIN_TEST {
		w.audit_passes += 1
		w.audit.validated += len(changed)
		if data.marked.present {w.audit.utf16 += len(data.text)}
	}
	if err := validate_utf8(changed); err != .None {return err}
	if err := validate_inputs(data, options); err != .None {return err}
	stage: Plan_Data
	plan_data_init(&stage, w.allocator)
	err := build_edited_stage(&stage, w, src, win, data, options, cache)
	native_fonts_destroy(&w.fonts)
	native_segment_release(&w.seg)
	if err != .None {
		plan_data_destroy(&stage, w.allocator)
		return err
	}
	pending^ = Pending_Build{
		data = stage, allocator = w.allocator, source = owner, stamp = stamp,
		revoked = true, owns_text = true,
	}
	return .None
}

@(private)
build_edited_stage :: proc(stage: ^Plan_Data, w: ^Workspace, src: ^Plan_Data, win: Edit_Window,
	data: Content, options: Options, cache: ^Text_Store) -> Error {
	when ODIN_TEST {
		if count_slab_growths {growing_stage = uintptr(stage)}
	}
	defer {
		when ODIN_TEST {growing_stage = 0}
	}
	if !reserve_whole(stage, whole_counts(src), len(data.text), true) ||
	   !capture_edit_inputs(&stage.measures.edit, data, options) {return .Out_Of_Memory}
	text, clone_err := strings.clone(data.text, w.allocator)
	if clone_err != nil {return .Out_Of_Memory}
	stage.text = text
	when ODIN_TEST {
		w.audit_bytes += len(text)
		w.audit_tables += 2
	}
	previous := &src.measures
	starts := previous.edit.starts[:]
	first_byte := previous.lines[win.first].start
	tail_byte := uint(len(src.text))
	if win.old_end < len(previous.lines) {tail_byte = previous.lines[win.old_end].start}
	new_tail := rebase_uint(tail_byte, win.bytes)
	if err := edit_scalar_tables(stage, w, src, first_byte, new_tail,
		starts[win.first].scalars, starts[win.old_end].scalars, win); err != .None {return err}

	builder, begin_err := begin_layout(stage, w, data, options, text,
		stage.scalar_bytes[:], stage.scalar_units[:], cache, nil, true)
	if begin_err != .None {return begin_err}
	if err := copy_edit_lines(stage, src, 0, win.first, {}, &builder.line_top, false); err != .None {return err}
	// The edit window has no previews. The retained box measurements place them below.
	builder.preview_next = len(options.previews)
	builder.line = uint(win.first)
	builder.line_units_hi = starts[win.first].scalars
	line_from := first_byte
	for _ in win.first ..< win.new_end {
		line_to, _ := next_line(text, line_from)
		if err := build_plan_line(&builder, line_from, line_to); err != .None {return err}
		line_from = line_to + 1
	}
	window_end := line_start(stage, builder.line_units_hi)
	suffix_top := builder.line_top
	if err := copy_edit_lines(stage, src, win.old_end, len(previous.lines), win, &builder.line_top, true); err != .None {
		return err
	}
	if !push(&stage.measures.edit.starts, line_start(stage, len(stage.scalar_bytes)-1)) {return .Out_Of_Memory}
	if err := merge_edit_faces(stage, src, &w.fonts, starts[win.first], window_end, w.allocator); err != .None {
		return err
	}

	if !order_plan_faces(stage, w.allocator) {return .Out_Of_Memory}

	// Rebuild the selection around the fresh rows emitted by the builder.
	fresh := stage.selection_part
	selection_part_init(&stage.selection_part, w.allocator)
	stage.selection_part.caret = fresh.caret
	stage.selection_part.caret_distance = fresh.caret_distance
	defer selection_part_destroy(&fresh)
	inputs := layout_inputs(data, options)
	if err := shift_edited_suffix(stage, w, window_end.rows, suffix_top); err != .None {return err}
	if err := place_edited_selection(stage, w, selection_placement(data, options), options, win, &fresh); err != .None {return err}
	stage.measures.complete = true
	return publish_slices(stage, text, inputs, stage.measures.pen_bounds[:], stage.measures.boxes[:], &w.audit)
}

@(private)
edit_scalar_tables :: proc(stage: ^Plan_Data, w: ^Workspace, src: ^Plan_Data, start, tail: uint,
	prefix, suffix: int, win: Edit_Window) -> Error {
	if !copy_edit_slab(&stage.scalar_bytes, src.scalar_bytes[:prefix]) ||
	   !copy_edit_slab(&stage.scalar_units, src.scalar_units[:prefix]) {return .Out_Of_Memory}
	units := src.scalar_units[prefix]
	for at := start; at < tail; {
		when ODIN_TEST {w.audit_decodes += 1}
		ch, size := utf8.decode_rune_in_string(stage.text[at:tail])
		if !push(&stage.scalar_bytes, at) || !push(&stage.scalar_units, units) {return .Out_Of_Memory}
		units += 2 if ch >= 0x10000 else 1
		at += uint(size)
	}
	end := len(stage.scalar_bytes)
	if !copy_edit_slab(&stage.scalar_bytes, src.scalar_bytes[suffix:]) ||
	   !copy_edit_slab(&stage.scalar_units, src.scalar_units[suffix:]) {return .Out_Of_Memory}
	for i in end ..< len(stage.scalar_bytes) {
		stage.scalar_bytes[i] = rebase_uint(stage.scalar_bytes[i], win.bytes)
		stage.scalar_units[i] = rebase_uint(stage.scalar_units[i], win.units)
	}
	return .None
}

@(private)
rebase_uint :: proc(value: uint, delta: int) -> uint {
	if delta < 0 {return value - uint(-delta)}
	return value + uint(delta)
}

@(private)
rebase_bytes :: proc(range: R, delta: int) -> R {
	return {rebase_uint(range.from, delta), rebase_uint(range.to, delta)}
}

@(private)
rebase_pair :: proc(pair: [2]int, delta: int) -> [2]int {
	return {pair[0] + delta, pair[1] + delta}
}

@(private)
copy_edit_slab :: proc(dst: ^[dynamic]$T, src: []T) -> bool {
	if len(src) > max(int) - len(dst) {return false}
	needed := len(dst) + len(src)
	return (needed <= cap(dst^) || reserve_slab(dst, needed)) && append_all(dst, src)
}

// Each retained chunk takes the cross-line slabs at recorded boundaries.
// Media rectangles are viewport projections of the retained box measurements;
// placement rebuilds those rectangles after the boxes have moved.
@(private)
copy_edit_lines :: proc(stage: ^Plan_Data, src: ^Plan_Data, first, end: int, win: Edit_Window, top: ^Content_Top, shifted: bool) -> Error {
	if first == end {return .None}
	m, old := &stage.measures, &src.measures
	a, b := old.edit.starts[first], old.edit.starts[end]
	scalar_delta := (count_less(stage.scalar_bytes[:], rebase_uint(old.lines[first].start, win.bytes)) - a.scalars) if shifted else 0
	out := line_start(stage, a.scalars + scalar_delta)
	row_delta, piece_delta, glyph_delta := out.rows-a.rows, out.pieces-a.pieces, out.glyphs-a.glyphs
	pos_delta, run_delta := out.positions-a.positions, out.runs-a.runs
	rects, backgrounds := edit_geometry_ranges(src, a.rows, b.rows)
	rect_delta := len(stage.marked_rects) - rects[0]
	bg_delta := len(stage.fixed_backgrounds) - backgrounds[0]
	ime_s_delta, ime_g_delta := out.ime_stops-a.ime_stops, out.ime_glyphs-a.ime_glyphs
	stop_delta, bound_delta := out.stops-a.stops, out.bounds-a.bounds
	row_g_delta, row_r_delta := out.row_glyphs-a.row_glyphs, out.row_runs-a.row_runs
	box_delta := out.boxes - a.boxes
	if !copy_edit_slab(&stage.rows, src.rows[a.rows:b.rows]) ||
	   !copy_edit_slab(&stage.offsets, src.offsets[a.rows:b.rows]) ||
	   !copy_edit_slab(&stage.pieces, src.pieces[a.pieces:b.pieces]) ||
	   !copy_edit_slab(&stage.piece_glyphs, src.piece_glyphs[a.pieces:b.pieces]) ||
	   !copy_edit_slab(&stage.glyphs, src.glyphs[a.glyphs:b.glyphs]) ||
	   !copy_edit_slab(&stage.positions, src.positions[a.positions:b.positions]) ||
	   !copy_edit_slab(&stage.runs, src.runs[a.runs:b.runs]) ||
	   !copy_edit_slab(&stage.ime_stops, src.ime_stops[a.ime_stops:b.ime_stops]) ||
	   !copy_edit_slab(&stage.ime_glyphs, src.ime_glyphs[a.ime_glyphs:b.ime_glyphs]) ||
	   !copy_edit_slab(&stage.marked_rects, src.marked_rects[rects[0]:rects[1]]) ||
	   !copy_edit_slab(&stage.fixed_backgrounds, src.fixed_backgrounds[backgrounds[0]:backgrounds[1]]) ||
	   !copy_edit_slab(&stage.heights, src.heights[first:end]) ||
	   !copy_edit_slab(&m.lines, old.lines[first:end]) ||
	   !copy_edit_slab(&m.rows, old.rows[a.rows:b.rows]) ||
	   !copy_edit_slab(&m.boxes, old.boxes[a.boxes:b.boxes]) ||
	   !copy_edit_slab(&m.stops, old.stops[a.stops:b.stops]) ||
	   !copy_edit_slab(&m.bounds, old.bounds[a.bounds:b.bounds]) ||
	   !copy_edit_slab(&m.pen_bounds, old.pen_bounds[a.pieces:b.pieces]) ||
	   !copy_edit_slab(&m.row_glyphs, old.row_glyphs[a.row_glyphs:b.row_glyphs]) ||
	   !copy_edit_slab(&m.row_runs, old.row_runs[a.row_runs:b.row_runs]) ||
	   !copy_edit_slab(&m.order, old.order[a.row_runs:b.row_runs]) ||
	   !copy_edit_slab(&m.edit.starts, old.edit.starts[first:end]) {
		return .Out_Of_Memory
	}
	if shifted {
		// Row and piece slices are rebound by publish_slices. Their display and
		// wrap indexes are relative for text. A block displays its source bytes.
		for &row in stage.rows[out.rows:] {
			row.visual.line = rebase_uint(row.visual.line, win.lines)
			row.visual.bytes = rebase_bytes(row.visual.bytes, win.bytes)
			row.segment = rebase_bytes(row.segment, win.bytes)
			if row.block.present {row.display = row.segment}
		}
		for &off in stage.offsets[out.rows:] {
			off.pieces = rebase_pair(off.pieces, piece_delta)
			off.positions = rebase_pair(off.positions, pos_delta)
			off.marked = rebase_pair(off.marked, rect_delta)
			off.fixed = rebase_pair(off.fixed, bg_delta)
			off.runs = rebase_pair(off.runs, run_delta)
			off.ime_stops = rebase_pair(off.ime_stops, ime_s_delta)
			off.ime_glyphs = rebase_pair(off.ime_glyphs, ime_g_delta)
		}
		for &span in stage.piece_glyphs[out.pieces:] {span = rebase_pair(span, glyph_delta)}
		for &glyph in stage.glyphs[out.glyphs:] {glyph.bytes = rebase_bytes(glyph.bytes, win.bytes)}
		for &position in stage.positions[out.positions:] {
			position.offset = rebase_uint(position.offset, win.bytes)
			position.units = rebase_uint(position.units, win.units)
		}
		for &run in stage.runs[out.runs:] {run.bytes = rebase_bytes(run.bytes, win.bytes)}
		for &stop in stage.ime_stops[out.ime_stops:] {stop.offset = rebase_uint(stop.offset, win.bytes)}
		for &glyph in stage.ime_glyphs[out.ime_glyphs:] {glyph.bytes = rebase_bytes(glyph.bytes, win.bytes)}
		// Measure stops/bounds and native RTL glyph/run coordinates are local to
		// their segment/row. Only the measurement's slab ranges need translation.
		for &rm in m.rows[out.rows:] {
			rm.stops = rebase_pair(rm.stops, stop_delta)
			rm.bounds = rebase_pair(rm.bounds, bound_delta)
			if rm.has_rtl {
				rm.glyphs = rebase_pair(rm.glyphs, row_g_delta)
				rm.runs = rebase_pair(rm.runs, row_r_delta)
			}
		}
		for &box in m.boxes[out.boxes:] {box.line = rebase_uint(box.line, win.lines)}
		line_at := len(m.lines) - (end-first)
		for &line in m.lines[line_at:] {
			line.id = u64(rebase_uint(uint(line.id), win.lines))
			line.start = rebase_uint(line.start, win.bytes)
		}
		for &cut in m.edit.starts[line_at:] {
			cut.rows += row_delta
			cut.pieces += piece_delta
			cut.glyphs += glyph_delta
			cut.positions += pos_delta
			cut.runs += run_delta
			cut.ime_stops += ime_s_delta
			cut.ime_glyphs += ime_g_delta
			cut.stops += stop_delta
			cut.bounds += bound_delta
			cut.row_glyphs += row_g_delta
			cut.row_runs += row_r_delta
			cut.boxes += box_delta
			cut.scalars += scalar_delta
		}
	}
	box_index := out.boxes
	for height, index in src.heights[first:end] {
		line := rebase_uint(uint(first + index), win.lines) if shifted else uint(first + index)
		for box_index < len(m.boxes) && m.boxes[box_index].line == line {
			box := &m.boxes[box_index]
			placed, err := offset_top(top^, f64(box.stack_h))
			if err != .None {return err}
			box.top = placed
			box_index += 1
		}
		if !push(&stage.line_offsets, stage.total_height) {return .Out_Of_Memory}
		stage.total_height += height
		next, err := offset_top(top^, f64(height))
		if err != .None {return err}
		top^ = next
	}
	return .None
}

// Retain the previous face indexes and append new font and request pairs.
@(private)
merge_edit_faces :: proc(stage, src: ^Plan_Data, fonts: ^Native_Fonts, first, end: Line_Start, a: A) -> Error {
	if !copy_edit_slab(&stage.details, src.details[:]) || !copy_edit_slab(&stage.face_ascents, src.face_ascents[:]) {
		return .Out_Of_Memory
	}
	for face in src.faces {
		if !append_edit_face(&stage.faces, face, a) {return .Out_Of_Memory}
	}
	window_faces: [dynamic]Face
	details: [dynamic]Face_Detail
	ascents: [dynamic]f64
	window_faces.allocator, details.allocator, ascents.allocator = a, a, a
	defer {
		for face in window_faces {if face.postscript_name != "" {delete(face.postscript_name, a)}}
		delete(window_faces)
		delete(details)
		delete(ascents)
	}
	if err := native_faces(fonts, &window_faces, &details, &ascents, a); err != .None {return err}
	mapping, alloc_err := make([]uint, len(window_faces), a)
	if alloc_err != nil {return .Out_Of_Memory}
	defer delete(mapping, a)
	for face, i in window_faces {
		id := len(stage.faces)
		for known, j in stage.faces {
			if known == face && stage.details[j] == details[i] {
				if stage.face_ascents[j] != ascents[i] {return .Whole_Build}
				id = j
				break
			}
		}
		if id == len(stage.faces) &&
		   (!append_edit_face(&stage.faces, face, a) || !push(&stage.details, details[i]) ||
			!push(&stage.face_ascents, ascents[i])) {return .Out_Of_Memory}
		mapping[i] = uint(id)
	}
	for &glyph in stage.glyphs[first.glyphs:end.glyphs] {glyph.face = mapping[glyph.face]}
	for &glyph in stage.measures.row_glyphs[first.row_glyphs:end.row_glyphs] {glyph.face = u32(mapping[glyph.face])}
	// The face table also determines the published paint margin. If the old
	// table could inflate it (the largest face was removed), build it anew.
	largest_used, largest: f64 = PAINT_GUTTER_MARGIN, PAINT_GUTTER_MARGIN
	for face in stage.faces {largest = max(largest, PAINT_GLYPH_REACH * f64(face.size))}
	if largest > PAINT_GUTTER_MARGIN {
		for glyph in stage.glyphs {
			largest_used = max(largest_used, PAINT_GLYPH_REACH * f64(stage.faces[glyph.face].size))
			if largest_used == largest {break}
		}
		if largest_used != largest {return .Whole_Build}
	}
	return .None
}

@(private)
append_edit_face :: proc(out: ^[dynamic]Face, face: Face, a: A) -> bool {
	name, err := strings.clone(face.postscript_name, a)
	if err != nil {return false}
	if !push(out, Face{name, face.size}) {
		if name != "" {delete(name, a)}
		return false
	}
	return true
}

// Each copied range starts at a row boundary, and its end is either the next
// row's start or the end of the published geometry slabs.
// lifetime: the retained plan owns src until the edit finishes.
@(private)
edit_geometry_ranges :: proc(src: ^Plan_Data, first, end: int) -> ([2]int, [2]int) {
	start := src.offsets[first]
	rect_end, bg_end := len(src.marked_rects), len(src.fixed_backgrounds)
	if end < len(src.offsets) {
		rect_end, bg_end = src.offsets[end].marked[0], src.offsets[end].fixed[0]
	}
	return {start.marked[0], rect_end}, {start.fixed[0], bg_end}
}
