#+test
package rich_layout

// Independent differential, boundary, allocation and integration tests for the
// pure layer. Expected values are derived from the Rust sources (layout.rs,
// layout_rules.rs, caret_rules.rs, row_map.rs), not from the Odin code.

import "base:runtime"
import "core:testing"
import r "../rich"

// ---- counting / failing allocator (names distinct from native_test) --------

Ind_State :: struct {
	backing:  runtime.Allocator,
	count:    int,
	fail_at:  int, // 0 = never
	live:     int,
}

ind_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	s := (^Ind_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		s.count += 1
		if s.fail_at != 0 && s.count == s.fail_at {
			return nil, .Out_Of_Memory
		}
		if mode == .Alloc || mode == .Alloc_Non_Zeroed {
			s.live += 1
		}
	case .Free:
		s.live -= 1
	}
	return s.backing.procedure(s.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

ind_allocator :: proc(s: ^Ind_State) -> runtime.Allocator {
	s.backing = context.allocator
	return runtime.Allocator{ind_proc, s}
}

ind_stops :: proc(xs: []f32, a: runtime.Allocator) -> []Stop {
	out := make([]Stop, len(xs), a)
	for x, i in xs {
		out[i] = Stop{uint(i), x}
	}
	return out
}

// ---- boundaries -------------------------------------------------------------

@(test)
anchor_boundaries_miss :: proc(t: ^testing.T) {
	text := "A￼B"
	para := R{0, uint(len(text))}
	_, ok := valid_anchor(text, para, max(uint))
	testing.expect(t, !ok)
	_, ok = valid_anchor(text, para, 2) // inside the scalar
	testing.expect(t, !ok)
	_, ok = valid_anchor(text, R{0, 3}, 1) // paragraph ends mid-marker
	testing.expect(t, !ok)
	_, ok = valid_anchor(text, R{2, 5}, 1) // before paragraph
	testing.expect(t, !ok)
	rng, ok2 := valid_anchor(text, para, 1)
	testing.expect(t, ok2)
	testing.expect_value(t, rng, R{1, 4})
}

@(test)
empty_paragraph_segments_to_nothing_or_one_text :: proc(t: ^testing.T) {
	segs, err := segment_paragraph("", R{0, 0}, nil, context.allocator)
	defer free_slice(segs, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, len(segs) <= 1)
}

@(test)
invalid_utf8_is_rejected :: proc(t: ^testing.T) {
	bad := "a\xffb"
	e, err := expand_tabs(bad, context.allocator)
	testing.expect_value(t, err, Error.Invalid_Utf8)
	testing.expect_value(t, len(e.text), 0)
	runs, rerr := split_runs(bad, 0, nil, context.allocator)
	testing.expect_value(t, rerr, Error.Invalid_Utf8)
	testing.expect(t, runs == nil)
}

@(test)
tab_stops_every_four_columns :: proc(t: ^testing.T) {
	// "ab\tc": tab after 2 columns fills to column 4.
	e, err := expand_tabs("ab\tc", context.allocator)
	defer expanded_destroy(&e, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, e.text, "ab  c")
	// "abcd\te": already on a stop, a full four-space tab.
	e2, err2 := expand_tabs("abcd\te", context.allocator)
	defer expanded_destroy(&e2, context.allocator)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, e2.text, "abcd    e")
	// Round trip of every source scalar boundary.
	for off in ([]uint{0, 1, 2, 4, 5}) {
		testing.expect_value(t, source(e2, display(e2, off)), off)
	}
	_, exact := display_exact(e2, 100)
	testing.expect(t, !exact)
}

@(test)
clipped_runs_checks_coverage :: proc(t: ^testing.T) {
	runs := []Text_Run{{3, {}}, {2, {}}}
	out, err := clipped_runs(runs, R{1, 4}, context.allocator)
	defer free_slice(out, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(out), 2)
	if len(out) == 2 {
		testing.expect_value(t, out[0].len, uint(2))
		testing.expect_value(t, out[1].len, uint(1))
	}
	short, serr := clipped_runs(runs, R{0, 9}, context.allocator)
	testing.expect_value(t, serr, Error.Invalid_Data)
	testing.expect(t, short == nil)
	_, rerr := clipped_runs(runs, R{4, 1}, context.allocator)
	testing.expect_value(t, rerr, Error.Invalid_Data)
	big := []Text_Run{{max(uint), {}}, {1, {}}}
	_, oerr := clipped_runs(big, R{0, 1}, context.allocator)
	testing.expect_value(t, oerr, Error.Overflow)
}

@(test)
font_size_clamps_and_row_height_scales :: proc(t: ^testing.T) {
	testing.expect_value(t, effective_font_size({}, 16), f32(16))
	testing.expect_value(t, effective_font_size(r.Opt(f32){true, 0.1}, 16), f32(1))
	testing.expect_value(t, effective_font_size(r.Opt(f32){true, 9999}, 16), f32(400))
	frags := []Size_Range{{R{0, 4}, 32}}
	testing.expect_value(t, row_height(R{0, 10}, frags, 16, 20), f32(40))
	testing.expect_value(t, row_height(R{4, 10}, frags, 16, 20), f32(20)) // touching, not overlapping
}

@(test)
alignment_never_negative :: proc(t: ^testing.T) {
	testing.expect_value(t, alignment_offset(.Center, 100, 40), f32(30))
	testing.expect_value(t, alignment_offset(.Right, 100, 40), f32(60))
	testing.expect_value(t, alignment_offset(.Right, 40, 100), f32(0))
	testing.expect_value(t, alignment_offset(.Left, 100, 40), f32(0))
}

@(test)
row_intersection_is_half_open :: proc(t: ^testing.T) {
	_, ok := row_intersection(R{0, 3}, R{3, 6})
	testing.expect(t, !ok)
	v, ok2 := row_intersection(R{0, 4}, R{3, 6})
	testing.expect(t, ok2)
	testing.expect_value(t, v, R{3, 4})
}

@(test)
caret_at_row_end_only_on_last_row :: proc(t: ^testing.T) {
	e, err := expand_tabs("abcdef", context.allocator)
	defer expanded_destroy(&e, context.allocator)
	testing.expect_value(t, err, Error.None)
	_, hit := caret_in_row(e, 0, 3, R{0, 3}, false)
	testing.expect(t, !hit) // belongs to the next row
	v, hit2 := caret_in_row(e, 0, 3, R{0, 3}, true)
	testing.expect(t, hit2)
	testing.expect_value(t, v, uint(3))
	_, hit3 := caret_in_row(e, 10, 3, R{0, 3}, true) // head before line start
	testing.expect(t, !hit3)
}

@(test)
rectangle_saturation_does_not_wrap :: proc(t: ^testing.T) {
	huge := IRect{max(i32) - 1, 0, 100, 10}
	box := to_hit_box(huge)
	testing.expect_value(t, box[2], max(i32))
	r2 := intersect(huge, IRect{0, 0, max(i32), 10})
	testing.expect(t, r2.w >= 0 && r2.h >= 0)
	_, ok := clipped_media(IRect{0, 0, 10, 10}, IRect{10, 0, 10, 10}) // touching edge
	testing.expect(t, !ok)
	c, ok2 := clipped_media(IRect{-5, -5, 10, 10}, IRect{0, 0, 10, 10})
	testing.expect(t, ok2)
	testing.expect_value(t, c, IRect{0, 0, 5, 5})
}

@(test)
ime_bounds_exact_stop_and_glyph_span :: proc(t: ^testing.T) {
	stops := []Ime_Stop{{0, 0}, {1, 10}, {2, 20}}
	glyphs := []Ime_Glyph{{R{0, 1}, 0, 10}, {R{1, 2}, 10, 20}}
	row := Ime_Row{IRect{0, 0, 100, 20}, stops, glyphs}
	rows := []Ime_Row{row}
	vp := IRect{0, 0, 100, 20}
	b, ok := ime_bounds(rows, vp, R{1, 1})
	testing.expect(t, ok)
	testing.expect_value(t, b, IRect{10, 0, 0, 20})
	b2, ok2 := ime_bounds(rows, vp, R{0, 2})
	testing.expect(t, ok2)
	testing.expect_value(t, b2, IRect{0, 0, 20, 20})
	_, ok3 := ime_bounds(rows, vp, R{5, 5}) // no stop
	testing.expect(t, !ok3)
	_, ok4 := ime_bounds(rows, vp, R{2, 1}) // reversed
	testing.expect(t, !ok4)
	_, ok5 := ime_bounds(rows, IRect{0, 40, 100, 20}, R{0, 2}) // row invisible
	testing.expect(t, !ok5)
}

@(test)
nearest_stop_tie_goes_to_first :: proc(t: ^testing.T) {
	stops := []Stop{{0, 0}, {1, 10}}
	m := Row_X_Map{stops}
	testing.expect_value(t, byte_for_x(m, 5), uint(0))
	testing.expect_value(t, byte_for_x(m, 5.01), uint(1))
	testing.expect_value(t, byte_for_x(m, -100), uint(0))
	testing.expect_value(t, byte_for_x(Row_X_Map{}, 3), uint(0))
	testing.expect_value(t, x_for_byte(Row_X_Map{}, 3), f32(0))
}

// ---- differential property: wrap + total-fit rows cover the text ------------

@(test)
total_fit_rows_partition_the_text :: proc(t: ^testing.T) {
	text := "aa bb cc dd ee ff"
	xs := make([]f32, len(text) + 1)
	defer delete(xs)
	for i in 0 ..= len(text) {
		xs[i] = f32(i) * 8
	}
	stops := ind_stops(xs, context.allocator)
	defer delete(stops)
	for width in ([]f32{20, 40, 60, 80, 200}) {
		rows, _, err := plan_total_fit_rows(text, stops, width, context.allocator)
		defer free_slice(rows, context.allocator)
		testing.expect_value(t, err, Error.None)
		cursor: uint
		for row in rows {
			testing.expect(t, row.bytes.from >= cursor)
			testing.expect(t, row.bytes.from <= row.bytes.to)
			cursor = row.bytes.to
		}
		testing.expect(t, cursor <= uint(len(text)))
	}
}

@(test)
wrap_breaks_monotone_for_all_widths :: proc(t: ^testing.T) {
	xs := make([]f32, 41)
	defer delete(xs)
	for i in 0 ..< 41 {
		xs[i] = f32(i) * 7
	}
	stops := ind_stops(xs, context.allocator)
	defer delete(stops)
	spaces := []uint{4, 9, 15, 22, 30}
	for width: f32 = 1; width < 300; width += 13 {
		b, err := wrap_breaks(stops, spaces, width, context.allocator)
		defer free_slice(b, context.allocator)
		testing.expect_value(t, err, Error.None)
		for i in 1 ..< len(b) {
			testing.expect(t, b[i] > b[i - 1])
		}
	}
}

// ---- allocation semantics ----------------------------------------------------

@(test)
pure_allocators_free_everything_and_fail_cleanly :: proc(t: ^testing.T) {
	// Success path: nothing leaks when each result is freed once.
	{
		s: Ind_State
		a := ind_allocator(&s)
		e, err := expand_tabs("a\tb\tc", a)
		testing.expect_value(t, err, Error.None)
		styles := Styles{base = Style{weight = WEIGHT_NORMAL}}
		runs, rerr := colored_runs(e, 0, styles, a)
		testing.expect_value(t, rerr, Error.None)
		clipped, cerr := clipped_runs(runs, R{0, 3}, a)
		testing.expect_value(t, cerr, Error.None)
		free_slice(clipped, a)
		free_slice(runs, a)
		expanded_destroy(&e, a)
		testing.expect_value(t, s.live, 0)
	}
	// Failure path: every allocation ordinal fails once; result is zero and
	// nothing stays live.
	probe: Ind_State
	_ = ind_allocator(&probe)
	{
		a := ind_allocator(&probe)
		e, _ := expand_tabs("a\tb\tc", a)
		runs, _ := colored_runs(e, 0, Styles{base = Style{weight = WEIGHT_NORMAL}}, a)
		free_slice(runs, a)
		expanded_destroy(&e, a)
	}
	total := probe.count
	for fail in 1 ..= total {
		s: Ind_State
		s.fail_at = fail
		a := ind_allocator(&s)
		e, err := expand_tabs("a\tb\tc", a)
		if err != .None {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect_value(t, len(e.text), 0)
			testing.expect_value(t, s.live, 0)
			continue
		}
		runs, rerr := colored_runs(e, 0, Styles{base = Style{weight = WEIGHT_NORMAL}}, a)
		if rerr != .None {
			testing.expect_value(t, rerr, Error.Out_Of_Memory)
			testing.expect(t, runs == nil)
		}
		free_slice(runs, a)
		expanded_destroy(&e, a)
		testing.expect_value(t, s.live, 0)
	}
}

@(test)
result_slices_are_independent_of_inputs :: proc(t: ^testing.T) {
	xs := []f32{0, 10, 20, 30}
	stops := ind_stops(xs, context.allocator)
	gaps := []uint{1}
	m, err := justify_row(stops, gaps, 30, 60, true, context.allocator)
	defer row_map_destroy(&m, context.allocator)
	testing.expect_value(t, err, Error.None)
	before := x_for_byte(m, 3)
	for &s in stops {
		s.x = -1
	}
	delete(stops)
	testing.expect_value(t, x_for_byte(m, 3), before)
}
