#+test
package document_view

import "core:testing"
import "../document"
import "../stream"

@(test)
layout_utf8_offsets_and_multiline_entries :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	body, ok := text(&v)
	testing.expect(t, ok)
	testing.expect_value(t, body, "ab\n😀c\n猫")
	n, _ := line_count(&v)
	testing.expect_value(t, n, uint(3))
	e2, found := entry(&v, 2)
	testing.expect(t, found)
	testing.expect_value(t, e2.start, uint(3))
	testing.expect_value(t, e2.end, uint(12))
	testing.expect_value(t, e2.first_line, uint(1))
	testing.expect_value(t, e2.line_count, uint(2))
	testing.expect_value(t, e2.streaming, true)
	last, _ := last_line(&v, 2)
	testing.expect_value(t, last, uint(2))
	last1, _ := last_line(&v, 1)
	testing.expect_value(t, last1, uint(0))
	_, miss := last_line(&v, 99)
	testing.expect(t, !miss)
	id, start_at, hit := block_of(&v, 1)
	testing.expect(t, hit)
	testing.expect_value(t, id, u64(2))
	testing.expect_value(t, start_at, uint(3))
	id, start_at, hit = block_of(&v, 2)
	testing.expect_value(t, id, u64(2))
	testing.expect_value(t, start_at, uint(3))
	_, _, hit = block_of(&v, 3)
	testing.expect(t, !hit)
	r, _ := line_range(&v, 1)
	expect_range(t, r, 3, 8)
	r, _ = line_range(&v, 2)
	expect_range(t, r, 9, 12)
	_, rok := line_range(&v, 3)
	testing.expect(t, !rok)
}

@(test)
empty_entries_and_trailing_newlines :: proc(t: ^testing.T) {
	feed := [3]stream.Entry_View{{id = 0, content = ""}, {id = 1, content = "日\n\n本\n"}, {id = 2, content = ""}}
	v := open_entries(t, feed[:])
	defer destroy(&v)
	e0, _ := entry_at(&v, 0)
	e1, _ := entry_at(&v, 1)
	e2, _ := entry_at(&v, 2)
	testing.expect_value(t, e0.start, uint(0))
	testing.expect_value(t, e1.start, uint(1))
	testing.expect_value(t, e1.end, uint(10))
	testing.expect_value(t, e2.start, uint(11))
	testing.expect_value(t, e0.first_line, uint(0))
	testing.expect_value(t, e1.first_line, uint(1))
	testing.expect_value(t, e2.first_line, uint(5))
	testing.expect_value(t, e1.line_count, uint(4))
	n, _ := line_count(&v)
	testing.expect_value(t, n, uint(6))
	body, _ := text(&v)
	testing.expect_value(t, len(body), 11)
	// An empty entry still owns its (empty) line.
	id, _, hit := block_of(&v, 5)
	testing.expect(t, hit)
	testing.expect_value(t, id, u64(2))
}

@(test)
empty_stream_has_a_line_but_no_block :: proc(t: ^testing.T) {
	v := open_entries(t, nil)
	defer destroy(&v)
	body, ok := text(&v)
	testing.expect(t, ok)
	testing.expect_value(t, body, "")
	n, _ := line_count(&v)
	testing.expect_value(t, n, uint(1))
	r, rok := line_range(&v, 0)
	testing.expect(t, rok)
	expect_range(t, r, 0, 0)
	_, _, hit := block_of(&v, 0)
	testing.expect(t, !hit)
	c, _ := entry_count(&v)
	testing.expect_value(t, c, uint(0))
	// One empty entry owns line 0.
	one := [1]stream.Entry_View{{id = 5, content = ""}}
	_, err := set_source(&v, one[:])
	testing.expect_value(t, err, Error.None)
	id, _, hit2 := block_of(&v, 0)
	testing.expect(t, hit2)
	testing.expect_value(t, id, u64(5))
}

@(test)
sparse_ids_binary_search_and_duplicates :: proc(t: ^testing.T) {
	feed := [3]stream.Entry_View{{id = max(u64), content = "z"}, {id = 0, content = "a"}, {id = 7, content = "b\nc"}}
	v := open_entries(t, feed[:])
	defer destroy(&v)
	for want in ([3]u64{max(u64), 0, 7}) {
		e, ok := entry(&v, want)
		testing.expect(t, ok)
		testing.expect_value(t, e.id, want)
	}
	_, miss := entry(&v, 8)
	testing.expect(t, !miss)
	e7, _ := entry(&v, 7)
	testing.expect_value(t, e7.first_line, uint(2))
	g := generation(&v)
	dup := [2]stream.Entry_View{{id = 3, content = "x"}, {id = 3, content = "y"}}
	err := refresh_entries(&v, dup[:], 1)
	testing.expect_value(t, err, Error.Invalid_Data)
	testing.expect_value(t, generation(&v), g)
	body, _ := text(&v)
	testing.expect_value(t, body, "z\na\nb\nc")
}

@(test)
rejects_malformed_entries_without_change :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	g := generation(&v)
	bad := [1]stream.Entry_View{{id = 1, content = "\xff"}}
	_, err := set_source(&v, bad[:])
	testing.expect_value(t, err, Error.Invalid_Utf8)
	badrole := [1]stream.Entry_View{{id = 1, role = stream.Role(9), content = "x"}}
	_, err = set_source(&v, badrole[:])
	testing.expect_value(t, err, Error.Invalid_Data)
	testing.expect_value(t, generation(&v), g)
	body, _ := text(&v)
	testing.expect_value(t, body, "ab\n😀c\n猫")
}

@(test)
text_source_lines_use_line_number_ids :: proc(t: ^testing.T) {
	v := open(t)
	defer destroy(&v)
	_, err := set_source(&v, Text_Source{text = "一\r\n二\n\n", language = .PlainText})
	testing.expect_value(t, err, Error.None)
	n, _ := line_count(&v)
	testing.expect_value(t, n, uint(4))
	id, st, ok := block_of(&v, 1)
	testing.expect(t, ok)
	testing.expect_value(t, id, u64(1))
	testing.expect_value(t, st, uint(5)) // after "一\r\n" (3 + CR + LF); CR stays in line 0
	_, _, ok = block_of(&v, 4)
	testing.expect(t, !ok)
	_, eok := entry(&v, 0)
	testing.expect(t, !eok)
}

// Checked helpers (the Lean-modelled decisions).

@(test)
extend_extent_decisions :: proc(t: ^testing.T) {
	e, ok := extend_extent(2, 1, true, 9, 1, LIMIT)
	testing.expect(t, ok)
	testing.expect_value(t, e, Extent{3, 12, 1, 2})
	e, ok = extend_extent(0, 0, false, 0, 0, LIMIT)
	testing.expect(t, ok)
	testing.expect_value(t, e, Extent{0, 0, 0, 1})
	// exact bound and one past
	_, ok = extend_extent(0, 0, false, 5, 0, 5)
	testing.expect(t, ok)
	_, ok = extend_extent(0, 0, false, 6, 0, 5)
	testing.expect(t, !ok)
	_, ok = extend_extent(5, 0, true, 0, 0, 5) // separator overflows
	testing.expect(t, !ok)
	_, ok = extend_extent(0, 0, false, 0, 5, 5) // 1 + lf = 6 lines
	testing.expect(t, !ok)
	_, ok = extend_extent(0, 5, false, 0, 0, 5)
	testing.expect(t, !ok)
	_, ok = extend_extent(LIMIT, 0, true, 0, 0, LIMIT)
	testing.expect(t, !ok)
}

@(test)
localize_decisions :: proc(t: ^testing.T) {
	a, b, ok := localize(5, 9, 3, 12)
	testing.expect(t, ok)
	testing.expect_value(t, a, uint(2))
	testing.expect_value(t, b, uint(6))
	_, _, ok = localize(2, 9, 3, 12)
	testing.expect(t, !ok)
	_, _, ok = localize(5, 13, 3, 12)
	testing.expect(t, !ok)
	_, _, ok = localize(9, 5, 3, 12)
	testing.expect(t, !ok)
	_, _, ok = localize(3, 3, 3, 3)
	testing.expect(t, ok)
}

@(test)
anchor_line_decisions :: proc(t: ^testing.T) {
	line, k := decide_anchor_line(false, true, 4, 2, 3, 0, 10)
	testing.expect_value(t, line, uint(5))
	testing.expect_value(t, k, Anchor_Kind.Entry)
	line, k = decide_anchor_line(false, true, 9, 5, 4, 0, 10)
	testing.expect_value(t, line, uint(9)) // clamped to last line
	line, k = decide_anchor_line(false, false, 0, 0, 0, 20, 10)
	testing.expect_value(t, line, uint(9))
	testing.expect_value(t, k, Anchor_Kind.Absolute)
	_, k = decide_anchor_line(false, true, 1, 1, 0, 0, 0)
	testing.expect_value(t, k, Anchor_Kind.No_Lines)
	_, k = decide_anchor_line(true, true, 1, 1, 0, 0, 5)
	testing.expect_value(t, k, Anchor_Kind.Bottom)
	_, k = decide_anchor_line(false, true, max(uint), 3, 2, 0, 5)
	testing.expect_value(t, k, Anchor_Kind.Overflow)
}

@(test)
line_membership_is_guarded :: proc(t: ^testing.T) {
	testing.expect(t, line_in_entry(4, 4, 2))
	testing.expect(t, line_in_entry(5, 4, 2))
	testing.expect(t, !line_in_entry(6, 4, 2))
	testing.expect(t, !line_in_entry(3, 4, 2))
	testing.expect(t, !line_in_entry(0, 0, 0))
}

@(test)
selection_survives_refresh_with_direction :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	testing.expect_value(t, set_selection(&v, document.Selection{anchor = 8, head = 4}), Error.None)
	// 4 is inside the emoji (bytes 3..7): the head floors to 3.
	sel, _ := selection(&v)
	testing.expect_value(t, sel, document.Selection{anchor = 8, head = 3})
	more := [2]stream.Entry_View{{id = 1, content = "ab"}, {id = 2, content = "😀c\n猫猫"}}
	testing.expect_value(t, refresh_entries(&v, more[:], 1), Error.None)
	sel, _ = selection(&v)
	testing.expect_value(t, sel, document.Selection{anchor = 8, head = 3})
	sel_text, _ := selected_text(&v)
	testing.expect_value(t, sel_text, "😀c")
}
