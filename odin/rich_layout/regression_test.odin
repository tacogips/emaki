#+test
package rich_layout

// Round 2 regression and coverage tests for the pure layer: empty and reversed
// range splitting, size conversion, row maps, total fit, row geometry (justified
// and natural, marker suppression, cut runs), clipping and targets. Expected
// values are derived from the Rust sources (text_rows.rs, sized_shape.rs,
// row_map.rs, row_geometry.rs, layout.rs), not from the Odin code.

import "core:testing"
import h "../highlight"
import r "../rich"

// ---- Finding 4: empty and reversed ranges still cut runs and fragments -------

@(test)
empty_size_range_splits_fragments :: proc(t: ^testing.T) {
	a := context.allocator
	out, err := size_fragments("ab", []Size_Range{{R{1, 1}, 20}}, 16, a)
	defer free_slice(out, a)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(out), 2)
	if len(out) == 2 {
		testing.expect_value(t, out[0], Size_Range{R{0, 1}, 16})
		testing.expect_value(t, out[1], Size_Range{R{1, 2}, 16})
	}
	// Empty ranges at the ends cut nothing.
	edge, edge_err := size_fragments("ab", []Size_Range{{R{0, 0}, 20}, {R{2, 2}, 20}}, 16, a)
	defer free_slice(edge, a)
	testing.expect_value(t, edge_err, Error.None)
	testing.expect_value(t, len(edge), 1)
	// Reversed and mid-scalar ranges are malformed.
	_, reversed := size_fragments("ab", []Size_Range{{R{2, 1}, 20}}, 16, a)
	testing.expect_value(t, reversed, Error.Invalid_Data)
	_, interior := size_fragments("A猫B", []Size_Range{{R{2, 3}, 20}}, 16, a)
	testing.expect_value(t, interior, Error.Invalid_Data)
	_, outside := size_fragments("ab", []Size_Range{{R{0, 9}, 20}}, 16, a)
	testing.expect_value(t, outside, Error.Invalid_Data)
}

@(test)
overlapping_sizes_last_covering_wins :: proc(t: ^testing.T) {
	a := context.allocator
	sizes := []Size_Range{{R{0, 2}, 20}, {R{1, 3}, 30}}
	out, err := size_fragments("abc", sizes, 16, a)
	defer free_slice(out, a)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(out), 3)
	if len(out) == 3 {
		testing.expect_value(t, out[0], Size_Range{R{0, 1}, 20})
		testing.expect_value(t, out[1], Size_Range{R{1, 2}, 30})
		testing.expect_value(t, out[2], Size_Range{R{2, 3}, 30})
	}
}

@(test)
empty_and_reversed_style_ranges_still_cut_runs :: proc(t: ^testing.T) {
	a := context.allocator
	e, err := expand_tabs("ab", a)
	defer expanded_destroy(&e, a)
	testing.expect_value(t, err, Error.None)
	base := Style {
		weight = WEIGHT_NORMAL,
		color  = Color{0, 0, 0, 1},
	}
	empty_span := []r.Rich_Span{{from = 1, to = 1}}
	runs, run_err := colored_runs(e, 0, Styles{base, nil, {}, nil, nil, empty_span}, a)
	defer free_slice(runs, a)
	testing.expect_value(t, run_err, Error.None)
	testing.expect_value(t, len(runs), 2)
	if len(runs) == 2 {
		testing.expect_value(t, runs[0].len, uint(1))
		testing.expect_value(t, runs[1].len, uint(1))
		testing.expect_value(t, runs[0].style, runs[1].style) // equal neighbours stay separate
	}
	reversed_span := []r.Rich_Span{{from = 2, to = 1}}
	reversed, reversed_err := colored_runs(e, 0, Styles{base, nil, {}, nil, nil, reversed_span}, a)
	defer free_slice(reversed, a)
	testing.expect_value(t, reversed_err, Error.None)
	testing.expect_value(t, len(reversed), 2)
	tokens := []h.Line_Token{{from = 1, to = 1}}
	by_token, token_err := colored_runs(e, 0, Styles{base, nil, {}, tokens, nil, nil}, a)
	defer free_slice(by_token, a)
	testing.expect_value(t, token_err, Error.None)
	testing.expect_value(t, len(by_token), 2)
	// Endpoints beyond the text clamp onto its ends and cut nothing.
	far := []r.Rich_Span{{from = 5, to = 9}}
	whole, whole_err := colored_runs(e, 0, Styles{base, nil, {}, nil, nil, far}, a)
	defer free_slice(whole, a)
	testing.expect_value(t, whole_err, Error.None)
	testing.expect_value(t, len(whole), 1)
}

// ---- size_ranges_for_segment -------------------------------------------------

@(test)
size_ranges_skip_interior_and_clamp :: proc(t: ^testing.T) {
	a := context.allocator
	text := "A猫B"
	e, err := expand_tabs(text, a)
	defer expanded_destroy(&e, a)
	testing.expect_value(t, err, Error.None)
	spans := []r.Rich_Span {
		{from = 2, to = 3, font_size = r.Opt(f32){true, 20}}, // inside 猫: skipped
		{from = 1, to = 4, font_size = r.Opt(f32){true, 800}}, // clamped to 400
		{from = 0, to = 1, font_size = r.Opt(f32){true, 0.1}}, // clamped to 1
		{from = 0, to = 5}, // no size
		{from = 3, to = 3, font_size = r.Opt(f32){true, 20}}, // empty
	}
	out, size_err := size_ranges_for_segment(text, R{0, uint(len(text))}, e, spans, 16, a)
	defer free_slice(out, a)
	testing.expect_value(t, size_err, Error.None)
	testing.expect_value(t, len(out), 2)
	if len(out) == 2 {
		testing.expect_value(t, out[0], Size_Range{R{1, 4}, 400})
		testing.expect_value(t, out[1], Size_Range{R{0, 1}, 1})
	}
	_, bad := size_ranges_for_segment(text, R{0, 99}, e, spans, 16, a)
	testing.expect_value(t, bad, Error.Invalid_Data)
	_, zero := size_ranges_for_segment(text, R{0, 5}, e, spans, 0, a)
	testing.expect_value(t, zero, Error.Invalid_Data)
}

@(test)
size_range_after_tab_maps_to_expanded_columns :: proc(t: ^testing.T) {
	a := context.allocator
	text := "\tX"
	e, err := expand_tabs(text, a)
	defer expanded_destroy(&e, a)
	testing.expect_value(t, err, Error.None)
	spans := []r.Rich_Span{{from = 1, to = 2, font_size = r.Opt(f32){true, 20}}}
	out, size_err := size_ranges_for_segment(text, R{0, 2}, e, spans, 16, a)
	defer free_slice(out, a)
	testing.expect_value(t, size_err, Error.None)
	testing.expect_value(t, len(out), 1)
	if len(out) == 1 {
		testing.expect_value(t, out[0].bytes, R{4, 5})
	}
	// A segment that starts later rebases the span.
	later, later_err := size_ranges_for_segment("a\tX", R{1, 3}, e, []r.Rich_Span{{from = 2, to = 3, font_size = r.Opt(f32){true, 20}}}, 16, a)
	defer free_slice(later, a)
	testing.expect_value(t, later_err, Error.None)
	testing.expect_value(t, len(later), 1)
	if len(later) == 1 {
		testing.expect_value(t, later[0].bytes, R{4, 5})
	}
}

// ---- row_map ------------------------------------------------------------------

@(test)
remainder_distributes_across_gaps :: proc(t: ^testing.T) {
	a := context.allocator
	stops := stops_of([]f32{0, 10, 20, 30, 40})
	defer delete(stops)
	gaps := []uint{0, 1, 2}
	m, err := justify_row(stops, gaps, 40, 47, true, a) // S = 7 over 3 gaps
	defer row_map_destroy(&m, a)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, x_for_byte(m, 1), f32(13))
	testing.expect_value(t, x_for_byte(m, 2), f32(25))
	testing.expect_value(t, x_for_byte(m, 3), f32(37))
	testing.expect_value(t, x_for_byte(m, 4), f32(47))
	// Overflowing rows and gapless rows are the identity.
	over, over_err := justify_row(stops, gaps, 40, 30, true, a)
	defer row_map_destroy(&over, a)
	testing.expect_value(t, over_err, Error.None)
	testing.expect_value(t, x_for_byte(over, 4), f32(40))
	none, none_err := justify_row(stops, nil, 40, 80, true, a)
	defer row_map_destroy(&none, a)
	testing.expect_value(t, none_err, Error.None)
	testing.expect_value(t, x_for_byte(none, 4), f32(40))
}

@(test)
explicit_spacing_shifts_and_clamps :: proc(t: ^testing.T) {
	a := context.allocator
	stops := stops_of([]f32{0, 10, 20, 30, 40})
	defer delete(stops)
	gaps := []uint{1}
	m, err := justify_row_with_spacing(stops, gaps, -2, a)
	defer row_map_destroy(&m, a)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, x_for_byte(m, 1), f32(10)) // no gap strictly before byte 1
	testing.expect_value(t, x_for_byte(m, 2), f32(18))
	testing.expect_value(t, x_for_byte(m, 4), f32(38))
	// x never goes below zero.
	tight := stops_of([]f32{0, 1})
	defer delete(tight)
	clamped, clamp_err := justify_row_with_spacing(tight, []uint{0}, -5, a)
	defer row_map_destroy(&clamped, a)
	testing.expect_value(t, clamp_err, Error.None)
	testing.expect_value(t, x_for_byte(clamped, 1), f32(0))
	// Tiny spacing and gapless rows are the identity; the result is a copy.
	tiny, tiny_err := justify_row_with_spacing(stops, gaps, 1e-5, a)
	defer row_map_destroy(&tiny, a)
	testing.expect_value(t, tiny_err, Error.None)
	testing.expect_value(t, x_for_byte(tiny, 4), f32(40))
	gapless, gapless_err := justify_row_with_spacing(stops, nil, 5, a)
	defer row_map_destroy(&gapless, a)
	testing.expect_value(t, gapless_err, Error.None)
	testing.expect_value(t, x_for_byte(gapless, 4), f32(40))
	testing.expect(t, raw_data(gapless.stops) != raw_data(stops))
}

// Mirrors the Rust total fit case. Ten unit stops per byte and width 140 force
// several rows that must start at zero, end at the text length, touch exactly
// and leave the last row unspaced.
@(test)
total_fit_plans_contiguous_rows_for_eligible_text :: proc(t: ^testing.T) {
	a := context.allocator
	text := "alpha beta gamma delta epsilon zeta"
	xs := make([]f32, len(text) + 1)
	defer delete(xs)
	for _, index in xs {
		xs[index] = f32(index) * 10
	}
	stops := stops_of(xs)
	defer delete(stops)
	rows, eligible, err := plan_total_fit_rows(text, stops, 140, a)
	defer delete(rows, a)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, eligible)
	if !eligible || len(rows) < 2 {
		testing.expect(t, len(rows) >= 2)
		return
	}
	testing.expect_value(t, rows[0].bytes.from, uint(0))
	testing.expect_value(t, rows[len(rows) - 1].bytes.to, uint(len(text)))
	testing.expect_value(t, rows[len(rows) - 1].word_spacing, f32(0))
	for index in 0 ..< len(rows) - 1 {
		testing.expect_value(t, rows[index].bytes.to, rows[index + 1].bytes.from)
	}
}

@(test)
total_fit_ineligible_cases_fall_back :: proc(t: ^testing.T) {
	a := context.allocator
	ten := stops_of([]f32{0, 10, 20, 30, 40, 50})
	defer delete(ten)
	rows, eligible, err := plan_total_fit_rows("aa bb", ten, 1, a) // width <= 1
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !eligible && rows == nil)
	_, negative, negative_err := plan_total_fit_rows("aa bb", ten, -5, a)
	testing.expect_value(t, negative_err, Error.None)
	testing.expect(t, !negative)
	_, single, single_err := plan_total_fit_rows("hello", ten, 100, a) // one word
	testing.expect_value(t, single_err, Error.None)
	testing.expect(t, !single)
	_, empty, empty_err := plan_total_fit_rows("", ten, 100, a)
	testing.expect_value(t, empty_err, Error.None)
	testing.expect(t, !empty)
	few := stops_of([]f32{0})
	defer delete(few)
	_, short, short_err := plan_total_fit_rows("aa bb", few, 100, a) // fewer than two stops
	testing.expect_value(t, short_err, Error.None)
	testing.expect(t, !short)
	flat := stops_of([]f32{0, 0, 0, 0, 0, 0})
	defer delete(flat)
	_, zero_gap, zero_err := plan_total_fit_rows("aa bb", flat, 100, a) // zero first gap
	testing.expect_value(t, zero_err, Error.None)
	testing.expect(t, !zero_gap)
	rtl := stops_of([]f32{0, 1, 2})
	defer delete(rtl)
	_, strong, strong_err := plan_total_fit_rows("שלום עולם", rtl, 100, a) // first strong RTL
	testing.expect_value(t, strong_err, Error.None)
	testing.expect(t, !strong)
	_, bad_text, bad_err := plan_total_fit_rows("a\xffb", ten, 100, a)
	testing.expect_value(t, bad_err, Error.Invalid_Utf8)
	testing.expect(t, !bad_text)
}

// ---- display ranges -----------------------------------------------------------

@(test)
display_range_projects_and_intersects_the_row :: proc(t: ^testing.T) {
	a := context.allocator
	e, err := expand_tabs("a\tb", a) // display: a 0..1, tab 1..4, b 4..5
	defer expanded_destroy(&e, a)
	testing.expect_value(t, err, Error.None)
	shown, hit := display_range_for_row(e, 0, R{1, 2}, R{0, 5})
	testing.expect(t, hit)
	testing.expect_value(t, shown, R{1, 4})
	cut, cut_hit := display_range_for_row(e, 0, R{1, 2}, R{2, 5}) // second part of a split tab
	testing.expect(t, cut_hit)
	testing.expect_value(t, cut, R{2, 4})
	based, based_hit := display_range_for_row(e, 10, R{11, 12}, R{0, 5}) // absolute start 10
	testing.expect(t, based_hit)
	testing.expect_value(t, based, R{1, 4})
	_, past := display_range_for_row(e, 0, R{5, 6}, R{0, 5})
	testing.expect(t, !past)
	_, apart := display_range_for_row(e, 0, R{0, 1}, R{1, 5})
	testing.expect(t, !apart)
	_, empty := display_range_for_row(e, 0, R{1, 1}, R{0, 5})
	testing.expect(t, !empty)
}

// ---- row_geometry -------------------------------------------------------------

@(test)
row_geometry_follows_the_justification_map :: proc(t: ^testing.T) {
	a := context.allocator
	e, err := expand_tabs("ab cd", a)
	defer expanded_destroy(&e, a)
	testing.expect_value(t, err, Error.None)
	stops := stops_of([]f32{0, 10, 20, 30, 40, 50})
	defer delete(stops)
	gaps := []uint{2}
	justified, jerr := justify_row(stops, gaps, 50, 70, true, a)
	defer row_map_destroy(&justified, a)
	testing.expect_value(t, jerr, Error.None)
	natural, nerr := justify_row(stops, gaps, 50, 70, false, a)
	defer row_map_destroy(&natural, a)
	testing.expect_value(t, nerr, Error.None)
	input := Row_Input {
		source        = "ab cd",
		expanded      = e,
		display_range = R{0, 5},
		gaps          = gaps,
		row_height    = 20,
		row_width     = 100,
		last_row      = true,
		selection     = R{3, 5},
		caret         = r.Opt(uint){true, 3},
	}
	for justify in 0 ..< 2 {
		m := justified if justify == 0 else natural
		byte3 := i32(50) if justify == 0 else i32(30)
		end := f32(70) if justify == 0 else f32(50)
		g, gerr := build_row_geometry(input, m, a)
		defer row_geometry_destroy(&g, a)
		testing.expect_value(t, gerr, Error.None)
		testing.expect_value(t, g.ime.rect, IRect{0, 0, 100, 20})
		// Piece starts: row start and the interior end of the gap scalar.
		testing.expect_value(t, len(g.piece_xs), 2)
		if len(g.piece_xs) == 2 {
			testing.expect_value(t, g.piece_xs[1], Stop{3, f32(byte3)})
		}
		// Runs exclude the gap scalar.
		testing.expect_value(t, len(g.runs), 2)
		if len(g.runs) == 2 {
			testing.expect_value(t, g.runs[0].bytes, R{0, 2})
			testing.expect_value(t, g.runs[1].bytes, R{3, 5})
			testing.expect_value(t, g.runs[1].rect.x, byte3)
		}
		// IME stops and glyphs agree with the same map.
		found := false
		for stop in g.ime.stops {
			if stop.offset == 3 {
				found = true
				testing.expect_value(t, stop.x, byte3)
			}
		}
		testing.expect(t, found)
		testing.expect_value(t, len(g.ime.glyphs), 5)
		if len(g.ime.glyphs) == 5 {
			testing.expect_value(t, g.ime.glyphs[3].bytes, R{3, 4})
			testing.expect_value(t, g.ime.glyphs[3].x0, byte3)
		}
		// Selection and caret.
		testing.expect(t, g.selection.present)
		testing.expect_value(t, g.selection.value[0], f32(byte3))
		testing.expect_value(t, g.selection.value[1], end)
		testing.expect(t, g.caret_x.present)
		testing.expect_value(t, g.caret_x.value, f32(byte3))
	}
}

@(test)
row_geometry_suppresses_marker_endpoints :: proc(t: ^testing.T) {
	a := context.allocator
	e, err := expand_tabs("ab cd", a)
	defer expanded_destroy(&e, a)
	testing.expect_value(t, err, Error.None)
	stops := stops_of([]f32{0, 10, 20, 30, 40, 50})
	defer delete(stops)
	edges := []uint{5, 3} // unsorted on purpose: the pure procedure sorts a copy
	input := Row_Input {
		source        = "ab cd",
		expanded      = e,
		display_range = R{0, 5},
		row_height    = 20,
		row_width     = 100,
		last_row      = true,
		marker_edges  = edges,
	}
	g, gerr := build_row_geometry(input, Row_X_Map{stops}, a)
	defer row_geometry_destroy(&g, a)
	testing.expect_value(t, gerr, Error.None)
	offsets: [dynamic]uint
	defer delete(offsets)
	for stop in g.ime.stops {
		append(&offsets, stop.offset)
	}
	testing.expect_value(t, len(offsets), 4)
	if len(offsets) == 4 {
		testing.expect_value(t, offsets[0], uint(0))
		testing.expect_value(t, offsets[1], uint(1))
		testing.expect_value(t, offsets[2], uint(2))
		testing.expect_value(t, offsets[3], uint(4))
	}
	// Glyphs are not suppressed.
	testing.expect_value(t, len(g.ime.glyphs), 5)
	// The caller's input is untouched and the xmap is an independent copy.
	testing.expect_value(t, edges[0], uint(5))
	testing.expect(t, raw_data(g.xmap.stops) != raw_data(stops))
}

@(test)
cjk_emoji_tab_row_cuts_runs_at_token_edges :: proc(t: ^testing.T) {
	a := context.allocator
	text := "猫😀\t。犬。"
	e, err := expand_tabs(text, a)
	defer expanded_destroy(&e, a)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(e.text), 18) // the tab at column 2 expands to two spaces
	runs, run_err := split_runs(text, 0, []uint{11, 3}, a)
	defer free_slice(runs, a)
	testing.expect_value(t, run_err, Error.None)
	expected := []R{{0, 3}, {3, 7}, {8, 11}, {11, 17}}
	testing.expect_value(t, len(runs), len(expected))
	if len(runs) == len(expected) {
		for want, index in expected {
			testing.expect_value(t, runs[index], want)
		}
	}
	xs := make([]f32, 19)
	defer delete(xs)
	for index in 0 ..< 19 {
		xs[index] = f32(index)
	}
	stops := stops_of(xs)
	defer delete(stops)
	input := Row_Input {
		source        = text,
		expanded      = e,
		display_range = R{0, 18},
		row_height    = 20,
		row_width     = 100,
		last_row      = true,
		boundaries    = []uint{3, 11},
		composition   = Opt_Range{true, R{3, 4}},
	}
	g, gerr := build_row_geometry(input, Row_X_Map{stops}, a)
	defer row_geometry_destroy(&g, a)
	testing.expect_value(t, gerr, Error.None)
	testing.expect_value(t, len(g.runs), 4)
	if len(g.runs) == 4 {
		for want, index in expected {
			testing.expect_value(t, g.runs[index].bytes, want)
		}
		// Composition is flagged by interval overlap only.
		testing.expect(t, !g.runs[0].composing)
		testing.expect(t, g.runs[1].composing)
		testing.expect(t, !g.runs[2].composing)
		testing.expect(t, !g.runs[3].composing)
		for run in g.runs {
			testing.expect(t, run.rect.w >= 1)
		}
	}
}

// ---- clipping and targets -----------------------------------------------------

@(test)
clip_rows_drops_offscreen_and_clips_runs :: proc(t: ^testing.T) {
	a := context.allocator
	runs := []Geom_Run{{R{0, 2}, IRect{0, 0, 20, 20}, false}, {R{3, 5}, IRect{50, 0, 20, 20}, true}, {R{6, 7}, IRect{200, 0, 20, 20}, false}}
	rows := []Visual_Row{{0, 0, R{0, 7}, IRect{0, 0, 100, 20}, runs}, {0, 1, R{7, 9}, IRect{0, 100, 100, 20}, nil}}
	clipped, err := clip_rows(rows, IRect{0, 0, 60, 15}, a)
	defer visual_rows_destroy(clipped, a)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(clipped), 1)
	if len(clipped) == 1 {
		testing.expect_value(t, clipped[0].rect, IRect{0, 0, 60, 15})
		testing.expect_value(t, len(clipped[0].runs), 2)
		if len(clipped[0].runs) == 2 {
			testing.expect_value(t, clipped[0].runs[0].rect, IRect{0, 0, 20, 15})
			testing.expect_value(t, clipped[0].runs[1].rect, IRect{50, 0, 10, 15})
			testing.expect(t, clipped[0].runs[1].composing)
		}
		// Independent of the input.
		testing.expect(t, raw_data(clipped[0].runs) != raw_data(runs))
	}
	nothing, nothing_err := clip_rows(rows, IRect{0, 500, 10, 10}, a)
	defer visual_rows_destroy(nothing, a)
	testing.expect_value(t, nothing_err, Error.None)
	testing.expect_value(t, len(nothing), 0)
}

@(test)
snapshot_targets_skip_composing_and_append_media :: proc(t: ^testing.T) {
	a := context.allocator
	runs := []Geom_Run{{R{4, 6}, IRect{0, 0, 20, 20}, false}, {R{7, 9}, IRect{30, 0, 20, 20}, true}, {R{1, 2}, IRect{60, 0, 5, 20}, false}}
	rows := []Visual_Row{{0, 0, R{0, 9}, IRect{0, 0, 100, 20}, runs}}
	blocks := []Block_Ref{{7, 2}}
	media := []Media{{9, IRect{0, 30, 100, 40}}}
	targets, err := snapshot_to_targets(rows, media, blocks, a)
	defer free_slice(targets, a)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(targets), 3)
	if len(targets) == 3 {
		testing.expect_value(t, targets[0], Target{.Text, 7, R{2, 4}, IRect{0, 0, 20, 20}}) // block-relative
		testing.expect_value(t, targets[1], Target{.Text, 7, R{0, 0}, IRect{60, 0, 5, 20}}) // saturating subtraction
		testing.expect_value(t, targets[2], Target{.Block, 9, R{}, IRect{0, 30, 100, 40}}) // media last
	}
	missing := []Visual_Row{{1, 0, R{0, 1}, IRect{0, 0, 10, 10}, nil}}
	none, missing_err := snapshot_to_targets(missing, nil, blocks, a)
	testing.expect_value(t, missing_err, Error.Invalid_Data)
	testing.expect(t, none == nil)
}

// ---- cost ---------------------------------------------------------------------

@(test)
sweep_allocation_count_does_not_grow_with_span_count :: proc(t: ^testing.T) {
	counts: [2]int
	for pass in 0 ..< 2 {
		spans := make([]r.Rich_Span, 100 * (pass + 1))
		defer delete(spans)
		for index in 0 ..< len(spans) {
			spans[index] = r.Rich_Span{from = uint(index % 40), to = uint(index % 40 + 3), bold = r.Opt(bool){true, true}}
		}
		state: Ind_State
		a := ind_allocator(&state)
		text, _ := expand_tabs("0123456789012345678901234567890123456789012345", a)
		runs, err := colored_runs(text, 0, Styles{base = Style{weight = WEIGHT_NORMAL}, spans = spans}, a)
		testing.expect_value(t, err, Error.None)
		free_slice(runs, a)
		expanded_destroy(&text, a)
		testing.expect_value(t, state.live, 0)
		counts[pass] = state.count
	}
	// Doubling the span count adds events, not allocations: the sweep is one
	// pass over preallocated scratch.
	testing.expect(t, counts[1] <= counts[0] + 2)
}
