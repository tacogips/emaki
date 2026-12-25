// Package document is a line-indexed UTF-8 text document with replacement
// edits, bias-aware position mapping, selections, composition ranges and the
// read-only transaction filter, plus a bounded undo/redo history (history.odin).
//
// Port of crates/emaki-core/src/{doc,history}.rs at commit 6937479. It has no
// IO, editor or verification runtime dependency. See design.md.
//
// Offsets and lengths are byte offsets held in `uint` (Rust `usize`). They are
// converted to `int` for slicing only after they are compared with, or clamped
// to, the text length.
//
// Lean Char vs UTF-8: proofs/Emaki/Doc.lean counts `List Char` elements (Unicode
// scalar values); this package counts bytes. For a scalar boundary i of text s,
// B(s, i) is the byte length of the encoding of the first i scalars. Mapping an
// edit is equivariant under B, which the differential tests check; the Lean
// theorems alone do not establish it. LF is one byte and never occurs inside a
// multibyte encoding, so line starts are the same on both sides.
//
// Ownership: the caller owns a Document, History or History_Entry. Initialize
// with the *_init procedures and release with *_destroy (use `defer` right
// after a successful init). The allocator passed to init is stored with the
// owner and must outlive it. Plain struct assignment aliases storage; use the
// *_clone procedures for deep copies. Borrowed views (document_text,
// document_line_text, history_*_at) expire on the next successful mutation or
// on destruction. A zeroed owner is uninitialized.
package document

import "base:runtime"
import "core:slice"
import "core:unicode/utf8"

#assert(size_of(uint) == 8, "document assumes 64-bit uint (Rust usize)")

// Largest text a Document accepts: the line index of N+1 starts, each of
// size_of(uint) bytes, must still be an addressable allocation size.
MAX_TEXT_LEN :: uint(max(int) / size_of(uint) - 2)

// Error is shared by Document and History operations. `.None` means success.
// `.Invalid_Utf8` is a rejection (state unchanged); `.Overflow` and
// `.Out_Of_Memory` are resource errors (state unchanged, caller keeps ownership).
Error :: enum u8 {
	None,
	Invalid_Utf8,
	Overflow,
	Out_Of_Memory,
}

// Association bias when mapping a position through an edit.
Assoc :: enum u8 {
	Before, // stick to the left of insertions at the boundary
	After, // move past insertions at the boundary
}

// A replacement of bytes [from, to) by `insert`. `insert` is borrowed for the
// duration of any call that takes an Edit (it may point into the document that
// is being edited). Use Owned_Edit to retain an edit.
Edit :: struct {
	from:   uint,
	to:     uint,
	insert: string,
}

// An Edit that owns a copy of its insertion text.
Owned_Edit :: struct {
	from:      uint,
	to:        uint,
	insert:    string,
	allocator: runtime.Allocator,
}

// A text selection with anchor and head byte offsets, in supplied order.
// The zero value is the cursor (0, 0).
Selection :: struct {
	anchor: uint,
	head:   uint,
}

// Byte range [from, to). The zero value is (0, 0).
Range :: struct {
	from: uint,
	to:   uint,
}

// User event classification for read-only transaction filtering.
User_Event :: enum u8 {
	Input_Type,
	Input_Paste,
	Delete_Backward,
	Delete_Forward,
	Selection,
	Programmatic,
}

// Document owns valid UTF-8 text and the strictly increasing line starts:
// zero followed by the byte after each LF. Fields are package-controlled; read
// through the procedures and mutate only through document_apply_edit or document_swap_contents.
Document :: struct {
	text:        [dynamic]u8,
	line_starts: [dynamic]uint,
	ready:       bool, // false for a zeroed (uninitialized) struct
}

// ---------------------------------------------------------------------------
// Edit

edit_make :: proc(from, to: uint, insert: string) -> Edit {
	return Edit{from, to, insert}
}

// Numeric well-formedness only: from <= to <= doc_len.
edit_is_wf :: proc(e: Edit, doc_len: uint) -> bool {
	return e.from <= e.to && e.to <= doc_len
}

// edit_map_pos maps a byte offset through the edit with association bias
// (Emaki.Doc.mapPos). It does no slicing and accepts positions past EOF.
// ok is false if the edit is unordered (from > to) or the mapped offset does
// not fit in uint; the offset never wraps.
edit_map_pos :: proc(e: Edit, assoc: Assoc, pos: uint) -> (mapped: uint, ok: bool) {
	if e.from > e.to {
		return 0, false
	}
	k := uint(len(e.insert))
	if pos < e.from {
		return pos, true
	}
	if pos > e.to {
		base := pos - (e.to - e.from) // pos > to >= to - from, no underflow
		if k > max(uint) - base {
			return 0, false
		}
		return base + k, true
	}
	// from <= pos <= to
	if e.from < e.to && pos == e.from {
		return e.from, true
	}
	if e.from < e.to && pos == e.to {
		if k > max(uint) - e.from {
			return 0, false
		}
		return e.from + k, true
	}
	// Strict interior of a replacement, or any position of a pure insertion.
	if assoc == .Before {
		return e.from, true
	}
	if k > max(uint) - e.from {
		return 0, false
	}
	return e.from + k, true
}

// edit_to_owned copies the insertion text. Release with owned_edit_destroy.
edit_to_owned :: proc(e: Edit, allocator := context.allocator) -> (o: Owned_Edit, err: Error) {
	if !utf8.valid_string(e.insert) {
		return {}, .Invalid_Utf8
	}
	text, cerr := clone_string(e.insert, allocator)
	if cerr != .None {
		return {}, cerr
	}
	return Owned_Edit{e.from, e.to, text, allocator}, .None
}

// owned_edit_view borrows an Owned_Edit as an Edit.
owned_edit_view :: proc(o: Owned_Edit) -> Edit {
	return Edit{o.from, o.to, o.insert}
}

owned_edit_destroy :: proc(o: ^Owned_Edit) {
	if len(o.insert) > 0 {
		delete(o.insert, o.allocator)
	}
	o^ = {}
}

// ---------------------------------------------------------------------------
// Selection

selection_cursor :: proc(pos: uint) -> Selection {
	return Selection{pos, pos}
}

selection_make :: proc(anchor, head: uint) -> Selection {
	return Selection{anchor, head}
}

selection_from :: proc(s: Selection) -> uint {
	return min(s.anchor, s.head)
}

selection_to :: proc(s: Selection) -> uint {
	return max(s.anchor, s.head)
}

selection_is_empty :: proc(s: Selection) -> bool {
	return s.anchor == s.head
}

// Clamps each endpoint independently to len. This can leave an endpoint inside
// a scalar; the editor floors both endpoints to boundaries separately.
selection_clamp :: proc(s: Selection, doc_len: uint) -> Selection {
	return Selection{min(s.anchor, doc_len), min(s.head, doc_len)}
}

// ---------------------------------------------------------------------------
// Range

range_make :: proc(from, to: uint) -> Range {
	return Range{from, to}
}

// Overlap including touching and point ranges.
range_overlaps :: proc(a, b: Range) -> bool {
	return a.from <= b.to && a.to >= b.from
}

// Maps the start with Before and the end with After. ok is false when either
// endpoint fails to map (see edit_map_pos).
range_map_through :: proc(r: Range, e: Edit) -> (mapped: Range, ok: bool) {
	from, ok_from := edit_map_pos(e, .Before, r.from)
	to, ok_to := edit_map_pos(e, .After, r.to)
	if !ok_from || !ok_to {
		return {}, false
	}
	return Range{from, to}, true
}

// ---------------------------------------------------------------------------
// Read-only filter

user_event_is_user_edit :: proc(ev: User_Event) -> bool {
	switch ev {
	case .Input_Type, .Input_Paste, .Delete_Backward, .Delete_Forward:
		return true
	case .Selection, .Programmatic:
		return false
	}
	return false
}

// Rejects exactly read-only, document-changing user edits. Selection and
// Programmatic events always pass.
allow_transaction :: proc(read_only, doc_changed: bool, ev: User_Event) -> bool {
	return !(read_only && doc_changed && user_event_is_user_edit(ev))
}

// ---------------------------------------------------------------------------
// Lifetime

// document_init copies `text` into a fresh Document. It fails with
// .Invalid_Utf8 on malformed input (no lossy decoding), leaving `doc` zeroed.
// Embedded NUL and U+FFFD are valid.
document_init :: proc(doc: ^Document, text: string, allocator := context.allocator) -> Error {
	ensure(!doc.ready, "document already initialized; call document_destroy first")
	doc^ = {}
	if !utf8.valid_string(text) {
		return .Invalid_Utf8
	}
	if uint(len(text)) > MAX_TEXT_LEN {
		return .Overflow
	}
	buf, merr := make([dynamic]u8, 0, len(text), allocator)
	if merr != nil {
		return .Out_Of_Memory
	}
	append(&buf, ..transmute([]u8)text)
	starts, err := build_line_starts(buf[:], allocator)
	if err != .None {
		delete(buf)
		return err
	}
	doc.text = buf
	doc.line_starts = starts
	doc.ready = true
	return .None
}

// document_destroy frees storage with its owning allocator and zeroes the struct.
document_destroy :: proc(doc: ^Document) {
	delete(doc.text)
	delete(doc.line_starts)
	doc^ = {}
}

// Exchange two initialized documents without moving the owners or allocating.
// Both sets of borrows expire. Each dynamic array keeps its original allocator,
// which must outlive the new owner. The caller still owns both documents.
document_swap_contents :: proc(a, b: ^Document) {
	check_doc(a)
	check_doc(b)
	if a == b {
		return
	}
	a.text, b.text = b.text, a.text
	a.line_starts, b.line_starts = b.line_starts, a.line_starts
}

// document_clone deep-copies src into a fresh destination.
// Traps on self-clone or an already-initialized destination (either would leak
// or wipe live storage); on failure dst stays zeroed.
document_clone :: proc(dst: ^Document, src: ^Document, allocator := context.allocator) -> Error {
	ensure(dst != src, "cannot clone document onto itself")
	check_doc(src)
	ensure(!dst.ready, "destination document already initialized; call document_destroy first")
	return document_init(dst, string(src.text[:]), allocator)
}

// document_equal compares text and line index by contents.
document_equal :: proc(a, b: ^Document) -> bool {
	check_doc(a)
	check_doc(b)
	return slice.equal(a.text[:], b.text[:]) && slice.equal(a.line_starts[:], b.line_starts[:])
}

// ---------------------------------------------------------------------------
// Queries (borrowed views expire on the next successful mutation)

document_text :: proc(doc: ^Document) -> string {
	check_doc(doc)
	return string(doc.text[:])
}

document_len :: proc(doc: ^Document) -> uint {
	check_doc(doc)
	return uint(len(doc.text))
}

document_is_empty :: proc(doc: ^Document) -> bool {
	check_doc(doc)
	return len(doc.text) == 0
}

// Number of lines, always >= 1.
document_line_count :: proc(doc: ^Document) -> uint {
	check_doc(doc)
	return uint(len(doc.line_starts))
}

// Byte range [start, end) of `line` (clamped to the last line) excluding the
// trailing LF. CR in CRLF stays inside the line.
document_line_range :: proc(doc: ^Document, line: uint) -> Range {
	check_doc(doc)
	last := uint(len(doc.line_starts)) - 1
	idx := int(min(line, last))
	start := doc.line_starts[idx]
	end: uint
	if idx + 1 < len(doc.line_starts) {
		end = doc.line_starts[idx + 1] - 1 // starts are >= 1 after index 0
	} else {
		end = uint(len(doc.text))
	}
	return Range{start, end}
}

// Text of `line` without trailing LF, borrowing document storage.
document_line_text :: proc(doc: ^Document, line: uint) -> string {
	r := document_line_range(doc, line)
	return string(doc.text[int(r.from):int(r.to)])
}

// Zero-based line containing byte_offset (clamped to EOF): the greatest line
// start <= offset. An LF belongs to the line it ends.
document_line_at_offset :: proc(doc: ^Document, byte_offset: uint) -> uint {
	check_doc(doc)
	pos := min(byte_offset, uint(len(doc.text)))
	lo := 0
	hi := len(doc.line_starts) - 1
	for lo < hi {
		mid := lo + (hi - lo + 1) / 2
		if doc.line_starts[mid] <= pos {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	return uint(lo)
}

// Converts a byte offset to (line, scalar column), both zero-based. The offset
// is first clamped to a scalar boundary. Combining marks count separately.
document_offset_to_line_col :: proc(doc: ^Document, byte_offset: uint) -> (line, col: uint) {
	pos := document_clamp_char_boundary(doc, byte_offset)
	line = document_line_at_offset(doc, pos)
	start := doc.line_starts[int(line)]
	for i in int(start) ..< int(pos) {
		if !is_continuation(doc.text[i]) {
			col += 1
		}
	}
	return
}

// Converts (line, scalar column) to a byte offset on a scalar boundary; a
// column past the end of the (clamped) line gives the end of that line.
document_line_col_to_offset :: proc(doc: ^Document, line, col: uint) -> uint {
	r := document_line_range(doc, line)
	idx := uint(0)
	for i in int(r.from) ..< int(r.to) {
		if !is_continuation(doc.text[i]) {
			if idx == col {
				return uint(i)
			}
			idx += 1
		}
	}
	return r.to
}

// Clamps to [0, len] then retreats over continuation bytes.
document_clamp_char_boundary :: proc(doc: ^Document, offset: uint) -> uint {
	check_doc(doc)
	pos := min(offset, uint(len(doc.text)))
	for pos > 0 && !is_boundary(doc.text[:], pos) {
		pos -= 1
	}
	return pos
}

// Clamps, then moves one whole scalar backward; 0 stays 0.
document_prev_char_boundary :: proc(doc: ^Document, offset: uint) -> uint {
	pos := document_clamp_char_boundary(doc, offset)
	if pos == 0 {
		return 0
	}
	p := pos - 1
	for p > 0 && !is_boundary(doc.text[:], p) {
		p -= 1
	}
	return p
}

// Clamps, then moves one whole scalar forward; EOF stays EOF.
document_next_char_boundary :: proc(doc: ^Document, offset: uint) -> uint {
	pos := document_clamp_char_boundary(doc, offset)
	n := uint(len(doc.text))
	if pos >= n {
		return n
	}
	p := pos + 1
	for p < n && !is_boundary(doc.text[:], p) {
		p += 1
	}
	return p
}

// ---------------------------------------------------------------------------
// Mutation

// document_apply_edit applies `edit` transactionally. applied is true iff the
// document changed (an empty valid edit counts). A rejection (out of bounds,
// unordered, interior-byte endpoint, malformed insertion) returns applied =
// false with err .None (or .Invalid_Utf8 for the insertion) and leaves the
// document unchanged. A resource error (.Overflow, .Out_Of_Memory) also leaves
// it unchanged. The insertion may borrow from this document: the new text and
// index are built in temporary storage before the old storage is released.
document_apply_edit :: proc(doc: ^Document, edit: Edit) -> (applied: bool, err: Error) {
 check_doc(doc)
 staged: Document
 ok, build_err := document_build_edit(&staged, doc, edit, doc.text.allocator)
 if !ok {return false, build_err}
 document_swap_contents(doc, &staged)
 document_destroy(&staged)
 return true, .None
}

// Builds an independent result while borrowing the source and insertion. The
// caller owns dst on success; dst is zero on rejection or failure.
// lifetime: doc and edit.insert are owned by the caller through this call.
document_build_edit :: proc(dst, doc: ^Document, edit: Edit, allocator: runtime.Allocator) -> (applied: bool, err: Error) {
	ensure(dst != doc, "result destination must differ from source")
	ensure(!dst.ready, "result destination already initialized")
	dst^ = {}
	check_doc(doc)
	n := uint(len(doc.text))
	if !edit_is_wf(edit, n) {
		return false, .None
	}
	if !is_boundary(doc.text[:], edit.from) || !is_boundary(doc.text[:], edit.to) {
		return false, .None
	}
	if !utf8.valid_string(edit.insert) {
		return false, .Invalid_Utf8
	}
	k := uint(len(edit.insert))
	kept := n - (edit.to - edit.from)
	if k > MAX_TEXT_LEN - kept { // kept <= n <= MAX_TEXT_LEN
		return false, .Overflow
	}
	buf, merr := make([dynamic]u8, 0, int(kept + k), allocator)
	if merr != nil {
		return false, .Out_Of_Memory
	}
	append(&buf, ..doc.text[:int(edit.from)])
	append(&buf, ..transmute([]u8)edit.insert)
	append(&buf, ..doc.text[int(edit.to):])
	starts, serr := build_line_starts(buf[:], allocator)
	if serr != .None {
		delete(buf)
		return false, serr
	}
	dst.text = buf
	dst.line_starts = starts
	dst.ready = true
	return true, .None
}

// ---------------------------------------------------------------------------
// Private helpers

@(private)
check_doc :: proc(doc: ^Document) {
	assert(doc.ready, "Document used before document_init")
}

@(private)
is_continuation :: proc(b: u8) -> bool {
	return (b & 0xC0) == 0x80
}

// Rust str::is_char_boundary for valid UTF-8: 0 and len are boundaries,
// anything past len is not.
@(private)
is_boundary :: proc(text: []u8, off: uint) -> bool {
	n := uint(len(text))
	if off == 0 || off == n {
		return true
	}
	if off > n {
		return false
	}
	return !is_continuation(text[int(off)])
}

// Allocates a fresh index [0, byte after each LF...] sized exactly.
@(private)
build_line_starts :: proc(text: []u8, allocator: runtime.Allocator) -> (starts: [dynamic]uint, err: Error) {
	if uint(len(text)) > MAX_TEXT_LEN {
		return nil, .Overflow
	}
	count := 1
	for b in text {
		if b == '\n' {
			count += 1
		}
	}
	merr: runtime.Allocator_Error
	starts, merr = make([dynamic]uint, 0, count, allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	append(&starts, 0)
	for b, i in text {
		if b == '\n' {
			append(&starts, uint(i + 1))
		}
	}
	return starts, .None
}

// Copies s into fresh storage; empty strings allocate nothing.
@(private)
clone_string :: proc(s: string, allocator: runtime.Allocator) -> (out: string, err: Error) {
	if len(s) == 0 {
		return "", .None
	}
	buf, merr := make([]u8, len(s), allocator)
	if merr != nil {
		return "", .Out_Of_Memory
	}
	copy(buf, transmute([]u8)s)
	return string(buf), .None
}
