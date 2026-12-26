#+test
package heightmap

import "base:runtime"
import "core:math"
import "core:mem"
import "core:testing"

NAN_F32 := transmute(f32)u32(0x7fc00000)
INF_F32 := transmute(f32)u32(0x7f800000)
NEG_ZERO := transmute(f32)u32(0x80000000)

// ---------------------------------------------------------------------------
// Leak guard: a tracking allocator that must be empty and free of bad frees.

begin_guard :: proc(g: ^mem.Tracking_Allocator) -> runtime.Allocator {
	mem.tracking_allocator_init(g, context.allocator)
	return mem.tracking_allocator(g)
}

end_guard :: proc(t: ^testing.T, g: ^mem.Tracking_Allocator) {
	testing.expect_value(t, len(g.allocation_map), 0)
	testing.expect_value(t, len(g.bad_free_array), 0)
	mem.tracking_allocator_destroy(g)
}

// ---------------------------------------------------------------------------
// Dense Nat-equivalent reference (Emaki/Heightmap.lean, integer geometry).

Ref :: struct {
	h, n:                int,
	above, below, th:    []int,
	start:               []int,
}

ref_new :: proc(h, n: int) -> Ref {
	r := Ref {
		h     = h,
		n     = n,
		above = make([]int, n),
		below = make([]int, n),
		th    = make([]int, n),
		start = make([]int, n + 1),
	}
	for i in 0 ..< n {
		r.th[i] = h
	}
	return r
}

ref_free :: proc(r: ^Ref) {
	delete(r.above)
	delete(r.below)
	delete(r.th)
	delete(r.start)
}

ref_finish :: proc(r: ^Ref) {
	for i in 0 ..< r.n {
		r.start[i + 1] = r.start[i] + r.above[i] + r.th[i] + r.below[i]
	}
}

ref_top :: proc(r: ^Ref, l: int) -> int {
	return r.start[l] + r.above[l]
}

// Lean lineAtHeight (findLineFrom) with the Rust negative-y rule.
ref_at :: proc(r: ^Ref, y: int) -> (line: int, region: int) {
	if r.n == 0 {
		return 0, 1
	}
	if y < 0 {
		return 0, 0 if r.above[0] > 0 else 1
	}
	if y >= r.start[r.n] {
		return r.n - 1, 1
	}
	for l in 0 ..< r.n {
		if y < r.start[l + 1] {
			ab := r.start[l] + r.above[l]
			if y < ab {
				return l, 0
			}
			if y < ab + r.th[l] {
				return l, 1
			}
			return l, 2
		}
	}
	return 0, 1
}

ref_visible :: proc(r: ^Ref, s, v: int) -> (int, int) {
	if r.n == 0 {
		return 0, 0
	}
	vv := max(v, 0)
	from, _ := ref_at(r, max(s, 0))
	last, _ := ref_at(r, max(s + vv, 0))
	return from, min(r.n, max(from, last + 1))
}

ref_clamp :: proc(r: ^Ref, s, v: int) -> int {
	hi := max(r.start[r.n] - max(v, 0), 0)
	return min(max(s, 0), hi)
}

xorshift :: proc(s: u64) -> u64 {
	s := s
	s ~= s << 13
	s ~= s >> 7
	s ~= s << 17
	return s
}

// Compare every observable against the reference for integer geometry.
check_against_ref :: proc(t: ^testing.T, hm: ^Heightmap, r: ^Ref, label: string) {
	n := r.n
	testing.expectf(t, total_height(hm) == f32(r.start[n]), "%s total %v != %d", label, total_height(hm), r.start[n])
	testing.expectf(t, line_start(hm, uint(n)) == f32(r.start[n]), "%s start(N)", label)
	for l in 0 ..< n {
		ul := uint(l)
		testing.expectf(t, line_start(hm, ul) == f32(r.start[l]), "%s start(%d)", label, l)
		testing.expectf(t, line_top(hm, ul) == f32(ref_top(r, l)), "%s top(%d)", label, l)
		testing.expectf(t, text_height(hm, ul) == f32(r.th[l]), "%s text(%d)", label, l)
		testing.expectf(t, block_above(hm, ul) == f32(r.above[l]), "%s above(%d)", label, l)
		testing.expectf(t, block_below(hm, ul) == f32(r.below[l]), "%s below(%d)", label, l)
		// Round trip of every text top.
		got, reg := line_at_height(hm, line_top(hm, ul))
		testing.expectf(t, got == ul && reg == .Text, "%s round trip %d got (%d,%v)", label, l, got, reg)
	}
	total := r.start[n]
	for y in -3 ..= total + 3 {
		wl, wr := ref_at(r, y)
		gl, gr := line_at_height(hm, f32(y))
		testing.expectf(
			t,
			int(gl) == wl && int(gr) == wr,
			"%s line_at_height(%d) got (%d,%v) want (%d,%d)",
			label,
			y,
			gl,
			gr,
			wl,
			wr,
		)
	}
	views := [?]int{-4, 0, 1, 7, total, total + 50}
	for s := -5; s <= total + 5; s += 3 {
		for v in views {
			wf, wt := ref_visible(r, s, v)
			gf, gt := visible_range(hm, f32(s), f32(v))
			testing.expectf(
				t,
				int(gf) == wf && int(gt) == wt,
				"%s visible(%d,%d) got (%d,%d) want (%d,%d)",
				label,
				s,
				v,
				gf,
				gt,
				wf,
				wt,
			)
			testing.expectf(t, clamp_scroll(hm, f32(s), f32(v)) == f32(ref_clamp(r, s, v)), "%s clamp(%d,%d)", label, s, v)
		}
	}
}

// ---------------------------------------------------------------------------
// Acceptance 1: Rust unit case.

@(test)
test_rust_unit_case :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	hm: Heightmap
	init(&hm, 18, alloc)
	set_line_count(&hm, 20)
	set_blocks(&hm, []Block_Entry{{line = 2, above = 10, below = 6}, {line = 7, above = 0, below = 24}})
	set_text_heights(&hm, []Text_Update{{5, 30}})

	for l in uint(0) ..< 20 {
		got, reg := line_at_height(&hm, line_top(&hm, l))
		testing.expect(t, got == l && reg == .Text)
	}
	l, reg := line_at_height(&hm, line_start(&hm, 2) + 2)
	testing.expect(t, l == 2 && reg == .Above)
	l, reg = line_at_height(&hm, line_top(&hm, 2) + 19)
	testing.expect(t, l == 2 && reg == .Below)
	from, to := visible_range(&hm, 0, 100)
	testing.expect(t, from == 0 && to <= 20 && to > from)

	// Dense cross-check of the same geometry.
	r := ref_new(18, 20)
	r.above[2], r.below[2], r.below[7], r.th[5] = 10, 6, 24, 30
	ref_finish(&r)
	check_against_ref(t, &hm, &r, "rust-unit")
	ref_free(&r)

	destroy(&hm)
	end_guard(t, &g)
}

@(test)
test_scroll_examples :: proc(t: ^testing.T) {
	hm: Heightmap
	init(&hm, 10)
	defer destroy(&hm)
	set_line_count(&hm, 3)
	cases := [?][4]f32{{0, 10, 0, 2}, {10, 0, 1, 2}, {-5, 10, 0, 1}, {40, 10, 2, 3}}
	for c in cases {
		f, e := visible_range(&hm, c[0], c[1])
		testing.expectf(t, f32(f) == c[2] && f32(e) == c[3], "visible(%v,%v) = (%d,%d)", c[0], c[1], f, e)
	}
}

// ---------------------------------------------------------------------------
// Acceptance 2: 220 oracle rows (seed 0x0123456789abcdef).

@(test)
test_oracle_rows :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	seed := u64(0x0123456789abcdef)
	for i in 0 ..< 220 {
		seed = xorshift(seed)
		rr :: proc(seed: u64, a: uint, m: u64) -> int {
			return int((seed >> a) % m)
		}
		lh := 1 + rr(seed, 0, 20)
		count := 1 + rr(seed, 8, 15)
		block := rr(seed, 16, u64(count))
		above := rr(seed, 24, 12)
		below := rr(seed, 32, 12)
		th := 1 + rr(seed, 40, 30)
		query := rr(seed, 48, u64(count))
		y := 0 if i == 0 else rr(seed, 10, 350)
		scroll := rr(seed, 20, 350)
		view := rr(seed, 30, 120)

		hm: Heightmap
		init(&hm, f32(lh), alloc)
		set_line_count(&hm, uint(count))
		set_blocks(&hm, []Block_Entry{{line = uint(block), above = f32(above), below = f32(below)}})
		set_text_heights(&hm, []Text_Update{{uint(block), f32(th)}})

		// Lean always stores some th (equivalent geometry when th == H).
		r := ref_new(lh, count)
		r.above[block], r.below[block], r.th[block] = above, below, th
		ref_finish(&r)

		wl, wr := ref_at(&r, y)
		gl, gr := line_at_height(&hm, f32(y))
		wf, wt := ref_visible(&r, scroll, view)
		gf, gt := visible_range(&hm, f32(scroll), f32(view))
		row := [7]int {
			int(line_top(&hm, uint(query))),
			int(total_height(&hm)),
			int(gl),
			int(gr),
			int(gf),
			int(gt),
			int(clamp_scroll(&hm, f32(scroll), f32(view))),
		}
		want := [7]int{ref_top(&r, query), r.start[count], wl, wr, wf, wt, ref_clamp(&r, scroll, view)}
		testing.expectf(t, row == want, "row %d got %v want %v", i, row, want)
		ref_free(&r)
		destroy(&hm)
	}
	end_guard(t, &g)
}

// ---------------------------------------------------------------------------
// Acceptance 3: randomized multi-entry dense comparison.

@(test)
test_multi_entry_dense :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	seed := u64(0x9e3779b97f4a7c15)
	next :: proc(seed: ^u64, m: int) -> int {
		seed^ = xorshift(seed^)
		return int((seed^ >> 11) % u64(m))
	}
	for iter in 0 ..< 300 {
		h := 1 + next(&seed, 9)
		n := next(&seed, 26) // includes the empty map
		hm: Heightmap
		init(&hm, f32(h), alloc)
		set_line_count(&hm, uint(n))
		r := ref_new(h, n)

		widgets := make([dynamic]Block_Entry, context.temp_allocator)
		for _ in 0 ..< next(&seed, 9) {
			line := next(&seed, n + 3)
			a, b := next(&seed, 10), next(&seed, 10)
			append(&widgets, Block_Entry{line = uint(line), above = f32(a), below = f32(b)})
			if line < n {
				r.above[line] += a
				r.below[line] += b
			}
		}
		set_blocks(&hm, widgets[:])

		updates := make([dynamic]Text_Update, context.temp_allocator)
		for _ in 0 ..< next(&seed, 8) {
			line := next(&seed, n + 3)
			height := 1 + next(&seed, 20)
			append(&updates, Text_Update{uint(line), f32(height)})
			if line < n && height != h {
				r.th[line] = height
			}
		}
		set_text_heights(&hm, updates[:])
		ref_finish(&r)
		check_against_ref(t, &hm, &r, "dense")

		// Invariants: sorted unique keys below N, normalized rows.
		for k in 0 ..< len(hm.blocks) {
			e := hm.blocks[k]
			testing.expect(t, e.line < hm.lines)
			testing.expect(t, k == 0 || hm.blocks[k - 1].line < e.line)
			testing.expect(t, e.above != 0 || e.below != 0 || e.has_text_height)
		}
		testing.expect_value(t, len(hm.prefix), len(hm.blocks) + 1)

		// Changing H keeps overrides attached (they stay as explicit heights).
		nh := h + 1 + next(&seed, 5)
		set_line_height(&hm, f32(nh))
		r.h = nh
		for l in 0 ..< n {
			has := false
			idx := lower_bound(hm.blocks[:], uint(l))
			if idx < len(hm.blocks) && hm.blocks[idx].line == uint(l) {
				has = hm.blocks[idx].has_text_height
			}
			r.th[l] = int(text_height(&hm, uint(l))) if has else nh
		}
		ref_finish(&r)
		check_against_ref(t, &hm, &r, "dense-h")

		ref_free(&r)
		destroy(&hm)
		free_all(context.temp_allocator)
		_ = iter
	}
	end_guard(t, &g)
}

// ---------------------------------------------------------------------------
// Mutation and revision rules.

@(test)
test_revision_rules :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	hm: Heightmap
	init(&hm, 10, alloc)
	testing.expect_value(t, revision(&hm), u64(0))
	testing.expect_value(t, line_height(&hm), f32(10))
	testing.expect_value(t, line_count(&hm), uint(0))
	testing.expect_value(t, total_height(&hm), f32(0))

	set_line_height(&hm, 10)
	testing.expect_value(t, revision(&hm), u64(0))
	set_line_height(&hm, 12) // empty maps still bump
	testing.expect_value(t, revision(&hm), u64(1))
	set_line_count(&hm, 5) // no entries before: no bump
	testing.expect_value(t, revision(&hm), u64(1))
	set_line_count(&hm, 5)
	testing.expect_value(t, revision(&hm), u64(1))

	set_blocks(&hm, []Block_Entry{{line = 2, above = 4}})
	testing.expect_value(t, revision(&hm), u64(2))
	set_blocks(&hm, []Block_Entry{{line = 2, above = 4}})
	testing.expect_value(t, revision(&hm), u64(2))
	set_text_heights(&hm, []Text_Update{{2, 20}})
	testing.expect_value(t, revision(&hm), u64(3))
	set_text_heights(&hm, []Text_Update{{2, 20}})
	testing.expect_value(t, revision(&hm), u64(3))

	set_line_height(&hm, 15) // override exists: prefix rebuilt
	testing.expect_value(t, revision(&hm), u64(4))
	testing.expect_value(t, total_height(&hm), f32(5 * 15 + 4 + 5))
	set_line_count(&hm, 8) // growth with entries still bumps
	testing.expect_value(t, revision(&hm), u64(5))
	testing.expect_value(t, total_height(&hm), f32(8 * 15 + 9))
	set_line_count(&hm, 2) // drops line 2
	testing.expect_value(t, revision(&hm), u64(6))
	testing.expect_value(t, len(hm.blocks), 0)
	testing.expect_value(t, total_height(&hm), f32(30))
	set_line_count(&hm, 8) // regrowth never restores
	testing.expect_value(t, revision(&hm), u64(6))
	testing.expect_value(t, total_height(&hm), f32(120))
	destroy(&hm)
	end_guard(t, &g)
}

@(test)
test_explicit_height_equal_to_h_still_applies :: proc(t: ^testing.T) {
	hm: Heightmap
	init(&hm, 15)
	defer destroy(&hm)
	set_line_count(&hm, 4)
	set_text_heights(&hm, []Text_Update{{3, 20}})
	set_line_height(&hm, 20) // override now equals H but is retained
	testing.expect_value(t, len(hm.blocks), 1)
	testing.expect_value(t, total_height(&hm), f32(80))
	set_line_height(&hm, 25)
	testing.expect_value(t, total_height(&hm), f32(4 * 25 - 5))
	testing.expect_value(t, text_height(&hm, 3), f32(20))
}

@(test)
test_set_blocks_rules :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	hm: Heightmap
	init(&hm, 10, alloc)
	set_line_count(&hm, 6)
	set_text_heights(&hm, []Text_Update{{1, 25}, {4, 5}})
	set_blocks(
		&hm,
		[]Block_Entry {
			{line = 1, above = 2, below = 3, has_text_height = true, text_height = 99},
			{line = 1, above = 1, below = 1},
			{line = 9, above = 1, below = 1}, // out of range
			{line = 2, above = -1, below = 1}, // negative: whole row skipped
			{line = 3, above = 0, below = 0}, // empty, no override: dropped
			{line = 5, above = NAN_F32, below = 1},
			{line = 5, above = 1, below = INF_F32},
			{line = 5, above = NEG_ZERO, below = NEG_ZERO}, // signed zero: dropped
		},
	)
	want := []Block_Entry {
		{line = 1, above = 3, below = 4, has_text_height = true, text_height = 25},
		{line = 4, has_text_height = true, text_height = 5},
	}
	testing.expect(t, entries_equal(hm.blocks[:], want))
	testing.expect_value(t, len(hm.prefix), 3)

	rev := revision(&hm)
	set_blocks(&hm, nil) // clears widgets, keeps overrides
	want2 := []Block_Entry {
		{line = 1, has_text_height = true, text_height = 25},
		{line = 4, has_text_height = true, text_height = 5},
	}
	testing.expect(t, entries_equal(hm.blocks[:], want2))
	testing.expect_value(t, revision(&hm), rev + 1)
	set_blocks(&hm, nil)
	testing.expect_value(t, revision(&hm), rev + 1)
	destroy(&hm)
	end_guard(t, &g)
}

@(test)
test_set_text_heights_rules :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	hm: Heightmap
	init(&hm, 10, alloc)
	set_line_count(&hm, 6)
	set_blocks(&hm, []Block_Entry{{line = 1, above = 3, below = 4}})
	set_text_heights(&hm, []Text_Update{{4, 5}})
	set_text_heights(
		&hm,
		[]Text_Update {
			{2, 30},
			{2, 10}, // equals H: rejected, earlier valid value stays
			{7, 5}, // out of range
			{3, NAN_F32},
			{3, -1},
			{3, 0},
			{3, INF_F32},
			{5, 7},
			{5, 8}, // last valid duplicate wins
		},
	)
	want := []Block_Entry {
		{line = 1, above = 3, below = 4},
		{line = 2, has_text_height = true, text_height = 30},
		{line = 5, has_text_height = true, text_height = 8},
	}
	testing.expect(t, entries_equal(hm.blocks[:], want))
	rev := revision(&hm)
	set_text_heights(&hm, nil) // clears overrides, keeps spacing
	testing.expect(t, entries_equal(hm.blocks[:], want[:1]))
	testing.expect_value(t, revision(&hm), rev + 1)
	set_text_heights(&hm, []Text_Update{{0, 10}, {1, 10}}) // all rejected
	testing.expect_value(t, revision(&hm), rev + 1)
	destroy(&hm)
	end_guard(t, &g)
}

@(test)
test_epsilon_neighbors :: proc(t: ^testing.T) {
	hm: Heightmap
	init(&hm, 1)
	defer destroy(&hm)
	set_line_count(&hm, 3)
	set_text_heights(&hm, []Text_Update{{1, 1 + EPSILON}})
	testing.expect_value(t, len(hm.blocks), 0)
	set_text_heights(&hm, []Text_Update{{1, 1 + 2 * EPSILON}})
	testing.expect_value(t, len(hm.blocks), 1)
	rev := revision(&hm)
	set_line_height(&hm, 1 + EPSILON)
	testing.expect_value(t, revision(&hm), rev)
	set_line_height(&hm, 1 + 2 * EPSILON)
	testing.expect_value(t, revision(&hm), rev + 1)
}

@(test)
test_clone_independence :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	a: Heightmap
	init(&a, 10, alloc)
	set_line_count(&a, 5)
	set_blocks(&a, []Block_Entry{{line = 1, above = 2, below = 2}})
	set_text_heights(&a, []Text_Update{{3, 25}})
	b: Heightmap
	clone(&b, &a, alloc)
	testing.expect_value(t, revision(&b), revision(&a))
	testing.expect_value(t, total_height(&b), total_height(&a))
	set_blocks(&a, nil)
	set_line_count(&a, 1)
	testing.expect_value(t, total_height(&b), f32(5 * 10 + 4 + 15))
	testing.expect_value(t, len(b.blocks), 2)
	set_text_heights(&b, nil)
	testing.expect_value(t, total_height(&a), f32(10))
	destroy(&a)
	destroy(&b)
	end_guard(t, &g)
}

// ---------------------------------------------------------------------------
// Queries: boundaries, nonfinite inputs, saturating casts.

@(test)
test_queries_edge_cases :: proc(t: ^testing.T) {
	hm: Heightmap
	init(&hm, 10)
	defer destroy(&hm)

	// Empty map.
	l, reg := line_at_height(&hm, 5)
	testing.expect(t, l == 0 && reg == .Text)
	f, e := visible_range(&hm, 0, 50)
	testing.expect(t, f == 0 && e == 0)
	testing.expect_value(t, max_scroll(&hm, 5), f32(0))

	set_line_count(&hm, 4)
	set_blocks(&hm, []Block_Entry{{line = 0, above = 5}, {line = 3, below = 7}})
	// total = 40 + 12 = 52.
	testing.expect_value(t, total_height(&hm), f32(52))
	l, reg = line_at_height(&hm, -1) // negative: Above because A(0) > 0
	testing.expect(t, l == 0 && reg == .Above)
	l, reg = line_at_height(&hm, 52) // exact total
	testing.expect(t, l == 3 && reg == .Text)
	l, reg = line_at_height(&hm, INF_F32)
	testing.expect(t, l == 3 && reg == .Text)
	l, reg = line_at_height(&hm, NAN_F32)
	testing.expect(t, l == 0 && reg == .Text)
	l, reg = line_at_height(&hm, 47) // line 3 text ends at 45; below is [45, 52)
	testing.expect(t, l == 3 && reg == .Below)
	l, reg = line_at_height(&hm, 45) // equality advances to Below
	testing.expect(t, l == 3 && reg == .Below)
	l, reg = line_at_height(&hm, 5) // equality advances Above -> Text
	testing.expect(t, l == 0 && reg == .Text)

	// Scrolling.
	testing.expect_value(t, max_scroll(&hm, 20), f32(32))
	testing.expect_value(t, max_scroll(&hm, -5), f32(52))
	testing.expect_value(t, max_scroll(&hm, 1000), f32(0))
	testing.expect_value(t, clamp_scroll(&hm, -3, 20), f32(0))
	testing.expect_value(t, clamp_scroll(&hm, 99, 20), f32(32))
	testing.expect_value(t, clamp_scroll(&hm, 52, 0), f32(52))
	testing.expect(t, math.is_nan(clamp_scroll(&hm, NAN_F32, 20)))
	f, e = visible_range(&hm, NAN_F32, 10)
	testing.expect(t, f == 0 && e == 1)
	f, e = visible_range(&hm, INF_F32, 10)
	testing.expect(t, f == 3 && e == 4)
	f, e = visible_range(&hm, 0, 10_000)
	testing.expect(t, f == 0 && e == 4)
}

@(test)
test_fractional_values :: proc(t: ^testing.T) {
	hm: Heightmap
	init(&hm, 2.5)
	defer destroy(&hm)
	set_line_count(&hm, 4)
	testing.expect_value(t, total_height(&hm), f32(10))
	l, reg := line_at_height(&hm, 7.4)
	testing.expect(t, l == 2 && reg == .Text)
	f, e := visible_range(&hm, -5, 10)
	testing.expect(t, f == 0 && e == 3)
}

@(test)
test_overflow_aggregation :: proc(t: ^testing.T) {
	hm: Heightmap
	init(&hm, 1)
	defer destroy(&hm)
	set_line_count(&hm, 2)
	big := f32(3e38)
	set_blocks(&hm, []Block_Entry{{line = 0, above = big}, {line = 0, above = big}})
	testing.expect(t, math.is_inf(block_above(&hm, 0)))
	l, reg := line_at_height(&hm, 5)
	testing.expect(t, l == 0 && reg == .Above)
}

@(test)
test_saturating_uint :: proc(t: ^testing.T) {
	testing.expect_value(t, saturating_uint(NAN_F32), uint(0))
	testing.expect_value(t, saturating_uint(-1), uint(0))
	testing.expect_value(t, saturating_uint(NEG_ZERO), uint(0))
	testing.expect_value(t, saturating_uint(3.9), uint(3))
	testing.expect_value(t, saturating_uint(18446744073709551616.0), max(uint))
	testing.expect_value(t, saturating_uint(INF_F32), max(uint))
	testing.expect_value(t, fmax(NAN_F32, 2), f32(2))
	testing.expect_value(t, fmax(2, NAN_F32), f32(2))
}

@(test)
test_zeroed_struct_is_uninitialized :: proc(t: ^testing.T) {
	hm: Heightmap
	testing.expect(t, !hm.ready)
	init(&hm, 3)
	testing.expect(t, hm.ready)
	destroy(&hm)
	testing.expect(t, !hm.ready)
}

// ---------------------------------------------------------------------------
// Correction pass: capacity, distinct-line aggregation, reuse after destroy.

@(test)
test_no_dead_capacity :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	hm: Heightmap
	init(&hm, 10, alloc)
	set_line_count(&hm, 50)
	ws: [8]Block_Entry
	for i in 0 ..< 8 {
		ws[i] = Block_Entry{line = uint(i * 3), above = 1, below = 2}
	}
	set_blocks(&hm, ws[:])
	testing.expect_value(t, cap(hm.blocks), 8)
	testing.expect_value(t, cap(hm.prefix), 9)
	set_blocks(&hm, ws[:]) // unchanged: no replacement
	testing.expect_value(t, cap(hm.blocks), 8)
	set_blocks(&hm, nil)
	testing.expect_value(t, len(hm.blocks), 0)
	testing.expect_value(t, cap(hm.blocks), 0)
	testing.expect_value(t, cap(hm.prefix), 1)

	ts: [4]Text_Update
	for i in 0 ..< 4 {
		ts[i] = Text_Update{uint(i), 20}
	}
	set_text_heights(&hm, ts[:])
	testing.expect_value(t, cap(hm.blocks), 4)
	set_line_count(&hm, 2) // shrink keeps exactly the surviving entries
	testing.expect_value(t, len(hm.blocks), 2)
	testing.expect_value(t, cap(hm.blocks), 2)
	testing.expect_value(t, cap(hm.prefix), 3)
	set_line_count(&hm, 0)
	testing.expect_value(t, cap(hm.blocks), 0)
	set_text_heights(&hm, nil)
	testing.expect_value(t, cap(hm.blocks), 0)
	destroy(&hm)
	end_guard(t, &g)
}

@(test)
test_duplicate_summation_order :: proc(t: ^testing.T) {
	hm: Heightmap
	init(&hm, 10)
	defer destroy(&hm)
	set_line_count(&hm, 3)
	// Non-associative f32: input order is preserved per distinct line.
	set_blocks(
		&hm,
		[]Block_Entry {
			{line = 0, above = 16777216, below = 1},
			{line = 1, above = 1, below = 16777216},
			{line = 0, above = 1, below = 1},
			{line = 1, above = 1, below = 1},
			{line = 0, above = 1, below = 1},
			{line = 1, above = 16777216, below = 1},
		},
	)
	testing.expect_value(t, block_above(&hm, 0), f32(16777216))
	testing.expect_value(t, block_below(&hm, 0), f32(3))
	testing.expect_value(t, block_above(&hm, 1), f32(16777218))
	testing.expect_value(t, block_below(&hm, 1), f32(16777216)) // 2^24 + 1 + 1 rounds back
	// Rejected values among duplicates are skipped; last valid height wins.
	set_text_heights(
		&hm,
		[]Text_Update{{2, 30}, {2, NAN_F32}, {2, -1}, {2, 10}, {2, 25}, {2, 99999}, {2, NAN_F32}},
	)
	testing.expect_value(t, text_height(&hm, 2), f32(99999))
}

@(test)
test_reinit_after_destroy_and_clone_reuse :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	a, b: Heightmap
	init(&a, 10, alloc)
	set_line_count(&a, 3)
	set_text_heights(&a, []Text_Update{{1, 20}})
	clone(&b, &a, alloc)
	destroy(&b)
	clone(&b, &a, alloc) // a destroyed destination is fresh again
	testing.expect_value(t, total_height(&b), total_height(&a))
	destroy(&a)
	init(&a, 5, alloc) // re-init after destroy
	testing.expect_value(t, line_count(&a), uint(0))
	testing.expect_value(t, revision(&a), u64(0))
	destroy(&a)
	destroy(&b)
	destroy(&a) // destroying a destroyed map is harmless
	end_guard(t, &g)
}

// ---------------------------------------------------------------------------
// Correction pass 2: nonfinite and signed-zero queries, fractional heights,
// shrink revision and epsilon neighbors below H.

@(test)
test_nonfinite_and_signed_zero_queries :: proc(t: ^testing.T) {
	hm: Heightmap
	init(&hm, 10)
	defer destroy(&hm)
	set_line_count(&hm, 4) // total 40

	l, reg := line_at_height(&hm, -INF_F32)
	testing.expect(t, l == 0 && reg == .Text)
	l, reg = line_at_height(&hm, NEG_ZERO)
	testing.expect(t, l == 0 && reg == .Text)

	cs := clamp_scroll(&hm, NEG_ZERO, 20) // -0 is neither < 0 nor > hi: preserved
	testing.expect_value(t, transmute(u32)cs, u32(0x80000000))
	testing.expect_value(t, clamp_scroll(&hm, -INF_F32, 20), f32(0))
	testing.expect_value(t, clamp_scroll(&hm, INF_F32, 20), f32(20))

	testing.expect_value(t, max_scroll(&hm, NAN_F32), f32(40))
	testing.expect_value(t, max_scroll(&hm, INF_F32), f32(0))
	testing.expect_value(t, max_scroll(&hm, -INF_F32), f32(40))

	f, e := visible_range(&hm, -INF_F32, 10)
	testing.expect(t, f == 0 && e == 1) // Rust clamps after adding the viewport to -Inf.
	f, e = visible_range(&hm, 0, NAN_F32)
	testing.expect(t, f == 0 && e == 1)
	f, e = visible_range(&hm, 0, INF_F32)
	testing.expect(t, f == 0 && e == 4)
	f, e = visible_range(&hm, 0, -INF_F32)
	testing.expect(t, f == 0 && e == 1)
	f, e = visible_range(&hm, NAN_F32, NAN_F32)
	testing.expect(t, f == 0 && e == 1)
}

@(test)
test_non_dyadic_and_extrapolation :: proc(t: ^testing.T) {
	hm: Heightmap
	h := f32(18.3)
	init(&hm, h)
	defer destroy(&hm)
	set_line_count(&hm, 4)
	testing.expect_value(t, total_height(&hm), f32(4) * h)
	testing.expect_value(t, line_start(&hm, 2), f32(2) * h) // exact doubling
	l, reg := line_at_height(&hm, line_start(&hm, 1))
	testing.expect(t, l == 1 && reg == .Text)
	l, reg = line_at_height(&hm, line_start(&hm, 2))
	testing.expect(t, l == 2 && reg == .Text)
	l, reg = line_at_height(&hm, 18.0)
	testing.expect(t, l == 0 && reg == .Text)

	// Past the last line: coordinates extrapolate, lookups use defaults.
	testing.expect_value(t, line_start(&hm, 9), f32(9) * h)
	testing.expect_value(t, text_height(&hm, 9), h)
	testing.expect_value(t, block_above(&hm, 9), f32(0))
	testing.expect_value(t, block_below(&hm, 9), f32(0))
}

@(test)
test_shrink_without_drops_bumps_revision :: proc(t: ^testing.T) {
	hm: Heightmap
	init(&hm, 10)
	defer destroy(&hm)
	set_line_count(&hm, 5)
	set_blocks(&hm, []Block_Entry{{line = 1, above = 2}})
	rev := revision(&hm)
	set_line_count(&hm, 3) // entry at line 1 survives
	testing.expect_value(t, len(hm.blocks), 1)
	testing.expect_value(t, revision(&hm), rev + 1)
	testing.expect_value(t, total_height(&hm), f32(32))
}

@(test)
test_epsilon_neighbors_below :: proc(t: ^testing.T) {
	hm: Heightmap
	init(&hm, 1)
	defer destroy(&hm)
	set_line_count(&hm, 3)
	set_text_heights(&hm, []Text_Update{{1, 1 - EPSILON}}) // |delta| == EPSILON: ignored
	testing.expect_value(t, len(hm.blocks), 0)
	set_text_heights(&hm, []Text_Update{{1, 1 - 1.5 * EPSILON}}) // accepted
	testing.expect_value(t, len(hm.blocks), 1)
}

@(test)
test_opposite_infinite_height_terms :: proc(t: ^testing.T) {
	hm: Heightmap
	init(&hm, 3.4e38)
	defer destroy(&hm)
	set_line_count(&hm, 2)
	set_text_heights(&hm, []Text_Update{{0, 1}, {1, 1}})
	// The base total overflows positively and the prefix overflows negatively.
	testing.expect(t, math.is_nan(total_height(&hm)))
	testing.expect_value(t, max_scroll(&hm, 10), f32(0))
	testing.expect_value(t, clamp_scroll(&hm, 5, 10), f32(0))
}

@(test)
dense_init_matches_batch :: proc(t: ^testing.T) {
	values := [11]f32{1, NAN_F32, 0, -1, INF_F32, 1 + EPSILON, 42.5, 1 + 2*EPSILON, 0.25, 900, 1}
	updates: [len(values)]Text_Update
	for x, i in values {updates[i] = {uint(i), x}}
	for n in 0..=len(values) {
		dense, batch: Heightmap
		init(&batch, 1)
		defer destroy(&batch)
		set_line_count(&batch, uint(n))
		set_text_heights(&batch, updates[:n])
		if !testing.expect(t, try_init_heights(&dense, 1, values[:n])) {return}
		defer destroy(&dense)
		testing.expect_value(t, dense.lines, batch.lines)
		testing.expect_value(t, dense.rev, batch.rev)
		testing.expect(t, entries_equal(dense.blocks[:], batch.blocks[:]))
		testing.expect_value(t, len(dense.prefix), len(batch.prefix))
		for x, i in batch.prefix {
			testing.expect_value(t, transmute(u32)dense.prefix[i], transmute(u32)x)
		}
	}
}

@(test)
uniform_constructor_matches_init_and_line_count :: proc(t: ^testing.T) {
	for n in ([?]uint{0, 1, 3, 1000}) {
		a, b: Heightmap
		init(&a, 17.5)
		set_line_count(&a, n)
		if !testing.expect(t, try_init_uniform(&b, 17.5, n)) {return}
		testing.expect_value(t, line_count(&b), line_count(&a))
		testing.expect_value(t, revision(&b), revision(&a))
		testing.expect_value(t, len(b.blocks), 0)
		testing.expect_value(t, len(b.prefix), 1)
		testing.expect_value(t, cap(b.prefix), 1)
		for line in ([?]uint{0, 1, 2, 999}) {
			testing.expect_value(t, line_top(&b, line), line_top(&a, line))
			testing.expect_value(t, text_height(&b, line), text_height(&a, line))
		}
		destroy(&a)
		destroy(&b)
	}
}
