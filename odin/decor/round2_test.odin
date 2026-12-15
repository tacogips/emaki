#+test
package decor

// Round 2 regression tests for odin/decor/review.md findings 1-7.

import "core:mem"
import "core:testing"
import "../document"

@(test)
test_mark_map_through_public :: proc(t: ^testing.T) {
	// Collapse: delete [2,6) over mark [3,5) drops without width.
	_, kept, ok := mark_map_through(mk(3, 5, RED), Edit{2, 6, ""})
	testing.expect(t, ok && !kept, "interior mark collapses")
	// Present zero min_width is presence: the collapsed mark is retained.
	z := Mark{3, 5, Mark_Style{min_width = f32(0)}}
	out, kept2, ok2 := mark_map_through(z, Edit{2, 6, ""})
	testing.expect(t, ok2 && kept2, "zero min_width retains the mark")
	testing.expect_value(t, out, Mark{2, 2, Mark_Style{min_width = f32(0)}})
	// Reversed mapped endpoints with width: [a, max(a,b)).
	out3, kept3, ok3 := mark_map_through(z, Edit{2, 6, "z"})
	testing.expect(t, ok3 && kept3, "reversed endpoints keep width mark")
	testing.expect_value(t, out3, Mark{3, 3, Mark_Style{min_width = f32(0)}})
	// Unordered edit and offset overflow report ok = false.
	_, _, ok4 := mark_map_through(mk(1, 2), Edit{5, 1, ""})
	testing.expect(t, !ok4, "unordered edit is not ok")
	big := Mark{0, max(uint) - 1, {}}
	_, _, ok5 := mark_map_through(big, Edit{0, 0, "xxxx"})
	testing.expect(t, !ok5, "offset overflow is not ok")
	// Multibyte: insertion at a mark start moves it (After), at its end does not (Before).
	out6, kept6, ok6 := mark_map_through(mk(3, 6, RED), Edit{3, 3, "é"})
	testing.expect(t, ok6 && kept6, "insertion keeps mark")
	testing.expect_value(t, out6, mk(5, 8, RED))
	out7, _, _ := mark_map_through(mk(3, 6, RED), Edit{6, 6, "é"})
	testing.expect_value(t, out7, mk(3, 6, RED))
}

@(test)
test_resolve_blob_excludes_dropped_formats :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "abcdefgh\n", a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	gm := Gutter_Marker{"mark", RED}
	fs := []Line_Format {
		Line_Format{3, Line_Format_Style{gutter_marker = gm}},
		Line_Format{4, Line_Format_Style{gutter_marker = gm}},
	}
	testing.expect_value(t, store_set_line_formats(&s, "o", fs, 9), Error.None)
	// Edit [2,6) drops both interior anchors.
	testing.expect_value(t, store_map_through_edit(&s, Edit{2, 6, "é"}), Error.None)
	testing.expect_value(t, store_line_format_count(&s), uint(0))
	r, err := store_resolve_line_formats(&s, &doc, a)
	testing.expect_value(t, err, Error.None)
	defer resolved_destroy(&r)
	testing.expect_value(t, len(r.rows), 0)
	testing.expect_value(t, len(r.blob), 0)

	// Partial survival: blob holds only surviving markers.
	fs2 := []Line_Format {
		Line_Format{1, Line_Format_Style{gutter_marker = gm}},
		Line_Format{4, Line_Format_Style{gutter_marker = Gutter_Marker{"zzzzzz", BLUE}}},
	}
	testing.expect_value(t, store_set_line_formats(&s, "p", fs2, 9), Error.None)
	testing.expect_value(t, store_map_through_edit(&s, Edit{2, 6, ""}), Error.None)
	r2, err2 := store_resolve_line_formats(&s, &doc, a)
	testing.expect_value(t, err2, Error.None)
	defer resolved_destroy(&r2)
	testing.expect_value(t, len(r2.rows), 1)
	testing.expect_value(t, len(r2.blob), 4)
	if len(r2.rows) == 1 {
		g, _ := r2.rows[0].style.gutter_marker.?
		testing.expect_value(t, g.text, "mark")
	}
}

@(test)
test_oom_resolve_after_drop_needs_no_dead_bytes :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "abcdefgh\n", a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	big := make([]u8, 1 << 20, a)
	defer delete(big, a)
	for &c in big {c = 'x'}
	gm := Gutter_Marker{string(big), RED}
	testing.expect_value(t, store_set_line_formats(&s, "o", []Line_Format{Line_Format{4, Line_Format_Style{gutter_marker = gm}}}, 9), Error.None)
	testing.expect_value(t, store_map_through_edit(&s, Edit{2, 6, ""}), Error.None)
	// Everything was dropped: resolution allocates at most the (empty) rows.
	before := tr.current_memory_allocated
	r, err := store_resolve_line_formats(&s, &doc, a)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, tr.current_memory_allocated - before < 64, "no dead marker bytes allocated")
	resolved_destroy(&r)
}

@(test)
test_points_eof_flag_and_stale_tail :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "ab\n", a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	// Marks are set against a larger document, so some points are stale past EOF.
	ms := []Mark{mk_width(1, 1, 2), mk_width(3, 3, 2), mk_width(9, 9, 2), mk_width(12, 12, 2), mk_width(20, 20, 2)}
	testing.expect_value(t, store_set_marks(&s, "o", ms, 30), Error.None)
	idx: Decor_Index
	index_init(&idx, a)
	defer index_destroy(&idx)
	testing.expect_value(t, index_prepare(&idx, &s, &doc, 1), Error.None)
	out := make([dynamic]uint, 0, 4, a)
	defer delete(out)
	// doc_len = 3: window [0,3) sees only the point at 1.
	testing.expect_value(t, index_query_points(&idx, &s, &doc, 1, 0, 3, false, &out), Error.None)
	testing.expect_value(t, len(out), 1)
	// Window reaching EOF without include_eof still excludes the EOF point.
	testing.expect_value(t, index_query_points(&idx, &s, &doc, 1, 0, 100, false, &out), Error.None)
	testing.expect_value(t, len(out), 1)
	// With include_eof exactly the EOF point (ordinal 1) is added; stale points stay out.
	testing.expect_value(t, index_query_points(&idx, &s, &doc, 1, 0, 100, true, &out), Error.None)
	testing.expect_value(t, len(out), 2)
	if len(out) == 2 {
		testing.expect_value(t, out[0], uint(0))
		testing.expect_value(t, out[1], uint(1))
	}
	// The window must reach EOF.
	testing.expect_value(t, index_query_points(&idx, &s, &doc, 1, 0, 2, true, &out), Error.None)
	testing.expect_value(t, len(out), 1)
}

@(test)
test_row_boundaries_clip_to_doc :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "abcd", a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	testing.expect_value(t, store_set_marks(&s, "o", []Mark{mk(1, 3, RED), mk(2, 9, BLUE)}, 20), Error.None)
	idx: Decor_Index
	index_init(&idx, a)
	defer index_destroy(&idx)
	testing.expect_value(t, index_prepare(&idx, &s, &doc, 1), Error.None)
	hits := make([dynamic]uint, 0, 4, a)
	defer delete(hits)
	out := make([dynamic]uint, 0, 4, a)
	defer delete(out)
	testing.expect_value(t, index_query_spans(&idx, &s, &doc, 1, 0, 100, &hits), Error.None)
	testing.expect_value(t, index_row_boundaries(&idx, &s, &doc, 1, hits[:], 0, 100, &out), Error.None)
	// Boundaries 1,2,3 are inside the document; 9 is stale past EOF (4) and omitted.
	testing.expect_value(t, len(out), 3)
	if len(out) == 3 {
		testing.expect_value(t, out[0], uint(1))
		testing.expect_value(t, out[1], uint(2))
		testing.expect_value(t, out[2], uint(3))
	}
}

@(test)
test_oom_sweep_growth_and_retry :: proc(t: ^testing.T) {
	// More than the initial capacity (4) of owners forces reserve() growth;
	// every failing allocation leaves the store intact and a retry succeeds.
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	f: Fail_Alloc
	a := fail_alloc_make(&f, base)
	s := store_new(t, a)
	defer store_destroy(&s)
	names := [?]string{"a", "b", "c", "d", "e", "f"}
	for nm in names {
		for n in 1 ..= 8 {
			arm(&f, n)
			rev := s.revision
			cnt := store_mark_count(&s)
			err := store_set_marks(&s, nm, []Mark{mk(0, 1, RED), mk(1, 2)}, 4)
			if f.failed {
				// Rolled back; the next n retries the same operation.
				testing.expect_value(t, err, Error.Out_Of_Memory)
				testing.expect_value(t, s.revision, rev)
				testing.expect_value(t, store_mark_count(&s), cnt)
				continue
			}
			testing.expect_value(t, err, Error.None)
			break
		}
		arm(&f, 0)
	}
	testing.expect_value(t, store_mark_count(&s), uint(12))
	// Formats growth likewise.
	for nm in names {
		for n in 1 ..= 8 {
			arm(&f, n)
			rev := s.revision
			err := store_set_line_formats(&s, nm, []Line_Format{Line_Format{0, Line_Format_Style{gutter_marker = Gutter_Marker{"m", RED}}}}, 4)
			if f.failed {
				testing.expect_value(t, err, Error.Out_Of_Memory)
				testing.expect_value(t, s.revision, rev)
				continue
			}
			testing.expect_value(t, err, Error.None)
			break
		}
		arm(&f, 0)
	}
	testing.expect_value(t, store_line_format_count(&s), uint(6))
}

@(test)
test_index_prepare_oom_each_allocation :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "abcdef", base)
	defer document.document_destroy(&doc)
	s := store_new(t, base)
	defer store_destroy(&s)
	_ = store_set_marks(&s, "o", []Mark{mk(0, 2, RED), mk_width(3, 3, 1)}, 6)
	_ = store_set_line_formats(&s, "o", []Line_Format{lf(0)}, 6)
	f: Fail_Alloc
	a := fail_alloc_make(&f, base)
	for n in 1 ..= 6 {
		idx: Decor_Index
		index_init(&idx, a)
		arm(&f, n)
		err := index_prepare(&idx, &s, &doc, 1)
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect(t, f.failed, "allocation failed as armed")
		arm(&f, 0)
		testing.expect_value(t, index_prepare(&idx, &s, &doc, 1), Error.None)
		index_destroy(&idx)
	}
}

@(test)
test_default_tokens_read_only_and_midpoint_baseline :: proc(t: ^testing.T) {
	testing.expect_value(t, len(DEFAULT_TOKENS), 30)
	white, _ := rgba_parse_hex("#FFFFFF")
	accent, _ := rgba_parse_hex("#2B8AEF")
	mid := mix_oklab(white, accent, 0.5)
	// Values measured from the compiled Rust baseline palette.rs.
	want := [3]f32{0.609060645, 0.777528286, 0.982224405}
	for i in 0 ..< 3 {
		testing.expectf(t, abs(mid[i] - want[i]) <= 1e-4, "baseline midpoint[%d]: %v vs %v", i, mid[i], want[i])
	}
}
