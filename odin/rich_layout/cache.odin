#+build darwin
package rich_layout

// Adapter between the planner and odin/text_cache.
//
// Shape entry  : everything native_segment_begin and native_logical_stops
//                produce for one segment (CoreText handles, UTF-16 tables,
//                caret lattice, logical stops, the unwrapped native row).
// Layout entry : the width dependent breaks, optional per-row word spacings
//                and the native rows of every proper subrange.
//
// Entries own all of their storage (allocated with the workspace's store
// allocator) and a +1 reference on every CoreText handle. Nothing borrowed
// from the caller, the scratch Native_Segment or a Plan is kept. Glyph faces
// are stored as indices into an entry-local face table; a hit replays that
// table through face_of so the current build's face order is exactly the
// uncached encounter order.

import r "../rich"
import tc "../text_cache"

@(private)
Text_Store :: tc.Cache(Shape_Entry, Layout_Entry)

// Native_Probe counts calls actually made into native shaping. It exists so
// tests can compare uncached, cold and warm builds without timing.
@(private)
Native_Probe :: struct {
	caret_boundaries:  u64, // gt.caret_boundaries (legal caret lattice)
	typesetter_create: u64,
	line_full:         u64, // CTTypesetterCreateLine over the whole segment
	line_range:        u64, // ... over a proper subrange
	suggest:           u64, // CTTypesetterSuggestLineBreak
	cf_retains:        u64, // CF retains taken by the adapter on hits/captures
	cf_releases:       u64, // CF releases made by native_segment_release
}

@(private)
Stored_Row :: struct {
	glyphs:                          []Row_Glyph,
	stops:                           []Row_Stop,
	runs:                            []Row_Run,
	order:                           []Run_Key,
	ascent, descent, leading, width: f32,
	has_rtl:                         bool,
}

@(private)
Shape_Entry :: struct {
	typesetter, attributed, cf_text: rawptr,
	total16:                         int,
	intervals:                       u64,
	scalar_bytes, scalar_units:      []uint,
	lattice_bytes, lattice_units:    []uint,
	stops:                           []Stop,
	row:                             Stored_Row,
	faces:                           []Native_Face, // retained fonts, logical-pass encounter order
	requests:                        []Request_Span,
}

@(private)
Layout_Row :: struct {
	alias_full:  bool, // the shape's logical row, resolved through the parent
	has_spacing: bool,
	spacing:     f32,
	row:         Stored_Row,
}

@(private)
Layout_Entry :: struct {
	breaks: []uint,
	rows:   []Layout_Row,
	faces:  []Native_Face, // retained fonts of the non-alias rows
}

// Seg_Cache is the per-segment borrow state of one build. Tickets are the only
// handles kept; entry pointers are re-resolved on every use and never stored.
@(private)
Seg_Cache :: struct {
	shape_ticket:  tc.Ticket,
	layout_ticket: tc.Ticket,
	have_shape:    bool,
	have_layout:   bool,
	capturing:     bool,
	layout_key:    tc.Layout_Key,
	cand_rows:     [dynamic]Layout_Row,
	cand_faces:    [dynamic]Native_Face,
	shape_map:     [dynamic]u32,
	layout_map:    [dynamic]u32,
}

@(private)
Lookup :: enum u8 {
	Hit,
	Miss,
	Bypass,
}

// ---------------------------------------------------------------------------
// Storage helpers

@(private)
clone_slice :: proc(src: []$T, a: A) -> (out: []T, ok: bool) {
	if len(src) == 0 {
		return nil, true
	}
	buffer, err := make([]T, len(src), a)
	if err != nil {
		return nil, false
	}
	copy(buffer, src)
	return buffer, true
}

// Byte_Sum accumulates sizes with checked multiply and add; once `ok` is
// false the total is meaningless and the caller reports an overflowing cost.
@(private)
Byte_Sum :: struct {
	total: u64,
	ok:    bool,
}

@(private)
sum_start :: proc() -> Byte_Sum {
	return Byte_Sum{ok = true}
}

@(private)
sum_slice :: proc(s: ^Byte_Sum, items: []$T) {
	if !s.ok {
		return
	}
	n := u64(len(items))
	size := u64(size_of(T))
	if n != 0 && size > max(u64) / n {
		s.ok = false
		return
	}
	sum_add(s, n * size)
}

@(private)
sum_add :: proc(s: ^Byte_Sum, bytes: u64) {
	if !s.ok {
		return
	}
	if bytes > max(u64) - s.total {
		s.ok = false
		return
	}
	s.total += bytes
}

@(private)
sum_row :: proc(s: ^Byte_Sum, row: ^Stored_Row) {
	sum_slice(s, row.glyphs)
	sum_slice(s, row.stops)
	sum_slice(s, row.runs)
	sum_slice(s, row.order)
}

@(private)
stored_row_free :: proc(row: ^Stored_Row, a: A) {
	free_slice(row.glyphs, a)
	free_slice(row.stops, a)
	free_slice(row.runs, a)
	free_slice(row.order, a)
	row^ = {}
}

// local_face returns the entry-local index of build face `id`, retaining the
// CTFont on first sight.
@(private)
local_face :: proc(nf: ^Native_Fonts, faces: ^[dynamic]Native_Face, id: u32) -> (u32, bool) {
	if int(id) >= len(nf.faces) {
		return 0, false
	}
	face := nf.faces[id]
	for known, index in faces^ {
		if known.font == face.font && known.request == face.request {
			return u32(index), true
		}
	}
	retained := cf_retain(face.font)
	if !push(faces, Native_Face{retained, face.request, face.ascent}) {
		cf_release(retained)
		return 0, false
	}
	return u32(len(faces^) - 1), true
}

// capture_row copies a measured scratch row into owned storage and translates
// its glyph faces. On failure nothing owned by `dst` remains.
@(private)
capture_row :: proc(dst: ^Stored_Row, src: ^Native_Row, nf: ^Native_Fonts, faces: ^[dynamic]Native_Face, a: A) -> bool {
	dst^ = {}
	ok: bool
	dst.glyphs, ok = clone_slice(src.glyphs[:], a)
	if !ok {
		return false
	}
	dst.stops, ok = clone_slice(src.stops[:], a)
	if ok {
		dst.runs, ok = clone_slice(src.runs[:], a)
	}
	if ok {
		dst.order, ok = clone_slice(src.order[:], a)
	}
	if !ok {
		stored_row_free(dst, a)
		return false
	}
	for &glyph in dst.glyphs {
		local, local_ok := local_face(nf, faces, glyph.face)
		if !local_ok {
			stored_row_free(dst, a)
			return false
		}
		glyph.face = local
	}
	dst.ascent, dst.descent, dst.leading, dst.width, dst.has_rtl = src.ascent, src.descent, src.leading, src.width, src.has_rtl
	return true
}

// restore_row copies a stored row into the scratch row, translating local
// faces through `faces` (build indices in local order).
@(private)
restore_row :: proc(dst: ^Native_Row, src: ^Stored_Row, faces: []u32) -> bool {
	clear(&dst.glyphs)
	clear(&dst.stops)
	clear(&dst.runs)
	clear(&dst.order)
	if _, err := append(&dst.glyphs, ..src.glyphs); err != nil {
		return false
	}
	if _, err := append(&dst.stops, ..src.stops); err != nil {
		return false
	}
	if _, err := append(&dst.runs, ..src.runs); err != nil {
		return false
	}
	if _, err := append(&dst.order, ..src.order); err != nil {
		return false
	}
	for &glyph in dst.glyphs {
		if int(glyph.face) >= len(faces) {
			return false
		}
		glyph.face = faces[glyph.face]
	}
	dst.ascent, dst.descent, dst.leading, dst.width, dst.has_rtl = src.ascent, src.descent, src.leading, src.width, src.has_rtl
	return true
}

// replay_faces interns an entry's face table into the current build in table
// order and records the build indices.
@(private)
replay_faces :: proc(nf: ^Native_Fonts, faces: []Native_Face, out: ^[dynamic]u32) -> Error {
	clear(out)
	for face in faces {
		id, err := face_of(nf, face.font, face.request)
		if err != .None {
			return err
		}
		if !push(out, id) {
			return .Out_Of_Memory
		}
	}
	return .None
}

// ---------------------------------------------------------------------------
// Destruction and cost. Both are bound to the store at workspace_init.

@(private)
shape_entry_destroy :: proc(e: ^Shape_Entry, a: A) {
	// Typesetter before the attributed input and the text it was made from.
	if e.typesetter != nil {
		cf_release(e.typesetter)
	}
	if e.attributed != nil {
		cf_release(e.attributed)
	}
	if e.cf_text != nil {
		cf_release(e.cf_text)
	}
	for face in e.faces {
		cf_release(face.font)
	}
	free_slice(e.faces, a)
	free_slice(e.requests, a)
	free_slice(e.scalar_bytes, a)
	free_slice(e.scalar_units, a)
	free_slice(e.lattice_bytes, a)
	free_slice(e.lattice_units, a)
	free_slice(e.stops, a)
	stored_row_free(&e.row, a)
	e^ = {}
}

@(private)
shape_entry_cost :: proc(e: ^Shape_Entry) -> tc.Cost {
	sum := sum_start()
	sum_slice(&sum, e.scalar_bytes)
	sum_slice(&sum, e.scalar_units)
	sum_slice(&sum, e.lattice_bytes)
	sum_slice(&sum, e.lattice_units)
	sum_slice(&sum, e.stops)
	sum_row(&sum, &e.row)
	sum_slice(&sum, e.faces)
	sum_slice(&sum, e.requests)
	if !sum.ok {
		return tc.Cost{max(u64), max(u64)}
	}
	odin := sum.total
	typesetters, attributed, strings := u64(0), u64(0), u64(0)
	if e.typesetter != nil {
		typesetters = 1
	}
	if e.attributed != nil {
		attributed = 1
	}
	if e.cf_text != nil {
		strings = 1
	}
	native, ok := tc.native_estimate(typesetters, attributed, strings, u64(len(e.faces)), u64(e.total16), e.intervals, u64(len(e.row.glyphs)))
	if !ok {
		return tc.Cost{max(u64), max(u64)}
	}
	return tc.Cost{odin, native}
}

@(private)
layout_entry_destroy :: proc(e: ^Layout_Entry, a: A) {
	for &row in e.rows {
		stored_row_free(&row.row, a)
	}
	free_slice(e.rows, a)
	for face in e.faces {
		cf_release(face.font)
	}
	free_slice(e.faces, a)
	free_slice(e.breaks, a)
	e^ = {}
}

@(private)
layout_entry_cost :: proc(e: ^Layout_Entry) -> tc.Cost {
	sum := sum_start()
	sum_slice(&sum, e.breaks)
	sum_slice(&sum, e.rows)
	sum_slice(&sum, e.faces)
	glyphs: u64
	for &row in e.rows {
		sum_row(&sum, &row.row)
		glyphs += u64(len(row.row.glyphs))
	}
	if !sum.ok {
		return tc.Cost{max(u64), max(u64)}
	}
	odin := sum.total
	native, ok := tc.native_estimate(0, 0, 0, u64(len(e.faces)), 0, 0, glyphs)
	if !ok {
		return tc.Cost{max(u64), max(u64)}
	}
	return tc.Cost{odin, native}
}

// ---------------------------------------------------------------------------
// Shape keys

@(private)
decor_key :: proc(value: r.Opt(Decoration)) -> tc.Decor_Key {
	if !value.present {
		return {}
	}
	return tc.Decor_Key{true, value.value.color, value.value.thickness}
}

// shape_key_for builds a borrowed probe key. The run and fragment arrays use
// the build allocator and are released by shape_key_free.
@(private)
shape_key_for :: proc(b: ^Builder, text: string, runs: []Text_Run, fragments: []Size_Range) -> (key: tc.Shape_Key, err: Error) {
	spec := b.options.font
	run_keys, run_ok := alloc_slice(tc.Run_Key, len(runs), b.a)
	if !run_ok {
		return {}, .Out_Of_Memory
	}
	frag_keys, frag_ok := alloc_slice(tc.Frag_Key, len(fragments), b.a)
	if !frag_ok {
		free_slice(run_keys, b.a)
		return {}, .Out_Of_Memory
	}
	for run, index in runs {
		run_keys[index] = tc.Run_Key {
			len       = run.len,
			weight    = run.style.weight,
			italic    = run.style.italic,
			color     = run.style.color,
			underline = decor_key(run.style.underline),
			strike    = decor_key(run.style.strike),
		}
	}
	for fragment, index in fragments {
		frag_keys[index] = tc.Frag_Key{fragment.bytes.from, fragment.bytes.to, fragment.size}
	}
	// The editor supplies neither a shaping language nor a device scale: the
	// defaults (empty language, unit scale) are part of the identity.
	key = tc.Shape_Key {
		text     = text,
		slot     = u8(spec.family.kind),
		family   = b.w.fonts.family,
		font_key = b.options.inputs.font_key,
		size     = spec.size,
		weight   = spec.weight,
		italic   = spec.italic,
		tracking = spec.tracking,
		runs     = run_keys,
		frags    = frag_keys,
		scale_x  = 1,
		scale_y  = 1,
	}
	return key, .None
}

@(private)
shape_key_free :: proc(key: ^tc.Shape_Key, a: A) {
	free_slice(key.runs, a)
	free_slice(key.frags, a)
	key^ = {}
}

// ---------------------------------------------------------------------------
// Shape capture and restore

@(private)
measure_segment :: proc(w: ^Workspace, text: string, runs: []Text_Run, fragments: []Size_Range) -> Error {
	if err := native_segment_begin(&w.seg, &w.fonts, text, runs, fragments); err != .None {
		return err
	}
	clear(&w.stops)
	return native_logical_stops(&w.seg, &w.fonts, &w.stops)
}

// count_intervals mirrors apply_fonts: nonempty (style run, size fragment)
// intervals of the segment, in UTF-16 units.
@(private)
count_intervals :: proc(ns: ^Native_Segment, runs: []Text_Run, fragments: []Size_Range) -> u64 {
	total := uint(ns.scalar_bytes[len(ns.scalar_bytes) - 1])
	position: uint
	run_index, fragment_index := 0, 0
	run_end: uint
	if len(runs) > 0 {
		run_end = runs[0].len
	}
	fragment_end := total
	if len(fragments) > 0 {
		fragment_end = fragments[0].bytes.to
	}
	intervals: u64
	for position < total {
		for run_end <= position && run_index + 1 < len(runs) {
			run_index += 1
			run_end += runs[run_index].len
		}
		for fragment_end <= position && fragment_index + 1 < len(fragments) {
			fragment_index += 1
			fragment_end = fragments[fragment_index].bytes.to
		}
		stop := min(run_end, fragment_end, total)
		if stop <= position {
			break
		}
		if byte_to_unit(ns, stop) > byte_to_unit(ns, position) {
			intervals += 1
		}
		position = stop
	}
	return intervals
}

// capture_shape moves the just measured segment into an owned entry. The
// scratch Native_Segment keeps its own handles.
@(private)
capture_shape :: proc(w: ^Workspace, runs: []Text_Run, fragments: []Size_Range) -> (entry: Shape_Entry, ok: bool) {
	a := w.cache_alloc
	ns := &w.seg
	faces := make([dynamic]Native_Face, 0, 0, a)
	e: Shape_Entry
	e.total16 = ns.total16
	e.intervals = count_intervals(ns, runs, fragments)
	good: bool
	e.scalar_bytes, good = clone_slice(ns.scalar_bytes[:], a)
	if good {
		e.scalar_units, good = clone_slice(ns.scalar_units[:], a)
	}
	if good {
		e.lattice_bytes, good = clone_slice(ns.lattice_bytes[:], a)
	}
	if good {
		e.lattice_units, good = clone_slice(ns.lattice_units[:], a)
	}
	if good {
		e.stops, good = clone_slice(w.stops[:], a)
	}
	if good {
		e.requests, good = clone_slice(ns.requests[:], a)
	}
	if good {
		good = capture_row(&e.row, &ns.row, &w.fonts, &faces, a)
	}
	if good {
		e.faces, good = clone_slice(faces[:], a)
	}
	if !good {
		for face in faces {
			cf_release(face.font)
		}
		delete(faces)
		shape_entry_destroy(&e, a)
		return {}, false
	}
	delete(faces) // the references moved into e.faces
	if ns.typesetter != nil {
		e.typesetter = cf_retain(ns.typesetter)
		ns.probe.cf_retains += 1
	}
	if ns.attributed != nil {
		e.attributed = cf_retain(ns.attributed)
		ns.probe.cf_retains += 1
	}
	if ns.cf_text != nil {
		e.cf_text = cf_retain(ns.cf_text)
		ns.probe.cf_retains += 1
	}
	return e, true
}

// restore_shape rebuilds the scratch segment from an entry: tables are copied
// (never shared), handles get balanced temporary retains that
// native_segment_release drops, and the logical pass's face order is replayed.
@(private)
restore_shape :: proc(w: ^Workspace, e: ^Shape_Entry) -> Error {
	ns := &w.seg
	native_segment_release(ns)
	clear(&ns.scalar_bytes)
	clear(&ns.scalar_units)
	clear(&ns.lattice_bytes)
	clear(&ns.lattice_units)
	clear(&w.stops)
	clear(&ns.requests)
	if _, err := append(&ns.requests, ..e.requests); err != nil {
		return .Out_Of_Memory
	}
	if _, err := append(&ns.scalar_bytes, ..e.scalar_bytes); err != nil {
		return .Out_Of_Memory
	}
	if _, err := append(&ns.scalar_units, ..e.scalar_units); err != nil {
		return .Out_Of_Memory
	}
	if _, err := append(&ns.lattice_bytes, ..e.lattice_bytes); err != nil {
		return .Out_Of_Memory
	}
	if _, err := append(&ns.lattice_units, ..e.lattice_units); err != nil {
		return .Out_Of_Memory
	}
	if _, err := append(&w.stops, ..e.stops); err != nil {
		return .Out_Of_Memory
	}
	if err := replay_faces(&w.fonts, e.faces, &w.sc.shape_map); err != .None {
		return err
	}
	ns.total16 = e.total16
	if e.typesetter != nil {
		ns.typesetter = cf_retain(e.typesetter)
		ns.probe.cf_retains += 1
	}
	if e.attributed != nil {
		ns.attributed = cf_retain(e.attributed)
		ns.probe.cf_retains += 1
	}
	if e.cf_text != nil {
		ns.cf_text = cf_retain(e.cf_text)
		ns.probe.cf_retains += 1
	}
	return .None
}

// seg_prepare fills the scratch segment and w.stops for one segment, from the
// cache when it can and by native measurement otherwise. After it returns
// without error w.sc holds a shape ticket exactly when the shape is stored.
@(private)
seg_prepare :: proc(b: ^Builder, text: string, runs: []Text_Run, fragments: []Size_Range) -> Error {
	w := b.w
	if b.cache == nil {
		return measure_segment(w, text, runs, fragments)
	}
	key, key_err := shape_key_for(b, text, runs, fragments)
	if key_err != .None {
		return key_err
	}
	defer shape_key_free(&key, b.a)
	if !tc.valid_shape_key(key) {
		tc.note_bypass(b.cache)
		return measure_segment(w, text, runs, fragments)
	}
	ticket, status := tc.acquire_shape(b.cache, key)
	if status == .Hit {
		entry := tc.shape_data(b.cache, ticket)
		if entry != nil {
			if err := restore_shape(w, entry); err != .None {
				tc.release(b.cache, ticket)
				return err
			}
			w.sc.shape_ticket, w.sc.have_shape = ticket, true
			return .None
		}
		tc.release(b.cache, ticket)
	}
	if status != .Hit && status != .Miss {
		tc.note_bypass(b.cache)
	}
	if err := measure_segment(w, text, runs, fragments); err != .None {
		return err
	}
	if status != .Miss {
		return .None
	}
	// A cache-only failure or a denied admission keeps the measured scratch.
	entry, built := capture_shape(w, runs, fragments)
	if !built {
		tc.note_bypass(b.cache)
		return .None
	}
	published, publish_status := tc.publish_shape(b.cache, key, &entry, shape_entry_cost(&entry))
	if publish_status != .Ok {
		shape_entry_destroy(&entry, w.cache_alloc)
		tc.note_bypass(b.cache)
		return .None
	}
	w.sc.shape_ticket, w.sc.have_shape = published, true
	return .None
}

// ---------------------------------------------------------------------------
// Layout lookup, capture and publication

@(private)
candidate_discard :: proc(w: ^Workspace) {
	sc := &w.sc
	for &row in sc.cand_rows {
		stored_row_free(&row.row, w.cache_alloc)
	}
	clear(&sc.cand_rows)
	for face in sc.cand_faces {
		cf_release(face.font)
	}
	clear(&sc.cand_faces)
	sc.capturing = false
}

// seg_end releases the segment's tickets and any unpublished candidate. It is
// called exactly once per segment on every exit path.
@(private)
seg_end :: proc(b: ^Builder) {
	if b.cache == nil {
		return
	}
	sc := &b.w.sc
	if sc.have_layout {
		tc.release(b.cache, sc.layout_ticket)
	}
	if sc.have_shape {
		tc.release(b.cache, sc.shape_ticket)
	}
	candidate_discard(b.w)
	sc.have_layout, sc.have_shape = false, false
	sc.layout_ticket, sc.shape_ticket = {}, {}
	sc.layout_key = {}
}

// layout_lookup restores breaks and spacings on a hit. On a miss the caller
// plans breaks and starts a capture.
@(private)
layout_lookup :: proc(b: ^Builder, key: tc.Layout_Key, fit_rows: ^[]Total_Fit_Row) -> (Lookup, Error) {
	w := b.w
	ticket, status := tc.acquire_layout(b.cache, w.sc.shape_ticket, key)
	if status == .Miss {
		return .Miss, .None
	}
	if status != .Hit {
		tc.note_bypass(b.cache)
		return .Bypass, .None
	}
	entry := tc.layout_data(b.cache, ticket)
	if entry == nil || len(entry.rows) + 1 != len(entry.breaks) {
		tc.release(b.cache, ticket)
		tc.note_bypass(b.cache)
		return .Bypass, .None
	}
	clear(&w.breaks)
	if _, err := append(&w.breaks, ..entry.breaks); err != nil {
		tc.release(b.cache, ticket)
		return .Bypass, .Out_Of_Memory
	}
	spaced := 0
	for row in entry.rows {
		if row.has_spacing {
			spaced += 1
		}
	}
	if spaced > 0 {
		rows, rows_ok := alloc_slice(Total_Fit_Row, spaced, b.a)
		if !rows_ok {
			tc.release(b.cache, ticket)
			return .Bypass, .Out_Of_Memory
		}
		for row, index in entry.rows[:spaced] {
			rows[index].word_spacing = row.spacing
		}
		fit_rows^ = rows
	}
	if err := replay_faces(&w.fonts, entry.faces, &w.sc.layout_map); err != .None {
		tc.release(b.cache, ticket)
		return .Bypass, err
	}
	w.sc.layout_ticket, w.sc.have_layout = ticket, true
	return .Hit, .None
}

@(private)
capture_begin :: proc(w: ^Workspace, key: tc.Layout_Key) {
	w.sc.capturing = true
	w.sc.layout_key = key
}

// capture_layout_row stages the row just measured into the candidate. The
// full range aliases the shape's logical row and stores no glyphs.
@(private)
capture_layout_row :: proc(w: ^Workspace, plan: Row_Plan) {
	sc := &w.sc
	total := w.seg.scalar_bytes[len(w.seg.scalar_bytes) - 1]
	item := Layout_Row {
		has_spacing = plan.has_spacing,
		spacing     = plan.spacing,
	}
	if plan.from == 0 && plan.to == total {
		item.alias_full = true
	} else if !capture_row(&item.row, &w.seg.row, &w.fonts, &sc.cand_faces, w.cache_alloc) {
		candidate_discard(w)
		tc.note_bypass(&w.cache)
		return
	}
	if !push(&sc.cand_rows, item) {
		stored_row_free(&item.row, w.cache_alloc)
		candidate_discard(w)
		tc.note_bypass(&w.cache)
	}
}

// restore_layout_row fills the scratch row from the hit layout (or from the
// protected parent shape for the aliased full row).
@(private)
restore_layout_row :: proc(b: ^Builder, index: int) -> Error {
	w := b.w
	entry := tc.layout_data(b.cache, w.sc.layout_ticket)
	if entry == nil || index >= len(entry.rows) {
		return .Native
	}
	row := &entry.rows[index]
	if row.alias_full {
		shape := tc.shape_data(b.cache, w.sc.shape_ticket)
		if shape == nil {
			return .Native
		}
		if !restore_row(&w.seg.row, &shape.row, w.sc.shape_map[:]) {
			return .Out_Of_Memory
		}
		return .None
	}
	if !restore_row(&w.seg.row, &row.row, w.sc.layout_map[:]) {
		return .Out_Of_Memory
	}
	return .None
}

// layout_publish offers the completed candidate. Rejection or a cache-only
// failure discards just the candidate; the rows already emitted stay.
@(private)
layout_publish :: proc(b: ^Builder) {
	w := b.w
	sc := &w.sc
	if !sc.capturing || !sc.have_shape {
		candidate_discard(w)
		return
	}
	a := w.cache_alloc
	if len(sc.cand_rows) + 1 != len(w.breaks) {
		candidate_discard(w)
		tc.note_bypass(b.cache)
		return
	}
	entry: Layout_Entry
	ok: bool
	entry.breaks, ok = clone_slice(w.breaks[:], a)
	if ok {
		entry.rows, ok = clone_slice(sc.cand_rows[:], a)
	}
	if ok {
		entry.faces, ok = clone_slice(sc.cand_faces[:], a)
	}
	if !ok {
		free_slice(entry.breaks, a)
		free_slice(entry.rows, a)
		candidate_discard(w)
		tc.note_bypass(b.cache)
		return
	}
	// Row storage and face references now belong to the entry.
	clear(&sc.cand_rows)
	clear(&sc.cand_faces)
	sc.capturing = false
	ticket, status := tc.publish_layout(b.cache, sc.shape_ticket, sc.layout_key, &entry, layout_entry_cost(&entry))
	if status != .Ok {
		layout_entry_destroy(&entry, a)
		tc.note_bypass(b.cache)
		return
	}
	tc.release(b.cache, ticket)
}

// fit_rows_on_lattice accepts a total-fit proposal only when every row end is
// a legal caret stop, the rows strictly progress and cover the segment.
@(private)
fit_rows_on_lattice :: proc(ns: ^Native_Segment, rows: []Total_Fit_Row, total: uint) -> bool {
	if total == 0 {
		return true
	}
	previous: uint
	for row in rows {
		end := row.bytes.to
		if end <= previous {
			return false
		}
		known := count_le(ns.lattice_bytes[:], end)
		if known == 0 || ns.lattice_bytes[known - 1] != end {
			return false
		}
		previous = end
	}
	return previous == total
}
