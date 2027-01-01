#+build darwin
#+test
package rich_paint

import "core:slice"
import "core:testing"
import rl "../rich_layout"

@(test)
extra_backgrounds_match_appended_view_and_refresh_each_frame :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	logical := [2]f64{80, 60}
	bgs := [?]rl.Background {
		{{1, 2, 16, 12}, {1, 0, 0, 1}},
		{{2, 3, 14, 14}, {0, 1, 0, 0.5}},
		{{3, 4, 12, 14}, {0, 0, 1, 0.5}},
	}
	extra := [?]rl.Background{{{2, 3, 14, 14}, {0, 1, 1, 0.5}}}
	view := synthetic_view({0, 0, 80, 60}, nil, bgs[:1])
	params := default_params(view, logical)
	params.origin = {1.25, 2.5}

	first, ok := open_frame(t, &rig, logical, 2)
	if !ok {return}
	defer close_frame(&rig, first)
	params.meta.under = bgs[1:]
	_, e := prepare_panel(&rig.painter, first.frame, view, &params)
	if !testing.expect_value(t, e, Error.None) {return}

	second, ok2 := open_frame(t, &rig, logical, 2)
	if !ok2 {return}
	defer close_frame(&rig, second)
	params.meta.under = extra[:]
	_, e = prepare_panel(&rig.painter, second.frame, view, &params)
	if !testing.expect_value(t, e, Error.None) {return}

	reference, ok3 := open_frame(t, &rig, logical, 2)
	if !ok3 {return}
	defer close_frame(&rig, reference)
	params.meta.under = nil
	view.backgrounds = bgs[:]
	_, e = prepare_panel(&rig.painter, reference.frame, view, &params)
	if !testing.expect_value(t, e, Error.None) {return}

	a, b, want := frame_slabs(&rig, first), frame_slabs(&rig, second), frame_slabs(&rig, reference)
	testing.expect_value(t, len(a.quads), 3)
	testing.expect_value(t, len(b.quads), 2)
	testing.expect(t, slice.equal(a.quads[:], want.quads[:]), "extra quads follow the published quads")
	testing.expect(t, !slice.equal(a.quads[:], b.quads[:]), "same view keys use this frame's extras")
}

@(test)
swaps_match_recolored_pieces_and_backgrounds :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	lay: Layout
	if !layout_init(t, &lay) {return}
	defer layout_destroy(&lay)
	logical := [2]f64{160, 60}
	view, built := layout_build(t, &lay, "ab", 0, 160, 60)
	if !built {return}
	if !testing.expect(t, len(view.rows) == 1 && len(view.rows[0].pieces) == 1 &&
		len(view.rows[0].pieces[0].glyphs) == 2) {return}
	red := Color{1, 0, 0, 1}
	green := Color{0, 1, 0, 1}
	blue := Color{0, 0, 1, 1}
	gray := Color{0.5, 0.5, 0.5, 1}
	row := [1]rl.Row{view.rows[0]}
	piece := row[0].pieces[0]
	pieces := [2]rl.Piece{piece, piece}
	pieces[0].glyphs, pieces[1].glyphs = piece.glyphs[:1], piece.glyphs[1:]
	pieces[0].style.color, pieces[1].style.color = red, green
	pieces[0].style.underline = {true, {red, 1}}
	pieces[1].style.strike = {true, {green, 1}}
	row[0].pieces = pieces[:]
	view.rows = row[:]
	bgs := [2]rl.Background{{{1, 2, 16, 12}, red}, {{2, 3, 14, 14}, gray}}
	extra := [1]rl.Background{{{3, 4, 12, 14}, red}}
	view.backgrounds = bgs[:]
	swaps := [3]Color_Swap{{red, blue}, {green, blue}, {red, gray}}
	params := default_params(view, logical)
	params.cursor = {}
	params.meta.swaps, params.meta.under = swaps[:], extra[:]

	actual, ok := open_frame(t, &rig, logical, 2)
	if !ok {return}
	defer close_frame(&rig, actual)
	_, err := prepare_panel(&rig.painter, actual.frame, view, &params)
	if !testing.expect_value(t, err, Error.None) {return}

	expected, ref_ok := open_frame(t, &rig, logical, 2)
	if !ref_ok {return}
	defer close_frame(&rig, expected)
	pieces[0].style.color, pieces[1].style.color = blue, blue
	pieces[0].style.underline.value.color, pieces[1].style.strike.value.color = blue, blue
	bgs[0].color = blue
	params.meta.swaps = nil
	_, err = prepare_panel(&rig.painter, expected.frame, view, &params)
	if !testing.expect_value(t, err, Error.None) {return}

	a, b := frame_slabs(&rig, actual), frame_slabs(&rig, expected)
	testing.expect_value(t, len(a.quads), 5)
	testing.expect_value(t, len(a.draws), 2)
	testing.expect(t, slice.equal(a.quads[:], b.quads[:]), "background and decoration quads must match")
	testing.expect(t, slice.equal(a.draws[:], b.draws[:]), "the glyph draw must use the drawn color's cache entry")
}

@(test)
tints_match_recut_pieces :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	lay: Layout
	if !layout_init(t, &lay) {return}
	defer layout_destroy(&lay)
	logical := [2]f64{100, 140}
	body := "\t名 e\u0301\r\nabc abc abc abc abc abc"
	view, built := layout_build(t, &lay, body, 0, 100, 140)
	if !built || !testing.expect(t, len(view.rows) > 2) {return}

	black := Color{0, 0, 0, 1}
	green := Color{0, 1, 0, 1}
	blue := Color{0, 0, 1, 1}
	tints := [?]Tint{{{1, 4}, green}, {{5, 8}, black}, {{10, uint(len(body))}, green}}
	swap := [1]Color_Swap{{black, blue}}
	for themed in ([2]bool{false, true}) {
		params := default_params(view, logical)
		params.meta.tints = tints[:]
		if themed {params.meta.swaps = swap[:]}
		actual, ok := open_frame(t, &rig, logical, 2)
		if !ok {return}
		defer close_frame(&rig, actual)
		_, err := prepare_panel(&rig.painter, actual.frame, view, &params)
		if !testing.expect_value(t, err, Error.None) {return}

		rows, re := slice.clone(view.rows, context.temp_allocator)
		if !testing.expect_value(t, re, nil) {return}
		for &row in rows {
			pieces: [dynamic]rl.Piece
			pieces.allocator = context.temp_allocator
			for piece in row.pieces {
				for glyph, i in piece.glyphs {
					part := piece
					part.glyphs = piece.glyphs[i:i+1]
					at := glyph.bytes.from
					if themed {part.style.color = blue}
					switch {
					case (1 <= at && at < 4) || at >= 10: part.style.color = green
					case 5 <= at && at < 8: part.style.color = black
					}
					if _, ae := append(&pieces, part); !testing.expect_value(t, ae, nil) {return}
				}
			}
			row.pieces = pieces[:]
		}
		reference := view
		reference.rows = rows
		params.meta = {}
		expected, ref_ok := open_frame(t, &rig, logical, 2)
		if !ref_ok {return}
		defer close_frame(&rig, expected)
		_, err = prepare_panel(&rig.painter, expected.frame, reference, &params)
		if !testing.expect_value(t, err, Error.None) {return}
		a, b := frame_slabs(&rig, actual), frame_slabs(&rig, expected)
		testing.expect(t, len(a.draws) > 10)
		testing.expectf(t, slice.equal(a.draws[:], b.draws[:]), "tint-witness: glyphs must use source bytes and keep token colors under swaps (themed %v)", themed)
		testing.expect(t, slice.equal(a.quads[:], b.quads[:]))

		bad := [2]Tint{{{5, 8}, black}, {{1, 6}, green}}
		params.meta.tints = bad[:]
		_, err = prepare_panel(&rig.painter, expected.frame, reference, &params)
		testing.expect_value(t, err, Error.Bad_Meta)
		bad[0], bad[1] = bad[1], bad[0]
		_, err = prepare_panel(&rig.painter, expected.frame, reference, &params)
		testing.expect_value(t, err, Error.Bad_Meta)
	}
}
