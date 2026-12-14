// decode.odin: Value -> typed owned-model records, with serde's from_value semantics.
//
// Mirrors model.rs: every record struct except SceneRouting, Arrowheads and UnknownRecord uses
// serde(flatten) and therefore accepts only an object; those three derive plain structs and also
// accept the sequence form. Object members are visited in byte order of the key, so with several
// wrong fields the first in that order is the one reported. Missing required fields are reported
// afterwards in declaration order. Optional fields read null as absent; defaulted fields apply
// their default only when the key is absent.
//
// All output slices and strings live in the scratch allocator `Dec.a` (strings may borrow the
// input); the caller commits with doc_clone.
package emaki_diagram_io

import dg "../diagram"
import edit "../diagram_edit"
import "core:mem"

Dec :: struct {
	a:      mem.Allocator,
	status: Status,
	msg:    string,
}

dec_oom :: proc(d: ^Dec) -> bool {
	d.status = .Out_Of_Memory
	d.msg = ""
	return false
}

// Finishes a diagnostic built in `b`. Always returns false.
dec_finish :: proc(d: ^Dec, b: ^Buf) -> bool {
	switch b.fail {
	case .None:
		d.status = .Schema
		d.msg = buf_view(b)
	case .Capacity:
		d.status = .Capacity
		d.msg = ""
	case .Oom, .Bad_Utf8:
		d.status = .Out_Of_Memory
		d.msg = ""
	}
	return false
}

dec_msg :: proc(d: ^Dec, text: string) -> bool {
	d.status = .Schema
	d.msg = text
	return false
}

dec_missing :: proc(d: ^Dec, name: string) -> bool {
	b := buf_make(d.a)
	buf_str(&b, "missing field `")
	buf_str(&b, name)
	buf_put(&b, '`')
	return dec_finish(d, &b)
}

// Rust `{:?}` of a str (approximation of is_printable for non-ASCII).
debug_str :: proc(b: ^Buf, s: string) {
	buf_put(b, '"')
	for r in s {
		switch r {
		case '"':
			buf_str(b, "\\\"")
		case '\\':
			buf_str(b, "\\\\")
		case '\n':
			buf_str(b, "\\n")
		case '\r':
			buf_str(b, "\\r")
		case '\t':
			buf_str(b, "\\t")
		case 0:
			buf_str(b, "\\0")
		case:
			if r < 0x20 || r == 0x7F || (r >= 0x80 && r <= 0x9F) || r == 0xAD || (r >= 0x200B && r <= 0x200F) || (r >= 0x2028 && r <= 0x202E) || (r >= 0x2060 && r <= 0x206F) || r == 0xFEFF || (r >= 0xE000 && r <= 0xF8FF) {
				buf_str(b, "\\u{")
				started := false
				for shift := 28; shift >= 0; shift -= 4 {
					digit := (u32(r) >> u32(shift)) & 15
					if digit != 0 || started || shift == 0 {
						started = true
						buf_put(b, hex_lower(u8(digit)))
					}
				}
				buf_put(b, '}')
			} else {
				put_rune(b, u32(r))
			}
		}
	}
	buf_put(b, '"')
}

// serde Unexpected Display for the value kinds a Value deserializer reports.
describe :: proc(b: ^Buf, v: Value) {
	switch v.kind {
	case .Null:
		buf_str(b, "null")
	case .Bool:
		buf_str(b, "boolean `")
		buf_str(b, v.bits != 0 ? "true" : "false")
		buf_put(b, '`')
	case .UInt:
		buf_str(b, "integer `")
		buf_u64(b, v.bits)
		buf_put(b, '`')
	case .NegInt:
		buf_str(b, "integer `")
		buf_i64(b, i64(v.bits))
		buf_put(b, '`')
	case .Float:
		buf_str(b, "floating point `")
		buf_f64(b, transmute(f64)v.bits)
		buf_put(b, '`')
	case .String:
		buf_str(b, "string ")
		debug_str(b, v.s)
	case .Array:
		buf_str(b, "sequence")
	case .Object:
		buf_str(b, "map")
	}
}

dec_type_error :: proc(d: ^Dec, v: Value, expected: string) -> bool {
	b := buf_make(d.a)
	buf_str(&b, "invalid type: ")
	describe(&b, v)
	buf_str(&b, ", expected ")
	buf_str(&b, expected)
	return dec_finish(d, &b)
}

dec_int_value_error :: proc(d: ^Dec, v: Value, expected: string) -> bool {
	b := buf_make(d.a)
	buf_str(&b, "invalid value: ")
	describe(&b, v)
	buf_str(&b, ", expected ")
	buf_str(&b, expected)
	return dec_finish(d, &b)
}

dec_length_error :: proc(d: ^Dec, n: int, expected: string) -> bool {
	b := buf_make(d.a)
	buf_str(&b, "invalid length ")
	buf_u64(&b, u64(n))
	buf_str(&b, ", expected ")
	buf_str(&b, expected)
	return dec_finish(d, &b)
}

// ---------------------------------------------------------------------------------------
// Scalars
// ---------------------------------------------------------------------------------------

dec_string :: proc(d: ^Dec, v: Value, out: ^string) -> bool {
	if v.kind != .String {return dec_type_error(d, v, "a string")}
	out^ = v.s
	return true
}

dec_opt_string :: proc(d: ^Dec, v: Value, out: ^Maybe(string)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	s: string
	if !dec_string(d, v, &s) {return false}
	out^ = s
	return true
}

dec_f64 :: proc(d: ^Dec, v: Value, out: ^f64) -> bool {
	f, isnum := as_f64(v)
	if !isnum {return dec_type_error(d, v, "f64")}
	out^ = f
	return true
}

dec_opt_f64 :: proc(d: ^Dec, v: Value, out: ^Maybe(f64)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	f: f64
	if !dec_f64(d, v, &f) {return false}
	out^ = f
	return true
}

dec_bool :: proc(d: ^Dec, v: Value, out: ^bool) -> bool {
	if v.kind != .Bool {return dec_type_error(d, v, "a boolean")}
	out^ = v.bits != 0
	return true
}

dec_opt_bool :: proc(d: ^Dec, v: Value, out: ^Maybe(bool)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	x: bool
	if !dec_bool(d, v, &x) {return false}
	out^ = x
	return true
}

dec_u32 :: proc(d: ^Dec, v: Value, out: ^u32) -> bool {
	#partial switch v.kind {
	case .UInt:
		if v.bits > u64(max(u32)) {return dec_int_value_error(d, v, "u32")}
		out^ = u32(v.bits)
		return true
	case .NegInt:
		return dec_int_value_error(d, v, "u32")
	}
	return dec_type_error(d, v, "u32")
}

dec_i64 :: proc(d: ^Dec, v: Value, out: ^i64) -> bool {
	#partial switch v.kind {
	case .UInt:
		if v.bits > u64(max(i64)) {return dec_int_value_error(d, v, "i64")}
		out^ = i64(v.bits)
		return true
	case .NegInt:
		out^ = i64(v.bits)
		return true
	}
	return dec_type_error(d, v, "i64")
}

// Unit-only enum from a string or a single-key map with a null value.
dec_enum :: proc(d: ^Dec, v: Value, names: []string, out: ^int) -> bool {
	name: string
	#partial switch v.kind {
	case .String:
		name = v.s
	case .Object:
		if len(v.members) != 1 {return dec_msg(d, "invalid value: map, expected map with a single key")}
		name = v.members[0].key
	case:
		return dec_type_error(d, v, "string or map")
	}
	found := -1
	for i in 0 ..< len(names) {
		if names[i] == name {
			found = i
			break
		}
	}
	if found < 0 {
		b := buf_make(d.a)
		buf_str(&b, "unknown variant `")
		buf_str(&b, name)
		buf_str(&b, "`, expected ")
		switch len(names) {
		case 1:
			buf_put(&b, '`')
			buf_str(&b, names[0])
			buf_put(&b, '`')
		case 2:
			buf_put(&b, '`')
			buf_str(&b, names[0])
			buf_str(&b, "` or `")
			buf_str(&b, names[1])
			buf_put(&b, '`')
		case:
			buf_str(&b, "one of ")
			for i in 0 ..< len(names) {
				if i > 0 {buf_str(&b, ", ")}
				buf_put(&b, '`')
				buf_str(&b, names[i])
				buf_put(&b, '`')
			}
		}
		return dec_finish(d, &b)
	}
	if v.kind == .Object && v.members[0].val.kind != .Null {
		return dec_type_error(d, v.members[0].val, "unit")
	}
	out^ = found
	return true
}

ROUTING_NAMES := [3]string{"straight", "orthogonal", "manual"}
AXIS_NAMES := [3]string{"auto", "horizontal", "vertical"}
HEAD_NAMES := [10]string{"none", "arrow", "triangle", "dot", "open", "diamond", "diamond-open", "circle", "bar", "crow-foot"}

dec_routing :: proc(d: ^Dec, v: Value, out: ^dg.Routing_Kind) -> bool {
	idx: int
	if !dec_enum(d, v, ROUTING_NAMES[:], &idx) {return false}
	out^ = dg.Routing_Kind(idx)
	return true
}

dec_axis :: proc(d: ^Dec, v: Value, out: ^dg.Routing_Axis) -> bool {
	idx: int
	if !dec_enum(d, v, AXIS_NAMES[:], &idx) {return false}
	out^ = dg.Routing_Axis(idx)
	return true
}

dec_opt_head :: proc(d: ^Dec, v: Value, out: ^Maybe(dg.Arrowhead_Kind)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	idx: int
	if !dec_enum(d, v, HEAD_NAMES[:], &idx) {return false}
	out^ = dg.Arrowhead_Kind(idx)
	return true
}

// ---------------------------------------------------------------------------------------
// Collections
// ---------------------------------------------------------------------------------------

dec_strings :: proc(d: ^Dec, v: Value, out: ^[]string) -> bool {
	if v.kind != .Array {return dec_type_error(d, v, "a sequence")}
	if len(v.items) == 0 {
		out^ = nil
		return true
	}
	arr, err := make([]string, len(v.items), d.a)
	if err != nil {return dec_oom(d)}
	for i in 0 ..< len(v.items) {
		if !dec_string(d, v.items[i], &arr[i]) {return false}
	}
	out^ = arr
	return true
}

dec_opt_f64s :: proc(d: ^Dec, v: Value, out: ^Maybe([]f64)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	if v.kind != .Array {return dec_type_error(d, v, "a sequence")}
	arr: []f64
	if len(v.items) > 0 {
		made, err := make([]f64, len(v.items), d.a)
		if err != nil {return dec_oom(d)}
		for i in 0 ..< len(v.items) {
			if !dec_f64(d, v.items[i], &made[i]) {return false}
		}
		arr = made
	}
	out^ = arr
	return true
}

// [f64; N] from a JSON array of exactly N numbers.
dec_f64_tuple :: proc(d: ^Dec, v: Value, out: []f64) -> bool {
	n := len(out)
	if v.kind != .Array {
		b := buf_make(d.a)
		buf_str(&b, "invalid type: ")
		describe(&b, v)
		buf_str(&b, ", expected an array of length ")
		buf_u64(&b, u64(n))
		return dec_finish(d, &b)
	}
	for i in 0 ..< n {
		if i >= len(v.items) {
			b := buf_make(d.a)
			buf_str(&b, "invalid length ")
			buf_u64(&b, u64(i))
			buf_str(&b, ", expected an array of length ")
			buf_u64(&b, u64(n))
			return dec_finish(d, &b)
		}
		if !dec_f64(d, v.items[i], &out[i]) {return false}
	}
	if len(v.items) > n {return dec_length_error(d, len(v.items), "fewer elements in array")}
	return true
}

dec_waypoints :: proc(d: ^Dec, v: Value, out: ^[][2]f64) -> bool {
	if v.kind != .Array {return dec_type_error(d, v, "a sequence")}
	if len(v.items) == 0 {
		out^ = nil
		return true
	}
	arr, err := make([][2]f64, len(v.items), d.a)
	if err != nil {return dec_oom(d)}
	for i in 0 ..< len(v.items) {
		pt: [2]f64
		if !dec_f64_tuple(d, v.items[i], pt[:]) {return false}
		arr[i] = pt
	}
	out^ = arr
	return true
}

dec_adj :: proc(d: ^Dec, v: Value, out: ^[]dg.Adj_Entry) -> bool {
	if v.kind != .Object {return dec_type_error(d, v, "a map")}
	if len(v.members) == 0 {
		out^ = nil
		return true
	}
	arr, err := make([]dg.Adj_Entry, len(v.members), d.a)
	if err != nil {return dec_oom(d)}
	for i in 0 ..< len(v.members) {
		arr[i].name = v.members[i].key
		if !dec_i64(d, v.members[i].val, &arr[i].value) {return false}
	}
	out^ = arr
	return true
}

dec_labels :: proc(d: ^Dec, v: Value, out: ^[]edit.Label_Entry) -> bool {
	if v.kind != .Object {return dec_type_error(d, v, "a map")}
	if len(v.members) == 0 {
		out^ = nil
		return true
	}
	arr, err := make([]edit.Label_Entry, len(v.members), d.a)
	if err != nil {return dec_oom(d)}
	for i in 0 ..< len(v.members) {
		arr[i].key = v.members[i].key
		if !dec_string(d, v.members[i].val, &arr[i].value) {return false}
	}
	out^ = arr
	return true
}

// Compact canonical bytes of a value, owned by the scratch allocator.
to_opaque :: proc(d: ^Dec, v: Value) -> (o: edit.Opaque, ok: bool) {
	b := buf_make(d.a)
	print_value(&b, v)
	if b.fail != .None {
		dec_finish(d, &b)
		return edit.Opaque{}, false
	}
	return edit.Opaque{bytes = b.data[:b.n]}, true
}

dec_opt_opaque :: proc(d: ^Dec, v: Value, out: ^Maybe(edit.Opaque)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	o, ok := to_opaque(d, v)
	if !ok {return false}
	out^ = o
	return true
}

Extra_List :: [dynamic]edit.Extra_Entry

extras_make :: proc(d: ^Dec) -> Extra_List {
	return make(Extra_List, 0, 0, d.a)
}

extras_push :: proc(d: ^Dec, list: ^Extra_List, key: string, v: Value) -> bool {
	o, ok := to_opaque(d, v)
	if !ok {return false}
	if _, err := append(list, edit.Extra_Entry{key = key, value = o}); err != nil {return dec_oom(d)}
	return true
}

// Every member of an object as extras (ExtraMap).
dec_extra_map :: proc(d: ^Dec, v: Value, out: ^[]edit.Extra_Entry) -> bool {
	if v.kind != .Object {return dec_type_error(d, v, "a map")}
	list := extras_make(d)
	for m in v.members {
		if !extras_push(d, &list, m.key, m.val) {return false}
	}
	out^ = list[:]
	return true
}

// ---------------------------------------------------------------------------------------
// Style
// ---------------------------------------------------------------------------------------

dec_style :: proc(d: ^Dec, v: Value, out: ^edit.Visual_Style) -> bool {
	if v.kind != .Object {return dec_type_error(d, v, "struct VisualStyle")}
	extras := extras_make(d)
	for m in v.members {
		good := true
		switch m.key {
		case "fill":
			good = dec_opt_string(d, m.val, &out.fill)
		case "stroke":
			good = dec_opt_string(d, m.val, &out.stroke)
		case "strokeWidth":
			good = dec_opt_f64(d, m.val, &out.stroke_width)
		case "strokeCap":
			good = dec_opt_string(d, m.val, &out.stroke_cap)
		case "strokeJoin":
			good = dec_opt_string(d, m.val, &out.stroke_join)
		case "strokeMiterLimit":
			good = dec_opt_f64(d, m.val, &out.stroke_miter_limit)
		case "strokeDashArray":
			good = dec_opt_f64s(d, m.val, &out.stroke_dash_array)
		case "strokeDashOffset":
			good = dec_opt_f64(d, m.val, &out.stroke_dash_offset)
		case "dash":
			good = dec_opt_opaque(d, m.val, &out.dash)
		case "cornerRadius":
			good = dec_opt_f64(d, m.val, &out.corner_radius)
		case "opacity":
			good = dec_opt_f64(d, m.val, &out.opacity)
		case "color":
			good = dec_opt_string(d, m.val, &out.color)
		case "fontSize":
			good = dec_opt_f64(d, m.val, &out.font_size)
		case "fontFamily":
			good = dec_opt_string(d, m.val, &out.font_family)
		case "fontWeight":
			good = dec_opt_opaque(d, m.val, &out.font_weight)
		case "fontStyle":
			good = dec_opt_string(d, m.val, &out.font_style)
		case "lineHeight":
			good = dec_opt_f64(d, m.val, &out.line_height)
		case "letterSpacing":
			good = dec_opt_f64(d, m.val, &out.letter_spacing)
		case "textAlign":
			good = dec_opt_string(d, m.val, &out.text_align)
		case "textDecoration":
			good = dec_opt_string(d, m.val, &out.text_decoration)
		case "verticalAlign":
			good = dec_opt_string(d, m.val, &out.vertical_align)
		case:
			good = extras_push(d, &extras, m.key, m.val)
		}
		if !good {return false}
	}
	out.extra = extras[:]
	return true
}

dec_opt_style :: proc(d: ^Dec, v: Value, out: ^Maybe(edit.Visual_Style)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	st: edit.Visual_Style
	if !dec_style(d, v, &st) {return false}
	out^ = st
	return true
}

dec_style_class :: proc(d: ^Dec, v: Value, out: ^edit.Style_Class) -> bool {
	if v.kind != .Object {return dec_type_error(d, v, "struct StyleClass")}
	have_id := false
	have_style := false
	extras := extras_make(d)
	for m in v.members {
		good := true
		switch m.key {
		case "id":
			good = dec_string(d, m.val, &out.id)
			have_id = true
		case "extends":
			good = dec_opt_string(d, m.val, &out.extends)
		case "style":
			good = dec_style(d, m.val, &out.style)
			have_style = true
		case:
			good = extras_push(d, &extras, m.key, m.val)
		}
		if !good {return false}
	}
	if !have_id {return dec_missing(d, "id")}
	if !have_style {return dec_missing(d, "style")}
	out.extra = extras[:]
	return true
}

// ---------------------------------------------------------------------------------------
// Scenes
// ---------------------------------------------------------------------------------------

dec_scene_routing :: proc(d: ^Dec, v: Value, out: ^edit.Scene_Routing) -> bool {
	#partial switch v.kind {
	case .Object:
		have := false
		for m in v.members {
			good := true
			switch m.key {
			case "routing":
				good = dec_routing(d, m.val, &out.routing)
				have = true
			case "avoid":
				good = dec_opt_bool(d, m.val, &out.avoid)
			}
			if !good {return false}
		}
		if !have {return dec_missing(d, "routing")}
		return true
	case .Array:
		n := len(v.items)
		if n == 0 {return dec_length_error(d, 0, "struct SceneRouting with 2 elements")}
		if !dec_routing(d, v.items[0], &out.routing) {return false}
		if n > 1 {
			if !dec_opt_bool(d, v.items[1], &out.avoid) {return false}
		}
		if n > 2 {return dec_length_error(d, n, "fewer elements in array")}
		return true
	}
	return dec_type_error(d, v, "struct SceneRouting")
}

dec_scene :: proc(d: ^Dec, v: Value, out: ^edit.Scene) -> bool {
	if v.kind != .Object {return dec_type_error(d, v, "struct Scene")}
	have_id := false
	have_name := false
	extras := extras_make(d)
	for m in v.members {
		good := true
		switch m.key {
		case "id":
			good = dec_string(d, m.val, &out.id)
			have_id = true
		case "name":
			good = dec_string(d, m.val, &out.name)
			have_name = true
		case "kind":
			good = dec_opt_string(d, m.val, &out.kind)
		case "order":
			good = dec_opt_string(d, m.val, &out.order)
		case "routing":
			if m.val.kind == .Null {
				out.routing = nil
			} else {
				sr: edit.Scene_Routing
				good = dec_scene_routing(d, m.val, &sr)
				if good {out.routing = sr}
			}
		case:
			good = extras_push(d, &extras, m.key, m.val)
		}
		if !good {return false}
	}
	if !have_id {return dec_missing(d, "id")}
	if !have_name {return dec_missing(d, "name")}
	out.extra = extras[:]
	return true
}

// ---------------------------------------------------------------------------------------
// Elements and connectors
// ---------------------------------------------------------------------------------------

ELEMENT_REQUIRED := [7]string{"id", "shape", "x", "y", "w", "h", "z"}

dec_element :: proc(d: ^Dec, v: Value, out: ^edit.Element) -> bool {
	if v.kind != .Object {return dec_type_error(d, v, "struct Element")}
	seen: [7]bool
	extras := extras_make(d)
	for m in v.members {
		good := true
		switch m.key {
		case "id":
			good = dec_string(d, m.val, &out.id)
			seen[0] = true
		case "s":
			good = dec_opt_string(d, m.val, &out.scene)
		case "shape":
			good = dec_string(d, m.val, &out.shape)
			seen[1] = true
		case "x":
			good = dec_f64(d, m.val, &out.x)
			seen[2] = true
		case "y":
			good = dec_f64(d, m.val, &out.y)
			seen[3] = true
		case "w":
			good = dec_f64(d, m.val, &out.w)
			seen[4] = true
		case "h":
			good = dec_f64(d, m.val, &out.h)
			seen[5] = true
		case "rot":
			good = dec_f64(d, m.val, &out.rot)
		case "flipX":
			good = dec_bool(d, m.val, &out.flip_x)
		case "flipY":
			good = dec_bool(d, m.val, &out.flip_y)
		case "z":
			good = dec_string(d, m.val, &out.z)
			seen[6] = true
		case "adj":
			good = dec_adj(d, m.val, &out.adj)
		case "class":
			good = dec_opt_string(d, m.val, &out.class)
		case "style":
			good = dec_opt_style(d, m.val, &out.style)
		case "labels":
			good = dec_labels(d, m.val, &out.labels)
		case "hidden":
			good = dec_bool(d, m.val, &out.hidden)
		case "locked":
			good = dec_bool(d, m.val, &out.locked)
		case "name":
			good = dec_opt_string(d, m.val, &out.name)
		case "labelBounds":
			if m.val.kind == .Null {
				out.label_bounds = nil
			} else {
				lb: [4]f64
				good = dec_f64_tuple(d, m.val, lb[:])
				if good {out.label_bounds = lb}
			}
		case "textResize":
			good = dec_opt_string(d, m.val, &out.text_resize)
		case "textPadding":
			good = dec_opt_f64(d, m.val, &out.text_padding)
		case:
			good = extras_push(d, &extras, m.key, m.val)
		}
		if !good {return false}
	}
	for i in 0 ..< len(seen) {
		if !seen[i] {return dec_missing(d, ELEMENT_REQUIRED[i])}
	}
	out.extra = extras[:]
	return true
}

dec_endpoint :: proc(d: ^Dec, v: Value, out: ^edit.Endpoint) -> bool {
	if v.kind != .Object {return dec_type_error(d, v, "a map")}
	ipt := find_member(v.members, "pt")
	iel := find_member(v.members, "el")
	iport := find_member(v.members, "port")
	ipos := find_member(v.members, "pos")
	extras := extras_make(d)
	if ipt >= 0 {
		if iel >= 0 || iport >= 0 || ipos >= 0 {
			return dec_msg(d, "free endpoint cannot contain attachment fields")
		}
		pt: [2]f64
		if !dec_f64_tuple(d, v.members[ipt].val, pt[:]) {return false}
		for i in 0 ..< len(v.members) {
			if i == ipt {continue}
			if !extras_push(d, &extras, v.members[i].key, v.members[i].val) {return false}
		}
		out^ = edit.Free_Ep{pt = pt, extra = extras[:]}
		return true
	}
	if iel < 0 {return dec_missing(d, "el")}
	if iport < 0 {return dec_missing(d, "port")}
	el: string
	port: string
	pos: Maybe(f64)
	if !dec_string(d, v.members[iel].val, &el) {return false}
	if !dec_string(d, v.members[iport].val, &port) {return false}
	if ipos >= 0 {
		if !dec_opt_f64(d, v.members[ipos].val, &pos) {return false}
	}
	for i in 0 ..< len(v.members) {
		if i == iel || i == iport || i == ipos {continue}
		if !extras_push(d, &extras, v.members[i].key, v.members[i].val) {return false}
	}
	out^ = edit.Attached_Ep{el = el, port = port, pos = pos, extra = extras[:]}
	return true
}

dec_heads :: proc(d: ^Dec, v: Value, out: ^dg.Arrowheads) -> bool {
	#partial switch v.kind {
	case .Object:
		for m in v.members {
			good := true
			switch m.key {
			case "start":
				good = dec_opt_head(d, m.val, &out.start)
			case "end":
				good = dec_opt_head(d, m.val, &out.end)
			}
			if !good {return false}
		}
		return true
	case .Array:
		n := len(v.items)
		if n > 0 {
			if !dec_opt_head(d, v.items[0], &out.start) {return false}
		}
		if n > 1 {
			if !dec_opt_head(d, v.items[1], &out.end) {return false}
		}
		if n > 2 {return dec_length_error(d, n, "fewer elements in array")}
		return true
	}
	return dec_type_error(d, v, "struct Arrowheads")
}

CONNECTOR_REQUIRED := [4]string{"id", "from", "to", "z"}

dec_connector :: proc(d: ^Dec, v: Value, out: ^edit.Connector) -> bool {
	if v.kind != .Object {return dec_type_error(d, v, "struct Connector")}
	seen: [4]bool
	extras := extras_make(d)
	for m in v.members {
		good := true
		switch m.key {
		case "id":
			good = dec_string(d, m.val, &out.id)
			seen[0] = true
		case "s":
			good = dec_opt_string(d, m.val, &out.scene)
		case "from":
			good = dec_endpoint(d, m.val, &out.from)
			seen[1] = true
		case "to":
			good = dec_endpoint(d, m.val, &out.to)
			seen[2] = true
		case "routing":
			good = dec_routing(d, m.val, &out.routing)
		case "axis":
			good = dec_axis(d, m.val, &out.axis)
		case "bend":
			good = dec_opt_f64(d, m.val, &out.bend)
		case "lane":
			good = dec_opt_f64(d, m.val, &out.lane)
		case "avoid":
			good = dec_opt_bool(d, m.val, &out.avoid)
		case "waypoints":
			good = dec_waypoints(d, m.val, &out.waypoints)
		case "heads":
			good = dec_heads(d, m.val, &out.heads)
		case "label":
			good = dec_opt_string(d, m.val, &out.label)
		case "labelPos":
			good = dec_opt_f64(d, m.val, &out.label_pos)
		case "labelOffset":
			if m.val.kind == .Null {
				out.label_offset = nil
			} else {
				lo: [2]f64
				good = dec_f64_tuple(d, m.val, lo[:])
				if good {out.label_offset = lo}
			}
		case "z":
			good = dec_string(d, m.val, &out.z)
			seen[3] = true
		case "class":
			good = dec_opt_string(d, m.val, &out.class)
		case "style":
			good = dec_opt_style(d, m.val, &out.style)
		case:
			good = extras_push(d, &extras, m.key, m.val)
		}
		if !good {return false}
	}
	for i in 0 ..< len(seen) {
		if !seen[i] {return dec_missing(d, CONNECTOR_REQUIRED[i])}
	}
	out.extra = extras[:]
	return true
}

// ---------------------------------------------------------------------------------------
// Unknown records and the document header
// ---------------------------------------------------------------------------------------

dec_unknown_record :: proc(d: ^Dec, v: Value, out: ^edit.Unknown_Record) -> bool {
	#partial switch v.kind {
	case .Object:
		have_kind := false
		have_data := false
		for m in v.members {
			good := true
			switch m.key {
			case "kind":
				good = dec_string(d, m.val, &out.kind)
				have_kind = true
			case "data":
				good = dec_extra_map(d, m.val, &out.data)
				have_data = true
			}
			if !good {return false}
		}
		if !have_kind {return dec_missing(d, "kind")}
		if !have_data {return dec_missing(d, "data")}
		return true
	case .Array:
		n := len(v.items)
		if n < 1 {return dec_length_error(d, 0, "struct UnknownRecord with 2 elements")}
		if !dec_string(d, v.items[0], &out.kind) {return false}
		if n < 2 {return dec_length_error(d, 1, "struct UnknownRecord with 2 elements")}
		if !dec_extra_map(d, v.items[1], &out.data) {return false}
		if n > 2 {return dec_length_error(d, n, "fewer elements in array")}
		return true
	}
	return dec_type_error(d, v, "struct UnknownRecord")
}

// Growing collections of a document under construction (scratch allocated).
Build :: struct {
	v:         u32,
	id:        string,
	title:     string,
	libraries: []string,
	styles:    [dynamic]edit.Style_Class,
	scenes:    [dynamic]edit.Scene,
	elements:  [dynamic]edit.Element,
	conns:     [dynamic]edit.Connector,
	unknown:   [dynamic]edit.Unknown_Record,
	extra:     []edit.Extra_Entry,
}

build_make :: proc(a: mem.Allocator) -> Build {
	return Build {
		styles = make([dynamic]edit.Style_Class, 0, 0, a),
		scenes = make([dynamic]edit.Scene, 0, 0, a),
		elements = make([dynamic]edit.Element, 0, 0, a),
		conns = make([dynamic]edit.Connector, 0, 0, a),
		unknown = make([dynamic]edit.Unknown_Record, 0, 0, a),
	}
}

dec_header :: proc(d: ^Dec, v: Value, bld: ^Build) -> bool {
	if v.kind != .Object {return dec_type_error(d, v, "struct DiagramDoc")}
	seen: [3]bool
	extras := extras_make(d)
	for m in v.members {
		good := true
		switch m.key {
		case "v":
			good = dec_u32(d, m.val, &bld.v)
			seen[0] = true
		case "id":
			good = dec_string(d, m.val, &bld.id)
			seen[1] = true
		case "title":
			good = dec_string(d, m.val, &bld.title)
			seen[2] = true
		case "libraries":
			good = dec_strings(d, m.val, &bld.libraries)
		case "styles":
			good = dec_seq_styles(d, m.val, bld)
		case "scenes":
			good = dec_seq_scenes(d, m.val, bld)
		case "elements":
			good = dec_seq_elements(d, m.val, bld)
		case "connectors":
			good = dec_seq_connectors(d, m.val, bld)
		case "unknown_records":
			good = dec_seq_unknown(d, m.val, bld)
		case:
			good = extras_push(d, &extras, m.key, m.val)
		}
		if !good {return false}
	}
	names := [3]string{"v", "id", "title"}
	for i in 0 ..< len(seen) {
		if !seen[i] {return dec_missing(d, names[i])}
	}
	bld.extra = extras[:]
	return true
}

dec_seq_styles :: proc(d: ^Dec, v: Value, bld: ^Build) -> bool {
	if v.kind != .Array {return dec_type_error(d, v, "a sequence")}
	for item in v.items {
		sc: edit.Style_Class
		if !dec_style_class(d, item, &sc) {return false}
		if _, err := append(&bld.styles, sc); err != nil {return dec_oom(d)}
	}
	return true
}

dec_seq_scenes :: proc(d: ^Dec, v: Value, bld: ^Build) -> bool {
	if v.kind != .Array {return dec_type_error(d, v, "a sequence")}
	for item in v.items {
		sc: edit.Scene
		if !dec_scene(d, item, &sc) {return false}
		if _, err := append(&bld.scenes, sc); err != nil {return dec_oom(d)}
	}
	return true
}

dec_seq_elements :: proc(d: ^Dec, v: Value, bld: ^Build) -> bool {
	if v.kind != .Array {return dec_type_error(d, v, "a sequence")}
	for item in v.items {
		el: edit.Element
		if !dec_element(d, item, &el) {return false}
		if _, err := append(&bld.elements, el); err != nil {return dec_oom(d)}
	}
	return true
}

dec_seq_connectors :: proc(d: ^Dec, v: Value, bld: ^Build) -> bool {
	if v.kind != .Array {return dec_type_error(d, v, "a sequence")}
	for item in v.items {
		cn: edit.Connector
		if !dec_connector(d, item, &cn) {return false}
		if _, err := append(&bld.conns, cn); err != nil {return dec_oom(d)}
	}
	return true
}

dec_seq_unknown :: proc(d: ^Dec, v: Value, bld: ^Build) -> bool {
	if v.kind != .Array {return dec_type_error(d, v, "a sequence")}
	for item in v.items {
		ur: edit.Unknown_Record
		if !dec_unknown_record(d, item, &ur) {return false}
		if _, err := append(&bld.unknown, ur); err != nil {return dec_oom(d)}
	}
	return true
}
