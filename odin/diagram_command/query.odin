// query.odin: read-only commands (list_shapes, scene_outline, get_element, export_svg,
// export_jsonl). None of them touches the session. Everything a response keeps is deep-copied
// into the result region; scratch memory is released before returning.
package emaki_diagram_command

import dg "../diagram"
import cat "../diagram_catalog"
import edit "../diagram_edit"
import io "../diagram_io"
import svg "../diagram_svg"
import "core:mem"
import "core:unicode/utf8"

// ---------------------------------------------------------------------------------------
// Deep copies
// ---------------------------------------------------------------------------------------

// Deep copy of a JSON value tree (strings, keys, arrays and objects) into a region.
value_clone :: proc(r: ^edit.Region, v: io.Value) -> (out: io.Value, ok: bool) {
	out = v
	ra := edit.region_allocator(r)
	switch v.kind {
	case .Null, .Bool, .UInt, .NegInt, .Float:
		return out, true
	case .String:
		out.s = edit.cl_str(ra, v.s) or_return
	case .Array:
		out.items = nil
		if len(v.items) > 0 {
			items, err := make([]io.Value, len(v.items), ra)
			if err != nil {return io.Value{}, false}
			for i in 0 ..< len(v.items) {
				items[i] = value_clone(r, v.items[i]) or_return
			}
			out.items = items
		}
	case .Object:
		out.members = nil
		if len(v.members) > 0 {
			ms, err := make([]io.Member, len(v.members), ra)
			if err != nil {return io.Value{}, false}
			for i in 0 ..< len(v.members) {
				ms[i].key = edit.cl_str(ra, v.members[i].key) or_return
				ms[i].val = value_clone(r, v.members[i].val) or_return
			}
			out.members = ms
		}
	}
	return out, true
}

// Maps a sticky io.Buf failure to a native status. Returns Ok when the buffer is healthy.
buf_status :: proc(b: ^io.Buf) -> Status {
	switch b.fail {
	case .None:
		return .Ok
	case .Oom:
		return .Out_Of_Memory
	case .Capacity:
		return .Capacity
	case .Bad_Utf8:
		return .Invalid_Input
	}
	return .Invalid_Input
}

// Maps a failed io.Writer to a result (native for memory and size, invalid_value otherwise).
writer_failure :: proc(out: ^Result, w: ^io.Writer) {
	st := w.err.status
	#partial switch st {
	case .Out_Of_Memory:
		result_native(out, .Out_Of_Memory)
	case .Capacity:
		result_native(out, .Capacity)
	case:
		msg := w.err.message
		if len(msg) == 0 {msg = "value cannot be encoded"}
		result_fail(out, .Invalid_Value, nil, msg)
	}
	io.err_destroy(&w.err)
}

// ---------------------------------------------------------------------------------------
// list_shapes
// ---------------------------------------------------------------------------------------

@(private = "file")
summarize :: proc(r: ^edit.Region, def: ^dg.Shape_Def, meta: ^cat.Shape_Meta) -> (out: Shape_Summary, ok: bool) {
	out.id = cat.take_string(r, def.id) or_return
	out.name = cat.take_string(r, meta.name) or_return
	out.category = cat.clone_opt_string(r, meta.category) or_return
	out.default_size = def.default_size
	if n := len(def.av_lst); n > 0 {
		avs := cat.take_slice(r, dg.Adjust_Value, n) or_return
		for i in 0 ..< n {
			avs[i].name = cat.take_string(r, def.av_lst[i].name) or_return
			avs[i].val = def.av_lst[i].val
		}
		out.av_lst = avs
	}
	if n := len(def.ah_lst); n > 0 {
		hs := cat.take_slice(r, dg.Adjust_Handle, n) or_return
		for i in 0 ..< n {
			hs[i] = cat.clone_handle(r, def.ah_lst[i]) or_return
		}
		out.ah_lst = hs
	}
	if n := len(def.ports); n > 0 {
		ps := cat.take_slice(r, Port_Summary, n) or_return
		for i in 0 ..< n {
			ps[i].id = cat.take_string(r, def.ports[i].id) or_return
			_, has := def.ports[i].span.?
			ps[i].has_span = has
		}
		out.ports = ps
	}
	if n := len(def.label_slots); n > 0 {
		ls := cat.take_slice(r, dg.Label_Slot_Def, n) or_return
		for i in 0 ..< n {
			ls[i].id = cat.take_string(r, def.label_slots[i].id) or_return
			ls[i].rect = cat.clone_text_rect(r, def.label_slots[i].rect) or_return
		}
		out.label_slots = ls
	}
	return out, true
}

prepare_list_shapes :: proc(s: ^Call, c: Cmd_List_Shapes, out: ^Result) {
	r := &out.region
	count := 0
	it := cat.list(s.catalog, c.namespace, c.category)
	for {
		_, _, more := cat.list_next(&it)
		if !more {break}
		count += 1
	}
	arr, aok := cat.take_slice(r, Shape_Summary, count)
	if !aok {
		result_native(out, .Out_Of_Memory)
		return
	}
	it = cat.list(s.catalog, c.namespace, c.category)
	for i in 0 ..< count {
		def, meta, got := cat.list_next(&it)
		if !got {
			result_native(out, .Invalid_Input)
			return
		}
		sum, sok := summarize(r, def, meta)
		if !sok {
			result_native(out, .Out_Of_Memory)
			return
		}
		arr[i] = sum
	}
	out.response = Shapes{shapes = arr}
}

// ---------------------------------------------------------------------------------------
// scene_outline
// ---------------------------------------------------------------------------------------

@(private = "file")
Display :: struct {
	pairs: []edit.Short_Id,
	full:  bool,
}

// Displayed ID: the shortest unambiguous prefix, or the full ID in full mode and for targets
// that are not items of the document.
@(private = "file")
display_id :: proc(d: ^Display, id: string) -> string {
	if d.full {return id}
	lo := 0
	hi := len(d.pairs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if d.pairs[mid].id < id {
			lo = mid + 1
		} else if id < d.pairs[mid].id {
			hi = mid
		} else {
			return d.pairs[mid].prefix
		}
	}
	return id
}

// Rust f64::total_cmp as a signed key.
@(private = "file")
total_key :: proc(f: f64) -> i64 {
	b := transmute(i64)f
	return b ~ i64(u64(b >> 63) >> 1)
}

@(private = "file")
Outline_Sort :: struct {
	els: []edit.Element,
}

@(private = "file")
outline_less :: proc(data: rawptr, a, b: int) -> bool {
	c := (^Outline_Sort)(data)
	x := &c.els[a]
	y := &c.els[b]
	ky, ly := total_key(x.y), total_key(y.y)
	if ky != ly {return ky < ly}
	kx, lx := total_key(x.x), total_key(y.x)
	if kx != lx {return kx < lx}
	return x.id < y.id
}

@(private = "file")
in_scene :: proc(scene: Maybe(string), default_id, want: string) -> bool {
	if v, has := scene.?; has {return v == want}
	return default_id == want
}

@(private = "file")
outline_number :: proc(b: ^io.Buf, value: f64) {
	if b.fail != .None {return}
	tmp: [400]byte
	n, ok := svg.format_f64(tmp[:], value)
	if !ok {
		b.fail = .Capacity
		return
	}
	io.buf_bytes(b, tmp[:n])
}

write_endpoint :: proc(b: ^io.Buf, d: ^Display, ep: edit.Endpoint) {
	switch v in ep {
	case edit.Attached_Ep:
		io.buf_str(b, display_id(d, v.el))
		io.buf_put(b, '.')
		io.buf_str(b, v.port)
	case edit.Free_Ep:
		outline_number(b, v.pt[0])
		io.buf_put(b, ',')
		outline_number(b, v.pt[1])
	case nil:
		io.buf_put(b, '-')
	}
}

prepare_outline :: proc(s: ^Call, c: Cmd_Scene_Outline, out: ^Result, scratch: mem.Allocator) {
	doc := &call_ed(s).current.doc
	default_id := edit.doc_default_scene_id(doc)
	scene := c.scene.? or_else default_id
	mode := c.ids.? or_else Outline_Mode.Short

	disp := Display {
		full = mode == .Full,
	}
	sr: edit.Short_Ids_Result
	if !disp.full {
		edit.short_ids(call_ed(s),&sr, scratch)
		if !sr.ok {
			edit.short_ids_destroy(&sr)
			result_native(out, .Out_Of_Memory)
			return
		}
		disp.pairs = sr.pairs
	}
	defer edit.short_ids_destroy(&sr)

	// Rows of the requested scene, hidden items included.
	n := len(doc.elements)
	idx, e1 := make([]int, n, scratch)
	tmp, e2 := make([]int, n, scratch)
	if e1 != nil || e2 != nil {
		if e1 == nil {delete(idx, scratch)}
		if e2 == nil {delete(tmp, scratch)}
		result_native(out, .Out_Of_Memory)
		return
	}
	defer delete(idx, scratch)
	defer delete(tmp, scratch)
	count := 0
	for i in 0 ..< n {
		if in_scene(doc.elements[i].scene, default_id, scene) {
			idx[count] = i
			count += 1
		}
	}
	rows := idx[:count]
	sc := Outline_Sort {
		els = doc.elements,
	}
	io.sort_indices(rows, tmp[:count], rawptr(&sc), outline_less)

	b := io.buf_make(scratch)
	defer io.buf_free(&b)
	io.buf_str(&b, "document ")
	io.buf_str(&b, doc.id)
	io.buf_str(&b, " \"")
	io.buf_str(&b, doc.title)
	io.buf_str(&b, "\"\n  scene ")
	io.buf_str(&b, scene)
	io.buf_put(&b, '\n')
	for k in 0 ..< count {
		e := &doc.elements[rows[k]]
		label := ""
		if len(e.labels) > 0 {label = e.labels[0].value}
		io.buf_str(&b, "    ")
		io.buf_str(&b, e.shape)
		io.buf_put(&b, ' ')
		io.buf_str(&b, display_id(&disp, e.id))
		io.buf_put(&b, ' ')
		io.debug_str(&b, label)
		io.buf_str(&b, " @")
		outline_number(&b, e.x)
		io.buf_put(&b, ',')
		outline_number(&b, e.y)
		io.buf_put(&b, ' ')
		outline_number(&b, e.w)
		io.buf_put(&b, 'x')
		outline_number(&b, e.h)
		if e.rot != 0.0 {
			io.buf_str(&b, " rot=")
			outline_number(&b, e.rot)
		}
		if e.flip_x || e.flip_y {
			io.buf_str(&b, " flip=")
			if e.flip_x {io.buf_put(&b, 'x')}
			if e.flip_y {io.buf_put(&b, 'y')}
		}
		io.buf_put(&b, '\n')
	}
	conn_count := 0
	for i in 0 ..< len(doc.connectors) {
		cn := &doc.connectors[i]
		if !in_scene(cn.scene, default_id, scene) {continue}
		conn_count += 1
		io.buf_str(&b, "    conn ")
		io.buf_str(&b, display_id(&disp, cn.id))
		io.buf_put(&b, ' ')
		write_endpoint(&b, &disp, cn.from)
		io.buf_str(&b, " -> ")
		write_endpoint(&b, &disp, cn.to)
		io.buf_put(&b, ' ')
		io.debug_str(&b, cn.label.? or_else "")
		io.buf_put(&b, '\n')
	}
	if st := buf_status(&b); st != .Ok {
		if st == .Invalid_Input {
			result_fail(out, .Invalid_Value, nil, "outline text is not valid UTF-8")
		} else {
			result_native(out, st)
		}
		return
	}
	text := io.buf_view(&b)
	if !utf8.valid_string(text) {
		result_fail(out, .Invalid_Value, nil, "outline text is not valid UTF-8")
		return
	}
	owned, ok := edit.cl_str(edit.region_allocator(&out.region), text)
	if !ok {
		result_native(out, .Out_Of_Memory)
		return
	}
	out.response = Outline {
		text            = owned,
		element_count   = count,
		connector_count = conn_count,
	}
}

// ---------------------------------------------------------------------------------------
// get_element
// ---------------------------------------------------------------------------------------

@(private = "file")
pair_value :: proc(w: ^io.Writer, x, y: f64) -> (io.Value, bool) {
	pt := [2]f64{x, y}
	return io.f64_array(w, pt[:])
}

prepare_detail :: proc(s: ^Call, c: Cmd_Get_Element, out: ^Result, scratch: mem.Allocator) {
	lk: edit.Lookup_Result
	edit.resolve_id(call_ed(s),c.id, &lk, scratch)
	defer edit.lookup_destroy(&lk)
	#partial switch lk.status {
	case .Out_Of_Memory:
		result_native(out, .Out_Of_Memory)
		return
	case .Not_Found, .Ambiguous:
		mb := io.buf_make(scratch)
		defer io.buf_free(&mb)
		io.buf_str(&mb, "could not resolve ID: ")
		io.buf_str(&mb, c.id)
		if st := buf_status(&mb); st != .Ok {
			result_native(out, st)
			return
		}
		code := Error_Code.Not_Found if lk.status == .Not_Found else Error_Code.Ambiguous_Id
		result_error(out, Command_Error{code = code, field = "id", message = io.buf_view(&mb), candidates = lk.candidates})
		return
	}

	sc: edit.Region
	edit.region_init(&sc, scratch)
	defer edit.region_free(&sc)
	sca := edit.region_allocator(&sc)
	w := io.Writer {
		a  = scratch,
		ra = sca,
	}
	doc := &call_ed(s).current.doc
	geo := &call_ed(s).current.geo
	view := cat.view(s.catalog)

	ms, ms_made := io.members_make(&w, 32)
	if !ms_made {
		writer_failure(out, &w)
		return
	}
	if lk.kind == .Element {
		idx := -1
		for i in 0 ..< len(doc.elements) {
			if doc.elements[i].id == lk.id {
				idx = i
				break
			}
		}
		if idx < 0 {
			result_native(out, .Invalid_Input)
			return
		}
		el := &doc.elements[idx]
		base, bok := io.enc_element(&w, el)
		if !bok {
			writer_failure(out, &w)
			return
		}
		for m in base {
			io.mput(&w, &ms, m.key, m.val)
		}
		// Ports of the evaluated shape; empty for a missing definition.
		def := cat.get(s.catalog, el.shape)
		ports := io.Value {
			kind = .Array,
		}
		if def != nil {
			es: dg.Eval_Scratch
			dg.eval_scratch_init(&es, sca)
			defer dg.eval_scratch_destroy(&es)
			ev: dg.Evaluated_Shape
			if est := dg.evaluate_shape(def, &geo.elements[idx], &es, &ev, sca, .Full); est != .Ok {
				result_native(out, map_dg_status(est))
				return
			}
			if n := len(ev.ports); n > 0 {
				items, ierr := make([]io.Value, n, sca)
				if ierr != nil {
					result_native(out, .Out_Of_Memory)
					return
				}
				for i in 0 ..< n {
					p := ev.ports[i]
					pm, pm_made := io.members_make(&w, 5)
					if !pm_made {
						writer_failure(out, &w)
						return
					}
					io.mput(&w, &pm, "id", io.v_str(p.id))
					io.mput(&w, &pm, "x", io.v_f64(p.world_x))
					io.mput(&w, &pm, "y", io.v_f64(p.world_y))
					io.mput(&w, &pm, "dir", io.v_f64(p.dir_deg))
					io.mput(&w, &pm, "hasSpan", io.v_bool(p.has_span))
					obj, ook := io.members_finish(&w, &pm)
					if !ook {break}
					items[i] = io.Value {
						kind    = .Object,
						members = obj,
					}
				}
				ports.items = items
			}
		}
		io.mput(&w, &ms, "ports", ports)
		defaults: Maybe(edit.Visual_Style)
		if meta := cat.get_meta(s.catalog, el.shape); meta != nil {defaults = meta.style_defaults}
		stl: edit.Style_Result
		edit.doc_resolve_style(doc, defaults, el.class, el.style, &stl, sca)
		if !stl.ok {
			result_native(out, .Out_Of_Memory)
			return
		}
		sv, sok := io.enc_style(&w, &stl.style)
		if !sok {
			writer_failure(out, &w)
			return
		}
		io.mput(&w, &ms, "effectiveStyle", sv)
	} else {
		idx := -1
		for i in 0 ..< len(doc.connectors) {
			if doc.connectors[i].id == lk.id {
				idx = i
				break
			}
		}
		if idx < 0 {
			result_native(out, .Invalid_Input)
			return
		}
		cn := &doc.connectors[idx]
		base, bok := io.enc_connector(&w, cn)
		if !bok {
			writer_failure(out, &w)
			return
		}
		for m in base {
			io.mput(&w, &ms, m.key, m.val)
		}
		stl: edit.Style_Result
		edit.doc_resolve_style(doc, nil, cn.class, cn.style, &stl, sca)
		if !stl.ok {
			result_native(out, .Out_Of_Memory)
			return
		}
		sv, sok := io.enc_style(&w, &stl.style)
		if !sok {
			writer_failure(out, &w)
			return
		}
		io.mput(&w, &ms, "effectiveStyle", sv)
		es: dg.Eval_Scratch
		dg.eval_scratch_init(&es, sca)
		defer dg.eval_scratch_destroy(&es)
		gc := &geo.connectors[idx]
		a, ast := dg.resolve_endpoint(geo, view, gc.from, &es)
		if ast != .Ok {
			result_native(out, map_dg_status(ast))
			return
		}
		z, zst := dg.resolve_endpoint(geo, view, gc.to, &es)
		if zst != .Ok {
			result_native(out, map_dg_status(zst))
			return
		}
		av, aok := pair_value(&w, a.pt[0], a.pt[1])
		zv, zok := pair_value(&w, z.pt[0], z.pt[1])
		if !aok || !zok {
			writer_failure(out, &w)
			return
		}
		io.mput(&w, &ms, "resolvedFrom", av)
		io.mput(&w, &ms, "resolvedTo", zv)
	}
	if w.failed {
		writer_failure(out, &w)
		return
	}
	// Computed members were appended last: members_finish keeps the last duplicate.
	obj, fok := io.members_finish(&w, &ms)
	if !fok {
		writer_failure(out, &w)
		return
	}
	owned, cok := value_clone(&out.region, io.Value{kind = .Object, members = obj})
	if !cok {
		result_native(out, .Out_Of_Memory)
		return
	}
	out.response = Detail{value = owned}
}

// ---------------------------------------------------------------------------------------
// exports
// ---------------------------------------------------------------------------------------

prepare_export_svg :: proc(s: ^Call, c: Cmd_Export_Svg, out: ^Result, scratch: mem.Allocator) {
	pad := c.padding.? or_else 16.0
	if !all_finite(pad) {
		result_fail(out, .Invalid_Value, nil, "values must be finite")
		return
	}
	// Full shape defaults for the SVG exporter (the snapshot projection keeps only the width).
	styles: []svg.Shape_Style
	if s.catalog != nil {
		n := 0
		for i in 0 ..< len(s.catalog.meta) {
			if _, has := s.catalog.meta[i].style_defaults.?; has {n += 1}
		}
		if n > 0 {
			arr, err := make([]svg.Shape_Style, n, scratch)
			if err != nil {
				result_native(out, .Out_Of_Memory)
				return
			}
			k := 0
			for i in 0 ..< len(s.catalog.meta) {
				if sd, has := s.catalog.meta[i].style_defaults.?; has {
					arr[k] = svg.Shape_Style {
						shape = s.catalog.dg_catalog.shapes[i].id,
						style = sd,
					}
					k += 1
				}
			}
			styles = arr
		}
	}
	defer if len(styles) > 0 {delete(styles, scratch)}
	res, st := svg.export_svg(
		edit.snapshot(call_ed(s)),
		svg.Options{scene = c.scene, padding = pad, background = c.background, shape_styles = styles},
		scratch,
	)
	defer svg.svg_destroy(&res)
	switch st {
	case .Ok:
	case .Invalid_Input:
		result_fail(out, .Invalid_Value, nil, "invalid export input")
		return
	case .Invalid_XML:
		result_fail(out, .Invalid_Value, nil, "export contains text that is not valid XML")
		return
	case .Capacity:
		result_native(out, .Capacity)
		return
	case .Geometry:
		result_native(out, .Geometry)
		return
	case .Out_Of_Memory:
		result_native(out, .Out_Of_Memory)
		return
	}
	text := string(res.bytes)
	if !utf8.valid_string(text) {
		result_fail(out, .Invalid_Value, nil, "export contains text that is not valid UTF-8")
		return
	}
	owned, ok := edit.cl_str(edit.region_allocator(&out.region), text)
	if !ok {
		result_native(out, .Out_Of_Memory)
		return
	}
	out.response = Svg_Text{svg = owned}
}

prepare_export_jsonl :: proc(s: ^Call, out: ^Result, scratch: mem.Allocator) {
	sr: io.Serialize_Result
	io.serialize_doc_jsonl(&call_ed(s).current.doc, &sr, scratch)
	defer io.serialize_result_destroy(&sr)
	if !sr.ok {
		#partial switch sr.err.status {
		case .Out_Of_Memory:
			result_native(out, .Out_Of_Memory)
		case .Capacity:
			result_native(out, .Capacity)
		case:
			msg := sr.err.message
			if len(msg) == 0 {msg = "document cannot be exported"}
			result_fail(out, .Invalid_Value, nil, msg)
		}
		return
	}
	owned, ok := edit.cl_str(edit.region_allocator(&out.region), sr.text)
	if !ok {
		result_native(out, .Out_Of_Memory)
		return
	}
	out.response = Jsonl_Text{jsonl = owned}
}
