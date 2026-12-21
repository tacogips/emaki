#+test
package document_view

import "core:testing"
import "../document"

// Rust interaction.rs selection, ordered copy and replacement behavior through
// the public headless API. Pointer hit testing, drag dispatch and clipboard
// writes belong to the host and are recorded as gaps in review.md. Offsets are
// hand-computed UTF-8 bytes.

@(test)
selection_across_blocks_copies_document_order_with_japanese :: proc(t: ^testing.T) {
	// "ab\n😀c\n猫": entry 1 is bytes 0..2, entry 2 is bytes 3..12
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	doc_text, tok := text(&v)
	testing.expect(t, tok)
	testing.expect_value(t, len(doc_text), 12)

	// a drag from inside entry 1 into the middle of 猫 floors the head to 9
	testing.expect_value(t, set_selection(&v, document.Selection{1, 10}), Error.None)
	sel, _ := selection(&v)
	testing.expect_value(t, sel, document.Selection{1, 9})
	got, _ := selected_text(&v)
	testing.expect_value(t, got, "b\n😀c\n")

	// a reversed drag copies the same ordered text
	testing.expect_value(t, set_selection(&v, document.Selection{10, 1}), Error.None)
	got, _ = selected_text(&v)
	testing.expect_value(t, got, "b\n😀c\n")

	// a point inside the emoji floors to its start at byte 3
	testing.expect_value(t, set_selection(&v, document.Selection{5, 12}), Error.None)
	sel, _ = selection(&v)
	testing.expect_value(t, sel, document.Selection{3, 12})
	got, _ = selected_text(&v)
	testing.expect_value(t, got, "😀c\n猫")
}

@(test)
selection_floors_japanese_scalars_clamps_eof_and_advances_once :: proc(t: ^testing.T) {
	// あ 0..3, い 3..6, LF 6, う 7..10
	v := open(t)
	defer destroy(&v)
	_, err := set_source(&v, Text_Source{text = "あい\nう"})
	testing.expect_value(t, err, Error.None)
	g0 := generation(&v)
	testing.expect_value(t, set_selection(&v, document.Selection{4, 8}), Error.None)
	sel, _ := selection(&v)
	testing.expect_value(t, sel, document.Selection{3, 7})
	got, _ := selected_text(&v)
	testing.expect_value(t, got, "い\n")
	testing.expect_value(t, generation(&v), g0 + 1)

	// the same selection after flooring is a no-op
	testing.expect_value(t, set_selection(&v, document.Selection{5, 9}), Error.None)
	testing.expect_value(t, generation(&v), g0 + 1)

	testing.expect_value(t, set_selection(&v, document.Selection{0, 99}), Error.None)
	sel, _ = selection(&v)
	testing.expect_value(t, sel, document.Selection{0, 10})
	got, _ = selected_text(&v)
	testing.expect_value(t, got, "あい\nう")
}

@(test)
line_and_block_boundaries_follow_entry_and_text_sources :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	n, _ := line_count(&v)
	testing.expect_value(t, n, 3)
	r, ok := line_range(&v, 1)
	testing.expect(t, ok)
	expect_range(t, r, 3, 8)
	r, ok = line_range(&v, 2)
	testing.expect(t, ok)
	expect_range(t, r, 9, 12)
	_, ok = line_range(&v, 3)
	testing.expect(t, !ok)
	id, start, bok := block_of(&v, 0)
	testing.expect(t, bok)
	testing.expect_value(t, id, 1)
	testing.expect_value(t, start, 0)
	// both lines of the second entry belong to one block starting at byte 3
	for line in 1 ..= 2 {
		id, start, bok = block_of(&v, uint(line))
		testing.expect(t, bok)
		testing.expect_value(t, id, 2)
		testing.expect_value(t, start, 3)
	}
	_, _, bok = block_of(&v, 3)
	testing.expect(t, !bok)

	// plain text uses the line number as the block ID
	_, err := set_source(&v, Text_Source{text = "猫\n犬"})
	testing.expect_value(t, err, Error.None)
	id, start, bok = block_of(&v, 1)
	testing.expect(t, bok)
	testing.expect_value(t, id, 1)
	testing.expect_value(t, start, 4)
}

@(test)
replacement_clears_selection_and_retires_published_frame :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	testing.expect_value(t, set_selection(&v, document.Selection{1, 9}), Error.None)
	l := live_of(&v, 1, 1)
	rows := ab_rows()
	rev, perr := publish(&v, l, Pass{live = l, rows = rows[:]})
	testing.expect_value(t, perr, Error.None)
	_, fok := frame(&v, l)
	testing.expect(t, fok)
	_, bok := block_text(&v, l, rev, 2)
	testing.expect(t, bok)

	_, err := set_source(&v, Text_Source{text = "犬"})
	testing.expect_value(t, err, Error.None)
	sel, _ := selection(&v)
	testing.expect_value(t, sel, document.Selection{0, 0})
	got, _ := selected_text(&v)
	testing.expect_value(t, got, "")
	// the old identity and an unpublished new identity offer no frame or block
	_, fok = frame(&v, l)
	testing.expect(t, !fok)
	nl := live_of(&v, 2, 2)
	_, fok = frame(&v, nl)
	testing.expect(t, !fok)
	_, bok = block_text(&v, nl, rev, 0)
	testing.expect(t, !bok)
	_, bok = block_text(&v, l, rev, 2)
	testing.expect(t, !bok)
}
