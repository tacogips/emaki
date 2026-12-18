#+build darwin
package rich_layout

// Bounded native shaping, seam verification, immutable numeric paragraph index
// and viewport materialization for very long paragraphs on macOS.
//
// Ownership:
// - Long_Seg_Index is heap-allocated with an explicit refcount and allocator.
//   It stores only compact numeric metadata, bidi level runs and identity keys
//   (zero CF/CT handles, zero off-screen glyph/face/position arrays).
// - Temporary CFString, CFAttributedString, CTTypesetter and CTLine objects
//   are created one at a time inside scoped autorelease pools and released
//   before returning from every shaping call.
// - During cold indexing, temporary fallback fonts are never retained in
//   Native_Fonts.faces; faces are retained only when materializing visible rows.

import "core:hash"
import "core:math"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import NS "core:sys/darwin/Foundation"
import gt "../../vendor/gekko/text"
import r "../rich"
import t "../typography"

// ---------------------------------------------------------------------------
// Immutable numeric paragraph index (zero CF/CT handles)

@(private)
Long_Core_Meta :: struct {
	disp_from, disp_to:       uint,
	prep_from, prep_to:       uint,
	unit_from, unit_to:       uint,
	halo_left, halo_right:    uint, // verified halo in prepared bytes
	x_from, x_to:             f64,  // cumulative logical x (unwrapped)
	ink_left, ink_right:      f64,  // ink overhang relative to x_from
	ascent, descent, leading: f32,
	bidi_level:               u8,
	has_rtl:                  bool,
}

@(private)
Long_Row_Meta :: struct {
	disp_from, disp_to: uint,
	y:                  f64, // segment-relative cumulative y
	height:             f32,
	visible_width:      f32,
	total_width:        f64,
	word_spacing:       f32,
	has_spacing:        bool,
	has_rtl:            bool,
	wrap_index:         u32,
}

@(private)
Long_Seg_Index :: struct {
	refs:              int,
	allocator:         A,
	// Identity for exact cache validation (verified after hash match).
	doc_version:       u64,
	fold_version:      u64,
	font_key:          u64,
	seg_range:         R,
	text_hash:         u64,
	text_copy:         string, // owned copy of original text_seg for exact equality
	runs_copy:         []Text_Run,
	frags_copy:        []Size_Range,
	font_spec:         t.Text_Style_Spec,
	family_copy:       string,
	wrap:              bool,
	wrap_width:        i32,
	base_width:        f32,
	align:             r.Block_Align,
	sized:             bool,
	cfg_force_long:    bool,
	cfg_max_req_bytes: uint,
	cfg_max_req_units: uint,
	cfg_target_pay:    uint,
	cfg_halo_override: uint,
	// Compact numeric data.
	has_controls:      bool,
	total_disp:        uint,
	total_prep:        uint,
	total_units:       uint,
	bidi:              Bidi_Paragraph,
	admitted_disp:     []uint,
	admitted_prep:     []uint,
	admitted_units:    []uint,
	cores:             []Long_Core_Meta,
	rows:              []Long_Row_Meta,
	total_height:      f64,
	total_width:       f64,
	widest_visible:    f32,
	ascent:            f32,
	descent:           f32,
	leading:           f32,
	has_rtl:           bool,
}

// Per-plan record tying a retained Long_Seg_Index to its paragraph coordinates.
@(private)
Plan_Long_Ref :: struct {
	index:          ^Long_Seg_Index,
	line:           uint,
	seg_range:      R,
	seg_y_f64:      f64,
	row_index_base: u32,
	align:          r.Block_Align,
	base_width:     f32,
}

@(private)
long_index_retain :: proc(idx: ^Long_Seg_Index) -> ^Long_Seg_Index {
	if idx != nil {
		idx.refs += 1
	}
	return idx
}

@(private)
long_index_release :: proc(idx: ^Long_Seg_Index) {
	if idx == nil {
		return
	}
	idx.refs -= 1
	if idx.refs > 0 {
		return
	}
	a := idx.allocator
	if len(idx.text_copy) > 0 {
		delete(idx.text_copy, a)
	}
	if len(idx.family_copy) > 0 {
		delete(idx.family_copy, a)
	}
	free_slice(idx.runs_copy, a)
	free_slice(idx.frags_copy, a)
	bidi_paragraph_destroy(&idx.bidi, a)
	free_slice(idx.admitted_disp, a)
	free_slice(idx.admitted_prep, a)
	free_slice(idx.admitted_units, a)
	free_slice(idx.cores, a)
	free_slice(idx.rows, a)
	free(idx, a)
}

@(private)
long_index_matches :: proc(
	idx: ^Long_Seg_Index,
	b: ^Builder,
	seg_range: R,
	text_seg: string,
	runs: []Text_Run,
	fragments: []Size_Range,
	sized: bool,
) -> bool {
	if idx == nil {
		return false
	}
	if len(idx.text_copy) != len(text_seg) {
		return false
	}
	if idx.doc_version != b.data.revision || idx.fold_version != b.options.inputs.fold_version || idx.font_key != b.options.inputs.font_key {
		return false
	}
	if idx.seg_range != seg_range || idx.wrap != b.wrap || idx.wrap_width != b.options.inputs.wrap_width {
		return false
	}
	if idx.base_width != b.width || idx.align != b.align || idx.sized != sized {
		return false
	}
	if idx.font_spec != b.options.font || idx.family_copy != b.w.fonts.family {
		return false
	}
	cfg := b.w.long_cfg
	if idx.cfg_force_long != cfg.force_long || idx.cfg_max_req_bytes != cfg.max_request_bytes ||
	   idx.cfg_max_req_units != cfg.max_request_units || idx.cfg_target_pay != cfg.target_payload ||
	   idx.cfg_halo_override != cfg.halo_override {
		return false
	}
	if len(idx.runs_copy) != len(runs) || len(idx.frags_copy) != len(fragments) {
		return false
	}
	// Exact byte-for-byte text, run and fragment verification.
	if idx.text_copy != text_seg {
		return false
	}
	for i in 0 ..< len(runs) {
		if idx.runs_copy[i] != runs[i] {
			return false
		}
	}
	for i in 0 ..< len(fragments) {
		if idx.frags_copy[i] != fragments[i] {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// Bounded request shaping scratch

@(private)
Slice_Glyph :: struct {
	id:       u16,
	face:     u32,
	ps_hash:  u64,
	pt_size:  f32,
	from, to: uint, // segment-local display bytes
	x, y:     f32,
	adv_x:    f32,
	adv_y:    f32,
	rtl:      bool,
	run:      u32,
}

@(private)
Shaped_Slice :: struct {
	glyphs:                          [dynamic]Slice_Glyph,
	stops:                           [dynamic]Row_Stop,
	ascent, descent, leading, width: f32,
	has_rtl:                         bool,
	run_count:                       u32,
}

@(private)
shaped_slice_init :: proc(s: ^Shaped_Slice, a: A) {
	s^ = {}
	s.glyphs = make([dynamic]Slice_Glyph, 0, 0, a)
	s.stops = make([dynamic]Row_Stop, 0, 0, a)
}

@(private)
shaped_slice_destroy :: proc(s: ^Shaped_Slice) {
	delete(s.glyphs)
	delete(s.stops)
	s^ = {}
}

@(private)
shaped_slice_clear :: proc(s: ^Shaped_Slice) {
	clear(&s.glyphs)
	clear(&s.stops)
	s.ascent, s.descent, s.leading, s.width = 0, 0, 0, 0
	s.has_rtl = false
	s.run_count = 0
}

// Prepared coordinate helper for a segment.
@(private)
Seg_Prep :: struct {
	ns:              ^Native_Segment,
	expanded:        Expanded_Tabs,
	prepared:        string,
	has_controls:    bool,
	warm_slice_only: bool, // true on warm cache hit without controls: populate ns.scalar_* per slice
	scalar_prep:     []uint, // non-nil only when has_controls is true; parallels ns.scalar_bytes
}

@(private)
populate_slice_scalars :: proc(ns: ^Native_Segment, text: string, ext_disp, ext_units: R) -> bool {
	clear(&ns.scalar_bytes)
	clear(&ns.scalar_units)
	pos := ext_disp.from
	u := ext_units.from
	end := ext_disp.to
	for pos < end {
		if !push(&ns.scalar_bytes, pos) || !push(&ns.scalar_units, u) {
			return false
		}
		b0 := text[pos]
		if b0 < 0x80 {
			pos += 1
			u += 1
		} else if b0 < 0xE0 {
			pos += 2
			u += 1
		} else if b0 < 0xF0 {
			pos += 3
			u += 1
		} else {
			pos += 4
			u += 2
		}
	}
	if !push(&ns.scalar_bytes, end) || !push(&ns.scalar_units, u) {
		return false
	}
	ns.total16 = int(u)
	return u == ext_units.to
}

@(private)
admitted_disp_to_prep_unit :: proc(idx: ^Long_Seg_Index, disp: uint) -> (prep: uint, unit: uint) {
	at := count_le(idx.admitted_disp, disp) - 1
	if at < 0 {
		at = 0
	}
	return idx.admitted_prep[at], idx.admitted_units[at]
}

@(private)
disp_to_prep :: proc(sp: ^Seg_Prep, disp: uint) -> uint {
	if !sp.has_controls {
		return disp
	}
	idx := count_le(sp.ns.scalar_bytes[:], disp)
	if idx == 0 {
		return 0
	}
	return sp.scalar_prep[idx - 1]
}

@(private)
disp_to_unit :: proc(sp: ^Seg_Prep, disp: uint) -> uint {
	return byte_to_unit(sp.ns, disp)
}

@(private)
unit_to_disp_exact :: proc(sp: ^Seg_Prep, raw_unit: int) -> (uint, bool) {
	return project_unit(sp.ns, raw_unit)
}

@(private)
count_prepared_bytes :: proc(text: string) -> (prep_bytes: uint, total_units: uint, has_controls: bool) {
	index := 0
	for index < len(text) {
		ch, sz := utf8.decode_rune_in_string(text[index:])
		if is_hard_control(ch) {
			has_controls = true
			prep_bytes += 3
		} else {
			prep_bytes += uint(sz)
		}
		total_units += 2 if ch >= 0x10000 else 1
		index += sz
	}
	return prep_bytes, total_units, has_controls
}

// build_admitted_lattice intersects ns.lattice_bytes with exact source edges
// of expanded.boundaries (monotone O(N) cursor) and verifies strict co-order.
@(private)
build_admitted_lattice :: proc(
	sp: ^Seg_Prep,
	a: A,
) -> (
	disp_out, prep_out, unit_out: []uint,
	err: Error,
) {
	ns := sp.ns
	bounds := sp.expanded.boundaries
	n_lat := len(ns.lattice_bytes)
	if n_lat == 0 {
		return nil, nil, nil, .Native
	}
	disp_arr, e1 := make([dynamic]uint, 0, n_lat, a)
	if e1 != nil {
		return nil, nil, nil, .Out_Of_Memory
	}
	defer delete(disp_arr)
	prep_arr, e2 := make([dynamic]uint, 0, n_lat, a)
	if e2 != nil {
		return nil, nil, nil, .Out_Of_Memory
	}
	defer delete(prep_arr)
	unit_arr, e3 := make([dynamic]uint, 0, n_lat, a)
	if e3 != nil {
		return nil, nil, nil, .Out_Of_Memory
	}
	defer delete(unit_arr)

	b_cur := 0
	s_cur := 0
	is_identity := sp.expanded.identity
	for k in 0 ..< n_lat {
		d := ns.lattice_bytes[k]
		u := ns.lattice_units[k]
		if !is_identity {
			for b_cur < len(bounds) && bounds[b_cur].display < d {
				b_cur += 1
			}
			// Keep only exact source edges (never interior of an expanded tab).
			if b_cur >= len(bounds) || bounds[b_cur].display != d {
				continue
			}
		}
		p := d
		if sp.has_controls {
			for s_cur < len(ns.scalar_bytes) && ns.scalar_bytes[s_cur] < d {
				s_cur += 1
			}
			if s_cur >= len(ns.scalar_bytes) || ns.scalar_bytes[s_cur] != d {
				return nil, nil, nil, .Native
			}
			p = sp.scalar_prep[s_cur]
		}
		if !push(&disp_arr, d) || !push(&prep_arr, p) || !push(&unit_arr, u) {
			return nil, nil, nil, .Out_Of_Memory
		}
	}
	total_disp := uint(len(sp.expanded.text))
	total_prep := uint(len(sp.prepared))
	if len(disp_arr) == 0 || disp_arr[0] != 0 || disp_arr[len(disp_arr) - 1] != total_disp ||
	   prep_arr[len(prep_arr) - 1] != total_prep || unit_arr[len(unit_arr) - 1] != uint(ns.total16) {
		return nil, nil, nil, .Native
	}
	if !long_text_unique_projection_valid(disp_arr[:], unit_arr[:]) ||
	   !long_text_unique_projection_valid(prep_arr[:], unit_arr[:]) {
		return nil, nil, nil, .Native
	}

	d_res, ok1 := exact_copy(disp_arr[:], a)
	if !ok1 {
		return nil, nil, nil, .Out_Of_Memory
	}
	p_res, ok2 := exact_copy(prep_arr[:], a)
	if !ok2 {
		free_slice(d_res, a)
		return nil, nil, nil, .Out_Of_Memory
	}
	u_res, ok3 := exact_copy(unit_arr[:], a)
	if !ok3 {
		free_slice(d_res, a)
		free_slice(p_res, a)
		return nil, nil, nil, .Out_Of_Memory
	}
	return d_res, p_res, u_res, .None
}

// ---------------------------------------------------------------------------
// Bounded CoreText request creation & extraction

@(private)
record_cf_high_water :: proc(w: ^Workspace, baseline: Cf_Ledger) {
	acq, rel := cf_ledger_balance(baseline, cf_ledger_snapshot())
	if acq >= rel {
		live := acq - rel
		if live > w.long_stats.peak_cf_live {
			w.long_stats.peak_cf_live = live
		}
	}
}

@(private)
font_ps_hash :: proc(font: rawptr, a: A) -> (u64, f32, Error) {
	name_ref := cf_made(ct_font_postscript(font))
	name, err := cf_to_owned(name_ref, a)
	cf_release(name_ref)
	if err != .None {
		return 0, 0, err
	}
	h := hash.fnv64a(transmute([]u8)name)
	if len(name) > 0 {
		delete(name, a)
	}
	sz, ok := finite_f32(f64(ct_font_size(font)))
	if !ok {
		return 0, 0, .Native
	}
	return h, sz, .None
}

// create_bounded_typesetter builds one CFString + CFAttributedString + CTTypesetter
// strictly bounded by limits.max_request_bytes and limits.max_request_units.
// Caller must cf_release all returned handles.
@(private)
create_bounded_typesetter :: proc(
	w: ^Workspace,
	sp: ^Seg_Prep,
	runs: []Text_Run,
	run_ends: []uint,
	fragments: []Size_Range,
	ext_disp, ext_prep, ext_units: R,
	forced_level: i32,
	limits: Long_Limits,
	cf_base: Cf_Ledger,
) -> (
	cf_str, mutable, ts: rawptr,
	err: Error,
) {
	if ext_disp.from >= ext_disp.to || ext_prep.from >= ext_prep.to || ext_units.from >= ext_units.to {
		return nil, nil, nil, .Invalid_Data
	}
	prep_len := ext_prep.to - ext_prep.from
	u16_len := ext_units.to - ext_units.from
	if prep_len > limits.max_request_bytes || u16_len > limits.max_request_units {
		return nil, nil, nil, .Unsupported_Layout
	}
	u16_int, u16_ok := to_int_checked(u16_len)
	if !u16_ok || ext_prep.to > uint(len(sp.prepared)) {
		return nil, nil, nil, .Overflow
	}

	w.long_stats.shaping_requests += 1
	if prep_len > w.long_stats.max_request_bytes {
		w.long_stats.max_request_bytes = prep_len
	}
	if u16_len > w.long_stats.max_request_units {
		w.long_stats.max_request_units = u16_len
	}
	if w.long_cfg.fault == .Native_At_Request && w.long_cfg.fault_at > 0 && w.long_stats.shaping_requests == w.long_cfg.fault_at {
		return nil, nil, nil, .Native
	}
	if sp.warm_slice_only {
		if !populate_slice_scalars(sp.ns, sp.expanded.text, ext_disp, ext_units) {
			return nil, nil, nil, .Out_Of_Memory
		}
	}

	sub_text := sp.prepared[ext_prep.from:ext_prep.to]
	cf_str = cf_utf8(sub_text)
	if cf_str == nil || cf_string_length(cf_str) != u16_int {
		cf_release(cf_str)
		return nil, nil, nil, .Native
	}
	mut_ref := CF.AttributedStringCreateMutable(nil, 0)
	if cf_made(rawptr(mut_ref)) == nil {
		cf_release(cf_str)
		return nil, nil, nil, .Native
	}
	mutable = rawptr(mut_ref)
	CF.AttributedStringReplaceString(mut_ref, CF_Range{0, 0}, CF.StringRef(cf_str))
	if int(CF.AttributedStringGetLength(mut_ref)) != u16_int {
		cf_release(mutable)
		cf_release(cf_str)
		return nil, nil, nil, .Native
	}

	// Binary search starting style run and size fragment for ext_disp.from.
	run_idx := count_le(run_ends, ext_disp.from)
	if run_idx >= len(runs) && len(runs) > 0 {
		run_idx = len(runs) - 1
	}
	frag_idx := 0
	if len(fragments) > 0 {
		lo, hi := 0, len(fragments)
		for lo < hi {
			mid := lo + (hi - lo) / 2
			if fragments[mid].bytes.to <= ext_disp.from {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		frag_idx = lo
	}

	nf := &w.fonts
	pos := ext_disp.from
	base_off := Long_Offset{bytes = ext_disp.from, units = ext_units.from}
	pending_font: rawptr
	pending_u0, pending_u1: uint
	for pos < ext_disp.to {
		for run_idx + 1 < len(runs) && run_ends[run_idx] <= pos {
			run_idx += 1
		}
		for frag_idx + 1 < len(fragments) && fragments[frag_idx].bytes.to <= pos {
			frag_idx += 1
		}
		r_end := ext_disp.to
		if len(runs) > 0 {
			r_end = min(run_ends[run_idx], ext_disp.to)
		}
		f_end := ext_disp.to
		if len(fragments) > 0 {
			f_end = min(fragments[frag_idx].bytes.to, ext_disp.to)
		}
		stop := min(r_end, f_end, ext_disp.to)
		if stop <= pos {
			cf_release(mutable)
			cf_release(cf_str)
			return nil, nil, nil, .Invalid_Data
		}
		size := nf.base_size
		if len(fragments) > 0 {
			size = fragments[frag_idx].size
		}
		style := Style{weight = WEIGHT_NORMAL}
		if len(runs) > 0 {
			style = runs[run_idx].style
		}
		font, ferr := font_for(nf, size, style.weight >= 600, style.italic)
		if ferr != .None {
			cf_release(mutable)
			cf_release(cf_str)
			return nil, nil, nil, ferr
		}
		from_rel, ok_f := long_text_relative(base_off, Long_Offset{pos, disp_to_unit(sp, pos)})
		to_rel, ok_t := long_text_relative(base_off, Long_Offset{stop, disp_to_unit(sp, stop)})
		if !ok_f || !ok_t || to_rel.units > u16_len {
			cf_release(mutable)
			cf_release(cf_str)
			return nil, nil, nil, .Native
		}
		if to_rel.units > from_rel.units {
			if pending_font == font && pending_u1 == from_rel.units {
				pending_u1 = to_rel.units
			} else {
				if pending_font != nil && pending_u1 > pending_u0 {
					CF.AttributedStringSetAttribute(mut_ref, CF_Range{CF.Index(pending_u0), CF.Index(pending_u1 - pending_u0)}, CT.kFontAttributeName, pending_font)
				}
				pending_font = font
				pending_u0 = from_rel.units
				pending_u1 = to_rel.units
			}
		}
		pos = stop
	}
	if pending_font != nil && pending_u1 > pending_u0 {
		CF.AttributedStringSetAttribute(mut_ref, CF_Range{CF.Index(pending_u0), CF.Index(pending_u1 - pending_u0)}, CT.kFontAttributeName, pending_font)
	}

	if nf.tracking != 0 {
		value := f64(nf.tracking)
		number := cf_made(cf_number_create(nil, NUMBER_FLOAT64, &value))
		if number == nil {
			cf_release(mutable)
			cf_release(cf_str)
			return nil, nil, nil, .Native
		}
		CF.AttributedStringSetAttribute(mut_ref, CF_Range{0, CF.Index(u16_int)}, CF.StringRef(k_kern_attribute), number)
		cf_release(number)
	}

	opts: rawptr
	if forced_level >= 0 {
		lvl := forced_level
		num := cf_made(cf_number_create(nil, NUMBER_SINT32, &lvl))
		if num == nil {
			cf_release(mutable)
			cf_release(cf_str)
			return nil, nil, nil, .Native
		}
		keys := [1]rawptr{k_forced_embedding_level}
		vals := [1]rawptr{num}
		opts = cf_made(rawptr(CF.DictionaryCreate(nil, &keys[0], &vals[0], 1, &CF.kTypeDictionaryKeyCallBacks, &CF.kTypeDictionaryValueCallBacks)))
		cf_release(num)
		if opts == nil {
			cf_release(mutable)
			cf_release(cf_str)
			return nil, nil, nil, .Native
		}
	}
	defer cf_release(opts)

	w.seg.probe.typesetter_create += 1
	ts = cf_made(ct_typesetter_create(mutable, opts))
	if ts == nil {
		cf_release(mutable)
		cf_release(cf_str)
		return nil, nil, nil, .Native
	}
	record_cf_high_water(w, cf_base)
	return cf_str, mutable, ts, .None
}

// shape_slice_bounded shapes [ext_disp.from, ext_disp.to) in one bounded
// request and extracts glyphs (and optional stops over stop_disp) into `out`.
// Every temporary CF/CT handle is released before return.
@(private)
shape_slice_bounded :: proc(
	w: ^Workspace,
	sp: ^Seg_Prep,
	runs: []Text_Run,
	run_ends: []uint,
	fragments: []Size_Range,
	ext_disp, ext_prep, ext_units: R,
	forced_level: i32,
	retain_faces: bool,
	want_stops: bool,
	stop_disp: R,
	admitted_disp: []uint,
	admitted_units: []uint,
	limits: Long_Limits,
	cf_base: Cf_Ledger,
	out: ^Shaped_Slice,
	ts_extra_end_disp: uint = 0,
	ts_extra_end_prep: uint = 0,
	ts_extra_end_units: uint = 0,
) -> Error {
	shaped_slice_clear(out)
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	ts_disp := ext_disp
	ts_prep := ext_prep
	ts_units := ext_units
	if ts_extra_end_disp > ext_disp.to &&
	   ts_extra_end_prep - ext_prep.from <= limits.max_request_bytes &&
	   ts_extra_end_units - ext_units.from <= limits.max_request_units {
		ts_disp.to = ts_extra_end_disp
		ts_prep.to = ts_extra_end_prep
		ts_units.to = ts_extra_end_units
	}

	cf_str, mutable, ts, terr := create_bounded_typesetter(
		w, sp, runs, run_ends, fragments, ts_disp, ts_prep, ts_units, forced_level, limits, cf_base,
	)
	if terr != .None {
		return terr
	}
	defer {
		cf_release(ts)
		cf_release(mutable)
		cf_release(cf_str)
	}

	u16_len := ext_units.to - ext_units.from
	w.seg.probe.line_range += 1
	line := cf_made(ct_typesetter_line(ts, CF_Range{0, CF.Index(u16_len)}))
	if line == nil {
		return .Native
	}
	defer cf_release(line)
	record_cf_high_water(w, cf_base)

	ascent, descent, leading: CG.Float
	width := CT.LineGetTypographicBounds(CT.LineRef(line), &ascent, &descent, &leading)
	w32, w_ok := finite_f32(f64(width))
	a32, a_ok := finite_f32(f64(ascent))
	d32, d_ok := finite_f32(f64(descent))
	l32, l_ok := finite_f32(f64(leading))
	if !w_ok || !a_ok || !d_ok || !l_ok || w32 < 0 || a32 < 0 || d32 < 0 {
		return .Native
	}
	out.width, out.ascent, out.descent, out.leading = w32, a32, d32, max(l32, 0)

	ct_runs := CT.LineGetGlyphRuns(CT.LineRef(line))
	run_count := 0
	if ct_runs != nil {
		run_count = int(CF.ArrayGetCount(ct_runs))
	}
	if run_count < 0 {
		return .Native
	}

	// Pre-check total glyph count before extracting.
	total_glyphs := 0
	for ri in 0 ..< run_count {
		run := CF.ArrayGetValueAtIndex(ct_runs, CF.Index(ri))
		if run == nil {
			return .Native
		}
		gc := int(CT.RunGetGlyphCount(CT.RunRef(run)))
		if gc < 0 {
			return .Native
		}
		total_glyphs += gc
		if total_glyphs > LONG_MAX_GLYPHS_PER_REQUEST {
			return .Unsupported_Layout
		}
	}

	ns := &w.seg
	nf := &w.fonts
	base_off := Long_Offset{bytes = ext_disp.from, units = ext_units.from}
	out.run_count = u32(run_count)
	if total_glyphs > 0 && reserve(&out.glyphs, total_glyphs) != nil {
		return .Out_Of_Memory
	}

	s_units := ns.scalar_units[:]
	s_bytes := ns.scalar_bytes[:]
	s_len := len(s_units)

	for ri in 0 ..< run_count {
		run := CF.ArrayGetValueAtIndex(ct_runs, CF.Index(ri))
		count := int(CT.RunGetGlyphCount(CT.RunRef(run)))
		if count == 0 {
			continue
		}
		if resize(&ns.glyph_buf, count) != nil ||
		   resize(&ns.point_buf, count) != nil ||
		   resize(&ns.size_buf, count) != nil ||
		   resize(&ns.index_buf, count) != nil {
			return .Out_Of_Memory
		}
		everything := CF_Range{0, 0}
		ct_run_glyphs(run, everything, raw_data(ns.glyph_buf))
		ct_run_positions(run, everything, raw_data(ns.point_buf))
		ct_run_advances(run, everything, raw_data(ns.size_buf))
		CT.RunGetStringIndices(CT.RunRef(run), everything, raw_data(ns.index_buf))
		span := ct_run_string_range(run)
		status := ct_run_status(run)
		rtl := status & STATUS_RTL != 0
		if rtl {
			out.has_rtl = true
		}
		attributes := ct_run_attributes(run)
		font: rawptr
		if attributes != nil {
			font = cf_dictionary_value(attributes, rawptr(CT.kFontAttributeName))
		}
		if font == nil || span.location < 0 || span.length < 0 || span.location + span.length > CF.Index(u16_len) {
			return .Native
		}
		face_id: u32
		ps_h: u64
		pt_sz: f32
		if retain_faces {
			fid, ferr := face_of(nf, font)
			if ferr != .None {
				return ferr
			}
			if len(nf.faces) > LONG_MAX_RETAINED_FACES {
				return .Unsupported_Layout
			}
			face_id = fid
		} else {
			h, sz, herr := font_ps_hash(font, w.allocator)
			if herr != .None {
				return herr
			}
			ps_h, pt_sz = h, sz
		}

		run_end := uint(span.location + span.length)
		mono_ltr := !rtl && (status & STATUS_NON_MONOTONIC) == 0
		if mono_ltr {
			// Verify indices are actually non-decreasing within span.
			prev_i := span.location
			for idx in ns.index_buf[:count] {
				if idx < span.location || uint(idx) >= run_end {
					return .Native
				}
				if idx < prev_i {
					mono_ltr = false
					break
				}
				prev_i = idx
			}
		}

		if mono_ltr {
			// Fast O(N) path for monotone LTR runs: avoids slice.sort and per-glyph binary searches.
			first_abs, ok0 := long_text_absolute(base_off, Long_Offset{0, uint(ns.index_buf[0])})
			if !ok0 {
				return .Overflow
			}
			s_cur := count_le(s_units, first_abs.units) - 1
			if s_cur < 0 {
				s_cur = 0
			}
			for g in 0 ..< count {
				c_start := uint(ns.index_buf[g])
				c_end := run_end
				k := g + 1
				for k < count && uint(ns.index_buf[k]) == c_start {
					k += 1
				}
				if k < count {
					c_end = uint(ns.index_buf[k])
				}
				abs_from_off, ok_a := long_text_absolute(base_off, Long_Offset{0, c_start})
				abs_to_off, ok_b := long_text_absolute(base_off, Long_Offset{0, c_end})
				if !ok_a || !ok_b {
					return .Overflow
				}
				for s_cur < s_len && s_units[s_cur] < abs_from_off.units {
					s_cur += 1
				}
				if s_cur >= s_len || s_units[s_cur] != abs_from_off.units {
					return .Native
				}
				d_from := s_bytes[s_cur]
				s_end := s_cur + 1
				for s_end < s_len && s_units[s_end] < abs_to_off.units {
					s_end += 1
				}
				if s_end >= s_len || s_units[s_end] != abs_to_off.units {
					return .Native
				}
				d_to := s_bytes[s_end]
				if d_to <= d_from {
					return .Native
				}
				pt := ns.point_buf[g]
				adv := ns.size_buf[g]
				px, px_ok := finite_f32(f64(pt.x))
				py, py_ok := finite_f32(f64(pt.y))
				ax, ax_ok := finite_f32(f64(adv.width))
				ay, ay_ok := finite_f32(f64(adv.height))
				if !px_ok || !py_ok || !ax_ok || !ay_ok {
					return .Native
				}
				sg := Slice_Glyph {
					id      = ns.glyph_buf[g],
					face    = face_id,
					ps_hash = ps_h,
					pt_size = pt_sz,
					from    = d_from,
					to      = d_to,
					x       = px,
					y       = py,
					adv_x   = ax,
					adv_y   = ay,
					rtl     = rtl,
					run     = u32(ri),
				}
				if !push(&out.glyphs, sg) {
					return .Out_Of_Memory
				}
			}
			continue
		}

		clear(&ns.starts_buf)
		for idx in ns.index_buf[:count] {
			if idx < span.location || uint(idx) >= run_end {
				return .Native
			}
			if !push(&ns.starts_buf, uint(idx)) {
				return .Out_Of_Memory
			}
		}
		slice.sort(ns.starts_buf[:])
		unique_count := 0
		for k in 0 ..< len(ns.starts_buf) {
			if unique_count > 0 && ns.starts_buf[unique_count - 1] == ns.starts_buf[k] {
				continue
			}
			ns.starts_buf[unique_count] = ns.starts_buf[k]
			unique_count += 1
		}
		starts := ns.starts_buf[:unique_count]

		for g in 0 ..< count {
			c_start := uint(ns.index_buf[g])
			c_end := run_end
			if at := count_le(starts, c_start); at < len(starts) {
				c_end = starts[at]
			}
			abs_from_off, ok_a := long_text_absolute(base_off, Long_Offset{0, c_start})
			abs_to_off, ok_b := long_text_absolute(base_off, Long_Offset{0, c_end})
			if !ok_a || !ok_b {
				return .Overflow
			}
			d_from, df_ok := unit_to_disp_exact(sp, int(abs_from_off.units))
			d_to, dt_ok := unit_to_disp_exact(sp, int(abs_to_off.units))
			if !df_ok || !dt_ok || d_to <= d_from {
				return .Native
			}
			pt := ns.point_buf[g]
			adv := ns.size_buf[g]
			px, px_ok := finite_f32(f64(pt.x))
			py, py_ok := finite_f32(f64(pt.y))
			ax, ax_ok := finite_f32(f64(adv.width))
			ay, ay_ok := finite_f32(f64(adv.height))
			if !px_ok || !py_ok || !ax_ok || !ay_ok {
				return .Native
			}
			sg := Slice_Glyph {
				id      = ns.glyph_buf[g],
				face    = face_id,
				ps_hash = ps_h,
				pt_size = pt_sz,
				from    = d_from,
				to      = d_to,
				x       = px,
				y       = py,
				adv_x   = ax,
				adv_y   = ay,
				rtl     = rtl,
				run     = u32(ri),
			}
			if !push(&out.glyphs, sg) {
				return .Out_Of_Memory
			}
		}
	}

	if want_stops {
		lo := count_less(admitted_disp, stop_disp.from)
		if !out.has_rtl && u16_len > 256 {
			// O(N) bulk stop extraction for large pure-LTR lines: avoids
			// CoreText's O(N) per-call CTLineGetOffsetForStringIndex scan.
			gi := 0
			gn := len(out.glyphs)
			for k := lo; k < len(admitted_disp) && admitted_disp[k] <= stop_disp.to; k += 1 {
				d := admitted_disp[k]
				for gi < gn && out.glyphs[gi].to <= d {
					gi += 1
				}
				x := out.width
				if gi < gn {
					g := out.glyphs[gi]
					if d <= g.from {
						x = g.x
					} else {
						// Interior stop inside a multi-scalar ligature cluster.
						u_from := disp_to_unit(sp, g.from)
						u_to := disp_to_unit(sp, g.to)
						u_cur := admitted_units[k]
						if u_to > u_from {
							frac := f64(u_cur - u_from) / f64(u_to - u_from)
							x = f32(f64(g.x) + f64(g.adv_x) * frac)
						} else {
							x = g.x
						}
					}
				} else if gn > 0 {
					last_g := out.glyphs[gn - 1]
					x = last_g.x + last_g.adv_x
				}
				if !finite32(x) {
					return .Native
				}
				if !push(&out.stops, Row_Stop{d, x, x, false}) {
					return .Out_Of_Memory
				}
			}
		} else {
			for k := lo; k < len(admitted_disp) && admitted_disp[k] <= stop_disp.to; k += 1 {
				rel, rok := long_text_relative(base_off, Long_Offset{admitted_disp[k], admitted_units[k]})
				if !rok || rel.units > u16_len {
					return .Native
				}
				secondary: CG.Float
				primary := CT.LineGetOffsetForStringIndex(CT.LineRef(line), CF.Index(rel.units), &secondary)
				p32, p_ok := finite_f32(f64(primary))
				s32, s_ok := finite_f32(f64(secondary))
				if !p_ok || !s_ok {
					return .Native
				}
				if !push(&out.stops, Row_Stop{admitted_disp[k], p32, s32, abs(s32 - p32) > 1e-4}) {
					return .Out_Of_Memory
				}
			}
		}
	}
	return .None
}

// ---------------------------------------------------------------------------
// Halo selection and seam verification

@(private)
halo_expand_left :: proc(admitted_prep: []uint, cut_idx: int, min_idx: int, halo_bytes: uint) -> int {
	if cut_idx <= min_idx || halo_bytes == 0 {
		return cut_idx
	}
	target := sub_sat(admitted_prep[cut_idx], halo_bytes)
	lo := count_less(admitted_prep[min_idx:cut_idx + 1], target) + min_idx
	if lo < min_idx {
		lo = min_idx
	}
	if lo >= cut_idx && cut_idx > min_idx {
		lo = cut_idx - 1
	}
	return lo
}

@(private)
halo_expand_right :: proc(admitted_prep: []uint, cut_idx: int, max_idx: int, halo_bytes: uint) -> int {
	if cut_idx >= max_idx || halo_bytes == 0 {
		return cut_idx
	}
	limit := add_sat(admitted_prep[cut_idx], halo_bytes)
	hi := count_le(admitted_prep[cut_idx:max_idx + 1], limit) - 1 + cut_idx
	if hi > max_idx {
		hi = max_idx
	}
	if hi <= cut_idx && cut_idx < max_idx {
		hi = cut_idx + 1
	}
	return hi
}

// slice_crossing_cluster_start returns the start of any glyph cluster strictly
// spanning across `disp` (e.g., an ffi or 3-em-dash ligature).
@(private)
slice_crossing_cluster_start :: proc(s: ^Shaped_Slice, disp: uint) -> (uint, bool) {
	found := false
	best := disp
	for g in s.glyphs {
		if g.from < disp && disp < g.to {
			if !found || g.from < best {
				best = g.from
				found = true
			}
		}
	}
	return best, found
}

// slice_cluster_start_near finds a complete glyph cluster start in `s` at or
// before `target` (staying strictly below `upper`), so a neighbor's left halo
// stays in phase with greedy left-to-right ligatures (such as SFNS 3-em-dash).
@(private)
slice_cluster_start_near :: proc(s: ^Shaped_Slice, target, upper: uint) -> (uint, bool) {
	best_le := uint(0)
	has_le := false
	best_gt := upper
	has_gt := false
	for g in s.glyphs {
		if g.from >= upper {
			continue
		}
		if g.from <= target {
			if !has_le || g.from > best_le {
				best_le = g.from
				has_le = true
			}
		} else {
			if !has_gt || g.from < best_gt {
				best_gt = g.from
				has_gt = true
			}
		}
	}
	if has_le {
		return best_le, true
	}
	if has_gt {
		return best_gt, true
	}
	return 0, false
}

// seam_check_slices compares two shaped slices on complete clusters touching
// `seam_disp`. Returns:
// - ok = true when no cluster crosses `seam_disp` and both sides agree on
//   spans, fonts, glyph IDs, advances, relative pens and direction.
// - crossing_from > 0 when a glyph cluster spans across `seam_disp` (so the
//   caller should move the cut leftward to `crossing_from`).
@(private)
seam_check_slices :: proc(
	left, right: ^Shaped_Slice,
	seam_disp: uint,
	a: A,
) -> (
	ok: bool,
	crossing_from: uint,
	alloc_err: bool,
) {
	// Reject any glyph whose cluster crosses seam_disp in either slice.
	for g in left.glyphs {
		if g.from < seam_disp && seam_disp < g.to {
			return false, g.from, false
		}
	}
	for g in right.glyphs {
		if g.from < seam_disp && seam_disp < g.to {
			return false, g.from, false
		}
	}

	// Collect glyphs belonging to the nearest cluster immediately before seam_disp
	// and immediately at/after seam_disp in each slice.
	prev_from := uint(0)
	has_prev := false
	next_to := max(uint)
	has_next := false
	for g in left.glyphs {
		if g.to == seam_disp {
			if !has_prev || g.from < prev_from {
				prev_from = g.from
				has_prev = true
			}
		} else if g.from == seam_disp {
			if !has_next || g.to > next_to {
				next_to = g.to
				has_next = true
			}
		}
	}
	for g in right.glyphs {
		if g.to == seam_disp {
			if !has_prev || g.from < prev_from {
				prev_from = g.from
				has_prev = true
			}
		} else if g.from == seam_disp {
			if !has_next || g.to > next_to {
				next_to = g.to
				has_next = true
			}
		}
	}
	if !has_prev && !has_next {
		return true, 0, false
	}
	check_from := prev_from if has_prev else seam_disp
	check_to := next_to if has_next else seam_disp

	lg, e1 := make([dynamic]Slice_Glyph, 0, 8, a)
	if e1 != nil {
		return false, 0, true
	}
	defer delete(lg)
	rg, e2 := make([dynamic]Slice_Glyph, 0, 8, a)
	if e2 != nil {
		return false, 0, true
	}
	defer delete(rg)

	for g in left.glyphs {
		if g.from >= check_from && g.to <= check_to {
			if !push(&lg, g) {
				return false, 0, true
			}
		}
	}
	for g in right.glyphs {
		if g.from >= check_from && g.to <= check_to {
			if !push(&rg, g) {
				return false, 0, true
			}
		}
	}
	if len(lg) != len(rg) {
		return false, prev_from if has_prev else 0, false
	}
	if len(lg) == 0 {
		return true, 0, false
	}
	base_lx := lg[0].x
	base_rx := rg[0].x
	for i in 0 ..< len(lg) {
		p, q := lg[i], rg[i]
		if p.from != q.from || p.to != q.to || p.id != q.id || p.rtl != q.rtl {
			return false, prev_from if has_prev else 0, false
		}
		if p.ps_hash != q.ps_hash || p.pt_size != q.pt_size {
			return false, prev_from if has_prev else 0, false
		}
		if abs(p.adv_x - q.adv_x) > 0.01 || abs(p.adv_y - q.adv_y) > 0.01 {
			return false, prev_from if has_prev else 0, false
		}
		if abs((p.x - base_lx) - (q.x - base_rx)) > 0.01 || abs(p.y - q.y) > 0.01 {
			return false, prev_from if has_prev else 0, false
		}
	}
	return true, 0, false
}

// core_metrics_from_slice extracts the logical advance, ink bounds and vertical
// metrics of the owned subrange [core_disp_from, core_disp_to) from a shaped slice.
@(private)
core_metrics_from_slice :: proc(
	s: ^Shaped_Slice,
	core_disp_from, core_disp_to: uint,
) -> (
	advance: f64,
	ink_left, ink_right: f64,
) {
	first := true
	min_x := f64(0)
	max_x := f64(0)
	origin_x := f64(0)
	for g in s.glyphs {
		if g.from >= core_disp_from && g.from < core_disp_to {
			advance += f64(g.adv_x)
			g0 := min(f64(g.x), f64(g.x) + f64(g.adv_x))
			g1 := max(f64(g.x), f64(g.x) + f64(g.adv_x))
			if first {
				origin_x = g0
				min_x = g0
				max_x = g1
				first = false
			} else {
				min_x = min(min_x, g0)
				max_x = max(max_x, g1)
			}
		}
	}
	if first {
		return 0, 0, 0
	}
	return advance, min_x - origin_x, max_x - origin_x
}

// ---------------------------------------------------------------------------
// Cold index construction

// build_long_index builds an immutable Long_Seg_Index for one long segment.
// Streams bounded cores with seam verification at two halo sizes and computes
// compact wrapped or unwrapped row metadata without retaining off-screen glyphs.
@(private)
build_long_index :: proc(
	b: ^Builder,
	sp: ^Seg_Prep,
	seg_range: R,
	text_seg: string,
	text_hash: u64,
	runs: []Text_Run,
	run_ends: []uint,
	fragments: []Size_Range,
	sized: bool,
	limits: Long_Limits,
	cf_base: Cf_Ledger,
) -> (
	idx: ^Long_Seg_Index,
	err: Error,
) {
	w := b.w
	a := b.a
	w.long_stats.cold_index_builds += 1

	admitted_disp, admitted_prep, admitted_units, lat_err := build_admitted_lattice(sp, a)
	if lat_err != .None {
		return nil, lat_err
	}
	defer {
		if idx == nil {
			free_slice(admitted_disp, a)
			free_slice(admitted_prep, a)
			free_slice(admitted_units, a)
		}
	}

	bidi, bidi_err := bidi_resolve_paragraph(sp.expanded.text, a)
	if bidi_err != .None {
		return nil, bidi_err
	}
	defer {
		if idx == nil {
			bidi_paragraph_destroy(&bidi, a)
		}
	}

	total_disp := uint(len(sp.expanded.text))
	total_prep := uint(len(sp.prepared))
	total_units := uint(sp.ns.total16)

	// Partition into cores aligned to admitted cuts and bidi run boundaries.
	// Step 1: initial candidate cuts using verified LongText.finish.
	Core_Cut :: struct {
		start_idx:  int, // index in admitted_*
		end_idx:    int,
		halo_left:  uint,
		halo_right: uint,
		bidi_level: u8,
		bidi_min:   int, // min admitted idx of enclosing bidi run
		bidi_max:   int, // max admitted idx of enclosing bidi run
	}
	cuts, cuts_err := make([dynamic]Core_Cut, 0, int(total_prep / max(limits.target_payload, 1)) + 4, a)
	if cuts_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(cuts)

	base_halo := w.long_cfg.halo_override if w.long_cfg.halo_override > 0 else LONG_HALO_INITIAL
	if base_halo * 2 >= limits.max_request_bytes {
		base_halo = limits.max_request_bytes / 4
	}

	for br in bidi.runs {
		b_start := count_less(admitted_disp, br.from)
		b_end := count_le(admitted_disp, br.to) - 1
		if b_start < 0 {
			b_start = 0
		}
		if b_end >= len(admitted_disp) {
			b_end = len(admitted_disp) - 1
		}
		if b_end <= b_start {
			continue
		}
		cur := b_start
		run_prep_end := admitted_prep[b_end]
		for cur < b_end {
			cur_prep := admitted_prep[cur]
			cap := limits.target_payload
			next_prep := long_text_finish(admitted_prep[b_start:b_end + 1], cap, cur_prep, run_prep_end)
			next_idx := count_le(admitted_prep[b_start:b_end + 1], next_prep) - 1 + b_start
			if next_idx <= cur {
				// Single cluster exceeds target_payload: check hard request ceiling.
				cand_idx := cur + 1
				cand_prep_len := admitted_prep[cand_idx] - cur_prep
				cand_u16_len := admitted_units[cand_idx] - admitted_units[cur]
				if cand_prep_len > limits.max_request_bytes || cand_u16_len > limits.max_request_units {
					src_from := seg_range.from + source(sp.expanded, admitted_disp[cur])
					src_to := seg_range.from + source(sp.expanded, admitted_disp[cand_idx])
					w.long_stats.oversized_range = R{src_from, src_to}
					return nil, .Oversized_Cluster
				}
				next_idx = cand_idx
			}
			if w.long_cfg.record_cuts {
				lim := min(run_prep_end, add_sat(cur_prep, cap))
				_ = push(&w.long_cuts, Long_Cut_Decision{
					start          = cur_prep,
					limit          = lim,
					end            = admitted_prep[next_idx],
					cap            = cap,
					halo_left      = base_halo,
					halo_right     = base_halo,
					source_from    = seg_range.from + source(sp.expanded, admitted_disp[cur]),
					source_to      = seg_range.from + source(sp.expanded, admitted_disp[next_idx]),
					prepared_bytes = admitted_prep[next_idx] - cur_prep,
					prepared_units = admitted_units[next_idx] - admitted_units[cur],
				})
			}
			if !push(&cuts, Core_Cut{
				start_idx  = cur,
				end_idx    = next_idx,
				halo_left  = base_halo,
				halo_right = base_halo,
				bidi_level = br.level,
				bidi_min   = b_start,
				bidi_max   = b_end,
			}) {
				return nil, .Out_Of_Memory
			}
			cur = next_idx
		}
	}

	// Step 2: Stream cores, shape each with bounded halo, verify every internal
	// seam at two halo sizes (moving cuts leftward across crossing clusters),
	// and accumulate compact numeric metrics.
	prev_slice, cur_slice, probe_slice: Shaped_Slice
	shaped_slice_init(&prev_slice, a)
	shaped_slice_init(&cur_slice, a)
	shaped_slice_init(&probe_slice, a)
	defer {
		shaped_slice_destroy(&prev_slice)
		shaped_slice_destroy(&cur_slice)
		shaped_slice_destroy(&probe_slice)
	}

	cores, cores_err := make([dynamic]Long_Core_Meta, 0, len(cuts), a)
	if cores_err != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(cores)

	cum_x := f64(0)
	seg_ascent := f32(0)
	seg_descent := f32(0)
	seg_leading := f32(0)
	seg_has_rtl := bidi.has_rtl
	has_prev := false

	ci := 0
	for ci < len(cuts) {
		c := &cuts[ci]
		forced := i32(-1)
		if bidi.has_rtl || bidi.base_level != 0 {
			forced = i32(1) if (c.bidi_level & 1) != 0 else i32(0)
		}

		// If the previous verified slice (same bidi run) has a glyph cluster
		// crossing c.start_idx (e.g. a ligature like "ffi" or SFNS "———"),
		// shift the cut leftward to that cluster's start before shaping core ci!
		if has_prev && ci > 0 && cuts[ci - 1].bidi_min == c.bidi_min && cuts[ci - 1].bidi_level == c.bidi_level {
			prev_c := &cuts[ci - 1]
			seam_disp := admitted_disp[c.start_idx]
			if cross_from, crossed := slice_crossing_cluster_start(&prev_slice, seam_disp); crossed {
				shifted := count_le(admitted_disp[prev_c.start_idx:c.start_idx], cross_from) - 1 + prev_c.start_idx
				if shifted > prev_c.start_idx && shifted < c.start_idx &&
				   admitted_prep[c.end_idx] - admitted_prep[shifted] <= limits.max_request_bytes &&
				   admitted_units[c.end_idx] - admitted_units[shifted] <= limits.max_request_units {
					prev_c.end_idx = shifted
					c.start_idx = shifted
					prev_adv, prev_il, prev_ir := core_metrics_from_slice(&prev_slice, admitted_disp[prev_c.start_idx], admitted_disp[shifted])
					prev_meta := &cores[len(cores) - 1]
					prev_meta.disp_to = admitted_disp[shifted]
					prev_meta.prep_to = admitted_prep[shifted]
					prev_meta.unit_to = admitted_units[shifted]
					prev_meta.x_to = prev_meta.x_from + prev_adv
					prev_meta.ink_left = prev_il
					prev_meta.ink_right = prev_ir
					cum_x = prev_meta.x_to
				}
			}
		}

		// Compute bounded extended window fitting inside limits.max_request_bytes/units.
		// Snap ext_lo to a cluster start of prev_slice (when same bidi run) so
		// periodic left-to-right ligatures stay in phase across the seam.
		hl := c.halo_left
		hr := c.halo_right
		ext_lo := halo_expand_left(admitted_prep, c.start_idx, c.bidi_min, hl)
		if has_prev && ci > 0 && cuts[ci - 1].bidi_min == c.bidi_min && cuts[ci - 1].bidi_level == c.bidi_level {
			if aligned_disp, ok_al := slice_cluster_start_near(&prev_slice, admitted_disp[ext_lo], admitted_disp[c.start_idx]); ok_al {
				al_idx := count_le(admitted_disp[c.bidi_min:c.start_idx], aligned_disp) - 1 + c.bidi_min
				if al_idx >= c.bidi_min && al_idx < c.start_idx && admitted_disp[al_idx] == aligned_disp {
					ext_lo = al_idx
					c.halo_left = admitted_prep[c.start_idx] - admitted_prep[ext_lo]
					hl = c.halo_left
				}
			}
		}
		ext_hi := halo_expand_right(admitted_prep, c.end_idx, c.bidi_max, hr)
		// Clamp halos to stay within hard ceiling.
		for admitted_prep[ext_hi] - admitted_prep[ext_lo] > limits.max_request_bytes ||
		    admitted_units[ext_hi] - admitted_units[ext_lo] > limits.max_request_units {
			if ext_lo < c.start_idx {
				ext_lo += 1
			} else if ext_hi > c.end_idx {
				ext_hi -= 1
			} else {
				return nil, .Oversized_Cluster
			}
		}

		serr := shape_slice_bounded(
			w, sp, runs, run_ends, fragments,
			R{admitted_disp[ext_lo], admitted_disp[ext_hi]},
			R{admitted_prep[ext_lo], admitted_prep[ext_hi]},
			R{admitted_units[ext_lo], admitted_units[ext_hi]},
			forced, false, false, {}, admitted_disp, admitted_units, limits, cf_base, &cur_slice,
		)
		if serr != .None {
			return nil, serr
		}

		// Verify seam with previous core when both belong to the same bidi run.
		if has_prev && ci > 0 && cuts[ci - 1].bidi_min == c.bidi_min && cuts[ci - 1].bidi_level == c.bidi_level {
			seam_idx := c.start_idx
			seam_disp := admitted_disp[seam_idx]
			agreed, crossing_from, aerr := seam_check_slices(&prev_slice, &cur_slice, seam_disp, a)
			if aerr {
				return nil, .Out_Of_Memory
			}

			// Verify agreement at a second larger halo size (within hard ceiling).
			if agreed {
				h2 := LONG_HALO_STAGES[0] if hl < LONG_HALO_STAGES[0] else min(max(hl * 4, LONG_HALO_STAGES[1]), LONG_HALO_STAGES[2])
				if h2 * 2 > limits.max_request_bytes {
					h2 = limits.max_request_bytes / 2
				}
				if h2 > hl && c.bidi_max > c.bidi_min {
					p_lo := halo_expand_left(admitted_prep, seam_idx, c.bidi_min, h2)
					if aligned_p, ok_p := slice_cluster_start_near(&prev_slice, admitted_disp[p_lo], seam_disp); ok_p {
						al_idx := count_le(admitted_disp[c.bidi_min:seam_idx], aligned_p) - 1 + c.bidi_min
						if al_idx >= c.bidi_min && al_idx < seam_idx && admitted_disp[al_idx] == aligned_p {
							p_lo = al_idx
						}
					}
					p_hi := halo_expand_right(admitted_prep, seam_idx, c.bidi_max, h2)
					for admitted_prep[p_hi] - admitted_prep[p_lo] > limits.max_request_bytes ||
					    admitted_units[p_hi] - admitted_units[p_lo] > limits.max_request_units {
						if p_lo < seam_idx {
							p_lo += 1
						} else if p_hi > seam_idx {
							p_hi -= 1
						} else {
							break
						}
					}
					if p_lo < seam_idx && p_hi > seam_idx {
						w.long_stats.seam_probes += 1
						perr := shape_slice_bounded(
							w, sp, runs, run_ends, fragments,
							R{admitted_disp[p_lo], admitted_disp[p_hi]},
							R{admitted_prep[p_lo], admitted_prep[p_hi]},
							R{admitted_units[p_lo], admitted_units[p_hi]},
							forced, false, false, {}, admitted_disp, admitted_units, limits, cf_base, &probe_slice,
						)
						if perr != .None {
							return nil, perr
						}
						ok_l, cross_l, aerr_l := seam_check_slices(&prev_slice, &probe_slice, seam_disp, a)
						if aerr_l {
							return nil, .Out_Of_Memory
						}
						ok_r, cross_r, aerr_r := seam_check_slices(&probe_slice, &cur_slice, seam_disp, a)
						if aerr_r {
							return nil, .Out_Of_Memory
						}
						if !ok_l || !ok_r {
							agreed = false
							if cross_l > 0 {
								crossing_from = cross_l
							} else if cross_r > 0 {
								crossing_from = cross_r
							}
						}
					}
				}
			}

			if !agreed {
				// Bounded seam probe recovery: shift cut leftward before crossing
				// cluster or enlarge halo up to LONG_MAX_PROBES_PER_SEAM.
				resolved := false
				prev_c := &cuts[ci - 1]
				cand_seam := seam_idx
				stage_halo := hl
				for probe in 0 ..< LONG_MAX_PROBES_PER_SEAM {
					w.long_stats.seam_probes += 1
					if crossing_from > 0 && crossing_from < admitted_disp[cand_seam] {
						shifted := count_le(admitted_disp[prev_c.start_idx:cand_seam], crossing_from) - 1 + prev_c.start_idx
						if shifted > prev_c.start_idx && shifted < cand_seam {
							cand_seam = shifted
						} else if cand_seam > prev_c.start_idx + 1 {
							cand_seam -= 1
						}
					} else if stage_halo < LONG_HALO_STAGES[2] {
						if stage_halo < LONG_HALO_STAGES[0] {
							stage_halo = LONG_HALO_STAGES[0]
						} else if stage_halo < LONG_HALO_STAGES[1] {
							stage_halo = LONG_HALO_STAGES[1]
						} else {
							stage_halo = LONG_HALO_STAGES[2]
						}
						if stage_halo * 2 > limits.max_request_bytes {
							stage_halo = limits.max_request_bytes / 2
						}
					} else if cand_seam > prev_c.start_idx + 1 {
						cand_seam -= 1
					} else {
						break
					}

					// Check that shifted right core still fits in max_request_bytes.
					if admitted_prep[c.end_idx] - admitted_prep[cand_seam] > limits.max_request_bytes ||
					   admitted_units[c.end_idx] - admitted_units[cand_seam] > limits.max_request_units {
						break
					}
					l_lo := halo_expand_left(admitted_prep, prev_c.start_idx, prev_c.bidi_min, stage_halo)
					l_hi := halo_expand_right(admitted_prep, cand_seam, prev_c.bidi_max, stage_halo)
					r_lo := halo_expand_left(admitted_prep, cand_seam, c.bidi_min, stage_halo)
					r_hi := halo_expand_right(admitted_prep, c.end_idx, c.bidi_max, stage_halo)
					for admitted_prep[l_hi] - admitted_prep[l_lo] > limits.max_request_bytes ||
					    admitted_units[l_hi] - admitted_units[l_lo] > limits.max_request_units {
						if l_lo < prev_c.start_idx {
							l_lo += 1
						} else if l_hi > cand_seam {
							l_hi -= 1
						} else {
							break
						}
					}
					for admitted_prep[r_hi] - admitted_prep[r_lo] > limits.max_request_bytes ||
					    admitted_units[r_hi] - admitted_units[r_lo] > limits.max_request_units {
						if r_lo < cand_seam {
							r_lo += 1
						} else if r_hi > c.end_idx {
							r_hi -= 1
						} else {
							break
						}
					}
					if err1 := shape_slice_bounded(
						w, sp, runs, run_ends, fragments,
						R{admitted_disp[l_lo], admitted_disp[l_hi]},
						R{admitted_prep[l_lo], admitted_prep[l_hi]},
						R{admitted_units[l_lo], admitted_units[l_hi]},
						forced, false, false, {}, admitted_disp, admitted_units, limits, cf_base, &prev_slice,
					); err1 != .None {
						return nil, err1
					}
					if err2 := shape_slice_bounded(
						w, sp, runs, run_ends, fragments,
						R{admitted_disp[r_lo], admitted_disp[r_hi]},
						R{admitted_prep[r_lo], admitted_prep[r_hi]},
						R{admitted_units[r_lo], admitted_units[r_hi]},
						forced, false, false, {}, admitted_disp, admitted_units, limits, cf_base, &cur_slice,
					); err2 != .None {
						return nil, err2
					}
					ok_p, cross_p, aerr_p := seam_check_slices(&prev_slice, &cur_slice, admitted_disp[cand_seam], a)
					if aerr_p {
						return nil, .Out_Of_Memory
					}
					crossing_from = cross_p
					if ok_p {
						// Commit shifted cut and update previous core metrics.
						prev_c.end_idx = cand_seam
						prev_c.halo_right = stage_halo
						c.start_idx = cand_seam
						c.halo_left = stage_halo
						prev_adv, prev_il, prev_ir := core_metrics_from_slice(&prev_slice, admitted_disp[prev_c.start_idx], admitted_disp[cand_seam])
						prev_meta := &cores[len(cores) - 1]
						prev_meta.disp_to = admitted_disp[cand_seam]
						prev_meta.prep_to = admitted_prep[cand_seam]
						prev_meta.unit_to = admitted_units[cand_seam]
						prev_meta.halo_right = stage_halo
						prev_meta.x_to = prev_meta.x_from + prev_adv
						prev_meta.ink_left = prev_il
						prev_meta.ink_right = prev_ir
						cum_x = prev_meta.x_to
						resolved = true
						break
					}
					_ = probe
				}
				if !resolved {
					// Try coalescing prev_c and c into one single containing request within hard ceiling.
					comb_prep := admitted_prep[c.end_idx] - admitted_prep[prev_c.start_idx]
					comb_units := admitted_units[c.end_idx] - admitted_units[prev_c.start_idx]
					if comb_prep <= limits.max_request_bytes && comb_units <= limits.max_request_units {
						prev_c.end_idx = c.end_idx
						prev_c.halo_right = c.halo_right
						l_lo := halo_expand_left(admitted_prep, prev_c.start_idx, prev_c.bidi_min, prev_c.halo_left)
						l_hi := halo_expand_right(admitted_prep, prev_c.end_idx, prev_c.bidi_max, prev_c.halo_right)
						for admitted_prep[l_hi] - admitted_prep[l_lo] > limits.max_request_bytes ||
						    admitted_units[l_hi] - admitted_units[l_lo] > limits.max_request_units {
							if l_lo < prev_c.start_idx {
								l_lo += 1
							} else if l_hi > prev_c.end_idx {
								l_hi -= 1
							} else {
								break
							}
						}
						if cerr := shape_slice_bounded(
							w, sp, runs, run_ends, fragments,
							R{admitted_disp[l_lo], admitted_disp[l_hi]},
							R{admitted_prep[l_lo], admitted_prep[l_hi]},
							R{admitted_units[l_lo], admitted_units[l_hi]},
							forced, false, false, {}, admitted_disp, admitted_units, limits, cf_base, &prev_slice,
						); cerr != .None {
							return nil, cerr
						}
						comb_adv, comb_il, comb_ir := core_metrics_from_slice(&prev_slice, admitted_disp[prev_c.start_idx], admitted_disp[prev_c.end_idx])
						prev_meta := &cores[len(cores) - 1]
						prev_meta.disp_to = admitted_disp[prev_c.end_idx]
						prev_meta.prep_to = admitted_prep[prev_c.end_idx]
						prev_meta.unit_to = admitted_units[prev_c.end_idx]
						prev_meta.halo_right = prev_c.halo_right
						prev_meta.x_to = prev_meta.x_from + comb_adv
						prev_meta.ink_left = comb_il
						prev_meta.ink_right = comb_ir
						prev_meta.ascent = max(prev_meta.ascent, prev_slice.ascent)
						prev_meta.descent = max(prev_meta.descent, prev_slice.descent)
						prev_meta.leading = max(prev_meta.leading, prev_slice.leading)
						cum_x = prev_meta.x_to
						ordered_remove(&cuts, ci)
						continue
					}
					return nil, .Unsupported_Layout
				}
			}
		}

		adv, il, ir := core_metrics_from_slice(&cur_slice, admitted_disp[c.start_idx], admitted_disp[c.end_idx])
		seg_ascent = max(seg_ascent, cur_slice.ascent)
		seg_descent = max(seg_descent, cur_slice.descent)
		seg_leading = max(seg_leading, cur_slice.leading)
		if cur_slice.has_rtl {
			seg_has_rtl = true
		}
		meta := Long_Core_Meta {
			disp_from  = admitted_disp[c.start_idx],
			disp_to    = admitted_disp[c.end_idx],
			prep_from  = admitted_prep[c.start_idx],
			prep_to    = admitted_prep[c.end_idx],
			unit_from  = admitted_units[c.start_idx],
			unit_to    = admitted_units[c.end_idx],
			halo_left  = c.halo_left,
			halo_right = c.halo_right,
			x_from     = cum_x,
			x_to       = cum_x + adv,
			ink_left   = il,
			ink_right  = ir,
			ascent     = cur_slice.ascent,
			descent    = cur_slice.descent,
			leading    = cur_slice.leading,
			bidi_level = c.bidi_level,
			has_rtl    = cur_slice.has_rtl,
		}
		if !push(&cores, meta) {
			return nil, .Out_Of_Memory
		}
		cum_x = meta.x_to
		prev_slice, cur_slice = cur_slice, prev_slice
		has_prev = true
		ci += 1
	}

	// Verify adjacency and terminal coverage across finalized cores.
	if len(cores) == 0 || cores[0].disp_from != 0 || cores[len(cores) - 1].disp_to != total_disp {
		return nil, .Native
	}
	for i in 1 ..< len(cores) {
		if cores[i].disp_from != cores[i - 1].disp_to || cores[i].prep_from != cores[i - 1].prep_to {
			return nil, .Native
		}
	}

	// Step 3: Build compact row metadata (wrapped or unwrapped).
	rows_out, total_h, widest_vis, rows_err := build_long_rows(
		b, sp, runs, run_ends, fragments, sized, bidi, admitted_disp, admitted_prep, admitted_units,
		cores[:], cum_x, seg_has_rtl, limits, cf_base,
	)
	if rows_err != .None {
		return nil, rows_err
	}
	defer {
		if idx == nil {
			free_slice(rows_out, a)
		}
	}

	// Clone identity copies and finalize immutable index.
	res, new_err := new(Long_Seg_Index, a)
	if new_err != nil {
		return nil, .Out_Of_Memory
	}
	text_clone, tc_err := strings.clone(text_seg, a)
	if tc_err != nil {
		free(res, a)
		return nil, .Out_Of_Memory
	}
	fam_clone, fc_err := strings.clone(w.fonts.family, a)
	if fc_err != nil {
		delete(text_clone, a)
		free(res, a)
		return nil, .Out_Of_Memory
	}
	runs_clone, rc_ok := clone_slice(runs, a)
	frags_clone, fr_ok := clone_slice(fragments, a)
	cores_exact, co_ok := exact_copy(cores[:], a)
	if !rc_ok || !fr_ok || !co_ok {
		free_slice(runs_clone, a)
		free_slice(frags_clone, a)
		free_slice(cores_exact, a)
		delete(fam_clone, a)
		delete(text_clone, a)
		free(res, a)
		return nil, .Out_Of_Memory
	}

	res^ = Long_Seg_Index {
		refs              = 1,
		allocator         = a,
		doc_version       = b.data.revision,
		fold_version      = b.options.inputs.fold_version,
		font_key          = b.options.inputs.font_key,
		seg_range         = seg_range,
		text_hash         = text_hash,
		text_copy         = text_clone,
		runs_copy         = runs_clone,
		frags_copy        = frags_clone,
		font_spec         = b.options.font,
		family_copy       = fam_clone,
		wrap              = b.wrap,
		wrap_width        = b.options.inputs.wrap_width,
		base_width        = b.width,
		align             = b.align,
		sized             = sized,
		cfg_force_long    = w.long_cfg.force_long,
		cfg_max_req_bytes = w.long_cfg.max_request_bytes,
		cfg_max_req_units = w.long_cfg.max_request_units,
		cfg_target_pay    = w.long_cfg.target_payload,
		cfg_halo_override = w.long_cfg.halo_override,
		has_controls      = sp.has_controls,
		total_disp        = total_disp,
		total_prep        = total_prep,
		total_units       = total_units,
		bidi              = bidi,
		admitted_disp     = admitted_disp,
		admitted_prep     = admitted_prep,
		admitted_units    = admitted_units,
		cores             = cores_exact,
		rows              = rows_out,
		total_height      = total_h,
		total_width       = cum_x,
		widest_visible    = widest_vis,
		ascent            = seg_ascent,
		descent           = seg_descent,
		leading           = seg_leading,
		has_rtl           = seg_has_rtl,
	}
	idx = res
	return idx, .None
}

// ---------------------------------------------------------------------------
// Wrapped & unwrapped row break computation (compact numeric metadata only)

@(private)
build_long_rows :: proc(
	b: ^Builder,
	sp: ^Seg_Prep,
	runs: []Text_Run,
	run_ends: []uint,
	fragments: []Size_Range,
	sized: bool,
	bidi: Bidi_Paragraph,
	admitted_disp: []uint,
	admitted_prep: []uint,
	admitted_units: []uint,
	cores: []Long_Core_Meta,
	total_width: f64,
	seg_has_rtl: bool,
	limits: Long_Limits,
	cf_base: Cf_Ledger,
) -> (
	rows: []Long_Row_Meta,
	total_height: f64,
	widest_visible: f32,
	err: Error,
) {
	a := b.a
	total_disp := uint(len(sp.expanded.text))
	if !b.wrap {
		h := b.line_height
		if sized {
			h = fragment_row_height(fragments, 0, total_disp, b.size, b.line_height)
		}
		vis_w := f32(min(total_width, f64(max(f32))))
		out, ok := alloc_slice(Long_Row_Meta, 1, a)
		if !ok {
			return nil, 0, 0, .Out_Of_Memory
		}
		out[0] = Long_Row_Meta {
			disp_from     = 0,
			disp_to       = total_disp,
			y             = 0,
			height        = h,
			visible_width = vis_w,
			total_width   = total_width,
			has_rtl       = seg_has_rtl,
			wrap_index    = 0,
		}
		return out, f64(h), vis_w, .None
	}

	breaks, berr := make([dynamic]uint, 0, 64, a)
	if berr != nil {
		return nil, 0, 0, .Out_Of_Memory
	}
	defer delete(breaks)
	if !push(&breaks, 0) {
		return nil, 0, 0, .Out_Of_Memory
	}

	row_widths, rw_err := make([dynamic]f64, 0, 64, a)
	if rw_err != nil {
		return nil, 0, 0, .Out_Of_Memory
	}
	defer delete(row_widths)

	if sized {
		// Sized wrap: stream logical cluster advances across cores using the
		// exact wrap_breaks whitespace-hanging state machine.
		serr := compute_long_sized_breaks(
			b, sp, runs, run_ends, fragments, admitted_disp, admitted_prep, admitted_units,
			cores, limits, cf_base, &breaks, &row_widths,
		)
		if serr != .None {
			return nil, 0, 0, serr
		}
	} else {
		// Unsized wrap: bounded sliding-window CTTypesetterSuggestLineBreak
		// capped below CoreText's quadratic >2048-unit cliff, with provisional
		// right-edge lookahead and cross-core continuation for huge rows.
		uerr := compute_long_unsized_breaks(
			b, sp, runs, run_ends, fragments, bidi, admitted_disp, admitted_prep, admitted_units,
			cores, limits, cf_base, &breaks, &row_widths,
		)
		if uerr != .None {
			return nil, 0, 0, uerr
		}
	}

	// Justify total-fit solver if eligible and segment is manageable for word solver.
	is_justify := b.align == .Justify && b.wrap && !seg_has_rtl
	fit_rows: []Total_Fit_Row
	defer free_slice(fit_rows, a)
	if is_justify {
		fit_candidate, fit_ok, ferr := try_long_total_fit(
			b, sp, runs, run_ends, fragments, admitted_disp, admitted_prep, admitted_units,
			cores, limits, cf_base,
		)
		if ferr != .None {
			return nil, 0, 0, ferr
		}
		if fit_ok {
			fit_rows = fit_candidate
			clear(&breaks)
			clear(&row_widths)
			if !push(&breaks, 0) {
				return nil, 0, 0, .Out_Of_Memory
			}
			for fr in fit_rows {
				if !push(&breaks, fr.bytes.to) || !push(&row_widths, f64(b.width)) {
					return nil, 0, 0, .Out_Of_Memory
				}
			}
		}
	}

	row_count := len(breaks) - 1
	if row_count <= 0 {
		if !push(&breaks, total_disp) {
			return nil, 0, 0, .Out_Of_Memory
		}
		row_count = 1
	}
	out, ok := alloc_slice(Long_Row_Meta, row_count, a)
	if !ok {
		return nil, 0, 0, .Out_Of_Memory
	}
	y_acc := f64(0)
	widest := f32(0)
	for i in 0 ..< row_count {
		from, to := breaks[i], breaks[i + 1]
		h := b.line_height
		if sized {
			h = fragment_row_height(fragments, from, to, b.size, b.line_height)
		}
		rw := f64(b.width)
		if i < len(row_widths) {
			rw = row_widths[i]
		}
		vis := f32(min(rw, f64(max(f32))))
		if vis > widest {
			widest = vis
		}
		row_rtl := seg_has_rtl && bidi_range_has_rtl(bidi, from, to)
		meta := Long_Row_Meta {
			disp_from     = from,
			disp_to       = to,
			y             = y_acc,
			height        = h,
			visible_width = vis,
			total_width   = rw,
			has_rtl       = row_rtl,
			wrap_index    = u32(i),
		}
		if i < len(fit_rows) {
			meta.word_spacing = fit_rows[i].word_spacing
			meta.has_spacing = true
		}
		out[i] = meta
		y_acc += f64(h)
	}
	return out, y_acc, widest, .None
}

@(private)
bidi_range_has_rtl :: proc(bp: Bidi_Paragraph, from, to: uint) -> bool {
	if !bp.has_rtl {
		return false
	}
	lo, hi := 0, len(bp.runs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if bp.runs[mid].to <= from {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	for i := lo; i < len(bp.runs) && bp.runs[i].from < to; i += 1 {
		if (bp.runs[i].level & 1) != 0 {
			return true
		}
	}
	return false
}

// compute_long_unsized_breaks runs bounded CTTypesetterSuggestLineBreak over
// sliding windows capped at min(LONG_SUGGEST_WINDOW_BYTES, limits.max_request_bytes).
@(private)
compute_long_unsized_breaks :: proc(
	b: ^Builder,
	sp: ^Seg_Prep,
	runs: []Text_Run,
	run_ends: []uint,
	fragments: []Size_Range,
	bidi: Bidi_Paragraph,
	admitted_disp: []uint,
	admitted_prep: []uint,
	admitted_units: []uint,
	cores: []Long_Core_Meta,
	limits: Long_Limits,
	cf_base: Cf_Ledger,
	breaks: ^[dynamic]uint,
	row_widths: ^[dynamic]f64,
) -> Error {
	w := b.w
	total_prep := admitted_prep[len(admitted_prep) - 1]
	win_cap := min(LONG_SUGGEST_WINDOW_BYTES, limits.max_request_bytes)
	if win_cap < 16 {
		win_cap = limits.max_request_bytes
	}
	cur_idx := 0
	last_idx := len(admitted_disp) - 1

	outer: for cur_idx < last_idx {
		// Choose a bounded window starting at cur_idx.
		win_start_idx := cur_idx
		win_end_prep := long_text_finish(admitted_prep[win_start_idx:], win_cap, admitted_prep[win_start_idx], total_prep)
		win_end_idx := count_le(admitted_prep[win_start_idx:], win_end_prep) - 1 + win_start_idx
		if win_end_idx <= win_start_idx {
			win_end_idx = win_start_idx + 1
		}
		for admitted_prep[win_end_idx] - admitted_prep[win_start_idx] > limits.max_request_bytes ||
		    admitted_units[win_end_idx] - admitted_units[win_start_idx] > limits.max_request_units {
			if win_end_idx > win_start_idx + 1 {
				win_end_idx -= 1
			} else {
				return .Oversized_Cluster
			}
		}

		pool := NS.AutoreleasePool.alloc()->init()
		forced := i32(-1)
		if bidi.has_rtl || bidi.base_level != 0 {
			forced = i32(1) if (bidi.base_level & 1) != 0 else i32(0)
			// When the window has mixed bidi, let CoreText resolve runs inside
			// the suggestion window for exact parity with native_suggest_breaks.
			if bidi_range_has_rtl(bidi, admitted_disp[win_start_idx], admitted_disp[win_end_idx]) {
				forced = -1
			}
		}
		cf_str, mutable, ts, terr := create_bounded_typesetter(
			w, sp, runs, run_ends, fragments,
			R{admitted_disp[win_start_idx], admitted_disp[win_end_idx]},
			R{admitted_prep[win_start_idx], admitted_prep[win_end_idx]},
			R{admitted_units[win_start_idx], admitted_units[win_end_idx]},
			forced, limits, cf_base,
		)
		if terr != .None {
			pool->drain()
			return terr
		}

		win_u16 := admitted_units[win_end_idx] - admitted_units[win_start_idx]
		win_base_u16 := admitted_units[win_start_idx]
		// Margin to ensure right-edge lookahead is not truncated for break opportunities.
		lookahead_margin := min(uint(64), win_cap / 4)

		for cur_idx < win_end_idx {
			local_start := admitted_units[cur_idx] - win_base_u16
			w.seg.probe.suggest += 1
			raw_count := int(ct_typesetter_suggest(ts, CF.Index(local_start), CG.Float(b.width)))
			if raw_count < 1 {
				raw_count = 1
			}
			rem := int(win_u16 - local_start)
			clamped := min(raw_count, rem)
			target_u16 := admitted_units[cur_idx] + uint(clamped)
			next_idx := count_le(admitted_units[cur_idx:win_end_idx + 1], target_u16) - 1 + cur_idx
			if next_idx <= cur_idx {
				next_idx = cur_idx + 1
			}

			// Provisional right-edge check: if suggestion reached near the
			// truncated right edge of a non-terminal window, re-anchor window
			// at cur_idx (or expand / stream across cores if cur_idx == win_start_idx).
			near_edge := win_end_idx < last_idx && (next_idx == win_end_idx || admitted_prep[win_end_idx] - admitted_prep[next_idx] < lookahead_margin)
			if near_edge && cur_idx > win_start_idx {
				break // restart fresh window at cur_idx with full right context
			}
			if next_idx == win_end_idx && win_end_idx < last_idx && cur_idx == win_start_idx {
				// Single visual row spans beyond win_cap: expand to full ceiling or stream across cores.
				cf_release(ts)
				cf_release(mutable)
				cf_release(cf_str)
				pool->drain()
				row_end_idx, rw, xerr := compute_oversized_wrap_row(
					b, sp, runs, run_ends, fragments, admitted_disp, admitted_prep, admitted_units,
					cores, cur_idx, limits, cf_base,
				)
				if xerr != .None {
					return xerr
				}
				if !push(breaks, admitted_disp[row_end_idx]) || !push(row_widths, rw) {
					return .Out_Of_Memory
				}
				cur_idx = row_end_idx
				continue outer
			}

			if !push(breaks, admitted_disp[next_idx]) || !push(row_widths, f64(b.width)) {
				cf_release(ts)
				cf_release(mutable)
				cf_release(cf_str)
				pool->drain()
				return .Out_Of_Memory
			}
			cur_idx = next_idx
		}

		cf_release(ts)
		cf_release(mutable)
		cf_release(cf_str)
		pool->drain()
	}
	return .None
}

// compute_oversized_wrap_row handles a single visual row whose text exceeds
// LONG_SUGGEST_WINDOW_BYTES by streaming cumulative f64 core advances and the
// last legal line-break opportunity across cores.
@(private)
compute_oversized_wrap_row :: proc(
	b: ^Builder,
	sp: ^Seg_Prep,
	runs: []Text_Run,
	run_ends: []uint,
	fragments: []Size_Range,
	admitted_disp: []uint,
	admitted_prep: []uint,
	admitted_units: []uint,
	cores: []Long_Core_Meta,
	start_idx: int,
	limits: Long_Limits,
	cf_base: Cf_Ledger,
) -> (
	end_idx: int,
	row_w: f64,
	err: Error,
) {
	last_idx := len(admitted_disp) - 1
	total_prep := admitted_prep[last_idx]
	// First try up to full max_request_bytes if larger than suggest window.
	if limits.max_request_bytes > LONG_SUGGEST_WINDOW_BYTES {
		big_end_prep := long_text_finish(admitted_prep[start_idx:], limits.max_request_bytes, admitted_prep[start_idx], total_prep)
		big_end_idx := count_le(admitted_prep[start_idx:], big_end_prep) - 1 + start_idx
		for admitted_units[big_end_idx] - admitted_units[start_idx] > limits.max_request_units && big_end_idx > start_idx + 1 {
			big_end_idx -= 1
		}
		pool := NS.AutoreleasePool.alloc()->init()
		cf_str, mutable, ts, terr := create_bounded_typesetter(
			b.w, sp, runs, run_ends, fragments,
			R{admitted_disp[start_idx], admitted_disp[big_end_idx]},
			R{admitted_prep[start_idx], admitted_prep[big_end_idx]},
			R{admitted_units[start_idx], admitted_units[big_end_idx]},
			-1, limits, cf_base,
		)
		if terr != .None {
			pool->drain()
			return 0, 0, terr
		}
		b.w.seg.probe.suggest += 1
		raw_count := int(ct_typesetter_suggest(ts, 0, CG.Float(b.width)))
		cf_release(ts)
		cf_release(mutable)
		cf_release(cf_str)
		pool->drain()
		if raw_count < 1 {
			raw_count = 1
		}
		win_u16 := admitted_units[big_end_idx] - admitted_units[start_idx]
		clamped := min(raw_count, int(win_u16))
		cand := count_le(admitted_units[start_idx:big_end_idx + 1], admitted_units[start_idx] + uint(clamped)) - 1 + start_idx
		if cand <= start_idx {
			cand = start_idx + 1
		}
		if cand < big_end_idx || big_end_idx == last_idx {
			return cand, f64(b.width), .None
		}
	}

	// Stream across cores accumulating f64 width and tracking the last whitespace/CJK break opportunity.
	start_disp := admitted_disp[start_idx]
	c_idx := 0
	for c_idx < len(cores) && cores[c_idx].disp_to <= start_disp {
		c_idx += 1
	}
	cum := f64(0)
	last_opp := -1
	cur := start_idx
	for c_idx < len(cores) {
		core := cores[c_idx]
		core_adv := core.x_to - core.x_from
		if cum + core_adv <= f64(b.width) {
			// Scan for last whitespace opportunity inside this core.
			c_end_idx := count_le(admitted_disp[cur:], core.disp_to) - 1 + cur
			for k := cur; k < c_end_idx; k += 1 {
				ch, _ := utf8.decode_rune_in_string(sp.expanded.text[admitted_disp[k]:])
				if t.is_white_space(ch) {
					last_opp = k + 1
				}
			}
			cum += core_adv
			cur = c_end_idx
			c_idx += 1
			continue
		}
		// Width overflows inside this core: shape this core to find exact stop.
		sl: Shaped_Slice
		shaped_slice_init(&sl, b.a)
		defer shaped_slice_destroy(&sl)
		serr := shape_slice_bounded(
			b.w, sp, runs, run_ends, fragments,
			R{core.disp_from, core.disp_to}, R{core.prep_from, core.prep_to}, R{core.unit_from, core.unit_to},
			-1, false, true, R{core.disp_from, core.disp_to}, admitted_disp, admitted_units, limits, cf_base, &sl,
		)
		if serr != .None {
			return 0, 0, serr
		}
		for s in sl.stops {
			if s.offset <= admitted_disp[cur] {
				continue
			}
			if cum + f64(s.primary) > f64(b.width) {
				if last_opp > start_idx {
					return last_opp, f64(b.width), .None
				}
				return max(cur, start_idx + 1), cum, .None
			}
			k := count_le(admitted_disp[cur:], s.offset) - 1 + cur
			if k > cur {
				ch, _ := utf8.decode_rune_in_string(sp.expanded.text[admitted_disp[cur]:])
				if t.is_white_space(ch) {
					last_opp = k
				}
				cur = k
			}
		}
		cum += core_adv
		c_idx += 1
	}
	return last_idx, cum, .None
}

// compute_long_sized_breaks streams cores to compute exact wrap_breaks
// (whitespace-hanging greedy wrap) without allocating an O(N) global Stop array.
@(private)
compute_long_sized_breaks :: proc(
	b: ^Builder,
	sp: ^Seg_Prep,
	runs: []Text_Run,
	run_ends: []uint,
	fragments: []Size_Range,
	admitted_disp: []uint,
	admitted_prep: []uint,
	admitted_units: []uint,
	cores: []Long_Core_Meta,
	limits: Long_Limits,
	cf_base: Cf_Ledger,
	breaks: ^[dynamic]uint,
	row_widths: ^[dynamic]f64,
) -> Error {
	sl: Shaped_Slice
	shaped_slice_init(&sl, b.a)
	defer shaped_slice_destroy(&sl)

	row_start_disp := uint(0)
	row_start_x := f64(0)
	last_break_disp := uint(0)
	has_last_break := false
	prev_disp := uint(0)
	prev_x := f64(0)
	prev_ws := false
	has_prev := false

	for core in cores {
		serr := shape_slice_bounded(
			b.w, sp, runs, run_ends, fragments,
			R{core.disp_from, core.disp_to}, R{core.prep_from, core.prep_to}, R{core.unit_from, core.unit_to},
			-1, false, true, R{core.disp_from, core.disp_to}, admitted_disp, admitted_units, limits, cf_base, &sl,
		)
		if serr != .None {
			return serr
		}
		for s in sl.stops {
			if has_prev && s.offset == prev_disp {
				continue
			}
			gx := core.x_from + f64(s.primary)
			if !has_prev {
				prev_disp = s.offset
				prev_x = gx
				if s.offset < uint(len(sp.expanded.text)) {
					ch, _ := utf8.decode_rune_in_string(sp.expanded.text[s.offset:])
					prev_ws = t.is_white_space(ch)
				} else {
					prev_ws = false
				}
				has_prev = true
				continue
			}
			// Transition from prev_disp -> s.offset
			if !prev_ws && gx - row_start_x > f64(b.width) {
				brk := prev_disp
				brk_x := prev_x
				if has_last_break {
					brk = last_break_disp
					brk_x = prev_x
				} else if brk <= row_start_disp {
					brk = s.offset
					brk_x = gx
				}
				if !push(breaks, brk) || !push(row_widths, max(0, brk_x - row_start_x)) {
					return .Out_Of_Memory
				}
				row_start_disp = brk
				row_start_x = brk_x
				has_last_break = false
			}
			if prev_ws && s.offset > row_start_disp {
				last_break_disp = s.offset
				has_last_break = true
			}
			prev_disp = s.offset
			prev_x = gx
			if s.offset < uint(len(sp.expanded.text)) {
				ch, _ := utf8.decode_rune_in_string(sp.expanded.text[s.offset:])
				prev_ws = t.is_white_space(ch)
			} else {
				prev_ws = false
			}
		}
	}
	total_disp := uint(len(sp.expanded.text))
	if breaks[len(breaks) - 1] < total_disp {
		if !push(breaks, total_disp) || !push(row_widths, max(0, prev_x - row_start_x)) {
			return .Out_Of_Memory
		}
	}
	return .None
}

// try_long_total_fit builds logical stops for manageable justified segments
// and invokes the existing plan_total_fit_rows + lattice validation.
@(private)
try_long_total_fit :: proc(
	b: ^Builder,
	sp: ^Seg_Prep,
	runs: []Text_Run,
	run_ends: []uint,
	fragments: []Size_Range,
	admitted_disp: []uint,
	admitted_prep: []uint,
	admitted_units: []uint,
	cores: []Long_Core_Meta,
	limits: Long_Limits,
	cf_base: Cf_Ledger,
) -> (
	rows: []Total_Fit_Row,
	eligible: bool,
	err: Error,
) {
	// Skip total-fit if segment exceeds practical word-graph size (greedy wrap applies).
	if len(admitted_disp) > 65_536 {
		return nil, false, .None
	}
	stops, serr := make([dynamic]Stop, 0, len(admitted_disp), b.a)
	if serr != nil {
		return nil, false, .Out_Of_Memory
	}
	defer delete(stops)

	sl: Shaped_Slice
	shaped_slice_init(&sl, b.a)
	defer shaped_slice_destroy(&sl)

	for core, ci in cores {
		shape_err := shape_slice_bounded(
			b.w, sp, runs, run_ends, fragments,
			R{core.disp_from, core.disp_to}, R{core.prep_from, core.prep_to}, R{core.unit_from, core.unit_to},
			0, false, true, R{core.disp_from, core.disp_to}, admitted_disp, admitted_units, limits, cf_base, &sl,
		)
		if shape_err != .None {
			return nil, false, shape_err
		}
		for s in sl.stops {
			if ci > 0 && s.offset == core.disp_from {
				continue
			}
			if !push(&stops, Stop{s.offset, f32(core.x_from + f64(s.primary))}) {
				return nil, false, .Out_Of_Memory
			}
		}
	}
	planned, ok, perr := plan_total_fit_rows(sp.expanded.text, stops[:], b.width, b.a)
	if perr != .None {
		return nil, false, perr
	}
	if !ok {
		return nil, false, .None
	}
	if !fit_rows_on_lattice(sp.ns, planned, uint(len(sp.expanded.text))) {
		free_slice(planned, b.a)
		return nil, false, .None
	}
	return planned, true, .None
}

// ---------------------------------------------------------------------------
// Viewport materialization (bounded resident rows, cores, glyphs, positions)

@(private)
merge_bidi_stop :: proc(stops: ^[dynamic]Row_Stop, offset: uint, x: f32) -> bool {
	for &s in stops {
		if s.offset == offset {
			if abs(s.primary - x) > 1e-4 {
				s.secondary = x
				s.has_secondary = true
			}
			return true
		}
	}
	return push(stops, Row_Stop{offset = offset, primary = x, secondary = x, has_secondary = false})
}

@(private)
row_stop_less :: proc(lhs, rhs: Row_Stop) -> bool {
	return lhs.offset < rhs.offset
}

// assemble_row_native shapes ONLY the resident cores of visual row [row_from, row_to)
// (intersected with horizontal viewport for unwrapped/wide rows) and builds a
// merged Native_Row obeying unique merged run IDs, visual run order, logical
// row.order, and f64-rebased coordinates.
@(private)
assemble_row_native :: proc(
	b: ^Builder,
	sp: ^Seg_Prep,
	idx: ^Long_Seg_Index,
	runs: []Text_Run,
	run_ends: []uint,
	fragments: []Size_Range,
	row_meta: Long_Row_Meta,
	scroll_x: f64,
	limits: Long_Limits,
	cf_base: Cf_Ledger,
	decoded_cores: ^int,
) -> (
	sub_disp: R,
	base_x_f64: f64,
	rebased_width: f64,
	err: Error,
) {
	w := b.w
	ns := &w.seg
	dst := &ns.row
	clear(&dst.glyphs)
	clear(&dst.stops)
	clear(&dst.runs)
	clear(&dst.order)
	dst.ascent = idx.ascent
	dst.descent = idx.descent
	dst.leading = idx.leading
	dst.width = 0
	dst.has_rtl = row_meta.has_rtl

	sl: Shaped_Slice
	shaped_slice_init(&sl, b.a)
	defer shaped_slice_destroy(&sl)

	next_run_id := u32(0)

	// Special single-core page selection for Quint replay verification.
	if w.long_cfg.single_core_page > 0 {
		page := w.long_cfg.single_core_page - 1
		if page < 0 || page >= len(idx.cores) {
			return {}, 0, 0, .Invalid_Data
		}
		core := idx.cores[page]
		decoded_cores^ += 1
		if decoded_cores^ > limits.max_decoded_cores {
			return {}, 0, 0, .Unsupported_Layout
		}
		c_start_idx := count_less(idx.admitted_disp, core.disp_from)
		c_end_idx := count_le(idx.admitted_disp, core.disp_to) - 1
		ext_lo := halo_expand_left(idx.admitted_prep, c_start_idx, 0, core.halo_left)
		ext_hi := halo_expand_right(idx.admitted_prep, c_end_idx, len(idx.admitted_prep) - 1, core.halo_right)
		for idx.admitted_prep[ext_hi] - idx.admitted_prep[ext_lo] > limits.max_request_bytes ||
		    idx.admitted_units[ext_hi] - idx.admitted_units[ext_lo] > limits.max_request_units {
			if ext_lo < c_start_idx {
				ext_lo += 1
			} else if ext_hi > c_end_idx {
				ext_hi -= 1
			} else {
				break
			}
		}
		forced := i32(-1)
		if idx.bidi.has_rtl || idx.bidi.base_level != 0 {
			forced = i32(1) if (core.bidi_level & 1) != 0 else i32(0)
		}
		serr := shape_slice_bounded(
			w, sp, runs, run_ends, fragments,
			R{idx.admitted_disp[ext_lo], idx.admitted_disp[ext_hi]},
			R{idx.admitted_prep[ext_lo], idx.admitted_prep[ext_hi]},
			R{idx.admitted_units[ext_lo], idx.admitted_units[ext_hi]},
			forced, true, true, R{core.disp_from, core.disp_to},
			idx.admitted_disp, idx.admitted_units, limits, cf_base, &sl,
		)
		if serr != .None {
			return {}, 0, 0, serr
		}
		piece_x0 := f64(0)
		if len(sl.stops) > 0 {
			piece_x0 = f64(sl.stops[0].primary)
		}
		if err = append_slice_to_native(dst, &sl, core.disp_from, core.disp_to, -piece_x0, true, &next_run_id, limits); err != .None {
			return {}, 0, 0, err
		}
		w.long_stats.resident_page = page
		w.long_stats.resident_lo = core.prep_from
		w.long_stats.resident_hi = core.prep_to
		w.long_stats.resident_unit_lo = core.unit_from
		w.long_stats.resident_unit_hi = core.unit_to
		dst.ascent = max(dst.ascent, sl.ascent)
		dst.descent = max(dst.descent, sl.descent)
		dst.leading = max(dst.leading, sl.leading)
		w_f64 := core.x_to - core.x_from
		dst.width = f32(w_f64)
		finalize_native_order(dst)
		return R{core.disp_from, core.disp_to}, core.x_from, w_f64, .None
	}

	if !row_meta.has_rtl {
		// Pure LTR row (wrapped or unwrapped).
		// Find core index range overlapping [row_meta.disp_from, row_meta.disp_to).
		first_c := 0
		{
			lo, hi := 0, len(idx.cores)
			for lo < hi {
				mid := lo + (hi - lo) / 2
				if idx.cores[mid].disp_to <= row_meta.disp_from {
					lo = mid + 1
				} else {
					hi = mid
				}
			}
			first_c = lo
		}
		last_c := first_c
		{
			lo, hi := first_c, len(idx.cores)
			for lo < hi {
				mid := lo + (hi - lo) / 2
				if idx.cores[mid].disp_from < row_meta.disp_to {
					lo = mid + 1
				} else {
					hi = mid
				}
			}
			last_c = lo
		}
		if last_c <= first_c {
			return R{row_meta.disp_from, row_meta.disp_to}, 0, 0, .None
		}

		// For unwrapped rows (or wide rows spanning many cores), restrict horizontally
		// to cores overlapping [scroll_x - margin, scroll_x + vp_w + margin] plus 1 adjacent core on each side.
		vis_first := first_c
		vis_last := last_c
		if !b.wrap && last_c - first_c > 1 {
			vp_w := f64(max(b.viewport.w, 1))
			margin := max(f64(b.size) * 4.0, 64.0)
			clip_l := scroll_x - margin
			clip_r := scroll_x + vp_w + margin

			lo, hi := first_c, last_c
			for lo < hi {
				mid := lo + (hi - lo) / 2
				if idx.cores[mid].x_to + idx.cores[mid].ink_right < clip_l {
					lo = mid + 1
				} else {
					hi = mid
				}
			}
			vis_first = max(first_c, min(lo, last_c - 1))
			if vis_first > first_c {
				vis_first -= 1 // 1 adjacent core on left
			}

			lo, hi = vis_first, last_c
			for lo < hi {
				mid := lo + (hi - lo) / 2
				if idx.cores[mid].x_from + idx.cores[mid].ink_left <= clip_r {
					lo = mid + 1
				} else {
					hi = mid
				}
			}
			vis_last = min(last_c, max(lo, vis_first + 1))
			if vis_last < last_c {
				vis_last += 1 // 1 adjacent core on right
			}
		}

		// Rebase origin in f64 against the first materialized piece's start x.
		sub_from := max(row_meta.disp_from, idx.cores[vis_first].disp_from)
		sub_to := min(row_meta.disp_to, idx.cores[vis_last - 1].disp_to)
		base_x_f64 = idx.cores[vis_first].x_from if !b.wrap else 0.0
		cur_x_f64 := f64(0)

		for ci in vis_first ..< vis_last {
			core := idx.cores[ci]
			p_from := max(row_meta.disp_from, core.disp_from)
			p_to := min(row_meta.disp_to, core.disp_to)
			if p_from >= p_to {
				continue
			}
			decoded_cores^ += 1
			if decoded_cores^ > limits.max_decoded_cores {
				return {}, 0, 0, .Unsupported_Layout
			}
			p_start_idx := count_less(idx.admitted_disp, p_from)
			p_end_idx := count_le(idx.admitted_disp, p_to) - 1
			row_min_idx := count_less(idx.admitted_disp, row_meta.disp_from)
			row_max_idx := count_le(idx.admitted_disp, row_meta.disp_to) - 1
			ext_lo := halo_expand_left(idx.admitted_prep, p_start_idx, row_min_idx, core.halo_left)
			ext_hi := halo_expand_right(idx.admitted_prep, p_end_idx, row_max_idx, core.halo_right)
			for idx.admitted_prep[ext_hi] - idx.admitted_prep[ext_lo] > limits.max_request_bytes ||
			    idx.admitted_units[ext_hi] - idx.admitted_units[ext_lo] > limits.max_request_units {
				if ext_lo < p_start_idx {
					ext_lo += 1
				} else if ext_hi > p_end_idx {
					ext_hi -= 1
				} else {
					break
				}
			}

			ts_ex_d, ts_ex_p, ts_ex_u := uint(0), uint(0), uint(0)
			if b.wrap && ext_hi == row_max_idx && row_max_idx + 1 < len(idx.admitted_disp) {
				ts_ex_d = idx.admitted_disp[row_max_idx + 1]
				ts_ex_p = idx.admitted_prep[row_max_idx + 1]
				ts_ex_u = idx.admitted_units[row_max_idx + 1]
			}

			serr := shape_slice_bounded(
				w, sp, runs, run_ends, fragments,
				R{idx.admitted_disp[ext_lo], idx.admitted_disp[ext_hi]},
				R{idx.admitted_prep[ext_lo], idx.admitted_prep[ext_hi]},
				R{idx.admitted_units[ext_lo], idx.admitted_units[ext_hi]},
				-1, true, true, R{p_from, p_to},
				idx.admitted_disp, idx.admitted_units, limits, cf_base, &sl,
				ts_ex_d, ts_ex_p, ts_ex_u,
			)
			if serr != .None {
				return {}, 0, 0, serr
			}

			piece_x0 := f64(0)
			piece_x1 := f64(sl.width)
			if len(sl.stops) > 0 {
				piece_x0 = f64(sl.stops[0].primary)
				piece_x1 = f64(sl.stops[len(sl.stops) - 1].primary)
			}
			piece_w := max(0.0, piece_x1 - piece_x0)
			dx := cur_x_f64 - piece_x0
			is_last_piece := ci + 1 == vis_last
			if err = append_slice_to_native(dst, &sl, p_from, p_to, dx, is_last_piece, &next_run_id, limits); err != .None {
				return {}, 0, 0, err
			}
			dst.ascent = max(dst.ascent, sl.ascent)
			dst.descent = max(dst.descent, sl.descent)
			dst.leading = max(dst.leading, sl.leading)
			cur_x_f64 += piece_w
		}

		dst.width = f32(cur_x_f64)
		finalize_native_order(dst)
		p_lo, u_lo := admitted_disp_to_prep_unit(idx, sub_from)
		p_hi, u_hi := admitted_disp_to_prep_unit(idx, sub_to)
		w.long_stats.resident_lo = p_lo
		w.long_stats.resident_hi = p_hi
		w.long_stats.resident_unit_lo = u_lo
		w.long_stats.resident_unit_hi = u_hi
		return R{sub_from, sub_to}, base_x_f64, cur_x_f64, .None
	}

	// Mixed / RTL row: use full-paragraph UAX #9 L1/L2 visual run order.
	vis_runs, vr_err := make([dynamic]Bidi_Run, 0, 16, b.a)
	if vr_err != nil {
		return {}, 0, 0, .Out_Of_Memory
	}
	defer delete(vis_runs)
	if !bidi_row_visual_runs(sp.expanded.text, idx.bidi, row_meta.disp_from, row_meta.disp_to, &vis_runs) {
		return {}, 0, 0, .Out_Of_Memory
	}

	// Build visual-order list of (core, clipped subrange, rtl) pieces across vis_runs.
	Vis_Piece :: struct {
		from, to:   uint,
		vr_from:    uint,
		vr_to:      uint,
		halo_left:  uint,
		halo_right: uint,
		rtl:        bool,
		est_width:  f64,
	}
	pieces, p_err := make([dynamic]Vis_Piece, 0, len(vis_runs) * 2, b.a)
	if p_err != nil {
		return {}, 0, 0, .Out_Of_Memory
	}
	defer delete(pieces)

	for vr in vis_runs {
		rtl := (vr.level & 1) != 0
		lo, hi := 0, len(idx.cores)
		for lo < hi {
			mid := lo + (hi - lo) / 2
			if idx.cores[mid].disp_to <= vr.from {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		first_piece := len(pieces)
		for ci := lo; ci < len(idx.cores) && idx.cores[ci].disp_from < vr.to; ci += 1 {
			core := idx.cores[ci]
			pf := max(vr.from, core.disp_from)
			pt := min(vr.to, core.disp_to)
			if pf < pt {
				est_w := core.x_to - core.x_from
				if !push(&pieces, Vis_Piece{pf, pt, vr.from, vr.to, core.halo_left, core.halo_right, rtl, est_w}) {
					return {}, 0, 0, .Out_Of_Memory
				}
			}
		}
		// Inside an RTL directional run, cores appear visually right-to-left!
		if rtl && len(pieces) - first_piece > 1 {
			a_i, b_i := first_piece, len(pieces) - 1
			for a_i < b_i {
				pieces[a_i], pieces[b_i] = pieces[b_i], pieces[a_i]
				a_i += 1
				b_i -= 1
			}
		}
	}

	if len(pieces) == 0 {
		return R{row_meta.disp_from, row_meta.disp_to}, 0, 0, .None
	}

	// Restrict horizontally for unwrapped multi-piece bidi rows using cumulative visual x.
	p_lo, p_hi := 0, len(pieces)
	base_x_f64 = 0.0
	if !b.wrap && len(pieces) > 1 {
		vp_w := f64(max(b.viewport.w, 1))
		margin := max(f64(b.size) * 4.0, 64.0)
		clip_l := scroll_x - margin
		clip_r := scroll_x + vp_w + margin
		acc := f64(0)
		found_lo := false
		for i in 0 ..< len(pieces) {
			next_acc := acc + pieces[i].est_width
			if !found_lo && next_acc >= clip_l {
				p_lo = max(0, i - 1)
				found_lo = true
			}
			if found_lo && acc > clip_r {
				p_hi = min(len(pieces), i + 1)
				break
			}
			acc = next_acc
		}
		if !found_lo {
			p_lo = max(0, len(pieces) - 2)
		}
		for i in 0 ..< p_lo {
			base_x_f64 += pieces[i].est_width
		}
	}

	cur_x_f64 := f64(0)
	sub_min := max(uint)
	sub_max := uint(0)

	for pi in p_lo ..< p_hi {
		pc := pieces[pi]
		decoded_cores^ += 1
		if decoded_cores^ > limits.max_decoded_cores {
			return {}, 0, 0, .Unsupported_Layout
		}
		sub_min = min(sub_min, pc.from)
		sub_max = max(sub_max, pc.to)

		p_start_idx := count_less(idx.admitted_disp, pc.from)
		p_end_idx := count_le(idx.admitted_disp, pc.to) - 1
		vr_min_idx := count_less(idx.admitted_disp, pc.vr_from)
		vr_max_idx := count_le(idx.admitted_disp, pc.vr_to) - 1
		ext_lo := halo_expand_left(idx.admitted_prep, p_start_idx, vr_min_idx, pc.halo_left)
		ext_hi := halo_expand_right(idx.admitted_prep, p_end_idx, vr_max_idx, pc.halo_right)
		for idx.admitted_prep[ext_hi] - idx.admitted_prep[ext_lo] > limits.max_request_bytes ||
		    idx.admitted_units[ext_hi] - idx.admitted_units[ext_lo] > limits.max_request_units {
			if ext_lo < p_start_idx {
				ext_lo += 1
			} else if ext_hi > p_end_idx {
				ext_hi -= 1
			} else {
				break
			}
		}

		forced := i32(1) if pc.rtl else i32(0)
		serr := shape_slice_bounded(
			w, sp, runs, run_ends, fragments,
			R{idx.admitted_disp[ext_lo], idx.admitted_disp[ext_hi]},
			R{idx.admitted_prep[ext_lo], idx.admitted_prep[ext_hi]},
			R{idx.admitted_units[ext_lo], idx.admitted_units[ext_hi]},
			forced, true, true, R{pc.from, pc.to},
			idx.admitted_disp, idx.admitted_units, limits, cf_base, &sl,
		)
		if serr != .None {
			return {}, 0, 0, serr
		}

		// Compute visual bounding x of this piece inside the extended shape.
		min_px := f64(0)
		max_px := f64(sl.width)
		if len(sl.stops) > 0 {
			lo_s := f64(sl.stops[0].primary)
			hi_s := f64(sl.stops[len(sl.stops) - 1].primary)
			min_px = min(lo_s, hi_s)
			max_px = max(lo_s, hi_s)
		}
		piece_w := max(0.0, max_px - min_px)
		dx := cur_x_f64 - min_px

		// Append glyphs and Row_Runs with unique merged run IDs.
		if err = append_slice_glyphs_runs(dst, &sl, pc.from, pc.to, dx, &next_run_id, limits); err != .None {
			return {}, 0, 0, err
		}
		// Merge stops preserving distinct primary/secondary x at bidi run boundaries.
		for s in sl.stops {
			sx := f32(f64(s.primary) + dx)
			if !merge_bidi_stop(&dst.stops, s.offset, sx) {
				return {}, 0, 0, .Out_Of_Memory
			}
			if s.has_secondary {
				ssx := f32(f64(s.secondary) + dx)
				if !merge_bidi_stop(&dst.stops, s.offset, ssx) {
					return {}, 0, 0, .Out_Of_Memory
				}
			}
			if len(dst.stops) > limits.max_retained_pos {
				return {}, 0, 0, .Unsupported_Layout
			}
		}
		dst.ascent = max(dst.ascent, sl.ascent)
		dst.descent = max(dst.descent, sl.descent)
		dst.leading = max(dst.leading, sl.leading)
		cur_x_f64 += piece_w
	}

	slice.sort_by(dst.stops[:], row_stop_less)
	dst.width = f32(cur_x_f64)
	finalize_native_order(dst)
	if sub_min > sub_max {
		sub_min, sub_max = row_meta.disp_from, row_meta.disp_to
	}
	rp_lo, ru_lo := admitted_disp_to_prep_unit(idx, sub_min)
	rp_hi, ru_hi := admitted_disp_to_prep_unit(idx, sub_max)
	w.long_stats.resident_lo = rp_lo
	w.long_stats.resident_hi = rp_hi
	w.long_stats.resident_unit_lo = ru_lo
	w.long_stats.resident_unit_hi = ru_hi
	return R{sub_min, sub_max}, base_x_f64, cur_x_f64, .None
}

@(private)
append_slice_glyphs_runs :: proc(
	dst: ^Native_Row,
	sl: ^Shaped_Slice,
	p_from, p_to: uint,
	dx: f64,
	next_run_id: ^u32,
	limits: Long_Limits,
) -> Error {
	// Group kept glyphs by their local sl.glyphs[i].run into distinct merged Row_Runs.
	i := 0
	n := len(sl.glyphs)
	for i < n {
		g0 := sl.glyphs[i]
		if !(g0.from >= p_from && g0.from < p_to) {
			i += 1
			continue
		}
		local_run := g0.run
		merged_id := next_run_id^
		next_run_id^ += 1
		first_g := len(dst.glyphs)
		run_from, run_to := max(uint), uint(0)
		left, right := max(f32), -max(f32)
		monotone := true
		rtl := g0.rtl

		for i < n && sl.glyphs[i].run == local_run {
			sg := sl.glyphs[i]
			i += 1
			if !(sg.from >= p_from && sg.from < p_to) {
				continue
			}
			// Skip CoreText's deleted-glyph sentinel (kCGFontIndexInvalid = 0xFFFF)
			// emitted for invisible bidi isolate controls at run boundaries.
			if sg.id == 0xFFFF && sg.adv_x == 0 && sg.adv_y == 0 {
				continue
			}
			px := f32(f64(sg.x) + dx)
			if !finite32(px) {
				return .Native
			}
			if len(dst.glyphs) > first_g {
				before := dst.glyphs[len(dst.glyphs) - 1]
				if rtl {
					monotone = monotone && sg.from <= before.from && sg.to <= before.to
				} else {
					monotone = monotone && sg.from >= before.from && sg.to >= before.to
				}
			}
			rg := Row_Glyph {
				id    = sg.id,
				face  = sg.face,
				from  = sg.from,
				to    = sg.to,
				x     = px,
				y     = sg.y,
				adv_x = sg.adv_x,
				adv_y = sg.adv_y,
				rtl   = sg.rtl,
				run   = merged_id,
			}
			if !push(&dst.glyphs, rg) {
				return .Out_Of_Memory
			}
			if len(dst.glyphs) > limits.max_retained_glyphs {
				return .Unsupported_Layout
			}
			run_from = min(run_from, sg.from)
			run_to = max(run_to, sg.to)
			left = min(left, min(px, px + sg.adv_x))
			right = max(right, max(px, px + sg.adv_x))
		}
		if len(dst.glyphs) > first_g {
			if !push(&dst.runs, Row_Run{first_g, len(dst.glyphs), run_from, run_to, left, right, rtl, monotone}) {
				return .Out_Of_Memory
			}
		}
	}
	return .None
}

@(private)
append_slice_to_native :: proc(
	dst: ^Native_Row,
	sl: ^Shaped_Slice,
	p_from, p_to: uint,
	dx: f64,
	include_end: bool,
	next_run_id: ^u32,
	limits: Long_Limits,
) -> Error {
	if err := append_slice_glyphs_runs(dst, sl, p_from, p_to, dx, next_run_id, limits); err != .None {
		return err
	}
	for s in sl.stops {
		if s.offset < p_from || s.offset > p_to {
			continue
		}
		if s.offset == p_to && !include_end {
			continue
		}
		// Deduplicate exact boundary if already emitted.
		if len(dst.stops) > 0 && dst.stops[len(dst.stops) - 1].offset == s.offset {
			continue
		}
		px := f32(f64(s.primary) + dx)
		sx := f32(f64(s.secondary) + dx)
		if !finite32(px) || !finite32(sx) {
			return .Native
		}
		if !push(&dst.stops, Row_Stop{s.offset, px, sx, s.has_secondary}) {
			return .Out_Of_Memory
		}
		if len(dst.stops) > limits.max_retained_pos {
			return .Unsupported_Layout
		}
	}
	return .None
}

@(private)
finalize_native_order :: proc(dst: ^Native_Row) {
	clear(&dst.order)
	for run, index in dst.runs {
		_ = push(&dst.order, Run_Key{run.from, index})
	}
	slice.sort_by(dst.order[:], run_key_less)
}

// ---------------------------------------------------------------------------
// Entry point from layout_text for long segments

@(private)
layout_text_long :: proc(
	b: ^Builder,
	range: R,
	text_seg: string,
	expanded: Expanded_Tabs,
	runs: []Text_Run,
	fragments: []Size_Range,
	sized: bool,
	stack: Paragraph_Stack,
	stack_y_f64: f64,
) -> (
	next_stack: Paragraph_Stack,
	seg_height_f64: f64,
	seg_width_f64: f64,
	err: Error,
) {
	w := b.w
	a := b.a
	stage := b.stage
	limits := resolve_long_limits(w.long_cfg)
	cf_base := cf_ledger_snapshot()

	w.long_stats.long_segments += 1

	// Build run_ends once for O(log R) style intersection.
	clear(&w.run_ends)
	cum_run: uint
	for run in runs {
		cum_run += run.len
		if !push(&w.run_ends, cum_run) {
			return stack, 0, 0, .Out_Of_Memory
		}
	}

	ns := &w.seg
	native_segment_release(ns)

	// Fast warm-cache hit path: when the immutable index matches (including
	// exact byte-for-byte text, runs and fragments) and has no hard controls,
	// skip O(N) build_prefix, fnv64a and gt.caret_boundaries completely!
	idx: ^Long_Seg_Index
	is_fresh := false
	has_controls := false
	warm_slice_only := false
	prepared_text := expanded.text
	scalar_prep: []uint
	defer free_slice(scalar_prep, a)

	if b.cache != nil && long_index_matches(w.long_cache, b, range, text_seg, runs, fragments, sized) && !w.long_cache.has_controls {
		idx = long_index_retain(w.long_cache)
		w.long_stats.warm_index_hits += 1
		warm_slice_only = true
	} else {
		prefix_ok: bool
		has_controls, prefix_ok = build_prefix(ns, expanded.text)
		if !prefix_ok {
			return stack, 0, 0, .Out_Of_Memory
		}
		ns.total16 = int(ns.scalar_units[len(ns.scalar_units) - 1])

		if has_controls {
			clear(&ns.text_bytes)
			sp_buf, sp_ok := alloc_slice(uint, len(ns.scalar_bytes), a)
			if !sp_ok {
				return stack, 0, 0, .Out_Of_Memory
			}
			scalar_prep = sp_buf
			scan := 0
			si := 0
			for scan < len(expanded.text) {
				scalar_prep[si] = uint(len(ns.text_bytes))
				ch, sz := utf8.decode_rune_in_string(expanded.text[scan:])
				if is_hard_control(ch) {
					if !push(&ns.text_bytes, 0xE2) || !push(&ns.text_bytes, 0x80) || !push(&ns.text_bytes, 0x8B) {
						return stack, 0, 0, .Out_Of_Memory
					}
				} else {
					for k in 0 ..< sz {
						if !push(&ns.text_bytes, expanded.text[scan + k]) {
							return stack, 0, 0, .Out_Of_Memory
						}
					}
				}
				scan += sz
				si += 1
			}
			scalar_prep[si] = uint(len(ns.text_bytes))
			prepared_text = string(ns.text_bytes[:])
		}

		// Enforce inclusive MAX_TEXT_BYTES limit BEFORE caching or slicing.
		if uint(len(prepared_text)) > LONG_MAX_TEXT_BYTES {
			return stack, 0, 0, .Overflow
		}

		// Pre-text font validation matching native_segment_boundaries.
		size_pt := f64(w.fonts.base_size)
		if !gt.finite(size_pt) || !(size_pt > 0) || size_pt > gt.MAX_FONT_SIZE {
			return stack, 0, 0, .Invalid_Data
		}
		if len(w.fonts.family) > gt.MAX_FAMILY_BYTES {
			return stack, 0, 0, .Overflow
		}
		if !gt.utf8_strict_valid(w.fonts.family) {
			return stack, 0, 0, .Invalid_Utf8
		}

		if b.cache != nil && long_index_matches(w.long_cache, b, range, text_seg, runs, fragments, sized) {
			idx = long_index_retain(w.long_cache)
			w.long_stats.warm_index_hits += 1
		}
	}

	sp := Seg_Prep {
		ns              = ns,
		expanded        = expanded,
		prepared        = prepared_text,
		has_controls    = has_controls,
		warm_slice_only = warm_slice_only,
		scalar_prep     = scalar_prep,
	}

	if idx == nil {
		// Cold build: call gt.caret_boundaries once over the whole prepared segment.
		clear(&ns.lattice_bytes)
		clear(&ns.lattice_units)
		{
			ns.probe.caret_boundaries += 1
			units, berr := gt.caret_boundaries(prepared_text, w.fonts.allocator)
			if berr != .None {
				return stack, 0, 0, gekko_error(berr)
			}
			defer {
				delete(units, w.fonts.allocator)
				ns.probe.boundaries_freed += 1
			}
			if ferr := fill_lattice(ns, units); ferr != .None {
				return stack, 0, 0, ferr
			}
		}
		text_hash := hash.fnv64a(transmute([]u8)text_seg)
		built, berr := build_long_index(b, &sp, range, text_seg, text_hash, runs, w.run_ends[:], fragments, sized, limits, cf_base)
		if berr != .None {
			return stack, 0, 0, berr
		}
		idx = built
		is_fresh = true
	}

	// Attach retained index to staged Plan_Data (released automatically on
	// plan_data_destroy if anything fails before commit).
	if !push(&stage.long_refs, Plan_Long_Ref{
		index          = idx,
		line           = b.line,
		seg_range      = range,
		seg_y_f64      = stack_y_f64,
		row_index_base = b.row_index,
		align          = b.align,
		base_width     = b.width,
	}) {
		long_index_release(idx)
		return stack, 0, 0, .Out_Of_Memory
	}
	if is_fresh && b.cache != nil {
		if stage.pending_long_cache != nil {
			long_index_release(stage.pending_long_cache)
		}
		stage.pending_long_cache = long_index_retain(idx)
	}

	// Prepare token boundaries and marker edges.
	clear(&w.fragment_edges)
	for fragment in fragments {
		if !push(&w.fragment_edges, fragment.bytes.from) || !push(&w.fragment_edges, fragment.bytes.to) {
			return stack, 0, 0, .Out_Of_Memory
		}
	}
	clear(&w.boundaries)
	for token in w.tokens {
		if !push(&w.boundaries, range.from + token.from) || !push(&w.boundaries, range.from + token.to) {
			return stack, 0, 0, .Out_Of_Memory
		}
	}
	slice.sort(w.boundaries[:])
	slice.sort(w.marker_edges[:])

	// Determine visible row range in f64 (including 1 guard row on each side).
	vp_top := f64(b.viewport.y)
	vp_bot := f64(b.viewport.y) + f64(b.viewport.h)
	scroll_x := b.options.inputs.scroll_x
	if !finite64(scroll_x) {
		scroll_x = 0
	}

	row_count := len(idx.rows)
	vis_lo := 0
	vis_hi := row_count
	if row_count > 1 {
		// Binary search first row whose bottom >= vp_top.
		lo, hi := 0, row_count
		for lo < hi {
			mid := lo + (hi - lo) / 2
			r_bot := stack_y_f64 + idx.rows[mid].y + f64(idx.rows[mid].height)
			if r_bot < vp_top {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		vis_lo = max(0, lo - 1) // 1 guard row above

		lo, hi = vis_lo, row_count
		for lo < hi {
			mid := lo + (hi - lo) / 2
			r_top := stack_y_f64 + idx.rows[mid].y
			if r_top <= vp_bot {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		vis_hi = min(row_count, lo + 1) // 1 guard row below
	} else if row_count == 1 {
		r_top := stack_y_f64 + idx.rows[0].y
		r_bot := r_top + f64(idx.rows[0].height)
		if r_bot < vp_top - f64(b.line_height) || r_top > vp_bot + f64(b.line_height) {
			if w.long_cfg.single_core_page == 0 {
				vis_lo, vis_hi = 0, 0
			}
		}
	}

	mat_count := vis_hi - vis_lo
	if mat_count > limits.max_mat_rows {
		return stack, 0, 0, .Unsupported_Layout
	}

	natural := min(idx.widest_visible, b.width)
	offset := alignment_offset(b.align, b.width, natural)

	if background, has := b.line_style.background.?; has && mat_count > 0 {
		bg_top := max(vp_top, stack_y_f64)
		bg_bot := min(vp_bot, stack_y_f64 + idx.total_height)
		if bg_bot > bg_top {
			if !push(&stage.backgrounds, Background{Rect{f32(b.viewport.x) + offset, f32(bg_top), b.width, f32(bg_bot - bg_top)}, background}) {
				return stack, 0, 0, .Out_Of_Memory
			}
		}
	}

	// Collect highlights overlapping materialized rows only (O(spans + mat_count)).
	clear(&w.bg_items)
	if mat_count > 0 {
		mat_disp_from := idx.rows[vis_lo].disp_from
		mat_disp_to := idx.rows[vis_hi - 1].disp_to
		for span, local in w.seg_spans {
			if span.highlight.present {
				if whole, hit := display_range_for_row(expanded, range.from, R{span.from, span.to}, R{mat_disp_from, mat_disp_to}); hit {
					if !add_long_highlight(w, idx.rows[vis_lo:vis_hi], vis_lo, whole, R{span.from, span.to}, uint(local), span.highlight.value) {
						return stack, 0, 0, .Out_Of_Memory
					}
				}
			}
		}
		for mark, local in w.seg_marks {
			if background, has := mark.style.background.?; has {
				if whole, hit := display_range_for_row(expanded, range.from, R{mark.from, mark.to}, R{mat_disp_from, mat_disp_to}); hit {
					if !add_long_highlight(w, idx.rows[vis_lo:vis_hi], vis_lo, whole, R{mark.from, mark.to}, uint(1 << 32) + uint(local), background) {
						return stack, 0, 0, .Out_Of_Memory
					}
				}
			}
		}
		slice.sort_by(w.bg_items[:], bg_less)
	}

	is_justify := b.align == .Justify
	decoded_cores := 0
	bg_cursor := 0
	for ri in vis_lo ..< vis_hi {
		rm := idx.rows[ri]
		row_y_f64 := stack_y_f64 + rm.y
		row_y, ry_ok := finite_f32(row_y_f64)
		if !ry_ok {
			return stack, 0, 0, .Overflow
		}
		sub_disp, base_x_f64, _, aerr := assemble_row_native(
			b, &sp, idx, runs, w.run_ends[:], fragments, rm, scroll_x, limits, cf_base, &decoded_cores,
		)
		if aerr != .None {
			return stack, 0, 0, aerr
		}
		row_plan := Row_Plan {
			from          = sub_disp.from,
			to            = sub_disp.to,
			height        = rm.height,
			visible_width = rm.visible_width,
			spacing       = rm.word_spacing,
			has_spacing   = rm.has_spacing,
		}
		is_last_row := (ri + 1 == row_count && sub_disp.to == rm.disp_to) || w.long_cfg.single_core_page > 0
		// Rebase horizontal origin in f64 before narrowing to f32 (Note 4).
		row_offset := offset
		if sized {
			row_offset = alignment_offset(b.align, b.width, rm.visible_width)
		}
		eff_scroll_x := scroll_x if !b.wrap else 0.0
		rebased_origin_x_f64 := f64(b.viewport.x) + f64(row_offset) + base_x_f64 - eff_scroll_x
		rebased_origin_x, ox_ok := finite_f32(rebased_origin_x_f64)
		if !ox_ok {
			return stack, 0, 0, .Overflow
		}

		if lerr := emit_long_row(
			b, range, expanded, runs, row_plan, rm, ri, is_last_row,
			row_y, rebased_origin_x, !b.wrap, is_justify, &bg_cursor,
		); lerr != .None {
			return stack, 0, 0, lerr
		}
		w.long_stats.materialized_rows += 1
	}

	w.long_stats.decoded_cores = max(w.long_stats.decoded_cores, decoded_cores)
	w.long_stats.retained_glyphs = max(w.long_stats.retained_glyphs, len(stage.glyphs))
	w.long_stats.retained_positions = max(w.long_stats.retained_positions, len(stage.positions))
	if len(stage.glyphs) > limits.max_retained_glyphs || len(stage.positions) > limits.max_retained_pos {
		return stack, 0, 0, .Unsupported_Layout
	}

	b.row_index += u32(row_count)
	next_h := f32(min(idx.total_height, f64(max(f32))))
	return push_text(stack, next_h), idx.total_height, idx.total_width, .None
}

@(private)
add_long_highlight :: proc(
	w: ^Workspace,
	vis_rows: []Long_Row_Meta,
	vis_base: int,
	whole: R,
	bytes: R,
	order: uint,
	color: Color,
) -> bool {
	lo, hi := 0, len(vis_rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if vis_rows[mid].disp_to <= whole.from {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	for i := lo; i < len(vis_rows) && vis_rows[i].disp_from < whole.to; i += 1 {
		if !push(&w.bg_items, Bg_Item{uint(vis_base + i), order, bytes, color}) {
			return false
		}
	}
	return true
}

// emit_long_row mirrors layout_row over the already-assembled w.seg.row,
// keeping f64-rebased origin_x and ensuring visual.rect overlaps the viewport
// for horizontally scrolled unwrapped rows (design-review Note 4).
@(private)
emit_long_row :: proc(
	b: ^Builder,
	range: R,
	expanded: Expanded_Tabs,
	runs: []Text_Run,
	plan: Row_Plan,
	rm: Long_Row_Meta,
	index: int,
	last_row: bool,
	row_y, origin_x: f32,
	unwrapped_rebased: bool,
	is_justify: bool,
	bg_cursor: ^int,
) -> Error {
	w := b.w
	a := b.a
	stage := b.stage
	text_seg := b.text[range.from:range.to]
	from, to := plan.from, plan.to
	native := &w.seg.row

	clear(&w.row_stops)
	for stop in native.stops {
		if !push(&w.row_stops, Stop{stop.offset, stop.primary}) {
			return .Out_Of_Memory
		}
	}
	if len(w.row_stops) == 0 || w.row_stops[0].offset > from {
		if _, err := inject_at(&w.row_stops, 0, Stop{from, 0}); err != nil {
			return .Out_Of_Memory
		}
	}
	if w.row_stops[len(w.row_stops) - 1].offset < to {
		if !push(&w.row_stops, Stop{to, native.width}) {
			return .Out_Of_Memory
		}
	}

	clear(&w.gaps)
	row_text := expanded.text[from:to]
	in_word := false
	gap := -1
	scan := 0
	for scan < len(row_text) {
		ch, size := utf8.decode_rune_in_string(row_text[scan:])
		if t.is_white_space(ch) {
			if in_word {
				gap = scan
			}
		} else {
			if gap >= 0 {
				if !push(&w.gaps, from + uint(gap)) {
					return .Out_Of_Memory
				}
				gap = -1
			}
			in_word = true
		}
		scan += size
	}
	visible_end := to - uint(trailing_space(row_text))
	row_width := trimmed_row_width(native, w.row_stops[:], visible_end)

	enabled := is_justify && !last_row && !native.has_rtl && !unwrapped_rebased
	xmap: Row_X_Map
	xmap_err: Error
	if plan.has_spacing && !native.has_rtl {
		xmap, xmap_err = justify_row_with_spacing(w.row_stops[:], w.gaps[:], plan.spacing, a)
	} else {
		xmap, xmap_err = justify_row(w.row_stops[:], w.gaps[:], row_width, b.width, enabled, a)
	}
	if xmap_err != .None {
		return xmap_err
	}
	defer row_map_destroy(&xmap, a)

	caret := r.Opt(uint){}
	if b.collapsed && b.owner.kind == .Text {
		caret = r.Opt(uint){true, b.head}
	}
	geom_width := b.width
	if unwrapped_rebased {
		geom_width = max(b.width, native.width)
	}
	input := Row_Input {
		source         = text_seg,
		expanded       = expanded,
		display_range  = R{from, to},
		gaps           = w.gaps[:],
		fragment_edges = w.fragment_edges[:],
		line_start     = range.from,
		origin_x       = origin_x,
		row_y          = row_y,
		row_height     = plan.height,
		row_width      = geom_width,
		last_row       = last_row,
		selection      = b.selection,
		caret          = caret,
		composition    = b.data.marked,
		boundaries     = w.boundaries[:],
		marker_edges   = w.marker_edges[:],
	}
	offsets := new_offsets(stage)
	clear(&w.piece_xs)
	clear(&w.starts)
	clear(&w.ranges)
	sink := Geometry_Out{&w.piece_xs, &stage.runs, &stage.ime_stops, &stage.ime_glyphs, &w.starts, &w.ranges, native}
	scalars, emitted := geometry_emit(input, xmap.stops, sink)
	if !emitted {
		return .Out_Of_Memory
	}
	offsets.runs[1] = len(stage.runs)
	offsets.ime_stops[1] = len(stage.ime_stops)
	offsets.ime_glyphs[1] = len(stage.ime_glyphs)

	// Keep visual.rect overlapping the horizontal viewport for horizontally scrolled unwrapped rows.
	vis_rect := scalars.rect
	if unwrapped_rebased {
		sub_left := sat_i32(floor32(origin_x))
		sub_right := sat_i32(math.ceil(origin_x + max(native.width, b.width)))
		vp_left := b.viewport.x
		vp_right := add_i32(b.viewport.x, b.viewport.w)
		cl_left := max(sub_left, vp_left)
		cl_right := min(sub_right, vp_right)
		if cl_right > cl_left {
			vis_rect.x = cl_left
			vis_rect.w = sub_i32(cl_right, cl_left)
		}
	}

	for bg_cursor^ < len(w.bg_items) && w.bg_items[bg_cursor^].row < uint(index) {
		bg_cursor^ += 1
	}
	for item_index := bg_cursor^; item_index < len(w.bg_items) && w.bg_items[item_index].row == uint(index); item_index += 1 {
		item := w.bg_items[item_index]
		if shown, hit := display_range_for_row(expanded, range.from, item.bytes, R{from, to}); hit {
			clear(&w.extent_rects)
			if !range_rects(&w.extent_rects, native, xmap.stops, shown, origin_x, row_y, plan.height) {
				return .Out_Of_Memory
			}
			for rect in w.extent_rects {
				if !push(&stage.backgrounds, Background{rect, item.color}) {
					return .Out_Of_Memory
				}
			}
		}
	}

	baseline := row_y + (plan.height - native.ascent - native.descent) / 2 + native.ascent
	if err := emit_pieces(b, range, expanded, runs, xmap.stops, origin_x, baseline, from, to, last_row, &offsets); err != .None {
		return err
	}
	if err := emit_rects(b, range, expanded, xmap.stops, origin_x, row_y, plan.height, from, to, &offsets); err != .None {
		return err
	}
	for rect in stage.rects[offsets.selection[0]:offsets.selection[1]] {
		if !push(&stage.backgrounds, Background{rect, b.selection_color}) {
			return .Out_Of_Memory
		}
	}

	row := Row {
		visual = Visual_Row {
			b.line,
			b.row_index + rm.wrap_index,
			R{range.from + source(expanded, from), range.from + source(expanded, to)},
			vis_rect,
			nil,
		},
		segment  = range,
		display  = R{from, to},
		y        = row_y,
		height   = plan.height,
		baseline = baseline,
		origin_x = origin_x,
	}
	if scalars.caret_x.present {
		x := scalars.caret_x.value
		caret_w, caret_h, caret_dy := f32(2), plan.height, f32(0)
		switch b.options.cursor {
		case .Bar:
		case .Block:
			caret_w = b.size * 0.6
		case .Underline:
			caret_w, caret_h, caret_dy = b.size * 0.6, 2, plan.height - 2
		}
		row.caret = r.Opt(Rect){true, Rect{origin_x + x, row_y + caret_dy, caret_w, caret_h}}
	}
	if !push(&stage.rows, row) || !push(&stage.offsets, offsets) {
		return .Out_Of_Memory
	}
	return .None
}

// ---------------------------------------------------------------------------
// Public long-text helpers: configuration, telemetry, fast O(log N) offset
// conversion, global reveal lookup, and single-segment control-replacement probe.

workspace_set_long_config :: proc(w: ^Workspace, cfg: Long_Text_Config) {
	if w == nil {
		return
	}
	w.long_cfg = cfg
}

workspace_long_stats :: proc(w: ^Workspace) -> Long_Text_Stats {
	if w == nil {
		return {}
	}
	return w.long_stats
}

workspace_long_cuts :: proc(w: ^Workspace) -> []Long_Cut_Decision {
	if w == nil {
		return nil
	}
	return w.long_cuts[:]
}

// utf16_to_byte converts a UTF-16 offset to a document byte offset in O(log N)
// using the frozen Plan scalar prefix table (same floor semantics as rc.utf16_to_byte).
utf16_to_byte :: proc(p: ^Plan, unit: uint) -> uint {
	if p == nil || !p.live || len(p.data.scalar_units) == 0 {
		return 0
	}
	at := count_le(p.data.scalar_units[:], unit)
	return p.data.scalar_bytes[max(at - 1, 0)]
}

// byte_to_utf16 converts a document byte offset to a UTF-16 offset in O(log N)
// using the frozen Plan scalar prefix table.
byte_to_utf16 :: proc(p: ^Plan, offset: uint) -> uint {
	if p == nil || !p.live || len(p.data.scalar_bytes) == 0 {
		return 0
	}
	at := count_le(p.data.scalar_bytes[:], offset)
	return p.data.scalar_units[max(at - 1, 0)]
}

// Offset_Location describes the global document-space geometry of a byte offset
// (even when the owning row is scrolled off screen and not materialized).
Offset_Location :: struct {
	top_y:  f64, // document-space y (relative to top of document)
	height: f32,
	x:      f64, // document-space x (relative to left of row)
	found:  bool,
}

// locate_offset resolves any document byte offset to its global (y, height, x)
// in O(log N) using resident rows first, then retained Long_Seg_Index tables
// and paragraph heights. Pure query: never initiates native shaping.
locate_offset :: proc(p: ^Plan, offset: uint) -> Offset_Location {
	if p == nil || !p.live {
		return {}
	}
	v := p.data.view
	scroll_y := effective_scroll_y(v.inputs)
	scroll_x := v.inputs.scroll_x if !v.inputs.wrap else 0.0
	vp_x := f64(v.inputs.viewport.x)
	vp_y := f64(v.inputs.viewport.y)

	// 1. Check retained long-segment indexes first for exact global f64 coordinates.
	for ref in p.data.long_refs {
		if offset >= ref.seg_range.from && offset <= ref.seg_range.to {
			idx := ref.index
			// Approximate display byte (exact when no tabs; exact binary search via cores/rows).
			rel_src := offset - ref.seg_range.from
			// Convert source byte to display byte by scanning tabs only if text has tabs,
			// otherwise display byte == rel_src.
			disp := rel_src
			if idx.total_disp != (ref.seg_range.to - ref.seg_range.from) {
				disp = source_to_display_scan(idx.text_copy, rel_src)
			}
			doc_seg_y := ref.seg_y_f64 - vp_y + scroll_y
			if len(idx.rows) > 1 {
				// Binary search wrapped rows.
				lo, hi := 0, len(idx.rows)
				for lo < hi {
					mid := lo + (hi - lo) / 2
					if idx.rows[mid].disp_to <= disp {
						lo = mid + 1
					} else {
						hi = mid
					}
				}
				ri := min(lo, len(idx.rows) - 1)
				if disp == idx.rows[ri].disp_to && ri + 1 < len(idx.rows) && idx.rows[ri + 1].disp_from == disp {
					ri += 1
				}
				rm := idx.rows[ri]
				return Offset_Location{top_y = doc_seg_y + rm.y, height = rm.height, x = 0, found = true}
			} else if len(idx.rows) == 1 {
				// Unwrapped row: binary search cores for exact x_f64!
				lo, hi := 0, len(idx.cores)
				for lo < hi {
					mid := lo + (hi - lo) / 2
					if idx.cores[mid].disp_to <= disp {
						lo = mid + 1
					} else {
						hi = mid
					}
				}
				ci := min(lo, max(len(idx.cores) - 1, 0))
				est_x := f64(0)
				if len(idx.cores) > 0 {
					c := idx.cores[ci]
					if c.disp_to > c.disp_from {
						frac := f64(min(disp, c.disp_to) - c.disp_from) / f64(c.disp_to - c.disp_from)
						est_x = c.x_from + frac * (c.x_to - c.x_from)
					} else {
						est_x = c.x_from
					}
				}
				return Offset_Location{top_y = doc_seg_y, height = idx.rows[0].height, x = est_x, found = true}
			}
		}
	}

	// 2. Check resident rows.
	fallback := -1
	for row, i in v.rows {
		rb := row.visual.bytes
		if rb.from <= offset && (offset < rb.to || (rb.from == rb.to && offset == rb.from)) {
			x := f64(row.origin_x) - vp_x + scroll_x
			for pos in row.positions {
				if pos.offset == offset {
					x = f64(pos.x) - vp_x + scroll_x
					break
				}
			}
			return Offset_Location{top_y = f64(row.y) - vp_y + scroll_y, height = row.height, x = max(0, x), found = true}
		}
		if offset == rb.to {
			fallback = i
		}
	}
	if fallback >= 0 {
		row := v.rows[fallback]
		x := f64(row.origin_x) - vp_x + scroll_x
		for pos in row.positions {
			if pos.offset == offset {
				x = f64(pos.x) - vp_x + scroll_x
				break
			}
		}
		return Offset_Location{top_y = f64(row.y) - vp_y + scroll_y, height = row.height, x = max(0, x), found = true}
	}

	// 3. Fallback via paragraph line heights (e.g. empty trailing LF paragraph).
	line_idx := uint(0)
	cur := uint(0)
	for cur < offset && cur < uint(len(v.text)) {
		if v.text[cur] == '\n' {
			line_idx += 1
		}
		cur += 1
	}
	if line_idx < uint(len(p.data.heights_f64)) {
		y := f64(0)
		for i in 0 ..< line_idx {
			y += p.data.heights_f64[i]
		}
		return Offset_Location{top_y = y, height = f32(p.data.heights_f64[line_idx]), x = 0, found = true}
	}
	return {}
}

@(private)
source_to_display_scan :: proc(src: string, target: uint) -> uint {
	col := uint(0)
	disp := uint(0)
	idx := uint(0)
	lim := min(target, uint(len(src)))
	for idx < lim {
		ch, w := utf8.decode_rune_in_string(src[idx:])
		if ch == '\t' {
			sp := 4 - col % 4
			disp += sp
			col += sp
		} else {
			disp += uint(w)
			col += 1
		}
		idx += uint(w)
	}
	return disp
}

// probe_single_segment exercises the exact single-segment control-replacement
// path (without document LF splitting) through production validation, tab
// expansion, hard-control replacement (LF -> U+200B), overflow rejection,
// bounded core shaping and viewport materialization.
probe_single_segment :: proc(
	p: ^Plan,
	w: ^Workspace,
	text: string,
	options: Options,
) -> (
	prepared_bytes: uint,
	stats: Long_Text_Stats,
	err: Error,
) {
	if p == nil || w == nil || !w.ready {
		return 0, {}, .Invalid_Data
	}
	if !t.valid_utf8(text) {
		return 0, {}, .Invalid_Utf8
	}
	data := Content{text = text}
	if verr := validate(data, options); verr != .None {
		return 0, {}, verr
	}
	a := w.allocator
	stage: Plan_Data
	plan_data_init(&stage, a)
	defer {
		if err != .None {
			plan_data_destroy(&stage, a)
		}
	}

	w.long_stats = {}
	clear(&w.long_cuts)

	cloned, clone_err := strings.clone(text, a)
	if clone_err != nil {
		return 0, {}, .Out_Of_Memory
	}
	stage.text = cloned
	// Build scalar table.
	units: uint
	scan := 0
	for scan < len(stage.text) {
		ch, sz := utf8.decode_rune_in_string(stage.text[scan:])
		if !push(&stage.scalar_bytes, uint(scan)) || !push(&stage.scalar_units, units) {
			return 0, {}, .Out_Of_Memory
		}
		units += 2 if ch >= 0x10000 else 1
		scan += sz
	}
	if !push(&stage.scalar_bytes, uint(len(stage.text))) || !push(&stage.scalar_units, units) {
		return 0, {}, .Out_Of_Memory
	}

	if ferr := native_fonts_init(&w.fonts, options.font, a); ferr != .None {
		return 0, {}, ferr
	}
	defer {
		native_fonts_destroy(&w.fonts)
		native_segment_release(&w.seg)
	}

	expanded, expand_err := expand_tabs(stage.text, a)
	if expand_err != .None {
		return 0, {}, expand_err
	}
	defer expanded_destroy(&expanded, a)

	prep_len, _, _ := count_prepared_bytes(expanded.text)
	prepared_bytes = prep_len
	if prep_len > LONG_MAX_TEXT_BYTES {
		return prepared_bytes, w.long_stats, .Overflow
	}

	runs := [1]Text_Run{{len = uint(len(expanded.text)), style = Style{weight = options.font.weight, italic = options.font.italic, color = options.foreground}}}
	inputs := options.inputs
	builder := Builder {
		stage           = &stage,
		w               = w,
		a               = a,
		text            = stage.text,
		data            = data,
		options         = options,
		viewport        = inputs.viewport,
		size            = options.font.size,
		line_height     = t.resolved_line_height(options.font),
		wrap            = inputs.wrap,
		base_style      = Style{weight = options.font.weight, italic = options.font.italic, color = options.foreground},
		selection_color = DEFAULT_SELECTION,
		y               = f32(f64(inputs.viewport.y) - effective_scroll_y(inputs)),
		y_f64           = f64(inputs.viewport.y) - effective_scroll_y(inputs),
		collapsed       = true,
		owner           = Owner{.Text, 0},
	}
	builder.width = f32(max(inputs.viewport.w, 0))
	if inputs.wrap {
		builder.width = f32(max(inputs.wrap_width, 1))
	}
	builder.stroke = 2

	stack := Paragraph_Stack{builder.y, 0}
	next_stack, seg_h64, seg_w64, lerr := layout_text_long(
		&builder, R{0, uint(len(stage.text))}, stage.text, expanded, runs[:], nil, false, stack, builder.y_f64,
	)
	if lerr != .None {
		return prepared_bytes, w.long_stats, lerr
	}
	if !push(&stage.heights, next_stack.height) || !push(&stage.heights_f64, seg_h64) {
		return prepared_bytes, w.long_stats, .Out_Of_Memory
	}
	builder.content_height = seg_h64
	builder.content_width = seg_w64
	if ferr := finalize(&stage, &builder, inputs); ferr != .None {
		return prepared_bytes, w.long_stats, ferr
	}

	old, old_allocator, was_live := p.data, p.allocator, p.live
	p.data, p.allocator, p.live = stage, a, true
	if was_live {
		plan_data_destroy(&old, old_allocator)
	}
	return prepared_bytes, w.long_stats, .None
}
