package document_view

// Scroll anchoring, viewport changes and delayed remeasurement. One pending
// anchor spans a whole correction: it survives rapid refreshes and is cleared
// only by a stable final measure or an explicit scroll.

import "core:math"
import "../editor"
import "../heightmap"

// Anchor is the value form of one scroll correction. It names a logical line, a
// point offset below that line's start and, for entry sources, the owning entry.
Anchor :: struct {
	bottom:    bool,
	line:      uint,
	offset:    f32,
	has_entry: bool,
	id:        u64,
	rel:       uint, // line - entry.first_line
}

@(private)
capture_anchor :: proc(g: ^Gen) -> Anchor {
	hm := editor.engine_heightmap(&g.engine)
	top := editor.engine_scroll_top(&g.engine)
	vh := editor.engine_viewport_height(&g.engine)
	line, _ := heightmap.line_at_height(hm, top)
	a := Anchor {
		bottom = top + vh >= heightmap.total_height(hm) - 0.5,
		line   = line,
		offset = top - heightmap.line_start(hm, line),
	}
	if ord, ok := entry_of_line(g, line); ok {
		en := g.entries[int(ord)]
		a.has_entry = true
		a.id = en.id
		a.rel = line - en.first_line
	}
	return a
}

@(private)
restore_anchor :: proc(g: ^Gen, a: Anchor) {
	hm := editor.engine_heightmap(&g.engine)
	vh := editor.engine_viewport_height(&g.engine)
	if a.bottom {
		editor.engine_scroll_to(&g.engine, heightmap.max_scroll(hm, vh))
		return
	}
	doc_lines := heightmap.line_count(hm)
	first, count: uint
	has := false
	if a.has_entry {
		if ord, ok := entry_ordinal(g, a.id); ok {
			en := g.entries[int(ord)]
			first, count, has = en.first_line, en.line_count, true
		}
	}
	line, ok := anchor_line(has, first, count, a.rel, a.line, doc_lines)
	if !ok {
		editor.engine_scroll_to(&g.engine, 0)
		return
	}
	editor.engine_scroll_to(&g.engine, heightmap.line_start(hm, line) + a.offset)
}

// anchor_line is the one rule that places a saved correction on a document of
// doc_lines lines. found says whether the saved entry exists there. It is false
// only when there is no line to place on.
anchor_line :: proc(found: bool, first, count, rel, abs_line, doc_lines: uint) -> (line: uint, ok: bool) {
	chosen, kind := decide_anchor_line(false, found, first, count, rel, abs_line, doc_lines)
	switch kind {
	case .No_Lines, .Bottom:
		return 0, false
	case .Overflow:
		return min(abs_line, doc_lines - 1), true
	case .Entry, .Absolute:
	}
	return chosen, true
}

// pending_anchor reports the correction still waiting for a stable measure.
pending_anchor :: proc(v: ^View) -> (Anchor, bool) {
	s, e := bound(v)
	if e != .None {
		return {}, false
	}
	a, pending := s.anchor.?
	return a, pending
}

// entry_at_line names the entry that owns a line. Only entry sources have one.
entry_at_line :: proc(v: ^View, line: uint) -> (id: u64, rel: uint, ok: bool) {
	s, e := bound(v)
	if e != .None {
		return
	}
	ord := entry_of_line(s.gen, line) or_return
	en := s.gen.entries[int(ord)]
	return en.id, line - en.first_line, true
}

// entry_extent reports where an entry's lines are. It is false for unknown ids.
entry_extent :: proc(v: ^View, id: u64) -> (first, count: uint, ok: bool) {
	s, e := bound(v)
	if e != .None {
		return
	}
	ord := entry_ordinal(s.gen, id) or_return
	en := s.gen.entries[int(ord)]
	return en.first_line, en.line_count, true
}

// entry_position names a joined-text byte as an entry and a byte offset in its
// content. An entry owns both its boundary positions, so the separator LF lies
// between two adjacent ones. Only entry sources have entries.
entry_position :: proc(v: ^View, at: uint) -> (id: u64, offset: uint, ok: bool) {
	s, e := bound(v)
	if e != .None {
		return
	}
	lo, hi := 0, len(s.gen.entries)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if s.gen.entries[mid].start <= at {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo == 0 {
		return
	}
	en := s.gen.entries[lo - 1]
	if at > en.end {
		return
	}
	return en.id, at - en.start, true
}

// entry_byte is the inverse of entry_position. It refuses an unknown id, a
// shortened entry and an offset inside a scalar.
entry_byte :: proc(v: ^View, id: u64, offset: uint) -> (at: uint, ok: bool) {
	s, e := bound(v)
	if e != .None {
		return
	}
	en, found := entry(v, id)
	at = resolve_offset(found, en.start, en.end, offset) or_return
	if !is_boundary(editor.engine_text(&s.gen.engine), at) {
		return 0, false
	}
	return at, true
}

@(private)
finite :: proc(x: f32) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

// set_viewport_height changes the engine's viewport. The anchor is captured
// before the engine clamps scroll, restored immediately and kept pending.
set_viewport_height :: proc(v: ^View, h: f32) -> Error {
	s, gerr := bound(v)
	if gerr != .None {
		return gerr
	}
	if !finite(h) || h <= 0 {
		return .Invalid_Data
	}
	g := s.gen
	if h == editor.engine_viewport_height(&g.engine) {
		return .None
	}
	if !generation_room(s) {
		return .Overflow
	}
	a, pending := s.anchor.?
	if !pending {
		a = capture_anchor(g)
	}
	editor.engine_set_viewport_height(&g.engine, h)
	restore_anchor(g, a)
	s.anchor = a
	advance(s)
	return .None
}

// scroll_to is an explicit user scroll: it cancels any pending correction.
scroll_to :: proc(v: ^View, y: f32) -> Error {
	s, gerr := bound(v)
	if gerr != .None {
		return gerr
	}
	if math.is_nan(y) {
		return .Invalid_Data
	}
	g := s.gen
	hm := editor.engine_heightmap(&g.engine)
	old := editor.engine_scroll_top(&g.engine)
	next := heightmap.clamp_scroll(hm, y, editor.engine_viewport_height(&g.engine))
	changed := next != old
	if changed && !generation_room(s) {
		return .Overflow
	}
	editor.engine_scroll_to(&g.engine, y)
	s.anchor = nil
	if changed {
		advance(s)
	}
	return .None
}

// measure installs the COMPLETE set of text heights (unchanged slots and
// reserved media heights included) for the generation the host measured.
// needs_reprepaint is true when the map revision changed or the restored
// scroll differs by exact f32 equality; the pass must then be rebuilt against
// the returned generation.
measure :: proc(v: ^View, generation: u64, updates: []heightmap.Text_Update, final: bool) -> (needs_reprepaint: bool, current: u64, err: Error) {
	if v == nil || v.s == nil {
		return false, 0, .Uninitialized
	}
	s := v.s
	if s.kind == .None || s.gen == nil {
		return false, 0, .Missing_Source
	}
	if generation != s.generation {
		return false, s.generation, .Obsolete
	}
	if !generation_room(s) {
		return false, s.generation, .Overflow
	}
	g := s.gen
	hm := editor.engine_heightmap_mut(&g.engine)
	lines := heightmap.line_count(hm)
	// The map traps at revision exhaustion; refuse conservatively instead,
	// even for a batch that might leave the map unchanged.
	if heightmap.revision(hm) == max(u64) {
		return false, s.generation, .Overflow
	}
	prev_line: uint
	// Total height in f64: lines*default + sum(h - default). Distinct,
	// strictly increasing lines make this exact enough to bound f32 range.
	dflt := f64(heightmap.line_height(hm))
	total := f64(lines) * dflt
	for u, i in updates {
		if !finite(u.height) || u.height <= 0 || u.line >= lines || (i > 0 && u.line <= prev_line) {
			return false, s.generation, .Invalid_Data
		}
		prev_line = u.line
		total += f64(u.height) - dflt
	}
	if len(updates) > 0 {
		// Old entries never exceed the line count, new ones never exceed
		// len(updates); both must fit one Block_Entry array.
		cap_entries := LIMIT / uint(size_of(heightmap.Block_Entry))
		if lines > cap_entries / 2 || uint(len(updates)) > cap_entries / 2 {
			return false, s.generation, .Overflow
		}
	}
	if total > f64(max(f32)) {
		return false, s.generation, .Overflow
	}
	a, pending := s.anchor.?
	if !pending {
		a = capture_anchor(g)
	}
	old_scroll := editor.engine_scroll_top(&g.engine)
	old_rev := heightmap.revision(hm)
	heightmap.set_text_heights(hm, updates)
	restore_anchor(g, a)
	changed := heightmap.revision(hm) != old_rev || editor.engine_scroll_top(&g.engine) != old_scroll
	s.anchor = a
	if changed {
		advance(s)
		return true, s.generation, .None
	}
	if final {
		s.anchor = nil
	} else {
		retire_pair(s)
		s.window = .Closed
	}
	return false, s.generation, .None
}
