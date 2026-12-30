#+build darwin
package rich_layout

import "core:slice"
import tc "../text_cache"
import t "../typography"

@(private)
layout_inputs :: proc(data: Content, options: Options) -> Inputs {
	inputs := options.inputs
	inputs.doc_version = data.revision
	inputs.marked = data.marked
	inputs.selection = data.selection
	return inputs
}

// lifetime: stage and workspace are owned by the caller, and text and scalar
// tables are borrowed for the duration of the line builds.
@(private)
begin_layout :: proc(stage: ^Plan_Data, w: ^Workspace, data: Content, options: Options,
	text: string, bytes, units: []uint, cache: ^Text_Store, resolved: Maybe(string), capture: bool) -> (Builder, Error) {
	a := w.allocator
	if err := native_fonts_init(&w.fonts, options.font, a, resolved); err != .None {
		return {}, err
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
		return {}, .Out_Of_Memory
	}
	defer delete(ordered)
	for element, ordinal in data.elements {
		append(&ordered, Candidate{element.pos, uint(ordinal), element.id})
	}
	slice.sort_by(ordered[:], candidate_less)
	for item in ordered {
		if !push(&w.anchors, Anchor{item.id, item.pos}) || !push(&w.anchor_elems, item.ordinal) {
			return {}, .Out_Of_Memory
		}
	}
	for span, ordinal in data.spans {
		if !sweep_add(&w.spans_sweep, uint(ordinal), span.from, span.to) {
			return {}, .Out_Of_Memory
		}
	}
	for mark, ordinal in options.marks {
		if !sweep_add(&w.marks_sweep, uint(ordinal), mark.from, mark.to) {
			return {}, .Out_Of_Memory
		}
	}
	if !sweep_seal(&w.spans_sweep) || !sweep_seal(&w.marks_sweep) {
		return {}, .Out_Of_Memory
	}

	inputs := layout_inputs(data, options)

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

	return builder, .None
}

@(private)
build_plan_line :: proc(b: ^Builder, line_from, line_to: uint) -> Error {
	stage := b.stage
	b.line_from, b.line_to = line_from, line_to
	// The previous line's last scalar is its LF. Advance past the
	// current line's LF, or past the document-end sentinel.
	b.line_units_lo = b.line_units_hi
	b.line_units_hint = 0
	for b.line_units_hi < len(b.scalar_bytes) && b.scalar_bytes[b.line_units_hi] <= line_to {
		b.line_units_hi += 1
	}
	when ODIN_TEST {b.w.audit_lines += 1}
	if b.capture && !push(&stage.measures.lines, Block_Ref{u64(b.line), line_from}) {
		return .Out_Of_Memory
	}
	if b.capture && !push(&stage.measures.edit.starts, line_start(stage, b.line_units_lo)) {
		return .Out_Of_Memory
	}
	if err := layout_line(b, R{line_from, line_to}); err != .None {return err}
	b.line += 1
	return .None
}
