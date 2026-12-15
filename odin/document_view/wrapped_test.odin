#+test
package document_view

import "core:testing"
import "../lasso"

// Rust layout.rs wrapped_geometry_clipping_and_freshness, reproduced with the
// production publish and controller. The text "猫😀\t。犬。" (17 bytes) wraps
// into two rows of one line: bytes 0..11 (rows y -5..5) and 11..17 (y 5..15),
// shown through the viewport (40, 0, 140, 30). The run 8..11 at x = 150 lies
// outside the viewport. The first sentence ends before row two, so the
// sentence expansion of a stroke over row two selects exactly [11, 17) "犬。".

@(private = "file")
Wrapped :: struct {
	r0:   [2]Run,
	r1:   [1]Run,
	rows: [2]Layout_Row,
}

@(private = "file")
wrapped_fixture :: proc(w: ^Wrapped) {
	w.r0 = {{0, 7, {40, -5, 60, 5}, false}, {8, 11, {150, -5, 160, 5}, false}}
	w.r1 = {{11, 17, {40, 5, 50, 15}, false}}
	w.rows = {
		{line = 0, wrap_index = 0, from = 0, to = 11, box = {40, -5, 140, 5}, runs = w.r0[:]},
		{line = 0, wrap_index = 1, from = 11, to = 17, box = {40, 5, 140, 15}, runs = w.r1[:]},
	}
}

@(test)
wrapped_japanese_rows_clip_and_select_the_second_row_sentence :: proc(t: ^testing.T) {
	text := "猫😀\t。犬。"
	testing.expect_value(t, len(text), 17)
	v := open(t)
	defer destroy(&v)
	_, err := set_source(&v, Text_Source{text = text})
	testing.expect_value(t, err, Error.None)
	vp := lasso.Box{40, 0, 140, 30}
	l := live_of(&v, 1, 1, vp)
	w: Wrapped
	wrapped_fixture(&w)
	_, perr := publish(&v, l, Pass{live = l, rows = w.rows[:]})
	testing.expect_value(t, perr, Error.None)
	fr, ok := frame(&v, l)
	testing.expect(t, ok)
	// the first row is clipped to y >= 0, the run at x = 150 is dropped
	testing.expect_value(t, len(fr.targets), 2)
	if len(fr.targets) == 2 {
		testing.expect_value(t, fr.targets[0], lasso.Target{box = {40, 0, 60, 5}, kind = .Text, id = 0, from = 0, to = 7})
		testing.expect_value(t, fr.targets[1], lasso.Target{box = {40, 5, 50, 15}, kind = .Text, id = 0, from = 11, to = 17})
	}
	// the whole block is the complete line, not the visible pieces
	block, bok := block_text(&v, l, fr.revision, 0)
	testing.expect(t, bok)
	testing.expect_value(t, block, text)

	// a stroke over (41,6)..(46,11) hits only row two
	_, serr := start(&v, lasso.Point{41, 6}, l)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, move(&v, lasso.Point{46, 6}), Error.None)
	testing.expect_value(t, move(&v, lasso.Point{46, 11}), Error.None)
	ev, rerr := release(&v, lasso.Point{41, 11}, l)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted)
	testing.expect_value(t, len(ev.selection.ranges), 1)
	if len(ev.selection.ranges) == 1 {
		testing.expect_value(t, ev.selection.ranges[0], lasso.Text_Range{id = 0, from = 11, to = 17})
	}
	testing.expect_value(t, ev.selection.text, "犬。")
	testing.expect_value(t, len(ev.selection.media), 0)
	sel := ev.selection
	lasso.selection_destroy(&sel)
	testing.expect_value(t, stroke(&v), Stroke{phase = .Idle, token = 1})

	// a stroke over empty space selects nothing and the same geometry stays usable
	_, serr = start(&v, lasso.Point{100, 20}, l)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, move(&v, lasso.Point{110, 20}), Error.None)
	testing.expect_value(t, move(&v, lasso.Point{110, 28}), Error.None)
	ev2, rerr2 := release(&v, lasso.Point{100, 28}, l)
	testing.expect_value(t, rerr2, Error.None)
	testing.expect_value(t, len(ev2.selection.ranges), 0)
	sel2 := ev2.selection
	lasso.selection_destroy(&sel2)
}
