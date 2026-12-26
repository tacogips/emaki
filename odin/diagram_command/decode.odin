// decode.odin: request text -> typed Command (command.rs validate_request + serde decoding).
//
// Everything reuses diagram_io: UTF-8 check, the serde_json compatible parser (depth limit 128,
// last duplicate key wins, sorted members), the `Dec` scalar/collection decoders and the
// endpoint, heads, style and scene-routing decoders. Only command-specific fields are handled
// here. Strings of the decoded command borrow the request text or live in the allocator `a`.
//
// Error precedence (design.md "Error precedence"):
//   1. invalid UTF-8, syntax error, depth, non-object          -> invalid_json
//   2. missing / non-string `cmd`                              -> missing_field (cmd)
//   3. unknown command, then the first unknown key (byte order) -> unknown_command, unknown_field
//   4. apply_ops: each op in order: object, string `op`, known tag, allowed keys, then the whole
//      op decoded before the next one is looked at (index attached)
//   5. the remaining command fields: present members in key order, then omissions in
//      declaration order.
package emaki_diagram_command

import dg "../diagram"
import edit "../diagram_edit"
import io "../diagram_io"
import "core:mem"

MISSING_PREFIX :: "missing field `"

DELETE_MODE_NAMES := [2]string{"cascade", "detach"}
OUTLINE_MODE_NAMES := [2]string{"short", "full"}

@(private = "file")
APPLY_FIELDS := [?]string{"cmd", "ops"}
@(private = "file")
BARE_FIELDS := [?]string{"cmd"}
@(private = "file")
SET_CAMERA_FIELDS := [?]string{"cmd", "panX", "panY", "zoom"}
@(private = "file")
ZOOM_AT_FIELDS := [?]string{"cmd", "screenX", "screenY", "zoom"}
@(private = "file")
FIT_FIELDS := [?]string{"cmd", "viewportW", "viewportH", "margin"}
@(private = "file")
LIST_SHAPES_FIELDS := [?]string{"cmd", "namespace", "category"}
@(private = "file")
OUTLINE_FIELDS := [?]string{"cmd", "scene", "ids"}
@(private = "file")
GET_ELEMENT_FIELDS := [?]string{"cmd", "id"}
@(private = "file")
EXPORT_SVG_FIELDS := [?]string{"cmd", "scene", "padding", "background"}

// Allowed keys of a command, or nil for an unknown command name.
command_fields :: proc(name: string) -> []string {
	switch name {
	case "apply_ops":
		return APPLY_FIELDS[:]
	case "undo", "redo", "export_jsonl":
		return BARE_FIELDS[:]
	case "set_camera":
		return SET_CAMERA_FIELDS[:]
	case "zoom_at":
		return ZOOM_AT_FIELDS[:]
	case "fit_to_content":
		return FIT_FIELDS[:]
	case "list_shapes":
		return LIST_SHAPES_FIELDS[:]
	case "scene_outline":
		return OUTLINE_FIELDS[:]
	case "get_element":
		return GET_ELEMENT_FIELDS[:]
	case "export_svg":
		return EXPORT_SVG_FIELDS[:]
	}
	return nil
}

@(private = "file")
contains :: proc(list: []string, key: string) -> bool {
	for k in list {
		if k == key {return true}
	}
	return false
}

@(private = "file")
has_prefix :: proc(s, prefix: string) -> bool {
	return len(s) >= len(prefix) && s[:len(prefix)] == prefix
}

// Joins strings in `a`. Reports the sticky buffer failure as a native status.
@(private = "file")
join :: proc(a: mem.Allocator, parts: ..string) -> (string, Status) {
	b := io.buf_make(a)
	for p in parts {
		io.buf_str(&b, p)
	}
	if st := buf_status(&b); st != .Ok {
		io.buf_free(&b)
		return "", st
	}
	return io.buf_view(&b), .Ok
}

// One-based line and byte column of a serde_json error position (bytes consumed so far).
line_col :: proc(text: string, off: int) -> (line, col: int) {
	line = 1
	last := 0
	end := min(off, len(text))
	for i in 0 ..< end {
		if text[i] == '\n' {
			line += 1
			last = i + 1
		}
	}
	return line, off - last
}

@(private = "file")
fail_static :: proc(code: Error_Code, field: Maybe(string), index: Maybe(int), message: string) -> (Command, Command_Error, Status) {
	return nil, Command_Error{code = code, op_index = index, field = field, message = message}, .Command_Error
}

// Converts a failed io.Dec into a command error: a missing-field diagnostic names its field,
// everything else is invalid_value without a field.
@(private = "file")
dec_failure :: proc(d: ^io.Dec, index: Maybe(int)) -> (Command, Command_Error, Status) {
	#partial switch d.status {
	case .Out_Of_Memory:
		return nil, Command_Error{}, .Out_Of_Memory
	case .Capacity:
		return nil, Command_Error{}, .Capacity
	}
	e := Command_Error {
		code     = .Invalid_Value,
		op_index = index,
		message  = d.msg,
	}
	if has_prefix(d.msg, MISSING_PREFIX) {
		rest := d.msg[len(MISSING_PREFIX):]
		end := 0
		for end < len(rest) && rest[end] != '`' {
			end += 1
		}
		e.code = .Missing_Field
		e.field = rest[:end]
	}
	return nil, e, .Command_Error
}

// ---------------------------------------------------------------------------------------
// Optional-field decoders (null and absence both mean none)
// ---------------------------------------------------------------------------------------

@(private = "file")
dec_m_adj :: proc(d: ^io.Dec, v: io.Value, out: ^Maybe([]dg.Adj_Entry)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	tmp: []dg.Adj_Entry
	if !io.dec_adj(d, v, &tmp) {return false}
	out^ = tmp
	return true
}

@(private = "file")
dec_m_labels :: proc(d: ^io.Dec, v: io.Value, out: ^Maybe([]edit.Label_Entry)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	tmp: []edit.Label_Entry
	if !io.dec_labels(d, v, &tmp) {return false}
	out^ = tmp
	return true
}

@(private = "file")
dec_m_waypoints :: proc(d: ^io.Dec, v: io.Value, out: ^Maybe([][2]f64)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	tmp: [][2]f64
	if !io.dec_waypoints(d, v, &tmp) {return false}
	out^ = tmp
	return true
}

@(private = "file")
dec_m_heads :: proc(d: ^io.Dec, v: io.Value, out: ^Maybe(dg.Arrowheads)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	tmp: dg.Arrowheads
	if !io.dec_heads(d, v, &tmp) {return false}
	out^ = tmp
	return true
}

@(private = "file")
dec_m_pair :: proc(d: ^io.Dec, v: io.Value, out: ^Maybe([2]f64)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	tmp: [2]f64
	if !io.dec_f64_tuple(d, v, tmp[:]) {return false}
	out^ = tmp
	return true
}

@(private = "file")
dec_m_routing :: proc(d: ^io.Dec, v: io.Value, out: ^Maybe(dg.Routing_Kind)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	tmp: dg.Routing_Kind
	if !io.dec_routing(d, v, &tmp) {return false}
	out^ = tmp
	return true
}

@(private = "file")
dec_m_axis :: proc(d: ^io.Dec, v: io.Value, out: ^Maybe(dg.Routing_Axis)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	tmp: dg.Routing_Axis
	if !io.dec_axis(d, v, &tmp) {return false}
	out^ = tmp
	return true
}

// Option<ConnectorEndpoint>: null leaves the endpoint absent (nil).
@(private = "file")
dec_m_endpoint :: proc(d: ^io.Dec, v: io.Value, out: ^edit.Endpoint) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	return io.dec_endpoint(d, v, out)
}

@(private = "file")
dec_m_scene_routing :: proc(d: ^io.Dec, v: io.Value, out: ^Maybe(edit.Scene_Routing)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	tmp: edit.Scene_Routing
	if !io.dec_scene_routing(d, v, &tmp) {return false}
	out^ = tmp
	return true
}

@(private = "file")
dec_m_outline_mode :: proc(d: ^io.Dec, v: io.Value, out: ^Maybe(Outline_Mode)) -> bool {
	if v.kind == .Null {
		out^ = nil
		return true
	}
	idx: int
	if !io.dec_enum(d, v, OUTLINE_MODE_NAMES[:], &idx) {return false}
	out^ = Outline_Mode(idx)
	return true
}

// ---------------------------------------------------------------------------------------
// The ten reducer operations. Members are visited in key order; required fields that were
// never seen are reported afterwards in declaration order.
// ---------------------------------------------------------------------------------------

@(private = "file")
dec_add_element :: proc(d: ^io.Dec, item: io.Value, o: ^edit.Add_Element) -> bool {
	have_shape, have_x, have_y := false, false, false
	for m in item.members {
		good := true
		switch m.key {
		case "id":
			good = io.dec_opt_string(d, m.val, &o.id)
		case "ref":
			good = io.dec_opt_string(d, m.val, &o.ref_name)
		case "scene":
			good = io.dec_opt_string(d, m.val, &o.scene)
		case "shape":
			good = io.dec_string(d, m.val, &o.shape)
			have_shape = true
		case "x":
			good = io.dec_f64(d, m.val, &o.x)
			have_x = true
		case "y":
			good = io.dec_f64(d, m.val, &o.y)
			have_y = true
		case "w":
			good = io.dec_opt_f64(d, m.val, &o.w)
		case "h":
			good = io.dec_opt_f64(d, m.val, &o.h)
		case "rot":
			good = io.dec_opt_f64(d, m.val, &o.rot)
		case "flipX":
			good = io.dec_opt_bool(d, m.val, &o.flip_x)
		case "flipY":
			good = io.dec_opt_bool(d, m.val, &o.flip_y)
		case "adj":
			good = dec_m_adj(d, m.val, &o.adj)
		case "class":
			good = io.dec_opt_string(d, m.val, &o.class)
		case "style":
			good = io.dec_opt_style(d, m.val, &o.style)
		case "labels":
			good = dec_m_labels(d, m.val, &o.labels)
		case "z":
			good = io.dec_opt_string(d, m.val, &o.z)
		}
		if !good {return false}
	}
	if !have_shape {return io.dec_missing(d, "shape")}
	if !have_x {return io.dec_missing(d, "x")}
	if !have_y {return io.dec_missing(d, "y")}
	return true
}

@(private = "file")
dec_update_element :: proc(d: ^io.Dec, item: io.Value, o: ^edit.Update_Element) -> bool {
	have_id := false
	for m in item.members {
		good := true
		switch m.key {
		case "id":
			good = io.dec_string(d, m.val, &o.id)
			have_id = true
		case "shape":
			good = io.dec_opt_string(d, m.val, &o.shape)
		case "x":
			good = io.dec_opt_f64(d, m.val, &o.x)
		case "y":
			good = io.dec_opt_f64(d, m.val, &o.y)
		case "w":
			good = io.dec_opt_f64(d, m.val, &o.w)
		case "h":
			good = io.dec_opt_f64(d, m.val, &o.h)
		case "rot":
			good = io.dec_opt_f64(d, m.val, &o.rot)
		case "flipX":
			good = io.dec_opt_bool(d, m.val, &o.flip_x)
		case "flipY":
			good = io.dec_opt_bool(d, m.val, &o.flip_y)
		case "adj":
			good = dec_m_adj(d, m.val, &o.adj)
		case "class":
			good = io.dec_opt_string(d, m.val, &o.class)
		case "style":
			good = io.dec_opt_style(d, m.val, &o.style)
		case "labels":
			good = dec_m_labels(d, m.val, &o.labels)
		case "z":
			good = io.dec_opt_string(d, m.val, &o.z)
		case "hidden":
			good = io.dec_opt_bool(d, m.val, &o.hidden)
		case "locked":
			good = io.dec_opt_bool(d, m.val, &o.locked)
		case "name":
			good = io.dec_opt_string(d, m.val, &o.name)
		}
		if !good {return false}
	}
	if !have_id {return io.dec_missing(d, "id")}
	return true
}

@(private = "file")
dec_move_elements :: proc(d: ^io.Dec, item: io.Value, o: ^edit.Move_Elements) -> bool {
	have_ids, have_dx, have_dy := false, false, false
	for m in item.members {
		good := true
		switch m.key {
		case "ids":
			good = io.dec_strings(d, m.val, &o.ids)
			have_ids = true
		case "dx":
			good = io.dec_f64(d, m.val, &o.dx)
			have_dx = true
		case "dy":
			good = io.dec_f64(d, m.val, &o.dy)
			have_dy = true
		}
		if !good {return false}
	}
	if !have_ids {return io.dec_missing(d, "ids")}
	if !have_dx {return io.dec_missing(d, "dx")}
	if !have_dy {return io.dec_missing(d, "dy")}
	return true
}

@(private = "file")
dec_delete_elements :: proc(d: ^io.Dec, item: io.Value, o: ^edit.Delete_Elements) -> bool {
	have_ids := false
	for m in item.members {
		good := true
		switch m.key {
		case "ids":
			good = io.dec_strings(d, m.val, &o.ids)
			have_ids = true
		case "mode":
			idx: int
			good = io.dec_enum(d, m.val, DELETE_MODE_NAMES[:], &idx)
			if good {o.mode = edit.Delete_Mode(idx)}
		}
		if !good {return false}
	}
	if !have_ids {return io.dec_missing(d, "ids")}
	return true
}

@(private = "file")
dec_add_connector :: proc(d: ^io.Dec, item: io.Value, o: ^edit.Add_Connector) -> bool {
	have_from, have_to := false, false
	for m in item.members {
		good := true
		switch m.key {
		case "id":
			good = io.dec_opt_string(d, m.val, &o.id)
		case "ref":
			good = io.dec_opt_string(d, m.val, &o.ref_name)
		case "scene":
			good = io.dec_opt_string(d, m.val, &o.scene)
		case "from":
			good = io.dec_endpoint(d, m.val, &o.from)
			have_from = true
		case "to":
			good = io.dec_endpoint(d, m.val, &o.to)
			have_to = true
		case "routing":
			good = dec_m_routing(d, m.val, &o.routing)
		case "axis":
			good = dec_m_axis(d, m.val, &o.axis)
		case "bend":
			good = io.dec_opt_f64(d, m.val, &o.bend)
		case "lane":
			good = io.dec_opt_f64(d, m.val, &o.lane)
		case "avoid":
			good = io.dec_opt_bool(d, m.val, &o.avoid)
		case "waypoints":
			good = dec_m_waypoints(d, m.val, &o.waypoints)
		case "heads":
			good = dec_m_heads(d, m.val, &o.heads)
		case "label":
			good = io.dec_opt_string(d, m.val, &o.label)
		case "labelPos":
			good = io.dec_opt_f64(d, m.val, &o.label_pos)
		case "labelOffset":
			good = dec_m_pair(d, m.val, &o.label_offset)
		case "class":
			good = io.dec_opt_string(d, m.val, &o.class)
		case "style":
			good = io.dec_opt_style(d, m.val, &o.style)
		case "z":
			good = io.dec_opt_string(d, m.val, &o.z)
		}
		if !good {return false}
	}
	if !have_from {return io.dec_missing(d, "from")}
	if !have_to {return io.dec_missing(d, "to")}
	return true
}

@(private = "file")
dec_update_connector :: proc(d: ^io.Dec, item: io.Value, o: ^edit.Update_Connector) -> bool {
	have_id := false
	for m in item.members {
		good := true
		switch m.key {
		case "id":
			good = io.dec_string(d, m.val, &o.id)
			have_id = true
		case "from":
			good = dec_m_endpoint(d, m.val, &o.from)
		case "to":
			good = dec_m_endpoint(d, m.val, &o.to)
		case "routing":
			good = dec_m_routing(d, m.val, &o.routing)
		case "axis":
			good = dec_m_axis(d, m.val, &o.axis)
		case "bend":
			good = io.dec_opt_f64(d, m.val, &o.bend)
		case "lane":
			good = io.dec_opt_f64(d, m.val, &o.lane)
		case "avoid":
			good = io.dec_opt_bool(d, m.val, &o.avoid)
		case "waypoints":
			good = dec_m_waypoints(d, m.val, &o.waypoints)
		case "heads":
			good = dec_m_heads(d, m.val, &o.heads)
		case "label":
			good = io.dec_opt_string(d, m.val, &o.label)
		case "labelPos":
			good = io.dec_opt_f64(d, m.val, &o.label_pos)
		case "labelOffset":
			good = dec_m_pair(d, m.val, &o.label_offset)
		case "class":
			good = io.dec_opt_string(d, m.val, &o.class)
		case "style":
			good = io.dec_opt_style(d, m.val, &o.style)
		case "z":
			good = io.dec_opt_string(d, m.val, &o.z)
		}
		if !good {return false}
	}
	if !have_id {return io.dec_missing(d, "id")}
	return true
}

@(private = "file")
dec_delete_connectors :: proc(d: ^io.Dec, item: io.Value, o: ^edit.Delete_Connectors) -> bool {
	have_ids := false
	for m in item.members {
		if m.key == "ids" {
			if !io.dec_strings(d, m.val, &o.ids) {return false}
			have_ids = true
		}
	}
	if !have_ids {return io.dec_missing(d, "ids")}
	return true
}

@(private = "file")
dec_upsert_style :: proc(d: ^io.Dec, item: io.Value, o: ^edit.Upsert_Style) -> bool {
	have_id, have_style := false, false
	for m in item.members {
		good := true
		switch m.key {
		case "id":
			good = io.dec_string(d, m.val, &o.id)
			have_id = true
		case "extends":
			good = io.dec_opt_string(d, m.val, &o.extends)
		case "style":
			good = io.dec_style(d, m.val, &o.style)
			have_style = true
		}
		if !good {return false}
	}
	if !have_id {return io.dec_missing(d, "id")}
	if !have_style {return io.dec_missing(d, "style")}
	return true
}

@(private = "file")
dec_delete_style :: proc(d: ^io.Dec, item: io.Value, o: ^edit.Delete_Style) -> bool {
	have_id := false
	for m in item.members {
		if m.key == "id" {
			if !io.dec_string(d, m.val, &o.id) {return false}
			have_id = true
		}
	}
	if !have_id {return io.dec_missing(d, "id")}
	return true
}

@(private = "file")
dec_set_scene_meta :: proc(d: ^io.Dec, item: io.Value, o: ^edit.Set_Scene_Meta) -> bool {
	for m in item.members {
		good := true
		switch m.key {
		case "scene":
			good = io.dec_opt_string(d, m.val, &o.scene)
		case "name":
			good = io.dec_opt_string(d, m.val, &o.name)
		case "routing":
			good = dec_m_scene_routing(d, m.val, &o.routing)
		}
		if !good {return false}
	}
	return true
}

// Decodes the body of one operation whose tag is known. Returns false with `d` set on failure.
@(private = "file")
dec_op_body :: proc(d: ^io.Dec, tag: string, item: io.Value, out: ^edit.Reducer_Op) -> bool {
	switch tag {
	case "add_element":
		o: edit.Add_Element
		if !dec_add_element(d, item, &o) {return false}
		out^ = o
	case "update_element":
		o: edit.Update_Element
		if !dec_update_element(d, item, &o) {return false}
		out^ = o
	case "move_elements":
		o: edit.Move_Elements
		if !dec_move_elements(d, item, &o) {return false}
		out^ = o
	case "delete_elements":
		o: edit.Delete_Elements
		if !dec_delete_elements(d, item, &o) {return false}
		out^ = o
	case "add_connector":
		o: edit.Add_Connector
		if !dec_add_connector(d, item, &o) {return false}
		out^ = o
	case "update_connector":
		o: edit.Update_Connector
		if !dec_update_connector(d, item, &o) {return false}
		out^ = o
	case "delete_connectors":
		o: edit.Delete_Connectors
		if !dec_delete_connectors(d, item, &o) {return false}
		out^ = o
	case "upsert_style":
		o: edit.Upsert_Style
		if !dec_upsert_style(d, item, &o) {return false}
		out^ = o
	case "delete_style":
		o: edit.Delete_Style
		if !dec_delete_style(d, item, &o) {return false}
		out^ = o
	case "set_scene_meta":
		o: edit.Set_Scene_Meta
		if !dec_set_scene_meta(d, item, &o) {return false}
		out^ = o
	case:
		return io.dec_msg(d, "unknown op")
	}
	return true
}

@(private = "file")
dec_ops :: proc(a: mem.Allocator, d: ^io.Dec, arr: io.Value) -> (cmd: Command, err: Command_Error, st: Status) {
	n := len(arr.items)
	ops: []edit.Reducer_Op
	if n > 0 {
		made, merr := make([]edit.Reducer_Op, n, a)
		if merr != nil {return nil, Command_Error{}, .Out_Of_Memory}
		ops = made
	}
	for i in 0 ..< n {
		item := arr.items[i]
		if item.kind != .Object {
			return fail_static(.Invalid_Value, nil, i, "op must be an object")
		}
		ti := io.find_member(item.members, "op")
		if ti < 0 || item.members[ti].val.kind != .String {
			return fail_static(.Missing_Field, "op", i, "missing op")
		}
		tag := item.members[ti].val.s
		known := edit.known_op_fields(tag)
		if known == nil {
			msg, jst := join(a, "unknown op ", tag)
			if jst != .Ok {return nil, Command_Error{}, jst}
			return fail_static(.Unknown_Op, "op", i, msg)
		}
		for m in item.members {
			if m.key != "op" && !contains(known, m.key) {
				return fail_static(.Unknown_Field, m.key, i, "unknown op field")
			}
		}
		if !dec_op_body(d, tag, item, &ops[i]) {
			return dec_failure(d, i)
		}
	}
	return Cmd_Apply_Ops{ops = ops}, Command_Error{}, .Ok
}

// ---------------------------------------------------------------------------------------
// Commands
// ---------------------------------------------------------------------------------------

// Test builds count decodes, per thread, so a caller can show a request is decoded once.
when ODIN_TEST {
	@(thread_local)
	decode_calls: int
}

// Decodes one command. On .Ok `cmd` is set; on .Command_Error `err` is set (strings static, in
// `a` or borrowed from `text`); other statuses are native failures with nothing set.
decode_text :: proc(text: string, a: mem.Allocator) -> (cmd: Command, err: Command_Error, st: Status) {
	when ODIN_TEST {
		decode_calls += 1
	}
	if _, valid := io.first_invalid_utf8(text); !valid {
		return fail_static(.Invalid_Json, nil, nil, "request is not valid UTF-8")
	}
	p := io.parser_make(text, a)
	root, ok := io.parse_document(&p)
	if !ok {
		#partial switch p.code {
		case .Oom:
			return nil, Command_Error{}, .Out_Of_Memory
		case .Capacity:
			return nil, Command_Error{}, .Capacity
		}
		line, col := line_col(text, p.col)
		lb: [24]byte
		cb: [24]byte
		msg, jst := join(a, io.syn_text(p.code), " at line ", io.fmt_uint(lb[:], u64(line)), " column ", io.fmt_uint(cb[:], u64(col)))
		if jst != .Ok {return nil, Command_Error{}, jst}
		return fail_static(.Invalid_Json, nil, nil, msg)
	}
	if root.kind != .Object {
		return fail_static(.Invalid_Json, nil, nil, "command must be an object")
	}
	ci := io.find_member(root.members, "cmd")
	if ci < 0 || root.members[ci].val.kind != .String {
		return fail_static(.Missing_Field, "cmd", nil, "missing command")
	}
	name := root.members[ci].val.s
	fields := command_fields(name)
	if fields == nil {
		msg, jst := join(a, "unknown command ", name)
		if jst != .Ok {return nil, Command_Error{}, jst}
		return fail_static(.Unknown_Command, "cmd", nil, msg)
	}
	for m in root.members {
		if !contains(fields, m.key) {
			return fail_static(.Unknown_Field, m.key, nil, "unknown command field")
		}
	}

	d := io.Dec {
		a = a,
	}
	switch name {
	case "apply_ops":
		oi := io.find_member(root.members, "ops")
		if oi >= 0 && root.members[oi].val.kind == .Array {
			return dec_ops(a, &d, root.members[oi].val)
		}
		if oi < 0 {
			io.dec_missing(&d, "ops")
		} else {
			io.dec_type_error(&d, root.members[oi].val, "a sequence")
		}
		return dec_failure(&d, nil)
	case "undo":
		return Cmd_Undo{}, Command_Error{}, .Ok
	case "redo":
		return Cmd_Redo{}, Command_Error{}, .Ok
	case "export_jsonl":
		return Cmd_Export_Jsonl{}, Command_Error{}, .Ok
	case "set_camera":
		c: Cmd_Set_Camera
		hx, hy, hz := false, false, false
		good := true
		for m in root.members {
			switch m.key {
			case "panX":
				good = io.dec_f64(&d, m.val, &c.pan_x)
				hx = true
			case "panY":
				good = io.dec_f64(&d, m.val, &c.pan_y)
				hy = true
			case "zoom":
				good = io.dec_f64(&d, m.val, &c.zoom)
				hz = true
			}
			if !good {return dec_failure(&d, nil)}
		}
		if !hx {io.dec_missing(&d, "panX"); return dec_failure(&d, nil)}
		if !hy {io.dec_missing(&d, "panY"); return dec_failure(&d, nil)}
		if !hz {io.dec_missing(&d, "zoom"); return dec_failure(&d, nil)}
		return c, Command_Error{}, .Ok
	case "zoom_at":
		c: Cmd_Zoom_At
		hx, hy, hz := false, false, false
		good := true
		for m in root.members {
			switch m.key {
			case "screenX":
				good = io.dec_f64(&d, m.val, &c.screen_x)
				hx = true
			case "screenY":
				good = io.dec_f64(&d, m.val, &c.screen_y)
				hy = true
			case "zoom":
				good = io.dec_f64(&d, m.val, &c.zoom)
				hz = true
			}
			if !good {return dec_failure(&d, nil)}
		}
		if !hx {io.dec_missing(&d, "screenX"); return dec_failure(&d, nil)}
		if !hy {io.dec_missing(&d, "screenY"); return dec_failure(&d, nil)}
		if !hz {io.dec_missing(&d, "zoom"); return dec_failure(&d, nil)}
		return c, Command_Error{}, .Ok
	case "fit_to_content":
		c: Cmd_Fit_To_Content
		hw, hh := false, false
		good := true
		for m in root.members {
			switch m.key {
			case "viewportW":
				good = io.dec_f64(&d, m.val, &c.viewport_w)
				hw = true
			case "viewportH":
				good = io.dec_f64(&d, m.val, &c.viewport_h)
				hh = true
			case "margin":
				good = io.dec_opt_f64(&d, m.val, &c.margin)
			}
			if !good {return dec_failure(&d, nil)}
		}
		if !hw {io.dec_missing(&d, "viewportW"); return dec_failure(&d, nil)}
		if !hh {io.dec_missing(&d, "viewportH"); return dec_failure(&d, nil)}
		return c, Command_Error{}, .Ok
	case "list_shapes":
		c: Cmd_List_Shapes
		good := true
		for m in root.members {
			switch m.key {
			case "namespace":
				good = io.dec_opt_string(&d, m.val, &c.namespace)
			case "category":
				good = io.dec_opt_string(&d, m.val, &c.category)
			}
			if !good {return dec_failure(&d, nil)}
		}
		return c, Command_Error{}, .Ok
	case "scene_outline":
		c: Cmd_Scene_Outline
		good := true
		for m in root.members {
			switch m.key {
			case "scene":
				good = io.dec_opt_string(&d, m.val, &c.scene)
			case "ids":
				good = dec_m_outline_mode(&d, m.val, &c.ids)
			}
			if !good {return dec_failure(&d, nil)}
		}
		return c, Command_Error{}, .Ok
	case "get_element":
		c: Cmd_Get_Element
		hi := false
		good := true
		for m in root.members {
			if m.key == "id" {
				good = io.dec_string(&d, m.val, &c.id)
				hi = true
			}
			if !good {return dec_failure(&d, nil)}
		}
		if !hi {io.dec_missing(&d, "id"); return dec_failure(&d, nil)}
		return c, Command_Error{}, .Ok
	case "export_svg":
		c: Cmd_Export_Svg
		good := true
		for m in root.members {
			switch m.key {
			case "scene":
				good = io.dec_opt_string(&d, m.val, &c.scene)
			case "padding":
				good = io.dec_opt_f64(&d, m.val, &c.padding)
			case "background":
				good = io.dec_opt_string(&d, m.val, &c.background)
			}
			if !good {return dec_failure(&d, nil)}
		}
		return c, Command_Error{}, .Ok
	}
	return fail_static(.Unknown_Command, "cmd", nil, "unknown command")
}

// Decodes request text into a command that owns a copy of the input and the decoded tree.
// `out` must be zero or destroyed. On failure only `status` (and `error` for a command error)
// is set; the error strings are owned by the result.
decode_command :: proc(text: string, out: ^Decoded_Command, allocator: mem.Allocator) {
	out^ = Decoded_Command{}
	edit.region_init(&out.region, allocator)
	ra := edit.region_allocator(&out.region)
	copy_text, ok := edit.cl_str(ra, text)
	if !ok {
		decoded_fail(out, .Out_Of_Memory)
		return
	}
	cmd, err, st := decode_text(copy_text, ra)
	switch st {
	case .Ok:
		out.command = cmd
		out.status = .Ok
	case .Command_Error:
		out.error = err
		out.status = .Command_Error
	case .Out_Of_Memory, .Capacity, .Generation_Exhausted, .Geometry, .Invalid_Input:
		decoded_fail(out, st)
	}
}

@(private = "file")
decoded_fail :: proc(out: ^Decoded_Command, st: Status) {
	backing := out.region.backing
	edit.region_free(&out.region)
	out^ = Decoded_Command{}
	edit.region_init(&out.region, backing)
	out.status = st
}
