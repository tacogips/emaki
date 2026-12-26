// wire.odin: typed values -> compact JSON (commands, the ten reducer ops, responses, errors)
// and execute_json.
//
// Values are assembled as io.Value trees with diagram_io's encoders (enc_style, enc_endpoint,
// enc_adj, enc_labels, f64_array) and printed with io.print_value, never by concatenating raw
// JSON. Absent command and operation options are written as null (as serde does for the Rust
// structs); nested model values follow the model's own skip rules because they come from the
// io encoders. Non-finite numbers become null (serde_json), never bare tokens.
package emaki_diagram_command

import dg "../diagram"
import cat "../diagram_catalog"
import edit "../diagram_edit"
import io "../diagram_io"
import "core:mem"

// ---------------------------------------------------------------------------------------
// Small value helpers. Failures are recorded in the writer (w.failed) and checked by callers
// once the whole value is built.
// ---------------------------------------------------------------------------------------

@(private = "file")
opt_str :: proc(m: Maybe(string)) -> io.Value {
	if s, has := m.?; has {return io.v_str(s)}
	return io.Value{}
}

@(private = "file")
opt_f64 :: proc(m: Maybe(f64)) -> io.Value {
	if f, has := m.?; has {return io.v_f64(f)}
	return io.Value{}
}

@(private = "file")
opt_bool :: proc(m: Maybe(bool)) -> io.Value {
	if b, has := m.?; has {return io.v_bool(b)}
	return io.Value{}
}

@(private = "file")
enum_value :: proc(w: ^io.Writer, names: []string, i: int) -> io.Value {
	if i < 0 || i >= len(names) {
		io.w_fail(w, .Invalid_Input, "enum value out of range")
		return io.Value{}
	}
	return io.v_str(names[i])
}

@(private = "file")
object_value :: proc(w: ^io.Writer, ms: ^io.Members) -> io.Value {
	obj, ok := io.members_finish(w, ms)
	if !ok {return io.Value{}}
	return io.Value{kind = .Object, members = obj}
}

@(private = "file")
array_of :: proc(w: ^io.Writer, n: int) -> ([]io.Value, bool) {
	if n == 0 {return nil, true}
	items, err := make([]io.Value, n, w.ra)
	if err != nil {return nil, io.w_oom(w)}
	return items, true
}

@(private = "file")
str_array :: proc(w: ^io.Writer, ids: []string) -> io.Value {
	items, ok := array_of(w, len(ids))
	if !ok {return io.Value{}}
	for i in 0 ..< len(ids) {
		items[i] = io.v_str(ids[i])
	}
	return io.Value{kind = .Array, items = items}
}

@(private = "file")
m_adj :: proc(w: ^io.Writer, m: Maybe([]dg.Adj_Entry)) -> io.Value {
	if a, has := m.?; has {
		v, _ := io.enc_adj(w, a)
		return v
	}
	return io.Value{}
}

@(private = "file")
m_labels :: proc(w: ^io.Writer, m: Maybe([]edit.Label_Entry)) -> io.Value {
	if l, has := m.?; has {
		v, _ := io.enc_labels(w, l)
		return v
	}
	return io.Value{}
}

@(private = "file")
m_style :: proc(w: ^io.Writer, m: Maybe(edit.Visual_Style)) -> io.Value {
	if s, has := m.?; has {
		st := s
		v, _ := io.enc_style(w, &st)
		return v
	}
	return io.Value{}
}

@(private = "file")
m_pair :: proc(w: ^io.Writer, m: Maybe([2]f64)) -> io.Value {
	if p, has := m.?; has {
		pt := p
		v, _ := io.f64_array(w, pt[:])
		return v
	}
	return io.Value{}
}

@(private = "file")
m_waypoints :: proc(w: ^io.Writer, m: Maybe([][2]f64)) -> io.Value {
	if wp, has := m.?; has {
		items, ok := array_of(w, len(wp))
		if !ok {return io.Value{}}
		for i in 0 ..< len(wp) {
			pt := wp[i]
			items[i], _ = io.f64_array(w, pt[:])
		}
		return io.Value{kind = .Array, items = items}
	}
	return io.Value{}
}

// Arrowheads as the model writes them: only the present ends, an empty object when none.
@(private = "file")
heads_value :: proc(w: ^io.Writer, h: dg.Arrowheads) -> io.Value {
	ms, ms_made := io.members_make(w, 2)
	if !ms_made {
		return io.Value{}
	}
	if s, has := h.start.?; has {io.mput(w, &ms, "start", enum_value(w, io.HEAD_NAMES[:], int(s)))}
	if e, has := h.end.?; has {io.mput(w, &ms, "end", enum_value(w, io.HEAD_NAMES[:], int(e)))}
	return object_value(w, &ms)
}

@(private = "file")
m_heads :: proc(w: ^io.Writer, m: Maybe(dg.Arrowheads)) -> io.Value {
	if h, has := m.?; has {return heads_value(w, h)}
	return io.Value{}
}

@(private = "file")
m_routing :: proc(w: ^io.Writer, m: Maybe(dg.Routing_Kind)) -> io.Value {
	if r, has := m.?; has {return enum_value(w, io.ROUTING_NAMES[:], int(r))}
	return io.Value{}
}

@(private = "file")
m_axis :: proc(w: ^io.Writer, m: Maybe(dg.Routing_Axis)) -> io.Value {
	if a, has := m.?; has {return enum_value(w, io.AXIS_NAMES[:], int(a))}
	return io.Value{}
}

// A nil endpoint is an absent optional endpoint (null).
@(private = "file")
m_endpoint :: proc(w: ^io.Writer, ep: edit.Endpoint, field: string) -> io.Value {
	#partial switch _ in ep {
	case edit.Attached_Ep, edit.Free_Ep:
		v, _ := io.enc_endpoint(w, ep, field)
		return v
	}
	return io.Value{}
}

@(private = "file")
m_scene_routing :: proc(w: ^io.Writer, m: Maybe(edit.Scene_Routing)) -> io.Value {
	if sr, has := m.?; has {
		ms, ms_made := io.members_make(w, 2)
		if !ms_made {
			return io.Value{}
		}
		io.mput(w, &ms, "routing", enum_value(w, io.ROUTING_NAMES[:], int(sr.routing)))
		if a, has_avoid := sr.avoid.?; has_avoid {
			io.mput(w, &ms, "avoid", io.v_bool(a))
		}
		return object_value(w, &ms)
	}
	return io.Value{}
}

// Connector options shared by add_connector and update_connector.
@(private = "file")
put_connector_options :: proc(
	w: ^io.Writer,
	ms: ^io.Members,
	routing: Maybe(dg.Routing_Kind),
	axis: Maybe(dg.Routing_Axis),
	bend, lane: Maybe(f64),
	avoid: Maybe(bool),
	waypoints: Maybe([][2]f64),
	heads: Maybe(dg.Arrowheads),
	label: Maybe(string),
	label_pos: Maybe(f64),
	label_offset: Maybe([2]f64),
	class: Maybe(string),
	style: Maybe(edit.Visual_Style),
	z: Maybe(string),
) {
	io.mput(w, ms, "routing", m_routing(w, routing))
	io.mput(w, ms, "axis", m_axis(w, axis))
	io.mput(w, ms, "bend", opt_f64(bend))
	io.mput(w, ms, "lane", opt_f64(lane))
	io.mput(w, ms, "avoid", opt_bool(avoid))
	io.mput(w, ms, "waypoints", m_waypoints(w, waypoints))
	io.mput(w, ms, "heads", m_heads(w, heads))
	io.mput(w, ms, "label", opt_str(label))
	io.mput(w, ms, "labelPos", opt_f64(label_pos))
	io.mput(w, ms, "labelOffset", m_pair(w, label_offset))
	io.mput(w, ms, "class", opt_str(class))
	io.mput(w, ms, "style", m_style(w, style))
	io.mput(w, ms, "z", opt_str(z))
}

// ---------------------------------------------------------------------------------------
// Reducer operations
// ---------------------------------------------------------------------------------------

// One operation as an object carrying every field of its variant (absent options as null).
enc_op :: proc(w: ^io.Writer, op: edit.Reducer_Op) -> (io.Value, bool) {
	ms, ms_made := io.members_make(w, 24)
	if !ms_made {
		return io.Value{}, false
	}
	switch o in op {
	case edit.Add_Element:
		io.mput(w, &ms, "op", io.v_str("add_element"))
		io.mput(w, &ms, "id", opt_str(o.id))
		io.mput(w, &ms, "ref", opt_str(o.ref_name))
		io.mput(w, &ms, "scene", opt_str(o.scene))
		io.mput(w, &ms, "shape", io.v_str(o.shape))
		io.mput(w, &ms, "x", io.v_f64(o.x))
		io.mput(w, &ms, "y", io.v_f64(o.y))
		io.mput(w, &ms, "w", opt_f64(o.w))
		io.mput(w, &ms, "h", opt_f64(o.h))
		io.mput(w, &ms, "rot", opt_f64(o.rot))
		io.mput(w, &ms, "flipX", opt_bool(o.flip_x))
		io.mput(w, &ms, "flipY", opt_bool(o.flip_y))
		io.mput(w, &ms, "adj", m_adj(w, o.adj))
		io.mput(w, &ms, "class", opt_str(o.class))
		io.mput(w, &ms, "style", m_style(w, o.style))
		io.mput(w, &ms, "labels", m_labels(w, o.labels))
		io.mput(w, &ms, "z", opt_str(o.z))
	case edit.Update_Element:
		io.mput(w, &ms, "op", io.v_str("update_element"))
		io.mput(w, &ms, "id", io.v_str(o.id))
		io.mput(w, &ms, "shape", opt_str(o.shape))
		io.mput(w, &ms, "x", opt_f64(o.x))
		io.mput(w, &ms, "y", opt_f64(o.y))
		io.mput(w, &ms, "w", opt_f64(o.w))
		io.mput(w, &ms, "h", opt_f64(o.h))
		io.mput(w, &ms, "rot", opt_f64(o.rot))
		io.mput(w, &ms, "flipX", opt_bool(o.flip_x))
		io.mput(w, &ms, "flipY", opt_bool(o.flip_y))
		io.mput(w, &ms, "adj", m_adj(w, o.adj))
		io.mput(w, &ms, "class", opt_str(o.class))
		io.mput(w, &ms, "style", m_style(w, o.style))
		io.mput(w, &ms, "labels", m_labels(w, o.labels))
		io.mput(w, &ms, "z", opt_str(o.z))
		io.mput(w, &ms, "hidden", opt_bool(o.hidden))
		io.mput(w, &ms, "locked", opt_bool(o.locked))
		io.mput(w, &ms, "name", opt_str(o.name))
	case edit.Move_Elements:
		io.mput(w, &ms, "op", io.v_str("move_elements"))
		io.mput(w, &ms, "ids", str_array(w, o.ids))
		io.mput(w, &ms, "dx", io.v_f64(o.dx))
		io.mput(w, &ms, "dy", io.v_f64(o.dy))
	case edit.Delete_Elements:
		io.mput(w, &ms, "op", io.v_str("delete_elements"))
		io.mput(w, &ms, "ids", str_array(w, o.ids))
		io.mput(w, &ms, "mode", enum_value(w, DELETE_MODE_NAMES[:], int(o.mode)))
	case edit.Add_Connector:
		io.mput(w, &ms, "op", io.v_str("add_connector"))
		io.mput(w, &ms, "id", opt_str(o.id))
		io.mput(w, &ms, "ref", opt_str(o.ref_name))
		io.mput(w, &ms, "scene", opt_str(o.scene))
		fv, _ := io.enc_endpoint(w, o.from, "from")
		io.mput(w, &ms, "from", fv)
		tv, _ := io.enc_endpoint(w, o.to, "to")
		io.mput(w, &ms, "to", tv)
		put_connector_options(
			w,
			&ms,
			o.routing,
			o.axis,
			o.bend,
			o.lane,
			o.avoid,
			o.waypoints,
			o.heads,
			o.label,
			o.label_pos,
			o.label_offset,
			o.class,
			o.style,
			o.z,
		)
	case edit.Update_Connector:
		io.mput(w, &ms, "op", io.v_str("update_connector"))
		io.mput(w, &ms, "id", io.v_str(o.id))
		io.mput(w, &ms, "from", m_endpoint(w, o.from, "from"))
		io.mput(w, &ms, "to", m_endpoint(w, o.to, "to"))
		put_connector_options(
			w,
			&ms,
			o.routing,
			o.axis,
			o.bend,
			o.lane,
			o.avoid,
			o.waypoints,
			o.heads,
			o.label,
			o.label_pos,
			o.label_offset,
			o.class,
			o.style,
			o.z,
		)
	case edit.Delete_Connectors:
		io.mput(w, &ms, "op", io.v_str("delete_connectors"))
		io.mput(w, &ms, "ids", str_array(w, o.ids))
	case edit.Upsert_Style:
		io.mput(w, &ms, "op", io.v_str("upsert_style"))
		io.mput(w, &ms, "id", io.v_str(o.id))
		io.mput(w, &ms, "extends", opt_str(o.extends))
		style_copy := o.style
		sv, _ := io.enc_style(w, &style_copy)
		io.mput(w, &ms, "style", sv)
	case edit.Delete_Style:
		io.mput(w, &ms, "op", io.v_str("delete_style"))
		io.mput(w, &ms, "id", io.v_str(o.id))
	case edit.Set_Scene_Meta:
		io.mput(w, &ms, "op", io.v_str("set_scene_meta"))
		io.mput(w, &ms, "scene", opt_str(o.scene))
		io.mput(w, &ms, "name", opt_str(o.name))
		io.mput(w, &ms, "routing", m_scene_routing(w, o.routing))
	case:
		io.w_fail(w, .Invalid_Input, "operation is not set")
	}
	if w.failed {return io.Value{}, false}
	v := object_value(w, &ms)
	return v, !w.failed
}

enc_ops :: proc(w: ^io.Writer, ops: []edit.Reducer_Op) -> (io.Value, bool) {
	items, ok := array_of(w, len(ops))
	if !ok {return io.Value{}, false}
	for i in 0 ..< len(ops) {
		v, vok := enc_op(w, ops[i])
		if !vok {return io.Value{}, false}
		items[i] = v
	}
	return io.Value{kind = .Array, items = items}, true
}

// ---------------------------------------------------------------------------------------
// Commands
// ---------------------------------------------------------------------------------------

enc_command :: proc(w: ^io.Writer, cmd: Command) -> (io.Value, bool) {
	ms, ms_made := io.members_make(w, 6)
	if !ms_made {
		return io.Value{}, false
	}
	switch c in cmd {
	case Cmd_Apply_Ops:
		io.mput(w, &ms, "cmd", io.v_str("apply_ops"))
		ov, _ := enc_ops(w, c.ops)
		io.mput(w, &ms, "ops", ov)
	case Cmd_Undo:
		io.mput(w, &ms, "cmd", io.v_str("undo"))
	case Cmd_Redo:
		io.mput(w, &ms, "cmd", io.v_str("redo"))
	case Cmd_Set_Camera:
		io.mput(w, &ms, "cmd", io.v_str("set_camera"))
		io.mput(w, &ms, "panX", io.v_f64(c.pan_x))
		io.mput(w, &ms, "panY", io.v_f64(c.pan_y))
		io.mput(w, &ms, "zoom", io.v_f64(c.zoom))
	case Cmd_Zoom_At:
		io.mput(w, &ms, "cmd", io.v_str("zoom_at"))
		io.mput(w, &ms, "screenX", io.v_f64(c.screen_x))
		io.mput(w, &ms, "screenY", io.v_f64(c.screen_y))
		io.mput(w, &ms, "zoom", io.v_f64(c.zoom))
	case Cmd_Fit_To_Content:
		io.mput(w, &ms, "cmd", io.v_str("fit_to_content"))
		io.mput(w, &ms, "viewportW", io.v_f64(c.viewport_w))
		io.mput(w, &ms, "viewportH", io.v_f64(c.viewport_h))
		io.mput(w, &ms, "margin", opt_f64(c.margin))
	case Cmd_List_Shapes:
		io.mput(w, &ms, "cmd", io.v_str("list_shapes"))
		io.mput(w, &ms, "namespace", opt_str(c.namespace))
		io.mput(w, &ms, "category", opt_str(c.category))
	case Cmd_Scene_Outline:
		io.mput(w, &ms, "cmd", io.v_str("scene_outline"))
		io.mput(w, &ms, "scene", opt_str(c.scene))
		mode := io.Value{}
		if m, has := c.ids.?; has {mode = enum_value(w, OUTLINE_MODE_NAMES[:], int(m))}
		io.mput(w, &ms, "ids", mode)
	case Cmd_Get_Element:
		io.mput(w, &ms, "cmd", io.v_str("get_element"))
		io.mput(w, &ms, "id", io.v_str(c.id))
	case Cmd_Export_Svg:
		io.mput(w, &ms, "cmd", io.v_str("export_svg"))
		io.mput(w, &ms, "scene", opt_str(c.scene))
		io.mput(w, &ms, "padding", opt_f64(c.padding))
		io.mput(w, &ms, "background", opt_str(c.background))
	case Cmd_Export_Jsonl:
		io.mput(w, &ms, "cmd", io.v_str("export_jsonl"))
	case:
		io.w_fail(w, .Invalid_Input, "command is not set")
	}
	if w.failed {return io.Value{}, false}
	v := object_value(w, &ms)
	return v, !w.failed
}

// ---------------------------------------------------------------------------------------
// Responses and errors
// ---------------------------------------------------------------------------------------

@(private = "file")
coord_value :: proc(c: dg.Coord) -> io.Value {
	if c.is_var {return io.v_str(c.name)}
	return io.v_i64(c.lit)
}

@(private = "file")
opt_coord :: proc(m: Maybe(dg.Coord)) -> io.Value {
	if c, has := m.?; has {return coord_value(c)}
	return io.Value{}
}

@(private = "file")
handle_value :: proc(w: ^io.Writer, h: dg.Adjust_Handle) -> io.Value {
	ms, ms_made := io.members_make(w, 12)
	if !ms_made {
		return io.Value{}
	}
	switch v in h {
	case dg.Xy_Handle:
		io.mput(w, &ms, "kind", io.v_str("xy"))
		io.mput(w, &ms, "gdRefX", opt_str(v.gd_ref_x))
		io.mput(w, &ms, "gdRefY", opt_str(v.gd_ref_y))
		io.mput(w, &ms, "x", coord_value(v.x))
		io.mput(w, &ms, "y", coord_value(v.y))
		io.mput(w, &ms, "minX", opt_coord(v.min_x))
		io.mput(w, &ms, "maxX", opt_coord(v.max_x))
		io.mput(w, &ms, "minY", opt_coord(v.min_y))
		io.mput(w, &ms, "maxY", opt_coord(v.max_y))
	case dg.Polar_Handle:
		io.mput(w, &ms, "kind", io.v_str("polar"))
		io.mput(w, &ms, "gdRefR", opt_str(v.gd_ref_r))
		io.mput(w, &ms, "gdRefAng", opt_str(v.gd_ref_ang))
		io.mput(w, &ms, "cx", coord_value(v.cx))
		io.mput(w, &ms, "cy", coord_value(v.cy))
		io.mput(w, &ms, "r", coord_value(v.r))
		io.mput(w, &ms, "ang", coord_value(v.ang))
		io.mput(w, &ms, "minR", opt_coord(v.min_r))
		io.mput(w, &ms, "maxR", opt_coord(v.max_r))
		io.mput(w, &ms, "minAng", opt_coord(v.min_ang))
		io.mput(w, &ms, "maxAng", opt_coord(v.max_ang))
	case:
		io.w_fail(w, .Invalid_Input, "adjust handle is not set")
	}
	return object_value(w, &ms)
}

@(private = "file")
shape_value :: proc(w: ^io.Writer, s: Shape_Summary) -> io.Value {
	ms, ms_made := io.members_make(w, 8)
	if !ms_made {
		return io.Value{}
	}
	io.mput(w, &ms, "id", io.v_str(s.id))
	io.mput(w, &ms, "name", io.v_str(s.name))
	io.mput(w, &ms, "category", opt_str(s.category))
	size := s.default_size
	dsv, _ := io.f64_array(w, size[:])
	io.mput(w, &ms, "defaultSize", dsv)

	avs, avok := array_of(w, len(s.av_lst))
	if avok {
		for i in 0 ..< len(s.av_lst) {
			pm, pm_made := io.members_make(w, 2)
			if !pm_made {
				return io.Value{}
			}
			io.mput(w, &pm, "name", io.v_str(s.av_lst[i].name))
			io.mput(w, &pm, "val", io.v_i64(s.av_lst[i].val))
			avs[i] = object_value(w, &pm)
		}
	}
	io.mput(w, &ms, "avLst", io.Value{kind = .Array, items = avs})

	ahs, ahok := array_of(w, len(s.ah_lst))
	if ahok {
		for i in 0 ..< len(s.ah_lst) {
			ahs[i] = handle_value(w, s.ah_lst[i])
		}
	}
	io.mput(w, &ms, "ahLst", io.Value{kind = .Array, items = ahs})

	ps, pok := array_of(w, len(s.ports))
	if pok {
		for i in 0 ..< len(s.ports) {
			pm, pm_made := io.members_make(w, 2)
			if !pm_made {
				return io.Value{}
			}
			io.mput(w, &pm, "id", io.v_str(s.ports[i].id))
			io.mput(w, &pm, "hasSpan", io.v_bool(s.ports[i].has_span))
			ps[i] = object_value(w, &pm)
		}
	}
	io.mput(w, &ms, "ports", io.Value{kind = .Array, items = ps})

	ls, lok := array_of(w, len(s.label_slots))
	if lok {
		for i in 0 ..< len(s.label_slots) {
			slot := s.label_slots[i]
			rm, rm_made := io.members_make(w, 4)
			if !rm_made {
				return io.Value{}
			}
			io.mput(w, &rm, "l", coord_value(slot.rect.l))
			io.mput(w, &rm, "t", coord_value(slot.rect.t))
			io.mput(w, &rm, "r", coord_value(slot.rect.r))
			io.mput(w, &rm, "b", coord_value(slot.rect.b))
			sm, sm_made := io.members_make(w, 2)
			if !sm_made {
				return io.Value{}
			}
			io.mput(w, &sm, "id", io.v_str(slot.id))
			io.mput(w, &sm, "rect", object_value(w, &rm))
			ls[i] = object_value(w, &sm)
		}
	}
	io.mput(w, &ms, "labelSlots", io.Value{kind = .Array, items = ls})
	return object_value(w, &ms)
}

enc_response :: proc(w: ^io.Writer, r: ^Response) -> (io.Value, bool) {
	ms, ms_made := io.members_make(w, 6)
	if !ms_made {
		return io.Value{}, false
	}
	switch v in r^ {
	case Applied:
		items, ok := array_of(w, len(v.created))
		if ok {
			for i in 0 ..< len(v.created) {
				pair, pok := array_of(w, 2)
				if !pok {break}
				pair[0] = opt_str(v.created[i].ref_name)
				pair[1] = io.v_str(v.created[i].id)
				items[i] = io.Value{kind = .Array, items = pair}
			}
		}
		io.mput(w, &ms, "created", io.Value{kind = .Array, items = items})
		io.mput(w, &ms, "touched", io.v_u64(u64(max(v.touched, 0))))
		io.mput(w, &ms, "canUndo", io.v_bool(v.can_undo))
		io.mput(w, &ms, "canRedo", io.v_bool(v.can_redo))
	case History:
		io.mput(w, &ms, "changed", io.v_bool(v.changed))
		io.mput(w, &ms, "canUndo", io.v_bool(v.can_undo))
		io.mput(w, &ms, "canRedo", io.v_bool(v.can_redo))
	case Camera_View:
		io.mput(w, &ms, "panX", io.v_f64(v.pan_x))
		io.mput(w, &ms, "panY", io.v_f64(v.pan_y))
		io.mput(w, &ms, "zoom", io.v_f64(v.zoom))
	case Shapes:
		items, ok := array_of(w, len(v.shapes))
		if ok {
			for i in 0 ..< len(v.shapes) {
				items[i] = shape_value(w, v.shapes[i])
			}
		}
		io.mput(w, &ms, "shapes", io.Value{kind = .Array, items = items})
	case Outline:
		io.mput(w, &ms, "text", io.v_str(v.text))
		io.mput(w, &ms, "elementCount", io.v_u64(u64(max(v.element_count, 0))))
		io.mput(w, &ms, "connectorCount", io.v_u64(u64(max(v.connector_count, 0))))
	case Detail:
		return v.value, !w.failed
	case Svg_Text:
		io.mput(w, &ms, "svg", io.v_str(v.svg))
	case Jsonl_Text:
		io.mput(w, &ms, "jsonl", io.v_str(v.jsonl))
	case:
		io.w_fail(w, .Invalid_Input, "response is not set")
	}
	if w.failed {return io.Value{}, false}
	val := object_value(w, &ms)
	return val, !w.failed
}

enc_error :: proc(w: ^io.Writer, e: Command_Error) -> (io.Value, bool) {
	ms, ms_made := io.members_make(w, 5)
	if !ms_made {
		return io.Value{}, false
	}
	io.mput(w, &ms, "code", io.v_str(error_code_name(e.code)))
	idx := io.Value{}
	if i, has := e.op_index.?; has {idx = io.v_u64(u64(max(i, 0)))}
	io.mput(w, &ms, "op_index", idx)
	io.mput(w, &ms, "field", opt_str(e.field))
	io.mput(w, &ms, "message", io.v_str(e.message))
	io.mput(w, &ms, "candidates", str_array(w, e.candidates))
	if w.failed {return io.Value{}, false}
	v := object_value(w, &ms)
	return v, !w.failed
}

// ---------------------------------------------------------------------------------------
// Printing and the public wire calls
// ---------------------------------------------------------------------------------------

// Status of a failed writer (memory and size stay native, everything else is invalid input).
@(private = "file")
writer_status :: proc(w: ^io.Writer) -> Status {
	st := Status.Invalid_Input
	#partial switch w.err.status {
	case .Out_Of_Memory:
		st = .Out_Of_Memory
	case .Capacity:
		st = .Capacity
	}
	io.err_destroy(&w.err)
	return st
}

// Prints `v` and copies the text into one exact allocation of `result`. Invalid UTF-8 in any
// string reports Invalid_Input.
@(private = "file")
print_bytes :: proc(v: io.Value, scratch, result: mem.Allocator) -> (bytes: []byte, st: Status) {
	b := io.buf_make(scratch)
	defer io.buf_free(&b)
	io.print_value(&b, v)
	if bs := buf_status(&b); bs != .Ok {return nil, bs}
	out, err := mem.alloc_bytes(b.n, 1, result)
	if err != nil {return nil, .Out_Of_Memory}
	copy(out, b.data[:b.n])
	return out, .Ok
}

// Builds and prints a value with a call-local writer region.
@(private = "file")
Build_Proc :: proc(w: ^io.Writer, ctx: rawptr) -> (io.Value, bool)

@(private = "file")
render :: proc(build: Build_Proc, ctx: rawptr, scratch, result: mem.Allocator) -> (bytes: []byte, st: Status) {
	sc: edit.Region
	edit.region_init(&sc, scratch)
	defer edit.region_free(&sc)
	w := io.Writer {
		a  = scratch,
		ra = edit.region_allocator(&sc),
	}
	v, ok := build(&w, ctx)
	if !ok {return nil, writer_status(&w)}
	return print_bytes(v, scratch, result)
}

@(private = "file")
build_command :: proc(w: ^io.Writer, ctx: rawptr) -> (io.Value, bool) {
	return enc_command(w, (^Command)(ctx)^)
}

@(private = "file")
build_response :: proc(w: ^io.Writer, ctx: rawptr) -> (io.Value, bool) {
	return enc_response(w, (^Response)(ctx))
}

@(private = "file")
build_error :: proc(w: ^io.Writer, ctx: rawptr) -> (io.Value, bool) {
	return enc_error(w, (^Command_Error)(ctx)^)
}

// Wire text of a typed command (all ten ops included). `out` must be zero or destroyed.
encode_command :: proc(cmd: Command, out: ^Wire, allocator: mem.Allocator, scratch_allocator := context.allocator) {
	c := cmd
	out^ = Wire{allocator = allocator}
	out.bytes, out.status = render(build_command, rawptr(&c), scratch_allocator, allocator)
}

// Wire text of a delivered typed response (an independent call from the one that made it).
encode_response :: proc(r: ^Response, out: ^Wire, allocator: mem.Allocator, scratch_allocator := context.allocator) {
	out^ = Wire{allocator = allocator}
	out.bytes, out.status = render(build_response, rawptr(r), scratch_allocator, allocator)
}

// Wire text of an error: {code, op_index, field, message, candidates}.
encode_error :: proc(e: Command_Error, out: ^Wire, allocator: mem.Allocator, scratch_allocator := context.allocator) {
	c := e
	out^ = Wire{allocator = allocator}
	out.bytes, out.status = render(build_error, rawptr(&c), scratch_allocator, allocator)
}

// ---------------------------------------------------------------------------------------
// execute_json
// ---------------------------------------------------------------------------------------

@(private = "file")
json_fail_native :: proc(out: ^Json_Result, st: Status) {
	backing := out.region.backing
	edit.region_free(&out.region)
	out.error = Command_Error{}
	out.bytes = nil
	edit.region_init(&out.region, backing)
	out.status = st
}

@(private = "file")
json_fail_error :: proc(out: ^Json_Result, e: Command_Error) {
	ra := edit.region_allocator(&out.region)
	msg, ok1 := edit.cl_str(ra, e.message)
	field, ok2 := edit.cl_mstr(ra, e.field)
	cands, ok3 := edit.cl_strs(ra, e.candidates)
	if !ok1 || !ok2 || !ok3 {
		json_fail_native(out, .Out_Of_Memory)
		return
	}
	out.status = .Command_Error
	out.error = Command_Error {
		code       = e.code,
		op_index   = e.op_index,
		field      = field,
		message    = msg,
		candidates = cands,
	}
}

// Decodes, executes and encodes one request. The final owned bytes are produced before the
// mutation is published, so failing to encode (for example the last created ID) leaves the
// session exactly as it was, including a redo chain. The request text is borrowed for the call;
// a decoded command may even borrow the previous snapshot's strings. On success `out.bytes` is
// the compact JSON reply; on a command error `out.error` is the typed error (see encode_error);
// any other status is a native failure with nothing else set.
execute_json :: proc(
	s: ^Session,
	text: string,
	out: ^Json_Result,
	result_allocator: mem.Allocator,
	scratch_allocator := context.allocator,
) {
	out^ = Json_Result{}
	out.allocator = result_allocator
	edit.region_init(&out.region, result_allocator)
	cx := call_owned(s)
	execute_json_call(&cx, text, out, result_allocator, scratch_allocator)
}

// Cheap structural guards of the borrowed bridge. They allocate nothing and run before any
// scene build or decoding. Freed or foreign pointers cannot be detected; see shared_design.md.
@(private = "file")
borrowed_valid :: proc(
	ed: ^edit.Session,
	camera: ^dg.Diagram_Camera,
	catalog: ^cat.Catalog,
	result_allocator, scratch_allocator: mem.Allocator,
) -> bool {
	if ed == nil || camera == nil || catalog == nil {return false}
	if ed.current == nil || ed.generation == 0 || ed.allocator.procedure == nil {return false}
	if result_allocator.procedure == nil || scratch_allocator.procedure == nil {return false}
	if ed.catalog == nil || ed.catalog != cat.view(catalog) {return false}
	if len(catalog.meta) != len(catalog.dg_catalog.shapes) {return false}
	if camera.zoom < dg.MIN_ZOOM || camera.zoom > dg.MAX_ZOOM {return false}
	return true
}

// Executes one JSON command on an externally owned, address-stable edit session, camera and
// its catalog (the window's state), which the caller may also edit directly between calls.
// Replies, errors, atomicity and status mapping are exactly those of execute_json.
//
// The call prepares a fresh default scene for the *current* revision at entry (nothing is
// cached between calls), uses it for fit and queries, swaps it on successful publication and
// destroys whatever scene remains when it returns. It never copies, moves or destroys `ed`,
// installs a catalog, or retains `text`, `ed`, `camera`, `catalog` or any scene. An invalid
// binding yields Invalid_Input before any allocation. `out` nil returns without work.
// Release `out` with json_result_destroy on every status.
execute_json_borrowed :: proc(
	ed: ^edit.Session,
	camera: ^dg.Diagram_Camera,
	catalog: ^cat.Catalog,
	text: string,
	out: ^Json_Result,
	result_allocator: mem.Allocator,
	scratch_allocator := context.allocator,
) {
	scene: dg.Prepared_Scene
	cx, ok := borrowed_open(ed, camera, catalog, out, &scene, result_allocator, scratch_allocator)
	if !ok {return}
	defer dg.scene_destroy(&scene)
	execute_json_call(&cx, text, out, result_allocator, scratch_allocator)
}

// execute_json_borrowed for a request the caller has already decoded with decode_command,
// so the authorized tree is the one that runs and the text is not decoded again. `decoded`
// is only read and must stay alive until the call returns. Anything but a successfully
// decoded command yields Invalid_Input. Atomicity, replies and ownership of `out` are the same.
execute_decoded_borrowed :: proc(
	ed: ^edit.Session,
	camera: ^dg.Diagram_Camera,
	catalog: ^cat.Catalog,
	decoded: ^Decoded_Command,
	out: ^Json_Result,
	result_allocator: mem.Allocator,
	scratch_allocator := context.allocator,
) {
	if out == nil {return}
	out^ = Json_Result{}
	if decoded == nil || decoded.status != .Ok || decoded.command == nil {
		out.status = .Invalid_Input
		return
	}
	scene: dg.Prepared_Scene
	cx, ok := borrowed_open(ed, camera, catalog, out, &scene, result_allocator, scratch_allocator)
	if !ok {return}
	defer dg.scene_destroy(&scene)
	execute_command(&cx, decoded.command, out, result_allocator, scratch_allocator)
}

// Validates the borrowed binding, starts `out` and prepares the scene of the current
// revision into `scene`, which the caller destroys when ok.
@(private = "file")
borrowed_open :: proc(
	ed: ^edit.Session,
	camera: ^dg.Diagram_Camera,
	catalog: ^cat.Catalog,
	out: ^Json_Result,
	scene: ^dg.Prepared_Scene,
	result_allocator, scratch_allocator: mem.Allocator,
) -> (
	cx: Call,
	ok: bool,
) {
	if out == nil {return}
	out^ = Json_Result{}
	if !borrowed_valid(ed, camera, catalog, result_allocator, scratch_allocator) {
		out.status = .Invalid_Input
		return
	}
	out.allocator = result_allocator
	edit.region_init(&out.region, result_allocator)

	if st := build_scene(scene, ed.current, cat.view(catalog), ed.allocator); st != .Ok {
		json_fail_native(out, st)
		return
	}
	cx = Call {
		ed        = ed,
		catalog   = catalog,
		camera    = camera,
		scene     = scene,
		allocator = ed.allocator,
	}
	return cx, true
}

@(private = "file")
execute_json_call :: proc(
	s: ^Call,
	text: string,
	out: ^Json_Result,
	result_allocator: mem.Allocator,
	scratch_allocator: mem.Allocator,
) {
	dsc: edit.Region // decoded tree and its diagnostics
	edit.region_init(&dsc, scratch_allocator)
	defer edit.region_free(&dsc)
	cmd, derr, dst := decode_text(text, edit.region_allocator(&dsc))
	switch dst {
	case .Ok:
	case .Command_Error:
		json_fail_error(out, derr)
		return
	case .Out_Of_Memory, .Capacity, .Generation_Exhausted, .Geometry, .Invalid_Input:
		json_fail_native(out, dst)
		return
	}
	execute_command(s, cmd, out, result_allocator, scratch_allocator)
}

// Prepare, render the final reply and only then commit, for either entry.
@(private = "file")
execute_command :: proc(
	s: ^Call,
	cmd: Command,
	out: ^Json_Result,
	result_allocator: mem.Allocator,
	scratch_allocator: mem.Allocator,
) {
	res: Result
	result_begin(&res, scratch_allocator)
	defer result_destroy(&res)
	p: Pending
	prepare(s, cmd, &res, &p, scratch_allocator)
	if res.status != .Ok {
		pending_discard(&p)
		if res.status == .Command_Error {
			json_fail_error(out, res.error)
		} else {
			json_fail_native(out, res.status)
		}
		return
	}

	bytes, wst := render(build_response, rawptr(&res.response), scratch_allocator, result_allocator)
	if wst != .Ok {
		pending_discard(&p)
		if wst == .Invalid_Input {
			json_fail_error(out, Command_Error{code = .Invalid_Value, message = "reply is not valid JSON text"})
		} else {
			json_fail_native(out, wst)
		}
		return
	}
	commit(s, &p)
	out.bytes = bytes
	out.status = .Ok
}
