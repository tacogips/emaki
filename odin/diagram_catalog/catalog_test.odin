// catalog_test.odin: native checks for load, merge, list, validation, wire typing and the
// embedded library. Allocator faults live in fault_test.odin, geometry in eval_test.odin and the
// editor/view clients in client_test.odin.
#+test
package emaki_diagram_catalog

import dg "../diagram"
import edit "../diagram_edit"
import "core:fmt"
import "core:strings"
import "core:mem"
import "core:testing"

// ---------------------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------------------

shape_with :: proc(id, name, size, extra: string) -> string {
	return strings.concatenate([]string{`{"k":"shape","v":1,"id":"`, id, `","name":"`, name, `","defaultSize":[`, size, `],"pathLst":[{"w":100,"h":100,"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"close"}]}]`, extra, `}`}, context.temp_allocator)
}

shape_row :: proc(extra: string) -> string {
	return shape_with("ns/a", "A", "10,20", extra)
}

lines2 :: proc(a_text, b_text: string) -> string {
	return fmt.tprintf("%s\n%s", a_text, b_text)
}

lines3 :: proc(a_text, b_text, c_text: string) -> string {
	return fmt.tprintf("%s\n%s\n%s", a_text, b_text, c_text)
}

// Loads `text` expecting success with `count` incoming shapes.
expect_ok :: proc(t: ^testing.T, base: ^Catalog, text: string, res: ^Load_Result, count: int, loc := #caller_location) -> bool {
	ok := load_jsonl(base, text, res, context.allocator)
	testing.expect(t, ok, "load must succeed", loc = loc)
	testing.expect_value(t, res.status, Load_Status.Ok, loc)
	testing.expect_value(t, res.count, count, loc)
	return ok
}

// Loads `text` expecting failure with an exact diagnostic and no candidate.
expect_fail :: proc(t: ^testing.T, base: ^Catalog, text: string, line: int, field, message: string, loc := #caller_location) {
	res: Load_Result
	ok := load_jsonl(base, text, &res, context.allocator)
	defer load_result_destroy(&res)
	testing.expect(t, !ok, "load must fail", loc = loc)
	testing.expect_value(t, res.error.line, line, loc)
	testing.expect_value(t, res.error.field, field, loc)
	testing.expect_value(t, res.error.message, message, loc)
	testing.expect_value(t, res.count, 0, loc)
	testing.expect_value(t, len(res.catalog.dg_catalog.shapes), 0, loc)
	testing.expect_value(t, len(res.catalog.headers), 0, loc)
}

expect_status :: proc(t: ^testing.T, text: string, status: Load_Status, loc := #caller_location) {
	res: Load_Result
	ok := load_jsonl(nil, text, &res, context.allocator)
	defer load_result_destroy(&res)
	testing.expect(t, !ok, "load must fail", loc = loc)
	testing.expect_value(t, res.status, status, loc)
}

// ---------------------------------------------------------------------------------------
// Embedded library
// ---------------------------------------------------------------------------------------

BUILTIN_IDS := [11]string {
	"flowchart/arrow",
	"flowchart/cloud",
	"flowchart/cylinder",
	"flowchart/diamond",
	"flowchart/document",
	"flowchart/ellipse",
	"flowchart/hexagon",
	"flowchart/parallelogram",
	"flowchart/rect",
	"flowchart/rounded-rect",
	"flowchart/triangle",
}

@(test)
builtin_library_contents :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	res: Load_Result
	ok := load_builtin(&res, mem.tracking_allocator(&track))
	testing.expect(t, ok, "builtin loads")
	testing.expect_value(t, res.status, Load_Status.Ok)
	testing.expect_value(t, res.count, 11)
	cat := &res.catalog
	testing.expect_value(t, catalog_len(cat), 11)
	testing.expect(t, !catalog_is_empty(cat), "not empty")
	testing.expect_value(t, len(cat.headers), 1)
	testing.expect_value(t, cat.headers[0].v, u32(1))
	testing.expect_value(t, cat.headers[0].namespace, "flowchart")
	nm, has_name := cat.headers[0].name.?
	testing.expect(t, has_name, "header name present")
	testing.expect_value(t, nm, "Basic Flowchart")
	lic, has_lic := cat.headers[0].license.?
	testing.expect(t, has_lic, "header license present")
	testing.expect_value(t, lic, "MIT")

	for id, i in BUILTIN_IDS {
		testing.expect_value(t, cat.dg_catalog.shapes[i].id, id)
		def := get(cat, id)
		testing.expect(t, def != nil, "lookup")
		testing.expect(t, def == dg.catalog_get(view(cat), id), "view lookup agrees")
		meta := get_meta(cat, id)
		testing.expect(t, meta != nil, "meta lookup")
		cat_name, has_cat := meta.category.?
		testing.expect(t, has_cat, "category present")
		testing.expect_value(t, cat_name, "flowchart")
		testing.expect_value(t, meta.version, u32(1))
		_, has_style := meta.style_defaults.?
		testing.expect(t, has_style, "full style defaults kept")
		_, has_dg_style := def.style_defaults.?
		testing.expect(t, has_dg_style, "dg style presence kept")
		testing.expect(t, len(def.path_lst) > 0, "paths")
		testing.expect_value(t, len(meta.paths), len(def.path_lst))
		testing.expect_value(t, len(meta.ports), len(def.ports))
	}
	testing.expect(t, get(cat, "flowchart/nope") == nil, "absent id")
	testing.expect(t, get(cat, "") == nil, "empty id")

	rect := get(cat, "flowchart/rect")
	testing.expect_value(t, rect.default_size, [2]f64{160, 100})
	testing.expect_value(t, len(rect.ports), 4)
	style := get_meta(cat, "flowchart/rect").style_defaults.?
	fill, _ := style.fill.?
	testing.expect_value(t, fill, "#ffffff")
	stroke, _ := style.stroke.?
	testing.expect_value(t, stroke, "#333333")
	sw, _ := style.stroke_width.?
	testing.expect_value(t, sw, 1.5)
	dg_style, _ := rect.style_defaults.?
	dg_sw, _ := dg_style.stroke_width.?
	testing.expect_value(t, dg_sw, 1.5)

	it := list(cat)
	n := 0
	for {
		def, _, more := list_next(&it)
		if !more {break}
		testing.expect_value(t, def.id, BUILTIN_IDS[n])
		n += 1
	}
	testing.expect_value(t, n, 11)

	load_result_destroy(&res)
	load_result_destroy(&res) // repeated cleanup is safe
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
builtin_equals_direct_load :: proc(t: ^testing.T) {
	via_builtin: Load_Result
	direct: Load_Result
	testing.expect(t, load_builtin(&via_builtin, context.allocator), "builtin")
	defer load_result_destroy(&via_builtin)
	testing.expect(t, load_jsonl(nil, BUILTIN_FLOWCHART_JSONL, &direct, context.allocator), "direct")
	defer load_result_destroy(&direct)
	a := &via_builtin.catalog
	b := &direct.catalog
	testing.expect_value(t, catalog_len(a), catalog_len(b))
	testing.expect_value(t, len(a.headers), len(b.headers))
	for i in 0 ..< catalog_len(a) {
		da := a.dg_catalog.shapes[i]
		db := b.dg_catalog.shapes[i]
		testing.expect_value(t, da.id, db.id)
		testing.expect_value(t, da.default_size, db.default_size)
		testing.expect_value(t, len(da.gd_lst), len(db.gd_lst))
		testing.expect_value(t, len(da.ports), len(db.ports))
		testing.expect_value(t, len(da.path_lst[0].cmds), len(db.path_lst[0].cmds))
		testing.expect_value(t, a.meta[i].name, b.meta[i].name)
	}
}

// ---------------------------------------------------------------------------------------
// Merge, ownership and atomicity
// ---------------------------------------------------------------------------------------

@(test)
empty_and_header_only_loads :: proc(t: ^testing.T) {
	res: Load_Result
	testing.expect(t, expect_ok(t, nil, "", &res, 0), "empty")
	testing.expect_value(t, catalog_len(&res.catalog), 0)
	testing.expect(t, catalog_is_empty(&res.catalog), "is_empty")
	testing.expect(t, view(&res.catalog) != nil, "empty view is not nil")
	testing.expect_value(t, len(view(&res.catalog).shapes), 0)
	load_result_destroy(&res)

	hdr := `{"k":"lib","v":1,"namespace":"n","name":"N","x":[1]}`
	testing.expect(t, expect_ok(t, nil, hdr, &res, 0), "header only")
	testing.expect_value(t, catalog_len(&res.catalog), 0)
	testing.expect_value(t, len(res.catalog.headers), 1)
	testing.expect_value(t, len(res.catalog.headers[0].extra), 1)
	testing.expect_value(t, res.catalog.headers[0].extra[0].key, "x")
	testing.expect_value(t, string(res.catalog.headers[0].extra[0].value.bytes), "[1]")
	load_result_destroy(&res)

	// Interleaved and repeated headers keep encounter order, including duplicates.
	text := lines3(
		`{"k":"lib","v":1,"namespace":"a"}`,
		shape_with("a/x", "X", "1,1", ""),
		`{"k":"lib","v":2,"namespace":"a","license":""}`,
	)
	testing.expect(t, expect_ok(t, nil, text, &res, 1), "interleaved")
	testing.expect_value(t, len(res.catalog.headers), 2)
	testing.expect_value(t, res.catalog.headers[0].v, u32(1))
	testing.expect_value(t, res.catalog.headers[1].v, u32(2))
	lic, has := res.catalog.headers[1].license.?
	testing.expect(t, has, "empty license is present")
	testing.expect_value(t, lic, "")
	load_result_destroy(&res)
}

@(test)
override_merge_and_old_snapshot :: proc(t: ^testing.T) {
	base: Load_Result
	testing.expect(t, load_builtin(&base, context.allocator), "builtin")
	defer load_result_destroy(&base)
	old_rect := get(&base.catalog, "flowchart/rect")
	testing.expect_value(t, old_rect.default_size, [2]f64{160, 100})

	user := lines3(
		`{"k":"lib","v":1,"namespace":"flowchart","name":"Override"}`,
		`{"k":"shape","v":3,"id":"flowchart/rect","name":"Rect 2","defaultSize":[50,60],"ports":[{"id":"only","x":1,"y":2}],"pathLst":[{"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"lnTo","x":"w","y":"h"}],"fill":"none","stroke":false}]}`,
		shape_with("my/new", "New", "7,8", `,"category":"mine"`),
	)
	cand: Load_Result
	testing.expect(t, expect_ok(t, &base.catalog, user, &cand, 2), "override")
	defer load_result_destroy(&cand)
	cat := &cand.catalog
	testing.expect_value(t, catalog_len(cat), 12)
	testing.expect_value(t, len(cat.headers), 2)
	testing.expect_value(t, cat.headers[0].namespace, "flowchart")
	nm0, _ := cat.headers[0].name.?
	testing.expect_value(t, nm0, "Basic Flowchart")
	nm1, _ := cat.headers[1].name.?
	testing.expect_value(t, nm1, "Override")

	rect := get(cat, "flowchart/rect")
	meta := get_meta(cat, "flowchart/rect")
	testing.expect_value(t, rect.default_size, [2]f64{50, 60})
	testing.expect_value(t, meta.name, "Rect 2")
	testing.expect_value(t, meta.version, u32(3))
	_, has_cat := meta.category.?
	testing.expect(t, !has_cat, "category cleared")
	_, has_style := meta.style_defaults.?
	testing.expect(t, !has_style, "style cleared")
	_, has_dg_style := rect.style_defaults.?
	testing.expect(t, !has_dg_style, "dg style cleared")
	testing.expect_value(t, len(rect.ports), 1)
	testing.expect_value(t, rect.ports[0].id, "only")
	testing.expect_value(t, len(rect.gd_lst), 0)
	_, has_text := rect.text_rect.?
	testing.expect(t, !has_text, "text rect cleared")
	testing.expect_value(t, rect.path_lst[0].fill, dg.Path_Fill.None)
	testing.expect(t, rect.path_lst[0].no_stroke, "stroke false")
	testing.expect_value(t, len(rect.path_lst[0].cmds), 2)
	testing.expect_value(t, get_meta(cat, "my/new").category.? or_else "", "mine")

	// Unchanged siblings equal the base entries, in separate storage.
	for id in BUILTIN_IDS {
		if id == "flowchart/rect" {continue}
		a := get(&base.catalog, id)
		b := get(cat, id)
		testing.expect(t, a != b, "separate storage")
		testing.expect_value(t, a.id, b.id)
		testing.expect_value(t, a.default_size, b.default_size)
		testing.expect_value(t, len(a.ports), len(b.ports))
		testing.expect(t, raw_data(a.id) != raw_data(b.id), "copied id bytes")
	}
	// The base is untouched.
	testing.expect_value(t, catalog_len(&base.catalog), 11)
	testing.expect_value(t, get(&base.catalog, "flowchart/rect").default_size, [2]f64{160, 100})
	testing.expect_value(t, len(base.catalog.headers), 1)

	// Another override on top of the candidate.
	again := shape_with("flowchart/rect", "Rect 3", "9,9", "")
	second: Load_Result
	testing.expect(t, expect_ok(t, cat, again, &second, 1), "second override")
	defer load_result_destroy(&second)
	testing.expect_value(t, catalog_len(&second.catalog), 12)
	testing.expect_value(t, get_meta(&second.catalog, "flowchart/rect").name, "Rect 3")
	testing.expect_value(t, get_meta(cat, "flowchart/rect").name, "Rect 2")
	testing.expect_value(t, len(second.catalog.headers), 2)
}

@(test)
failed_load_keeps_base :: proc(t: ^testing.T) {
	base: Load_Result
	testing.expect(t, load_builtin(&base, context.allocator), "builtin")
	defer load_result_destroy(&base)
	text := lines3(
		shape_with("flowchart/rect", "Replaced", "1,1", ""),
		`{"k":"lib","v":1,"namespace":"late"}`,
		`{"k":"shape","v":1,`,
	)
	res: Load_Result
	ok := load_jsonl(&base.catalog, text, &res, context.allocator)
	defer load_result_destroy(&res)
	testing.expect(t, !ok, "late malformed row fails")
	testing.expect_value(t, res.status, Load_Status.Syntax)
	testing.expect_value(t, res.error.line, 3)
	testing.expect_value(t, res.count, 0)
	testing.expect_value(t, catalog_len(&res.catalog), 0)
	testing.expect_value(t, catalog_len(&base.catalog), 11)
	testing.expect_value(t, get(&base.catalog, "flowchart/rect").default_size, [2]f64{160, 100})
	testing.expect_value(t, len(base.catalog.headers), 1)
}

@(test)
result_and_base_lifetimes :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)

	base: Load_Result
	testing.expect(t, load_builtin(&base, a), "builtin")
	// Mutable source bytes that are overwritten right after the load.
	src := fmt.tprintf("%s", shape_with("u/x", "Name", "3,4", `,"extra":{"b":[true],"a":"é"}`))
	buf := make([]u8, len(src), a)
	copy(buf, src)
	cand: Load_Result
	testing.expect(t, load_jsonl(&base.catalog, string(buf), &cand, a), "load")
	for i in 0 ..< len(buf) {
		buf[i] = 'X'
	}
	delete(buf, a)
	load_result_destroy(&base) // release the base before using the candidate
	testing.expect_value(t, catalog_len(&cand.catalog), 12)
	meta := get_meta(&cand.catalog, "u/x")
	testing.expect_value(t, meta.name, "Name")
	testing.expect_value(t, len(meta.extra), 1)
	testing.expect_value(t, meta.extra[0].key, "extra")
	testing.expect_value(t, string(meta.extra[0].value.bytes), `{"a":"é","b":[true]}`)
	testing.expect(t, get(&cand.catalog, "flowchart/rect") != nil, "base entries survive")
	load_result_destroy(&cand)

	// A diagnostic stays valid after the input is destroyed.
	bad := make([]u8, 20, a)
	copy(bad, `{"k":"nope","v":1}`)
	res: Load_Result
	testing.expect(t, !load_jsonl(nil, string(bad[:18]), &res, a), "unknown kind")
	for i in 0 ..< len(bad) {
		bad[i] = 'Z'
	}
	delete(bad, a)
	testing.expect_value(t, res.error.message, "unknown record kind nope")
	load_result_destroy(&res)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
aliasing_is_rejected :: proc(t: ^testing.T) {
	res: Load_Result
	testing.expect(t, expect_ok(t, nil, "", &res, 0), "empty")
	defer load_result_destroy(&res)
	again: Load_Result
	// A base that is the (zeroed) result being filled is an argument error.
	ok := load_jsonl(&again.catalog, "", &again, context.allocator)
	testing.expect(t, !ok, "alias rejected")
	testing.expect_value(t, again.status, Load_Status.Invalid_Argument)
	load_result_destroy(&again)
}

// ---------------------------------------------------------------------------------------
// List and lookup
// ---------------------------------------------------------------------------------------

@(test)
list_filters_and_order :: proc(t: ^testing.T) {
	rows := [8]string {
		shape_with("z/q", "ZQ", "1,1", ""),
		shape_with("plain", "P", "1,1", ""),
		shape_with("a/y", "AY", "1,1", `,"category":""`),
		shape_with("/lead", "L", "1,1", ""),
		shape_with("a/x", "AX", "1,1", `,"category":"c1"`),
		shape_with("a/b/c", "ABC", "1,1", ""),
		shape_with("ä/q", "AUML", "1,1", ""),
		shape_with("b/z", "BZ", "1,1", `,"category":"c1"`),
	}
	text := fmt.tprintf("%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s", rows[0], rows[1], rows[2], rows[3], rows[4], rows[5], rows[6], rows[7])
	res: Load_Result
	testing.expect(t, expect_ok(t, nil, text, &res, 8), "load")
	defer load_result_destroy(&res)
	cat := &res.catalog
	all := [8]string{"/lead", "a/b/c", "a/x", "a/y", "b/z", "plain", "z/q", "ä/q"}
	for id, i in all {
		testing.expect_value(t, cat.dg_catalog.shapes[i].id, id)
	}

	collect :: proc(cat: ^Catalog, ns, category: Maybe(string), out: ^[16]string) -> int {
		it := list(cat, ns, category)
		n := 0
		for {
			def, _, more := list_next(&it)
			if !more {break}
			out[n] = def.id
			n += 1
		}
		return n
	}
	got: [16]string
	testing.expect_value(t, collect(cat, nil, nil, &got), 8)
	// Namespace: slash required, exact before the first slash.
	testing.expect_value(t, collect(cat, "a", nil, &got), 3)
	testing.expect_value(t, got[0], "a/b/c")
	testing.expect_value(t, got[2], "a/y")
	testing.expect_value(t, collect(cat, "", nil, &got), 1) // present empty: only "/lead"
	testing.expect_value(t, got[0], "/lead")
	testing.expect_value(t, collect(cat, "plain", nil, &got), 0) // slashless IDs never match
	testing.expect_value(t, collect(cat, "a/b", nil, &got), 0)
	testing.expect_value(t, collect(cat, "ä", nil, &got), 1)
	// Category: present and equal; present empty is a real value.
	testing.expect_value(t, collect(cat, nil, "c1", &got), 2)
	testing.expect_value(t, got[0], "a/x")
	testing.expect_value(t, got[1], "b/z")
	testing.expect_value(t, collect(cat, nil, "", &got), 1)
	testing.expect_value(t, got[0], "a/y")
	testing.expect_value(t, collect(cat, nil, "nope", &got), 0)
	// AND of both.
	testing.expect_value(t, collect(cat, "a", "c1", &got), 1)
	testing.expect_value(t, got[0], "a/x")
	testing.expect_value(t, collect(cat, "b", "", &got), 0)
	// A nil catalog is empty.
	nil_it := list(nil)
	_, _, nil_more := list_next(&nil_it)
	testing.expect(t, !nil_more, "nil catalog lists nothing")
	testing.expect_value(t, catalog_len(nil), 0)
	testing.expect(t, view(nil) == nil, "nil view")
}

// ---------------------------------------------------------------------------------------
// Baseline errors (shape.rs tests) and ordering of checks
// ---------------------------------------------------------------------------------------

GOOD_EXTRA :: `, "avLst":[{"name":"adj","val":10}],"gdLst":[{"name":"x","op":"val","args":["adj"]}],"ahLst":[{"kind":"xy","gdRefX":"adj","x":"x","y":0}],"ports":[{"id":"p","x":"x","y":0,"span":{"x1":0,"y1":0,"x2":"w","y2":0}},{"id":"q","x":0,"y":0}],"textRect":{"l":0,"t":0,"r":"w","b":"h"}`

@(test)
shape_load_and_atomic_error :: proc(t: ^testing.T) {
	good := shape_row(GOOD_EXTRA)
	res: Load_Result
	testing.expect(t, expect_ok(t, nil, good, &res, 1), "valid shape")
	defer load_result_destroy(&res)
	def := get(&res.catalog, "ns/a")
	testing.expect(t, def != nil, "shape exists")
	testing.expect_value(t, len(def.ah_lst), 1)
	testing.expect(t, def.ports[0].span != nil, "span present")
	testing.expect(t, def.ports[1].span == nil, "span absent")
	testing.expect_value(t, len(def.gd_lst), 1)
	testing.expect_value(t, def.gd_lst[0].op, dg.Guide_Op.Val)

	bad := shape_row(`, "gdLst":[{"name":"x","op":"val","args":["later"]}]`)
	expect_fail(t, &res.catalog, bad, 1, "gdLst", "unknown or forward guide reference later")
	testing.expect_value(t, catalog_len(&res.catalog), 1)
	expect_fail(t, nil, lines2(good, good), 2, "id", "duplicate shape id ns/a")
}

@(test)
polar_handle_and_guide_validation :: proc(t: ^testing.T) {
	good := shape_row(
		`, "avLst":[{"name":"radius","val":100},{"name":"angle","val":0}],"ahLst":[{"kind":"polar","gdRefR":"radius","gdRefAng":"angle","cx":"hc","cy":"vc","r":"radius","ang":"angle"}]`,
	)
	res: Load_Result
	testing.expect(t, expect_ok(t, nil, good, &res, 1), "polar")
	handle := get(&res.catalog, "ns/a").ah_lst[0]
	polar, is_polar := handle.(dg.Polar_Handle)
	testing.expect(t, is_polar, "polar handle")
	testing.expect_value(t, polar.r.name, "radius")
	testing.expect_value(t, polar.ang.name, "angle")
	ref_r, _ := polar.gd_ref_r.?
	testing.expect_value(t, ref_r, "radius")
	load_result_destroy(&res)

	bad_r := shape_row(
		`, "avLst":[{"name":"radius","val":100},{"name":"angle","val":0}],"ahLst":[{"kind":"polar","cx":"hc","cy":"vc","r":"missing","ang":"angle"}]`,
	)
	expect_fail(t, nil, bad_r, 1, "ahLst", "unknown guide reference missing")
	bad_a := shape_row(`, "ahLst":[{"kind":"polar","cx":"hc","cy":"vc","r":0,"ang":"missing"}]`)
	expect_fail(t, nil, bad_a, 1, "ahLst", "unknown guide reference missing")
	// Optional bounds are checked in order x,y,minX,maxX,minY,maxY.
	bad_min := shape_row(`, "ahLst":[{"kind":"xy","x":"w","y":"h","maxX":"nope1","minY":"nope2"}]`)
	expect_fail(t, nil, bad_min, 1, "ahLst", "unknown guide reference nope1")
	// gdRef strings are not checked.
	free_ref := shape_row(`, "ahLst":[{"kind":"xy","gdRefX":"nothing","x":"w","y":"h"}]`)
	testing.expect(t, expect_ok(t, nil, free_ref, &res, 1), "gdRef unchecked")
	load_result_destroy(&res)
}

@(test)
shape_rejects_invalid_fields :: proc(t: ^testing.T) {
	expect_fail(t, nil, shape_row(`, "gdLst":[{"name":"x","op":"bad","args":[]}]`), 1, "gdLst", "unknown guide op bad")
	expect_fail(
		t,
		nil,
		shape_row(`, "ports":[{"id":"p","x":0,"y":0},{"id":"p","x":0,"y":0}]`),
		1,
		"ports",
		"duplicate port id p",
	)
	expect_fail(
		t,
		nil,
		`{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"pathLst":[]}`,
		1,
		"pathLst",
		"path list is empty",
	)
	expect_fail(t, nil, shape_with("a", "A", "0,1", ""), 1, "defaultSize", "size must be positive and finite")
	expect_fail(t, nil, shape_with("a", "A", "1,-2.5", ""), 1, "defaultSize", "size must be positive and finite")
	// Several defects: the first check in baseline order wins.
	multi := `{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[0,1],"pathLst":[],"ports":[{"id":"p","x":0,"y":0},{"id":"p","x":0,"y":0}],"gdLst":[{"name":"g","op":"zz","args":[]}]}`
	expect_fail(t, nil, multi, 1, "defaultSize", "size must be positive and finite")
	empty_and_ports := `{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"pathLst":[],"ports":[{"id":"p","x":0,"y":0},{"id":"p","x":0,"y":0}]}`
	expect_fail(t, nil, empty_and_ports, 1, "pathLst", "path list is empty")
	// Schema errors precede semantic ones even in a later field.
	schema_first := `{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[0,1],"pathLst":[{"cmds":[{"op":"zz"}]}]}`
	expect_fail(
		t,
		nil,
		schema_first,
		1,
		"",
		"unknown variant `zz`, expected one of `moveTo`, `lnTo`, `arcTo`, `quadBezTo`, `cubicBezTo`, `close`",
	)
	// Empty cmds, repeated slot IDs and shadowing are permitted.
	lenient := `{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"avLst":[{"name":"w","val":1},{"name":"w","val":2}],"gdLst":[{"name":"w","op":"val","args":["w"]},{"name":"w","op":"val","args":["w"]}],"labelSlots":[{"id":"s","rect":{"l":0,"t":0,"r":1,"b":1}},{"id":"s","rect":{"l":0,"t":0,"r":1,"b":1}}],"pathLst":[{"cmds":[]}]}`
	res: Load_Result
	testing.expect(t, expect_ok(t, nil, lenient, &res, 1), "lenient shape")
	load_result_destroy(&res)
}

@(test)
duplicate_ordering_and_row_errors :: proc(t: ^testing.T) {
	good := shape_with("d/x", "X", "1,1", "")
	invalid_dup := shape_with("d/x", "Y", "0,1", "")
	// An invalid duplicate reports its own validation error, not the duplicate ID.
	expect_fail(t, nil, lines2(good, invalid_dup), 2, "defaultSize", "size must be positive and finite")
	// A valid duplicate after a header still fails at its line.
	text := lines3(good, `{"k":"lib","v":1,"namespace":"d"}`, good)
	expect_fail(t, nil, text, 3, "id", "duplicate shape id d/x")
	// Blank Unicode lines are skipped but still counted.
	spaced := fmt.tprintf("%s\n　 \t\n \n%s", good, `{"k":"shape"`)
	expect_fail(t, nil, spaced, 4, "", "EOF while parsing an object at line 1 column 12")

	expect_fail(t, nil, `[1]`, 1, "", "expected object")
	expect_fail(t, nil, `5`, 1, "", "expected object")
	expect_fail(t, nil, `"s"`, 1, "", "expected object")
	expect_fail(t, nil, `null`, 1, "", "expected object")
	expect_fail(t, nil, `{"id":"a"}`, 1, "k", "missing record kind")
	expect_fail(t, nil, `{"k":5}`, 1, "k", "missing record kind")
	expect_fail(t, nil, `{"k":null}`, 1, "k", "missing record kind")
	expect_fail(t, nil, `{"k":"x"}`, 1, "k", "unknown record kind x")
	expect_fail(t, nil, `{"k":""}`, 1, "k", "unknown record kind ")
	expect_fail(t, nil, `{"k":`, 1, "", "EOF while parsing a value at line 1 column 5")
	expect_fail(t, nil, `{} x`, 1, "", "trailing characters at line 1 column 4")
	expect_fail(t, nil, `{"k":"lib"}`, 1, "", "missing field `v`")
	expect_fail(t, nil, `{"k":"lib","v":1}`, 1, "", "missing field `namespace`")
	expect_fail(t, nil, `{"k":"lib","v":"1","namespace":"n"}`, 1, "", "invalid type: string \"1\", expected u32")
	// Type errors (visited in key order) precede missing fields.
	expect_fail(t, nil, `{"k":"lib","v":"1"}`, 1, "", "invalid type: string \"1\", expected u32")
}

// ---------------------------------------------------------------------------------------
// JSON and schema edge cases
// ---------------------------------------------------------------------------------------

@(test)
line_endings_and_blank_lines :: proc(t: ^testing.T) {
	a := shape_with("l/a", "A", "1,1", "")
	b := shape_with("l/b", "B", "1,1", "")
	res: Load_Result
	// CRLF and a missing final LF.
	testing.expect(t, expect_ok(t, nil, fmt.tprintf("%s\r\n%s", a, b), &res, 2), "crlf")
	load_result_destroy(&res)
	// Final terminator adds no phantom line.
	testing.expect(t, expect_ok(t, nil, fmt.tprintf("%s\r\n%s\r\n", a, b), &res, 2), "crlf final")
	load_result_destroy(&res)
	// A lone final CR is JSON whitespace.
	testing.expect(t, expect_ok(t, nil, fmt.tprintf("%s\r", a), &res, 1), "lone final CR")
	load_result_destroy(&res)
	// A lone CR between rows is not a line break: the second value is trailing characters.
	expect_status(t, fmt.tprintf("%s\r%s", a, b), .Syntax)
	// BOM is not whitespace.
	expect_fail(t, nil, fmt.tprintf("\xef\xbb\xbf%s", a), 1, "", "expected value at line 1 column 1")
	// Blank, whitespace-only and Unicode-whitespace lines.
	testing.expect(t, expect_ok(t, nil, fmt.tprintf("\n  \n \n%s\n\n", a), &res, 1), "blank lines")
	load_result_destroy(&res)
	// Invalid UTF-8 never reaches the parser.
	bad_utf8 := [3]u8{'{', 0xff, '}'}
	expect_status(t, string(bad_utf8[:]), .Syntax)
	// Raw control characters in strings are rejected; escapes are fine.
	raw_nul := [?]u8{'{', '"', 'k', '"', ':', '"', 'a', 0, '"', '}'}
	expect_status(t, string(raw_nul[:]), .Syntax)
	expect_fail(t, nil, "{\"k\":\"a\tb\"}", 1, "", "control character (\\u0000-\\u001F) found while parsing a string at line 1 column 8")
}

@(test)
duplicate_keys_escapes_and_surrogates :: proc(t: ^testing.T) {
	res: Load_Result
	// The last decoded key wins, including escaped equivalents and `k`.
	// `bs` spells a JSON escape without relying on the source text of this file.
	bs := `\`
	tail := `,"defaultSize":[1,1],"pathLst":[{"cmds":[]}]}`
	dup_names := [?]string {
		strings.concatenate({`{"k":"shape","v":1,"id":"d/n","n`, bs, `u0061me":1,"name":"Z"`, tail}, context.temp_allocator),
		strings.concatenate({`{"k":"shape","v":1,"id":"d/n","name":1,"n`, bs, `u0061me":"Z"`, tail}, context.temp_allocator),
	}
	for dup_name in dup_names {
		testing.expect(t, expect_ok(t, nil, dup_name, &res, 1), "escaped duplicate name")
		testing.expect_value(t, get_meta(&res.catalog, "d/n").name, "Z")
		load_result_destroy(&res)
	}
	dup_k := `{"k":"x","k":"lib","v":1,"namespace":"n"}`
	testing.expect(t, expect_ok(t, nil, dup_k, &res, 0), "last k wins")
	testing.expect_value(t, len(res.catalog.headers), 1)
	load_result_destroy(&res)
	dup_esc_k := strings.concatenate({`{"k":"bad","`, bs, `u006b":"lib","v":1,"namespace":"n"}`}, context.temp_allocator)
	testing.expect(t, expect_ok(t, nil, dup_esc_k, &res, 0), "escaped k wins")
	testing.expect_value(t, len(res.catalog.headers), 1)
	load_result_destroy(&res)
	// An earlier wrong type is superseded; an earlier syntax error is not.
	dup_type := `{"k":"lib","v":"bad","v":7,"namespace":"n"}`
	testing.expect(t, expect_ok(t, nil, dup_type, &res, 0), "superseded type")
	testing.expect_value(t, res.catalog.headers[0].v, u32(7))
	load_result_destroy(&res)
	expect_status(t, `{"k":"lib","v":{"a":tru},"v":7,"namespace":"n"}`, .Syntax)
	// Escapes, NUL and an escaped surrogate pair.
	esc := strings.concatenate({`{"k":"shape","v":1,"id":"d/e","name":"a\u0000b`, bs, `ud83d`, bs, `ude00\"\\\/\n"`, tail}, context.temp_allocator)
	testing.expect(t, expect_ok(t, nil, esc, &res, 1), "escapes")
	name := get_meta(&res.catalog, "d/e").name
	testing.expect_value(t, name, "a\x00b\U0001F600\"\\/\n")
	load_result_destroy(&res)
	expect_status(t, `{"k":"x\ud800"}`, .Syntax)
	expect_status(t, `{"k":"x\udc00"}`, .Syntax)
	expect_status(t, `{"k":"x\ud800A"}`, .Syntax)
	expect_status(t, strings.concatenate({`{"k":"x`, bs, `ud800`, bs, `u0041"}`}, context.temp_allocator), .Syntax)
	expect_status(t, `{"k":"x\q"}`, .Syntax)
	expect_status(t, `{"k":"x\u12"}`, .Syntax)
	expect_status(t, `{"k":"lib",}`, .Syntax)
	expect_status(t, `{"k":"lib"} // c`, .Syntax)
	expect_status(t, `{'k':1}`, .Syntax)
	expect_status(t, `{"k":01}`, .Syntax)
	expect_status(t, `{"k":1.}`, .Syntax)
	expect_status(t, `{"k":+1}`, .Syntax)
	expect_status(t, `{"k":NaN}`, .Syntax)
	expect_status(t, `{"k":1e999}`, .Syntax)
	expect_status(t, `{"k":[1,]}`, .Syntax)
}

@(test)
numeric_domains_and_extras :: proc(t: ^testing.T) {
	res: Load_Result
	lib := proc(v: string) -> string {
		return strings.concatenate([]string{`{"k":"lib","v":`, v, `,"namespace":"n"}`}, context.temp_allocator)
	}
	testing.expect(t, expect_ok(t, nil, lib("4294967295"), &res, 0), "u32 max")
	testing.expect_value(t, res.catalog.headers[0].v, max(u32))
	load_result_destroy(&res)
	testing.expect(t, expect_ok(t, nil, lib("0"), &res, 0), "u32 zero")
	load_result_destroy(&res)
	expect_fail(t, nil, lib("4294967296"), 1, "", "invalid value: integer `4294967296`, expected u32")
	expect_fail(t, nil, lib("-1"), 1, "", "invalid value: integer `-1`, expected u32")
	expect_fail(t, nil, lib("18446744073709551615"), 1, "", "invalid value: integer `18446744073709551615`, expected u32")
	expect_fail(t, nil, lib("1.5"), 1, "", "invalid type: floating point `1.5`, expected u32")
	expect_fail(t, nil, lib("1e2"), 1, "", "invalid type: floating point `100.0`, expected u32")
	expect_fail(t, nil, lib("-0"), 1, "", "invalid type: floating point `-0.0`, expected u32")
	expect_fail(t, nil, lib("1e21"), 1, "", "invalid type: floating point `1e+21`, expected u32")
	expect_fail(t, nil, lib("18446744073709551616"), 1, "", "invalid type: floating point `1.8446744073709552e+19`, expected u32")
	expect_fail(t, nil, lib("-9223372036854775809"), 1, "", "invalid type: floating point `-9.223372036854776e+18`, expected u32")
	expect_fail(t, nil, lib("true"), 1, "", "invalid type: boolean `true`, expected u32")
	expect_fail(t, nil, lib("null"), 1, "", "invalid type: null, expected u32")
	expect_fail(t, nil, lib("[]"), 1, "", "invalid type: sequence, expected u32")
	expect_fail(t, nil, lib("{}"), 1, "", "invalid type: map, expected u32")

	// Coordinates keep exact i64 precision (never routed through f64).
	cmd := proc(x: string) -> string {
		return strings.concatenate([]string{`{"k":"shape","v":1,"id":"c/x","name":"X","defaultSize":[1,1],"pathLst":[{"cmds":[{"op":"moveTo","x":`, x, `,"y":0}]}]}`}, context.temp_allocator)
	}
	testing.expect(t, expect_ok(t, nil, cmd("9007199254740993"), &res, 1), "2^53+1")
	testing.expect_value(t, get(&res.catalog, "c/x").path_lst[0].cmds[0].c[0].lit, i64(9007199254740993))
	load_result_destroy(&res)
	testing.expect(t, expect_ok(t, nil, cmd("9223372036854775807"), &res, 1), "i64 max")
	testing.expect_value(t, get(&res.catalog, "c/x").path_lst[0].cmds[0].c[0].lit, max(i64))
	load_result_destroy(&res)
	testing.expect(t, expect_ok(t, nil, cmd("-9223372036854775808"), &res, 1), "i64 min")
	testing.expect_value(t, get(&res.catalog, "c/x").path_lst[0].cmds[0].c[0].lit, min(i64))
	load_result_destroy(&res)
	coord_msg := "data did not match any variant of untagged enum CoordExpr"
	expect_fail(t, nil, cmd("9223372036854775808"), 1, "", coord_msg)
	expect_fail(t, nil, cmd("-9223372036854775809"), 1, "", coord_msg)
	expect_fail(t, nil, cmd("1.0"), 1, "", coord_msg)
	expect_fail(t, nil, cmd("-0"), 1, "", coord_msg)
	expect_fail(t, nil, cmd("1e2"), 1, "", coord_msg)
	expect_fail(t, nil, cmd("true"), 1, "", coord_msg)
	expect_fail(t, nil, cmd("null"), 1, "", coord_msg)
	// Strings are variables even when they look numeric.
	testing.expect(t, expect_ok(t, nil, cmd(`"5"`), &res, 1), "numeric-looking string")
	co := get(&res.catalog, "c/x").path_lst[0].cmds[0].c[0]
	testing.expect(t, co.is_var, "string is a variable")
	testing.expect_value(t, co.name, "5")
	load_result_destroy(&res)

	// Extras: unique byte-sorted keys, compact JSON, exact integers, serde float spelling.
	extras := shape_row(
		`,"zz":{"b":1,"a":[1,2.5,null,"s",true,false]},"aa":18446744073709551615,"f1":1e2,"f2":-0,"f3":1.5,"f4":1e21,"f5":123456789.125,"f6":0.5,"f7":0.00001,"f8":1e-7,"f9":-9223372036854775808,"fa":1E+2,"s":"q\"\n\u0001\u007f"`,
	)
	testing.expect(t, expect_ok(t, nil, extras, &res, 1), "extras")
	meta := get_meta(&res.catalog, "ns/a")
	keys := [12]string{"aa", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "fa", "s"}
	want := [12]string {
		"18446744073709551615",
		"100.0",
		"-0.0",
		"1.5",
		"1e+21",
		"123456789.125",
		"0.5",
		"0.00001",
		"1e-7",
		"-9223372036854775808",
		"100.0",
		"\"q\\\"\\n\\u0001\x7f\"",
	}
	testing.expect_value(t, len(meta.extra), 13)
	testing.expect_value(t, meta.extra[12].key, "zz")
	testing.expect_value(t, string(meta.extra[12].value.bytes), `{"a":[1,2.5,null,"s",true,false],"b":1}`)
	for k in 0 ..< len(keys) {
		testing.expect_value(t, meta.extra[k].key, keys[k])
		testing.expect_value(t, string(meta.extra[k].value.bytes), want[k])
	}
	load_result_destroy(&res)
}

// serde rejects integer tags on internally tagged enums and a non-null unit-variant payload.
@(test)
integer_tags_and_unit_payload_rejected :: proc(t: ^testing.T) {
	row := proc(path_cmd, ah: string) -> string {
		return strings.concatenate(
			{`{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"ahLst":[`, ah, `],"pathLst":[{"cmds":[`, path_cmd, `]}]}`},
			context.temp_allocator,
		)
	}
	msg := "invalid type: integer `0`, expected variant identifier"
	expect_fail(t, nil, row(`{"op":0,"x":1,"y":2}`, ""), 1, "", msg)
	expect_fail(t, nil, row(`{"op":5}`, ""), 1, "", "invalid type: integer `5`, expected variant identifier")
	expect_fail(t, nil, row(`{"op":6}`, ""), 1, "", "invalid type: integer `6`, expected variant identifier")
	expect_fail(t, nil, row(``, `{"kind":0,"x":0,"y":0}`), 1, "", msg)
	expect_fail(
		t,
		nil,
		`{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"pathLst":[{"fill":{"norm":1},"cmds":[]}]}`,
		1,
		"",
		"invalid type: integer `1`, expected unit",
	)
}

// Opaque JSON keeps serde_json 1.0.157 spelling: `e+` for positive exponents.
@(test)
opaque_float_exponent_spelling :: proc(t: ^testing.T) {
	res: Load_Result
	extras := shape_row(`,"a":1e16,"b":1e21,"c":1e308,"d":1e-7,"e":123456789012345.0`)
	testing.expect(t, expect_ok(t, nil, extras, &res, 1), "exponent extras")
	meta := get_meta(&res.catalog, "ns/a")
	want := [5]string{"1e+16", "1e+21", "1e+308", "1e-7", "123456789012345.0"}
	testing.expect_value(t, len(meta.extra), 5)
	for k in 0 ..< min(len(meta.extra), 5) {
		testing.expect_value(t, string(meta.extra[k].value.bytes), want[k])
	}
	load_result_destroy(&res)
}

@(test)
nesting_depth_boundary :: proc(t: ^testing.T) {
	nested := proc(n: int) -> string {
		buf := make([dynamic]u8, 0, 0, context.temp_allocator)
		_, _ = append_string(&buf, `{"k":"lib","v":1,"namespace":"n","deep":`)
		for _ in 0 ..< n {
			_, _ = append_string(&buf, "[")
		}
		for _ in 0 ..< n {
			_, _ = append_string(&buf, "]")
		}
		_, _ = append_string(&buf, "}")
		return string(buf[:])
	}
	res: Load_Result
	// The row object is level 1: 126 nested arrays reach level 127 (accepted), 127 reach 128.
	testing.expect(t, expect_ok(t, nil, nested(126), &res, 0), "depth 127")
	load_result_destroy(&res)
	bad: Load_Result
	testing.expect(t, !load_jsonl(nil, nested(127), &bad, context.allocator), "depth 128")
	testing.expect_value(t, bad.status, Load_Status.Depth)
	testing.expect_value(t, bad.error.line, 1)
	load_result_destroy(&bad)
	// Deep nesting also bounds opaque values and ignored members.
	expect_status(t, nested(4000), .Depth)
}

@(test)
serde_shapes_of_nested_types :: proc(t: ^testing.T) {
	res: Load_Result
	// Positional sequence forms are accepted for non-flatten structs.
	seq := `{"k":"shape","v":1,"id":"s/q","name":"Q","defaultSize":[3,4],"avLst":[["adj",5]],"gdLst":[["g","val",[1,"adj"]]],"textRect":[0,0,"w","h"],"labelSlots":[["slot",[0,0,1,1]]],"ports":[{"id":"p","x":0,"y":0,"span":[0,0,"w","h"]}],"pathLst":[{"cmds":[]}]}`
	testing.expect(t, expect_ok(t, nil, seq, &res, 1), "positional forms")
	def := get(&res.catalog, "s/q")
	testing.expect_value(t, def.av_lst[0].name, "adj")
	testing.expect_value(t, def.av_lst[0].val, i64(5))
	testing.expect_value(t, def.gd_lst[0].op, dg.Guide_Op.Val)
	testing.expect_value(t, len(def.gd_lst[0].args), 2)
	tr, _ := def.text_rect.?
	testing.expect_value(t, tr.r.name, "w")
	testing.expect_value(t, def.label_slots[0].id, "slot")
	load_result_destroy(&res)
	expect_fail(
		t,
		nil,
		`{"k":"shape","v":1,"id":"s/q","name":"Q","defaultSize":[3,4],"avLst":[["adj"]],"pathLst":[{"cmds":[]}]}`,
		1,
		"",
		"invalid length 1, expected struct AdjustValueDef with 2 elements",
	)
	expect_fail(
		t,
		nil,
		`{"k":"shape","v":1,"id":"s/q","name":"Q","defaultSize":[3,4],"avLst":[["adj",1,2]],"pathLst":[{"cmds":[]}]}`,
		1,
		"",
		"invalid length 3, expected fewer elements in array",
	)
	expect_fail(t, nil, shape_with("a", "A", "1", ""), 1, "", "invalid length 1, expected an array of length 2")
	expect_fail(t, nil, shape_with("a", "A", "1,2,3", ""), 1, "", "invalid length 3, expected fewer elements in array")
	expect_fail(t, nil, shape_with("a", "A", `"x"`, ""), 1, "", "invalid type: string \"x\", expected f64")
	// Tagged enums: map only, exact tag spelling.
	expect_fail(
		t,
		nil,
		`{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"pathLst":[{"cmds":[5]}]}`,
		1,
		"",
		"invalid type: integer `5`, expected internally tagged enum PathCmd",
	)
	expect_fail(
		t,
		nil,
		`{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"pathLst":[{"cmds":[{"x":0}]}]}`,
		1,
		"",
		"missing field `op`",
	)
	expect_fail(
		t,
		nil,
		`{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"pathLst":[{"cmds":[{"op":"moveTo","x":0}]}]}`,
		1,
		"",
		"missing field `y`",
	)
	expect_fail(
		t,
		nil,
		`{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"ahLst":[{"kind":"q"}],"pathLst":[{"cmds":[]}]}`,
		1,
		"",
		"unknown variant `q`, expected `xy` or `polar`",
	)
	expect_fail(
		t,
		nil,
		`{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"pathLst":[{"fill":"bad","cmds":[]}]}`,
		1,
		"",
		"unknown variant `bad`, expected one of `norm`, `none`, `lighten`, `lightenLess`, `darken`, `darkenLess`",
	)
	expect_fail(
		t,
		nil,
		`{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"pathLst":[{"stroke":"yes","cmds":[]}]}`,
		1,
		"",
		"invalid type: string \"yes\", expected a boolean",
	)
	// All command shapes fill the operand slots in order and zero the rest.
	cmds := `{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"pathLst":[{"w":10,"h":-20,"fill":"darkenLess","cmds":[{"op":"moveTo","x":1,"y":2},{"op":"lnTo","x":3,"y":4},{"op":"arcTo","wR":5,"hR":6,"stAng":7,"swAng":8},{"op":"quadBezTo","cx":9,"cy":10,"x":11,"y":12},{"op":"cubicBezTo","c1x":1,"c1y":2,"c2x":3,"c2y":4,"x":5,"y":"v"},{"op":"close","x":99}],"extra":[1]}]}`
	testing.expect(t, expect_ok(t, nil, cmds, &res, 1), "all commands")
	path := get(&res.catalog, "a").path_lst[0]
	w, _ := path.w.?
	h, _ := path.h.?
	testing.expect_value(t, w, i64(10))
	testing.expect_value(t, h, i64(-20))
	testing.expect_value(t, path.fill, dg.Path_Fill.Darken_Less)
	testing.expect(t, !path.no_stroke, "stroke defaults on")
	testing.expect_value(t, len(path.cmds), 6)
	testing.expect_value(t, path.cmds[2].kind, dg.Path_Cmd_Kind.Arc_To)
	testing.expect_value(t, path.cmds[2].c[3].lit, i64(8))
	testing.expect_value(t, path.cmds[2].c[4].lit, i64(0))
	testing.expect_value(t, path.cmds[3].c[2].lit, i64(11))
	testing.expect_value(t, path.cmds[4].c[5].name, "v")
	testing.expect_value(t, path.cmds[5].kind, dg.Path_Cmd_Kind.Close)
	meta := get_meta(&res.catalog, "a")
	testing.expect_value(t, len(meta.paths[0].extra), 1)
	testing.expect_value(t, meta.paths[0].extra[0].key, "extra")
	load_result_destroy(&res)
}

@(test)
style_defaults_full_fidelity :: proc(t: ^testing.T) {
	res: Load_Result
	style := `,"styleDefaults":{"fill":"#fff","stroke":"#000","strokeWidth":2,"strokeCap":"round","strokeJoin":"bevel","strokeMiterLimit":4,"strokeDashArray":[4,2.5],"strokeDashOffset":1,"dash":{"b":1,"a":[1]},"cornerRadius":3,"opacity":0.5,"color":"c","fontSize":12,"fontFamily":"F","fontWeight":700,"fontStyle":"italic","lineHeight":1.2,"letterSpacing":0,"textAlign":"left","textDecoration":"u","verticalAlign":"top","zz":null,"stroke_width":9}`
	testing.expect(t, expect_ok(t, nil, shape_row(style), &res, 1), "full style")
	meta := get_meta(&res.catalog, "ns/a")
	st, has := meta.style_defaults.?
	testing.expect(t, has, "present")
	sw, _ := st.stroke_width.?
	testing.expect_value(t, sw, 2.0)
	dash, _ := st.stroke_dash_array.?
	testing.expect_value(t, len(dash), 2)
	testing.expect_value(t, dash[1], 2.5)
	d, _ := st.dash.?
	testing.expect_value(t, string(d.bytes), `{"a":[1],"b":1}`)
	fw, _ := st.font_weight.?
	testing.expect_value(t, string(fw.bytes), "700")
	va, _ := st.vertical_align.?
	testing.expect_value(t, va, "top")
	testing.expect_value(t, len(st.extra), 2)
	testing.expect_value(t, st.extra[0].key, "stroke_width") // snake-case lookalike is an extra
	testing.expect_value(t, st.extra[1].key, "zz")
	testing.expect_value(t, string(st.extra[1].value.bytes), "null") // explicit null kept
	dg_style, _ := get(&res.catalog, "ns/a").style_defaults.?
	dg_sw, _ := dg_style.stroke_width.?
	testing.expect_value(t, dg_sw, 2.0)
	load_result_destroy(&res)

	// An empty style is present, and null is absent.
	testing.expect(t, expect_ok(t, nil, shape_row(`,"styleDefaults":{}`), &res, 1), "empty style")
	_, has_empty := get_meta(&res.catalog, "ns/a").style_defaults.?
	testing.expect(t, has_empty, "empty style present")
	empty_dg, has_dg := get(&res.catalog, "ns/a").style_defaults.?
	testing.expect(t, has_dg, "dg style present")
	_, has_w := empty_dg.stroke_width.?
	testing.expect(t, !has_w, "no width")
	load_result_destroy(&res)
	testing.expect(t, expect_ok(t, nil, shape_row(`,"styleDefaults":null,"category":null`), &res, 1), "null style")
	_, has_null := get_meta(&res.catalog, "ns/a").style_defaults.?
	testing.expect(t, !has_null, "null style absent")
	load_result_destroy(&res)
	expect_fail(
		t,
		nil,
		shape_row(`,"styleDefaults":{"strokeDashArray":["a"]}`),
		1,
		"",
		"invalid type: string \"a\", expected f64",
	)
	expect_fail(t, nil, shape_row(`,"styleDefaults":[1]`), 1, "", "invalid type: sequence, expected struct VisualStyle")
}

// ---------------------------------------------------------------------------------------
// Overflow guards
// ---------------------------------------------------------------------------------------

@(test)
size_guards_do_not_allocate :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	scratch := Catalog{}
	edit.region_init(&scratch.region, mem.tracking_allocator(&track))
	_, ok1 := take_slice(&scratch.region, dg.Path_Cmd, max(int) / 2)
	testing.expect(t, !ok1, "count times stride overflow is rejected")
	_, ok2 := take_slice(&scratch.region, u8, -1)
	testing.expect(t, !ok2, "negative count is rejected")
	_, ok3 := take_slice(&scratch.region, dg.Shape_Def, max(int))
	testing.expect(t, !ok3, "max count is rejected")
	testing.expect_value(t, track.total_allocation_count, i64(0))
	s0, ok4 := take_slice(&scratch.region, u8, 0)
	testing.expect(t, ok4 && s0 == nil, "zero is a nil success")
	catalog_destroy(&scratch)
}
