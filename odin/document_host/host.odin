package document_host

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:slice"
import "core:unicode/utf8"

import "../decor"
import "../document"
import dv "../document_view"
import "../lasso"
import "../rich"
import "../stream"
import "../vim"

Allocator :: runtime.Allocator

Error :: enum u8 {
	None,
	Uninitialized,
	Busy,
	Missing_Source,
	Wrong_Source,
	Obsolete,
	Unavailable,
	Invalid_Config,
	Invalid_Utf8,
	Invalid_Data,
	Overflow,
	Out_Of_Memory,
	Read_Only,
	Copy_Failed,
	Needs_Layout,
}

Copy_Sink :: struct {
	user:  rawptr,
	write: proc(user: rawptr, text: string) -> bool,
}

Config :: struct {
	allocator:     Allocator, // recoverable allocations; zero means context.allocator
	map_allocator: Allocator, // reliable allocator for heightmap storage; zero means allocator
	vim_disabled:  bool, // Vim is on by default
	sink:          Copy_Sink,
}

Mode :: enum u8 {
	Normal,
	Visual,
}

Special :: enum u8 {
	None,
	Escape,
	Left,
	Right,
	Up,
	Down,
	Home,
	End,
}

Key_Input :: struct {
	rune:    rune, // printable key, zero for a special key
	special: Special,
	cmd:     bool,
	ctrl:    bool,
	alt:     bool,
	shift:   bool,
}

Edit_Kind :: enum u8 {
	Insert,
	Mark,
	Paste,
	Cut,
	Delete,
	Drop,
	Undo,
	Redo,
	Replace,
}

Platform_Selection :: struct {
	range:    Range16,
	reversed: bool,
}

Input :: union {
	Focus,
	Key_Input,
	Edit_Kind, // explicit platform edit selector or text-system attempt
	Platform_Selection,
}

Focus :: distinct bool

Result :: struct {
	err:               Error,
	consumed:          bool,
	selection_changed: bool,
	copied:            bool,
	copied_bytes:      int,
	redraw:            bool,
	read_only:         bool, // an edit attempt was rejected
	needs_layout:      bool, // the key needs visual rows that are not published
	event:             lasso.Event, // cancellation from a committed replacement or refresh
}

// Stats are deterministic Host publication work counters. They saturate
// rather than wrap. measures counts calls that reach the model measure;
// publications counts successful publishes.
Stats :: struct {
	samples:      u64,
	measures:     u64,
	publications: u64,
	installs:     u64,
	stages:       u64,
}

@(private)
bump_stat :: proc(c: ^u64) {
	if c^ < max(u64) {
		c^ += 1
	}
}

// stats returns a snapshot of the publication work counters.
stats :: proc(h: ^Host) -> (Stats, bool) {
	if h == nil || h.s == nil || h.s.busy {
		return {}, false
	}
	return h.s.stats, true
}

Snapshot :: struct {
	dragging: bool,
	has_preferred_x: bool,
	preferred_x: f64,
	kind:         dv.Kind,
	version:      u64,
	source_epoch: u64,
	generation:   u64,
	selection:    document.Selection,
	mode:         Mode,
	focused:      bool,
	vim:          Vim_State,
	stroke:       dv.Stroke,
}

@(private)
State :: struct {
	allocator:   Allocator,
	view:        dv.View,
	lifetime:    u64,
	epoch:       u64,
	focused:     bool,
	vim_enabled: bool,
	mode:        Mode,
	vim:         Vim_State,
	sink:        Copy_Sink,
	index:       Index16,
	index_epoch: u64,
	index_ok:    bool,
	anchors: []Media_Anchor,
	rich_store:  rich.Rich_Store, // cloned rich source; ready only for a Rich bind
	busy:        bool,
	layout:      Layout,
	layout_measured: bool, // active rows passed a stable final sampled measurement
	staged_layout: Layout,
	sample_installed: bool,
	staged_reuse_generation: u64,
	staged_reuse_revision: u64,
	row_revision: u64, // changes on invalidation or successful row installation
	pref_x:      f64,
	pref_ok:     bool,
	pref_keep:   bool,
	dragging:    bool,
	metrics:     Metrics,
	configured:  bool,
	sample_serial: u64,
	sample_open: bool,
	publication_live: dv.Live,
	publication_revision: u64,
	stats:           Stats,
	hop_targets:     []Hop_Target,
	hop_active:      bool,
	hop_count:       int,
	initial_top:     bool,
}

// Host is the zeroable opaque handle. Address-stable and move-only after init.
Host :: struct {
	s: ^State,
}

@(private)
lifetime_sequence: u64

// Saturate permanently at exhaustion: wrapping would reuse a live or retired lifetime.
@(private)
next_lifetime :: proc(sequence: ^u64) -> (u64, bool) {
	for {
		old := intrinsics.atomic_load(sequence)
		if old == max(u64) {
			return 0, false
		}
		if _, swapped := intrinsics.atomic_compare_exchange_strong(sequence, old, old + 1); swapped {
			return old + 1, true
		}
	}
}

@(private)
from_dv :: proc(e: dv.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Uninitialized:
		return .Uninitialized
	case .Missing_Source:
		return .Missing_Source
	case .Wrong_Source:
		return .Wrong_Source
	case .Obsolete:
		return .Obsolete
	case .Unavailable:
		return .Unavailable
	case .Invalid_Config:
		return .Invalid_Config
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

host_init :: proc(h: ^Host, cfg: Config = {}) -> Error {
	if h == nil {
		return .Uninitialized
	}
	if h.s != nil {
		return .Invalid_Config
	}
	a := cfg.allocator
	if a.procedure == nil {
		a = context.allocator
	}
	m := cfg.map_allocator
	if m.procedure == nil {
		m = a
	}
	// Mint the lifetime first: it is never reused, even after a failed init.
	id, minted := next_lifetime(&lifetime_sequence)
	if !minted {
		return .Overflow
	}
	s, aerr := new(State, a)
	if aerr != nil {
		return .Out_Of_Memory
	}
	if e := dv.init(&s.view, a, m); e != .None {
		free(s, a)
		return from_dv(e)
	}
	s.allocator = a
	s.lifetime = id
	s.vim_enabled = !cfg.vim_disabled
	s.sink = cfg.sink
	h.s = s
	return .None
}

host_destroy :: proc(h: ^Host) {
	if h == nil || h.s == nil || h.s.busy {
		return
	}
	s := h.s
	if s.index_ok {
		index16_destroy(&s.index)
	}
	delete(s.anchors,s.allocator)
	s.anchors = nil
	if s.rich_store.ready {
		rich.store_destroy(&s.rich_store)
	}
	layout_free(s)
	staged_layout_free(s)
	dv.destroy(&s.view)
	a := s.allocator
	free(s, a)
	h.s = nil
}

lifetime :: proc(h: ^Host) -> u64 {
	return h.s.lifetime if h != nil && h.s != nil && !h.s.busy else 0
}

@(private)
enter :: proc(h: ^Host) -> (s: ^State, err: Error) {
	if h == nil || h.s == nil {
		return nil, .Uninitialized
	}
	if h.s.busy {
		return nil, .Busy
	}
	h.s.busy = true
	return h.s, .None
}

@(private)
leave :: proc(s: ^State) {
	s.busy = false
}

@(private)
reset_transient :: proc(s: ^State) {
	hop_clear(s)
	s.vim = {}
	s.mode = .Normal
	s.pref_ok = false
	s.dragging = false
}

// Cached indices and geometry borrow their identity from the committed source.
// Release them only after a replacement succeeds; failed replacements leave
// the old source and its usable caches intact.
@(private)
retire_source_caches :: proc(s: ^State) {
	if s.index_ok {
		index16_destroy(&s.index)
		s.index_ok = false
		s.index_epoch = 0
	}
	layout_free(s)
	staged_layout_free(s)
	delete(s.anchors,s.allocator)
	s.anchors = nil
	if s.rich_store.ready {
		rich.store_destroy(&s.rich_store)
	}
}

@(private)
committed :: proc(s: ^State) -> lasso.Event {
	s.initial_top = false
	s.epoch += 1
	retire_source_caches(s)
	reset_transient(s)
	ev, _ := dv.escape(&s.view)
	return ev
}

@(private)
from_rich :: proc(e: rich.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Invalid_Utf8:
		return .Invalid_Utf8
	case .Overflow, .Id_Exhausted:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Invalid_Edit, .Invalid_Data:
		return .Invalid_Data
	}
	return .Invalid_Data
}

// Every cloned element must anchor on a complete placeholder in the bound
// text, with a unique id/anchor and a natural size of at least one point.
@(private)
validate_rich_elements :: proc(s: ^State, body: string, items: []rich.Rich_Element) -> Error {
	n := uint(len(body))
	for item in items {
		if item.media == nil {
			return .Invalid_Data
		}
		if item.display != .Inline && item.display != .Block {
			return .Invalid_Data
		}
		if item.pos > n || n - item.pos < 3 || body[item.pos:item.pos + 3] != rich.PLACEHOLDER {
			return .Invalid_Data
		}
		w, ht, asc := f64(item.metrics.width), f64(item.metrics.height), f64(item.metrics.ascent)
		if math.is_nan(w) || math.is_inf(w) || math.is_nan(ht) || math.is_inf(ht) ||
		   math.is_nan(asc) || math.is_inf(asc) ||
		   math.floor(w) < 1 || math.floor(ht) < 1 ||
		   math.floor(w) > f64(max(i32)) || math.floor(ht) > f64(max(i32)) {
			return .Invalid_Data
		}
	}
	if len(items) < 2 {
		return .None
	}
	ids, e1 := make([]u64, len(items), s.allocator)
	if e1 != nil {
		return .Out_Of_Memory
	}
	defer delete(ids, s.allocator)
	poss, e2 := make([]uint, len(items), s.allocator)
	if e2 != nil {
		return .Out_Of_Memory
	}
	defer delete(poss, s.allocator)
	for item, i in items {
		ids[i] = item.id
		poss[i] = item.pos
	}
	slice.sort(ids)
	slice.sort(poss)
	for i in 1 ..< len(items) {
		if ids[i] == ids[i - 1] || poss[i] == poss[i - 1] {
			return .Invalid_Data
		}
	}
	return .None
}

// Rich spans and blocks are presentation data staged before DV commit.
// Spans need strictly increasing scalar endpoints inside the text, finite
// present colors/highlights and a finite strictly positive present font
// size. Blocks need strictly increasing in-range logical lines, a known
// alignment, finite indent/spacing and finite present background.
@(private)
rgba_finite :: proc(c: rich.Rgba) -> bool {
	for v in c {
		if math.is_nan(f64(v)) || math.is_inf(f64(v)) {
			return false
		}
	}
	return true
}

@(private)
validate_rich_spans_blocks :: proc(body: string, spans: []rich.Rich_Span, blocks: []rich.Block_Entry) -> Error {
	n := uint(len(body))
	line_count: uint = 1
	for b in body {
		if b == '\n' {
			line_count += 1
		}
	}
	for span in spans {
		if span.from >= span.to || span.to > n || !on_boundary(body, span.from) || !on_boundary(body, span.to) {
			return .Invalid_Data
		}
		if span.font_size.present && (math.is_nan(f64(span.font_size.value)) || math.is_inf(f64(span.font_size.value)) || span.font_size.value <= 0) {
			return .Invalid_Data
		}
		if span.color.present && !rgba_finite(span.color.value) {
			return .Invalid_Data
		}
		if span.highlight.present && !rgba_finite(span.highlight.value) {
			return .Invalid_Data
		}
	}
	prev_line: uint
	for entry, i in blocks {
		if entry.line >= line_count || (i > 0 && entry.line <= prev_line) {
			return .Invalid_Data
		}
		prev_line = entry.line
		lay := entry.layout
		if int(lay.align) > int(rich.Block_Align.Justify) {
			return .Invalid_Data
		}
		for v in ([3]f32{lay.indent, lay.space_before, lay.space_after}) {
			if math.is_nan(f64(v)) || math.is_inf(f64(v)) {
				return .Invalid_Data
			}
		}
		if lay.background.present && !rgba_finite(lay.background.value) {
			return .Invalid_Data
		}
	}
	return .None
}

// Preview ranges refer to real UTF-8 source bytes. Their 1-based ordinal
// identifies the drawing. No replacement characters enter the document.
Preview :: struct {
	from, to: uint,
	width, height: i32,
}

Media_Anchor :: struct {
	using range: Preview,
	id: u64,
}

media_anchors :: proc(h: ^Host) -> []Media_Anchor {
	if h == nil || h.s == nil || h.s.busy {return nil}
	return h.s.anchors
}

bind_previews :: proc(h: ^Host, src: dv.Text_Source, previews: []Preview) -> Result {
	return bind_source(h,src,previews)
}

bind :: proc(h: ^Host, src: dv.Source) -> Result {
	return bind_source(h,src,nil)
}

@(private)
bind_source :: proc(h: ^Host, src: dv.Source, previews: []Preview) -> Result {
	s, err := enter(h)
	if err != .None {
		return Result{err = err}
	}
	defer leave(s)
	// A source epoch identifies borrowed layout and index data. Never wrap it
	// and accidentally make an old publication current again.
	if s.epoch == max(u64) {
		return Result{err = .Overflow}
	}
	// A rich source must have a live store before any rich accessor is used.
	// Stage a clone and validate its elements before DV commit so rejection
	// leaves the current source, its rich clone and its caches untouched.
	staged: rich.Rich_Store
	rich_body: string
	switch v in src {
	case dv.Rich_Source:
		if v.store == nil || !v.store.ready {
			return Result{err = .Invalid_Data}
		}
		rich_body = v.text
		if verr := validate_rich_spans_blocks(rich_body, rich.spans(v.store), rich.blocks(v.store)); verr != .None {
			return Result{err = verr}
		}
		// Restore (deep-copy presentation rows) rather than store_clone:
		// caller playback state is not copied, videos get default playback.
		rich.store_init(&staged, s.allocator)
		if cerr := rich.store_restore(&staged, rich_body, rich.spans(v.store), rich.blocks(v.store), rich.elements(v.store)); cerr != .None {
			rich.store_destroy(&staged)
			return Result{err = from_rich(cerr)}
		}
		if verr := validate_rich_elements(s, rich_body, rich.elements(&staged)); verr != .None {
			rich.store_destroy(&staged)
			return Result{err = verr}
		}
	case dv.Text_Source:
	case ^stream.Stream:
	case []stream.Entry_View:
	}
	anchors: []Media_Anchor
	if staged.ready {
		items := rich.elements(&staged)
		if len(items) > 0 {
			mem,e := make([]Media_Anchor,len(items),s.allocator)
			if e != nil {rich.store_destroy(&staged);return {err=.Out_Of_Memory}}
			for el,i in items {
				mem[i] = {{el.pos,el.pos+3,i32(math.floor(f64(el.metrics.width))),i32(math.floor(f64(el.metrics.height)))},el.id}
			}
			slice.sort_by(mem,proc(a,b: Media_Anchor)->bool {return a.from < b.from})
			anchors = mem
		}
	} else if len(previews) > 0 {
		body := src.(dv.Text_Source).text
		last: uint
		for r in previews {
			if r.from < last || r.from >= r.to || r.to > uint(len(body)) || r.width <= 0 || r.height <= 0 ||
			   body[r.from]&0xc0 == 0x80 || (r.to < uint(len(body)) && body[r.to]&0xc0 == 0x80) {
				return {err=.Invalid_Data}
			}
			for b in transmute([]u8)body[r.from:r.to] {
				if b == 10 || b == 13 {return {err=.Invalid_Data}}
			}
			last = r.to
		}
		mem,e := make([]Media_Anchor,len(previews),s.allocator)
		if e != nil {return {err=.Out_Of_Memory}}
		for r,i in previews {mem[i] = {r,u64(i+1)}}
		anchors = mem
	}
	ev, derr := dv.set_source(&s.view, src)
	if derr != .None {
		delete(anchors,s.allocator)
		if staged.ready {
			rich.store_destroy(&staged)
		}
		return Result{err = from_dv(derr)}
	}
	s.epoch += 1
	s.initial_top = true
	retire_source_caches(s) // destroys the previous rich clone, if any
	s.anchors = anchors
	if staged.ready {
		s.rich_store = staged
	}
	reset_transient(s)
	return Result{event = ev, redraw = true}
}

// rich_spans borrows the cloned rich spans of the current source.
rich_spans :: proc(h: ^Host) -> ([]rich.Rich_Span, bool) {
	if h == nil || h.s == nil || h.s.busy || !h.s.rich_store.ready {
		return nil, false
	}
	return rich.spans(&h.s.rich_store), true
}

// rich_blocks borrows the cloned rich block entries of the current source.
rich_blocks :: proc(h: ^Host) -> ([]rich.Block_Entry, bool) {
	if h == nil || h.s == nil || h.s.busy || !h.s.rich_store.ready {
		return nil, false
	}
	return rich.blocks(&h.s.rich_store), true
}

// mark_count and mark_at borrow one decoration mark from the committed
// model (Rich layer first, then Search, in registration order).
mark_count :: proc(h: ^Host, layer: dv.Layer) -> (uint, bool) {
	if h == nil || h.s == nil || h.s.busy {
		return 0, false
	}
	return dv.mark_count(&h.s.view, layer)
}

mark_at :: proc(h: ^Host, layer: dv.Layer, ordinal: uint) -> (decor.Mark, bool) {
	if h == nil || h.s == nil || h.s.busy {
		return {}, false
	}
	return dv.mark_at(&h.s.view, layer, ordinal)
}

// rich_elements borrows the cloned rich elements of the current source. It
// ends at the next successful source replacement or destroy.
rich_elements :: proc(h: ^Host) -> ([]rich.Rich_Element, bool) {
	if h == nil || h.s == nil || h.s.busy || !h.s.rich_store.ready {
		return nil, false
	}
	return rich.elements(&h.s.rich_store), true
}

refresh_stream :: proc(h: ^Host, st: ^stream.Stream, version: u64) -> Result {
	return refresh(h, true, st, nil, version)
}

refresh_entries :: proc(h: ^Host, entries: []stream.Entry_View, version: u64) -> Result {
	return refresh(h, false, nil, entries, version)
}

@(private)
refresh :: proc(h: ^Host, is_stream: bool, st: ^stream.Stream, entries: []stream.Entry_View, version: u64) -> Result {
	s, err := enter(h)
	if err != .None {
		return Result{err = err}
	}
	defer leave(s)
	before := dv.version(&s.view)
	want := dv.Kind.Stream if is_stream else dv.Kind.Entries
	if s.epoch == max(u64) && dv.source_kind(&s.view) == want && version > before {
		return Result{err = .Overflow}
	}
	derr: dv.Error
	if is_stream {
		derr = dv.refresh_stream(&s.view, st, version)
	} else {
		derr = dv.refresh_entries(&s.view, entries, version)
	}
	if derr != .None {
		return Result{err = from_dv(derr)}
	}
	if dv.version(&s.view) == before { // equal version: successful no-op
		return {}
	}
	return Result{event = committed(s), redraw = true}
}

// search replaces the literal query in the model. A changed query retires
// shaped plans and deferred row tickets; a failed or identical query does not.
search :: proc(h: ^Host, query: string) -> (uint, Result) {
	s, err := enter(h)
	if err != .None {
		return 0, Result{err = err}
	}
	defer leave(s)
	old, ok := dv.query(&s.view)
	if !ok {
		return 0, Result{err = .Missing_Source}
	}
	changed := old != query
	if changed && s.row_revision == max(u64) {
		return 0, Result{err = .Overflow}
	}
	count, e := dv.search(&s.view, query)
	if e != .None {
		return 0, Result{err = from_dv(e)}
	}
	if changed {
		s.row_revision += 1
		layout_free(s)
		s.pref_ok = false
	}
	return count, Result{redraw = changed}
}

// The reader is read-only and has no search prompt. Its text keys can name
// Vim commands or select a visible Hop label.
wants_command_text :: proc(h: ^Host) -> bool {
	return h != nil && h.s != nil && !h.s.busy && h.s.focused && (h.s.vim_enabled || h.s.hop_active)
}

snapshot :: proc(h: ^Host) -> (Snapshot, bool) {
	if h == nil || h.s == nil || h.s.busy {
		return {}, false
	}
	s := h.s
	sel, _ := dv.selection(&s.view)
	return Snapshot {
			dragging = s.dragging,
			has_preferred_x = s.pref_ok,
			preferred_x = s.pref_x if s.pref_ok else 0,
			kind = dv.source_kind(&s.view),
			version = dv.version(&s.view),
			source_epoch = s.epoch,
			generation = dv.generation(&s.view),
			selection = sel,
			mode = s.mode,
			focused = s.focused,
			vim = s.vim,
			stroke = dv.stroke(&s.view),
		},
		true
}

text :: proc(h: ^Host) -> (string, bool) {
	if h == nil || h.s == nil || h.s.busy {
		return "", false
	}
	return dv.text(&h.s.view)
}

selected_text :: proc(h: ^Host) -> (string, bool) {
	if h == nil || h.s == nil || h.s.busy {
		return "", false
	}
	return dv.selected_text(&h.s.view)
}

// Line is a value snapshot of a logical line in the committed model. The
// byte range excludes its LF; top is in unscrolled document coordinates.
Line :: struct {
	range: document.Range,
	top:   f32,
}

line_count :: proc(h: ^Host) -> (uint, bool) {
	if h == nil || h.s == nil || h.s.busy {
		return 0, false
	}
	return dv.line_count(&h.s.view)
}

line :: proc(h: ^Host, ordinal: uint) -> (Line, bool) {
	if h == nil || h.s == nil || h.s.busy {
		return {}, false
	}
	range, range_ok := dv.line_range(&h.s.view, ordinal)
	top, top_ok := dv.line_start(&h.s.view, ordinal)
	if !range_ok || !top_ok {
		return {}, false
	}
	return Line{range = range, top = top}, true
}

// index returns the scalar prefix index for the committed text, rebuilt lazily per epoch.
@(private)
index :: proc(s: ^State) -> (^Index16, Error) {
	body, ok := dv.text(&s.view)
	if !ok {
		return nil, .Missing_Source
	}
	if s.index_ok && s.index_epoch == s.epoch {
		return &s.index, .None
	}
	idx, err := index16_build(body, s.allocator)
	if err != .None {
		return nil, err
	}
	if s.index_ok {
		index16_destroy(&s.index)
	}
	s.index, s.index_ok, s.index_epoch = idx, true, s.epoch
	return &s.index, .None
}

length16 :: proc(h: ^Host) -> (u64, Error) {
	s, err := enter(h)
	if err != .None {
		return 0, err
	}
	defer leave(s)
	idx, ierr := index(s)
	if ierr != .None {
		return 0, ierr
	}
	return idx.units[len(idx.units) - 1], .None
}

selection16 :: proc(h: ^Host) -> (Range16, Error) {
	s, err := enter(h)
	if err != .None {
		return {}, err
	}
	defer leave(s)
	idx, ierr := index(s)
	if ierr != .None {
		return {}, ierr
	}
	sel, _ := dv.selection(&s.view)
	a, b := units_at(idx^, min(sel.anchor, sel.head)), units_at(idx^, max(sel.anchor, sel.head))
	return Range16{a, b - a}, .None
}

// substring returns the text of the normalized range and the actual range, never a partial scalar.
substring :: proc(h: ^Host, r: Range16) -> (str: string, actual: Range16, err: Error) {
	s, e := enter(h)
	if e != .None {
		return "", {}, e
	}
	defer leave(s)
	idx, ierr := index(s)
	if ierr != .None {
		return "", {}, ierr
	}
	n, nerr := normalize16(idx^, r)
	if nerr != .None {
		return "", {}, nerr
	}
	body, _ := dv.text(&s.view)
	return body[n.from:n.to], n.actual, .None
}

set_selection16 :: proc(h: ^Host, r: Range16, reversed: bool) -> Result {
	s, err := enter(h)
	if err != .None {
		return Result{err = err}
	}
	defer leave(s)
	return apply_platform_selection(s, r, reversed)
}

@(private)
apply_platform_selection :: proc(s: ^State, r: Range16, reversed: bool) -> Result {
	idx, ierr := index(s)
	if ierr != .None {
		return Result{err = ierr}
	}
	n, nerr := normalize16(idx^, r)
	if nerr != .None {
		return Result{err = nerr}
	}
	want := document.Selection{n.to, n.from} if reversed else document.Selection{n.from, n.to}
	result := set_sel(s, want)
	if result.err == .None {
		// A platform selection interrupts a sequence of vertical moves.
		s.pref_ok = false
	}
	return result
}

@(private)
set_sel :: proc(s: ^State, want: document.Selection) -> Result {
	before, _ := dv.selection(&s.view)
	if e := dv.set_selection(&s.view, want); e != .None {
		return Result{err = from_dv(e)}
	}
	after, _ := dv.selection(&s.view)
	changed := before != after
	return Result{consumed = true, selection_changed = changed, redraw = changed}
}

// ---------------------------------------------------------------------------
// Dispatch

dispatch :: proc(h: ^Host, in_: Input) -> Result {
	s, err := enter(h)
	if err != .None {
		return Result{err = err}
	}
	defer leave(s)
	switch v in in_ {
	case Focus:
		if !bool(v) {
			changed := s.focused
			hop_clear(s)
			s.vim = {}
			s.mode = .Normal
			s.dragging = false
			s.pref_ok = false
			ev, _ := dv.escape(&s.view)
			s.focused = false
			return Result{consumed = true, event = ev, redraw = changed}
		}
		changed := !s.focused
		s.focused = true
		return Result{consumed = true, redraw = changed}
	case Edit_Kind:
		// Edit selectors are inert even when unfocused. No clipboard, allocation or geometry.
		return Result{consumed = true, read_only = true, err = .Read_Only}
	case Platform_Selection:
		if _, ok := dv.text(&s.view); !ok {
			return Result{err = .Missing_Source}
		}
		return apply_platform_selection(s, v.range, v.reversed)
	case Key_Input:
		// Reject malformed native key tags before changing navigation state.
		switch v.special {
		case .None, .Escape, .Left, .Right, .Up, .Down, .Home, .End:
		case:
			return Result{err = .Invalid_Data}
		}
		if _, ok := dv.text(&s.view); !ok {
			return Result{err = .Missing_Source}
		}
		if !s.focused {
			return {}
		}
		s.pref_keep = false
		r := key(s, v)
		if !s.pref_keep && r.err == .None { // failed operations preserve the previous goal
			s.pref_ok = false
		}
		return r
	}
	return Result{err = .Invalid_Data}
}

@(private)
key :: proc(s: ^State, k: Key_Input) -> Result {
	if k.special == .Escape {
		hop_clear(s)
		s.vim = {}
		s.mode = .Normal
		s.dragging = false
		ev, _ := dv.escape(&s.view)
		return Result{consumed = true, event = ev, redraw = true}
	}
	if k.cmd { // a modified app shortcut clears pending state before dispatch
		s.vim = {}
		// Shift changes the reported rune to upper case; the shortcut identity is the same.
		lower := k.rune
		if lower >= 'A' && lower <= 'Z' {
			lower += 'a' - 'A'
		}
		switch lower {
		case 'j':
			return start_hop(s)
		case 'a':
			return set_sel(s, document.Selection{0, uint(len(text_of(s)))})
		case 'c':
			return copy_selection(s)
		case 'x', 'v', 'z':
			return Result{consumed = true, read_only = true, err = .Read_Only}
		}
		return move_special(s, k)
	}
	if k.special != .None {
		s.vim = {}
		return move_special(s, k)
	}
	if k.rune == 0 {
		return {}
	}
	if s.hop_active && !k.alt && !k.ctrl { // Hop consumes label keys before Vim
		return hop_key(s, k.rune)
	}
	if s.hop_active {
		hop_clear(s)
	}
	if k.alt {
		// Modified shortcuts terminate a pending Vim command even when the
		// shortcut itself is passed on to the application.
		s.vim = {}
		return {}
	}
	if k.ctrl {
		s.vim = {}
		if !s.vim_enabled {
			return {}
		}
		step := vim_step(s.vim, k.rune, true)
		s.vim = step.state
		return Result{consumed = true, read_only = step.action == .Denied, err = .Read_Only if step.action == .Denied else .None}
	}
	if !s.vim_enabled { // unmodified printables are denied insertions
		return Result{consumed = true, read_only = true, err = .Read_Only}
	}
	step := vim_step(s.vim, k.rune, false)
	s.vim = step.state
	switch step.action {
	case .Consumed:
		return Result{consumed = true}
	case .Denied:
		return Result{consumed = true, read_only = true, err = .Read_Only}
	case .Move:
		return vim_move(s, step.motion, step.count)
	}
	return {}
}

@(private)
text_of :: proc(s: ^State) -> string {
	body, _ := dv.text(&s.view)
	return body
}

@(private)
copy_selection :: proc(s: ^State) -> Result {
	picked, _ := dv.selected_text(&s.view)
	if len(picked) == 0 {
		return Result{consumed = true}
	}
	if s.sink.write == nil || !s.sink.write(s.sink.user, picked) {
		return Result{consumed = true, err = .Copy_Failed}
	}
	return Result{consumed = true, copied = true, copied_bytes = len(picked)}
}

// ---------------------------------------------------------------------------
// Scalar navigation over the committed text

@(private)
prev_scalar :: proc(body: string, at: uint) -> uint {
	if at == 0 {
		return 0
	}
	i := at - 1
	for i > 0 && (body[i] & 0xC0) == 0x80 {
		i -= 1
	}
	return i
}

@(private)
next_scalar :: proc(body: string, at: uint) -> uint {
	if at >= uint(len(body)) {
		return uint(len(body))
	}
	_, w := utf8.decode_rune_in_string(body[at:])
	return at + uint(w)
}

@(private)
line_edge :: proc(body: string, at: uint, end: bool) -> uint {
	if !end {
		i := at
		for i > 0 && body[i - 1] != '\n' {
			i -= 1
		}
		return i
	}
	i := at
	for i < uint(len(body)) && body[i] != '\n' {
		i += 1
	}
	return i
}

Class :: enum u8 {
	Space,
	Word,
	Other,
}

@(private)
class_at :: proc(body: string, at: uint) -> Class {
	r, _ := utf8.decode_rune_in_string(body[at:])
	if vim.is_white_space(r) {
		return .Space
	}
	if vim.is_word_char(r) {
		return .Word
	}
	return .Other
}

@(private)
word_forward :: proc(body: string, at: uint) -> uint {
	n := uint(len(body))
	if at >= n {
		return n
	}
	c := class_at(body, at)
	i := at
	if c != .Space {
		for i < n && class_at(body, i) == c {
			i = next_scalar(body, i)
		}
	}
	for i < n && class_at(body, i) == .Space {
		i = next_scalar(body, i)
	}
	return i
}

@(private)
word_back :: proc(body: string, at: uint) -> uint {
	i := at
	for i > 0 {
		p := prev_scalar(body, i)
		if class_at(body, p) != .Space {
			break
		}
		i = p
	}
	if i == 0 {
		return 0
	}
	c := class_at(body, prev_scalar(body, i))
	for i > 0 {
		p := prev_scalar(body, i)
		if class_at(body, p) != c {
			break
		}
		i = p
	}
	return i
}

@(private)
word_end :: proc(body: string, at: uint) -> uint {
	n := uint(len(body))
	i := next_scalar(body, at)
	for i < n && class_at(body, i) == .Space {
		i = next_scalar(body, i)
	}
	if i >= n {
		return prev_scalar(body, n) if n > 0 && at < prev_scalar(body, n) else at
	}
	c := class_at(body, i)
	for {
		nx := next_scalar(body, i)
		if nx >= n || class_at(body, nx) != c {
			return i
		}
		i = nx
	}
}

@(private)
vim_move :: proc(s: ^State, m: Motion, count: u32) -> Result {
	body := text_of(s)
	sel, _ := dv.selection(&s.view)
	head := sel.head
	switch m {
	case .Toggle_Visual:
		result := set_sel(s, document.Selection{head, head})
		if result.err == .None {
			s.mode = .Normal if s.mode == .Visual else .Visual
			// Mode is observable even when the selection was already collapsed.
			result.redraw = true
		}
		return result
	case .Down, .Up:
		return vertical(s, m == .Down, s.mode == .Visual, count)
	case .None:
		return Result{consumed = true}
	case .Left, .Right, .Line_Start, .Line_End, .Word_Forward, .Word_Back, .Word_End, .Doc_Start, .Doc_End:
	}
	for _ in 0 ..< count {
		next := head
		switch m {
		case .Left:
			next = prev_scalar(body, head) // LF is a legal stop
		case .Right:
			next = next_scalar(body, head)
		case .Line_Start:
			next = line_edge(body, head, false)
		case .Line_End:
			next = line_edge(body, head, true)
		case .Word_Forward:
			next = word_forward(body, head)
		case .Word_Back:
			next = word_back(body, head)
		case .Word_End:
			next = word_end(body, head)
		case .Doc_Start:
			next = 0
		case .Doc_End:
			next = uint(len(body))
		case .Down, .Up, .Toggle_Visual, .None:
		}
		if next == head {
			break
		}
		head = next
	}
	anchor := sel.anchor if s.mode == .Visual else head
	return set_sel(s, document.Selection{anchor, head})
}

@(private)
move_special :: proc(s: ^State, k: Key_Input) -> Result {
	body := text_of(s)
	sel, _ := dv.selection(&s.view)
	lo, hi := min(sel.anchor, sel.head), max(sel.anchor, sel.head)
	head := sel.head
	target := head
	switch k.special {
	case .Left:
		if k.cmd {
			target = line_edge(body, head, false)
		} else if !k.shift && lo != hi {
			return set_sel(s, document.Selection{lo, lo})
		} else {
			target = prev_scalar(body, head)
		}
	case .Right:
		if k.cmd {
			target = line_edge(body, head, true)
		} else if !k.shift && lo != hi {
			return set_sel(s, document.Selection{hi, hi})
		} else {
			target = next_scalar(body, head)
		}
	case .Up:
		if k.cmd {
			target = 0
		} else {
			return vertical(s, false, k.shift, 1)
		}
	case .Down:
		if k.cmd {
			target = uint(len(body))
		} else {
			return vertical(s, true, k.shift, 1)
		}
	case .Home, .End:
		return row_edge(s, k.special == .End, k.shift)
	case .Escape, .None:
		return {}
	}
	anchor := sel.anchor if k.shift else target
	return set_sel(s, document.Selection{anchor, target})
}

// overlay_segment returns one pair by value. The controller alone owns
// the accepted samples, including the final point while a release is pending.
overlay_segment :: proc(h: ^Host, index: int) -> (lasso.Point, lasso.Point, bool) {
	if h == nil || h.s == nil || h.s.busy {return {}, {}, false}
	return dv.stroke_segment(&h.s.view, index)
}

// streaming_indicator reports whether `line` is the last line of a
// streaming entry (the native dot is drawn there and nowhere else).
streaming_indicator :: proc(h: ^Host, line: uint) -> bool {
	if h == nil || h.s == nil || h.s.busy {
		return false
	}
	id, _, ok := dv.block_of(&h.s.view, line)
	if !ok {
		return false
	}
	en, eok := dv.entry(&h.s.view, id)
	if !eok || !en.streaming {
		return false
	}
	last, lok := dv.last_line(&h.s.view, id)
	return lok && last == line
}
