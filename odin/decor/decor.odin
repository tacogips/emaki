package decor

// Decorations: owner-keyed marks and line formats, edit mapping, deterministic
// traversal and precedence resolution (decor.rs at 6937479, proofs/Decor.lean).
// See palette.odin for the package ownership contract and design.md for the
// invariants.

import "base:intrinsics"
import "base:runtime"
import "../document"

Edit :: document.Edit

Font_Weight :: enum u8 {
	Normal,
	Bold,
}

Font_Style :: enum u8 {
	Normal,
	Italic,
}

Underline :: struct {
	color:     Rgba,
	thickness: u8,
}

// Every field is independently present or absent. Explicit normal, transparent,
// zero and false values differ from absence.
Mark_Style :: struct {
	color:      Maybe(Rgba),
	background: Maybe(Rgba),
	weight:     Maybe(Font_Weight),
	font_style: Maybe(Font_Style),
	underline:  Maybe(Underline),
	strike:     Maybe(Rgba),
	opacity:    Maybe(f32),
	min_width:  Maybe(f32),
}

// Half-open byte range [from, to) plus style.
Mark :: struct {
	from:  uint,
	to:    uint,
	style: Mark_Style,
}

// The text is borrowed in caller input, owned in a store, and owned by the
// Resolved_Lines blob in resolution output. An empty string differs from absence.
Gutter_Marker :: struct {
	text:  string,
	color: Rgba,
}

Line_Format_Style :: struct {
	background:        Maybe(Rgba),
	color:             Maybe(Rgba),
	weight:            Maybe(Font_Weight),
	font_style:        Maybe(Font_Style),
	opacity:           Maybe(f32),
	bar_color:         Maybe(Rgba),
	bar_width:         Maybe(f32),
	gutter_marker:     Maybe(Gutter_Marker),
	gutter_background: Maybe(Rgba),
}

Line_Format :: struct {
	pos:   uint,
	style: Line_Format_Style,
}

Resolved_Line_Format :: struct {
	line:  uint,
	style: Line_Format_Style,
}

// Caller-owned result of store_resolve_line_formats; marker strings point into
// `blob`, independent of the store.
Resolved_Lines :: struct {
	rows:      []Resolved_Line_Format,
	blob:      []u8,
	allocator: runtime.Allocator,
}

Owner_Marks :: struct {
	key:   []u8,
	marks: [dynamic]Mark,
}

Owner_Formats :: struct {
	key:     []u8,
	formats: [dynamic]Line_Format,
	blob:    []u8, // marker text of every format in `formats`
}

// Decor_Store holds two owner tables kept ascending by owner bytes (Rust
// BTreeMap<String, _> order). Entries are raw: they are filtered when set and
// mapped on edits but never revalidated against a (possibly reset) document.
Decor_Store :: struct {
	marks:     [dynamic]Owner_Marks,
	formats:   [dynamic]Owner_Formats,
	revision:  u64,
	uid:       u64, // process-unique identity, never reused
	allocator: runtime.Allocator,
	ready:     bool,
}

@(private)
next_uid: u64

@(private)
check_store :: proc(s: ^Decor_Store) {
	ensure(s.ready, "Decor_Store used before store_init")
}

// ---------------------------------------------------------------------------
// Entry staging (all fallible work happens here, before any commit)

@(private)
make_marks_entry :: proc(
	owner: string,
	marks: []Mark,
	doc_len: uint,
	a: runtime.Allocator,
) -> (
	e: Owner_Marks,
	err: Error,
) {
	n := 0
	for m in marks {
		if m.from <= m.to && m.to <= doc_len {
			n += 1
		}
	}
	key, kerr := clone_key(owner, a)
	if kerr != .None {
		return {}, kerr
	}
	list, merr := make([dynamic]Mark, 0, n, a)
	if merr != nil {
		delete(key, a)
		return {}, .Out_Of_Memory
	}
	for m in marks {
		if m.from <= m.to && m.to <= doc_len {
			append(&list, m) // exact capacity
		}
	}
	return Owner_Marks{key, list}, .None
}

@(private)
free_marks_entry :: proc(e: ^Owner_Marks, a: runtime.Allocator) {
	delete(e.key, a)
	delete(e.marks)
	e^ = {}
}

@(private)
make_formats_entry :: proc(
	owner: string,
	formats: []Line_Format,
	doc_len: uint,
	a: runtime.Allocator,
) -> (
	e: Owner_Formats,
	err: Error,
) {
	n := 0
	total := 0
	for f in formats {
		if f.pos > doc_len {
			continue
		}
		n += 1
		if gm, ok := f.style.gutter_marker.?; ok {
			if len(gm.text) > max(int) - total {
				return {}, .Overflow
			}
			total += len(gm.text)
		}
	}
	key, kerr := clone_key(owner, a)
	if kerr != .None {
		return {}, kerr
	}
	list, merr := make([dynamic]Line_Format, 0, n, a)
	if merr != nil {
		delete(key, a)
		return {}, .Out_Of_Memory
	}
	blob, berr := make([]u8, total, a)
	if berr != nil {
		delete(key, a)
		delete(list)
		return {}, .Out_Of_Memory
	}
	off := 0
	for f in formats {
		if f.pos > doc_len {
			continue
		}
		g := f
		if gm, ok := f.style.gutter_marker.?; ok {
			l := len(gm.text)
			copy(blob[off:], transmute([]u8)(gm.text))
			g.style.gutter_marker = Gutter_Marker{string(blob[off:off + l]), gm.color}
			off += l
		}
		append(&list, g) // exact capacity
	}
	return Owner_Formats{key, list, blob}, .None
}

@(private)
free_formats_entry :: proc(e: ^Owner_Formats, a: runtime.Allocator) {
	delete(e.key, a)
	delete(e.formats)
	delete(e.blob, a)
	e^ = {}
}

// ---------------------------------------------------------------------------
// Lifetime

// store_init creates an empty store: two empty owner tables and revision zero.
// `s` must be zeroed.
store_init :: proc(s: ^Decor_Store, allocator := context.allocator) -> Error {
	ensure(!s.ready, "store already initialized; call store_destroy first")
	s^ = {}
	marks, e1 := make([dynamic]Owner_Marks, 0, 0, allocator)
	if e1 != nil {
		return .Out_Of_Memory
	}
	formats, e2 := make([dynamic]Owner_Formats, 0, 0, allocator)
	if e2 != nil {
		delete(marks)
		return .Out_Of_Memory
	}
	s.marks = marks
	s.formats = formats
	s.allocator = allocator
	s.uid = intrinsics.atomic_add(&next_uid, 1) + 1
	s.ready = true
	return .None
}

// store_destroy frees every owner entry and zeroes the store. Safe on a zeroed
// store. Index handles for this store become stale (its uid is never reused).
store_destroy :: proc(s: ^Decor_Store) {
	for &e in s.marks {
		free_marks_entry(&e, s.allocator)
	}
	for &e in s.formats {
		free_formats_entry(&e, s.allocator)
	}
	delete(s.marks)
	delete(s.formats)
	s^ = {}
}

// store_clone deep-copies `src` (including its revision, with a fresh identity).
// `dst` must be zeroed and stays zeroed on failure.
store_clone :: proc(dst: ^Decor_Store, src: ^Decor_Store, allocator := context.allocator) -> Error {
	ensure(dst != src, "cannot clone store onto itself")
	check_store(src)
	ensure(!dst.ready, "destination store already initialized")
	out: Decor_Store
	if err := store_init(&out, allocator); err != .None {
		return err
	}
	if rerr := reserve(&out.marks, len(src.marks)); rerr != nil {
		store_destroy(&out)
		return .Out_Of_Memory
	}
	if rerr := reserve(&out.formats, len(src.formats)); rerr != nil {
		store_destroy(&out)
		return .Out_Of_Memory
	}
	for e in src.marks {
		ne, err := make_marks_entry(string(e.key), e.marks[:], max(uint), allocator)
		if err != .None {
			store_destroy(&out)
			return err
		}
		append(&out.marks, ne)
	}
	for e in src.formats {
		ne, err := make_formats_entry(string(e.key), e.formats[:], max(uint), allocator)
		if err != .None {
			store_destroy(&out)
			return err
		}
		append(&out.formats, ne)
	}
	out.revision = src.revision
	dst^ = out
	return .None
}

store_revision :: proc(s: ^Decor_Store) -> u64 {
	check_store(s)
	return s.revision
}

// ---------------------------------------------------------------------------
// Set and clear

// store_set_marks replaces the owner's list with the marks satisfying
// from <= to <= doc_len (stable order; empty owners, zero-length marks and
// duplicates are kept). Increments the revision once, even for identical input.
// Inputs (including `owner` and `marks`) may alias current entries.
store_set_marks :: proc(s: ^Decor_Store, owner: string, marks: []Mark, doc_len: uint) -> Error {
	check_store(s)
	if s.revision == max(u64) {
		return .Overflow
	}
	entry, err := make_marks_entry(owner, marks, doc_len, s.allocator)
	if err != .None {
		return err
	}
	idx, found := find_sorted(s.marks[:], owner)
	if !found && cap(s.marks) < len(s.marks) + 1 {
		if rerr := reserve(&s.marks, max(2 * cap(s.marks), 4)); rerr != nil {
			free_marks_entry(&entry, s.allocator)
			return .Out_Of_Memory
		}
	}
	// Commit: nothing below can fail.
	if found {
		old := s.marks[idx]
		s.marks[idx] = entry
		free_marks_entry(&old, s.allocator)
	} else {
		append(&s.marks, entry)
		t := s.marks[:]
		copy(t[idx + 1:], t[idx:len(t) - 1])
		t[idx] = entry
	}
	s.revision += 1
	return .None
}

// store_clear_marks removes the owner's entry. A missing owner does nothing.
// Returns .Overflow (state unchanged) if a required increment would overflow.
store_clear_marks :: proc(s: ^Decor_Store, owner: string) -> Error {
	check_store(s)
	idx, found := find_sorted(s.marks[:], owner)
	if !found {
		return .None
	}
	if s.revision == max(u64) {
		return .Overflow
	}
	free_marks_entry(&s.marks[idx], s.allocator) // `owner` may alias the key; not used again
	t := s.marks[:]
	copy(t[idx:], t[idx + 1:])
	t[len(t) - 1] = {}
	truncate(&s.marks, len(t) - 1)
	s.revision += 1
	return .None
}

// store_set_line_formats replaces the owner's formats with those satisfying
// pos <= doc_len. Marker strings are copied.
store_set_line_formats :: proc(s: ^Decor_Store, owner: string, formats: []Line_Format, doc_len: uint) -> Error {
	check_store(s)
	if s.revision == max(u64) {
		return .Overflow
	}
	entry, err := make_formats_entry(owner, formats, doc_len, s.allocator)
	if err != .None {
		return err
	}
	idx, found := find_sorted(s.formats[:], owner)
	if !found && cap(s.formats) < len(s.formats) + 1 {
		if rerr := reserve(&s.formats, max(2 * cap(s.formats), 4)); rerr != nil {
			free_formats_entry(&entry, s.allocator)
			return .Out_Of_Memory
		}
	}
	if found {
		old := s.formats[idx]
		s.formats[idx] = entry
		free_formats_entry(&old, s.allocator)
	} else {
		append(&s.formats, entry)
		t := s.formats[:]
		copy(t[idx + 1:], t[idx:len(t) - 1])
		t[idx] = entry
	}
	s.revision += 1
	return .None
}

store_clear_line_formats :: proc(s: ^Decor_Store, owner: string) -> Error {
	check_store(s)
	idx, found := find_sorted(s.formats[:], owner)
	if !found {
		return .None
	}
	if s.revision == max(u64) {
		return .Overflow
	}
	free_formats_entry(&s.formats[idx], s.allocator)
	t := s.formats[:]
	copy(t[idx:], t[idx + 1:])
	t[len(t) - 1] = {}
	truncate(&s.formats, len(t) - 1)
	s.revision += 1
	return .None
}

// ---------------------------------------------------------------------------
// Mapping through one accepted edit

// mark_map_through maps one mark (Mark::map_through): start with After, end with
// Before; drops iff the mapped endpoints are not increasing and min_width is
// absent (Emaki.Decor.mapMark). ok is false on arithmetic overflow or an
// unordered edit (distinct from kept = false).
mark_map_through :: proc(m: Mark, e: Edit) -> (out: Mark, kept: bool, ok: bool) {
	a, ok_a := document.edit_map_pos(e, .After, m.from)
	b, ok_b := document.edit_map_pos(e, .Before, m.to)
	if !ok_a || !ok_b {
		return {}, false, false
	}
	_, has_width := m.style.min_width.?
	if a >= b && !has_width {
		return {}, false, true
	}
	return Mark{a, max(a, b), m.style}, true, true
}

// store_map_through_edit maps every entry through one edit that the document
// has already accepted, in the old coordinates. Call it only after
// document_apply_edit reported applied; never for a rejected edit or a document
// reset. Line anchors drop iff edit.from < pos < edit.to; survivors map with
// Before. The revision increments once if either table has any key (even an
// empty list); an ownerless store is untouched.
//
// All mappings are computed before any entry is compacted, so .Overflow and
// .Invalid_Edit leave the store unchanged. For well-formed input every mapped
// endpoint is within N - (to - from) + len(insert); a stale entry maps
// numerically with overflow checks.
store_map_through_edit :: proc(s: ^Decor_Store, edit: Edit) -> Error {
	check_store(s)
	if edit.from > edit.to {
		return .Invalid_Edit
	}
	if len(s.marks) == 0 && len(s.formats) == 0 {
		return .None
	}
	if s.revision == max(u64) {
		return .Overflow
	}
	for e in s.marks {
		for m in e.marks {
			if _, _, ok := mark_map_through(m, edit); !ok {
				return .Overflow
			}
		}
	}
	for e in s.formats {
		for f in e.formats {
			if f.pos > edit.from && f.pos < edit.to {
				continue
			}
			if _, ok := document.edit_map_pos(edit, .Before, f.pos); !ok {
				return .Overflow
			}
		}
	}
	// Commit: in-place compaction, no allocation, no failure.
	for &e in s.marks {
		w := 0
		for i in 0 ..< len(e.marks) {
			if out, kept, _ := mark_map_through(e.marks[i], edit); kept {
				e.marks[w] = out
				w += 1
			}
		}
		truncate(&e.marks, w)
	}
	for &e in s.formats {
		w := 0
		for i in 0 ..< len(e.formats) {
			f := e.formats[i]
			if f.pos > edit.from && f.pos < edit.to {
				continue
			}
			p, _ := document.edit_map_pos(edit, .Before, f.pos)
			e.formats[w] = Line_Format{p, f.style}
			w += 1
		}
		truncate(&e.formats, w)
		if w == 0 && len(e.blob) > 0 {
			// No survivor can reference the blob (edit.insert is never stored).
			delete(e.blob, s.allocator)
			e.blob = nil
		}
	}
	s.revision += 1
	return .None
}

// ---------------------------------------------------------------------------
// Traversal (owner bytes ascending, then original list index)

store_owner_count_marks :: proc(s: ^Decor_Store) -> int {
	return len(s.marks)
}

store_owner_count_formats :: proc(s: ^Decor_Store) -> int {
	return len(s.formats)
}

store_has_marks_owner :: proc(s: ^Decor_Store, owner: string) -> bool {
	_, found := find_sorted(s.marks[:], owner)
	return found
}

store_has_formats_owner :: proc(s: ^Decor_Store, owner: string) -> bool {
	_, found := find_sorted(s.formats[:], owner)
	return found
}

// store_owner_marks borrows one owner's list until the next mutation.
store_owner_marks :: proc(s: ^Decor_Store, owner: string) -> (marks: []Mark, found: bool) {
	idx, ok := find_sorted(s.marks[:], owner)
	if !ok {
		return nil, false
	}
	return s.marks[idx].marks[:], true
}

// store_owner_formats borrows one owner's formats until the next mutation.
store_owner_formats :: proc(s: ^Decor_Store, owner: string) -> (formats: []Line_Format, found: bool) {
	idx, ok := find_sorted(s.formats[:], owner)
	if !ok {
		return nil, false
	}
	return s.formats[idx].formats[:], true
}

store_mark_count :: proc(s: ^Decor_Store) -> uint {
	n: uint
	for e in s.marks {
		n += uint(len(e.marks))
	}
	return n
}

store_line_format_count :: proc(s: ^Decor_Store) -> uint {
	n: uint
	for e in s.formats {
		n += uint(len(e.formats))
	}
	return n
}

// store_mark_at is the mark with canonical traversal ordinal `ordinal`. It is a
// linear walk over owners; use Decor_Index for repeated access.
store_mark_at :: proc(s: ^Decor_Store, ordinal: uint) -> (owner: string, m: Mark, ok: bool) {
	rest := ordinal
	for e in s.marks {
		if rest < uint(len(e.marks)) {
			return string(e.key), e.marks[int(rest)], true
		}
		rest -= uint(len(e.marks))
	}
	return "", {}, false
}

store_line_format_at :: proc(s: ^Decor_Store, ordinal: uint) -> (owner: string, f: Line_Format, ok: bool) {
	rest := ordinal
	for e in s.formats {
		if rest < uint(len(e.formats)) {
			return string(e.key), e.formats[int(rest)], true
		}
		rest -= uint(len(e.formats))
	}
	return "", {}, false
}

// Mark_Iter walks all marks in canonical order. It borrows the store and
// reports ok = false once the store has been mutated or destroyed.
Mark_Iter :: struct {
	store:    ^Decor_Store,
	uid:      u64,
	revision: u64,
	owner:    int,
	item:     int,
}

store_marks_iter :: proc(s: ^Decor_Store) -> Mark_Iter {
	check_store(s)
	return Mark_Iter{store = s, uid = s.uid, revision = s.revision}
}

mark_iter_next :: proc(it: ^Mark_Iter) -> (owner: string, m: Mark, ok: bool) {
	s := it.store
	if s == nil || !s.ready || s.uid != it.uid || s.revision != it.revision {
		return "", {}, false
	}
	for it.owner < len(s.marks) {
		e := &s.marks[it.owner]
		if it.item < len(e.marks) {
			m = e.marks[it.item]
			it.item += 1
			return string(e.key), m, true
		}
		it.owner += 1
		it.item = 0
	}
	return "", {}, false
}

// store_resolve_line_formats resolves every format (owner bytes, then list
// index) to its line through document_line_at_offset (EOF clamp; LF belongs to
// the previous line; no deduplication). The rows own independent marker strings;
// release with resolved_destroy. The store is not retained.
store_resolve_line_formats :: proc(
	s: ^Decor_Store,
	doc: ^document.Document,
	allocator := context.allocator,
) -> (
	out: Resolved_Lines,
	err: Error,
) {
	check_store(s)
	n := 0
	total := 0
	for e in s.formats {
		if len(e.formats) > max(int) - n {
			return {}, .Overflow
		}
		n += len(e.formats)
		for f in e.formats {
			if gm, ok := f.style.gutter_marker.?; ok {
				if len(gm.text) > max(int) - total {
					return {}, .Overflow
				}
				total += len(gm.text)
			}
		}
	}
	rows, rerr := make([]Resolved_Line_Format, n, allocator)
	if rerr != nil {
		return {}, .Out_Of_Memory
	}
	blob, berr := make([]u8, total, allocator)
	if berr != nil {
		delete(rows, allocator)
		return {}, .Out_Of_Memory
	}
	i := 0
	off := 0
	for e in s.formats {
		for f in e.formats {
			style := f.style
			if gm, ok := style.gutter_marker.?; ok {
				l := len(gm.text)
				copy(blob[off:], transmute([]u8)(gm.text))
				style.gutter_marker = Gutter_Marker{string(blob[off:off + l]), gm.color}
				off += l
			}
			rows[i] = Resolved_Line_Format{document.document_line_at_offset(doc, f.pos), style}
			i += 1
		}
	}
	return Resolved_Lines{rows, blob, allocator}, .None
}

// resolved_destroy frees the rows and marker blob and zeroes the result. Safe on
// a zeroed result. Resolved rows remain valid across store mutation and clear.
resolved_destroy :: proc(r: ^Resolved_Lines) {
	delete(r.rows, r.allocator)
	delete(r.blob, r.allocator)
	r^ = {}
}

// ---------------------------------------------------------------------------
// Precedence (last present value wins, starting from a required default)

// Plain color, increasing priority: default, syntax, line, mark.
resolve_plain_color :: proc(base: Rgba, syntax, line, mark: Maybe(Rgba)) -> Rgba {
	if c, ok := mark.?; ok {
		return c
	}
	if c, ok := line.?; ok {
		return c
	}
	if c, ok := syntax.?; ok {
		return c
	}
	return base
}

// Rich color, increasing priority: default, syntax, block text, inline, line, mark.
resolve_rich_color :: proc(base: Rgba, syntax, block_text, inline, line, mark: Maybe(Rgba)) -> Rgba {
	if c, ok := mark.?; ok {
		return c
	}
	if c, ok := line.?; ok {
		return c
	}
	if c, ok := inline.?; ok {
		return c
	}
	if c, ok := block_text.?; ok {
		return c
	}
	if c, ok := syntax.?; ok {
		return c
	}
	return base
}

// Plain weight, increasing priority: default, line, mark.
resolve_plain_font_weight :: proc(base: Font_Weight, line, mark: Maybe(Font_Weight)) -> Font_Weight {
	if w, ok := mark.?; ok {
		return w
	}
	if w, ok := line.?; ok {
		return w
	}
	return base
}

// combine_opacity multiplies individually unit-clamped factors and clamps the
// product. Distinct from rgba_mul_alpha, which scales an existing alpha.
combine_opacity :: proc(a, b: f32) -> f32 {
	return clamp01(clamp01(a) * clamp01(b))
}
