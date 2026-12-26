#+test
package diff

// Tests. Independent references:
//   ref_myers   - literal transliteration of the Rust recurrence (signed
//                 diagonals, whole-width frontier array, per-depth snapshots).
//   min_cost_dp - prefix LCS table, cost = n + m - 2*LCS (no substitution).
//   source_matches / target_matches - projection checks that do not use apply.
// Every allocation made by the package goes through the test runner's tracking
// allocator (leaks and bad frees fail the run with ODIN_TEST_FAIL_ON_BAD_MEMORY).

import "base:runtime"
import "core:testing"

// ---------------------------------------------------------------------------
// Fault allocator: passes through, fails allocation number fail_at.

Fault :: struct {
	backing:   runtime.Allocator,
	fail_at:   int, // -1 never fails
	calls:     int, // allocation attempts since reset
	live:      int, // successful allocations minus frees
	bytes_req: int, // bytes requested by successful allocations since reset
}

fault_make :: proc(f: ^Fault) -> runtime.Allocator {
	f^ = Fault {
		backing = context.allocator,
		fail_at = -1,
	}
	return runtime.Allocator{procedure = fault_proc, data = f}
}

fault_reset :: proc(f: ^Fault, fail_at: int) {
	f.fail_at = fail_at
	f.calls = 0
	f.bytes_req = 0
}

fault_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		n := f.calls
		f.calls += 1
		if n == f.fail_at {
			return nil, .Out_Of_Memory
		}
		out, err := f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil {
			f.live += 1
			f.bytes_req += size
		}
		return out, err
	case .Free:
		if old_memory != nil {
			f.live -= 1
		}
		return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		// The package never resizes in place; flag it.
		return nil, .Mode_Not_Implemented
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---------------------------------------------------------------------------
// Independent references

ref_myers :: proc(a, b: []$T, max_cost: int) -> (ops: []Diff_Op(T), ok: bool) {
	limit := min(max_cost, len(a) + len(b))
	offset := limit + 1
	v := make([]int, 2 * limit + 3)
	defer delete(v)
	trace := make([dynamic][]int, 0, limit + 1)
	defer {
		for r in trace {
			delete(r)
		}
		delete(trace)
	}
	for d in 0 ..= limit {
		snap := make([]int, len(v))
		copy(snap, v)
		append(&trace, snap)
		for k := -d; k <= d; k += 2 {
			idx := offset + k
			x: int
			if k == -d || (k != d && v[idx - 1] < v[idx + 1]) {
				x = v[idx + 1]
			} else {
				x = v[idx - 1] + 1
			}
			y := x - k
			for x < len(a) && y < len(b) && a[x] == b[y] {
				x += 1
				y += 1
			}
			v[idx] = x
			if x >= len(a) && y >= len(b) {
				out := make([dynamic]Diff_Op(T))
				defer delete(out)
				cx, cy := x, y
				for step := d; step >= 1; step -= 1 {
					prev := trace[step]
					diag := cx - cy
					prev_k: int
					if diag == -step || (diag != step && prev[offset + diag - 1] < prev[offset + diag + 1]) {
						prev_k = diag + 1
					} else {
						prev_k = diag - 1
					}
					prev_x := prev[offset + prev_k]
					prev_y := prev_x - prev_k
					for cx > prev_x && cy > prev_y {
						cx -= 1
						cy -= 1
						append(&out, Diff_Op(T){.Equal, a[cx]})
					}
					if cx == prev_x {
						cy -= 1
						append(&out, Diff_Op(T){.Insert, b[cy]})
					} else {
						cx -= 1
						append(&out, Diff_Op(T){.Delete, a[cx]})
					}
				}
				for cx > 0 && cy > 0 {
					cx -= 1
					cy -= 1
					append(&out, Diff_Op(T){.Equal, a[cx]})
				}
				res := make([]Diff_Op(T), len(out))
				for i in 0 ..< len(out) {
					res[i] = out[len(out) - 1 - i]
				}
				return res, true
			}
		}
	}
	return nil, false
}

// n + m - 2 * LCS via the textbook prefix table.
min_cost_dp :: proc(a, b: []$T) -> int {
	w := len(b) + 1
	tbl := make([]int, (len(a) + 1) * w)
	defer delete(tbl)
	for i in 1 ..= len(a) {
		for j in 1 ..= len(b) {
			if a[i - 1] == b[j - 1] {
				tbl[i * w + j] = tbl[(i - 1) * w + j - 1] + 1
			} else {
				tbl[i * w + j] = max(tbl[(i - 1) * w + j], tbl[i * w + j - 1])
			}
		}
	}
	return len(a) + len(b) - 2 * tbl[len(a) * w + len(b)]
}

// Projections by filtering, independent of apply_diff.
source_matches :: proc(ops: []Diff_Op($T), a: []T) -> bool {
	i := 0
	for o in ops {
		if o.kind == .Insert {
			continue
		}
		if i >= len(a) || a[i] != o.value {
			return false
		}
		i += 1
	}
	return i == len(a)
}

target_matches :: proc(ops: []Diff_Op($T), b: []T) -> bool {
	i := 0
	for o in ops {
		if o.kind == .Delete {
			continue
		}
		if i >= len(b) || b[i] != o.value {
			return false
		}
		i += 1
	}
	return i == len(b)
}

cost_of :: proc(ops: []Diff_Op($T)) -> int {
	c := 0
	for o in ops {
		if o.kind != .Equal {
			c += 1
		}
	}
	return c
}

ops_equal :: proc(x, y: []Diff_Op($T)) -> bool {
	if len(x) != len(y) {
		return false
	}
	for i in 0 ..< len(x) {
		if x[i].kind != y[i].kind || x[i].value != y[i].value {
			return false
		}
	}
	return true
}

slices_equal :: proc(x, y: []$T) -> bool {
	if len(x) != len(y) {
		return false
	}
	for i in 0 ..< len(x) {
		if x[i] != y[i] {
			return false
		}
	}
	return true
}

// Full check of one (a, b, budget): status class, exact Rust-recurrence script,
// optimality against the DP, projections, checked round trip, and agreement of
// the empty-side shortcut with the general search.
check_one :: proc(a, b: []$T, budget: u64) -> bool {
	n := len(a)
	m := len(b)
	opt := min_cost_dp(a, b)
	eff := min(budget, u64(n + m))
	want_ok := eff >= u64(opt)

	ops, st := myers_diff(a, b, budget)
	defer delete(ops)
	gops, gst := myers_diff_impl(a, b, budget, false, context.allocator)
	defer delete(gops)
	rops, rok := ref_myers(a, b, int(eff))
	defer delete(rops)

	if st != gst || !ops_equal(ops, gops) {
		return false
	}
	if want_ok != rok {
		return false
	}
	if !want_ok {
		return st == .Limit_Exceeded && ops == nil
	}
	if st != .Ok {
		return false
	}
	if !ops_equal(ops, rops) {
		return false
	}
	if cost_of(ops) != opt || !source_matches(ops, a) || !target_matches(ops, b) {
		return false
	}
	out, ast := apply_diff(T, ops, a)
	defer delete(out)
	return ast == .Ok && slices_equal(out, b)
}

// ---------------------------------------------------------------------------
// Word enumeration

make_words :: proc(alpha, max_len: int) -> [][]u8 {
	list := make([dynamic][]u8)
	for l in 0 ..= max_len {
		count := 1
		for _ in 0 ..< l {
			count *= alpha
		}
		for code in 0 ..< count {
			w := make([]u8, l)
			c := code
			for i in 0 ..< l {
				w[i] = u8(c % alpha)
				c /= alpha
			}
			append(&list, w)
		}
	}
	return list[:]
}

free_words :: proc(ws: [][]u8) {
	for w in ws {
		delete(w)
	}
	delete(ws)
}

budgets_for :: proc(n, m: int, buf: ^[dynamic]u64) {
	clear(buf)
	for b in 0 ..= n + m + 1 {
		append(buf, u64(b))
	}
	append(buf, max(u64))
	append(buf, u64(1) << 63)
}

exhaustive :: proc(t: ^testing.T, alpha, max_len: int) -> int {
	ws := make_words(alpha, max_len)
	defer free_words(ws)
	budgets := make([dynamic]u64)
	defer delete(budgets)
	pairs := 0
	for a in ws {
		for b in ws {
			pairs += 1
			budgets_for(len(a), len(b), &budgets)
			for bud in budgets {
				if !check_one(a, b, bud) {
					testing.expectf(t, false, "mismatch a=%v b=%v budget=%v", a, b, bud)
					return pairs
				}
			}
		}
	}
	return pairs
}

@(test)
exhaustive_binary_len5 :: proc(t: ^testing.T) {
	pairs := exhaustive(t, 2, 5)
	testing.expect_value(t, pairs, 3969)
}

@(test)
exhaustive_ternary_len4 :: proc(t: ^testing.T) {
	pairs := exhaustive(t, 3, 4)
	testing.expect_value(t, pairs, 121 * 121)
}

@(test)
exhaustive_quaternary_len3 :: proc(t: ^testing.T) {
	pairs := exhaustive(t, 4, 3)
	testing.expect_value(t, pairs, 85 * 85)
}

// ---------------------------------------------------------------------------
// Fixtures with hand-derived scripts

op :: proc(k: Op_Kind, v: u8) -> Diff_Op(u8) {
	return Diff_Op(u8){k, v}
}

// Runtime conversion: an out-of-range tag cannot be written as a constant.
bad_kind :: proc(v: u8) -> Op_Kind {
	return Op_Kind(v)
}

expect_script :: proc(t: ^testing.T, a, b: string, budget: u64, want: []Diff_Op(u8), loc := #caller_location) {
	ops, st := myers_diff(transmute([]u8)a, transmute([]u8)b, budget)
	defer delete(ops)
	testing.expect_value(t, st, Status.Ok, loc)
	testing.expectf(t, ops_equal(ops, want), "script %v want %v", ops, want, loc = loc)
}

@(test)
fixture_ab_to_ba :: proc(t: ^testing.T) {
	expect_script(t, "ab", "ba", 16, {op(.Delete, 'a'), op(.Equal, 'b'), op(.Insert, 'a')})
}

@(test)
fixture_aa_to_a :: proc(t: ^testing.T) {
	expect_script(t, "aa", "a", 16, {op(.Equal, 'a'), op(.Delete, 'a')})
}

@(test)
fixture_a_to_aa :: proc(t: ^testing.T) {
	expect_script(t, "a", "aa", 16, {op(.Equal, 'a'), op(.Insert, 'a')})
}

@(test)
fixture_replacement_deletes_first :: proc(t: ^testing.T) {
	expect_script(t, "x", "y", 2, {op(.Delete, 'x'), op(.Insert, 'y')})
}

@(test)
fixture_identical_all_equal :: proc(t: ^testing.T) {
	expect_script(t, "abc", "abc", 0, {op(.Equal, 'a'), op(.Equal, 'b'), op(.Equal, 'c')})
}

@(test)
fixture_empty_sides :: proc(t: ^testing.T) {
	expect_script(t, "", "ab", 2, {op(.Insert, 'a'), op(.Insert, 'b')})
	expect_script(t, "ab", "", 2, {op(.Delete, 'a'), op(.Delete, 'b')})
	ops, st := myers_diff([]u8{}, []u8{}, 0)
	testing.expect_value(t, st, Status.Ok)
	testing.expect(t, ops == nil)
}

@(test)
fixture_limit_semantics :: proc(t: ^testing.T) {
	// "ab" -> "ba" costs 2.
	ab := []u8{'a', 'b'}
	ba := []u8{'b', 'a'}
	for budget in 0 ..= u64(1) {
		ops, st := myers_diff(ab, ba, budget)
		testing.expect_value(t, st, Status.Limit_Exceeded)
		testing.expect(t, ops == nil)
	}
	for budget in 2 ..= u64(3) {
		ops, st := myers_diff(ab, ba, budget)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, len(ops), 3)
		delete(ops)
	}
	// Length gap above the budget is rejected before any search; budget 0 still
	// accepts identical inputs.
	ops, st := myers_diff([]u8{1, 2, 3, 4}, []u8{1}, 2)
	testing.expect_value(t, st, Status.Limit_Exceeded)
	testing.expect(t, ops == nil)
	ops, st = myers_diff([]u8{1, 2}, []u8{1, 2}, 0)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(ops), 2)
	delete(ops)
}

@(test)
rust_unit_lines :: proc(t: ^testing.T) {
	a := []string{"a", "b", "c", "d"}
	b := []string{"a", "x", "c", "y", "d"}
	ops, st := myers_diff(a, b, 16)
	defer delete(ops)
	testing.expect_value(t, st, Status.Ok)
	out, ast := apply_diff(string, ops, a)
	defer delete(out)
	testing.expect_value(t, ast, Status.Ok)
	testing.expect(t, slices_equal(out, b))
	testing.expect_value(t, cost_of(ops), 3)
	// Cost 3 is the minimum.
	_, st2 := myers_diff(a, b, 2)
	testing.expect_value(t, st2, Status.Limit_Exceeded)
}

@(test)
rust_unit_alignment :: proc(t: ^testing.T) {
	h := Hunk{2, 7, 2, 4}
	al := align_hunk(h)
	testing.expect_value(t, al, Split_Hunk_Alignment{2, 3, 0, 0, 3})
	testing.expect_value(t, (h.a_to - h.a_from) + al.a_fillers, (h.b_to - h.b_from) + al.b_fillers)
}

// ---------------------------------------------------------------------------
// Element coverage

@(test)
elements_strings_with_distinct_buffers :: proc(t: ^testing.T) {
	buf1 := [?]u8{'l', 'i', 'n', 'e', '\r', '\n'}
	buf2 := [?]u8{'l', 'i', 'n', 'e', '\r', '\n'}
	nul := [?]u8{0}
	ff := [?]u8{255}
	a := []string{transmute(string)buf1[:], "", "", transmute(string)nul[:], "x"}
	b := []string{transmute(string)buf2[:], "", transmute(string)ff[:], "", "x"}
	opt := min_cost_dp(a, b)
	ops, st := myers_diff(a, b, 100)
	defer delete(ops)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, cost_of(ops), opt)
	testing.expect(t, source_matches(ops, a) && target_matches(ops, b))
	// Equal payloads come from `a`, so provenance is the first buffer.
	testing.expect(t, ops[0].kind == .Equal)
	testing.expect(t, raw_data(ops[0].value) == raw_data(a[0]))
	out, ast := apply_diff(string, ops, a)
	defer delete(out)
	testing.expect_value(t, ast, Status.Ok)
	testing.expect(t, slices_equal(out, b))
}

Pt :: struct {
	x: i32,
	s: string,
}

@(test)
elements_comparable_structs_and_large_u64 :: proc(t: ^testing.T) {
	a := []Pt{{1, "a"}, {2, "b"}, {1, "a"}}
	b := []Pt{{2, "b"}, {1, "a"}, {1, "c"}}
	testing.expect(t, check_one(a, b, 100))
	testing.expect(t, check_one(a, b, 1))
	big := []u64{max(u64), 1 << 63, 0, max(u64)}
	other := []u64{1 << 63, max(u64), max(u64), 0}
	testing.expect(t, check_one(big, other, max(u64)))
	testing.expect(t, check_one(big, big, 0))
}

@(test)
elements_inputs_not_mutated :: proc(t: ^testing.T) {
	a := []u8{0, 255, 0, 1}
	b := []u8{255, 0, 1, 1}
	ac := [4]u8{0, 255, 0, 1}
	bc := [4]u8{255, 0, 1, 1}
	ops, st := myers_diff(a, b, 100)
	defer delete(ops)
	testing.expect_value(t, st, Status.Ok)
	testing.expect(t, slices_equal(a, ac[:]) && slices_equal(b, bc[:]))
	// Overlapping inputs.
	buf := []u8{1, 2, 1, 2, 1, 2}
	ops2, st2 := myers_diff(buf[:4], buf[2:], 100)
	defer delete(ops2)
	testing.expect_value(t, st2, Status.Ok)
	testing.expect(t, source_matches(ops2, buf[:4]) && target_matches(ops2, buf[2:]))
}

// ---------------------------------------------------------------------------
// Checked application

// Independent verdict: filtered source projection must equal a.
apply_expect :: proc(ops: []Diff_Op(u8), a: []u8) -> (out: [dynamic]u8, ok: bool) {
	if !source_matches(ops, a) {
		return nil, false
	}
	out = make([dynamic]u8)
	for o in ops {
		if o.kind != .Delete {
			append(&out, o.value)
		}
	}
	return out, true
}

@(test)
apply_fixtures :: proc(t: ^testing.T) {
	Case :: struct {
		ops:   []Diff_Op(u8),
		a:     []u8,
		out:   []u8,
		valid: bool,
	}
	cases := []Case {
		{{}, {}, {}, true},
		{{op(.Insert, 1), op(.Insert, 2)}, {}, {1, 2}, true},
		{{op(.Delete, 1), op(.Delete, 2)}, {1, 2}, {}, true},
		{{op(.Insert, 9), op(.Equal, 1), op(.Delete, 2), op(.Insert, 8)}, {1, 2}, {9, 1, 8}, true},
		{{op(.Equal, 2)}, {1}, nil, false}, // wrong Equal
		{{op(.Delete, 2)}, {1}, nil, false}, // wrong Delete
		{{op(.Equal, 1)}, {}, nil, false}, // missing input
		{{op(.Delete, 1)}, {}, nil, false},
		{{op(.Equal, 1)}, {1, 2}, nil, false}, // trailing input
		{{}, {1}, nil, false},
		{{op(.Equal, 1), op(.Insert, 5), op(.Equal, 3)}, {1, 2}, nil, false}, // bad final op
		{{op(.Equal, 1), op(.Equal, 2), op(.Delete, 3)}, {1, 2}, nil, false}, // exhausted
		{{Diff_Op(u8){bad_kind(7), 1}}, {1}, nil, false}, // unknown tag
		{{op(.Equal, 1), Diff_Op(u8){bad_kind(3), 0}}, {1}, nil, false},
	}
	for c, i in cases {
		out, st := apply_diff(u8, c.ops, c.a)
		if c.valid {
			testing.expectf(t, st == .Ok && slices_equal(out, c.out), "case %d status %v out %v", i, st, out)
			testing.expect(t, (len(c.out) == 0) == (out == nil))
		} else {
			testing.expectf(t, st == .Invalid_Script && out == nil, "case %d status %v", i, st)
		}
		delete(out)
	}
}

@(test)
apply_exhaustive_against_projections :: proc(t: ^testing.T) {
	// All scripts of length <= 3 over {Equal, Delete, Insert} x {0, 1}, all
	// sources over {0, 1} of length <= 3.
	ws := make_words(2, 3)
	defer free_words(ws)
	scripts := make([dynamic][]Diff_Op(u8))
	defer {
		for s in scripts {
			delete(s)
		}
		delete(scripts)
	}
	for l in 0 ..= 3 {
		count := 1
		for _ in 0 ..< l {
			count *= 6
		}
		for code in 0 ..< count {
			s := make([]Diff_Op(u8), l)
			c := code
			for i in 0 ..< l {
				sym := c % 6
				c /= 6
				s[i] = Diff_Op(u8){Op_Kind(sym / 2), u8(sym % 2)}
			}
			append(&scripts, s)
		}
	}
	valid_seen := 0
	for s in scripts {
		for a in ws {
			out, st := apply_diff(u8, s, a)
			exp, ok := apply_expect(s, a)
			if ok {
				valid_seen += 1
				good := st == .Ok && slices_equal(out, exp[:]) && ((len(exp) == 0) == (out == nil))
				if !good {
					testing.expectf(t, false, "ops=%v a=%v got %v %v want %v", s, a, st, out, exp)
				}
			} else if st != .Invalid_Script || out != nil {
				testing.expectf(t, false, "ops=%v a=%v got %v %v want rejection", s, a, st, out)
			}
			delete(out)
			delete(exp)
		}
	}
	testing.expect(t, valid_seen > 100)
}

// ---------------------------------------------------------------------------
// Alignment

@(test)
align_boundaries :: proc(t: ^testing.T) {
	M :: max(u64)
	H :: u64(1) << 63
	testing.expect_value(t, align_hunk({}), Split_Hunk_Alignment{})
	testing.expect_value(t, align_hunk({5, 2, 0, 3}), Split_Hunk_Alignment{0, 0, 3, 3, 0}) // reversed a
	testing.expect_value(t, align_hunk({0, 3, 5, 2}), Split_Hunk_Alignment{0, 3, 0, 0, 3}) // reversed b
	testing.expect_value(t, align_hunk({0, M, 0, 0}), Split_Hunk_Alignment{0, M, 0, 0, M})
	testing.expect_value(t, align_hunk({0, 0, 0, M}), Split_Hunk_Alignment{0, 0, M, M, 0})
	testing.expect_value(t, align_hunk({0, M, 0, M}), Split_Hunk_Alignment{M, 0, 0, 0, 0})
	testing.expect_value(t, align_hunk({M, 0, M, 0}), Split_Hunk_Alignment{})
	testing.expect_value(t, align_hunk({H, M, 0, H}), Split_Hunk_Alignment{H - 1, 0, 1, 1, 0})
	testing.expect_value(t, align_hunk({0, H, H, M}), Split_Hunk_Alignment{H - 1, 1, 0, 0, 1})
	testing.expect_value(t, align_hunk({1, 3, 10, 14}), Split_Hunk_Alignment{2, 0, 2, 2, 0})
}

@(test)
align_grid_invariants :: proc(t: ^testing.T) {
	vals := [?]u64{0, 1, 2, 5, 1 << 62, 1 << 63, (1 << 63) + 1, max(u64) - 1, max(u64)}
	for af in vals {
		for at in vals {
			for bf in vals {
				for bt in vals {
					r := align_hunk({af, at, bf, bt})
					A: u128 = u128(at - af) if at > af else 0
					B: u128 = u128(bt - bf) if bt > bf else 0
					mx := max(A, B)
					mn := min(A, B)
					ok :=
						u128(r.paired) == mn &&
						u128(r.paired) + u128(r.removed) == A &&
						u128(r.paired) + u128(r.added) == B &&
						A + u128(r.a_fillers) == mx &&
						B + u128(r.b_fillers) == mx &&
						(r.a_fillers == 0 || r.b_fillers == 0) &&
						(r.removed == 0 || r.added == 0)
					if !ok {
						testing.expectf(t, false, "hunk %v %v %v %v -> %v", af, at, bf, bt, r)
						return
					}
				}
			}
		}
	}
}

// Lean oracle rows (tests/lean_oracle.rs `diff`, 204 rows, xorshift seed).
@(test)
lean_oracle_rows :: proc(t: ^testing.T) {
	seed: u64 = 0x0123_4567_89ab_cdef
	accepted := 0
	for i in 0 ..< 204 {
		seed ~= seed << 13
		seed ~= seed >> 7
		seed ~= seed << 17
		v: [4]u64
		if i != 0 {
			v = {seed % 30, (seed >> 8) % 30, (seed >> 16) % 30, (seed >> 24) % 30}
		}
		head := v[0] if i % 2 == 0 else v[3]
		al := align_hunk({v[0], v[1], v[2], head})

		// Independent expectation with signed arithmetic.
		del := int(v[1]) - int(v[0])
		ins := int(head) - int(v[2])
		del = max(del, 0)
		ins = max(ins, 0)
		pr := min(del, ins)
		want := Split_Hunk_Alignment{u64(pr), u64(del - pr), u64(ins - pr), u64(max(ins - del, 0)), u64(max(del - ins, 0))}
		testing.expectf(t, al == want, "row %d: %v want %v", i, al, want)

		ops := []Diff_Op(u64){{.Equal, v[0]}, {.Delete, v[1]}, {.Insert, v[2]}}
		src := []u64{head, v[1]}
		out, st := apply_diff(u64, ops, src)
		if head != v[0] {
			testing.expectf(t, st == .Invalid_Script && out == nil, "row %d expected rejection, got %v", i, st)
		} else {
			accepted += 1
			testing.expectf(t, st == .Ok && len(out) == 2 && out[0] == v[0] && out[1] == v[2], "row %d: %v %v", i, st, out)
		}
		delete(out)
	}
	testing.expect(t, accepted > 0 && accepted < 204)
}

// ---------------------------------------------------------------------------
// Scratch bounds and size guards

@(test)
trivial_inputs_do_not_reserve_budget :: proc(t: ^testing.T) {
	f: Fault
	alloc := fault_make(&f)
	n := 1000
	a := make([]u8, n)
	defer delete(a)
	for i in 0 ..< n {
		a[i] = u8(i % 7)
	}
	huge := max(u64)

	// Identical, huge budget: one row + the script.
	fault_reset(&f, -1)
	ops, st := myers_diff(a, a, huge, alloc)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(ops), n)
	testing.expect(t, f.bytes_req <= n * size_of(Diff_Op(u8)) + 16 * size_of(Point))
	delete(ops, alloc)

	// Empty vs full: only the script.
	fault_reset(&f, -1)
	ops, st = myers_diff([]u8{}, a, huge, alloc)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(ops), n)
	testing.expect(t, f.bytes_req == n * size_of(Diff_Op(u8)))
	delete(ops, alloc)

	// One replacement in the middle: depth 2, so a handful of points only.
	b := make([]u8, n)
	defer delete(b)
	copy(b, a)
	b[500] = 200
	fault_reset(&f, -1)
	ops, st = myers_diff(a, b, huge, alloc)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, cost_of(ops), 2)
	testing.expect(t, f.bytes_req <= (n + 1) * size_of(Diff_Op(u8)) + 16 * size_of(Point))
	delete(ops, alloc)
	testing.expect_value(t, f.live, 0)
}

@(test)
large_identical_lines :: proc(t: ^testing.T) {
	n := 100_000
	a := make([]string, n)
	defer delete(a)
	for i in 0 ..< n {
		a[i] = "same line"
	}
	ops, st := myers_diff(a, a, 0)
	defer delete(ops)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(ops), n)
	out, ast := apply_diff(string, ops, a)
	defer delete(out)
	testing.expect_value(t, ast, Status.Ok)
	testing.expect_value(t, len(out), n)
}

@(test)
size_guards :: proc(t: ^testing.T) {
	M := MAX_INT_U64
	testing.expect(t, fits_bytes(0, 16))
	testing.expect(t, fits_bytes(M, 1))
	testing.expect(t, !fits_bytes(M + 1, 1))
	testing.expect(t, !fits_bytes(max(u64), 1))
	testing.expect(t, fits_bytes(M / 16, 16))
	testing.expect(t, !fits_bytes(M / 16 + 1, 16))
	testing.expect(t, fits_bytes(M, 0))
	testing.expect(t, !fits_bytes(M + 1, 0))
	testing.expect(t, fits_ops(u8, 1000))
	testing.expect(t, !fits_ops(u64, M / u64(size_of(Diff_Op(u64))) + 1))

	// Unrepresentable point counts overflow before any allocation.
	f: Fault
	alloc := fault_make(&f)
	_, st := grow_points(nil, M / u64(size_of(Point)) + 1, alloc)
	testing.expect_value(t, st, Status.Overflow)
	_, st = grow_points(nil, max(u64), alloc)
	testing.expect_value(t, st, Status.Overflow)
	testing.expect_value(t, f.calls, 0)
}

@(test)
grow_failure_retains_old_owner :: proc(t: ^testing.T) {
	f: Fault
	alloc := fault_make(&f)
	old, st := grow_points(nil, 5, alloc)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(old), 16)
	old[3] = Point{7, 9}
	fault_reset(&f, 0)
	_, st = grow_points(old, 17, alloc)
	testing.expect_value(t, st, Status.Allocation_Failed)
	testing.expect_value(t, old[3], Point{7, 9}) // still owned and intact
	fault_reset(&f, -1)
	bigger, st2 := grow_points(old, 17, alloc) // frees `old` on success
	testing.expect_value(t, st2, Status.Ok)
	testing.expect_value(t, len(bigger), 32)
	testing.expect_value(t, bigger[3], Point{7, 9})
	delete(bigger, alloc)
	testing.expect_value(t, f.live, 0)
}

// ---------------------------------------------------------------------------
// Allocation failure sweeps

sweep_diff :: proc(t: ^testing.T, a, b: []u8, budget: u64, want: Status) {
	f: Fault
	alloc := fault_make(&f)
	fault_reset(&f, -1)
	ops, st := myers_diff(a, b, budget, alloc)
	testing.expect_value(t, st, want)
	calls := f.calls
	delete(ops, alloc)
	testing.expect_value(t, f.live, 0)
	for k in 0 ..< calls {
		fault_reset(&f, k)
		ops, st = myers_diff(a, b, budget, alloc)
		testing.expectf(t, st == .Allocation_Failed && ops == nil, "fail_at %d of %d: status %v", k, calls, st)
		testing.expect_value(t, f.live, 0)
	}
	// Reuse after failure.
	fault_reset(&f, -1)
	ops, st = myers_diff(a, b, budget, alloc)
	testing.expect_value(t, st, want)
	testing.expect_value(t, f.calls, calls)
	delete(ops, alloc)
	testing.expect_value(t, f.live, 0)
}

@(test)
alloc_failure_search_with_growth :: proc(t: ^testing.T) {
	a := []u8{'a', 'a', 'a', 'a', 'a', 'a', 'a', 'a'}
	b := []u8{'b', 'b', 'b', 'b', 'b', 'b', 'b', 'b'}
	sweep_diff(t, a, b, 16, .Ok) // 17 rows: several growths
	sweep_diff(t, a, b, 12, .Limit_Exceeded) // limit miss after allocations
	sweep_diff(t, a, a, 0, .Ok)
	sweep_diff(t, a, []u8{}, 8, .Ok) // one-sided path
}

@(test)
alloc_failure_mixed :: proc(t: ^testing.T) {
	sweep_diff(t, {1, 2, 3, 4, 5, 1, 2}, {2, 3, 9, 5, 7, 1}, 40, .Ok)
	sweep_diff(t, {1, 2, 3}, {3, 2, 1}, 3, .Limit_Exceeded)
}

@(test)
alloc_failure_apply :: proc(t: ^testing.T) {
	f: Fault
	alloc := fault_make(&f)
	ops := []Diff_Op(u8){op(.Equal, 1), op(.Insert, 5), op(.Delete, 2)}
	a := []u8{1, 2}

	fault_reset(&f, 0)
	out, st := apply_diff(u8, ops, a, alloc)
	testing.expect_value(t, st, Status.Allocation_Failed)
	testing.expect(t, out == nil)

	fault_reset(&f, -1)
	out, st = apply_diff(u8, ops, a, alloc)
	testing.expect_value(t, st, Status.Ok)
	testing.expect(t, slices_equal(out, []u8{1, 5}))
	delete(out, alloc)

	// Invalid scripts never allocate.
	fault_reset(&f, -1)
	out, st = apply_diff(u8, []Diff_Op(u8){op(.Equal, 9)}, a, alloc)
	testing.expect_value(t, st, Status.Invalid_Script)
	testing.expect_value(t, f.calls, 0)
	testing.expect_value(t, f.live, 0)
}
