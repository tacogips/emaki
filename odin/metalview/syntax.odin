#+build darwin
package metalview

// Engine-backed syntax and decoration color for the Metal view
// (style_docs/design.md, editor/style_docs/design.md "Coordinator handoff").
//
// Ownership: the borrowed editor.Engine owns the document, the language, the single lazy
// lexer, checkpoints, invalidation (at edit publication), the decoration store and the
// palette. This file owns only presentation state: the language *binding* generation,
// the committed refinement phase, a viewport-only decor.Decor_Index and reusable scratch.
// There is no view highlighter, no revision synchronization and no second invalidation.
//
// Each scheduled prepare spends at most one engine advance: one tokens_for_lines fetch
// OR one catch_up call, never both. Colors never change text, advances, stops or row
// placement: tokens and marks are mapped through the row's existing Display_Map to
// sorted nonempty display-byte runs for text.rasterize_styled. Nothing here draws.
//
// Proof: proofs/Styles.lean (headroom, phase bound, boundary projection, run merging) and
// proofs/Syntax.lean (source-to-display mapping). Native UTF-8 decoding, allocation,
// floating point blending, Core Text and Metal are covered by the differential tests.

import "base:runtime"
import "core:math"
import "core:slice"
import "core:time"
import "../document"
import "../decor"
import "../editor"
import hl "../highlight"
import text "../../vendor/gekko/text"

// ---- palette -----------------------------------------------------------------------------

// The engine's default token color for `tag` (decor.default_token_color). The Metal token
// table was retired; live colors always come from editor.engine_palette. Kept for hosts
// and tests that want the documented default of a tag.
palette_color :: proc(tag: string) -> (rgba: [4]f32, ok: bool) {
	return decor.default_token_color(tag)
}

// ---- state -------------------------------------------------------------------------------

// Refinement phase of a displayed frame (scoped by Syntax_Commit).
//   Exact        rows are final for their demand; nothing to schedule.
//   Catching_Up  rows are approximate; the next pass advances the engine once.
//   Requery      the engine reported no remaining work; the next pass fetches the window.
Syntax_Phase :: enum u8 {
	Exact,
	Catching_Up,
	Requery,
}

// What the last successful frame commit knew about its colors; lets a pure geometry or
// presentation change reuse the stored runs without a token request.
Syntax_Commit :: struct {
	valid:     bool,
	revision:  u64,
	lang:      hl.Language_Id,
	win:       Window,
	font_gen:  u64,
	size:      f64,
	base:      [4]f32, // Style.text the runs were resolved against (base-colored spans are dropped)
	store_uid: u64, // decoration store identity and revision the runs were resolved against
	store_rev: u64,
	phase:     Syntax_Phase,
}

Syntax_Stats :: struct {
	requests:      int, // tokens_for_lines calls
	catchups:      int, // catch_up calls
	reused_frames: int, // prepares served from stored runs
	mapped_rows:   int, // rows whose colors were resolved to runs
	runs:          int, // runs produced (cumulative)
	index_builds:  int, // prepares that rebuilt the decoration index
}

// A visible mark copied out of the store (no owner or marker string borrows). Width-bearing
// point marks (from == to) carry geometry only. `ordinal` is the canonical store order.
Win_Mark :: struct {
	from, to:   uint,
	color:      Maybe(decor.Rgba),
	opacity:    Maybe(f32),
	background: Maybe(decor.Rgba),
	underline:  Maybe(decor.Underline),
	strike:     Maybe(decor.Rgba),
	min_width:  Maybe(f32),
	ordinal:    uint,
}

// A visible row's line format fields (lowest ordinal wins; later formats never fill
// gaps). `present` is false for rows without a format. The gutter marker text is copied
// into Syntax.marker_blob ([marker_off, marker_off + marker_len)), never borrowed.
Win_Format :: struct {
	line:              uint,
	color:             Maybe(decor.Rgba),
	opacity:           Maybe(f32),
	background:        Maybe(decor.Rgba),
	bar_color:         Maybe(decor.Rgba),
	bar_width:         Maybe(f32),
	gutter_background: Maybe(decor.Rgba),
	has_marker:        bool,
	marker_color:      decor.Rgba,
	marker_off:        int,
	marker_len:        int,
	present:           bool,
}

// The key the window decoration copies were produced for. Cleared at the start of a
// window query and set only after it fully succeeds, so a failed pass can never leave
// copies that a later reuse would trust.
Decor_Window :: struct {
	valid:     bool,
	win:       Window,
	store_uid: u64,
	store_rev: u64,
	revision:  u64,
}

Syntax :: struct {
	binding_gen: u64, // bumped on every language binding (part of the frame stamp)
	phase:       Syntax_Phase, // committed phase
	refine:      bool, // the committed frame holds approximate rows
	hold:        bool, // next prepare must not advance (focus-only second pass)
	commit:      Syntax_Commit,
	scratch:     [dynamic]text.Color_Run,
	// viewport decoration queries (reused scratch)
	index:       decor.Decor_Index,
	index_up:    bool,
	hit_ords:    [dynamic]uint,
	fmt_hits:    [dynamic]decor.Format_Hit,
	marks:       [dynamic]Win_Mark, // spans and width-bearing points in canonical ordinal order
	formats:     [dynamic]Win_Format, // dense by window slot (present = false when none)
	marker_blob: [dynamic]u8, // gutter marker text copied from the store
	row_start:   [dynamic]int, // per-slot bucket offsets into row_idx (count + 1 entries)
	row_idx:     [dynamic]int, // indices into marks, canonical order within a row
	row_marks:   [dynamic]Win_Mark, // marks clipped to one row (row-local source bytes)
	bounds:      [dynamic]int,
	dwin:        Decor_Window,
	last_error:  editor.Error,
	stats:       Syntax_Stats,
}

Run_Error :: enum u8 {
	None,
	Bad_Token, // unordered, out-of-bounds or interior-byte token endpoints
	Allocation,
}

// ---- color resolution --------------------------------------------------------------------

@(private)
finite32 :: proc(x: f32) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

@(private)
rgba_valid :: proc(c: [4]f32) -> bool {
	for x in c {
		if !(x >= 0 && x <= 1) {
			return false
		}
	}
	return true
}

// Validates `tokens` for LF-free `source`: ordered, half-open, scalar-aligned endpoints.
// Unknown tags and zero-length tokens are legal.
@(private)
tokens_valid :: proc(source: string, tokens: []hl.Line_Token) -> bool {
	prev: uint
	for tk in tokens {
		if tk.from > tk.to || tk.to > uint(len(source)) || tk.from < prev {
			return false
		}
		if !is_scalar_boundary(source, int(tk.from)) || !is_scalar_boundary(source, int(tk.to)) {
			return false
		}
		prev = tk.to
	}
	return true
}

// Resolves one row's color runs into `out` (cleared first): sorted, disjoint, nonempty
// display-byte runs over `m`. For every nonempty interval between token and mark
// boundaries the ink starts at `base`, takes the palette color of the covering token tag,
// then the row's line format color, then every overlapping mark in canonical (ordinal)
// order: a present color replaces the ink and that mark's opacity multiplies alpha
// afterwards. The line opacity applies last. Intervals whose ink equals `base` leave gaps;
// zero-width display intervals are dropped; touching runs of one color merge. `marks` are
// row-local source byte ranges (already clipped), `pal` may be nil when no token is
// colored. Every token is validated before its tag is consulted.
syntax_resolve_runs :: proc(
	m: ^Display_Map,
	source: string,
	tokens: []hl.Line_Token,
	pal: ^decor.Palette,
	base: [4]f32,
	marks: []Win_Mark,
	line: Maybe(Win_Format),
	bounds: ^[dynamic]int,
	out: ^[dynamic]text.Color_Run,
) -> Run_Error {
	clear(out)
	if !tokens_valid(source, tokens) {
		return .Bad_Token
	}
	line_fmt, has_line := line.?
	if len(marks) == 0 && !has_line {
		// Token-only rows keep the one-pass merge.
		return resolve_tokens_only(m, tokens, pal, base, out)
	}
	n := len(source)
	clear(bounds)
	if _, e := append(bounds, 0, n); e != nil {
		return .Allocation
	}
	for tk in tokens {
		if _, e := append(bounds, int(tk.from), int(tk.to)); e != nil {
			return .Allocation
		}
	}
	for mk in marks {
		if _, e := append(bounds, int(mk.from), int(mk.to)); e != nil {
			return .Allocation
		}
	}
	slice.sort(bounds^[:])
	w := 0
	for i in 0 ..< len(bounds) {
		if w == 0 || bounds[i] != bounds[w - 1] {
			bounds[w] = bounds[i]
			w += 1
		}
	}
	_ = resize(bounds, w) // shrinking never allocates
	ti := 0
	for i in 0 ..< len(bounds) - 1 {
		a, b := bounds[i], bounds[i + 1]
		ink := base
		for ti < len(tokens) && int(tokens[ti].to) <= a {
			ti += 1
		}
		if ti < len(tokens) && int(tokens[ti].from) <= a && b <= int(tokens[ti].to) {
			if c, ok := tag_ink(pal, tokens[ti].tag); ok && rgba_valid(c) {
				ink = c
			}
		}
		if has_line {
			if c, ok := line_fmt.color.?; ok && rgba_valid(c) {
				ink = c
			}
		}
		for mk in marks {
			if int(mk.from) < b && int(mk.to) > a {
				if c, ok := mk.color.?; ok && rgba_valid(c) {
					ink = c
				}
				if o, ok := mk.opacity.?; ok && finite32(o) {
					ink = decor.rgba_mul_alpha(ink, o)
				}
			}
		}
		if has_line {
			if o, ok := line_fmt.opacity.?; ok && finite32(o) {
				ink = decor.rgba_mul_alpha(ink, o)
			}
		}
		if ink == base {
			continue
		}
		d0 := display_of_source(m, a)
		d1 := display_of_source(m, b)
		if d1 <= d0 {
			continue
		}
		if k := len(out); k > 0 && out[k - 1].to == d0 && out[k - 1].rgba == ink {
			out[k - 1].to = d1
			continue
		}
		if _, e := append(out, text.Color_Run{from = d0, to = d1, rgba = ink}); e != nil {
			clear(out)
			return .Allocation
		}
	}
	return .None
}

// The ink of a token tag: the engine palette when given, otherwise the documented static
// default of decor (pure helpers and tests). Production always passes engine_palette.
@(private)
tag_ink :: proc(pal: ^decor.Palette, tag: string) -> ([4]f32, bool) {
	if pal != nil {
		return decor.palette_token_color(pal, tag)
	}
	return decor.default_token_color(tag)
}

@(private)
resolve_tokens_only :: proc(
	m: ^Display_Map,
	tokens: []hl.Line_Token,
	pal: ^decor.Palette,
	base: [4]f32,
	out: ^[dynamic]text.Color_Run,
) -> Run_Error {
	for tk in tokens {
		rgba, known := tag_ink(pal, tk.tag)
		if !known || !rgba_valid(rgba) || rgba == base {
			continue
		}
		d0 := display_of_source(m, int(tk.from))
		d1 := display_of_source(m, int(tk.to))
		if d1 <= d0 {
			continue
		}
		if n := len(out); n > 0 && out[n - 1].to == d0 && out[n - 1].rgba == rgba {
			out[n - 1].to = d1
			continue
		}
		if _, aerr := append(out, text.Color_Run{from = d0, to = d1, rgba = rgba}); aerr != nil {
			clear(out)
			return .Allocation
		}
	}
	return .None
}

// Maps one row's line-relative source tokens through `m` with a palette only (no
// decorations); a nil palette uses the static decor defaults. Equivalent to
// syntax_resolve_runs with no marks or line format.
syntax_map_tokens :: proc(
	m: ^Display_Map,
	source: string,
	tokens: []hl.Line_Token,
	base: [4]f32,
	out: ^[dynamic]text.Color_Run,
	pal: ^decor.Palette = nil,
) -> Run_Error {
	clear(out)
	if !tokens_valid(source, tokens) {
		return .Bad_Token
	}
	return resolve_tokens_only(m, tokens, pal, base, out)
}

// ---- raster key helpers ------------------------------------------------------------------

@(private)
runs_equal :: proc(a, b: []text.Color_Run) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private)
runs_bytes :: proc(n: int) -> (bytes: int, ok: bool) {
	if n < 0 || n > max(int) / size_of(text.Color_Run) {
		return 0, false
	}
	return n * size_of(text.Color_Run), true
}

// ---- language binding --------------------------------------------------------------------

// A detected, valid language plus the identity and revision it was staged against. Holds
// no allocation, so discarding is free and staging never changes visible state.
Syntax_Stage :: struct {
	valid:      bool,
	lang:       hl.Language_Id,
	eng:        ^editor.Engine,
	revision:   u64, // engine revision at staging
	after_load: bool, // installs after exactly one document load at revision + 1
}

// Detects the language of `path` (borrowed only for the call). Requires one revision
// increment of headroom (r <= max(u64) - 1): otherwise .Engine with last_engine =
// .Overflow and nothing staged. Never allocates, retains the path or changes state.
syntax_stage :: proc(v: ^View, path: string) -> (st: Syntax_Stage, err: Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	r := v.eng.revision
	if r > max(u64) - 1 {
		v.last_engine = .Overflow
		return {}, .Engine
	}
	return Syntax_Stage{valid = true, lang = hl.language_from_filename(path), eng = v.eng, revision = r}, .None
}

syntax_discard :: proc(st: ^Syntax_Stage) {
	st^ = {}
}

// Installs a staged binding through editor.engine_set_language, exactly once. A stale,
// reused or foreign stage is a caller error and changes nothing. Allocates nothing. On
// success hold, refinement and reusable colors are cleared and presentation is
// invalidated. The engine revision itself identifies the new binding.
syntax_install :: proc(v: ^View, st: ^Syntax_Stage) {
	_ = syntax_install_checked(v, st)
}

@(private)
syntax_install_checked :: proc(v: ^View, st: ^Syntax_Stage) -> Error {
	defer st^ = {}
	if !usable(v) {
		return .Not_Ready
	}
	if !st.valid || st.eng != v.eng || st.revision > max(u64) - 1 {
		return .Bad_Input // stale stage: nothing mutated
	}
	want := st.revision
	if st.after_load {
		if want > max(u64) - 2 {
			return .Bad_Input
		}
		want += 1
	}
	if v.eng.revision != want {
		return .Bad_Input // stale or reused stage: nothing mutated
	}
	if eerr := editor.engine_set_language(v.eng, st.lang); eerr != .None {
		v.last_engine = eerr
		return .Engine
	}
	s := &v.syntax
	s.phase = .Exact
	s.refine = false
	s.hold = false
	s.commit = {}
	if s.binding_gen < max(u64) {
		s.binding_gen += 1
	}
	invalidate(v)
	return .None
}

// Binds the language for `path` to the view's current document (host startup). An empty
// path or an unknown extension selects plaintext. Requires r <= max(u64) - 1.
syntax_bind :: proc(v: ^View, path: string) -> Error {
	st, err := syntax_stage(v, path)
	if err != .None {
		return err
	}
	return syntax_install_checked(v, &st)
}

// The engine's actual language (also after external engine changes and before a bind).
syntax_language :: proc(v: ^View) -> hl.Language_Id {
	if v == nil || v.eng == nil || !v.eng.ready {
		return .PlainText
	}
	return editor.engine_language(v.eng)
}

// True when the committed frame still holds approximate rows and the view can make
// progress with another bounded request (never while suspended).
refinement_pending :: proc(v: ^View) -> bool {
	return usable(v) && v.committed && !v.suspended && v.syntax.refine
}

// Advance the committed window's lexer demand without preparing a frame.
// pending is true while another service tick is needed. When false, the next
// prepare can fetch colors, or there is no live refinement left to schedule.
refine :: proc(v: ^View, budget: time.Duration) -> (pending: bool, err: Error) {
	if !refinement_pending(v) {return false, .None}
	s := &v.syntax
	if s.commit.revision != v.eng.revision {return false, .None}
	if s.hold {return true, .None}
	if s.commit.phase != .Catching_Up {return false, .None}
	start := time.tick_now()
	for time.tick_since(start) < budget {
		done, catch_err := syntax_catch_up(v)
		if catch_err != .None {return false, catch_err}
		if done {
			s.phase, s.commit.phase = .Requery, .Requery
			return false, .None
		}
	}
	return true, .None
}

@(private)
syntax_catch_up :: proc(v: ^View) -> (bool, Error) {
	done, err := editor.engine_catch_up_highlight(v.eng)
	v.syntax.stats.catchups += 1
	if err != .None {return false, map_engine_error(v, err)}
	return done, .None
}

// The next prepare reuses the committed colors instead of advancing the engine (the
// host's focus-only retry within one draw). Consumed by that prepare.
syntax_hold_progress :: proc(v: ^View) {
	if usable(v) {
		v.syntax.hold = true
	}
}

syntax_destroy :: proc(v: ^View) {
	s := &v.syntax
	if s.index_up {
		decor.index_destroy(&s.index)
	}
	delete(s.scratch)
	delete(s.hit_ords)
	delete(s.fmt_hits)
	delete(s.marks)
	delete(s.formats)
	delete(s.marker_blob)
	delete(s.row_start)
	delete(s.row_idx)
	delete(s.row_marks)
	delete(s.bounds)
	v.syntax = {}
}

// ---- one scheduled pass ------------------------------------------------------------------

// The plan of one prepare: where its colors come from and the phase it would publish.
Syntax_Pass :: struct {
	hl_on:   bool, // non-plaintext language and a nonempty window
	reuse:   bool, // stored runs are served unchanged (zero engine work)
	pending: Syntax_Phase, // phase published on commit
	batch:   hl.Batch, // owned; released by syntax_pass_destroy
	has_b:   bool,
	pal:     ^decor.Palette,
	decor_on: bool,
	store_uid, store_rev: u64,
}

syntax_pass_destroy :: proc(p: ^Syntax_Pass) {
	if p.has_b {
		hl.batch_destroy(&p.batch)
	}
	p^ = {}
}

@(private)
store_has_owners :: proc(s: ^decor.Decor_Store) -> bool {
	return len(s.marks) > 0 || len(s.formats) > 0
}

@(private)
map_engine_error :: proc(v: ^View, err: editor.Error) -> Error {
	v.syntax.last_error = err
	if err == .Out_Of_Memory {
		return .Allocation
	}
	return .Syntax
}

// Decides the pass and performs its single engine advance. `rows_ok` says the committed
// rows are all reusable for the window (checked by the caller). On error nothing is
// committed; engine progress (a catch-up already done) is kept and the committed phase
// stays in force for the retry.
syntax_begin :: proc(v: ^View, win: Window, count: uint, rows_ok: bool, hold: bool) -> (Syntax_Pass, Error) {
	p: Syntax_Pass
	s := &v.syntax
	eng := v.eng
	lang := editor.engine_language(eng)
	p.hl_on = lang != .PlainText && count > 0
	store := editor.engine_decor(eng)
	p.store_uid, p.store_rev = store.uid, store.revision
	p.decor_on = count > 0 && store_has_owners(store)

	stored_ok :=
		count > 0 &&
		rows_ok &&
		v.committed &&
		s.commit.valid &&
		s.commit.revision == eng.revision &&
		s.commit.lang == lang &&
		s.commit.win == win &&
		s.commit.font_gen == v.font_gen &&
		s.commit.size == v.size &&
		s.commit.base == v.style.text &&
		s.commit.store_uid == store.uid &&
		s.commit.store_rev == store.revision &&
		(!p.decor_on || decor_window_current(s, win, store, eng.revision))
	// The pass is handed over only on success; every failure returns an empty one.
	published := false
	defer if !published {
		syntax_pass_destroy(&p)
	}
	if stored_ok {
		phase := s.commit.phase
		switch {
		case !p.hl_on || phase == .Exact || hold:
			p.reuse = true
			p.pending = Syntax_Phase.Exact
			if p.hl_on {
				p.pending = phase
			}
			s.stats.reused_frames += 1
			published = true
			return p, .None
		case phase == .Catching_Up:
			done, cerr := syntax_catch_up(v)
			if cerr != .None {
				return {}, cerr
			}
			p.reuse = true
			p.pending = Syntax_Phase.Catching_Up
			if done {
				p.pending = .Requery
			}
			s.stats.reused_frames += 1
			published = true
			return p, .None
		}
		// Requery falls through to a fetch.
	}
	// ---- fresh colors for the whole window
	p.pending = .Exact
	if p.hl_on {
		pal, perr := editor.engine_palette(eng)
		if perr != .None {
			return {}, map_engine_error(v, perr)
		}
		p.pal = pal
		if ferr := syntax_fetch(v, &p, win); ferr != .None {
			return {}, ferr
		}
	}
	if p.decor_on {
		if derr := syntax_decor_window(v, win); derr != .None {
			return {}, derr
		}
	} else {
		clear(&s.marks)
		clear(&s.formats)
		// No live window references remain. Let the post-commit trim
		// release large per-row indexes and marker bytes as well.
		clear(&s.row_idx)
		clear(&s.row_start)
		clear(&s.marker_blob)
		s.dwin.valid = false
	}
	published = true
	return p, .None
}

// One bounded token request for the window; validates the batch shape and its
// approximation flag against the engine.
@(private)
syntax_fetch :: proc(v: ^View, p: ^Syntax_Pass, win: Window) -> Error {
	s := &v.syntax
	b, herr := editor.engine_tokens_for_lines(v.eng, win.first, win.to, v.allocator)
	s.stats.requests += 1
	if herr != .None {
		hl.batch_destroy(&b)
		return map_engine_error(v, herr)
	}
	count := window_count(win)
	if b.first != win.first || uint(len(b.offsets)) != count + 1 || b.offsets[0] != 0 || b.offsets[len(b.offsets) - 1] != uint(len(b.tokens)) {
		hl.batch_destroy(&b)
		s.last_error = .Invalid_Config
		return .Syntax
	}
	for i in 1 ..< len(b.offsets) {
		if b.offsets[i] < b.offsets[i - 1] {
			hl.batch_destroy(&b)
			s.last_error = .Invalid_Config
			return .Syntax
		}
	}
	if b.approximate != editor.engine_highlight_is_approximate(v.eng) {
		hl.batch_destroy(&b)
		s.last_error = .Invalid_Config
		return .Syntax
	}
	p.batch = b
	p.has_b = true
	p.pending = Syntax_Phase.Exact
	if b.approximate {
		p.pending = .Catching_Up
	}
	return .None
}

// True when the window decoration copies were produced for exactly this key.
@(private)
decor_window_current :: proc(s: ^Syntax, win: Window, store: ^decor.Decor_Store, revision: u64) -> bool {
	d := s.dwin
	return d.valid && d.win == win && d.store_uid == store.uid && d.store_rev == store.revision && d.revision == revision
}

@(private)
decor_error :: proc(s: ^Syntax, derr: decor.Error) -> Error {
	#partial switch derr {
	case .Out_Of_Memory:
		s.last_error = .Out_Of_Memory
		return .Allocation
	case .Overflow:
		s.last_error = .Overflow
	case:
		s.last_error = .Invalid_Config
	}
	return .Syntax
}

// Canonical ordinal order of the copied window marks (spans and points merged).
@(private)
mark_ordinal_less :: proc(a, b: Win_Mark) -> bool {
	return a.ordinal < b.ordinal
}

@(private)
win_mark_of :: proc(m: decor.Mark, ordinal: uint) -> Win_Mark {
	return Win_Mark {
		from = m.from,
		to = m.to,
		color = m.style.color,
		opacity = m.style.opacity,
		background = m.style.background,
		underline = m.style.underline,
		strike = m.style.strike,
		min_width = m.style.min_width,
		ordinal = ordinal,
	}
}

// Viewport-only decoration queries. Spans cover the visible bytes
// [first row start, last row end); width-bearing points cover [first row start, start of
// the first excluded row) and include EOF only when the window reaches the final row;
// each visible row asks the index for its lowest-ordinal line format. Copies every field
// so no store borrow outlives the call, merges spans and points in canonical ordinal
// order and buckets them per row (no per-row scan of the whole window).
@(private)
syntax_decor_window :: proc(v: ^View, win: Window) -> Error {
	s := &v.syntax
	eng := v.eng
	store := editor.engine_decor(eng)
	doc := editor.engine_doc(eng)
	s.dwin.valid = false
	if !s.index_up {
		decor.index_init(&s.index, v.allocator)
		s.index_up = true
	}
	was_current := decor.index_is_current(&s.index, store, doc, eng.revision)
	if derr := decor.index_prepare(&s.index, store, doc, eng.revision); derr != .None {
		return decor_error(s, derr)
	}
	if !was_current {
		s.stats.index_builds += 1
	}
	count := int(window_count(win))
	first_rng := document.document_line_range(doc, win.first)
	lo := first_rng.from
	hi := document.document_line_range(doc, win.to - 1).to
	clear(&s.marks)
	clear(&s.formats)
	clear(&s.marker_blob)
	if derr := decor.index_query_spans(&s.index, store, doc, eng.revision, lo, hi, &s.hit_ords); derr != .None {
		return decor_error(s, derr)
	}
	for ord in s.hit_ords {
		_, m, merr := decor.index_mark_at(&s.index, store, doc, eng.revision, ord)
		if merr != .None {
			return decor_error(s, merr)
		}
		if _, aerr := append(&s.marks, win_mark_of(m, ord)); aerr != nil {
			s.last_error = .Out_Of_Memory
			return .Allocation
		}
	}
	// Points: the next excluded row's start bounds the window (the LF belongs to its row);
	// the final window also reports points at EOF.
	final := win.to >= document.document_line_count(doc)
	phi := hi + 1
	if !final {
		phi = document.document_line_range(doc, win.to).from
	}
	if derr := decor.index_query_points(&s.index, store, doc, eng.revision, lo, phi, final, &s.hit_ords); derr != .None {
		return decor_error(s, derr)
	}
	npoints := 0
	for ord in s.hit_ords {
		_, m, merr := decor.index_mark_at(&s.index, store, doc, eng.revision, ord)
		if merr != .None {
			return decor_error(s, merr)
		}
		if _, aerr := append(&s.marks, win_mark_of(m, ord)); aerr != nil {
			s.last_error = .Out_Of_Memory
			return .Allocation
		}
		npoints += 1
	}
	if npoints > 0 {
		slice.sort_by(s.marks[:], mark_ordinal_less)
	}
	// Formats: one lowest-ordinal hit per visible row.
	if rerr := reserve(&s.formats, count); rerr != nil {
		s.last_error = .Out_Of_Memory
		return .Allocation
	}
	for i in 0 ..< count {
		row := win.first + uint(i)
		wf := Win_Format {
			line = row,
		}
		hit, found, ferr := decor.index_line_format(&s.index, store, doc, eng.revision, row)
		if ferr != .None {
			return decor_error(s, ferr)
		}
		if found {
			_, f, aerr := decor.index_format_at(&s.index, store, doc, eng.revision, hit.ordinal)
			if aerr != .None {
				return decor_error(s, aerr)
			}
			wf.present = true
			wf.color = f.style.color
			wf.opacity = f.style.opacity
			wf.background = f.style.background
			wf.bar_color = f.style.bar_color
			wf.bar_width = f.style.bar_width
			wf.gutter_background = f.style.gutter_background
			if gm, has := f.style.gutter_marker.?; has {
				wf.has_marker = true
				wf.marker_color = gm.color
				wf.marker_off = len(s.marker_blob)
				wf.marker_len = len(gm.text)
				if len(gm.text) > 0 {
					if _, merr := append(&s.marker_blob, ..transmute([]u8)gm.text); merr != nil {
						s.last_error = .Out_Of_Memory
						return .Allocation
					}
				}
			}
		}
		append(&s.formats, wf) // reserved above
	}
	if berr := syntax_bucket_marks(s, doc, win); berr != .None {
		return berr
	}
	s.dwin = Decor_Window {
		valid     = true,
		win       = win,
		store_uid = store.uid,
		store_rev = store.revision,
		revision  = eng.revision,
	}
	return .None
}

// Buckets the window marks per visible row (CSR in row_start/row_idx). A span lands in
// every visible row it touches, a point in its owning row only; canonical order is kept
// within each row. Cost is the sum of the rows each mark touches.
@(private)
syntax_bucket_marks :: proc(s: ^Syntax, doc: ^document.Document, win: Window) -> Error {
	count := int(window_count(win))
	clear(&s.row_idx)
	if e := resize(&s.row_start, count + 1); e != nil {
		s.last_error = .Out_Of_Memory
		return .Allocation
	}
	if e := resize(&s.bounds, count); e != nil {
		s.last_error = .Out_Of_Memory
		return .Allocation
	}
	for i in 0 ..= count {
		s.row_start[i] = 0
	}
	for mk in s.marks {
		if a, b, ok := mark_slots(doc, win, mk); ok {
			for i in a ..= b {
				s.row_start[i] += 1
			}
		}
	}
	acc := 0
	for i in 0 ..< count {
		c := s.row_start[i]
		s.row_start[i] = acc
		s.bounds[i] = acc // fill cursor
		acc += c
	}
	s.row_start[count] = acc
	if e := resize(&s.row_idx, acc); e != nil {
		s.last_error = .Out_Of_Memory
		return .Allocation
	}
	for mk, k in s.marks {
		if a, b, ok := mark_slots(doc, win, mk); ok {
			for i in a ..= b {
				s.row_idx[s.bounds[i]] = k
				s.bounds[i] += 1
			}
		}
	}
	return .None
}

// The window slots [a, b] a mark touches, or ok = false when it touches none. Spans cover
// every row whose bytes they intersect; a point belongs to the row holding its offset.
@(private)
mark_slots :: proc(doc: ^document.Document, win: Window, mk: Win_Mark) -> (a, b: int, ok: bool) {
	n := document.document_len(doc)
	if mk.from == mk.to {
		if mk.from > n {
			return 0, 0, false
		}
		r := document.document_line_at_offset(doc, mk.from)
		if r < win.first || r >= win.to {
			return 0, 0, false
		}
		return int(r - win.first), int(r - win.first), true
	}
	if mk.from >= n || mk.to <= mk.from {
		return 0, 0, false
	}
	r0 := document.document_line_at_offset(doc, mk.from)
	r1 := document.document_line_at_offset(doc, min(mk.to, n) - 1)
	r0 = max(r0, win.first)
	r1 = min(r1, win.to - 1)
	if r0 > r1 {
		return 0, 0, false
	}
	return int(r0 - win.first), int(r1 - win.first), true
}

// The copied line format of window slot `i` (a zero Win_Format when absent).
@(private)
slot_format :: proc(s: ^Syntax, i: uint) -> (f: Win_Format, ok: bool) {
	if int(i) >= len(s.formats) || !s.formats[i].present {
		return {}, false
	}
	return s.formats[i], true
}

// Fills s.scratch with the resolved display runs of window slot `i` (document row `row`)
// for entry `e`. Valid only on a non-reuse pass.
@(private)
syntax_row_runs :: proc(v: ^View, p: ^Syntax_Pass, e: ^Row_Entry, i: uint, row: uint) -> Error {
	s := &v.syntax
	eng := v.eng
	toks: []hl.Line_Token
	if p.has_b {
		toks = hl.batch_line(&p.batch, i)
		// Absolute conversion must succeed against this very revision.
		for tk in toks {
			if _, _, ok := editor.engine_line_token_range(eng, row, tk); !ok {
				s.last_error = .Invalid_Utf8
				clear(&s.scratch)
				return .Syntax
			}
		}
	}
	// Marks clipped to this row (row-local source bytes), from this row's bucket.
	clear(&s.row_marks)
	line_fmt: Maybe(Win_Format)
	if p.decor_on {
		doc := editor.engine_doc(eng)
		rng := document.document_line_range(doc, row)
		rs, re := rng.from, rng.to
		if int(i) + 1 < len(s.row_start) {
			for k in s.row_start[i] ..< s.row_start[i + 1] {
				mk := s.marks[s.row_idx[k]]
				lo := max(mk.from, rs)
				hi := min(mk.to, re)
				if lo >= hi {
					continue
				}
				c := mk
				c.from, c.to = lo - rs, hi - rs
				if _, aerr := append(&s.row_marks, c); aerr != nil {
					s.last_error = .Out_Of_Memory
					return .Allocation
				}
			}
		}
		if f, ok := slot_format(s, i); ok {
			line_fmt = f
		}
	}
	rerr := syntax_resolve_runs(&e.dmap, entry_source(e), toks, p.pal, v.style.text, s.row_marks[:], line_fmt, &s.bounds, &s.scratch)
	if rerr != .None {
		if rerr == .Allocation {
			s.last_error = .Out_Of_Memory
			return .Allocation
		}
		s.last_error = .Invalid_Utf8
		return .Syntax
	}
	s.stats.mapped_rows += 1
	s.stats.runs += len(s.scratch)
	return .None
}

// Publishes the pass at commit: the displayed phase, the scheduling flag, the consumed
// hold and the reusable color key. Nothing here can fail. The hold is consumed only here,
// so a prepare that fails before commit keeps it for the retry.
@(private)
syntax_publish :: proc(v: ^View, p: ^Syntax_Pass, win: Window) {
	s := &v.syntax
	eng := v.eng
	s.hold = false
	s.phase = p.pending
	s.refine = p.hl_on && p.pending != .Exact
	s.commit = Syntax_Commit {
		valid     = true,
		revision  = eng.revision,
		lang      = editor.engine_language(eng),
		win       = win,
		font_gen  = v.font_gen,
		size      = v.size,
		base      = v.style.text,
		store_uid = p.store_uid,
		store_rev = p.store_rev,
		phase     = p.pending,
	}
}

SCRATCH_TRIM_ELEMS :: 1 << 12

// Transient scratch: released outright when oversized.
@(private)
drop_dyn :: proc(a: ^[dynamic]$T, allocator: runtime.Allocator) {
	if cap(a^) > SCRATCH_TRIM_ELEMS {
		delete(a^)
		a^ = make([dynamic]T, 0, 0, allocator)
	}
}

// Committed window copies (reused by later passes): shrunk to their live length. A failed
// shrink keeps the larger buffer.
@(private)
shrink_dyn :: proc(a: ^[dynamic]$T, allocator: runtime.Allocator) {
	if cap(a^) > SCRATCH_TRIM_ELEMS && cap(a^) > 2 * len(a^) {
		n, err := make([dynamic]T, len(a^), len(a^), allocator)
		if err != nil {
			return
		}
		copy(n[:], a^[:])
		delete(a^)
		a^ = n
	}
}

// Releases oversized scratch after a frame (every decoration array included).
@(private)
syntax_trim_scratch :: proc(v: ^View) {
	s := &v.syntax
	if cap(s.scratch) > 1 << 16 {
		delete(s.scratch)
		s.scratch = make([dynamic]text.Color_Run, 0, 0, v.allocator)
	}
	drop_dyn(&s.hit_ords, v.allocator)
	drop_dyn(&s.fmt_hits, v.allocator)
	drop_dyn(&s.row_marks, v.allocator)
	drop_dyn(&s.bounds, v.allocator)
	shrink_dyn(&s.marks, v.allocator)
	shrink_dyn(&s.formats, v.allocator)
	shrink_dyn(&s.marker_blob, v.allocator)
	shrink_dyn(&s.row_start, v.allocator)
	shrink_dyn(&s.row_idx, v.allocator)
}

// Exact-size owned copy of `runs` (nil for an empty slice).
@(private)
runs_clone :: proc(runs: []text.Color_Run, allocator := context.allocator) -> (out: []text.Color_Run, ok: bool) {
	if len(runs) == 0 {
		return nil, true
	}
	c, err := make([]text.Color_Run, len(runs), allocator)
	if err != nil {
		return nil, false
	}
	copy(c, runs)
	return c, true
}

// True when `a` is sorted, disjoint, nonempty and within [0, limit). For tests and
// debug assertions.
syntax_runs_valid :: proc(runs: []text.Color_Run, limit: int) -> bool {
	prev := 0
	for r in runs {
		if r.from < prev || r.from >= r.to || r.to > limit {
			return false
		}
		prev = r.to
	}
	return true
}
