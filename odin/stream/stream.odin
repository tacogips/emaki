// Package emaki_stream is the composer and streamed-history state machine.
//
// Port of crates/emaki-core/src/stream.rs at commit 6937479 (consumer semantics
// from emaki-gpui/src/kit/stream_composer.rs). No IO, GUI or verification
// runtime dependency. See design.md.
//
// Offsets are byte offsets held in `uint` (Rust `usize`) and are compared with
// the text length before they are converted to `int`. Edits and selections are
// the odin/document types. Composer and entry content are raw UTF-8 bytes; the
// composer has no line index.
//
// Ownership: the caller owns a Stream. Initialize with stream_init (the
// allocator is stored and must outlive the owner) and release with
// stream_destroy right after a successful init or clone (use `defer`). Plain
// struct assignment aliases storage; use stream_clone for a deep copy. A zeroed
// Stream is uninitialized. Borrowed text (stream_composer, Entry_View.content)
// expires on the next successful mutation of that buffer and on destruction.
// Inputs (edit text, chunks) may alias any live borrowed view; nothing is
// retained from caller storage.
//
// Storage: a geometrically grown table of pointers to separately owned,
// address-stable entries; each content buffer grows on its own. History growth
// copies pointers only, and appends copy O(total bytes) over a run.
package emaki_stream

import "base:runtime"
import "core:unicode/utf8"
import document "../document"

#assert(size_of(uint) == 8, "stream assumes 64-bit uint (Rust usize)")

// Shared with odin/document: .None, .Invalid_Utf8 (rejected before dispatch),
// .Overflow (checked arithmetic failed before wrapping), .Out_Of_Memory.
// Every non-None result leaves the whole Stream unchanged.
Error :: document.Error

Role :: enum u8 {
	System,
	User,
	Assistant,
}

Mode :: enum u8 {
	Normal,
	Insert,
	Replace,
	Visual,
	Visual_Line,
	Operator_Pending,
}

// Read-only snapshot of an entry; `content` borrows entry storage.
Entry_View :: struct {
	id:        u64,
	role:      Role,
	content:   string,
	streaming: bool,
}

@(private)
Buffer :: struct {
	data: []u8, // len(data) is the capacity
	n:    int, // used bytes
}

@(private)
Entry :: struct {
	id:        u64,
	role:      Role,
	streaming: bool,
	buf:       Buffer,
}

Stream :: struct {
	table:       []^Entry, // len(table) is the table capacity
	count:       int,
	next_id:     u64,
	composer:    Buffer,
	selection:   document.Selection,
	nav:         int, // valid only when has_nav
	has_nav:     bool,
	mode:        Mode,
	allocator:   runtime.Allocator,
	// Resource limits; real values are set by stream_init. Tests lower them to
	// reach overflow paths without huge allocations.
	max_bytes:   int,
	max_entries: int,
	ready:       bool,
}

// ---------------------------------------------------------------------------
// Lifetime

// stream_init makes the default state: empty history, next_id 0, empty
// composer, selection (0,0), no navigation, Insert mode. It allocates nothing.
stream_init :: proc(s: ^Stream, allocator := context.allocator) {
	ensure(!s.ready, "stream already initialized; call stream_destroy first")
	s^ = {}
	s.allocator = allocator
	s.mode = .Insert
	s.max_bytes = max(int)
	s.max_entries = max(int) / size_of(^Entry)
	s.ready = true
}

// stream_destroy releases every buffer, entry and the table once, then zeroes
// the owner. A zeroed owner is a no-op.
stream_destroy :: proc(s: ^Stream) {
	if !s.ready {
		return
	}
	for i in 0 ..< s.count {
		e := s.table[i]
		buffer_free(&e.buf, s.allocator)
		free(e, s.allocator)
	}
	if len(s.table) > 0 {
		delete(s.table, s.allocator)
	}
	buffer_free(&s.composer, s.allocator)
	s^ = {}
}

// stream_clone deep-copies src into an uninitialized dst. On failure dst stays
// zeroed and everything allocated so far is released.
stream_clone :: proc(dst: ^Stream, src: ^Stream, allocator := context.allocator) -> Error {
	ensure(dst != src, "cannot clone stream onto itself")
	check(src)
	ensure(!dst.ready, "destination stream already initialized; call stream_destroy first")
	out: Stream
	stream_init(&out, allocator)
	out.max_bytes = src.max_bytes
	out.max_entries = src.max_entries
	if src.count > 0 {
		tbl, err := make([]^Entry, src.count, allocator)
		if err != nil {
			return .Out_Of_Memory
		}
		out.table = tbl
	}
	for i in 0 ..< src.count {
		se := src.table[i]
		e, ok := entry_new(se.id, se.role, se.streaming, allocator)
		if !ok {
			stream_destroy(&out)
			return .Out_Of_Memory
		}
		out.table[i] = e
		out.count = i + 1
		if cerr := buffer_set_exact(&e.buf, se.buf.data[:se.buf.n], allocator); cerr != .None {
			stream_destroy(&out)
			return cerr
		}
	}
	if cerr := buffer_set_exact(&out.composer, src.composer.data[:src.composer.n], allocator); cerr != .None {
		stream_destroy(&out)
		return cerr
	}
	out.next_id = src.next_id
	out.selection = src.selection
	out.nav = src.nav
	out.has_nav = src.has_nav
	out.mode = src.mode
	dst^ = out
	return .None
}

// stream_equal compares logical values: option tags, ids, roles, flags and
// bytes. Capacities, addresses and allocators are ignored.
stream_equal :: proc(a, b: ^Stream) -> bool {
	check(a)
	check(b)
	if a.count != b.count ||
	   a.next_id != b.next_id ||
	   a.selection != b.selection ||
	   a.has_nav != b.has_nav ||
	   a.mode != b.mode {
		return false
	}
	if a.has_nav && a.nav != b.nav {
		return false
	}
	if string(a.composer.data[:a.composer.n]) != string(b.composer.data[:b.composer.n]) {
		return false
	}
	for i in 0 ..< a.count {
		x, y := a.table[i], b.table[i]
		if x.id != y.id || x.role != y.role || x.streaming != y.streaming {
			return false
		}
		if string(x.buf.data[:x.buf.n]) != string(y.buf.data[:y.buf.n]) {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// Queries

stream_count :: proc(s: ^Stream) -> uint {
	check(s)
	return uint(s.count)
}

stream_next_id :: proc(s: ^Stream) -> u64 {
	check(s)
	return s.next_id
}

// stream_entry_at borrows entry i; ok is false when i is past the end.
stream_entry_at :: proc(s: ^Stream, i: uint) -> (view: Entry_View, ok: bool) {
	check(s)
	if i >= uint(s.count) {
		return {}, false
	}
	e := s.table[int(i)]
	return Entry_View{e.id, e.role, string(e.buf.data[:e.buf.n]), e.streaming}, true
}

// stream_entry_by_id finds the entry with this id; ok is false for stale,
// future or unknown ids.
stream_entry_by_id :: proc(s: ^Stream, id: u64) -> (view: Entry_View, ok: bool) {
	check(s)
	e := lookup(s, id)
	if e == nil {
		return {}, false
	}
	return Entry_View{e.id, e.role, string(e.buf.data[:e.buf.n]), e.streaming}, true
}

// stream_composer borrows the draft bytes (always valid UTF-8).
stream_composer :: proc(s: ^Stream) -> string {
	check(s)
	return string(s.composer.data[:s.composer.n])
}

stream_selection :: proc(s: ^Stream) -> document.Selection {
	check(s)
	return s.selection
}

// stream_nav_index returns the history navigation index; ok is false if absent
// (zero is a valid index).
stream_nav_index :: proc(s: ^Stream) -> (idx: uint, ok: bool) {
	check(s)
	if !s.has_nav {
		return 0, false
	}
	return uint(s.nav), true
}

stream_mode :: proc(s: ^Stream) -> Mode {
	check(s)
	return s.mode
}

// stream_set_mode sets the mode directly (Rust's pub vim_mode field).
stream_set_mode :: proc(s: ^Stream, mode: Mode) {
	check(s)
	s.mode = mode
}

// stream_is_well_formed is Rust's is_well_formed exactly: both selection
// endpoints <= composer length, every id < next_id, ids pairwise distinct.
// It does not require dense ids, scalar-aligned selections or valid navigation.
stream_is_well_formed :: proc(s: ^Stream) -> bool {
	check(s)
	n := uint(s.composer.n)
	if s.selection.anchor > n || s.selection.head > n {
		return false
	}
	dense := true
	for i in 0 ..< s.count {
		e := s.table[i]
		if e.id >= s.next_id {
			return false
		}
		if e.id != u64(i) {
			dense = false
		}
	}
	if dense {
		return true
	}
	for i in 0 ..< s.count {
		for j in 0 ..< i {
			if s.table[j].id == s.table[i].id {
				return false
			}
		}
	}
	return true
}

// stream_composer_to_document copies the draft into an uninitialized Document.
stream_composer_to_document :: proc(s: ^Stream, doc: ^document.Document, allocator := context.allocator) -> Error {
	check(s)
	return document.document_init(doc, string(s.composer.data[:s.composer.n]), allocator)
}

// ---------------------------------------------------------------------------
// Transitions

// stream_edit_composer applies a composer edit. A malformed insertion is
// .Invalid_Utf8 and nothing changes. An edit that is unordered, past the end or
// not on scalar boundaries is ignored entirely, selection included:
// (applied false, .None). On acceptance the selection is next_sel with each
// endpoint clamped independently to the new byte length, even for an empty
// edit.
stream_edit_composer :: proc(s: ^Stream, edit: document.Edit, next_sel: document.Selection) -> (applied: bool, err: Error) {
	check(s)
	if !utf8.valid_string(edit.insert) {
		return false, .Invalid_Utf8
	}
	old_len := uint(s.composer.n)
	text := s.composer.data[:s.composer.n]
	if !document.edit_is_wf(edit, old_len) || !is_boundary(text, edit.from) || !is_boundary(text, edit.to) {
		return false, .None
	}
	from, to := int(edit.from), int(edit.to)
	removed := to - from
	kept := s.composer.n - removed
	if len(edit.insert) > s.max_bytes - kept {
		return false, .Overflow
	}
	new_len := kept + len(edit.insert)
	if removed == 0 && len(edit.insert) == 0 {
		s.selection = document.selection_clamp(next_sel, uint(new_len))
		return true, .None
	}
	staged: Buffer
	if new_len > 0 {
		data, merr := make([]u8, new_len, s.allocator)
		if merr != nil {
			return false, .Out_Of_Memory
		}
		copy(data, text[:from])
		copy(data[from:], transmute([]u8)edit.insert)
		copy(data[from + len(edit.insert):], text[to:])
		staged = Buffer{data, new_len}
	}
	buffer_free(&s.composer, s.allocator)
	s.composer = staged
	s.selection = document.selection_clamp(next_sel, uint(new_len))
	return true, .None
}

// stream_submit_composer moves a nonempty draft into a new User entry and
// returns its id. An empty draft returns ok false and changes nothing. The
// selection resets to (0,0); navigation and mode are kept.
stream_submit_composer :: proc(s: ^Stream) -> (id: u64, ok: bool, err: Error) {
	check(s)
	if s.composer.n == 0 {
		return 0, false, .None
	}
	if s.next_id == max(u64) {
		return 0, false, .Overflow
	}
	e, err_entry := prepare_entry(s, .User, false)
	if err_entry != .None {
		return 0, false, err_entry
	}
	// Commit: nothing below can fail.
	e.buf = s.composer
	s.composer = {}
	s.table[s.count] = e
	s.count += 1
	id = s.next_id
	s.next_id += 1
	s.selection = {}
	return id, true, .None
}

// stream_start_stream appends a streaming, empty Assistant entry and returns
// its id. The draft and selection are kept.
stream_start_stream :: proc(s: ^Stream) -> (id: u64, err: Error) {
	check(s)
	if s.next_id == max(u64) {
		return 0, .Overflow
	}
	e, err_entry := prepare_entry(s, .Assistant, true)
	if err_entry != .None {
		return 0, err_entry
	}
	s.table[s.count] = e
	s.count += 1
	id = s.next_id
	s.next_id += 1
	return id, .None
}

// stream_append_by_id appends chunk to the entry with this id if it is still
// streaming. Missing, finished and future ids are ignored (applied false, .None).
// A malformed chunk is .Invalid_Utf8 even for a stale target.
stream_append_by_id :: proc(s: ^Stream, id: u64, chunk: string) -> (applied: bool, err: Error) {
	check(s)
	if !utf8.valid_string(chunk) {
		return false, .Invalid_Utf8
	}
	e := lookup(s, id)
	if e == nil || !e.streaming {
		return false, .None
	}
	if len(chunk) == 0 {
		return true, .None
	}
	if len(chunk) > s.max_bytes - e.buf.n {
		return false, .Overflow
	}
	need := e.buf.n + len(chunk)
	if need <= len(e.buf.data) {
		copy(e.buf.data[e.buf.n:], transmute([]u8)chunk) // memmove: overlap-safe
		e.buf.n = need
		return true, .None
	}
	new_cap, cok := grow_capacity(len(e.buf.data), need, s.max_bytes, MIN_BYTES)
	if !cok {
		return false, .Overflow
	}
	data, merr := make([]u8, new_cap, s.allocator)
	if merr != nil {
		return false, .Out_Of_Memory
	}
	// Old bytes stay live while chunk (possibly aliasing them) is copied.
	copy(data, e.buf.data[:e.buf.n])
	copy(data[e.buf.n:], transmute([]u8)chunk)
	old := e.buf
	e.buf = Buffer{data, need}
	buffer_free(&old, s.allocator)
	return true, .None
}

// stream_finish_by_id clears streaming on the entry with this id. matched is
// false for stale or unknown ids; repeated finishes are harmless.
stream_finish_by_id :: proc(s: ^Stream, id: u64) -> (matched: bool) {
	check(s)
	e := lookup(s, id)
	if e == nil {
		return false
	}
	e.streaming = false
	return true
}

// stream_navigate_history selects min(idx, count-1) and switches to Normal
// mode. An empty history is unchanged (applied false). The draft is untouched.
stream_navigate_history :: proc(s: ^Stream, idx: uint) -> (applied: bool) {
	check(s)
	if s.count == 0 {
		return false
	}
	s.nav = int(min(idx, uint(s.count - 1)))
	s.has_nav = true
	s.mode = .Normal
	return true
}

// stream_submit_text is the consumer submit (stream_composer.rs `submit`):
// empty text is skipped; otherwise the whole draft is replaced by text with the
// cursor at text's byte length, then the draft is submitted. The two steps are
// separate commit points: if the submit fails, the replaced draft stays.
stream_submit_text :: proc(s: ^Stream, text: string) -> (id: u64, ok: bool, err: Error) {
	check(s)
	if len(text) == 0 {
		return 0, false, .None
	}
	edit := document.Edit{0, uint(s.composer.n), text}
	if _, eerr := stream_edit_composer(s, edit, document.selection_cursor(uint(len(text)))); eerr != .None {
		return 0, false, eerr
	}
	return stream_submit_composer(s)
}

// stream_snapshot deep-copies the history for a consumer; independent of s.
stream_snapshot :: proc(dst: ^Stream, s: ^Stream, allocator := context.allocator) -> Error {
	return stream_clone(dst, s, allocator)
}

// ---------------------------------------------------------------------------
// Private helpers

MIN_BYTES :: 16
MIN_SLOTS :: 8

@(private)
check :: proc(s: ^Stream) {
	assert(s.ready, "Stream used before stream_init")
}

@(private)
is_continuation :: proc(b: u8) -> bool {
	return (b & 0xC0) == 0x80
}

// Rust str::is_char_boundary for valid UTF-8.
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

// Reachable owners are dense (entry i has id i), so lookup compares the id with
// the count before indexing. The stored id is double-checked.
@(private)
lookup :: proc(s: ^Stream, id: u64) -> ^Entry {
	if id >= u64(s.count) {
		return nil
	}
	e := s.table[int(id)]
	if e.id != id {
		return nil
	}
	return e
}

// grow_capacity chooses a capacity >= needed and <= limit: double the old
// capacity (at least `floor`) when that does not overflow the limit, else the
// exact need. ok is false only when needed itself exceeds limit.
@(private)
grow_capacity :: proc(old_cap, needed, limit, floor: int) -> (new_cap: int, ok: bool) {
	if needed > limit || needed < 0 {
		return 0, false
	}
	new_cap = max(floor, needed)
	if old_cap <= limit / 2 {
		new_cap = max(new_cap, old_cap * 2)
	}
	if new_cap > limit {
		new_cap = needed
	}
	return new_cap, true
}

// Allocate the stable node first. Successful table growth is the final
// fallible step so a rejected call preserves the table and all borrows.
@(private)
prepare_entry :: proc(s: ^Stream, role: Role, streaming: bool) -> (^Entry, Error) {
	if s.count >= s.max_entries {return nil, .Overflow}
	e, ok := entry_new(s.next_id, role, streaming, s.allocator)
	if !ok {return nil, .Out_Of_Memory}
	if err := reserve_entry(s); err != .None {
		free(e, s.allocator)
		return nil, err
	}
	return e, .None
}

// reserve_entry makes room for one more table slot without publishing.
@(private)
reserve_entry :: proc(s: ^Stream) -> Error {
	if s.count >= s.max_entries {
		return .Overflow
	}
	if s.count < len(s.table) {
		return .None
	}
	new_cap, ok := grow_capacity(len(s.table), s.count + 1, s.max_entries, MIN_SLOTS)
	if !ok {
		return .Overflow
	}
	tbl, err := make([]^Entry, new_cap, s.allocator)
	if err != nil {
		return .Out_Of_Memory
	}
	copy(tbl, s.table[:s.count]) // pointers only
	if len(s.table) > 0 {
		delete(s.table, s.allocator)
	}
	s.table = tbl
	return .None
}

@(private)
entry_new :: proc(id: u64, role: Role, streaming: bool, allocator: runtime.Allocator) -> (^Entry, bool) {
	e, err := new(Entry, allocator)
	if err != nil {
		return nil, false
	}
	e.id = id
	e.role = role
	e.streaming = streaming
	return e, true
}

@(private)
buffer_free :: proc(b: ^Buffer, allocator: runtime.Allocator) {
	if len(b.data) > 0 {
		delete(b.data, allocator)
	}
	b^ = {}
}

// Copies bytes into an empty buffer, sized exactly; empty input allocates nothing.
@(private)
buffer_set_exact :: proc(b: ^Buffer, bytes: []u8, allocator: runtime.Allocator) -> Error {
	if len(bytes) == 0 {
		return .None
	}
	data, err := make([]u8, len(bytes), allocator)
	if err != nil {
		return .Out_Of_Memory
	}
	copy(data, bytes)
	b^ = Buffer{data, len(bytes)}
	return .None
}
