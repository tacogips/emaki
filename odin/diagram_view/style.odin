#+build darwin
package emaki_diagram_view

import "base:runtime"
import "core:strings"
import dg "../diagram"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"

// Owned copy of the sidecar: maps keyed by copied IDs. Built once per scene revision.
Sidecar :: struct {
	allocator:        runtime.Allocator,
	shapes:           map[string]Style_Fields,
	classes:          map[string]Style_Fields,
	elements:         map[string]Style_Fields,
	connectors:       map[string]Style_Fields,
	element_labels:   map[string]map[string]string, // id -> slot -> text (no key encoding, NUL-safe)
	connector_labels: map[string]string, // key: id
	font_family:      string,
	label_bytes:      int,
	bytes:            u64,
}

@(private)
finite_opt :: proc(v: Maybe(f64)) -> bool {
	if x, ok := v.?; ok {return dg.is_finite(x)}
	return true
}

@(private)
fields_valid :: proc(f: Style_Fields) -> bool {
	if !finite_opt(f.opacity) || !finite_opt(f.miter_limit) || !finite_opt(f.dash_phase) || !finite_opt(f.font_size) {
		return false
	}
	if arr, ok := f.dash_array.?; ok {
		for d in arr {
			if !dg.is_finite(d) {return false}
		}
	}
	return true
}

@(private)
fields_clone :: proc(f: Style_Fields, a: runtime.Allocator, bytes: ^u64) -> (out: Style_Fields, ok: bool) {
	out = f
	fill_c, stroke_c: string
	dash_c: []f64
	if s, has := f.fill.?; has {
		c, err := strings.clone(s, a)
		if err != nil {return {}, false}
		fill_c = c
		out.fill = c
	}
	if s, has := f.stroke.?; has {
		c, err := strings.clone(s, a)
		if err != nil {
			if len(fill_c) > 0 {delete(fill_c, a)}
			return {}, false
		}
		stroke_c = c
		out.stroke = c
	}
	if arr, has := f.dash_array.?; has {
		d, err := make([]f64, len(arr), a)
		if err != nil {
			if len(fill_c) > 0 {delete(fill_c, a)}
			if len(stroke_c) > 0 {delete(stroke_c, a)}
			return {}, false
		}
		copy(d, arr)
		dash_c = d
		out.dash_array = d
	}
	bytes^ += u64(len(fill_c) + len(stroke_c)) + u64(len(dash_c)) * 8
	return out, true
}

@(private)
fields_free :: proc(f: Style_Fields, a: runtime.Allocator) {
	if s, has := f.fill.?; has && raw_data(s) != nil {delete(s, a)}
	if s, has := f.stroke.?; has && raw_data(s) != nil {delete(s, a)}
	if arr, has := f.dash_array.?; has && raw_data(arr) != nil {delete(arr, a)}
}

sidecar_destroy :: proc(sc: ^Sidecar) {
	if sc == nil {return}
	a := sc.allocator
	free_table :: proc(m: ^map[string]Style_Fields, alloc: runtime.Allocator) {
		for k, v in m^ {
			fields_free(v, alloc)
			delete(k, alloc)
		}
		delete(m^)
	}
	free_table(&sc.shapes, a)
	free_table(&sc.classes, a)
	free_table(&sc.elements, a)
	free_table(&sc.connectors, a)
	for k, inner in sc.element_labels {
		for sk, sv in inner {
			delete(sk, a)
			delete(sv, a)
		}
		delete(inner)
		delete(k, a)
	}
	delete(sc.element_labels)
	for k, v in sc.connector_labels {
		delete(k, a)
		delete(v, a)
	}
	delete(sc.connector_labels)
	if len(sc.font_family) > 0 {delete(sc.font_family, a)}
	sc^ = {}
}

@(private)
table_fill :: proc(dst: ^map[string]Style_Fields, src: []Style_Entry, a: runtime.Allocator, bytes: ^u64) -> Error {
	for e in src {
		if _, dup := dst[e.id]; dup {return .Bad_Input}
		if !fields_valid(e.fields) {return .Bad_Input}
		key, kerr := strings.clone(e.id, a)
		if kerr != nil {return .Allocation}
		f, ok := fields_clone(e.fields, a, bytes)
		if !ok {
			delete(key, a)
			return .Allocation
		}
		if map_insert(dst, key, f) == nil {
			fields_free(f, a)
			delete(key, a)
			return .Allocation
		}
		bytes^ += u64(len(key)) + size_of(Style_Fields)
	}
	return .None
}

// Connector labels: id -> text. Every allocation result is checked, so a one-shot
// allocator failure returns `.Allocation` with everything copied so far owned by `dst`.
@(private)
labels_fill :: proc(dst: ^map[string]string, src: []Label_Entry, a: runtime.Allocator, total: ^int, bytes: ^u64, limit: int) -> Error {
	for e in src {
		if !text.utf8_strict_valid(e.text) {return .Bad_Input}
		if len(e.text) > limit - total^ {return .Limit} // checked before any copy
		if _, dup := dst[e.id]; dup {return .Bad_Input}
		key, kerr := strings.clone(e.id, a)
		if kerr != nil {return .Allocation}
		val, verr := strings.clone(e.text, a)
		if verr != nil {
			delete(key, a)
			return .Allocation
		}
		if map_insert(dst, key, val) == nil {
			delete(val, a)
			delete(key, a)
			return .Allocation
		}
		total^ += len(e.text)
		bytes^ += u64(len(key) + len(val))
	}
	return .None
}

// Element labels: id -> (slot -> text). Two levels instead of an encoded `id NUL slot` key,
// so IDs and slots containing any byte (including NUL) can never collide, and lookup needs
// no scratch buffer or allocation.
@(private)
element_labels_fill :: proc(dst: ^map[string]map[string]string, src: []Label_Entry, a: runtime.Allocator, total: ^int, bytes: ^u64, limit: int) -> Error {
	for e in src {
		if !text.utf8_strict_valid(e.text) {return .Bad_Input}
		if len(e.text) > limit - total^ {return .Limit}
		inner := &dst[e.id]
		if inner == nil {
			key, kerr := strings.clone(e.id, a)
			if kerr != nil {return .Allocation}
			if map_insert(dst, key, make(map[string]string, a)) == nil {
				delete(key, a)
				return .Allocation
			}
			bytes^ += u64(len(key))
			inner = &dst[e.id]
			if inner == nil {return .Allocation}
		}
		if _, dup := inner^[e.slot]; dup {return .Bad_Input}
		skey, serr := strings.clone(e.slot, a)
		if serr != nil {return .Allocation}
		val, verr := strings.clone(e.text, a)
		if verr != nil {
			delete(skey, a)
			return .Allocation
		}
		if map_insert(inner, skey, val) == nil {
			delete(val, a)
			delete(skey, a)
			return .Allocation
		}
		total^ += len(e.text)
		bytes^ += u64(len(skey) + len(val))
	}
	return .None
}

// Copies `in` into `sc` (a zero value). On error `sc` still owns whatever was copied:
// call `sidecar_destroy`.
sidecar_build :: proc(sc: ^Sidecar, in_: ^Sidecar_Input, limits: Limits, a: runtime.Allocator) -> Error {
	sc^ = {}
	sc.allocator = a
	sc.shapes = make(map[string]Style_Fields, a)
	sc.classes = make(map[string]Style_Fields, a)
	sc.elements = make(map[string]Style_Fields, a)
	sc.connectors = make(map[string]Style_Fields, a)
	sc.element_labels = make(map[string]map[string]string, a)
	sc.connector_labels = make(map[string]string, a)
	if in_ == nil {return .None}
	if e := table_fill(&sc.shapes, in_.shapes, a, &sc.bytes); e != .None {return e}
	if e := table_fill(&sc.classes, in_.classes, a, &sc.bytes); e != .None {return e}
	if e := table_fill(&sc.elements, in_.elements, a, &sc.bytes); e != .None {return e}
	if e := table_fill(&sc.connectors, in_.connectors, a, &sc.bytes); e != .None {return e}
	if e := element_labels_fill(&sc.element_labels, in_.element_labels, a, &sc.label_bytes, &sc.bytes, limits.label_bytes); e != .None {return e}
	if e := labels_fill(&sc.connector_labels, in_.connector_labels, a, &sc.label_bytes, &sc.bytes, limits.label_bytes); e != .None {return e}
	if sc.label_bytes > limits.label_bytes {return .Limit}
	if len(in_.font_family) > text.MAX_FAMILY_BYTES || !text.utf8_strict_valid(in_.font_family) {return .Bad_Input}
	if len(in_.font_family) > 0 {
		fam, ferr := strings.clone(in_.font_family, a)
		if ferr != nil {return .Allocation}
		sc.font_family = fam
	}
	return .None
}

// The element label of a slot, or false. Allocation free.
sidecar_element_label :: proc(sc: ^Sidecar, id, slot: string) -> (string, bool) {
	if inner, ok := sc.element_labels[id]; ok {
		if v, ok2 := inner[slot]; ok2 {return v, true}
	}
	return "", false
}

sidecar_connector_label :: proc(sc: ^Sidecar, id: string) -> (string, bool) {
	if v, ok := sc.connector_labels[id]; ok {return v, true}
	return "", false
}

@(private)
overlay_fields :: proc(dst: ^Style_Fields, src: Style_Fields) {
	if _, ok := src.fill.?; ok {dst.fill = src.fill}
	if _, ok := src.stroke.?; ok {dst.stroke = src.stroke}
	if _, ok := src.opacity.?; ok {dst.opacity = src.opacity}
	if _, ok := src.cap.?; ok {dst.cap = src.cap}
	if _, ok := src.join.?; ok {dst.join = src.join}
	if _, ok := src.miter_limit.?; ok {dst.miter_limit = src.miter_limit}
	if _, ok := src.dash_preset.?; ok {dst.dash_preset = src.dash_preset}
	if _, ok := src.dash_array.?; ok {dst.dash_array = src.dash_array}
	if _, ok := src.dash_phase.?; ok {dst.dash_phase = src.dash_phase}
	if _, ok := src.font_size.?; ok {dst.font_size = src.font_size}
}

// Same presence semantics as `dg.resolve_style`: the shape defaults (only when the shape
// exists), then class ancestors to child, then the inline style. A missing or repeated class
// and STYLE_CHAIN_MAX end the walk. The returned fields borrow from `sc`.
resolve_fields :: proc(
	doc: ^dg.Diagram_Doc,
	sc: ^Sidecar,
	shape_id: string,
	has_shape: bool,
	class: Maybe(string),
	inline_id: string,
	connector: bool,
) -> Style_Fields {
	result: Style_Fields
	if has_shape {
		if f, ok := sc.shapes[shape_id]; ok {overlay_fields(&result, f)}
	}
	chain: [dg.STYLE_CHAIN_MAX]^dg.Style_Class
	n := 0
	current := class
	walk: for n < dg.STYLE_CHAIN_MAX {
		id, has := current.?
		if !has {break}
		for i in 0 ..< n {
			if chain[i].id == id {break walk}
		}
		found: ^dg.Style_Class
		for i in 0 ..< len(doc.styles) {
			if doc.styles[i].id == id {
				found = &doc.styles[i]
				break
			}
		}
		if found == nil {break}
		chain[n] = found
		n += 1
		current = found.extends
	}
	for i := n - 1; i >= 0; i -= 1 {
		if f, ok := sc.classes[chain[i].id]; ok {overlay_fields(&result, f)}
	}
	table := sc.connectors if connector else sc.elements
	if f, ok := table[inline_id]; ok {overlay_fields(&result, f)}
	return result
}

// Dash pattern in logical points (zoom applied once) and phase. An explicit array, even an
// empty one, overrides presets. Dashed is [6, 4], dotted [1, 3], a missing shape [6, 4].
// Any nonfinite or nonpositive entry selects solid. `out` is cleared first.
resolve_dash :: proc(f: ^Style_Fields, missing_shape: bool, zoom: f64, out: ^[dynamic]f64) -> (phase: f64, ok: bool) #optional_ok {
	clear(out)
	base: []f64
	explicit, has_explicit := f.dash_array.?
	if has_explicit {
		base = explicit
	} else {
		preset := Dash_Preset.Solid
		if pr, pok := f.dash_preset.?; pok {preset = pr}
		switch preset {
		case .Dashed:
			base = []f64{6, 4}
		case .Dotted:
			base = []f64{1, 3}
		case .Solid:
			if missing_shape {base = []f64{6, 4}}
		}
	}
	if len(base) == 0 {return 0, true}
	for d in base {
		if !dg.is_finite(d) || !(d > 0) {return 0, true}
	}
	// Reserve first (checked): the appends below cannot fail, so no truncated pattern.
	if reserve(out, len(base)) != nil {return 0, false}
	for d in base {
		append(out, d * zoom)
	}
	if p, pok := f.dash_phase.?; pok && dg.is_finite(p) {
		return p * zoom, true
	}
	return 0, true
}

stroke_style_of :: proc(f: ^Style_Fields, width_pt: f64, dash: []f64, phase: f64) -> paths.Stroke_Style {
	s := paths.stroke_style(width_pt)
	cap := Cap.Butt
	if c, ok := f.cap.?; ok {cap = c}
	switch cap {
	case .Butt:
		s.cap = .Butt
	case .Round:
		s.cap = .Round
	case .Square:
		s.cap = .Square
	}
	join := Join.Miter
	if j, ok := f.join.?; ok {join = j}
	switch join {
	case .Miter:
		s.join = .Miter
	case .Round:
		s.join = .Round
	case .Bevel:
		s.join = .Bevel
	}
	// Gekko refuses a limit below one, where no corner can miter. One bevels every corner, so a
	// document value such as 0.5 still draws.
	if m, ok := f.miter_limit.?; ok {s.miter_limit = max(m, 1.0)}
	s.dash = dash
	s.phase = phase
	return s
}

// Opacity of resolved fields, default one.
opacity_of :: proc(f: ^Style_Fields) -> f64 {
	if o, ok := f.opacity.?; ok {return o}
	return 1.0
}
