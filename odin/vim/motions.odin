package vim

// Word motions and scalar helpers (crates/emaki-core/src/vim/motions.rs at
// 6937479). All procedures work on a borrowed UTF-8 string and byte offsets; none
// allocates, and none builds an index of the text. The backward motion scans one
// scalar at a time from the position, so its cost is the distance travelled.
//
// Total extension of the Rust helpers: Rust slices `text[from..]` and panics if
// `from` is past EOF or inside a scalar. Here `from` is first clamped to the text
// length and floored to a scalar boundary, so the helpers accept every uint.

import "core:unicode/utf8"

@(private)
is_cont_byte :: proc(b: u8) -> bool {
	return (b & 0xC0) == 0x80
}

// floor_boundary clamps `pos` to [0, len(text)] and retreats over continuation bytes.
floor_boundary :: proc(text: string, pos: uint) -> uint {
	p := min(pos, uint(len(text)))
	for p > 0 && p < uint(len(text)) && is_cont_byte(text[int(p)]) {
		p -= 1
	}
	return p
}

// scalar_count counts Unicode scalars of valid UTF-8 (non-continuation bytes), the
// Rust `chars().count()` and the column unit of document_offset_to_line_col.
scalar_count :: proc(s: string) -> uint {
	n := uint(0)
	for i in 0 ..< len(s) {
		if !is_cont_byte(s[i]) {
			n += 1
		}
	}
	return n
}

// next_word_start: skip the run of the current class (when not whitespace), then
// whitespace. Returns len(text) when nothing follows.
next_word_start :: proc(text: string, from: uint) -> uint {
	n := len(text)
	pos := int(floor_boundary(text, from))
	if pos >= n {
		return uint(n)
	}
	first, _ := utf8.decode_rune_in_string(text[pos:])
	if !is_white_space(first) {
		word := is_word_char(first)
		for pos < n {
			ru, width := utf8.decode_rune_in_string(text[pos:])
			if !is_white_space(ru) && is_word_char(ru) == word {
				pos += width
			} else {
				break
			}
		}
	}
	for pos < n {
		ru, width := utf8.decode_rune_in_string(text[pos:])
		if is_white_space(ru) {
			pos += width
		} else {
			break
		}
	}
	return uint(pos)
}

// prev_word_start: drop trailing whitespace of the prefix, then the run of the
// last scalar's class. Returns the offset just after what remains (0 if none).
prev_word_start :: proc(text: string, from: uint) -> uint {
	pos := int(floor_boundary(text, from))
	for pos > 0 {
		ru, width := utf8.decode_last_rune_in_string(text[:pos])
		if is_white_space(ru) {
			pos -= width
		} else {
			break
		}
	}
	if pos == 0 {
		return 0
	}
	last, _ := utf8.decode_last_rune_in_string(text[:pos])
	word := is_word_char(last)
	for pos > 0 {
		ru, width := utf8.decode_last_rune_in_string(text[:pos])
		if !is_white_space(ru) && is_word_char(ru) == word {
			pos -= width
		} else {
			break
		}
	}
	return uint(pos)
}

// next_word_end: advance one scalar, skip whitespace, then return the offset of
// the last scalar of the next run; the original (floored) position if there is none.
next_word_end :: proc(text: string, from: uint) -> uint {
	n := len(text)
	start := int(floor_boundary(text, from))
	pos := start
	if pos >= n {
		return uint(start)
	}
	_, skip := utf8.decode_rune_in_string(text[pos:])
	pos += skip
	for pos < n {
		ru, width := utf8.decode_rune_in_string(text[pos:])
		if is_white_space(ru) {
			pos += width
		} else {
			break
		}
	}
	last := start
	if pos < n {
		first, first_width := utf8.decode_rune_in_string(text[pos:])
		word := is_word_char(first)
		last = pos
		pos += first_width
		for pos < n {
			ru, width := utf8.decode_rune_in_string(text[pos:])
			if !is_white_space(ru) && is_word_char(ru) == word {
				last = pos
				pos += width
			} else {
				break
			}
		}
	}
	return uint(last)
}

// trim_white_space is Rust `str::trim` (Unicode White_Space on both ends).
trim_white_space :: proc(s: string) -> string {
	lo := 0
	for lo < len(s) {
		ru, width := utf8.decode_rune_in_string(s[lo:])
		if is_white_space(ru) {
			lo += width
		} else {
			break
		}
	}
	hi := len(s)
	for hi > lo {
		ru, width := utf8.decode_last_rune_in_string(s[lo:hi])
		if is_white_space(ru) {
			hi -= width
		} else {
			break
		}
	}
	return s[lo:hi]
}

// parse_usize is Rust `usize::from_str` for a 64-bit target: an optional leading
// '+', then one or more ASCII digits, no overflow past max(uint). "", "+", "-0",
// spaces and non-ASCII digits are rejected.
parse_usize :: proc(s: string) -> (value: uint, ok: bool) {
	i := 0
	if len(s) > 0 && s[0] == '+' {
		i = 1
	}
	if i >= len(s) {
		return 0, false
	}
	for ; i < len(s); i += 1 {
		d := s[i]
		if d < '0' || d > '9' {
			return 0, false
		}
		digit := uint(d - '0')
		if value > (max(uint) - digit) / 10 {
			return 0, false
		}
		value = value * 10 + digit
	}
	return value, true
}

// split_ex_command is Rust `splitn(2, char::is_whitespace)` on an already trimmed
// string, with the argument remainder trimmed. `name` is empty only for "".
split_ex_command :: proc(trimmed: string) -> (name, args: string) {
	pos := 0
	for pos < len(trimmed) {
		ru, width := utf8.decode_rune_in_string(trimmed[pos:])
		if is_white_space(ru) {
			return trimmed[:pos], trim_white_space(trimmed[pos + width:])
		}
		pos += width
	}
	return trimmed, ""
}

// sat_add and sat_sub are Rust saturating_add / saturating_sub on usize.
sat_add :: proc(a, b: uint) -> uint {
	if b > max(uint) - a {
		return max(uint)
	}
	return a + b
}

sat_sub :: proc(a, b: uint) -> uint {
	if b > a {
		return 0
	}
	return a - b
}

// clamp_normal_col is Emaki.Vim.clampNormalCol: 0 for an empty line, otherwise
// min(col, line_char_len - 1).
clamp_normal_col :: proc(col, line_char_len: uint) -> uint {
	if line_char_len == 0 {
		return 0
	}
	return min(col, line_char_len - 1)
}

// growth_fits reports whether replacing [from, to) of a document of doc_len bytes
// by insert_len bytes stays within document.MAX_TEXT_LEN without arithmetic
// overflow. False for an unordered or out-of-range span.
growth_fits :: proc(doc_len, from, to, insert_len: uint, max_len: uint) -> bool {
	if from > to || to > doc_len || doc_len > max_len {
		return false
	}
	kept := doc_len - (to - from)
	return insert_len <= max_len - kept
}
