package emaki_hop_session

import "core:unicode/utf8"

// The bytes of the leading run of equal scalars. Labels share these runs, so a frame needs
// few distinct sprites however many labels it shows.
label_run :: proc(label: string) -> int {
	if len(label) == 0 {return 0}
	first, width := utf8.decode_rune_in_string(label)
	n := width
	for n < len(label) {
		next, w := utf8.decode_rune_in_string(label[n:])
		if next != first || w != width {break}
		n += w
	}
	return n
}

LABEL_MORE :: "\u2026"

// Writes the suffix into buf. A suffix that does not fit keeps its first scalars, which are the
// next keys to press, and ends in LABEL_MORE. buf holds at least one scalar and LABEL_MORE.
label_write :: proc(buf: []u8, suffix: []rune) -> int {
	n, keep := 0, 0
	for scalar in suffix {
		bytes, w := utf8.encode_rune(scalar)
		if n + w > len(buf) {
			if len(buf) < len(LABEL_MORE) {return 0}
			return keep + copy(buf[keep:], LABEL_MORE)
		}
		copy(buf[n:], bytes[:w])
		n += w
		if n + len(LABEL_MORE) <= len(buf) {keep = n}
	}
	return n
}

// Copies the encoded label, preserving whole scalars before an ellipsis when cut.
label_copy :: proc(buf: []u8, label: string) -> int {
	if len(label) <= len(buf) {return copy(buf, label)}
	if len(buf) < len(LABEL_MORE) {return 0}
	n := 0
	for _, at in label {
		if at > len(buf) - len(LABEL_MORE) {break}
		n = at
	}
	return copy(buf, label[:n]) + copy(buf[n:], LABEL_MORE)
}
