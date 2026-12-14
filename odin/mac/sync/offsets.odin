package emaki_sync

// Pure offset arithmetic between the single-line text-client projection and the
// document. Nothing here allocates or touches AppKit.
//
// The mathematical content (UTF-16 units of the projected line to document UTF-8
// bytes) is proved in ../proofs/Offsets.lean for unbounded naturals. The procedures
// below add the finite-width checks that proof does not cover: nonnegative and
// representable endpoints, base and segment bounds, and the native MISSING tag.

import "core:unicode/utf8"
import ime "../../../vendor/gekko/ime"
import text "../../../vendor/gekko/text"

// A projected segment never exceeds half of the text package capacity, so one
// replacement still fits after it grows.
MAX_PROJECTION :: text.MAX_TEXT_BYTES / 2
WINDOW :: MAX_PROJECTION / 2 // bytes scanned on each side of the head

Range_Error :: enum u8 {
	None,
	Missing, // MISSING tag where an explicit range is required
	Native, // out of bounds, wrapping, or not on a scalar boundary of the session text
	Geometry, // base or segment outside the document, or endpoints not ordered
	Narrow, // an endpoint is not representable
}

// UTF-8 width of a scalar.
utf8_width :: proc "contextless" (r: rune) -> int {
	switch {
	case r < 0x80:
		return 1
	case r < 0x800:
		return 2
	case r < 0x10000:
		return 3
	}
	return 4
}

// UTF-16 width of a scalar.
utf16_width :: proc "contextless" (r: rune) -> int {
	return 2 if r >= 0x10000 else 1
}

// Independent scalar scan (the Lean `tr`): bytes consumed by exactly `units` UTF-16
// units of `line`. Overshoot into a supplementary pair, running out of input with units
// left, a negative request and malformed bytes fail. This is the test oracle and the
// fallback decoder; production lookups go through the session's index table.
byte_of_unit :: proc(line: string, units: int) -> (bytes: int, ok: bool) {
	if units < 0 {
		return 0, false
	}
	left := units
	i := 0
	for left > 0 {
		if i >= len(line) {
			return 0, false
		}
		r, w := utf8.decode_rune_in_string(line[i:])
		if r == utf8.RUNE_ERROR && w <= 1 {
			return 0, false
		}
		u := utf16_width(r)
		if u > left {
			return 0, false
		}
		left -= u
		i += w
	}
	return i, true
}

// Inverse (the Lean `un`): UTF-16 units before the scalar boundary `bytes`.
unit_of_byte :: proc(line: string, bytes: int) -> (units: int, ok: bool) {
	if bytes < 0 || bytes > len(line) {
		return 0, false
	}
	i := 0
	for i < bytes {
		r, w := utf8.decode_rune_in_string(line[i:])
		if r == utf8.RUNE_ERROR && w <= 1 {
			return 0, false
		}
		if i + w > bytes {
			return 0, false
		}
		units += utf16_width(r)
		i += w
	}
	return units, true
}

// Checks the geometry of a projection against its document.
geometry_ok :: proc(base, seg_len, doc_len: int) -> bool {
	return base >= 0 && seg_len >= 0 && doc_len >= 0 && base <= doc_len && seg_len <= doc_len - base
}

// A resolved local byte interval of the projected text, translated to document bytes by
// checked addition of the base. Local endpoints are exact, ordered and within the
// segment.
local_to_doc :: proc(lo, hi, base, seg_len, doc_len: int) -> (from, to: uint, err: Range_Error) {
	if !geometry_ok(base, seg_len, doc_len) {
		return 0, 0, .Geometry
	}
	if lo < 0 || hi < lo || hi > seg_len {
		return 0, 0, .Geometry
	}
	if base > max(int) - hi {
		return 0, 0, .Narrow
	}
	return uint(base + lo), uint(base + hi), .None
}

// Native range -> document byte range through the session's index table. MISSING is
// refused here (callers resolve the implicit target first), and the arithmetic of
// `ime.resolve_range` is preceded by the bounds the session text promises.
doc_range_of_native :: proc(
	t: ^text.Index_Table,
	r: ime.Range,
	base, seg_len, doc_len: int,
) -> (
	from, to: uint,
	err: Range_Error,
) {
	if ime.is_missing(r) {
		return 0, 0, .Missing
	}
	lo, hi, ok := ime.resolve_range(t, r)
	if !ok {
		return 0, 0, .Native
	}
	return local_to_doc(lo, hi, base, seg_len, doc_len)
}

// ---------------------------------------------------------------------------
// Admissible segments

is_continuation :: proc "contextless" (b: u8) -> bool {
	return b & 0xC0 == 0x80
}

// Largest scalar start <= i (and >= lo) of valid UTF-8 `s`.
align_down :: proc(s: string, i, lo: int) -> int {
	j := min(max(i, lo), len(s))
	for j > lo && j < len(s) && is_continuation(s[j]) {
		j -= 1
	}
	return j
}

// Smallest scalar start >= i (and <= hi).
align_up :: proc(s: string, i, hi: int) -> int {
	j := max(min(i, hi), 0)
	for j < hi && j < len(s) && is_continuation(s[j]) {
		j += 1
	}
	return j
}

// The maximal admissible segment [sb, se) inside the row [row_from, row_to) that contains
// byte offset `h`. A hard break is any scalar rejected by the text package (CR, VT, FF,
// NEL, LS, PS). The segment stops before a break that starts at `h` and starts after a
// break that ends at `h`. It is bounded to a scalar-aligned window around `h`.
segment_around :: proc(doc: string, h, row_from, row_to: int) -> (sb, se: int) {
	hh := min(max(h, row_from), row_to)
	lo_limit := align_up(doc, max(row_from, hh - WINDOW), hh)
	hi_limit := align_down(doc, min(row_to, hh + WINDOW), hh)
	sb = lo_limit
	i := lo_limit
	for i < hh {
		r, w := utf8.decode_rune_in_string(doc[i:])
		if text.is_hard_break(r) {
			sb = i + w
		}
		i += w
	}
	se = hi_limit
	j := hh
	for j < hi_limit {
		r, w := utf8.decode_rune_in_string(doc[j:])
		if text.is_hard_break(r) {
			se = j
			break
		}
		j += w
	}
	return sb, se
}
