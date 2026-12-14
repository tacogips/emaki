// encode.odin: typed model -> canonical JSONL, a port of serialize_doc_jsonl.
//
// Each record is first rebuilt as a Value object exactly as serde_json::to_value would produce it
// from the Rust model (typed fields, then flattened extras with last-wins on collisions), then
// normalized by the same rules as normalize_known (quantized numbers, dropped defaults), then
// printed with `k` first, the preferred keys in their listed order and the remaining keys sorted
// by bytes. Each record uses its own scratch region, freed before the next record starts.
package emaki_diagram_io

import dg "../diagram"
import edit "../diagram_edit"
import "core:math"
import "core:mem"
import "core:unicode/utf8"

Writer :: struct {
	a:      mem.Allocator, // result allocator
	ra:     mem.Allocator, // scratch allocator of the record being built
	out:    Buf,
	err:    Jsonl_Error,
	failed: bool,
}

w_fail :: proc(w: ^Writer, status: Status, parts: ..string) -> bool {
	if w.failed {return false}
	w.failed = true
	err_build(&w.err, w.a, status, 0, false, ..parts)
	return false
}

w_oom :: proc(w: ^Writer) -> bool {
	if w.failed {return false}
	w.failed = true
	err_static(&w.err, .Out_Of_Memory, 0, false, "out of memory")
	return false
}

// Maps a sticky buffer failure to a diagnostic.
w_check :: proc(w: ^Writer, b: ^Buf) -> bool {
	switch b.fail {
	case .None:
		return true
	case .Oom:
		return w_oom(w)
	case .Capacity:
		return w_fail(w, .Capacity, "output exceeds the addressable size")
	case .Bad_Utf8:
		return w_fail(w, .Invalid_Input, "a string in the document is not valid UTF-8")
	}
	return false
}

Members :: [dynamic]Member

// Allocation failure is reported through w (sticky) and the ok result; callers must propagate it.
members_make :: proc(w: ^Writer, hint: int) -> (ms: Members, ok: bool) {
	if hint <= 0 {
		ms.allocator = w.ra
		return ms, true
	}
	m, err := make(Members, 0, hint, w.ra)
	if err != nil {return nil, w_oom(w)}
	return m, true
}

mput :: proc(w: ^Writer, ms: ^Members, key: string, v: Value) -> bool {
	if _, err := append(ms, Member{key = key, val = v}); err != nil {return w_oom(w)}
	return true
}

// Sorts and applies last-wins, as inserting into a BTreeMap one by one would.
members_finish :: proc(w: ^Writer, ms: ^Members) -> (obj: []Member, ok: bool) {
	res, good := members_canonical(w.ra, ms[:])
	if !good {return nil, w_oom(w)}
	return res, true
}

// Stored opaque bytes back to a Value (canonical re-read).
enc_opaque :: proc(w: ^Writer, o: edit.Opaque, field: string) -> (v: Value, ok: bool) {
	if len(o.bytes) == 0 {
		return v, w_fail(w, .Invalid_Input, "opaque value of `", field, "` is empty")
	}
	if !utf8.valid_string(string(o.bytes)) {
		return v, w_fail(w, .Invalid_Input, "opaque value of `", field, "` is not valid UTF-8")
	}
	p := parser_make(string(o.bytes), w.ra, true)
	val, good := parse_document(&p)
	if good {return val, true}
	#partial switch p.code {
	case .Oom:
		return v, w_oom(w)
	case .Recursion:
		return v, w_fail(w, .Depth, "opaque value of `", field, "` nests too deeply")
	}
	return v, w_fail(w, .Invalid_Input, "opaque value of `", field, "` is not one valid JSON value: ", syn_text(p.code))
}

enc_extras :: proc(w: ^Writer, ms: ^Members, extras: []edit.Extra_Entry) -> bool {
	for x in extras {
		v, ok := enc_opaque(w, x.value, x.key)
		if !ok {return false}
		if !mput(w, ms, x.key, v) {return false}
	}
	return true
}

put_opt_str :: proc(w: ^Writer, ms: ^Members, key: string, m: Maybe(string)) -> bool {
	if s, has := m.?; has {return mput(w, ms, key, v_str(s))}
	return true
}

put_opt_f64 :: proc(w: ^Writer, ms: ^Members, key: string, m: Maybe(f64)) -> bool {
	if f, has := m.?; has {return mput(w, ms, key, v_f64(f))}
	return true
}

put_opt_bool :: proc(w: ^Writer, ms: ^Members, key: string, m: Maybe(bool)) -> bool {
	if b, has := m.?; has {return mput(w, ms, key, v_bool(b))}
	return true
}

put_opt_opaque :: proc(w: ^Writer, ms: ^Members, key: string, m: Maybe(edit.Opaque)) -> bool {
	if o, has := m.?; has {
		v, ok := enc_opaque(w, o, key)
		if !ok {return false}
		return mput(w, ms, key, v)
	}
	return true
}

f64_array :: proc(w: ^Writer, vals: []f64) -> (v: Value, ok: bool) {
	if len(vals) == 0 {return Value{kind = .Array}, true}
	items, err := make([]Value, len(vals), w.ra)
	if err != nil {return v, w_oom(w)}
	for i in 0 ..< len(vals) {items[i] = v_f64(vals[i])}
	return Value{kind = .Array, items = items}, true
}

// ---------------------------------------------------------------------------------------
// Typed records to Value objects
// ---------------------------------------------------------------------------------------

enc_style :: proc(w: ^Writer, s: ^edit.Visual_Style) -> (v: Value, ok: bool) {
	ms, mok := members_make(w, 24)
	if !mok {return v, false}
	if !put_opt_str(w, &ms, "fill", s.fill) {return v, false}
	if !put_opt_str(w, &ms, "stroke", s.stroke) {return v, false}
	if !put_opt_f64(w, &ms, "strokeWidth", s.stroke_width) {return v, false}
	if !put_opt_str(w, &ms, "strokeCap", s.stroke_cap) {return v, false}
	if !put_opt_str(w, &ms, "strokeJoin", s.stroke_join) {return v, false}
	if !put_opt_f64(w, &ms, "strokeMiterLimit", s.stroke_miter_limit) {return v, false}
	if arr, has := s.stroke_dash_array.?; has {
		av, aok := f64_array(w, arr)
		if !aok {return v, false}
		if !mput(w, &ms, "strokeDashArray", av) {return v, false}
	}
	if !put_opt_f64(w, &ms, "strokeDashOffset", s.stroke_dash_offset) {return v, false}
	if !put_opt_opaque(w, &ms, "dash", s.dash) {return v, false}
	if !put_opt_f64(w, &ms, "cornerRadius", s.corner_radius) {return v, false}
	if !put_opt_f64(w, &ms, "opacity", s.opacity) {return v, false}
	if !put_opt_str(w, &ms, "color", s.color) {return v, false}
	if !put_opt_f64(w, &ms, "fontSize", s.font_size) {return v, false}
	if !put_opt_str(w, &ms, "fontFamily", s.font_family) {return v, false}
	if !put_opt_opaque(w, &ms, "fontWeight", s.font_weight) {return v, false}
	if !put_opt_str(w, &ms, "fontStyle", s.font_style) {return v, false}
	if !put_opt_f64(w, &ms, "lineHeight", s.line_height) {return v, false}
	if !put_opt_f64(w, &ms, "letterSpacing", s.letter_spacing) {return v, false}
	if !put_opt_str(w, &ms, "textAlign", s.text_align) {return v, false}
	if !put_opt_str(w, &ms, "textDecoration", s.text_decoration) {return v, false}
	if !put_opt_str(w, &ms, "verticalAlign", s.vertical_align) {return v, false}
	if !enc_extras(w, &ms, s.extra) {return v, false}
	obj, fok := members_finish(w, &ms)
	if !fok {return v, false}
	return Value{kind = .Object, members = obj}, true
}

put_opt_style :: proc(w: ^Writer, ms: ^Members, key: string, m: Maybe(edit.Visual_Style)) -> bool {
	if st, has := m.?; has {
		sv, ok := enc_style(w, &st)
		if !ok {return false}
		return mput(w, ms, key, sv)
	}
	return true
}

enc_style_class :: proc(w: ^Writer, s: ^edit.Style_Class) -> (obj: []Member, ok: bool) {
	ms, mok := members_make(w, 8)
	if !mok {return nil, false}
	if !mput(w, &ms, "id", v_str(s.id)) {return nil, false}
	if !put_opt_str(w, &ms, "extends", s.extends) {return nil, false}
	sv, sok := enc_style(w, &s.style)
	if !sok {return nil, false}
	if !mput(w, &ms, "style", sv) {return nil, false}
	if !enc_extras(w, &ms, s.extra) {return nil, false}
	return members_finish(w, &ms)
}

enc_scene :: proc(w: ^Writer, s: ^edit.Scene) -> (obj: []Member, ok: bool) {
	ms, mok := members_make(w, 8)
	if !mok {return nil, false}
	if !mput(w, &ms, "id", v_str(s.id)) {return nil, false}
	if !mput(w, &ms, "name", v_str(s.name)) {return nil, false}
	if !put_opt_str(w, &ms, "kind", s.kind) {return nil, false}
	if !put_opt_str(w, &ms, "order", s.order) {return nil, false}
	if sr, has := s.routing.?; has {
		rm, rmok := members_make(w, 2)
		if !rmok {return nil, false}
		if !mput(w, &rm, "routing", v_str(ROUTING_NAMES[int(sr.routing)])) {return nil, false}
		if !put_opt_bool(w, &rm, "avoid", sr.avoid) {return nil, false}
		robj, rok := members_finish(w, &rm)
		if !rok {return nil, false}
		if !mput(w, &ms, "routing", Value{kind = .Object, members = robj}) {return nil, false}
	}
	if !enc_extras(w, &ms, s.extra) {return nil, false}
	return members_finish(w, &ms)
}

enc_adj :: proc(w: ^Writer, adj: []dg.Adj_Entry) -> (v: Value, ok: bool) {
	if len(adj) == 0 {return Value{kind = .Object}, true}
	ms, mok := members_make(w, len(adj))
	if !mok {return v, false}
	for e in adj {
		if !mput(w, &ms, e.name, v_i64(e.value)) {return v, false}
	}
	obj, fok := members_finish(w, &ms)
	if !fok {return v, false}
	return Value{kind = .Object, members = obj}, true
}

enc_labels :: proc(w: ^Writer, labels: []edit.Label_Entry) -> (v: Value, ok: bool) {
	if len(labels) == 0 {return Value{kind = .Object}, true}
	ms, mok := members_make(w, len(labels))
	if !mok {return v, false}
	for e in labels {
		if !mput(w, &ms, e.key, v_str(e.value)) {return v, false}
	}
	obj, fok := members_finish(w, &ms)
	if !fok {return v, false}
	return Value{kind = .Object, members = obj}, true
}

enc_element :: proc(w: ^Writer, el: ^edit.Element) -> (obj: []Member, ok: bool) {
	ms, mok := members_make(w, 24)
	if !mok {return nil, false}
	if !mput(w, &ms, "id", v_str(el.id)) {return nil, false}
	if !put_opt_str(w, &ms, "s", el.scene) {return nil, false}
	if !mput(w, &ms, "shape", v_str(el.shape)) {return nil, false}
	if !mput(w, &ms, "x", v_f64(el.x)) {return nil, false}
	if !mput(w, &ms, "y", v_f64(el.y)) {return nil, false}
	if !mput(w, &ms, "w", v_f64(el.w)) {return nil, false}
	if !mput(w, &ms, "h", v_f64(el.h)) {return nil, false}
	if !mput(w, &ms, "rot", v_f64(el.rot)) {return nil, false}
	if !mput(w, &ms, "flipX", v_bool(el.flip_x)) {return nil, false}
	if !mput(w, &ms, "flipY", v_bool(el.flip_y)) {return nil, false}
	if !mput(w, &ms, "z", v_str(el.z)) {return nil, false}
	av, aok := enc_adj(w, el.adj)
	if !aok {return nil, false}
	if !mput(w, &ms, "adj", av) {return nil, false}
	if !put_opt_str(w, &ms, "class", el.class) {return nil, false}
	if !put_opt_style(w, &ms, "style", el.style) {return nil, false}
	lv, lok := enc_labels(w, el.labels)
	if !lok {return nil, false}
	if !mput(w, &ms, "labels", lv) {return nil, false}
	if !mput(w, &ms, "hidden", v_bool(el.hidden)) {return nil, false}
	if !mput(w, &ms, "locked", v_bool(el.locked)) {return nil, false}
	if !put_opt_str(w, &ms, "name", el.name) {return nil, false}
	if lb, has := el.label_bounds.?; has {
		bv, bok := f64_array(w, lb[:])
		if !bok {return nil, false}
		if !mput(w, &ms, "labelBounds", bv) {return nil, false}
	}
	if !put_opt_str(w, &ms, "textResize", el.text_resize) {return nil, false}
	if !put_opt_f64(w, &ms, "textPadding", el.text_padding) {return nil, false}
	if !enc_extras(w, &ms, el.extra) {return nil, false}
	return members_finish(w, &ms)
}

enc_endpoint :: proc(w: ^Writer, ep: edit.Endpoint, field: string) -> (v: Value, ok: bool) {
	ms, mok := members_make(w, 6)
	if !mok {return v, false}
	switch x in ep {
	case edit.Attached_Ep:
		if !mput(w, &ms, "el", v_str(x.el)) {return v, false}
		if !mput(w, &ms, "port", v_str(x.port)) {return v, false}
		if !put_opt_f64(w, &ms, "pos", x.pos) {return v, false}
		if !enc_extras(w, &ms, x.extra) {return v, false}
	case edit.Free_Ep:
		pt := x.pt
		pv, pok := f64_array(w, pt[:])
		if !pok {return v, false}
		if !mput(w, &ms, "pt", pv) {return v, false}
		if !enc_extras(w, &ms, x.extra) {return v, false}
	case nil:
		return v, w_fail(w, .Invalid_Input, "connector endpoint `", field, "` is not set")
	}
	obj, fok := members_finish(w, &ms)
	if !fok {return v, false}
	return Value{kind = .Object, members = obj}, true
}

enc_connector :: proc(w: ^Writer, c: ^edit.Connector) -> (obj: []Member, ok: bool) {
	ms, mok := members_make(w, 20)
	if !mok {return nil, false}
	if !mput(w, &ms, "id", v_str(c.id)) {return nil, false}
	if !put_opt_str(w, &ms, "s", c.scene) {return nil, false}
	fv, fok := enc_endpoint(w, c.from, "from")
	if !fok {return nil, false}
	if !mput(w, &ms, "from", fv) {return nil, false}
	tv, tok := enc_endpoint(w, c.to, "to")
	if !tok {return nil, false}
	if !mput(w, &ms, "to", tv) {return nil, false}
	if !mput(w, &ms, "routing", v_str(ROUTING_NAMES[int(c.routing)])) {return nil, false}
	if !mput(w, &ms, "axis", v_str(AXIS_NAMES[int(c.axis)])) {return nil, false}
	if !put_opt_f64(w, &ms, "bend", c.bend) {return nil, false}
	if !put_opt_f64(w, &ms, "lane", c.lane) {return nil, false}
	if !put_opt_bool(w, &ms, "avoid", c.avoid) {return nil, false}
	wp: Value
	wp.kind = .Array
	if len(c.waypoints) > 0 {
		items, err := make([]Value, len(c.waypoints), w.ra)
		if err != nil {return nil, w_oom(w)}
		for i in 0 ..< len(c.waypoints) {
			pt := c.waypoints[i]
			pv, pok := f64_array(w, pt[:])
			if !pok {return nil, false}
			items[i] = pv
		}
		wp.items = items
	}
	if !mput(w, &ms, "waypoints", wp) {return nil, false}
	hm, hmok := members_make(w, 2)
	if !hmok {return nil, false}
	if h, has := c.heads.start.?; has {
		if !mput(w, &hm, "start", v_str(HEAD_NAMES[int(h)])) {return nil, false}
	}
	if h, has := c.heads.end.?; has {
		if !mput(w, &hm, "end", v_str(HEAD_NAMES[int(h)])) {return nil, false}
	}
	hobj, hok := members_finish(w, &hm)
	if !hok {return nil, false}
	if !mput(w, &ms, "heads", Value{kind = .Object, members = hobj}) {return nil, false}
	if !put_opt_str(w, &ms, "label", c.label) {return nil, false}
	if !put_opt_f64(w, &ms, "labelPos", c.label_pos) {return nil, false}
	if lo, has := c.label_offset.?; has {
		lv, lok := f64_array(w, lo[:])
		if !lok {return nil, false}
		if !mput(w, &ms, "labelOffset", lv) {return nil, false}
	}
	if !mput(w, &ms, "z", v_str(c.z)) {return nil, false}
	if !put_opt_str(w, &ms, "class", c.class) {return nil, false}
	if !put_opt_style(w, &ms, "style", c.style) {return nil, false}
	if !enc_extras(w, &ms, c.extra) {return nil, false}
	return members_finish(w, &ms)
}

// ---------------------------------------------------------------------------------------
// normalize_known
// ---------------------------------------------------------------------------------------

// serde_json Number -> quantized number (see jsonl.rs `number`).
round_number :: proc(v: ^Value, scale: f64) {
	n, isnum := as_f64(v^)
	if !isnum {return}
	r := math.round(n * scale) / scale
	if r == 0 {
		v^ = v_u64(0)
		return
	}
	if r == math.trunc(r) && r >= -9223372036854775808.0 && r <= 9223372036854775808.0 {
		if r >= 9223372036854775808.0 {
			v^ = v_i64(max(i64)) // `rounded as i64` saturates
		} else {
			v^ = v_i64(i64(r))
		}
		return
	}
	if f64_finite(r) {v^ = Value{kind = .Float, bits = transmute(u64)r}}
}

round_value :: proc(v: ^Value, scale: f64) {
	#partial switch v.kind {
	case .Array:
		for i in 0 ..< len(v.items) {
			round_value(&v.items[i], scale)
		}
	case .UInt, .NegInt, .Float:
		round_number(v, scale)
	}
}

remove_member :: proc(o: []Member, i: int) -> []Member {
	copy(o[i:], o[i + 1:])
	return o[:len(o) - 1]
}

remove_key :: proc(o: []Member, key: string) -> []Member {
	i := find_member(o, key)
	if i < 0 {return o}
	return remove_member(o, i)
}

EL_COORDS := [7]string{"x", "y", "w", "h", "rot", "labelBounds", "textPadding"}
CONN_COORDS := [3]string{"lane", "waypoints", "labelOffset"}
EL_FLAGS := [4]string{"flipX", "flipY", "hidden", "locked"}

round_key :: proc(o: []Member, key: string, scale: f64) {
	i := find_member(o, key)
	if i >= 0 {round_value(&o[i].val, scale)}
}

is_empty_object :: proc(v: Value) -> bool {
	return v.kind == .Object && len(v.members) == 0
}

norm_known :: proc(obj: []Member, kind: string, omit_scene: bool) -> []Member {
	o := obj
	if kind == "el" {
		for key in EL_COORDS {round_key(o, key, 100)}
	} else if kind == "conn" {
		for key in CONN_COORDS {round_key(o, key, 100)}
	}
	if kind == "conn" {
		round_key(o, "bend", 10000)
		round_key(o, "labelPos", 10000)
		for key in ([2]string{"from", "to"}) {
			i := find_member(o, key)
			if i >= 0 && o[i].val.kind == .Object {
				round_key(o[i].val.members, "pt", 100)
				round_key(o[i].val.members, "pos", 10000)
			}
		}
	}
	si := find_member(o, "style")
	if si >= 0 && o[si].val.kind == .Object {
		round_key(o[si].val.members, "opacity", 10000)
	}
	if omit_scene {o = remove_key(o, "s")}
	if kind == "el" {
		for key in EL_FLAGS {
			i := find_member(o, key)
			if i >= 0 && o[i].val.kind == .Bool && o[i].val.bits == 0 {o = remove_member(o, i)}
		}
		ri := find_member(o, "rot")
		if ri >= 0 {
			if f, isnum := as_f64(o[ri].val); isnum && f == 0 {o = remove_member(o, ri)}
		}
		for key in ([2]string{"adj", "labels"}) {
			i := find_member(o, key)
			if i >= 0 && is_empty_object(o[i].val) {o = remove_member(o, i)}
		}
	}
	if kind == "conn" {
		i := find_member(o, "waypoints")
		if i >= 0 && o[i].val.kind == .Array && len(o[i].val.items) == 0 {o = remove_member(o, i)}
	}
	sj := find_member(o, "style")
	if sj >= 0 && is_empty_object(o[sj].val) {o = remove_member(o, sj)}
	return o
}

// ---------------------------------------------------------------------------------------
// Record output
// ---------------------------------------------------------------------------------------

HEADER_KEYS := [4]string{"v", "id", "title", "libraries"}
STYLE_KEYS := [3]string{"id", "extends", "style"}
SCENE_KEYS := [5]string{"id", "name", "kind", "order", "routing"}
EL_KEYS := [21]string {
	"id", "s", "shape", "x", "y", "w", "h", "rot", "flipX", "flipY", "z", "adj", "class", "style", "labels", "hidden",
	"locked", "name", "labelBounds", "textResize", "textPadding",
}
CONN_KEYS := [17]string{"id", "s", "from", "to", "routing", "axis", "bend", "lane", "avoid", "waypoints", "heads", "label", "labelPos", "labelOffset", "z", "class", "style"}

// One record without its line terminator: `k` first, preferred keys, then the rest by bytes.
emit_record :: proc(b: ^Buf, kind: string, obj: []Member, keys: []string) {
	o := remove_key(obj, "k")
	buf_str(b, "{\"k\":")
	print_string(b, kind)
	for key in keys {
		i := find_member(o, key)
		if i < 0 {continue}
		buf_put(b, ',')
		print_string(b, o[i].key)
		buf_put(b, ':')
		print_value(b, o[i].val)
		o = remove_member(o, i)
	}
	for m in o {
		buf_put(b, ',')
		print_string(b, m.key)
		buf_put(b, ':')
		print_value(b, m.val)
	}
	buf_put(b, '}')
}

// Records written straight to the result buffer.
write_record :: proc(w: ^Writer, kind: string, obj: []Member, keys: []string) -> bool {
	emit_record(&w.out, kind, obj, keys)
	buf_put(&w.out, '\n')
	return w_check(w, &w.out)
}

write_header :: proc(w: ^Writer, doc: ^edit.Doc) -> bool {
	rec: edit.Region
	edit.region_init(&rec, w.a)
	defer edit.region_free(&rec)
	w.ra = edit.region_allocator(&rec)
	defer w.ra = {}
	ms, mok := members_make(w, 8)
	if !mok {return false}
	if !mput(w, &ms, "v", v_u64(u64(doc.v))) {return false}
	if !mput(w, &ms, "id", v_str(doc.id)) {return false}
	if !mput(w, &ms, "title", v_str(doc.title)) {return false}
	libs: Value
	libs.kind = .Array
	if len(doc.libraries) > 0 {
		items, err := make([]Value, len(doc.libraries), w.ra)
		if err != nil {return w_oom(w)}
		for i in 0 ..< len(doc.libraries) {items[i] = v_str(doc.libraries[i])}
		libs.items = items
	}
	if !mput(w, &ms, "libraries", libs) {return false}
	if !enc_extras(w, &ms, doc.extra) {return false}
	obj, ok := members_finish(w, &ms)
	if !ok {return false}
	obj = remove_key(obj, "styles")
	obj = remove_key(obj, "scenes")
	obj = remove_key(obj, "elements")
	obj = remove_key(obj, "connectors")
	obj = remove_key(obj, "unknown_records")
	obj = remove_key(obj, "unknownRecords")
	obj = norm_known(obj, "doc", false)
	return write_record(w, "doc", obj, HEADER_KEYS[:])
}

write_style_class :: proc(w: ^Writer, s: ^edit.Style_Class) -> bool {
	rec: edit.Region
	edit.region_init(&rec, w.a)
	defer edit.region_free(&rec)
	w.ra = edit.region_allocator(&rec)
	defer w.ra = {}
	obj, ok := enc_style_class(w, s)
	if !ok {return false}
	obj = norm_known(obj, "style", false)
	return write_record(w, "style", obj, STYLE_KEYS[:])
}

write_scene :: proc(w: ^Writer, s: ^edit.Scene) -> bool {
	rec: edit.Region
	edit.region_init(&rec, w.a)
	defer edit.region_free(&rec)
	w.ra = edit.region_allocator(&rec)
	defer w.ra = {}
	obj, ok := enc_scene(w, s)
	if !ok {return false}
	obj = norm_known(obj, "scene", false)
	return write_record(w, "scene", obj, SCENE_KEYS[:])
}

write_element :: proc(w: ^Writer, el: ^edit.Element, omit_scene: bool) -> bool {
	rec: edit.Region
	edit.region_init(&rec, w.a)
	defer edit.region_free(&rec)
	w.ra = edit.region_allocator(&rec)
	defer w.ra = {}
	obj, ok := enc_element(w, el)
	if !ok {return false}
	omit := false
	if omit_scene {
		sc, has := el.scene.?
		omit = !has || sc == "main"
	}
	obj = norm_known(obj, "el", omit)
	return write_record(w, "el", obj, EL_KEYS[:])
}

write_connector :: proc(w: ^Writer, c: ^edit.Connector, omit_scene: bool) -> bool {
	rec: edit.Region
	edit.region_init(&rec, w.a)
	defer edit.region_free(&rec)
	w.ra = edit.region_allocator(&rec)
	defer w.ra = {}
	obj, ok := enc_connector(w, c)
	if !ok {return false}
	omit := false
	if omit_scene {
		sc, has := c.scene.?
		omit = !has || sc == "main"
	}
	obj = norm_known(obj, "conn", omit)
	return write_record(w, "conn", obj, CONN_KEYS[:])
}

// ---------------------------------------------------------------------------------------
// Ordering
// ---------------------------------------------------------------------------------------

// Option<String> order: None before Some, then by bytes.
opt_cmp :: proc(a, b: Maybe(string)) -> int {
	x, ha := a.?
	y, hb := b.?
	if !ha && !hb {return 0}
	if !ha {return -1}
	if !hb {return 1}
	if x < y {return -1}
	if x > y {return 1}
	return 0
}

Style_Sort :: struct {
	items: []edit.Style_Class,
}

Scene_Sort :: struct {
	items: []edit.Scene,
}

Element_Sort :: struct {
	items: []edit.Element,
}

Connector_Sort :: struct {
	items: []edit.Connector,
}

Unknown_Line :: struct {
	kind:       string,
	start, end: int,
}

Unknown_Sort :: struct {
	lines: []Unknown_Line,
	bytes: []byte,
}

style_less :: proc(data: rawptr, a, b: int) -> bool {
	s := (^Style_Sort)(data)
	return s.items[a].id < s.items[b].id
}

scene_less :: proc(data: rawptr, a, b: int) -> bool {
	s := (^Scene_Sort)(data)
	c := opt_cmp(s.items[a].order, s.items[b].order)
	if c != 0 {return c < 0}
	return s.items[a].id < s.items[b].id
}

element_less :: proc(data: rawptr, a, b: int) -> bool {
	s := (^Element_Sort)(data)
	c := opt_cmp(s.items[a].scene, s.items[b].scene)
	if c != 0 {return c < 0}
	if s.items[a].z != s.items[b].z {return s.items[a].z < s.items[b].z}
	return s.items[a].id < s.items[b].id
}

connector_less :: proc(data: rawptr, a, b: int) -> bool {
	s := (^Connector_Sort)(data)
	c := opt_cmp(s.items[a].scene, s.items[b].scene)
	if c != 0 {return c < 0}
	if s.items[a].z != s.items[b].z {return s.items[a].z < s.items[b].z}
	return s.items[a].id < s.items[b].id
}

unknown_less :: proc(data: rawptr, a, b: int) -> bool {
	s := (^Unknown_Sort)(data)
	la := s.lines[a]
	lb := s.lines[b]
	if la.kind != lb.kind {return la.kind < lb.kind}
	return string(s.bytes[la.start:la.end]) < string(s.bytes[lb.start:lb.end])
}

// Stable order of 0..<n under `less`, allocated from `ga`.
sorted_order :: proc(w: ^Writer, ga: mem.Allocator, n: int, data: rawptr, less: Index_Less) -> (idx: []int, ok: bool) {
	if n == 0 {return nil, true}
	order, e1 := make([]int, n, ga)
	if e1 != nil {return nil, w_oom(w)}
	tmp, e2 := make([]int, n, ga)
	if e2 != nil {return nil, w_oom(w)}
	for i in 0 ..< n {order[i] = i}
	sort_indices(order, tmp, data, less)
	return order, true
}

write_unknown :: proc(w: ^Writer, doc: ^edit.Doc, ga: mem.Allocator) -> bool {
	n := len(doc.unknown_records)
	if n == 0 {return true}
	stage := buf_make(ga)
	lines, err := make([]Unknown_Line, n, ga)
	if err != nil {return w_oom(w)}
	for i in 0 ..< n {
		u := &doc.unknown_records[i]
		rec: edit.Region
		edit.region_init(&rec, w.a)
		w.ra = edit.region_allocator(&rec)
		defer w.ra = {}
		ms, mok := members_make(w, len(u.data))
		good := mok && enc_extras(w, &ms, u.data)
		if good {
			obj, fok := members_finish(w, &ms)
			if fok {
				obj = norm_known(obj, u.kind, false)
				start := stage.n
				emit_record(&stage, u.kind, obj, nil)
				lines[i] = Unknown_Line{u.kind, start, stage.n}
			} else {
				good = false
			}
		}
		edit.region_free(&rec)
		if !good {return false}
		if !w_check(w, &stage) {return false}
	}
	us := Unknown_Sort{lines, stage.data[:stage.n]}
	order, ok := sorted_order(w, ga, n, &us, unknown_less)
	if !ok {return false}
	for i in 0 ..< n {
		l := lines[order[i]]
		buf_bytes(&w.out, stage.data[l.start:l.end])
		buf_put(&w.out, '\n')
	}
	return w_check(w, &w.out)
}

write_doc :: proc(w: ^Writer, doc: ^edit.Doc) -> bool {
	gs: edit.Region
	edit.region_init(&gs, w.a)
	defer edit.region_free(&gs)
	ga := edit.region_allocator(&gs)

	if !write_header(w, doc) {return false}

	ss := Style_Sort{doc.styles}
	style_order, sok := sorted_order(w, ga, len(doc.styles), &ss, style_less)
	if !sok {return false}
	for i in style_order {
		if !write_style_class(w, &doc.styles[i]) {return false}
	}

	sc := Scene_Sort{doc.scenes}
	scene_order, cok := sorted_order(w, ga, len(doc.scenes), &sc, scene_less)
	if !cok {return false}
	for i in scene_order {
		if !write_scene(w, &doc.scenes[i]) {return false}
	}

	omit_scene := len(doc.scenes) == 1 && doc.scenes[0].id == "main"

	es := Element_Sort{doc.elements}
	element_order, eok := sorted_order(w, ga, len(doc.elements), &es, element_less)
	if !eok {return false}
	for i in element_order {
		if !write_element(w, &doc.elements[i], omit_scene) {return false}
	}

	cs := Connector_Sort{doc.connectors}
	conn_order, nok := sorted_order(w, ga, len(doc.connectors), &cs, connector_less)
	if !nok {return false}
	for i in conn_order {
		if !write_connector(w, &doc.connectors[i], omit_scene) {return false}
	}

	return write_unknown(w, doc, ga)
}
