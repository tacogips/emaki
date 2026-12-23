package document_view

// Entry layout, checked arithmetic and lookup. Every decision that the Lean
// proofs describe (extend_extent, localize, decide_anchor_line) lives here as
// a small private procedure so the vector oracle can drive the real code.

import "core:slice"
import "core:unicode/utf8"
import "../stream"

// Checked arithmetic limit: every offset, line number and cardinality stays
// within the signed range so it can be narrowed to int after a bounds check.
LIMIT :: uint(max(int))

// Entry describes one stream entry in the committed generation. start..end is
// the content byte range in the joined text (the separator LF belongs to
// neither side). The entry owns `line_count` logical lines from first_line.
Entry :: struct {
	id:         u64,
	role:       stream.Role,
	streaming:  bool,
	start:      uint,
	end:        uint,
	first_line: uint,
	line_count: uint,
}

@(private)
Id_Ord :: struct {
	id:  u64,
	ord: uint,
}

@(private)
Extent :: struct {
	start, end, first, count: uint,
}

// extend_extent places the next entry after `cursor` bytes and `lines`
// cumulative lines. A separator LF precedes every entry but the first. Every
// sum is checked against limit - operand before it is formed.
@(private)
extend_extent :: proc(cursor, lines: uint, has_prev: bool, byte_len, lf_count, limit: uint) -> (e: Extent, ok: bool) {
	sep: uint = 1 if has_prev else 0
	if cursor > limit || sep > limit - cursor {
		return {}, false
	}
	start := cursor + sep
	if byte_len > limit - start {
		return {}, false
	}
	end := start + byte_len
	if limit == 0 || lf_count > limit - 1 {
		return {}, false
	}
	count := 1 + lf_count
	if lines > limit || count > limit - lines {
		return {}, false
	}
	return Extent{start, end, lines, count}, true
}

// line_in_entry is membership by guarded subtraction (line >= first first).
@(private)
line_in_entry :: proc(line, first, count: uint) -> bool {
	return line >= first && line - first < count
}

// localize converts an absolute [a, b) inside [start, end] to block-local
// offsets. ok only when start <= a <= b <= end.
@(private)
localize :: proc(a, b, start, end: uint) -> (la, lb: uint, ok: bool) {
	if !(start <= a && a <= b && b <= end) {
		return 0, 0, false
	}
	return a - start, b - start, true
}

Anchor_Kind :: enum u8 {
	Bottom,
	No_Lines,
	Entry,
	Absolute,
	Overflow,
}

// decide_anchor_line chooses the logical line to restore. A surviving entry
// contributes first + min(relative, count - 1); an absent one the original
// absolute line. Both clamp to the last document line.
@(private)
decide_anchor_line :: proc(bottom, has_entry: bool, first, count, rel, abs_line, doc_lines: uint) -> (line: uint, kind: Anchor_Kind) {
	if bottom {
		return 0, .Bottom
	}
	if doc_lines == 0 {
		return 0, .No_Lines
	}
	last := doc_lines - 1
	if has_entry && count > 0 {
		r := min(rel, count - 1)
		if r > max(uint) - first {
			return 0, .Overflow
		}
		return min(first + r, last), .Entry
	}
	return min(abs_line, last), .Absolute
}

// resolve_offset places a retained entry-local byte offset in the entry's
// content range [start, end]. A missing entry or an offset past its content has
// no position. It is never clamped. Scalar boundaries are the caller's check.
resolve_offset :: proc(found: bool, start, end, offset: uint) -> (at: uint, ok: bool) {
	if !found || end < start || offset > end - start {
		return 0, false
	}
	return start + offset, true
}

// resolve_selection keeps a directed selection only when both endpoints have a
// position. Otherwise it is the unanchored caret at zero.
resolve_selection :: proc(anchor: uint, anchored: bool, head: uint, headed: bool) -> (a, h: uint, kept: bool) {
	if !anchored || !headed {
		return 0, 0, false
	}
	return anchor, head, true
}

@(private)
is_boundary :: proc(text: string, off: uint) -> bool {
	if off > uint(len(text)) {
		return false
	}
	if off == uint(len(text)) {
		return true
	}
	return (text[int(off)] & 0xC0) != 0x80
}

@(private)
count_lf :: proc(s: string) -> uint {
	n: uint
	for i in 0 ..< len(s) {
		if s[i] == '\n' {
			n += 1
		}
	}
	return n
}

@(private)
role_valid :: proc(r: stream.Role) -> bool {
	return u8(r) <= u8(stream.Role.Assistant)
}

// entry_ordinal finds an entry by id. Dense generations index directly after
// a bounds check; sparse ones binary search the sorted (id, ordinal) array.
@(private)
entry_ordinal :: proc(g: ^Gen, id: u64) -> (ord: uint, ok: bool) {
	if g.dense {
		if id < u64(len(g.entries)) {
			return uint(id), true
		}
		return 0, false
	}
	lo, hi := 0, len(g.sorted)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if g.sorted[mid].id < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(g.sorted) && g.sorted[lo].id == id {
		return g.sorted[lo].ord, true
	}
	return 0, false
}

// entry_of_line finds the owning entry by upper bound on first_line.
@(private)
entry_of_line :: proc(g: ^Gen, line: uint) -> (ord: uint, ok: bool) {
	lo, hi := 0, len(g.entries)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if g.entries[mid].first_line <= line {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo == 0 {
		return 0, false
	}
	e := g.entries[lo - 1]
	if !line_in_entry(line, e.first_line, e.line_count) {
		return 0, false
	}
	return uint(lo - 1), true
}

// Feed abstracts the borrowed producer for one transaction.
@(private)
Feed :: struct {
	src:     ^stream.Stream,
	entries: []stream.Entry_View,
}

@(private)
feed_count :: proc(f: Feed) -> uint {
	if f.src != nil {
		return stream.stream_count(f.src)
	}
	return uint(len(f.entries))
}

@(private)
feed_at :: proc(f: Feed, i: uint) -> (stream.Entry_View, bool) {
	if f.src != nil {
		return stream.stream_entry_at(f.src, i)
	}
	if i < uint(len(f.entries)) {
		return f.entries[int(i)], true
	}
	return {}, false
}

// build_entries sizes and fills the entry table and the joined text in two
// passes. It returns Invalid_Utf8, Invalid_Data, Overflow or Out_Of_Memory
// and leaves g untouched except for fields it fully owns on success.
@(private)
build_entries :: proc(g: ^Gen, f: Feed, allocator: Allocator) -> (join: []u8, err: Error) {
	n := feed_count(f)
	if n > LIMIT / uint(size_of(Entry)) {
		return nil, .Overflow
	}
	entries, merr := make([]Entry, int(n), allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	g.entries = entries
	cursor, lines: uint
	dense := true
	for i in 0 ..< n {
		v, ok := feed_at(f, i)
		if !ok {
			return nil, .Invalid_Data
		}
		if !role_valid(v.role) {
			return nil, .Invalid_Data
		}
		if !utf8.valid_string(v.content) {
			return nil, .Invalid_Utf8
		}
		ext, eok := extend_extent(cursor, lines, i > 0, uint(len(v.content)), count_lf(v.content), LIMIT)
		if !eok {
			return nil, .Overflow
		}
		entries[int(i)] = Entry{v.id, v.role, v.streaming, ext.start, ext.end, ext.first, ext.count}
		cursor = ext.end
		lines = ext.first + ext.count
		if v.id != u64(i) {
			dense = false
		}
	}
	g.dense = dense
	if !dense {
		sorted, serr := make([]Id_Ord, int(n), allocator)
		if serr != nil {
			return nil, .Out_Of_Memory
		}
		g.sorted = sorted
		for i in 0 ..< int(n) {
			sorted[i] = Id_Ord{entries[i].id, uint(i)}
		}
		slice.sort_by(sorted, proc(a, b: Id_Ord) -> bool {return a.id < b.id})
		for i in 1 ..< len(sorted) {
			if sorted[i - 1].id == sorted[i].id {
				return nil, .Invalid_Data
			}
		}
	}
	if cursor > 0 {
		buf, jerr := make([]u8, int(cursor), allocator)
		if jerr != nil {
			return nil, .Out_Of_Memory
		}
		join = buf
		for i in 0 ..< n {
			v, ok := feed_at(f, i)
			e := entries[int(i)]
			if !ok || uint(len(v.content)) != e.end - e.start {
				delete(join, allocator)
				return nil, .Invalid_Data
			}
			if i > 0 {
				join[int(e.start) - 1] = '\n'
			}
			copy(join[int(e.start):int(e.end)], v.content)
		}
	}
	// cursor is zero only for at most one empty entry: any later entry adds a
	// separator, so the join is nil exactly when the text is empty.
	return join, .None
}
