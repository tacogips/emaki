// Package document_view is a reusable read-only document model: a stream,
// plain text or rich text becomes one committed generation (UTF-8 text, line
// ownership, marks and a directed selection) held by the existing editor
// engine, with scroll anchoring, search and a combined text/media selection
// frame for the lasso controller.
//
// Boundary. No rendering, GPU, window, playback or text input lives here. The
// text surface keeps IME, hit testing and caret stops; this package accepts
// only a directed selection. Native layout composition stays with the
// importing consumer (see darwin_oracle).
//
// Ownership. A View is a zeroable handle to private storage. Nothing returned
// borrows more than documented: strings and slices are read-only views that
// end at the next successful relevant write, pair retirement or destroy.
// Calls are serialized on one owner thread and never reentered.
//
// Allocators. `allocator` serves every recoverable staging allocation.
// `map_allocator` serves the heightmap, whose setters trap on exhaustion; it
// must be reliable and outlive the view. Recovery is never claimed for it.
package document_view

import "base:runtime"
import "core:unicode/utf8"
import "../decor"
import "../document"
import "../editor"
import "../heightmap"
import hl "../highlight"
import "../lasso"
import "../rich"
import "../stream"

Allocator :: runtime.Allocator

Error :: enum u8 {
	None,
	Uninitialized,
	Missing_Source,
	Wrong_Source,
	Obsolete,
	Unavailable,
	Invalid_Config,
	Invalid_Utf8,
	Invalid_Data,
	Overflow,
	Out_Of_Memory,
}

Kind :: enum u8 {
	None,
	Text,
	Rich,
	Stream,
	Entries,
}

Text_Source :: struct {
	text:     string,
	language: hl.Language_Id,
}

Rich_Source :: struct {
	text:       string,
	store:      ^rich.Rich_Store,
	foreground: Maybe(decor.Rgba),
}

// Source is borrowed for one call only; nothing is retained.
Source :: union {
	Text_Source,
	Rich_Source,
	^stream.Stream,
	[]stream.Entry_View,
}

Layer :: enum u8 {
	Rich,
	Search,
}

OWNER_RICH :: "document-rich"
OWNER_SEARCH :: "document-search"

@(private)
Gen :: struct {
	engine:  editor.Engine,
	entries: []Entry,
	sorted:  []Id_Ord, // empty when dense
	dense:   bool,
	query:   string, // owned
}

@(private)
Window :: enum u8 {
	Closed,
	Open, // a build attempt failed: the identical key may retry
	Committed,
}

@(private)
Pair :: struct {
	revision: u64,
	live:     Live,
	targets:  []lasso.Target,
	blocks:   []lasso.Block,
}

@(private)
State :: struct {
	allocator:     Allocator,
	map_allocator: Allocator,
	kind:          Kind,
	gen:           ^Gen,
	version:       u64, // producer version of the bound feed
	generation:    u64,
	anchor:        Maybe(Anchor),
	ctl:           lasso.Controller,
	revision:      u64, // last issued combined revision
	pair:          Pair,
	has_pair:      bool,
	hw:            Live, // high-water identity with its canonical Live
	has_hw:        bool,
	window:        Window,
}

// View is the zeroable opaque handle.
View :: struct {
	s: ^State,
}

// ---------------------------------------------------------------------------
// Lifecycle

// init starts a view with no source. v must be zero (fresh or destroyed).
init :: proc(v: ^View, allocator := context.allocator, map_allocator: Allocator = {}) -> Error {
	if v == nil || v.s != nil {
		return .Invalid_Config
	}
	st, err := new(State, allocator)
	if err != nil {
		return .Out_Of_Memory
	}
	st.allocator = allocator
	st.map_allocator = map_allocator if map_allocator.procedure != nil else allocator
	lasso.controller_init(&st.ctl, allocator)
	v.s = st
	return .None
}

// destroy is idempotent. A selection returned as Emitted stays with the
// caller until lasso.selection_destroy.
destroy :: proc(v: ^View) {
	if v == nil || v.s == nil {
		return
	}
	s := v.s
	retire_pair(s)
	lasso.controller_destroy(&s.ctl)
	gen_destroy(s.gen, s.allocator)
	a := s.allocator
	free(s, a)
	v.s = nil
}

@(private)
gen_destroy :: proc(g: ^Gen, a: Allocator) {
	if g == nil {
		return
	}
	editor.engine_destroy(&g.engine)
	if g.entries != nil {
		delete(g.entries, a)
	}
	if g.sorted != nil {
		delete(g.sorted, a)
	}
	if len(g.query) > 0 {
		delete(g.query, a)
	}
	free(g, a)
}

@(private)
retire_pair :: proc(s: ^State) {
	if !s.has_pair {
		return
	}
	if s.pair.targets != nil {
		delete(s.pair.targets, s.allocator)
	}
	if s.pair.blocks != nil {
		delete(s.pair.blocks, s.allocator)
	}
	s.pair = {}
	s.has_pair = false
}

// Guards for writes after init/set_source have handled their own cases.
@(private)
bound :: proc(v: ^View) -> (s: ^State, err: Error) {
	if v == nil || v.s == nil {
		return nil, .Uninitialized
	}
	if v.s.kind == .None || v.s.gen == nil {
		return v.s, .Missing_Source
	}
	return v.s, .None
}

// advance increments the checked generation and retires the pair. Callers
// check room (generation_room) before mutating anything.
@(private)
advance :: proc(s: ^State) {
	s.generation += 1
	retire_pair(s)
	s.window = .Closed
}

@(private)
generation_room :: proc(s: ^State) -> bool {
	return s.generation < max(u64)
}

@(private)
from_editor :: proc(e: editor.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Invalid_Utf8:
		return .Invalid_Utf8
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Invalid_Config:
		return .Invalid_Config
	}
	return .Invalid_Data
}

@(private)
from_lasso :: proc(e: lasso.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Missing_Block:
		return .Unavailable
	case .Invalid_Utf8:
		return .Invalid_Utf8
	case .Invalid_Data:
		return .Invalid_Data
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Invalid_Data
}

// ---------------------------------------------------------------------------
// Source transactions

@(private)
Stage :: struct {
	src:    Source,
	query:  string,
	prev:   ^Gen,
	carry:  bool, // carry selection from prev (refresh); viewport always carries
	anchor: Maybe(Anchor),
}

// stage_gen builds one complete private generation. On error nothing it
// allocated survives and the caller's state is untouched.
@(private)
stage_gen :: proc(s: ^State, st: Stage) -> (^Gen, Error) {
	alloc := s.allocator
	g, nerr := new(Gen, alloc)
	if nerr != nil {
		return nil, .Out_Of_Memory
	}
	published := false
	defer if !published {
		gen_destroy(g, alloc)
	}

	body: string
	join: []u8
	defer if join != nil {
		delete(join, alloc)
	}
	cfg := editor.config_default()
	cfg.read_only = true
	cfg.line_numbers = false
	cfg.vim_enabled = true
	store: ^rich.Rich_Store
	fg: Maybe(decor.Rgba)

	switch x in st.src {
	case Text_Source:
		if !valid_utf8(x.text) {
			return nil, .Invalid_Utf8
		}
		body = x.text
		cfg.language = x.language
	case Rich_Source:
		if !valid_utf8(x.text) {
			return nil, .Invalid_Utf8
		}
		body = x.text
		store = x.store
		fg = x.foreground
	case ^stream.Stream:
		jn, berr := build_entries(g, Feed{src = x}, alloc)
		if berr != .None {
			return nil, berr
		}
		join = jn
		body = string(join)
	case []stream.Entry_View:
		jn, berr := build_entries(g, Feed{entries = x}, alloc)
		if berr != .None {
			return nil, berr
		}
		join = jn
		body = string(join)
	case:
		return nil, .Invalid_Data
	}

	// Rich marks are validated and staged before the engine exists.
	rich_staged: []decor.Mark
	defer if rich_staged != nil {
		delete(rich_staged, alloc)
	}
	if store != nil {
		ms, merr := rich_marks(store, body, fg, alloc)
		if merr != .None {
			return nil, merr
		}
		rich_staged = ms
	}
	hits: []decor.Mark
	defer if hits != nil {
		delete(hits, alloc)
	}
	if len(st.query) > 0 {
		hs, herr := search_marks(body, st.query, alloc)
		if herr != .None {
			return nil, herr
		}
		hits = hs
		qc, cerr := clone_string(st.query, alloc)
		if cerr != .None {
			return nil, cerr
		}
		g.query = qc
	}

	if eerr := editor.engine_init(&g.engine, body, cfg, alloc, s.map_allocator); eerr != .None {
		return nil, from_editor(eerr)
	}
	if st.prev != nil {
		editor.engine_set_viewport_height(&g.engine, editor.engine_viewport_height(&st.prev.engine))
		if st.carry {
			editor.engine_set_selection(&g.engine, editor.engine_selection(&st.prev.engine))
		}
	}
	if store != nil {
		if merr := editor.engine_set_marks(&g.engine, OWNER_RICH, rich_staged); merr != .None {
			return nil, from_editor(merr)
		}
	}
	if len(hits) > 0 {
		if merr := editor.engine_set_marks(&g.engine, OWNER_SEARCH, hits); merr != .None {
			return nil, from_editor(merr)
		}
	}
	if a, ok := st.anchor.?; ok {
		restore_anchor(g, a)
	}
	published = true
	return g, .None
}

@(private)
valid_utf8 :: proc(str: string) -> bool {
	return utf8.valid_string(str)
}

@(private)
clone_string :: proc(str: string, a: Allocator) -> (out: string, err: Error) {
	if len(str) == 0 {
		return "", .None
	}
	buf, merr := make([]u8, len(str), a)
	if merr != nil {
		return "", .Out_Of_Memory
	}
	copy(buf, str)
	return string(buf), .None
}

// commit installs a staged generation: retire frame borrows first, then
// swap, then destroy the old engine.
@(private)
commit_gen :: proc(s: ^State, g: ^Gen) {
	retire_pair(s)
	old := s.gen
	s.gen = g
	s.generation += 1
	s.window = .Closed
	gen_destroy(old, s.allocator)
}

// set_source binds or replaces the source. Replacement cancels an active
// stroke and returns that cancellation (zero Event otherwise).
set_source :: proc(v: ^View, src: Source) -> (ev: lasso.Event, err: Error) {
	if v == nil || v.s == nil {
		return {}, .Uninitialized
	}
	s := v.s
	kind, kerr := check_source(src)
	if kerr != .None {
		return {}, kerr
	}
	if !generation_room(s) {
		return {}, .Overflow
	}
	g, serr := stage_gen(s, Stage{src = src, prev = s.gen})
	if serr != .None {
		return {}, serr
	}
	commit_gen(s, g)
	s.kind = kind
	s.version = 0
	s.anchor = nil
	return lasso.controller_escape(&s.ctl), .None
}

@(private)
check_source :: proc(src: Source) -> (Kind, Error) {
	switch x in src {
	case Text_Source:
		return .Text, .None
	case Rich_Source:
		if x.store == nil || !x.store.ready {
			return .None, .Invalid_Data
		}
		return .Rich, .None
	case ^stream.Stream:
		if x == nil || !x.ready {
			return .None, .Invalid_Data
		}
		return .Stream, .None
	case []stream.Entry_View:
		return .Entries, .None
	}
	return .None, .Invalid_Data
}

// refresh_stream commits a greater producer version of the bound stream.
refresh_stream :: proc(v: ^View, st: ^stream.Stream, version: u64) -> Error {
	return refresh(v, .Stream, st, nil, version)
}

// refresh_entries commits a greater producer version of an entries feed.
refresh_entries :: proc(v: ^View, entries: []stream.Entry_View, version: u64) -> Error {
	return refresh(v, .Entries, nil, entries, version)
}

@(private)
refresh :: proc(v: ^View, want: Kind, st: ^stream.Stream, entries: []stream.Entry_View, version: u64) -> Error {
	s, gerr := bound(v)
	if gerr != .None {
		return gerr
	}
	if s.kind != want {
		return .Wrong_Source
	}
	if version < s.version {
		return .Obsolete
	}
	if version == s.version {
		return .None
	}
	src: Source
	if want == .Stream {
		if st == nil || !st.ready {
			return .Invalid_Data
		}
		src = st
	} else {
		src = entries
	}
	if !generation_room(s) {
		return .Overflow
	}
	prev := s.gen
	anchor, pending := s.anchor.?
	if !pending {
		anchor = capture_anchor(prev)
	}
	g, serr := stage_gen(s, Stage{src = src, query = prev.query, prev = prev, carry = true, anchor = anchor})
	if serr != .None {
		return serr
	}
	commit_gen(s, g)
	s.version = version
	s.anchor = anchor
	return .None
}

// ---------------------------------------------------------------------------
// Model queries (misses never read as zero or empty)

text :: proc(v: ^View) -> (string, bool) {
	s, e := bound(v)
	if e != .None {
		return "", false
	}
	return editor.engine_text(&s.gen.engine), true
}

generation :: proc(v: ^View) -> u64 {
	if v == nil || v.s == nil || v.s.kind == .None {
		return 0
	}
	return v.s.generation
}

source_kind :: proc(v: ^View) -> Kind {
	if v == nil || v.s == nil {
		return .None
	}
	return v.s.kind
}

version :: proc(v: ^View) -> u64 {
	if v == nil || v.s == nil {
		return 0
	}
	return v.s.version
}

language :: proc(v: ^View) -> (hl.Language_Id, bool) {
	s, e := bound(v)
	if e != .None {
		return {}, false
	}
	return editor.engine_language(&s.gen.engine), true
}

line_count :: proc(v: ^View) -> (uint, bool) {
	s, e := bound(v)
	if e != .None {
		return 0, false
	}
	return document.document_line_count(editor.engine_doc(&s.gen.engine)), true
}

// line_range is the byte range of one line without its LF.
line_range :: proc(v: ^View, line: uint) -> (r: document.Range, ok: bool) {
	s, e := bound(v)
	if e != .None {
		return {}, false
	}
	doc := editor.engine_doc(&s.gen.engine)
	if line >= document.document_line_count(doc) {
		return {}, false
	}
	return document.document_line_range(doc, line), true
}

// block_of returns the block ID and absolute block start owning a line. Text
// and rich sources use the line number as the ID. An empty stream has no
// block even for line 0.
block_of :: proc(v: ^View, line: uint) -> (id: u64, start: uint, ok: bool) {
	s, e := bound(v)
	if e != .None {
		return 0, 0, false
	}
	id, start, _, ok = block_at(s, line)
	return
}

// Return the complete block interval from a single entry lookup. Validation
// can reuse the line range it already checked against the source document.
@(private)
block_at :: proc(s: ^State, line: uint, known: Maybe(document.Range) = nil) -> (id: u64, start, end: uint, ok: bool) {
	g := s.gen
	doc := editor.engine_doc(&g.engine)
	if line >= document.document_line_count(doc) {
		return 0, 0, 0, false
	}
	if s.kind == .Text || s.kind == .Rich {
		lr, have := known.?
		if !have {
			lr = document.document_line_range(doc, line)
		}
		return u64(line), lr.from, lr.to, true
	}
	ord, found := entry_of_line(g, line)
	if !found {
		return 0, 0, 0, false
	}
	en := &g.entries[int(ord)]
	return en.id, en.start, en.end, true
}

entry_count :: proc(v: ^View) -> (uint, bool) {
	s, e := bound(v)
	if e != .None || (s.kind != .Stream && s.kind != .Entries) {
		return 0, false
	}
	return uint(len(s.gen.entries)), true
}

entry_at :: proc(v: ^View, ordinal: uint) -> (Entry, bool) {
	s, e := bound(v)
	if e != .None || (s.kind != .Stream && s.kind != .Entries) || ordinal >= uint(len(s.gen.entries)) {
		return {}, false
	}
	return s.gen.entries[int(ordinal)], true
}

entry :: proc(v: ^View, id: u64) -> (Entry, bool) {
	s, e := bound(v)
	if e != .None || (s.kind != .Stream && s.kind != .Entries) {
		return {}, false
	}
	ord, ok := entry_ordinal(s.gen, id)
	if !ok {
		return {}, false
	}
	return s.gen.entries[int(ord)], true
}

last_line :: proc(v: ^View, id: u64) -> (uint, bool) {
	en, ok := entry(v, id)
	if !ok {
		return 0, false
	}
	return en.first_line + (en.line_count - 1), true
}

// ---------------------------------------------------------------------------
// Selection

selection :: proc(v: ^View) -> (document.Selection, bool) {
	s, e := bound(v)
	if e != .None {
		return {}, false
	}
	return editor.engine_selection(&s.gen.engine), true
}

selected_text :: proc(v: ^View) -> (string, bool) {
	s, e := bound(v)
	if e != .None {
		return "", false
	}
	return editor.engine_selected_text(&s.gen.engine), true
}

// set_selection forwards a directed selection to the engine (floored to
// scalar boundaries, clamped to EOF). A change advances the generation once.
set_selection :: proc(v: ^View, sel: document.Selection) -> Error {
	s, gerr := bound(v)
	if gerr != .None {
		return gerr
	}
	g := s.gen
	doc := editor.engine_doc(&g.engine)
	want := document.Selection {
		document.document_clamp_char_boundary(doc, sel.anchor),
		document.document_clamp_char_boundary(doc, sel.head),
	}
	if want == editor.engine_selection(&g.engine) {
		return .None
	}
	if !generation_room(s) {
		return .Overflow
	}
	editor.engine_set_selection(&g.engine, want)
	advance(s)
	return .None
}

// ---------------------------------------------------------------------------
// Heightmap reads

line_start :: proc(v: ^View, line: uint) -> (f32, bool) {
	s, e := bound(v)
	if e != .None {
		return 0, false
	}
	hm := editor.engine_heightmap(&s.gen.engine)
	if line >= heightmap.line_count(hm) {
		return 0, false
	}
	return heightmap.line_start(hm, line), true
}

total_height :: proc(v: ^View) -> (f32, bool) {
	s, e := bound(v)
	if e != .None {
		return 0, false
	}
	return heightmap.total_height(editor.engine_heightmap(&s.gen.engine)), true
}

scroll_top :: proc(v: ^View) -> (f32, bool) {
	s, e := bound(v)
	if e != .None {
		return 0, false
	}
	return editor.engine_scroll_top(&s.gen.engine), true
}

viewport_height :: proc(v: ^View) -> (f32, bool) {
	s, e := bound(v)
	if e != .None {
		return 0, false
	}
	return editor.engine_viewport_height(&s.gen.engine), true
}

// ---------------------------------------------------------------------------
// Marks (read from the engine's decoration store; no second store)

mark_count :: proc(v: ^View, layer: Layer) -> (uint, bool) {
	s, e := bound(v)
	if e != .None {
		return 0, false
	}
	marks, _ := decor.store_owner_marks(editor.engine_decor(&s.gen.engine), layer_owner(layer))
	return uint(len(marks)), true
}

mark_at :: proc(v: ^View, layer: Layer, ordinal: uint) -> (decor.Mark, bool) {
	s, e := bound(v)
	if e != .None {
		return {}, false
	}
	marks, _ := decor.store_owner_marks(editor.engine_decor(&s.gen.engine), layer_owner(layer))
	if ordinal >= uint(len(marks)) {
		return {}, false
	}
	return marks[int(ordinal)], true
}

@(private)
layer_owner :: proc(l: Layer) -> string {
	return OWNER_RICH if l == .Rich else OWNER_SEARCH
}
