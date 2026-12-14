package rich_codec

// Exact numeric conversion for the emaki-doc-v1 codec. No float intermediate
// is ever used: decimal lexemes are converted to binary32 with fixed-capacity
// bignum comparisons (nearest, ties to even) and binary32 values are printed
// with the Burger-Dybvig free-format algorithm (shortest digits in the
// rounding interval, nearest, ties toward the larger magnitude), which is the
// spelling of Rust's Display for f32 (fixed notation, no exponent).
//
// Proof scope: proofs/Codec.lean states the pure algorithms over Nat. Machine
// widths, limb bounds and agreement with Rust bytes are checked by tests.

@(private)
BIG_LIMBS :: 128 // 4096 bits; the worst case parse needs about 3700 bits

// Fixed capacity unsigned bignum, little-endian u32 limbs. `bad` latches when
// an operation would exceed the capacity (unreachable for admitted lexemes).
@(private)
Big :: struct {
	limb: [BIG_LIMBS]u32,
	n:    int,
	bad:  bool,
}

@(private)
big_set_u64 :: proc(b: ^Big, v: u64) {
	b^ = {}
	if v == 0 {
		return
	}
	b.limb[0] = u32(v)
	b.limb[1] = u32(v >> 32)
	b.n = 2 if b.limb[1] != 0 else 1
}

@(private)
big_mul_add :: proc(b: ^Big, m: u32, add: u32) {
	carry := u64(add)
	for i in 0 ..< b.n {
		t := u64(b.limb[i]) * u64(m) + carry
		b.limb[i] = u32(t)
		carry = t >> 32
	}
	if carry != 0 {
		if b.n >= BIG_LIMBS {
			b.bad = true
			return
		}
		b.limb[b.n] = u32(carry)
		b.n += 1
	}
}

@(private)
big_mul_pow10 :: proc(b: ^Big, k: int) {
	rest := k
	for rest >= 9 {
		big_mul_add(b, 1_000_000_000, 0)
		rest -= 9
	}
	if rest > 0 {
		m: u32 = 1
		for _ in 0 ..< rest {
			m *= 10
		}
		big_mul_add(b, m, 0)
	}
}

@(private)
big_shl :: proc(b: ^Big, s: int) {
	if b.n == 0 || s <= 0 {
		return
	}
	words := s / 32
	bits := uint(s % 32)
	extra := 1 if bits != 0 else 0
	if b.n + words + extra > BIG_LIMBS {
		b.bad = true
		return
	}
	if bits != 0 {
		carry: u32 = 0
		for i in 0 ..< b.n {
			t := b.limb[i]
			b.limb[i] = (t << bits) | carry
			carry = t >> (32 - bits)
		}
		if carry != 0 {
			b.limb[b.n] = carry
			b.n += 1
		}
	}
	if words > 0 {
		for i := b.n - 1; i >= 0; i -= 1 {
			b.limb[i + words] = b.limb[i]
		}
		for i in 0 ..< words {
			b.limb[i] = 0
		}
		b.n += words
	}
}

@(private)
big_add :: proc(a: ^Big, b: ^Big) {
	n := max(a.n, b.n)
	carry: u64 = 0
	for i in 0 ..< n {
		x := u64(a.limb[i]) if i < a.n else 0
		y := u64(b.limb[i]) if i < b.n else 0
		t := x + y + carry
		a.limb[i] = u32(t)
		carry = t >> 32
	}
	a.n = n
	if carry != 0 {
		if a.n >= BIG_LIMBS {
			a.bad = true
			return
		}
		a.limb[a.n] = u32(carry)
		a.n += 1
	}
}

// a -= b, requires a >= b.
@(private)
big_sub :: proc(a: ^Big, b: ^Big) {
	borrow: i64 = 0
	for i in 0 ..< a.n {
		y := i64(b.limb[i]) if i < b.n else 0
		t := i64(a.limb[i]) - y - borrow
		if t < 0 {
			t += 1 << 32
			borrow = 1
		} else {
			borrow = 0
		}
		a.limb[i] = u32(t)
	}
	for a.n > 0 && a.limb[a.n - 1] == 0 {
		a.n -= 1
	}
}

@(private)
big_cmp :: proc(a: ^Big, b: ^Big) -> int {
	if a.n != b.n {
		return -1 if a.n < b.n else 1
	}
	for i := a.n - 1; i >= 0; i -= 1 {
		if a.limb[i] != b.limb[i] {
			return -1 if a.limb[i] < b.limb[i] else 1
		}
	}
	return 0
}

@(private)
big_bitlen :: proc(a: ^Big) -> int {
	if a.n == 0 {
		return 0
	}
	top := a.limb[a.n - 1]
	bits := 0
	for top != 0 {
		bits += 1
		top >>= 1
	}
	return (a.n - 1) * 32 + bits
}

// ---------------------------------------------------------------------------
// Integers

// Checked decimal accumulation. The lexeme must be a non-empty digit string.
// Before digit d the accumulator must satisfy acc <= (limit - d) / 10.
@(private)
parse_digits :: proc(s: string, limit: u64) -> (v: u64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		d := u64(c - '0')
		if d > limit || v > (limit - d) / 10 {
			return 0, false
		}
		v = v * 10 + d
	}
	return v, true
}

// parse_u64 accepts digits only: a minus sign (including -0), a fraction or an
// exponent is rejected even when integral.
@(private)
parse_u64 :: proc(s: string) -> (v: u64, ok: bool) {
	return parse_digits(s, max(u64))
}

// parse_i64 is a private tested primitive (no v1 field has a signed type).
@(private)
parse_i64 :: proc(s: string) -> (v: i64, ok: bool) {
	if len(s) > 0 && s[0] == '-' {
		mag, mok := parse_digits(s[1:], 1 << 63)
		if !mok {
			return 0, false
		}
		if mag == 1 << 63 {
			return min(i64), true
		}
		return -i64(mag), true
	}
	mag, mok := parse_digits(s, (1 << 63) - 1)
	if !mok {
		return 0, false
	}
	return i64(mag), true
}

// Emits the decimal digits of v with unsigned div/mod 10, returning the count.
// buf must hold at least 20 bytes.
@(private)
format_u64 :: proc(buf: []u8, v: u64) -> int {
	tmp: [20]u8
	n := 0
	x := v
	if x == 0 {
		buf[0] = '0'
		return 1
	}
	for x != 0 {
		tmp[n] = u8('0') + u8(x % 10)
		x /= 10
		n += 1
	}
	for i in 0 ..< n {
		buf[i] = tmp[n - 1 - i]
	}
	return n
}

// Signed formatting with a separate sign. buf must hold at least 21 bytes.
@(private)
format_i64 :: proc(buf: []u8, v: i64) -> int {
	if v >= 0 {
		return format_u64(buf, u64(v))
	}
	buf[0] = '-'
	mag := u64(0) - u64(v) // two's complement magnitude, exact for min(i64)
	return 1 + format_u64(buf[1:], mag)
}

// ---------------------------------------------------------------------------
// Decimal -> binary32

@(private)
F32_Status :: enum u8 {
	Ok,
	Overflow, // rounds to infinity
}

@(private)
EXP_SATURATE :: 1_000_000_000

// Scans a JSON number lexeme into its parts.
@(private)
Lexeme :: struct {
	neg:  bool,
	ip:   string, // integer digits
	fp:   string, // fraction digits (without the point)
	exp:  i64, // saturated exponent
}

@(private)
split_lexeme :: proc(s: string) -> (lx: Lexeme, ok: bool) {
	i := 0
	if i < len(s) && s[i] == '-' {
		lx.neg = true
		i += 1
	}
	st := i
	for i < len(s) && s[i] >= '0' && s[i] <= '9' {
		i += 1
	}
	lx.ip = s[st:i]
	if len(lx.ip) == 0 {
		return {}, false
	}
	if i < len(s) && s[i] == '.' {
		i += 1
		st = i
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			i += 1
		}
		lx.fp = s[st:i]
		if len(lx.fp) == 0 {
			return {}, false
		}
	}
	if i < len(s) && (s[i] == 'e' || s[i] == 'E') {
		i += 1
		eneg := false
		if i < len(s) && (s[i] == '+' || s[i] == '-') {
			eneg = s[i] == '-'
			i += 1
		}
		st = i
		if st == len(s) {
			return {}, false
		}
		e: i64 = 0
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			if e < EXP_SATURATE {
				e = e * 10 + i64(s[i] - '0')
				if e > EXP_SATURATE {
					e = EXP_SATURATE
				}
			}
			i += 1
		}
		lx.exp = -e if eneg else e
	}
	if i != len(s) {
		return {}, false
	}
	return lx, true
}

@(private)
digit_at :: proc(lx: Lexeme, i: int) -> u8 {
	if i < len(lx.ip) {
		return lx.ip[i]
	}
	return lx.fp[i - len(lx.ip)]
}

// Compares V = A / B with T * 2^E exactly: returns -1, 0 or 1, or 2 when the
// fixed capacity would be exceeded (unreachable for admitted lexemes).
@(private)
cmp_scaled :: proc(a: ^Big, b: ^Big, t: u32, e: int) -> int {
	left := a^
	right: Big
	if t != 0 {
		right = b^
		big_mul_add(&right, t, 0)
	}
	if e >= 0 {
		big_shl(&right, e)
	} else {
		big_shl(&left, -e)
	}
	if left.bad || right.bad {
		return 2
	}
	return big_cmp(&left, &right)
}

// Parses a JSON number lexeme into the nearest binary32 bit pattern (ties to
// even), without any float intermediate. Returns Overflow when the correctly
// rounded result is infinite. A negative zero or underflow keeps its sign.
@(private)
parse_f32_bits :: proc(s: string) -> (bits: u32, st: F32_Status, ok: bool) {
	lx, lok := split_lexeme(s)
	if !lok {
		return 0, .Ok, false
	}
	sign: u32 = 0x8000_0000 if lx.neg else 0
	total := len(lx.ip) + len(lx.fp)
	lead := 0
	for lead < total && digit_at(lx, lead) == '0' {
		lead += 1
	}
	if lead == total {
		return sign, .Ok, true // zero
	}
	last := total - 1
	for digit_at(lx, last) == '0' {
		last -= 1
	}
	n := last - lead + 1
	exp10 := lx.exp - i64(len(lx.fp)) + i64(total - 1 - last)
	adj := exp10 + i64(n) - 1
	if adj < -46 {
		return sign, .Ok, true
	}
	if adj > 38 {
		return sign | 0x7F80_0000, .Overflow, true
	}

	// V = A / B with A = digits * 10^max(exp10,0), B = 10^max(-exp10,0).
	a: Big
	chunk: u32 = 0
	cnt := 0
	for i in lead ..= last {
		chunk = chunk * 10 + u32(digit_at(lx, i) - '0')
		cnt += 1
		if cnt == 9 {
			big_mul_add(&a, 1_000_000_000, chunk)
			chunk = 0
			cnt = 0
		}
	}
	if cnt > 0 {
		m: u32 = 1
		for _ in 0 ..< cnt {
			m *= 10
		}
		big_mul_add(&a, m, chunk)
	}
	b: Big
	big_set_u64(&b, 1)
	if exp10 > 0 {
		big_mul_pow10(&a, int(exp10))
	} else if exp10 < 0 {
		big_mul_pow10(&b, int(-exp10))
	}
	if a.bad || b.bad {
		return 0, .Ok, false
	}

	// floor(log2 V) is bitlen(A) - bitlen(B) or one less.
	l := big_bitlen(&a) - big_bitlen(&b)
	c := cmp_scaled(&a, &b, 1, l)
	if c == 2 {
		return 0, .Ok, false
	}
	if c < 0 {
		l -= 1
	}
	e := max(l - 23, -149)

	// Largest q with q * 2^e <= V.
	lo: u64 = 0
	hi: u64 = (1 << 24) - 1
	for lo < hi {
		mid := (lo + hi + 1) / 2
		c = cmp_scaled(&a, &b, u32(mid), e)
		if c == 2 {
			return 0, .Ok, false
		}
		if c >= 0 {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	q := lo
	// Round at the midpoint (2q+1) * 2^(e-1), ties to even.
	c = cmp_scaled(&a, &b, u32(2 * q + 1), e - 1)
	if c == 2 {
		return 0, .Ok, false
	}
	if c > 0 || (c == 0 && q % 2 == 1) {
		q += 1
	}
	// bits = ((e + 150) << 23) + q - 2^23 for q in [2^23, 2^24]; for the
	// subnormal exponent e = -149 this is q itself.
	pattern := (u64(e + 150) << 23) + q - (1 << 23)
	if pattern >= 0x7F80_0000 {
		return sign | 0x7F80_0000, .Overflow, true
	}
	return sign | u32(pattern), .Ok, true
}

// ---------------------------------------------------------------------------
// binary32 -> shortest decimal

@(private)
is_finite_bits :: proc(bits: u32) -> bool {
	return (bits >> 23) & 0xFF != 0xFF
}

// Writes the Rust Display spelling of a finite binary32 (any NaN or infinity
// must be mapped by the caller). Returns the byte count. buf holds >= 64 bytes.
@(private)
format_f32_bits :: proc(buf: []u8, bits: u32) -> int {
	n := 0
	if bits & 0x8000_0000 != 0 {
		buf[0] = '-'
		n = 1
	}
	expf := int((bits >> 23) & 0xFF)
	frac := u64(bits & 0x7F_FFFF)
	if expf == 0 && frac == 0 {
		buf[n] = '0'
		return n + 1
	}
	m: u64
	e: int
	if expf == 0 {
		m = frac
		e = -149
	} else {
		m = frac | (1 << 23)
		e = expf - 150
	}
	even := m % 2 == 0
	boundary := m == (1 << 23) && expf > 1

	r, s, mp, mm: Big
	if e >= 0 {
		if !boundary {
			big_set_u64(&r, m)
			big_shl(&r, e + 1)
			big_set_u64(&s, 2)
			big_set_u64(&mp, 1)
			big_shl(&mp, e)
			mm = mp
		} else {
			big_set_u64(&r, m)
			big_shl(&r, e + 2)
			big_set_u64(&s, 4)
			big_set_u64(&mp, 1)
			big_shl(&mp, e + 1)
			big_set_u64(&mm, 1)
			big_shl(&mm, e)
		}
	} else {
		if !boundary {
			big_set_u64(&r, m * 2)
			big_set_u64(&s, 1)
			big_shl(&s, -e + 1)
			big_set_u64(&mp, 1)
			big_set_u64(&mm, 1)
		} else {
			big_set_u64(&r, m * 4)
			big_set_u64(&s, 1)
			big_shl(&s, -e + 2)
			big_set_u64(&mp, 2)
			big_set_u64(&mm, 1)
		}
	}

	// Estimate k = ceil(log10 v) from the binary exponent, then fix exactly.
	k := ((e + 23) * 78913) >> 18 // floor((e + 23) * log10(2)) approx
	if k >= 0 {
		big_mul_pow10(&s, k)
	} else {
		big_mul_pow10(&r, -k)
		big_mul_pow10(&mp, -k)
		big_mul_pow10(&mm, -k)
	}
	// Loop A: raise k while the high end reaches the next power of ten.
	for {
		hsum := r
		big_add(&hsum, &mp)
		c := big_cmp(&hsum, &s)
		if (even && c >= 0) || (!even && c > 0) {
			big_mul_add(&s, 10, 0)
			k += 1
		} else {
			break
		}
	}
	// Loop B: lower k while the high end is below a tenth of the scale.
	for {
		hsum := r
		big_add(&hsum, &mp)
		big_mul_add(&hsum, 10, 0)
		c := big_cmp(&hsum, &s)
		if (even && c < 0) || (!even && c <= 0) {
			big_mul_add(&r, 10, 0)
			big_mul_add(&mp, 10, 0)
			big_mul_add(&mm, 10, 0)
			k -= 1
		} else {
			break
		}
	}

	digits: [16]u8
	nd := 0
	point := k
	for nd < 12 { // at most 9 digits are ever produced; the bound is a guard
		big_mul_add(&r, 10, 0)
		// digit = floor(r / s) in 0..9 by repeated subtraction
		d: u8 = 0
		for big_cmp(&r, &s) >= 0 {
			big_sub(&r, &s)
			d += 1
		}
		big_mul_add(&mp, 10, 0)
		big_mul_add(&mm, 10, 0)
		c1 := big_cmp(&r, &mm)
		tc1 := (even && c1 <= 0) || (!even && c1 < 0)
		hsum := r
		big_add(&hsum, &mp)
		c2 := big_cmp(&hsum, &s)
		tc2 := (even && c2 >= 0) || (!even && c2 > 0)
		if !tc1 && !tc2 {
			digits[nd] = d
			nd += 1
			continue
		}
		if tc1 && !tc2 {
			digits[nd] = d
		} else if !tc1 && tc2 {
			digits[nd] = d + 1
		} else {
			twice := r
			big_mul_add(&twice, 2, 0)
			if big_cmp(&twice, &s) < 0 {
				digits[nd] = d
			} else {
				digits[nd] = d + 1
			}
		}
		nd += 1
		break
	}
	// A carried digit of ten cannot occur by the algorithm's invariants.

	if point <= 0 {
		buf[n] = '0'
		buf[n + 1] = '.'
		n += 2
		for _ in 0 ..< -point {
			buf[n] = '0'
			n += 1
		}
		for i in 0 ..< nd {
			buf[n] = '0' + digits[i]
			n += 1
		}
	} else if point >= nd {
		for i in 0 ..< nd {
			buf[n] = '0' + digits[i]
			n += 1
		}
		for _ in 0 ..< point - nd {
			buf[n] = '0'
			n += 1
		}
	} else {
		for i in 0 ..< point {
			buf[n] = '0' + digits[i]
			n += 1
		}
		buf[n] = '.'
		n += 1
		for i in point ..< nd {
			buf[n] = '0' + digits[i]
			n += 1
		}
	}
	return n
}
