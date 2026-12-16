package terminal_view

import "base:runtime"
import "core:unicode/utf8"

// Row_Layout turns one source row (borrowed document bytes without the LF) into the
// display string handed to the shaper, plus the paired boundary table that every
// consumer shares: pointer hits, IME bounds, caret, selection including LF, Hop
// clipping and style projection.
//
// Display rules: tabs expand to spaces up to the next TAB_STOP cell; scalars that a
// single-line shaper rejects (CR, VT, FF, NEL, LS, PS) and other controls show as
// U+FFFD; an optional preedit string is inserted at a source boundary. The pairs are
// strictly increasing in both coordinates and cover every source scalar boundary,
// including the end.

Layout_Pair :: struct {
	src:  int, // byte offset in the source row
	disp: int, // byte offset in the display string
}

Row_Layout :: struct {
	allocator:  runtime.Allocator,
	disp:       [dynamic]u8,
	pairs:      [dynamic]Layout_Pair,
	pre_from:   int, // display range of the preedit, [0,0) when none
	pre_to:     int,
	cells:      int, // display cells in the row
}

REPLACEMENT :: "\xEF\xBF\xBD"

layout_destroy :: proc(l: ^Row_Layout) {
	delete(l.disp)
	delete(l.pairs)
	l^ = {}
}

// East Asian wide scalars take two cells, combining marks none.
cell_width :: proc(r: rune) -> int {
	switch {
	case r >= 0x300 && r <= 0x36F, r >= 0x200B && r <= 0x200F, r >= 0xFE00 && r <= 0xFE0F, r == 0x200D:
		return 0
	case r >= 0x1100 && r <= 0x115F,
	     r >= 0x2E80 && r <= 0xA4CF,
	     r >= 0xAC00 && r <= 0xD7A3,
	     r >= 0xF900 && r <= 0xFAFF,
	     r >= 0xFE30 && r <= 0xFE6F,
	     r >= 0xFF00 && r <= 0xFF60,
	     r >= 0xFFE0 && r <= 0xFFE6,
	     r >= 0x1F300 && r <= 0x1F64F,
	     r >= 0x1F900 && r <= 0x1F9FF,
	     r >= 0x20000 && r <= 0x3FFFD:
		return 2
	}
	return 1
}

@(private)
needs_replacement :: proc(r: rune) -> bool {
	switch r {
	case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029:
		return true
	}
	return (r < 0x20 && r != '\t') || r == 0x7F || (r >= 0x80 && r < 0xA0)
}

@(private)
push_display :: proc(l: ^Row_Layout, r: rune, col: ^int) -> bool {
	if r == '\t' {
		n := TAB_STOP - col^ % TAB_STOP
		for _ in 0 ..< n {
			if _, err := append(&l.disp, ' '); err != nil {
				return false
			}
		}
		col^ += n
		return true
	}
	if needs_replacement(r) {
		if _, err := append(&l.disp, ..transmute([]u8)string(REPLACEMENT)); err != nil {
			return false
		}
		col^ += 1
		return true
	}
	bytes, w := utf8.encode_rune(r)
	if _, err := append(&l.disp, ..bytes[:w]); err != nil {
		return false
	}
	col^ += cell_width(r)
	return true
}

// layout_build fills `l` (a zero record) from `src`. When `preedit` is nonempty it is
// inserted at source offset `at` (a scalar boundary of `src`). Returns false on
// allocation failure, leaving `l` destroyed.
layout_build :: proc(l: ^Row_Layout, src: string, preedit: string, at: int, allocator: runtime.Allocator) -> bool {
	l^ = {}
	l.allocator = allocator
	alloc_err: runtime.Allocator_Error
	l.disp, alloc_err = make([dynamic]u8, 0, len(src) + len(preedit) + 8, allocator)
	if alloc_err != nil { layout_destroy(l); return false }
	l.pairs, alloc_err = make([dynamic]Layout_Pair, 0, len(src) + 2, allocator)
	if alloc_err != nil { layout_destroy(l); return false }
	ok := true
	col := 0
	inserted := len(preedit) == 0
	for i := 0; i <= len(src); {
		if !inserted && i == at {
			l.pre_from = len(l.disp)
			if _, err := append(&l.disp, ..transmute([]u8)preedit); err != nil {
				ok = false
				break
			}
			l.pre_to = len(l.disp)
			for r in preedit {
				col += cell_width(r)
			}
			inserted = true
		}
		if _, err := append(&l.pairs, Layout_Pair{i, len(l.disp)}); err != nil {
			ok = false
			break
		}
		if i == len(src) {
			break
		}
		r, w := utf8.decode_rune_in_string(src[i:])
		if r == utf8.RUNE_ERROR && w <= 1 {
			w = 1 // the document is valid UTF-8; stay total on a corrupt row
			r = 0xFFFD
		}
		if !push_display(l, r, &col) {
			ok = false
			break
		}
		i += w
	}
	if ok && !inserted { // `at` past the end: append at the end
		l.pre_from = len(l.disp)
		if _, err := append(&l.disp, ..transmute([]u8)preedit); err != nil {
			ok = false
		}
		l.pre_to = len(l.disp)
	}
	l.cells = col
	if !ok {
		layout_destroy(l)
	}
	return ok
}

// Display offset of the source boundary at or before `src` (floor on the pair table).
src_to_disp :: proc(l: ^Row_Layout, src: int) -> int {
	if len(l.pairs) == 0 {
		return 0
	}
	lo, hi := 0, len(l.pairs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if l.pairs[mid].src <= src {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return l.pairs[max(lo - 1, 0)].disp
}

// Source offset of the pair at or before the display offset. A display offset inside a
// tab expansion or the replacement floors to the scalar start.
disp_to_src :: proc(l: ^Row_Layout, disp: int) -> int {
	if len(l.pairs) == 0 {
		return 0
	}
	lo, hi := 0, len(l.pairs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if l.pairs[mid].disp <= disp {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return l.pairs[max(lo - 1, 0)].src
}
