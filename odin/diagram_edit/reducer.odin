// reducer.odin: the ten typed edits (reducer.rs apply_batch) over private batch work.
//
// A Ctx is the private work of one batch: dynamic arrays whose elements may BORROW strings and
// slices from the published revision and from the operation inputs (both outlive the call and are
// never mutated through the borrow; every change replaces whole values). Newly built data
// (generated IDs, diagnostics, scratch) lives in the batch's work region. The published document
// is untouched until session.odin commits; a failing step leaves only the Ctx behind.
package emaki_diagram_edit

import dg "../diagram"
import "core:fmt"
import "core:mem"

Created :: struct {
	ref_name: Maybe(string),
	id:       string,
}

Ctx :: struct {
	a:          mem.Allocator, // allocator of the work region
	catalog:    ^dg.Shape_Catalog,
	styles:     [dynamic]Style_Class,
	scenes:     [dynamic]Scene,
	elements:   [dynamic]Element,
	connectors: [dynamic]Connector,
	refs:       [dynamic]Ref_Binding,
	created:    [dynamic]Created,
	touched:    int,
	fail:       Failure,
	err:        Reducer_Error, // valid when fail == .Reducer; strings borrowed or in work region
}

push :: proc(arr: ^[dynamic]$T, v: T) -> bool {
	_, err := append(arr, v)
	return err == nil
}

@(private = "file")
c_oom :: proc(c: ^Ctx) -> bool {
	c.fail = .Out_Of_Memory
	return false
}

@(private = "file")
c_fail :: proc(c: ^Ctx, code: Error_Code, index: int, field, message: string) -> bool {
	c.fail = .Reducer
	c.err = Reducer_Error {
		code     = code,
		op_index = index,
		field    = field,
		message  = message,
	}
	return false
}

// Starts a batch from a published document. Everything it allocates is in `a`.
ctx_init :: proc(c: ^Ctx, d: ^Doc, catalog: ^dg.Shape_Catalog, a: mem.Allocator) -> bool {
	c^ = Ctx {
		a       = a,
		catalog = catalog,
	}
	err: mem.Allocator_Error
	c.styles, err = make([dynamic]Style_Class, 0, len(d.styles) + 2, a)
	if err != nil {return false}
	c.scenes, err = make([dynamic]Scene, 0, len(d.scenes) + 1, a)
	if err != nil {return false}
	c.elements, err = make([dynamic]Element, 0, len(d.elements) + 4, a)
	if err != nil {return false}
	c.connectors, err = make([dynamic]Connector, 0, len(d.connectors) + 4, a)
	if err != nil {return false}
	c.refs, err = make([dynamic]Ref_Binding, 0, 4, a)
	if err != nil {return false}
	c.created, err = make([dynamic]Created, 0, 4, a)
	if err != nil {return false}
	_, err = append(&c.styles, ..d.styles)
	if err != nil {return false}
	_, err = append(&c.scenes, ..d.scenes)
	if err != nil {return false}
	_, err = append(&c.elements, ..d.elements)
	if err != nil {return false}
	_, err = append(&c.connectors, ..d.connectors)
	return err == nil
}

// The work document as a borrowing view (slices alias the dynamic arrays).
ctx_view :: proc(c: ^Ctx, base: ^Doc) -> Doc {
	return Doc {
		v = base.v,
		id = base.id,
		title = base.title,
		libraries = base.libraries,
		styles = c.styles[:],
		scenes = c.scenes[:],
		elements = c.elements[:],
		connectors = c.connectors[:],
		unknown_records = base.unknown_records,
		extra = base.extra,
	}
}

@(private = "file")
find_el :: proc(c: ^Ctx, id: string) -> int {
	for i in 0 ..< len(c.elements) {
		if c.elements[i].id == id {return i}
	}
	return -1
}

@(private = "file")
find_conn :: proc(c: ^Ctx, id: string) -> int {
	for i in 0 ..< len(c.connectors) {
		if c.connectors[i].id == id {return i}
	}
	return -1
}

@(private = "file")
id_exists :: proc(c: ^Ctx, id: string) -> bool {
	return find_el(c, id) >= 0 || find_conn(c, id) >= 0
}

@(private = "file")
concat2 :: proc(a: mem.Allocator, x, y: string) -> (string, bool) {
	b, err := mem.alloc_bytes(len(x) + len(y), 1, a)
	if err != nil {return "", false}
	copy(b, transmute([]byte)x)
	copy(b[len(x):], transmute([]byte)y)
	return string(b), true
}

// Resolves `query` and requires the requested kind to exist (no prefix retry on wrong kind).
@(private = "file")
resolve_kind :: proc(c: ^Ctx, query: string, index: int, field: string, want_element: bool) -> (string, bool) {
	res := resolve_core(c.elements[:], c.connectors[:], c.refs[:], query, c.a)
	switch res.status {
	case .Out_Of_Memory:
		return "", c_oom(c)
	case .Not_Found, .Ambiguous:
		msg, ok := concat2(c.a, "could not resolve ID: ", query)
		if !ok {return "", c_oom(c)}
		code := Error_Code.Not_Found if res.status == .Not_Found else Error_Code.Ambiguous_Id
		c.fail = .Reducer
		c.err = Reducer_Error {
			code       = code,
			op_index   = index,
			field      = field,
			message    = msg,
			candidates = res.candidates,
		}
		return "", false
	case .Found:
	}
	if want_element {
		if find_el(c, res.id) < 0 {return "", c_fail(c, .Not_Found, index, field, "element not found")}
	} else {
		if find_conn(c, res.id) < 0 {return "", c_fail(c, .Not_Found, index, field, "connector not found")}
	}
	return res.id, true
}

@(private = "file")
element_id :: proc(c: ^Ctx, query: string, index: int, field: string) -> (string, bool) {
	return resolve_kind(c, query, index, field, true)
}

@(private = "file")
connector_id :: proc(c: ^Ctx, query: string, index: int, field: string) -> (string, bool) {
	return resolve_kind(c, query, index, field, false)
}

@(private = "file")
new_id :: proc(c: ^Ctx, requested: Maybe(string), index: int) -> (string, bool) {
	if r, has := requested.?; has {
		if id_exists(c, r) {return "", c_fail(c, .Duplicate_Id, index, "id", "duplicate ID")}
		return r, true
	}
	tmp: [48]byte
	for n: u64 = 1; n != 0; n += 1 {
		s := fmt.bprintf(tmp[:], "diagram-%08d", n)
		if id_exists(c, s) {continue}
		owned, ok := cl_str(c.a, s)
		if !ok {return "", c_oom(c)}
		return owned, true
	}
	return "", c_fail(c, .Invalid_Value, index, "id", "ID space exhausted")
}

@(private = "file")
validate_size :: proc(c: ^Ctx, w, h: f64, index: int) -> bool {
	if !dg.is_finite(w) || w <= 0 {return c_fail(c, .Invalid_Geometry, index, "w", "size must be finite and positive")}
	if !dg.is_finite(h) || h <= 0 {return c_fail(c, .Invalid_Geometry, index, "h", "size must be finite and positive")}
	return true
}

@(private = "file")
bind_ref :: proc(c: ^Ctx, name, id: string) -> bool {
	for i in 0 ..< len(c.refs) {
		if c.refs[i].name == name {
			c.refs[i].id = id
			return true
		}
	}
	if !push(&c.refs, Ref_Binding{name, id}) {return c_oom(c)}
	return true
}

@(private = "file")
record_created :: proc(c: ^Ctx, ref_name: Maybe(string), id: string) -> bool {
	if name, has := ref_name.?; has {
		if !bind_ref(c, name, id) {return false}
	}
	if !push(&c.created, Created{ref_name, id}) {return c_oom(c)}
	c.touched += 1
	return true
}

EP_FIELD_EL := [2]string{"from.el", "to.el"}
EP_FIELD_PORT := [2]string{"from.port", "to.port"}
EP_FIELD_POS := [2]string{"from.pos", "to.pos"}
EP_FIELD := [2]string{"from", "to"}

// Validates an endpoint against the work document and catalog, storing the full element ID.
@(private = "file")
check_endpoint :: proc(c: ^Ctx, ep: Endpoint, index: int, side: int) -> (Endpoint, bool) {
	att, is_att := ep.(Attached_Ep)
	if !is_att {return ep, true}
	id, ok := element_id(c, att.el, index, EP_FIELD_EL[side])
	if !ok {return nil, false}
	k := find_el(c, id)
	def := dg.catalog_get(c.catalog, c.elements[k].shape)
	if def == nil {return nil, c_fail(c, .Invalid_Shape, index, EP_FIELD_EL[side], "shape missing from catalog")}
	site: ^dg.Port_Def
	for i in 0 ..< len(def.ports) {
		if def.ports[i].id == att.port {
			site = &def.ports[i]
			break
		}
	}
	if site == nil {return nil, c_fail(c, .Invalid_Port, index, EP_FIELD_PORT[side], "port not found")}
	if pos, has := att.pos.?; has {
		_, has_span := site.span.?
		_, qok := dg.quantize_pos(pos)
		if !has_span || !qok {
			return nil, c_fail(c, .Invalid_Port, index, EP_FIELD_POS[side], "invalid port position or missing span")
		}
	}
	att.el = id
	return att, true
}

// ---------------------------------------------------------------------------------------
// Preflight: typed-boundary checks that Rust performs while decoding. They run before any op.
// ---------------------------------------------------------------------------------------

Preflight_Error :: struct {
	index:   int,
	code:    Error_Code,
	field:   string,
	message: string,
}

@(private = "file")
pf_common :: proc(adj: Maybe([]dg.Adj_Entry), labels: Maybe([]Label_Entry), style: Maybe(Visual_Style)) -> (string, bool) {
	if v, has := adj.?; has && !adj_canonical(v) {return "adj", false}
	if v, has := labels.?; has && !labels_canonical(v) {return "labels", false}
	if !mstyle_canonical(style) {return "style", false}
	return "", true
}

// Returns false and the first problem. Entries must be strictly ascending by key bytes.
preflight :: proc(ops: []Reducer_Op) -> (Preflight_Error, bool) {
	for i in 0 ..< len(ops) {
		bad := Preflight_Error {
			index = i,
			code  = .Invalid_Value,
		}
		switch op in ops[i] {
		case Add_Element:
			if f, ok := pf_common(op.adj, op.labels, op.style); !ok {
				bad.field = f
				bad.message = "map entries must be sorted and unique"
				return bad, false
			}
		case Update_Element:
			if f, ok := pf_common(op.adj, op.labels, op.style); !ok {
				bad.field = f
				bad.message = "map entries must be sorted and unique"
				return bad, false
			}
		case Add_Connector:
			if op.from == nil {
				return Preflight_Error{i, .Missing_Field, "from", "missing field `from`"}, false
			}
			if op.to == nil {
				return Preflight_Error{i, .Missing_Field, "to", "missing field `to`"}, false
			}
			if !ep_canonical(op.from) {
				return Preflight_Error{i, .Invalid_Value, "from", "map entries must be sorted and unique"}, false
			}
			if !ep_canonical(op.to) {
				return Preflight_Error{i, .Invalid_Value, "to", "map entries must be sorted and unique"}, false
			}
			if !mstyle_canonical(op.style) {
				return Preflight_Error{i, .Invalid_Value, "style", "map entries must be sorted and unique"}, false
			}
		case Update_Connector:
			if op.from != nil && !ep_canonical(op.from) {
				return Preflight_Error{i, .Invalid_Value, "from", "map entries must be sorted and unique"}, false
			}
			if op.to != nil && !ep_canonical(op.to) {
				return Preflight_Error{i, .Invalid_Value, "to", "map entries must be sorted and unique"}, false
			}
			if !mstyle_canonical(op.style) {
				return Preflight_Error{i, .Invalid_Value, "style", "map entries must be sorted and unique"}, false
			}
		case Upsert_Style:
			if !style_canonical(op.style) {
				return Preflight_Error{i, .Invalid_Value, "style", "map entries must be sorted and unique"}, false
			}
		case Move_Elements, Delete_Elements, Delete_Connectors, Delete_Style, Set_Scene_Meta:
		case:
			return Preflight_Error{i, .Invalid_Value, "op", "operation has no tag"}, false
		}
	}
	return {}, true
}

// ---------------------------------------------------------------------------------------
// Operations
// ---------------------------------------------------------------------------------------

@(private = "file")
op_add_element :: proc(c: ^Ctx, op: ^Add_Element, index: int) -> bool {
	def := dg.catalog_get(c.catalog, op.shape)
	if def == nil {return c_fail(c, .Invalid_Shape, index, "shape", "shape not found")}
	w := op.w.? or_else def.default_size[0]
	h := op.h.? or_else def.default_size[1]
	validate_size(c, w, h, index) or_return
	id := new_id(c, op.id, index) or_return
	el := Element {
		id     = id,
		scene  = op.scene,
		shape  = op.shape,
		x      = op.x,
		y      = op.y,
		w      = w,
		h      = h,
		rot    = op.rot.? or_else 0,
		flip_x = op.flip_x.? or_else false,
		flip_y = op.flip_y.? or_else false,
		z      = op.z.? or_else "",
		adj    = op.adj.? or_else nil,
		class  = op.class,
		style  = op.style,
		labels = op.labels.? or_else nil,
	}
	if !push(&c.elements, el) {return c_oom(c)}
	return record_created(c, op.ref_name, id)
}

@(private = "file")
op_update_element :: proc(c: ^Ctx, op: ^Update_Element, index: int) -> bool {
	id := element_id(c, op.id, index, "id") or_return
	k := find_el(c, id)
	e := &c.elements[k]
	shape_changed := false
	if v, has := op.shape.?; has && v != e.shape {shape_changed = true}
	if shape_changed {
		if dg.catalog_get(c.catalog, op.shape.?) == nil {
			return c_fail(c, .Invalid_Shape, index, "shape", "shape not found")
		}
	}
	if v, has := op.shape.?; has {e.shape = v}
	if v, has := op.x.?; has {e.x = v}
	if v, has := op.y.?; has {e.y = v}
	if v, has := op.w.?; has {e.w = v}
	if v, has := op.h.?; has {e.h = v}
	if v, has := op.rot.?; has {e.rot = v}
	if v, has := op.flip_x.?; has {e.flip_x = v}
	if v, has := op.flip_y.?; has {e.flip_y = v}
	if v, has := op.adj.?; has {e.adj = v}
	if v, has := op.labels.?; has {e.labels = v}
	if v, has := op.z.?; has {e.z = v}
	if v, has := op.hidden.?; has {e.hidden = v}
	if v, has := op.locked.?; has {e.locked = v}
	validate_size(c, e.w, e.h, index) or_return
	if v, has := op.class.?; has {e.class = v}
	if v, has := op.style.?; has {e.style = v}
	if v, has := op.name.?; has {e.name = v}
	if shape_changed {
		for i in 0 ..< len(c.connectors) {
			cn := c.connectors[i]
			if a, is_att := cn.from.(Attached_Ep); is_att && a.el == id {
				_, ok := check_endpoint(c, cn.from, index, 0)
				if !ok {return false}
			}
			if a, is_att := cn.to.(Attached_Ep); is_att && a.el == id {
				_, ok := check_endpoint(c, cn.to, index, 1)
				if !ok {return false}
			}
		}
	}
	c.touched += 1
	return true
}

@(private = "file")
resolve_all :: proc(c: ^Ctx, queries: []string, index: int, want_element: bool) -> ([dynamic]string, bool) {
	ids, err := make([dynamic]string, 0, len(queries), c.a)
	if err != nil {return nil, c_oom(c)}
	for q in queries {
		id, ok := resolve_kind(c, q, index, "ids", want_element)
		if !ok {return nil, false}
		if !push(&ids, id) {return nil, c_oom(c)}
	}
	return ids, true
}

@(private = "file")
op_move_elements :: proc(c: ^Ctx, op: ^Move_Elements, index: int) -> bool {
	ids := resolve_all(c, op.ids, index, true) or_return
	for id in ids {
		e := &c.elements[find_el(c, id)]
		e.x += op.dx
		e.y += op.dy
		c.touched += 1
	}
	return true
}

@(private = "file")
ep_hits :: proc(ep: Endpoint, ids: []string) -> bool {
	if a, is_att := ep.(Attached_Ep); is_att {
		for id in ids {
			if id == a.el {return true}
		}
	}
	return false
}

@(private = "file")
detach_ep :: proc(c: ^Ctx, geo: ^dg.Diagram_Doc, ep: Endpoint, ids: []string, scratch: ^dg.Eval_Scratch) -> (Endpoint, bool) {
	if !ep_hits(ep, ids) {return ep, true}
	r, st := dg.resolve_endpoint(geo, c.catalog, to_dg_ep(ep), scratch)
	if st == .Out_Of_Memory {return nil, c_oom(c)}
	if st != .Ok {
		c.fail = .Geometry
		return nil, false
	}
	return Free_Ep{pt = r.pt}, true
}

@(private = "file")
op_delete_elements :: proc(c: ^Ctx, op: ^Delete_Elements, index: int) -> bool {
	ids := resolve_all(c, op.ids, index, true) or_return
	if op.mode == .Cascade {
		w := 0
		for i in 0 ..< len(c.connectors) {
			cn := c.connectors[i]
			if ep_hits(cn.from, ids[:]) || ep_hits(cn.to, ids[:]) {continue}
			c.connectors[w] = cn
			w += 1
		}
		_ = resize(&c.connectors, w)
	} else {
		geo, pok := project_slices(c.a, c.styles[:], c.scenes[:], c.elements[:], c.connectors[:])
		if !pok {return c_oom(c)}
		scratch: dg.Eval_Scratch
		dg.eval_scratch_init(&scratch, c.a)
		defer dg.eval_scratch_destroy(&scratch)
		n := len(c.connectors)
		froms, e1 := make([]Endpoint, n, c.a)
		if e1 != nil {return c_oom(c)}
		tos, e2 := make([]Endpoint, n, c.a)
		if e2 != nil {return c_oom(c)}
		for i in 0 ..< n {
			froms[i] = detach_ep(c, &geo, c.connectors[i].from, ids[:], &scratch) or_return
			tos[i] = detach_ep(c, &geo, c.connectors[i].to, ids[:], &scratch) or_return
		}
		for i in 0 ..< n {
			c.connectors[i].from = froms[i]
			c.connectors[i].to = tos[i]
		}
	}
	w := 0
	for i in 0 ..< len(c.elements) {
		el := c.elements[i]
		removed := false
		for id in ids {
			if id == el.id {
				removed = true
				break
			}
		}
		if removed {continue}
		c.elements[w] = el
		w += 1
	}
	_ = resize(&c.elements, w)
	c.touched += len(ids)
	return true
}

@(private = "file")
op_add_connector :: proc(c: ^Ctx, op: ^Add_Connector, index: int) -> bool {
	if op.from == nil {return c_fail(c, .Missing_Field, index, "from", "missing field `from`")}
	if op.to == nil {return c_fail(c, .Missing_Field, index, "to", "missing field `to`")}
	from := check_endpoint(c, op.from, index, 0) or_return
	to := check_endpoint(c, op.to, index, 1) or_return
	id := new_id(c, op.id, index) or_return
	cn := Connector {
		id           = id,
		scene        = op.scene,
		from         = from,
		to           = to,
		routing      = op.routing.? or_else dg.Routing_Kind.Straight,
		axis         = op.axis.? or_else dg.Routing_Axis.Auto,
		bend         = op.bend,
		lane         = op.lane,
		avoid        = op.avoid,
		waypoints    = op.waypoints.? or_else nil,
		heads        = op.heads.? or_else dg.Arrowheads{},
		label        = op.label,
		label_pos    = op.label_pos,
		label_offset = op.label_offset,
		z            = op.z.? or_else "",
		class        = op.class,
		style        = op.style,
	}
	if !push(&c.connectors, cn) {return c_oom(c)}
	return record_created(c, op.ref_name, id)
}

@(private = "file")
op_update_connector :: proc(c: ^Ctx, op: ^Update_Connector, index: int) -> bool {
	id := connector_id(c, op.id, index, "id") or_return
	from: Endpoint
	to: Endpoint
	if op.from != nil {from = check_endpoint(c, op.from, index, 0) or_return}
	if op.to != nil {to = check_endpoint(c, op.to, index, 1) or_return}
	cn := &c.connectors[find_conn(c, id)]
	if from != nil {cn.from = from}
	if to != nil {cn.to = to}
	if v, has := op.routing.?; has {cn.routing = v}
	if v, has := op.axis.?; has {cn.axis = v}
	if v, has := op.bend.?; has {cn.bend = v}
	if v, has := op.lane.?; has {cn.lane = v}
	if v, has := op.avoid.?; has {cn.avoid = v}
	if v, has := op.waypoints.?; has {cn.waypoints = v}
	if v, has := op.heads.?; has {cn.heads = v}
	if v, has := op.label.?; has {cn.label = v}
	if v, has := op.label_pos.?; has {cn.label_pos = v}
	if v, has := op.label_offset.?; has {cn.label_offset = v}
	if v, has := op.class.?; has {cn.class = v}
	if v, has := op.style.?; has {cn.style = v}
	if v, has := op.z.?; has {cn.z = v}
	c.touched += 1
	return true
}

@(private = "file")
op_delete_connectors :: proc(c: ^Ctx, op: ^Delete_Connectors, index: int) -> bool {
	ids := resolve_all(c, op.ids, index, false) or_return
	w := 0
	for i in 0 ..< len(c.connectors) {
		cn := c.connectors[i]
		removed := false
		for id in ids {
			if id == cn.id {
				removed = true
				break
			}
		}
		if removed {continue}
		c.connectors[w] = cn
		w += 1
	}
	_ = resize(&c.connectors, w)
	c.touched += len(ids)
	return true
}

@(private = "file")
first_style :: proc(styles: []Style_Class, id: string) -> int {
	for i in 0 ..< len(styles) {
		if styles[i].id == id {return i}
	}
	return -1
}

// Rust walks every class's chain by ID (always through the first class with that ID) and fails
// on a repeated ID, with no depth bound. This is the same relation on first-match indices,
// checked with a three-colour walk so the total cost stays quadratic.
@(private = "file")
check_style_cycles :: proc(c: ^Ctx, index: int) -> bool {
	n := len(c.styles)
	next, e1 := make([]int, n, c.a)
	if e1 != nil {return c_oom(c)}
	state, e2 := make([]u8, n, c.a)
	if e2 != nil {return c_oom(c)}
	for i in 0 ..< n {
		next[i] = -1
		if parent, has := c.styles[i].extends.?; has {
			next[i] = first_style(c.styles[:], parent)
		}
	}
	for start in 0 ..< n {
		head := first_style(c.styles[:], c.styles[start].id)
		cur := head
		for cur != -1 && state[cur] == 0 {
			state[cur] = 1
			cur = next[cur]
		}
		if cur != -1 && state[cur] == 1 {
			return c_fail(c, .Cycle_Detected, index, "extends", "style inheritance cycle")
		}
		cur = head
		for cur != -1 && state[cur] == 1 {
			state[cur] = 2
			cur = next[cur]
		}
	}
	return true
}

@(private = "file")
op_upsert_style :: proc(c: ^Ctx, op: ^Upsert_Style, index: int) -> bool {
	found := -1
	for i in 0 ..< len(c.styles) {
		if c.styles[i].id == op.id {
			found = i
			break
		}
	}
	if found >= 0 {
		c.styles[found].extends = op.extends
		c.styles[found].style = op.style
	} else {
		if !push(&c.styles, Style_Class{id = op.id, extends = op.extends, style = op.style}) {return c_oom(c)}
	}
	check_style_cycles(c, index) or_return
	c.touched += 1
	return true
}

@(private = "file")
op_delete_style :: proc(c: ^Ctx, op: ^Delete_Style, index: int) -> bool {
	found := false
	for s in c.styles {
		if s.id == op.id {
			found = true
			break
		}
	}
	if !found {return c_fail(c, .Not_Found, index, "id", "style not found")}
	w := 0
	for i in 0 ..< len(c.styles) {
		st := c.styles[i]
		if st.id == op.id {continue}
		c.styles[w] = st
		w += 1
	}
	_ = resize(&c.styles, w)
	c.touched += 1
	return true
}

@(private = "file")
op_set_scene_meta :: proc(c: ^Ctx, op: ^Set_Scene_Meta, index: int) -> bool {
	selected := -1
	if want, has := op.scene.?; has {
		for i in 0 ..< len(c.scenes) {
			if c.scenes[i].id == want {
				selected = i
				break
			}
		}
	} else if len(c.scenes) > 0 {
		selected = 0
	}
	if selected < 0 {return c_fail(c, .Not_Found, index, "scene", "scene not found")}
	if v, has := op.name.?; has {c.scenes[selected].name = v}
	if v, has := op.routing.?; has {c.scenes[selected].routing = v}
	c.touched += 1
	return true
}

// Runs the operations in order against the work state. Stops at the first failure; the Ctx then
// describes it (fail, err) and its contents must be discarded, never published.
reduce :: proc(c: ^Ctx, ops: []Reducer_Op) -> bool {
	for i in 0 ..< len(ops) {
		ok := false
		switch &op in ops[i] {
		case Add_Element:
			ok = op_add_element(c, &op, i)
		case Update_Element:
			ok = op_update_element(c, &op, i)
		case Move_Elements:
			ok = op_move_elements(c, &op, i)
		case Delete_Elements:
			ok = op_delete_elements(c, &op, i)
		case Add_Connector:
			ok = op_add_connector(c, &op, i)
		case Update_Connector:
			ok = op_update_connector(c, &op, i)
		case Delete_Connectors:
			ok = op_delete_connectors(c, &op, i)
		case Upsert_Style:
			ok = op_upsert_style(c, &op, i)
		case Delete_Style:
			ok = op_delete_style(c, &op, i)
		case Set_Scene_Meta:
			ok = op_set_scene_meta(c, &op, i)
		case:
			ok = c_fail(c, .Invalid_Value, i, "op", "operation has no tag")
		}
		if !ok {return false}
	}
	return true
}
