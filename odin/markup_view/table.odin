package markup_view

import "core:math"
import "../markup"

// The parser emits a table row as one paragraph and drops its columns. They are
// recovered from the retained source bytes of the block. A row whose cooked separators
// do not match its source pipes keeps its text and is not aligned.

@(private)
Source_Row :: struct {
	line, lo, hi: int, // pipe to pipe in the source
}

@(private)
is_space :: proc(c: u8) -> bool {return c == ' ' || c == '\t' || c == '\r'}

// A block is a row when its source starts with a pipe that no run shows.
@(private)
table_row :: proc(src: string, b: markup.Block) -> (row: Source_Row, ok: bool) {
	if (b.kind != .Paragraph && b.kind != .Quote) || b.footnote != "" || len(b.runs) == 0 {return}
	i, end := b.at.bytes.lo, b.at.bytes.hi
	for i < end && (is_space(src[i]) || src[i] == '>') {i += 1}
	for end > i && is_space(src[end - 1]) {end -= 1}
	if end - i < 3 || src[i] != '|' || src[end - 1] != '|' || b.runs[0].at.bytes.lo <= i {return}
	return {b.at.line, i, end}, true
}

// The end of the raw cell starting at i: the next pipe outside escapes and code spans.
@(private)
raw_cell :: proc(src: string, from, hi: int) -> int {
	i := from
	for i < hi {
		switch src[i] {
		case '|':
			return i
		case '\\':
			i += 2
		case '`':
			run := i
			for run < hi && src[run] == '`' {run += 1}
			n, j := run - i, run
			for j < hi {
				k := j
				for k < hi && src[k] == '`' {k += 1}
				if k - j == n {break}
				j = max(k, j + 1)
			}
			i = j + n
		case:
			i += 1
		}
	}
	return hi
}

@(private)
delimiter_align :: proc(s: string) -> (align: Align, ok: bool) {
	lo, hi := 0, len(s)
	for lo < hi && is_space(s[lo]) {lo += 1}
	for hi > lo && is_space(s[hi - 1]) {hi -= 1}
	left := hi > lo && s[lo] == ':'
	if left {lo += 1}
	right := hi > lo && s[hi - 1] == ':'
	if right {hi -= 1}
	if hi <= lo {return}
	for c in transmute([]u8)s[lo:hi] {
		if c != '-' {return}
	}
	return (.Center if left else .Right) if right else .Left, true
}

// Reads the source line after `row` and returns its end if it is a delimiter, else -1. As in
// the parser a delimiter may have fewer or more cells than the row.
@(private)
read_delimiter :: proc(b: ^Builder, src: string, row: Source_Row, depth: int) -> (end: int) {
	lo := row.hi
	for lo < len(src) && src[lo] != '\n' {lo += 1}
	lo += 1
	if lo >= len(src) {return -1}
	hi := lo
	for hi < len(src) && src[hi] != '\n' {hi += 1}
	quotes := 0
	for lo < hi && (is_space(src[lo]) || src[lo] == '>') {
		if src[lo] == '>' {quotes += 1}
		lo += 1
	}
	for hi > lo && is_space(src[hi - 1]) {hi -= 1}
	// The parser's rule: a delimiter belongs to the quote depth of its row.
	if quotes != depth || hi - lo < 3 || src[lo] != '|' || src[hi - 1] != '|' {return -1}
	first := len(b.v.aligns)
	for i := lo + 1; i < hi; {
		j := i
		for j < hi && src[j] != '|' {j += 1}
		align, ok := delimiter_align(src[i:j])
		if !ok {
			resize(&b.v.aligns, first)
			return -1
		}
		add(b, &b.v.aligns, align)
		i = j + 1
	}
	b.align = {first, len(b.v.aligns)}
	return hi
}

@(private)
begin_row :: proc(b: ^Builder, src: string, sr: Source_Row, block: markup.Block, joined: bool) {
	count, skipped := 0, 0
	for i := sr.lo + 1; i < sr.hi; {
		j := raw_cell(src, i, sr.hi)
		blank := true
		for c in transmute([]u8)src[i:min(j, sr.hi)] {
			if !is_space(c) {blank = false}
		}
		if blank && skipped == count {skipped += 1}
		count += 1
		i = j + 1
	}
	v := b.v
	if !joined {
		b.align = {}
		add(b, &v.tables, Table{rows = {len(v.rows), len(v.rows)}})
	}
	// Several delimiter lines may follow. The last one decides, as in jotdown.
	last, next := sr, sr.line + 1
	for {
		hi := read_delimiter(b, src, last, block.quote_depth)
		if hi < 0 {break}
		last.hi = hi
		next += 1
	}
	put_quote(b, block.quote_depth)
	base := uint(len(v.buf))
	emit_runs(b, block)
	if b.err != .None {return}

	first := len(v.cells)
	at, run := 0, 0
	for {
		end := at
		for ; end < len(block.text); end += 1 {
			for run + 1 < len(block.runs) && block.runs[run].text.hi <= end {run += 1}
			if .Code in block.runs[run].style {continue} // a code span may contain the separator
			if len(block.text) - end >= len(SEPARATOR) && block.text[end:end + len(SEPARATOR)] == SEPARATOR {break}
		}
		add(b, &v.cells, Cell{base + uint(at), base + uint(end)})
		if end == len(block.text) || b.err != .None {break}
		at = end + len(SEPARATOR)
	}
	if len(v.cells) - first != count - skipped {resize(&v.cells, first)}
	table := &v.tables[len(v.tables) - 1]
	add(b, &v.rows, Row{line = b.line, from = b.start, table = len(v.tables) - 1, cells = {first, len(v.cells)}, aligns = b.align, skipped = skipped})
	table.rows[1] = len(v.rows)
	if len(v.cells) > first {table.columns = max(table.columns, count)}
	b.open, b.next, b.quote = true, next, block.quote_depth
}

// ---------------------------------------------------------------------------
// Column geometry

// Column arithmetic uses whole 1/64 point units. See proofs/MarkupView.lean.
UNIT :: 64

units :: proc(points: f32) -> i64 {
	return i64(math.ceil(f64(points) * UNIT))
}

// Free space on both sides of a cell of `width` units in a column of `column` units.
cell_pads :: proc(align: Align, column, width: i64) -> (before, after: i64) {
	slack := max(column - width, 0)
	switch align {
	case .Left: before = 0
	case .Center: before = slack / 2
	case .Right: before = slack
	}
	return before, slack - before
}

// Space `at` of the document text grows by `width` points.
Pad :: struct {
	at:    uint,
	width: f32,
}

Row_Fit :: struct {
	lead: f32, // moves the whole row right, used when no space precedes the first cell
	pads: [2]int, // range of the caller's pad list, ascending by `at`
}

// Computes the pads that line up every column of one table. widths holds the measured
// width of each cell of the table's rows in View order, gap the width of a separator.
// Returns false, and writes nothing useful, when the aligned table is wider than `pane`
// or an input is not finite. The rows then keep their natural layout.
fit_table :: proc(v: ^View, table: int, widths: []f32, gap, pane: f32, columns: []i64, fits: []Row_Fit, pads: ^[dynamic]Pad) -> (ok: bool) {
	if v == nil || !v.ready || table < 0 || table >= len(v.tables) {return}
	t := v.tables[table]
	rows := v.rows[t.rows[0]:t.rows[1]]
	if len(columns) < t.columns || len(fits) < len(rows) || !(gap >= 0) || !(pane > 0) || gap > pane {return}
	for &c in columns {c = 0}
	n := 0
	for row in rows {
		for i in 0 ..< row.cells[1] - row.cells[0] {
			if n >= len(widths) || !(widths[n] >= 0) || widths[n] > pane {return}
			c := &columns[row.skipped + i]
			c^ = max(c^, units(widths[n]))
			n += 1
		}
	}
	if n != len(widths) {return}
	sep := units(gap)
	total := sep * i64(max(t.columns - 1, 0))
	for c in columns[:t.columns] {total += c}
	if f64(total) > f64(pane) * UNIT {return}
	n = 0
	for row, r in rows {
		cells := v.cells[row.cells[0]:row.cells[1]]
		first := len(pads)
		lead: i64
		for c in columns[:row.skipped] {lead += c + sep}
		if len(cells) == 0 {lead = 0}
		for cell, i in cells {
			column := row.skipped + i
			align := Align.Left
			if column < row.aligns[1] - row.aligns[0] {align = v.aligns[row.aligns[0] + column]}
			before, after := cell_pads(align, columns[column], units(widths[n]))
			n += 1
			if i == 0 {
				before += lead
				lead = 0
				if cell.from == row.from {
					lead, before = before, 0
				}
			}
			if before > 0 && !put_pad(pads, cell.from - 1, before) {return}
			if after > 0 && i + 1 < len(cells) && !put_pad(pads, cell.to, after) {return}
		}
		fits[r] = {f32(f64(lead) / UNIT), {first, len(pads)}}
	}
	return true
}

@(private)
put_pad :: proc(pads: ^[dynamic]Pad, at: uint, width: i64) -> bool {
	_, err := append(pads, Pad{at, f32(f64(width) / UNIT)})
	return err == nil
}
