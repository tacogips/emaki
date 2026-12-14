// load.odin: JSONL loading, validation, merge and snapshot (shape.rs ShapeCatalog::load_jsonl_str
// and validate_shape).
//
// A load is a fold over physical lines into private scratch (headers plus one validated shape per
// distinct incoming ID) followed by a single commit that deep-copies the merged result into a
// fresh region. A failure anywhere releases scratch and leaves the base untouched.
package emaki_diagram_catalog

import dg "../diagram"
import edit "../diagram_edit"
import "core:math"
import "core:mem"
import "core:unicode/utf8"

Staged :: struct {
	def:  dg.Shape_Def,
	meta: Shape_Meta,
}

// Unicode White_Space (Rust char::is_whitespace).
@(private = "file")
is_white_space :: proc(r: rune) -> bool {
	switch r {
	case 0x09 ..= 0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
		return true
	}
	return false
}

@(private = "file")
is_blank_line :: proc(line: string) -> bool {
	i := 0
	for i < len(line) {
		r, w := utf8.decode_rune_in_string(line[i:])
		if !is_white_space(r) {return false}
		i += w
	}
	return true
}

// Loads UTF-8 JSONL `text` on top of the optional immutable `base` and writes a complete
// independent snapshot to the fresh zeroed `out`. `base` and `text` are borrowed for the call
// only. `out` must stay at a stable address while it or anything borrowed from it is in use and
// `allocator` must outlive it. Returns true on success; on failure `out` holds only a diagnostic.
load_jsonl :: proc(base: ^Catalog, text: string, out: ^Load_Result, allocator: mem.Allocator) -> bool {
	out^ = Load_Result {
		allocator = allocator,
	}
	if base != nil && base == &out.catalog {
		out.status = .Invalid_Argument
		out.error = Load_Error {
			status  = .Invalid_Argument,
			message = "base aliases the result",
		}
		return false
	}
	c := Ctx {
		alloc = allocator,
	}
	edit.region_init(&c.scratch, allocator)
	defer edit.region_free(&c.scratch)

	// Every growable array is bound to the scratch region before first use, so no append can
	// fall back to context.allocator.
	headers: [dynamic]Library_Header
	staged: [dynamic]Staged
	order: [dynamic]int // indices into staged, ID ascending
	headers.allocator = scratch_allocator(&c)
	staged.allocator = scratch_allocator(&c)
	order.allocator = scratch_allocator(&c)
	c.names.items.allocator = scratch_allocator(&c)
	c.ports.items.allocator = scratch_allocator(&c)

	if !process_text(&c, text, &headers, &staged, &order) {
		return finish_failure(&c, out)
	}
	if !commit(&c, base, headers[:], staged[:], order[:], out) {
		return finish_failure(&c, out)
	}
	out.status = .Ok
	out.count = len(order)
	return true
}

@(private = "file")
finish_failure :: proc(c: ^Ctx, out: ^Load_Result) -> bool {
	catalog_destroy(&out.catalog)
	out.count = 0
	out.error = c.err
	out.status = c.err.status
	return false
}

@(private = "file")
process_text :: proc(
	c: ^Ctx,
	text: string,
	headers: ^[dynamic]Library_Header,
	staged: ^[dynamic]Staged,
	order: ^[dynamic]int,
) -> bool {
	if !utf8.valid_string(text) {
		fail(c, .Syntax, "", 0, "input is not valid UTF-8")
		return false
	}
	pos := 0
	line_no := 0
	for pos < len(text) {
		line_no += 1
		c.line = line_no
		end := pos
		for end < len(text) && text[end] != '\n' {
			end += 1
		}
		line := text[pos:end]
		if end < len(text) && len(line) > 0 && line[len(line) - 1] == '\r' {
			line = line[:len(line) - 1] // CRLF only; a lone final CR stays
		}
		pos = end + 1
		if is_blank_line(line) {continue}
		if !process_line(c, line, headers, staged, order) {return false}
	}
	c.line = 0
	return true
}

@(private = "file")
process_line :: proc(
	c: ^Ctx,
	line: string,
	headers: ^[dynamic]Library_Header,
	staged: ^[dynamic]Staged,
	order: ^[dynamic]int,
) -> bool {
	root: Jvalue
	if !parse_json_line(c, line, &root) {return false}
	if root.kind != .Object {
		fail(c, .Record, "", 0, "expected object")
		return false
	}
	// Remove the record kind `k` (an object's last occurrence already won).
	kind := ""
	kind_ok := false
	for i in 0 ..< len(root.members) {
		if root.members[i].key == "k" {
			if root.members[i].value.kind == .String {
				kind = root.members[i].value.s
				kind_ok = true
			}
			copy(root.members[i:], root.members[i + 1:])
			root.members = root.members[:len(root.members) - 1]
			break
		}
	}
	if !kind_ok {
		fail(c, .Record, "k", 0, "missing record kind")
		return false
	}
	switch kind {
	case "lib":
		h, ok := dec_header(c, &root)
		if !ok {return false}
		if _, err := append(headers, h); err != nil {
			fail_alloc(c)
			return false
		}
	case "shape":
		raw, ok := dec_shape(c, &root)
		if !ok {return false}
		if !validate_shape(c, &raw) {return false}
		return stage_shape(c, &raw, staged, order)
	case:
		fail(c, .Record, "k", 0, "unknown record kind ", kind)
		return false
	}
	return true
}

@(private = "file")
stage_shape :: proc(c: ^Ctx, raw: ^Raw_Shape, staged: ^[dynamic]Staged, order: ^[dynamic]int) -> bool {
	id := raw.def.id
	sv := staged^
	ov := order^
	lo := 0
	hi := len(ov)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if sv[ov[mid]].def.id < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(ov) && sv[ov[lo]].def.id == id {
		fail(c, .Validation, "id", 0, "duplicate shape id ", id)
		return false
	}
	idx := len(sv)
	if _, err := append(staged, Staged{def = raw.def, meta = raw.meta}); err != nil {
		fail_alloc(c)
		return false
	}
	if _, err := append(order, 0); err != nil {
		_ = pop(staged)
		fail_alloc(c)
		return false
	}
	ov = order^
	copy(ov[lo + 1:], ov[lo:len(ov) - 1])
	ov[lo] = idx
	return true
}

// validate_shape (shape.rs) in baseline order, then lowering of guides to typed operators.
@(private = "file")
validate_shape :: proc(c: ^Ctx, raw: ^Raw_Shape) -> bool {
	def := &raw.def
	for v in def.default_size {
		if math.is_nan(v) || math.is_inf(v) || v <= 0 {
			fail(c, .Validation, "defaultSize", 0, "size must be positive and finite")
			return false
		}
	}
	if len(def.path_lst) == 0 {
		fail(c, .Validation, "pathLst", 0, "path list is empty")
		return false
	}
	clear(&c.ports.items)
	for p in def.ports {
		inserted, ok := name_set_insert(&c.ports, p.id)
		if !ok {
			fail_alloc(c)
			return false
		}
		if !inserted {
			fail(c, .Validation, "ports", 0, "duplicate port id ", p.id)
			return false
		}
	}
	clear(&c.names.items)
	adjust_names, names_ok := take_slice(&c.scratch, string, len(def.av_lst))
	if !names_ok {
		fail_alloc(c)
		return false
	}
	for a, i in def.av_lst {
		adjust_names[i] = a.name
	}
	fault, fault_name := validate_guides(&c.names, adjust_names, raw.guides)
	switch fault {
	case .None:
	case .Unknown_Op:
		fail(c, .Validation, "gdLst", 0, "unknown guide op ", fault_name)
		return false
	case .Unknown_Or_Forward_Reference:
		fail(c, .Validation, "gdLst", 0, "unknown or forward guide reference ", fault_name)
		return false
	case .Allocation:
		fail_alloc(c)
		return false
	}
	if name, bad := first_unknown_handle_ref(&c.names, def.ah_lst); bad {
		fail(c, .Validation, "ahLst", 0, "unknown guide reference ", name)
		return false
	}
	gd, gd_ok := take_slice(&c.scratch, dg.Guide_Def, len(raw.guides))
	if !gd_ok {
		fail_alloc(c)
		return false
	}
	for g, i in raw.guides {
		op, _ := parse_op(g.op)
		gd[i] = dg.Guide_Def {
			name = g.name,
			op   = op,
			args = g.args,
		}
	}
	def.gd_lst = gd
	return true
}

// Merges the sorted base with the sorted incoming shapes (incoming wins on equal IDs) into a
// fresh owned snapshot. Nothing is published unless every allocation succeeds.
@(private = "file")
commit :: proc(
	c: ^Ctx,
	base: ^Catalog,
	headers: []Library_Header,
	staged: []Staged,
	order: []int,
	out: ^Load_Result,
) -> bool {
	base_defs: []dg.Shape_Def
	base_meta: []Shape_Meta
	base_headers: []Library_Header
	if base != nil {
		base_defs = base.dg_catalog.shapes
		base_meta = base.meta
		base_headers = base.headers
	}
	nb := len(base_defs)
	ni := len(order)
	if nb < 0 || ni < 0 || nb > max(int) / 8 || ni > max(int) / 8 {
		fail(c, .Capacity, "", 0, "shape count exceeds capacity")
		return false
	}

	// Union cardinality.
	total := 0
	{
		i := 0
		j := 0
		for i < nb || j < ni {
			if i < nb && j < ni {
				a := base_defs[i].id
				b := staged[order[j]].def.id
				switch {
				case a < b:
					i += 1
				case b < a:
					j += 1
				case:
					i += 1
					j += 1
				}
			} else if i < nb {
				i += 1
			} else {
				j += 1
			}
			total += 1
		}
	}

	cat := &out.catalog
	edit.region_init(&cat.region, c.alloc)
	cat.allocator = c.alloc
	r := &cat.region

	shapes, shapes_ok := take_slice(r, dg.Shape_Def, total)
	meta, meta_ok := take_slice(r, Shape_Meta, total)
	nh := len(base_headers) + len(headers)
	hdrs, hdrs_ok := take_slice(r, Library_Header, nh)
	if !shapes_ok || !meta_ok || !hdrs_ok {
		return commit_failed(c, cat)
	}

	i := 0
	j := 0
	k := 0
	for i < nb || j < ni {
		from_base := false
		if i < nb && j < ni {
			a := base_defs[i].id
			b := staged[order[j]].def.id
			switch {
			case a < b:
				from_base = true
			case b < a:
				from_base = false
			case:
				i += 1 // replaced by the incoming entry
			}
		} else if i < nb {
			from_base = true
		}
		ok: bool
		if from_base {
			if shapes[k], ok = clone_def(r, base_defs[i]); !ok {return commit_failed(c, cat)}
			if meta[k], ok = clone_meta(r, base_meta[i]); !ok {return commit_failed(c, cat)}
			i += 1
		} else {
			entry := &staged[order[j]]
			if shapes[k], ok = clone_def(r, entry.def); !ok {return commit_failed(c, cat)}
			if meta[k], ok = clone_meta(r, entry.meta); !ok {return commit_failed(c, cat)}
			j += 1
		}
		k += 1
	}

	for h, n in base_headers {
		ok: bool
		if hdrs[n], ok = clone_header(r, h); !ok {return commit_failed(c, cat)}
	}
	for h, n in headers {
		ok: bool
		if hdrs[len(base_headers) + n], ok = clone_header(r, h); !ok {return commit_failed(c, cat)}
	}

	cat.dg_catalog = dg.Shape_Catalog {
		shapes = shapes,
	}
	cat.meta = meta
	cat.headers = hdrs
	return true
}

@(private = "file")
commit_failed :: proc(c: ^Ctx, cat: ^Catalog) -> bool {
	catalog_destroy(cat)
	fail_alloc(c)
	return false
}
