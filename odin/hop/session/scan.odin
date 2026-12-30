package emaki_hop_session

// Target enumeration over scalar text with exact byte mapping.
//
// One synchronous pass over a borrowed odin/document. For each row in the clamped
// half-open interval the row text is decoded once in source order. Each scalar
// records its starting byte index and an independent scalar ordinal; the absolute
// offset is document_line_range(row).from + index. Candidates are ranked nearest
// first with a bounded max-heap of MAX_TARGETS entries, then heap-sorted in place.

import "core:unicode/utf8"
import "../../document"
import "../../vim"

Kind :: enum u8 {
	Word,
	Line,
	Char,
}

// A ranked target. `byte` is the exact source offset (a scalar boundary or EOF),
// `row` the zero-based row and `col` the scalar column in that row.
Target :: struct {
	byte: uint,
	row:  uint,
	col:  uint,
	x:    f32, // caret x from the content origin, as measured by Filter.anchor (else 0)
}

// Optional host visibility test, called per scanned row. `begin_row` receives the
// ORIGINAL row text (a trailing CR of a CRLF row included) and whether an LF
// follows; it returns false to skip the row. `anchor` is asked for the local byte
// offset of every candidate before ranking; it returns the measured caret x and
// whether the anchor is visible. `end_row` always pairs a begin_row that returned
// true. Predecessor context for Word is evaluated regardless of visibility.
Filter :: struct {
	user:      rawptr,
	begin_row: proc(user: rawptr, row: uint, line_from: uint, line: string, has_lf: bool) -> bool,
	anchor:    proc(user: rawptr, local: int) -> (x: f32, visible: bool),
	end_row:   proc(user: rawptr),
}

// What to scan. `head` is clamped to a scalar boundary. Rows are [row_from, row_to)
// clamped to the line count; reversed or empty intervals yield nothing.
Scan :: struct {
	head:            uint,
	row_from:        uint,
	row_to:          uint,
	cursor_row_only: bool, // intersect the interval with the head's row
	filter:          Filter,
}

@(private)
Rank_Ctx :: struct {
	head: uint,
	hrow: uint,
	hcol: uint,
}

@(private)
abs_diff :: proc(a, b: uint) -> uint {
	return a - b if a >= b else b - a
}

// Strict ranking order: row distance, scalar-column distance, forward before
// backward, increasing byte offset.
@(private)
target_less :: proc(c: Rank_Ctx, a, b: Target) -> bool {
	ar, br := abs_diff(a.row, c.hrow), abs_diff(b.row, c.hrow)
	if ar != br {
		return ar < br
	}
	ac, bc := abs_diff(a.col, c.hcol), abs_diff(b.col, c.hcol)
	if ac != bc {
		return ac < bc
	}
	ab, bb := a.byte < c.head, b.byte < c.head
	if ab != bb {
		return !ab
	}
	return a.byte < b.byte
}

@(private)
sift_up :: proc(h: []Target, c: Rank_Ctx, start: int) {
	i := start
	for i > 0 {
		p := (i - 1) / 2
		if target_less(c, h[p], h[i]) { // max-heap: a worse child rises
			h[p], h[i] = h[i], h[p]
			i = p
		} else {
			break
		}
	}
}

@(private)
sift_down :: proc(h: []Target, c: Rank_Ctx, start, n: int) {
	i := start
	for {
		l := 2 * i + 1
		if l >= n {
			break
		}
		w := l
		if l + 1 < n && target_less(c, h[l], h[l + 1]) {
			w = l + 1
		}
		if target_less(c, h[i], h[w]) {
			h[i], h[w] = h[w], h[i]
			i = w
		} else {
			break
		}
	}
}

@(private)
Collector :: struct {
	out: ^[dynamic]Target,
	ctx: Rank_Ctx,
	err: Error,
}

// Offers one candidate to the bounded heap. Keeps the best MAX_TARGETS.
@(private)
offer :: proc(col: ^Collector, t: Target) {
	if col.err != .None {
		return
	}
	if len(col.out^) < MAX_TARGETS {
		if _, aerr := append(col.out, t); aerr != nil {
			col.err = .Allocation
			return
		}
		sift_up(col.out^[:], col.ctx, len(col.out^) - 1)
		return
	}
	h := col.out^[:]
	if target_less(col.ctx, t, h[0]) {
		h[0] = t
		sift_down(h, col.ctx, 0, len(h))
	}
}

// Replaces `out` with the ranked targets (nearest first). On error `out` is cleared.
scan_targets :: proc(
	out: ^[dynamic]Target,
	doc: ^document.Document,
	sc: Scan,
	kind: Kind,
	query: rune,
) -> (
	err: Error,
) {
	if out == nil || doc == nil || !doc.ready {
		if out != nil {
			clear(out)
		}
		return .Bad_Input
	}
	clear(out)
	defer if err != .None {
		clear(out)
	}
	total := document.document_line_count(doc)
	from := min(sc.row_from, total)
	to := min(sc.row_to, total)
	head := document.document_clamp_char_boundary(doc, sc.head)
	hrow, hcol := document.document_offset_to_line_col(doc, head)
	if sc.cursor_row_only {
		from = max(from, hrow)
		to = min(to, hrow + 1)
	}
	if to <= from {
		return .None
	}
	col := Collector {
		out = out,
		ctx = Rank_Ctx{head = head, hrow = hrow, hcol = hcol},
	}
	f := sc.filter
	for row in from ..< to {
		rng := document.document_line_range(doc, row)
		line := document.document_line_text(doc, row)
		has_lf := row + 1 < total
		if f.begin_row != nil && !f.begin_row(f.user, row, rng.from, line, has_lf) {
			continue
		}
		content := line
		if has_lf && len(content) > 0 && content[len(content) - 1] == '\r' {
			content = content[:len(content) - 1]
		}
		scan_row(&col, f, kind, query, row, rng.from, content)
		if f.end_row != nil {
			f.end_row(f.user)
		}
		if col.err != .None {
			return col.err
		}
	}
	// Heap-sort in place into ascending (nearest first) order.
	h := out^[:]
	for end := len(h) - 1; end > 0; end -= 1 {
		h[0], h[end] = h[end], h[0]
		sift_down(h, col.ctx, 0, end)
	}
	return .None
}

@(private)
candidate :: proc(col: ^Collector, f: Filter, row, from: uint, idx: int, ordinal: uint) {
	off := from + uint(idx)
	if off == col.ctx.head {
		return
	}
	x := f32(0)
	if f.anchor != nil {
		ax, visible := f.anchor(f.user, idx)
		if !visible {
			return
		}
		x = ax
	}
	offer(col, Target{byte = off, row = row, col = ordinal, x = x})
}

@(private)
scan_row :: proc(col: ^Collector, f: Filter, kind: Kind, query: rune, row, from: uint, content: string) {
	switch kind {
	case .Line:
		idx := 0
		ordinal := uint(0)
		found := false
		for idx < len(content) {
			r, w := utf8.decode_rune_in_string(content[idx:])
			if !vim.is_white_space(r) {
				found = true
				break
			}
			idx += w
			ordinal += 1
		}
		if !found {
			idx = 0
			ordinal = 0
		}
		candidate(col, f, row, from, idx, ordinal)
	case .Word:
		prev := false
		idx := 0
		ordinal := uint(0)
		for idx < len(content) {
			r, w := utf8.decode_rune_in_string(content[idx:])
			is_word := vim.is_word_char(r)
			if is_word && !prev {
				candidate(col, f, row, from, idx, ordinal)
			}
			prev = is_word
			idx += w
			ordinal += 1
		}
	case .Char:
		if !valid_scalar(query) {
			return
		}
		idx := 0
		ordinal := uint(0)
		for idx < len(content) {
			r, w := utf8.decode_rune_in_string(content[idx:])
			if char_matches(query, r) {
				candidate(col, f, row, from, idx, ordinal)
			}
			idx += w
			ordinal += 1
		}
	}
}

// Exact match, plus uppercase ASCII for a lowercase ASCII query (smart case).
char_matches :: proc(query, r: rune) -> bool {
	if r == query {
		return true
	}
	return query >= 'a' && query <= 'z' && r >= 'A' && r <= 'Z' && r + ('a' - 'A') == query
}
