// Package charts: pure chart math, compact formatting, measured layout and
// pointer decisions. Port of crates/emaki-core/src/charts/{mod,scale,arc,tooltip}.rs
// at 6937479. See design.md for the full contract.
//
// All f32 arithmetic is left-associated exactly as the Rust source. Rust's
// f32/f64 min/max/clamp semantics are reproduced by the helpers below because
// Odin's builtin min/max do not follow IEEE minNum/maxNum for NaN.
package charts

foreign import libm "system:System"

Point2 :: struct {
	x, y: f32,
}

Size2 :: struct {
	width, height: f32,
}

Rect2 :: struct {
	x, y, width, height: f32,
}

OptionalF32 :: struct {
	value:   f32,
	present: bool,
}

// Status reports storage failures. Invalid numeric inputs are ordinary Ok.
Status :: enum u8 {
	Ok,
	Overflow,
	Allocation_Failed,
}

rect_zero :: proc() -> Rect2 {
	return Rect2{}
}

rect_from_size :: proc(size: Size2) -> Rect2 {
	return Rect2{x = 0, y = 0, width = size.width, height = size.height}
}

left :: proc(r: Rect2) -> f32 {
	return r.x
}

right :: proc(r: Rect2) -> f32 {
	return r.x + r.width
}

top :: proc(r: Rect2) -> f32 {
	return r.y
}

bottom :: proc(r: Rect2) -> f32 {
	return r.y + r.height
}

// contains is inclusive on both ends of both axes. It is false for invalid
// rectangles (non-finite fields or non-positive dimensions) and non-finite points.
contains :: proc(r: Rect2, point: Point2) -> bool {
	if !rect_valid(r) || !is_finite(point.x) || !is_finite(point.y) {
		return false
	}
	return point.x >= left(r) && point.x <= right(r) && point.y >= top(r) && point.y <= bottom(r)
}

sanitize_non_negative :: proc(v: f64) -> f64 {
	if is_finite(v) && v > 0 {
		return v
	}
	return 0
}

sanitize_non_negative_f32 :: proc(v: f32) -> f32 {
	if is_finite(v) && v > 0 {
		return v
	}
	return 0
}

sanitize_percent :: proc(v: f32) -> f32 {
	if !is_finite(v) || v <= 0 {
		return 0
	}
	return f32_min(v, 100)
}

sanitize_fraction :: proc(v: f32) -> f32 {
	if !is_finite(v) || v <= 0 {
		return 0
	}
	return f32_min(v, 1)
}

// ---------------------------------------------------------------------------
// Rust-compatible numeric helpers (private).

@(private)
is_finite :: proc "contextless" (x: $T) -> bool {
	return x - x == 0
}

@(private)
is_neg_zero :: proc "contextless" (x: $T) -> bool {
	return x == 0 && 1 / x < 0
}

// Rust f32::min: a single NaN selects the other operand; -0 orders below +0.
@(private)
f32_min :: proc "contextless" (a, b: f32) -> f32 {
	if a != a {return b}
	if b != b {return a}
	if a < b {return a}
	if b < a {return b}
	if is_neg_zero(a) {return a}
	return b
}

@(private)
f32_max :: proc "contextless" (a, b: f32) -> f32 {
	if a != a {return b}
	if b != b {return a}
	if a > b {return a}
	if b > a {return b}
	if is_neg_zero(a) {return b}
	return a
}

@(private)
f64_max :: proc "contextless" (a, b: f64) -> f64 {
	if a != a {return b}
	if b != b {return a}
	if a > b {return a}
	if b > a {return b}
	if is_neg_zero(a) {return b}
	return a
}

// Rust float clamp without the argument assertion: NaN input stays NaN.
@(private)
clamp_f32 :: proc "contextless" (x, lo, hi: f32) -> f32 {
	r := x
	if r < lo {r = lo}
	if r > hi {r = hi}
	return r
}

@(private)
clamp_f64 :: proc "contextless" (x, lo, hi: f64) -> f64 {
	r := x
	if r < lo {r = lo}
	if r > hi {r = hi}
	return r
}

// Rust saturating float-to-u64 cast (NaN and negatives give 0).
@(private)
float_to_u64_sat :: proc "contextless" (x: $T) -> u64 {
	if x != x || x <= 0 {
		return 0
	}
	if x >= 18446744073709551616.0 {
		return max(u64)
	}
	return u64(x)
}

@(private)
rect_valid :: proc(r: Rect2) -> bool {
	return is_finite(r.x) && is_finite(r.y) && is_finite(r.width) && is_finite(r.height) && r.width > 0 && r.height > 0
}

// ---------------------------------------------------------------------------
// Compact value formatting.
//
// Fixed decimal formatting is exact (arbitrary-precision integer arithmetic on
// the binary mantissa) and rounds to nearest, ties to even, as Rust `{:.N}`.

@(private)
BIG_LIMBS :: 40
@(private)
SCRATCH_LEN :: 400

// format_compact_value writes the compact text of v into dst without a
// terminator. If dst is too short nothing is written and ("", false) returns.
// 320 bytes always suffice.
format_compact_value :: proc(v: f64, dst: []u8) -> (text: string, ok: bool) {
	x := sanitize_non_negative(v)
	scratch: [SCRATCH_LEN]u8
	n: int
	switch {
	case x == 0:
		scratch[0] = '0'
		n = 1
	case x >= 1_000_000_000.0:
		n = format_scaled(x / 1_000_000_000.0, 'B', scratch[:])
	case x >= 1_000_000.0:
		n = format_scaled(x / 1_000_000.0, 'M', scratch[:])
	case x >= 1_000.0:
		n = format_scaled(x / 1_000.0, 'K', scratch[:])
	case x < 10.0:
		if x < 0.01 {
			n = format_fixed(x, 4, scratch[:])
		} else {
			n = format_fixed(x, 2, scratch[:])
		}
		n = trim_decimal(scratch[:], n)
	case:
		n = format_fixed(x, 0, scratch[:])
	}
	if n > len(dst) {
		return "", false
	}
	copy(dst[:n], scratch[:n])
	return string(dst[:n]), true
}

@(private)
format_scaled :: proc(scaled: f64, suffix: u8, out: []u8) -> int {
	n: int
	if scaled >= 100.0 {
		n = format_fixed(scaled, 0, out)
	} else if scaled >= 10.0 {
		n = format_fixed(scaled, 1, out)
		n = trim_decimal(out, n)
	} else {
		n = format_fixed(scaled, 2, out)
		n = trim_decimal(out, n)
	}
	out[n] = suffix
	return n + 1
}

// trim_decimal removes trailing fractional zeros and a dangling dot. Callers
// only pass text that contains a dot.
@(private)
trim_decimal :: proc(out: []u8, n_in: int) -> int {
	n := n_in
	for n > 0 && out[n - 1] == '0' {
		n -= 1
	}
	if n > 0 && out[n - 1] == '.' {
		n -= 1
	}
	return n
}

// format_fixed writes x (finite, >= 0) with exactly prec decimals (0..4).
@(private)
format_fixed :: proc(x: f64, prec: int, out: []u8) -> int {
	bits := transmute(u64)x
	exp_bits := int((bits >> 52) & 0x7ff)
	frac := bits & ((u64(1) << 52) - 1)
	m: u64
	e: int
	if exp_bits == 0 {
		m = frac
		e = -1074
	} else {
		m = frac | (u64(1) << 52)
		e = exp_bits - 1075
	}

	limbs: [BIG_LIMBS]u32
	limbs[0] = u32(m)
	limbs[1] = u32(m >> 32)

	factor: u64 = 1
	for _ in 0 ..< prec {
		factor *= 10
	}
	carry: u64 = 0
	for i in 0 ..< BIG_LIMBS {
		t := u64(limbs[i]) * factor + carry
		limbs[i] = u32(t)
		carry = t >> 32
	}

	if e >= 0 {
		big_shl(&limbs, e)
	} else {
		big_shr_round_even(&limbs, -e)
	}

	// Decimal digits, least significant first.
	digits: [SCRATCH_LEN]u8
	nd := 0
	hi := BIG_LIMBS
	for hi > 0 && limbs[hi - 1] == 0 {
		hi -= 1
	}
	for hi > 0 {
		rem: u64 = 0
		for i := hi - 1; i >= 0; i -= 1 {
			cur := (rem << 32) | u64(limbs[i])
			limbs[i] = u32(cur / 1_000_000_000)
			rem = cur % 1_000_000_000
		}
		for hi > 0 && limbs[hi - 1] == 0 {
			hi -= 1
		}
		for _ in 0 ..< 9 {
			digits[nd] = '0' + u8(rem % 10)
			rem /= 10
			nd += 1
		}
	}
	for nd > prec + 1 && digits[nd - 1] == '0' {
		nd -= 1
	}
	for nd < prec + 1 {
		digits[nd] = '0'
		nd += 1
	}

	n := 0
	for i := nd - 1; i >= prec; i -= 1 {
		out[n] = digits[i]
		n += 1
	}
	if prec > 0 {
		out[n] = '.'
		n += 1
		for i := prec - 1; i >= 0; i -= 1 {
			out[n] = digits[i]
			n += 1
		}
	}
	return n
}

@(private)
big_shl :: proc(a: ^[BIG_LIMBS]u32, s: int) {
	ws := s / 32
	bs := uint(s % 32)
	for i := BIG_LIMBS - 1; i >= 0; i -= 1 {
		src := i - ws
		v: u64 = 0
		if src >= 0 {
			v = u64(a[src]) << bs
		}
		if src >= 1 && bs != 0 {
			v |= u64(a[src - 1]) >> (32 - bs)
		}
		a[i] = u32(v)
	}
}

// big_shr_round_even computes round-half-even(a / 2^s) in place, 1 <= s < 32*BIG_LIMBS.
@(private)
big_shr_round_even :: proc(a: ^[BIG_LIMBS]u32, s: int) {
	low := s - 1
	lw := low / 32
	lb := uint(low % 32)
	sticky := false
	for i in 0 ..< lw {
		if a[i] != 0 {
			sticky = true
		}
	}
	if lb != 0 && (a[lw] & ((u32(1) << lb) - 1)) != 0 {
		sticky = true
	}
	half := ((a[lw] >> lb) & 1) == 1

	ws := s / 32
	bs := uint(s % 32)
	for i in 0 ..< BIG_LIMBS {
		src := i + ws
		v: u64 = 0
		if src < BIG_LIMBS {
			v = u64(a[src]) >> bs
		}
		if bs != 0 && src + 1 < BIG_LIMBS {
			v |= u64(a[src + 1]) << (32 - bs)
		}
		a[i] = u32(v)
	}

	if half && (sticky || (a[0] & 1) == 1) {
		for i in 0 ..< BIG_LIMBS {
			a[i] += 1
			if a[i] != 0 {
				break
			}
		}
	}
}

// ---------------------------------------------------------------------------
// libm: Rust f32/f64 transcendentals call the platform libm, so do we.

@(default_calling_convention = "c")
foreign libm {
	@(link_name = "log10", private)
	c_log10 :: proc(x: f64) -> f64 ---
	@(link_name = "pow", private)
	c_pow :: proc(x, y: f64) -> f64 ---
	// Darwin math.h implements __sincosf with this two-float return ABI.
	// The Rust reference uses the same paired reduction for both angles.
	@(link_name = "__sincosf_stret", private)
	c_sincosf :: proc(x: f32) -> struct {sin, cos: f32} ---
	@(link_name = "tanf", private)
	c_tanf :: proc(x: f32) -> f32 ---
}
