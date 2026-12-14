// types.odin: public types of the shape catalog (shape.rs ShapeCatalog and its schemas).
//
// Ownership. A Catalog owns one Region (taken from the allocator passed to load_jsonl) that backs
// every string, slice and opaque byte block reachable from it. dg_catalog.shapes is a contiguous
// slice sorted strictly ascending by ID bytes; meta is index-aligned with it. Headers keep
// encounter order. Nothing borrows from the input text, the base catalog or scratch memory.
//
// A Catalog is move-only: keep the owning Load_Result at a stable address while anything
// borrows from it (dg.Evaluated_Shape port/slot IDs, diagram_edit sessions, view scenes).
package emaki_diagram_catalog

import dg "../diagram"
import edit "../diagram_edit"
import "core:mem"

// Deepest accepted JSON nesting is MAX_JSON_DEPTH - 1 (serde_json recursion limit 128: the
// 128th nested array or object is rejected).
MAX_JSON_DEPTH :: 128

Load_Status :: enum u8 {
	Ok,
	Syntax, // JSON syntax, invalid UTF-8 or non-finite numbers
	Record, // not an object, missing/invalid/unknown record kind
	Schema, // Serde typing failures
	Validation, // shape.rs validate_shape and duplicate ids
	Depth, // JSON nesting beyond the recursion limit
	Capacity, // a count or size sum does not fit
	Allocation, // allocator failure
	Invalid_Argument, // aliasing base/out
}

// Diagnostic. `field` is always a static string; `message` is owned by `text` (or static for
// the inline allocation failure). Line is one based, zero when no row applies.
Load_Error :: struct {
	status:  Load_Status,
	line:    int,
	column:  int, // one based byte column inside the line for syntax errors, else 0
	field:   string,
	message: string,
	text:    []byte, // owned backing of message, nil when static
}

Library_Header :: struct {
	v:         u32,
	namespace: string,
	name:      Maybe(string),
	license:   Maybe(string),
	extra:     []edit.Extra_Entry,
}

Port_Meta :: struct {
	extra: []edit.Extra_Entry,
}

Path_Meta :: struct {
	extra: []edit.Extra_Entry,
}

// Everything of a ShapeDef that dg.Shape_Def does not carry. `ports` and `paths` are aligned
// with the dg ports and path_lst slices.
Shape_Meta :: struct {
	version:        u32,
	name:           string,
	category:       Maybe(string),
	// Full style defaults. Presence of an empty style is preserved (also in dg style_defaults).
	style_defaults: Maybe(edit.Visual_Style),
	extra:          []edit.Extra_Entry,
	ports:          []Port_Meta,
	paths:          []Path_Meta,
}

Catalog :: struct {
	region:     edit.Region,
	allocator:  mem.Allocator,
	dg_catalog: dg.Shape_Catalog,
	meta:       []Shape_Meta,
	headers:    []Library_Header,
}

Load_Result :: struct {
	status:    Load_Status,
	allocator: mem.Allocator,
	// Owned independent snapshot on success. Zero on failure.
	catalog:   Catalog,
	// Number of shapes in the incoming input (replacements included). Zero on failure.
	count:     int,
	error:     Load_Error,
}

// Releases the active payload with its recorded allocator and zeroes the result. Safe on a zero
// result, after failure and when repeated.
load_result_destroy :: proc(out: ^Load_Result) {
	if out == nil {return}
	catalog_destroy(&out.catalog)
	if len(out.error.text) > 0 {
		mem.free_bytes(out.error.text, out.allocator)
	}
	out^ = Load_Result{}
}

catalog_destroy :: proc(c: ^Catalog) {
	if c == nil {return}
	edit.region_free(&c.region)
	c^ = Catalog{}
}
