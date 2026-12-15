#+test
package emaki_bento_grid

import "core:mem"
import "core:testing"

// ---------------------------------------------------------------------------
// Independent reference oracle. It never calls production helpers other than
// the public API under test: rows are plain arrays of ids, normalization and
// drops follow the original Rust algorithm (Vec positions and inserts), with
// the deliberate corrections applied by the callers.

Orows :: struct {
	ids: [8][2]u64,
	len: [8]int,
	n:   int,
}

orows_push :: proc(o: ^Orows, row: ..u64) {
	for v, i in row {
		o.ids[o.n][i] = v
	}
	o.len[o.n] = len(row)
	o.n += 1
}

orows_insert :: proc(o: ^Orows, at: int, row: u64) {
	for i := o.n; i > at; i -= 1 {
		o.ids[i] = o.ids[i - 1]
		o.len[i] = o.len[i - 1]
	}
	o.ids[at] = {row, 0}
	o.len[at] = 1
	o.n += 1
}

orows_contains :: proc(o: ^Orows, r: int, id: u64) -> bool {
	for k in 0 ..< o.len[r] {
		if o.ids[r][k] == id {
			return true
		}
	}
	return false
}

// oracle_drop is the Rust projected_rows with a present anchor.
oracle_drop :: proc(src: Orows, d, a: u64, kind: Placement_Kind) -> Orows {
	rows: Orows
	for r in 0 ..< src.n {
		row: [2]u64
		cnt := 0
		for k in 0 ..< src.len[r] {
			if src.ids[r][k] != d {
				row[cnt] = src.ids[r][k]
				cnt += 1
			}
		}
		if cnt > 0 {
			rows.ids[rows.n] = row
			rows.len[rows.n] = cnt
			rows.n += 1
		}
	}
	idx := -1
	for r in 0 ..< rows.n {
		if orows_contains(&rows, r, a) {
			idx = r
		}
	}
	assert(idx >= 0)
	switch kind {
	case .Before_Row_Of:
		orows_insert(&rows, idx, d)
	case .After_Row_Of:
		orows_insert(&rows, idx + 1, d)
	case .Left_Of:
		if rows.len[idx] < 2 {
			rows.ids[idx][1] = rows.ids[idx][0]
			rows.ids[idx][0] = d
			rows.len[idx] = 2
		} else {
			orows_insert(&rows, idx, d)
		}
	case .Right_Of:
		if rows.len[idx] < 2 {
			rows.ids[idx][1] = d
			rows.len[idx] = 2
		} else {
			orows_insert(&rows, idx + 1, d)
		}
	}
	return rows
}

oracle_equal :: proc(a, b: Orows) -> bool {
	if a.n != b.n {
		return false
	}
	for r in 0 ..< a.n {
		if a.len[r] != b.len[r] {
			return false
		}
		for k in 0 ..< a.len[r] {
			if a.ids[r][k] != b.ids[r][k] {
				return false
			}
		}
	}
	return true
}

oracle_visible :: proc(o: Orows, hidden: []u64) -> Orows {
	out: Orows
	for r in 0 ..< o.n {
		row: [2]u64
		cnt := 0
		for k in 0 ..< o.len[r] {
			is_hidden := false
			for h in hidden {
				if h == o.ids[r][k] {
					is_hidden = true
				}
			}
			if !is_hidden {
				row[cnt] = o.ids[r][k]
				cnt += 1
			}
		}
		if cnt > 0 {
			out.ids[out.n] = row
			out.len[out.n] = cnt
			out.n += 1
		}
	}
	return out
}

in_list :: proc(l: []u64, id: u64) -> bool {
	for v in l {
		if v == id {
			return true
		}
	}
	return false
}

// oracle_normalize is the Rust normalize on an id catalog.
oracle_normalize :: proc(cat: []u64, raw: [][]u64) -> Orows {
	out: Orows
	seen: [16]u64
	ns := 0
	for row in raw {
		pend: [2]u64
		np := 0
		for id in row {
			if !in_list(cat, id) || in_list(seen[:ns], id) {
				continue
			}
			seen[ns] = id
			ns += 1
			pend[np] = id
			np += 1
			if np == 2 {
				orows_push(&out, pend[0], pend[1])
				np = 0
			}
		}
		if np == 1 {
			orows_push(&out, pend[0])
		}
	}
	for id in cat {
		if !in_list(seen[:ns], id) {
			seen[ns] = id
			ns += 1
			orows_push(&out, id)
		}
	}
	return out
}

// ---------------------------------------------------------------------------
// Helpers

item_height :: proc(i: int) -> f32 {
	return f32(10 * (1 + i % 5))
}

new_grid :: proc(n: int, limit: u64 = 0) -> Grid {
	g: Grid
	st := grid_init(&g, Config{ids = n, counter_limit = limit})
	assert(st == .Ok)
	return g
}

// load_rows loads a catalog and arrangement given as id rows.
load_rows :: proc(g: ^Grid, cat: []u64, rows: [][]u64, hidden: []u64) -> Outcome {
	items := make([]Item, len(cat), context.temp_allocator)
	for id, i in cat {
		items[i] = Item{id, item_height(i)}
	}
	total := 0
	for r in rows {
		total += len(r)
	}
	flat := make([]u64, total, context.temp_allocator)
	ends := make([]int, len(rows), context.temp_allocator)
	p := 0
	for r, i in rows {
		for id in r {
			flat[p] = id
			p += 1
		}
		ends[i] = p
	}
	return grid_load(g, items, Raw_Rows{flat, ends}, hidden)
}

to_orows :: proc(g: ^Grid, only_visible: bool) -> (o: Orows, ok: bool) {
	ids := make([]u64, g.live.n, context.temp_allocator)
	lens := make([]u8, g.live.n, context.temp_allocator)
	nids, nrows: int
	st: Status
	if only_visible {
		nids, nrows, st = grid_visible_rows(g, ids, lens)
	} else {
		nids, nrows, st = grid_rows(g, ids, lens)
	}
	if st != .Ok {
		return {}, false
	}
	p := 0
	for r in 0 ..< nrows {
		l := int(lens[r])
		if l < 1 || l > 2 {
			return {}, false
		}
		for k in 0 ..< l {
			o.ids[o.n][k] = ids[p]
			p += 1
		}
		o.len[o.n] = l
		o.n += 1
	}
	return o, p == nids
}

rows_of :: proc(g: ^Grid) -> Orows {
	o, ok := to_orows(g, false)
	assert(ok)
	return o
}

// ---------------------------------------------------------------------------
// Port of the three Rust tests

@(test)
test_rust_drop_and_visibility :: proc(t: ^testing.T) {
	g := new_grid(4)
	defer grid_destroy(&g)
	cat := []u64{0, 1, 2, 3} // A B C D
	one := [][]u64{{0}, {1}, {2}, {3}}
	testing.expect_value(t, load_rows(&g, cat, one, nil), Outcome{.Ok, true})
	loaded := grid_revision(&g)
	testing.expect_value(t, load_rows(&g, cat, one, nil), Outcome{.Ok, false})
	testing.expect_value(t, grid_revision(&g), loaded)
	exp: Orows
	orows_push(&exp, 0)
	orows_push(&exp, 1)
	orows_push(&exp, 2)
	orows_push(&exp, 3)
	testing.expect(t, oracle_equal(rows_of(&g), exp))

	rev := grid_revision(&g)
	testing.expect_value(t, grid_drop(&g, rev, 2, Placement{.Right_Of, 0}), Outcome{.Ok, true})
	exp = {}
	orows_push(&exp, 0, 2)
	orows_push(&exp, 1)
	orows_push(&exp, 3)
	testing.expect(t, oracle_equal(rows_of(&g), exp))

	testing.expect_value(t, grid_drop(&g, grid_revision(&g), 1, Placement{.Left_Of, 3}), Outcome{.Ok, true})
	exp = {}
	orows_push(&exp, 0, 2)
	orows_push(&exp, 1, 3)
	testing.expect(t, oracle_equal(rows_of(&g), exp))

	// Left of an already two-wide row inserts a new single row before it.
	testing.expect_value(t, grid_drop(&g, grid_revision(&g), 3, Placement{.Left_Of, 0}), Outcome{.Ok, true})
	exp = {}
	orows_push(&exp, 3)
	orows_push(&exp, 0, 2)
	orows_push(&exp, 1)
	testing.expect(t, oracle_equal(rows_of(&g), exp))

	testing.expect_value(t, grid_toggle_visible(&g, grid_revision(&g), 2), Outcome{.Ok, true})
	vis, known := grid_visibility(&g, 2)
	testing.expect(t, known && !vis)
	vo, vok := to_orows(&g, true)
	testing.expect(t, vok)
	exp = {}
	orows_push(&exp, 3)
	orows_push(&exp, 0)
	orows_push(&exp, 1)
	testing.expect(t, oracle_equal(vo, exp))
}

@(test)
test_rust_normalize_splits_wide_rows_and_appends_missing :: proc(t: ^testing.T) {
	g := new_grid(4)
	defer grid_destroy(&g)
	cat := []u64{0, 1, 2, 3}
	rows := [][]u64{{0, 1, 2}}
	testing.expect_value(t, load_rows(&g, cat, rows, nil), Outcome{.Ok, true})
	exp: Orows
	orows_push(&exp, 0, 1)
	orows_push(&exp, 2)
	orows_push(&exp, 3)
	testing.expect(t, oracle_equal(rows_of(&g), exp))
}

@(test)
test_rust_classify_zones :: proc(t: ^testing.T) {
	a := []u64{7}
	ab := []u64{7, 8}
	chk :: proc(t: ^testing.T, x, y: f32, c: []u64, want: Placement_Kind) {
		p, ok := classify_drop(x, y, c)
		testing.expect(t, ok)
		testing.expect_value(t, p, Placement{want, 7})
	}
	chk(t, 0.25, 0.5, a, .Left_Of)
	chk(t, 0.75, 0.5, a, .Right_Of)
	chk(t, 0.5, 0.1, a, .Before_Row_Of)
	chk(t, 0.5, 0.9, a, .After_Row_Of)
	chk(t, 0.2, 0.4, ab, .Before_Row_Of)
	chk(t, 0.8, 0.6, ab, .After_Row_Of)
	_, ok := classify_drop(0.5, 0.5, nil)
	testing.expect(t, !ok)
}

// ---------------------------------------------------------------------------
// Exhaustive differential check: 0..4 ids (zero and the maximum included),
// every order, every partition into ones and twos, every hidden subset, every
// pair of distinct visible endpoints and all four placements.

UNIV := [4]u64{5, 0, max(u64), 1000}

// build_arrangement returns the rows for a permutation and a pair mask.
build_arrangement :: proc(perm: []int, n: int, pairmask: int) -> (o: Orows, ok: bool) {
	p := 0
	for p < n {
		if pairmask & (1 << uint(p)) != 0 {
			if p + 1 >= n {
				return {}, false
			}
			orows_push(&o, UNIV[perm[p]], UNIV[perm[p + 1]])
			p += 2
		} else {
			orows_push(&o, UNIV[perm[p]])
			p += 1
		}
	}
	return o, true
}

next_perm :: proc(p: []int) -> bool {
	i := len(p) - 2
	for i >= 0 && p[i] >= p[i + 1] {
		i -= 1
	}
	if i < 0 {
		return false
	}
	j := len(p) - 1
	for p[j] <= p[i] {
		j -= 1
	}
	p[i], p[j] = p[j], p[i]
	lo, hi := i + 1, len(p) - 1
	for lo < hi {
		p[lo], p[hi] = p[hi], p[lo]
		lo += 1
		hi -= 1
	}
	return true
}

@(test)
test_exhaustive_drops_match_oracle :: proc(t: ^testing.T) {
	checked := 0
	for n in 0 ..= 4 {
		g := new_grid(n)
		perm := [4]int{0, 1, 2, 3}
		for {
			p := perm[:n]
			for pairmask in 0 ..< (1 << uint(n)) {
				base, ok := build_arrangement(p, n, pairmask)
				if !ok {
					continue
				}
				// Row arrangement must not pair adjacent pair starts.
				valid := true
				for q in 0 ..< n {
					if pairmask & (1 << uint(q)) != 0 && q + 1 < n && pairmask & (1 << uint(q + 1)) != 0 {
						valid = false
					}
				}
				if !valid {
					continue
				}
				rows := make([][]u64, base.n, context.temp_allocator)
				for r in 0 ..< base.n {
					rows[r] = base.ids[r][:base.len[r]]
				}
				cat := UNIV[:n]
				for hmask in 0 ..< (1 << uint(n)) {
					hidden := make([dynamic]u64, context.temp_allocator)
					for q in 0 ..< n {
						if hmask & (1 << uint(q)) != 0 {
							append(&hidden, UNIV[q])
						}
					}
					for d in cat {
						for a in cat {
							if d == a || in_list(hidden[:], d) || in_list(hidden[:], a) {
								continue
							}
							for k in Placement_Kind {
								// Fresh state per case; the load is exact so no drop sees stale rows.
								out := load_rows(&g, cat, rows, hidden[:])
								testing.expect_value(t, out.status, Status.Ok)
								before := rows_of(&g)
								testing.expect(t, oracle_equal(before, base))
								want := oracle_drop(base, d, a, k)
								// Preview agrees with the later commit.
								pids := make([]u64, n, context.temp_allocator)
								plens := make([]u8, n, context.temp_allocator)
								pn, pr, ps := grid_preview_rows(&g, d, Placement{k, a}, pids, plens)
								testing.expect_value(t, ps, Status.Ok)
								testing.expect_value(t, pn, n)
								testing.expect_value(t, pr, want.n)
								res := grid_drop(&g, grid_revision(&g), d, Placement{k, a})
								testing.expect_value(t, res.status, Status.Ok)
								testing.expect_value(t, res.changed, !oracle_equal(want, base))
								got := rows_of(&g)
								testing.expect(t, oracle_equal(got, want))
								// Preview rows equal the committed rows.
								pw := 0
								for r in 0 ..< pr {
									testing.expect_value(t, int(plens[r]), want.len[r])
									for q in 0 ..< int(plens[r]) {
										testing.expect_value(t, pids[pw], want.ids[r][q])
										pw += 1
									}
								}
								// Visible projection and hidden order.
								vo, vok := to_orows(&g, true)
								testing.expect(t, vok)
								testing.expect(t, oracle_equal(vo, oracle_visible(want, hidden[:])))
								// Flat sequences: removing d gives the same order, hidden ids included.
								flat := make([]u64, n, context.temp_allocator)
								fn, fs := grid_all_items(&g, flat)
								testing.expect_value(t, fs, Status.Ok)
								testing.expect_value(t, fn, n)
								bf, af: [4]u64
								nb := flatten_without(base, d, bf[:])
								na := flatten_without(got, d, af[:])
								testing.expect_value(t, na, nb)
								for q in 0 ..< nb {
									testing.expect_value(t, af[q], bf[q])
								}
								// The all-items order is the flattened committed rows.
								gi := 0
								for r in 0 ..< got.n {
									for q in 0 ..< got.len[r] {
										testing.expect_value(t, flat[gi], got.ids[r][q])
										gi += 1
									}
								}
								checked += 1
							}
						}
					}
				}
				free_all(context.temp_allocator)
			}
			if !next_perm(p) {
				break
			}
		}
		grid_destroy(&g)
	}
	testing.expect(t, checked > 1000)
}

// flatten_without removes d from an arrangement's flat order.
flatten_without :: proc(o: Orows, d: u64, out: []u64) -> int {
	n := 0
	for r in 0 ..< o.n {
		for k in 0 ..< o.len[r] {
			if o.ids[r][k] != d {
				out[n] = o.ids[r][k]
				n += 1
			}
		}
	}
	return n
}

@(test)
test_drops_keep_non_dragged_sequence_and_hidden_order :: proc(t: ^testing.T) {
	g := new_grid(4)
	defer grid_destroy(&g)
	cat := UNIV[:]
	rows := [][]u64{{UNIV[0], UNIV[1]}, {UNIV[2]}, {UNIV[3]}}
	hidden := []u64{UNIV[1], UNIV[3]}
	for d in cat {
		for a in cat {
			if d == a || in_list(hidden, d) || in_list(hidden, a) {
				continue
			}
			for k in Placement_Kind {
				testing.expect_value(t, load_rows(&g, cat, rows, hidden).status, Status.Ok)
				before := rows_of(&g)
				res := grid_drop(&g, grid_revision(&g), d, Placement{k, a})
				testing.expect_value(t, res.status, Status.Ok)
				after := rows_of(&g)
				bf, af: [4]u64
				nb := flatten_without(before, d, bf[:])
				na := flatten_without(after, d, af[:])
				testing.expect_value(t, nb, 3)
				testing.expect_value(t, na, 3)
				for i in 0 ..< 3 {
					testing.expect_value(t, af[i], bf[i])
				}
				// Hidden flags are untouched.
				for h in hidden {
					vis, known := grid_visibility(&g, h)
					testing.expect(t, known && !vis)
				}
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Dirty imports

@(test)
test_dirty_imports_match_oracle_and_are_idempotent :: proc(t: ^testing.T) {
	catalogs := [][]u64{{1, 2, 3}, {3, 1, 2, 1}, {1, 2, 3, 4}}
	alphabet := [4]u64{1, 2, 3, 9} // 9 is unknown to every catalog
	checked := 0
	for cat_in in catalogs {
		// distinct first occurrences
		dist := make([dynamic]u64)
		defer delete(dist)
		for id in cat_in {
			if !in_list(dist[:], id) {
				append(&dist, id)
			}
		}
		g := new_grid(len(dist))
		for length in 0 ..= 4 {
			total := 1
			for _ in 0 ..< length {
				total *= 4
			}
			for code in 0 ..< total {
				seq := make([]u64, length, context.temp_allocator)
				c := code
				for i in 0 ..< length {
					seq[i] = alphabet[c % 4]
					c /= 4
				}
				cuts := 1 << uint(max(length - 1, 0))
				for cutmask in 0 ..< cuts {
					for empty_front in 0 ..= 1 {
						rows := make([dynamic][]u64, context.temp_allocator)
						if empty_front == 1 {
							append(&rows, []u64{})
						}
						start := 0
						for i in 1 ..= length {
							if i == length || cutmask & (1 << uint(i - 1)) != 0 {
								append(&rows, seq[start:i])
								start = i
							}
						}
						hidden := []u64{9, 2}
						res := load_rows(&g, cat_in, rows[:], hidden)
						testing.expect_value(t, res.status, Status.Ok)
						want := oracle_normalize(dist[:], rows[:])
						testing.expect(t, oracle_equal(rows_of(&g), want))
						// Hidden ids are intersected with the catalog.
						v9, k9 := grid_visibility(&g, 9)
						testing.expect(t, !k9 && !v9)
						// All-items order is the flattened rows.
						flat := make([]u64, len(dist), context.temp_allocator)
						n, fs := grid_all_items(&g, flat)
						testing.expect_value(t, fs, Status.Ok)
						testing.expect_value(t, n, len(dist))
						fi := 0
						for r in 0 ..< want.n {
							for k in 0 ..< want.len[r] {
								testing.expect_value(t, flat[fi], want.ids[r][k])
								fi += 1
							}
						}
						// Normalizing the normalized form changes nothing.
						again := make([][]u64, want.n, context.temp_allocator)
						for r in 0 ..< want.n {
							again[r] = want.ids[r][:want.len[r]]
						}
						res2 := load_rows(&g, cat_in, again, hidden)
						testing.expect_value(t, res2, Outcome{.Ok, false})
						checked += 1
					}
				}
				free_all(context.temp_allocator)
			}
		}
		grid_destroy(&g)
	}
	testing.expect(t, checked > 500)
}

@(test)
test_ordered_construction_and_bad_spans :: proc(t: ^testing.T) {
	g := new_grid(3)
	defer grid_destroy(&g)
	items := []Item{{10, 5}, {20, 5}, {30, 5}}
	testing.expect_value(t, grid_load(&g, items, {}, nil), Outcome{.Ok, true})
	exp: Orows
	orows_push(&exp, 10)
	orows_push(&exp, 20)
	orows_push(&exp, 30)
	testing.expect(t, oracle_equal(rows_of(&g), exp))
	before := grid_revision(&g)
	// Out-of-range or decreasing spans are invalid and change nothing.
	bad_ids := []u64{10, 20}
	testing.expect_value(t, grid_load(&g, items, Raw_Rows{bad_ids, []int{3}}, nil).status, Status.Invalid_Input)
	testing.expect_value(t, grid_load(&g, items, Raw_Rows{bad_ids, []int{2, 1}}, nil).status, Status.Invalid_Input)
	testing.expect_value(t, grid_load(&g, items, Raw_Rows{bad_ids, []int{1}}, nil).status, Status.Invalid_Input)
	testing.expect_value(t, grid_load(&g, items, Raw_Rows{bad_ids, nil}, nil).status, Status.Invalid_Input)
	// Heights must be positive and finite.
	zero := []Item{{10, 0}}
	testing.expect_value(t, grid_load(&g, zero, {}, nil).status, Status.Invalid_Input)
	nan := f32(0)
	nan = nan / nan
	testing.expect_value(t, grid_load(&g, []Item{{10, nan}}, {}, nil).status, Status.Invalid_Input)
	testing.expect_value(t, grid_revision(&g), before)
	testing.expect(t, oracle_equal(rows_of(&g), exp))
}

// ---------------------------------------------------------------------------
// Corrections to the Rust behavior: every rejection leaves state intact.

Snapshot :: struct {
	rev:     u64,
	rows:    Orows,
	hidden:  [4]bool,
	view_n:  int,
	session: Session,
	metrics: Metrics,
}

snap :: proc(g: ^Grid) -> Snapshot {
	s := Snapshot {
		rev     = g.revision,
		rows    = rows_of(g),
		view_n  = g.frame.ncells,
		session = g.session,
		metrics = g.metrics,
	}
	for i in 0 ..< min(4, g.live.n) {
		s.hidden[i] = g.live.hidden[i]
	}
	return s
}

snap_equal :: proc(a, b: Snapshot) -> bool {
	return a.rev == b.rev && oracle_equal(a.rows, b.rows) && a.hidden == b.hidden && a.view_n == b.view_n && a.session == b.session && a.metrics == b.metrics
}

@(test)
test_drop_and_visibility_rejections_are_atomic :: proc(t: ^testing.T) {
	g := new_grid(4)
	defer grid_destroy(&g)
	cat := UNIV[:]
	rows := [][]u64{{UNIV[0], UNIV[1]}, {UNIV[2]}, {UNIV[3]}}
	testing.expect_value(t, load_rows(&g, cat, rows, []u64{UNIV[1]}).status, Status.Ok)
	before := snap(&g)
	rev := grid_revision(&g)
	absent := u64(77)
	// Self drop, absent endpoints, hidden endpoints, stale revision.
	testing.expect_value(t, grid_drop(&g, rev, UNIV[0], Placement{.Left_Of, UNIV[0]}), Outcome{.Same_Id, false})
	testing.expect_value(t, grid_drop(&g, rev, absent, Placement{.Left_Of, UNIV[0]}), Outcome{.Unknown_Id, false})
	testing.expect_value(t, grid_drop(&g, rev, UNIV[0], Placement{.Left_Of, absent}), Outcome{.Unknown_Id, false})
	testing.expect_value(t, grid_drop(&g, rev, UNIV[1], Placement{.Left_Of, UNIV[0]}), Outcome{.Hidden_Id, false})
	testing.expect_value(t, grid_drop(&g, rev, UNIV[0], Placement{.Left_Of, UNIV[1]}), Outcome{.Hidden_Id, false})
	testing.expect_value(t, grid_drop(&g, rev + 1, UNIV[0], Placement{.Left_Of, UNIV[2]}), Outcome{.Stale_Revision, false})
	// Unknown visibility mutations; unknown differs from visible.
	testing.expect_value(t, grid_set_visible(&g, rev, absent, false), Outcome{.Unknown_Id, false})
	testing.expect_value(t, grid_toggle_visible(&g, rev, absent), Outcome{.Unknown_Id, false})
	vis, known := grid_visibility(&g, absent)
	testing.expect(t, !vis && !known)
	vis, known = grid_visibility(&g, UNIV[0])
	testing.expect(t, vis && known)
	// An idempotent visibility set is a successful no-op.
	testing.expect_value(t, grid_set_visible(&g, rev, UNIV[1], false), Outcome{.Ok, false})
	testing.expect(t, snap_equal(before, snap(&g)))
	// Short output buffers write nothing.
	small := [1]u64{12345}
	slens := [1]u8{9}
	_, _, st := grid_rows(&g, small[:], slens[:])
	testing.expect_value(t, st, Status.Capacity)
	testing.expect_value(t, small[0], u64(12345))
	testing.expect_value(t, slens[0], u8(9))
}

@(test)
test_hide_show_restores_position_after_moves :: proc(t: ^testing.T) {
	g := new_grid(4)
	defer grid_destroy(&g)
	cat := []u64{1, 2, 3, 4}
	testing.expect_value(t, load_rows(&g, cat, nil, nil).status, Status.Ok)
	testing.expect_value(t, grid_set_visible(&g, grid_revision(&g), 2, false), Outcome{.Ok, true})
	testing.expect_value(t, grid_drop(&g, grid_revision(&g), 4, Placement{.Left_Of, 1}), Outcome{.Ok, true})
	testing.expect_value(t, grid_drop(&g, grid_revision(&g), 3, Placement{.After_Row_Of, 4}), Outcome{.Ok, true})
	flat: [4]u64
	n, st := grid_all_items(&g, flat[:])
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, n, 4)
	// Rows are [4,1],[3],[2]: the hidden id kept its place after the others it
	// started behind, and showing it again restores that position.
	testing.expect_value(t, flat, [4]u64{4, 1, 3, 2})
	testing.expect_value(t, grid_set_visible(&g, grid_revision(&g), 2, true), Outcome{.Ok, true})
	flat2: [4]u64
	_, _ = grid_all_items(&g, flat2[:])
	testing.expect_value(t, flat2, flat)
}

@(test)
test_hide_everything_is_legal :: proc(t: ^testing.T) {
	g := new_grid(2)
	defer grid_destroy(&g)
	testing.expect_value(t, load_rows(&g, []u64{1, 2}, nil, nil).status, Status.Ok)
	testing.expect_value(t, grid_set_visible(&g, grid_revision(&g), 1, false).changed, true)
	testing.expect_value(t, grid_set_visible(&g, grid_revision(&g), 2, false).changed, true)
	testing.expect_value(t, g.frame.ncells, 0)
	testing.expect_value(t, g.frame.height, f32(0))
	// Dragging needs two visible endpoints.
	testing.expect_value(t, grid_drop(&g, grid_revision(&g), 1, Placement{.After_Row_Of, 2}).status, Status.Hidden_Id)
}

@(test)
test_hidden_partner_fallback :: proc(t: ^testing.T) {
	g := new_grid(3)
	defer grid_destroy(&g)
	// [A,B],[C] with B hidden; moving C left of A produces [C],[A,B].
	testing.expect_value(t, load_rows(&g, []u64{1, 2, 3}, [][]u64{{1, 2}, {3}}, []u64{2}).status, Status.Ok)
	testing.expect_value(t, grid_drop(&g, grid_revision(&g), 3, Placement{.Left_Of, 1}), Outcome{.Ok, true})
	exp: Orows
	orows_push(&exp, 3)
	orows_push(&exp, 1, 2)
	testing.expect(t, oracle_equal(rows_of(&g), exp))
	vo, ok := to_orows(&g, true)
	testing.expect(t, ok)
	exp = {}
	orows_push(&exp, 3)
	orows_push(&exp, 1)
	testing.expect(t, oracle_equal(vo, exp))
}

@(test)
test_same_row_reorder_and_grouping :: proc(t: ^testing.T) {
	g := new_grid(2)
	defer grid_destroy(&g)
	// Moving B right of A in [A],[B] changes grouping and keeps flat order.
	testing.expect_value(t, load_rows(&g, []u64{1, 2}, nil, nil).status, Status.Ok)
	testing.expect_value(t, grid_drop(&g, grid_revision(&g), 2, Placement{.Right_Of, 1}), Outcome{.Ok, true})
	exp: Orows
	orows_push(&exp, 1, 2)
	testing.expect(t, oracle_equal(rows_of(&g), exp))
	// Moving B left of A in [A,B] reverses the pair.
	testing.expect_value(t, grid_drop(&g, grid_revision(&g), 2, Placement{.Left_Of, 1}), Outcome{.Ok, true})
	exp = {}
	orows_push(&exp, 2, 1)
	testing.expect(t, oracle_equal(rows_of(&g), exp))
	// Moving it back right of A is an exact inverse; staying put is unchanged.
	testing.expect_value(t, grid_drop(&g, grid_revision(&g), 2, Placement{.Before_Row_Of, 1}), Outcome{.Ok, true})
	testing.expect_value(t, grid_drop(&g, grid_revision(&g), 2, Placement{.Before_Row_Of, 1}), Outcome{.Ok, false})
}

// ---------------------------------------------------------------------------
// Hit zones

next_up :: proc(x: f32) -> f32 {
	return transmute(f32)(transmute(u32)x + 1)
}

next_down :: proc(x: f32) -> f32 {
	return transmute(f32)(transmute(u32)x - 1)
}

@(test)
test_classify_exact_thresholds_and_invalid_input :: proc(t: ^testing.T) {
	one := []u64{1}
	two := []u64{1, 2}
	three := []u64{1, 2, 3}
	kind :: proc(x, y: f32, c: []u64) -> (Placement_Kind, bool) {
		p, ok := classify_drop(x, y, c)
		return p.kind, ok
	}
	lo := f32(0.22)
	hi := f32(0.78)
	// Thresholds belong to the middle rule.
	k, ok := kind(0.25, lo, one)
	testing.expect(t, ok && k == .Left_Of)
	k, ok = kind(0.75, hi, one)
	testing.expect(t, ok && k == .Right_Of)
	k, ok = kind(0.25, next_down(lo), one)
	testing.expect(t, ok && k == .Before_Row_Of)
	k, ok = kind(0.25, next_up(hi), one)
	testing.expect(t, ok && k == .After_Row_Of)
	k, ok = kind(0.25, next_up(lo), one)
	testing.expect(t, ok && k == .Left_Of)
	k, ok = kind(0.25, next_down(hi), one)
	testing.expect(t, ok && k == .Left_Of)
	// x midpoint for one candidate.
	k, ok = kind(0.5, 0.5, one)
	testing.expect(t, ok && k == .Right_Of)
	k, ok = kind(next_down(0.5), 0.5, one)
	testing.expect(t, ok && k == .Left_Of)
	// y midpoint for two candidates.
	k, ok = kind(0.5, 0.5, two)
	testing.expect(t, ok && k == .After_Row_Of)
	k, ok = kind(0.5, next_down(0.5), two)
	testing.expect(t, ok && k == .Before_Row_Of)
	// Endpoints of the unit square.
	k, ok = kind(0, 0, one)
	testing.expect(t, ok && k == .Before_Row_Of)
	k, ok = kind(1, 1, one)
	testing.expect(t, ok && k == .After_Row_Of)
	// Anchor is the first candidate.
	p, pok := classify_drop(0.5, 0.1, two)
	testing.expect(t, pok)
	testing.expect_value(t, p.anchor, u64(1))
	// Counts and invalid floats.
	_, ok = kind(0.5, 0.5, nil)
	testing.expect(t, !ok)
	_, ok = kind(0.5, 0.5, three)
	testing.expect(t, !ok)
	zero := f32(0)
	nan := zero / zero
	inf := f32(1) / zero
	bad := [?]f32{nan, inf, -inf, -0.001, 1.001, 2}
	for b in bad {
		_, ok = kind(b, 0.5, one)
		testing.expect(t, !ok)
		_, ok = kind(0.5, b, one)
		testing.expect(t, !ok)
		_, ok = kind(b, b, two)
		testing.expect(t, !ok)
	}
}

// ---------------------------------------------------------------------------
// Frame geometry

// frame_grid builds the spec example: [1,2],[3] with heights 40,50,30.
frame_grid :: proc(width: f32, force_single := false) -> Grid {
	g := new_grid(3)
	items := []Item{{1, 40}, {2, 50}, {3, 30}}
	raw := Raw_Rows{[]u64{1, 2, 3}, []int{2, 3}}
	res := grid_load(&g, items, raw, nil)
	assert(res.status == .Ok)
	m := Metrics {
		x                = 10,
		y                = 20,
		width            = width,
		min_column_width = 100,
		column_gap       = 8,
		row_gap          = 6,
		force_single     = force_single,
	}
	res = grid_set_metrics(&g, grid_revision(&g), m)
	assert(res.status == .Ok)
	return g
}

@(test)
test_wide_frame_rects :: proc(t: ^testing.T) {
	g := frame_grid(208)
	defer grid_destroy(&g)
	v := grid_view(&g)
	testing.expect(t, !v.narrow)
	testing.expect_value(t, len(v.cells), 3)
	testing.expect_value(t, len(v.rows), 2)
	testing.expect_value(t, v.cells[0].rect, Rect{10, 20, 100, 50})
	testing.expect_value(t, v.cells[1].rect, Rect{118, 20, 100, 50})
	testing.expect_value(t, v.cells[2].rect, Rect{10, 76, 208, 30})
	testing.expect_value(t, v.height, f32(86))
	testing.expect_value(t, v.rows[0].rect, Rect{10, 20, 208, 50})
	testing.expect_value(t, v.rows[1].logical_row, 1)
}

@(test)
test_narrow_frame_rects_and_round_trip :: proc(t: ^testing.T) {
	g := frame_grid(207)
	defer grid_destroy(&g)
	v := grid_view(&g)
	testing.expect(t, v.narrow)
	testing.expect_value(t, len(v.rows), 3)
	testing.expect_value(t, v.cells[0].rect, Rect{10, 20, 207, 40})
	testing.expect_value(t, v.cells[1].rect, Rect{10, 66, 207, 50})
	testing.expect_value(t, v.cells[2].rect, Rect{10, 122, 207, 30})
	// Narrow siblings still share a logical row.
	testing.expect_value(t, v.cells[0].logical_row, v.cells[1].logical_row)
	// Widening restores the two-column frame exactly.
	m := g.metrics
	m.width = 208
	testing.expect_value(t, grid_set_metrics(&g, grid_revision(&g), m), Outcome{.Ok, true})
	v = grid_view(&g)
	testing.expect_value(t, v.cells[1].rect, Rect{118, 20, 100, 50})
	// Forced single column and fractional widths.
	m.force_single = true
	testing.expect_value(t, grid_set_metrics(&g, grid_revision(&g), m), Outcome{.Ok, true})
	testing.expect(t, grid_view(&g).narrow)
	m.force_single = false
	m.width = 209
	testing.expect_value(t, grid_set_metrics(&g, grid_revision(&g), m), Outcome{.Ok, true})
	v = grid_view(&g)
	testing.expect_value(t, v.cells[0].rect.w, f32(100.5))
	testing.expect_value(t, v.cells[1].rect.x, f32(118.5))
	// The same metrics again are a no-op.
	testing.expect_value(t, grid_set_metrics(&g, grid_revision(&g), m), Outcome{.Ok, false})
}

@(test)
test_invalid_metrics_are_rejected_atomically :: proc(t: ^testing.T) {
	g := frame_grid(208)
	defer grid_destroy(&g)
	before := snap(&g)
	zero := f32(0)
	nan := zero / zero
	inf := f32(1) / zero
	good := g.metrics
	bads: [10]Metrics
	for i in 0 ..< 10 {
		bads[i] = good
	}
	bads[0].width = 0
	bads[1].min_column_width = -1
	bads[2].column_gap = -1
	bads[3].row_gap = -1
	bads[4].x = nan
	bads[5].width = inf
	bads[6].y = inf
	bads[7].min_column_width = max(f32)
	bads[8].x = max(f32)
	bads[9].row_gap = nan
	for b in bads {
		testing.expect_value(t, grid_set_metrics(&g, grid_revision(&g), b), Outcome{.Invalid_Geometry, false})
	}
	// Collapsed edge: x so large the width disappears.
	collapsed := good
	collapsed.x = 1.0e30
	testing.expect_value(t, grid_set_metrics(&g, grid_revision(&g), collapsed), Outcome{.Invalid_Geometry, false})
	testing.expect_value(t, grid_set_metrics(&g, grid_revision(&g) + 1, good), Outcome{.Stale_Revision, false})
	testing.expect(t, snap_equal(before, snap(&g)))
}

@(test)
test_empty_frame_has_zero_height :: proc(t: ^testing.T) {
	g := new_grid(0)
	defer grid_destroy(&g)
	v := grid_view(&g)
	testing.expect_value(t, len(v.cells), 0)
	testing.expect_value(t, v.height, f32(0))
	testing.expect_value(t, load_rows(&g, nil, nil, nil), Outcome{.Ok, false})
}

// ---------------------------------------------------------------------------
// Interaction

@(test)
test_pointer_drag_commit_flow :: proc(t: ^testing.T) {
	g := frame_grid(208)
	defer grid_destroy(&g)
	rev := grid_revision(&g)
	// Grab card 1 at (20, 30): rect (10,20,100,50) gives offset (10,10).
	tok, st := grid_begin_pointer(&g, rev, 20, 30)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, tok, u64(1))
	v := grid_view(&g)
	testing.expect(t, v.dragging && v.has_ghost && !v.has_target)
	testing.expect_value(t, v.ghost, Rect{10, 20, 100, 50})
	// Move far outside the grid: a finite miss keeps the drag.
	targeted, ms := grid_move_pointer(&g, rev, tok, 500, 500)
	testing.expect_value(t, ms, Status.Ok)
	testing.expect(t, !targeted)
	v = grid_view(&g)
	testing.expect(t, v.dragging && !v.has_target)
	testing.expect_value(t, v.ghost, Rect{490, 490, 100, 50})
	// Move into the lower half of row 2: after the row of 3.
	targeted, ms = grid_move_pointer(&g, rev, tok, 100, 100)
	testing.expect_value(t, ms, Status.Ok)
	testing.expect(t, targeted)
	v = grid_view(&g)
	testing.expect_value(t, v.target, Placement{.After_Row_Of, 3})
	// Projected frame: [2],[3],[1] with exactly one placeholder (card 1).
	testing.expect_value(t, len(v.cells), 3)
	ph := 0
	for c in v.cells {
		if c.placeholder {
			ph += 1
			testing.expect_value(t, c.id, u64(1))
			testing.expect_value(t, c.rect, Rect{10, 112, 208, 40})
		}
	}
	testing.expect_value(t, ph, 1)
	// The committed frame is still the hit frame.
	testing.expect_value(t, g.frame.cells[0].rect, Rect{10, 20, 100, 50})
	// A stationary pointer resolves the same target.
	_, _ = grid_move_pointer(&g, rev, tok, 100, 100)
	testing.expect_value(t, grid_view(&g).target, Placement{.After_Row_Of, 3})
	// Commit at the same point.
	out := grid_commit_pointer(&g, rev, tok, 100, 100)
	testing.expect_value(t, out, Outcome{.Ok, true})
	testing.expect_value(t, grid_revision(&g), rev + 1)
	testing.expect(t, !grid_view(&g).dragging)
	exp: Orows
	orows_push(&exp, 2)
	orows_push(&exp, 3)
	orows_push(&exp, 1)
	testing.expect(t, oracle_equal(rows_of(&g), exp))
}

@(test)
test_pointer_rejections_leave_session_intact :: proc(t: ^testing.T) {
	g := frame_grid(208)
	defer grid_destroy(&g)
	rev := grid_revision(&g)
	// Begin on a gutter and on a gap misses; nonfinite is invalid.
	_, st := grid_begin_pointer(&g, rev, 112, 30)
	testing.expect_value(t, st, Status.Not_Hit)
	_, st = grid_begin_pointer(&g, rev, 20, 72)
	testing.expect_value(t, st, Status.Not_Hit)
	zero := f32(0)
	nan := zero / zero
	_, st = grid_begin_pointer(&g, rev, nan, 30)
	testing.expect_value(t, st, Status.Invalid_Input)
	_, st = grid_begin_pointer(&g, rev + 1, 20, 30)
	testing.expect_value(t, st, Status.Stale_Revision)
	tok, bs := grid_begin_pointer(&g, rev, 20, 30)
	testing.expect_value(t, bs, Status.Ok)
	// Nested begin.
	_, st = grid_begin_pointer(&g, rev, 20, 30)
	testing.expect_value(t, st, Status.Busy)
	_, st = grid_begin_keyboard(&g, rev, 2)
	testing.expect_value(t, st, Status.Busy)
	_, _ = grid_move_pointer(&g, rev, tok, 100, 100)
	before := snap(&g)
	// Wrong token, stale revision, wrong modality, nonfinite move.
	_, ms := grid_move_pointer(&g, rev, tok + 1, 100, 100)
	testing.expect_value(t, ms, Status.Stale_Token)
	_, ms = grid_move_pointer(&g, rev + 1, tok, 100, 100)
	testing.expect_value(t, ms, Status.Stale_Revision)
	testing.expect_value(t, grid_move_keyboard(&g, rev, tok, 2, .Right), Status.Wrong_Mode)
	testing.expect_value(t, grid_commit_keyboard(&g, rev, tok), Outcome{.Wrong_Mode, false})
	_, ms = grid_move_pointer(&g, rev, tok, nan, 100)
	testing.expect_value(t, ms, Status.Invalid_Input)
	_, ms = grid_move_pointer(&g, rev, tok, 100, -nan)
	testing.expect_value(t, ms, Status.Invalid_Input)
	testing.expect(t, snap_equal(before, snap(&g)))
	testing.expect_value(t, grid_view(&g).target, Placement{.After_Row_Of, 3})
	// A release on a miss never commits the old target; cancel stays available.
	testing.expect_value(t, grid_commit_pointer(&g, rev, tok, 500, 500), Outcome{.No_Target, false})
	testing.expect(t, snap_equal(before, snap(&g)))
	testing.expect_value(t, grid_cancel(&g, rev, tok + 1), Status.Stale_Token)
	testing.expect_value(t, grid_cancel(&g, rev, tok), Status.Ok)
	testing.expect_value(t, grid_cancel(&g, rev, tok), Status.Idle)
	_, ms = grid_move_pointer(&g, rev, tok, 100, 100)
	testing.expect_value(t, ms, Status.Idle)
	testing.expect_value(t, grid_commit_pointer(&g, rev, tok, 100, 100), Outcome{.Idle, false})
	// A restart never reuses the old token, and the stale one is rejected.
	tok2, bs2 := grid_begin_pointer(&g, rev, 20, 30)
	testing.expect_value(t, bs2, Status.Ok)
	testing.expect(t, tok2 != tok)
	_, ms = grid_move_pointer(&g, rev, tok, 100, 100)
	testing.expect_value(t, ms, Status.Stale_Token)
	testing.expect_value(t, grid_cancel(&g, rev, tok2), Status.Ok)
	testing.expect_value(t, grid_revision(&g), rev)
}

@(test)
test_keyboard_drag_all_directions :: proc(t: ^testing.T) {
	g := new_grid(3)
	defer grid_destroy(&g)
	testing.expect_value(t, load_rows(&g, []u64{1, 2, 3}, nil, nil).status, Status.Ok)
	rev := grid_revision(&g)
	_, st := grid_begin_keyboard(&g, rev, 9)
	testing.expect_value(t, st, Status.Unknown_Id)
	dirs := [4]Direction{.Up, .Down, .Left, .Right}
	// Drag 1 relative to 3 in each direction, then cancel; nothing is committed.
	for dir in dirs {
		tok, bs := grid_begin_keyboard(&g, rev, 1)
		testing.expect_value(t, bs, Status.Ok)
		v := grid_view(&g)
		testing.expect(t, v.dragging && !v.has_ghost)
		testing.expect_value(t, grid_move_keyboard(&g, rev, tok, 1, dir), Status.Same_Id)
		testing.expect_value(t, grid_commit_keyboard(&g, rev, tok), Outcome{.No_Target, false})
		testing.expect_value(t, grid_move_keyboard(&g, rev, tok, 3, dir), Status.Ok)
		v = grid_view(&g)
		ph := 0
		for c in v.cells {
			if c.placeholder {
				ph += 1
			}
		}
		testing.expect_value(t, ph, 1)
		testing.expect_value(t, grid_cancel(&g, rev, tok), Status.Ok)
	}
	testing.expect_value(t, grid_revision(&g), rev)
	// Commit a Right move: [2],[3,1].
	tok, _ := grid_begin_keyboard(&g, rev, 1)
	testing.expect_value(t, grid_move_keyboard(&g, rev, tok, 3, .Right), Status.Ok)
	testing.expect_value(t, grid_commit_keyboard(&g, rev, tok), Outcome{.Ok, true})
	exp: Orows
	orows_push(&exp, 2)
	orows_push(&exp, 3, 1)
	testing.expect(t, oracle_equal(rows_of(&g), exp))
	// Left of a full row falls back to a new row before it: already there.
	rev = grid_revision(&g)
	tok, _ = grid_begin_keyboard(&g, rev, 2)
	testing.expect_value(t, grid_move_keyboard(&g, rev, tok, 3, .Left), Status.Ok)
	testing.expect_value(t, grid_commit_keyboard(&g, rev, tok), Outcome{.Ok, false})
	testing.expect_value(t, grid_revision(&g), rev)
	exp = {}
	orows_push(&exp, 2)
	orows_push(&exp, 3, 1)
	testing.expect(t, oracle_equal(rows_of(&g), exp))
}

@(test)
test_unchanged_commit_clears_session_without_new_revision :: proc(t: ^testing.T) {
	g := new_grid(2)
	defer grid_destroy(&g)
	testing.expect_value(t, load_rows(&g, []u64{1, 2}, nil, nil).status, Status.Ok)
	rev := grid_revision(&g)
	tok, _ := grid_begin_keyboard(&g, rev, 1)
	testing.expect_value(t, grid_move_keyboard(&g, rev, tok, 2, .Up), Status.Ok)
	testing.expect_value(t, grid_commit_keyboard(&g, rev, tok), Outcome{.Ok, false})
	testing.expect_value(t, grid_revision(&g), rev)
	testing.expect(t, !grid_view(&g).dragging)
	tok2, _ := grid_begin_keyboard(&g, rev, 1)
	testing.expect(t, tok2 > tok)
}

@(test)
test_external_edit_retires_session_but_noop_does_not :: proc(t: ^testing.T) {
	g := frame_grid(208)
	defer grid_destroy(&g)
	rev := grid_revision(&g)
	tok, _ := grid_begin_pointer(&g, rev, 20, 30)
	// No-ops keep the session.
	testing.expect_value(t, grid_set_visible(&g, rev, 1, true), Outcome{.Ok, false})
	testing.expect_value(t, grid_set_metrics(&g, rev, g.metrics), Outcome{.Ok, false})
	testing.expect(t, grid_view(&g).dragging)
	// A change publishes a new revision and retires the session atomically.
	testing.expect_value(t, grid_set_visible(&g, rev, 3, false), Outcome{.Ok, true})
	testing.expect(t, !grid_view(&g).dragging)
	_, ms := grid_move_pointer(&g, rev + 1, tok, 100, 100)
	testing.expect_value(t, ms, Status.Idle)
	// Hidden source and hidden anchors cannot start or target.
	_, st := grid_begin_keyboard(&g, rev + 1, 3)
	testing.expect_value(t, st, Status.Hidden_Id)
	tok2, _ := grid_begin_keyboard(&g, rev + 1, 1)
	testing.expect_value(t, grid_move_keyboard(&g, rev + 1, tok2, 3, .Left), Status.Hidden_Id)
	testing.expect_value(t, grid_move_keyboard(&g, rev + 1, tok2, 99, .Left), Status.Unknown_Id)
	testing.expect_value(t, grid_cancel(&g, rev + 1, tok2), Status.Ok)
}

@(test)
test_counter_exhaustion_is_atomic :: proc(t: ^testing.T) {
	g := new_grid(2, 2) // revision and token limit of two
	defer grid_destroy(&g)
	testing.expect_value(t, load_rows(&g, []u64{1, 2}, nil, nil), Outcome{.Ok, true}) // revision 1
	rev := grid_revision(&g)
	testing.expect_value(t, grid_set_visible(&g, rev, 1, false), Outcome{.Ok, true}) // revision 2
	rev = grid_revision(&g)
	before := snap(&g)
	// A further change would exceed the limit; a no-op is still fine.
	testing.expect_value(t, grid_set_visible(&g, rev, 1, true), Outcome{.Exhausted, false})
	testing.expect_value(t, grid_set_visible(&g, rev, 1, false), Outcome{.Ok, false})
	testing.expect(t, snap_equal(before, snap(&g)))
	// Tokens: two issues, then exhaustion.
	t1, s1 := grid_begin_keyboard(&g, rev, 2)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, grid_cancel(&g, rev, t1), Status.Ok)
	t2, s2 := grid_begin_keyboard(&g, rev, 2)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect(t, t2 != t1)
	testing.expect_value(t, grid_cancel(&g, rev, t2), Status.Ok)
	_, s3 := grid_begin_keyboard(&g, rev, 2)
	testing.expect_value(t, s3, Status.Exhausted)
}

// ---------------------------------------------------------------------------
// Capacity, failure injection and cost

@(test)
test_capacity_and_output_bounds :: proc(t: ^testing.T) {
	g := new_grid(2)
	defer grid_destroy(&g)
	testing.expect_value(t, load_rows(&g, []u64{1, 2}, nil, nil).status, Status.Ok)
	before := snap(&g)
	// N + 1 distinct ids does not fit; duplicates do not count.
	testing.expect_value(t, load_rows(&g, []u64{1, 2, 3}, nil, nil), Outcome{.Capacity, false})
	testing.expect_value(t, load_rows(&g, []u64{1, 2, 2, 1}, nil, nil).status, Status.Ok)
	testing.expect(t, snap_equal(before, snap(&g)))
	// Undersized outputs.
	ids: [1]u64
	lens: [1]u8
	_, st := grid_all_items(&g, ids[:])
	testing.expect_value(t, st, Status.Capacity)
	_, _, st = grid_visible_rows(&g, ids[:], lens[:])
	testing.expect_value(t, st, Status.Capacity)
	_, _, st = grid_preview_rows(&g, 1, Placement{.Right_Of, 2}, ids[:], lens[:])
	testing.expect_value(t, st, Status.Capacity)
	// Invalid capacities.
	bad: Grid
	testing.expect_value(t, grid_init(&bad, Config{ids = -1}), Status.Capacity)
	testing.expect_value(t, grid_init(&bad, Config{ids = MAX_IDS + 1}), Status.Capacity)
	// Sparse extreme ids never size anything.
	huge := new_grid(2)
	defer grid_destroy(&huge)
	testing.expect_value(t, load_rows(&huge, []u64{max(u64), 0}, nil, nil).status, Status.Ok)
	testing.expect_value(t, grid_drop(&huge, grid_revision(&huge), 0, Placement{.Right_Of, max(u64)}), Outcome{.Ok, true})
}

Fail_State :: struct {
	backing: mem.Allocator,
	count:   int,
	fail_at: int,
}

fail_alloc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	s := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if s.count == s.fail_at {
			return nil, .Out_Of_Memory
		}
		s.count += 1
	}
	return s.backing.procedure(s.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_init_failure_unwinds_every_partial_allocation :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	for fail_at in 0 ..< 40 {
		fs := Fail_State {
			backing = mem.tracking_allocator(&track),
			fail_at = fail_at,
		}
		a := mem.Allocator{fail_alloc, &fs}
		g: Grid
		st := grid_init(&g, Config{ids = 4}, a)
		if st == .Ok {
			grid_destroy(&g, a)
			testing.expect(t, fail_at > 0)
		} else {
			testing.expect_value(t, st, Status.Capacity)
		}
		if fail_at == 0 {
			testing.expect_value(t, st, Status.Capacity)
		}
		if fail_at == 39 {
			testing.expect_value(t, st, Status.Ok)
		}
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
}

// ---------------------------------------------------------------------------
// Round 2 regressions (review F1-F3)

@(test)
test_f1_failed_preview_keeps_prior_preview :: proc(t: ^testing.T) {
	g := new_grid(3)
	defer grid_destroy(&g)
	// Set wide metrics before loading. These heights cannot fit as three
	// individual rows under the default narrow metrics.
	m := Metrics {
		width            = 208,
		min_column_width = 100,
		column_gap       = 8,
	}
	res := grid_set_metrics(&g, grid_revision(&g), m)
	testing.expect_value(t, res.status, Status.Ok)
	items := []Item{{1, 2.0e38}, {2, 2.0e38}, {3, 1.0e38}}
	res = grid_load(&g, items, Raw_Rows{[]u64{1, 2, 3}, []int{2, 3}}, nil)
	testing.expect_value(t, res.status, Status.Ok)
	rev := grid_revision(&g)

	tok, bs := grid_begin_keyboard(&g, rev, 1)
	testing.expect_value(t, bs, Status.Ok)
	testing.expect_value(t, grid_move_keyboard(&g, rev, tok, 2, .Right), Status.Ok)
	before := grid_view(&g)
	n := len(before.cells)
	saved := make([]Cell, n, context.temp_allocator)
	copy(saved, before.cells)
	testing.expect(t, before.has_target && n == 3)
	// Dropping 1 below 3 stacks 5e38 and overflows f32.
	testing.expect_value(t, grid_move_keyboard(&g, rev, tok, 3, .Down), Status.Invalid_Geometry)
	after := grid_view(&g)
	testing.expect_value(t, after.has_target, true)
	testing.expect_value(t, after.target, before.target)
	testing.expect_value(t, after.height, before.height)
	testing.expect_value(t, len(after.cells), n)
	for i in 0 ..< min(n, len(after.cells)) {
		testing.expect_value(t, after.cells[i], saved[i])
	}
	testing.expect_value(t, grid_cancel(&g, rev, tok), Status.Ok)

	// The pointer path also publishes a ghost. A rejected move must leave
	// both the borrowed preview and the previous cursor position intact.
	tok, bs = grid_begin_pointer(&g, rev, 10, 1.9e38)
	testing.expect_value(t, bs, Status.Ok)
	hit, status := grid_move_pointer(&g, rev, tok, 180, 1.0e38)
	testing.expect_value(t, status, Status.Ok)
	testing.expect(t, hit)
	before = grid_view(&g)
	testing.expect(t, before.has_ghost && before.has_target)
	copy(saved, before.cells)
	hit, status = grid_move_pointer(&g, rev, tok, 100, 2.95e38)
	testing.expect_value(t, status, Status.Invalid_Geometry)
	testing.expect(t, !hit)
	after = grid_view(&g)
	testing.expect(t, after.has_ghost && after.has_target)
	testing.expect_value(t, after.ghost, before.ghost)
	testing.expect_value(t, after.target, before.target)
	testing.expect_value(t, after.height, before.height)
	testing.expect_value(t, len(after.cells), n)
	for i in 0 ..< min(n, len(after.cells)) {
		testing.expect_value(t, after.cells[i], saved[i])
	}
	testing.expect_value(t, grid_cancel(&g, rev, tok), Status.Ok)
}

@(test)
test_f2_init_reports_default_narrow :: proc(t: ^testing.T) {
	g := new_grid(2)
	defer grid_destroy(&g)
	testing.expect_value(t, grid_view(&g).narrow, true)
	_, _, _, narrow := grid_committed(&g)
	testing.expect_value(t, narrow, true)
}

@(test)
test_f3_wide_pair_right_edge_must_be_finite :: proc(t: ^testing.T) {
	g := new_grid(2)
	defer grid_destroy(&g)
	items := []Item{{1, 1}, {2, 1}}
	res := grid_load(&g, items, Raw_Rows{[]u64{1, 2}, []int{2}}, nil)
	testing.expect_value(t, res.status, Status.Ok)
	before := snap(&g)
	m := Metrics {
		width            = max(f32),
		min_column_width = 1,
		column_gap       = transmute(f32)u32(0x72ffffff),
	}
	testing.expect_value(t, grid_set_metrics(&g, grid_revision(&g), m), Outcome{.Invalid_Geometry, false})
	testing.expect(t, snap_equal(before, snap(&g)))
}

@(test)
test_warm_pointer_moves_do_not_allocate :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	N :: 64
	g: Grid
	testing.expect_value(t, grid_init(&g, Config{ids = N}, alloc), Status.Ok)
	items := make([]Item, N)
	defer delete(items)
	for i in 0 ..< N {
		items[i] = Item{u64(i * 3 + 1), f32(20 + i % 7)}
	}
	testing.expect_value(t, grid_load(&g, items, {}, nil).status, Status.Ok)
	// Pair some rows up so both candidate counts occur.
	for i := 0; i + 1 < N; i += 4 {
		res := grid_drop(&g, grid_revision(&g), items[i + 1].id, Placement{.Right_Of, items[i].id})
		testing.expect_value(t, res.status, Status.Ok)
	}
	m := Metrics {
		width            = 400,
		min_column_width = 100,
		column_gap       = 8,
		row_gap          = 4,
	}
	testing.expect_value(t, grid_set_metrics(&g, grid_revision(&g), m).status, Status.Ok)
	rev := grid_revision(&g)
	tok, bst := grid_begin_pointer(&g, rev, 10, 10)
	testing.expect_value(t, bst, Status.Ok)

	temp_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&temp_track, context.allocator)
	defer mem.tracking_allocator_destroy(&temp_track)
	previous_temp := context.temp_allocator
	context.temp_allocator = mem.tracking_allocator(&temp_track)

	// Warm once at capacity.
	_, _ = grid_move_pointer(&g, rev, tok, 200, 300)
	allocs := track.total_allocation_count
	frees := track.total_free_count
	hits, misses := 0, 0
	seed: u32 = 12345
	for _ in 0 ..< 10_000 {
		seed = seed * 1664525 + 1013904223
		px := f32(seed >> 16 & 0x1ff) - 20
		seed = seed * 1664525 + 1013904223
		py := f32(seed >> 16 & 0x7ff) - 20
		targeted, ms := grid_move_pointer(&g, rev, tok, px, py)
		if ms != .Ok {
			testing.expect_value(t, ms, Status.Ok)
			break
		}
		v := grid_view(&g)
		if targeted {
			hits += 1
			if len(v.cells) != N {
				testing.expect_value(t, len(v.cells), N)
				break
			}
		} else {
			misses += 1
		}
	}
	context.temp_allocator = previous_temp
	testing.expect(t, hits > 100 && misses > 100)
	testing.expect_value(t, track.total_allocation_count, allocs)
	testing.expect_value(t, track.total_free_count, frees)
	testing.expect_value(t, temp_track.total_allocation_count, 0)
	testing.expect_value(t, temp_track.total_free_count, 0)
	testing.expect_value(t, grid_cancel(&g, rev, tok), Status.Ok)
	grid_destroy(&g, alloc)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
