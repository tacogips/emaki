package rich_editor

// Pure offset arithmetic shared by the panel, the native text client and the tests. Nothing
// here allocates, touches AppKit or reads global state. The mathematical core (greatest
// scalar prefix at or below a clamped request, round trips, projection translation) is proved
// in proofs/Editor.lean for unbounded naturals; the checks below add the finite-width rules
// that proof does not cover: NSNotFound, wrapping sums and invalid native scalar cuts.

import "core:unicode/utf8"
import rc "../rich_commands"

// Foundation's NSNotFound is the signed maximum, not the unsigned maximum.
NOT_FOUND :: uint(max(i64))

// A projected single-line segment never exceeds this many bytes on each side of the head.
PROJECTION_WINDOW :: uint(1 << 16)

Range_Error :: enum u8 {
	None,
	Missing, // the NSNotFound tag where an explicit range is required
	Wrap, // location + length overflows
	Cut, // not on a scalar boundary of the text (native ranges only)
	Bounds, // beyond the end of the text
}

scalar_width16 :: proc "contextless" (r: rune) -> uint {
	return 2 if r >= 0x10000 else 1
}

utf16_length :: proc(text: string) -> uint {
	n: uint
	i := 0
	for i < len(text) {
		r, w := utf8.decode_rune_in_string(text[i:])
		n += scalar_width16(r)
		i += w
	}
	return n
}

// checked_native_range validates an explicit NSRange against `text`. A surrogate-pair
// interior or an out-of-bounds end is rejected (the document side floors instead).
checked_native_range :: proc(text: string, location, length: uint) -> (r: rc.UTF16_Range, err: Range_Error) {
	if location == NOT_FOUND {
		return {}, .Missing
	}
	if length > max(uint) - location {
		return {}, .Wrap
	}
	total := utf16_length(text)
	end := location + length
	if end > total {
		return {}, .Bounds
	}
	if rc.byte_to_utf16(text, rc.utf16_to_byte(text, location)) != location ||
	   rc.byte_to_utf16(text, rc.utf16_to_byte(text, end)) != end {
		return {}, .Cut
	}
	return rc.UTF16_Range{location, end}, .None
}

// Scalar prefix oracle used by tests: the UTF-8 byte offset of every scalar prefix.
scalar_prefix_bytes :: proc(text: string, allocator := context.temp_allocator) -> []uint {
	out := make([dynamic]uint, 0, len(text) + 1, allocator)
	append(&out, 0)
	i := 0
	for i < len(text) {
		_, w := utf8.decode_rune_in_string(text[i:])
		i += w
		append(&out, uint(i))
	}
	return out[:]
}

// Projection of one document line around a head offset, for the single-line native client.
Projection :: struct {
	base: uint, // document byte offset of the first projected byte
	from: uint, // projected document bytes [from, to)
	to:   uint,
}

// project chooses the line containing `head`, clamped to PROJECTION_WINDOW bytes on each side
// and to scalar boundaries. The segment never contains LF.
project :: proc(text: string, head: uint) -> Projection {
	h := min(head, uint(len(text)))
	for h > 0 && h < uint(len(text)) && (text[h] & 0xC0) == 0x80 {
		h -= 1
	}
	from := h
	for from > 0 && text[from - 1] != '\n' && h - from < PROJECTION_WINDOW {
		from -= 1
	}
	for from < h && (text[from] & 0xC0) == 0x80 {
		from += 1
	}
	to := h
	for to < uint(len(text)) && text[to] != '\n' && to - h < PROJECTION_WINDOW {
		to += 1
	}
	for to > h && to < uint(len(text)) && (text[to] & 0xC0) == 0x80 {
		to -= 1
	}
	return Projection{base = from, from = from, to = to}
}

projection_text :: proc(text: string, p: Projection) -> string {
	return text[p.from:p.to]
}

// Local byte offset inside the projection to a document byte offset (checked).
local_to_document :: proc(p: Projection, local: uint) -> (uint, bool) {
	if local > p.to - p.from || local > max(uint) - p.base {
		return 0, false
	}
	return p.base + local, true
}

// Document byte offset to the local offset, only when it lies inside the projection.
document_to_local :: proc(p: Projection, off: uint) -> (uint, bool) {
	if off < p.from || off > p.to {
		return 0, false
	}
	return off - p.base, true
}
