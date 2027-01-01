package markup

import "base:runtime"

Column_Align :: enum u8 {None, Left, Center, Right}

// The source and cooked intervals contain the same number of bytes.
Pipe_Run :: struct {source, text: Span}
Pipe_Cell :: struct {
	at, text: Span,
	runs: [2]int,
}
Pipe_Row :: struct {
	line: int,
	at: Span,
	cells: [2]int,
}

// Single owner. Rows[0] is the header. The delimiter is counted in lines.
Pipe_Table :: struct {
	rows: []Pipe_Row,
	cells: []Pipe_Cell,
	runs: []Pipe_Run,
	aligns: []Column_Align,
	text: string,
	columns, lines: int,
	allocator: runtime.Allocator,
}

Pipe_Limits :: struct {source_bytes, columns, cells, runs: int}
DEFAULT_PIPE_LIMITS :: Pipe_Limits{8 * 1024 * 1024, 256, 524288, 524288}

@(private)
pipe_cut :: proc "contextless" (row: string, from: int) -> int {
	odd := false
	for i in from ..< len(row) {
		c := row[i]
		if c == '|' && !odd {return i}
		odd = c == '\\' && !odd
	}
	return len(row)
}

// Writes splitting pipe offsets, including any outer pipes.
pipe_cuts :: proc(row: string, out: []int) -> (count: int, ok: bool) {
	for i := pipe_cut(row, 0); i < len(row); i = pipe_cut(row, i + 1) {
		if count == len(out) {return count, false}
		out[count] = i
		count += 1
	}
	return count, true
}

@(private)
pipe_space :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

@(private)
pipe_trim :: proc(s: string, at: Span) -> Span {
	lo, hi := at.lo, at.hi
	for lo < hi && pipe_space(s[lo]) {lo += 1}
	for hi > lo && pipe_space(s[hi - 1]) {hi -= 1}
	return {lo, hi}
}

@(private)
Pipe_Iterator :: struct {
	row: string,
	base, next: int,
}

@(private)
pipe_iterator :: proc(source: string, span: Span) -> Pipe_Iterator {
	at := pipe_trim(source, span)
	row := source[at.lo:at.hi]
	start := 1 if len(row) > 0 && row[0] == '|' else 0
	if len(row) == 0 || len(row) == start {start = len(row) + 1}
	return {row, at.lo, start}
}

@(private)
pipe_next :: proc(it: ^Pipe_Iterator) -> (at: Span, ok: bool) {
	if it.next > len(it.row) {return}
	end := pipe_cut(it.row, it.next)
	at = pipe_trim(it.row, {it.next, end})
	at.lo += it.base
	at.hi += it.base
	it.next = end + 1
	if it.next == len(it.row) {it.next += 1}
	return at, true
}

@(private)
pipe_alignment :: proc(s: string) -> (align: Column_Align, ok: bool) {
	lo, hi := 0, len(s)
	if lo == hi {return}
	left, right := s[lo] == ':', s[hi - 1] == ':'
	if left {lo += 1}
	if right {hi -= 1}
	if hi <= lo {return}
	for i in lo ..< hi {
		if s[i] != '-' {return}
	}
	if right {return (.Center if left else .Right), true}
	return (.Left if left else .None), true
}

// Recognizes the first two lines without allocating.
pipe_table_columns :: proc(header, delimiter: string) -> int {
	if pipe_cut(delimiter, 0) == len(delimiter) {return 0}
	h := pipe_iterator(header, {0, len(header)})
	d := pipe_iterator(delimiter, {0, len(delimiter)})
	count := 0
	for {
		_, have_header := pipe_next(&h)
		at, have_delimiter := pipe_next(&d)
		if have_header != have_delimiter {return 0}
		if !have_header {return count}
		if _, ok := pipe_alignment(delimiter[at.lo:at.hi]); !ok {return 0}
		count += 1
	}
}

@(private)
pipe_block_start :: proc(line: string) -> bool {
	i := 0
	for i < len(line) && line[i] == ' ' {i += 1}
	if i >= 4 || i < len(line) && line[i] == '\t' {return true}
	at := pipe_trim(line, {i, len(line)})
	s := line[at.lo:at.hi]
	if len(s) == 0 || s[0] == '>' {return true}
	j := 1
	for j < len(s) && s[j] == s[0] {j += 1}
	next_space := j == len(s) || pipe_space(s[j])
	switch s[0] {
	case '#': return j <= 6 && next_space
	case '`', '~': return j >= 3
	case '-', '+', '*', '_':
		if s[0] != '_' && (len(s) == 1 || pipe_space(s[1])) {return true}
		if s[0] == '+' {return false}
		marks := 0
		for c in transmute([]u8)s {
			if c == s[0] {marks += 1} else if !pipe_space(c) {return false}
		}
		return marks >= 3
	case:
		j = 0
		for j < len(s) && j < 9 && s[j] >= '0' && s[j] <= '9' {j += 1}
		return j > 0 && j < len(s) && (s[j] == '.' || s[j] == ')') &&
			(j + 1 == len(s) || pipe_space(s[j + 1]))
	}
}

@(private)
pipe_boundary :: proc(s: string, i: int) -> bool {
	return i == len(s) || s[i] & 0xc0 != 0x80
}

@(private)
Pipe_Output :: struct {
	text: []u8,
	runs: []Pipe_Run,
	bytes, count: int,
}

// Both passes use the same runs. Each escape starts a new source interval.
@(private)
pipe_emit :: proc(w: ^Pipe_Output, source: string, at: Span) -> Pipe_Cell {
	cell := Pipe_Cell{at = at, text = {w.bytes, w.bytes}, runs = {w.count, w.count}}
	from := at.lo
	for i := from; i <= at.hi; i += 1 {
		escape := i + 1 < at.hi && source[i] == '\\' && source[i + 1] == '|'
		if !escape && i != at.hi {continue}
		if i > from {
			end := w.bytes + i - from
			if w.runs != nil {
				copy(w.text[w.bytes:end], source[from:i])
				w.runs[w.count] = {{from, i}, {w.bytes, end}}
			}
			w.bytes = end
			w.count += 1
		}
		from = i + 1
	}
	cell.text.hi, cell.runs[1] = w.bytes, w.count
	return cell
}

// lines borrows consecutive block line contents for the call. The result owns
// the slices and text. Destroy it before calling again with the same output.
pipe_table_read :: proc(out: ^Pipe_Table, source: string, lines: []Span, limits := DEFAULT_PIPE_LIMITS,
	allocator := context.allocator) -> (found: bool, err: Error) {
	if out == nil || out.allocator.procedure != nil || allocator.procedure == nil ||
	   limits.source_bytes <= 0 || limits.source_bytes > DEFAULT_PIPE_LIMITS.source_bytes ||
	   limits.columns <= 0 || limits.columns > DEFAULT_PIPE_LIMITS.columns ||
	   limits.cells <= 0 || limits.cells > DEFAULT_PIPE_LIMITS.cells ||
	   limits.runs <= 0 || limits.runs > DEFAULT_PIPE_LIMITS.runs {
		return false, .Invalid_Limits
	}
	last := 0
	for at in lines {
		if at.lo < last || at.hi < at.lo || at.hi > len(source) ||
		   !pipe_boundary(source, at.lo) || !pipe_boundary(source, at.hi) {return false, .Bad_Index}
		last = at.hi
	}
	if len(lines) < 2 {return false, .None}
	columns := pipe_table_columns(source[lines[0].lo:lines[0].hi], source[lines[1].lo:lines[1].hi])
	if columns == 0 {return false, .None}
	if columns > limits.columns {return false, .Output_Limit}

	used, source_bytes := 0, 0
	size: Pipe_Output
	for at, i in lines {
		row := source[at.lo:at.hi]
		if i >= 2 && pipe_block_start(row) {break}
		if !admit(source_bytes, limits.source_bytes, len(row)) {return false, .Source_Limit}
		source_bytes += len(row)
		if !valid_utf8(row) {return false, .Invalid_UTF8}
		used += 1
		if i == 1 {continue}
		if used - int(i > 0) > limits.cells / columns {return false, .Output_Limit}
		it := pipe_iterator(source, at)
		for _ in 0 ..< columns {
			raw, ok := pipe_next(&it)
			if !ok {break}
			pipe_emit(&size, source, raw)
		}
		if size.count > limits.runs {return false, .Output_Limit}
	}

	// lifetime: candidate owns the allocations until publication.
	candidate := Pipe_Table{columns = columns, lines = used, allocator = allocator}
	published := false
	defer if !published {pipe_table_destroy(&candidate)}
	ae: runtime.Allocator_Error
	candidate.rows, ae = make([]Pipe_Row, used - 1, allocator)
	if ae != nil {return false, .Out_Of_Memory}
	candidate.cells, ae = make([]Pipe_Cell, (used - 1) * columns, allocator)
	if ae != nil {return false, .Out_Of_Memory}
	candidate.aligns, ae = make([]Column_Align, columns, allocator)
	if ae != nil {return false, .Out_Of_Memory}
	if size.count > 0 {
		candidate.runs, ae = make([]Pipe_Run, size.count, allocator)
		if ae != nil {return false, .Out_Of_Memory}
	}
	w := Pipe_Output{runs = candidate.runs}
	if size.bytes > 0 {
		w.text, ae = make([]u8, size.bytes, allocator)
		if ae != nil {return false, .Out_Of_Memory}
		candidate.text = string(w.text)
	}
	delimiter := pipe_iterator(source, lines[1])
	for &align in candidate.aligns {
		at, _ := pipe_next(&delimiter)
		align, _ = pipe_alignment(source[at.lo:at.hi])
	}
	for &row, r in candidate.rows {
		i := r + int(r > 0)
		at := lines[i]
		row = {i, at, {r * columns, (r + 1) * columns}}
		it := pipe_iterator(source, at)
		for &cell in candidate.cells[row.cells[0]:row.cells[1]] {
			raw, ok := pipe_next(&it)
			if !ok {raw = {at.hi, at.hi}}
			cell = pipe_emit(&w, source, raw)
		}
	}
	out^ = candidate
	published = true
	return true, .None
}

pipe_table_destroy :: proc(t: ^Pipe_Table) {
	if t == nil || t.allocator.procedure == nil {return}
	delete(t.rows, t.allocator)
	delete(t.cells, t.allocator)
	delete(t.runs, t.allocator)
	delete(t.aligns, t.allocator)
	delete(t.text, t.allocator)
	t^ = {}
}

pipe_source_at :: proc(t: ^Pipe_Table, cell: int, text: int) -> (source: int, ok: bool) {
	if t == nil || cell < 0 || cell >= len(t.cells) {return}
	c := t.cells[cell]
	if text < c.text.lo || text > c.text.hi {return}
	if text == c.text.hi {return c.at.hi, true}
	lo, hi := c.runs[0], c.runs[1]
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if t.runs[mid].text.hi <= text {lo = mid + 1} else {hi = mid}
	}
	if lo == c.runs[1] {return}
	run := t.runs[lo]
	return run.source.lo + text - run.text.lo, true
}
