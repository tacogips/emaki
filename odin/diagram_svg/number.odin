// number.odin: Rust `f64` Display (`{}`), byte for byte, with bounded stack storage.
//
// Rust prints the shortest decimal that rounds back to the same f64 (flt2dec Grisu with a
// Dragon fallback). Among the shortest candidates it takes the closest to the exact value, and on
// an exact halfway tie it rounds UP. Go-style Ryu (Odin's strconv) rounds such ties to even, so it
// differs on values such as 2^-25 and 562949953421312.25. This file is exact arithmetic instead:
//
//   1. v = mant * 2^(exp - 52) is expanded to its exact decimal digits (`Dec`).
//   2. The round-trip interval is [lower, upper], the midpoints to the neighbouring floats. The
//      bounds belong to it only when `mant` is even (IEEE round-half-even reads them back).
//   3. For n = 1, 2, ... the two n-digit neighbours of v are the truncation and the truncation
//      plus one unit. The first n where either lies in the interval wins; if both do, the nearer
//      one is chosen and an exact tie goes up.
//
// Nothing is allocated: three `Dec` values and a small output buffer live on the stack.
package emaki_diagram_svg

// A double has at most 767 significant decimal digits; the doubled-mantissa bounds need no more
// than 770. A shift that would overflow sets `overflow`, and the formatter then reports failure.
DEC_CAP :: 800

// value = 0.d[0]d[1]...d[nd-1] * 10^dp, digits 0..9, no leading or trailing zero (nd = 0 is 0).
Dec :: struct {
	d:        [DEC_CAP]u8,
	nd:       int,
	dp:       int,
	overflow: bool,
}

dec_trim :: proc "contextless" (a: ^Dec) {
	for a.nd > 0 && a.d[a.nd - 1] == 0 {a.nd -= 1}
	if a.nd == 0 {a.dp = 0}
}

dec_assign :: proc "contextless" (a: ^Dec, v: u64) {
	buf: [24]u8
	n := 0
	x := v
	for x > 0 {
		buf[n] = u8(x % 10)
		x /= 10
		n += 1
	}
	a.nd = n
	a.dp = n
	a.overflow = false
	for i in 0 ..< n {a.d[i] = buf[n - 1 - i]}
	dec_trim(a)
}

// Multiplies by 2^k, 0 < k <= 60.
dec_left_shift :: proc "contextless" (a: ^Dec, k: uint) {
	if a.nd == 0 {return}
	out: [DEC_CAP + 24]u8
	pos := len(out)
	carry: u64
	for i := a.nd - 1; i >= 0; i -= 1 {
		x := u64(a.d[i]) << k + carry
		pos -= 1
		out[pos] = u8(x % 10)
		carry = x / 10
	}
	for carry > 0 {
		pos -= 1
		out[pos] = u8(carry % 10)
		carry /= 10
	}
	n := len(out) - pos
	if n > DEC_CAP {
		a.overflow = true
		return
	}
	a.dp += n - a.nd
	copy(a.d[:n], out[pos:])
	a.nd = n
	dec_trim(a)
}

// Divides by 2^k, 0 < k <= 60. Exact: the expansion of m / 2^k always terminates.
dec_right_shift :: proc "contextless" (a: ^Dec, k: uint) {
	if a.nd == 0 {return}
	r := 0
	w := 0
	n: u64
	for n >> k == 0 {
		if r >= a.nd {
			for n >> k == 0 {
				n *= 10
				r += 1
			}
			break
		}
		n = n * 10 + u64(a.d[r])
		r += 1
	}
	a.dp -= r - 1
	mask := u64(1) << k - 1
	for r < a.nd {
		dig := n >> k
		n &= mask
		if w >= DEC_CAP {
			a.overflow = true
			return
		}
		a.d[w] = u8(dig)
		w += 1
		n = n * 10 + u64(a.d[r])
		r += 1
	}
	for n > 0 {
		dig := n >> k
		n &= mask
		if w >= DEC_CAP {
			a.overflow = true
			return
		}
		a.d[w] = u8(dig)
		w += 1
		n *= 10
	}
	a.nd = w
	dec_trim(a)
}

// Multiplies by 2^s (s may be negative).
dec_shift :: proc "contextless" (a: ^Dec, s: int) {
	k := s
	for k > 0 && !a.overflow {
		step := min(k, 60)
		dec_left_shift(a, uint(step))
		k -= step
	}
	for k < 0 && !a.overflow {
		step := min(-k, 60)
		dec_right_shift(a, uint(step))
		k += step
	}
}

// Three-way comparison of two positive normalized decimals given as digit slices.
dec_cmp :: proc "contextless" (ad: []u8, adp: int, bd: []u8, bdp: int) -> int {
	if adp != bdp {return -1 if adp < bdp else 1}
	n := max(len(ad), len(bd))
	for i in 0 ..< n {
		x := ad[i] if i < len(ad) else 0
		y := bd[i] if i < len(bd) else 0
		if x != y {return -1 if x < y else 1}
	}
	return 0
}

// The float as an exact decimal and its round-trip bounds.
Float_Interval :: struct {
	v, lower, upper: Dec,
	inclusive:       bool,
}

interval_init :: proc "contextless" (f: ^Float_Interval, bits: u64) {
	MANT_BITS :: 52
	MIN_EXP :: -1022
	raw_exp := int((bits >> MANT_BITS) & 0x7ff)
	mant := bits & (u64(1) << MANT_BITS - 1)
	exp: int
	if raw_exp == 0 {
		exp = MIN_EXP
	} else {
		mant |= u64(1) << MANT_BITS
		exp = raw_exp - 1023
	}
	dec_assign(&f.v, mant)
	dec_shift(&f.v, exp - MANT_BITS)
	// The next float up is (mant + 1) * 2^(exp - 52); the midpoint is (2 mant + 1) * 2^(exp - 53).
	dec_assign(&f.upper, mant * 2 + 1)
	dec_shift(&f.upper, exp - MANT_BITS - 1)
	// Below the lowest mantissa of a binade the spacing halves, except in the lowest binade.
	mant_lo := mant - 1
	exp_lo := exp
	if mant == u64(1) << MANT_BITS && exp != MIN_EXP {
		mant_lo = mant * 2 - 1
		exp_lo = exp - 1
	}
	dec_assign(&f.lower, mant_lo * 2 + 1)
	dec_shift(&f.lower, exp_lo - MANT_BITS - 1)
	f.inclusive = mant % 2 == 0
}

// Shortest digits (Rust rule) of a finite nonzero float. Writes them to `out` and returns the
// count and the decimal point position (value = 0.out * 10^dp).
shortest_digits :: proc "contextless" (bits: u64, out: ^[32]u8) -> (n: int, dp: int, ok: bool) {
	f: Float_Interval
	interval_init(&f, bits)
	if f.v.overflow || f.lower.overflow || f.upper.overflow || f.v.nd == 0 {return 0, 0, false}
	v := &f.v
	for k in 1 ..= 30 {
		if k >= v.nd {
			// The exact value itself is the shortest candidate: nothing shorter was in range.
			if v.nd > 32 {return 0, 0, false}
			copy(out[:v.nd], v.d[:v.nd])
			return v.nd, v.dp, true
		}
		down := v.d[:k]
		c := dec_cmp(down, v.dp, f.lower.d[:f.lower.nd], f.lower.dp)
		ok_down := c > 0 || (c == 0 && f.inclusive)

		up: [32]u8
		copy(up[:k], down)
		up_dp := v.dp
		i := k - 1
		for i >= 0 && up[i] == 9 {
			up[i] = 0
			i -= 1
		}
		up_n := k
		if i < 0 {
			up[0] = 1
			up_dp += 1
			up_n = 1
		} else {
			up[i] += 1
			up_n = i + 1 // trailing zeros left by the carry carry no information
		}
		c = dec_cmp(up[:up_n], up_dp, f.upper.d[:f.upper.nd], f.upper.dp)
		ok_up := c < 0 || (c == 0 && f.inclusive)

		if !ok_down && !ok_up {continue}
		choose_up := ok_up
		if ok_up && ok_down {
			// Compare the dropped tail with one half: d[k] > 5, or == 5 with more digits, or an
			// exact 5 (tie -> up, Rust's choice).
			tail := v.d[k]
			choose_up = tail >= 5
		}
		if choose_up {
			copy(out[:up_n], up[:up_n])
			return up_n, up_dp, true
		}
		copy(out[:k], down)
		return k, v.dp, true
	}
	return 0, 0, false
}
