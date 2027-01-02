package rich_layout

// Wrapping, total-fit planning, justification maps and run splitting
// (sized_shape.rs wrap_breaks, row_map.rs, layout.rs split_runs). x values are
// row-relative until a procedure adds an origin.

import "core:slice"
import "core:unicode/utf8"
import jst "../justify"
import t "../typography"

// ---------------------------------------------------------------------------
// Greedy wrapping

// wrap_breaks plans greedy visual rows with trailing whitespace hanging
// outside the fit width. `break_after` holds the start byte of every
// whitespace scalar. The result starts at the first stop (an empty input
// gives [0]), ends at the terminal stop and advances by at least one stop.
wrap_breaks :: proc(stops: []Stop, break_after: []uint, width: f32, a: A, text := "") -> ([]uint, Error) {
	if len(stops) == 0 {
		out, ok := alloc_slice(uint, 1, a)
		if !ok {
			return nil, .Out_Of_Memory
		}
		return out, .None
	}
	sorted_after, copied, sorted_ok := sorted_boundaries(break_after, a)
	if !sorted_ok {
		return nil, .Out_Of_Memory
	}
	defer if copied {
		free_slice(sorted_after, a)
	}
	hang, hang_ok := alloc_slice(bool, len(stops), a)
	if !hang_ok {
		return nil, .Out_Of_Memory
	}
	defer free_slice(hang, a)
	for stop, i in stops {
		at := count_less(sorted_after, stop.offset)
		hang[i] = at < len(sorted_after) && sorted_after[at] == stop.offset
		if text != "" && hang[i] {
			r, _ := utf8.decode_rune_in_string(text[stop.offset:])
			hang[i] = t.breaking_space(r)
		}
	}
	breaks, breaks_err := make([dynamic]uint, 0, len(stops), a)
	if breaks_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(breaks)
	append(&breaks, stops[0].offset)
	start := 0
	settled: uint
	for start + 1 < len(stops) {
		index := start
		last_break := -1
		for index + 1 < len(stops) {
			if text != "" && index > start && t.line_may_start(text, stops[index].offset) {last_break = index}
			whitespace := hang[index]
			if !whitespace && stops[index + 1].x - stops[start].x > width {
				break
			}
			if whitespace && text == "" {
				last_break = index + 1
			}
			index += 1
		}
		end: int
		if index + 1 == len(stops) {
			end = index
		} else if last_break >= 0 {
			end = last_break
		} else {
			end = max(index, start + 1)
		}
		append(&breaks, stops[end].offset)
		offset := stops[end].offset
		if text != "" && last_break < 0 && offset >= settled && t.inside_word(text, offset) {
			word_end, moved := pull_tail(text, stops, breaks[:], width)
			settled = max(settled, word_end)
			if moved {end = stops_less(stops, breaks[len(breaks) - 1])}
		}
		start = end
	}
	out, ok := exact_copy(breaks[:], a)
	if !ok {
		return nil, .Out_Of_Memory
	}
	return out, .None
}

// Rebalance a short tail only if every affected row can still keep three stops.
@(private)
pull_tail :: proc(text: string, stops: []Stop, breaks: []uint, width: f32) -> (settled: uint, moved: bool) {
	cut := stops_less(stops, breaks[len(breaks) - 1])
	if cut == len(stops) || stops[cut].offset != breaks[len(breaks) - 1] {return 0, false}
	end, tail := cut, 0
	for end + 1 < len(stops) {
		offset := stops[end].offset
		after, _ := utf8.decode_rune_in_string(text[offset:])
		if t.breaking_space(after) || t.line_may_start(text, offset) {break}
		end += 1
		tail += 1
		if tail >= 3 {return 0, false}
	}
	limit := end
	first_move := len(breaks)
	for j := len(breaks) - 1; j >= 0; j -= 1 {
		index := stops_less(stops, breaks[j])
		if limit - index >= 3 {break}
		if j == 0 || !t.inside_word(text, breaks[j]) || limit < 3 {
			return stops[end].offset, false
		}
		want := limit - 3
		if stops[limit].x - stops[want].x > width {return stops[end].offset, false}
		limit, first_move = want, j
	}
	for j in first_move ..< len(breaks) {
		breaks[j] = stops[limit].offset
		limit += 3
	}
	return stops[end].offset, first_move < len(breaks)
}

// ---------------------------------------------------------------------------
// Total fit

@(private)
stop_x :: proc(stops: []Stop, offset: uint) -> f32 {
	index := stops_less(stops, offset)
	if index < len(stops) && stops[index].offset == offset {
		return stops[index].x
	}
	if len(stops) == 0 {
		return 0
	}
	return stops[max(index - 1, 0)].x
}

@(private)
justify_error :: proc(status: jst.Status) -> Error {
	#partial switch status {
	case .Allocation_Failed:
		return .Out_Of_Memory
	case .Overflow:
		return .Overflow
	}
	return .Invalid_Data
}

// plan_total_fit_rows returns (rows, true, None) when the paragraph is
// eligible and ../justify finds a feasible solution. Ineligibility (bad width,
// empty text, fewer than two stops or words, first strong RTL, a
// non-positive first gap, or an infeasible solve) is (nil, false, None);
// resource failures are errors.
plan_total_fit_rows :: proc(text: string, stops: []Stop, width: f32, a: A) -> ([]Total_Fit_Row, bool, Error) {
	if !t.valid_utf8(text) {
		return nil, false, .Invalid_Utf8
	}
	if !finite32(width) || width <= 1 || len(text) == 0 || len(stops) < 2 {
		return nil, false, .None
	}
	direction, found, status := t.direction_of(text)
	if status != .Ok {
		return nil, false, .Invalid_Utf8
	}
	if found && direction == .Rtl {
		return nil, false, .None
	}

	word_count := 0
	in_word := false
	index := 0
	for index < len(text) {
		ch, size := utf8.decode_rune_in_string(text[index:])
		if t.is_white_space(ch) {
			in_word = false
		} else if !in_word {
			in_word = true
			word_count += 1
		}
		index += size
	}
	if word_count < 2 {
		return nil, false, .None
	}
	words, words_ok := alloc_slice(R, word_count, a)
	if !words_ok {
		return nil, false, .Out_Of_Memory
	}
	defer free_slice(words, a)
	word := 0
	word_start := -1
	index = 0
	for index < len(text) {
		ch, size := utf8.decode_rune_in_string(text[index:])
		if t.is_white_space(ch) {
			if word_start >= 0 {
				words[word] = R{uint(word_start), uint(index)}
				word += 1
				word_start = -1
			}
		} else if word_start < 0 {
			word_start = index
		}
		index += size
	}
	if word_start >= 0 {
		words[word] = R{uint(word_start), uint(len(text))}
	}

	first_gap := f64(nonneg32(stop_x(stops, words[1].from) - stop_x(stops, words[0].to)))
	if !(first_gap > 0) || first_gap > max(f64) {
		return nil, false, .None
	}
	para: jst.Paragraph
	jst.init(&para, first_gap, a)
	defer jst.destroy(&para)
	for item, i in words {
		if i > 0 {
			gap_width := f64(nonneg32(stop_x(stops, item.from) - stop_x(stops, words[i - 1].to)))
			if st := jst.push_gap(&para, gap_width, 1); st != .Ok {
				return nil, false, justify_error(st)
			}
		}
		text_word := text[item.from:item.to]
		width_word := f64(nonneg32(stop_x(stops, item.to) - stop_x(stops, item.from)))
		chars := f64(0)
		scan := 0
		for scan < len(text_word) {
			_, step := utf8.decode_rune_in_string(text_word[scan:])
			scan += step
			chars += 1
		}
		if st := jst.push_word(&para, width_word, chars, 0); st != .Ok {
			return nil, false, justify_error(st)
		}
		trimmed := len(text_word)
		for trimmed > 0 {
			ch, step := utf8.decode_last_rune_in_string(text_word[:trimmed])
			if !jst.is_hanging_punctuation(ch) {
				break
			}
			trimmed -= step
		}
		if trimmed < len(text_word) {
			punct_start := item.from + uint(trimmed)
			hang := f64(nonneg32(stop_x(stops, item.to) - stop_x(stops, punct_start)))
			hang = min(hang, width_word)
			if st := jst.set_end_hang(&para, i, hang); st != .Ok {
				return nil, false, justify_error(st)
			}
		}
	}
	measure := [1]f64{f64(width)}
	layout, solve_status := jst.solve(&para, measure[:], jst.word_spacing_only(), a)
	if solve_status != .Ok {
		if solve_status == .Allocation_Failed {
			return nil, false, .Out_Of_Memory
		}
		if solve_status == .Overflow {
			return nil, false, .Overflow
		}
		return nil, false, .None
	}
	if len(layout.lines) == 0 {
		return nil, false, .None
	}
	defer delete(layout.lines, a)
	rows, rows_ok := alloc_slice(Total_Fit_Row, len(layout.lines), a)
	if !rows_ok {
		return nil, false, .Out_Of_Memory
	}
	row_start: uint
	for line, i in layout.lines {
		row_end := uint(len(text))
		if i + 1 != len(layout.lines) {
			if line.end < 0 || line.end >= len(words) {
				free_slice(rows, a)
				return nil, false, .None
			}
			row_end = words[line.end].from
		}
		spacing := f32(0)
		if !line.last {
			spacing = f32(line.word_spacing)
		}
		rows[i] = Total_Fit_Row{R{row_start, row_end}, spacing}
		row_start = row_end
	}
	return rows, true, .None
}

// ---------------------------------------------------------------------------
// Justification maps

// justify_row distributes S = floor(max(0, width - natural)) over the gaps:
// the k gaps before a byte add k*(S div g) + min(k, S mod g). Disabled rows,
// gapless rows and overflowing rows are the identity.
justify_row :: proc(stops: []Stop, gaps: []uint, natural, width: f32, enabled: bool, a: A) -> (Row_X_Map, Error) {
	out, ok := alloc_slice(Stop, len(stops), a)
	if !ok {
		return {}, .Out_Of_Memory
	}
	slack: uint
	if enabled && len(gaps) > 0 {
		slack = sat_uint(floor32(nonneg32(width - natural)))
	}
	gap_total := uint(len(gaps))
	for stop, i in stops {
		extra: uint
		if slack > 0 && gap_total > 0 {
			passed := uint(count_less(gaps, stop.offset))
			extra = passed * (slack / gap_total) + min(passed, slack % gap_total)
		}
		out[i] = Stop{stop.offset, stop.x + f32(extra)}
	}
	return Row_X_Map{out}, .None
}

// justify_row_with_spacing adds k*spacing for the k gaps before each byte and
// clamps x at zero. No gaps or |spacing| < 1e-4 is the identity.
justify_row_with_spacing :: proc(stops: []Stop, gaps: []uint, spacing: f32, a: A) -> (Row_X_Map, Error) {
	out, ok := alloc_slice(Stop, len(stops), a)
	if !ok {
		return {}, .Out_Of_Memory
	}
	identity := len(gaps) == 0 || abs(spacing) < 1e-4
	for stop, i in stops {
		if identity {
			out[i] = stop
			continue
		}
		passed := count_less(gaps, stop.offset)
		out[i] = Stop{stop.offset, nonneg32(stop.x + f32(passed) * spacing)}
	}
	return Row_X_Map{out}, .None
}

row_map_destroy :: proc(m: ^Row_X_Map, a: A) {
	free_slice(m.stops, a)
	m^ = {}
}

// x_for_byte uses the last stop at or before the byte, else the first stop.
x_for_byte :: proc(m: Row_X_Map, offset: uint) -> f32 {
	return x_for_stops(m.stops, offset)
}

@(private)
x_for_stops :: proc(stops: []Stop, offset: uint) -> f32 {
	if len(stops) == 0 {
		return 0
	}
	at := stops_le(stops, offset)
	return stops[max(at - 1, 0)].x
}

// lifetime: hint is owned by the current row and tracks stops.
@(private)
x_hinted :: #force_inline proc(stops: []Stop, offset: uint, hint: ^int, $ceil: bool) -> f32 {
	if len(stops) == 0 {return 0}
	when ceil {
		at := hinted_search(stops, offset, hint, stop_key, stops_less, false)
		return stops[min(at, len(stops) - 1)].x
	} else {
		at := hinted_search(stops, offset, hint, stop_key, stops_le, true)
		return stops[max(at - 1, 0)].x
	}
}

// byte_for_x is the stop nearest by absolute distance; the first stop wins a tie.
byte_for_x :: proc(m: Row_X_Map, x: f32) -> uint {
	if len(m.stops) == 0 {
		return 0
	}
	best_index := 0
	best := max(f32)
	found := false
	for stop, i in m.stops {
		distance := abs(stop.x - x)
		if distance != distance {
			distance = max(f32)
		}
		if !found || distance < best {
			best = distance
			best_index = i
			found = true
		}
	}
	return m.stops[best_index].offset
}

// ---------------------------------------------------------------------------
// Runs

// split_runs_into appends the non-whitespace runs of `text`, cut before each
// boundary in `sorted` (ascending absolute offsets).
@(private)
split_runs_into :: proc(text: string, start: uint, sorted: []uint, out: ^[dynamic]R) -> bool {
	open := false
	run_start: uint
	index := 0
	for index < len(text) {
		ch, size := utf8.decode_rune_in_string(text[index:])
		absolute := start + uint(index)
		space := t.is_white_space(ch)
		at := count_less(sorted, absolute)
		cut := at < len(sorted) && sorted[at] == absolute
		if (space || cut) && open {
			if !push(out, R{run_start, absolute}) {
				return false
			}
			open = false
		}
		if !space && !open {
			open = true
			run_start = absolute
		}
		index += size
	}
	if open {
		return push(out, R{run_start, start + uint(len(text))})
	}
	return true
}

// sorted_boundaries returns `values` itself when ascending, else a sorted
// copy owned by the caller (free it with free_slice when `copied` is true).
@(private)
sorted_boundaries :: proc(values: []uint, a: A) -> (sorted: []uint, copied: bool, ok: bool) {
	if is_sorted_uint(values) {
		return values, false, true
	}
	dup, dup_ok := exact_copy(values, a)
	if !dup_ok {
		return nil, false, false
	}
	slice.sort(dup)
	return dup, true, true
}

// split_runs excludes Unicode whitespace and cuts before `boundaries`.
split_runs :: proc(text: string, start: uint, boundaries: []uint, a: A) -> ([]R, Error) {
	if !t.valid_utf8(text) {
		return nil, .Invalid_Utf8
	}
	if _, fits := add_checked(start, uint(len(text))); !fits {
		return nil, .Overflow
	}
	sorted, copied, sorted_ok := sorted_boundaries(boundaries, a)
	if !sorted_ok {
		return nil, .Out_Of_Memory
	}
	defer if copied {
		free_slice(sorted, a)
	}
	out, out_err := make([dynamic]R, 0, 0, a)
	if out_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(out)
	if !split_runs_into(text, start, sorted, &out) {
		return nil, .Out_Of_Memory
	}
	result, ok := exact_copy(out[:], a)
	if !ok {
		return nil, .Out_Of_Memory
	}
	return result, .None
}
