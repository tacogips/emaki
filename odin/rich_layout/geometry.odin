package rich_layout

// Shared row geometry for painting, selection, IME and lasso
// (row_geometry.rs). The pure procedure builds exact arrays; the planner uses
// the same emitter over its own slabs so both observe one set of rules.

import "core:slice"
import "core:unicode/utf8"
import r "../rich"

// Measured glyph and caret data of one native row (display bytes are local to
// the segment). Plain data, filled by native_row and read by the geometry.
@(private)
Row_Glyph :: struct {
	id:       u16,
	face:     u32,
	from, to: uint, // display bytes of the covering cluster
	x, y:     f32, // CTRun position relative to the row pen origin (y up)
	adv_x:    f32,
	adv_y:    f32,
	rtl:      bool,
	run:      u32,
}

@(private)
Row_Stop :: struct {
	offset:             uint, // display byte
	primary, secondary: f32,
	has_secondary:      bool,
}

// Row_Run is one CTRun of the row: its glyphs are row.glyphs[first:last] in
// visual (left to right) order. from/to is the union of the display clusters
// and left/right the union of the glyph boxes. A monotone run has display
// ranges that never move backwards (LTR) or forwards (RTL) along the glyphs,
// so the glyphs overlapping a display range are contiguous.
@(private)
Row_Run :: struct {
	first, last: int,
	from, to:    uint,
	left, right: f32,
	rtl:         bool,
	monotone:    bool,
}

// Run_Key orders the runs of a row logically (CTRuns partition the row text).
@(private)
Run_Key :: struct {
	from:  uint,
	index: int,
}

@(private)
run_key_less :: proc(lhs, rhs: Run_Key) -> bool {
	if lhs.from != rhs.from {
		return lhs.from < rhs.from
	}
	return lhs.index < rhs.index
}

@(private)
Native_Row :: struct {
	glyphs:                          [dynamic]Row_Glyph,
	stops:                           [dynamic]Row_Stop,
	runs:                            [dynamic]Row_Run,
	order:                           [dynamic]Run_Key,
	ascent, descent, leading, width: f32,
	has_rtl:                         bool,
}

// Destination arrays of geometry_emit. The planner points them at its slabs
// and supplies the measured row; the pure procedure leaves `native` nil, which
// keeps the Rust scalar mapping exactly.
@(private)
Geometry_Out :: struct {
	piece_xs: ^[dynamic]Stop,
	runs:     ^[dynamic]Geom_Run,
	stops:    ^[dynamic]Ime_Stop,
	glyphs:   ^[dynamic]Ime_Glyph,
	starts:   ^[dynamic]uint,
	ranges:   ^[dynamic]R,
	native:   ^Native_Row,
}

@(private)
Glyph_Bound :: enum u8 {
	To_After,
	From_At_Least,
	From_Before,
	To_At_Most,
}

@(private)
glyph_bound_holds :: proc(glyph: Row_Glyph, kind: Glyph_Bound, bound: uint) -> bool {
	switch kind {
	case .To_After:
		return glyph.to > bound
	case .From_At_Least:
		return glyph.from >= bound
	case .From_Before:
		return glyph.from < bound
	case .To_At_Most:
		return glyph.to <= bound
	}
	return false
}

// First index of `glyphs` for which the predicate holds; the predicate must be
// false then true along a monotone run.
@(private)
glyph_partition :: proc(glyphs: []Row_Glyph, kind: Glyph_Bound, bound: uint) -> int {
	lo, hi := 0, len(glyphs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if glyph_bound_holds(glyphs[mid], kind, bound) {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	return lo
}

// run_extent is the horizontal extent (row-relative, native points) of the
// glyphs of one CTRun whose cluster overlaps display [from, to). It never
// mixes glyphs of different runs, so it is valid across a bidi boundary.
@(private)
run_extent :: proc(row: ^Native_Row, run: Row_Run, from, to: uint) -> (left, right: f32, found: bool) {
	glyphs := row.glyphs[run.first:run.last]
	lo, hi := 0, len(glyphs)
	if run.monotone {
		if run.rtl {
			lo = glyph_partition(glyphs, .From_Before, to)
			hi = glyph_partition(glyphs, .To_At_Most, from)
		} else {
			lo = glyph_partition(glyphs, .To_After, from)
			hi = glyph_partition(glyphs, .From_At_Least, to)
		}
	}
	left, right = max(f32), -max(f32)
	for index in lo ..< max(lo, hi) {
		glyph := glyphs[index]
		if glyph.from < to && from < glyph.to {
			left = min(left, min(glyph.x, glyph.x + glyph.adv_x))
			right = max(right, max(glyph.x, glyph.x + glyph.adv_x))
			found = true
		}
	}
	return left, right, found
}

// Position in row.order of the first run whose display end is after `offset`.
@(private)
first_run_ending_after :: proc(row: ^Native_Row, offset: uint) -> int {
	lo, hi := 0, len(row.order)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if row.runs[row.order[mid].index].to > offset {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	return lo
}

// push_run_rects appends one rectangle per CTRun overlapping display range
// `shown`, in logical run order, from that run's own glyph extent. Used for
// every range of a row with RTL runs, so two carets across a bidi boundary are
// never subtracted.
@(private)
push_run_rects :: proc(rects: ^[dynamic]Rect, row: ^Native_Row, shown: R, origin_x, row_y, height: f32) -> bool {
	at := first_run_ending_after(row, shown.from)
	for at < len(row.order) {
		run := row.runs[row.order[at].index]
		if run.from >= shown.to {
			break
		}
		at += 1
		left, right, found := run_extent(row, run, shown.from, shown.to)
		if found && !push(rects, Rect{origin_x + left, row_y, right - left, height}) {
			return false
		}
	}
	return true
}

// bidi_glyph_extent is the extent of the cluster holding the leading scalar of
// display [from, to), from its own CTRun.
@(private)
bidi_glyph_extent :: proc(row: ^Native_Row, from, to: uint) -> (left, right: f32, found: bool) {
	at := first_run_ending_after(row, from)
	if at >= len(row.order) {
		return 0, 0, false
	}
	run := row.runs[row.order[at].index]
	if run.from >= to {
		return 0, 0, false
	}
	return run_extent(row, run, from, to)
}

// Cluster end: the x of the first stop at or after `offset` (the last stop
// when none follows), so a scalar inside an indivisible cluster spans it.
@(private)
x_for_stops_ceil :: proc(stops: []Stop, offset: uint) -> f32 {
	if len(stops) == 0 {
		return 0
	}
	at := min(stops_less(stops, offset), len(stops) - 1)
	return stops[at].x
}

@(private)
is_composing :: proc(input: Row_Input, bytes: R) -> bool {
	if !input.composition.present {
		return false
	}
	mark := input.composition.value
	return mark.from <= mark.to && mark.from < bytes.to && bytes.from < mark.to
}

// emit_bidi_runs splits one logical run at CTRun (direction and font) changes
// and boxes each part by its own glyph extent, in logical order.
@(private)
emit_bidi_runs :: proc(input: Row_Input, out: Geometry_Out, bytes: R, origin: i32, rect: IRect) -> bool {
	row := out.native
	from := display(input.expanded, sub_sat(bytes.from, input.line_start))
	to := display(input.expanded, sub_sat(bytes.to, input.line_start))
	at := first_run_ending_after(row, from)
	for at < len(row.order) {
		run := row.runs[row.order[at].index]
		if run.from >= to {
			break
		}
		at += 1
		left, right, found := run_extent(row, run, from, to)
		if !found {
			continue
		}
		part := bytes
		if part_from := max(from, run.from); part_from != from {
			part.from = add_sat(input.line_start, source(input.expanded, part_from))
		}
		if part_to := min(to, run.to); part_to != to {
			part.to = add_sat(input.line_start, source(input.expanded, part_to))
		}
		box := IRect{add_i32(origin, sat_i32(floor32(left))), rect.y, max(sat_i32(floor32(right - left)), 1), rect.h}
		if !push(out.runs, Geom_Run{part, box, is_composing(input, part)}) {
			return false
		}
	}
	return true
}

@(private)
Geometry_Scalars :: struct {
	rect:      IRect,
	selection: r.Opt([2]f32),
	caret_x:   r.Opt(f32),
}

// geometry_emit is build_row_geometry over caller-owned arrays. It assumes
// ascending `input.boundaries` and `input.marker_edges`. Only the window of the
// expansion table that overlaps the row is visited, so rows of one long
// segment never rescan each other.
@(private)
geometry_emit :: proc(input: Row_Input, stops: []Stop, out: Geometry_Out) -> (scalars: Geometry_Scalars, ok: bool) {
	range := input.display_range
	local := R{source(input.expanded, range.from), source(input.expanded, range.to)}
	local_text := ""
	if local.from <= local.to && local.to <= uint(len(input.source)) {
		if is_scalar_boundary(input.source, local.from) && is_scalar_boundary(input.source, local.to) {
			local_text = input.source[local.from:local.to]
		}
	}
	origin := sat_i32(input.origin_x)
	rect := IRect{origin, sat_i32(floor32(input.row_y)), sat_i32(input.row_width), max(sat_i32(floor32(input.row_height)), 1)}
	scalars.rect = rect

	// Piece starts: row start, interior ends of gap scalars, interior fragment edges.
	good := push(out.starts, range.from)
	expanded_text := input.expanded.text
	for gap in input.gaps {
		if good && gap < uint(len(expanded_text)) && is_scalar_boundary(expanded_text, gap) {
			_, size := utf8.decode_rune_in_string(expanded_text[gap:])
			end := gap + uint(size)
			if end < range.to {
				good = push(out.starts, end)
			}
		}
	}
	for edge in input.fragment_edges {
		if good && range.from < edge && edge < range.to {
			good = push(out.starts, edge)
		}
	}
	if !good {
		return scalars, false
	}
	slice.sort(out.starts[:])
	unique := 0
	for i in 0 ..< len(out.starts) {
		if unique > 0 && out.starts[unique - 1] == out.starts[i] {
			continue
		}
		out.starts[unique] = out.starts[i]
		unique += 1
	}
	resize(out.starts, unique)
	for start_offset in out.starts {
		good = good && push(out.piece_xs, Stop{start_offset, x_for_stops(stops, start_offset)})
	}

	clear(out.ranges)
	absolute_from := add_sat(input.line_start, local.from)
	cuts_lo := count_less(input.boundaries, absolute_from)
	cuts_hi := count_le(input.boundaries, add_sat(input.line_start, local.to))
	good = good && split_runs_into(local_text, absolute_from, input.boundaries[cuts_lo:cuts_hi], out.ranges)
	bidi := out.native != nil && out.native.has_rtl
	for bytes in out.ranges {
		if bidi {
			// Rows with RTL runs box each CTRun part by its own glyph extent;
			// carets of unrelated visual runs are never subtracted.
			good = good && emit_bidi_runs(input, out, bytes, origin, rect)
			continue
		}
		left := x_for_stops(stops, display(input.expanded, sub_sat(bytes.from, input.line_start)))
		right := x_for_stops(stops, display(input.expanded, sub_sat(bytes.to, input.line_start)))
		run_rect := IRect {
			add_i32(origin, sat_i32(floor32(left))),
			rect.y,
			max(sat_i32(floor32(right - left)), 1),
			rect.h,
		}
		good = good && push(out.runs, Geom_Run{bytes, run_rect, is_composing(input, bytes)})
	}

	if input.expanded.identity {
		txt := input.expanded.text
		cur := identity_floor_utf8(txt, range.from)
		for good && cur < uint(len(txt)) && cur < range.to {
			b0 := txt[cur]
			sz := uint(1)
			if b0 >= 0xF0 {
				sz = 4
			} else if b0 >= 0xE0 {
				sz = 3
			} else if b0 >= 0xC0 {
				sz = 2
			}
			nxt := min(cur + sz, uint(len(txt)))
			absolute := add_sat(input.line_start, cur)
			if cur >= range.from {
				at := count_less(input.marker_edges, absolute)
				is_edge := at < len(input.marker_edges) && input.marker_edges[at] == absolute
				if !is_edge {
					stop_x := add_i32(origin, sat_i32(floor32(x_for_stops(stops, cur))))
					good = push(out.stops, Ime_Stop{absolute, stop_x})
				}
			}
			glyph_from, glyph_to := max(cur, range.from), min(nxt, range.to)
			if good && glyph_from < glyph_to {
				x0, x1 := x_for_stops(stops, glyph_from), x_for_stops(stops, glyph_to)
				if out.native != nil {
					x1 = x_for_stops_ceil(stops, glyph_to)
					if bidi {
						if left, right, found := bidi_glyph_extent(out.native, glyph_from, glyph_to); found {
							x0, x1 = left, right
						}
					}
				}
				glyph := Ime_Glyph {
					R{absolute, add_sat(input.line_start, nxt)},
					add_i32(origin, sat_i32(floor32(x0))),
					add_i32(origin, sat_i32(floor32(x1))),
				}
				good = push(out.glyphs, glyph)
			}
			cur = nxt
		}
	} else {
		bounds := input.expanded.boundaries
		first := max(boundary_display_le(bounds, range.from) - 1, 0)
		for index := first; good && index + 1 < len(bounds); index += 1 {
			before, after := bounds[index], bounds[index + 1]
			if before.display >= range.to {
				break
			}
			absolute := add_sat(input.line_start, before.source)
			if before.display >= range.from {
				at := count_less(input.marker_edges, absolute)
				is_edge := at < len(input.marker_edges) && input.marker_edges[at] == absolute
				if !is_edge {
					stop_x := add_i32(origin, sat_i32(floor32(x_for_stops(stops, before.display))))
					good = push(out.stops, Ime_Stop{absolute, stop_x})
				}
			}
			glyph_from, glyph_to := max(before.display, range.from), min(after.display, range.to)
			if good && glyph_from < glyph_to {
				x0, x1 := x_for_stops(stops, glyph_from), x_for_stops(stops, glyph_to)
				if out.native != nil {
					// Measured rows: every scalar of an indivisible cluster spans the
					// whole cluster; bidi rows take the extent of the scalar's own CTRun.
					x1 = x_for_stops_ceil(stops, glyph_to)
					if bidi {
						if left, right, found := bidi_glyph_extent(out.native, glyph_from, glyph_to); found {
							x0, x1 = left, right
						}
					}
				}
				glyph := Ime_Glyph {
					R{absolute, add_sat(input.line_start, after.source)},
					add_i32(origin, sat_i32(floor32(x0))),
					add_i32(origin, sat_i32(floor32(x1))),
				}
				good = push(out.glyphs, glyph)
			}
		}
	}
	if good && input.last_row {
		absolute := add_sat(input.line_start, uint(len(input.source)))
		at := count_less(input.marker_edges, absolute)
		is_edge := at < len(input.marker_edges) && input.marker_edges[at] == absolute
		if !is_edge {
			stop_x := add_i32(origin, sat_i32(floor32(x_for_stops(stops, range.to))))
			good = push(out.stops, Ime_Stop{absolute, stop_x})
		}
	}
	if shown, has := display_range_for_row(input.expanded, input.line_start, input.selection, range); has {
		scalars.selection = r.Opt([2]f32){true, [2]f32{x_for_stops(stops, shown.from), x_for_stops(stops, shown.to)}}
	}
	if input.caret.present {
		if shown, has := caret_in_row(input.expanded, input.line_start, input.caret.value, range, input.last_row); has {
			scalars.caret_x = r.Opt(f32){true, x_for_stops(stops, shown)}
		}
	}
	return scalars, good
}

row_geometry_destroy :: proc(g: ^Row_Geometry, a: A) {
	free_slice(g.xmap.stops, a)
	free_slice(g.piece_xs, a)
	free_slice(g.runs, a)
	free_slice(g.ime.stops, a)
	free_slice(g.ime.glyphs, a)
	g^ = {}
}

// build_row_geometry computes the shared geometry of one visual row: piece
// starts, runs, IME stops and glyphs, selection and caret x. The xmap is
// copied and every slice is independent of the inputs and of each other.
build_row_geometry :: proc(input: Row_Input, m: Row_X_Map, a: A) -> (Row_Geometry, Error) {
	edges, edges_copied, edges_ok := sorted_boundaries(input.marker_edges, a)
	if !edges_ok {
		return {}, .Out_Of_Memory
	}
	defer if edges_copied {
		free_slice(edges, a)
	}
	cuts, cuts_copied, cuts_ok := sorted_boundaries(input.boundaries, a)
	if !cuts_ok {
		return {}, .Out_Of_Memory
	}
	defer if cuts_copied {
		free_slice(cuts, a)
	}
	prepared := input
	prepared.marker_edges = edges
	prepared.boundaries = cuts

	piece_xs := make([dynamic]Stop, 0, 0, a)
	runs := make([dynamic]Geom_Run, 0, 0, a)
	ime_stops := make([dynamic]Ime_Stop, 0, 0, a)
	ime_glyphs := make([dynamic]Ime_Glyph, 0, 0, a)
	starts := make([dynamic]uint, 0, 0, a)
	ranges := make([dynamic]R, 0, 0, a)
	defer {
		delete(piece_xs)
		delete(runs)
		delete(ime_stops)
		delete(ime_glyphs)
		delete(starts)
		delete(ranges)
	}
	sink := Geometry_Out{&piece_xs, &runs, &ime_stops, &ime_glyphs, &starts, &ranges, nil}
	scalars, emitted := geometry_emit(prepared, m.stops, sink)
	if !emitted {
		return {}, .Out_Of_Memory
	}
	result: Row_Geometry
	copied := true
	result.xmap.stops, copied = exact_copy(m.stops, a)
	if copied {
		result.piece_xs, copied = exact_copy(piece_xs[:], a)
	}
	if copied {
		result.runs, copied = exact_copy(runs[:], a)
	}
	if copied {
		result.ime.stops, copied = exact_copy(ime_stops[:], a)
	}
	if copied {
		result.ime.glyphs, copied = exact_copy(ime_glyphs[:], a)
	}
	if !copied {
		row_geometry_destroy(&result, a)
		return {}, .Out_Of_Memory
	}
	result.ime.rect = scalars.rect
	result.selection = scalars.selection
	result.caret_x = scalars.caret_x
	return result, .None
}
