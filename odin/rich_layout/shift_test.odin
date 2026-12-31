#+build darwin
#+test
package rich_layout

// Baseline shifts and row pads. Helvetica 16 in 20 pt rows: ascent .770, descent .230,
// so the baseline is (20 - 16) / 2 + 12.32 = 14.32.

import "core:testing"
import r "../rich"
import t_ "../typography"

shift_options :: proc(width: i32) -> Options {
	o := test_options(width)
	face, _ := t_.named_font("Helvetica")
	o.font = {size = 16, weight = 400, line_height = 20, family = face}
	return o
}

@(test)
shift_moves_glyphs_and_keeps_the_row :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(&rig)
	small := r.Opt(f32){true, 10.4}
	for text in ([?]string{"x2", "22", "日2"}) {
		at := uint(3 if text[0] > 127 else 1)
		spans := [?]r.Rich_Span{{from = at, to = at + 1, font_size = small}}
		shifts := [?]Baseline_Shift{{{at, at + 1}, 16, 5.6}}
		flat := Content{text = text, spans = spans[:]}
		if !parity(tt, &rig, flat, shift_options(300), text) {return}
		row := view(&rig.oracle_plan).rows[0]
		base, height := row_baseline(view(&rig.oracle_plan), 0), row.height
		y := glyph_origin(view(&rig.oracle_plan), 0, len(row.pieces) - 1, 0).y
		flat.shifts = shifts[:]
		if !parity(tt, &rig, flat, shift_options(300), text) {return}
		row = view(&rig.oracle_plan).rows[0]
		last := row.pieces[len(row.pieces) - 1]
		testing.expect(tt, row_baseline(view(&rig.oracle_plan), 0) == base && row.height == height && height == 20)
		testing.expect(tt, abs(glyph_origin(view(&rig.oracle_plan), 0, len(row.pieces) - 1, 0).y - (y - 5.6)) < 0.001 && last.rise == 5.6)
	}
}

// A row of raised glyphs only keeps the row and the baseline of the text around it.
@(test)
shift_only_row_keeps_its_strut :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(&rig)
	spans := [?]r.Rich_Span{{from = 0, to = 2, font_size = {true, 10.4}}}
	shifts := [?]Baseline_Shift{{{0, 2}, 16, 5.6}}
	if !parity(tt, &rig, {text = "22", spans = spans[:], shifts = shifts[:]}, shift_options(300), "strut") {return}
	row := view(&rig.oracle_plan).rows[0]
	testing.expect_value(tt, row.height, 20)
	testing.expectf(tt, abs(row_baseline(view(&rig.oracle_plan), 0) - 14.32) < 0.02, "baseline %v", row_baseline(view(&rig.oracle_plan), 0))
}

// A shift needs no style boundary of its own.
@(test)
shift_splits_an_unstyled_piece :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(&rig)
	shifts := [?]Baseline_Shift{{{1, 2}, 16, 4}}
	if !parity(tt, &rig, {text = "abc", shifts = shifts[:]}, shift_options(300), "split") {return}
	row := view(&rig.oracle_plan).rows[0]
	if !testing.expect_value(tt, len(row.pieces), 3) {return}
	for piece, i in row.pieces {
		testing.expect_value(tt, piece.rise, f32(4 if i == 1 else 0))
		testing.expect(tt, abs(glyph_origin(view(&rig.oracle_plan), 0, i, 0).y - (row_baseline(view(&rig.oracle_plan), 0) - piece.rise)) < 0.001)
	}
}

@(test)
pad_moves_only_later_stops :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(&rig)
	pads := [?]Row_Pad{{1, 10}}
	if !parity(tt, &rig, {text = "a b"}, shift_options(300), "plain") {return}
	x: [4]f32
	for p, i in view(&rig.oracle_plan).rows[0].positions {x[i] = p.x}
	if !parity(tt, &rig, {text = "a b", pads = pads[:], lead = 4}, shift_options(300), "pad") {return}
	want := [4]f32{x[0] + 4, x[1] + 4, x[2] + 14, x[3] + 14}
	for p, i in view(&rig.oracle_plan).rows[0].positions {testing.expectf(tt, abs(p.x - want[i]) < 0.001, "stop %d", i)}
	// A wrapped or right-to-left row ignores pads.
	for c in ([?]Content{{text = "a bbbbbbbb"}, {text = "a אב"}}) {
		width := i32(30 if len(c.text) == 10 else 300)
		if !parity(tt, &rig, c, shift_options(width), "ignored base") {return}
		first := view(&rig.oracle_plan).rows[0].positions
		n := len(first)
		end := first[n - 1].x
		q := c
		q.pads, q.lead = pads[:], 4
		if !parity(tt, &rig, q, shift_options(width), "ignored") {return}
		testing.expect_value(tt, view(&rig.oracle_plan).rows[0].positions[n - 1].x, end)
	}
}

@(test)
shift_and_pad_input_is_validated :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(&rig)
	nan := transmute(f32)u32(0x7fc00000)
	shifts := [?]Baseline_Shift{{{0, 0}, 16, 1}, {{0, 9}, 16, 1}, {{0, 1}, 16, 1}, {{4, 5}, 0, 0}, {{4, 5}, 16, nan}, {{4, 5}, 16, 17}}
	for i in 0 ..< len(shifts) {
		parity(tt, &rig, {text = "日 a", shifts = shifts[i:i + 1]}, shift_options(300), "shift")
		testing.expect_value(tt, build(&rig.oracle_plan, &rig.oracle, {text = "日 a", shifts = shifts[i:i + 1]}, shift_options(300)), Error.Invalid_Data)
	}
	overlap := [?]Baseline_Shift{{{3, 5}, 16, 1}, {{4, 5}, 16, 1}}
	testing.expect_value(tt, build(&rig.oracle_plan, &rig.oracle, {text = "日 a", shifts = overlap[:]}, shift_options(300)), Error.Invalid_Data)
	pads := [?]Row_Pad{{0, 1}, {5, 1}, {3, -1}, {3, nan}}
	for i in 0 ..< len(pads) {
		testing.expect_value(tt, build(&rig.oracle_plan, &rig.oracle, {text = "日 a", pads = pads[i:i + 1]}, shift_options(300)), Error.Invalid_Data)
	}
	testing.expect_value(tt, build(&rig.oracle_plan, &rig.oracle, {text = "日 a", lead = -1}, shift_options(300)), Error.Invalid_Data)
}
