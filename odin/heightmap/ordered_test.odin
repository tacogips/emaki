#+test
package heightmap

import "core:mem"
import "core:testing"

// Regression tests for the strictly-increasing fast path in set_text_heights
// and for the unordered/duplicate fallback. Helpers (begin_guard, end_guard,
// entries_equal, NAN_F32, INF_F32) come from heightmap_test.odin.

@(test)
test_set_text_heights_fast_path_ordered :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	hm: Heightmap
	init(&hm, 10, alloc)
	set_line_count(&hm, 6)
	set_blocks(&hm, []Block_Entry{{line = 1, above = 3, below = 4}, {line = 4, above = 0, below = 2}})
	set_text_heights(&hm, []Text_Update{{5, 30}})

	// Strictly increasing lines: first, widget-bearing, plain, last valid,
	// and the out-of-range boundary at line == N.
	updates := []Text_Update{{0, 20}, {1, 25}, {3, 5}, {5, 15}, {6, 99}}
	rev := revision(&hm)
	set_text_heights(&hm, updates)
	testing.expect_value(t, revision(&hm), rev + 1)
	want := []Block_Entry {
		{line = 0, has_text_height = true, text_height = 20},
		{line = 1, above = 3, below = 4, has_text_height = true, text_height = 25},
		{line = 3, has_text_height = true, text_height = 5},
		{line = 4, above = 0, below = 2},
		{line = 5, has_text_height = true, text_height = 15},
	}
	testing.expect(t, entries_equal(hm.blocks[:], want))
	testing.expect_value(t, cap(hm.blocks), len(want))
	testing.expect_value(t, cap(hm.prefix), len(want) + 1)
	testing.expect_value(t, text_height(&hm, 0), f32(20))
	testing.expect_value(t, text_height(&hm, 1), f32(25))
	testing.expect_value(t, text_height(&hm, 2), f32(10))
	testing.expect_value(t, text_height(&hm, 5), f32(15))
	testing.expect_value(t, block_above(&hm, 1), f32(3))
	testing.expect_value(t, block_below(&hm, 4), f32(2))
	// 6*10 + widget spacing 9 + override deltas (10 + 15 - 5 + 5).
	testing.expect_value(t, total_height(&hm), f32(94))

	// Reapplying identical ordered input is a no-op (no revision bump).
	set_text_heights(&hm, updates)
	testing.expect_value(t, revision(&hm), rev + 1)

	// Empty input (trivially increasing) clears overrides, keeps spacing.
	set_text_heights(&hm, nil)
	testing.expect_value(t, revision(&hm), rev + 2)
	want_widgets := []Block_Entry{{line = 1, above = 3, below = 4}, {line = 4, above = 0, below = 2}}
	testing.expect(t, entries_equal(hm.blocks[:], want_widgets))
	set_text_heights(&hm, nil)
	testing.expect_value(t, revision(&hm), rev + 2)
	destroy(&hm)
	end_guard(t, &g)
}

@(test)
test_set_text_heights_fast_path_invalid_and_boundaries :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)

	// Invalid values interleaved in strictly increasing order are skipped;
	// line N-1 is kept, line N and max(uint) are rejected.
	hm: Heightmap
	init(&hm, 10, alloc)
	set_line_count(&hm, 10)
	set_text_heights(
		&hm,
		[]Text_Update {
			{0, NAN_F32},
			{1, INF_F32},
			{2, 0},
			{3, -5},
			{4, 10}, // equal to H
			{5, 7},
			{9, 20}, // N-1 boundary
			{10, 20}, // == N boundary
			{max(uint), 20},
		},
	)
	want := []Block_Entry {
		{line = 5, has_text_height = true, text_height = 7},
		{line = 9, has_text_height = true, text_height = 20},
	}
	testing.expect(t, entries_equal(hm.blocks[:], want))
	destroy(&hm)

	// Epsilon neighbours on the fast path: |delta| == EPSILON is rejected,
	// 2*EPSILON is kept, on both sides of H.
	hm2: Heightmap
	init(&hm2, 1, alloc)
	set_line_count(&hm2, 3)
	set_text_heights(&hm2, []Text_Update{{0, 1 + EPSILON}, {1, 1 + 2 * EPSILON}, {2, 1 - EPSILON}})
	want2 := []Block_Entry{{line = 1, has_text_height = true, text_height = 1 + 2 * EPSILON}}
	testing.expect(t, entries_equal(hm2.blocks[:], want2))
	destroy(&hm2)

	// Empty map (N == 0): every line is out of range, no revision bump.
	hm3: Heightmap
	init(&hm3, 10, alloc)
	set_text_heights(&hm3, []Text_Update{{0, 20}, {1, 30}})
	testing.expect_value(t, len(hm3.blocks), 0)
	testing.expect_value(t, revision(&hm3), u64(0))
	destroy(&hm3)

	// Single entry is trivially increasing; sparse lines in a huge map.
	hm4: Heightmap
	init(&hm4, 10, alloc)
	set_line_count(&hm4, 1_000_000)
	set_text_heights(&hm4, []Text_Update{{0, 20}, {999_999, 30}})
	testing.expect_value(t, len(hm4.blocks), 2)
	testing.expect_value(t, cap(hm4.blocks), 2)
	testing.expect_value(t, text_height(&hm4, 0), f32(20))
	testing.expect_value(t, text_height(&hm4, 999_999), f32(30))
	testing.expect_value(t, text_height(&hm4, 500_000), f32(10))
	testing.expect_value(t, total_height(&hm4), f32(10_000_030))
	destroy(&hm4)

	// All-invalid ordered input over widget spacing only is a no-op.
	hm5: Heightmap
	init(&hm5, 10, alloc)
	set_line_count(&hm5, 4)
	set_blocks(&hm5, []Block_Entry{{line = 1, above = 3, below = 4}})
	rev := revision(&hm5)
	set_text_heights(&hm5, []Text_Update{{0, 10}, {2, NAN_F32}, {3, 10}})
	testing.expect_value(t, revision(&hm5), rev)
	testing.expect_value(t, block_above(&hm5, 1), f32(3))
	destroy(&hm5)

	end_guard(t, &g)
}

@(test)
test_set_text_heights_fallback_unordered_duplicates :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	hm: Heightmap
	init(&hm, 10, alloc)
	set_line_count(&hm, 6)
	set_blocks(&hm, []Block_Entry{{line = 1, above = 3, below = 4}, {line = 4, above = 0, below = 2}})

	// Unordered with duplicates: last valid wins per line, later rejected
	// values leave the earlier valid candidate intact.
	updates := []Text_Update {
		{5, 22},
		{2, 30},
		{2, 10}, // == H: rejected, 30 stays for now
		{5, 8}, // last valid for line 5
		{3, NAN_F32}, // rejected: no entry for line 3
		{2, 31}, // last valid for line 2
		{9, 99}, // out of range
		{0, 20},
	}
	rev := revision(&hm)
	set_text_heights(&hm, updates)
	testing.expect_value(t, revision(&hm), rev + 1)
	want := []Block_Entry {
		{line = 0, has_text_height = true, text_height = 20},
		{line = 1, above = 3, below = 4},
		{line = 2, has_text_height = true, text_height = 31},
		{line = 4, above = 0, below = 2},
		{line = 5, has_text_height = true, text_height = 8},
	}
	testing.expect(t, entries_equal(hm.blocks[:], want))
	set_text_heights(&hm, updates) // identical fallback input: no-op
	testing.expect_value(t, revision(&hm), rev + 1)

	// Equal adjacent lines are not strictly increasing: duplicate falls
	// back and the last valid value wins (no duplicated entries).
	set_text_heights(&hm, []Text_Update{{1, 20}, {1, 25}})
	testing.expect_value(t, text_height(&hm, 1), f32(25))
	// Line 1 merged entry plus the preserved widget-only line 4.
	testing.expect_value(t, len(hm.blocks), 2)

	// Strictly decreasing pair falls back and both entries survive.
	set_text_heights(&hm, []Text_Update{{3, 30}, {1, 20}})
	testing.expect_value(t, text_height(&hm, 3), f32(30))
	testing.expect_value(t, text_height(&hm, 1), f32(20))
	// Lines 1 and 3 overrides plus the preserved widget-only line 4.
	testing.expect_value(t, len(hm.blocks), 3)
	destroy(&hm)
	end_guard(t, &g)
}

cmp_setup_twin :: proc(hm: ^Heightmap) {
	set_line_count(hm, 8)
	set_blocks(hm, []Block_Entry{{line = 2, above = 1, below = 2}, {line = 6, above = 0, below = 3}})
	set_text_heights(hm, []Text_Update{{7, 40}})
}

@(test)
test_set_text_heights_fast_matches_fallback :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	a, b: Heightmap
	init(&a, 10, alloc)
	init(&b, 10, alloc)
	cmp_setup_twin(&a)
	cmp_setup_twin(&b)

	// Same logical result via ordered fast input (with invalid lines
	// interleaved) and via unordered duplicate input whose rejected
	// trailers must not overwrite the valid values.
	set_text_heights(&a, []Text_Update{{0, 20}, {2, 25}, {4, NAN_F32}, {5, 5}, {7, 15}, {8, 99}})
	set_text_heights(
		&b,
		[]Text_Update{{7, 15}, {5, 99}, {5, 5}, {8, 99}, {2, 25}, {0, 1}, {0, 20}, {4, NAN_F32}, {4, -1}},
	)
	testing.expect(t, entries_equal(a.blocks[:], b.blocks[:]))
	testing.expect_value(t, revision(&a), revision(&b))
	testing.expect_value(t, total_height(&a), total_height(&b))
	testing.expect_value(t, cap(a.blocks), cap(b.blocks))
	// 8*10 + widgets (3 + 3) + deltas (10 + 15 - 5 + 5).
	testing.expect_value(t, total_height(&a), f32(111))

	// Clearing both (empty is trivially increasing) keeps only spacing.
	set_text_heights(&a, nil)
	set_text_heights(&b, nil)
	testing.expect(t, entries_equal(a.blocks[:], b.blocks[:]))
	testing.expect_value(t, revision(&a), revision(&b))
	destroy(&a)
	destroy(&b)
	end_guard(t, &g)
}
