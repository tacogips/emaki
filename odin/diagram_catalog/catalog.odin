// catalog.odin: read access (view, lookup, counts, filtered ordered listing) and the embedded
// built-in library.
//
// All returned pointers and strings borrow from the Catalog and stay valid until it is destroyed.
// Callers keep the owning Load_Result alive through iteration, geometry evaluation and scene use.
package emaki_diagram_catalog

import dg "../diagram"
import "core:mem"

// The embedded flowchart library, unchanged.
BUILTIN_FLOWCHART_JSONL :: #load("assets/flowchart.shapes.jsonl", string)

// Loads the embedded library through the same loader as any user library. A bad asset reports
// like any other load. Apply user libraries in later load_jsonl calls with this as `base`.
load_builtin :: proc(out: ^Load_Result, allocator: mem.Allocator) -> bool {
	return load_jsonl(nil, BUILTIN_FLOWCHART_JSONL, out, allocator)
}

// The embedded dg catalog for dg.evaluate_shape and diagram_edit/diagram_view. Never nil for a
// non-nil owner (an empty catalog has no shapes). Geometry lookup is dg.catalog_get.
view :: proc(c: ^Catalog) -> ^dg.Shape_Catalog {
	if c == nil {return nil}
	return &c.dg_catalog
}

// Shapes only; headers do not count.
catalog_len :: proc(c: ^Catalog) -> int {
	if c == nil {return 0}
	return len(c.dg_catalog.shapes)
}

catalog_is_empty :: proc(c: ^Catalog) -> bool {
	return catalog_len(c) == 0
}

// Exact ID lookup by binary search over the ID-sorted shapes.
find_index :: proc(c: ^Catalog, id: string) -> (int, bool) {
	if c == nil {return 0, false}
	shapes := c.dg_catalog.shapes
	lo := 0
	hi := len(shapes)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if shapes[mid].id < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(shapes) && shapes[lo].id == id {return lo, true}
	return 0, false
}

get :: proc(c: ^Catalog, id: string) -> ^dg.Shape_Def {
	i, ok := find_index(c, id)
	if !ok {return nil}
	return &c.dg_catalog.shapes[i]
}

get_meta :: proc(c: ^Catalog, id: string) -> ^Shape_Meta {
	i, ok := find_index(c, id)
	if !ok {return nil}
	return &c.meta[i]
}

// Nonallocating iterator over shapes in ascending ID order. Absent filters match everything; a
// present empty string is a real filter value.
List_Iter :: struct {
	catalog:   ^Catalog,
	namespace: Maybe(string),
	category:  Maybe(string),
	next:      int,
}

list :: proc(c: ^Catalog, namespace: Maybe(string) = nil, category: Maybe(string) = nil) -> List_Iter {
	return List_Iter{catalog = c, namespace = namespace, category = category}
}

// Id has a slash and the text before the first slash equals ns.
id_in_namespace :: proc(id, ns: string) -> bool {
	for i in 0 ..< len(id) {
		if id[i] == '/' {return id[:i] == ns}
	}
	return false
}

list_next :: proc(it: ^List_Iter) -> (def: ^dg.Shape_Def, meta: ^Shape_Meta, ok: bool) {
	c := it.catalog
	if c == nil {return nil, nil, false}
	for it.next < len(c.dg_catalog.shapes) {
		i := it.next
		it.next += 1
		d := &c.dg_catalog.shapes[i]
		m := &c.meta[i]
		if ns, has := it.namespace.?; has && !id_in_namespace(d.id, ns) {continue}
		if cat, has := it.category.?; has {
			have, present := m.category.?
			if !present || have != cat {continue}
		}
		return d, m, true
	}
	return nil, nil, false
}
