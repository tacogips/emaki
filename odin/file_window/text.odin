package file_window

// Conversions between the control's UTF-16 positions and the engine's UTF-8 bytes.

import "core:unicode/utf8"

// utf16_to_byte refuses a position inside a surrogate pair or past the end.
utf16_to_byte :: proc(text: string, units: uint) -> (offset: uint, ok: bool) {
	seen: uint
	for r, i in text {
		if seen == units {
			return uint(i), true
		}
		seen += 2 if r >= 0x10000 else 1
		if seen > units {
			return 0, false
		}
	}
	if seen == units {
		return uint(len(text)), true
	}
	return 0, false
}

// change_between returns one replacement, on scalar boundaries, that turns old into new.
change_between :: proc(old, new: string) -> (from, to: uint, insert: string, changed: bool) {
	if old == new {
		return
	}
	limit := min(len(old), len(new))
	head := 0
	for head < limit && old[head] == new[head] {
		head += 1
	}
	for head > 0 &&
	    ((head < len(old) && !utf8.rune_start(old[head])) || (head < len(new) && !utf8.rune_start(new[head]))) {
		head -= 1
	}
	tail := 0
	for tail < limit - head && old[len(old) - 1 - tail] == new[len(new) - 1 - tail] {
		tail += 1
	}
	for tail > 0 && (!utf8.rune_start(old[len(old) - tail]) || !utf8.rune_start(new[len(new) - tail])) {
		tail -= 1
	}
	// Offsets stay int until the end. A uint conversion around len would retype len alone.
	old_end := len(old) - tail
	new_end := len(new) - tail
	return uint(head), uint(old_end), new[head:new_end], true
}
