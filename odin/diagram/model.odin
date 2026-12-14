// model.odin: borrowed, typed views of the diagram document and the shape catalog that the
// geometry code reads (model.rs / shape.rs). Nothing here is parsed from text; the formula
// parser, JSON/JSONL loading, reducer and command serialization are separate stages.
//
// Ownership: every string and slice in these types is BORROWED. The caller keeps them alive
// and unchanged while any Prepared_Scene or Routed result built from them is in use.
// Persistent IDs are the UTF-8 byte strings stored here, never positions or addresses.
// Absence is kept apart from explicit zero/false/empty with Maybe(T).
//
// Defaults are chosen so that an all-zero value equals the Rust default (Straight, Auto, None,
// Norm fill, stroke enabled via `no_stroke == false`).
package diagram

Visual_Style :: struct {
	// Only the field geometry reads. Other style fields belong to the rendering/SVG stage and
	// overlay the same way (a present field replaces the earlier one).
	stroke_width: Maybe(f64),
}

Style_Class :: struct {
	id:      string,
	extends: Maybe(string),
	style:   Visual_Style,
}

Routing_Kind :: enum u8 {
	Straight,
	Orthogonal,
	Manual,
}

Routing_Axis :: enum u8 {
	Auto,
	Horizontal,
	Vertical,
}

Arrowhead_Kind :: enum u8 {
	None,
	Arrow,
	Triangle,
	Dot,
	Open,
	Diamond,
	Diamond_Open,
	Circle,
	Bar,
	Crow_Foot,
}

Arrowheads :: struct {
	start, end: Maybe(Arrowhead_Kind),
}

Scene :: struct {
	id: string,
}

Adj_Entry :: struct {
	name:  string,
	value: i64,
}

Element :: struct {
	id:             string,
	scene:          Maybe(string),
	shape:          string,
	x, y, w, h:     f64,
	rot:            f64,
	flip_x, flip_y: bool,
	z:              string,
	// Adjustments sorted ascending by name bytes with unique names (a BTreeMap in Rust).
	adj:            []Adj_Entry,
	class:          Maybe(string),
	style:          Maybe(Visual_Style),
	hidden:         bool,
	locked:         bool,
}

Attached_Endpoint :: struct {
	el, port: string,
	pos:      Maybe(f64),
}

Free_Endpoint :: struct {
	pt: [2]f64,
}

// A nil endpoint behaves like a free endpoint at the origin.
Endpoint :: union {
	Attached_Endpoint,
	Free_Endpoint,
}

Connector :: struct {
	id:           string,
	scene:        Maybe(string),
	from, to:     Endpoint,
	routing:      Routing_Kind,
	axis:         Routing_Axis,
	bend, lane:   Maybe(f64),
	avoid:        Maybe(bool),
	waypoints:    [][2]f64,
	heads:        Arrowheads,
	label_pos:    Maybe(f64),
	label_offset: Maybe([2]f64),
	z:            string,
	class:        Maybe(string),
	style:        Maybe(Visual_Style),
}

Diagram_Doc :: struct {
	styles:     []Style_Class,
	scenes:     []Scene,
	elements:   []Element,
	connectors: []Connector,
}

// The first scene ID or "main".
doc_default_scene_id :: proc "contextless" (doc: ^Diagram_Doc) -> string {
	if len(doc.scenes) > 0 {return doc.scenes[0].id}
	return "main"
}

element_in_scene :: proc "contextless" (doc: ^Diagram_Doc, scene: Maybe(string), scene_id: string) -> bool {
	if s, ok := scene.?; ok {return s == scene_id}
	return doc_default_scene_id(doc) == scene_id
}

// First element with this ID, independent of visibility and scene.
doc_find_element :: proc "contextless" (doc: ^Diagram_Doc, id: string) -> ^Element {
	for i in 0 ..< len(doc.elements) {
		if doc.elements[i].id == id {return &doc.elements[i]}
	}
	return nil
}

adj_find :: proc "contextless" (adj: []Adj_Entry, name: string) -> (i64, bool) {
	for e in adj {
		if e.name == name {return e.value, true}
	}
	return 0, false
}

// Style inheritance depth bound for allocation-free cycle detection. Real documents are far
// below it; a chain longer than this stops there (Rust has no bound).
STYLE_CHAIN_MAX :: 256

overlay_style :: proc "contextless" (dst: ^Visual_Style, src: Visual_Style) {
	if _, ok := src.stroke_width.?; ok {dst.stroke_width = src.stroke_width}
}

// Shape defaults, then class parents to child, then the inline style. Missing or repeated
// class IDs end the walk. Allocation free.
resolve_style :: proc "contextless" (
	doc: ^Diagram_Doc,
	shape_defaults: Maybe(Visual_Style),
	class: Maybe(string),
	inline: Maybe(Visual_Style),
) -> Visual_Style {
	result: Visual_Style
	if d, ok := shape_defaults.?; ok {result = d}
	chain: [STYLE_CHAIN_MAX]^Style_Class
	n := 0
	current := class
	walk: for n < STYLE_CHAIN_MAX {
		id, has := current.?
		if !has {break}
		for i in 0 ..< n {
			if chain[i].id == id {break walk}
		}
		found: ^Style_Class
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
		overlay_style(&result, chain[i].style)
	}
	if s, ok := inline.?; ok {overlay_style(&result, s)}
	return result
}

// Resolved stroke width with the Rust default of one.
resolved_stroke_width :: proc "contextless" (
	doc: ^Diagram_Doc,
	shape_defaults: Maybe(Visual_Style),
	class: Maybe(string),
	inline: Maybe(Visual_Style),
) -> f64 {
	st := resolve_style(doc, shape_defaults, class, inline)
	if w, ok := st.stroke_width.?; ok {return w}
	return 1.0
}

// Quantized span position in [0, 10000]; fails for non-finite or out-of-range values.
quantize_pos :: proc "contextless" (pos: f64) -> (u32, bool) {
	if !is_finite(pos) || pos < 0.0 || pos > 1.0 {return 0, false}
	return sat_u32(round_half_away(pos * 10_000.0)), true
}
