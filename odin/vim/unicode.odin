package vim

// The committed static ranges come from the original Rust classifier.
// No parser or startup initialization is needed. mise run parity:vim-unicode compares the table and
// the class of every scalar with the stored answers.
@(private)
Rune_Range :: [2]rune

ALPHA_RANGE_COUNT :: len(alpha_table)
NUMBER_RANGE_COUNT :: len(number_table)

unicode_table_counts :: proc() -> (alphabetic, numeric: int) {
	return ALPHA_RANGE_COUNT, NUMBER_RANGE_COUNT
}

@(private)
in_ranges :: proc(table: []Rune_Range, value: rune) -> bool {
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

// is_white_space is Rust `char::is_whitespace` (Unicode White_Space).
is_white_space :: proc(value: rune) -> bool {
	switch value {
	case 0x09 ..= 0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
		return true
	}
	return false
}

// is_alphanumeric is Rust `char::is_alphanumeric`.
is_alphanumeric :: proc(value: rune) -> bool {
	if value < 0x80 {
		return (value >= 'a' && value <= 'z') || (value >= 'A' && value <= 'Z') || (value >= '0' && value <= '9')
	}
	return in_ranges(alpha_table[:], value) || in_ranges(number_table[:], value)
}

// is_word_char is the motions.rs word class: alphanumeric or underscore.
is_word_char :: proc(value: rune) -> bool {
	return value == '_' || is_alphanumeric(value)
}
