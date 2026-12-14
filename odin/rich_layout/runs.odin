package rich_layout

// Style runs, font sizes, size fragments and clipped run lists
// (text_rows.rs colored_runs, font_rules.rs, sized_shape.rs). Every sweep sorts
// boundary events once and keeps ordered active sets, so the first covering
// token and the last field writers are found without rescanning the inputs.

import "core:slice"
import dec "../decor"
import r "../rich"

WEIGHT_NORMAL :: f32(400)
WEIGHT_BOLD :: f32(700)

effective_font_size :: proc(size: r.Opt(f32), base: f32) -> f32 {
	if !size.present {
		return base
	}
	value := size.value
	if value < 1 {
		value = 1
	}
	if value > 400 {
		value = 400
	}
	return value
}

@(private)
is_scalar_boundary :: proc(text: string, pos: uint) -> bool {
	total := uint(len(text))
	return pos == total || (pos < total && (text[pos] & 0xC0) != 0x80)
}

@(private)
weight_value :: proc(weight: dec.Font_Weight) -> f32 {
	if weight == .Bold {
		return WEIGHT_BOLD
	}
	return WEIGHT_NORMAL
}

// style_at resolves one elementary interval from its active sets (ordinals are
// local to each category, ascending in input order).
@(private)
style_at :: proc(styles: Styles, tokens, marks, spans: []uint) -> Style {
	out := styles.base
	foreground := styles.base.color
	if line_color, ok := styles.line.color.?; ok {
		foreground = line_color
	} else if styles.palette != nil && len(tokens) > 0 {
		tag := styles.tokens[tokens[0]].tag
		if syntax, found := dec.palette_token_color(styles.palette, tag); found {
			foreground = syntax
		}
	}
	if weight, ok := styles.line.weight.?; ok {
		out.weight = weight_value(weight)
	}
	if font_style, ok := styles.line.font_style.?; ok {
		out.italic = font_style == .Italic
	}
	for ordinal in marks {
		style := styles.marks[ordinal].style
		if color, ok := style.color.?; ok {
			foreground = color
		}
		if opacity, ok := style.opacity.?; ok {
			foreground = dec.rgba_mul_alpha(foreground, opacity)
		}
		if weight, ok := style.weight.?; ok {
			out.weight = weight_value(weight)
		}
		if font_style, ok := style.font_style.?; ok {
			out.italic = font_style == .Italic
		}
		if underline, ok := style.underline.?; ok {
			out.underline = r.Opt(Decoration){true, Decoration{underline.color, f32(underline.thickness)}}
		}
		if strike, ok := style.strike.?; ok {
			out.strike = r.Opt(Decoration){true, Decoration{strike, 1}}
		}
	}
	for ordinal in spans {
		span := styles.spans[ordinal]
		if span.bold.present {
			out.weight = WEIGHT_BOLD if span.bold.value else WEIGHT_NORMAL
		}
		if span.italic.present {
			out.italic = span.italic.value
		}
		if span.color.present {
			foreground = span.color.value
		}
		if span.underline.present {
			if span.underline.value {
				out.underline = r.Opt(Decoration){true, Decoration{foreground, 1}}
			} else {
				out.underline = {}
			}
		}
		if span.strike.present {
			if span.strike.value {
				out.strike = r.Opt(Decoration){true, Decoration{foreground, 1}}
			} else {
				out.strike = {}
			}
		}
	}
	if opacity, ok := styles.line.opacity.?; ok {
		foreground = dec.rgba_mul_alpha(foreground, opacity)
	}
	out.color = foreground
	return out
}

// Ordinal of an event that only cuts a sweep and never activates anything.
@(private)
SPLIT_ONLY :: max(uint)

// push_interval_events records one interval of a sweep. `ordered` is whether
// the unclamped interval had from < to; only an ordered interval with a
// positive clamped extent is active. Every other interval, including an empty
// or reversed one, still cuts the sweep at both clamped endpoints.
@(private)
push_interval_events :: proc(events: ^[dynamic]Event, from, to: uint, ordered: bool, ordinal: uint) {
	if ordered && from < to {
		append(events, Event{from, ordinal, true})
		append(events, Event{to, ordinal, false})
		return
	}
	append(events, Event{from, SPLIT_ONLY, true})
	append(events, Event{to, SPLIT_ONLY, true})
}

// colored_runs splits the segment at every token, mark and span endpoint and
// emits one run per positive display length (equal neighbours stay separate).
// Tokens are segment-local; marks and spans are absolute and rebased by
// `start`, the absolute segment start.
colored_runs :: proc(e: Expanded_Tabs, start: uint, styles: Styles, a: A) -> ([]Text_Run, Error) {
	length := last_source(e)
	if length == 0 {
		return nil, .None
	}
	ntok, nmark, nspan := len(styles.tokens), len(styles.marks), len(styles.spans)
	events, events_err := make([dynamic]Event, 0, 2 * (ntok + nmark + nspan), a)
	if events_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(events)
	// Every endpoint of every token, mark and span splits the runs, even when
	// the interval is empty, reversed or clamps to nothing (text_rows.rs pushes
	// all endpoints into `boundaries`). Only an ordered interval with a positive
	// clamped extent is ever active; the others become split-only events.
	for token, i in styles.tokens {
		from, to := min(token.from, length), min(token.to, length)
		push_interval_events(&events, from, to, token.from < token.to, uint(i))
	}
	for mark, i in styles.marks {
		from, to := min(sub_sat(mark.from, start), length), min(sub_sat(mark.to, start), length)
		push_interval_events(&events, from, to, mark.from < mark.to, uint(ntok + i))
	}
	for span, i in styles.spans {
		from, to := min(sub_sat(span.from, start), length), min(sub_sat(span.to, start), length)
		push_interval_events(&events, from, to, span.from < span.to, uint(ntok + nmark + i))
	}
	slice.sort_by(events[:], event_less)

	token_set, token_err := make([dynamic]uint, 0, ntok, a)
	if token_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(token_set)
	mark_set, mark_err := make([dynamic]uint, 0, nmark, a)
	if mark_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(mark_set)
	span_set, span_err := make([dynamic]uint, 0, nspan, a)
	if span_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(span_set)
	runs, runs_err := make([dynamic]Text_Run, 0, len(events) + 1, a)
	if runs_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(runs)

	tokens_active := Active_Set{token_set}
	marks_active := Active_Set{mark_set}
	spans_active := Active_Set{span_set}
	pos: uint
	next_event := 0
	for pos < length {
		for next_event < len(events) && events[next_event].pos <= pos {
			event := events[next_event]
			next_event += 1
			if event.ordinal == SPLIT_ONLY {
				continue
			}
			ordinal := event.ordinal
			set: ^Active_Set
			if ordinal < uint(ntok) {
				set = &tokens_active
			} else if ordinal < uint(ntok + nmark) {
				set = &marks_active
				ordinal -= uint(ntok)
			} else {
				set = &spans_active
				ordinal -= uint(ntok + nmark)
			}
			if event.open {
				active_insert(set, ordinal)
			} else {
				active_remove(set, ordinal)
			}
		}
		stop := length
		if next_event < len(events) && events[next_event].pos < stop {
			stop = events[next_event].pos
		}
		shown := sub_sat(display(e, stop), display(e, pos))
		if shown > 0 {
			style := style_at(styles, tokens_active.items[:], marks_active.items[:], spans_active.items[:])
			append(&runs, Text_Run{shown, style})
		}
		pos = stop
	}
	out, ok := exact_copy(runs[:], a)
	if !ok {
		return nil, .Out_Of_Memory
	}
	return out, .None
}

// ---------------------------------------------------------------------------
// Sizes

// size_ranges_for_segment converts validated source spans to exact display
// coordinates, in store order. A span is skipped unless its clipped endpoints
// are scalar boundaries and exact expansion boundaries.
size_ranges_for_segment :: proc(
	text: string,
	segment: R,
	e: Expanded_Tabs,
	spans: []r.Rich_Span,
	base: f32,
	a: A,
) -> (
	[]Size_Range,
	Error,
) {
	if !range_valid(segment, uint(len(text))) || !finite32(base) || !(base > 0) {
		return nil, .Invalid_Data
	}
	out, out_err := make([dynamic]Size_Range, 0, len(spans), a)
	if out_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(out)
	for span in spans {
		if !span.font_size.present || span.from >= span.to {
			continue
		}
		from, to := max(span.from, segment.from), min(span.to, segment.to)
		if from >= to || !is_scalar_boundary(text, from) || !is_scalar_boundary(text, to) {
			continue
		}
		shown_from, from_ok := display_exact(e, from - segment.from)
		if !from_ok {
			continue
		}
		shown_to, to_ok := display_exact(e, to - segment.from)
		if !to_ok {
			continue
		}
		append(&out, Size_Range{R{shown_from, shown_to}, effective_font_size(span.font_size, base)})
	}
	result, ok := exact_copy(out[:], a)
	if !ok {
		return nil, .Out_Of_Memory
	}
	return result, .None
}

// size_fragments partitions the display text at every distinct size endpoint;
// the last covering size wins and is clamped to [1, 400]. A malformed display
// range (reversed, out of bounds or inside a scalar) is Invalid_Data.
size_fragments :: proc(text: string, sizes: []Size_Range, base: f32, a: A) -> ([]Size_Range, Error) {
	if !finite32(base) || !(base > 0) {
		return nil, .Invalid_Data
	}
	length := uint(len(text))
	for size in sizes {
		if size.bytes.from > size.bytes.to || size.bytes.to > length {
			return nil, .Invalid_Data
		}
		if !is_scalar_boundary(text, size.bytes.from) || !is_scalar_boundary(text, size.bytes.to) {
			return nil, .Invalid_Data
		}
	}
	if length == 0 {
		return nil, .None
	}
	events, events_err := make([dynamic]Event, 0, 2 * len(sizes), a)
	if events_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(events)
	for size, i in sizes {
		push_interval_events(&events, size.bytes.from, size.bytes.to, true, uint(i))
	}
	slice.sort_by(events[:], event_less)
	active_items, active_err := make([dynamic]uint, 0, len(sizes), a)
	if active_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(active_items)
	out, out_err := make([dynamic]Size_Range, 0, len(events) + 1, a)
	if out_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(out)
	active := Active_Set{active_items}
	pos: uint
	next_event := 0
	for pos < length {
		for next_event < len(events) && events[next_event].pos <= pos {
			event := events[next_event]
			next_event += 1
			if event.ordinal == SPLIT_ONLY {
				continue
			}
			if event.open {
				active_insert(&active, event.ordinal)
			} else {
				active_remove(&active, event.ordinal)
			}
		}
		stop := length
		if next_event < len(events) && events[next_event].pos < stop {
			stop = events[next_event].pos
		}
		size := base
		if len(active.items) > 0 {
			size = effective_font_size({true, sizes[active.items[len(active.items) - 1]].size}, base)
		}
		append(&out, Size_Range{R{pos, stop}, size})
		pos = stop
	}
	result, ok := exact_copy(out[:], a)
	if !ok {
		return nil, .Out_Of_Memory
	}
	return result, .None
}

// clipped_runs keeps the part of each run inside `bytes`, preserving style.
// The cumulative lengths are checked; coverage shorter than `bytes.to` is
// Invalid_Data.
clipped_runs :: proc(runs: []Text_Run, bytes: R, a: A) -> ([]Text_Run, Error) {
	if bytes.from > bytes.to {
		return nil, .Invalid_Data
	}
	out, out_err := make([dynamic]Text_Run, 0, len(runs), a)
	if out_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(out)
	cursor: uint
	for run in runs {
		end, ok := add_checked(cursor, run.len)
		if !ok {
			return nil, .Overflow
		}
		from, to := max(cursor, bytes.from), min(end, bytes.to)
		if from < to {
			append(&out, Text_Run{to - from, run.style})
		}
		cursor = end
	}
	if cursor < bytes.to {
		return nil, .Invalid_Data
	}
	result, copied := exact_copy(out[:], a)
	if !copied {
		return nil, .Out_Of_Memory
	}
	return result, .None
}

// Largest line box needed by any size fragment overlapping the row.
row_height :: proc(row: R, fragments: []Size_Range, base, height: f32) -> f32 {
	result := height
	for fragment in fragments {
		if fragment.bytes.from < row.to && row.from < fragment.bytes.to {
			scaled := fragment.size * height / base
			if scaled > result {
				result = scaled
			}
		}
	}
	return result
}

alignment_offset :: proc(align: r.Block_Align, width, natural: f32) -> f32 {
	spare := nonneg32(width - natural)
	#partial switch align {
	case .Center:
		return spare / 2
	case .Right:
		return spare
	}
	return 0
}
