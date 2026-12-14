// Package rich is the rich-text side store paired with an odin/document
// Document: inline style spans, sparse block layouts and embedded media
// elements anchored at U+FFFC placeholders, plus slot-authoritative video
// playback. Port of crates/emaki-core/src/rich.rs and rich/playback.rs at
// commit 6937479. It has no window, decoder, clock, file or JSON dependency;
// persistence and GUI follow-ups use store_restore, replace_elements and the
// borrowed views. See design.md and implementation.md.
//
// Ownership: Rich_Store, Text_Buffer and Media_Playback are owners. Initialize
// with the *_init procedures and release with *_destroy (use defer right after
// success). The allocator is stored with the owner and must outlive it. Inputs
// are borrowed for the call and deep-copied when retained. Views (spans,
// blocks, elements, playback, buffer_text, playback_view) and the pointer from
// playback_mut expire on the next successful mutation or destruction.
//
// Failure: every fallible procedure either succeeds or leaves the store, the
// paired document or buffer, all owned strings and every earlier borrow
// untouched. Allocating steps are staged first; the commit phase cannot fail.
package rich

import "base:runtime"
import "core:slice"
import "core:unicode/utf8"
import document "../document"

#assert(size_of(uint) == 8, "rich assumes 64-bit uint (Rust usize)")

OBJECT_REPLACEMENT_CHAR :: '￼'
PLACEHOLDER :: "￼"
@(private)
PLACEHOLDER_LEN :: uint(len(PLACEHOLDER))

Error :: enum u8 {
	None,
	Invalid_Utf8,
	Invalid_Edit,
	Invalid_Data,
	Overflow,
	Id_Exhausted,
	Out_Of_Memory,
}

Opt :: struct($T: typeid) {
	present: bool,
	value:   T,
}

Rgba :: [4]f32

Element_Display :: enum u8 {
	Inline,
	Block,
}

Image :: struct {
	src, alt: string,
}

Video :: struct {
	src:         string,
	poster:      Opt(string),
	duration_ms: u64,
	playing:     bool,
	position_ms: u64,
}

Canvas :: struct {
	canvas_id: u64,
	title:     string,
}

Custom :: struct {
	kind, payload: string,
}

Media_Kind :: union {
	Image,
	Video,
	Canvas,
	Custom,
}

Element_Metrics :: struct {
	width, height, ascent: f32,
}

Rich_Span :: struct {
	from, to:                       uint,
	inclusive:                      bool,
	bold, italic, underline, strike: Opt(bool),
	font_size:                      Opt(f32),
	color, highlight:               Opt(Rgba),
}

Block_Align :: enum u8 {
	Left,
	Center,
	Right,
	Justify,
}

Block_Layout :: struct {
	align:                              Block_Align,
	indent, space_before, space_after: f32,
	heading_level:                      u8,
	background:                         Opt(Rgba),
}

Block_Entry :: struct {
	line:   uint,
	layout: Block_Layout,
}

Rich_Element :: struct {
	id:      u64,
	pos:     uint,
	display: Element_Display,
	media:   Media_Kind,
	metrics: Element_Metrics,
}

// One side-table row. Exactly one exists per live Video element.
@(private)
Playback_Entry :: struct {
	id:       u64,
	playback: Media_Playback,
}

// Rich_Store fields are package-controlled. Spans are in registration order,
// blocks ascend by line, elements are in registration order and playbacks
// ascend by id.
Rich_Store :: struct {
	spans:        [dynamic]Rich_Span,
	fixed_prefix: uint,
	blocks:       [dynamic]Block_Entry,
	elements:     [dynamic]Rich_Element,
	next_id:      u64,
	playbacks:    [dynamic]Playback_Entry,
	allocator:    runtime.Allocator,
	ready:        bool,
}

// Text_Buffer owns growable UTF-8 bytes for append_element.
Text_Buffer :: struct {
	data:      [dynamic]u8,
	allocator: runtime.Allocator,
	ready:     bool,
}

// ---------------------------------------------------------------------------
// Numeric helpers

// Rust f32::clamp: NaN passes through, signed zero is kept on equality.
@(private)
clamp_f32 :: proc(x, lo, hi: f32) -> f32 {
	r := x
	if r < lo {
		r = lo
	}
	if r > hi {
		r = hi
	}
	return r
}

// clamp_metrics bounds width to [1,4000], height to [1,10000] and ascent to
// [0, clamped height]. A NaN height keeps NaN and bounds ascent below only
// (Rust would panic; outside differential parity).
clamp_metrics :: proc(width, height, ascent: f32) -> Element_Metrics {
	w := clamp_f32(width, 1, 4000)
	h := clamp_f32(height, 1, 10000)
	a: f32
	if h != h {
		a = ascent
		if a < 0 {
			a = 0
		}
	} else {
		a = clamp_f32(ascent, 0, h)
	}
	return Element_Metrics{w, h, a}
}

clamp_block :: proc(layout: Block_Layout) -> Block_Layout {
	return Block_Layout {
		align = layout.align,
		indent = clamp_f32(layout.indent, 0, 4000),
		space_before = clamp_f32(layout.space_before, 0, 4000),
		space_after = clamp_f32(layout.space_after, 0, 4000),
		heading_level = min(layout.heading_level, 6),
		background = canon_opt(layout.background),
	}
}

clamp_font_size :: proc(size: f32) -> f32 {
	return clamp_f32(size, 1, 400)
}

resolve_opt_bool :: proc(inherited, override_value: Opt(bool)) -> Opt(bool) {
	if override_value.present {
		return override_value
	}
	return canon_opt(inherited)
}

@(private)
canon_opt :: proc(o: Opt($T)) -> Opt(T) {
	if o.present {
		return o
	}
	return {}
}

@(private)
canon_span :: proc(s: Rich_Span) -> Rich_Span {
	r := s
	r.bold = canon_opt(s.bold)
	r.italic = canon_opt(s.italic)
	r.underline = canon_opt(s.underline)
	r.strike = canon_opt(s.strike)
	r.font_size = canon_opt(s.font_size)
	r.color = canon_opt(s.color)
	r.highlight = canon_opt(s.highlight)
	return r
}

// ---------------------------------------------------------------------------
// Edit mapping

// The mapping of an edit that no longer reads its insertion text: only the
// byte length is needed, so it stays valid after the source is freed.
@(private)
Map_Spec :: struct {
	f, t, k: uint,
}

@(private)
map_spec_of :: proc(e: document.Edit) -> Map_Spec {
	return Map_Spec{e.from, e.to, uint(len(e.insert))}
}

// Branch order of document.edit_map_pos (checked by the native tests against
// it). Requires f <= t.
@(private)
map_pos_k :: proc(m: Map_Spec, assoc: document.Assoc, pos: uint) -> (mapped: uint, ok: bool) {
	if pos < m.f {
		return pos, true
	}
	if pos > m.t {
		base := pos - (m.t - m.f)
		if m.k > max(uint) - base {
			return 0, false
		}
		return base + m.k, true
	}
	if m.f < m.t && pos == m.f {
		return m.f, true
	}
	if m.f < m.t && pos == m.t {
		if m.k > max(uint) - m.f {
			return 0, false
		}
		return m.f + m.k, true
	}
	if assoc == .Before {
		return m.f, true
	}
	if m.k > max(uint) - m.f {
		return 0, false
	}
	return m.f + m.k, true
}

@(private)
span_map_k :: proc(span: Rich_Span, m: Map_Spec) -> (out: Rich_Span, keep: bool, ok: bool) {
	from, ok_from := map_pos_k(m, .After, span.from)
	to_assoc := document.Assoc.After if span.inclusive else document.Assoc.Before
	to, ok_to := map_pos_k(m, to_assoc, span.to)
	if !ok_from || !ok_to {
		return {}, false, false
	}
	if from >= to {
		return {}, false, true
	}
	out = canon_span(span)
	out.from = from
	out.to = to
	return out, true, true
}

@(private)
element_map_k :: proc(el: Rich_Element, m: Map_Spec) -> (out: Rich_Element, keep: bool, ok: bool) {
	if m.f <= el.pos && el.pos < m.t {
		return {}, false, true
	}
	pos, ok_pos := map_pos_k(m, .After, el.pos)
	if !ok_pos {
		return {}, false, false
	}
	out = el
	out.pos = pos
	return out, true, true
}

@(private)
edit_check :: proc(edit: document.Edit) -> Error {
	if edit.from > edit.to {
		return .Invalid_Edit
	}
	if !utf8.valid_string(edit.insert) {
		return .Invalid_Utf8
	}
	return .None
}

// map_span maps a span through an edit: start After, end After if inclusive and
// Before otherwise. keep is false iff the mapped start >= mapped end. It reads
// no document and does not copy anything; the result has no owned data.
map_span :: proc(span: Rich_Span, edit: document.Edit) -> (out: Rich_Span, keep: bool, err: Error) {
	if cerr := edit_check(edit); cerr != .None {
		return {}, false, cerr
	}
	res, kept, ok := span_map_k(span, map_spec_of(edit))
	if !ok {
		return {}, false, .Overflow
	}
	return res, kept, .None
}

// map_element drops iff edit.from <= pos < edit.to, else maps After. The media
// in the result is borrowed from the input.
map_element :: proc(el: Rich_Element, edit: document.Edit) -> (out: Rich_Element, keep: bool, err: Error) {
	if cerr := edit_check(edit); cerr != .None {
		return {}, false, cerr
	}
	res, kept, ok := element_map_k(el, map_spec_of(edit))
	if !ok {
		return {}, false, .Overflow
	}
	return res, kept, .None
}

// ---------------------------------------------------------------------------
// Strings and media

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

@(private)
free_string :: proc(s: ^string, allocator: runtime.Allocator) {
	if len(s^) > 0 {
		delete(s^, allocator)
	}
	s^ = ""
}

// Checks every active string field and rejects nil media.
@(private)
media_check :: proc(m: Media_Kind) -> Error {
	switch v in m {
	case nil:
		return .Invalid_Data
	case Image:
		if !utf8.valid_string(v.src) || !utf8.valid_string(v.alt) {
			return .Invalid_Utf8
		}
	case Video:
		if !utf8.valid_string(v.src) || (v.poster.present && !utf8.valid_string(v.poster.value)) {
			return .Invalid_Utf8
		}
	case Canvas:
		if !utf8.valid_string(v.title) {
			return .Invalid_Utf8
		}
	case Custom:
		if !utf8.valid_string(v.kind) || !utf8.valid_string(v.payload) {
			return .Invalid_Utf8
		}
	}
	return .None
}

// Deep copy of a checked media value. Absent poster is canonicalized.
@(private)
media_clone :: proc(m: Media_Kind, allocator: runtime.Allocator) -> (out: Media_Kind, err: Error) {
	switch v in m {
	case nil:
		return nil, .Invalid_Data
	case Image:
		src := clone_string(v.src, allocator) or_return
		alt, aerr := clone_string(v.alt, allocator)
		if aerr != .None {
			free_string(&src, allocator)
			return nil, aerr
		}
		return Image{src, alt}, .None
	case Video:
		src := clone_string(v.src, allocator) or_return
		poster: Opt(string)
		if v.poster.present {
			pv, perr := clone_string(v.poster.value, allocator)
			if perr != .None {
				free_string(&src, allocator)
				return nil, perr
			}
			poster = Opt(string){true, pv}
		}
		return Video{src, poster, v.duration_ms, v.playing, v.position_ms}, .None
	case Canvas:
		title := clone_string(v.title, allocator) or_return
		return Canvas{v.canvas_id, title}, .None
	case Custom:
		kind := clone_string(v.kind, allocator) or_return
		payload, perr := clone_string(v.payload, allocator)
		if perr != .None {
			free_string(&kind, allocator)
			return nil, perr
		}
		return Custom{kind, payload}, .None
	}
	return nil, .Invalid_Data
}

@(private)
media_destroy :: proc(m: ^Media_Kind, allocator: runtime.Allocator) {
	switch &v in m^ {
	case nil:
	case Image:
		free_string(&v.src, allocator)
		free_string(&v.alt, allocator)
	case Video:
		free_string(&v.src, allocator)
		free_string(&v.poster.value, allocator)
	case Canvas:
		free_string(&v.title, allocator)
	case Custom:
		free_string(&v.kind, allocator)
		free_string(&v.payload, allocator)
	}
	m^ = nil
}

@(private)
is_video :: proc(m: Media_Kind) -> bool {
	_, ok := m.(Video)
	return ok
}

// ---------------------------------------------------------------------------
// Staged dynamic arrays

// stage_room returns a fresh empty backing array with room for the live array
// plus `add` more, or grown = false when the live array already has the room.
// Nothing is copied: publish with commit_room after the last fallible step,
// when the live contents (possibly compacted since) are moved across.
@(private)
stage_room :: proc(arr: ^[dynamic]$T, add: int, allocator: runtime.Allocator) -> (stage: [dynamic]T, grown: bool, err: Error) {
	n := len(arr^)
	if add < 0 || n > max(int) - add {
		return nil, false, .Overflow
	}
	if cap(arr^) - n >= add {
		return nil, false, .None
	}
	want := n + add
	max_elems := max(int) / size_of(T)
	if want > max_elems {
		return nil, false, .Overflow
	}
	newcap := max(4, want)
	if cap(arr^) <= max(int) / 2 {
		newcap = max(newcap, cap(arr^) * 2)
	}
	newcap = min(newcap, max_elems)
	merr: runtime.Allocator_Error
	stage, merr = make([dynamic]T, 0, newcap, allocator)
	if merr != nil {
		return nil, false, .Out_Of_Memory
	}
	return stage, true, .None
}

@(private)
commit_room :: proc(arr: ^[dynamic]$T, stage: [dynamic]T, grown: bool) {
	if !grown {
		return
	}
	next := stage
	append(&next, ..arr^[:]) // capacity was staged: cannot allocate
	old := arr^
	arr^ = next
	delete(old)
}

@(private)
abort_room :: proc(stage: [dynamic]$T, grown: bool) {
	if grown {
		delete(stage)
	}
}

@(private)
make_array :: proc($T: typeid, n: int, allocator: runtime.Allocator) -> (arr: [dynamic]T, err: Error) {
	if n < 0 || n > max(int) / size_of(T) {
		return nil, .Overflow
	}
	merr: runtime.Allocator_Error
	arr, merr = make([dynamic]T, 0, n, allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	return arr, .None
}

// ---------------------------------------------------------------------------
// Store lifetime

@(private)
store_init_with :: proc(s: ^Rich_Store, next_id: u64, allocator: runtime.Allocator) {
	ensure(!s.ready, "store already initialized; call store_destroy first")
	s^ = {}
	s.spans = make([dynamic]Rich_Span, 0, 0, allocator)
	s.blocks = make([dynamic]Block_Entry, 0, 0, allocator)
	s.elements = make([dynamic]Rich_Element, 0, 0, allocator)
	s.playbacks = make([dynamic]Playback_Entry, 0, 0, allocator)
	s.next_id = next_id
	s.allocator = allocator
	s.ready = true
}

// store_init matches Rust RichStore::new (next ID 1). It allocates nothing.
store_init :: proc(s: ^Rich_Store, allocator := context.allocator) {
	store_init_with(s, 1, allocator)
}

// store_init_default matches derived Default (next ID 0).
store_init_default :: proc(s: ^Rich_Store, allocator := context.allocator) {
	store_init_with(s, 0, allocator)
}

// store_destroy releases children before containers and zeroes the owner.
// Safe on a zero store.
store_destroy :: proc(s: ^Rich_Store) {
	for &el in s.elements {
		media_destroy(&el.media, s.allocator)
	}
	for &entry in s.playbacks {
		playback_destroy(&entry.playback)
	}
	delete(s.spans)
	delete(s.blocks)
	delete(s.elements)
	delete(s.playbacks)
	s^ = {}
}

// store_clone deep-copies src into a fresh, zero destination (prefix, next ID
// and every playback included). On failure dst stays zeroed.
store_clone :: proc(dst, src: ^Rich_Store, allocator := context.allocator) -> Error {
	ensure(dst != src, "cannot clone store onto itself")
	check_store(src)
	ensure(!dst.ready, "destination store already initialized; call store_destroy first")
	tmp: Rich_Store
	tmp.allocator = allocator
	err: Error
	if tmp.spans, err = make_array(Rich_Span, len(src.spans), allocator); err != .None {
		return err
	}
	defer if err != .None {
		store_destroy(&tmp)
	}
	if tmp.blocks, err = make_array(Block_Entry, len(src.blocks), allocator); err != .None {
		return err
	}
	if tmp.elements, err = make_array(Rich_Element, len(src.elements), allocator); err != .None {
		return err
	}
	if tmp.playbacks, err = make_array(Playback_Entry, len(src.playbacks), allocator); err != .None {
		return err
	}
	append(&tmp.spans, ..src.spans[:])
	append(&tmp.blocks, ..src.blocks[:])
	for el in src.elements {
		cl: Media_Kind
		if cl, err = media_clone(el.media, allocator); err != .None {
			return err
		}
		item := el
		item.media = cl
		append(&tmp.elements, item)
	}
	for entry in src.playbacks {
		pb: Media_Playback
		src_pb := entry.playback
		if err = clone_playback_into(&pb, &src_pb, allocator); err != .None {
			return err
		}
		append(&tmp.playbacks, Playback_Entry{entry.id, pb})
	}
	tmp.fixed_prefix = src.fixed_prefix
	tmp.next_id = src.next_id
	tmp.ready = true
	dst^ = tmp
	return .None
}

@(private)
check_store :: proc(s: ^Rich_Store) {
	assert(s.ready, "Rich_Store used before store_init")
}

// ---------------------------------------------------------------------------
// Queries (borrowed)

spans :: proc(s: ^Rich_Store) -> []Rich_Span {
	check_store(s)
	return s.spans[:]
}

blocks :: proc(s: ^Rich_Store) -> []Block_Entry {
	check_store(s)
	return s.blocks[:]
}

// block returns the stored layout for line, or the all-zero default.
block :: proc(s: ^Rich_Store, line: uint) -> Block_Layout {
	check_store(s)
	idx, found := find_block(s, line)
	if found {
		return s.blocks[idx].layout
	}
	return {}
}

elements :: proc(s: ^Rich_Store) -> []Rich_Element {
	check_store(s)
	return s.elements[:]
}

next_id :: proc(s: ^Rich_Store) -> u64 {
	check_store(s)
	return s.next_id
}

fixed_prefix :: proc(s: ^Rich_Store) -> uint {
	check_store(s)
	return s.fixed_prefix
}

playback :: proc(s: ^Rich_Store, id: u64) -> (view: Playback_View, found: bool) {
	check_store(s)
	idx, ok := find_playback(s, id)
	if !ok {
		return {}, false
	}
	return playback_view(&s.playbacks[idx].playback), true
}

// playback_mut lends the playback for transition calls only; reacquire it
// after any store mutation. Never destroy or reinitialize it.
playback_mut :: proc(s: ^Rich_Store, id: u64) -> ^Media_Playback {
	check_store(s)
	idx, ok := find_playback(s, id)
	if !ok {
		return nil
	}
	return &s.playbacks[idx].playback
}

@(private)
find_block :: proc(s: ^Rich_Store, line: uint) -> (idx: int, found: bool) {
	lo, hi := 0, len(s.blocks)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if s.blocks[mid].line < line {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo, lo < len(s.blocks) && s.blocks[lo].line == line
}

@(private)
find_playback :: proc(s: ^Rich_Store, id: u64) -> (idx: int, found: bool) {
	lo, hi := 0, len(s.playbacks)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if s.playbacks[mid].id < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo, lo < len(s.playbacks) && s.playbacks[lo].id == id
}

// ---------------------------------------------------------------------------
// Styles and blocks

// add_span stores a copy of span when from < to <= doc_len, clamping a present
// font size. Anything else is a rejection: added = false, err = .None.
add_span :: proc(s: ^Rich_Store, span: Rich_Span, doc_len: uint) -> (added: bool, err: Error) {
	check_store(s)
	if !(span.from < span.to && span.to <= doc_len) {
		return false, .None
	}
	row := canon_span(span)
	if row.font_size.present {
		row.font_size.value = clamp_font_size(row.font_size.value)
	}
	stage, grown, serr := stage_room(&s.spans, 1, s.allocator)
	if serr != .None {
		return false, serr
	}
	commit_room(&s.spans, stage, grown)
	append(&s.spans, row)
	return true, .None
}

// set_block stores clamp_block(layout) for line, replacing any earlier entry.
set_block :: proc(s: ^Rich_Store, line: uint, layout: Block_Layout) -> Error {
	check_store(s)
	row := Block_Entry{line, clamp_block(layout)}
	idx, found := find_block(s, line)
	if found {
		s.blocks[idx] = row
		return .None
	}
	stage, grown, err := stage_room(&s.blocks, 1, s.allocator)
	if err != .None {
		return err
	}
	commit_room(&s.blocks, stage, grown)
	inject_at(&s.blocks, idx, row)
	return .None
}

// ---------------------------------------------------------------------------
// Element registration

// Everything allocated for a registration before the last fallible step.
@(private)
Registration :: struct {
	media:       Media_Kind, // owned copy
	el_stage:    [dynamic]Rich_Element,
	el_grown:    bool,
	pb_stage:    [dynamic]Playback_Entry,
	pb_grown:    bool,
}

@(private)
prepare_registration :: proc(s: ^Rich_Store, media: Media_Kind) -> (r: Registration, err: Error) {
	if s.next_id == max(u64) {
		return {}, .Id_Exhausted
	}
	media_check(media) or_return
	r.media = media_clone(media, s.allocator) or_return
	r.el_stage, r.el_grown, err = stage_room(&s.elements, 1, s.allocator)
	if err != .None {
		media_destroy(&r.media, s.allocator)
		return {}, err
	}
	if is_video(media) {
		r.pb_stage, r.pb_grown, err = stage_room(&s.playbacks, 1, s.allocator)
		if err != .None {
			abort_room(r.el_stage, r.el_grown)
			media_destroy(&r.media, s.allocator)
			return {}, err
		}
	}
	return r, .None
}

@(private)
abort_registration :: proc(s: ^Rich_Store, r: ^Registration) {
	abort_room(r.el_stage, r.el_grown)
	abort_room(r.pb_stage, r.pb_grown)
	media_destroy(&r.media, s.allocator)
}

// Cannot fail. Publishes staged arrays, then appends the element and, for a
// video, its default playback (ids are issued increasing, so order holds).
@(private)
commit_registration :: proc(s: ^Rich_Store, r: ^Registration, pos: uint, display: Element_Display, metrics: Element_Metrics) -> u64 {
	id := s.next_id
	s.next_id += 1
	commit_room(&s.elements, r.el_stage, r.el_grown)
	append(&s.elements, Rich_Element{id, pos, display, r.media, metrics})
	if is_video(r.media) {
		commit_room(&s.playbacks, r.pb_stage, r.pb_grown)
		pb: Media_Playback
		pb.allocator = s.allocator
		pb.ready = true
		append(&s.playbacks, Playback_Entry{id, pb})
	}
	r.media = nil
	return id
}

// Every mapped position must be representable before any state changes.
@(private)
preflight_map :: proc(s: ^Rich_Store, m: Map_Spec) -> Error {
	for span in s.spans {
		_, _, ok := span_map_k(span, m)
		if !ok {
			return .Overflow
		}
	}
	for el in s.elements {
		_, _, ok := element_map_k(el, m)
		if !ok {
			return .Overflow
		}
	}
	return .None
}

// Allocation-free store half of an edit; preflight_map must have passed.
// Compacts survivors in order, drops removed media and playback, resets the
// closed prefix and never registers inserted text.
@(private)
commit_map :: proc(s: ^Rich_Store, m: Map_Spec) {
	s.fixed_prefix = 0
	kept := 0
	for span in s.spans {
		out, keep, _ := span_map_k(span, m)
		if keep {
			s.spans[kept] = out
			kept += 1
		}
	}
	resize(&s.spans, kept)
	kept = 0
	for &el in s.elements {
		out, keep, _ := element_map_k(el, m)
		if keep {
			s.elements[kept] = out // same media owner moves with the element
			kept += 1
		} else {
			if is_video(el.media) {
				idx, found := find_playback(s, el.id)
				if found {
					playback_destroy(&s.playbacks[idx].playback)
					ordered_remove(&s.playbacks, idx)
				}
			}
			media_destroy(&el.media, s.allocator)
		}
	}
	resize(&s.elements, kept)
}

// insert_element floors pos to a scalar boundary, inserts PLACEHOLDER into doc
// and registers the element there. The new element is not remapped; an earlier
// anchor at pos moves right by three bytes. Text, line index and store change
// together or not at all.
insert_element :: proc(s: ^Rich_Store, doc: ^document.Document, pos: uint, display: Element_Display, media: Media_Kind, metrics: Element_Metrics) -> (id: u64, err: Error) {
	check_store(s)
	at := document.document_clamp_char_boundary(doc, pos)
	reg, rerr := prepare_registration(s, media)
	if rerr != .None {
		return 0, rerr
	}
	m := Map_Spec{at, at, PLACEHOLDER_LEN}
	if perr := preflight_map(s, m); perr != .None {
		abort_registration(s, &reg)
		return 0, perr
	}
	applied, derr := document.document_apply_edit(doc, document.Edit{at, at, PLACEHOLDER})
	if derr != .None || !applied {
		abort_registration(s, &reg)
		return 0, convert_error(derr) if derr != .None else .Invalid_Edit
	}
	commit_map(s, m)
	return commit_registration(s, &reg, at, display, metrics), .None
}

@(private)
convert_error :: proc(e: document.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Invalid_Utf8:
		return .Invalid_Utf8
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Invalid_Data
}

// map_through_edit performs only the store half of an edit of the paired old
// text, which the caller keeps valid through the call. It cannot allocate;
// .Invalid_Edit, .Invalid_Utf8 and .Overflow leave the store unchanged.
map_through_edit :: proc(s: ^Rich_Store, edit: document.Edit) -> Error {
	check_store(s)
	edit_check(edit) or_return
	m := map_spec_of(edit)
	preflight_map(s, m) or_return
	commit_map(s, m)
	return .None
}

// apply_edit is the atomic paired path: rejections return false with .None as
// document_apply_edit does; document_apply_edit is the last fallible step.
apply_edit :: proc(s: ^Rich_Store, doc: ^document.Document, edit: document.Edit) -> (applied: bool, err: Error) {
	check_store(s)
	n := document.document_len(doc)
	if !document.edit_is_wf(edit, n) {
		return false, .None
	}
	text := transmute([]u8)document.document_text(doc)
	if !is_boundary(text, edit.from) || !is_boundary(text, edit.to) {
		return false, .None
	}
	if !utf8.valid_string(edit.insert) {
		return false, .Invalid_Utf8
	}
	m := map_spec_of(edit)
	if m.k > document.MAX_TEXT_LEN - (n - (m.t - m.f)) {
		return false, .Overflow
	}
	preflight_map(s, m) or_return
	ok, derr := document.document_apply_edit(doc, edit)
	if derr != .None || !ok {
		return false, convert_error(derr)
	}
	commit_map(s, m) // from here only the cached numbers are used
	return true, .None
}

@(private)
is_boundary :: proc(text: []u8, off: uint) -> bool {
	n := uint(len(text))
	if off == 0 || off == n {
		return true
	}
	if off > n {
		return false
	}
	return (text[int(off)] & 0xC0) != 0x80
}

// ---------------------------------------------------------------------------
// Text buffer and append

buffer_init :: proc(b: ^Text_Buffer, text: string, allocator := context.allocator) -> Error {
	ensure(!b.ready, "buffer already initialized; call buffer_destroy first")
	b^ = {}
	if !utf8.valid_string(text) {
		return .Invalid_Utf8
	}
	if uint(len(text)) > document.MAX_TEXT_LEN {
		return .Overflow
	}
	data, merr := make([dynamic]u8, 0, len(text), allocator)
	if merr != nil {
		return .Out_Of_Memory
	}
	append(&data, ..transmute([]u8)text)
	b.data = data
	b.allocator = allocator
	b.ready = true
	return .None
}

buffer_destroy :: proc(b: ^Text_Buffer) {
	delete(b.data)
	b^ = {}
}

buffer_text :: proc(b: ^Text_Buffer) -> string {
	check_buffer(b)
	return string(b.data[:])
}

// buffer_append copies a valid suffix (which may borrow from the buffer) and
// never touches a store.
buffer_append :: proc(b: ^Text_Buffer, suffix: string) -> Error {
	check_buffer(b)
	if !utf8.valid_string(suffix) {
		return .Invalid_Utf8
	}
	k := uint(len(suffix))
	if k > document.MAX_TEXT_LEN - uint(len(b.data)) {
		return .Overflow
	}
	stage, grown, err := stage_room(&b.data, len(suffix), b.allocator)
	if err != .None {
		return err
	}
	if grown {
		// Copy old bytes and the suffix while both sources are still live.
		next := stage
		append(&next, ..b.data[:])
		append(&next, ..transmute([]u8)suffix)
		old := b.data
		b.data = next
		delete(old)
		return .None
	}
	append(&b.data, ..transmute([]u8)suffix)
	return .None
}

@(private)
check_buffer :: proc(b: ^Text_Buffer) {
	assert(b.ready, "Text_Buffer used before buffer_init")
}

// append_element appends PLACEHOLDER to text and registers the element at the
// old length. Only inclusive spans ending exactly there grow; scanning starts
// at fixed_prefix, which becomes the first grown index (or the span count).
// Prior elements and their payload allocations are not touched or copied.
append_element :: proc(s: ^Rich_Store, text: ^Text_Buffer, display: Element_Display, media: Media_Kind, metrics: Element_Metrics) -> (id: u64, err: Error) {
	check_store(s)
	check_buffer(text)
	n := uint(len(text.data))
	if PLACEHOLDER_LEN > document.MAX_TEXT_LEN - n {
		return 0, .Overflow
	}
	reg, rerr := prepare_registration(s, media)
	if rerr != .None {
		return 0, rerr
	}
	stage, grown, berr := stage_room(&text.data, int(PLACEHOLDER_LEN), text.allocator)
	if berr != .None {
		abort_registration(s, &reg)
		return 0, berr
	}
	if grown {
		next := stage
		append(&next, ..text.data[:])
		old := text.data
		text.data = next
		delete(old)
	}
	placeholder := PLACEHOLDER
	append(&text.data, ..transmute([]u8)placeholder)
	fixed := uint(len(s.spans))
	for i in int(s.fixed_prefix) ..< len(s.spans) {
		sp := &s.spans[i]
		if sp.inclusive && sp.to == n {
			sp.to = n + PLACEHOLDER_LEN
			fixed = min(fixed, uint(i))
		}
	}
	s.fixed_prefix = fixed
	return commit_registration(s, &reg, n, display, metrics), .None
}

// ---------------------------------------------------------------------------
// Whole-list import

// Validates retained rows against the text: valid UTF-8 text within
// document.MAX_TEXT_LEN, checked media, no ID of u64 max, an EF BF BC anchor at
// each position, and unique IDs and anchors. Returns the largest ID seen.
@(private)
validate_items :: proc(text: string, items: []Rich_Element, allocator: runtime.Allocator) -> (max_id: u64, err: Error) {
	if !utf8.valid_string(text) {
		return 0, .Invalid_Utf8
	}
	if uint(len(text)) > document.MAX_TEXT_LEN {
		return 0, .Overflow
	}
	n := uint(len(text))
	for item in items {
		media_check(item.media) or_return
		if item.id == max(u64) {
			return 0, .Id_Exhausted
		}
		if item.pos > n || n - item.pos < PLACEHOLDER_LEN || text[item.pos:item.pos + PLACEHOLDER_LEN] != PLACEHOLDER {
			return 0, .Invalid_Data
		}
		max_id = max(max_id, item.id)
	}
	if len(items) < 2 {
		return max_id, .None
	}
	ids, ierr := make([]u64, len(items), allocator)
	if ierr != nil {
		return 0, .Out_Of_Memory
	}
	defer delete(ids, allocator)
	poss, perr := make([]uint, len(items), allocator)
	if perr != nil {
		return 0, .Out_Of_Memory
	}
	defer delete(poss, allocator)
	for item, i in items {
		ids[i] = item.id
		poss[i] = item.pos
	}
	slice.sort(ids)
	slice.sort(poss)
	for i in 1 ..< len(items) {
		if ids[i] == ids[i - 1] || poss[i] == poss[i - 1] {
			return 0, .Invalid_Data
		}
	}
	return max_id, .None
}

@(private)
playback_entry_less :: proc(a, b: Playback_Entry) -> bool {
	return a.id < b.id
}

// store_restore atomically replaces an initialized store with decoded rows.
// Spans and elements keep the supplied order and raw values (font sizes,
// metrics and layouts are not reclamped); the last layout for a line wins.
// The prefix starts at zero and next ID at max(1, largest ID + 1). Videos get
// default playback. Invalid rows give .Invalid_Data, an ID of u64 max gives
// .Id_Exhausted; the old store is kept on every error.
store_restore :: proc(s: ^Rich_Store, text: string, rows: []Rich_Span, layouts: []Block_Entry, items: []Rich_Element) -> Error {
	check_store(s)
	max_id := validate_items(text, items, s.allocator) or_return
	n := uint(len(text))
	for row in rows {
		if !(row.from < row.to && row.to <= n) {
			return .Invalid_Data
		}
	}
	tmp: Rich_Store
	tmp.allocator = s.allocator
	err: Error
	defer if err != .None {
		store_destroy(&tmp)
	}
	if tmp.spans, err = make_array(Rich_Span, len(rows), s.allocator); err != .None {
		return err
	}
	if tmp.blocks, err = make_array(Block_Entry, len(layouts), s.allocator); err != .None {
		return err
	}
	if tmp.elements, err = make_array(Rich_Element, len(items), s.allocator); err != .None {
		return err
	}
	videos := 0
	for item in items {
		if is_video(item.media) {
			videos += 1
		}
	}
	if tmp.playbacks, err = make_array(Playback_Entry, videos, s.allocator); err != .None {
		return err
	}
	for row in rows {
		append(&tmp.spans, canon_span(row))
	}
	for entry in layouts {
		e := entry
		e.layout.background = canon_opt(e.layout.background)
		append(&tmp.blocks, e)
	}
	slice.stable_sort_by(tmp.blocks[:], proc(a, b: Block_Entry) -> bool {return a.line < b.line})
	kept := 0
	for i in 0 ..< len(tmp.blocks) {
		if i + 1 < len(tmp.blocks) && tmp.blocks[i + 1].line == tmp.blocks[i].line {
			continue // a later row for the same line wins
		}
		tmp.blocks[kept] = tmp.blocks[i]
		kept += 1
	}
	resize(&tmp.blocks, kept)
	for item in items {
		cl: Media_Kind
		if cl, err = media_clone(item.media, s.allocator); err != .None {
			return err
		}
		el := item
		el.media = cl
		append(&tmp.elements, el)
		if is_video(cl) {
			pb: Media_Playback
			pb.allocator = s.allocator
			pb.ready = true
			append(&tmp.playbacks, Playback_Entry{item.id, pb})
		}
	}
	slice.stable_sort_by(tmp.playbacks[:], playback_entry_less)
	tmp.next_id = max_id + 1 if len(items) > 0 else 1
	tmp.ready = true
	old := s^
	s^ = tmp
	store_destroy(&old)
	return .None
}

// replace_elements is the checked equivalent of elements_mut: it replaces the
// whole element list from the GUI's edited copy for the current text, keeping
// spans, blocks and the prefix. Rows are validated as for store_restore, and an
// ID that is not already live must be >= next ID (IDs are never recycled).
// Playback is moved for video-to-video, created for new videos and freed on
// exit. Next ID becomes max(old, largest supplied + 1).
replace_elements :: proc(s: ^Rich_Store, text: string, items: []Rich_Element) -> Error {
	check_store(s)
	max_id := validate_items(text, items, s.allocator) or_return
	if len(items) > 0 {
		old_ids, oerr := make([]u64, len(s.elements), s.allocator)
		if oerr != nil {
			return .Out_Of_Memory
		}
		defer delete(old_ids, s.allocator)
		for el, i in s.elements {
			old_ids[i] = el.id
		}
		slice.sort(old_ids)
		for item in items {
			_, live := slice.binary_search(old_ids, item.id)
			if !live && item.id < s.next_id {
				return .Invalid_Data
			}
		}
	}
	new_elements, err := make_array(Rich_Element, len(items), s.allocator)
	if err != .None {
		return err
	}
	videos := 0
	for item in items {
		if is_video(item.media) {
			videos += 1
		}
	}
	new_playbacks: [dynamic]Playback_Entry
	if new_playbacks, err = make_array(Playback_Entry, videos, s.allocator); err != .None {
		delete(new_elements)
		return err
	}
	moved, merr := make([]bool, len(s.playbacks), s.allocator)
	if merr != nil {
		delete(new_elements)
		delete(new_playbacks)
		return .Out_Of_Memory
	}
	defer delete(moved, s.allocator)
	for item in items {
		cl: Media_Kind
		if cl, err = media_clone(item.media, s.allocator); err != .None {
			for &el in new_elements {
				media_destroy(&el.media, s.allocator)
			}
			delete(new_elements)
			delete(new_playbacks)
			return err
		}
		el := item
		el.media = cl
		append(&new_elements, el)
		if is_video(cl) {
			idx, found := find_playback(s, item.id)
			if found {
				moved[idx] = true
				append(&new_playbacks, s.playbacks[idx]) // shallow: borrows until commit
			} else {
				pb: Media_Playback
				pb.allocator = s.allocator
				pb.ready = true
				append(&new_playbacks, Playback_Entry{item.id, pb})
			}
		}
	}
	slice.stable_sort_by(new_playbacks[:], playback_entry_less)
	// Commit: cannot fail.
	for &el in s.elements {
		media_destroy(&el.media, s.allocator)
	}
	for &entry, i in s.playbacks {
		if !moved[i] {
			playback_destroy(&entry.playback)
		}
	}
	delete(s.elements)
	delete(s.playbacks)
	s.elements = new_elements
	s.playbacks = new_playbacks
	if len(items) > 0 {
		s.next_id = max(s.next_id, max_id + 1)
	}
	return .None
}

// ---------------------------------------------------------------------------
// Legacy per-element video metadata (independent of the playback side table)

// toggle_video_playback flips Video.playing and returns the new value; false on
// a miss or a non-video.
toggle_video_playback :: proc(s: ^Rich_Store, id: u64) -> bool {
	check_store(s)
	for &el in s.elements {
		if el.id == id {
			if v, ok := &el.media.(Video); ok {
				v.playing = !v.playing
				return v.playing
			}
		}
	}
	return false
}

// seek_video sets Video.position_ms to min(position_ms, duration_ms).
seek_video :: proc(s: ^Rich_Store, id, position_ms: u64) {
	check_store(s)
	for &el in s.elements {
		if el.id == id {
			if v, ok := &el.media.(Video); ok {
				v.position_ms = min(position_ms, v.duration_ms)
			}
		}
	}
}
