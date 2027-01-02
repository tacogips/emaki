package typography

import "core:unicode"
import "core:unicode/utf8"

// Places where a line may surely start, for measuring the longest word of a table cell and for
// wrapping it. The rule is a subset of what Core Text does: an unknown pair of characters holds
// together, so a measured word is never narrower than a piece that Core Text keeps whole.
// `text` must be valid UTF-8 and `at` a scalar boundary. Measuring a break place reads at most three scalars.

// True if a line may start at byte `at`: after a breaking space, after a hyphen or slash inside a
// word, and between Japanese or Chinese characters except where 、。」 would start or 「 would end a line.
line_may_start :: proc(text: string, at: uint) -> bool {
	if at == 0 || at >= uint(len(text)) {return false}
	before, size := utf8.decode_last_rune_in_string(text[:at])
	after, _ := utf8.decode_rune_in_string(text[at:])
	if breaking_space(after) {return false}
	if breaking_space(before) {return true}
	switch before {
	case '-', '/', 0x2010, 0x2013:
		if at <= uint(size) {return false}
		first, _ := utf8.decode_last_rune_in_string(text[:at - uint(size)])
		return word_rune(first) && !digit(after) && word_rune(after)
	}
	left := ideographic(before) || cjk_closer(before) || cjk_middle(before)
	right := ideographic(after) && !cjk_small(after)
	right ||= cjk_opener(after)
	return left && (right || word_rune(after)) || right && word_rune(before)
}

// True if `at` lies between two letters or digits that no rule separates. A line that starts here
// breaks a word. Scripts that are broken without spaces are left out.
inside_word :: proc(text: string, at: uint) -> bool {
	if at == 0 || at >= uint(len(text)) {return false}
	after, _ := utf8.decode_rune_in_string(text[at:])
	if !word_rune(after) {return false}
	left := at
	for left > 0 {
		before, size := utf8.decode_last_rune_in_string(text[:left])
		if !is_combining_mark(before) {return word_rune(before)}
		left -= uint(size)
	}
	return false
}

breaking_space :: proc(r: rune) -> bool {
	return is_white_space(r) && r != 0xA0 && r != 0x2007 && r != 0x202F
}

@(private = "file")
digit :: proc(r: rune) -> bool {return r >= '0' && r <= '9'}

// Letters of alphabets written with spaces, and ASCII digits.
@(private = "file")
word_rune :: proc(r: rune) -> bool {
	if digit(r) {return true}
	// Thai, Lao, Myanmar and Khmer have no spaces between words.
	if r >= 0x2000 || r >= 0x0E00 && r <= 0x0EFF || r >= 0x1000 && r <= 0x109F || r >= 0x1780 && r <= 0x17FF {return false}
	return unicode.is_letter(r)
}

@(private = "file")
ideographic :: proc(r: rune) -> bool {
	switch r {
	case 0x3041 ..= 0x3096, 0x30A1 ..= 0x30FA, 0x3400 ..= 0x4DBF, 0x4E00 ..= 0x9FFF, 0xF900 ..= 0xFAFF, 0x20000 ..= 0x3FFFD:
		return true
	}
	return false
}

@(private = "file")
cjk_small :: proc(r: rune) -> bool {
	switch r {
	case 'ぁ', 'ぃ', 'ぅ', 'ぇ', 'ぉ', 'っ', 'ゃ', 'ゅ', 'ょ', 'ゎ', 'ゕ', 'ゖ',
	     'ァ', 'ィ', 'ゥ', 'ェ', 'ォ', 'ッ', 'ャ', 'ュ', 'ョ', 'ヮ', 'ヵ', 'ヶ':
		return true
	}
	return false
}

@(private = "file")
cjk_closer :: proc(r: rune) -> bool {
	switch r {
	case '、', '。', '，', '．', '」', '』', '）', '】', '〉', '》', '〕', '！', '？':
		return true
	}
	return false
}

@(private = "file")
cjk_opener :: proc(r: rune) -> bool {
	switch r {
	case '「', '『', '（', '【', '〈', '《', '〔':
		return true
	}
	return false
}

// May end a line but not start one.
@(private = "file")
cjk_middle :: proc(r: rune) -> bool {return r == '・' || r == 'ー' || r == '々'}
