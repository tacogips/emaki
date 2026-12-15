#+test
package rich_layout

// Rust-parity checks for the pure functions (design.md acceptance matrix).

import "core:testing"
import r "../rich"

stops_of :: proc(xs: []f32, allocator := context.allocator) -> []Stop {
	out := make([]Stop, len(xs), allocator)
	for x, index in xs {
		out[index] = Stop{uint(index), x}
	}
	return out
}

@(test)
stack_places_block_between_texts :: proc(t: ^testing.T) {
	stack := Paragraph_Stack{5, 0}
	stack = push_text(stack, 12)
	next_stack, rect := push_block(stack, 0, 300, 19)
	testing.expect_value(t, rect.y, i32(17))
	testing.expect_value(t, stack_y(next_stack), f32(36))
	stack = push_text(next_stack, 12)
	testing.expect_value(t, stack.height, f32(43))
}

@(test)
out_of_order_anchors_segment_in_position_order :: proc(t: ^testing.T) {
	text := "A￼B￼C"
	anchors := []Anchor{{10, 5}, {11, 1}}
	segments, err := segment_paragraph(text, R{0, uint(len(text))}, anchors, context.allocator)
	defer free_slice(segments, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(segments), 5)
	if len(segments) == 5 {
		testing.expect_value(t, segments[0], Segment{.Text, R{0, 1}, 0})
		testing.expect_value(t, segments[1], Segment{.Block, R{1, 4}, 11})
		testing.expect_value(t, segments[2], Segment{.Text, R{4, 5}, 0})
		testing.expect_value(t, segments[3], Segment{.Block, R{5, 8}, 10})
		testing.expect_value(t, segments[4], Segment{.Text, R{8, 9}, 0})
	}
}

@(test)
duplicate_anchor_first_wins_and_interior_stays_text :: proc(t: ^testing.T) {
	text := "A￼B"
	anchors := []Anchor{{7, 1}, {8, 1}, {9, 2}}
	segments, err := segment_paragraph(text, R{0, uint(len(text))}, anchors, context.allocator)
	defer free_slice(segments, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(segments), 3)
	if len(segments) == 3 {
		testing.expect_value(t, segments[1].id, u64(7))
	}
}

@(test)
tabs_expand_to_the_next_stop :: proc(t: ^testing.T) {
	expanded, err := expand_tabs("\tX", context.allocator)
	defer expanded_destroy(&expanded, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, expanded.text, "    X")
	testing.expect_value(t, display(expanded, 1), uint(4))
	testing.expect_value(t, display(expanded, 2), uint(5))
	testing.expect_value(t, source(expanded, 5), uint(2))
}

@(test)
wide_scalar_and_tab_run_lengths :: proc(t: ^testing.T) {
	expanded, err := expand_tabs("猫\tX", context.allocator)
	defer expanded_destroy(&expanded, context.allocator)
	testing.expect_value(t, err, Error.None)
	spans := []r.Rich_Span{{from = 3, to = 4, bold = r.Opt(bool){true, true}}}
	base := Style {
		weight = WEIGHT_NORMAL,
		color  = Color{0, 0, 0, 1},
	}
	styles := Styles{base, nil, {}, nil, nil, spans}
	runs, run_err := colored_runs(expanded, 0, styles, context.allocator)
	defer free_slice(runs, context.allocator)
	testing.expect_value(t, run_err, Error.None)
	testing.expect_value(t, len(runs), 3)
	if len(runs) == 3 {
		testing.expect_value(t, runs[0].len, uint(3))
		testing.expect_value(t, runs[1].len, uint(3))
		testing.expect_value(t, runs[2].len, uint(1))
		testing.expect_value(t, runs[1].style.weight, WEIGHT_BOLD)
		testing.expect_value(t, runs[0].style.weight, WEIGHT_NORMAL)
	}
}

@(test)
greedy_wrap_hangs_trailing_whitespace :: proc(t: ^testing.T) {
	xs := []f32{0, 10, 20, 30, 40, 50, 60, 70, 80}
	stops := stops_of(xs)
	defer delete(stops)
	spaces := []uint{2, 5}
	narrow, err := wrap_breaks(stops, spaces, 35, context.allocator)
	defer free_slice(narrow, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(narrow), 4)
	if len(narrow) == 4 {
		testing.expect_value(t, narrow[1], uint(3))
		testing.expect_value(t, narrow[2], uint(6))
		testing.expect_value(t, narrow[3], uint(8))
	}
	wide, wide_err := wrap_breaks(stops, spaces, 55, context.allocator)
	defer free_slice(wide, context.allocator)
	testing.expect_value(t, wide_err, Error.None)
	testing.expect_value(t, len(wide), 3)
	if len(wide) == 3 {
		testing.expect_value(t, wide[1], uint(6))
	}
}

@(test)
long_word_breaks_at_every_fitting_stop :: proc(t: ^testing.T) {
	xs := []f32{0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100}
	stops := stops_of(xs)
	defer delete(stops)
	breaks, err := wrap_breaks(stops, nil, 30, context.allocator)
	defer free_slice(breaks, context.allocator)
	testing.expect_value(t, err, Error.None)
	expected := []uint{0, 3, 6, 9, 10}
	testing.expect_value(t, len(breaks), len(expected))
	if len(breaks) == len(expected) {
		for value, index in expected {
			testing.expect_value(t, breaks[index], value)
		}
	}
}

@(test)
justify_moves_bytes_after_the_gap :: proc(t: ^testing.T) {
	xs := []f32{0, 10, 20, 30, 40, 50}
	stops := stops_of(xs)
	defer delete(stops)
	gaps := []uint{2}
	justified, err := justify_row(stops, gaps, 50, 70, true, context.allocator)
	defer row_map_destroy(&justified, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, x_for_byte(justified, 3), f32(50))
	testing.expect_value(t, x_for_byte(justified, 2), f32(20))
	natural, natural_err := justify_row(stops, gaps, 50, 70, false, context.allocator)
	defer row_map_destroy(&natural, context.allocator)
	testing.expect_value(t, natural_err, Error.None)
	testing.expect_value(t, x_for_byte(natural, 3), f32(30))
	testing.expect_value(t, byte_for_x(justified, 49), uint(3))
}

@(test)
caret_ownership_prefers_marker_start :: proc(t: ^testing.T) {
	markers := []R{{0, 3}, {3, 6}}
	testing.expect_value(t, caret_owner(3, markers), Owner{.Marker_Start, 1})
	testing.expect_value(t, caret_owner(6, markers), Owner{.Marker_End, 1})
	testing.expect_value(t, caret_owner(0, markers), Owner{.Marker_Start, 0})
	testing.expect_value(t, caret_owner(9, markers), Owner{.Text, 0})
}

@(test)
isolated_marker_has_two_stops :: proc(t: ^testing.T) {
	markers := []R{{0, 3}}
	row, err := marker_ime_row(IRect{0, 0, 300, 20}, 0, markers, 2, context.allocator)
	defer free_slice(row.stops, context.allocator)
	defer free_slice(row.glyphs, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(row.stops), 2)
	if len(row.stops) == 2 {
		testing.expect_value(t, row.stops[0], Ime_Stop{0, 0})
		testing.expect_value(t, row.stops[1], Ime_Stop{3, 298})
	}
}

@(test)
rectangle_clipping_is_contained_and_idempotent :: proc(t: ^testing.T) {
	window := IRect{0, 10, 100, 50}
	box := IRect{-20, 0, 200, 40}
	clipped := intersect(box, window)
	testing.expect_value(t, clipped, IRect{0, 10, 100, 30})
	testing.expect_value(t, intersect(clipped, window), clipped)
	testing.expect(t, is_empty(intersect(IRect{0, 100, 10, 10}, window)))
}
