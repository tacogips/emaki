// model.odin: the complete typed, owned DiagramDoc (model.rs) and its deep copy, equality and
// import validation.
//
// Every string, slice and opaque byte block in a Doc is owned by the Region that built it (or is
// borrowed from the caller's input for a borrowed Doc passed to session_init / doc_clone).
// Absence is kept apart from explicit zero/false/empty with Maybe(T). Maps are slices sorted
// strictly ascending by key bytes (BTreeMap order) with unique keys. Unknown payloads are
// length-delimited opaque bytes supplied by the future persistence stage and never interpreted.
package emaki_diagram_edit

import dg "../diagram"
import "core:mem"

Opaque :: struct {
	bytes: []byte,
}

// A flattened unknown field: key plus an uninterpreted value.
Extra_Entry :: struct {
	key:   string,
	value: Opaque,
}

Label_Entry :: struct {
	key, value: string,
}

Visual_Style :: struct {
	fill:               Maybe(string),
	stroke:             Maybe(string),
	stroke_width:       Maybe(f64),
	stroke_cap:         Maybe(string),
	stroke_join:        Maybe(string),
	stroke_miter_limit: Maybe(f64),
	stroke_dash_array:  Maybe([]f64),
	stroke_dash_offset: Maybe(f64),
	dash:               Maybe(Opaque),
	corner_radius:      Maybe(f64),
	opacity:            Maybe(f64),
	color:              Maybe(string),
	font_size:          Maybe(f64),
	font_family:        Maybe(string),
	font_weight:        Maybe(Opaque),
	font_style:         Maybe(string),
	line_height:        Maybe(f64),
	letter_spacing:     Maybe(f64),
	text_align:         Maybe(string),
	text_decoration:    Maybe(string),
	vertical_align:     Maybe(string),
	extra:              []Extra_Entry,
}

Style_Class :: struct {
	id:      string,
	extends: Maybe(string),
	style:   Visual_Style,
	extra:   []Extra_Entry,
}

Scene_Routing :: struct {
	routing: dg.Routing_Kind,
	avoid:   Maybe(bool),
}

Scene :: struct {
	id:      string,
	name:    string,
	kind:    Maybe(string),
	order:   Maybe(string),
	routing: Maybe(Scene_Routing),
	extra:   []Extra_Entry,
}

Element :: struct {
	id:           string,
	scene:        Maybe(string), // wire key `s`
	shape:        string,
	x, y, w, h:   f64,
	rot:          f64,
	flip_x:       bool,
	flip_y:       bool,
	z:            string,
	adj:          []dg.Adj_Entry,
	class:        Maybe(string),
	style:        Maybe(Visual_Style),
	labels:       []Label_Entry,
	hidden:       bool,
	locked:       bool,
	name:         Maybe(string),
	label_bounds: Maybe([4]f64),
	text_resize:  Maybe(string),
	text_padding: Maybe(f64),
	extra:        []Extra_Entry,
}

Attached_Ep :: struct {
	el, port: string,
	pos:      Maybe(f64),
	extra:    []Extra_Entry,
}

Free_Ep :: struct {
	pt:    [2]f64,
	extra: []Extra_Entry,
}

// Exactly one of attached or free. A nil endpoint is rejected at the typed boundary.
Endpoint :: union {
	Attached_Ep,
	Free_Ep,
}

Connector :: struct {
	id:           string,
	scene:        Maybe(string), // wire key `s`
	from, to:     Endpoint,
	routing:      dg.Routing_Kind,
	axis:         dg.Routing_Axis,
	bend, lane:   Maybe(f64),
	avoid:        Maybe(bool),
	waypoints:    [][2]f64,
	heads:        dg.Arrowheads,
	label:        Maybe(string),
	label_pos:    Maybe(f64),
	label_offset: Maybe([2]f64),
	z:            string,
	class:        Maybe(string),
	style:        Maybe(Visual_Style),
	extra:        []Extra_Entry,
}

Unknown_Record :: struct {
	kind: string,
	data: []Extra_Entry,
}

Doc :: struct {
	v:               u32,
	id:              string,
	title:           string,
	libraries:       []string,
	styles:          []Style_Class,
	scenes:          []Scene,
	elements:        []Element,
	connectors:      []Connector,
	unknown_records: []Unknown_Record,
	extra:           []Extra_Entry,
}

// Rust `DiagramDoc::new`: v = 1, one main/Main scene, otherwise empty. Borrows its strings.
doc_new_value :: proc(id, title: string, scene_buf: ^[1]Scene) -> Doc {
	scene_buf[0] = Scene {
		id   = "main",
		name = "Main",
	}
	return Doc{v = 1, id = id, title = title, scenes = scene_buf[:]}
}

// ---------------------------------------------------------------------------------------
// Deep copy. All allocation goes through `a`; on failure the caller reclaims the whole region.
// ---------------------------------------------------------------------------------------

cl_str :: proc(a: mem.Allocator, s: string) -> (string, bool) {
	if len(s) == 0 {return "", true}
	b, err := mem.alloc_bytes(len(s), 1, a)
	if err != nil {return "", false}
	copy(b, transmute([]byte)s)
	return string(b), true
}

cl_mstr :: proc(a: mem.Allocator, m: Maybe(string)) -> (Maybe(string), bool) {
	if s, has := m.?; has {
		c, ok := cl_str(a, s)
		if !ok {return nil, false}
		return c, true
	}
	return nil, true
}

cl_pod :: proc(a: mem.Allocator, src: []$T) -> ([]T, bool) {
	if len(src) == 0 {return nil, true}
	d, err := make([]T, len(src), a)
	if err != nil {return nil, false}
	copy(d, src)
	return d, true
}

cl_strs :: proc(a: mem.Allocator, src: []string) -> ([]string, bool) {
	if len(src) == 0 {return nil, true}
	d, err := make([]string, len(src), a)
	if err != nil {return nil, false}
	for i in 0 ..< len(src) {
		s, ok := cl_str(a, src[i])
		if !ok {return nil, false}
		d[i] = s
	}
	return d, true
}

cl_opaque :: proc(a: mem.Allocator, o: Opaque) -> (Opaque, bool) {
	b, ok := cl_pod(a, o.bytes)
	return Opaque{b}, ok
}

cl_extra :: proc(a: mem.Allocator, src: []Extra_Entry) -> ([]Extra_Entry, bool) {
	if len(src) == 0 {return nil, true}
	d, err := make([]Extra_Entry, len(src), a)
	if err != nil {return nil, false}
	for i in 0 ..< len(src) {
		k, ok1 := cl_str(a, src[i].key)
		if !ok1 {return nil, false}
		v, ok2 := cl_opaque(a, src[i].value)
		if !ok2 {return nil, false}
		d[i] = Extra_Entry{k, v}
	}
	return d, true
}

cl_adj :: proc(a: mem.Allocator, src: []dg.Adj_Entry) -> ([]dg.Adj_Entry, bool) {
	if len(src) == 0 {return nil, true}
	d, err := make([]dg.Adj_Entry, len(src), a)
	if err != nil {return nil, false}
	for i in 0 ..< len(src) {
		n, ok := cl_str(a, src[i].name)
		if !ok {return nil, false}
		d[i] = dg.Adj_Entry{n, src[i].value}
	}
	return d, true
}

cl_labels :: proc(a: mem.Allocator, src: []Label_Entry) -> ([]Label_Entry, bool) {
	if len(src) == 0 {return nil, true}
	d, err := make([]Label_Entry, len(src), a)
	if err != nil {return nil, false}
	for i in 0 ..< len(src) {
		k, ok1 := cl_str(a, src[i].key)
		if !ok1 {return nil, false}
		v, ok2 := cl_str(a, src[i].value)
		if !ok2 {return nil, false}
		d[i] = Label_Entry{k, v}
	}
	return d, true
}

cl_style :: proc(a: mem.Allocator, s: Visual_Style) -> (out: Visual_Style, ok: bool) {
	out = s
	out.fill = cl_mstr(a, s.fill) or_return
	out.stroke = cl_mstr(a, s.stroke) or_return
	out.stroke_cap = cl_mstr(a, s.stroke_cap) or_return
	out.stroke_join = cl_mstr(a, s.stroke_join) or_return
	if arr, has := s.stroke_dash_array.?; has {
		c := cl_pod(a, arr) or_return
		out.stroke_dash_array = c
	}
	if o, has := s.dash.?; has {
		c := cl_opaque(a, o) or_return
		out.dash = c
	}
	out.color = cl_mstr(a, s.color) or_return
	out.font_family = cl_mstr(a, s.font_family) or_return
	if o, has := s.font_weight.?; has {
		c := cl_opaque(a, o) or_return
		out.font_weight = c
	}
	out.font_style = cl_mstr(a, s.font_style) or_return
	out.text_align = cl_mstr(a, s.text_align) or_return
	out.text_decoration = cl_mstr(a, s.text_decoration) or_return
	out.vertical_align = cl_mstr(a, s.vertical_align) or_return
	out.extra = cl_extra(a, s.extra) or_return
	return out, true
}

cl_mstyle :: proc(a: mem.Allocator, m: Maybe(Visual_Style)) -> (Maybe(Visual_Style), bool) {
	if s, has := m.?; has {
		c, ok := cl_style(a, s)
		if !ok {return nil, false}
		return c, true
	}
	return nil, true
}

cl_ep :: proc(a: mem.Allocator, ep: Endpoint) -> (Endpoint, bool) {
	switch v in ep {
	case Attached_Ep:
		el, ok1 := cl_str(a, v.el)
		if !ok1 {return nil, false}
		port, ok2 := cl_str(a, v.port)
		if !ok2 {return nil, false}
		extra, ok3 := cl_extra(a, v.extra)
		if !ok3 {return nil, false}
		return Attached_Ep{el, port, v.pos, extra}, true
	case Free_Ep:
		extra, ok := cl_extra(a, v.extra)
		if !ok {return nil, false}
		return Free_Ep{v.pt, extra}, true
	}
	return nil, true
}

cl_element :: proc(a: mem.Allocator, e: Element) -> (out: Element, ok: bool) {
	out = e
	out.id = cl_str(a, e.id) or_return
	out.scene = cl_mstr(a, e.scene) or_return
	out.shape = cl_str(a, e.shape) or_return
	out.z = cl_str(a, e.z) or_return
	out.adj = cl_adj(a, e.adj) or_return
	out.class = cl_mstr(a, e.class) or_return
	out.style = cl_mstyle(a, e.style) or_return
	out.labels = cl_labels(a, e.labels) or_return
	out.name = cl_mstr(a, e.name) or_return
	out.text_resize = cl_mstr(a, e.text_resize) or_return
	out.extra = cl_extra(a, e.extra) or_return
	return out, true
}

cl_connector :: proc(a: mem.Allocator, c: Connector) -> (out: Connector, ok: bool) {
	out = c
	out.id = cl_str(a, c.id) or_return
	out.scene = cl_mstr(a, c.scene) or_return
	out.from = cl_ep(a, c.from) or_return
	out.to = cl_ep(a, c.to) or_return
	out.waypoints = cl_pod(a, c.waypoints) or_return
	out.label = cl_mstr(a, c.label) or_return
	out.z = cl_str(a, c.z) or_return
	out.class = cl_mstr(a, c.class) or_return
	out.style = cl_mstyle(a, c.style) or_return
	out.extra = cl_extra(a, c.extra) or_return
	return out, true
}

// Independent deep copy: nothing in the result aliases `src`.
doc_copy :: proc(a: mem.Allocator, src: ^Doc) -> (out: Doc, ok: bool) {
	out.v = src.v
	out.id = cl_str(a, src.id) or_return
	out.title = cl_str(a, src.title) or_return
	out.libraries = cl_strs(a, src.libraries) or_return
	if len(src.styles) > 0 {
		d, err := make([]Style_Class, len(src.styles), a)
		if err != nil {return {}, false}
		for i in 0 ..< len(src.styles) {
			s := src.styles[i]
			d[i].id = cl_str(a, s.id) or_return
			d[i].extends = cl_mstr(a, s.extends) or_return
			d[i].style = cl_style(a, s.style) or_return
			d[i].extra = cl_extra(a, s.extra) or_return
		}
		out.styles = d
	}
	if len(src.scenes) > 0 {
		d, err := make([]Scene, len(src.scenes), a)
		if err != nil {return {}, false}
		for i in 0 ..< len(src.scenes) {
			s := src.scenes[i]
			d[i] = s
			d[i].id = cl_str(a, s.id) or_return
			d[i].name = cl_str(a, s.name) or_return
			d[i].kind = cl_mstr(a, s.kind) or_return
			d[i].order = cl_mstr(a, s.order) or_return
			d[i].extra = cl_extra(a, s.extra) or_return
		}
		out.scenes = d
	}
	if len(src.elements) > 0 {
		d, err := make([]Element, len(src.elements), a)
		if err != nil {return {}, false}
		for i in 0 ..< len(src.elements) {
			d[i] = cl_element(a, src.elements[i]) or_return
		}
		out.elements = d
	}
	if len(src.connectors) > 0 {
		d, err := make([]Connector, len(src.connectors), a)
		if err != nil {return {}, false}
		for i in 0 ..< len(src.connectors) {
			d[i] = cl_connector(a, src.connectors[i]) or_return
		}
		out.connectors = d
	}
	if len(src.unknown_records) > 0 {
		d, err := make([]Unknown_Record, len(src.unknown_records), a)
		if err != nil {return {}, false}
		for i in 0 ..< len(src.unknown_records) {
			d[i].kind = cl_str(a, src.unknown_records[i].kind) or_return
			d[i].data = cl_extra(a, src.unknown_records[i].data) or_return
		}
		out.unknown_records = d
	}
	out.extra = cl_extra(a, src.extra) or_return
	return out, true
}

// ---------------------------------------------------------------------------------------
// Equality (field by field; slices compare by content; absent differs from present).
// ---------------------------------------------------------------------------------------

eq_opaque :: proc(a, b: Opaque) -> bool {
	if len(a.bytes) != len(b.bytes) {return false}
	for i in 0 ..< len(a.bytes) {
		if a.bytes[i] != b.bytes[i] {return false}
	}
	return true
}

eq_mopaque :: proc(a, b: Maybe(Opaque)) -> bool {
	x, ha := a.?
	y, hb := b.?
	if ha != hb {return false}
	if !ha {return true}
	return eq_opaque(x, y)
}

eq_extra :: proc(a, b: []Extra_Entry) -> bool {
	if len(a) != len(b) {return false}
	for i in 0 ..< len(a) {
		if a[i].key != b[i].key || !eq_opaque(a[i].value, b[i].value) {return false}
	}
	return true
}

eq_f64s :: proc(a, b: []f64) -> bool {
	if len(a) != len(b) {return false}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {return false}
	}
	return true
}

eq_style :: proc(a, b: Visual_Style) -> bool {
	if a.fill != b.fill || a.stroke != b.stroke || a.stroke_width != b.stroke_width {return false}
	if a.stroke_cap != b.stroke_cap || a.stroke_join != b.stroke_join {return false}
	if a.stroke_miter_limit != b.stroke_miter_limit || a.stroke_dash_offset != b.stroke_dash_offset {return false}
	x, ha := a.stroke_dash_array.?
	y, hb := b.stroke_dash_array.?
	if ha != hb || (ha && !eq_f64s(x, y)) {return false}
	if !eq_mopaque(a.dash, b.dash) || !eq_mopaque(a.font_weight, b.font_weight) {return false}
	if a.corner_radius != b.corner_radius || a.opacity != b.opacity || a.color != b.color {return false}
	if a.font_size != b.font_size || a.font_family != b.font_family || a.font_style != b.font_style {return false}
	if a.line_height != b.line_height || a.letter_spacing != b.letter_spacing {return false}
	if a.text_align != b.text_align || a.text_decoration != b.text_decoration {return false}
	if a.vertical_align != b.vertical_align {return false}
	return eq_extra(a.extra, b.extra)
}

eq_mstyle :: proc(a, b: Maybe(Visual_Style)) -> bool {
	x, ha := a.?
	y, hb := b.?
	if ha != hb {return false}
	if !ha {return true}
	return eq_style(x, y)
}

eq_ep :: proc(a, b: Endpoint) -> bool {
	switch x in a {
	case Attached_Ep:
		y, is_att := b.(Attached_Ep)
		return is_att && x.el == y.el && x.port == y.port && x.pos == y.pos && eq_extra(x.extra, y.extra)
	case Free_Ep:
		y, is_free := b.(Free_Ep)
		return is_free && x.pt == y.pt && eq_extra(x.extra, y.extra)
	}
	_, other := b.(Attached_Ep)
	_, other2 := b.(Free_Ep)
	return !other && !other2
}

eq_element :: proc(a, b: Element) -> bool {
	if a.id != b.id || a.scene != b.scene || a.shape != b.shape {return false}
	if a.x != b.x || a.y != b.y || a.w != b.w || a.h != b.h || a.rot != b.rot {return false}
	if a.flip_x != b.flip_x || a.flip_y != b.flip_y || a.z != b.z {return false}
	if len(a.adj) != len(b.adj) {return false}
	for i in 0 ..< len(a.adj) {
		if a.adj[i] != b.adj[i] {return false}
	}
	if a.class != b.class || !eq_mstyle(a.style, b.style) {return false}
	if len(a.labels) != len(b.labels) {return false}
	for i in 0 ..< len(a.labels) {
		if a.labels[i] != b.labels[i] {return false}
	}
	if a.hidden != b.hidden || a.locked != b.locked || a.name != b.name {return false}
	if a.label_bounds != b.label_bounds || a.text_resize != b.text_resize || a.text_padding != b.text_padding {return false}
	return eq_extra(a.extra, b.extra)
}

eq_connector :: proc(a, b: Connector) -> bool {
	if a.id != b.id || a.scene != b.scene || !eq_ep(a.from, b.from) || !eq_ep(a.to, b.to) {return false}
	if a.routing != b.routing || a.axis != b.axis || a.bend != b.bend || a.lane != b.lane || a.avoid != b.avoid {return false}
	if len(a.waypoints) != len(b.waypoints) {return false}
	for i in 0 ..< len(a.waypoints) {
		if a.waypoints[i] != b.waypoints[i] {return false}
	}
	if a.heads != b.heads || a.label != b.label || a.label_pos != b.label_pos || a.label_offset != b.label_offset {return false}
	if a.z != b.z || a.class != b.class || !eq_mstyle(a.style, b.style) {return false}
	return eq_extra(a.extra, b.extra)
}

doc_equal :: proc(a, b: ^Doc) -> bool {
	if a.v != b.v || a.id != b.id || a.title != b.title {return false}
	if len(a.libraries) != len(b.libraries) || len(a.styles) != len(b.styles) {return false}
	if len(a.scenes) != len(b.scenes) || len(a.elements) != len(b.elements) {return false}
	if len(a.connectors) != len(b.connectors) || len(a.unknown_records) != len(b.unknown_records) {return false}
	for i in 0 ..< len(a.libraries) {
		if a.libraries[i] != b.libraries[i] {return false}
	}
	for i in 0 ..< len(a.styles) {
		x := a.styles[i]
		y := b.styles[i]
		if x.id != y.id || x.extends != y.extends || !eq_style(x.style, y.style) || !eq_extra(x.extra, y.extra) {return false}
	}
	for i in 0 ..< len(a.scenes) {
		x := a.scenes[i]
		y := b.scenes[i]
		if x.id != y.id || x.name != y.name || x.kind != y.kind || x.order != y.order {return false}
		if x.routing != y.routing || !eq_extra(x.extra, y.extra) {return false}
	}
	for i in 0 ..< len(a.elements) {
		if !eq_element(a.elements[i], b.elements[i]) {return false}
	}
	for i in 0 ..< len(a.connectors) {
		if !eq_connector(a.connectors[i], b.connectors[i]) {return false}
	}
	for i in 0 ..< len(a.unknown_records) {
		if a.unknown_records[i].kind != b.unknown_records[i].kind {return false}
		if !eq_extra(a.unknown_records[i].data, b.unknown_records[i].data) {return false}
	}
	return eq_extra(a.extra, b.extra)
}

// ---------------------------------------------------------------------------------------
// Typed-boundary validation.
// ---------------------------------------------------------------------------------------

extra_canonical :: proc(e: []Extra_Entry) -> bool {
	for i in 1 ..< len(e) {
		if !(e[i - 1].key < e[i].key) {return false}
	}
	return true
}

adj_canonical :: proc(e: []dg.Adj_Entry) -> bool {
	for i in 1 ..< len(e) {
		if !(e[i - 1].name < e[i].name) {return false}
	}
	return true
}

labels_canonical :: proc(e: []Label_Entry) -> bool {
	for i in 1 ..< len(e) {
		if !(e[i - 1].key < e[i].key) {return false}
	}
	return true
}

style_canonical :: proc(s: Visual_Style) -> bool {
	return extra_canonical(s.extra)
}

mstyle_canonical :: proc(m: Maybe(Visual_Style)) -> bool {
	if s, has := m.?; has {return style_canonical(s)}
	return true
}

ep_canonical :: proc(ep: Endpoint) -> bool {
	switch v in ep {
	case Attached_Ep:
		return extra_canonical(v.extra)
	case Free_Ep:
		return extra_canonical(v.extra)
	}
	return false // nil tag
}

// Import structure check: canonical maps, no nil endpoint, unique item IDs across both kinds.
doc_validate :: proc(d: ^Doc) -> bool {
	if !extra_canonical(d.extra) {return false}
	for s in d.styles {
		if !style_canonical(s.style) || !extra_canonical(s.extra) {return false}
	}
	for s in d.scenes {
		if !extra_canonical(s.extra) {return false}
	}
	for u in d.unknown_records {
		if !extra_canonical(u.data) {return false}
	}
	for i in 0 ..< len(d.elements) {
		e := &d.elements[i]
		if !adj_canonical(e.adj) || !labels_canonical(e.labels) || !mstyle_canonical(e.style) || !extra_canonical(e.extra) {return false}
		for j in 0 ..< i {
			if d.elements[j].id == e.id {return false}
		}
	}
	for i in 0 ..< len(d.connectors) {
		c := &d.connectors[i]
		if !ep_canonical(c.from) || !ep_canonical(c.to) || !mstyle_canonical(c.style) || !extra_canonical(c.extra) {return false}
		for j in 0 ..< i {
			if d.connectors[j].id == c.id {return false}
		}
		for el in d.elements {
			if el.id == c.id {return false}
		}
	}
	return true
}
