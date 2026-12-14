// Strict UTF-8 decoding and the Unicode properties used by package typography.
//
// Reviewed against Emaki 6937479572a8e8fa83aecd514469fa73a44d409d
// (crates/emaki-core/src/typography.rs). Adapted from Anomaly's Rune
// (https://github.com/anomalyco/rune, MIT, Copyright Anomaly), rune-text and
// rune-core::tok, via Emaki.
//
// Everything here is pure and private to the package. Every successful
// decode step consumes 1..4 bytes inside the remaining span, which is the
// progress argument proved in proofs/Typography.lean.
package typography

import "core:unicode/utf8"

// decode reads one strictly valid scalar at byte `i` (requires 0 <= i < len(s)).
// Width 0 means malformed (overlong, truncated, surrogate, stray continuation,
// above U+10FFFF); a literal U+FFFD decodes normally with width 3.
@(private = "package")
decode :: proc "contextless" (s: string, i: int) -> (r: rune, w: int) {
	n := len(s)
	b0 := s[i]
	if b0 < 0x80 {
		return rune(b0), 1
	}
	cont :: #force_inline proc "contextless" (b: u8, lo, hi: u8) -> bool {
		return b >= lo && b <= hi
	}
	switch {
	case b0 >= 0xC2 && b0 <= 0xDF:
		if i + 1 >= n || !cont(s[i + 1], 0x80, 0xBF) {
			return 0, 0
		}
		return rune(b0 & 0x1F) << 6 | rune(s[i + 1] & 0x3F), 2
	case b0 >= 0xE0 && b0 <= 0xEF:
		lo: u8 = 0x80
		hi: u8 = 0xBF
		if b0 == 0xE0 {
			lo = 0xA0
		} else if b0 == 0xED {
			hi = 0x9F
		}
		if i + 2 >= n || !cont(s[i + 1], lo, hi) || !cont(s[i + 2], 0x80, 0xBF) {
			return 0, 0
		}
		return rune(b0 & 0x0F) << 12 | rune(s[i + 1] & 0x3F) << 6 | rune(s[i + 2] & 0x3F), 3
	case b0 >= 0xF0 && b0 <= 0xF4:
		lo: u8 = 0x80
		hi: u8 = 0xBF
		if b0 == 0xF0 {
			lo = 0x90
		} else if b0 == 0xF4 {
			hi = 0x8F
		}
		if i + 3 >= n || !cont(s[i + 1], lo, hi) || !cont(s[i + 2], 0x80, 0xBF) || !cont(s[i + 3], 0x80, 0xBF) {
			return 0, 0
		}
		return rune(b0 & 0x07) << 18 | rune(s[i + 1] & 0x3F) << 12 | rune(s[i + 2] & 0x3F) << 6 | rune(s[i + 3] & 0x3F), 4
	}
	return 0, 0
}

// scan_utf8 validates the whole string; `ascii` is true when every byte < 0x80.
@(private = "package")
scan_utf8 :: proc "contextless" (s: string) -> (valid: bool, ascii: bool) {
	i := 0
	ascii = true
	for i < len(s) {
		if s[i] < 0x80 {
			i += 1
			continue
		}
		ascii = false
		_, w := decode(s, i)
		if w == 0 {
			return false, false
		}
		i += w
	}
	return true, ascii
}

valid_utf8 :: proc "contextless" (s: string) -> bool {
	valid, _ := scan_utf8(s)
	return valid
}

// rune_start finds the start of the scalar ending at byte `end` (0 < end <= len)
// in valid UTF-8.
@(private = "package")
rune_start :: proc "contextless" (s: string, end: int) -> int {
	j := end - 1
	for j > 0 && (s[j] & 0xC0) == 0x80 {
		j -= 1
	}
	return j
}

@(private = "package")
in_ranges :: proc "contextless" (table: []Rune_Range, value: rune) -> bool {
	lo := 0
	hi := len(table)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if value < table[mid][0] {
			hi = mid
		} else if value > table[mid][1] {
			lo = mid + 1
		} else {
			return true
		}
	}
	return false
}

// Rust char::is_whitespace (Unicode White_Space).
is_white_space :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 0x09 ..= 0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
		return true
	}
	return false
}

// Rust char::is_control (general category Cc).
@(private = "package")
is_control :: proc "contextless" (r: rune) -> bool {
	return r <= 0x1F || (r >= 0x7F && r <= 0x9F)
}

// Rust char::is_alphabetic (Unicode Alphabetic).
@(private = "package")
is_alphabetic :: proc "contextless" (r: rune) -> bool {
	if r < 0x80 {
		return (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z')
	}
	return in_ranges(alpha_table[:], r)
}

@(private = "package")
is_strong_rtl :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 0x0590 ..= 0x08FF, 0xFB1D ..= 0xFDFF, 0xFE70 ..= 0xFEFF, 0x10800 ..= 0x10FFF, 0x1E800 ..= 0x1EFFF:
		return true
	}
	return false
}

// Collapsible whitespace: White_Space minus NBSP, figure space and narrow NBSP.
@(private = "package")
is_collapsible :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 0x09 ..= 0x0D, 0x20, 0x85, 0x1680, 0x2000 ..= 0x2006, 0x2008 ..= 0x200A, 0x2028, 0x2029, 0x205F, 0x3000:
		return true
	}
	return false
}

@(private = "package")
is_space_base :: proc "contextless" (r: rune) -> bool {
	return !is_control(r) && r != 0x2028 && r != 0x2029
}

@(private = "package")
is_combining_mark :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 0x0300 ..= 0x036F, 0x1AB0 ..= 0x1AFF, 0x1DC0 ..= 0x1DFF, 0x20D0 ..= 0x20FF, 0xFE20 ..= 0xFE2F:
		return true
	}
	return false
}

@(private = "package")
is_cased :: proc(r: rune) -> bool {
	if r < 0x80 {
		return (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z')
	}
	return in_ranges(cased_table[:], r)
}

@(private = "package")
is_case_ignorable :: proc "contextless" (r: rune) -> bool {
	return in_ranges(case_ignorable_table[:], r)
}

// Single-scalar lowercase (U+0130 and final sigma are handled by the caller).
@(private = "package")
lower_rune :: proc(r: rune) -> rune {
	if r < 0x80 {
		if r >= 'A' && r <= 'Z' {
			return r + 32
		}
		return r
	}
	lo, hi := 0, len(lower_table)
	for lo < hi {
		mid := lo + (hi-lo)/2
		row := lower_table[mid]
		if r < row[0] {
			hi = mid
		} else if r > row[1] {
			lo = mid + 1
		} else {
			return r + row[2]
		}
	}
	return r
}

// preceded_cased: skipping Case_Ignorable scalars backwards from byte `i`,
// is the next scalar Cased? (Rust's word-final sigma left context.)
@(private = "package")
preceded_cased :: proc(s: string, i: int) -> bool {
	j := i
	for j > 0 {
		start := rune_start(s, j)
		r, _ := decode(s, start)
		if is_case_ignorable(r) {
			j = start
			continue
		}
		return is_cased(r)
	}
	return false
}

// followed_cased: skipping Case_Ignorable scalars forwards from byte `i`.
@(private = "package")
followed_cased :: proc(s: string, i: int) -> bool {
	j := i
	for j < len(s) {
		r, w := decode(s, j)
		if w == 0 {
			return false
		}
		if is_case_ignorable(r) {
			j += w
			continue
		}
		return is_cased(r)
	}
	return false
}

@(private = "package")
put_rune :: proc(dst: []u8, n: int, r: rune) -> int {
	buf, w := utf8.encode_rune(r)
	if dst != nil {
		copy(dst[n:n + w], buf[:w])
	}
	return n + w
}

// lower_emit writes Rust str::to_lowercase of valid UTF-8 `s` into `dst` and
// returns its byte length. A nil `dst` only counts. `dst` must be at least as
// long as the count when non-nil.
@(private = "package")
lower_emit :: proc(s: string, dst: []u8) -> int {
	out := 0
	i := 0
	for i < len(s) {
		r, w := decode(s, i)
		if w == 0 {
			return out
		}
		switch r {
		case 0x3A3:
			final := preceded_cased(s, i) && !followed_cased(s, i + w)
			out = put_rune(dst, out, 0x3C2 if final else 0x3C3)
		case 0x130:
			out = put_rune(dst, out, 'i')
			out = put_rune(dst, out, 0x307)
		case:
			out = put_rune(dst, out, lower_rune(r))
		}
		i += w
	}
	return out
}
