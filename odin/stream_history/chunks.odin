// Package emaki_stream_history keeps a read-only streamed history cut into
// bounded chunks, the selection over it and the copy of that selection. It is
// portable: no font, no window and no native binding. See
// docs/migration/emaki-stream-history.md and proofs/History.lean.
package emaki_stream_history

import "core:unicode/utf8"

CHUNK_BYTES :: 4096
CHUNK_LINES :: 32
CUT_WINDOW :: 256
TAB_COLUMNS :: 4

// entry is the index in the stream, byte an offset into its content.
Pos :: struct {
	entry, byte: int,
}

// Source bytes [start, end) of one entry. The next chunk starts at next: past the
// closing break, or at end when the cut is inside a hard line.
Chunk :: struct {
	entry, start, end, next: int,
	lines:                   int, // hard lines, at least 1
	column:                  u8, // tab column of start, modulo TAB_COLUMNS
	open:                    bool, // the last chunk of its entry; the only one that can change
	gen:                     u32, // equals Index.gen when height is measured
	height:                  f64, // measured, or an estimate
}

// 2 for CRLF, 1 for CR or LF, otherwise 0.
break_len :: proc(content: string, i: int) -> int {
	if i < 0 || i >= len(content) {return 0}
	if content[i] == '\r' {return 2 if i + 1 < len(content) && content[i + 1] == '\n' else 1}
	return 1 if content[i] == '\n' else 0
}

pos_less :: proc(a, b: Pos) -> bool {
	return a.entry < b.entry || a.entry == b.entry && a.byte < b.byte
}

// The first break at or after at, or len(content). It reads no further than
// limit, and then reports len(content) only if the content ends there.
@(private)
line_end :: proc(content: string, at, limit: int) -> (end: int, found: bool) {
	stop := min(len(content), limit)
	for i := at; i < stop; i += 1 {
		if content[i] == '\n' || content[i] == '\r' {return i, true}
	}
	if stop == len(content) {return stop, true}
	return stop, false
}

// Cuts the chunk that begins at start. It reads at most CHUNK_BYTES + UTF_MAX
// bytes past start. entry, gen and height stay zero.
split :: proc(content: string, start: int, column: u8) -> Chunk {
	c := Chunk{start = start, column = column}
	limit := start + CHUNK_BYTES
	at := start
	closed_end, closed_next := start, start
	for {
		end, found := line_end(content, at, limit + 1)
		if !found || end > limit {
			// The line does not fit with the lines before it.
			if c.lines > 0 {
				c.end, c.next = closed_end, closed_next
				return c
			}
			cut := cut_line(content, start)
			c.end, c.next, c.lines = cut, cut, 1
			return c
		}
		c.lines += 1
		if end == len(content) {
			c.end, c.next, c.open = end, end, true
			return c
		}
		n := break_len(content, end)
		closed_end, closed_next = end, end + n
		// A lone CR that ends the content may still get its LF.
		if content[end] == '\r' && end + 1 == len(content) {
			c.lines += 1
			c.end, c.next, c.open = len(content), len(content), true
			return c
		}
		if c.lines == CHUNK_LINES {
			c.end, c.next = closed_end, closed_next
			return c
		}
		at = closed_next
	}
}

// The cut inside a hard line longer than CHUNK_BYTES that starts at start: after
// the last space of the final CUT_WINDOW bytes, else at the last cluster
// boundary, else at the last scalar boundary.
@(private)
cut_line :: proc(content: string, start: int) -> int {
	limit := start + CHUNK_BYTES
	window := min(len(content), limit + utf8.UTF_MAX)
	for window < len(content) && window > start && !utf8.rune_start(content[window]) {window -= 1}
	it := utf8.decode_grapheme_iterator_make(content[start:window])
	boundary, space := start, start
	for cluster, info in utf8.decode_grapheme_iterate(&it) {
		b := start + info.byte_index + len(cluster)
		if b > limit || b >= window {break}
		boundary = b
		if content[b - 1] == ' ' && b - 1 >= limit - CUT_WINDOW {space = b}
	}
	if space > start {return space}
	if boundary > start {return boundary}
	// One cluster longer than a chunk.
	n := limit
	for n > start + 1 && !utf8.rune_start(content[n]) {n -= 1}
	return n
}

// The tab column, modulo TAB_COLUMNS, after content[from:to] starting at column.
@(private)
advance_column :: proc(content: string, from, to: int, column: u8) -> u8 {
	at := int(column)
	for r in content[from:to] {
		if r == '\t' {
			at += TAB_COLUMNS - at % TAB_COLUMNS
		} else {
			at += 1
		}
	}
	return u8(at % TAB_COLUMNS)
}

// The column of the chunk that follows c.
@(private)
next_column :: proc(content: string, c: Chunk) -> u8 {
	// Only a cut inside a hard line carries the column on.
	if c.next != c.end || c.lines != 1 {return 0}
	return advance_column(content, c.start, c.end, c.column)
}

// The hard line of chunk c that starts at at: its end, the start of the next one
// and whether it is the last of the chunk.
next_line :: proc(content: string, c: Chunk, at: int) -> (end, next: int, last: bool) {
	end = at
	for end < c.end && end < len(content) && break_len(content, end) == 0 {end += 1}
	if end >= c.end {return c.end, c.next, true}
	return end, end + break_len(content, end), false
}
