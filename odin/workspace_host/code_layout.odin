#+build darwin
package emaki_workspace_host

// The one geometry of a drawn Code line. A source line is mapped to display text
// (tab stops at four, the CR of CRLF with zero width, any other hard break as
// U+FFFD), shaped once and broken into visual rows. Paint, caret, hit test,
// selection, IME, marks, Hop and the wrapped lasso read this layout. Outside it
// every offset is a source byte; display bytes never leave it.

import "core:strings"
import gtext "../../vendor/gekko/text"
import ed "../editor"
import "../code_rows"
import mv "../metalview"

Code_Font :: struct {
	font:  gtext.Font,
	size:  f64,
	ready: bool,
}

// lifetime: owned by Code_Lines of one Pane_Box, freed by code_lines_destroy. The
// address is stable: a gtext.Line is never copied.
Code_Layout :: struct {
	source: string, // owned key bytes: the line without its LF
	has_lf: bool,
	size:   f64,
	m:      mv.Display_Map,
	line:   gtext.Line, // zero for an empty display text
	cells:  []code_rows.Cell, // len(line.stops) - 1
	breaks: [dynamic]int, // cluster indices
	width:  f64, // width of breaks, 0 for no wrap
	stamp:  u64,
}

// lifetime: one per Pane_Box, emptied by code_lines_destroy before the allocator ends.
Code_Lines :: struct {
	font:  Code_Font,
	items: [dynamic]^Code_Layout,
	stamp: u64, // advanced by each draw
}

when ODIN_TEST {
	@(thread_local) code_shapes, code_shaped_bytes: int
}

code_font_size :: proc(b: ^Pane_Box) -> f64 {
	return f64(ed.engine_font_size(code_engine(b)))
}

// The wrap width in points, 0 with wrap off.
code_wrap_width :: proc(b: ^Pane_Box) -> f64 {
	if !b.wrap.on {return 0}
	return max(b.body.w - CODE_GUTTER, 1)
}

// The font of the pane at the given size. False reports a refusal.
code_font :: proc(b: ^Pane_Box, size: f64) -> bool {
	f := &b.lines.font
	if f.ready && f.size == size {return true}
	if f.ready {
		gtext.font_destroy(&f.font)
		f.ready = false
	}
	if gtext.font_init(&f.font, "", size, b.allocator) != .None {return false}
	f.size, f.ready = size, true
	return true
}

// The layout of one source line, built on a miss. A hit with another width only
// recomputes the breaks. The pointer stays valid until the next sweep or destroy.
// False leaves the cache without a new item.
code_layout :: proc(b: ^Pane_Box, text: string, has_lf: bool, hint: int = -1) -> (^Code_Layout, bool) {
	lines := &b.lines
	size := code_font_size(b)
	width := code_wrap_width(b)
	found: ^Code_Layout
	matches :: proc(l: ^Code_Layout, text: string, has_lf: bool, size: f64) -> bool {
		return l.has_lf == has_lf && l.size == size && l.source == text
	}
	if hint >= 0 && hint < len(lines.items) && matches(lines.items[hint], text, has_lf, size) {
		found = lines.items[hint]
	} else {
		for l in lines.items {
			if matches(l, text, has_lf, size) {
				found = l
				break
			}
		}
	}
	if found != nil {
		if found.width != width {
			if !code_layout_break(found, width) {return nil, false}
		}
		found.stamp = lines.stamp
		return found, true
	}
	if lines.items.allocator.procedure == nil {
		items, ierr := make([dynamic]^Code_Layout, 0, 64, b.allocator)
		if ierr != nil {return nil, false}
		lines.items = items
	}
	if reserve(&lines.items, len(lines.items) + 1) != nil {return nil, false}
	l, ok := code_layout_build(b, text, has_lf, size, width)
	if !ok {return nil, false}
	l.stamp = lines.stamp
	append(&lines.items, l)
	return l, true
}

// A layout the cache does not keep. The caller frees it with code_layout_free.
code_layout_build :: proc(b: ^Pane_Box, text: string, has_lf: bool, size, width: f64) -> (result: ^Code_Layout, ok: bool) {
	a := b.allocator
	l, lerr := new(Code_Layout, a)
	if lerr != nil || l == nil {return nil, false}
	complete := false
	defer if !complete {code_layout_free(b, l)}
	l.has_lf, l.size = has_lf, size
	source, serr := strings.clone(text, a)
	if serr != nil {return nil, false}
	l.source = source
	if mv.display_map_init(&l.m, l.source, has_lf, a) != .None {return nil, false}
	l.breaks = make([dynamic]int, 0, 8, a)
	if len(l.m.display) > 0 {
		if !code_font(b, size) {return nil, false}
		when ODIN_TEST {
			code_shapes += 1
			code_shaped_bytes += len(text)
		}
		if gtext.line_init_font(&l.line, l.m.display, &b.lines.font.font, a) != .None {return nil, false}
		stops := l.line.stops
		if len(stops) < 2 {return nil, false}
		cells, cerr := make([]code_rows.Cell, len(stops) - 1, a)
		if cerr != nil {return nil, false}
		l.cells = cells
		for i in 0 ..< len(cells) {
			from, to := stops[i], stops[i + 1]
			space := to.byte_offset > from.byte_offset
			for k in from.byte_offset ..< to.byte_offset {
				if l.m.display[k] != ' ' {space = false; break}
			}
			cells[i] = {min(from.primary, to.primary), max(from.primary, to.primary), space}
		}
	}
	if !code_layout_break(l, width) {return nil, false}
	complete = true
	return l, true
}

// The one row rule first, as the background measurement applies it too.
code_layout_break :: proc(l: ^Code_Layout, width: f64) -> bool {
	if width <= 0 || len(l.cells) == 0 || gtext.line_metrics(&l.line).advance <= width {
		clear(&l.breaks)
		if reserve(&l.breaks, 2) != nil {return false}
		append(&l.breaks, 0, len(l.cells))
	} else if code_rows.breaks(l.cells, width, &l.breaks) != .None {
		return false
	}
	l.width = width
	return true
}

code_layout_free :: proc(b: ^Pane_Box, l: ^Code_Layout) {
	if l == nil {return}
	a := b.allocator
	gtext.line_destroy(&l.line)
	delete(l.cells, a)
	delete(l.breaks)
	mv.display_map_destroy(&l.m)
	delete(l.source, a)
	free(l, a)
}

code_lines_begin :: proc(b: ^Pane_Box) {
	b.lines.stamp += 1
}

// Frees the layouts that neither this draw nor the previous one used.
code_lines_sweep :: proc(b: ^Pane_Box) {
	lines := &b.lines
	kept := 0
	for l in lines.items {
		if l.stamp + 1 < lines.stamp {
			code_layout_free(b, l)
		} else {
			lines.items[kept] = l
			kept += 1
		}
	}
	resize(&lines.items, kept)
}

code_lines_destroy :: proc(b: ^Pane_Box) {
	for l in b.lines.items {code_layout_free(b, l)}
	delete(b.lines.items)
	if b.lines.font.ready {gtext.font_destroy(&b.lines.font.font)}
	b.lines = {}
}

code_layout_rows :: proc(l: ^Code_Layout) -> int {
	return max(len(l.breaks) - 1, 1)
}

// The index of the last stop at or before a display byte.
code_stop_at :: proc(l: ^Code_Layout, display: int) -> int {
	stops := l.line.stops
	lo, hi := 0, len(stops)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if stops[mid].byte_offset <= display {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return max(lo - 1, 0)
}

// The cluster position of a source offset: the stop at or before its display byte.
code_position :: proc(l: ^Code_Layout, at: int) -> int {
	if len(l.cells) == 0 {return 0}
	return code_stop_at(l, mv.display_of_source(&l.m, at))
}

// The x of the first cluster of a row. Zero with wrap off.
code_row_origin :: proc(l: ^Code_Layout, row: int) -> f64 {
	if l.width <= 0 || row < 0 || row + 1 >= len(l.breaks) {return 0}
	from, to := l.breaks[row], l.breaks[row + 1]
	if from >= to {return 0}
	origin := l.cells[from].left
	for c in l.cells[from + 1:to] {origin = min(origin, c.left)}
	return origin
}

code_stop_x :: proc(l: ^Code_Layout, i: int) -> f64 {
	if len(l.cells) == 0 {return 0}
	return l.line.stops[i].primary
}

// The caret of a source offset: x from the row origin, clamped to a wrap width.
code_layout_caret :: proc(l: ^Code_Layout, at: int) -> (row: int, x: f64) {
	i := code_position(l, at)
	row = code_rows.row_of(l.breaks[:], i)
	x = code_stop_x(l, i) - code_row_origin(l, row)
	if l.width > 0 {x = clamp(x, 0, l.width)}
	return
}

// The source offset nearest to x, measured from the origin of the row. On a row
// that is not the last of its line the end of the row is no answer, so the caret
// stays on the clicked row.
code_layout_hit :: proc(l: ^Code_Layout, row: int, x: f64) -> (at: int, ok: bool) {
	if len(l.cells) == 0 {return 0, true}
	rows := code_layout_rows(l)
	r := clamp(row, 0, rows - 1)
	caret, err := gtext.hit_test(&l.line, x + code_row_origin(l, r))
	if err != .None {return 0, false}
	i := code_stop_at(l, caret.byte_offset)
	if l.width > 0 {
		from, to := l.breaks[r], l.breaks[r + 1]
		i = clamp(i, from, to - 1 if r < rows - 1 else to)
	}
	at = mv.source_of_display(&l.m, l.line.stops[i].byte_offset)
	if at < 0 || at > len(l.source) || !mv.is_scalar_boundary(l.source, at) {return 0, false}
	return at, true
}

// The part of the source range [from, to) on one row, from the row origin. A
// range that holds only positions of the row has zero width.
code_layout_span :: proc(l: ^Code_Layout, row, from, to: int) -> (left, width: f64, ok: bool) {
	if len(l.cells) == 0 {return 0, 0, row == 0}
	if row < 0 || row >= code_layout_rows(l) {return}
	first, last := l.breaks[row], l.breaks[row + 1]
	i, j := code_position(l, from), code_position(l, to)
	// A range that neither touches nor covers the row has no part of it.
	if j < first || i > last {return}
	i, j = clamp(i, first, last), clamp(j, first, last)
	origin := code_row_origin(l, row)
	a, z := code_stop_x(l, i) - origin, code_stop_x(l, j) - origin
	left, width = min(a, z), abs(z - a)
	if l.width > 0 {
		right := min(left + width, l.width)
		left = clamp(left, 0, l.width)
		width = max(right - left, 0)
	}
	return left, width, true
}

// The cluster that holds a source offset. False past the last cluster.
code_layout_block :: proc(l: ^Code_Layout, at: int) -> (row: int, left, width: f64, ok: bool) {
	if len(l.cells) == 0 {return}
	d := mv.display_of_source(&l.m, at)
	if d >= len(l.m.display) {return}
	i := code_stop_at(l, d)
	row = code_rows.row_of(l.breaks[:], i)
	start := l.line.stops[i].byte_offset
	left, width, ok = code_cursor_span(l.line.stops, d, code_cluster_direction(l.m.display[start:]))
	if !ok {return}
	left -= code_row_origin(l, row)
	if l.width > 0 {
		left = clamp(left, 0, l.width)
		width = clamp(width, 0, l.width - left)
	}
	return
}
