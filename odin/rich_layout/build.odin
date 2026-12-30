#+build darwin
package rich_layout

// The planner: stages a complete Plan_Data from borrowed content, then commits
// it by swap. Heights are published per line, rows per visual row, and the
// slabs are sliced only after the last one stopped growing.

import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import dec "../decor"
import c "../rich_commands"
import r "../rich"
import tc "../text_cache"
import t "../typography"

DEFAULT_SELECTION :: Color{0.25, 0.45, 0.95, 0.35}

// content borrows the rich command state. The marked UTF-16 range is converted
// against the current text, so stale raw marks floor and clamp harmlessly;
// reversed endpoints are preserved.
content :: proc(commands: ^c.Rich_Commands) -> Content {
	if commands == nil {
		return {}
	}
	body := c.text(commands)
	out := Content {
		text      = body,
		selection = c.selection(commands),
		revision  = c.revision(commands),
		spans     = c.spans(commands),
		blocks    = c.blocks(commands),
		elements  = c.elements(commands),
	}
	marked := c.marked_text_range(commands)
	if marked.present {
		out.marked = Opt_Range{true, c.utf16_range_to_bytes(body, marked.value)}
	}
	return out
}

// build_commands is the editor path: the same planner as build, with the
// workspace's shaping and wrap cache enabled.
build_commands :: proc(p: ^Plan, w: ^Workspace, commands: ^c.Rich_Commands, options: Options) -> Error {
	if commands == nil {
		return .Invalid_Data
	}
	if w == nil {
		return .Invalid_Data
	}
	cache: ^Text_Store
	if w.ready && w.cache.ready {
		cache = &w.cache
	}
	return build_with(p, w, content(commands), options, cache, capture = true)
}

// build_commands_correction reuses the frozen text of the immediately preceding
// candidate. The caller must keep the command owner locked across both passes.
// lifetime: p owns the frozen text and tables until the checked publication.
build_commands_correction :: proc(p: ^Plan, w: ^Workspace, commands: ^c.Rich_Commands, options: Options) -> Error {
	if commands == nil || w == nil {return .Invalid_Data}
	cache: ^Text_Store
	if w.ready && w.cache.ready {cache = &w.cache}
	return build_with(p, w, content(commands), options, cache, nil, true, true)
}

// The linear inputs of one staged build: validation reads the whole body and a
// marked range was converted from UTF-16 by content.
@(private)
audit_inputs :: proc(w: ^Workspace, data: Content) {
	w.audit.validated += len(data.text)
	if data.marked.present {w.audit.utf16 += len(data.text)}
}

@(private)
validate :: proc(data: Content, options: Options) -> Error {
	if !t.valid_utf8(data.text) {
		return .Invalid_Utf8
	}
	if err := preflight(data, options); err != .None {
		return err
	}
	font := options.font
	if !finite32(font.size) || !(font.size > 0) || !finite32(font.tracking) || !finite32(font.weight) {
		return .Invalid_Data
	}
	height := t.resolved_line_height(font)
	if !finite32(height) || !(height > 0) {
		return .Invalid_Data
	}
	inputs := options.inputs
	if inputs.viewport.w < 0 || inputs.viewport.h < 0 || !finite32(inputs.scroll_y) {
		return .Invalid_Data
	}
	if inputs.wrap && inputs.wrap_width < 0 {
		return .Invalid_Data
	}
	for span in data.spans {
		if span.font_size.present && !finite32(span.font_size.value) {
			return .Invalid_Data
		}
	}
	if !shifts_valid(data.text, data.shifts) || !pads_valid(data.text, data.pads, data.lead) {
		return .Invalid_Data
	}
	for index in 1 ..< len(data.blocks) {
		if data.blocks[index].line <= data.blocks[index - 1].line {
			return .Invalid_Data
		}
	}
	if len(options.previews) > 0 && len(data.elements) != 0 {return .Invalid_Data}
	for preview,i in options.previews {
		if preview.at >= uint(len(data.text)) || (data.text[preview.at] & 0xc0) == 0x80 ||
		   data.text[preview.at] == '\n' || !finite32(preview.height) ||
		   preview.height <= 0 || preview.height > 16384 ||
		   (i > 0 && options.previews[i-1].at >= preview.at) {return .Invalid_Data}
	}
	for element in data.elements {
		if !finite32(element.metrics.height) || !finite32(element.metrics.width) {
			return .Invalid_Data
		}
	}
	return .None
}

// build stages a complete plan and commits it by swap. On any error the
// previous plan, every borrow of it and the caller's inputs are unchanged.
// The public path is always uncached, even on a warm workspace, so tests can
// compare it against build_commands.
build :: proc(p: ^Plan, w: ^Workspace, data: Content, options: Options) -> Error {
	return build_with(p, w, data, options, nil)
}

@(private)
build_with :: proc(p: ^Plan, w: ^Workspace, data: Content, options: Options, cache: ^Text_Store, resolved: Maybe(string) = nil, correction := false, capture := false) -> Error {
	if p == nil || w == nil || !w.ready {
		return .Invalid_Data
	}
	when ODIN_TEST {w.audit_passes += 1}
	// Checked before staging so an exhausted owner changes nothing.
	if p.revision == max(u64) {
		return .Overflow
	}
	if correction {
  pending: Pending_Build
  err := stage_borrowed(&pending, p, p.revision, false, w, data, options, cache, resolved, capture)
  if err != .None {return err}
  err = pending_commit(&pending, p)
  pending_discard(&pending)
  return err
 }

	when ODIN_TEST {audit_inputs(w, data)}
	if err := validate(data, options); err != .None {
		return err
	}
	a := w.allocator
	stage: Plan_Data
	plan_data_init(&stage, a)
	err := build_stage(&stage, w, data, options, cache, resolved, capture = capture)
	native_fonts_destroy(&w.fonts)
	native_segment_release(&w.seg)
	if err != .None {
		plan_data_destroy(&stage, a)
		return err
	}
	// The candidate owns the staged slabs until publication.
	candidate := Plan{data = stage, allocator = a, live = true}
	stage = {}
	commit_err := publish_candidate(p, &candidate)
	plan_destroy(&candidate)
	return commit_err
}

// The caller must keep owner pinned and exclusive until discard or commit.
// lifetime: owner owns the text and indexes borrowed by pending.
stage_retained_commands :: proc(pending: ^Pending_Build, owner: ^Plan, stamp: u64, w: ^Workspace, commands: ^c.Rich_Commands, options: Options) -> Error {
 if commands == nil || w == nil {return .Invalid_Data}
 cache: ^Text_Store
 if w.ready && w.cache.ready {cache = &w.cache}
 when ODIN_TEST {w.audit_passes += 1}
 return stage_borrowed(pending, owner, stamp, true, w, content(commands), options, cache, capture = true)
}

@(private)
stage_borrowed :: proc(pending: ^Pending_Build, owner: ^Plan, stamp: u64, revoked: bool, w: ^Workspace, data: Content, options: Options, cache: ^Text_Store, resolved: Maybe(string) = nil, capture := false) -> Error {
 if pending == nil || pending.source != nil || pending.data.ready || owner == nil || w == nil || !w.ready {return .Invalid_Data}
 if owner.revision == max(u64) {return .Overflow}
 if !owner.live || !owner.data.ready || owner.revision != stamp || owner.invalidated != revoked ||
    owner.allocator.procedure != w.allocator.procedure || owner.allocator.data != w.allocator.data ||
    owner.data.text != data.text || owner.data.view.inputs.doc_version != data.revision ||
    !prefix_tables_valid(&owner.data) {return .Invalid_Data}
 when ODIN_TEST {
  w.audit.compared += len(data.text)
  audit_inputs(w, data)
 }
 if err := validate(data, options); err != .None {return err}
 stage: Plan_Data
 plan_data_init(&stage, w.allocator)
 // lifetime: owner remains pinned and exclusive until this build is discarded or committed.
 err := build_stage(&stage, w, data, options, cache, resolved, &owner.data, capture)
 native_fonts_destroy(&w.fonts)
 native_segment_release(&w.seg)
 if err != .None {plan_data_destroy(&stage, w.allocator); return err}
 pending^ = Pending_Build{data = stage, allocator = w.allocator, source = owner, stamp = stamp, revoked = revoked}
 stage = {} // moved: pending is the only owner
 return .None
}

// The retained prefix tables that UTF-16 queries read: both present, of equal
// length, starting at zero and ending at the end of the body.
@(private)
prefix_tables_valid :: proc(data: ^Plan_Data) -> bool {
	n := len(data.scalar_bytes)
	return n > 0 && n == len(data.scalar_units) && data.scalar_bytes[0] == 0 && data.scalar_units[0] == 0 &&
		data.scalar_bytes[n - 1] == uint(len(data.text))
}

@(private)
Builder :: struct {
	stage:           ^Plan_Data,
	w:               ^Workspace,
	cache:           ^Text_Store, // nil: uncached
	a:               A,
	text:            string,
	scalar_bytes:    []uint,
	scalar_units:    []uint,
	data:            Content,
	options:         Options,
	viewport:        IRect,
	size:            f32,
	line_height:     f32,
	width:           f32,
	wrap:            bool,
	stroke:          f32,
	selection:       R,
	collapsed:       bool,
	head:            uint,
	base_style:      Style,
	selection_color: Color,
	line:            uint,
	line_from:       uint,
	line_to:         uint,
	line_units_lo, line_units_hi, line_units_hint: int,
	preview_next:    int,
	y:               f32,
	align:           r.Block_Align,
	line_style:      dec.Line_Format_Style,
	owner:           Owner,
	row_index:       u32,
	block_next:      int,
	format_next:     int,
	formats_sorted:  bool,
	anchor_next:     int,
	window_cursor:   int,
	// Command builds keep the measurements a later refresh needs.
	capture:         bool,
}

@(private)
build_stage :: proc(stage: ^Plan_Data, w: ^Workspace, data: Content, options: Options, cache: ^Text_Store, resolved: Maybe(string) = nil, source: ^Plan_Data = nil, capture := false) -> Error {
	a := w.allocator
	when ODIN_TEST {
		if count_slab_growths {
			// lifetime: the caller owns the stage for the duration of this build.
			growing_stage = uintptr(stage)
		}
	}
	defer {
		when ODIN_TEST {growing_stage = 0}
	}
	if source == nil {
		if !reserve_whole(stage, w.whole_counts, len(data.text), capture) {
			return .Out_Of_Memory
		}
		cloned, clone_err := strings.clone(data.text, a)
		if clone_err != nil {
			return .Out_Of_Memory
		}
		stage.text = cloned
		when ODIN_TEST {w.audit_bytes += len(data.text)}

		// Frozen UTF-16 prefix table of the whole text.
		when ODIN_TEST {w.audit_tables += 2}
		units: uint
		index := 0
		for index < len(stage.text) {
			when ODIN_TEST {w.audit_decodes += 1}
			ch, size := utf8.decode_rune_in_string(stage.text[index:])
			if !push(&stage.scalar_bytes, uint(index)) || !push(&stage.scalar_units, units) {
				return .Out_Of_Memory
			}
			units += 2 if ch >= 0x10000 else 1
			index += size
		}
		if !push(&stage.scalar_bytes, uint(len(stage.text))) || !push(&stage.scalar_units, units) {
			return .Out_Of_Memory
		}

	}
	text := stage.text
	bytes, units := stage.scalar_bytes[:], stage.scalar_units[:]
	if source != nil {
		text, bytes, units = source.text, source.scalar_bytes[:], source.scalar_units[:]
	}

	if err := native_fonts_init(&w.fonts, options.font, a, resolved); err != .None {
		return err
	}
	// One epoch per cached build, after every fallible preflight step. An
	// exhausted clock falls back to the uncached path.
	active := cache
	if active != nil {
		if tc.begin_frame(active) != .Ok {
			tc.note_bypass(active)
			active = nil
		}
	}

	// Reset scratch: every build starts logically empty.
	clear(&w.anchors)
	clear(&w.anchor_elems)
	sweep_reset(&w.spans_sweep)
	sweep_reset(&w.marks_sweep)
	ordered, ordered_err := make([dynamic]Candidate, 0, len(data.elements), a)
	if ordered_err != nil {
		return .Out_Of_Memory
	}
	defer delete(ordered)
	for element, ordinal in data.elements {
		append(&ordered, Candidate{element.pos, uint(ordinal), element.id})
	}
	slice.sort_by(ordered[:], candidate_less)
	for item in ordered {
		if !push(&w.anchors, Anchor{item.id, item.pos}) || !push(&w.anchor_elems, item.ordinal) {
			return .Out_Of_Memory
		}
	}
	for span, ordinal in data.spans {
		if !sweep_add(&w.spans_sweep, uint(ordinal), span.from, span.to) {
			return .Out_Of_Memory
		}
	}
	for mark, ordinal in options.marks {
		if !sweep_add(&w.marks_sweep, uint(ordinal), mark.from, mark.to) {
			return .Out_Of_Memory
		}
	}
	if !sweep_seal(&w.spans_sweep) || !sweep_seal(&w.marks_sweep) {
		return .Out_Of_Memory
	}

	inputs := options.inputs
	inputs.doc_version = data.revision
	inputs.marked = data.marked
	inputs.selection = data.selection

	builder := Builder {
		stage           = stage,
		w               = w,
		cache           = active,
		a               = a,
		text            = text,
		scalar_bytes    = bytes,
		scalar_units    = units,
		data            = data,
		options         = options,
		viewport        = inputs.viewport,
		size            = options.font.size,
		line_height     = t.resolved_line_height(options.font),
		wrap            = inputs.wrap,
		head            = data.selection.head,
		selection       = R{min(data.selection.anchor, data.selection.head), max(data.selection.anchor, data.selection.head)},
		base_style      = Style{weight = options.font.weight, italic = options.font.italic, color = options.foreground},
		selection_color = DEFAULT_SELECTION,
		y               = f32(inputs.viewport.y) - inputs.scroll_y,
		formats_sorted  = formats_sorted(options.formats),
		capture         = capture,
	}
	builder.collapsed = data.selection.anchor == data.selection.head
	builder.width = f32(max(inputs.viewport.w, 0))
	if inputs.wrap {
		builder.width = f32(max(inputs.wrap_width, 1))
	}
	builder.stroke = 2
	if options.cursor != .Bar {
		builder.stroke = options.font.size * 0.6
	}
	if options.palette != nil {
		builder.selection_color = options.palette.selection
	}

	line_from: uint
	for {
		line_to, more := next_line(text, line_from)
		builder.line_from, builder.line_to = line_from, line_to
		// The previous line's last entry is its LF (or the document end).
		// Start just beyond it and advance over this line's scalar starts.
		builder.line_units_lo = builder.line_units_hi
		builder.line_units_hint = 0
		for builder.line_units_hi < len(bytes) && bytes[builder.line_units_hi] <= line_to {
			builder.line_units_hi += 1
		}
		when ODIN_TEST {w.audit_lines += 1}
		if capture && !push(&stage.measures.lines, Block_Ref{u64(builder.line), line_from}) {
			return .Out_Of_Memory
		}
		if err := layout_line(&builder, R{line_from, line_to}); err != .None {
			return err
		}
		builder.line += 1
		if !more {
			break
		}
		line_from = line_to + 1
	}

	if err := finalize(stage, &builder, inputs); err != .None {
		return err
	}
	stage.measures.complete = capture
	if source == nil {w.whole_counts = whole_counts(stage)}
	return .None
}

@(private)
formats_sorted :: proc(formats: []dec.Resolved_Line_Format) -> bool {
	for index in 1 ..< len(formats) {
		if formats[index].line < formats[index - 1].line {
			return false
		}
	}
	return true
}

@(private)
line_format :: proc(b: ^Builder) -> dec.Line_Format_Style {
	formats := b.options.formats
	if b.formats_sorted {
		for b.format_next < len(formats) && formats[b.format_next].line < b.line {
			b.format_next += 1
		}
		if b.format_next < len(formats) && formats[b.format_next].line == b.line {
			return formats[b.format_next].style
		}
		return {}
	}
	for format in formats {
		if format.line == b.line {
			return format.style
		}
	}
	return {}
}

@(private)
line_align :: proc(b: ^Builder) -> r.Block_Align {
	blocks := b.data.blocks
	for b.block_next < len(blocks) && blocks[b.block_next].line < b.line {
		b.block_next += 1
	}
	if b.block_next < len(blocks) && blocks[b.block_next].line == b.line {
		return blocks[b.block_next].layout.align
	}
	return .Left
}

// layout_line segments one paragraph, stacks its rows and publishes its height.
@(private)
layout_line :: proc(b: ^Builder, line: R) -> Error {
	w := b.w
	a := b.a
	b.align = line_align(b)
	b.line_style = line_format(b)
	b.row_index = 0
	b.window_cursor = 0

	for b.anchor_next < len(w.anchors) && w.anchors[b.anchor_next].pos < line.from {
		b.anchor_next += 1
	}
	window_end := b.anchor_next
	for window_end < len(w.anchors) && w.anchors[window_end].pos < line.to {
		window_end += 1
	}
	window := w.anchors[b.anchor_next:window_end]
	segments, segment_err := segment_paragraph(b.text, line, window, a)
	if segment_err != .None {
		return segment_err
	}
	defer free_slice(segments, a)

	clear(&w.markers)
	clear(&w.marker_edges)
	for segment in segments {
		if segment.kind == .Block {
			if !push(&w.markers, segment.bytes) || !push(&w.marker_edges, segment.bytes.from) || !push(&w.marker_edges, segment.bytes.to) {
				return .Out_Of_Memory
			}
		}
	}
	b.owner = caret_owner(b.head, w.markers[:])

	stack := Paragraph_Stack{b.y, 0}
	marker_index: uint
	if len(segments) == 0 {
		err: Error
		stack, err = layout_text(b, line, stack)
		if err != .None {
			return err
		}
	}
	for segment in segments {
		switch segment.kind {
		case .Block:
			err: Error
			stack, err = layout_block(b, segment, window, marker_index, stack)
			if err != .None {
				return err
			}
			marker_index += 1
		case .Text:
			err: Error
			stack, err = layout_text(b, segment.bytes, stack)
			if err != .None {
				return err
			}
		}
	}
	b.anchor_next = window_end
	for b.preview_next < len(b.options.previews) {
		preview := b.options.previews[b.preview_next]
		if preview.at >= line.to {break}
		if preview.at < line.from {return .Invalid_Data}
		b.preview_next += 1
		id := u64(b.preview_next)
		box_top := stack.height
		next,rect := push_block(stack,b.viewport.x,b.viewport.w,preview.height)
		stack = next
		if b.capture && !push(&b.stage.measures.boxes, Box_Measure{b.line, box_top, id, rect.x, rect.w, rect.h}) {
			return .Out_Of_Memory
		}
		if clipped,visible := clipped_media(rect,b.viewport); visible {
			if !push(&b.stage.media,Media{id,clipped}) || !push(&b.stage.raw_media,Media{id,rect}) {
				return .Out_Of_Memory
			}
		}
	}
	if !push(&b.stage.line_offsets, b.stage.total_height) || !push(&b.stage.heights, stack.height) {
		return .Out_Of_Memory
	}
	b.stage.total_height += stack.height
	b.y += stack.height
	return .None
}

@(private)
new_offsets :: proc(stage: ^Plan_Data) -> Row_Offsets {
	return Row_Offsets {
		pieces = {len(stage.pieces), len(stage.pieces)},
		positions = {len(stage.positions), len(stage.positions)},
		selection = {len(stage.rects), len(stage.rects)},
		marked = {len(stage.rects), len(stage.rects)},
		runs = {len(stage.runs), len(stage.runs)},
		ime_stops = {len(stage.ime_stops), len(stage.ime_stops)},
		ime_glyphs = {len(stage.ime_glyphs), len(stage.ime_glyphs)},
	}
}

@(private)
units_at :: proc(b: ^Builder, offset: uint) -> uint {
	if b.line_from <= offset && offset <= b.line_to {
		lo, hi := b.line_units_lo, b.line_units_hi
		// lifetime: the builder owns the cursor for this line window.
		count := hinted_search(b.scalar_bytes[lo:hi], offset, &b.line_units_hint, uint_key, count_le, true)
		return b.scalar_units[lo + max(count - 1, 0)]
	}
	count := count_le(b.scalar_bytes, offset)
	return b.scalar_units[max(count - 1, 0)]
}

// layout_block stacks one embedded media box and its marker geometry.
@(private)
layout_block :: proc(
	b: ^Builder,
	segment: Segment,
	window: []Anchor,
	marker_index: uint,
	stack: Paragraph_Stack,
) -> (
	Paragraph_Stack,
	Error,
) {
	stage := b.stage
	w := b.w
	// The winning element is the first anchor at the marker position. Segments
	// increase, so the cursor only advances: O(markers + anchors) per line.
	first := b.window_cursor
	for first < len(window) && window[first].pos < segment.bytes.from {
		first += 1
	}
	b.window_cursor = first
	if first >= len(window) || window[first].pos != segment.bytes.from {
		return stack, .Invalid_Data
	}
	element := b.data.elements[w.anchor_elems[b.anchor_next + first]]
	top := stack_y(stack)
	next, rect := push_block(stack, b.viewport.x, b.viewport.w, element.metrics.height)
	if b.capture && (!push(&stage.measures.boxes, Box_Measure{b.line, stack.height, element.id, rect.x, rect.w, rect.h}) ||
		   !push(&stage.measures.rows, Row_Measure{stack_h = stack.height})) {
		return stack, .Out_Of_Memory
	}
	if clipped, visible := clipped_media(rect, b.viewport); visible {
		if !push(&stage.media, Media{element.id, clipped}) || !push(&stage.raw_media, Media{element.id, rect}) {
			return stack, .Out_Of_Memory
		}
	}
	offsets := new_offsets(stage)
	ime, ime_err := marker_ime_row(rect, marker_index, w.markers[:], b.stroke, b.a)
	if ime_err != .None {
		return stack, ime_err
	}
	defer {
		free_slice(ime.stops, b.a)
		free_slice(ime.glyphs, b.a)
	}
	// IME stops follow caret ownership (an adjacent marker's shared edge belongs
	// to one owner). Hit positions are different: a block is clickable at both
	// of its own edges, so a click on the right half chooses the end edge even
	// when the next block owns the IME stop, and the order is by x so a box
	// narrower than the caret stroke stays sorted.
	for stop in ime.stops {
		if !push(&stage.ime_stops, stop) {
			return stack, .Out_Of_Memory
		}
	}
	marker := segment.bytes
	left_edge := Position{marker.from, units_at(b, marker.from), f32(rect.x), false}
	right_edge := Position{marker.to, units_at(b, marker.to), f32(add_i32(rect.x, rect.w)), false}
	if position_less(right_edge, left_edge) {
		left_edge, right_edge = right_edge, left_edge
	}
	if !push(&stage.positions, left_edge) || !push(&stage.positions, right_edge) {
		return stack, .Out_Of_Memory
	}
	for glyph in ime.glyphs {
		if !push(&stage.ime_glyphs, glyph) {
			return stack, .Out_Of_Memory
		}
	}
	offsets.ime_stops[1] = len(stage.ime_stops)
	offsets.ime_glyphs[1] = len(stage.ime_glyphs)
	offsets.positions[1] = len(stage.positions)
	box := Rect{f32(rect.x), f32(rect.y), f32(rect.w), f32(rect.h)}
	if b.selection.from < segment.bytes.to && segment.bytes.from < b.selection.to {
		if !push(&stage.rects, box) || !push(&stage.backgrounds, Background{box, b.selection_color}) {
			return stack, .Out_Of_Memory
		}
		offsets.selection[1] = len(stage.rects)
	}
	row := Row {
		visual = Visual_Row{b.line, b.row_index, segment.bytes, rect, nil},
		segment = segment.bytes,
		display = segment.bytes,
		y = top,
		height = f32(rect.h),
		baseline = top + f32(rect.h),
		origin_x = f32(rect.x),
		block = r.Opt(u64){true, element.id},
	}
	edge_matches := (b.owner.kind == .Marker_Start || b.owner.kind == .Marker_End) && b.owner.index == marker_index
	if edge_matches && b.collapsed {
		edge := Edge.Start if b.owner.kind == .Marker_Start else Edge.End
		row.caret = r.Opt(Rect){true, marker_caret_rect(rect, edge, b.stroke)}
	}
	if !push(&stage.rows, row) || !push(&stage.offsets, offsets) {
		return stack, .Out_Of_Memory
	}
	b.row_index += 1
	return next, .None
}

@(private)
trailing_space :: proc(text: string) -> int {
	trimmed := len(text)
	for trimmed > 0 {
		ch, size := utf8.decode_last_rune_in_string(text[:trimmed])
		if !t.is_white_space(ch) {
			break
		}
		trimmed -= size
	}
	return len(text) - trimmed
}

// row_height over a partition of fragments sorted by position.
@(private)
fragment_row_height :: proc(fragments: []Size_Range, from, to: uint, base, height: f32) -> f32 {
	lo, hi := 0, len(fragments)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if fragments[mid].bytes.to <= from {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	result := height
	for index := lo; index < len(fragments) && fragments[index].bytes.from < to; index += 1 {
		if from < fragments[index].bytes.to {
			scaled := fragments[index].size * height / base
			if scaled > result {
				result = scaled
			}
		}
	}
	return result
}

@(private)
bg_less :: proc(lhs, rhs: Bg_Item) -> bool {
	if lhs.row != rhs.row {
		return lhs.row < rhs.row
	}
	return lhs.order < rhs.order
}

// layout_text shapes and places every visual row of one text segment.
@(private)
layout_text :: proc(b: ^Builder, range: R, stack: Paragraph_Stack) -> (Paragraph_Stack, Error) {
	w := b.w
	a := b.a
	stage := b.stage
	text_seg := b.text[range.from:range.to]
	segment_offset := range.from - b.line_from

	clear(&w.tokens)
	if b.line < uint(len(b.options.tokens)) {
		for token in b.options.tokens[b.line] {
			from := max(token.from, segment_offset)
			to := min(token.to, segment_offset + uint(len(text_seg)))
			if from < to {
				if !push(&w.tokens, token) {
					return stack, .Out_Of_Memory
				}
				w.tokens[len(w.tokens) - 1].from = from - segment_offset
				w.tokens[len(w.tokens) - 1].to = to - segment_offset
			}
		}
	}
	clear(&w.candidates)
	if !sweep_collect(&w.spans_sweep, range.from, range.to, &w.candidates) {
		return stack, .Out_Of_Memory
	}
	clear(&w.seg_spans)
	for ordinal in w.candidates {
		if !push(&w.seg_spans, b.data.spans[ordinal]) {
			return stack, .Out_Of_Memory
		}
	}
	clear(&w.candidates)
	if !sweep_collect(&w.marks_sweep, range.from, range.to, &w.candidates) {
		return stack, .Out_Of_Memory
	}
	clear(&w.seg_marks)
	for ordinal in w.candidates {
		if !push(&w.seg_marks, b.options.marks[ordinal]) {
			return stack, .Out_Of_Memory
		}
	}

	expanded, expand_err := expand_tabs(text_seg, a)
	if expand_err != .None {
		return stack, expand_err
	}
	defer expanded_destroy(&expanded, a)
	styles := Styles{b.base_style, b.options.palette, b.line_style, w.tokens[:], w.seg_marks[:], w.seg_spans[:]}
	runs, runs_err := colored_runs(expanded, range.from, styles, a)
	if runs_err != .None {
		return stack, runs_err
	}
	defer free_slice(runs, a)
	sizes, sizes_err := size_ranges_for_segment(b.text, range, expanded, w.seg_spans[:], b.size, a)
	if sizes_err != .None {
		return stack, sizes_err
	}
	defer free_slice(sizes, a)
	fragments: []Size_Range
	defer free_slice(fragments, a)
	if len(sizes) > 0 {
		fragment_err: Error
		fragments, fragment_err = size_fragments(expanded.text, sizes, b.size, a)
		if fragment_err != .None {
			return stack, fragment_err
		}
	}
	sized := len(fragments) > 0
	total := uint(len(expanded.text))

	defer seg_end(b)
	if err := seg_prepare(b, expanded.text, runs, fragments); err != .None {
		return stack, err
	}

	clear(&w.whitespace)
	scan := 0
	for scan < len(expanded.text) {
		ch, size := utf8.decode_rune_in_string(expanded.text[scan:])
		if t.is_white_space(ch) && !push(&w.whitespace, uint(scan)) {
			return stack, .Out_Of_Memory
		}
		scan += size
	}
	clear(&w.fragment_edges)
	for fragment in fragments {
		if !push(&w.fragment_edges, fragment.bytes.from) || !push(&w.fragment_edges, fragment.bytes.to) {
			return stack, .Out_Of_Memory
		}
	}
	clear(&w.boundaries)
	for token in w.tokens {
		if !push(&w.boundaries, range.from + token.from) || !push(&w.boundaries, range.from + token.to) {
			return stack, .Out_Of_Memory
		}
	}
	slice.sort(w.boundaries[:])
	slice.sort(w.marker_edges[:])

	// Breaks.
	clear(&w.breaks)
	is_justify := b.align == .Justify
	fit_rows: []Total_Fit_Row
	defer free_slice(fit_rows, a)
	layout_key := tc.Layout_Key{wrap = b.wrap, width = b.width, sized = sized, justify = is_justify && b.wrap}
	lookup := Lookup.Bypass
	if b.cache != nil && w.sc.have_shape {
		hit_err: Error
		lookup, hit_err = layout_lookup(b, layout_key, &fit_rows)
		if hit_err != .None {
			return stack, hit_err
		}
	}
	if lookup != .Hit {
		if !b.wrap {
			if !push(&w.breaks, 0) || !push(&w.breaks, total) {
				return stack, .Out_Of_Memory
			}
		} else if sized {
			planned, planned_err := wrap_breaks(w.stops[:], w.whitespace[:], b.width, a)
			if planned_err != .None {
				return stack, planned_err
			}
			for offset in planned {
				if !push(&w.breaks, offset) {
					free_slice(planned, a)
					return stack, .Out_Of_Memory
				}
			}
			free_slice(planned, a)
		} else if err := native_suggest_breaks(&w.seg, b.width, &w.breaks); err != .None {
			return stack, err
		}
		if is_justify && b.wrap {
			rows, eligible, fit_err := plan_total_fit_rows(expanded.text, w.stops[:], b.width, a)
			if fit_err != .None {
				return stack, fit_err
			}
			if eligible {
				// A proposal with an end off the caret lattice would split a
				// grapheme. Discard it and its spacings; greedy breaks stay.
				if fit_rows_on_lattice(&w.seg, rows, total) {
					fit_rows = rows
					clear(&w.breaks)
					if !push(&w.breaks, 0) {
						return stack, .Out_Of_Memory
					}
					for fit in fit_rows {
						if !push(&w.breaks, fit.bytes.to) {
							return stack, .Out_Of_Memory
						}
					}
				} else {
					free_slice(rows, a)
				}
			}
		}
		if lookup == .Miss {
			capture_begin(w, layout_key)
		}
	}
	if len(w.breaks) == 0 && !push(&w.breaks, 0) {
		return stack, .Out_Of_Memory
	}
	if len(w.breaks) == 1 {
		if !push(&w.breaks, total) {
			return stack, .Out_Of_Memory
		}
	}

	// Pass one: heights and the natural width of the segment.
	clear(&w.row_plans)
	seg_height: f32
	widest: f32
	row_count := len(w.breaks) - 1
	for index in 0 ..< row_count {
		from, to := w.breaks[index], w.breaks[index + 1]
		height := b.line_height
		if sized {
			height = fragment_row_height(fragments, from, to, b.size, b.line_height)
		}
		if len(b.data.shifts) > 0 {
			strut := max_strut(b.data.shifts, row_source(range, expanded, from, to))
			height = max(height, strut * b.line_height / b.size)
		}
		visible_end := to - uint(trailing_space(expanded.text[from:to]))
		shown := nonneg32(x_for_stops(w.stops[:], visible_end) - x_for_stops(w.stops[:], from))
		plan := Row_Plan{from, to, height, shown, 0, false}
		if index < len(fit_rows) {
			plan.spacing = fit_rows[index].word_spacing
			plan.has_spacing = true
		}
		if !push(&w.row_plans, plan) {
			return stack, .Out_Of_Memory
		}
		seg_height += height
		if shown > widest {
			widest = shown
		}
	}
	natural := min(widest, b.width)
	offset := alignment_offset(b.align, b.width, natural)
	seg_y := stack_y(stack)
	segment_measure := Row_Measure{stack_h = stack.height}
	if b.capture {
		segment_measure.bounds = {len(stage.measures.bounds), len(stage.measures.bounds) + len(expanded.boundaries)}
		if !append_all(&stage.measures.bounds, expanded.boundaries) {
			return stack, .Out_Of_Memory
		}
	}
	if background, has := b.line_style.background.?; has {
		segment_measure.lead_bg = true
		if !push(&stage.backgrounds, Background{Rect{f32(b.viewport.x) + offset, seg_y, b.width, seg_height}, background}) {
			return stack, .Out_Of_Memory
		}
	}

	// Highlights bucketed per row so no row rescans the segment's spans.
	clear(&w.bg_items)
	for span, local in w.seg_spans {
		if span.highlight.present && !add_highlight(w, expanded, range.from, R{span.from, span.to}, uint(local), span.highlight.value) {
			return stack, .Out_Of_Memory
		}
	}
	for mark, local in w.seg_marks {
		if background, has := mark.style.background.?; has && !add_highlight(w, expanded, range.from, R{mark.from, mark.to}, uint(1 << 32) + uint(local), background) {
			return stack, .Out_Of_Memory
		}
	}
	slice.sort_by(w.bg_items[:], bg_less)

	// Run ends for style lookup.
	clear(&w.run_ends)
	cumulative: uint
	for run in runs {
		cumulative += run.len
		if !push(&w.run_ends, cumulative) {
			return stack, .Out_Of_Memory
		}
	}

	// Pass two: geometry, pieces, positions and backgrounds.
	height_so_far: f32
	bg_cursor := 0
	for index in 0 ..< row_count {
		plan := w.row_plans[index]
		row_y := seg_y + height_so_far
		measure := segment_measure
		measure.hsf = height_so_far
		measure.lead_bg = segment_measure.lead_bg && index == 0
		err := layout_row(b, range, expanded, runs, fragments, plan, index, row_count, row_y, offset, sized, is_justify, &bg_cursor, measure)
		if err != .None {
			return stack, err
		}
		height_so_far += plan.height
	}
	if b.cache != nil {
		layout_publish(b)
	}
	b.row_index += u32(row_count)
	return push_text(stack, seg_height), .None
}

// add_highlight records one (row, order) item per row the range intersects.
@(private)
add_highlight :: proc(w: ^Workspace, expanded: Expanded_Tabs, line_start: uint, bytes: R, order: uint, color: Color) -> bool {
	whole, hit := display_range_for_row(expanded, line_start, bytes, R{0, uint(len(expanded.text))})
	if !hit {
		return true
	}
	lo, hi := 0, len(w.row_plans)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if w.row_plans[mid].to <= whole.from {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	for index := lo; index < len(w.row_plans) && w.row_plans[index].from < whole.to; index += 1 {
		if !push(&w.bg_items, Bg_Item{uint(index), order, bytes, color}) {
			return false
		}
	}
	return true
}

@(private)
position_less :: proc(lhs, rhs: Position) -> bool {
	if lhs.x != rhs.x {
		return lhs.x < rhs.x
	}
	if lhs.offset != rhs.offset {
		return lhs.offset < rhs.offset
	}
	return !lhs.secondary && rhs.secondary
}

@(private)
layout_row :: proc(
	b: ^Builder,
	range: R,
	expanded: Expanded_Tabs,
	runs: []Text_Run,
	fragments: []Size_Range,
	plan: Row_Plan,
	index, row_count: int,
	row_y, offset: f32,
	sized, is_justify: bool,
	bg_cursor: ^int,
	measure: Row_Measure,
) -> Error {
	w := b.w
	a := b.a
	stage := b.stage
	text_seg := b.text[range.from:range.to]
	from, to := plan.from, plan.to
	last_row := index + 1 == row_count

	if b.cache != nil && w.sc.have_layout {
		if err := restore_layout_row(b, index); err != .None {
			return err
		}
	} else {
		if err := native_row(&w.seg, &w.fonts, from, to); err != .None {
			return err
		}
		if w.sc.capturing {
			capture_layout_row(w, plan)
		}
	}
	native := &w.seg.row
	clear(&w.row_stops)
	for stop in native.stops {
		if !push(&w.row_stops, Stop{stop.offset, stop.primary}) {
			return .Out_Of_Memory
		}
	}
	if len(w.row_stops) == 0 || w.row_stops[0].offset > from {
		if _, err := inject_at(&w.row_stops, 0, Stop{from, 0}); err != nil {
			return .Out_Of_Memory
		}
	}
	if w.row_stops[len(w.row_stops) - 1].offset < to {
		if !push(&w.row_stops, Stop{to, native.width}) {
			return .Out_Of_Memory
		}
	}

	// Gaps: the last whitespace start between two words of the row.
	clear(&w.gaps)
	row_text := expanded.text[from:to]
	in_word := false
	gap := -1
	scan := 0
	for scan < len(row_text) {
		ch, size := utf8.decode_rune_in_string(row_text[scan:])
		if t.is_white_space(ch) {
			if in_word {
				gap = scan
			}
		} else {
			if gap >= 0 {
				if !push(&w.gaps, from + uint(gap)) {
					return .Out_Of_Memory
				}
				gap = -1
			}
			in_word = true
		}
		scan += size
	}
	visible_end := to - uint(trailing_space(row_text))
	row_width := trimmed_row_width(native, w.row_stops[:], visible_end)
	row_offset := offset
	if sized {
		row_offset = alignment_offset(b.align, b.width, row_width)
	}
	origin_x := f32(b.viewport.x) + row_offset

	padded := row_count == 1 && !is_justify && !native.has_rtl && (len(b.data.pads) > 0 || b.data.lead > 0)
	if padded {
		origin_x += b.data.lead
		clear(&w.gaps)
		for pad in b.data.pads {
			if pad.at < range.from || pad.at >= range.to {continue}
			at, exact := display_exact(expanded, pad.at - range.from)
			if exact && !push(&w.gaps, at) {return .Out_Of_Memory}
		}
	}

	enabled := is_justify && !last_row && !native.has_rtl
	xmap: Row_X_Map
	xmap_err: Error
	if plan.has_spacing && !native.has_rtl {
		xmap, xmap_err = justify_row_with_spacing(w.row_stops[:], w.gaps[:], plan.spacing, a)
	} else {
		xmap, xmap_err = justify_row(w.row_stops[:], w.gaps[:], row_width, b.width, enabled, a)
	}
	if xmap_err != .None {
		return xmap_err
	}
	defer row_map_destroy(&xmap, a)
	if padded {
		extra: f32
		next := 0
		for &stop in xmap.stops {
			for next < len(b.data.pads) {
				pad := b.data.pads[next]
				if pad.at >= range.to {break}
				if pad.at >= range.from && display(expanded, pad.at - range.from) >= stop.offset {break}
				if pad.at >= range.from {extra += pad.width}
				next += 1
			}
			stop.x += extra
		}
	}

	caret := r.Opt(uint){}
	if b.collapsed && b.owner.kind == .Text {
		caret = r.Opt(uint){true, b.head}
	}
	input := Row_Input {
		source         = text_seg,
		expanded       = expanded,
		display_range  = R{from, to},
		gaps           = w.gaps[:],
		fragment_edges = w.fragment_edges[:],
		line_start     = range.from,
		origin_x       = origin_x,
		row_y          = row_y,
		row_height     = plan.height,
		row_width      = b.width,
		last_row       = last_row,
		selection      = b.selection,
		caret          = caret,
		composition    = b.data.marked,
		boundaries     = w.boundaries[:],
		marker_edges   = w.marker_edges[:],
	}
	offsets := new_offsets(stage)
	clear(&w.piece_xs)
	clear(&w.starts)
	clear(&w.ranges)
	sink := Geometry_Out{&w.piece_xs, &stage.runs, &stage.ime_stops, &stage.ime_glyphs, &w.starts, &w.ranges, native}
	scalars, emitted := geometry_emit(input, xmap.stops, sink)
	if !emitted {
		return .Out_Of_Memory
	}
	offsets.runs[1] = len(stage.runs)
	offsets.ime_stops[1] = len(stage.ime_stops)
	offsets.ime_glyphs[1] = len(stage.ime_glyphs)

	// Backgrounds of this row in painter order: spans, marks, selection.
	for bg_cursor^ < len(w.bg_items) && w.bg_items[bg_cursor^].row < uint(index) {
		bg_cursor^ += 1
	}
	fixed_from := len(stage.backgrounds)
	for item_index := bg_cursor^; item_index < len(w.bg_items) && w.bg_items[item_index].row == uint(index); item_index += 1 {
		item := w.bg_items[item_index]
		if shown, hit := display_range_for_row(expanded, range.from, item.bytes, R{from, to}); hit {
			// One rectangle on an LTR row, one per CTRun on a row with RTL
			// runs: highlights stay disjoint and positive across bidi runs.
			clear(&w.extent_rects)
			if !range_rects(&w.extent_rects, native, xmap.stops, shown, origin_x, row_y, plan.height) {
				return .Out_Of_Memory
			}
			for rect in w.extent_rects {
				if !push(&stage.backgrounds, Background{rect, item.color}) {
					return .Out_Of_Memory
				}
			}
		}
	}

	fixed_bg := len(stage.backgrounds) - fixed_from
	ascent, descent := native.ascent, native.descent
	if len(b.data.shifts) > 0 {
		bytes := row_source(range, expanded, from, to)
		ratio := strut_ratio(max_fragment(fragments, from, to, b.size), max_strut(b.data.shifts, bytes))
		ascent, descent = ascent * ratio, descent * ratio
	}
	baseline := row_y + (plan.height - ascent - descent) / 2 + ascent
	offsets.paint = {f64(baseline), f64(baseline)}
	if err := emit_pieces(b, range, expanded, runs, xmap.stops, origin_x, baseline, from, to, last_row, &offsets); err != .None {
		return err
	}
	if err := emit_rects(b, range, expanded, xmap.stops, origin_x, row_y, plan.height, from, to, &offsets); err != .None {
		return err
	}
	// The selection background above the highlights reuses the very rectangles
	// of row.selection, so the two can never diverge.
	for rect in stage.rects[offsets.selection[0]:offsets.selection[1]] {
		if !push(&stage.backgrounds, Background{rect, b.selection_color}) {
			return .Out_Of_Memory
		}
	}

	row := Row {
		visual = Visual_Row {
			b.line,
			b.row_index + u32(index),
			R{range.from + source(expanded, from), range.from + source(expanded, to)},
			scalars.rect,
			nil,
		},
		segment = range,
		display = R{from, to},
		y = row_y,
		height = plan.height,
		baseline = baseline,
		origin_x = origin_x,
	}
	if scalars.caret_x.present {
		x := scalars.caret_x.value
		row.caret = r.Opt(Rect){true, caret_rect(b.options, origin_x + x, row_y, plan.height)}
	}
	if b.capture {
		entry := measure
		entry.center, entry.ascent = (plan.height - ascent - descent) / 2, ascent
		entry.last, entry.fixed_bg = last_row, fixed_bg
		if !capture_measure(&stage.measures, entry, xmap.stops, native) {
			return .Out_Of_Memory
		}
	}
	if !push(&stage.rows, row) || !push(&stage.offsets, offsets) {
		return .Out_Of_Memory
	}
	return .None
}

// emit_pieces groups the native glyphs into pieces split by CTRun (face and
// direction), style run and piece start, and records every legal position of
// the row (primary and distinct secondary) ordered by visual x.
@(private)
emit_pieces :: proc(
	b: ^Builder,
	range: R,
	expanded: Expanded_Tabs,
	runs: []Text_Run,
	xmap: []Stop,
	origin_x, baseline: f32,
	from, to: uint,
	last_row: bool,
	offsets: ^Row_Offsets,
) -> Error {
	w := b.w
	stage := b.stage
	native := &w.seg.row
	glyphs := native.glyphs[:]
	count := len(glyphs)
	index := 0
	style_hint, cell_hint, shift_source_hint, glyph_source_hint, cover_hint: int
	x_hint, natural_hint: int
	for index < count {
		lead := glyphs[index]
		style_index := hinted_search(w.run_ends[:], lead.from, &style_hint, uint_key, count_le, true)
		cell := hinted_search(w.starts[:], lead.from, &cell_hint, uint_key, count_le, true)
		end := index + 1
		low, high := lead.from, lead.to
		rise := rise_at(b.data.shifts, range.from + source_hinted(expanded, lead.from, &shift_source_hint, false))
		for end < count && glyphs[end].run == lead.run {
			// A shift may start where no style or face changes.
			if len(b.data.shifts) > 0 && rise_at(b.data.shifts, range.from + source_hinted(expanded, glyphs[end].from, &shift_source_hint, false)) != rise {
				break
			}
			if hinted_search(w.run_ends[:], glyphs[end].from, &style_hint, uint_key, count_le, true) != style_index || hinted_search(w.starts[:], glyphs[end].from, &cell_hint, uint_key, count_le, true) != cell {
				break
			}
			low, high = min(low, glyphs[end].from), max(high, glyphs[end].to)
			end += 1
		}
		shift := f32(0)
		if !lead.rtl {
			shift = x_hinted(xmap, low, &x_hint, false) - x_hinted(w.row_stops[:], low, &natural_hint, false)
		}
		first_glyph := len(stage.glyphs)
		for item in glyphs[index:end] {
			covering := R{range.from + source_hinted(expanded, item.from, &glyph_source_hint, false), range.from + source_hinted(expanded, item.to - 1, &cover_hint, true)}
			glyph := Glyph {
				id      = item.id,
				face    = uint(item.face),
				bytes   = covering,
				display = R{item.from, item.to},
				origin  = Point{origin_x + item.x + shift, baseline - item.y - rise},
				advance = Point{item.adv_x, item.adv_y},
			}
			include_paint_y(&offsets.paint, f64(glyph.origin.y), f64(glyph.origin.y))
			if !push(&stage.glyphs, glyph) || (b.capture && !push(&stage.measures.glyph_y, item.y)) {
				return .Out_Of_Memory
			}
		}
		style := Style{}
		if len(runs) > 0 {
			style = runs[min(style_index, len(runs) - 1)].style
		}
		include_paint_decoration(&offsets.paint, style, baseline, rise, w.fonts.faces[lead.face].ascent)
		if style.underline.present {
			offsets.underline = max(offsets.underline, f64(style.underline.value.thickness))
		}
		piece := Piece {
			display = R{low, high},
			origin  = Point{origin_x + lead.x + shift, baseline - lead.y - rise},
			style   = style,
			rtl     = lead.rtl,
			rise    = rise,
		}
		if !push(&stage.pieces, piece) || !push(&stage.piece_glyphs, [2]int{first_glyph, len(stage.glyphs)}) ||
		   (b.capture && !push(&stage.measures.piece_y, lead.y)) {
			return .Out_Of_Memory
		}
		index = end
	}
	offsets.pieces[1] = len(stage.pieces)

	x_hint = 0
	stop_source_hint, stop_display_hint: int
	for stop in native.stops {
		if stop.offset > to || (stop.offset == to && !last_row) {
			continue
		}
		src := source_hinted(expanded, stop.offset, &stop_source_hint, false)
		if display_hinted(expanded, src, &stop_display_hint) != stop.offset {
			continue
		}
		// Marker edges stay hit positions of the text row (only the IME stops
		// drop them), so a lone scalar between two markers remains clickable.
		absolute := range.from + src
		primary_x := x_hinted(xmap, stop.offset, &x_hint, false)
		units := units_at(b, absolute)
		if !push(&stage.positions, Position{absolute, units, origin_x + primary_x, false}) {
			return .Out_Of_Memory
		}
		if stop.has_secondary {
			secondary_x := origin_x + stop.secondary + (primary_x - stop.primary)
			if !push(&stage.positions, Position{absolute, units, secondary_x, true}) {
				return .Out_Of_Memory
			}
		}
	}
	offsets.positions[1] = len(stage.positions)
	slice.sort_by(stage.positions[offsets.positions[0]:offsets.positions[1]], position_less)
	return .None
}

// caret_rect is the text caret of the configured cursor shape at x.
@(private)
caret_rect :: proc(options: Options, x, row_y, height: f32) -> Rect {
	w, h, dy := f32(2), height, f32(0)
	switch options.cursor {
	case .Bar:
	case .Block:
		w = options.font.size * 0.6
	case .Underline:
		w, h, dy = options.font.size * 0.6, 2, height - 2
	}
	return Rect{x, row_y + dy, w, h}
}

// emit_rects records the selection and marked rectangles. All-LTR rows use the
// shared justification map (one rectangle); rows with RTL runs use one
// rectangle per CTRun from its glyph extents, never sorting bytes by x.
@(private)
emit_rects :: proc(
	b: ^Builder,
	range: R,
	expanded: Expanded_Tabs,
	xmap: []Stop,
	origin_x, row_y, height: f32,
	from, to: uint,
	offsets: ^Row_Offsets,
) -> Error {
	stage := b.stage
	native := &b.w.seg.row
	offsets.selection[0] = len(stage.rects)
	if b.selection.from < b.selection.to {
		if shown, hit := display_range_for_row(expanded, range.from, b.selection, R{from, to}); hit {
			if !range_rects(&stage.rects, native, xmap, shown, origin_x, row_y, height) {
				return .Out_Of_Memory
			}
		}
	}
	offsets.selection[1] = len(stage.rects)
	offsets.marked[0] = len(stage.rects)
	if b.data.marked.present && b.data.marked.value.from < b.data.marked.value.to {
		if shown, hit := display_range_for_row(expanded, range.from, b.data.marked.value, R{from, to}); hit {
			if !range_rects(&stage.rects, native, xmap, shown, origin_x, row_y, height) {
				return .Out_Of_Memory
			}
		}
	}
	offsets.marked[1] = len(stage.rects)
	return .None
}

// range_rects appends the rectangles of display range `shown`. An LTR row has
// one rectangle from the shared justification map; a row with RTL runs has one
// per CTRun from that run's own glyph extent, never sorting logical bytes by x
// and never subtracting carets across a bidi boundary.
@(private)
range_rects :: proc(rects: ^[dynamic]Rect, native: ^Native_Row, xmap: []Stop, shown: R, origin_x, row_y, height: f32) -> bool {
	if !native.has_rtl {
		left, right := x_for_stops(xmap, shown.from), x_for_stops(xmap, shown.to)
		return push(rects, Rect{origin_x + left, row_y, right - left, height})
	}
	return push_run_rects(rects, run_source(native), shown, origin_x, row_y, height)
}

// trimmed_row_width is the width of the row without trailing whitespace. For an
// LTR row it is the primary offset of the visible end; with RTL runs that
// offset is not the logical advance (it is 0 at the logical end of an RTL run),
// so the advances of the clusters before the visible end are summed instead.
@(private)
trimmed_row_width :: proc(native: ^Native_Row, row_stops: []Stop, visible_end: uint) -> f32 {
	if !native.has_rtl {
		return x_for_stops(row_stops, visible_end)
	}
	sum: f32
	for glyph in native.glyphs {
		if glyph.from < visible_end {
			sum += glyph.adv_x
		}
	}
	return sum
}

// finalize slices the slabs, publishes ime rows and clipped visible rows, and
// assigns the faces and the view.
@(private)
finalize :: proc(stage: ^Plan_Data, b: ^Builder, inputs: Inputs) -> Error {
	if err := native_faces(&b.w.fonts, &stage.faces, &stage.details, &stage.face_ascents, b.a); err != .None {
		return err
	}
	return publish_slices(stage, b.text, inputs, &b.w.audit)
}

// publish_slices binds every slice to its slab, publishes the ime rows and the
// clipped visible rows and assigns the view. text is borrowed by the view.
@(private)
publish_slices :: proc(stage: ^Plan_Data, text: string, inputs: Inputs, audit: ^Work_Audit) -> Error {
	for index in 0 ..< len(stage.pieces) {
		span := stage.piece_glyphs[index]
		stage.pieces[index].glyphs = stage.glyphs[span[0]:span[1]]
	}
	// Visibility is decided on the placed integer rectangles. Neither bottoms
	// nor, after saturation or f32 rounding, row heights order them, so the
	// search key is the greatest bottom so far.
	below := add_i32(inputs.viewport.y, inputs.viewport.h)
	reach := min(i32)
	end := 0
	// Publish space for ordinary gutter styles as well as the largest shaped face.
	// One extra point covers f64 translation and endpoint rounding when paint
	// uses an origin bounded by 2^32. All finite endpoints used here are bounded
	// by 2^32 as well, so their additions lose much less than a point.
	margin := PAINT_GUTTER_MARGIN
	for face in stage.faces {
		margin = max(margin, PAINT_GLYPH_REACH * f64(face.size))
	}
	paint_top := f64(inputs.viewport.y) - margin - 1
	paint_bottom := f64(inputs.viewport.y) + f64(inputs.viewport.h) + margin + 1
	paint_first, paint_end := len(stage.rows), 0
	for index in 0 ..< len(stage.rows) {
		row := &stage.rows[index]
		reach = max(reach, add_i32(row.visual.rect.y, row.visual.rect.h))
		stage.offsets[index].reach = reach
		if row.visual.rect.y < below {
			end = index + 1
		}
		off := stage.offsets[index]
		row.visual.runs = stage.runs[off.runs[0]:off.runs[1]]
		row.ime = Ime_Row{row.visual.rect, stage.ime_stops[off.ime_stops[0]:off.ime_stops[1]], stage.ime_glyphs[off.ime_glyphs[0]:off.ime_glyphs[1]]}
		row.pieces = stage.pieces[off.pieces[0]:off.pieces[1]]
		row.positions = stage.positions[off.positions[0]:off.positions[1]]
		row.selection = stage.rects[off.selection[0]:off.selection[1]]
		row.marked = stage.rects[off.marked[0]:off.marked[1]]
		extent := paint_extent(row, off)
		if extent.bottom >= paint_top && extent.top <= paint_bottom {
			paint_first = min(paint_first, index)
			paint_end = index + 1
		}
		if !push(&stage.ime_rows, row.ime) {
			return .Out_Of_Memory
		}
	}
	// Only the rows from the first that reaches below the viewport top to the
	// last that starts above its bottom can intersect it. The range is empty
	// when they cross.
	first := first_reaching_row(stage.offsets[:], inputs.viewport.y, audit)
	for index in first ..< max(first, end) {
		row := stage.rows[index]
		when ODIN_TEST {audit.clip_candidates += 1}
		clipped := intersect(row.visual.rect, inputs.viewport)
		if is_empty(clipped) {
			continue
		}
		start := len(stage.vis_runs)
		for run in row.visual.runs {
			when ODIN_TEST {audit.clip_runs += 1}
			visible := intersect(run.rect, inputs.viewport)
			if !is_empty(visible) && !push(&stage.vis_runs, Geom_Run{run.bytes, visible, run.composing}) {
				return .Out_Of_Memory
			}
		}
		visual := row.visual
		visual.rect = clipped
		when ODIN_TEST {audit.clip_visible += 1}
		if !push(&stage.visible, visual) || !push(&stage.vis_offsets, [2]int{start, len(stage.vis_runs)}) {
			return .Out_Of_Memory
		}
	}
	for index in 0 ..< len(stage.visible) {
		span := stage.vis_offsets[index]
		stage.visible[index].runs = stage.vis_runs[span[0]:span[1]]
	}
	stage.view = View {
		text        = text,
		inputs      = inputs,
		faces       = stage.faces[:],
		face_ascents = stage.face_ascents[:],
		rows        = stage.rows[:],
		paint_reach = Paint_Reach{
			rows = {paint_first, max(paint_first, paint_end)},
			margin = margin,
			viewport = inputs.viewport,
			row_count = len(stage.rows),
		},
		heights     = stage.heights[:],
		line_offsets = stage.line_offsets[:],
		total_height = stage.total_height,
		visible     = stage.visible[:],
		media       = stage.media[:],
		raw_media   = stage.raw_media[:],
		backgrounds = stage.backgrounds[:],
		details     = stage.details[:],
	}
	return .None
}

// The first row whose own or an earlier placed bottom lies below `top`.
@(private)
first_reaching_row :: proc(offsets: []Row_Offsets, top: i32, audit: ^Work_Audit) -> int {
	lo, hi := 0, len(offsets)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		when ODIN_TEST {audit.clip_probes += 1}
		if offsets[mid].reach > top {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	return lo
}
