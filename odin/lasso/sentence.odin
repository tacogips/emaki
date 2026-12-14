package lasso

import "core:unicode/utf8"

@(private)
is_terminator :: proc "contextless" (r: rune) -> bool {
	switch r {
	case '.', '!', '?', '。', '！', '？', '\n':
		return true
	}
	return false
}

// Greatest scalar boundary at or below p (p above len clamps to len). Text
// is valid UTF-8, so a continuation byte is never a boundary.
@(private)
floor_boundary :: proc "contextless" (text: string, p: uint) -> uint {
	n := uint(len(text))
	q := min(p, n)
	for q > 0 && q < n && (text[q] & 0xC0) == 0x80 {
		q -= 1
	}
	return q
}

// expand_valid requires valid UTF-8. O(len(text)) time, O(1) scratch.
@(private)
expand_valid :: proc(text: string, from, to: uint) -> (lo, hi: uint) {
	n := uint(len(text))
	f := floor_boundary(text, from)
	t := max(f, floor_boundary(text, to)) // a reversed span collapses at f
	lo = f
	for lo > 0 {
		r, w := utf8.decode_last_rune_in_string(text[:lo])
		if is_terminator(r) {
			break
		}
		lo -= uint(w)
	}
	pos := t
	if f < t {
		_, w := utf8.decode_last_rune_in_string(text[:t])
		pos = t - uint(w)
	}
	for pos < n {
		r, w := utf8.decode_rune_in_string(text[pos:])
		pos += uint(w)
		if is_terminator(r) {
			break
		}
	}
	return lo, max(pos, t)
}

// expand_sentence widens the half-open byte span [from, to) to whole
// sentences. Terminators are . ! ? 。 ！ ？ and LF. Offsets floor to scalar
// boundaries (values above len clamp), a reversed span collapses at from, no
// whitespace is trimmed or normalized and the result satisfies
// 0 <= lo <= floor(from) <= hi <= len. Malformed UTF-8 yields (0, 0).
expand_sentence :: proc(text: string, from, to: uint) -> (lo, hi: uint) {
	if !utf8.valid_string(text) {
		return 0, 0
	}
	return expand_valid(text, from, to)
}
