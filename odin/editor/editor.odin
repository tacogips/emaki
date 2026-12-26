// Package editor is the rendering-independent editor engine: transactional
// replacement edits with a read-only filter, directed selection, composition,
// bounded undo/redo, revision and dirty tracking, scrolling, visible rows and
// viewport updates, built on ../document and ../heightmap.
//
// Port of crates/emaki-core/src/editor.rs at commit 6937479. The optional Vim
// binding (default off) lives in this file; see design.md and vim_design.md. ../editor_scene/scene.odin holds the Gekko adapter; nothing in this file knows
// about rendering, events, tokenizing or IO.
//
// Styles (decorations, palette, language, highlighting) live in the engine and
// are documented in style_docs/{design,implementation}.md. The engine owns one
// embedded decor.Decor_Store, an optional palette (nil config palette stays a
// dormant logical fallback) and at most one lazily created hl.Highlighter. No
// pointer back into a movable Engine is ever persisted.
//
// Ownership: the caller owns one initialized Engine and supplies an allocator
// that outlives it. Release with engine_destroy. Never shallow-copy a live
// Engine; use engine_clone. Borrowed views (engine_text, engine_selected_text,
// visible rows, history views) expire on the next mutation or destruction.
// After engine_init the heightmap traps on allocation failure; pass a separate `map_allocator`
// when injecting allocation failures into the recoverable owners.
package editor

import "base:runtime"
import "core:math"
import "core:unicode/utf8"
import "../decor"
import "../document"
import "../heightmap"
import hl "../highlight"
import "../vim"

#assert(size_of(uint) == 8, "editor assumes 64-bit uint (Rust usize)")

// Error extends document.Error with a configuration rejection.
Error :: enum u8 {
	None,
	Invalid_Utf8,
	Overflow, // size, revision or position arithmetic exhausted
	Out_Of_Memory,
	Invalid_Config,
}

// Config mirrors Rust EditorConfig. Zero-initializing it loses Rust's defaults;
// use config_default.
Config :: struct {
	read_only:    bool,
	line_numbers: bool,
	line_height:  f32,
	font_size:    f32,
	vim_enabled:  bool, // appended; false by default
	language:     hl.Language_Id, // appended; .PlainText by default
	// Borrowed only during engine_init and deep-copied immediately. nil keeps the
	// logical fallback palette dormant. A non-nil palette must be ready.
	palette:      ^decor.Palette,
}

config_default :: proc() -> Config {
	return Config{read_only = false, line_numbers = true, line_height = 20.0, font_size = 13.5}
}

DEFAULT_VIEWPORT_HEIGHT :: f32(600.0)

// Optional IME composition range. The range is only meaningful when present.
Composition :: struct {
	present: bool,
	range:   document.Range,
}

// Transition_Kind classifies how the engine reached its current revision.
Transition_Kind :: enum u8 {
	Initial, // never changed since init (all other fields zero)
	Edit, // certified edit from revision old_revision (exactly new_revision - 1)
	Reset, // whole-document replacement: set_doc, undo or redo
}

// Transition describes the most recent committed document change so an observer
// (a highlighter) can invalidate incrementally. Rows are zero based and inclusive:
// first_line is the old row at the edit start, last_line the new row at the end of
// the insertion, line_delta new line count minus old line count. For every new row
// i > last_line, row i starts after a shared LF and equals old row i - line_delta.
// Published together with the document and revision; a rejected or failed
// operation leaves it untouched. Never derived from selection or viewport.
Transition :: struct {
	kind:         Transition_Kind,
	old_revision: u64,
	new_revision: u64,
	first_line:   uint,
	last_line:    uint,
	line_delta:   int,
}

// Ex_Command is the caller-executed command from a submitted Ex prompt. The
// strings borrow controller storage until the next engine mutation or destroy.
Ex_Command :: struct {
	name: string,
	args: string,
}

// Stage edits in a separate document. Only swap storage after every fallible
// step, so a failed transaction preserves all existing document borrows.
// The controller lives in one of two fixed
// slots selected by `vim_idx`; the inactive slot is zeroed except while a
// transaction holds a cloned candidate. No pointer into an Engine is persisted.
Engine :: struct {
	doc:               document.Document,
	vims:              [2]vim.Controller, // present iff vims[vim_idx].ready
	vim_idx:           u8,
	selection:         document.Selection,
	history:           document.History,
	hm:                heightmap.Heightmap,
	read_only:         bool,
	line_numbers:      bool,
	font_size:         f32,
	scroll_top:        f32,
	viewport_height:   f32,
	composition:       Composition,
	preferred_col:     uint,
	has_preferred_col: bool,
	clean_baseline:    string, // owned copy
	revision:          u64,
	transition:        Transition, // most recent committed document change
	allocator:         runtime.Allocator,
	ready:             bool,
	// Styles. Appended; all dormant (no allocation) unless used.
	decor_store:       decor.Decor_Store, // always initialized once ready; stable owner
	palette:           decor.Palette, // ready only once materialized or configured
	language:          hl.Language_Id,
	lexer:             hl.Highlighter, // ready only after the first token request
}

// One visible text row. `text` borrows the document.
Visible_Row :: struct {
	index:  uint,
	range:  document.Range, // byte range excluding the LF
	text:   string,
	top:    f32, // text top minus scroll
	height: f32, // text height
}

// ---------------------------------------------------------------------------
// Lifetime

// engine_init builds an engine from `text` (copied). On any error `e` is left
// zeroed and nothing leaks. `map_allocator` defaults to `allocator`.
engine_init :: proc(
	e: ^Engine,
	text: string,
	config: Config,
	allocator := context.allocator,
	map_allocator: runtime.Allocator = {},
) -> Error {
	ensure(!e.ready, "Engine already initialized; call engine_destroy first")
	e^ = {}
	if !(is_finite(config.line_height) && config.line_height > 0) {
		return .Invalid_Config
	}
	if !language_valid(config.language) || (config.palette != nil && !config.palette.ready) {
		return .Invalid_Config
	}
	if derr := document.document_init(&e.doc, text, allocator); derr != .None {
		e^ = {}
		return from_doc(derr)
	}
	baseline, berr := clone_text(text, allocator)
	if berr != .None {
		document.document_destroy(&e.doc)
		e^ = {}
		return berr
	}
	if config.vim_enabled {
		if verr := vim.controller_init(&e.vims[0], allocator); verr != .None {
			document.document_destroy(&e.doc)
			free_text(baseline, allocator)
			e^ = {}
			return from_vim(verr)
		}
	}
	// An empty store allocates nothing, so default init stays within the legacy
	// allocation budget. A supplied palette is copied now and never retained.
	if serr := decor.store_init(&e.decor_store, allocator); serr != .None {
		init_unwind(e, baseline, allocator)
		return from_decor(serr)
	}
	if config.palette != nil {
		if perr := decor.palette_clone(&e.palette, config.palette, allocator); perr != .None {
			init_unwind(e, baseline, allocator)
			return from_decor(perr)
		}
	}
	e.language = config.language
	e.clean_baseline = baseline
	document.history_init(&e.history, document.DEFAULT_HISTORY_BYTES, allocator)
	lines := document.document_line_count(&e.doc)
	if !heightmap.try_init_uniform(&e.hm, config.line_height, lines, pick_map_allocator(allocator, map_allocator)) {
		document.history_destroy(&e.history)
		init_unwind(e, baseline, allocator)
		return .Out_Of_Memory
	}
	e.selection = document.selection_cursor(0)
	e.read_only = config.read_only
	e.line_numbers = config.line_numbers
	e.font_size = config.font_size
	e.scroll_top = 0
	e.viewport_height = DEFAULT_VIEWPORT_HEIGHT
	e.revision = 0
	e.allocator = allocator
	e.ready = true
	return .None
}

// engine_destroy releases every owner exactly once and zeroes the engine.
engine_destroy :: proc(e: ^Engine) {
	if !e.ready {
		return
	}
	document.document_destroy(&e.doc)
	for i in 0 ..< 2 {
		if e.vims[i].ready {
			vim.controller_destroy(&e.vims[i])
		}
	}
	document.history_destroy(&e.history)
	heightmap.destroy(&e.hm)
	hl.highlighter_destroy(&e.lexer)
	decor.palette_destroy(&e.palette)
	decor.store_destroy(&e.decor_store)
	free_text(e.clean_baseline, e.allocator)
	e^ = {}
}

// Unwinds every component initialized before Engine.ready became true.
@(private)
init_unwind :: proc(e: ^Engine, baseline: string, allocator: runtime.Allocator) {
	decor.palette_destroy(&e.palette)
	decor.store_destroy(&e.decor_store)
	if e.vims[0].ready {
		vim.controller_destroy(&e.vims[0])
	}
	free_text(baseline, allocator)
	document.document_destroy(&e.doc)
	e^ = {}
}

// engine_clone composes document_clone, history_clone, heightmap.clone and a
// fresh baseline copy (Rust derived Clone). `dst` must be zeroed.
engine_clone :: proc(
	dst: ^Engine,
	src: ^Engine,
	allocator := context.allocator,
	map_allocator: runtime.Allocator = {},
) -> Error {
	return engine_clone_internal(dst, src, allocator, map_allocator, false)
}

// Stages independent history stacks while retaining immutable snapshots.
// The caller serializes access to shared snapshots, including destruction.
// lifetime: each snapshot allocator outlives every engine sharing its payload.
engine_clone_projection :: proc(dst, src: ^Engine, allocator := context.allocator, map_allocator: runtime.Allocator = {}) -> Error {
 return engine_clone_internal(dst, src, allocator, map_allocator, true)
}

@(private)
engine_clone_internal :: proc(dst, src: ^Engine, allocator, map_allocator: runtime.Allocator, projection: bool) -> Error {
	check(src)
	ensure(dst != src, "cannot clone an engine onto itself")
	ensure(!dst.ready, "engine_clone needs a zeroed destination")
	dst^ = {}
	if derr := document.document_clone(&dst.doc, &src.doc, allocator); derr != .None {
		dst^ = {}
		return from_doc(derr)
	}
	baseline, berr := clone_text(src.clean_baseline, allocator)
	if berr != .None {
		document.document_destroy(&dst.doc)
		dst^ = {}
		return berr
	}
	herr := document.history_clone_projection(&dst.history, &src.history, allocator) if projection else document.history_clone(&dst.history, &src.history, allocator)
	if herr != .None {
		document.document_destroy(&dst.doc)
		free_text(baseline, allocator)
		dst^ = {}
		return from_doc(herr)
	}
	if sv := cur_vim(src); sv.ready {
		if verr := vim.controller_clone(&dst.vims[0], sv, allocator); verr != .None {
			document.history_destroy(&dst.history)
			document.document_destroy(&dst.doc)
			free_text(baseline, allocator)
			dst^ = {}
			return from_vim(verr)
		}
	}
	if serr := clone_styles(dst, src, allocator); serr != .None {
		if dst.vims[0].ready {
			vim.controller_destroy(&dst.vims[0])
		}
		document.history_destroy(&dst.history)
		document.document_destroy(&dst.doc)
		free_text(baseline, allocator)
		dst^ = {}
		return serr
	}
	heightmap.clone(&dst.hm, &src.hm, pick_map_allocator(allocator, map_allocator))
	dst.clean_baseline = baseline
	dst.selection = src.selection
	dst.read_only = src.read_only
	dst.line_numbers = src.line_numbers
	dst.font_size = src.font_size
	dst.scroll_top = src.scroll_top
	dst.viewport_height = src.viewport_height
	dst.composition = src.composition
	dst.preferred_col = src.preferred_col
	dst.has_preferred_col = src.has_preferred_col
	dst.revision = src.revision
	dst.transition = src.transition
	dst.allocator = allocator
	dst.ready = true
	return .None
}

// ---------------------------------------------------------------------------
// Queries (borrowed; they expire on the next mutation)

engine_doc :: proc(e: ^Engine) -> ^document.Document {
	check(e)
	return &e.doc
}

engine_text :: proc(e: ^Engine) -> string {
	check(e)
	return document.document_text(&e.doc)
}

engine_selection :: proc(e: ^Engine) -> document.Selection {
	check(e)
	return e.selection
}

engine_heightmap :: proc(e: ^Engine) -> ^heightmap.Heightmap {
	check(e)
	return &e.hm
}

// Layout updates only (text heights, blocks). Line-count changes belong to the
// engine's own synchronization.
engine_heightmap_mut :: proc(e: ^Engine) -> ^heightmap.Heightmap {
	check(e)
	return &e.hm
}

engine_history :: proc(e: ^Engine) -> ^document.History {
	check(e)
	return &e.history
}

engine_is_read_only :: proc(e: ^Engine) -> bool {
	check(e)
	return e.read_only
}

engine_line_numbers :: proc(e: ^Engine) -> bool {
	check(e)
	return e.line_numbers
}

engine_font_size :: proc(e: ^Engine) -> f32 {
	check(e)
	return e.font_size
}

engine_scroll_top :: proc(e: ^Engine) -> f32 {
	check(e)
	return e.scroll_top
}

engine_viewport_height :: proc(e: ^Engine) -> f32 {
	check(e)
	return e.viewport_height
}

engine_revision :: proc(e: ^Engine) -> u64 {
	check(e)
	return e.revision
}

// The most recent committed document transition (by value).
engine_transition :: proc(e: ^Engine) -> Transition {
	check(e)
	return e.transition
}

engine_composition :: proc(e: ^Engine) -> (range: document.Range, present: bool) {
	check(e)
	return e.composition.range, e.composition.present
}

// Dirty means byte inequality with the last clean snapshot.
engine_is_dirty :: proc(e: ^Engine) -> bool {
	check(e)
	return document.document_text(&e.doc) != e.clean_baseline
}

engine_clean_baseline :: proc(e: ^Engine) -> string {
	check(e)
	return e.clean_baseline
}

// ---------------------------------------------------------------------------
// Direct assignments (no revision change)

engine_set_read_only :: proc(e: ^Engine, read_only: bool) {
	check(e)
	e.read_only = read_only
}

// Arbitrary caller offsets are stored unchecked, as in Rust. Never slice with
// them unchecked.
engine_set_composition :: proc(e: ^Engine, range: document.Range, present: bool) {
	check(e)
	e.composition = Composition{present, range if present else document.Range{}}
}

// mark_clean replaces only the owned baseline.
engine_mark_clean :: proc(e: ^Engine) -> Error {
	check(e)
	fresh, err := clone_text(document.document_text(&e.doc), e.allocator)
	if err != .None {
		return err
	}
	free_text(e.clean_baseline, e.allocator)
	e.clean_baseline = fresh
	return .None
}

// ---------------------------------------------------------------------------
// Whole-document load

// engine_set_doc replaces the whole document without recording history. It
// resets cursor, composition, preferred column and scroll, synchronizes the
// existing map and bumps the revision (even for equal text). Both stacks, the
// viewport and the config survive. Allowed in read-only mode.
engine_set_doc :: proc(e: ^Engine, text: string) -> Error {
	check(e)
	if e.revision == max(u64) {
		return .Overflow
	}
	staged: document.Document
	if derr := document.document_init(&staged, text, e.allocator); derr != .None {
		return from_doc(derr)
	}
	defer document.document_destroy(&staged)
	baseline, berr := clone_text(text, e.allocator)
	if berr != .None {
		return berr
	}
	// Commit: nothing below can fail recoverably.
	document.document_swap_contents(&e.doc, &staged)
	free_text(e.clean_baseline, e.allocator)
	e.clean_baseline = baseline
	e.selection = document.selection_cursor(0)
	e.composition = {}
	e.has_preferred_col = false
	e.preferred_col = 0
	heightmap.set_line_count(&e.hm, document.document_line_count(&e.doc))
	e.scroll_top = 0
	if v := cur_vim(e); v.ready {
		vim.on_document_boundary(v)
	}
	publish_reset(e)
	return .None
}

// ---------------------------------------------------------------------------
// Selection

// set_selection clamps each endpoint to a scalar boundary without sorting.
engine_set_selection :: proc(e: ^Engine, sel: document.Selection) {
	check(e)
	e.selection = document.Selection {
		document.document_clamp_char_boundary(&e.doc, sel.anchor),
		document.document_clamp_char_boundary(&e.doc, sel.head),
	}
	e.has_preferred_col = false
	e.preferred_col = 0
}

engine_select_all :: proc(e: ^Engine) {
	check(e)
	e.selection = document.Selection{0, document.document_len(&e.doc)}
	e.has_preferred_col = false
	e.preferred_col = 0
}

// Borrows the ordered slice of the document.
engine_selected_text :: proc(e: ^Engine) -> string {
	check(e)
	text := document.document_text(&e.doc)
	from := int(document.selection_from(e.selection))
	to := int(document.selection_to(e.selection))
	return text[from:to]
}

engine_move_left :: proc(e: ^Engine, extend: bool) {
	check(e)
	next: uint
	if !extend && !document.selection_is_empty(e.selection) {
		next = document.selection_from(e.selection)
	} else {
		next = document.document_prev_char_boundary(&e.doc, e.selection.head)
	}
	move_head(e, next, extend)
}

engine_move_right :: proc(e: ^Engine, extend: bool) {
	check(e)
	next: uint
	if !extend && !document.selection_is_empty(e.selection) {
		next = document.selection_to(e.selection)
	} else {
		next = document.document_next_char_boundary(&e.doc, e.selection.head)
	}
	move_head(e, next, extend)
}

engine_move_up :: proc(e: ^Engine, extend: bool) {
	check(e)
	line, col := document.document_offset_to_line_col(&e.doc, e.selection.head)
	pref := e.preferred_col if e.has_preferred_col else col
	next: uint
	if line == 0 {
		next = 0
	} else {
		next = document.document_line_col_to_offset(&e.doc, line - 1, pref)
	}
	move_head(e, next, extend)
	e.preferred_col = pref
	e.has_preferred_col = true
}

engine_move_down :: proc(e: ^Engine, extend: bool) {
	check(e)
	line, col := document.document_offset_to_line_col(&e.doc, e.selection.head)
	pref := e.preferred_col if e.has_preferred_col else col
	next: uint
	if line + 1 >= document.document_line_count(&e.doc) {
		next = document.document_len(&e.doc)
	} else {
		next = document.document_line_col_to_offset(&e.doc, line + 1, pref)
	}
	move_head(e, next, extend)
	e.preferred_col = pref
	e.has_preferred_col = true
}

engine_move_line_start :: proc(e: ^Engine, extend: bool) {
	check(e)
	line := document.document_line_at_offset(&e.doc, e.selection.head)
	move_head(e, document.document_line_range(&e.doc, line).from, extend)
}

engine_move_line_end :: proc(e: ^Engine, extend: bool) {
	check(e)
	line := document.document_line_at_offset(&e.doc, e.selection.head)
	move_head(e, document.document_line_range(&e.doc, line).to, extend)
}

@(private)
move_head :: proc(e: ^Engine, pos: uint, extend: bool) {
	anchor := e.selection.anchor if extend else pos
	e.selection = document.Selection{anchor, pos}
	e.has_preferred_col = false
	e.preferred_col = 0
	engine_scroll_to_caret(e)
}

// ---------------------------------------------------------------------------
// Layout and scrolling

// Accepts finite positive heights only, then reclamps the current scroll.
engine_set_viewport_height :: proc(e: ^Engine, height: f32) {
	check(e)
	if is_finite(height) && height > 0 {
		e.viewport_height = height
		e.scroll_top = heightmap.clamp_scroll(&e.hm, e.scroll_top, e.viewport_height)
	}
}

engine_scroll_to :: proc(e: ^Engine, top: f32) {
	check(e)
	e.scroll_top = heightmap.clamp_scroll(&e.hm, top, e.viewport_height)
}

engine_scroll_by :: proc(e: ^Engine, delta_y: f32) {
	check(e)
	engine_scroll_to(e, e.scroll_top + delta_y)
}

// Uses the head row's text top and bottom, excluding block spacing.
engine_scroll_to_caret :: proc(e: ^Engine) {
	check(e)
	line := document.document_line_at_offset(&e.doc, e.selection.head)
	top := heightmap.line_top(&e.hm, line)
	bottom := top + heightmap.text_height(&e.hm, line)
	if top < e.scroll_top {
		engine_scroll_to(e, top)
	} else if bottom > e.scroll_top + e.viewport_height {
		engine_scroll_to(e, bottom - e.viewport_height)
	}
}

// Rust visible_lines: [from, to) from the heightmap, which may include the row
// that starts exactly at the bottom edge.
engine_visible_lines :: proc(e: ^Engine) -> (from, to: uint) {
	check(e)
	return heightmap.visible_range(&e.hm, e.scroll_top, e.viewport_height)
}

// engine_visible_rows replaces `out` with the visible rows whose text band
// intersects the viewport. `top` is the text top minus scroll.
engine_visible_rows :: proc(e: ^Engine, out: ^[dynamic]Visible_Row) {
	check(e)
	clear(out)
	from, to := engine_visible_lines(e)
	for row in from ..< to {
		top := heightmap.line_top(&e.hm, row) - e.scroll_top
		height := heightmap.text_height(&e.hm, row)
		if !(top < e.viewport_height) || !(top + height > 0) {
			continue
		}
		append(
			out,
			Visible_Row {
				index = row,
				range = document.document_line_range(&e.doc, row),
				text = document.document_line_text(&e.doc, row),
				top = top,
				height = height,
			},
		)
	}
}

// ---------------------------------------------------------------------------
// Transactional replacement

// engine_apply_edit applies `edit` with read-only filtering and optional
// history recording. `applied` is true iff the document was replaced (an
// accepted empty edit counts). A rejection (denied event, unordered or
// interior-byte bounds) returns (false, .None); resource and encoding failures
// return a non-None error. Both leave every observable field untouched. The
// edit's insertion may borrow from this engine's document or selection.
// No automatic scroll happens here.
engine_apply_edit :: proc(
	e: ^Engine,
	edit: document.Edit,
	next_sel: document.Selection,
	event: document.User_Event,
	record_history: bool,
) -> (
	applied: bool,
	err: Error,
) {
	check(e)
	changed := edit.from != edit.to || len(edit.insert) != 0
	if !document.allow_transaction(e.read_only, changed, event) {
		return false, .None
	}
	if e.revision == max(u64) {
		return false, .Overflow
	}
	staged: document.Document
	ok, aerr := document.document_build_edit(&staged, &e.doc, edit, e.allocator)
	defer document.document_destroy(&staged)
	if aerr != .None {
		return false, from_doc(aerr)
	}
	if !ok {
		return false, .None
	}

	// Transition numbers come only from the two documents, checked before any
	// history mutation so a failure here leaves everything untouched.
	ins := uint(len(edit.insert))
	if ins > max(uint) - edit.from {
		return false, .Overflow
	}
	first_line := document.document_line_at_offset(&e.doc, edit.from)
	last_line := document.document_line_at_offset(&staged, edit.from + ins)
	old_lines := document.document_line_count(&e.doc)
	new_lines := document.document_line_count(&staged)
	if old_lines > uint(max(int)) || new_lines > uint(max(int)) {
		return false, .Overflow
	}
	line_delta := int(new_lines) - int(old_lines)

	next := document.Selection {
		document.document_clamp_char_boundary(&staged, next_sel.anchor),
		document.document_clamp_char_boundary(&staged, next_sel.head),
	}
	comp := e.composition
	if comp.present {
		mapped, mok := document.range_map_through(comp.range, edit)
		if !mok {
			return false, .Overflow
		}
		comp.range = mapped
	}

	// Stage the decoration mapping in a temporary copy so a failure leaves the
	// live store (and every borrow into it) untouched. Two empty tables map to a
	// no-op, so they are never staged. Mapping reads only edit.from, edit.to and
	// len(edit.insert), in old coordinates.
	staged_decor: decor.Decor_Store
	defer decor.store_destroy(&staged_decor)
	map_decor := len(e.decor_store.marks) != 0 || len(e.decor_store.formats) != 0
	if map_decor {
		if cerr := decor.store_clone(&staged_decor, &e.decor_store, e.allocator); cerr != .None {
			return false, from_decor(cerr)
		}
		if merr := decor.store_map_through_edit(&staged_decor, edit); merr != .None {
			return false, from_decor(merr)
		}
	}

	evicted_charge: uint
	evicted := false
	if record_history && changed {
		charge, fits := document.entry_charge(uint(len(document.document_text(&e.doc))), uint(len(document.document_text(&staged))))
		if !fits {
			return false, .Overflow
		}
		// An entry that would be evicted at once is accounted for without copying its documents.
		if document.history_push_would_evict(&e.history, charge) {
			evicted_charge, evicted = charge, true
		}
	}
	if record_history && changed && !evicted {
		entry: document.History_Entry
		if eerr := document.entry_init(
			&entry,
			document.document_text(&e.doc),
			document.document_text(&staged),
			e.selection,
			next,
			e.allocator,
		); eerr != .None {
			return false, from_doc(eerr)
		}
		// history_push is the last recoverably fallible step.
		if perr := document.history_push(&e.history, &entry); perr != .None {
			document.entry_destroy(&entry)
			return false, from_doc(perr)
		}
	}

	if evicted {
		document.history_push_evicted(&e.history, evicted_charge)
	}
	document.document_swap_contents(&e.doc, &staged)
	if map_decor {
		// Exchange only the owned tables and revision. The live store keeps its
		// address, uid, allocator and ready flag; the deferred destroy frees the
		// retired tables through the temporary (same allocator).
		e.decor_store.marks, staged_decor.marks = staged_decor.marks, e.decor_store.marks
		e.decor_store.formats, staged_decor.formats = staged_decor.formats, e.decor_store.formats
		e.decor_store.revision, staged_decor.revision = staged_decor.revision, e.decor_store.revision
	}
	e.selection = next
	e.composition = comp
	e.has_preferred_col = false
	e.preferred_col = 0
	heightmap.set_line_count(&e.hm, document.document_line_count(&e.doc))
	e.transition = Transition {
		kind         = .Edit,
		old_revision = e.revision,
		new_revision = e.revision + 1,
		first_line   = first_line,
		last_line    = last_line,
		line_delta   = line_delta,
	}
	if e.lexer.ready {
		hl.invalidate_from(&e.lexer, first_line, last_line, line_delta) // allocation free
	}
	e.revision += 1
	return true, .None
}

// Replaces the ordered selection with `text` (Input_Type, recorded) and
// collapses at start plus the inserted byte length.
engine_insert_text :: proc(e: ^Engine, text: string) -> (applied: bool, err: Error) {
	return replace_input(e, text, .Input_Type)
}

// Record one paste even for a multiline replacement of a reversed selection.
engine_paste_text :: proc(e: ^Engine, text: string) -> (applied: bool, err: Error) {
	if len(text) == 0 {return false, .None}
	return replace_input(e, text, .Input_Paste)
}

@(private)
replace_input :: proc(e: ^Engine, text: string, event: document.User_Event) -> (applied: bool, err: Error) {
	check(e)
	from := document.selection_from(e.selection)
	to := document.selection_to(e.selection)
	n := uint(len(text))
	if n > max(uint) - from {
		return false, .Overflow
	}
	applied, err = engine_apply_edit(
		e,
		document.Edit{from, to, text},
		document.selection_cursor(from + n),
		event,
		true,
	)
	if applied {
		engine_scroll_to_caret(e)
	}
	return
}

engine_delete_backward :: proc(e: ^Engine) -> (applied: bool, err: Error) {
	check(e)
	from, to: uint
	if !document.selection_is_empty(e.selection) {
		from, to = document.selection_from(e.selection), document.selection_to(e.selection)
	} else {
		from, to = document.document_prev_char_boundary(&e.doc, e.selection.head), e.selection.head
	}
	if from == to {
		return false, .None
	}
	applied, err = engine_apply_edit(e, document.Edit{from, to, ""}, document.selection_cursor(from), .Delete_Backward, true)
	if applied {
		engine_scroll_to_caret(e)
	}
	return
}

engine_delete_forward :: proc(e: ^Engine) -> (applied: bool, err: Error) {
	check(e)
	from, to: uint
	if !document.selection_is_empty(e.selection) {
		from, to = document.selection_from(e.selection), document.selection_to(e.selection)
	} else {
		from, to = e.selection.head, document.document_next_char_boundary(&e.doc, e.selection.head)
	}
	if from == to {
		return false, .None
	}
	applied, err = engine_apply_edit(e, document.Edit{from, to, ""}, document.selection_cursor(from), .Delete_Forward, true)
	if applied {
		engine_scroll_to_caret(e)
	}
	return
}

// ---------------------------------------------------------------------------
// History restore (bypasses read-only)

engine_undo :: proc(e: ^Engine) -> (applied: bool, err: Error) {
	return restore(e, true)
}

engine_redo :: proc(e: ^Engine) -> (applied: bool, err: Error) {
	return restore(e, false)
}

// Stages a fresh document from the entry text, then moves the entry between
// stacks, then installs. The saved selection is length-clamped only: it was
// valid in that snapshot (see proofs/Editor.lean).
@(private)
restore :: proc(e: ^Engine, undo: bool) -> (applied: bool, err: Error) {
	check(e)
	depth := document.history_undo_depth(&e.history) if undo else document.history_redo_depth(&e.history)
	if depth == 0 {
		return false, .None
	}
	if e.revision == max(u64) {
		return false, .Overflow
	}
	view: document.History_Entry_View
	ok: bool
	if undo {
		view, ok = document.history_undo_at(&e.history, depth - 1)
	} else {
		view, ok = document.history_redo_at(&e.history, depth - 1)
	}
	if !ok {
		return false, .None
	}
	text := view.before_doc if undo else view.after_doc
	saved := view.before_sel if undo else view.after_sel

	staged: document.Document
	if derr := document.document_init(&staged, text, e.allocator); derr != .None {
		return false, from_doc(derr)
	}
	defer document.document_destroy(&staged)
	// The stack transfer is the last recoverable step; `text` and `view` are no
	// longer read after it.
	popped: document.History_Entry
	found: bool
	herr: document.Error
	if undo {
		found, herr = document.history_undo(&e.history, &popped)
	} else {
		found, herr = document.history_redo(&e.history, &popped)
	}
	if herr != .None {
		return false, from_doc(herr)
	}
	if popped.ready {
		document.entry_destroy(&popped)
	}
	if !found {
		return false, .None
	}

	document.document_swap_contents(&e.doc, &staged)
	e.selection = document.selection_clamp(saved, document.document_len(&e.doc))
	heightmap.set_line_count(&e.hm, document.document_line_count(&e.doc))
	engine_scroll_to_caret(e)
	publish_reset(e)
	return true, .None
}

// ---------------------------------------------------------------------------
// Vim binding (optional; default off)
//
// The controller decides; the engine applies. Exactly one reduction per key
// (vim.handle_key on the active payload only), then at most one host action:
//   None        nothing
//   Move        engine_set_selection, then engine_scroll_to_caret
//   Replace     engine_apply_edit(.Input_Type, recorded), then reveal
//   Undo/Redo   engine_undo / engine_redo (restore reveals itself)
//   Ex_Command  returned verbatim to the caller
// A key that can reach a fallible host action runs on a deep-cloned candidate
// controller (the inactive slot); the candidate is destroyed on a host error
// and published (slot flip, no allocation) otherwise. Every other key reduces
// the live controller directly, so motions never clone or allocate here.

// engine_vim_enabled is true exactly when a live controller is present.
engine_vim_enabled :: proc(e: ^Engine) -> bool {
	check(e)
	return cur_vim(e).ready
}

// engine_set_vim_enabled enables (fresh Normal when previously off, otherwise
// the session is kept) or disables (the session is dropped). Every successful
// call bumps the revision once, including off -> off; the last document
// Transition is preserved by value and so may predate the revision.
engine_set_vim_enabled :: proc(e: ^Engine, enabled: bool) -> Error {
	check(e)
	if e.revision == max(u64) {
		return .Overflow
	}
	live := cur_vim(e)
	if enabled && !live.ready {
		if verr := vim.controller_init(live, e.allocator); verr != .None {
			live^ = {}
			return from_vim(verr)
		}
	} else if !enabled && live.ready {
		vim.controller_destroy(live)
	}
	e.revision += 1
	return .None
}

// engine_vim_snapshot forwards the controller's borrowed snapshot; the strings
// expire on the next engine mutation or destroy.
engine_vim_snapshot :: proc(e: ^Engine) -> (snap: vim.Snapshot, present: bool) {
	check(e)
	if v := cur_vim(e); v.ready {
		return vim.snapshot(v), true
	}
	return {}, false
}

engine_cursor_shape :: proc(e: ^Engine) -> vim.Cursor_Shape {
	check(e)
	if v := cur_vim(e); v.ready {
		return vim.cursor_shape(v)
	}
	return .Bar
}

// engine_allows_text_input: writable and, with Vim on, the controller permits
// typing (Insert/Replace with no prompt). Direct editing APIs are unchanged.
engine_allows_text_input :: proc(e: ^Engine) -> bool {
	check(e)
	if e.read_only {
		return false
	}
	if v := cur_vim(e); v.ready {
		return vim.allows_text_input(v)
	}
	return true
}

// engine_on_blur clears the pending prefix and count and leaves
// operator-pending. It never touches the host.
engine_on_blur :: proc(e: ^Engine) {
	check(e)
	if v := cur_vim(e); v.ready {
		vim.blur(v)
	}
}

// engine_handle_vim_key reduces one key and applies its effect. Disabled: a
// no-op returning (false, {}, false, .None) without validating the key. Errors
// return (false, {}, false, err) with every observable and hidden state
// unchanged. `ex` borrows controller storage until the next engine mutation.
engine_handle_vim_key :: proc(
	e: ^Engine,
	key: string,
	ctrl: bool,
) -> (
	consumed: bool,
	ex: Ex_Command,
	has_ex: bool,
	err: Error,
) {
	check(e)
	live := cur_vim(e)
	if !live.ready {
		return
	}
	if !utf8.valid_string(key) {
		return false, {}, false, .Invalid_Utf8
	}
	sel := e.selection
	assert(
		sel.anchor <= document.document_len(&e.doc) &&
		sel.head <= document.document_len(&e.doc) &&
		document.document_clamp_char_boundary(&e.doc, sel.anchor) == sel.anchor &&
		document.document_clamp_char_boundary(&e.doc, sel.head) == sel.head,
		"engine selection must lie on scalar boundaries",
	)

	if !vim_needs_host_txn(live, key, ctrl) {
		c, eff, verr := vim.handle_key(live, key, ctrl, &e.doc, sel)
		if verr != .None {
			return false, {}, false, from_vim(verr)
		}
		#partial switch eff.kind {
		case .None:
		case .Move:
			engine_set_selection(e, eff.selection)
			engine_scroll_to_caret(e)
		case .Ex_Command:
			ex = Ex_Command{eff.name, eff.args}
			has_ex = true
		case:
			panic("direct Vim dispatch produced a text or history effect")
		}
		return c, ex, has_ex, .None
	}

	other := 1 - e.vim_idx
	cand := &e.vims[other]
	if verr := vim.controller_clone(cand, live, e.allocator); verr != .None {
		return false, {}, false, from_vim(verr)
	}
	c, eff, verr := vim.handle_key(cand, key, ctrl, &e.doc, sel)
	if verr != .None {
		vim.controller_destroy(cand)
		return false, {}, false, from_vim(verr)
	}
	#partial switch eff.kind {
	case .Move:
		engine_set_selection(e, eff.selection)
		engine_scroll_to_caret(e)
	case .Replace:
		_, aerr := engine_apply_edit(e, document.Edit{eff.from, eff.to, eff.insert}, eff.next_sel, .Input_Type, true)
		if aerr != .None {
			vim.controller_destroy(cand)
			return false, {}, false, aerr
		}
		engine_scroll_to_caret(e)
	case .Undo:
		if _, aerr := engine_undo(e); aerr != .None {
			vim.controller_destroy(cand)
			return false, {}, false, aerr
		}
	case .Redo:
		if _, aerr := engine_redo(e); aerr != .None {
			vim.controller_destroy(cand)
			return false, {}, false, aerr
		}
	case .Ex_Command:
		ex = Ex_Command{eff.name, eff.args}
		has_ex = true
	}
	// Publish: no allocation, nothing below can fail.
	vim.controller_destroy(live)
	e.vim_idx = other
	return c, ex, has_ex, .None
}

// vim_needs_host_txn is the conservative storage classifier: true when the key
// can reach a fallible host action (Replace, Undo or Redo). It reads the
// controller only; the controller still decides the actual effect. Reviewed
// against dispatch_command and dispatch_ordinary.
@(private)
vim_needs_host_txn :: proc(c: ^vim.Controller, key: string, ctrl: bool) -> bool {
	if key == "escape" || (ctrl && key == "[") {
		return false
	}
	if c.prompt_active || c.mode == .Insert || c.mode == .Replace {
		return false
	}
	if ctrl {
		return key == "r" && c.mode == .Normal
	}
	if len(key) == 1 && key[0] >= '0' && key[0] <= '9' && (key[0] != '0' || c.count != 0) {
		return false
	}
	if c.mode == .Operator_Pending {
		op := u8('d')
		if len(c.pending) > 0 {
			op = c.pending[len(c.pending) - 1]
		}
		if op == 'y' {
			return false // yanks produce Move or None only
		}
		return key == "$" || key == "w" || (len(key) == 1 && key[0] == op)
	}
	if len(c.pending) > 0 && c.pending[len(c.pending) - 1] == 'g' {
		return false
	}
	if c.mode == .Visual || c.mode == .Visual_Line {
		if key == "d" || key == "x" || key == "c" {
			return true
		}
	}
	switch key {
	case "u", "x", "p", "o", "O":
		return true
	}
	return false
}

@(private)
cur_vim :: proc(e: ^Engine) -> ^vim.Controller {
	return &e.vims[e.vim_idx]
}

@(private)
from_vim :: proc(err: vim.Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Invalid_Input:
		return .Invalid_Utf8
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Overflow
}

// ---------------------------------------------------------------------------
// Styles: decorations, palette, language and highlighting
//
// Nothing here bumps the editor revision except engine_set_language (as in Rust).
// Decoration and palette mutation advance only the store's own revision.

// engine_decor borrows the embedded store; treat it as read-only. The pointer is
// stable for the life of the engine (the engine is never moved while borrowed).
engine_decor :: proc(e: ^Engine) -> ^decor.Decor_Store {
	check(e)
	return &e.decor_store
}

// engine_decor_mut permits store set/clear operations (pass the current document
// byte length to the setters, or use the engine_set_* helpers below). Never
// replace or destroy the owner through this pointer.
engine_decor_mut :: proc(e: ^Engine) -> ^decor.Decor_Store {
	check(e)
	return &e.decor_store
}

engine_set_marks :: proc(e: ^Engine, owner: string, marks: []decor.Mark) -> Error {
	check(e)
	return from_decor(decor.store_set_marks(&e.decor_store, owner, marks, document.document_len(&e.doc)))
}

engine_clear_marks :: proc(e: ^Engine, owner: string) -> Error {
	check(e)
	return from_decor(decor.store_clear_marks(&e.decor_store, owner))
}

engine_set_line_formats :: proc(e: ^Engine, owner: string, formats: []decor.Line_Format) -> Error {
	check(e)
	return from_decor(decor.store_set_line_formats(&e.decor_store, owner, formats, document.document_len(&e.doc)))
}

engine_clear_line_formats :: proc(e: ^Engine, owner: string) -> Error {
	check(e)
	return from_decor(decor.store_clear_line_formats(&e.decor_store, owner))
}

// engine_palette returns the read-only borrowed palette, materializing the
// fallback on first access when none was configured. On failure it returns nil
// and the engine stays dormant, so the call can be retried.
engine_palette :: proc(e: ^Engine) -> (palette: ^decor.Palette, err: Error) {
	check(e)
	if !e.palette.ready {
		fresh: decor.Palette
		if perr := decor.palette_init_fallback(&fresh, e.allocator); perr != .None {
			return nil, from_decor(perr)
		}
		e.palette = fresh // move; `fresh` is not used again
	}
	return &e.palette, .None
}

engine_language :: proc(e: ^Engine) -> hl.Language_Id {
	check(e)
	return e.language
}

// engine_set_language validates the ID, resets any active highlighter (even for
// the same ID) and bumps the revision once. PlainText releases an active
// highlighter back to the dormant state. The last document Transition is kept.
engine_set_language :: proc(e: ^Engine, lang: hl.Language_Id) -> Error {
	check(e)
	if !language_valid(lang) {
		return .Invalid_Config
	}
	if e.revision == max(u64) {
		return .Overflow
	}
	e.language = lang
	if e.lexer.ready {
		if lang == .PlainText {
			hl.highlighter_destroy(&e.lexer)
		} else {
			hl.set_language(&e.lexer, lang)
		}
	}
	e.revision += 1
	return .None
}

// engine_tokens_for_lines returns the tokens of rows [from, to) (clamped) as an
// independently owned batch (release with hl.batch_destroy). Offsets are
// line-relative; use engine_line_token_range for absolute bytes. The highlighter
// is created on first demand and published only after the request succeeds. On
// error the batch is zero. Discard stale batches after any revision change.
engine_tokens_for_lines :: proc(
	e: ^Engine,
	from_line, to_line: uint,
	allocator := context.allocator,
) -> (
	batch: hl.Batch,
	err: Error,
) {
	check(e)
	if e.lexer.ready {
		b, herr := hl.tokens_for_lines(&e.lexer, &e.doc, from_line, to_line, allocator)
		if herr != .None {
			return {}, from_hl(herr)
		}
		return b, .None
	}
	staged: hl.Highlighter
	if herr := hl.highlighter_init(&staged, e.language, hl.DEFAULT_OPTIONS, e.allocator); herr != .None {
		return {}, from_hl(herr)
	}
	b, herr := hl.tokens_for_lines(&staged, &e.doc, from_line, to_line, allocator)
	if herr != .None {
		hl.highlighter_destroy(&staged)
		return {}, from_hl(herr)
	}
	e.lexer = staged // publish (move); `staged` is not used again
	return b, .None
}

// engine_highlight_is_approximate reports the status of the last successful
// batch. A dormant highlighter is never approximate.
engine_highlight_is_approximate :: proc(e: ^Engine) -> bool {
	check(e)
	return e.lexer.ready && e.lexer.approximate
}

// engine_catch_up_highlight performs one bounded advance. done is true when no
// work remains (always for a dormant highlighter). It never changes the
// approximation flag; re-request the rows to publish exact tokens.
engine_catch_up_highlight :: proc(e: ^Engine) -> (done: bool, err: Error) {
	check(e)
	if !e.lexer.ready {
		return true, .None
	}
	pending, herr := hl.catch_up(&e.lexer, &e.doc)
	if herr != .None {
		return false, from_hl(herr)
	}
	return !pending, .None
}

// engine_line_token_range converts a line-relative token of row `line` to
// absolute document bytes. ok is false when the row does not exist, the token is
// reversed or past the row's text, or the sum overflows. Only valid against the
// revision the batch was requested at.
engine_line_token_range :: proc(e: ^Engine, line: uint, token: hl.Line_Token) -> (from, to: uint, ok: bool) {
	check(e)
	if line >= document.document_line_count(&e.doc) {
		return 0, 0, false
	}
	rng := document.document_line_range(&e.doc, line)
	if token.from > token.to || token.to > rng.to - rng.from {
		return 0, 0, false
	}
	return decor.line_token_range(rng.from, token.from, token.to)
}

// ---------------------------------------------------------------------------
// Private helpers

@(private)
language_valid :: proc(lang: hl.Language_Id) -> bool {
	return u8(lang) <= u8(hl.Language_Id.TypeScript)
}

@(private)
from_decor :: proc(err: decor.Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Overflow:
		return .Overflow
	case .Invalid_Edit, .Stale, .Invalid_Argument:
		return .Invalid_Config
	}
	return .Invalid_Config
}

@(private)
from_hl :: proc(err: hl.Error) -> Error {
	switch err {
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
	return .Invalid_Config
}

// Deep-copies the style owners of src into the zeroed dst, using `allocator`.
// On failure every acquired owner is released and dst's style fields are zero.
@(private)
clone_styles :: proc(dst, src: ^Engine, allocator: runtime.Allocator) -> Error {
	if err := decor.store_clone(&dst.decor_store, &src.decor_store, allocator); err != .None {
		return from_decor(err)
	}
	if src.palette.ready {
		if err := decor.palette_clone(&dst.palette, &src.palette, allocator); err != .None {
			decor.store_destroy(&dst.decor_store)
			return from_decor(err)
		}
	}
	if src.lexer.ready {
		if err := lexer_clone(&dst.lexer, &src.lexer, allocator); err != .None {
			decor.palette_destroy(&dst.palette)
			decor.store_destroy(&dst.decor_store)
			return from_hl(err)
		}
	}
	dst.language = src.language
	return .None
}

// lexer_clone builds an independent highlighter with the same language, options,
// ordered checkpoints, cursor, bookmark and demand. The private line cache stays
// cold. `dst` must be zeroed and is zero again on failure.
@(private)
lexer_clone :: proc(dst: ^hl.Highlighter, src: ^hl.Highlighter, allocator: runtime.Allocator) -> hl.Error {
	out: hl.Highlighter
	if err := hl.highlighter_init(&out, src.lang, src.options, allocator); err != .None {
		return err
	}
	// Release the initialized zero state before replacing it.
	for &c in out.cps {
		hl.state_destroy(&c.state)
	}
	clear(&out.cps)
	hl.state_destroy(&out.cursor_state)
	out.cursor_loaded = false

	if len(src.cps) > cap(out.cps) {
		if reserve(&out.cps, len(src.cps)) != nil {
			hl.highlighter_destroy(&out)
			return .Out_Of_Memory
		}
	}
	// stale capacity must cover the live capacity (allocation-free invalidation)
	// and every stale entry.
	want_stale := max(cap(out.cps), len(src.stale))
	if want_stale > cap(out.stale) {
		if reserve(&out.stale, want_stale) != nil {
			hl.highlighter_destroy(&out)
			return .Out_Of_Memory
		}
	}
	for c in src.cps {
		st, serr := hl.state_clone(c.state, allocator)
		if serr != .None {
			hl.highlighter_destroy(&out)
			return serr
		}
		if _, aerr := append(&out.cps, hl.Checkpoint{c.line, st}); aerr != nil {
			hl.state_destroy(&st)
			hl.highlighter_destroy(&out)
			return .Out_Of_Memory
		}
	}
	for c in src.stale {
		st, serr := hl.state_clone(c.state, allocator)
		if serr != .None {
			hl.highlighter_destroy(&out)
			return serr
		}
		if _, aerr := append(&out.stale, hl.Checkpoint{c.line, st}); aerr != nil {
			hl.state_destroy(&st)
			hl.highlighter_destroy(&out)
			return .Out_Of_Memory
		}
	}
	out.cursor = src.cursor
	if src.cursor_loaded {
		st, serr := hl.state_clone(src.cursor_state, allocator)
		if serr != .None {
			hl.highlighter_destroy(&out)
			return serr
		}
		out.cursor_state = st
		out.cursor_loaded = true
	}
	if src.mark_valid {
		st, serr := hl.state_clone(src.mark_state, allocator)
		if serr != .None {
			hl.highlighter_destroy(&out)
			return serr
		}
		out.mark_state = st
		out.mark_line = src.mark_line
		out.mark_valid = true
	}
	out.changed_through = src.changed_through
	out.furthest = src.furthest
	out.requested = src.requested
	out.approximate = src.approximate
	dst^ = out
	return .None
}

// Publishes a Reset transition and bumps the revision. Cannot fail: callers
// checked revision < max(u64) before mutating.
@(private)
publish_reset :: proc(e: ^Engine) {
	if e.lexer.ready {
		hl.reset(&e.lexer) // allocation free; raw decorations are retained
	}
	e.transition = Transition {
		kind         = .Reset,
		old_revision = e.revision,
		new_revision = e.revision + 1,
	}
	e.revision += 1
}

@(private)
check :: proc(e: ^Engine) {
	assert(e.ready, "Engine used before engine_init")
}

@(private)
is_finite :: proc(x: f32) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

@(private)
pick_map_allocator :: proc(a, m: runtime.Allocator) -> runtime.Allocator {
	return m if m.procedure != nil else a
}

@(private)
from_doc :: proc(err: document.Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Invalid_Utf8:
		return .Invalid_Utf8
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Overflow
}

// Fallible byte copy; empty strings allocate nothing.
@(private)
clone_text :: proc(s: string, allocator: runtime.Allocator) -> (out: string, err: Error) {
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

@(private)
free_text :: proc(s: string, allocator: runtime.Allocator) {
	if len(s) > 0 {
		delete(s, allocator)
	}
}
