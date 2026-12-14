// clone.odin: deep copies of typed shape data into an owning Region. Every byte that survives a
// load is copied here, so no result borrows input text, the base catalog or scratch memory.
package emaki_diagram_catalog

import dg "../diagram"
import edit "../diagram_edit"

clone_opt_string :: proc(r: ^edit.Region, m: Maybe(string)) -> (Maybe(string), bool) {
	if s, has := m.?; has {
		cs, ok := take_string(r, s)
		if !ok {return nil, false}
		out: Maybe(string)
		out = cs
		return out, true
	}
	return nil, true
}

clone_coord :: proc(r: ^edit.Region, co: dg.Coord) -> (dg.Coord, bool) {
	out := co
	if co.is_var {
		s, ok := take_string(r, co.name)
		if !ok {return dg.Coord{}, false}
		out.name = s
	}
	return out, true
}

clone_opt_coord :: proc(r: ^edit.Region, m: Maybe(dg.Coord)) -> (Maybe(dg.Coord), bool) {
	if co, has := m.?; has {
		cc, ok := clone_coord(r, co)
		if !ok {return nil, false}
		out: Maybe(dg.Coord)
		out = cc
		return out, true
	}
	return nil, true
}

clone_text_rect :: proc(r: ^edit.Region, t: dg.Text_Rect_Def) -> (dg.Text_Rect_Def, bool) {
	out: dg.Text_Rect_Def
	ok: bool
	if out.l, ok = clone_coord(r, t.l); !ok {return out, false}
	if out.t, ok = clone_coord(r, t.t); !ok {return out, false}
	if out.r, ok = clone_coord(r, t.r); !ok {return out, false}
	if out.b, ok = clone_coord(r, t.b); !ok {return out, false}
	return out, true
}

clone_coords :: proc(r: ^edit.Region, src: []dg.Coord) -> ([]dg.Coord, bool) {
	out, ok := take_slice(r, dg.Coord, len(src))
	if !ok {return nil, false}
	for i in 0 ..< len(src) {
		out[i], ok = clone_coord(r, src[i])
		if !ok {return nil, false}
	}
	return out, true
}

clone_extras :: proc(r: ^edit.Region, src: []edit.Extra_Entry) -> ([]edit.Extra_Entry, bool) {
	out, ok := take_slice(r, edit.Extra_Entry, len(src))
	if !ok {return nil, false}
	for i in 0 ..< len(src) {
		key: string
		key, ok = take_string(r, src[i].key)
		if !ok {return nil, false}
		bytes: []byte
		bytes, ok = take_bytes(r, src[i].value.bytes)
		if !ok {return nil, false}
		out[i] = edit.Extra_Entry {
			key   = key,
			value = edit.Opaque{bytes = bytes},
		}
	}
	return out, true
}

clone_opt_opaque :: proc(r: ^edit.Region, m: Maybe(edit.Opaque)) -> (Maybe(edit.Opaque), bool) {
	if o, has := m.?; has {
		b, ok := take_bytes(r, o.bytes)
		if !ok {return nil, false}
		out: Maybe(edit.Opaque)
		out = edit.Opaque {
			bytes = b,
		}
		return out, true
	}
	return nil, true
}

clone_style :: proc(r: ^edit.Region, s: edit.Visual_Style) -> (edit.Visual_Style, bool) {
	out := s // scalars and presence copy by value; every reference below is replaced
	ok: bool
	if out.fill, ok = clone_opt_string(r, s.fill); !ok {return out, false}
	if out.stroke, ok = clone_opt_string(r, s.stroke); !ok {return out, false}
	if out.stroke_cap, ok = clone_opt_string(r, s.stroke_cap); !ok {return out, false}
	if out.stroke_join, ok = clone_opt_string(r, s.stroke_join); !ok {return out, false}
	if out.color, ok = clone_opt_string(r, s.color); !ok {return out, false}
	if out.font_family, ok = clone_opt_string(r, s.font_family); !ok {return out, false}
	if out.font_style, ok = clone_opt_string(r, s.font_style); !ok {return out, false}
	if out.text_align, ok = clone_opt_string(r, s.text_align); !ok {return out, false}
	if out.text_decoration, ok = clone_opt_string(r, s.text_decoration); !ok {return out, false}
	if out.vertical_align, ok = clone_opt_string(r, s.vertical_align); !ok {return out, false}
	if out.dash, ok = clone_opt_opaque(r, s.dash); !ok {return out, false}
	if out.font_weight, ok = clone_opt_opaque(r, s.font_weight); !ok {return out, false}
	if arr, has := s.stroke_dash_array.?; has {
		cp, cp_ok := take_slice(r, f64, len(arr))
		if !cp_ok {return out, false}
		copy(cp, arr)
		m: Maybe([]f64)
		m = cp
		out.stroke_dash_array = m
	}
	if out.extra, ok = clone_extras(r, s.extra); !ok {return out, false}
	return out, true
}

clone_header :: proc(r: ^edit.Region, h: Library_Header) -> (Library_Header, bool) {
	out := h
	ok: bool
	if out.namespace, ok = take_string(r, h.namespace); !ok {return out, false}
	if out.name, ok = clone_opt_string(r, h.name); !ok {return out, false}
	if out.license, ok = clone_opt_string(r, h.license); !ok {return out, false}
	if out.extra, ok = clone_extras(r, h.extra); !ok {return out, false}
	return out, true
}

clone_handle :: proc(r: ^edit.Region, h: dg.Adjust_Handle) -> (dg.Adjust_Handle, bool) {
	ok: bool
	switch v in h {
	case dg.Xy_Handle:
		out := v
		if out.gd_ref_x, ok = clone_opt_string(r, v.gd_ref_x); !ok {return nil, false}
		if out.gd_ref_y, ok = clone_opt_string(r, v.gd_ref_y); !ok {return nil, false}
		if out.x, ok = clone_coord(r, v.x); !ok {return nil, false}
		if out.y, ok = clone_coord(r, v.y); !ok {return nil, false}
		if out.min_x, ok = clone_opt_coord(r, v.min_x); !ok {return nil, false}
		if out.max_x, ok = clone_opt_coord(r, v.max_x); !ok {return nil, false}
		if out.min_y, ok = clone_opt_coord(r, v.min_y); !ok {return nil, false}
		if out.max_y, ok = clone_opt_coord(r, v.max_y); !ok {return nil, false}
		return out, true
	case dg.Polar_Handle:
		out := v
		if out.gd_ref_r, ok = clone_opt_string(r, v.gd_ref_r); !ok {return nil, false}
		if out.gd_ref_ang, ok = clone_opt_string(r, v.gd_ref_ang); !ok {return nil, false}
		if out.cx, ok = clone_coord(r, v.cx); !ok {return nil, false}
		if out.cy, ok = clone_coord(r, v.cy); !ok {return nil, false}
		if out.r, ok = clone_coord(r, v.r); !ok {return nil, false}
		if out.ang, ok = clone_coord(r, v.ang); !ok {return nil, false}
		if out.min_r, ok = clone_opt_coord(r, v.min_r); !ok {return nil, false}
		if out.max_r, ok = clone_opt_coord(r, v.max_r); !ok {return nil, false}
		if out.min_ang, ok = clone_opt_coord(r, v.min_ang); !ok {return nil, false}
		if out.max_ang, ok = clone_opt_coord(r, v.max_ang); !ok {return nil, false}
		return out, true
	case:
		return nil, true
	}
}

clone_port :: proc(r: ^edit.Region, p: dg.Port_Def) -> (dg.Port_Def, bool) {
	out := p
	ok: bool
	if out.id, ok = take_string(r, p.id); !ok {return out, false}
	if out.x, ok = clone_coord(r, p.x); !ok {return out, false}
	if out.y, ok = clone_coord(r, p.y); !ok {return out, false}
	if out.dir, ok = clone_opt_coord(r, p.dir); !ok {return out, false}
	if sp, has := p.span.?; has {
		cs := sp
		if cs.x1, ok = clone_coord(r, sp.x1); !ok {return out, false}
		if cs.y1, ok = clone_coord(r, sp.y1); !ok {return out, false}
		if cs.x2, ok = clone_coord(r, sp.x2); !ok {return out, false}
		if cs.y2, ok = clone_coord(r, sp.y2); !ok {return out, false}
		m: Maybe(dg.Port_Span)
		m = cs
		out.span = m
	}
	return out, true
}

clone_path :: proc(r: ^edit.Region, p: dg.Path_Def) -> (dg.Path_Def, bool) {
	out := p
	cmds, ok := take_slice(r, dg.Path_Cmd, len(p.cmds))
	if !ok {return out, false}
	for i in 0 ..< len(p.cmds) {
		cmds[i] = p.cmds[i]
		for k in 0 ..< len(cmds[i].c) {
			cmds[i].c[k], ok = clone_coord(r, p.cmds[i].c[k])
			if !ok {return out, false}
		}
	}
	out.cmds = cmds
	return out, true
}

clone_def :: proc(r: ^edit.Region, d: dg.Shape_Def) -> (dg.Shape_Def, bool) {
	out := d
	ok: bool
	if out.id, ok = take_string(r, d.id); !ok {return out, false}

	av: []dg.Adjust_Value
	if av, ok = take_slice(r, dg.Adjust_Value, len(d.av_lst)); !ok {return out, false}
	for i in 0 ..< len(d.av_lst) {
		av[i] = d.av_lst[i]
		if av[i].name, ok = take_string(r, d.av_lst[i].name); !ok {return out, false}
	}
	out.av_lst = av

	gd: []dg.Guide_Def
	if gd, ok = take_slice(r, dg.Guide_Def, len(d.gd_lst)); !ok {return out, false}
	for i in 0 ..< len(d.gd_lst) {
		gd[i] = d.gd_lst[i]
		if gd[i].name, ok = take_string(r, d.gd_lst[i].name); !ok {return out, false}
		if gd[i].args, ok = clone_coords(r, d.gd_lst[i].args); !ok {return out, false}
	}
	out.gd_lst = gd

	ah: []dg.Adjust_Handle
	if ah, ok = take_slice(r, dg.Adjust_Handle, len(d.ah_lst)); !ok {return out, false}
	for i in 0 ..< len(d.ah_lst) {
		if ah[i], ok = clone_handle(r, d.ah_lst[i]); !ok {return out, false}
	}
	out.ah_lst = ah

	ports: []dg.Port_Def
	if ports, ok = take_slice(r, dg.Port_Def, len(d.ports)); !ok {return out, false}
	for i in 0 ..< len(d.ports) {
		if ports[i], ok = clone_port(r, d.ports[i]); !ok {return out, false}
	}
	out.ports = ports

	if tr, has := d.text_rect.?; has {
		ct, ct_ok := clone_text_rect(r, tr)
		if !ct_ok {return out, false}
		m: Maybe(dg.Text_Rect_Def)
		m = ct
		out.text_rect = m
	}

	slots: []dg.Label_Slot_Def
	if slots, ok = take_slice(r, dg.Label_Slot_Def, len(d.label_slots)); !ok {return out, false}
	for i in 0 ..< len(d.label_slots) {
		if slots[i].id, ok = take_string(r, d.label_slots[i].id); !ok {return out, false}
		if slots[i].rect, ok = clone_text_rect(r, d.label_slots[i].rect); !ok {return out, false}
	}
	out.label_slots = slots

	paths: []dg.Path_Def
	if paths, ok = take_slice(r, dg.Path_Def, len(d.path_lst)); !ok {return out, false}
	for i in 0 ..< len(d.path_lst) {
		if paths[i], ok = clone_path(r, d.path_lst[i]); !ok {return out, false}
	}
	out.path_lst = paths
	return out, true
}

clone_meta :: proc(r: ^edit.Region, m: Shape_Meta) -> (Shape_Meta, bool) {
	out := m
	ok: bool
	if out.name, ok = take_string(r, m.name); !ok {return out, false}
	if out.category, ok = clone_opt_string(r, m.category); !ok {return out, false}
	if st, has := m.style_defaults.?; has {
		cs, cs_ok := clone_style(r, st)
		if !cs_ok {return out, false}
		sm: Maybe(edit.Visual_Style)
		sm = cs
		out.style_defaults = sm
	}
	if out.extra, ok = clone_extras(r, m.extra); !ok {return out, false}
	ports: []Port_Meta
	if ports, ok = take_slice(r, Port_Meta, len(m.ports)); !ok {return out, false}
	for i in 0 ..< len(m.ports) {
		if ports[i].extra, ok = clone_extras(r, m.ports[i].extra); !ok {return out, false}
	}
	out.ports = ports
	paths: []Path_Meta
	if paths, ok = take_slice(r, Path_Meta, len(m.paths)); !ok {return out, false}
	for i in 0 ..< len(m.paths) {
		if paths[i].extra, ok = clone_extras(r, m.paths[i].extra); !ok {return out, false}
	}
	out.paths = paths
	return out, true
}
