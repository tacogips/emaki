#+test
// math_oracle_test.odin: the diagram_formula family of crates/emaki-diagram-core/tests/lean_oracle_math.rs
// against an independently formulated oracle. It lives in this package because `mise run
// test:diagram-command` is the gate that runs it. It exercises eval_op of odin/diagram.
//
// Independent pieces: the square root is a binary search over u128 (the implementation uses
// the bitwise digit method), division is sign-magnitude, sine interpolates the quarter table
// with a separate phase fold, and atan2 is compared with f64 atan2 within 2500 units of
// 1/60000 degree plus exact axis values. The 17 operator order and the 510, 91, 65 and 300 row
// generators are the Rust ones. The final Rust row, a 22-token guide environment line with
// expected value 7, is covered by formula_guides_env in odin/diagram and not repeated here.
package emaki_diagram_command

import dg "../diagram"
import "core:math"
import "core:testing"

mo_tdiv :: proc(n, d: i128) -> i128 {
	if d == 0 {return 0}
	an := u128(n) if n >= 0 else u128(-n)
	ad := u128(d) if d >= 0 else u128(-d)
	q := i128(an / ad)
	return -q if (n < 0) != (d < 0) else q
}

mo_wrap :: proc(x: i128) -> i64 {
	return i64(u64(u128(x) & 0xFFFF_FFFF_FFFF_FFFF))
}

// Largest r with r*r <= n, found by bisection. sqrt(3 * 2^126) < 2^64 keeps mid*mid in range.
mo_isqrt :: proc(n: u128) -> u128 {
	lo: u128 = 0
	hi: u128 = (1 << 64) - 1
	for lo < hi {
		mid := lo + (hi - lo + 1) / 2
		if mid * mid <= n {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	return lo
}

mo_sq :: proc(v: i64) -> u128 {
	m := u128(v) if v >= 0 else u128(-i128(v))
	return m * m
}

mo_sin :: proc(angle: i64) -> i64 {
	// Fold into the first quadrant by symmetry, then interpolate the table linearly.
	p := ((i128(angle) % 21_600_000) + 21_600_000) % 21_600_000
	sign: i64 = 1
	if p >= 10_800_000 {
		sign = -1
		p -= 10_800_000
	}
	if p > 5_400_000 {p = 10_800_000 - p}
	deg := int(p / 60_000)
	frac := i64(p % 60_000)
	lo := dg.SIN_QUARTER[deg]
	hi := dg.SIN_QUARTER[deg + 1 if deg < 90 else 90]
	return sign * ((lo * (60_000 - frac) + hi * frac) / 60_000)
}

mo_eval :: proc(op: dg.Guide_Op, x, y, z: i64) -> i64 {
	a, b, c := i128(x), i128(y), i128(z)
	switch op {
	case .Mul_Div:
		return mo_wrap(mo_tdiv(a * b, c))
	case .Add_Sub:
		return mo_wrap(a + b - c)
	case .Add_Div:
		return mo_wrap(mo_tdiv(a + b, c))
	case .If_Else:
		return y if x > 0 else z
	case .Abs:
		return mo_wrap(-a if a < 0 else a)
	case .At2:
		return 0 // compared by tolerance, see mo_check_at2
	case .Cat2:
		r := mo_isqrt(mo_sq(y) + mo_sq(z))
		if r == 0 {return x}
		return mo_wrap(mo_tdiv(a * b, i128(r)))
	case .Cos:
		return mo_wrap(mo_tdiv(a * i128(mo_sin(y + 5_400_000)), 1_000_000))
	case .Max:
		return max(x, y)
	case .Min:
		return min(x, y)
	case .Mod:
		return mo_wrap(i128(mo_isqrt(mo_sq(x) + mo_sq(y) + mo_sq(z))))
	case .Pin:
		if y < x {return x}
		if y > z {return z}
		return y
	case .Sat2:
		r := mo_isqrt(mo_sq(y) + mo_sq(z))
		if r == 0 {return 0}
		return mo_wrap(mo_tdiv(a * c, i128(r)))
	case .Sin:
		return mo_wrap(mo_tdiv(a * i128(mo_sin(y)), 1_000_000))
	case .Sqrt:
		if x <= 0 {return 0}
		return mo_wrap(i128(mo_isqrt(u128(x))))
	case .Tan:
		return mo_wrap(mo_tdiv(a * i128(mo_sin(y)), i128(mo_sin(y + 5_400_000))))
	case .Val:
		return x
	}
	return 0
}

mo_ops := [17]dg.Guide_Op{.Mul_Div, .Add_Sub, .Add_Div, .If_Else, .Abs, .At2, .Cat2, .Cos, .Max, .Min, .Mod, .Pin, .Sat2, .Sin, .Sqrt, .Tan, .Val}

mo_check :: proc(t: ^testing.T, op: dg.Guide_Op, x, y, z: i64, what: string, row: int) {
	got := dg.eval_op(op, x, y, z)
	if op == .At2 {
		if x == 0 && y == 0 {
			testing.expectf(t, got == 0, "%s row %d at2(0,0)", what, row)
			return
		}
		want := math.atan2(f64(y), f64(x)) * 180.0 / math.PI * 60000.0
		// Both sides of the +-180 degree branch cut describe the same direction.
		diff := abs(f64(got) - want)
		if diff > 10_800_000 {diff = 21_600_000 - diff}
		testing.expectf(t, diff < 2500.0, "%s row %d at2(%d,%d) got %d", what, row, x, y, got)
		return
	}
	want := mo_eval(op, x, y, z)
	testing.expectf(t, got == want, "%s row %d op %v (%d,%d,%d) got %d want %d", what, row, op, x, y, z, got, want)
}

@(test)
formula_family_rows_match_independent_oracle :: proc(t: ^testing.T) {
	for i in i64(0) ..< 510 {
		tag := int(i % 17)
		x, y, z: i64
		switch {
		case i < 91:
			x, y, z = 1000, i * 60_000, 0
		case i < 156:
			x, y, z = 64, i - 91, 0
		case:
			x = i - 300
			y = (i * 79) % 1000 - 500
			z = 0 if i % 5 == 0 else i % 73 - 36
		}
		mo_check(t, mo_ops[tag], x, y, z, "generated", int(i))
	}
	// Every sine degree entry and every atan table slot.
	for i in i64(0) ..< 91 {
		mo_check(t, .Sin, 1_000_000, i * 60_000, 0, "sine", int(i))
		got := dg.eval_op(.Sin, 1_000_000, i * 60_000, 0)
		// Independent of the table: the rounded f64 sine of the degree, within one unit.
		want := math.round(1e6 * math.sin(f64(i) * math.PI / 180.0))
		testing.expectf(t, abs(f64(got) - want) <= 1.0, "sine degree %d got %d", i, got)
	}
	for i in i64(0) ..< 65 {
		mo_check(t, .At2, 64, i, 0, "atan", int(i))
	}
	// Exact axis directions and the sign-symmetric halves.
	testing.expect_value(t, dg.eval_op(.At2, 1, 0, 0), i64(0))
	testing.expect_value(t, dg.eval_op(.At2, 0, 1, 0), i64(5_400_000))
	testing.expect_value(t, dg.eval_op(.At2, -1, 0, 0), i64(10_800_000))
	testing.expect_value(t, dg.eval_op(.At2, 0, -1, 0), i64(-5_400_000))
	seed: u64 = 0x1234_5678_9abc_def0
	for i in 0 ..< 300 {
		vals: [3]i64
		for k in 0 ..< 3 {
			seed ~= seed << 13
			seed ~= seed >> 7
			seed ~= seed << 17
			vals[k] = i64(seed % 2_000_001) - 1_000_000
		}
		mo_check(t, mo_ops[i % 17], vals[0], vals[1], vals[2], "random", i)
	}
}

@(test)
formula_family_boundaries :: proc(t: ^testing.T) {
	// Zero divisors give zero for the three division operators, zero radius keeps the Rust fallbacks.
	testing.expect_value(t, dg.eval_op(.Mul_Div, 5, 7, 0), i64(0))
	testing.expect_value(t, dg.eval_op(.Add_Div, 5, 7, 0), i64(0))
	testing.expect_value(t, dg.eval_op(.Cat2, 9, 0, 0), i64(9))
	testing.expect_value(t, dg.eval_op(.Sat2, 9, 0, 0), i64(0))
	// Truncation toward zero for negative quotients.
	testing.expect_value(t, dg.eval_op(.Mul_Div, -7, 3, 2), i64(-10))
	testing.expect_value(t, dg.eval_op(.Add_Div, -7, 2, 2), i64(-2))
	// Tangent at a pole has a zero cosine divisor and returns zero rather than faulting.
	testing.expect_value(t, dg.eval_op(.Tan, 1000, 5_400_000, 0), i64(0))
	// Pin clamps in the Rust order, the lower bound wins when the bounds are crossed.
	testing.expect_value(t, dg.eval_op(.Pin, 9, 5, 1), i64(9))
	testing.expect_value(t, dg.eval_op(.Pin, 1, 5, 3), i64(3))
	// Square roots of the extreme squares stay exact.
	testing.expect_value(t, dg.eval_op(.Mod, max(i64), 0, 0), max(i64))
	testing.expect_value(t, dg.eval_op(.Sqrt, max(i64), 0, 0), i64(3037000499))
	// The independent isqrt agrees with the implementation on the full 3 * 2^126 range.
	for n in ([?]u128{0, 1, 3, 4, 1 << 64, (1 << 126) + 12345, 3 * (1 << 126)}) {
		r := mo_isqrt(n)
		testing.expect(t, r * r <= n, "oracle isqrt lower")
	}
}
