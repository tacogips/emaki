#+test
package hop

import "core:slice"
import "core:strings"
import "core:testing"
import "../document"

@(test)
test_scalar_bytes_and_columns_for_mixed_text :: proc(t: ^testing.T) {
	// "é 猫😀": scalar starts 0, 2, 3, 6; EOF 10
	doc, ok := doc_make(t, "é 猫😀")
	if !ok {return}
	defer document.document_destroy(&doc)
	testing.expect_value(t, document.document_len(&doc), uint(10))

	got := scan_bytes(t, &doc, default_scan(0), .Char, ' ')
	defer delete(got)
	testing.expect(t, bytes_equal(got, {2}), "space at byte 2")
	got2 := scan_bytes(t, &doc, default_scan(0), .Char, '猫')
	defer delete(got2)
	testing.expect(t, bytes_equal(got2, {3}), "cat at byte 3")
	got3 := scan_bytes(t, &doc, default_scan(0), .Char, '😀')
	defer delete(got3)
	testing.expect(t, bytes_equal(got3, {6}), "emoji at byte 6")

	targets: [dynamic]Target
	defer delete(targets)
	testing.expect_value(t, scan_targets(&targets, &doc, default_scan(0), .Char, '😀'), Error.None)
	if len(targets) == 1 {
		testing.expect_value(t, targets[0].col, uint(3))
		testing.expect_value(t, targets[0].row, uint(0))
	}
	expect_round_trip(t, &doc, default_scan(0), .Char, '猫')
	expect_round_trip(t, &doc, default_scan(0), .Char, '😀')
	expect_round_trip(t, &doc, default_scan(0), .Char, ' ')
	// head interior to a scalar clamps back to its start: head 1 inside é is 0
	got4 := scan_bytes(t, &doc, default_scan(1), .Char, 'é')
	defer delete(got4)
	testing.expect_value(t, len(got4), 0)
	// head at the second scalar boundary 6 excludes only itself
	got5 := scan_bytes(t, &doc, default_scan(6), .Char, '😀')
	defer delete(got5)
	testing.expect_value(t, len(got5), 0)
}

@(test)
test_blank_line_target_may_be_eof :: proc(t: ^testing.T) {
	doc, ok := doc_make(t, "é 猫😀\n")
	if !ok {return}
	defer document.document_destroy(&doc)
	// row 0 target is the head (excluded); the blank row targets its own start = EOF
	got := scan_bytes(t, &doc, default_scan(0), .Line)
	defer delete(got)
	testing.expect(t, bytes_equal(got, {11}), "blank last row at EOF")
	testing.expect_value(t, document.document_len(&doc), uint(11))
	expect_round_trip(t, &doc, default_scan(0), .Line)
	// trailing row of "a\n"
	d2, ok2 := doc_make(t, "a\n")
	if !ok2 {return}
	defer document.document_destroy(&d2)
	got2 := scan_bytes(t, &d2, default_scan(0), .Line)
	defer delete(got2)
	testing.expect(t, bytes_equal(got2, {2}), "blank trailing row")
}

@(test)
test_word_runs_underscore_and_punctuation :: proc(t: ^testing.T) {
	doc, ok := doc_make(t, "foo_bar, baz-qux 42x é猫")
	if !ok {return}
	defer document.document_destroy(&doc)
	got := scan_bytes(t, &doc, default_scan(0), .Word)
	defer delete(got)
	// foo_bar 0 (head), baz 9, qux 13, 42x 17, é猫 21 (one run)
	testing.expect(t, bytes_equal(got, {9, 13, 17, 21}), "word starts")
	expect_round_trip(t, &doc, default_scan(0), .Word)
	expect_round_trip(t, &doc, default_scan(9), .Word)
}

@(test)
test_line_target_is_first_non_whitespace_or_row_start :: proc(t: ^testing.T) {
	doc, ok := doc_make(t, "x\n  \tfoo\n   \n　bar")
	if !ok {return}
	defer document.document_destroy(&doc)
	// row0 x at 0 (head); row1 first non-ws (after two spaces and a tab) at 5;
	// row2 whitespace-only: its row start; row3 after U+3000 (3 bytes)
	got := scan_bytes(t, &doc, default_scan(0), .Line)
	defer delete(got)
	row2 := document.document_line_range(&doc, 2).from
	row3 := document.document_line_range(&doc, 3).from
	testing.expect(t, bytes_equal(got, {5, row2, row3 + 3}), "line targets")
	expect_round_trip(t, &doc, default_scan(0), .Line)
}

@(test)
test_crlf_isolated_cr_and_trailing_cr :: proc(t: ^testing.T) {
	// the final CR of a CRLF row is not searchable content
	d1, ok1 := doc_make(t, "ab\r\ncd\r\n")
	if !ok1 {return}
	defer document.document_destroy(&d1)
	got1 := scan_bytes(t, &d1, default_scan(0), .Char, '\r')
	defer delete(got1)
	testing.expect_value(t, len(got1), 0)
	// an isolated CR stays
	d2, ok2 := doc_make(t, "a\rb")
	if !ok2 {return}
	defer document.document_destroy(&d2)
	got2 := scan_bytes(t, &d2, default_scan(0), .Char, '\r')
	defer delete(got2)
	testing.expect(t, bytes_equal(got2, {1}), "isolated CR")
	// a CR at the very end (no LF follows) is isolated too
	d3, ok3 := doc_make(t, "x\r\ny\r")
	if !ok3 {return}
	defer document.document_destroy(&d3)
	got3 := scan_bytes(t, &d3, default_scan(0), .Char, '\r')
	defer delete(got3)
	testing.expect(t, bytes_equal(got3, {4}), "trailing CR of the last row")
	expect_round_trip(t, &d3, default_scan(0), .Char, '\r')
}

@(test)
test_replacement_character_tabs_combining_and_zwj :: proc(t: ^testing.T) {
	doc, ok := doc_make(t, "a�b\tc éx \U0001F468‍\U0001F469 y")
	if !ok {return}
	defer document.document_destroy(&doc)
	got := scan_bytes(t, &doc, default_scan(0), .Char, '�')
	defer delete(got)
	testing.expect(t, bytes_equal(got, {1}), "literal U+FFFD")
	got2 := scan_bytes(t, &doc, default_scan(0), .Char, '\t')
	defer delete(got2)
	testing.expect(t, bytes_equal(got2, {5}), "tab")
	targets: [dynamic]Target
	defer delete(targets)
	testing.expect_value(t, scan_targets(&targets, &doc, default_scan(0), .Char, 'x'), Error.None)
	if testing.expect_value(t, len(targets), 1) {
		// a U+FFFD b TAB c SP e U+0301 x: the combining mark counts as its own scalar
		testing.expect_value(t, targets[0].col, uint(8))
		testing.expect_value(t, document.document_line_col_to_offset(&doc, 0, targets[0].col), targets[0].byte)
	}
	expect_round_trip(t, &doc, default_scan(0), .Char, 'y')
	expect_round_trip(t, &doc, default_scan(0), .Char, '\U0001F469')
	expect_round_trip(t, &doc, default_scan(0), .Char, '‍')
	expect_round_trip(t, &doc, default_scan(0), .Word)
}

@(test)
test_smart_case_query :: proc(t: ^testing.T) {
	doc, ok := doc_make(t, "aA a")
	if !ok {return}
	defer document.document_destroy(&doc)
	lower := scan_bytes(t, &doc, default_scan(0), .Char, 'a')
	defer delete(lower)
	testing.expect(t, bytes_equal(lower, {1, 3}), "lowercase query matches both cases")
	upper := scan_bytes(t, &doc, default_scan(0), .Char, 'A')
	defer delete(upper)
	testing.expect(t, bytes_equal(upper, {1}), "uppercase query is exact")
	// non-ASCII queries are exact only
	d2, ok2 := doc_make(t, "éÉ é")
	if !ok2 {return}
	defer document.document_destroy(&d2)
	g := scan_bytes(t, &d2, default_scan(0), .Char, 'é')
	defer delete(g)
	testing.expect(t, bytes_equal(g, {5}), "no non-ASCII case folding")
	testing.expect(t, char_matches('a', 'A'))
	testing.expect(t, !char_matches('A', 'a'))
	testing.expect(t, !char_matches('é', 'É'))
}

@(test)
test_row_interval_and_cursor_row :: proc(t: ^testing.T) {
	doc, ok := doc_make(t, "a b\nc d\ne f")
	if !ok {return}
	defer document.document_destroy(&doc)
	sc := default_scan(0)
	sc.row_from, sc.row_to = 1, 2
	row1 := scan_bytes(t, &doc, sc, .Word)
	defer delete(row1)
	testing.expect(t, bytes_equal(row1, {4, 6}), "only row 1")
	sc.row_from, sc.row_to = 2, 1
	reversed := scan_bytes(t, &doc, sc, .Word)
	defer delete(reversed)
	testing.expect_value(t, len(reversed), 0)
	sc.row_from, sc.row_to = 1, 1
	empty := scan_bytes(t, &doc, sc, .Word)
	defer delete(empty)
	testing.expect_value(t, len(empty), 0)
	sc.row_from, sc.row_to = 10, 20
	beyond := scan_bytes(t, &doc, sc, .Word)
	defer delete(beyond)
	testing.expect_value(t, len(beyond), 0)
	sc.row_from, sc.row_to = 1, 99
	clamped := scan_bytes(t, &doc, sc, .Word)
	defer delete(clamped)
	testing.expect(t, bytes_equal(clamped, {4, 6, 8, 10}), "to clamps to the line count")

	// cursor-row Char: head on row 1 at byte 4; spaces exist on every row
	cr := default_scan(4)
	cr.cursor_row_only = true
	only := scan_bytes(t, &doc, cr, .Char, ' ')
	defer delete(only)
	testing.expect(t, bytes_equal(only, {5}), "only the cursor row")
	// cursor row outside the interval yields nothing
	cr.row_from, cr.row_to = 2, 3
	none := scan_bytes(t, &doc, cr, .Char, ' ')
	defer delete(none)
	testing.expect_value(t, len(none), 0)
}

@(test)
test_ties_nearest_first_and_forward_before_backward :: proc(t: ^testing.T) {
	doc, ok := doc_make(t, "a a a")
	if !ok {return}
	defer document.document_destroy(&doc)
	// head at byte 2 (col 1): byte 0 and byte 4 are both one column away; forward first
	got := scan_bytes(t, &doc, default_scan(2), .Char, 'a')
	defer delete(got)
	testing.expect(t, bytes_equal(got, {4, 0}), "forward before backward")

	// row distance dominates column distance
	d2, ok2 := doc_make(t, "x....\n.....\n....x")
	if !ok2 {return}
	defer document.document_destroy(&d2)
	head := document.document_line_range(&d2, 1).from + 2
	got2 := scan_bytes(t, &d2, default_scan(head), .Char, 'x')
	defer delete(got2)
	// both are one row away; column distances 2 and 2: forward (row 2) first
	last := document.document_line_range(&d2, 2).from + 4
	testing.expect(t, bytes_equal(got2, {last, 0}), "row tie then forward")
}

// Independent comparator: |distance|, forward before backward, then position.
less_by_distance :: proc(a, b: int, data: rawptr) -> bool {
	head := (^int)(data)^
	da := abs(a - head)
	db := abs(b - head)
	if da != db {
		return da < db
	}
	fa := a < head
	fb := b < head
	if fa != fb {
		return !fa
	}
	return a < b
}

// Independent best-4096 selection: late nearest matches must not be dropped.
@(test)
test_late_nearest_matches_survive_the_cap :: proc(t: ^testing.T) {
	n := 6000
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for _ in 0 ..< n {
		strings.write_byte(&b, 'x')
	}
	doc, ok := doc_make(t, strings.to_string(b))
	if !ok {return}
	defer document.document_destroy(&doc)
	for head in ([]int{0, 100, 2999, 5990, 5999}) {
		order := make([dynamic]int)
		defer delete(order)
		for c in 0 ..< n {
			if c != head {
				append(&order, c)
			}
		}
		h := head
		slice.sort_by_with_data(order[:], less_by_distance, &h)
		got := scan_bytes(t, &doc, default_scan(uint(head)), .Char, 'x')
		defer delete(got)
		if !testing.expect_value(t, len(got), MAX_TARGETS) {
			return
		}
		for i in 0 ..< MAX_TARGETS {
			if got[i] != uint(order[i]) {
				testing.expectf(t, false, "head %d rank %d: got %d want %d", head, i, got[i], order[i])
				return
			}
		}
	}
}

Hide_Ctx :: struct {
	skip_row:   uint,
	hide_local: int,
	began:      int,
	ended:      int,
}

hide_begin :: proc(user: rawptr, row: uint, from: uint, line: string, has_lf: bool) -> bool {
	c := (^Hide_Ctx)(user)
	if row == c.skip_row {
		return false
	}
	c.began += 1
	return true
}

hide_anchor :: proc(user: rawptr, local: int) -> (x: f32, visible: bool) {
	c := (^Hide_Ctx)(user)
	return f32(local), local != c.hide_local
}

hide_end :: proc(user: rawptr) {
	c := (^Hide_Ctx)(user)
	c.ended += 1
}

@(test)
test_hidden_anchors_are_filtered_without_promoting_interiors :: proc(t: ^testing.T) {
	doc, ok := doc_make(t, "ab cd\nef gh")
	if !ok {return}
	defer document.document_destroy(&doc)
	ctx := Hide_Ctx {
		skip_row   = 99,
		hide_local = 3, // the start of "cd" in row 0 (and "gh" in row 1)
	}
	sc := default_scan(0)
	sc.filter = Filter {
		user      = &ctx,
		begin_row = hide_begin,
		anchor    = hide_anchor,
		end_row   = hide_end,
	}
	got := scan_bytes(t, &doc, sc, .Word)
	defer delete(got)
	// row 0: 0 is the head, 3 hidden, interior of "cd" never promoted; row 1: "ef" at 6 visible, "gh" hidden
	testing.expect(t, bytes_equal(got, {6}), "hidden starts dropped")
	testing.expect_value(t, ctx.began, 2)
	testing.expect_value(t, ctx.ended, 2)

	// a skipped row neither begins nor ends
	ctx2 := Hide_Ctx {
		skip_row   = 1,
		hide_local = -1,
	}
	sc.filter.user = &ctx2
	got2 := scan_bytes(t, &doc, sc, .Word)
	defer delete(got2)
	testing.expect(t, bytes_equal(got2, {3}), "row 1 skipped")
	testing.expect_value(t, ctx2.began, 1)
	testing.expect_value(t, ctx2.ended, 1)

	// Line: a hidden first non-blank anchor is not moved to column 0
	d2, ok2 := doc_make(t, "  x")
	if !ok2 {return}
	defer document.document_destroy(&d2)
	ctx3 := Hide_Ctx {
		skip_row   = 99,
		hide_local = 2,
	}
	sc3 := default_scan(1)
	sc3.filter = Filter {
		user      = &ctx3,
		begin_row = hide_begin,
		anchor    = hide_anchor,
		end_row   = hide_end,
	}
	got3 := scan_bytes(t, &d2, sc3, .Line)
	defer delete(got3)
	testing.expect_value(t, len(got3), 0)
}

@(test)
test_empty_document_and_failing_allocation :: proc(t: ^testing.T) {
	doc, ok := doc_make(t, "")
	if !ok {return}
	defer document.document_destroy(&doc)
	for kind in ([]Kind{.Word, .Line, .Char}) {
		got := scan_bytes(t, &doc, default_scan(0), kind, 'a')
		defer delete(got)
		testing.expect_value(t, len(got), 0)
	}
	d2, ok2 := doc_make(t, "a b c")
	if !ok2 {return}
	defer document.document_destroy(&d2)
	f := Failing {
		inner     = context.allocator,
		countdown = 0,
	}
	targets := make([dynamic]Target, 0, 0, failing_allocator(&f))
	defer delete(targets)
	testing.expect_value(t, scan_targets(&targets, &d2, default_scan(0), .Word, 0), Error.Allocation)
	testing.expect_value(t, len(targets), 0)
	testing.expect(t, f.failures > 0)
}
