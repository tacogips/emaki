#+test
package document

import "core:mem"
import "core:testing"
import "core:unicode/utf8"

// ---------------------------------------------------------------------------
// Rust unit tests (doc.rs)

@(private = "file")
expect_map :: proc(t: ^testing.T, e: Edit, assoc: Assoc, pos, want: uint, loc := #caller_location) {
	got, ok := edit_map_pos(e, assoc, pos)
	testing.expect(t, ok, "map should succeed", loc = loc)
	testing.expect_value(t, got, want, loc = loc)
}

@(test)
test_edit_length_and_map_pos :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "hello world", a)
	defer document_destroy(&doc)

	edit := edit_make(5, 11, " emaki")
	testing.expect(t, edit_is_wf(edit, document_len(&doc)))
	expect_map(t, edit, .Before, 3, 3)
	expect_map(t, edit, .Before, 7, 5)
	expect_map(t, edit, .After, 7, 11)
	expect_map(t, edit, .Before, 11, 11)
	expect_map(t, edit, .After, 11, 11)
	applied, err := document_apply_edit(&doc, edit)
	testing.expect(t, applied)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, document_text(&doc), "hello emaki")
}

@(test)
test_replacement_endpoints_ignore_association :: proc(t: ^testing.T) {
	edit := edit_make(1, 4, "😀")
	for assoc in Assoc {
		expect_map(t, edit, assoc, 1, 1)
		expect_map(t, edit, assoc, 4, 5)
	}
}

@(test)
test_line_indexing_and_utf8 :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "あいう\nabc\n", a)
	defer document_destroy(&doc)

	testing.expect_value(t, document_line_count(&doc), uint(3))
	testing.expect_value(t, document_line_text(&doc, 0), "あいう")
	testing.expect_value(t, document_line_text(&doc, 1), "abc")
	testing.expect_value(t, document_line_text(&doc, 2), "")
	testing.expect_value(t, document_line_col_to_offset(&doc, 0, 1), uint(3))
	line, col := document_offset_to_line_col(&doc, 3)
	testing.expect_value(t, line, uint(0))
	testing.expect_value(t, col, uint(1))
	off := document_line_col_to_offset(&doc, 1, 2)
	line, col = document_offset_to_line_col(&doc, off)
	testing.expect_value(t, line, uint(1))
	testing.expect_value(t, col, uint(2))
}

@(test)
test_readonly_filter_matches_spec :: proc(t: ^testing.T) {
	testing.expect(t, !allow_transaction(true, true, .Input_Type))
	testing.expect(t, !allow_transaction(true, true, .Delete_Backward))
	testing.expect(t, allow_transaction(true, false, .Selection))
	testing.expect(t, allow_transaction(true, true, .Programmatic))
	testing.expect(t, allow_transaction(false, true, .Input_Type))
}

// All 2 * 2 * 6 = 24 combinations against an explicit table.
@(test)
test_readonly_filter_all_combinations :: proc(t: ^testing.T) {
	rejected := 0
	combos := 0
	for read_only in ([2]bool{false, true}) {
		for changed in ([2]bool{false, true}) {
			for ev in User_Event {
				// Independent restatement: only a read-only, changing user edit is refused.
				refuse := false
				if read_only && changed {
					#partial switch ev {
					case .Input_Type, .Input_Paste, .Delete_Backward, .Delete_Forward:
						refuse = true
					}
				}
				combos += 1
				got := allow_transaction(read_only, changed, ev)
				testing.expectf(t, got == !refuse, "ro=%v changed=%v ev=%v got=%v", read_only, changed, ev, got)
				if refuse {
					rejected += 1
				}
			}
		}
	}
	testing.expect_value(t, combos, 24)
	testing.expect_value(t, rejected, 4)
}

// ---------------------------------------------------------------------------
// Mapping

// Edit (f, t, k bytes) over a 4-byte document. Every row of the design table.
@(test)
test_map_pos_table :: proc(t: ^testing.T) {
	// p < f
	expect_map(t, edit_make(2, 3, "xy"), .Before, 1, 1)
	expect_map(t, edit_make(2, 3, "xy"), .After, 1, 1)
	// p > t: p - (t - f) + k
	expect_map(t, edit_make(1, 3, "xyz"), .Before, 4, 5)
	expect_map(t, edit_make(1, 3, "xyz"), .After, 4, 5)
	// p == f < t
	expect_map(t, edit_make(1, 3, "xyz"), .Before, 1, 1)
	expect_map(t, edit_make(1, 3, "xyz"), .After, 1, 1)
	// f < t == p
	expect_map(t, edit_make(1, 3, "xyz"), .Before, 3, 4)
	expect_map(t, edit_make(1, 3, "xyz"), .After, 3, 4)
	// strictly inside a replacement
	expect_map(t, edit_make(0, 4, "xy"), .Before, 2, 0)
	expect_map(t, edit_make(0, 4, "xy"), .After, 2, 2)
	// point insertion: bias decides
	expect_map(t, edit_make(2, 2, "xy"), .Before, 2, 2)
	expect_map(t, edit_make(2, 2, "xy"), .After, 2, 4)
	// deletion collapses the replaced interval
	expect_map(t, edit_make(1, 3, ""), .Before, 2, 1)
	expect_map(t, edit_make(1, 3, ""), .After, 2, 1)
	expect_map(t, edit_make(1, 3, ""), .After, 3, 1)
}

// Monotone per bias, Before <= After, and in-bounds positions stay in bounds,
// exhaustively over a small box.
@(test)
test_map_pos_properties_exhaustive :: proc(t: ^testing.T) {
	INSERTS := [4]string{"", "x", "xx", "xxx"}
	N :: uint(4)
	cases := 0
	for f in uint(0) ..= N {
		for to in f ..= N {
			for ins in INSERTS {
				e := edit_make(f, to, ins)
				new_len := N - (to - f) + uint(len(ins))
				prev_b, prev_a: uint
				for p in uint(0) ..= N + 3 {
					b, ok_b := edit_map_pos(e, .Before, p)
					af, ok_a := edit_map_pos(e, .After, p)
					testing.expect(t, ok_b && ok_a)
					testing.expect(t, b <= af, "Before <= After")
					if p > 0 {
						testing.expect(t, prev_b <= b, "Before monotone")
						testing.expect(t, prev_a <= af, "After monotone")
					}
					if p <= N {
						testing.expect(t, af <= new_len, "mapped position in bounds")
					}
					prev_b, prev_a = b, af
					cases += 1
				}
			}
		}
	}
	testing.expect(t, cases > 0)
}

@(test)
test_map_pos_overflow_never_wraps :: proc(t: ^testing.T) {
	_, ok := edit_map_pos(edit_make(0, 0, "ab"), .After, max(uint))
	testing.expect(t, !ok, "pos > to with k overflowing must fail")
	got, ok2 := edit_map_pos(edit_make(0, 0, "ab"), .Before, max(uint))
	testing.expect(t, !ok2, "bias does not affect positions past the edit")
	_, ok3 := edit_map_pos(edit_make(max(uint), max(uint), "a"), .After, max(uint))
	testing.expect(t, !ok3, "from + k overflow must fail")
	got, ok3 = edit_map_pos(edit_make(max(uint), max(uint), "a"), .Before, max(uint))
	testing.expect(t, ok3)
	testing.expect_value(t, got, max(uint))
	_, ok4 := edit_map_pos(edit_make(5, 3, ""), .Before, 4)
	testing.expect(t, !ok4, "unordered edit must fail")
	// Positions past EOF still map without slicing.
	expect_map(t, edit_make(1, 2, "ab"), .Before, 1000, 1001)
}

@(test)
test_selection_and_range :: proc(t: ^testing.T) {
	zero: Selection
	testing.expect_value(t, zero, selection_cursor(0))
	reversed := selection_make(7, 3)
	testing.expect_value(t, selection_from(reversed), uint(3))
	testing.expect_value(t, selection_to(reversed), uint(7))
	testing.expect(t, !selection_is_empty(reversed))
	testing.expect(t, selection_is_empty(selection_cursor(4)))
	// Direction survives independent clamping (up to collapse).
	c := selection_clamp(reversed, 5)
	testing.expect_value(t, c, Selection{5, 3})
	testing.expect(t, c.anchor >= c.head)
	c = selection_clamp(selection_make(9, 8), 5)
	testing.expect_value(t, c, Selection{5, 5})
	// Clamp alone can land inside a scalar (it is not boundary-aware).
	testing.expect_value(t, selection_clamp(selection_make(2, 0), 2), Selection{2, 0})

	zero_range: Range
	testing.expect_value(t, zero_range, range_make(0, 0))
	// Overlap includes touching and point ranges; slices exclude the end.
	testing.expect(t, range_overlaps(range_make(0, 3), range_make(3, 5)))
	testing.expect(t, range_overlaps(range_make(3, 3), range_make(0, 3)))
	testing.expect(t, range_overlaps(range_make(3, 3), range_make(3, 3)))
	testing.expect(t, !range_overlaps(range_make(0, 2), range_make(3, 5)))
	testing.expect(t, !range_overlaps(range_make(4, 5), range_make(0, 3)))
}

@(test)
test_range_map_through :: proc(t: ^testing.T) {
	// A collapsed composition at an insertion expands over the insertion.
	r, ok := range_map_through(range_make(2, 2), edit_make(2, 2, "xyz"))
	testing.expect(t, ok)
	testing.expect_value(t, r, Range{2, 5})
	// Touching start of a replacement and strict interior.
	r, ok = range_map_through(range_make(1, 3), edit_make(1, 3, "ab"))
	testing.expect(t, ok)
	testing.expect_value(t, r, Range{1, 3})
	// Deletion collapses.
	r, ok = range_map_through(range_make(0, 4), edit_make(1, 3, ""))
	testing.expect(t, ok)
	testing.expect_value(t, r, Range{0, 2})
	_, ok = range_map_through(range_make(0, max(uint)), edit_make(0, 0, "ab"))
	testing.expect(t, !ok)
}

// ---------------------------------------------------------------------------
// Document: construction, edits, rejection

@(test)
test_empty_and_default_document :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "", a)
	defer document_destroy(&doc)
	testing.expect(t, document_is_empty(&doc))
	testing.expect_value(t, document_len(&doc), uint(0))
	testing.expect_value(t, document_line_count(&doc), uint(1))
	testing.expect_value(t, len(doc.line_starts), 1)
	testing.expect_value(t, doc.line_starts[0], uint(0))
	testing.expect_value(t, document_line_text(&doc, 0), "")
	testing.expect_value(t, document_line_text(&doc, 99), "")
	testing.expect_value(t, document_clamp_char_boundary(&doc, 5), uint(0))
	testing.expect_value(t, document_prev_char_boundary(&doc, 5), uint(0))
	testing.expect_value(t, document_next_char_boundary(&doc, 5), uint(0))
}

@(test)
test_init_rejects_malformed_utf8 :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	bad := [?]string{"\xff", "a\x80", "\xc0\x80", "\xed\xa0\x80", "\xe6\xbc", "\xf8\x88\x80\x80\x80", "\xf4\x90\x80\x80"}
	for s in bad {
		d: Document
		err := document_init(&d, s, a)
		testing.expectf(t, err == .Invalid_Utf8, "%q should be rejected", s)
		testing.expect(t, !d.ready)
	}
	// Embedded NUL and a real U+FFFD are valid.
	good := [?]string{"a\x00b", "\xef\xbf\xbd", "é\U0010ffff"}
	for s in good {
		d := doc_new(t, s, a)
		testing.expect_value(t, document_text(&d), s)
		document_destroy(&d)
	}
}

@(test)
test_apply_edit_rejections_leave_document_unchanged :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "a漢b\nc", a) // a(0) 漢(1..4) b(4) LF(5) c(6) len 7
	defer document_destroy(&doc)
	ref := doc_new(t, "a漢b\nc", a)
	defer document_destroy(&ref)

	rejected := [?]Edit {
		edit_make(0, 8, ""), // past EOF
		edit_make(8, 8, "x"), // from past EOF
		edit_make(3, 2, ""), // unordered
		edit_make(2, 2, "x"), // from inside 漢
		edit_make(1, 3, ""), // to inside 漢
		edit_make(2, 3, ""), // both inside
		edit_make(max(uint), max(uint), ""),
	}
	for e in rejected {
		applied, err := document_apply_edit(&doc, e)
		testing.expectf(t, !applied && err == .None, "edit %v should be rejected", e)
		testing.expect(t, document_equal(&doc, &ref))
	}
	bad_inserts := [?]string{"\xff", "\xed\xa0\x80", "\xc0\x80", "\xe6\xbc", "a\x80"}
	for s in bad_inserts {
		applied, err := document_apply_edit(&doc, edit_make(0, 1, s))
		testing.expectf(t, !applied && err == .Invalid_Utf8, "insert %q should be rejected", s)
		testing.expect(t, document_equal(&doc, &ref))
	}

	// Valid cases: empty edit, NUL, U+FFFD, boundary edits.
	applied, err := document_apply_edit(&doc, edit_make(4, 4, ""))
	testing.expect(t, applied && err == .None)
	testing.expect(t, document_equal(&doc, &ref))
	applied, err = document_apply_edit(&doc, edit_make(0, 0, "\x00"))
	testing.expect(t, applied && err == .None)
	testing.expect_value(t, document_text(&doc), "\x00a漢b\nc")
	applied, err = document_apply_edit(&doc, edit_make(0, 1, "\xef\xbf\xbd"))
	testing.expect(t, applied && err == .None)
	testing.expect_value(t, document_text(&doc), "\xef\xbf\xbda漢b\nc")
	applied, err = document_apply_edit(&doc, edit_make(0, document_len(&doc), ""))
	testing.expect(t, applied && err == .None)
	testing.expect(t, document_is_empty(&doc))
	testing.expect_value(t, document_line_count(&doc), uint(1))
}

// The line index is rebuilt for the new text: starts are 0 plus the byte after
// each LF, strictly increasing, and never inside a scalar.
@(private = "file")
expect_index_valid :: proc(t: ^testing.T, doc: ^Document, loc := #caller_location) {
	text := document_text(doc)
	want := 1
	for i in 0 ..< len(text) {
		if text[i] == '\n' {
			want += 1
		}
	}
	testing.expect_value(t, len(doc.line_starts), want, loc = loc)
	testing.expect_value(t, doc.line_starts[0], uint(0), loc = loc)
	for i in 1 ..< len(doc.line_starts) {
		s := doc.line_starts[i]
		testing.expect(t, s > doc.line_starts[i - 1], "strictly increasing", loc = loc)
		testing.expect(t, s <= uint(len(text)), "start at or before EOF", loc = loc)
		testing.expect_value(t, text[int(s) - 1], u8('\n'), loc = loc)
		testing.expect(t, is_boundary(doc.text[:], s), "scalar boundary", loc = loc)
	}
}

@(test)
test_apply_edit_length_and_index :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "ab\ncd\n", a)
	defer document_destroy(&doc)

	n := document_len(&doc)
	edit := edit_make(1, 4, "X\nY\nZ") // replaces "b\nc"
	applied, _ := document_apply_edit(&doc, edit)
	testing.expect(t, applied)
	testing.expect_value(t, document_len(&doc), n - (edit.to - edit.from) + uint(len(edit.insert)))
	testing.expect_value(t, document_text(&doc), "aX\nY\nZd\n")
	expect_index_valid(t, &doc)
	testing.expect_value(t, document_line_count(&doc), uint(4))
}

// The insertion may point into the very document being edited.
@(test)
test_apply_edit_with_self_borrowed_insert :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "hello", a)
	defer document_destroy(&doc)
	view := document_text(&doc)
	applied, err := document_apply_edit(&doc, edit_make(1, 3, view[0:2]))
	testing.expect(t, applied && err == .None)
	testing.expect_value(t, document_text(&doc), "hhelo")

	doc2 := doc_new(t, "a\nb", a)
	defer document_destroy(&doc2)
	applied, err = document_apply_edit(&doc2, edit_make(1, 1, document_text(&doc2)))
	testing.expect(t, applied && err == .None)
	testing.expect_value(t, document_text(&doc2), "aa\nb\nb")
	testing.expect_value(t, document_line_count(&doc2), uint(3))
	expect_index_valid(t, &doc2)

	doc3 := doc_new(t, "漢😀", a)
	defer document_destroy(&doc3)
	applied, err = document_apply_edit(&doc3, edit_make(3, 3, document_text(&doc3)[3:7]))
	testing.expect(t, applied && err == .None)
	testing.expect_value(t, document_text(&doc3), "漢😀😀")
}

@(test)
test_crlf_trailing_lf_and_blank_lines :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	crlf := doc_new(t, "a\r\nb\n", a)
	defer document_destroy(&crlf)
	testing.expect_value(t, document_line_count(&crlf), uint(3))
	testing.expect_value(t, document_line_text(&crlf, 0), "a\r") // CR stays
	testing.expect_value(t, document_line_text(&crlf, 1), "b")
	testing.expect_value(t, document_line_text(&crlf, 2), "")
	testing.expect_value(t, document_line_at_offset(&crlf, 2), uint(0)) // LF belongs to its line
	testing.expect_value(t, document_line_at_offset(&crlf, 3), uint(1))
	testing.expect_value(t, document_line_at_offset(&crlf, 4), uint(1)) // its LF
	testing.expect_value(t, document_line_at_offset(&crlf, 5), uint(2)) // EOF, after the final LF
	testing.expect_value(t, document_line_at_offset(&crlf, 1000), uint(2))
	r := document_line_range(&crlf, 1)
	testing.expect_value(t, r, Range{3, 4})
	testing.expect_value(t, document_line_range(&crlf, 2), Range{5, 5})

	blanks := doc_new(t, "\n\n", a)
	defer document_destroy(&blanks)
	testing.expect_value(t, document_line_count(&blanks), uint(3))
	for i in uint(0) ..< 3 {
		testing.expect_value(t, document_line_text(&blanks, i), "")
	}
	testing.expect_value(t, document_line_range(&blanks, 0), Range{0, 0})
	testing.expect_value(t, document_line_range(&blanks, 1), Range{1, 1})
	testing.expect_value(t, document_line_range(&blanks, 2), Range{2, 2})
}

@(test)
test_char_boundaries :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "a漢😀b", a) // boundaries 0,1,4,8,9
	defer document_destroy(&doc)

	clamp_want := [?]uint{0, 1, 1, 1, 4, 4, 4, 4, 8, 9, 9, 9}
	for want, off in clamp_want {
		testing.expect_value(t, document_clamp_char_boundary(&doc, uint(off)), want)
	}
	testing.expect_value(t, document_clamp_char_boundary(&doc, max(uint)), uint(9))
	prev_want := [?]uint{0, 0, 0, 0, 1, 1, 1, 1, 4, 8}
	for want, off in prev_want {
		testing.expect_value(t, document_prev_char_boundary(&doc, uint(off)), want)
	}
	next_want := [?]uint{1, 4, 4, 4, 8, 8, 8, 8, 9, 9, 9}
	for want, off in next_want {
		testing.expect_value(t, document_next_char_boundary(&doc, uint(off)), want)
	}
	testing.expect_value(t, document_prev_char_boundary(&doc, max(uint)), uint(8))
	testing.expect_value(t, document_next_char_boundary(&doc, max(uint)), uint(9))
}

@(test)
test_offset_line_col_round_trips :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	texts := [?]string {
		"",
		"a",
		"a漢😀b",
		"あいう\nabc\n",
		"e\xcc\x81x", // combining mark counts as its own scalar
		"\r\n\r\n",
		"\n\n",
		"x\n漢\n😀",
	}
	for text in texts {
		doc := doc_new(t, text, a)
		n := document_len(&doc)
		for off in uint(0) ..= n + 3 {
			clamped := document_clamp_char_boundary(&doc, off)
			testing.expect(t, clamped <= min(off, n))
			testing.expect(t, is_boundary(doc.text[:], clamped))
			line, col := document_offset_to_line_col(&doc, off)
			back := document_line_col_to_offset(&doc, line, col)
			testing.expectf(t, back == clamped, "text=%q off=%d: back=%d clamped=%d", text, off, back, clamped)
			// col counts scalars from line start.
			start := document_line_range(&doc, line).from
			testing.expect_value(t, int(col), count_scalars(text[int(start):int(clamped)]))
			// prev/next move exactly one scalar and stay on boundaries.
			p := document_prev_char_boundary(&doc, off)
			nx := document_next_char_boundary(&doc, off)
			testing.expect(t, is_boundary(doc.text[:], p) && is_boundary(doc.text[:], nx))
			if clamped > 0 {
				testing.expect_value(t, count_scalars(text[int(p):int(clamped)]), 1)
			} else {
				testing.expect_value(t, p, uint(0))
			}
			if clamped < n {
				testing.expect_value(t, count_scalars(text[int(clamped):int(nx)]), 1)
			} else {
				testing.expect_value(t, nx, n)
			}
		}
		document_destroy(&doc)
	}
	// Combining marks count separately.
	doc := doc_new(t, "e\xcc\x81x", a)
	defer document_destroy(&doc)
	_, col := document_offset_to_line_col(&doc, 3)
	testing.expect_value(t, col, uint(2))
	_, col = document_offset_to_line_col(&doc, 4)
	testing.expect_value(t, col, uint(3))
}

@(test)
test_extreme_queries :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "ab\n漢c", a)
	defer document_destroy(&doc)
	big := max(uint)
	testing.expect_value(t, document_line_at_offset(&doc, big), uint(1))
	testing.expect_value(t, document_line_range(&doc, big), Range{3, 7})
	testing.expect_value(t, document_line_text(&doc, big), "漢c")
	testing.expect_value(t, document_line_col_to_offset(&doc, big, big), uint(7))
	testing.expect_value(t, document_line_col_to_offset(&doc, 0, big), uint(2)) // end of line 0, before LF
	testing.expect_value(t, document_line_col_to_offset(&doc, 0, 2), uint(2))
	line, col := document_offset_to_line_col(&doc, big)
	testing.expect_value(t, line, uint(1))
	testing.expect_value(t, col, uint(2))
}

@(test)
test_clone_and_equality :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "x\ny", a)
	defer document_destroy(&doc)
	c: Document
	testing.expect_value(t, document_clone(&c, &doc, a), Error.None)
	defer document_destroy(&c)
	testing.expect(t, document_equal(&doc, &c))
	testing.expect(t, raw_data(doc.text) != raw_data(c.text))
	applied, _ := document_apply_edit(&c, edit_make(0, 0, "z"))
	testing.expect(t, applied)
	testing.expect(t, !document_equal(&doc, &c))
	testing.expect_value(t, document_text(&doc), "x\ny")
}

@(test)
test_owned_edit :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := [?]u8{'h', 'i'}
	o, err := edit_to_owned(edit_make(1, 2, string(src[:])), a)
	testing.expect_value(t, err, Error.None)
	src[0] = 'X'
	testing.expect_value(t, o.insert, "hi") // independent copy
	v := owned_edit_view(o)
	testing.expect_value(t, v, Edit{1, 2, "hi"})
	owned_edit_destroy(&o)
	testing.expect_value(t, o.insert, "")
	_, err = edit_to_owned(edit_make(0, 0, "\xff"), a)
	testing.expect_value(t, err, Error.Invalid_Utf8)
}

// ---------------------------------------------------------------------------
// Lean Char vs UTF-8 bridge

// Lean's mapPos over scalar offsets, restated independently of the byte code.
// k is the insertion length in scalars.
@(private = "file")
lean_map_pos :: proc(f, to, k: int, assoc: Assoc, pos: int) -> int {
	if pos < f {
		return pos
	} else if pos > to {
		return pos - (to - f) + k
	} else if f < to {
		if pos == f {
			return f
		} else if pos == to {
			return f + k
		}
	}
	return f if assoc == .Before else f + k
}

@(test)
test_utf8_scalar_boundary_table :: proc(t: ^testing.T) {
	s := "a漢😀b"
	want := [?]int{0, 1, 4, 8, 9}
	for w, i in want {
		testing.expect_value(t, scalar_to_byte(s, i), w)
	}
	// Replacing scalar [1,2) with 😀: the right edge maps to scalar 2 / byte 5.
	edit := edit_make(1, 4, "😀")
	for assoc in Assoc {
		expect_map(t, edit, assoc, 4, 5)
	}
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, s, a)
	defer document_destroy(&doc)
	applied, _ := document_apply_edit(&doc, edit)
	testing.expect(t, applied)
	testing.expect_value(t, document_text(&doc), "a😀😀b")
	testing.expect_value(t, scalar_to_byte(document_text(&doc), 2), 5)
	// The Lean scalar map of position 2 is scalar 2 (= f + k = 1 + 1).
	testing.expect_value(t, lean_map_pos(1, 2, 1, .After, 2), 2)
}

// mapBytes(encodeEdit(s,e), a, B(s,i)) = B(applyEdit(s,e), mapPos(e,a,i)),
// exhaustively over several texts, scalar edits and inserts.
@(test)
test_utf8_bridge_differential :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	texts := [?]string{"", "a", "a漢😀b", "x\n漢\n😀", "e\xcc\x81\n"}
	inserts := [?]string{"", "x", "漢", "😀", "\n", "😀漢\n", "\xef\xbf\xbd", "\x00"}
	cases := 0
	for s in texts {
		sc := count_scalars(s)
		for f in 0 ..= sc {
			for to in f ..= sc {
				for ins in inserts {
					doc := doc_new(t, s, a)
					e := edit_make(uint(scalar_to_byte(s, f)), uint(scalar_to_byte(s, to)), ins)
					applied, err := document_apply_edit(&doc, e)
					testing.expect(t, applied && err == .None)
					new_text := document_text(&doc)
					k := count_scalars(ins)
					// byte length: N - (t - f) + k_bytes
					testing.expect_value(
						t,
						len(new_text),
						len(s) - (scalar_to_byte(s, to) - scalar_to_byte(s, f)) + len(ins),
					)
					for assoc in Assoc {
						for i in 0 ..= sc {
							got, ok := edit_map_pos(e, assoc, uint(scalar_to_byte(s, i)))
							testing.expect(t, ok)
							mapped_scalar := lean_map_pos(f, to, k, assoc, i)
							testing.expectf(
								t,
								int(got) == scalar_to_byte(new_text, mapped_scalar),
								"s=%q f=%d to=%d ins=%q assoc=%v i=%d: got %d want %d",
								s, f, to, ins, assoc, i, got, scalar_to_byte(new_text, mapped_scalar),
							)
							cases += 1
						}
					}
					document_destroy(&doc)
				}
			}
		}
	}
	testing.expect(t, cases > 1000)
}

// ---------------------------------------------------------------------------
// Lean oracle rows (tests/lean_oracle.rs `doc`, 240 rows, seed 0x0123456789abcdef).
// The expected values are the Lean model (scalar offsets, `List Char`) restated
// in this test; the Odin side runs on UTF-8 bytes and converts to scalar counts.

@(test)
test_oracle_doc_rows :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	original := "a漢😀b"
	offsets := [5]uint{0, 1, 4, 8, 9}
	lean_doc := [4]rune{'a', '漢', '😀', 'b'}
	alphabet := [4]rune{'x', '漢', '😀', '￼'}
	seed: u64 = 0x0123_4567_89ab_cdef
	rows := 0
	for _ in 0 ..< 240 {
		seed ~= seed << 13
		seed ~= seed >> 7
		seed ~= seed << 17
		x := int(seed % 5)
		y := int((seed >> 8) % 5)
		f, to := min(x, y), max(x, y)
		pos := int((seed >> 16) % 5)
		ch := alphabet[int((seed >> 24) % 4)]

		// Lean side (Char lists).
		lean_result: [dynamic]rune
		defer delete(lean_result)
		for i in 0 ..< f {
			append(&lean_result, lean_doc[i])
		}
		append(&lean_result, ch)
		for i in to ..< 4 {
			append(&lean_result, lean_doc[i])
		}
		want_before := lean_map_pos(f, to, 1, .Before, pos)
		want_after := lean_map_pos(f, to, 1, .After, pos)
		want_anchor := min(pos + 2, 4)
		want_head := min(pos, 4)
		want_range_from := lean_map_pos(f, to, 1, .Before, min(f, pos))
		want_range_to := lean_map_pos(f, to, 1, .After, max(to, pos))

		// Odin side (bytes).
		enc, enc_n := utf8.encode_rune(ch)
		edit := edit_make(offsets[f], offsets[to], string(enc[:enc_n]))
		doc := doc_new(t, original, a)
		applied, err := document_apply_edit(&doc, edit)
		testing.expect(t, applied && err == .None)
		new_text := document_text(&doc)
		before, ok1 := edit_map_pos(edit, .Before, offsets[pos])
		after, ok2 := edit_map_pos(edit, .After, offsets[pos])
		testing.expect(t, ok1 && ok2)
		anchor_byte := offsets[pos + 2] if pos + 2 < 5 else uint(len(original)) + 1
		sel := selection_clamp(selection_make(anchor_byte, offsets[pos]), uint(len(original)))
		rng, ok3 := range_map_through(
			range_make(offsets[min(f, pos)], offsets[max(to, pos)]),
			edit,
		)
		testing.expect(t, ok3)

		testing.expect_value(t, count_scalars(new_text[:int(before)]), want_before)
		testing.expect_value(t, count_scalars(new_text[:int(after)]), want_after)
		testing.expect_value(t, count_scalars(original[:int(sel.anchor)]), want_anchor)
		testing.expect_value(t, count_scalars(original[:int(sel.head)]), want_head)
		testing.expect_value(t, count_scalars(new_text[:int(rng.from)]), want_range_from)
		testing.expect_value(t, count_scalars(new_text[:int(rng.to)]), want_range_to)
		testing.expect_value(t, count_scalars(new_text), len(lean_result))
		i := 0
		for r in new_text {
			if i < len(lean_result) {
				testing.expect_value(t, r, lean_result[i])
			}
			i += 1
		}
		document_destroy(&doc)
		rows += 1
	}
	testing.expect_value(t, rows, 240)
}

// ---------------------------------------------------------------------------
// Allocation failure injection

@(test)
test_init_failure_injection :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	ta := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	a := fail_alloc_make(&fa, ta)

	succeeded := false
	for n in 1 ..= 8 {
		arm(&fa, n)
		d: Document
		err := document_init(&d, "ab\ncd", a)
		if fa.failed {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, !d.ready)
		} else {
			testing.expect_value(t, err, Error.None)
			document_destroy(&d)
			succeeded = true
			break
		}
	}
	testing.expect(t, succeeded)
}

@(test)
test_apply_edit_failure_injection :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	ta := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	a := fail_alloc_make(&fa, ta)

	doc := doc_new(t, "ab\ncd", a)
	defer document_destroy(&doc)
	ref := doc_new(t, "ab\ncd", ta)
	defer document_destroy(&ref)

	succeeded := false
	for n in 1 ..= 8 {
		arm(&fa, n)
		applied, err := document_apply_edit(&doc, edit_make(1, 4, "X\nY\n"))
		if fa.failed {
			testing.expect(t, !applied)
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, document_equal(&doc, &ref), "failed edit must leave the document unchanged")
		} else {
			testing.expect(t, applied && err == .None)
			testing.expect_value(t, document_text(&doc), "aX\nY\nd")
			succeeded = true
			break
		}
	}
	testing.expect(t, succeeded)
}

@(test)
swap_contents_transfers_storage_and_allocator_together :: proc(t: ^testing.T) {
	ta, tb: mem.Tracking_Allocator
	a := begin_track(&ta)
	defer end_track(t, &ta)
	b := begin_track(&tb)
	defer end_track(t, &tb)
	left := doc_new(t, "日本\n🙂\n", a)
	defer document_destroy(&left)
	right := doc_new(t, "", b)
	defer document_destroy(&right)
	text := raw_data(document_text(&left))
	starts := raw_data(left.line_starts)
	document_swap_contents(&left, &right)
	testing.expect_value(t, document_text(&left), "")
	testing.expect_value(t, document_line_count(&left), uint(1))
	testing.expect_value(t, document_text(&right), "日本\n🙂\n")
	testing.expect_value(t, document_line_count(&right), uint(3))
	testing.expect(t, raw_data(document_text(&right)) == text && raw_data(right.line_starts) == starts)
	document_swap_contents(&right, &right)
	testing.expect_value(t, document_text(&right), "日本\n🙂\n")
	ok, err := document_apply_edit(&left, edit_make(0, 0, "続き"))
	testing.expect(t, ok && err == .None)
	testing.expect_value(t, document_text(&left), "続き")
}
