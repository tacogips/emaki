#+test
package decisions

import "core:testing"

// Literal truth tables come from the reviewed contract, not production outputs.
@(test)
test_independent_flag_tables :: proc(t: ^testing.T) {
	gates := [8]Gate{.Blocked, .Blocked, .Blocked, .Blocked, .Empty, .Send, .Blocked, .Blocked}
	for ready in 0..<2 { for marked in 0..<2 { for nonempty in 0..<2 {
		i := ready*4 + marked*2 + nonempty
		testing.expect_value(t, submit_gate(ready == 1, marked == 1, u64(nonempty)), gates[i])
	} } }
	for bits in 0..<8 {
		testing.expect_value(t, live(bits & 4 != 0, bits & 2 != 0, bits & 1 != 0), bits == 7)
	}
	actions := [4]Action{.Discard, .Clear, .Publish, .Publish}
	for bits in 0..<4 {
		testing.expect_value(t, settle_submit(bits & 2 != 0, bits & 1 != 0), actions[bits])
	}
	releases := [32]Release{
		.Hold, .Hold, .Hold, .Hold, .Hold, .Hold, .Hold, .Hold,
		.Hold, .Hold, .Hold, .Hold, .Hold, .Hold, .Hold, .Hold,
		.Hold, .Hold, .Hold, .Hold, .Hold, .Hold, .Hold, .Hold,
		.Hold, .Complete, .Hold, .Complete, .Abandon, .Complete, .Hold, .Complete,
	}
	for bits in 0..<32 {
		testing.expect_value(t, retire(bits & 16 != 0, bits & 8 != 0, bits & 4 != 0, bits & 2 != 0, bits & 1 != 0), releases[bits])
	}
}

@(test)
test_independent_numeric_cases :: proc(t: ^testing.T) {
	numbers := [4]u64{0, 1, max(u64)-1, max(u64)}
	for n in numbers {
		id, after, ok := issue(n)
		if n == max(u64) { testing.expect(t, !ok && id == 0 && after == n) } else { testing.expect(t, ok && id == n && after == n+1) }
	}
	limit := u64(max(i64))/20
	extent_cases := [6]struct{a, b, points: u64, ok: bool}{
		{0, 0, 0, true}, {1, 2, 60, true}, {limit-1, 1, limit*20, true},
		{limit, 1, 0, false}, {1, limit, 0, false}, {max(u64), max(u64), 0, false},
	}
	for c in extent_cases { p, ok := extent(c.a, c.b); testing.expect(t, p == c.points && ok == c.ok) }
	heights := [5]u32{0, 1, 2, 3, max(u32)}
	for h in heights {
		a, b := split(h); testing.expect(t, a == h/2 && b == h-a && b-a <= 1)
	}
	clamp_cases := [6]struct{want, total, viewport: u64, follow: bool, expected: u64}{
		{0, 0, 0, false, 0}, {7, 5, 9, false, 0}, {2, 10, 3, false, 2},
		{8, 10, 3, false, 7}, {2, 10, 3, true, 7}, {max(u64), max(u64), 0, false, max(u64)},
	}
	for c in clamp_cases { testing.expect_value(t, clamp_top(c.want, c.total, c.viewport, c.follow), c.expected) }
}
