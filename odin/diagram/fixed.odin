// Package diagram: diagram geometry for Bukko (camera, spatial index, ports,
// connector routing, hit testing). Ported from emaki-diagram-core
// {camera,spatial,port,routing,hit_test}.rs plus the model/shape/eval/formula
// geometry they need. No renderer, window, parser, reducer or SVG.
//
// fixed.odin: shared status codes, Rust-compatible numeric helpers, the sine and
// arctangent tables and the 17 typed guide operations.
//
// Numeric conventions (see design.md):
//   * i64 hundredths for fixed points, 60_000 angle units per degree, u32 scales of 10_000.
//   * Arithmetic widens to i128; `/` truncates toward zero like Rust; narrowing keeps the low
//     64 bits like a Rust `as i64`.
//   * Float to integer casts saturate and map NaN to zero like Rust `as`.
package diagram

import "core:math"

ZOOM_SCALE :: 10_000
MIN_ZOOM :: 500
MAX_ZOOM :: 160_000
POS_SCALE :: 10_000
ANGLE_UNIT :: 60_000
FULL_CIRCLE :: 21_600_000
TRIG_SCALE :: 1_000_000
COORD_SCALE :: 100

// Status separates resource failure from missing geometry or "no match".
Status :: enum u8 {
	Ok,
	Out_Of_Memory,
	// A caller-provided output buffer is too small; the returned count is the required size.
	Insufficient_Space,
	// Query scratch was not sized for the index (see scratch_ensure).
	Scratch_Too_Small,
	Overflow,
}

// ---------------------------------------------------------------------------------------
// Rust-compatible scalar helpers.
// ---------------------------------------------------------------------------------------

is_finite :: #force_inline proc "contextless" (x: f64) -> bool {
	// inf - inf and nan - nan are NaN; only finite values give exactly 0.
	return x - x == 0
}

// f64::min / f64::max: a NaN operand yields the other operand.
rmin :: #force_inline proc "contextless" (a, b: f64) -> f64 {
	if a != a {return b}
	if b != b {return a}
	if b < a {return b}
	return a
}

rmax :: #force_inline proc "contextless" (a, b: f64) -> f64 {
	if a != a {return b}
	if b != b {return a}
	if b > a {return b}
	return a
}

// f64::clamp for lo <= hi. NaN passes through.
rclamp :: #force_inline proc "contextless" (x, lo, hi: f64) -> f64 {
	r := x
	if r < lo {r = lo}
	if r > hi {r = hi}
	return r
}

// `x as i64`: saturating, NaN to zero.
sat_i64 :: proc "contextless" (x: f64) -> i64 {
	if x != x {return 0}
	if x >= 9223372036854775808.0 {return max(i64)}
	if x <= -9223372036854775808.0 {return min(i64)}
	return i64(x)
}

// `x as u32`: saturating, NaN to zero.
sat_u32 :: proc "contextless" (x: f64) -> u32 {
	if x != x {return 0}
	if x <= 0 {return 0}
	if x >= 4294967295.0 {return max(u32)}
	return u32(x)
}

// `x as usize` used for loop counts, saturating at max(i64) (never negative).
sat_count :: proc "contextless" (x: f64) -> i64 {
	if x != x || x <= 0 {return 0}
	return sat_i64(x)
}

// Rust f64::round: nearest integer, ties away from zero (core:math round has this rule).
round_half_away :: #force_inline proc "contextless" (x: f64) -> f64 {
	return math.round(x)
}

// (x * 100.0).round() as i64
fp100 :: #force_inline proc "contextless" (x: f64) -> i64 {
	return sat_i64(round_half_away(x * 100.0))
}

// Euclidean remainder of an i64 by a positive modulus.
rem_euclid :: #force_inline proc "contextless" (a: i128, m: i128) -> i128 {
	r := a % m
	if r < 0 {r += m}
	return r
}

// f64::rem_euclid for a positive finite modulus (fmod then fold to non-negative).
rem_euclid_f64 :: proc "contextless" (x, m: f64) -> f64 {
	r := x - m * math.trunc(x / m)
	if r < 0 {return r + m}
	return r
}

abs_u64 :: #force_inline proc "contextless" (x: i64) -> u64 {
	if x < 0 {return u64(-(x + 1)) + 1}
	return u64(x)
}

to_radians :: #force_inline proc "contextless" (deg: f64) -> f64 {
	return deg * (math.PI / 180.0)
}

to_degrees :: #force_inline proc "contextless" (rad: f64) -> f64 {
	return rad * (180.0 / math.PI)
}

// Euclidean length. Plain sqrt of the sum of squares unless that would over or underflow, in
// which case it is scaled. Rust uses libm hypot; results can differ by one ulp.
hypot :: proc "contextless" (x, y: f64) -> f64 {
	ax := abs(x)
	ay := abs(y)
	if ax != ax || ay != ay {
		if math.is_inf(ax) || math.is_inf(ay) {return math.INF_F64}
		return ax + ay
	}
	if math.is_inf(ax) || math.is_inf(ay) {return math.INF_F64}
	big := rmax(ax, ay)
	if big > 1e150 || (big < 1e-150 && big > 0) {
		s := big
		rx := ax / s
		ry := ay / s
		return s * math.sqrt(rx * rx + ry * ry)
	}
	return math.sqrt(ax * ax + ay * ay)
}

// ---------------------------------------------------------------------------------------
// Integer square root and trigonometry tables.
// ---------------------------------------------------------------------------------------

isqrt_u128 :: proc "contextless" (n: u128) -> u128 {
	if n < 2 {return n}
	x := n
	res: u128 = 0
	bit: u128 = 1 << 126
	for bit > x {
		bit >>= 2
	}
	for bit != 0 {
		if x >= res + bit {
			x -= res + bit
			res = (res >> 1) + bit
		} else {
			res >>= 1
		}
		bit >>= 2
	}
	return res
}

SIN_QUARTER := [91]i64 {
	0, 17452, 34899, 52336, 69756, 87156, 104528, 121869, 139173, 156434, 173648, 190809, 207912,
	224951, 241922, 258819, 275637, 292372, 309017, 325568, 342020, 358368, 374607, 390731, 406737,
	422618, 438371, 453990, 469472, 484810, 500000, 515038, 529919, 544639, 559193, 573576, 587785,
	601815, 615661, 629320, 642788, 656059, 669131, 681998, 694658, 707107, 719340, 731354, 743145,
	754710, 766044, 777146, 788011, 798636, 809017, 819152, 829038, 838671, 848048, 857167, 866025,
	874620, 882948, 891007, 898794, 906308, 913545, 920505, 927184, 933580, 939693, 945519, 951057,
	956305, 961262, 965926, 970296, 974370, 978148, 981627, 984808, 987688, 990268, 992546, 994522,
	996195, 997564, 998630, 999391, 999848, 1000000,
}

ATAN_TABLE := [65]i64 {
	0, 53710, 107395, 161027, 214580, 268030, 321350, 374515, 427501, 480284, 532840, 585145,
	637179, 688919, 740345, 791437, 842175, 892541, 942518, 992090, 1041241, 1089957, 1138224,
	1186030, 1233363, 1280212, 1326567, 1372420, 1417763, 1462588, 1506890, 1550663, 1593903,
	1636606, 1678768, 1720389, 1761465, 1801997, 1841983, 1881425, 1920323, 1958678, 1996493,
	2033770, 2070511, 2106721, 2142401, 2177558, 2212194, 2246314, 2279924, 2313028, 2345632,
	2377740, 2409360, 2440496, 2471156, 2501344, 2531067, 2560331, 2589143, 2617510, 2645437,
	2672932, 2700000,
}

// Quarter-wave sine by linear interpolation, angle in [0, 5_400_000].
sin_quarter :: proc "contextless" (angle: i64) -> i64 {
	degree := angle / ANGLE_UNIT
	remainder := angle % ANGLE_UNIT
	a: i64 = TRIG_SCALE
	b: i64 = TRIG_SCALE
	if degree >= 0 && degree < 91 {a = SIN_QUARTER[degree]}
	if degree + 1 >= 0 && degree + 1 < 91 {b = SIN_QUARTER[degree + 1]}
	return (a * (ANGLE_UNIT - remainder) + b * remainder) / ANGLE_UNIT
}

sin_fixed :: proc "contextless" (angle60k: i64) -> i64 {
	phase := i64(rem_euclid(i128(angle60k), FULL_CIRCLE))
	switch {
	case phase <= 5_400_000:
		return sin_quarter(phase)
	case phase <= 10_800_000:
		return sin_quarter(10_800_000 - phase)
	case phase <= 16_200_000:
		return -sin_quarter(phase - 10_800_000)
	case:
		return -sin_quarter(FULL_CIRCLE - phase)
	}
}

cos_fixed :: proc "contextless" (angle60k: i64) -> i64 {
	return sin_fixed(i64(rem_euclid(i128(angle60k) + 5_400_000, FULL_CIRCLE)))
}

atan_octant :: proc "contextless" (small, large: u128) -> i64 {
	if large == 0 {return 0}
	scaled := small * 64
	k := scaled / large
	rem := scaled % large
	a := u128(2_700_000)
	b := u128(2_700_000)
	if k < 65 {a = u128(ATAN_TABLE[k])}
	if k + 1 < 65 {b = u128(ATAN_TABLE[k + 1])}
	return i64((a * (large - rem) + b * rem) / large)
}

atan2_fixed :: proc "contextless" (x, y: i64) -> i64 {
	ax := u128(abs_u64(x))
	ay := u128(abs_u64(y))
	base: i64
	if ax >= ay {
		base = atan_octant(ay, ax)
	} else {
		base = 5_400_000 - atan_octant(ax, ay)
	}
	if x >= 0 {
		if y >= 0 {return base}
		return -base
	}
	if y >= 0 {return 10_800_000 - base}
	return base - 10_800_000
}

// ---------------------------------------------------------------------------------------
// Typed guide operations (formula.rs::eval_op).
// ---------------------------------------------------------------------------------------

Guide_Op :: enum u8 {
	Mul_Div, // "*/"
	Add_Sub, // "+-"
	Add_Div, // "+/"
	If_Else, // "?:"
	Abs,
	At2,
	Cat2,
	Cos,
	Max,
	Min,
	Mod,
	Pin,
	Sat2,
	Sin,
	Sqrt,
	Tan,
	Val,
}

div_i128 :: #force_inline proc "contextless" (n, d: i128) -> i128 {
	if d == 0 {return 0}
	return n / d
}

square_u128 :: #force_inline proc "contextless" (v: i64) -> u128 {
	u := u128(abs_u64(v))
	return u * u
}

eval_op :: proc "contextless" (op: Guide_Op, x, y, z: i64) -> i64 {
	a := i128(x)
	b := i128(y)
	c := i128(z)
	switch op {
	case .Mul_Div:
		return i64(div_i128(a * b, c))
	case .Add_Sub:
		return i64(a + b - c)
	case .Add_Div:
		return i64(div_i128(a + b, c))
	case .If_Else:
		if x > 0 {return y}
		return z
	case .Abs:
		if a < 0 {return i64(-a)}
		return i64(a)
	case .At2:
		return atan2_fixed(x, y)
	case .Cat2:
		r := i128(isqrt_u128(square_u128(y) + square_u128(z)))
		if r == 0 {return x}
		return i64(div_i128(a * b, r))
	case .Sat2:
		r := i128(isqrt_u128(square_u128(y) + square_u128(z)))
		if r == 0 {return 0}
		return i64(div_i128(a * c, r))
	case .Cos:
		return i64(div_i128(a * i128(cos_fixed(y)), TRIG_SCALE))
	case .Sin:
		return i64(div_i128(a * i128(sin_fixed(y)), TRIG_SCALE))
	case .Tan:
		return i64(div_i128(a * i128(sin_fixed(y)), i128(cos_fixed(y))))
	case .Max:
		return max(x, y)
	case .Min:
		return min(x, y)
	case .Mod:
		return i64(isqrt_u128(square_u128(x) + square_u128(y) + square_u128(z)))
	case .Pin:
		if y < x {return x}
		if y > z {return z}
		return y
	case .Sqrt:
		if x <= 0 {return 0}
		return i64(isqrt_u128(u128(x)))
	case .Val:
		return x
	}
	return 0
}

// ---------------------------------------------------------------------------------------
// Built-in guide variables (formula.rs::BUILTINS).
// ---------------------------------------------------------------------------------------

BUILTIN_NAMES := [41]string {
	"l", "t", "r", "b", "w", "h", "hc", "vc", "ss", "ls", "ssd2", "ssd4", "ssd6", "ssd8", "ssd16",
	"ssd32", "wd2", "wd3", "wd4", "wd5", "wd6", "wd8", "wd10", "wd12", "wd32", "hd2", "hd3", "hd4",
	"hd5", "hd6", "hd8", "hd10", "hd12", "hd32", "cd2", "cd4", "cd8", "3cd4", "3cd8", "5cd8",
	"7cd8",
}

BUILTIN_SS_DIV := [6]i64{2, 4, 6, 8, 16, 32}
BUILTIN_DIM_DIV := [9]i64{2, 3, 4, 5, 6, 8, 10, 12, 32}
BUILTIN_ANGLES := [7]i64{10_800_000, 5_400_000, 2_700_000, 16_200_000, 8_100_000, 13_500_000, 18_900_000}

builtin_var_by_id :: proc "contextless" (id: int, w, h: i64) -> (i64, bool) {
	ss := min(w, h)
	ls := max(w, h)
	switch {
	case id == 0 || id == 1:
		return 0, true
	case id == 2 || id == 4:
		return w, true
	case id == 3 || id == 5:
		return h, true
	case id == 6:
		return w / 2, true
	case id == 7:
		return h / 2, true
	case id == 8:
		return ss, true
	case id == 9:
		return ls, true
	case id >= 10 && id <= 15:
		return ss / BUILTIN_SS_DIV[id - 10], true
	case id >= 16 && id <= 24:
		return w / BUILTIN_DIM_DIV[id - 16], true
	case id >= 25 && id <= 33:
		return h / BUILTIN_DIM_DIV[id - 25], true
	case id >= 34 && id <= 40:
		return BUILTIN_ANGLES[id - 34], true
	}
	return 0, false
}

builtin_var :: proc "contextless" (name: string, w, h: i64) -> (i64, bool) {
	for n, i in BUILTIN_NAMES {
		if n == name {return builtin_var_by_id(i, w, h)}
	}
	return 0, false
}
