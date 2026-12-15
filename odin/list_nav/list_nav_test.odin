#+test
package list_nav

import "core:testing"

// Native tests. The references below are written from design.md and share no
// code with the package: stepping is a widened i128 add with a clamp,
// activation compares bytes with an explicit loop, key routing is a table.

ref_step :: proc(cur: Maybe(int), n: int, forward: bool) -> (index: int, ok: bool) {
	if n <= 0 {
		return 0, false
	}
	last := i128(n) - 1
	c, has := cur.?
	if !has || c < 0 {
		if forward {
			return 0, true
		}
		return int(last), true
	}
	delta: i128 = -1
	if forward {
		delta = 1
	}
	return int(clamp(i128(c) + delta, 0, last)), true
}

bytes_equal :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

ref_activation :: proc(query, shown: string, selected: Maybe(int), n: int) -> (index: int, ok: bool) {
	if !bytes_equal(query, shown) || n <= 0 {
		return 0, false
	}
	if s, has := selected.?; has && s >= 0 && s < n {
		return s, true
	}
	if len(query) > 0 {
		return 0, true
	}
	return 0, false
}

expect_row :: proc(t: ^testing.T, what: string, index: int, ok: bool, want: int, want_ok: bool, loc := #caller_location) {
	testing.expectf(t, ok == want_ok, "%s: ok %v want %v", what, ok, want_ok, loc = loc)
	testing.expectf(t, index == want, "%s: index %d want %d", what, index, want, loc = loc)
}

// Upstream tests: claims_plain_arrows_and_any_enter.
@(test)
upstream_keys :: proc(t: ^testing.T) {
	testing.expect_value(t, list_key(.Up, false, false), Command.Up)
	testing.expect_value(t, list_key(.Down, false, false), Command.Down)
	testing.expect_value(t, list_key(.Enter, false, false), Command.Activate)
	testing.expect_value(t, list_key(.Enter, true, false), Command.Activate) // shift-enter
	testing.expect_value(t, list_key(.Enter, true, false), Command.Activate) // cmd-enter
	testing.expect_value(t, list_key(.Down, true, false), Command.Pass) // shift-down
	testing.expect_value(t, list_key(.Up, true, false), Command.Pass) // cmd-up
	testing.expect_value(t, list_key(.Down, true, false), Command.Pass) // alt-down
	testing.expect_value(t, list_key(.Other, false, false), Command.Pass) // left
	testing.expect_value(t, list_key(.Other, false, false), Command.Pass) // right
	testing.expect_value(t, list_key(.Other, false, false), Command.Pass) // a
}

// Upstream tests: step_index_clamps_and_initializes.
@(test)
upstream_steps :: proc(t: ^testing.T) {
	i, ok := step_index(nil, 0, true)
	expect_row(t, "none,0,fwd", i, ok, 0, false)
	i, ok = step_index(nil, 3, true)
	expect_row(t, "none,3,fwd", i, ok, 0, true)
	i, ok = step_index(nil, 3, false)
	expect_row(t, "none,3,back", i, ok, 2, true)
	i, ok = step_index(0, 3, false)
	expect_row(t, "0,3,back", i, ok, 0, true)
	i, ok = step_index(2, 3, true)
	expect_row(t, "2,3,fwd", i, ok, 2, true)
	i, ok = step_index(1, 3, true)
	expect_row(t, "1,3,fwd", i, ok, 2, true)
	i, ok = step_index(1, 3, false)
	expect_row(t, "1,3,back", i, ok, 0, true)
}

// Upstream tests: enter_opens_only_rows_that_match_the_typed_query.
@(test)
upstream_activation :: proc(t: ^testing.T) {
	i, ok := activation_target("lean", "lean", 2, 3)
	expect_row(t, "selected 2", i, ok, 2, true)
	i, ok = activation_target("lean", "lean", nil, 3)
	expect_row(t, "no selection", i, ok, 0, true)
	i, ok = activation_target("lean", "lean", 9, 3)
	expect_row(t, "stale selection", i, ok, 0, true)
	i, ok = activation_target("leans", "lean", 1, 3)
	expect_row(t, "edited", i, ok, 0, false)
	i, ok = activation_target("lean", "lean", nil, 0)
	expect_row(t, "no rows", i, ok, 0, false)
	i, ok = activation_target("", "", nil, 3)
	expect_row(t, "blank, none", i, ok, 0, false)
	i, ok = activation_target("", "", 1, 3)
	expect_row(t, "blank, explicit", i, ok, 1, true)
}

// The documented correction to the original's invalid-index arithmetic.
@(test)
stale_high_index_is_repaired :: proc(t: ^testing.T) {
	i, ok := step_index(9, 3, false)
	expect_row(t, "9 up with three rows", i, ok, 2, true)
	i, ok = step_index(9, 3, true)
	expect_row(t, "9 down with three rows", i, ok, 2, true)
	i, ok = step_index(3, 3, false)
	expect_row(t, "3 up with three rows", i, ok, 2, true)
	i, ok = step_index(-5, 3, true)
	expect_row(t, "negative down", i, ok, 0, true)
	i, ok = step_index(-5, 3, false)
	expect_row(t, "negative up", i, ok, 2, true)
}

SELECTIONS := [?]Maybe(int){nil, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7}

@(test)
exhaustive_steps :: proc(t: ^testing.T) {
	count := 0
	for n in -2 ..= 5 {
		for sel in SELECTIONS {
			for forward in ([2]bool{false, true}) {
				gi, gok := step_index(sel, n, forward)
				wi, wok := ref_step(sel, n, forward)
				testing.expectf(t, gi == wi && gok == wok, "step %v n=%d fwd=%v: (%d,%v) want (%d,%v)", sel, n, forward, gi, gok, wi, wok)
				if gok {
					testing.expectf(t, gi >= 0 && gi < n, "step %v n=%d result %d outside the list", sel, n, gi)
				} else {
					testing.expectf(t, gi == 0 && n <= 0, "failed step %v n=%d must be (0,false) only for n<=0", sel, n)
				}
				count += 1
			}
		}
	}
	testing.expect_value(t, count, 8 * 11 * 2)
}

QUERIES :: [?]string{"", " ", "lean", "Lean", " lean", "lean ", "leans", "検索", "検 索", "a\x00b", "a\x00c", "\x00", "é", "é"}

@(test)
exhaustive_activation :: proc(t: ^testing.T) {
	count := 0
	for n in -2 ..= 5 {
		for sel in SELECTIONS {
			for q in QUERIES {
				for shown in QUERIES {
					gi, gok := activation_target(q, shown, sel, n)
					wi, wok := ref_activation(q, shown, sel, n)
					testing.expectf(t, gi == wi && gok == wok, "activation %q/%q sel=%v n=%d: (%d,%v) want (%d,%v)", q, shown, sel, n, gi, gok, wi, wok)
					fi, fok := activation_target_flags(q == shown, len(q) != 0, sel, n)
					testing.expectf(t, fi == gi && fok == gok, "flag path disagrees for %q/%q sel=%v n=%d", q, shown, sel, n)
					count += 1
				}
			}
		}
	}
	testing.expect_value(t, count, 8 * 11 * 14 * 14)
	// Every ordered flag pair, independent of any query.
	for n in -2 ..= 5 {
		for sel in SELECTIONS {
			for matches in ([2]bool{false, true}) {
				for nonempty in ([2]bool{false, true}) {
					gi, gok := activation_target_flags(matches, nonempty, sel, n)
					wi, wok := 0, false
					if matches && n > 0 {
						if s, has := sel.?; has && s >= 0 && s < n {
							wi, wok = s, true
						} else if nonempty {
							wi, wok = 0, true
						}
					}
					testing.expectf(t, gi == wi && gok == wok, "flags %v/%v sel=%v n=%d: (%d,%v) want (%d,%v)", matches, nonempty, sel, n, gi, gok, wi, wok)
				}
			}
		}
	}
}

@(test)
key_routing_table :: proc(t: ^testing.T) {
	for key in Key {
		for mask in 0 ..< 16 {
			// shift, control, alt, platform, as a host adapter would read them.
			modified := mask & 1 != 0 || mask & 2 != 0 || mask & 4 != 0 || mask & 8 != 0
			testing.expectf(t, modified == (mask != 0), "mask %d", mask)
			for composing in ([2]bool{false, true}) {
				want := Command.Pass
				switch {
				case composing:
					want = .Pass
				case key == .Enter:
					want = .Activate
				case key == .Up && mask == 0:
					want = .Up
				case key == .Down && mask == 0:
					want = .Down
				}
				got := list_key(key, modified, composing)
				testing.expectf(t, got == want, "key %v mask %d composing %v: %v want %v", key, mask, composing, got, want)
			}
		}
	}
}

@(test)
exact_bytes_and_flags :: proc(t: ^testing.T) {
	// Composed and decomposed forms differ byte-wise: no normalization here.
	i, ok := activation_target("é", "é", nil, 3)
	expect_row(t, "composed vs decomposed", i, ok, 0, false)
	i, ok = activation_target("é", "é", nil, 3)
	expect_row(t, "decomposed equal", i, ok, 0, true)
	// A caller that normalized both sides supplies its own flags.
	i, ok = activation_target_flags(true, true, nil, 3)
	expect_row(t, "normalized equal", i, ok, 0, true)
	i, ok = activation_target("a\x00b", "a\x00c", 1, 3)
	expect_row(t, "NUL suffix differs", i, ok, 0, false)
	i, ok = activation_target("a\x00b", "a\x00b", 1, 3)
	expect_row(t, "NUL suffix equal", i, ok, 1, true)
	i, ok = activation_target("\x00", "", nil, 3)
	expect_row(t, "NUL vs empty", i, ok, 0, false)
	i, ok = activation_target("Lean", "lean", 1, 3)
	expect_row(t, "case differs", i, ok, 0, false)
	i, ok = activation_target(" lean", "lean", 1, 3)
	expect_row(t, "leading space differs", i, ok, 0, false)
	i, ok = activation_target("検索", "検索", nil, 2)
	expect_row(t, "Japanese equal", i, ok, 0, true)
	// Outdated rows never activate, even when the text is identical.
	i, ok = activation_target_flags(false, true, 2, 3)
	expect_row(t, "outdated, selected", i, ok, 0, false)
	// Cleared selection with a blank query has no row; with text it falls back.
	i, ok = activation_target_flags(true, false, nil, 3)
	expect_row(t, "blank, cleared", i, ok, 0, false)
	i, ok = activation_target_flags(true, true, -1, 3)
	expect_row(t, "sentinel, text", i, ok, 0, true)
}

@(test)
large_endpoints :: proc(t: ^testing.T) {
	top := max(int)
	bottom := min(int)
	values := [?]int{bottom, bottom + 1, -1, 0, 1, 2, top - 2, top - 1, top}
	for n in values {
		for cur in values {
			for forward in ([2]bool{false, true}) {
				gi, gok := step_index(cur, n, forward)
				wi, wok := ref_step(cur, n, forward)
				testing.expectf(t, gi == wi && gok == wok, "step %d n=%d fwd=%v: (%d,%v) want (%d,%v)", cur, n, forward, gi, gok, wi, wok)
			}
			ai, aok := activation_target_flags(true, true, cur, n)
			wi, wok := 0, false
			if n > 0 {
				if cur >= 0 && cur < n {
					wi, wok = cur, true
				} else {
					wi, wok = 0, true
				}
			}
			testing.expectf(t, ai == wi && aok == wok, "activation %d n=%d", cur, n)
		}
		for forward in ([2]bool{false, true}) {
			gi, gok := step_index(nil, n, forward)
			wi, wok := ref_step(nil, n, forward)
			testing.expectf(t, gi == wi && gok == wok, "nil n=%d fwd=%v", n, forward)
		}
	}
	// Last and penultimate rows of the largest list.
	i, ok := step_index(top - 1, top, true)
	expect_row(t, "last, down", i, ok, top - 1, true)
	i, ok = step_index(top - 2, top, true)
	expect_row(t, "penultimate, down", i, ok, top - 1, true)
	i, ok = step_index(top, top, true)
	expect_row(t, "stale max, down", i, ok, top - 1, true)
	i, ok = step_index(top, top, false)
	expect_row(t, "stale max, up", i, ok, top - 1, true)
	i, ok = step_index(bottom, top, true)
	expect_row(t, "min, down", i, ok, 0, true)
	i, ok = step_index(bottom, 1, false)
	expect_row(t, "min, one row, up", i, ok, 0, true)
	i, ok = step_index(nil, bottom, true)
	expect_row(t, "min length", i, ok, 0, false)
}

// The two "é" entries of QUERIES are visually identical in an editor, so this
// test pins the intended bytes with escapes and checks the table against them.
@(test)
composed_and_decomposed_by_escape :: proc(t: ^testing.T) {
	composed := "é"
	decomposed := "é"
	testing.expect_value(t, len(composed), 2)
	testing.expect_value(t, len(decomposed), 3)
	i, ok := activation_target(composed, decomposed, nil, 3)
	expect_row(t, "composed vs decomposed", i, ok, 0, false)
	i, ok = activation_target(decomposed, composed, 1, 3)
	expect_row(t, "decomposed vs composed, selected", i, ok, 0, false)
	i, ok = activation_target(composed, "é", nil, 3)
	expect_row(t, "composed equal", i, ok, 0, true)
	i, ok = activation_target(decomposed, "é", 2, 3)
	expect_row(t, "decomposed equal, selected", i, ok, 2, true)
	qs := QUERIES
	testing.expect_value(t, len(qs[12]) + len(qs[13]), 5)
	testing.expect(t, qs[12] != qs[13])
	testing.expect(t, (qs[12] == composed && qs[13] == decomposed) || (qs[12] == decomposed && qs[13] == composed))
}

// Property restatements that do not reuse ref_step's clamp formulation.
@(test)
step_properties :: proc(t: ^testing.T) {
	for n in 1 ..= 6 {
		for cur in -4 ..= 10 {
			fi, fok := step_index(cur, n, true)
			bi, bok := step_index(cur, n, false)
			testing.expectf(t, fok && bok, "cur=%d n=%d must produce a row", cur, n)
			switch {
			case cur < 0:
				testing.expectf(t, fi == 0 && bi == n - 1, "unselected cur=%d n=%d: down %d up %d", cur, n, fi, bi)
			case cur >= n:
				testing.expectf(t, fi == n - 1 && bi == n - 1, "stale cur=%d n=%d: down %d up %d", cur, n, fi, bi)
			case:
				testing.expectf(t, fi >= cur && fi - cur <= 1 && fi < n, "down cur=%d n=%d -> %d", cur, n, fi)
				testing.expectf(t, bi <= cur && cur - bi <= 1 && bi >= 0, "up cur=%d n=%d -> %d", cur, n, bi)
				testing.expectf(t, (fi == cur) == (cur == n - 1), "down edge cur=%d n=%d -> %d", cur, n, fi)
				testing.expectf(t, (bi == cur) == (cur == 0), "up edge cur=%d n=%d -> %d", cur, n, bi)
			}
		}
	}
}

@(test)
activation_properties :: proc(t: ^testing.T) {
	for n in -2 ..= 5 {
		for sel in SELECTIONS {
			for matches in ([2]bool{false, true}) {
				for nonempty in ([2]bool{false, true}) {
					i, ok := activation_target_flags(matches, nonempty, sel, n)
					s, has := sel.?
					valid := has && s >= 0 && s < n
					if ok {
						testing.expectf(t, matches && n > 0 && i >= 0 && i < n, "row %d without eligibility: matches=%v n=%d", i, matches, n)
						testing.expectf(t, (valid && i == s) || (!valid && nonempty && i == 0), "row %d: sel=%v nonempty=%v n=%d", i, sel, nonempty, n)
					} else {
						testing.expectf(t, i == 0, "failed result must carry index 0, got %d", i)
						testing.expectf(t, !matches || n <= 0 || (!valid && !nonempty), "missed row: matches=%v nonempty=%v sel=%v n=%d", matches, nonempty, sel, n)
					}
				}
			}
		}
	}
}

@(test)
key_properties :: proc(t: ^testing.T) {
	for key in Key {
		for modified in ([2]bool{false, true}) {
			for composing in ([2]bool{false, true}) {
				got := list_key(key, modified, composing)
				testing.expectf(t, (got == .Activate) == (!composing && key == .Enter), "activate: %v %v %v -> %v", key, modified, composing, got)
				testing.expectf(t, (got == .Up) == (!composing && !modified && key == .Up), "up: %v %v %v -> %v", key, modified, composing, got)
				testing.expectf(t, (got == .Down) == (!composing && !modified && key == .Down), "down: %v %v %v -> %v", key, modified, composing, got)
				testing.expectf(t, (got == .Pass) == (composing || key == .Other || (modified && key != .Enter)), "pass: %v %v %v -> %v", key, modified, composing, got)
			}
		}
	}
}
