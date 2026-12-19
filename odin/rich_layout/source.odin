package rich_layout

// Paragraph segmentation, marker carets, paragraph stacking and tab expansion
// (layout_rules.rs, caret_rules.rs, stack_rules.rs, text_rows.rs ExpandedTabs).
// Source offsets are absolute unless a procedure says segment-local.

import "core:math"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import t "../typography"

PLACEHOLDER :: "￼"
PLACEHOLDER_LEN :: uint(3)

// ---------------------------------------------------------------------------
// Stack

stack_y :: proc(stack: Paragraph_Stack) -> f32 {
	return stack.origin_y + stack.height
}

push_text :: proc(stack: Paragraph_Stack, height: f32) -> Paragraph_Stack {
	next := stack
	next.height += height
	return next
}

// The block box starts at floor(y) and is max(1, ceil(height)) tall; the stack
// advances by the integer height so later rows never overlap it.
push_block :: proc(stack: Paragraph_Stack, x, width: i32, height: f32) -> (Paragraph_Stack, IRect) {
	tall := math.ceil(height)
	if !(tall > 1) {
		tall = 1
	}
	rect := IRect{x, sat_i32(floor32(stack_y(stack))), width, sat_i32(tall)}
	next := stack
	next.height += f32(rect.h)
	return next, rect
}

// ---------------------------------------------------------------------------
// Anchors and segmentation

// valid_anchor accepts a complete three-byte U+FFFC inside the paragraph. The
// addition is checked before any slicing, so max uint simply misses.
valid_anchor :: proc(text: string, para: R, pos: uint) -> (R, bool) {
	end, ok := add_checked(pos, PLACEHOLDER_LEN)
	if !ok {
		return {}, false
	}
	if pos < para.from || end > para.to || end > uint(len(text)) {
		return {}, false
	}
	if text[pos:end] != PLACEHOLDER {
		return {}, false
	}
	return R{pos, end}, true
}

@(private)
Candidate :: struct {
	pos:     uint,
	ordinal: uint,
	id:      u64,
}

@(private)
candidate_less :: proc(lhs, rhs: Candidate) -> bool {
	if lhs.pos != rhs.pos {
		return lhs.pos < rhs.pos
	}
	return lhs.ordinal < rhs.ordinal
}

// Walks the sorted unique markers. With a nil `out` it only counts.
@(private)
segment_pass :: proc(para: R, markers: []Candidate, out: []Segment) -> int {
	count := 0
	start := para.from
	for marker in markers {
		if start < marker.pos {
			if out != nil {
				out[count] = Segment{.Text, R{start, marker.pos}, 0}
			}
			count += 1
		}
		if out != nil {
			out[count] = Segment{.Block, R{marker.pos, marker.pos + PLACEHOLDER_LEN}, marker.id}
		}
		count += 1
		start = marker.pos + PLACEHOLDER_LEN
	}
	if start < para.to {
		if out != nil {
			out[count] = Segment{.Text, R{start, para.to}, 0}
		}
		count += 1
	}
	return count
}

// segment_paragraph covers `para` with increasing nonempty segments. Anchors
// are indexed once by (position, original ordinal); the first anchor at a
// position wins and invalid anchors stay text.
segment_paragraph :: proc(text: string, para: R, elements: []Anchor, a: A) -> ([]Segment, Error) {
	if para.from > para.to || para.to > uint(len(text)) {
		return nil, .Invalid_Data
	}
	if !t.valid_utf8(text[para.from:para.to]) {
		return nil, .Invalid_Utf8
	}
	cand, cerr := make([dynamic]Candidate, 0, len(elements), a)
	if cerr != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(cand)
	for el, ordinal in elements {
		if _, ok := valid_anchor(text, para, el.pos); ok {
			append(&cand, Candidate{el.pos, uint(ordinal), el.id})
		}
	}
	slice.sort_by(cand[:], candidate_less)
	unique := 0
	for i in 0 ..< len(cand) {
		if unique > 0 && cand[unique - 1].pos == cand[i].pos {
			continue
		}
		cand[unique] = cand[i]
		unique += 1
	}
	markers := cand[:unique]
	total := segment_pass(para, markers, nil)
	out, ok := alloc_slice(Segment, total, a)
	if !ok {
		return nil, .Out_Of_Memory
	}
	segment_pass(para, markers, out)
	return out, .None
}

// ---------------------------------------------------------------------------
// Marker carets

// caret_owner: the first marker starting at head, else the first marker ending
// there, else text. Indices refer to the sorted valid markers.
caret_owner :: proc(head: uint, markers: []R) -> Owner {
	for marker, index in markers {
		if marker.from == head {
			return Owner{.Marker_Start, uint(index)}
		}
	}
	for marker, index in markers {
		if marker.to == head {
			return Owner{.Marker_End, uint(index)}
		}
	}
	return Owner{.Text, 0}
}

// Logarithmic variant for sorted disjoint markers.
@(private)
caret_owner_sorted :: proc(head: uint, markers: []R) -> Owner {
	lo, hi := 0, len(markers)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if markers[mid].from < head {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(markers) && markers[lo].from == head {
		return Owner{.Marker_Start, uint(lo)}
	}
	lo, hi = 0, len(markers)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if markers[mid].to < head {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(markers) && markers[lo].to == head {
		return Owner{.Marker_End, uint(lo)}
	}
	return Owner{.Text, 0}
}

marker_caret_rect :: proc(rect: IRect, edge: Edge, stroke: f32) -> Rect {
	x: f32
	switch edge {
	case .Start:
		x = f32(rect.x)
	case .End:
		x = f32(add_i32(rect.x, rect.w)) - stroke
	}
	return Rect{x, f32(rect.y), stroke, f32(rect.h)}
}

// Marker glyphs cover the whole block; the empty-range stops follow caret
// ownership: the start stop sits at the left edge and an end stop only when
// this marker owns its end.
marker_ime_row :: proc(rect: IRect, index: uint, markers: []R, stroke: f32, a: A) -> (Ime_Row, Error) {
	if index >= uint(len(markers)) || !finite32(stroke) {
		return {}, .Invalid_Data
	}
	marker := markers[index]
	owner := caret_owner_sorted(marker.to, markers)
	with_end := owner.kind == .Marker_End && owner.index == index
	stop_count := 1
	if with_end {
		stop_count = 2
	}
	stops, stops_ok := alloc_slice(Ime_Stop, stop_count, a)
	if !stops_ok {
		return {}, .Out_Of_Memory
	}
	glyphs, glyphs_ok := alloc_slice(Ime_Glyph, 1, a)
	if !glyphs_ok {
		free_slice(stops, a)
		return {}, .Out_Of_Memory
	}
	stops[0] = Ime_Stop{marker.from, rect.x}
	if with_end {
		edge_rect := marker_caret_rect(rect, .End, stroke)
		stops[1] = Ime_Stop{marker.to, sat_i32(edge_rect.x)}
	}
	glyphs[0] = Ime_Glyph{marker, rect.x, add_i32(rect.x, rect.w)}
	return Ime_Row{rect, stops, glyphs}, .None
}

// ---------------------------------------------------------------------------
// Tab expansion

// expand_tabs replaces each tab by 4 - column%4 spaces, one column per other
// scalar, and records the (source, display) pair after every scalar, starting
// at (0, 0). Both projections strictly increase.
expand_tabs :: proc(src: string, a: A) -> (Expanded_Tabs, Error) {
	if !t.valid_utf8(src) {
		return {}, .Invalid_Utf8
	}
	if len(src) > max(int) / 8 {
		return {}, .Overflow
	}
	if len(src) > int(LONG_REQUEST_MAX_BYTES) && strings.index_byte(src, '\t') < 0 {
		return Expanded_Tabs{text = src, identity = true}, .None
	}
	column: uint
	display_len: uint
	scalars: uint
	index := 0
	for index < len(src) {
		ch, width := utf8.decode_rune_in_string(src[index:])
		if ch == '\t' {
			spaces := 4 - column % 4
			display_len += spaces
			column += spaces
		} else {
			display_len += uint(width)
			column += 1
		}
		index += width
		scalars += 1
	}
	text_buf, text_ok := alloc_slice(u8, int(display_len), a)
	if !text_ok {
		return {}, .Out_Of_Memory
	}
	bounds, bounds_ok := alloc_slice(Boundary, int(scalars) + 1, a)
	if !bounds_ok {
		free_slice(text_buf, a)
		return {}, .Out_Of_Memory
	}
	column = 0
	index = 0
	written: uint
	bounds[0] = Boundary{0, 0}
	count := 1
	for index < len(src) {
		ch, width := utf8.decode_rune_in_string(src[index:])
		if ch == '\t' {
			spaces := 4 - column % 4
			for _ in 0 ..< spaces {
				text_buf[written] = ' '
				written += 1
			}
			column += spaces
		} else {
			for k in 0 ..< width {
				text_buf[written + uint(k)] = src[index + k]
			}
			written += uint(width)
			column += 1
		}
		index += width
		bounds[count] = Boundary{uint(index), written}
		count += 1
	}
	return Expanded_Tabs{text = string(text_buf), boundaries = bounds}, .None
}

expanded_destroy :: proc(e: ^Expanded_Tabs, a: A) {
	if !e.identity {
		if len(e.text) > 0 {
			delete(e.text, a)
		}
		free_slice(e.boundaries, a)
	}
	e^ = {}
}

@(private)
boundary_source_le :: proc(bounds: []Boundary, v: uint) -> int {
	lo, hi := 0, len(bounds)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if bounds[mid].source <= v {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

@(private)
boundary_display_le :: proc(bounds: []Boundary, v: uint) -> int {
	lo, hi := 0, len(bounds)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if bounds[mid].display <= v {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

@(private)
identity_floor_utf8 :: proc(s: string, offset: uint) -> uint {
	if offset >= uint(len(s)) {
		return uint(len(s))
	}
	i := offset
	for i > 0 && (s[i] & 0xC0) == 0x80 {
		i -= 1
	}
	return i
}

// display_exact is the display offset of a source boundary, if it is one.
display_exact :: proc(e: Expanded_Tabs, offset: uint) -> (uint, bool) {
	if e.identity {
		if offset > uint(len(e.text)) {
			return 0, false
		}
		if offset == uint(len(e.text)) || (e.text[offset] & 0xC0) != 0x80 {
			return offset, true
		}
		return 0, false
	}
	index := boundary_source_le(e.boundaries, offset) - 1
	if index < 0 || e.boundaries[index].source != offset {
		return 0, false
	}
	return e.boundaries[index].display, true
}

// display floors a source offset to its predecessor boundary, clamping past
// the end.
display :: proc(e: Expanded_Tabs, offset: uint) -> uint {
	if e.identity {
		return identity_floor_utf8(e.text, offset)
	}
	if len(e.boundaries) == 0 {
		return 0
	}
	index := max(boundary_source_le(e.boundaries, offset) - 1, 0)
	return e.boundaries[index].display
}

// source floors a display offset to its predecessor boundary, so the middle
// of an expanded tab maps to the tab start.
source :: proc(e: Expanded_Tabs, offset: uint) -> uint {
	if e.identity {
		return identity_floor_utf8(e.text, offset)
	}
	if len(e.boundaries) == 0 {
		return 0
	}
	index := max(boundary_display_le(e.boundaries, offset) - 1, 0)
	return e.boundaries[index].source
}

// Source end of the scalar covering display byte `offset` (the end of a whole
// tab for any of its spaces). Offsets past the end clamp to the last source.
@(private)
source_cover_end :: proc(e: Expanded_Tabs, offset: uint) -> uint {
	if e.identity {
		start := identity_floor_utf8(e.text, offset)
		if start >= uint(len(e.text)) {
			return uint(len(e.text))
		}
		b := e.text[start]
		sz := uint(1)
		if b >= 0xF0 {
			sz = 4
		} else if b >= 0xE0 {
			sz = 3
		} else if b >= 0xC0 {
			sz = 2
		}
		return min(start + sz, uint(len(e.text)))
	}
	if len(e.boundaries) == 0 {
		return 0
	}
	index := max(boundary_display_le(e.boundaries, offset) - 1, 0)
	if index + 1 < len(e.boundaries) {
		return e.boundaries[index + 1].source
	}
	return e.boundaries[index].source
}

@(private)
last_source :: proc(e: Expanded_Tabs) -> uint {
	if e.identity {
		return uint(len(e.text))
	}
	if len(e.boundaries) == 0 {
		return 0
	}
	return e.boundaries[len(e.boundaries) - 1].source
}

row_intersection :: proc(left, right: R) -> (R, bool) {
	from := max(left.from, right.from)
	to := min(left.to, right.to)
	if from < to {
		return R{from, to}, true
	}
	return {}, false
}

display_range_for_row :: proc(e: Expanded_Tabs, start: uint, bytes, row: R) -> (R, bool) {
	line_end := add_sat(start, last_source(e))
	clipped, ok := row_intersection(bytes, R{start, line_end})
	if !ok {
		return {}, false
	}
	shown := R{display(e, clipped.from - start), display(e, clipped.to - start)}
	return row_intersection(shown, row)
}

caret_in_row :: proc(e: Expanded_Tabs, start, head: uint, row: R, last: bool) -> (uint, bool) {
	line_end := add_sat(start, last_source(e))
	if head < start || head > line_end {
		return 0, false
	}
	shown := display(e, head - start)
	if row.from <= shown && (shown < row.to || (last && shown == row.to)) {
		return shown, true
	}
	return 0, false
}
