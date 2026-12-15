// merge.odin: union of already validated catalogs for watched shape libraries.
//
// load_jsonl lets a later input replace an earlier shape of the same ID. Watched library sets
// must instead reject a repeated ID across sources (including the builtin library) so adding a
// path can never silently replace a definition. This merge reuses parsed sources: it deep
// copies shapes, metadata and headers into one fresh independent snapshot and never re-parses
// text. Inputs are only read and always stay unchanged. load_jsonl is untouched.
package emaki_diagram_catalog

import dg "../diagram"
import edit "../diagram_edit"
import "core:mem"

MAX_MERGE_PARTS :: 32

Merge_Error :: struct {
	first, second: int, // ordinals of the two parts that define `id` (first < second)
	id:            string, // borrowed from part `first`
}

// Merges `parts` in order (headers keep part order, shapes end up sorted strictly ascending by
// ID bytes). A repeated ID fails with Load_Status.Validation and fills `err`. `out` must be a
// fresh result at a stable address. `allocator` must outlive it. Nothing is published on failure.
merge_catalogs :: proc(parts: []^Catalog, out: ^Load_Result, allocator: mem.Allocator, err: ^Merge_Error) -> bool {
	out^ = Load_Result {
		allocator = allocator,
	}
	err^ = Merge_Error{}
	if len(parts) == 0 || len(parts) > MAX_MERGE_PARTS {
		return merge_fail(out, .Capacity, "unsupported number of merge parts")
	}
	total := 0
	nh := 0
	for part in parts {
		if part == nil {return merge_fail(out, .Invalid_Argument, "nil merge part")}
		n := len(part.dg_catalog.shapes)
		if len(part.meta) != n {return merge_fail(out, .Invalid_Argument, "misaligned shape metadata")}
		if n < 0 || n > max(int) / 8 - total {return merge_fail(out, .Capacity, "shape count exceeds capacity")}
		total += n
		h := len(part.headers)
		if h < 0 || h > max(int) / 8 - nh {return merge_fail(out, .Capacity, "header count exceeds capacity")}
		nh += h
	}

	cat := &out.catalog
	edit.region_init(&cat.region, allocator)
	cat.allocator = allocator
	r := &cat.region
	shapes, shapes_ok := take_slice(r, dg.Shape_Def, total)
	meta, meta_ok := take_slice(r, Shape_Meta, total)
	hdrs, hdrs_ok := take_slice(r, Library_Header, nh)
	if !shapes_ok || !meta_ok || !hdrs_ok {
		return merge_fail(out, .Allocation, "out of memory")
	}

	cursor: [MAX_MERGE_PARTS]int
	for k in 0 ..< total {
		best := -1
		for p in 0 ..< len(parts) {
			list := parts[p].dg_catalog.shapes
			if cursor[p] >= len(list) {continue}
			if best < 0 {
				best = p
				continue
			}
			here := list[cursor[p]].id
			there := parts[best].dg_catalog.shapes[cursor[best]].id
			switch {
			case here == there:
				err^ = Merge_Error {
					first  = best,
					second = p,
					id     = there,
				}
				return merge_fail(out, .Validation, "duplicate shape id across sources")
			case here < there:
				best = p
			}
		}
		if best < 0 {return merge_fail(out, .Capacity, "inconsistent merge cursors")}
		ci := cursor[best]
		cursor[best] += 1
		ok: bool
		if shapes[k], ok = clone_def(r, parts[best].dg_catalog.shapes[ci]); !ok {
			return merge_fail(out, .Allocation, "out of memory")
		}
		if meta[k], ok = clone_meta(r, parts[best].meta[ci]); !ok {
			return merge_fail(out, .Allocation, "out of memory")
		}
	}
	hi := 0
	for part in parts {
		for header in part.headers {
			ok: bool
			if hdrs[hi], ok = clone_header(r, header); !ok {
				return merge_fail(out, .Allocation, "out of memory")
			}
			hi += 1
		}
	}
	cat.dg_catalog = dg.Shape_Catalog {
		shapes = shapes,
	}
	cat.meta = meta
	cat.headers = hdrs
	out.status = .Ok
	out.count = total
	return true
}

@(private = "file")
merge_fail :: proc(out: ^Load_Result, status: Load_Status, message: string) -> bool {
	catalog_destroy(&out.catalog)
	out.count = 0
	out.status = status
	out.error = Load_Error {
		status  = status,
		message = message,
	}
	return false
}
