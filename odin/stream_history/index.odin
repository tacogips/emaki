package emaki_stream_history

import "base:runtime"
import "../stream"

// A scroll measures at most this many source bytes; beyond it the step uses
// estimates.
SCROLL_BYTES :: 16384

Error :: enum u8 {
	None,
	Invalid,
	Out_Of_Memory,
}

// The byte at the top edge and its distance below the top of its row.
Anchor :: struct {
	valid: bool,
	pos:   Pos,
	inset: f64,
}

// Work counters: source bytes scanned, source bytes measured, chunks walked.
Work :: struct {
	scanned, measured, visited: u64,
}

// Answers for one chunk, in points from its top. Borrowed for one call.
Geometry :: struct {
	user:    rawptr,
	measure: proc(user: rawptr, chunk: int) -> (height: f64, ok: bool),
	row_at:  proc(user: rawptr, chunk: int, y: f64) -> (start: Pos, top, height: f64, ok: bool),
	row_of:  proc(user: rawptr, chunk: int, pos: Pos) -> (top, height: f64, ok: bool),
}

// lifetime: the owner calls index_destroy. allocator outlives the index. No text
// is kept.
Index :: struct {
	allocator:      runtime.Allocator,
	chunks:         [dynamic]Chunk, // ordered by (entry, start)
	entries:        int,
	gen:            u32,
	row:            f64, // height of one row, for estimates
	total:          f64, // sum of all heights
	view:           int, // the chunk that holds scroll_y
	view_top:       f64, // sum of the heights before view
	scroll_y:       f64,
	history_height: f64,
	anchor:         Anchor,
	work:           Work,
}

index_init :: proc(ix: ^Index, allocator: runtime.Allocator) {
	ix^ = {}
	ix.allocator = allocator
	ix.chunks = make([dynamic]Chunk, allocator)
	ix.gen = 1
	ix.row = 1
}

index_destroy :: proc(ix: ^Index) {
	delete(ix.chunks)
	ix^ = {}
}

// Another history: forget the chunks and the offset.
index_clear :: proc(ix: ^Index) {
	clear(&ix.chunks)
	ix.entries = 0
	ix.total, ix.view_top, ix.scroll_y = 0, 0, 0
	ix.view = 0
	ix.anchor = {}
}

// Another width or font: old heights become estimates.
index_restyle :: proc(ix: ^Index, row: f64) {
	ix.gen += 1
	// 0 marks a chunk that was never measured.
	if ix.gen == 0 {ix.gen = 1}
	ix.row = max(row, 0)
}

// Every height change goes through here.
@(private)
set_height :: proc(ix: ^Index, i: int, height: f64) {
	delta := height - ix.chunks[i].height
	ix.chunks[i].height = height
	ix.total += delta
	if i < ix.view {ix.view_top += delta}
}

// Inserts chunk at p. The capacity is already reserved.
@(private)
insert_chunk :: proc(ix: ^Index, p: int, c: Chunk) {
	old := len(ix.chunks)
	before := p <= ix.view && ix.view < old
	height := c.height
	added := c
	added.height = 0
	inject_at(&ix.chunks, p, added)
	if before {ix.view += 1}
	set_height(ix, p, height)
}

// The first chunk of entry, or the place where it would be.
@(private)
entry_first :: proc(ix: ^Index, entry: int) -> int {
	lo, hi := 0, len(ix.chunks)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if ix.chunks[mid].entry < entry {lo = mid + 1} else {hi = mid}
	}
	return lo
}

// Splits entry again from the start of its open chunk. Complete or unchanged.
@(private)
sync_entry :: proc(ix: ^Index, s: ^stream.Stream, entry: int) -> Error {
	view, found := stream.stream_entry_at(s, uint(entry))
	if !found {return .Invalid}
	content := view.content
	end := entry_first(ix, entry + 1)
	begin := entry_first(ix, entry)
	old := end - 1 if end > begin else -1
	start, column := 0, u8(0)
	if old >= 0 {
		c := ix.chunks[old]
		start, column = c.start, c.column
		if c.end == len(content) {return .None}
		if start > len(content) {return .Invalid}
	}
	first := split(content, start, column)
	ix.work.scanned += u64(max(first.end, first.next) - start)
	rest := make([dynamic]Chunk, ix.allocator)
	defer delete(rest)
	last := first
	for !last.open {
		c := split(content, last.next, next_column(content, last))
		ix.work.scanned += u64(max(c.end, c.next) - c.start)
		if _, err := append(&rest, c); err != nil {return .Out_Of_Memory}
		last = c
	}
	added := len(rest) + (0 if old >= 0 else 1)
	if added > 0 && reserve(&ix.chunks, len(ix.chunks) + added) != nil {return .Out_Of_Memory}
	// Nothing below can fail.
	first.entry = entry
	first.height = f64(first.lines) * ix.row
	at := end
	if old >= 0 {
		height := first.height
		first.height = ix.chunks[old].height
		ix.chunks[old] = first
		set_height(ix, old, height)
	} else {
		insert_chunk(ix, at, first)
		at += 1
	}
	for c in rest {
		added_chunk := c
		added_chunk.entry = entry
		added_chunk.height = f64(c.lines) * ix.row
		insert_chunk(ix, at, added_chunk)
		at += 1
	}
	return .None
}

// Brings the chunks up to the stream: the new entries and the dirty ids, or
// every entry when all. A refusal keeps the entries already done, and the same
// call finishes the rest.
index_sync :: proc(ix: ^Index, s: ^stream.Stream, dirty: []u64, all: bool) -> Error {
	if ix == nil || s == nil {return .Invalid}
	count := int(stream.stream_count(s))
	// A stream never drops an entry; this one is another history.
	if count < ix.entries {index_clear(ix)}
	if all {
		for i in 0 ..< ix.entries {sync_entry(ix, s, i) or_return}
	} else {
		for id in dirty {
			if id < u64(ix.entries) {sync_entry(ix, s, int(id)) or_return}
		}
	}
	for i in ix.entries ..< count {
		sync_entry(ix, s, i) or_return
		ix.entries = i + 1
	}
	return .None
}

// The chunk that holds pos, or -1. A shared edge belongs to the later chunk.
index_find :: proc(ix: ^Index, pos: Pos) -> int {
	lo, hi := 0, len(ix.chunks)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		c := ix.chunks[mid]
		if pos_less(pos, {c.entry, c.start}) {hi = mid} else {lo = mid + 1}
	}
	if lo == 0 || ix.chunks[lo - 1].entry != pos.entry {return -1}
	return lo - 1
}

// The height above chunk.
index_top :: proc(ix: ^Index, chunk: int) -> f64 {
	top := ix.view_top
	for i := ix.view; i < chunk && i < len(ix.chunks); i += 1 {top += ix.chunks[i].height}
	for i := ix.view - 1; i >= chunk && i >= 0; i -= 1 {top -= ix.chunks[i].height}
	return top
}

index_limit :: proc(ix: ^Index) -> f64 {
	return max(0, ix.total - ix.history_height)
}

index_at_end :: proc(ix: ^Index) -> bool {
	return ix.scroll_y >= index_limit(ix) - 1e-6
}

@(private)
measure_chunk :: proc(ix: ^Index, g: Geometry, i: int) -> bool {
	ix.work.visited += 1
	if ix.chunks[i].gen == ix.gen {return true}
	height := g.measure(g.user, i) or_return
	c := &ix.chunks[i]
	set_height(ix, i, height)
	c.gen = ix.gen
	ix.work.measured += u64(c.end - c.start)
	return true
}

// Measures back from the last chunk until the pane is filled. first is the
// earliest chunk reached and filled their height.
@(private)
measure_tail :: proc(ix: ^Index, g: Geometry) -> (first: int, filled: f64, ok: bool) {
	i := len(ix.chunks)
	for i > 0 && (i == len(ix.chunks) || filled < ix.history_height) {
		i -= 1
		measure_chunk(ix, g, i) or_return
		filled += ix.chunks[i].height
	}
	return i, filled, true
}

// The anchor of offset = limit. It measures the tail and moves nothing.
index_measure_end :: proc(ix: ^Index, g: Geometry) -> (end: Anchor, ok: bool) {
	if len(ix.chunks) == 0 {return {}, true}
	first, filled := measure_tail(ix, g) or_return
	y := max(0, filled - ix.history_height)
	i := first
	for i < len(ix.chunks) - 1 && y >= ix.chunks[i].height {
		y -= ix.chunks[i].height
		i += 1
	}
	start, top, _ := g.row_at(g.user, i, y) or_return
	return Anchor{true, start, y - top}, true
}

// Moves view to the chunk that holds scroll_y.
@(private)
seek_view :: proc(ix: ^Index) {
	n := len(ix.chunks)
	if n == 0 {
		ix.view, ix.view_top = 0, 0
		return
	}
	ix.view = clamp(ix.view, 0, n - 1)
	for ix.view > 0 && ix.view_top > ix.scroll_y {
		ix.view -= 1
		ix.view_top -= ix.chunks[ix.view].height
		ix.work.visited += 1
	}
	for ix.view < n - 1 && ix.view_top + ix.chunks[ix.view].height <= ix.scroll_y {
		ix.view_top += ix.chunks[ix.view].height
		ix.view += 1
		ix.work.visited += 1
	}
	if ix.view == 0 {ix.view_top = 0}
}

// Clamps and moves. It measures nothing and cannot fail.
index_seek :: proc(ix: ^Index, offset: f64) {
	clamped := clamp(offset, 0, index_limit(ix))
	if clamped != ix.scroll_y {ix.anchor = {}}
	ix.scroll_y = clamped
	seek_view(ix)
}

// The anchor of the current offset. An older anchor that names a byte of the
// same row keeps that byte.
@(private)
take_anchor :: proc(ix: ^Index, g: Geometry, older: Anchor) -> bool {
	if len(ix.chunks) == 0 {
		ix.anchor = {}
		return true
	}
	measure_chunk(ix, g, ix.view) or_return
	y := ix.scroll_y - ix.view_top
	start, top, _ := g.row_at(g.user, ix.view, y) or_return
	pos := start
	if older.valid && index_find(ix, older.pos) == ix.view {
		old_top, _ := g.row_of(g.user, ix.view, older.pos) or_return
		if old_top == top {pos = older.pos}
	}
	ix.anchor = {true, pos, y - top}
	return true
}

// Measures forward from view until the pane below offset is filled. A content
// that ends first moves offset back to the limit.
@(private)
fill_pane :: proc(ix: ^Index, g: Geometry, offset: f64) -> (result: f64, ok: bool) {
	n := len(ix.chunks)
	below := ix.view_top - offset
	i := ix.view
	for i < n && below < ix.history_height {
		measure_chunk(ix, g, i) or_return
		below += ix.chunks[i].height
		i += 1
	}
	if i == n && below < ix.history_height {
		measure_tail(ix, g) or_return
		return min(offset, index_limit(ix)), true
	}
	return offset, true
}

// For a view that does not follow: puts the anchored byte back at the top and
// measures what the pane shows. A refusal keeps the offset and the anchor.
index_settle :: proc(ix: ^Index, g: Geometry) -> bool {
	if len(ix.chunks) == 0 {
		ix.scroll_y, ix.view, ix.view_top = 0, 0, 0
		ix.anchor = {}
		return true
	}
	older := ix.anchor
	total, offset := ix.total, ix.scroll_y
	seek_view(ix)
	if older.valid {
		c := index_find(ix, older.pos)
		if c >= 0 {
			measure_chunk(ix, g, c) or_return
			top, height := g.row_of(g.user, c, older.pos) or_return
			above := index_top(ix, c)
			ix.view, ix.view_top = c, above
			offset = above + top + clamp(older.inset, 0, height)
		}
	}
	// The chunk that holds the offset is measured before the pane is filled.
	offset = fill_pane(ix, g, offset) or_return
	moved := offset != ix.scroll_y
	ix.scroll_y = clamp(offset, 0, index_limit(ix))
	seek_view(ix)
	if moved || total != ix.total || !older.valid {
		take_anchor(ix, g, older) or_return
	}
	return true
}

// delta is added to the offset. Chunks are measured before the view steps over
// them, so the content does not jump.
index_scroll :: proc(ix: ^Index, g: Geometry, delta: f64) -> (changed, ok: bool) {
	n := len(ix.chunks)
	if n == 0 {return false, true}
	seek_view(ix)
	old := ix.scroll_y
	measure_chunk(ix, g, ix.view) or_return
	local := old - ix.view_top + delta
	before := ix.work.measured
	exact := true
	for ix.view > 0 && local < 0 {
		i := ix.view - 1
		exact = ix.work.measured - before < SCROLL_BYTES
		if exact {measure_chunk(ix, g, i) or_return}
		ix.view = i
		ix.view_top -= ix.chunks[i].height
		local += ix.chunks[i].height
	}
	for ix.view < n - 1 && local >= ix.chunks[ix.view].height {
		local -= ix.chunks[ix.view].height
		ix.view_top += ix.chunks[ix.view].height
		ix.view += 1
		exact = ix.work.measured - before < SCROLL_BYTES
		if exact {measure_chunk(ix, g, ix.view) or_return}
	}
	if !exact {
		estimate := ix.chunks[ix.view].height
		measure_chunk(ix, g, ix.view) or_return
		if estimate > 0 {local *= ix.chunks[ix.view].height / estimate}
	}
	offset := max(0, ix.view_top + local)
	offset = fill_pane(ix, g, offset) or_return
	ix.scroll_y = clamp(offset, 0, index_limit(ix))
	seek_view(ix)
	if ix.scroll_y == old {return false, true}
	take_anchor(ix, g, {}) or_return
	return true, true
}

// Scrolls as little as needed to show the row of pos.
index_reveal :: proc(ix: ^Index, g: Geometry, pos: Pos) -> (changed, ok: bool) {
	c := index_find(ix, pos)
	if c < 0 {return false, true}
	seek_view(ix)
	old := ix.scroll_y
	measure_chunk(ix, g, c) or_return
	top, height := g.row_of(g.user, c, pos) or_return
	// Exact heights above the row, as far as a pane can show.
	filled := top + height
	for i := c - 1; i >= 0 && filled < ix.history_height; i -= 1 {
		measure_chunk(ix, g, i) or_return
		filled += ix.chunks[i].height
	}
	y := index_top(ix, c) + top
	offset := old
	if y < offset {
		offset = y
	} else if y + height > offset + ix.history_height {
		offset = y + height - ix.history_height
	}
	if offset == old {return false, true}
	ix.view, ix.view_top = c, index_top(ix, c)
	offset = max(0, offset)
	// The chunk that holds the new offset, before the pane below it is filled.
	ix.scroll_y = offset
	seek_view(ix)
	offset = fill_pane(ix, g, offset) or_return
	ix.scroll_y = clamp(offset, 0, index_limit(ix))
	seek_view(ix)
	take_anchor(ix, g, {}) or_return
	return ix.scroll_y != old, true
}
