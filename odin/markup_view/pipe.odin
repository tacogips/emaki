package markup_view

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import "../markup"
import "../rich"

GAP :: "    "

Placed_Row :: struct {
	line, from: uint,
	cells: []Cell,
}

Placed_Table :: struct {
	columns: int,
	aligns: []Align,
	rows: []Placed_Row,
}

to_align :: proc(a: markup.Column_Align) -> Align {
	#partial switch a {
	case .Center: return .Center
	case .Right: return .Right
	}
	return .Left
}

@(private)
pipe_view :: proc(style: Style, allocator: runtime.Allocator) -> View {
	v := View{style = style, allocator = allocator}
	if v.style.size == 0 {v.style.size = 16}
	v.buf.allocator, v.shifts.allocator, v.rows.allocator = allocator, allocator, allocator
	v.cells.allocator, v.aligns.allocator, v.tables.allocator = allocator, allocator, allocator
	return v
}

@(private)
pipe_publish :: proc(out: ^View, v: ^View, spans: []rich.Rich_Span) -> Error {
	rich.store_init(&v.store, v.allocator)
	#partial switch rich.store_restore(&v.store, string(v.buf[:]), spans, nil, nil) {
	case .None:
	case .Out_Of_Memory: return .Out_Of_Memory
	case: return .Invalid
	}
	v.ready = true
	out^ = v^
	v^ = {}
	return .None
}

// Copies the caller's document and table positions. The view owns all copies.
init_tables :: proc(out: ^View, text: string, tables: []Placed_Table, allocator: runtime.Allocator) -> Error {
	if out == nil || allocator.procedure == nil {return .Invalid}
	if out.ready {return .In_Use}
	if len(text) > MAX_TEXT {return .Limit}
	if !utf8.valid_string(text) {return .Invalid}
	// lifetime: the local candidate owns the copies until pipe_publish moves them.
	v := pipe_view({}, allocator)
	defer release(&v)
	b := Builder{v = &v}
	put(&b, text)
	line, start: uint
	previous := false
	for table, index in tables {
		if table.columns <= 0 || len(table.aligns) > table.columns || len(table.rows) == 0 {return .Invalid}
		row_start, align_start := len(v.rows), len(v.aligns)
		for align in table.aligns {
			if align > .Right {return .Invalid}
			add(&b, &v.aligns, align)
		}
		for row in table.rows {
			if previous && row.line <= line {return .Invalid}
			for line < row.line {
				n := strings.index_byte(text[start:], '\n')
				if n < 0 {return .Invalid}
				start += uint(n + 1)
				line += 1
			}
			if row.from != start || len(row.cells) == 0 || len(row.cells) > table.columns {return .Invalid}
			length := strings.index_byte(text[start:], '\n')
			end := start + uint(length) if length >= 0 else uint(len(text))
			first := len(v.cells)
			last := start
			for cell, i in row.cells {
				if cell.from < last || cell.to < cell.from || cell.to > end ||
				   !placed_boundary(text, cell.from) || !placed_boundary(text, cell.to) {return .Invalid}
				if i > 0 && text[last:cell.from] != GAP {return .Invalid}
				for c in transmute([]u8)text[cell.from:cell.to] {
					if c == '\t' || c == '\r' {return .Invalid}
				}
				add(&b, &v.cells, cell)
				last = cell.to
			}
			if last != end {return .Invalid}
			add(&b, &v.rows, Row{line, start, index, {first, len(v.cells)}, {align_start, len(v.aligns)}, 0})
			previous = true
		}
		add(&b, &v.tables, Table{{row_start, len(v.rows)}, table.columns})
	}
	if b.err != .None {return b.err}
	return pipe_publish(out, &v, nil)
}

@(private)
placed_boundary :: proc(text: string, at: uint) -> bool {
	return at == uint(len(text)) || text[at] & 0xc0 != 0x80
}

// Builds an owned view of one pipe table. Inline interpretation belongs to the caller.
init_pipe_table :: proc(out: ^View, table: ^markup.Pipe_Table, style: Style, allocator: runtime.Allocator) -> Error {
	if out == nil || allocator.procedure == nil || table == nil || table.columns <= 0 ||
	   len(table.rows) == 0 || len(table.aligns) != table.columns {return .Invalid}
	if out.ready {return .In_Use}
	// lifetime: the local candidate owns the copies until pipe_publish moves them.
	v := pipe_view(style, allocator)
	if !(v.style.size >= 1 && v.style.size <= 400) {return .Invalid}
	defer release(&v)
	b := Builder{v = &v}
	b.spans.allocator = allocator
	defer delete(b.spans)
	for align in table.aligns {add(&b, &v.aligns, to_align(align))}
	for row, i in table.rows {
		if row.cells[0] < 0 || row.cells[1] > len(table.cells) ||
		   row.cells[1] - row.cells[0] != table.columns {return .Invalid}
		if i > 0 {break_line(&b)}
		first := len(v.cells)
		for cell, j in table.cells[row.cells[0]:row.cells[1]] {
			if cell.text.lo < 0 || cell.text.hi < cell.text.lo || cell.text.hi > len(table.text) {return .Invalid}
			if j > 0 {put(&b, GAP)}
			from := uint(len(v.buf))
			put(&b, table.text[cell.text.lo:cell.text.hi])
			to := uint(len(v.buf))
			add(&b, &v.cells, Cell{from, to})
			if i == 0 {style_run(&b, from, to, {.Bold}, false)}
		}
		add(&b, &v.rows, Row{b.line, b.start, 0, {first, len(v.cells)}, {0, len(v.aligns)}, 0})
	}
	add(&b, &v.tables, Table{{0, len(v.rows)}, table.columns})
	if b.err != .None {return b.err}
	return pipe_publish(out, &v, b.spans[:])
}
