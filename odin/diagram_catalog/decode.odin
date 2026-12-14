// decode.odin: Serde-compatible typing of decoded JSON rows (shape.rs schemas).
//
// Every row type of the baseline has a flatten member somewhere, so Serde decodes the whole row
// through buffered Content. The messages below follow that path: sequences too long report
// "expected N elements in sequence", tagged enums are maps only, and so on. Fields are decoded in
// UTF-8 key order (BTreeMap iteration), type errors therefore precede missing-field errors, which
// are reported in declaration order.
//
// All results are allocated in scratch and borrow strings from the decoded tree. Nothing here
// validates semantics (validate.odin does) and nothing survives the load without a deep copy.
package emaki_diagram_catalog

import dg "../diagram"
import edit "../diagram_edit"
import "core:strconv"

// ---------------------------------------------------------------------------------------
// Diagnostics helpers
// ---------------------------------------------------------------------------------------

@(private = "file")
debug_quote :: proc(c: ^Ctx, s: string) -> string {
	count_or_fill :: proc(buf: []u8, s: string) -> int {
		n := 0
		put1 :: proc(buf: []u8, n: ^int, b: u8) {
			if buf != nil {buf[n^] = b}
			n^ += 1
		}
		put1(buf, &n, '"')
		for i in 0 ..< len(s) {
			b := s[i]
			switch {
			case b == '"':
				put1(buf, &n, '\\')
				put1(buf, &n, '"')
			case b == '\\':
				put1(buf, &n, '\\')
				put1(buf, &n, '\\')
			case b == '\n':
				put1(buf, &n, '\\')
				put1(buf, &n, 'n')
			case b == '\r':
				put1(buf, &n, '\\')
				put1(buf, &n, 'r')
			case b == '\t':
				put1(buf, &n, '\\')
				put1(buf, &n, 't')
			case b == 0:
				put1(buf, &n, '\\')
				put1(buf, &n, '0')
			case b < 0x20 || b == 0x7f:
				put1(buf, &n, '\\')
				put1(buf, &n, 'u')
				put1(buf, &n, '{')
				HEX := "0123456789abcdef"
				if b >= 16 {put1(buf, &n, HEX[b >> 4])}
				put1(buf, &n, HEX[b & 15])
				put1(buf, &n, '}')
			case:
				put1(buf, &n, b)
			}
		}
		put1(buf, &n, '"')
		return n
	}
	total := count_or_fill(nil, s)
	b, ok := take_slice(&c.scratch, u8, total)
	if !ok {
		fail_alloc(c)
		return ""
	}
	_ = count_or_fill(b, s)
	return string(b)
}

// serde_json Unexpected::Float text: same spelling as the opaque JSON writer.
@(private = "file")
display_f64 :: proc(c: ^Ctx, f: f64) -> string {
	buf: [dynamic]u8
	buf.allocator = scratch_allocator(c)
	_ = write_f64(&buf, f)
	return string(buf[:])
}

// serde Unexpected text for a decoded value (null prints as "null" like serde_json).
describe :: proc(c: ^Ctx, v: ^Jvalue) -> string {
	tmp: [40]u8
	switch v.kind {
	case .Null:
		return "null"
	case .Bool:
		return "boolean `true`" if v.b else "boolean `false`"
	case .Int:
		return scratch_join(c, "integer `", strconv.write_int(tmp[:], v.i, 10), "`")
	case .Uint:
		return scratch_join(c, "integer `", strconv.write_uint(tmp[:], v.u, 10), "`")
	case .Float:
		return scratch_join(c, "floating point `", display_f64(c, v.f), "`")
	case .String:
		return scratch_join(c, "string ", debug_quote(c, v.s))
	case .Array:
		return "sequence"
	case .Object:
		return "map"
	}
	return ""
}

type_error :: proc(c: ^Ctx, v: ^Jvalue, expected: string) {
	fail(c, .Schema, "", 0, "invalid type: ", describe(c, v), ", expected ", expected)
}

missing_field :: proc(c: ^Ctx, name: string) {
	fail(c, .Schema, "", 0, "missing field `", name, "`")
}

// ---------------------------------------------------------------------------------------
// Scalars
// ---------------------------------------------------------------------------------------

dec_string :: proc(c: ^Ctx, v: ^Jvalue) -> (string, bool) {
	if v.kind != .String {
		type_error(c, v, "a string")
		return "", false
	}
	return v.s, true
}

dec_opt_string :: proc(c: ^Ctx, v: ^Jvalue) -> (Maybe(string), bool) {
	if v.kind == .Null {return nil, true}
	s, ok := dec_string(c, v)
	if !ok {return nil, false}
	m: Maybe(string)
	m = s
	return m, true
}

dec_bool :: proc(c: ^Ctx, v: ^Jvalue) -> (bool, bool) {
	if v.kind != .Bool {
		type_error(c, v, "a boolean")
		return false, false
	}
	return v.b, true
}

dec_u32 :: proc(c: ^Ctx, v: ^Jvalue) -> (u32, bool) {
	tmp: [40]u8
	#partial switch v.kind {
	case .Int:
		if v.i >= 0 && v.i <= i64(max(u32)) {return u32(v.i), true}
		fail(c, .Schema, "", 0, "invalid value: integer `", strconv.write_int(tmp[:], v.i, 10), "`, expected u32")
		return 0, false
	case .Uint:
		fail(c, .Schema, "", 0, "invalid value: integer `", strconv.write_uint(tmp[:], v.u, 10), "`, expected u32")
		return 0, false
	}
	type_error(c, v, "u32")
	return 0, false
}

dec_i64 :: proc(c: ^Ctx, v: ^Jvalue) -> (i64, bool) {
	tmp: [40]u8
	#partial switch v.kind {
	case .Int:
		return v.i, true
	case .Uint:
		fail(c, .Schema, "", 0, "invalid value: integer `", strconv.write_uint(tmp[:], v.u, 10), "`, expected i64")
		return 0, false
	}
	type_error(c, v, "i64")
	return 0, false
}

dec_opt_i64 :: proc(c: ^Ctx, v: ^Jvalue) -> (Maybe(i64), bool) {
	if v.kind == .Null {return nil, true}
	n, ok := dec_i64(c, v)
	if !ok {return nil, false}
	m: Maybe(i64)
	m = n
	return m, true
}

dec_f64 :: proc(c: ^Ctx, v: ^Jvalue) -> (f64, bool) {
	#partial switch v.kind {
	case .Int:
		return f64(v.i), true
	case .Uint:
		return f64(v.u), true
	case .Float:
		return v.f, true
	}
	type_error(c, v, "f64")
	return 0, false
}

dec_opt_f64 :: proc(c: ^Ctx, v: ^Jvalue) -> (Maybe(f64), bool) {
	if v.kind == .Null {return nil, true}
	f, ok := dec_f64(c, v)
	if !ok {return nil, false}
	m: Maybe(f64)
	m = f
	return m, true
}

// An optional opaque JSON value (compact bytes in scratch). Null means absent.
dec_opt_opaque :: proc(c: ^Ctx, v: ^Jvalue) -> (Maybe(edit.Opaque), bool) {
	if v.kind == .Null {return nil, true}
	bytes, ok := opaque_bytes(c, v)
	if !ok {return nil, false}
	m: Maybe(edit.Opaque)
	m = edit.Opaque {
		bytes = bytes,
	}
	return m, true
}

opaque_bytes :: proc(c: ^Ctx, v: ^Jvalue) -> ([]byte, bool) {
	buf: [dynamic]u8
	buf.allocator = scratch_allocator(c)
	if !write_json(&buf, v) {
		fail_alloc(c)
		return nil, false
	}
	return buf[:], true
}

// CoordExpr is untagged: an i64 literal or a variable string.
dec_coord :: proc(c: ^Ctx, v: ^Jvalue) -> (dg.Coord, bool) {
	#partial switch v.kind {
	case .Int:
		return dg.coord_lit(v.i), true
	case .String:
		return dg.coord_var(v.s), true
	}
	fail(c, .Schema, "", 0, "data did not match any variant of untagged enum CoordExpr")
	return dg.Coord{}, false
}

dec_opt_coord :: proc(c: ^Ctx, v: ^Jvalue) -> (Maybe(dg.Coord), bool) {
	if v.kind == .Null {return nil, true}
	co, ok := dec_coord(c, v)
	if !ok {return nil, false}
	m: Maybe(dg.Coord)
	m = co
	return m, true
}

// ---------------------------------------------------------------------------------------
// Struct field collection
// ---------------------------------------------------------------------------------------

MAX_FIELDS :: 24

Fields :: struct {
	f:         [MAX_FIELDS]^Jvalue, // by declared index; nil when absent
	order:     [MAX_FIELDS]int, // decode order (sorted key order, or declared order for sequences)
	n_order:   int,
	names:     []string,
	type_name: string,
	is_seq:    bool,
	seq_len:   int,
}

// Locates the fields of a struct row. Map form always; sequence form when `seq_ok` (derived
// structs without flatten). Reports the Serde type error otherwise.
fields_init :: proc(c: ^Ctx, v: ^Jvalue, type_name: string, names: []string, seq_ok: bool, fs: ^Fields) -> bool {
	fs^ = Fields {
		names     = names,
		type_name = type_name,
	}
	#partial switch v.kind {
	case .Object:
		for i in 0 ..< len(names) {
			fs.f[i] = obj_find(v, names[i])
		}
		for i in 0 ..< len(names) {
			if fs.f[i] == nil {continue}
			// insertion by name bytes
			pos := fs.n_order
			for pos > 0 && names[i] < names[fs.order[pos - 1]] {
				fs.order[pos] = fs.order[pos - 1]
				pos -= 1
			}
			fs.order[pos] = i
			fs.n_order += 1
		}
		return true
	case .Array:
		if seq_ok {
			fs.is_seq = true
			fs.seq_len = len(v.items)
			n := min(len(v.items), len(names))
			for i in 0 ..< n {
				fs.f[i] = &v.items[i]
				fs.order[i] = i
			}
			fs.n_order = n
			return true
		}
	}
	type_error(c, v, scratch_join(c, "struct ", type_name))
	return false
}

// After all present fields decoded: sequence length errors, or missing required fields in
// declaration order (bit i of `required` is field i).
fields_finish :: proc(c: ^Ctx, fs: ^Fields, required: u32) -> bool {
	n := len(fs.names)
	tmp: [24]u8
	tmp2: [24]u8
	if fs.is_seq {
		if fs.seq_len < n {
			fail(
				c,
				.Schema,
				"",
				0,
				"invalid length ",
				strconv.write_int(tmp[:], i64(fs.seq_len), 10),
				", expected struct ",
				fs.type_name,
				" with ",
				strconv.write_int(tmp2[:], i64(n), 10),
				" elements",
			)
			return false
		}
		if fs.seq_len > n {
			fail(
				c,
				.Schema,
				"",
				0,
				"invalid length ",
				strconv.write_int(tmp[:], i64(fs.seq_len), 10),
				", expected fewer elements in array",
			)
			return false
		}
		return true
	}
	for i in 0 ..< n {
		if required & (u32(1) << u32(i)) != 0 && fs.f[i] == nil {
			missing_field(c, fs.names[i])
			return false
		}
	}
	return true
}

// Unknown members of a flatten struct as sorted opaque entries (copied only at commit).
collect_extras :: proc(c: ^Ctx, v: ^Jvalue, names: []string) -> ([]edit.Extra_Entry, bool) {
	if v.kind != .Object {return nil, true}
	count := 0
	for m in v.members {
		known := false
		for nm in names {
			if nm == m.key {
				known = true
				break
			}
		}
		if !known {count += 1}
	}
	if count == 0 {return nil, true}
	out, ok := take_slice(&c.scratch, edit.Extra_Entry, count)
	if !ok {
		fail_alloc(c)
		return nil, false
	}
	w := 0
	for &m in v.members {
		known := false
		for nm in names {
			if nm == m.key {
				known = true
				break
			}
		}
		if known {continue}
		bytes, bytes_ok := opaque_bytes(c, &m.value)
		if !bytes_ok {return nil, false}
		out[w] = edit.Extra_Entry {
			key   = m.key,
			value = edit.Opaque{bytes = bytes},
		}
		w += 1
	}
	return out, true
}

// ---------------------------------------------------------------------------------------
// Variant identifiers
// ---------------------------------------------------------------------------------------

@(private = "file")
variant_list :: proc(c: ^Ctx, names: []string) -> string {
	if len(names) == 1 {
		return scratch_join(c, "`", names[0], "`")
	}
	if len(names) == 2 {
		return scratch_join(c, "`", names[0], "` or `", names[1], "`")
	}
	list := "one of "
	for nm, i in names {
		if i > 0 {
			list = scratch_join(c, list, ", ")
		}
		list = scratch_join(c, list, "`", nm, "`")
	}
	return list
}

@(private = "file")
unknown_variant :: proc(c: ^Ctx, name: string, names: []string) {
	fail(c, .Schema, "", 0, "unknown variant `", name, "`, expected ", variant_list(c, names))
}

// Tag value of an internally tagged enum. serde buffers the tag as Content and accepts
// only strings; integer indices fail with "expected variant identifier".
dec_tag :: proc(c: ^Ctx, v: ^Jvalue, names: []string) -> (int, bool) {
	#partial switch v.kind {
	case .String:
		for nm, i in names {
			if nm == v.s {return i, true}
		}
		unknown_variant(c, v.s, names)
		return 0, false
	}
	type_error(c, v, "variant identifier")
	return 0, false
}

// A unit-variant enum field (externally tagged form): a string, or a single-key map.
dec_unit_enum :: proc(c: ^Ctx, v: ^Jvalue, names: []string) -> (int, bool) {
	#partial switch v.kind {
	case .String:
		for nm, i in names {
			if nm == v.s {return i, true}
		}
		unknown_variant(c, v.s, names)
		return 0, false
	case .Object:
		if len(v.members) != 1 {
			fail(c, .Schema, "", 0, "invalid value: map, expected map with a single key")
			return 0, false
		}
		key := v.members[0].key
		for nm, i in names {
			if nm == key {
				if v.members[0].value.kind != .Null {
					type_error(c, &v.members[0].value, "unit")
					return 0, false
				}
				return i, true
			}
		}
		unknown_variant(c, key, names)
		return 0, false
	}
	type_error(c, v, "string or map")
	return 0, false
}

// ---------------------------------------------------------------------------------------
// Row parts
// ---------------------------------------------------------------------------------------

dec_text_rect :: proc(c: ^Ctx, v: ^Jvalue) -> (dg.Text_Rect_Def, bool) {
	names := [4]string{"l", "t", "r", "b"}
	fs: Fields
	out: dg.Text_Rect_Def
	if !fields_init(c, v, "TextRectDef", names[:], true, &fs) {return out, false}
	for k in 0 ..< fs.n_order {
		idx := fs.order[k]
		co, ok := dec_coord(c, fs.f[idx])
		if !ok {return out, false}
		switch idx {
		case 0:
			out.l = co
		case 1:
			out.t = co
		case 2:
			out.r = co
		case 3:
			out.b = co
		}
	}
	return out, fields_finish(c, &fs, 0b1111)
}

dec_port_span :: proc(c: ^Ctx, v: ^Jvalue) -> (dg.Port_Span, bool) {
	names := [4]string{"x1", "y1", "x2", "y2"}
	fs: Fields
	out: dg.Port_Span
	if !fields_init(c, v, "PortSpan", names[:], true, &fs) {return out, false}
	for k in 0 ..< fs.n_order {
		idx := fs.order[k]
		co, ok := dec_coord(c, fs.f[idx])
		if !ok {return out, false}
		switch idx {
		case 0:
			out.x1 = co
		case 1:
			out.y1 = co
		case 2:
			out.x2 = co
		case 3:
			out.y2 = co
		}
	}
	return out, fields_finish(c, &fs, 0b1111)
}

dec_label_slot :: proc(c: ^Ctx, v: ^Jvalue) -> (dg.Label_Slot_Def, bool) {
	names := [2]string{"id", "rect"}
	fs: Fields
	out: dg.Label_Slot_Def
	if !fields_init(c, v, "LabelSlotDef", names[:], true, &fs) {return out, false}
	for k in 0 ..< fs.n_order {
		idx := fs.order[k]
		switch idx {
		case 0:
			s, ok := dec_string(c, fs.f[idx])
			if !ok {return out, false}
			out.id = s
		case 1:
			r, ok := dec_text_rect(c, fs.f[idx])
			if !ok {return out, false}
			out.rect = r
		}
	}
	return out, fields_finish(c, &fs, 0b11)
}

dec_adjust :: proc(c: ^Ctx, v: ^Jvalue) -> (dg.Adjust_Value, bool) {
	names := [2]string{"name", "val"}
	fs: Fields
	out: dg.Adjust_Value
	if !fields_init(c, v, "AdjustValueDef", names[:], true, &fs) {return out, false}
	for k in 0 ..< fs.n_order {
		idx := fs.order[k]
		switch idx {
		case 0:
			s, ok := dec_string(c, fs.f[idx])
			if !ok {return out, false}
			out.name = s
		case 1:
			n, ok := dec_i64(c, fs.f[idx])
			if !ok {return out, false}
			out.val = n
		}
	}
	return out, fields_finish(c, &fs, 0b11)
}

dec_coord_list :: proc(c: ^Ctx, v: ^Jvalue) -> ([]dg.Coord, bool) {
	if v.kind != .Array {
		type_error(c, v, "a sequence")
		return nil, false
	}
	out, ok := take_slice(&c.scratch, dg.Coord, len(v.items))
	if !ok {
		fail_alloc(c)
		return nil, false
	}
	for i in 0 ..< len(v.items) {
		co, co_ok := dec_coord(c, &v.items[i])
		if !co_ok {return nil, false}
		out[i] = co
	}
	return out, true
}

dec_guide :: proc(c: ^Ctx, v: ^Jvalue) -> (Raw_Guide, bool) {
	names := [3]string{"name", "op", "args"}
	fs: Fields
	out: Raw_Guide
	if !fields_init(c, v, "GuideDef", names[:], true, &fs) {return out, false}
	for k in 0 ..< fs.n_order {
		idx := fs.order[k]
		switch idx {
		case 0:
			s, ok := dec_string(c, fs.f[idx])
			if !ok {return out, false}
			out.name = s
		case 1:
			s, ok := dec_string(c, fs.f[idx])
			if !ok {return out, false}
			out.op = s
		case 2:
			a, ok := dec_coord_list(c, fs.f[idx])
			if !ok {return out, false}
			out.args = a
		}
	}
	return out, fields_finish(c, &fs, 0b111)
}

@(private = "file")
HANDLE_KINDS := [2]string{"xy", "polar"}

dec_handle :: proc(c: ^Ctx, v: ^Jvalue) -> (dg.Adjust_Handle, bool) {
	if v.kind != .Object {
		type_error(c, v, "internally tagged enum AdjustHandleDef")
		return nil, false
	}
	tag := obj_find(v, "kind")
	if tag == nil {
		missing_field(c, "kind")
		return nil, false
	}
	which, tag_ok := dec_tag(c, tag, HANDLE_KINDS[:])
	if !tag_ok {return nil, false}
	fs: Fields
	if which == 0 {
		names := [8]string{"gdRefX", "gdRefY", "x", "y", "minX", "maxX", "minY", "maxY"}
		h: dg.Xy_Handle
		if !fields_init(c, v, "AdjustHandleDef", names[:], false, &fs) {return nil, false}
		for k in 0 ..< fs.n_order {
			idx := fs.order[k]
			node := fs.f[idx]
			switch idx {
			case 0, 1:
				s, ok := dec_opt_string(c, node)
				if !ok {return nil, false}
				if idx == 0 {h.gd_ref_x = s} else {h.gd_ref_y = s}
			case 2, 3:
				co, ok := dec_coord(c, node)
				if !ok {return nil, false}
				if idx == 2 {h.x = co} else {h.y = co}
			case 4 ..= 7:
				co, ok := dec_opt_coord(c, node)
				if !ok {return nil, false}
				switch idx {
				case 4:
					h.min_x = co
				case 5:
					h.max_x = co
				case 6:
					h.min_y = co
				case 7:
					h.max_y = co
				}
			}
		}
		if !fields_finish(c, &fs, 0b1100) {return nil, false}
		return h, true
	}
	names := [10]string{"gdRefR", "gdRefAng", "cx", "cy", "r", "ang", "minR", "maxR", "minAng", "maxAng"}
	h: dg.Polar_Handle
	if !fields_init(c, v, "AdjustHandleDef", names[:], false, &fs) {return nil, false}
	for k in 0 ..< fs.n_order {
		idx := fs.order[k]
		node := fs.f[idx]
		switch idx {
		case 0, 1:
			s, ok := dec_opt_string(c, node)
			if !ok {return nil, false}
			if idx == 0 {h.gd_ref_r = s} else {h.gd_ref_ang = s}
		case 2 ..= 5:
			co, ok := dec_coord(c, node)
			if !ok {return nil, false}
			switch idx {
			case 2:
				h.cx = co
			case 3:
				h.cy = co
			case 4:
				h.r = co
			case 5:
				h.ang = co
			}
		case 6 ..= 9:
			co, ok := dec_opt_coord(c, node)
			if !ok {return nil, false}
			switch idx {
			case 6:
				h.min_r = co
			case 7:
				h.max_r = co
			case 8:
				h.min_ang = co
			case 9:
				h.max_ang = co
			}
		}
	}
	if !fields_finish(c, &fs, 0b0000111100) {return nil, false}
	return h, true
}

PORT_FIELDS := [5]string{"id", "x", "y", "dir", "span"}

dec_port :: proc(c: ^Ctx, v: ^Jvalue) -> (dg.Port_Def, Port_Meta, bool) {
	fs: Fields
	out: dg.Port_Def
	meta: Port_Meta
	if !fields_init(c, v, "PortDef", PORT_FIELDS[:], false, &fs) {return out, meta, false}
	for k in 0 ..< fs.n_order {
		idx := fs.order[k]
		node := fs.f[idx]
		switch idx {
		case 0:
			s, ok := dec_string(c, node)
			if !ok {return out, meta, false}
			out.id = s
		case 1, 2:
			co, ok := dec_coord(c, node)
			if !ok {return out, meta, false}
			if idx == 1 {out.x = co} else {out.y = co}
		case 3:
			co, ok := dec_opt_coord(c, node)
			if !ok {return out, meta, false}
			out.dir = co
		case 4:
			if node.kind == .Null {continue}
			sp, ok := dec_port_span(c, node)
			if !ok {return out, meta, false}
			span: Maybe(dg.Port_Span)
			span = sp
			out.span = span
		}
	}
	if !fields_finish(c, &fs, 0b00111) {return out, meta, false}
	extras, extras_ok := collect_extras(c, v, PORT_FIELDS[:])
	if !extras_ok {return out, meta, false}
	meta.extra = extras
	return out, meta, true
}

@(private = "file")
CMD_OPS := [6]string{"moveTo", "lnTo", "arcTo", "quadBezTo", "cubicBezTo", "close"}

dec_cmd :: proc(c: ^Ctx, v: ^Jvalue) -> (dg.Path_Cmd, bool) {
	out: dg.Path_Cmd
	if v.kind != .Object {
		type_error(c, v, "internally tagged enum PathCmd")
		return out, false
	}
	tag := obj_find(v, "op")
	if tag == nil {
		missing_field(c, "op")
		return out, false
	}
	which, tag_ok := dec_tag(c, tag, CMD_OPS[:])
	if !tag_ok {return out, false}
	out.kind = dg.Path_Cmd_Kind(which) // CMD_OPS order equals Path_Cmd_Kind order
	names_move := [2]string{"x", "y"}
	names_arc := [4]string{"wR", "hR", "stAng", "swAng"}
	names_quad := [4]string{"cx", "cy", "x", "y"}
	names_cubic := [6]string{"c1x", "c1y", "c2x", "c2y", "x", "y"}
	names: []string
	switch out.kind {
	case .Move_To, .Ln_To:
		names = names_move[:]
	case .Arc_To:
		names = names_arc[:]
	case .Quad_Bez_To:
		names = names_quad[:]
	case .Cubic_Bez_To:
		names = names_cubic[:]
	case .Close:
		return out, true
	}
	fs: Fields
	if !fields_init(c, v, "PathCmd", names, false, &fs) {return out, false}
	for k in 0 ..< fs.n_order {
		idx := fs.order[k]
		co, ok := dec_coord(c, fs.f[idx])
		if !ok {return out, false}
		out.c[idx] = co
	}
	required: u32 = (u32(1) << u32(len(names))) - 1
	return out, fields_finish(c, &fs, required)
}

@(private = "file")
FILL_NAMES := [6]string{"norm", "none", "lighten", "lightenLess", "darken", "darkenLess"}

dec_path :: proc(c: ^Ctx, v: ^Jvalue) -> (dg.Path_Def, Path_Meta, bool) {
	names := [5]string{"w", "h", "fill", "stroke", "cmds"}
	fs: Fields
	out: dg.Path_Def
	meta: Path_Meta
	if !fields_init(c, v, "PathDef", names[:], false, &fs) {return out, meta, false}
	for k in 0 ..< fs.n_order {
		idx := fs.order[k]
		node := fs.f[idx]
		switch idx {
		case 0, 1:
			n, ok := dec_opt_i64(c, node)
			if !ok {return out, meta, false}
			if idx == 0 {out.w = n} else {out.h = n}
		case 2:
			w, ok := dec_unit_enum(c, node, FILL_NAMES[:])
			if !ok {return out, meta, false}
			out.fill = dg.Path_Fill(w) // FILL_NAMES order equals Path_Fill order
		case 3:
			b, ok := dec_bool(c, node)
			if !ok {return out, meta, false}
			out.no_stroke = !b
		case 4:
			if node.kind != .Array {
				type_error(c, node, "a sequence")
				return out, meta, false
			}
			cmds, cmds_ok := take_slice(&c.scratch, dg.Path_Cmd, len(node.items))
			if !cmds_ok {
				fail_alloc(c)
				return out, meta, false
			}
			for i in 0 ..< len(node.items) {
				cmd, cmd_ok := dec_cmd(c, &node.items[i])
				if !cmd_ok {return out, meta, false}
				cmds[i] = cmd
			}
			out.cmds = cmds
		}
	}
	if !fields_finish(c, &fs, 0b10000) {return out, meta, false}
	extras, extras_ok := collect_extras(c, v, names[:])
	if !extras_ok {return out, meta, false}
	meta.extra = extras
	return out, meta, true
}

// ---------------------------------------------------------------------------------------
// Visual style (model.rs VisualStyle)
// ---------------------------------------------------------------------------------------

Style_Kind :: enum u8 {
	Str,
	F64,
	F64s,
	Value,
}

Style_Field :: struct {
	name: string,
	kind: Style_Kind,
}

// Declaration order of model.rs VisualStyle; the index selects the destination field below.
STYLE_FIELDS := [21]Style_Field {
	{"fill", .Str},
	{"stroke", .Str},
	{"strokeWidth", .F64},
	{"strokeCap", .Str},
	{"strokeJoin", .Str},
	{"strokeMiterLimit", .F64},
	{"strokeDashArray", .F64s},
	{"strokeDashOffset", .F64},
	{"dash", .Value},
	{"cornerRadius", .F64},
	{"opacity", .F64},
	{"color", .Str},
	{"fontSize", .F64},
	{"fontFamily", .Str},
	{"fontWeight", .Value},
	{"fontStyle", .Str},
	{"lineHeight", .F64},
	{"letterSpacing", .F64},
	{"textAlign", .Str},
	{"textDecoration", .Str},
	{"verticalAlign", .Str},
}

dec_style :: proc(c: ^Ctx, v: ^Jvalue) -> (edit.Visual_Style, bool) {
	names: [21]string
	for f, i in STYLE_FIELDS {
		names[i] = f.name
	}
	fs: Fields
	out: edit.Visual_Style
	if !fields_init(c, v, "VisualStyle", names[:], false, &fs) {return out, false}
	for k in 0 ..< fs.n_order {
		idx := fs.order[k]
		node := fs.f[idx]
		switch STYLE_FIELDS[idx].kind {
		case .Str:
			s, ok := dec_opt_string(c, node)
			if !ok {return out, false}
			switch idx {
			case 0:
				out.fill = s
			case 1:
				out.stroke = s
			case 3:
				out.stroke_cap = s
			case 4:
				out.stroke_join = s
			case 11:
				out.color = s
			case 13:
				out.font_family = s
			case 15:
				out.font_style = s
			case 18:
				out.text_align = s
			case 19:
				out.text_decoration = s
			case 20:
				out.vertical_align = s
			}
		case .F64:
			f, ok := dec_opt_f64(c, node)
			if !ok {return out, false}
			switch idx {
			case 2:
				out.stroke_width = f
			case 5:
				out.stroke_miter_limit = f
			case 7:
				out.stroke_dash_offset = f
			case 9:
				out.corner_radius = f
			case 10:
				out.opacity = f
			case 12:
				out.font_size = f
			case 16:
				out.line_height = f
			case 17:
				out.letter_spacing = f
			}
		case .F64s:
			if node.kind == .Null {continue}
			if node.kind != .Array {
				type_error(c, node, "a sequence")
				return out, false
			}
			vals, vals_ok := take_slice(&c.scratch, f64, len(node.items))
			if !vals_ok {
				fail_alloc(c)
				return out, false
			}
			for i in 0 ..< len(node.items) {
				f, f_ok := dec_f64(c, &node.items[i])
				if !f_ok {return out, false}
				vals[i] = f
			}
			arr: Maybe([]f64)
			arr = vals
			out.stroke_dash_array = arr
		case .Value:
			o, ok := dec_opt_opaque(c, node)
			if !ok {return out, false}
			if idx == 8 {out.dash = o} else {out.font_weight = o}
		}
	}
	if !fields_finish(c, &fs, 0) {return out, false}
	extras, extras_ok := collect_extras(c, v, names[:])
	if !extras_ok {return out, false}
	out.extra = extras
	return out, true
}

// ---------------------------------------------------------------------------------------
// Records
// ---------------------------------------------------------------------------------------

dec_header :: proc(c: ^Ctx, v: ^Jvalue) -> (Library_Header, bool) {
	names := [4]string{"v", "namespace", "name", "license"}
	fs: Fields
	out: Library_Header
	if !fields_init(c, v, "LibraryHeader", names[:], false, &fs) {return out, false}
	for k in 0 ..< fs.n_order {
		idx := fs.order[k]
		node := fs.f[idx]
		switch idx {
		case 0:
			n, ok := dec_u32(c, node)
			if !ok {return out, false}
			out.v = n
		case 1:
			s, ok := dec_string(c, node)
			if !ok {return out, false}
			out.namespace = s
		case 2, 3:
			s, ok := dec_opt_string(c, node)
			if !ok {return out, false}
			if idx == 2 {out.name = s} else {out.license = s}
		}
	}
	if !fields_finish(c, &fs, 0b0011) {return out, false}
	extras, extras_ok := collect_extras(c, v, names[:])
	if !extras_ok {return out, false}
	out.extra = extras
	return out, true
}

// A shape row typed but not yet validated. Guides keep their raw operator strings.
Raw_Shape :: struct {
	def:    dg.Shape_Def,
	meta:   Shape_Meta,
	guides: []Raw_Guide,
}

SHAPE_FIELDS := [13]string {
	"v",
	"id",
	"name",
	"category",
	"defaultSize",
	"avLst",
	"gdLst",
	"ahLst",
	"ports",
	"textRect",
	"labelSlots",
	"styleDefaults",
	"pathLst",
}

@(private = "file")
dec_list_array :: proc(c: ^Ctx, v: ^Jvalue) -> bool {
	if v.kind != .Array {
		type_error(c, v, "a sequence")
		return false
	}
	return true
}

dec_shape :: proc(c: ^Ctx, v: ^Jvalue) -> (Raw_Shape, bool) {
	fs: Fields
	out: Raw_Shape
	if !fields_init(c, v, "ShapeDef", SHAPE_FIELDS[:], false, &fs) {return out, false}
	for k in 0 ..< fs.n_order {
		idx := fs.order[k]
		node := fs.f[idx]
		switch idx {
		case 0:
			n, ok := dec_u32(c, node)
			if !ok {return out, false}
			out.meta.version = n
		case 1:
			s, ok := dec_string(c, node)
			if !ok {return out, false}
			out.def.id = s
		case 2:
			s, ok := dec_string(c, node)
			if !ok {return out, false}
			out.meta.name = s
		case 3:
			s, ok := dec_opt_string(c, node)
			if !ok {return out, false}
			out.meta.category = s
		case 4:
			if node.kind != .Array {
				type_error(c, node, "an array of length 2")
				return out, false
			}
			a, ok := dec_size_item(c, node, 0)
			if !ok {return out, false}
			b, b_ok := dec_size_item(c, node, 1)
			if !b_ok {return out, false}
			if len(node.items) != 2 {
				tmp: [24]u8
				if len(node.items) < 2 {
					fail(c, .Schema, "", 0, "invalid length ", strconv.write_int(tmp[:], i64(len(node.items)), 10), ", expected an array of length 2")
				} else {
					fail(c, .Schema, "", 0, "invalid length ", strconv.write_int(tmp[:], i64(len(node.items)), 10), ", expected fewer elements in array")
				}
				return out, false
			}
			out.def.default_size = [2]f64{a, b}
		case 5:
			if !dec_list_array(c, node) {return out, false}
			list, ok := take_slice(&c.scratch, dg.Adjust_Value, len(node.items))
			if !ok {
				fail_alloc(c)
				return out, false
			}
			for i in 0 ..< len(node.items) {
				a, a_ok := dec_adjust(c, &node.items[i])
				if !a_ok {return out, false}
				list[i] = a
			}
			out.def.av_lst = list
		case 6:
			if !dec_list_array(c, node) {return out, false}
			list, ok := take_slice(&c.scratch, Raw_Guide, len(node.items))
			if !ok {
				fail_alloc(c)
				return out, false
			}
			for i in 0 ..< len(node.items) {
				g, g_ok := dec_guide(c, &node.items[i])
				if !g_ok {return out, false}
				list[i] = g
			}
			out.guides = list
		case 7:
			if !dec_list_array(c, node) {return out, false}
			list, ok := take_slice(&c.scratch, dg.Adjust_Handle, len(node.items))
			if !ok {
				fail_alloc(c)
				return out, false
			}
			for i in 0 ..< len(node.items) {
				h, h_ok := dec_handle(c, &node.items[i])
				if !h_ok {return out, false}
				list[i] = h
			}
			out.def.ah_lst = list
		case 8:
			if !dec_list_array(c, node) {return out, false}
			list, ok := take_slice(&c.scratch, dg.Port_Def, len(node.items))
			metas, metas_ok := take_slice(&c.scratch, Port_Meta, len(node.items))
			if !ok || !metas_ok {
				fail_alloc(c)
				return out, false
			}
			for i in 0 ..< len(node.items) {
				pd, pm, p_ok := dec_port(c, &node.items[i])
				if !p_ok {return out, false}
				list[i] = pd
				metas[i] = pm
			}
			out.def.ports = list
			out.meta.ports = metas
		case 9:
			if node.kind == .Null {continue}
			r, ok := dec_text_rect(c, node)
			if !ok {return out, false}
			tr: Maybe(dg.Text_Rect_Def)
			tr = r
			out.def.text_rect = tr
		case 10:
			if !dec_list_array(c, node) {return out, false}
			list, ok := take_slice(&c.scratch, dg.Label_Slot_Def, len(node.items))
			if !ok {
				fail_alloc(c)
				return out, false
			}
			for i in 0 ..< len(node.items) {
				s, s_ok := dec_label_slot(c, &node.items[i])
				if !s_ok {return out, false}
				list[i] = s
			}
			out.def.label_slots = list
		case 11:
			if node.kind == .Null {continue}
			st, ok := dec_style(c, node)
			if !ok {return out, false}
			full: Maybe(edit.Visual_Style)
			full = st
			out.meta.style_defaults = full
			// Only the stroke width fits dg.Visual_Style; presence is preserved even when empty.
			narrow: Maybe(dg.Visual_Style)
			narrow = dg.Visual_Style {
				stroke_width = st.stroke_width,
			}
			out.def.style_defaults = narrow
		case 12:
			if !dec_list_array(c, node) {return out, false}
			list, ok := take_slice(&c.scratch, dg.Path_Def, len(node.items))
			metas, metas_ok := take_slice(&c.scratch, Path_Meta, len(node.items))
			if !ok || !metas_ok {
				fail_alloc(c)
				return out, false
			}
			for i in 0 ..< len(node.items) {
				pd, pm, p_ok := dec_path(c, &node.items[i])
				if !p_ok {return out, false}
				list[i] = pd
				metas[i] = pm
			}
			out.def.path_lst = list
			out.meta.paths = metas
		}
	}
	// Optional lists default to empty; keep port/path metadata aligned in length.
	if !fields_finish(c, &fs, 0b1_0000_0001_0111) {return out, false}
	extras, extras_ok := collect_extras(c, v, SHAPE_FIELDS[:])
	if !extras_ok {return out, false}
	out.meta.extra = extras
	return out, true
}

@(private = "file")
dec_size_item :: proc(c: ^Ctx, arr: ^Jvalue, i: int) -> (f64, bool) {
	if i >= len(arr.items) {return 0, true}
	return dec_f64(c, &arr.items[i])
}
