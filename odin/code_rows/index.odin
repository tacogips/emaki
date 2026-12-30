package emaki_code_rows

import "base:runtime"
import "../document"

// Row counts of one text at one width and font.
// lifetime: the owner calls destroy. allocator must outlive the index.
Index :: struct {
	allocator: runtime.Allocator,
	text:      []u8, // the text that rows describes
	rows:      [dynamic]u32, // one per line, 0 while pending
	pending:   int,
	cursor:    int, // where next_pending resumes
	ready:     bool,
}

// Lines [first, old_end) of the old text became [first, new_end).
Change :: struct {
	changed:                 bool,
	first, old_end, new_end: int,
}

// Every line starts pending. On error the index stays zero.
init :: proc(ix: ^Index, doc: ^document.Document, allocator: runtime.Allocator) -> Error {
	if ix == nil || ix.ready || doc == nil {return .Invalid}
	source := document.document_text(doc)
	lines := int(document.document_line_count(doc))
	text, terr := make([]u8, len(source), allocator)
	if terr != nil {return .Out_Of_Memory}
	rows, rerr := make([dynamic]u32, lines, allocator)
	if rerr != nil {
		delete(text, allocator)
		return .Out_Of_Memory
	}
	copy(text, source)
	ix^ = {allocator = allocator, text = text, rows = rows, pending = lines, ready = true}
	return .None
}

destroy :: proc(ix: ^Index) {
	if ix == nil || !ix.ready {return}
	delete(ix.text, ix.allocator)
	delete(ix.rows)
	ix^ = {}
}

// Compares the text with the stored copy and replaces only the changed line
// interval, whose counts become pending. The history between the two texts does
// not matter. On error the index is unchanged.
sync :: proc(ix: ^Index, doc: ^document.Document) -> (Change, Error) {
	if ix == nil || !ix.ready || doc == nil {return {}, .Invalid}
	source := document.document_text(doc)
	old := ix.text
	limit := min(len(old), len(source))
	p := 0
	for p < limit && old[p] == source[p] {p += 1}
	if p == len(old) && p == len(source) {return {}, .None}
	s := 0
	for s < limit - p && old[len(old) - 1 - s] == source[len(source) - 1 - s] {s += 1}
	old_lines := len(ix.rows)
	lines := int(document.document_line_count(doc))
	first := int(document.document_line_at_offset(doc, uint(p)))
	tail := lines - 1 - int(document.document_line_at_offset(doc, uint(len(source)) - uint(s)))
	old_end, new_end := old_lines - tail, lines - tail
	if first > old_end || first > new_end || old_end > old_lines {return {}, .Invalid}
	text, terr := make([]u8, len(source), ix.allocator)
	if terr != nil {return {}, .Out_Of_Memory}
	rows, rerr := make([dynamic]u32, lines, ix.allocator)
	if rerr != nil {
		delete(text, ix.allocator)
		return {}, .Out_Of_Memory
	}
	copy(text, source)
	copy(rows[:first], ix.rows[:first])
	copy(rows[new_end:], ix.rows[old_end:])
	delete(ix.text, ix.allocator)
	delete(ix.rows)
	ix.text, ix.rows = text, rows
	ix.pending = 0
	for r in rows {
		if r == 0 {ix.pending += 1}
	}
	ix.cursor = min(ix.cursor, first)
	return {true, first, old_end, new_end}, .None
}

// The width or the font changed: every count is pending again.
reset :: proc(ix: ^Index) {
	if ix == nil || !ix.ready {return}
	for &r in ix.rows {r = 0}
	ix.pending, ix.cursor = len(ix.rows), 0
}

// Stores the count of a measured line. rows is at least 1.
set :: proc(ix: ^Index, line: int, rows: u32) {
	if ix == nil || !ix.ready || line < 0 || line >= len(ix.rows) || rows < 1 {return}
	if ix.rows[line] == 0 {ix.pending -= 1}
	ix.rows[line] = rows
}

// At least 1. A pending line counts as one row.
count :: proc(ix: ^Index, line: int) -> u32 {
	if ix == nil || !ix.ready || line < 0 || line >= len(ix.rows) {return 1}
	return max(ix.rows[line], 1)
}

// The next line that has no count yet.
next_pending :: proc(ix: ^Index) -> (line: int, ok: bool) {
	if ix == nil || !ix.ready || ix.pending <= 0 {return 0, false}
	for ix.cursor < len(ix.rows) && ix.rows[ix.cursor] != 0 {ix.cursor += 1}
	if ix.cursor >= len(ix.rows) {return 0, false}
	return ix.cursor, true
}

// The old line number as a new one. A line inside the changed interval stays inside it.
map_line :: proc(c: Change, line: int) -> int {
	if !c.changed || line < c.first {return line}
	if line >= c.old_end {return line + c.new_end - c.old_end}
	return min(line, max(c.new_end - 1, c.first))
}
