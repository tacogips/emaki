// Package markup_view turns a parsed Djot document into the text and rich store that
// document_host binds, plus the two presentation facts a rich store cannot hold:
// baseline shifts and table cells. It is headless. It shapes, measures and paints
// nothing. See docs/migration/emaki-markup-styles.md.
//
// Ownership: View is a single owner of everything it returns. init copies its input.
// Every borrow ends at destroy, and the caller releases Surface borrows first.
package markup_view

import "base:runtime"
import dv "../document_view"
import "../markup"
import "../rich"

SCRIPT_SCALE :: f32(0.65)
RAISE :: f32(0.35)
LOWER :: f32(0.15)
HIGHLIGHT :: rich.Rgba{1, 0.90, 0.45, 1}
SEPARATOR :: "  |  "
RULE :: "────────"
MAX_TEXT :: 64 * 1024 * 1024

Error :: enum u8 {None, Invalid, In_Use, Limit, Out_Of_Memory}

// Colors come from the host theme. size is the size the Surface shapes text at.
Style :: struct {
	size:      f32, // 0 selects 16
	text:      Maybe(rich.Rgba), // foreground of underline and strike
	heading:   Maybe(rich.Rgba),
	highlight: Maybe(rich.Rgba), // absent selects HIGHLIGHT
}

// Half-open byte range of `text` painted `rise` points above the baseline of `strut` text.
Shift :: struct {
	from, to:    uint,
	strut, rise: f32,
}

Align :: enum u8 {Left, Center, Right}

// Cell content in document bytes. A leading blank cell has no separator in the text,
// so it is recorded in Row.skipped instead.
Cell :: struct {
	from, to: uint,
}

Row :: struct {
	line:    uint, // logical document line
	from:    uint, // first byte of that line
	table:   int,
	cells:   [2]int, // range of View cells, empty when the row cannot be split safely
	aligns:  [2]int, // range of View aligns, may be shorter than the row
	skipped: int, // leading columns without text
}

Table :: struct {
	rows:    [2]int,
	columns: int,
}

View :: struct {
	buf:       [dynamic]u8,
	store:     rich.Rich_Store,
	shifts:    [dynamic]Shift,
	rows:      [dynamic]Row,
	cells:     [dynamic]Cell,
	aligns:    [dynamic]Align,
	tables:    [dynamic]Table,
	style:     Style,
	allocator: runtime.Allocator,
	ready:     bool,
}

@(private)
Builder :: struct {
	v:     ^View,
	spans: [dynamic]rich.Rich_Span,
	line:  uint,
	start: uint, // first byte of the current line
	err:   Error,
	// The row that a following source line would continue.
	open:  bool,
	next:  int,
	quote: int,
	align: [2]int,
}

init :: proc(out: ^View, source: string, style: Style, allocator: runtime.Allocator) -> Error {
	if out == nil || allocator.procedure == nil {return .Invalid}
	if out.ready {return .In_Use}
	size := style.size if style.size != 0 else 16
	if !(size >= 1 && size <= 400) {return .Invalid}
	doc, perr := markup.parse(source, allocator)
	#partial switch perr {
	case .None:
	case .Out_Of_Memory: return .Out_Of_Memory
	case .Invalid_UTF8: return .Invalid
	case: return .Limit
	}
	defer markup.destroy(&doc)
	v := View{style = style, allocator = allocator}
	v.style.size = size
	v.buf.allocator, v.shifts.allocator, v.rows.allocator = allocator, allocator, allocator
	v.cells.allocator, v.aligns.allocator, v.tables.allocator = allocator, allocator, allocator
	b := Builder{v = &v}
	b.spans.allocator = allocator
	defer delete(b.spans)
	ok := false
	defer if !ok {release(&v)}

	src := markup.source_text(&doc)
	previous := markup.Kind.Paragraph
	for block, i in markup.blocks(&doc) {
		row, is_row := table_row(src, block)
		joined := is_row && b.open && row.line == b.next && block.quote_depth == b.quote
		if i > 0 {
			tight := joined || block.kind == .List_Item && previous == .List_Item
			break_line(&b)
			if !tight {break_line(&b)}
		}
		if is_row {
			begin_row(&b, src, row, block, joined)
		} else {
			b.open = false
			emit_block(&b, block)
		}
		if b.err != .None {return b.err}
		previous = block.kind
	}
	rich.store_init(&v.store, allocator)
	#partial switch rich.store_restore(&v.store, string(v.buf[:]), b.spans[:], nil, nil) {
	case .None:
	case .Out_Of_Memory: return .Out_Of_Memory
	case: return .Invalid
	}
	v.ready = true
	out^ = v
	ok = true
	return .None
}

@(private)
release :: proc(v: ^View) {
	if v.store.ready {rich.store_destroy(&v.store)}
	delete(v.buf)
	delete(v.shifts)
	delete(v.rows)
	delete(v.cells)
	delete(v.aligns)
	delete(v.tables)
}

destroy :: proc(v: ^View) {
	if v == nil || !v.ready {return}
	release(v)
	v^ = {}
}

text :: proc(v: ^View) -> string {
	return string(v.buf[:]) if v != nil && v.ready else ""
}

// source borrows the text and store until destroy. An unready view yields nil.
source :: proc(v: ^View) -> dv.Source {
	if v == nil || !v.ready {return nil}
	return rich_source(v)
}

rich_source :: proc(v: ^View) -> dv.Rich_Source {
	return {text = string(v.buf[:]), store = &v.store, foreground = v.style.text}
}

// The shifts inside the document bytes [from, to). No shift crosses a line break.
shifts_in :: proc(v: ^View, from, to: uint) -> []Shift {
	if v == nil || !v.ready {return nil}
	lo, hi := 0, len(v.shifts)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if v.shifts[mid].to <= from {lo = mid + 1} else {hi = mid}
	}
	end := lo
	for end < len(v.shifts) && v.shifts[end].from < to {end += 1}
	return v.shifts[lo:end]
}

// ---------------------------------------------------------------------------
// Text

@(private)
put :: proc(b: ^Builder, s: string) {
	if b.err != .None || len(s) == 0 {return}
	if len(s) > MAX_TEXT - len(b.v.buf) {
		b.err = .Limit
		return
	}
	if _, err := append(&b.v.buf, s); err != nil {b.err = .Out_Of_Memory}
}

@(private)
add :: proc(b: ^Builder, list: ^[dynamic]$T, item: T) {
	if b.err != .None {return}
	if _, err := append(list, item); err != nil {b.err = .Out_Of_Memory}
}

@(private)
break_line :: proc(b: ^Builder) {
	put(b, "\n")
	b.line += 1
	b.start = uint(len(b.v.buf))
}

@(private)
put_quote :: proc(b: ^Builder, depth: int) {
	for _ in 0 ..< depth {put(b, "> ")}
}

@(private)
emit_block :: proc(b: ^Builder, block: markup.Block) {
	put_quote(b, block.quote_depth)
	if block.kind == .List_Item {
		for _ in 0 ..< block.depth {put(b, "  ")}
		put(b, block.marker)
		put(b, " ")
	}
	if block.footnote != "" {
		put(b, "[")
		put(b, block.footnote)
		put(b, "] ")
	}
	if block.kind == .Rule {
		put(b, RULE)
		return
	}
	if block.kind == .Image && block.text == "" {
		put(b, block.target)
		return
	}
	emit_runs(b, block)
}

@(private)
emit_runs :: proc(b: ^Builder, block: markup.Block) {
	end := len(block.text)
	if block.kind == .Code && end > 0 && block.text[end - 1] == '\n' {end -= 1}
	for run in block.runs {
		lo, hi := run.text.lo, min(run.text.hi, end)
		for lo < hi {
			stop := lo
			for stop < hi && block.text[stop] != '\n' {stop += 1}
			from := uint(len(b.v.buf))
			put(b, block.text[lo:stop])
			style_run(b, from, uint(len(b.v.buf)), run.style, block.kind == .Heading)
			if stop < hi {
				break_line(b)
				put_quote(b, block.quote_depth)
			}
			lo = stop + 1
		}
	}
}

@(private)
style_run :: proc(b: ^Builder, from, to: uint, style: markup.Style, heading: bool) {
	if from >= to || b.err != .None {return}
	s := rich.Rich_Span{from = from, to = to}
	if .Bold in style || heading {s.bold = {true, true}}
	if .Italic in style {s.italic = {true, true}}
	if .Strike in style {s.strike = {true, true}}
	if .Insert in style {s.underline = {true, true}}
	if .Highlight in style {s.highlight = {true, b.v.style.highlight.? or_else HIGHLIGHT}}
	if heading {
		if c, ok := b.v.style.heading.?; ok {s.color = {true, c}}
	}
	size := b.v.style.size
	rise: f32
	if .Superscript in style {rise += RAISE * size}
	if .Subscript in style {rise -= LOWER * size}
	if .Superscript in style || .Subscript in style {
		s.font_size = {true, size * SCRIPT_SCALE}
		add(b, &b.v.shifts, Shift{from, to, size, rise})
	}
	if s != (rich.Rich_Span{from = from, to = to}) {add(b, &b.spans, s)}
}
