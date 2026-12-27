#+build darwin
package metalview

// Source-to-display mapping for one logical row (the Rust `ExpandedTabs`, extended).
//
// The shaper receives one single-line string. This map records ordered
// (source byte, display byte) pairs at every source scalar boundary, from (0,0)
// through both ends, so UTF-8 source offsets survive tab expansion and the view's
// hard-break policy:
//   * a tab appends 4 - column mod 4 spaces; every other scalar advances one column;
//   * the CR of a CRLF (the last scalar of a row that is followed by an LF) is a
//     zero-width omission;
//   * any other API hard break (isolated CR, LF, VT, FF, NEL, LS, PS) becomes one
//     visible U+FFFD, because the text API rejects hard breaks.
// Source offsets, engine ranges and document bytes are never rewritten.

import "base:runtime"
import "core:unicode/utf8"
import text "../../vendor/gekko/text"

TAB_WIDTH :: 4
REPLACEMENT_BYTES :: 3 // U+FFFD
// Bumped whenever the display policy changes; part of the shape key.
DISPLAY_POLICY :: u32(1)

Display_Error :: enum u8 {
	None,
	Invalid_UTF8,
	Too_Large,
	Allocation,
}

Display_Map :: struct {
	allocator: runtime.Allocator,
	display:   string, // owned display text ("" when empty)
	pairs:     [][2]int, // (source, display), non-decreasing in both, first (0,0)
	identity:  bool, // display bytes equal the source bytes exactly
}

// `source` is borrowed. `m` must be a zero record; on error it is left zero.
// `start_column` is the column of the first scalar, for a row that continues a line.
display_map_init :: proc(
	m: ^Display_Map,
	source: string,
	omit_trailing_cr: bool,
	allocator := context.allocator,
	start_column := 0,
) -> Display_Error {
	m^ = {}
	n_scalars := 0
	n_bytes := 0
	column := start_column
	{
		i := 0
		for i < len(source) {
			r, w := utf8.decode_rune_in_string(source[i:])
			if r == utf8.RUNE_ERROR && w <= 1 {
				return .Invalid_UTF8
			}
			add := 0
			switch {
			case r == '\t':
				add = TAB_WIDTH - column % TAB_WIDTH
				column += add
			case text.is_hard_break(r):
				if r == '\r' && omit_trailing_cr && i + w == len(source) {
					add = 0
				} else {
					add = REPLACEMENT_BYTES
					column += 1
				}
			case:
				add = w
				column += 1
			}
			n_bytes += add
			n_scalars += 1
			if n_bytes > text.MAX_TEXT_BYTES {
				return .Too_Large
			}
			i += w
		}
	}
	pairs, perr := make([][2]int, n_scalars + 1, allocator)
	if perr != nil {
		return .Allocation
	}
	buf: []byte
	if n_bytes > 0 {
		b, berr := make([]byte, n_bytes, allocator)
		if berr != nil {
			delete(pairs, allocator)
			return .Allocation
		}
		buf = b
	}
	di := 0
	k := 1
	column = start_column
	i := 0
	for i < len(source) {
		r, w := utf8.decode_rune_in_string(source[i:])
		switch {
		case r == '\t':
			count := TAB_WIDTH - column % TAB_WIDTH
			for _ in 0 ..< count {
				buf[di] = ' '
				di += 1
			}
			column += count
		case text.is_hard_break(r):
			if r == '\r' && omit_trailing_cr && i + w == len(source) {
				// zero width
			} else {
				enc, ew := utf8.encode_rune('�')
				copy(buf[di:di + ew], enc[:ew])
				di += ew
				column += 1
			}
		case:
			copy(buf[di:di + w], source[i:i + w])
			di += w
			column += 1
		}
		i += w
		pairs[k] = {i, di}
		k += 1
	}
	m.allocator = allocator
	m.pairs = pairs
	if n_bytes > 0 {
		m.display = string(buf)
	}
	m.identity = m.display == source
	return .None
}

display_map_destroy :: proc(m: ^Display_Map) {
	if m == nil {
		return
	}
	if len(m.display) > 0 {
		delete(m.display, m.allocator)
	}
	if m.pairs != nil {
		delete(m.pairs, m.allocator)
	}
	m^ = {}
}

// Display byte of a source offset: the last boundary at or before it
// (Rust `partition_point(|&(s, _)| s <= source) - 1`). Offsets past the end clamp.
display_of_source :: proc(m: ^Display_Map, src: int) -> int {
	if m == nil || len(m.pairs) == 0 {
		return 0
	}
	lo, hi := 0, len(m.pairs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if m.pairs[mid][0] <= src {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return m.pairs[max(lo - 1, 0)][1]
}

// Source offset of a display byte: floor to the last boundary whose display byte
// is <= `d`, then the EARLIEST source boundary sharing that display byte. This
// differs from the Rust search (which returns the last entry) only where a
// boundary is zero-width, i.e. the omitted CR of CRLF, so a click at the end of
// "ab" in "ab\r\n" lands before the CR.
source_of_display :: proc(m: ^Display_Map, d: int) -> int {
	if m == nil || len(m.pairs) == 0 {
		return 0
	}
	lo, hi := 0, len(m.pairs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if m.pairs[mid][1] <= d {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	floor := m.pairs[max(lo - 1, 0)][1]
	lo, hi = 0, len(m.pairs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if m.pairs[mid][1] < floor {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return m.pairs[lo][0]
}

// True when `off` is a scalar boundary of `s` (0 and len(s) included).
is_scalar_boundary :: proc(s: string, off: int) -> bool {
	if off < 0 || off > len(s) {
		return false
	}
	return off == len(s) || (s[off] & 0xC0) != 0x80
}
