#+build darwin
#+test
package metalview

// Row-mapping tests: the executable counterpart of proofs/Verified.lean. Small intervals
// are exhausted against an enumerated oracle, then the production window (taken from
// heightmap.visible_range) is compared with the model under fractional scroll, variable
// heights and above/below spacing. Pure CPU.

import "core:testing"
import "../heightmap"

// Enumerated oracle: the rows F..T-1 in a list, searched linearly.
@(private = "file")
oracle_rows :: proc(w: Window, allocator := context.temp_allocator) -> []uint {
	out := make([dynamic]uint, 0, 8, allocator)
	for r := w.first; r < w.to; r += 1 {
		append(&out, r)
	}
	return out[:]
}

@(private = "file")
oracle_lookup :: proc(rows: []uint, r: uint) -> (uint, bool) {
	for x, i in rows {
		if x == r {
			return uint(i), true
		}
	}
	return 0, false
}

@(test)
test_window_exhaustive_small :: proc(t: ^testing.T) {
	windows := make([dynamic]Window, 0, 64, context.temp_allocator)
	for n in uint(1) ..= 6 {
		for a in uint(0) ..< n {
			for b in uint(0) ..< n {
				w := window_make(n, a, b)
				testing.expect(t, w.first <= w.to && w.to <= n, "F <= T <= N")
				if a <= b {
					testing.expect_value(t, w.to, b + 1)
				}
				rows := oracle_rows(w)
				testing.expect_value(t, uint(len(rows)), window_count(w))
				for r in uint(0) ..< n + 3 {
					slot, ok := window_lookup(w, r)
					oslot, ook := oracle_lookup(rows, r)
					testing.expectf(t, ok == ook && (!ok || slot == oslot), "lookup(%v,%v) = %v,%v oracle %v,%v", w, r, slot, ok, oslot, ook)
					if ok {
						testing.expect_value(t, window_row(w, slot), r)
					}
				}
				for i in uint(0) ..< window_count(w) {
					r := window_row(w, i)
					testing.expect(t, w.first <= r && r < w.to && r < n)
					slot, ok := window_lookup(w, r)
					testing.expect(t, ok && slot == i)
				}
				append(&windows, w)
			}
		}
		// Empty windows lookup nothing.
		e := Window{n, n}
		for r in uint(0) ..< n + 2 {
			_, ok := window_lookup(e, r)
			testing.expect(t, !ok)
		}
		append(&windows, e)
	}
	// Every transition, including disjoint jumps and the empty window on either side.
	for old in windows {
		for next in windows {
			orows := oracle_rows(old)
			for i in uint(0) ..< window_count(next) {
				j, ok := window_reuse_slot(old, next, i)
				oj, ook := oracle_lookup(orows, window_row(next, i))
				testing.expectf(t, ok == ook && (!ok || j == oj), "reuse %v -> %v slot %v", old, next, i)
				if ok {
					testing.expect_value(t, old.first + j, next.first + i)
				}
			}
			// A slot past the new window is never reusable.
			_, past := window_reuse_slot(old, next, window_count(next))
			testing.expect(t, !past)
		}
	}
}

@(test)
test_window_from_range_rejects_bad_ranges :: proc(t: ^testing.T) {
	_, ok := window_from_range(5, 3, 2)
	testing.expect(t, !ok, "from > to")
	_, ok = window_from_range(5, 2, 6)
	testing.expect(t, !ok, "to > n")
	w, ok2 := window_from_range(5, 5, 5)
	testing.expect(t, ok2 && window_count(w) == 0)
	w, ok2 = window_from_range(5, 0, 5)
	testing.expect(t, ok2 && window_count(w) == 5)
}

@(test)
test_window_near_limit_arithmetic :: proc(t: ^testing.T) {
	top := max(uint)
	w, ok := window_from_range(top, top - 3, top)
	testing.expect(t, ok)
	testing.expect_value(t, window_count(w), uint(3))
	slot, found := window_lookup(w, top - 1)
	testing.expect(t, found && slot == 2)
	_, found = window_lookup(w, top)
	testing.expect(t, !found, "T is exclusive even at the limit")
	_, found = window_lookup(w, top - 4)
	testing.expect(t, !found)
	// F + i < N holds for every slot, so no unsigned wrap.
	for i in uint(0) ..< window_count(w) {
		testing.expect(t, window_row(w, i) < top)
	}
	m := window_make(top, top - 1, top - 1)
	testing.expect_value(t, m, Window{top - 1, top})
	// A bottom owner above N clamps.
	testing.expect_value(t, window_make(4, 1, 99), Window{1, 4})
	testing.expect_value(t, window_make(4, 3, 1), Window{3, 3 + 0}) // b < a gives an empty window at a
}

@(test)
test_hit_source_offset :: proc(t: ^testing.T) {
	for p in uint(0) ..= 4 {
		for q in p ..= 6 {
			for k in uint(0) ..= 8 {
				off, ok := hit_source_offset(p, q, k)
				if k <= q - p {
					testing.expect(t, ok && off == p + k && off >= p && off <= q && off - p == k)
				} else {
					testing.expect(t, !ok)
				}
			}
		}
	}
	_, ok := hit_source_offset(5, 2, 0)
	testing.expect(t, !ok, "p > q")
	off, ok2 := hit_source_offset(3, 3, 0)
	testing.expect(t, ok2 && off == 3, "empty interval p = q")
}

// The production window is whatever heightmap.visible_range returns; it must equal the
// model built from the two owners it is defined by.
@(private = "file")
model_window :: proc(hm: ^heightmap.Heightmap, scroll, vh: f32) -> Window {
	n := heightmap.line_count(hm)
	a, _ := heightmap.line_at_height(hm, max(scroll, 0))
	b, _ := heightmap.line_at_height(hm, max(scroll + max(vh, 0), 0))
	return window_make(n, a, b)
}

@(test)
test_window_matches_heightmap_variable_heights :: proc(t: ^testing.T) {
	hm: heightmap.Heightmap
	heightmap.init(&hm, 20)
	defer heightmap.destroy(&hm)
	heightmap.set_line_count(&hm, 40)
	heightmap.set_text_heights(&hm, []heightmap.Text_Update{{3, 31.5}, {4, 7.25}, {20, 55}})
	heightmap.set_blocks(
		&hm,
		[]heightmap.Block_Entry {
			{line = 2, above = 12.5, below = 3},
			{line = 10, above = 0, below = 40, has_text_height = true, text_height = 18},
			{line = 39, above = 9, below = 0},
		},
	)
	total := heightmap.total_height(&hm)
	count := 0
	for s := f32(-5); s < total + 30; s += 3.7 {
		for vh in ([]f32{0.5, 19.9, 20, 20.1, 77.7, 300, 5000}) {
			clamped := heightmap.clamp_scroll(&hm, s, vh)
			from, to := heightmap.visible_range(&hm, clamped, vh)
			w, ok := window_from_range(heightmap.line_count(&hm), from, to)
			testing.expectf(t, ok, "range (%v,%v) at s=%v vh=%v", from, to, s, vh)
			testing.expect_value(t, w, model_window(&hm, clamped, vh))
			// bottom boundary: the owner at exactly scroll + vh is a candidate
			last, _ := heightmap.line_at_height(&hm, max(clamped + vh, 0))
			if window_count(w) > 0 {
				testing.expect_value(t, w.to, min(heightmap.line_count(&hm), max(w.first, last + 1)))
			}
			// band geometry for every candidate uses line_top, not index * height
			for i in uint(0) ..< window_count(w) {
				r := window_row(w, i)
				top, h := row_band(&hm, 10, clamped, r)
				testing.expect_value(t, top, 10 + (heightmap.line_top(&hm, r) - clamped))
				testing.expect_value(t, h, heightmap.text_height(&hm, r))
			}
			count += 1
		}
	}
	testing.expect(t, count > 100)
	// Spacing makes row 2's band start later than 2 * default height.
	top2, _ := row_band(&hm, 0, 0, 2)
	testing.expect(t, top2 != 2 * 20)
}
