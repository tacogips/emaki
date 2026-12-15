#+test
package page

import "core:mem"
import "core:strings"
import "core:testing"

Ref_Match :: struct {
	start, end: int,
}

// Independent reference: enumerate scalar boundaries, take a match whenever the query is a
// prefix there, then skip past it (greedy, non-overlapping).
ref_find :: proc(text, query: string, out: ^[dynamic]Ref_Match) {
	skip_until := 0
	for _, i in text {
		if i < skip_until {
			continue
		}
		if strings.has_prefix(text[i:], query) {
			append(out, Ref_Match{i, i + len(query)})
			skip_until = i + len(query)
		}
	}
}

@(test)
test_find_cat_in_layer :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	// 猫(0..3) ' ' 😀(4..8) ' ' 猫(9..12)
	text := "猫 😀 猫"
	words := [?]Word_Box{{0, 3, {1, 1, 2, 2}}, {4, 8, {3, 3, 4, 4}}, {9, 12, {5, 5, 6, 6}}}
	blocks := [?]Text_Block{{id = 42, text = text, words = words[:]}}
	layer := Text_Layer {
		blocks = blocks[:],
	}
	list, res := find_text_in_layer(2, layer, "猫", a)
	defer match_list_destroy(&list)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(list.items), 2)
	if len(list.items) != 2 {
		return
	}
	m0 := list.items[0]
	testing.expect_value(t, m0.page, u32(2))
	testing.expect_value(t, m0.block_id, u32(42))
	testing.expect_value(t, m0.start, uint(0))
	testing.expect_value(t, m0.end, uint(3))
	testing.expect_value(t, len(m0.rects), 1)
	testing.expect_value(t, m0.rects[0], Norm_Rect{1, 1, 2, 2})
	m1 := list.items[1]
	testing.expect_value(t, m1.start, uint(9))
	testing.expect_value(t, m1.end, uint(12))
	testing.expect_value(t, len(m1.rects), 1)
	testing.expect_value(t, m1.rects[0], Norm_Rect{5, 5, 6, 6})
}

@(test)
test_find_empty_query_and_missing_layer :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	words := [?]Word_Box{{0, 1, {}}}
	blocks := [?]Text_Block{{id = 1, text = "a", words = words[:]}}
	layer := Text_Layer {
		blocks = blocks[:],
	}
	before := tr.total_allocation_count
	list, res := find_text_in_layer(0, layer, "", a)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(list.items), 0)
	match_list_destroy(&list)
	testing.expect_value(t, tr.total_allocation_count, before)

	// A layer without blocks (or a query that does not occur) is an empty success.
	list, res = find_text_in_layer(0, Text_Layer{}, "x", a)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(list.items), 0)
	match_list_destroy(&list)
	list, res = find_text_in_layer(0, layer, "zz", a)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(list.items), 0)
	match_list_destroy(&list)
}

@(test)
test_find_non_overlapping_and_no_rects :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	blocks := [?]Text_Block{{id = 5, text = "aaa", words = nil}}
	layer := Text_Layer {
		blocks = blocks[:],
	}
	list, res := find_text_in_layer(0, layer, "aa", a)
	defer match_list_destroy(&list)
	testing.expect_value(t, res, Resource_Error.None)
	// "aa" occurs once in "aaa": the scan advances by the full match.
	testing.expect_value(t, len(list.items), 1)
	if len(list.items) == 1 {
		testing.expect_value(t, list.items[0].start, uint(0))
		testing.expect_value(t, list.items[0].end, uint(2))
		// Matches without boxes are kept, with no rectangles.
		testing.expect_value(t, len(list.items[0].rects), 0)
	}
}

@(test)
test_find_words_duplicates_equal_starts_and_overlaps :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	// Words are not required to be disjoint here (no implicit compaction). The predicate is
	// word.start < e && s < word.end, in input order, duplicates kept.
	words := [?]Word_Box {
		{0, 2, {1, 0, 0, 0}},
		{0, 2, {2, 0, 0, 0}}, // duplicate range
		{1, 4, {3, 0, 0, 0}}, // overlaps
		{4, 6, {4, 0, 0, 0}}, // touches e: excluded for the match [1,4)
		{0, 1, {5, 0, 0, 0}}, // ends at s: excluded for the match [1,4)
	}
	blocks := [?]Text_Block{{id = 1, text = "abcdef", words = words[:]}}
	layer := Text_Layer {
		blocks = blocks[:],
	}
	list, res := find_text_in_layer(0, layer, "bcd", a)
	defer match_list_destroy(&list)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(list.items), 1)
	if len(list.items) == 1 {
		m := list.items[0]
		testing.expect_value(t, m.start, uint(1))
		testing.expect_value(t, m.end, uint(4))
		testing.expect_value(t, len(m.rects), 3)
		if len(m.rects) == 3 {
			testing.expect_value(t, m.rects[0].x0, u16(1))
			testing.expect_value(t, m.rects[1].x0, u16(2))
			testing.expect_value(t, m.rects[2].x0, u16(3))
		}
	}
}

@(test)
test_find_combining_marks_and_case :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	// Matching is literal bytes: no normalization and no case folding.
	blocks := [?]Text_Block{{id = 1, text = "é é É", words = nil}}
	layer := Text_Layer {
		blocks = blocks[:],
	}
	list, res := find_text_in_layer(0, layer, "é", a)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(list.items), 1)
	match_list_destroy(&list)
	list, res = find_text_in_layer(0, layer, "é", a)
	testing.expect_value(t, len(list.items), 1)
	match_list_destroy(&list)
	list, res = find_text_in_layer(0, layer, "E", a)
	testing.expect_value(t, len(list.items), 1)
	match_list_destroy(&list)
	// No normalization: precomposed + combining mark does not occur in this text.
	list, res = find_text_in_layer(0, layer, "é́", a)
	testing.expect_value(t, len(list.items), 0)
	match_list_destroy(&list)
}

@(test)
test_find_differential_against_scalar_enumeration :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	texts := [?]string{"", "a", "aaa", "aaaa", "abab", "ababab", "猫猫", "éé", "a猫a猫", "😀a😀", "aa猫aa猫aa", "\n.a\n"}
	queries := [?]string{"a", "aa", "ab", "ba", "猫", "猫a", "e", "́", "é", "😀", "😀a", "\n", ".a", "zz"}
	cases := 0
	for text in texts {
		for query in queries {
			ref := make([dynamic]Ref_Match, 0, 0, a)
			defer delete(ref)
			ref_find(text, query, &ref)

			blocks := [1]Text_Block{{id = 1, text = text, words = nil}}
			layer := Text_Layer {
				blocks = blocks[:],
			}
			list, res := find_text_in_layer(0, layer, query, a)
			defer match_list_destroy(&list)
			testing.expect_value(t, res, Resource_Error.None)
			testing.expectf(t, len(list.items) == len(ref), "%q in %q: got %d want %d", query, text, len(list.items), len(ref))
			if len(list.items) == len(ref) {
				for m, i in list.items {
					testing.expect_value(t, int(m.start), ref[i].start)
					testing.expect_value(t, int(m.end), ref[i].end)
				}
			}
			cases += 1
		}
	}
	testing.expect_value(t, cases, len(texts) * len(queries))
}

@(test)
test_find_never_crosses_blocks :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	blocks := [?]Text_Block{{id = 1, text = "ab"}, {id = 1, text = "cd"}, {id = 2, text = "ab"}}
	layer := Text_Layer {
		blocks = blocks[:],
	}
	list, res := find_text_in_layer(3, layer, "bc", a)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(list.items), 0)
	match_list_destroy(&list)
	list, res = find_text_in_layer(3, layer, "ab", a)
	defer match_list_destroy(&list)
	testing.expect_value(t, len(list.items), 2)
	if len(list.items) == 2 {
		testing.expect_value(t, list.items[0].block_id, u32(1))
		testing.expect_value(t, list.items[1].block_id, u32(2))
	}
}

// ---------------------------------------------------------------------------
// Source-level search

make_search_fake :: proc(pages: []Fake_Page) -> Fake {
	return Fake{pages = pages}
}

@(test)
test_find_text_over_source :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	w0 := [?]Word_Box{{0, 3, {1, 1, 2, 2}}}
	b0 := [?]Text_Block{{id = 10, text = "猫 x", words = w0[:]}}
	b2 := [?]Text_Block{{id = 20, text = "y 猫", words = nil}}
	pages := [?]Fake_Page {
		// Never gated on kind or metadata: a scanned image without OCR is still visited.
		{meta = {1, 1, source_kind_scanned(false)}, has_meta = true, layer = {blocks = b0[:]}, has_layer = true},
		{}, // absent layer is skipped
		{layer = {blocks = b2[:]}, has_layer = true}, // no metadata at all
	}
	fake := make_search_fake(pages[:])
	src := Page_Source {
		state = &fake,
		table = &fake_table,
	}

	// An empty query returns before any source call.
	list, res := find_text(src, "", a)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(list.items), 0)
	testing.expect_value(t, fake.calls, 0)
	match_list_destroy(&list)

	list, res = find_text(src, "猫", a)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(list.items), 2)
	if len(list.items) == 2 {
		testing.expect_value(t, list.items[0].page, u32(0))
		testing.expect_value(t, list.items[0].block_id, u32(10))
		testing.expect_value(t, len(list.items[0].rects), 1)
		testing.expect_value(t, list.items[1].page, u32(2))
		testing.expect_value(t, list.items[1].block_id, u32(20))
		testing.expect_value(t, list.items[1].start, uint(2))
	}
	// Every lease acquired was released before returning, and the results outlive them.
	testing.expect_value(t, fake.acquires, 2)
	testing.expect_value(t, fake.releases, 2)
	if len(list.items) == 2 {
		testing.expect_value(t, list.items[0].rects[0], Norm_Rect{1, 1, 2, 2})
	}
	match_list_destroy(&list)
	testing.expect_value(t, list.items == nil, true)
}

// The source itself allocates from the search allocator: a failure inside
// page_source_text_layer after matches were already collected discards the partial list.
@(test)
test_find_text_source_allocation_failure_after_matches :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	a := fail_alloc_make(&fa, base)

	w0 := [?]Word_Box{{0, 3, {1, 1, 2, 2}}}
	b0 := [?]Text_Block{{id = 10, text = "猫", words = w0[:]}}
	b1 := [?]Text_Block{{id = 11, text = "猫", words = w0[:]}}
	pages := [?]Fake_Page{{layer = {blocks = b0[:]}, has_layer = true}, {layer = {blocks = b1[:]}, has_layer = true}}
	fake := make_search_fake(pages[:])
	fake.alloc_layer = true
	src := Page_Source {
		state = &fake,
		table = &fake_table,
	}

	failures := 0
	failed_on_second_layer := false
	for n in 1 ..= 64 {
		fake.acquires = 0
		fake.releases = 0
		arm(&fa, n)
		list, res := find_text(src, "猫", a)
		testing.expect_value(t, fake.acquires, fake.releases)
		testing.expect(t, fake.scratch == nil)
		if fa.failed {
			failures += 1
			testing.expect_value(t, res, Resource_Error.Out_Of_Memory)
			testing.expect_value(t, len(list.items), 0)
			// Page 0 already acquired and released a lease before this failure.
			if fake.acquires == 1 {
				failed_on_second_layer = true
			}
		} else {
			testing.expect_value(t, res, Resource_Error.None)
			testing.expect_value(t, len(list.items), 2)
			match_list_destroy(&list)
			break
		}
	}
	testing.expect(t, failures > 0)
	testing.expect(t, failed_on_second_layer)
}

// Results are independent of the lease: invalidating the layer's buffers on release leaves
// the Match_List intact.
@(test)
test_find_text_independent_of_released_buffers :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	w0 := [?]Word_Box{{0, 3, {1, 1, 2, 2}}}
	b0 := [?]Text_Block{{id = 10, text = "猫", words = w0[:]}}
	pages := [?]Fake_Page{{layer = {blocks = b0[:]}, has_layer = true}}
	fake := make_search_fake(pages[:])
	fake.scribble = w0[:]
	src := Page_Source {
		state = &fake,
		table = &fake_table,
	}
	list, res := find_text(src, "猫", a)
	defer match_list_destroy(&list)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, w0[0], Word_Box{})
	testing.expect_value(t, len(list.items), 1)
	if len(list.items) == 1 {
		testing.expect_value(t, len(list.items[0].rects), 1)
		if len(list.items[0].rects) == 1 {
			testing.expect_value(t, list.items[0].rects[0], Norm_Rect{1, 1, 2, 2})
		}
	}
}

// Fail the n-th allocation for every n: a resource status, no partial result, every lease
// released exactly once, and nothing leaked.
@(test)
test_find_text_allocation_failures :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	a := fail_alloc_make(&fa, base)

	w0 := [?]Word_Box{{0, 3, {1, 1, 2, 2}}, {3, 4, {2, 2, 3, 3}}}
	b0 := [?]Text_Block{{id = 10, text = "猫猫", words = w0[:]}}
	b1 := [?]Text_Block{{id = 11, text = "x猫", words = w0[:1]}}
	pages := [?]Fake_Page{{layer = {blocks = b0[:]}, has_layer = true}, {layer = {blocks = b1[:]}, has_layer = true}}
	fake := make_search_fake(pages[:])
	src := Page_Source {
		state = &fake,
		table = &fake_table,
	}

	failures := 0
	succeeded := false
	for n in 1 ..= 64 {
		fake.acquires = 0
		fake.releases = 0
		arm(&fa, n)
		list, res := find_text(src, "猫", a)
		testing.expect_value(t, fake.acquires, fake.releases)
		if fa.failed {
			failures += 1
			testing.expect_value(t, res, Resource_Error.Out_Of_Memory)
			testing.expect_value(t, len(list.items), 0)
		} else {
			testing.expect_value(t, res, Resource_Error.None)
			testing.expect_value(t, len(list.items), 3)
			match_list_destroy(&list)
			succeeded = true
			break
		}
	}
	testing.expect(t, failures > 0)
	testing.expect(t, succeeded)
}
