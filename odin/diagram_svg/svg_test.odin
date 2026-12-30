// svg_test.odin: package tests for the standalone SVG exporter.
//
// Pure helpers (number formatter, escaping, shade, sorting) are checked against values fixed by
// the Rust semantics. Whole-document tests build real edit.Session revisions. Allocator tests
// fail every allocation and resize in turn. Rust byte comparisons for the same fixtures are
// produced by the oracle driver described in implementation.md (kept under the Raven output directory).
#+test
package emaki_diagram_svg

import dg "../diagram"
import edit "../diagram_edit"
import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"

// ---------------------------------------------------------------------------------------
// Number formatting.
// ---------------------------------------------------------------------------------------

num_string :: proc(v: f64) -> (string, Status) {
	w := Writer {
		alloc = context.temp_allocator,
	}
	put_num(&w, v, .Geometry)
	return strings.clone(string(w.buf[:w.n]), context.temp_allocator), w.status
}

@(test)
number_display_matches_rust :: proc(t: ^testing.T) {
	cases := []struct {
		v: f64,
		s: string,
	} {
		{1, "1"},
		{0, "0"},
		{100, "100"},
		{-16.5, "-16.5"},
		{0.1, "0.1"},
		{133, "133"},
		{1e21, "1000000000000000000000"},
		{1.5e-7, "0.00000015"},
		{123456789012345680000.0, "123456789012345680000"},
		{2.5, "2.5"},
		{1.0 / 3.0, "0.3333333333333333"},
	}
	for c in cases {
		s, st := num_string(c.v)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, s, c.s)
	}
	// Untyped constants are exact, so sum at run time: 0.1 + 0.2 needs 17 digits.
	tenth, fifth := 0.1, 0.2
	s, _ := num_string(tenth + fifth)
	testing.expect_value(t, s, "0.30000000000000004")
	neg_zero := transmute(f64)u64(0x8000000000000000)
	s, _ = num_string(neg_zero)
	testing.expect_value(t, s, "-0")
	// Smallest subnormal: positional digits, no exponent.
	tiny := transmute(f64)u64(1)
	s, _ = num_string(tiny)
	testing.expect(t, strings.has_prefix(s, "0.000") && strings.has_suffix(s, "5") && !strings.contains(s, "e"), "subnormal is positional")
	big := transmute(f64)u64(0x7FEFFFFFFFFFFFFF)
	s, _ = num_string(big)
	testing.expect(t, len(s) == 309 && strings.has_prefix(s, "17976931348623157"), "max f64 is positional")
}

@(test)
number_rejects_non_finite :: proc(t: ^testing.T) {
	inf := math.inf_f64(1)
	nan := inf - inf
	for v in ([]f64{inf, -inf, nan}) {
		w := Writer {
			alloc = context.temp_allocator,
		}
		put_num(&w, v, .Invalid_Input)
		testing.expect_value(t, w.status, Status.Invalid_Input)
		testing.expect_value(t, w.n, 0)
	}
}

// ---------------------------------------------------------------------------------------
// Escaping.
// ---------------------------------------------------------------------------------------

escape_string :: proc(s: string) -> (string, Status) {
	w := Writer {
		alloc = context.temp_allocator,
	}
	put_escaped(&w, s)
	return strings.clone(string(w.buf[:w.n]), context.temp_allocator), w.status
}

@(test)
escape_matches_rust_replace_chain :: proc(t: ^testing.T) {
	cases := [][2]string {
		{"<&>\"'", "&lt;&amp;&gt;&quot;&apos;"},
		{"&amp;", "&amp;amp;"},
		{"&lt;script&gt;", "&amp;lt;script&amp;gt;"},
		{"plain text", "plain text"},
		{"", ""},
		{"a\"b' onload=\"x", "a&quot;b&apos; onload=&quot;x"},
		{"日本語 é 😀", "日本語 é 😀"},
		{"tab\tnl\ncr\r", "tab\tnl\ncr\r"},
		{"\x7f", "\x7f"},
	}
	for c in cases {
		s, st := escape_string(c[0])
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, s, c[1])
	}
}

@(test)
escape_rejects_invalid_xml :: proc(t: ^testing.T) {
	bad := []string {
		"a\x00b", // NUL
		"\x01", // control
		"\x1f",
		"a\xffb", // malformed UTF-8
		"\xc0\xaf", // overlong
		"\xed\xa0\x80", // surrogate
		"\xf4\x90\x80\x80", // above U+10FFFF
		"\xe2\x82", // truncated
		"\xef\xbf\xbe", // U+FFFE
		"\xef\xbf\xbf", // U+FFFF
	}
	for s in bad {
		w := Writer {
			alloc = context.temp_allocator,
		}
		put_escaped(&w, s)
		testing.expect_value(t, w.status, Status.Invalid_XML)
	}
	ok := []string{"\xef\xbf\xbd", "\xee\x80\x80", "\xf0\x90\x80\x80", "\xf4\x8f\xbf\xbf"} // U+FFFD, U+E000, U+10000, U+10FFFF
	for s in ok {
		w := Writer {
			alloc = context.temp_allocator,
		}
		put_escaped(&w, s)
		testing.expect_value(t, w.status, Status.Ok)
		testing.expect_value(t, string(w.buf[:w.n]), s)
	}
}

// ---------------------------------------------------------------------------------------
// Shade.
// ---------------------------------------------------------------------------------------

@(test)
shade_matches_rust :: proc(t: ^testing.T) {
	buf: [7]byte
	testing.expect_value(t, shade("#808080", .Lighten, &buf), "#b3b3b3")
	testing.expect_value(t, shade("#808080", .Darken, &buf), "#4d4d4d")
	testing.expect_value(t, shade("#FFFFFF", .Lighten_Less, &buf), "#ffffff")
	testing.expect_value(t, shade("#000000", .Darken_Less, &buf), "#000000")
	// from_str_radix accepts one leading plus sign.
	testing.expect_value(t, shade("#+12345", .Lighten_Less, &buf), "#344f6a")
	// Unchanged inputs.
	testing.expect_value(t, shade("#12345", .Lighten, &buf), "#12345")
	testing.expect_value(t, shade("#1234567", .Lighten, &buf), "#1234567")
	testing.expect_value(t, shade("red", .Darken, &buf), "red")
	testing.expect_value(t, shade("#12345g", .Darken, &buf), "#12345g")
	testing.expect_value(t, shade("#-12345", .Darken, &buf), "#-12345")
	testing.expect_value(t, shade("#808080", .Norm, &buf), "#808080")
	testing.expect_value(t, shade("#808080", .None, &buf), "#808080")
}

// ---------------------------------------------------------------------------------------
// Ordering.
// ---------------------------------------------------------------------------------------

@(test)
items_sort_by_z_id_kind_index :: proc(t: ^testing.T) {
	v := []Item {
		{"b", "a", false, 0},
		{"a", "z", true, 3},
		{"a", "z", false, 2},
		{"a", "z", false, 1}, // exact tie: index keeps the original order
		{"a", "é", false, 4}, // bytewise: é (0xC3..) after ASCII z
		{"a", "A", false, 5},
	}
	sort_items(v)
	order := [6]int{}
	for it, i in v {
		order[i] = it.idx + (100 if it.connector else 0)
	}
	// z "a": ids A, z (element idx 1, element idx 2, connector idx 3), é; then z "b".
	testing.expect_value(t, order, [6]int{5, 1, 2, 103, 4, 0})
}

// ---------------------------------------------------------------------------------------
// Fixtures.
// ---------------------------------------------------------------------------------------

DIAG_CMDS := [2]dg.Path_Cmd {
	{kind = .Move_To, c = {dg.coord_lit(0), dg.coord_lit(0), {}, {}, {}, {}}},
	{kind = .Ln_To, c = {dg.coord_var("w"), dg.coord_var("h"), {}, {}, {}, {}}},
}
DIAG_PATHS := [1]dg.Path_Def{{cmds = DIAG_CMDS[:]}}

INSET_CMDS := [2]dg.Path_Cmd {
	{kind = .Move_To, c = {dg.coord_lit(20), dg.coord_lit(30), {}, {}, {}, {}}},
	{kind = .Ln_To, c = {dg.coord_lit(40), dg.coord_lit(50), {}, {}, {}, {}}},
}
INSET_PATHS := [1]dg.Path_Def{{w = i64(100), h = i64(100), no_stroke = true, cmds = INSET_CMDS[:]}}

diag_shape :: proc() -> dg.Shape_Def {
	return dg.Shape_Def {
		id = "s",
		default_size = {100, 100},
		text_rect = dg.Text_Rect_Def{l = dg.coord_lit(0), t = dg.coord_lit(0), r = dg.coord_var("w"), b = dg.coord_var("h")},
		path_lst = DIAG_PATHS[:],
	}
}

inset_shape :: proc() -> dg.Shape_Def {
	return dg.Shape_Def{id = "s", default_size = {100, 100}, path_lst = INSET_PATHS[:]}
}

Fixture :: struct {
	scenes:  [1]edit.Scene,
	doc:     edit.Doc,
	shapes:  [1]dg.Shape_Def,
	catalog: dg.Shape_Catalog,
	sess:    edit.Session,
}

fixture_open :: proc(f: ^Fixture, shape: dg.Shape_Def, els: []edit.Element, conns: []edit.Connector) -> bool {
	f.doc = edit.doc_new_value("d", "D", &f.scenes)
	f.doc.elements = els
	f.doc.connectors = conns
	f.shapes[0] = shape
	f.catalog = dg.Shape_Catalog {
		shapes = f.shapes[:],
	}
	return edit.session_init(&f.sess, &f.doc, &f.catalog, context.allocator) == .Ok
}

fixture_close :: proc(f: ^Fixture) {
	edit.session_destroy(&f.sess)
}

export_string :: proc(f: ^Fixture, opts: Options) -> (string, Status) {
	out, st := export_svg(edit.snapshot(&f.sess), opts, context.allocator)
	defer svg_destroy(&out)
	return strings.clone(string(out.bytes), context.temp_allocator), st
}

// ---------------------------------------------------------------------------------------
// Rust unit tests.
// ---------------------------------------------------------------------------------------

@(test)
svg_is_deterministic_and_escapes_clipped_labels :: proc(t: ^testing.T) {
	f: Fixture
	labels := []edit.Label_Entry{{"main", "<&>\"'"}}
	els := []edit.Element{{id = "e", shape = "s", x = 0, y = 0, w = 100, h = 100, z = "a", labels = labels}}
	testing.expect(t, fixture_open(&f, diag_shape(), els, nil), "session")
	defer fixture_close(&f)
	a, sa := export_string(&f, {})
	b, sb := export_string(&f, {})
	testing.expect_value(t, sa, Status.Ok)
	testing.expect_value(t, sb, Status.Ok)
	testing.expect_value(t, a, b)
	testing.expect(t, strings.has_prefix(a, "<svg xmlns=\"http://www.w3.org/2000/svg\""), a)
	testing.expect(t, strings.contains(a, "<clipPath id=\"clip-0-0\">"), a)
	testing.expect(t, strings.contains(a, "clip-path=\"url(#clip-0-0)\""), a)
	testing.expect(t, strings.contains(a, "&lt;&amp;&gt;&quot;&apos;"), a)
	testing.expect(t, strings.has_suffix(a, "</text></svg>"), a)
	testing.expect(t, strings.contains(a, "viewBox=\"-16.5 -16.5 133 133\""), a)
	testing.expect(t, strings.contains(a, "<path d=\"M0 0 L100 100 \" fill=\"#ffffff\" stroke=\"#000000\"/>"), a)
}

@(test)
svg_viewbox_uses_shape_and_arrowhead_geometry :: proc(t: ^testing.T) {
	opts := Options {
		padding = 0.0,
	}
	{
		f: Fixture
		els := []edit.Element{{id = "e", shape = "s", x = 0, y = 0, w = 100, h = 100, z = "a"}}
		testing.expect(t, fixture_open(&f, inset_shape(), els, nil), "session")
		defer fixture_close(&f)
		s, st := export_string(&f, opts)
		testing.expect_value(t, st, Status.Ok)
		testing.expect(t, strings.contains(s, "viewBox=\"20 30 20 20\""), s)
	}
	f: Fixture
	stroke := edit.Visual_Style {
		stroke_width = 2.0,
	}
	conns := []edit.Connector {
		{id = "c", from = edit.Free_Ep{pt = {0, 0}}, to = edit.Free_Ep{pt = {100, 0}}, heads = dg.Arrowheads{end = dg.Arrowhead_Kind.Bar}, style = stroke, z = "a"},
	}
	testing.expect(t, fixture_open(&f, inset_shape(), nil, conns), "session")
	defer fixture_close(&f)
	s, st := export_string(&f, opts)
	testing.expect_value(t, st, Status.Ok)

	// Expected rectangle computed independently from the geometry package, as in the Rust test.
	snap := edit.snapshot(&f.sess)
	sc: dg.Eval_Scratch
	dg.eval_scratch_init(&sc, context.allocator)
	defer dg.eval_scratch_destroy(&sc)
	buf: [4][2]f64
	route, rst := dg.route_connector(snap.geo, snap.catalog, &snap.geo.connectors[0], nil, &sc, buf[:])
	testing.expect_value(t, rst, dg.Status.Ok)
	pts := buf[:route.count]
	cmds: [dg.ARROW_MAX_CMDS]dg.Eval_Cmd
	res, hst := dg.arrowhead_geometry(.Bar, pts[len(pts) - 1], route.end_dir, 2.0, cmds[:])
	testing.expect_value(t, hst, dg.Status.Ok)
	hp: [dynamic][2]f64
	hc: [dynamic]dg.Contour
	defer delete(hp)
	defer delete(hc)
	testing.expect(t, dg.flatten_cmds(cmds[:res.count], &hp, &hc), "flatten")
	hb0, _ := dg.rect_from_points(hp[:])
	hb := dg.rect_expand(hb0, 1.0)
	testing.expect(t, dg.rect_height(hb) > 2.0, "bar head is taller than the stroke")
	rb0, _ := dg.rect_from_points(pts)
	want := dg.rect_union(dg.rect_expand(rb0, 1.0), hb)
	w := Writer {
		alloc = context.temp_allocator,
	}
	put(&w, "viewBox=\"")
	put_num(&w, want.min_x, .Geometry)
	put_byte(&w, ' ')
	put_num(&w, want.min_y, .Geometry)
	put_byte(&w, ' ')
	put_num(&w, dg.rect_width(want), .Geometry)
	put_byte(&w, ' ')
	put_num(&w, dg.rect_height(want), .Geometry)
	put_byte(&w, '"')
	testing.expect(t, strings.contains(s, string(w.buf[:w.n])), s)
	testing.expect(t, strings.contains(s, "<path d=\"M0 0 L100 0 \" fill=\"none\" stroke=\"#000000\" stroke-width=\"2\"/>"), s)
}

// ---------------------------------------------------------------------------------------
// Selection, ordering, options and styles.
// ---------------------------------------------------------------------------------------

@(test)
scene_visibility_order_and_options :: proc(t: ^testing.T) {
	f: Fixture
	els := []edit.Element {
		{id = "b", shape = "s", w = 10, h = 10, z = "2"},
		{id = "a", shape = "s", w = 10, h = 10, z = "2"},
		{id = "hid", shape = "s", w = 10, h = 10, z = "0", hidden = true},
		{id = "lock", shape = "s", x = 500, w = 10, h = 10, z = "1", locked = true},
		{id = "other", scene = "side", shape = "s", x = 900, w = 10, h = 10, z = "1"},
	}
	testing.expect(t, fixture_open(&f, inset_shape(), els, nil), "session")
	defer fixture_close(&f)
	main_svg, st := export_string(&f, {padding = 0.0})
	testing.expect_value(t, st, Status.Ok)
	// Hidden and other-scene elements are absent; locked is included; padding 0 survives.
	testing.expect(t, !strings.contains(main_svg, "900"), main_svg)
	// Path (20,30)-(40,50) in a 100x100 box scales by 0.1 for the 10x10 elements; the locked
	// element at x = 500 widens the box to 2..504.
	testing.expect(t, strings.contains(main_svg, "viewBox=\"2 3 502 2\""), main_svg)
	side_svg, sst := export_string(&f, {scene = "side", padding = 0.0})
	testing.expect_value(t, sst, Status.Ok)
	testing.expect(t, strings.contains(side_svg, "viewBox=\"902 3 2 2\""), side_svg)
	empty_svg, est := export_string(&f, {scene = "nowhere", padding = -5.0, background = "red\"/><x a=\""})
	testing.expect_value(t, est, Status.Ok)
	testing.expect_value(
		t,
		empty_svg,
		"<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 0 0\"><rect x=\"0\" y=\"0\" width=\"0\" height=\"0\" fill=\"red&quot;/&gt;&lt;x a=&quot;\"/></svg>",
	)
	// Default padding is 16 and an empty scene is a 32 x 32 box at -16.
	e2, _ := export_string(&f, {scene = "nowhere"})
	testing.expect_value(t, e2, "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"-16 -16 32 32\"></svg>")
}

@(test)
style_classes_inline_and_dash_rules :: proc(t: ^testing.T) {
	f: Fixture
	styles := []edit.Style_Class {
		{id = "base", style = {fill = "#808080", stroke = "#111111", stroke_width = 3.0, stroke_dash_array = []f64{}}},
		{id = "child", extends = "base", style = {stroke = "#222222", opacity = 0.5}},
		{id = "loop1", extends = "loop2", style = {stroke = "#aaaaaa"}},
		{id = "loop2", extends = "loop1", style = {fill = "#bbbbbb"}},
	}
	els := []edit.Element {
		{id = "x", shape = "s", w = 100, h = 100, z = "1", class = "child", style = edit.Visual_Style{stroke_cap = "round", stroke_dash_offset = 0.0}},
		{id = "y", shape = "missing", w = 10, h = 10, z = "2"},
		{id = "z", shape = "missing", w = 10, h = 10, z = "3", class = "loop1"},
	}
	f.doc = edit.doc_new_value("d", "D", &f.scenes)
	f.doc.styles = styles
	f.doc.elements = els
	f.shapes[0] = inset_shape()
	f.catalog = dg.Shape_Catalog {
		shapes = f.shapes[:],
	}
	testing.expect_value(t, edit.session_init(&f.sess, &f.doc, &f.catalog, context.allocator), edit.Status.Ok)
	defer fixture_close(&f)
	s, st := export_string(&f, {padding = 0.0})
	testing.expect_value(t, st, Status.Ok)
	// Inset path has stroke disabled: stroke none, explicit empty dash array kept, zero offset kept.
	testing.expect(
		t,
		strings.contains(s, " fill=\"#808080\" stroke=\"none\" stroke-width=\"3\" stroke-linecap=\"round\" stroke-dasharray=\"\" stroke-dashoffset=\"0\" opacity=\"0.5\"/>"),
		s,
	)
	// Missing shape: dashed fallback unless a dash array is present; the cycle terminates and
	// the leaf class wins over its parent.
	testing.expect(t, strings.contains(s, "stroke-dasharray=\"4,4\"/>"), s)
	testing.expect(t, strings.contains(s, "stroke=\"#aaaaaa\""), s)
}

@(test)
non_finite_and_invalid_xml_are_rejected :: proc(t: ^testing.T) {
	f: Fixture
	nan := math.inf_f64(1) - math.inf_f64(1)
	els := []edit.Element{{id = "e", shape = "s", w = 100, h = 100, z = "a", style = edit.Visual_Style{opacity = nan}}}
	testing.expect(t, fixture_open(&f, diag_shape(), els, nil), "session")
	s, st := export_string(&f, {})
	testing.expect_value(t, st, Status.Invalid_Input)
	testing.expect_value(t, s, "")
	fixture_close(&f)

	labels := []edit.Label_Entry{{"main", "bad\x00label"}}
	els2 := []edit.Element{{id = "e", shape = "s", w = 100, h = 100, z = "a", labels = labels}}
	testing.expect(t, fixture_open(&f, diag_shape(), els2, nil), "session")
	_, st2 := export_string(&f, {})
	testing.expect_value(t, st2, Status.Invalid_XML)
	_, st3 := export_string(&f, {background = "\xff"})
	testing.expect_value(t, st3, Status.Invalid_XML)
	_, st4 := export_string(&f, {padding = nan})
	testing.expect_value(t, st4, Status.Invalid_Input)
	fixture_close(&f)
}

@(test)
shape_styles_are_validated_and_applied :: proc(t: ^testing.T) {
	f: Fixture
	els := []edit.Element{{id = "e", shape = "s", w = 100, h = 100, z = "a"}}
	testing.expect(t, fixture_open(&f, diag_shape(), els, nil), "session")
	defer fixture_close(&f)
	good := []Shape_Style{{"s", edit.Visual_Style{fill = "#808080", stroke_width = nil}}}
	s, st := export_string(&f, {shape_styles = good})
	testing.expect_value(t, st, Status.Ok)
	testing.expect(t, strings.contains(s, "fill=\"#808080\""), s)
	unknown := []Shape_Style{{"nope", {}}}
	_, st = export_string(&f, {shape_styles = unknown})
	testing.expect_value(t, st, Status.Invalid_Input)
	dup := []Shape_Style{{"s", {}}, {"s", {}}}
	_, st = export_string(&f, {shape_styles = dup})
	testing.expect_value(t, st, Status.Invalid_Input)
	wrong := []Shape_Style{{"s", edit.Visual_Style{stroke_width = 4.0}}}
	_, st = export_string(&f, {shape_styles = wrong})
	testing.expect_value(t, st, Status.Invalid_Input)
	// Inconsistent snapshot: missing projection.
	snap := edit.snapshot(&f.sess)
	snap.geo = nil
	out, bst := export_svg(snap, {}, context.allocator)
	testing.expect_value(t, bst, Status.Invalid_Input)
	testing.expect_value(t, len(out.bytes), 0)
}

// ---------------------------------------------------------------------------------------
// Ownership.
// ---------------------------------------------------------------------------------------

@(test)
destroy_is_idempotent_and_result_outlives_session :: proc(t: ^testing.T) {
	f: Fixture
	labels := []edit.Label_Entry{{"main", "hi"}}
	els := []edit.Element{{id = "e", shape = "s", w = 100, h = 100, z = "a", labels = labels}}
	testing.expect(t, fixture_open(&f, diag_shape(), els, nil), "session")
	out, st := export_svg(edit.snapshot(&f.sess), {}, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	fixture_close(&f)
	testing.expect(t, strings.has_prefix(string(out.bytes), "<svg"), "result survives session destruction")
	svg_destroy(&out)
	testing.expect_value(t, len(out.bytes), 0)
	svg_destroy(&out)
	zero: Owned_Svg
	svg_destroy(&zero)
}

Fail_Alloc :: struct {
	backing: mem.Allocator,
	count:   int,
	fail_at: int,
	failed:  bool,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.count == f.fail_at {
			f.count += 1
			f.failed = true
			return nil, .Out_Of_Memory
		}
		f.count += 1
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
every_allocation_failure_is_explicit_and_leak_free :: proc(t: ^testing.T) {
	f: Fixture
	labels := []edit.Label_Entry{{"main", "<mixed & scene>"}}
	els := []edit.Element {
		{id = "e", shape = "s", x = 0, y = 0, w = 100, h = 100, z = "a", labels = labels, rot = 30},
		{id = "m", shape = "missing", x = 200, y = 0, w = 40, h = 40, z = "b"},
	}
	conns := []edit.Connector {
		{id = "c", from = edit.Free_Ep{pt = {0, 200}}, to = edit.Free_Ep{pt = {300, 300}}, routing = .Orthogonal, heads = dg.Arrowheads{start = dg.Arrowhead_Kind.Dot, end = dg.Arrowhead_Kind.Crow_Foot}, label = "lbl", z = "c"},
	}
	testing.expect(t, fixture_open(&f, diag_shape(), els, conns), "session")
	defer fixture_close(&f)
	snap := edit.snapshot(&f.sess)
	before_gen := snap.generation

	ref_out, ref_st := export_svg(snap, {background = "#fff"}, context.allocator)
	testing.expect_value(t, ref_st, Status.Ok)
	defer svg_destroy(&ref_out)
	ref := strings.clone(string(ref_out.bytes), context.temp_allocator)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fa := Fail_Alloc {
		backing = mem.tracking_allocator(&track),
	}
	alloc := mem.Allocator {
		procedure = fail_alloc_proc,
		data      = &fa,
	}
	succeeded := false
	for k in 0 ..< 100_000 {
		fa.count = 0
		fa.fail_at = k
		fa.failed = false
		out, st := export_svg(snap, {background = "#fff"}, alloc)
		if !fa.failed {
			testing.expect_value(t, st, Status.Ok)
			testing.expect_value(t, string(out.bytes), ref)
			svg_destroy(&out)
			succeeded = true
			testing.expect(t, k > 0, "at least one allocation was exercised")
			break
		}
		testing.expect_value(t, st, Status.Out_Of_Memory)
		testing.expect_value(t, len(out.bytes), 0)
		testing.expect_value(t, len(track.allocation_map), 0)
	}
	testing.expect(t, succeeded, "sweep reached a successful export")
	testing.expect_value(t, len(track.allocation_map), 0)
	// The failed exports left the snapshot untouched; a retry succeeds.
	testing.expect_value(t, snap.generation, before_gen)
	again, ast := export_svg(snap, {background = "#fff"}, context.allocator)
	defer svg_destroy(&again)
	testing.expect_value(t, ast, Status.Ok)
	testing.expect_value(t, string(again.bytes), ref)
}

@(test)
writer_checks_sizes :: proc(t: ^testing.T) {
	w := Writer {
		alloc = context.allocator,
	}
	defer writer_destroy(&w)
	put(&w, "abc")
	testing.expect(t, !w_reserve(&w, max(int)), "overflowing reserve is refused")
	testing.expect_value(t, w.status, Status.Capacity)
	n := w.n
	put(&w, "more")
	testing.expect_value(t, w.n, n) // latched: later appends are no-ops
	_, st := alloc_slice(u64, max(int), context.allocator)
	testing.expect_value(t, st, Status.Capacity)
}
