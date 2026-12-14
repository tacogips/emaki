package decor

// Reusable viewport index over a Decor_Store (design.md "Ownership and viewport
// access"). It is a value snapshot: records hold offsets and canonical ordinals,
// never pointers into store entries, so building and querying never slice text
// and never dereference a stale entry.
//
// An index is current for exactly one (store uid, store revision, document
// pointer, caller-supplied document generation). The document has no intrinsic
// revision: bump `doc_gen` whenever the document text changes or is reset, even
// by a same-length move. Every query checks the key first and returns .Stale
// without reading anything else. A failed rebuild leaves the old key and arrays
// untouched, so it can never authorize reading for the new key.
//
// Ordinals are canonical traversal positions: owner bytes ascending, then list
// index, over all marks (or all formats). Query results are ordinals in
// ascending order, which equals the order of a full ordered filter.

import "base:runtime"
import "core:slice"
import "../document"

@(private)
Span_Rec :: struct {
	start, end, ordinal: uint,
}

@(private)
Point_Rec :: struct {
	pos, ordinal: uint,
}

@(private)
Fmt_Rec :: struct {
	line, ordinal: uint,
}

// A resolved format hit: its ordinal and resolved zero-based line.
Format_Hit :: struct {
	ordinal: uint,
	line:    uint,
}

Decor_Index :: struct {
	allocator:   runtime.Allocator,
	ready:       bool, // initialized (allocator set)
	valid:       bool, // a successful build exists for the key below
	store_uid:   u64,
	revision:    u64,
	doc:         rawptr,
	doc_gen:     u64,
	doc_len:     uint,
	spans:       []Span_Rec, // positive spans sorted by (start, ordinal)
	max_end:     []uint, // implicit balanced tree over `spans`: subtree max end
	points:      []Point_Rec, // width-bearing zero-length marks by (pos, ordinal)
	fmts:        []Fmt_Rec, // formats sorted by (line, ordinal)
	mark_prefix: []uint, // owners+1 cumulative mark counts
	fmt_prefix:  []uint, // owners+1 cumulative format counts
	visited:     uint, // span-tree nodes visited by the last span query
}

index_init :: proc(idx: ^Decor_Index, allocator := context.allocator) {
	ensure(!idx.ready, "index already initialized; call index_destroy first")
	idx^ = {}
	idx.allocator = allocator
	idx.ready = true
}

@(private)
index_free_arrays :: proc(i: ^Decor_Index) {
	a := i.allocator
	delete(i.spans, a)
	delete(i.max_end, a)
	delete(i.points, a)
	delete(i.fmts, a)
	delete(i.mark_prefix, a)
	delete(i.fmt_prefix, a)
	i.spans = nil
	i.max_end = nil
	i.points = nil
	i.fmts = nil
	i.mark_prefix = nil
	i.fmt_prefix = nil
}

// index_destroy frees every array and zeroes the index. Safe on a zeroed index.
index_destroy :: proc(i: ^Decor_Index) {
	index_free_arrays(i)
	i^ = {}
}

// index_is_current reports whether the index was built for exactly this key.
index_is_current :: proc(i: ^Decor_Index, s: ^Decor_Store, doc: ^document.Document, doc_gen: u64) -> bool {
	if !i.ready || !i.valid || !s.ready {
		return false
	}
	return i.store_uid == s.uid && i.revision == s.revision && i.doc == rawptr(doc) && i.doc_gen == doc_gen
}

@(private)
span_less :: proc(a, b: Span_Rec) -> bool {
	if a.start != b.start {
		return a.start < b.start
	}
	return a.ordinal < b.ordinal
}

@(private)
point_less :: proc(a, b: Point_Rec) -> bool {
	if a.pos != b.pos {
		return a.pos < b.pos
	}
	return a.ordinal < b.ordinal
}

@(private)
fmt_less :: proc(a, b: Fmt_Rec) -> bool {
	if a.line != b.line {
		return a.line < b.line
	}
	return a.ordinal < b.ordinal
}

@(private)
build_max_end :: proc(spans: []Span_Rec, mx: []uint, lo, hi: int) -> uint {
	if lo >= hi {
		return 0
	}
	mid := lo + (hi - lo) / 2
	m := spans[mid].end
	l := build_max_end(spans, mx, lo, mid)
	r := build_max_end(spans, mx, mid + 1, hi)
	m = max(m, l, r)
	mx[mid] = m
	return m
}

// index_prepare builds the index for (store, current revision, doc, doc_gen)
// unless it is already current. The rebuild is staged: on failure the previous
// state is unchanged (and still keyed to the previous store state).
index_prepare :: proc(idx: ^Decor_Index, s: ^Decor_Store, doc: ^document.Document, doc_gen: u64) -> Error {
	ensure(idx.ready, "index used before index_init")
	check_store(s)
	if index_is_current(idx, s, doc, doc_gen) {
		return .None
	}
	a := idx.allocator
	n_spans, n_points, n_fmts: int
	for e in s.marks {
		for m in e.marks {
			if m.from < m.to {
				n_spans += 1
			} else if m.from == m.to {
				if _, has := m.style.min_width.?; has {
					n_points += 1
				}
			}
		}
	}
	for e in s.formats {
		n_fmts += len(e.formats)
	}

	st: Decor_Index
	st.allocator = a
	// Early-out on the first failure; index_free_arrays tolerates nil slices.
	oom := false
	if !oom {
		e: runtime.Allocator_Error
		st.spans, e = make([]Span_Rec, n_spans, a)
		oom = e != nil
	}
	if !oom {
		e: runtime.Allocator_Error
		st.max_end, e = make([]uint, n_spans, a)
		oom = e != nil
	}
	if !oom {
		e: runtime.Allocator_Error
		st.points, e = make([]Point_Rec, n_points, a)
		oom = e != nil
	}
	if !oom {
		e: runtime.Allocator_Error
		st.fmts, e = make([]Fmt_Rec, n_fmts, a)
		oom = e != nil
	}
	if !oom {
		e: runtime.Allocator_Error
		st.mark_prefix, e = make([]uint, len(s.marks) + 1, a)
		oom = e != nil
	}
	if !oom {
		e: runtime.Allocator_Error
		st.fmt_prefix, e = make([]uint, len(s.formats) + 1, a)
		oom = e != nil
	}
	if oom {
		index_free_arrays(&st)
		return .Out_Of_Memory
	}

	ordinal: uint
	si, pi: int
	for e, oi in s.marks {
		st.mark_prefix[oi] = ordinal
		for m in e.marks {
			if m.from < m.to {
				st.spans[si] = Span_Rec{m.from, m.to, ordinal}
				si += 1
			} else if m.from == m.to {
				if _, has := m.style.min_width.?; has {
					st.points[pi] = Point_Rec{m.from, ordinal}
					pi += 1
				}
			}
			ordinal += 1
		}
	}
	st.mark_prefix[len(s.marks)] = ordinal

	ordinal = 0
	fi: int
	for e, oi in s.formats {
		st.fmt_prefix[oi] = ordinal
		for f in e.formats {
			st.fmts[fi] = Fmt_Rec{document.document_line_at_offset(doc, f.pos), ordinal}
			fi += 1
			ordinal += 1
		}
	}
	st.fmt_prefix[len(s.formats)] = ordinal

	slice.sort_by(st.spans, span_less)
	slice.sort_by(st.points, point_less)
	slice.sort_by(st.fmts, fmt_less)
	build_max_end(st.spans, st.max_end, 0, len(st.spans))

	// Commit: nothing below can fail.
	index_free_arrays(idx)
	idx.spans = st.spans
	idx.max_end = st.max_end
	idx.points = st.points
	idx.fmts = st.fmts
	idx.mark_prefix = st.mark_prefix
	idx.fmt_prefix = st.fmt_prefix
	idx.store_uid = s.uid
	idx.revision = s.revision
	idx.doc = rawptr(doc)
	idx.doc_gen = doc_gen
	idx.doc_len = document.document_len(doc)
	idx.valid = true
	return .None
}

// ---------------------------------------------------------------------------
// Queries

// walk_spans visits the implicit tree over spans[lo:hi]. Starts ascend, so a
// range whose first start is >= the window end holds no hit; a subtree whose
// maximum end is <= the window start holds none either. With out == nil only
// `count` is advanced.
@(private)
walk_spans :: proc(idx: ^Decor_Index, wlo, whi: uint, lo, hi: int, out: ^[dynamic]uint, count: ^uint) {
	if lo >= hi {
		return
	}
	idx.visited += 1
	mid := lo + (hi - lo) / 2
	if idx.max_end[mid] <= wlo || idx.spans[lo].start >= whi {
		return
	}
	walk_spans(idx, wlo, whi, lo, mid, out, count)
	r := idx.spans[mid]
	if r.start >= whi {
		return // the right subtree starts at or after r.start
	}
	if r.end > wlo {
		count^ += 1
		if out != nil {
			append(out, r.ordinal) // capacity reserved by the caller
		}
	}
	walk_spans(idx, wlo, whi, mid + 1, hi, out, count)
}

// index_query_spans appends (after clearing `out`) the ordinals, ascending, of
// positive spans with start < hi and end > lo for the window [lo, hi) clipped to
// the current document [0, doc_len]. A window that is empty after clipping has no
// hits. Long spans starting above the window are included. `out` is a reusable
// caller scratch; it is untouched on error. After the first sizing call a warm
// query does not allocate.
index_query_spans :: proc(
	idx: ^Decor_Index,
	s: ^Decor_Store,
	doc: ^document.Document,
	doc_gen: u64,
	lo, hi: uint,
	out: ^[dynamic]uint,
) -> Error {
	if !index_is_current(idx, s, doc, doc_gen) {
		return .Stale
	}
	idx.visited = 0
	l := min(lo, idx.doc_len)
	h := min(hi, idx.doc_len)
	if l >= h {
		clear(out)
		return .None
	}
	n: uint
	walk_spans(idx, l, h, 0, len(idx.spans), nil, &n)
	if rerr := reserve(out, int(n)); rerr != nil {
		return .Out_Of_Memory
	}
	clear(out)
	idx.visited = 0
	n = 0
	walk_spans(idx, l, h, 0, len(idx.spans), out, &n)
	slice.sort(out^[:])
	return .None
}

@(private)
points_lower_bound :: proc(pts: []Point_Rec, pos: uint) -> int {
	lo, hi := 0, len(pts)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if pts[mid].pos < pos {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

@(private)
points_upper_bound :: proc(pts: []Point_Rec, pos: uint) -> int {
	lo, hi := 0, len(pts)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if pts[mid].pos <= pos {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// index_query_points reports width-bearing zero-length marks at positions in
// [lo, hi) clipped to the document, excluding positions past EOF. With
// include_eof, the points at exactly doc_len are also reported when the window
// reaches EOF (lo <= doc_len <= hi): this is the explicit query for the last
// row. Ordinals ascend.
index_query_points :: proc(
	idx: ^Decor_Index,
	s: ^Decor_Store,
	doc: ^document.Document,
	doc_gen: u64,
	lo, hi: uint,
	include_eof: bool,
	out: ^[dynamic]uint,
) -> Error {
	if !index_is_current(idx, s, doc, doc_gen) {
		return .Stale
	}
	n := idx.doc_len
	l := min(lo, n)
	h := min(hi, n)
	a, b := 0, 0
	if l < h {
		a = points_lower_bound(idx.points, l)
		b = points_lower_bound(idx.points, h)
	}
	ea, eb := 0, 0
	if include_eof && lo <= n && hi >= n {
		ea = points_lower_bound(idx.points, n)
		eb = points_upper_bound(idx.points, n)
	}
	total := (b - a) + (eb - ea)
	if rerr := reserve(out, total); rerr != nil {
		return .Out_Of_Memory
	}
	clear(out)
	for i in a ..< b {
		append(out, idx.points[i].ordinal)
	}
	for i in ea ..< eb {
		append(out, idx.points[i].ordinal)
	}
	slice.sort(out^[:])
	return .None
}

@(private)
fmts_lower_bound :: proc(f: []Fmt_Rec, line: uint) -> int {
	lo, hi := 0, len(f)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if f[mid].line < line {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

@(private)
hit_less :: proc(a, b: Format_Hit) -> bool {
	return a.ordinal < b.ordinal
}

// index_query_formats reports every format resolved to a line in
// [line_lo, line_hi), in canonical ordinal order (duplicates included).
index_query_formats :: proc(
	idx: ^Decor_Index,
	s: ^Decor_Store,
	doc: ^document.Document,
	doc_gen: u64,
	line_lo, line_hi: uint,
	out: ^[dynamic]Format_Hit,
) -> Error {
	if !index_is_current(idx, s, doc, doc_gen) {
		return .Stale
	}
	a, b := 0, 0
	if line_lo < line_hi {
		a = fmts_lower_bound(idx.fmts, line_lo)
		b = fmts_lower_bound(idx.fmts, line_hi)
	}
	if rerr := reserve(out, b - a); rerr != nil {
		return .Out_Of_Memory
	}
	clear(out)
	for i in a ..< b {
		append(out, Format_Hit{idx.fmts[i].ordinal, idx.fmts[i].line})
	}
	if line_lo < line_hi && line_hi - line_lo > 1 {
		slice.sort_by(out^[:], hit_less) // restore ordinal order across line buckets
	}
	return .None
}

// index_line_format is the first whole format on `line` (smallest ordinal), the
// one the GPUI callers apply; later formats never fill missing fields.
index_line_format :: proc(
	idx: ^Decor_Index,
	s: ^Decor_Store,
	doc: ^document.Document,
	doc_gen: u64,
	line: uint,
) -> (
	hit: Format_Hit,
	found: bool,
	err: Error,
) {
	if !index_is_current(idx, s, doc, doc_gen) {
		return {}, false, .Stale
	}
	i := fmts_lower_bound(idx.fmts, line)
	if i < len(idx.fmts) && idx.fmts[i].line == line {
		return Format_Hit{idx.fmts[i].ordinal, line}, true, .None
	}
	return {}, false, .None
}

@(private)
prefix_owner :: proc(prefix: []uint, ordinal: uint) -> int {
	// greatest owner index whose cumulative start is <= ordinal
	lo, hi := 0, len(prefix) - 1
	for lo + 1 < hi {
		mid := lo + (hi - lo) / 2
		if prefix[mid] <= ordinal {
			lo = mid
		} else {
			hi = mid
		}
	}
	return lo
}

// index_mark_at fetches the original mark by ordinal in O(log owners).
index_mark_at :: proc(
	idx: ^Decor_Index,
	s: ^Decor_Store,
	doc: ^document.Document,
	doc_gen: u64,
	ordinal: uint,
) -> (
	owner: string,
	m: Mark,
	err: Error,
) {
	if !index_is_current(idx, s, doc, doc_gen) {
		return "", {}, .Stale
	}
	if ordinal >= idx.mark_prefix[len(idx.mark_prefix) - 1] {
		return "", {}, .Invalid_Argument
	}
	oi := prefix_owner(idx.mark_prefix, ordinal)
	e := &s.marks[oi]
	return string(e.key), e.marks[int(ordinal - idx.mark_prefix[oi])], .None
}

// index_format_at fetches the original line format by ordinal.
index_format_at :: proc(
	idx: ^Decor_Index,
	s: ^Decor_Store,
	doc: ^document.Document,
	doc_gen: u64,
	ordinal: uint,
) -> (
	owner: string,
	f: Line_Format,
	err: Error,
) {
	if !index_is_current(idx, s, doc, doc_gen) {
		return "", {}, .Stale
	}
	if ordinal >= idx.fmt_prefix[len(idx.fmt_prefix) - 1] {
		return "", {}, .Invalid_Argument
	}
	oi := prefix_owner(idx.fmt_prefix, ordinal)
	e := &s.formats[oi]
	return string(e.key), e.formats[int(ordinal - idx.fmt_prefix[oi])], .None
}

// index_row_boundaries collects, into reusable scratch `out` (cleared first),
// the sorted unique offsets strictly inside (lo, hi) at which any hit mark
// starts or ends, so a row can be split into runs once. `hits` are ordinals from
// index_query_spans. No per-glyph work and no store-wide scan.
index_row_boundaries :: proc(
	idx: ^Decor_Index,
	s: ^Decor_Store,
	doc: ^document.Document,
	doc_gen: u64,
	hits: []uint,
	lo, hi: uint,
	out: ^[dynamic]uint,
) -> Error {
	if !index_is_current(idx, s, doc, doc_gen) {
		return .Stale
	}
	if rerr := reserve(out, 2 * len(hits)); rerr != nil {
		return .Out_Of_Memory
	}
	clear(out)
	hi_c := min(hi, idx.doc_len) // never emit stale offsets past EOF
	for h in hits {
		if h >= idx.mark_prefix[len(idx.mark_prefix) - 1] {
			continue
		}
		oi := prefix_owner(idx.mark_prefix, h)
		m := s.marks[oi].marks[int(h - idx.mark_prefix[oi])]
		if m.from > lo && m.from < hi_c {
			append(out, m.from)
		}
		if m.to > lo && m.to < hi_c {
			append(out, m.to)
		}
	}
	vals := out^[:]
	slice.sort(vals)
	w := 0
	for i in 0 ..< len(vals) {
		if w == 0 || vals[i] != vals[w - 1] {
			vals[w] = vals[i]
			w += 1
		}
	}
	truncate(out, w)
	return .None
}
