// parity_test.odin: the acceptance matrix of design.md beyond the basic tests in svg_test.odin.
//
// Evidence kinds, strongest first:
//   * Rust bytes. `testdata/rust_cases.txt` is the output of the original svg.rs `export_svg`
//     for four scenes (the two Rust unit tests and a rich scene), produced by the driver kept as
//     `testdata/rust_cases_driver.rs`. The f64 halfway values below are Rust `{}` output too.
//   * Independent reconstruction. Connector bytes and bounds are rebuilt from the diagram
//     package (route_connector, arrowhead_geometry, flatten_cmds) and compared whole.
//   * Structural parsing. A small well-formedness checker parses every escaped output.
#+test
package emaki_diagram_svg

import dg "../diagram"
import edit "../diagram_edit"
import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"

// ---------------------------------------------------------------------------------------
// Helpers.
// ---------------------------------------------------------------------------------------

Rig :: struct {
	scenes:  [1]edit.Scene,
	doc:     edit.Doc,
	catalog: dg.Shape_Catalog,
	sess:    edit.Session,
}

// The rig must stay at one address: the document and session borrow its fields.
rig_open :: proc(r: ^Rig, shapes: []dg.Shape_Def, els: []edit.Element, conns: []edit.Connector, styles: []edit.Style_Class = nil) -> bool {
	r.doc = edit.doc_new_value("d", "D", &r.scenes)
	r.doc.elements = els
	r.doc.connectors = conns
	r.doc.styles = styles
	r.catalog = dg.Shape_Catalog {
		shapes = shapes,
	}
	return edit.session_init(&r.sess, &r.doc, &r.catalog, context.allocator) == .Ok
}

rig_close :: proc(r: ^Rig) {
	edit.session_destroy(&r.sess)
}

rig_export :: proc(r: ^Rig, opts: Options) -> (string, Status) {
	out, st := export_svg(edit.snapshot(&r.sess), opts, context.allocator)
	defer svg_destroy(&out)
	return strings.clone(string(out.bytes), context.temp_allocator), st
}

expect_bytes :: proc(t: ^testing.T, got, want: string) {
	if got == want {return}
	i := 0
	for i < len(got) && i < len(want) && got[i] == want[i] {
		i += 1
	}
	lo := max(i - 20, 0)
	testing.expectf(
		t,
		false,
		"bytes differ: length %d vs %d, first difference at %d\n  got:  %q\n  want: %q",
		len(got),
		len(want),
		i,
		got[lo:min(i + 40, len(got))],
		want[lo:min(i + 40, len(want))],
	)
}

RUST_CASES :: #load("testdata/rust_cases.txt", string)

golden_case :: proc(name: string) -> string {
	prefix := strings.concatenate({name, ":"}, context.temp_allocator)
	for line in strings.split_lines(RUST_CASES, context.temp_allocator) {
		if strings.has_prefix(line, prefix) {return line[len(prefix):]}
	}
	return ""
}

// ---------------------------------------------------------------------------------------
// Well-formedness: elements nest, attributes are double quoted, no raw `<` or `>` in text or
// values, every `&` starts one of the five predefined entities.
// ---------------------------------------------------------------------------------------

entity_len :: proc(s: string) -> int {
	for e in ([]string{"&amp;", "&lt;", "&gt;", "&quot;", "&apos;"}) {
		if strings.has_prefix(s, e) {return len(e)}
	}
	return 0
}

is_name_byte :: proc(b: byte) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9')
}

is_attr_byte :: proc(b: byte) -> bool {
	return is_name_byte(b) || b == '-' || b == ':'
}

xml_wellformed :: proc(s: string) -> bool {
	stack: [64]string
	depth := 0
	i := 0
	n := len(s)
	if n == 0 || s[0] != '<' {return false}
	for i < n {
		if s[i] != '<' {
			if depth == 0 {return false}
			for i < n && s[i] != '<' {
				if s[i] == '>' {return false}
				if s[i] == '&' {
					k := entity_len(s[i:])
					if k == 0 {return false}
					i += k
					continue
				}
				i += 1
			}
			continue
		}
		i += 1
		if i >= n {return false}
		if s[i] == '/' {
			i += 1
			e := i
			for e < n && is_name_byte(s[e]) {e += 1}
			if e == i || e >= n || s[e] != '>' {return false}
			if depth == 0 || stack[depth - 1] != s[i:e] {return false}
			depth -= 1
			i = e + 1
			if depth == 0 && i != n {return false}
			continue
		}
		e := i
		for e < n && is_name_byte(s[e]) {e += 1}
		if e == i {return false}
		name := s[i:e]
		i = e
		for {
			if i >= n {return false}
			if s[i] == '>' {
				if depth >= len(stack) {return false}
				stack[depth] = name
				depth += 1
				i += 1
				break
			}
			if s[i] == '/' {
				if i + 1 >= n || s[i + 1] != '>' {return false}
				i += 2
				if depth == 0 && i != n {return false}
				break
			}
			if s[i] != ' ' {return false}
			i += 1
			a := i
			for a < n && is_attr_byte(s[a]) {a += 1}
			if a == i || a + 1 >= n || s[a] != '=' || s[a + 1] != '"' {return false}
			i = a + 2
			for {
				if i >= n {return false}
				c := s[i]
				if c == '"' {
					i += 1
					break
				}
				if c == '<' || c == '>' {return false}
				if c == '&' {
					k := entity_len(s[i:])
					if k == 0 {return false}
					i += k
					continue
				}
				i += 1
			}
		}
	}
	return depth == 0
}

@(test)
wellformed_checker_accepts_and_rejects :: proc(t: ^testing.T) {
	testing.expect(t, xml_wellformed("<svg a=\"1\"><path d=\"M0 0 \"/><text>x&amp;y</text></svg>"), "valid")
	bad := []string {
		"",
		"<svg>",
		"<svg></path>",
		"<svg a=1></svg>",
		"<svg a=\"<\"></svg>",
		"<svg a=\"&\"></svg>",
		"<svg><text>a&b</text></svg>",
		"<svg><text>a>b</text></svg>",
		"<svg></svg>trailing",
		"<svg a=\"x\"b=\"y\"></svg>",
	}
	for s in bad {
		testing.expect(t, !xml_wellformed(s), s)
	}
}

// ---------------------------------------------------------------------------------------
// Rust bytes: the two svg.rs unit tests and a rich scene.
// ---------------------------------------------------------------------------------------

Case3 :: struct {
	cmds1:        [5]dg.Path_Cmd,
	cmds2:        [2]dg.Path_Cmd,
	paths:        [2]dg.Path_Def,
	ports:        [2]dg.Port_Def,
	slots:        [2]dg.Label_Slot_Def,
	shapes:       [1]dg.Shape_Def,
	cat:          dg.Shape_Catalog,
	scenes:       [1]edit.Scene,
	doc:          edit.Doc,
	dash:         [2]f64,
	styles:       [2]edit.Style_Class,
	l_bot:        [1]edit.Label_Entry,
	l_top:        [1]edit.Label_Entry,
	els:          [4]edit.Element,
	wps:          [1][2]f64,
	conns:        [2]edit.Connector,
	shape_styles: [1]Shape_Style,
	sess:         edit.Session,
}

// The rich scene of the Rust oracle: rotation, flip, quad/cubic/arc/close, lighten and
// darken-less fills, class cycle, attached orthogonal avoidance, manual waypoints, a missing
// shape, a hidden element, skipped label slots and every XML metacharacter.
case3_open :: proc(c: ^Case3) -> bool {
	c.cmds1 = {
		{kind = .Move_To, c = {dg.coord_lit(10), dg.coord_lit(10), {}, {}, {}, {}}},
		{kind = .Quad_Bez_To, c = {dg.coord_lit(50), dg.coord_lit(0), dg.coord_lit(90), dg.coord_lit(10), {}, {}}},
		{kind = .Cubic_Bez_To, c = {dg.coord_lit(100), dg.coord_lit(40), dg.coord_lit(100), dg.coord_lit(60), dg.coord_lit(90), dg.coord_lit(90)}},
		{kind = .Arc_To, c = {dg.coord_lit(20), dg.coord_lit(15), dg.coord_lit(0), dg.coord_lit(13500000), {}, {}}},
		{kind = .Close},
	}
	c.cmds2 = {
		{kind = .Move_To, c = {dg.coord_lit(20), dg.coord_lit(20), {}, {}, {}, {}}},
		{kind = .Ln_To, c = {dg.coord_lit(80), dg.coord_lit(80), {}, {}, {}, {}}},
	}
	c.paths[0] = dg.Path_Def {
		w    = i64(100),
		h    = i64(100),
		fill = .Lighten,
		cmds = c.cmds1[:],
	}
	c.paths[1] = dg.Path_Def {
		w         = i64(100),
		h         = i64(100),
		fill      = .Darken_Less,
		no_stroke = true,
		cmds      = c.cmds2[:],
	}
	c.ports = {
		{id = "r", x = dg.coord_var("w"), y = dg.coord_var("vc"), dir = dg.coord_lit(0)},
		{id = "l", x = dg.coord_lit(0), y = dg.coord_var("vc"), dir = dg.coord_lit(10800000)},
	}
	c.slots = {
		{id = "top", rect = dg.Text_Rect_Def{l = dg.coord_lit(0), t = dg.coord_lit(0), r = dg.coord_var("w"), b = dg.coord_lit(3000)}},
		{id = "bot", rect = dg.Text_Rect_Def{l = dg.coord_lit(0), t = dg.coord_lit(7000), r = dg.coord_var("w"), b = dg.coord_var("h")}},
	}
	c.shapes[0] = dg.Shape_Def {
		id             = "rich",
		default_size   = {100, 100},
		style_defaults = dg.Visual_Style{stroke_width = 2.5},
		ports          = c.ports[:],
		label_slots    = c.slots[:],
		path_lst       = c.paths[:],
	}
	c.cat = dg.Shape_Catalog {
		shapes = c.shapes[:],
	}
	c.doc = edit.doc_new_value("d", "D", &c.scenes)
	c.dash = {3, 1.5}
	c.styles[0] = edit.Style_Class {
		id      = "p",
		extends = "c",
		style   = edit.Visual_Style {
			stroke = "#445566",
			stroke_cap = "ro\"und",
			stroke_join = "mi<ter",
			stroke_miter_limit = 4.5,
			stroke_dash_array = c.dash[:],
			stroke_dash_offset = 0.25,
			opacity = 0.8,
			color = "#a&b",
			font_size = 14.0,
			font_family = "A'B",
		},
	}
	c.styles[1] = edit.Style_Class {
		id      = "c",
		extends = "p",
		style   = edit.Visual_Style{stroke = "#778899"},
	}
	c.doc.styles = c.styles[:]
	c.l_bot[0] = {"bot", "B<>&\"'"}
	c.l_top[0] = {"top", "T"}
	c.els = {
		{id = "e2", shape = "rich", x = 200, y = 10, w = 80, h = 60, rot = 30, flip_x = true, z = "a", class = "c", labels = c.l_bot[:], locked = true},
		{id = "e1", shape = "rich", x = 10, y = 20, w = 100, h = 80, z = "a", labels = c.l_top[:]},
		{id = "miss", shape = "unknown", x = 50, y = 150, w = 40, h = 30, z = "b"},
		{id = "hid", shape = "rich", x = 0, y = 0, w = 10, h = 10, z = "0", hidden = true},
	}
	c.doc.elements = c.els[:]
	c.wps[0] = {0.5, 10}
	c.conns = {
		{
			id = "c1",
			from = edit.Attached_Ep{el = "e1", port = "r"},
			to = edit.Attached_Ep{el = "e2", port = "l"},
			routing = .Orthogonal,
			avoid = true,
			heads = dg.Arrowheads{start = dg.Arrowhead_Kind.Dot, end = dg.Arrowhead_Kind.Crow_Foot},
			label = "L<&>",
			label_pos = 0.25,
			label_offset = [2]f64{5, -3},
			z = "a",
			style = edit.Visual_Style{stroke_width = -2.0},
		},
		{
			id = "c2",
			from = edit.Free_Ep{pt = {0, 0}},
			to = edit.Free_Ep{pt = {50, 50}},
			routing = .Manual,
			waypoints = c.wps[:],
			heads = dg.Arrowheads{start = dg.Arrowhead_Kind.Diamond, end = dg.Arrowhead_Kind.Diamond_Open},
			z = "b",
		},
	}
	c.doc.connectors = c.conns[:]
	c.shape_styles[0] = Shape_Style{"rich", edit.Visual_Style{fill = "#808080", stroke = "#112233", stroke_width = 2.5}}
	return edit.session_init(&c.sess, &c.doc, &c.cat, context.allocator) == .Ok
}

case3_options :: proc(c: ^Case3) -> Options {
	return Options{padding = 8.0, background = "bg\"<&>'", shape_styles = c.shape_styles[:]}
}

@(test)
rust_unit_test_scenes_match_rust_bytes :: proc(t: ^testing.T) {
	{
		r: Rig
		labels := [1]edit.Label_Entry{{"main", "<&>\"'"}}
		els := [1]edit.Element{{id = "e", shape = "s", x = 0, y = 0, w = 100, h = 100, z = "a", labels = labels[:]}}
		shapes := [1]dg.Shape_Def{diag_shape()}
		testing.expect(t, rig_open(&r, shapes[:], els[:], nil), "session")
		got, st := rig_export(&r, {})
		rig_close(&r)
		testing.expect_value(t, st, Status.Ok)
		expect_bytes(t, got, golden_case("CASE1"))
	}
	{
		r: Rig
		els := [1]edit.Element{{id = "e", shape = "s", x = 0, y = 0, w = 100, h = 100, z = "a"}}
		shapes := [1]dg.Shape_Def{inset_shape()}
		testing.expect(t, rig_open(&r, shapes[:], els[:], nil), "session")
		got, st := rig_export(&r, {padding = 0.0})
		rig_close(&r)
		testing.expect_value(t, st, Status.Ok)
		expect_bytes(t, got, golden_case("CASE2A"))
	}
	{
		r: Rig
		conns := [1]edit.Connector {
			{id = "c", from = edit.Free_Ep{pt = {0, 0}}, to = edit.Free_Ep{pt = {100, 0}}, heads = dg.Arrowheads{end = dg.Arrowhead_Kind.Bar}, style = edit.Visual_Style{stroke_width = 2.0}, z = "a"},
		}
		shapes := [1]dg.Shape_Def{inset_shape()}
		testing.expect(t, rig_open(&r, shapes[:], nil, conns[:]), "session")
		got, st := rig_export(&r, {padding = 0.0})
		rig_close(&r)
		testing.expect_value(t, st, Status.Ok)
		expect_bytes(t, got, golden_case("CASE2B"))
	}
}

@(test)
rich_scene_matches_rust_bytes :: proc(t: ^testing.T) {
	c: Case3
	testing.expect(t, case3_open(&c), "session")
	defer edit.session_destroy(&c.sess)
	out, st := export_svg(edit.snapshot(&c.sess), case3_options(&c), context.allocator)
	defer svg_destroy(&out)
	testing.expect_value(t, st, Status.Ok)
	got := string(out.bytes)
	expect_bytes(t, got, golden_case("CASE3"))
	testing.expect(t, xml_wellformed(got), "rich scene is well formed")
	// Skipped slots keep the connector-inclusive paint order and the slot index.
	testing.expect(t, strings.contains(got, "<clipPath id=\"clip-1-0\">"), got)
	testing.expect(t, strings.contains(got, "<clipPath id=\"clip-2-1\">"), got)
	testing.expect(t, !strings.contains(got, "clip-1-1") && !strings.contains(got, "clip-2-0"), got)
}

// ---------------------------------------------------------------------------------------
// Numbers: exact halfway values and the formatter against the Go-style shortest digits.
// ---------------------------------------------------------------------------------------

Tie_Case :: struct {
	bits: u64,
	text: string,
}

// Rust 1.100.1 `{}` output for every bit pattern on which round-half-even shortest formatting
// (Odin strconv) differs from Rust; recorded from the byte-for-byte oracle numbers.rs.
RUST_TIES := [17]Tie_Case {
	{0x3e60000000000000, "0.000000029802322387695313"},
	{0x4300000000000002, "562949953421312.3"},
	{0x4310000000000001, "1125899906842624.3"},
	{0x4318000000000001, "1688849860263936.3"},
	{0xc310000000000001, "-1125899906842624.3"},
	{0x42ee771782290d54, "267974754781290.63"},
	{0xc3020a19a02f6f22, "-634706844839396.3"},
	{0xc3199f926d5329e1, "-1803081416493688.3"},
	{0x4311e9f4b1617c09, "1260577940332290.3"},
	{0xc310fb787a1ecdfd, "-1195023622714239.3"},
	{0x430be2f999575e32, "981173252320198.3"},
	{0xc2a8e4cd7649c1a0, "-13685489345760.813"},
	{0xc315ef5a533cab89, "-1543536433375970.3"},
	{0x42d89c44afd15c88, "108237785351538.13"},
	{0xc31ae338aee9c3e5, "-1892045496676601.3"},
	{0xc3162130e9702785, "-1557235861555681.3"},
	{0xc3066947c54233f2, "-788525807584894.3"},
}

@(test)
number_exact_halfway_ties_round_up_like_rust :: proc(t: ^testing.T) {
	for c in RUST_TIES {
		s, st := num_string(transmute(f64)c.bits)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, s, c.text)
	}
	// Named values: 2^-25 and the three .25/.625 quarter ties from the parity gate.
	two_m25, _ := num_string(1.0 / 33554432.0)
	testing.expect_value(t, two_m25, "0.000000029802322387695313")
	q1, _ := num_string(562949953421312.25)
	testing.expect_value(t, q1, "562949953421312.3")
	q2, _ := num_string(-1125899906842624.25)
	testing.expect_value(t, q2, "-1125899906842624.3")
	q3, _ := num_string(267974754781290.625)
	testing.expect_value(t, q3, "267974754781290.63")
	// Neighbours of a tie are not ties and keep the plain shortest digits.
	n1, _ := num_string(transmute(f64)u64(0x4300000000000001))
	testing.expect_value(t, n1, "562949953421312.1")
	n2, _ := num_string(transmute(f64)u64(0x4300000000000003))
	testing.expect_value(t, n2, "562949953421312.4")
}

zeros_text :: proc(prefix: string, zeros: int, digits: string) -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, prefix)
	for _ in 0 ..< zeros {strings.write_byte(&sb, '0')}
	strings.write_string(&sb, digits)
	return strings.to_string(sb)
}

@(test)
number_extremes_and_specials_match_rust :: proc(t: ^testing.T) {
	Case :: struct {
		bits: u64,
		text: string,
	}
	cases := []Case {
		{0x0000000000000000, "0"},
		{0x8000000000000000, "-0"},
		{0x3fb999999999999a, "0.1"},
		{0x3fd3333333333334, "0.30000000000000004"},
		{0x4340000000000000, "9007199254740992"},
		{0x433fffffffffffff, "9007199254740991"},
		{0x4330000000000001, "4503599627370497"},
		{0x444b1ae4d6e2ef50, "1000000000000000000000"},
		{0x44b52d02c7e14af6, "100000000000000000000000"},
		{0x44b52d02c7e14af7, "100000000000000010000000"},
		{0x44b52d02c7e14af5, "99999999999999970000000"},
		{0x0000000000000001, zeros_text("0.", 323, "5")},
		{0x8000000000000001, zeros_text("-0.", 323, "5")},
		{0x0000000000000002, zeros_text("0.", 322, "1")},
		{0x0000000000000003, zeros_text("0.", 322, "15")},
		{0x000fffffffffffff, zeros_text("0.", 307, "2225073858507201")},
		{0x0010000000000000, zeros_text("0.", 307, "22250738585072014")},
		{0x0008000000000000, zeros_text("0.", 307, "11125369292536007")},
	}
	for c in cases {
		s, st := num_string(transmute(f64)c.bits)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, s, c.text)
	}
	// 2^1023 and its successor: shortest digits then positional zeros, 308 digits in all.
	s1, _ := num_string(transmute(f64)u64(0x7fe0000000000000))
	testing.expect_value(t, s1, zeros_text("898846567431158", 293, ""))
	s2, _ := num_string(transmute(f64)u64(0x7fe0000000000001))
	testing.expect_value(t, s2, zeros_text("8988465674311582", 292, ""))
	mx, _ := num_string(transmute(f64)u64(0x7fefffffffffffff))
	testing.expect_value(t, mx, zeros_text("17976931348623157", 292, ""))
}

// For every seeded finite pattern the formatter has the same length as the half-even shortest
// formatter and differs from it only on an exact tie, where it is one unit of the last digit up.
// Also sweeps every exponent with boundary mantissas.
check_against_ryu :: proc(t: ^testing.T, bits: u64, diffs: ^int) {
	v := transmute(f64)bits
	if v - v != 0 {return}
	mine, st := num_string(v)
	testing.expect_value(t, st, Status.Ok)
	tmp: [400]byte
	ref := strconv.write_float(tmp[:], v, 'f', -1, 64, {})
	testing.expect_value(t, len(mine), len(ref))
	if mine == ref {return}
	diffs^ += 1
	last := len(ref) - 1
	same_prefix := len(mine) == len(ref) && mine[:last] == ref[:last]
	testing.expectf(t, same_prefix && mine[last] == ref[last] + 1, "bits %x: %s vs half-even %s", bits, mine, ref)
}

@(test)
number_matches_shortest_digits_except_exact_ties :: proc(t: ^testing.T) {
	diffs := 0
	state := u64(0x123456789abcdef0)
	for _ in 0 ..< 20000 {
		state += 0x9e3779b97f4a7c15
		z := state
		z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
		z = (z ~ (z >> 27)) * 0x94d049bb133111eb
		z = z ~ (z >> 31)
		check_against_ryu(t, z, &diffs)
	}
	for e in u64(0) ..< 2047 {
		base := e << 52
		for m in ([]u64{0, 1, 2, 3, 0x000fffffffffffff, 0x0008000000000000, 0x0008000000000001}) {
			check_against_ryu(t, base | m, &diffs)
			check_against_ryu(t, base | m | (u64(1) << 63), &diffs)
		}
	}
	for c in RUST_TIES {
		check_against_ryu(t, c.bits, &diffs)
	}
	testing.expect(t, diffs >= len(RUST_TIES), "the known ties are among the differences")
}

@(test)
number_buffer_is_bounded :: proc(t: ^testing.T) {
	buf: [NUM_MAX]byte
	for bits in ([]u64{1, 0x000fffffffffffff, 0x0010000000000000, 0x7fefffffffffffff, 0xffefffffffffffff, 0x8000000000000001}) {
		n, ok := format_f64(buf[:], transmute(f64)bits)
		testing.expect(t, ok && n > 0 && n <= 326 + 1, "longest f64 text fits")
	}
	small: [8]byte
	_, ok := format_f64(small[:], 1.5)
	testing.expect(t, !ok, "a short buffer is refused, not overrun")
}

// ---------------------------------------------------------------------------------------
// XML: every string sink, safe bytes and rejected bytes.
// ---------------------------------------------------------------------------------------

Sink :: enum {
	Fill,
	Stroke,
	Cap,
	Join,
	Color,
	Font,
	Label,
	Class_Fill,
	Conn_Stroke,
	Conn_Label,
	Background,
}

// One element (text slot "main") and one connector with the injected text in exactly one sink.
sink_export :: proc(sink: Sink, text: string) -> (string, Status) {
	st: edit.Visual_Style
	cst: edit.Visual_Style
	lab: [1]edit.Label_Entry = {{"main", "t"}}
	clabel: Maybe(string)
	bg: Maybe(string)
	cls: [1]edit.Style_Class
	class: Maybe(string)
	switch sink {
	case .Fill:
		st.fill = text
	case .Stroke:
		st.stroke = text
	case .Cap:
		st.stroke_cap = text
	case .Join:
		st.stroke_join = text
	case .Color:
		st.color = text
	case .Font:
		st.font_family = text
	case .Label:
		lab[0].value = text
	case .Class_Fill:
		cls[0] = edit.Style_Class {
			id    = "k",
			style = edit.Visual_Style{fill = text},
		}
		class = "k"
	case .Conn_Stroke:
		cst.stroke = text
	case .Conn_Label:
		clabel = text
	case .Background:
		bg = text
	}
	els := [1]edit.Element{{id = "e", shape = "s", w = 100, h = 100, z = "a", labels = lab[:], style = st, class = class}}
	conns := [1]edit.Connector {
		{id = "c", from = edit.Free_Ep{pt = {0, 200}}, to = edit.Free_Ep{pt = {100, 200}}, heads = dg.Arrowheads{end = dg.Arrowhead_Kind.Arrow}, style = cst, label = clabel, z = "b"},
	}
	shapes := [1]dg.Shape_Def{diag_shape()}
	styles: []edit.Style_Class
	if sink == .Class_Fill {styles = cls[:]}
	r: Rig
	if !rig_open(&r, shapes[:], els[:], conns[:], styles) {return "", .Invalid_Input}
	defer rig_close(&r)
	return rig_export(&r, Options{background = bg})
}

INJECT :: "a\"b'<c>&d &amp; 日本\t\n語"
INJECT_ESC :: "a&quot;b&apos;&lt;c&gt;&amp;d &amp;amp; 日本\t\n語"

@(test)
every_string_sink_is_escaped_and_well_formed :: proc(t: ^testing.T) {
	for sink in Sink {
		out, st := sink_export(sink, INJECT)
		testing.expect_value(t, st, Status.Ok)
		testing.expect(t, xml_wellformed(out), out)
		want: string
		switch sink {
		case .Fill, .Class_Fill:
			want = "fill=\"" + INJECT_ESC + "\" stroke=\"#000000\""
		case .Stroke:
			want = " stroke=\"" + INJECT_ESC + "\""
		case .Cap:
			want = "stroke-linecap=\"" + INJECT_ESC + "\""
		case .Join:
			want = "stroke-linejoin=\"" + INJECT_ESC + "\""
		case .Color:
			want = "fill=\"" + INJECT_ESC + "\" text-anchor=\"middle\""
		case .Font:
			want = "font-family=\"" + INJECT_ESC + "\""
		case .Label, .Conn_Label:
			want = ">" + INJECT_ESC + "</text>"
		case .Conn_Stroke:
			want = "fill=\"none\" stroke=\"" + INJECT_ESC + "\"/>"
		case .Background:
			want = "fill=\"" + INJECT_ESC + "\"/>"
		}
		testing.expectf(t, strings.contains(out, want), "sink %v missing %q in %q", sink, want, out)
		// The raw injection never survives anywhere.
		testing.expect(t, !strings.contains(out, "a\"b"), out)
		testing.expect(t, !strings.contains(out, "<c>"), out)
	}
}

@(test)
every_string_sink_rejects_invalid_xml :: proc(t: ^testing.T) {
	bad := []string{"x\x00y", "x\x08y", "x\xffy", "x\xc0\xafy", "x\xed\xa0\x80y", "x\xef\xbf\xbey", "x\xef\xbf\xbfy", "x\xf4\x90\x80\x80y"}
	for sink in Sink {
		for s in bad {
			out, st := sink_export(sink, s)
			testing.expectf(t, st == .Invalid_XML, "sink %v input %q: status %v", sink, s, st)
			testing.expect_value(t, out, "")
		}
	}
}

@(test)
valid_boundary_text_is_accepted_in_every_sink :: proc(t: ^testing.T) {
	ok := []string{"x\u0009\u000a\u000dy", "�", "", "\U00010000", "\U0010ffff", "퟿", "\u007f"}
	for sink in Sink {
		for s in ok {
			out, st := sink_export(sink, s)
			testing.expectf(t, st == .Ok, "sink %v input %q: status %v", sink, s, st)
			testing.expect(t, xml_wellformed(out), out)
		}
	}
}

// Documented parity exception: svg.rs would copy these through and produce malformed XML.
@(test)
unsafe_xml_is_a_documented_parity_exception :: proc(t: ^testing.T) {
	out, st := sink_export(.Label, "ok\x01bad")
	testing.expect_value(t, st, Status.Invalid_XML)
	testing.expect_value(t, len(out), 0)
	// Entity-looking text is data, not markup: it is escaped again, exactly like Rust.
	out2, st2 := sink_export(.Label, "&lt;&#x41;&amp;")
	testing.expect_value(t, st2, Status.Ok)
	testing.expect(t, strings.contains(out2, ">&amp;lt;&amp;#x41;&amp;amp;</text>"), out2)
}

// ---------------------------------------------------------------------------------------
// Snapshot consistency.
// ---------------------------------------------------------------------------------------

expect_rejected :: proc(t: ^testing.T, snap: edit.Snapshot, what: string) {
	rejected, rst := export_svg(snap, {}, context.allocator)
	testing.expectf(t, rst == .Invalid_Input, "%s: status %v", what, rst)
	testing.expectf(t, len(rejected.bytes) == 0, "%s: bytes returned", what)
}

@(test)
inconsistent_snapshots_are_rejected :: proc(t: ^testing.T) {
	styles := [1]edit.Style_Class{{id = "k", style = edit.Visual_Style{fill = "#111111"}}}
	els := [1]edit.Element{{id = "e", shape = "s", w = 10, h = 10, z = "a"}}
	conns := [1]edit.Connector{{id = "c", from = edit.Free_Ep{pt = {0, 0}}, to = edit.Free_Ep{pt = {5, 5}}, z = "b"}}
	shapes := [1]dg.Shape_Def{diag_shape()}
	r: Rig
	testing.expect(t, rig_open(&r, shapes[:], els[:], conns[:], styles[:]), "session")
	defer rig_close(&r)
	good := edit.snapshot(&r.sess)
	good_out, st := export_svg(good, {}, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	svg_destroy(&good_out)

	// Missing projection or document.
	s1 := good
	s1.geo = nil
	expect_rejected(t, s1, "nil geo")
	s2 := good
	s2.doc = nil
	expect_rejected(t, s2, "nil doc")

	// Counts differ.
	g := good.geo^
	g.elements = g.elements[:0]
	s3 := good
	s3.geo = &g
	expect_rejected(t, s3, "element count")
	g = good.geo^
	g.connectors = g.connectors[:0]
	s3.geo = &g
	expect_rejected(t, s3, "connector count")
	g = good.geo^
	g.styles = g.styles[:0]
	s3.geo = &g
	expect_rejected(t, s3, "style count")
	g = good.geo^
	g.scenes = g.scenes[:0]
	s3.geo = &g
	expect_rejected(t, s3, "scene count")

	// Same counts, different IDs: each record kind.
	g = good.geo^
	el2 := [1]dg.Element{good.geo.elements[0]}
	el2[0].id = "other"
	g.elements = el2[:]
	s3.geo = &g
	expect_rejected(t, s3, "element id")
	g = good.geo^
	cn2 := [1]dg.Connector{good.geo.connectors[0]}
	cn2[0].id = "other"
	g.connectors = cn2[:]
	s3.geo = &g
	expect_rejected(t, s3, "connector id")
	g = good.geo^
	st2 := [1]dg.Style_Class{good.geo.styles[0]}
	st2[0].id = "other"
	g.styles = st2[:]
	s3.geo = &g
	expect_rejected(t, s3, "style id")
	g = good.geo^
	sc2 := [1]dg.Scene{{id = "other"}}
	g.scenes = sc2[:]
	s3.geo = &g
	expect_rejected(t, s3, "scene id")
	// The rejected scene id would otherwise have silently become the default scene.
	_, st = export_svg(s3, {scene = "other"}, context.allocator)
	testing.expect_value(t, st, Status.Invalid_Input)

	// Non-finite padding.
	nan := transmute(f64)u64(0x7ff8000000000000)
	_, st = export_svg(good, {padding = nan}, context.allocator)
	testing.expect_value(t, st, Status.Invalid_Input)
	_, st = export_svg(good, {padding = transmute(f64)u64(0x7ff0000000000000)}, context.allocator)
	testing.expect_value(t, st, Status.Invalid_Input)

	// No allocator.
	out, ast := export_svg(good, {}, mem.Allocator{})
	testing.expect_value(t, ast, Status.Invalid_Input)
	testing.expect_value(t, len(out.bytes), 0)
}

@(test)
shape_style_width_must_match_catalog_bits :: proc(t: ^testing.T) {
	cmds := [2]dg.Path_Cmd {
		{kind = .Move_To, c = {dg.coord_lit(0), dg.coord_lit(0), {}, {}, {}, {}}},
		{kind = .Ln_To, c = {dg.coord_lit(10), dg.coord_lit(10), {}, {}, {}, {}}},
	}
	paths := [1]dg.Path_Def{{cmds = cmds[:]}}
	shapes := [2]dg.Shape_Def {
		{id = "zero", default_size = {10, 10}, style_defaults = dg.Visual_Style{stroke_width = 0.0}, path_lst = paths[:]},
		{id = "plain", default_size = {10, 10}, path_lst = paths[:]},
	}
	els := [1]edit.Element{{id = "e", shape = "zero", w = 10, h = 10, z = "a"}}
	r: Rig
	testing.expect(t, rig_open(&r, shapes[:], els[:], nil), "session")
	defer rig_close(&r)
	neg_zero := transmute(f64)u64(0x8000000000000000)
	pos := []Shape_Style{{"zero", edit.Visual_Style{stroke_width = 0.0}}}
	_, st := rig_export(&r, {shape_styles = pos})
	testing.expect_value(t, st, Status.Ok)
	neg := []Shape_Style{{"zero", edit.Visual_Style{stroke_width = neg_zero}}}
	out, st2 := rig_export(&r, {shape_styles = neg})
	testing.expect_value(t, st2, Status.Invalid_Input)
	testing.expect_value(t, out, "")
	// A width where the catalog has none, and no width where it has one.
	extra := []Shape_Style{{"plain", edit.Visual_Style{stroke_width = 1.0}}}
	_, st3 := rig_export(&r, {shape_styles = extra})
	testing.expect_value(t, st3, Status.Invalid_Input)
	missing := []Shape_Style{{"zero", edit.Visual_Style{}}}
	_, st4 := rig_export(&r, {shape_styles = missing})
	testing.expect_value(t, st4, Status.Invalid_Input)
}

@(test)
nil_catalog_is_an_empty_catalog :: proc(t: ^testing.T) {
	els := [1]edit.Element{{id = "e", shape = "s", x = 5, y = 6, w = 40, h = 30, z = "a"}}
	conns := [1]edit.Connector {
		{id = "c", from = edit.Attached_Ep{el = "e", port = "p"}, to = edit.Free_Ep{pt = {200, 100}}, heads = dg.Arrowheads{end = dg.Arrowhead_Kind.Arrow}, z = "b"},
	}
	r: Rig
	testing.expect(t, rig_open(&r, nil, els[:], conns[:]), "session")
	defer rig_close(&r)
	with_empty, st := rig_export(&r, {})
	testing.expect_value(t, st, Status.Ok)
	snap := edit.snapshot(&r.sess)
	snap.catalog = nil
	out, nst := export_svg(snap, {}, context.allocator)
	defer svg_destroy(&out)
	testing.expect_value(t, nst, Status.Ok)
	expect_bytes(t, string(out.bytes), with_empty)
	testing.expect(t, strings.contains(with_empty, "stroke-dasharray=\"4,4\""), "missing shape fallback")
	// Supplemental styles for an unknown shape are refused with no catalog.
	_, sst := export_svg(snap, {shape_styles = []Shape_Style{{"s", {}}}}, context.allocator)
	testing.expect_value(t, sst, Status.Invalid_Input)
}

// ---------------------------------------------------------------------------------------
// Geometry: direct path data, flips, contours and the connector/arrowhead matrix.
// ---------------------------------------------------------------------------------------

path_string :: proc(cmds: []dg.Eval_Cmd) -> (string, Status) {
	w := Writer {
		alloc = context.temp_allocator,
	}
	path_data(&w, cmds)
	return string(w.buf[:w.n]), w.status
}

@(test)
path_data_commands_and_arc_flags :: proc(t: ^testing.T) {
	cmds := []dg.Eval_Cmd {
		{kind = .Move_To, p = {1, 2}},
		{kind = .Line_To, p = {3, 4}},
		{kind = .Quad_To, c1 = {5, 6}, p = {7, 8}},
		{kind = .Cubic_To, c1 = {1.5, 2.5}, c2 = {3.5, 4.5}, p = {5.5, 6.5}},
		{kind = .Close},
		{kind = .Move_To, p = {-0.25, 0}},
		{kind = .Close},
	}
	s, st := path_string(cmds)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, s, "M1 2 L3 4 Q5 6 7 8 C1.5 2.5 3.5 4.5 5.5 6.5 Z M-0.25 0 Z ")

	// Arc: absolute radii, rotation 0, large flag for |sweep| > pi, sweep flag for sweep >= 0.
	PI :: 3.14159265358979323846264338327950288
	above_pi := transmute(f64)(transmute(u64)f64(PI) + 1)
	below_pi := transmute(f64)(transmute(u64)f64(PI) - 1)
	Arc :: struct {
		sweep: f64,
		text:  string,
	}
	arcs := []Arc {
		{PI, "A5 6 0 0 1 1 2 "}, // exactly +pi: not large, positive
		{-PI, "A5 6 0 0 0 1 2 "}, // exactly -pi: not large, negative
		{above_pi, "A5 6 0 1 1 1 2 "},
		{-above_pi, "A5 6 0 1 0 1 2 "},
		{below_pi, "A5 6 0 0 1 1 2 "},
		{-below_pi, "A5 6 0 0 0 1 2 "},
		{0, "A5 6 0 0 1 1 2 "}, // zero sweep counts as positive
		{transmute(f64)u64(0x8000000000000000), "A5 6 0 0 1 1 2 "}, // -0 >= 0
		{7, "A5 6 0 1 1 1 2 "},
		{-7, "A5 6 0 1 0 1 2 "},
	}
	for a in arcs {
		one := []dg.Eval_Cmd{{kind = .Arc_To, radii = {-5, -6}, p = {1, 2}, sweep_rad = a.sweep}}
		got_arc, arc_st := path_string(one)
		testing.expect_value(t, arc_st, Status.Ok)
		testing.expectf(t, got_arc == a.text, "sweep %v: got %q want %q", a.sweep, got_arc, a.text)
	}
	// Negative-zero radius prints as 0 (Rust abs), never "-0".
	z := []dg.Eval_Cmd{{kind = .Arc_To, radii = {transmute(f64)u64(0x8000000000000000), -0.5}, p = {0, 0}, sweep_rad = 1}}
	zs, _ := path_string(z)
	testing.expect_value(t, zs, "A0 0.5 0 0 1 0 0 ")
	// A non-finite sweep is refused for direct callers.
	bad := []dg.Eval_Cmd{{kind = .Arc_To, radii = {1, 1}, p = {0, 0}, sweep_rad = transmute(f64)u64(0x7ff8000000000000)}}
	_, bst := path_string(bad)
	testing.expect_value(t, bst, Status.Geometry)
}

CONTOUR_CMDS := [6]dg.Path_Cmd {
	{kind = .Move_To, c = {dg.coord_lit(0), dg.coord_lit(0), {}, {}, {}, {}}},
	{kind = .Ln_To, c = {dg.coord_var("w"), dg.coord_lit(0), {}, {}, {}, {}}},
	{kind = .Close},
	{kind = .Move_To, c = {dg.coord_lit(0), dg.coord_var("h"), {}, {}, {}, {}}},
	{kind = .Ln_To, c = {dg.coord_var("w"), dg.coord_var("h"), {}, {}, {}, {}}},
	{kind = .Close},
}
CONTOUR_PATHS := [1]dg.Path_Def{{cmds = CONTOUR_CMDS[:]}}

@(test)
flips_and_multiple_contours :: proc(t: ^testing.T) {
	Flip :: struct {
		x, y: bool,
		text: string,
	}
	flips := []Flip {
		{false, false, "<path d=\"M0 0 L100 100 \""},
		{true, false, "<path d=\"M100 0 L0 100 \""},
		{false, true, "<path d=\"M0 100 L100 0 \""},
		{true, true, "<path d=\"M100 100 L0 0 \""},
	}
	for f in flips {
		els := [1]edit.Element{{id = "e", shape = "s", w = 100, h = 100, z = "a", flip_x = f.x, flip_y = f.y}}
		shapes := [1]dg.Shape_Def{diag_shape()}
		r: Rig
		testing.expect(t, rig_open(&r, shapes[:], els[:], nil), "session")
		out, st := rig_export(&r, Options{padding = 0.0})
		rig_close(&r)
		testing.expect_value(t, st, Status.Ok)
		testing.expectf(t, strings.contains(out, f.text), "flip %v/%v: %q", f.x, f.y, out)
		// Width-1 stroke: half a unit on every side of the (0,0)-(100,100) box in any flip.
		testing.expect(t, strings.contains(out, "viewBox=\"-0.5 -0.5 101 101\""), out)
	}
	// Several contours and closes in one path keep their command order.
	{
		els := [1]edit.Element{{id = "e", shape = "c", w = 100, h = 100, z = "a"}}
		shapes := [1]dg.Shape_Def{{id = "c", default_size = {100, 100}, path_lst = CONTOUR_PATHS[:]}}
		r: Rig
		testing.expect(t, rig_open(&r, shapes[:], els[:], nil), "session")
		out, st := rig_export(&r, {})
		rig_close(&r)
		testing.expect_value(t, st, Status.Ok)
		testing.expect(t, strings.contains(out, "<path d=\"M0 0 L100 0 Z M0 100 L100 100 Z \""), out)
	}
}

ALL_KINDS := [10]dg.Arrowhead_Kind{.None, .Arrow, .Triangle, .Dot, .Open, .Diamond, .Diamond_Open, .Circle, .Bar, .Crow_Foot}

Fragment :: struct {
	text: string,
	rect: dg.World_Rect,
	has:  bool,
}

// Rebuilds the bytes of one connector (route path, start head, end head) and its contribution
// to the bounds from the diagram package alone.
connector_fragment :: proc(snap: edit.Snapshot, idx: int, obstacles: []dg.World_Rect, width_attr: string, width: f64) -> (f: Fragment, ok: bool) {
	conn := &snap.geo.connectors[idx]
	sc: dg.Eval_Scratch
	dg.eval_scratch_init(&sc, context.allocator)
	defer dg.eval_scratch_destroy(&sc)
	buf := make([][2]f64, dg.route_capacity(conn), context.temp_allocator)
	route, rst := dg.route_connector(snap.geo, snap.catalog, conn, obstacles, &sc, buf)
	if rst != .Ok || route.count < 0 || route.count > len(buf) {return {}, false}
	pts := buf[:route.count]
	w := Writer {
		alloc = context.temp_allocator,
	}
	put(&w, "<path d=\"")
	for p, i in pts {
		put_byte(&w, 'M' if i == 0 else 'L')
		put_num_sp(&w, p.x)
		put_num_sp(&w, p.y)
	}
	put(&w, "\" fill=\"none\" stroke=\"#000000\"")
	put(&w, width_attr)
	put(&w, "/>")
	wd := dg.rmax(width, 0.0)
	if len(pts) > 0 {
		r0, rok := dg.rect_from_points(pts)
		if !rok {return {}, false}
		f.rect = dg.rect_expand(r0, wd / 2.0)
		f.has = true
		heads := [2]Maybe(dg.Arrowhead_Kind){conn.heads.start, conn.heads.end}
		tips := [2][2]f64{pts[0], pts[len(pts) - 1]}
		dirs := [2][2]f64{route.start_dir, route.end_dir}
		for k in 0 ..< 2 {
			kind, has := heads[k].?
			if !has {continue}
			cmds: [dg.ARROW_MAX_CMDS]dg.Eval_Cmd
			res, hst := dg.arrowhead_geometry(kind, tips[k], dirs[k], width, cmds[:])
			if hst != .Ok {return {}, false}
			if !res.present {continue}
			hp := make([dynamic][2]f64, 0, 0, context.temp_allocator)
			hc := make([dynamic]dg.Contour, 0, 0, context.temp_allocator)
			if !dg.flatten_cmds(cmds[:res.count], &hp, &hc) {return {}, false}
			if len(hp) > 0 {
				hr, hok := dg.rect_from_points(hp[:])
				if !hok {return {}, false}
				f.rect = dg.rect_union(f.rect, dg.rect_expand(hr, wd / 2.0))
			}
			put(&w, "<path d=\"")
			path_data(&w, cmds[:res.count])
			put(&w, "\" fill=\"")
			put(&w, "#000000" if res.filled else "none")
			put(&w, "\" stroke=\"#000000\"")
			put(&w, width_attr)
			put(&w, "/>")
		}
	}
	return Fragment{text = string(w.buf[:w.n]), rect = f.rect, has = f.has}, w.status == .Ok
}

view_box_string :: proc(r: dg.World_Rect) -> string {
	w := Writer {
		alloc = context.temp_allocator,
	}
	put_num(&w, r.min_x, .Geometry)
	put_byte(&w, ' ')
	put_num(&w, r.min_y, .Geometry)
	put_byte(&w, ' ')
	put_num(&w, dg.rect_width(r), .Geometry)
	put_byte(&w, ' ')
	put_num(&w, dg.rect_height(r), .Geometry)
	return string(w.buf[:w.n])
}

// Exports one free-endpoint connector scene with zero padding and compares the whole document.
heads_case :: proc(t: ^testing.T, from, to: [2]f64, routing: dg.Routing_Kind, wps: [][2]f64, heads: dg.Arrowheads, width: Maybe(f64)) {
	conns: [1]edit.Connector
	conns[0] = edit.Connector {
		id        = "c",
		from      = edit.Free_Ep{pt = from},
		to        = edit.Free_Ep{pt = to},
		routing   = routing,
		waypoints = wps,
		heads     = heads,
		z         = "a",
	}
	wd := 1.0
	attr := ""
	if wv, has_w := width.?; has_w {
		conns[0].style = edit.Visual_Style {
			stroke_width = wv,
		}
		wd = wv
		attr = " stroke-width=\"3\""
	}
	shapes := [1]dg.Shape_Def{inset_shape()}
	r: Rig
	if !rig_open(&r, shapes[:], nil, conns[:]) {
		testing.expect(t, false, "session")
		return
	}
	defer rig_close(&r)
	out, st := rig_export(&r, Options{padding = 0.0})
	testing.expect_value(t, st, Status.Ok)
	testing.expect(t, xml_wellformed(out), out)
	frag, fok := connector_fragment(edit.snapshot(&r.sess), 0, nil, attr, wd)
	testing.expect(t, fok, "reference route")
	if !fok || !frag.has {return}
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"")
	strings.write_string(&sb, view_box_string(dg.rect_expand(frag.rect, 0.0)))
	strings.write_string(&sb, "\">")
	strings.write_string(&sb, frag.text)
	strings.write_string(&sb, "</svg>")
	expect_bytes(t, out, strings.to_string(sb))
}

@(test)
every_arrowhead_kind_at_both_ends :: proc(t: ^testing.T) {
	for s in -1 ..< 10 {
		for e in -1 ..< 10 {
			heads: dg.Arrowheads
			if s >= 0 {heads.start = ALL_KINDS[s]}
			if e >= 0 {heads.end = ALL_KINDS[e]}
			heads_case(t, {0, 0}, {100, 40}, .Straight, nil, heads, nil)
		}
	}
	// Stroke width 3 scales every head and widens the bounds.
	for k in ALL_KINDS {
		heads_case(t, {10, 10}, {90, 70}, .Straight, nil, dg.Arrowheads{start = k, end = k}, 3.0)
	}
}

@(test)
route_shapes_and_degenerate_routes :: proc(t: ^testing.T) {
	wps := [2][2]f64{{0.25, 10}, {0.75, -10}}
	combos := [4]dg.Arrowheads {
		{start = dg.Arrowhead_Kind.Arrow, end = dg.Arrowhead_Kind.Open},
		{start = dg.Arrowhead_Kind.Crow_Foot, end = dg.Arrowhead_Kind.Circle},
		{end = dg.Arrowhead_Kind.Triangle},
		{start = dg.Arrowhead_Kind.Bar},
	}
	for h in combos {
		heads_case(t, {0, 0}, {100, 40}, .Orthogonal, nil, h, nil)
		heads_case(t, {0, 0}, {100, 40}, .Manual, wps[:], h, nil)
		heads_case(t, {0, 0}, {0, 80}, .Straight, nil, h, nil) // vertical
		heads_case(t, {0, 0}, {-60, 0}, .Straight, nil, h, nil) // leftward
		heads_case(t, {5, 5}, {5, 5}, .Straight, nil, h, nil) // coincident endpoints
		heads_case(t, {5, 5}, {5, 5}, .Orthogonal, nil, h, nil)
		heads_case(t, {5, 5}, {5, 5}, .Manual, wps[:1], h, nil)
	}
}

// Attached endpoints, a missing element, a missing port and obstacle avoidance: the exported
// connector bytes equal the reference route computed with the same obstacles.
@(test)
attached_endpoints_and_fallbacks :: proc(t: ^testing.T) {
	c: Case3
	testing.expect(t, case3_open(&c), "session")
	defer edit.session_destroy(&c.sess)
	out, st := export_svg(edit.snapshot(&c.sess), case3_options(&c), context.allocator)
	defer svg_destroy(&out)
	testing.expect_value(t, st, Status.Ok)
	snap := edit.snapshot(&c.sess)
	obstacles := make([dynamic]dg.World_Rect, 0, 4, context.temp_allocator)
	for &el in snap.geo.elements {
		if !el.hidden {append(&obstacles, dg.element_world_aabb(&el, 0))}
	}
	// c1 is attached at both ends with orthogonal avoidance; c2 is manual with free endpoints.
	// Widths: c1 has a negative width (-2) which clamps to 0 for geometry and prints as -2.
	f1, ok1 := connector_fragment(snap, 0, obstacles[:], " stroke-width=\"-2\"", -2.0)
	testing.expect(t, ok1, "reference c1")
	testing.expect(t, strings.contains(string(out.bytes), f1.text), f1.text)
	f2, ok2 := connector_fragment(snap, 1, obstacles[:], "", 1.0)
	testing.expect(t, ok2, "reference c2")
	testing.expect(t, strings.contains(string(out.bytes), f2.text), f2.text)

	// Missing element and missing port fall back instead of failing the export.
	conns := [3]edit.Connector {
		{id = "c1", from = edit.Attached_Ep{el = "ghost", port = "p"}, to = edit.Free_Ep{pt = {80, 80}}, heads = dg.Arrowheads{end = dg.Arrowhead_Kind.Arrow}, z = "b"},
		{id = "c2", from = edit.Attached_Ep{el = "e", port = "nope"}, to = edit.Attached_Ep{el = "e", port = "also"}, heads = dg.Arrowheads{start = dg.Arrowhead_Kind.Dot}, z = "c"},
		{id = "c3", from = edit.Attached_Ep{el = "e", port = "nope"}, to = edit.Free_Ep{pt = {200, 20}}, routing = .Orthogonal, avoid = true, z = "d"},
	}
	els := [1]edit.Element{{id = "e", shape = "s", x = 10, y = 10, w = 50, h = 40, z = "a"}}
	shapes := [1]dg.Shape_Def{diag_shape()}
	r: Rig
	testing.expect(t, rig_open(&r, shapes[:], els[:], conns[:]), "session")
	defer rig_close(&r)
	got, gst := rig_export(&r, {})
	testing.expect_value(t, gst, Status.Ok)
	testing.expect(t, xml_wellformed(got), got)
	snap2 := edit.snapshot(&r.sess)
	obst2 := [1]dg.World_Rect{dg.element_world_aabb(&snap2.geo.elements[0], 0)}
	for i in 0 ..< len(conns) {
		frag, fok := connector_fragment(snap2, i, obst2[:], "", 1.0)
		testing.expectf(t, fok, "reference route %d", i)
		testing.expectf(t, strings.contains(got, frag.text), "connector %d fragment missing in %q", i, got)
	}
}

// ---------------------------------------------------------------------------------------
// Scene selection and paint order.
// ---------------------------------------------------------------------------------------

@(test)
paint_order_is_z_then_id_bytes_then_kind :: proc(t: ^testing.T) {
	// Stored shuffled. Each record has a unique starting coordinate so its position in the
	// output identifies it.
	els := [5]edit.Element {
		{id = "z", shape = "s", x = 0, w = 10, h = 10, z = "1"},
		{id = "a", shape = "s", x = 400, w = 10, h = 10, z = "2"},
		{id = "é", shape = "s", x = 100, w = 10, h = 10, z = "1"},
		{id = "m", shape = "s", x = 300, w = 10, h = 10, z = "1"},
		{id = "b", shape = "s", x = 200, w = 10, h = 10, z = "0"},
	}
	conns := [1]edit.Connector{{id = "n", from = edit.Free_Ep{pt = {700, 3}}, to = edit.Free_Ep{pt = {800, 3}}, z = "1"}}
	shapes := [1]dg.Shape_Def{diag_shape()}
	r: Rig
	testing.expect(t, rig_open(&r, shapes[:], els[:], conns[:]), "session")
	defer rig_close(&r)
	out, st := rig_export(&r, {})
	testing.expect_value(t, st, Status.Ok)
	// z "0": b. z "1" by id bytes: m, n (the connector), z, then the two-byte "é". z "2": a.
	// Ids are unique across both kinds in a valid document, so the kind tie-break of the sort is
	// covered by items_sort_by_z_id_kind_index.
	markers := [6]string{"M200 0 L", "M300 0 L", "M700 3 L", "M0 0 L", "M100 0 L", "M400 0 L"}
	last := -1
	for m in markers {
		at := strings.index(out, m)
		testing.expectf(t, at > last, "marker %q at %d not after %d in %q", m, at, last, out)
		last = at
	}
}

@(test)
scene_selection_is_explicit_and_exact :: proc(t: ^testing.T) {
	els := [5]edit.Element {
		{id = "d", shape = "s", x = 0, w = 10, h = 10, z = "1"},
		{id = "m", scene = "main", shape = "s", x = 100, w = 10, h = 10, z = "2"},
		{id = "s", scene = "side", shape = "s", x = 200, w = 10, h = 10, z = "1"},
		{id = "h", shape = "s", x = 300, w = 10, h = 10, z = "0", hidden = true},
		{id = "k", shape = "s", x = 400, w = 10, h = 10, z = "3", locked = true},
	}
	conns := [2]edit.Connector {
		{id = "cm", from = edit.Free_Ep{pt = {500, 1}}, to = edit.Free_Ep{pt = {510, 1}}, z = "4"},
		{id = "cs", scene = "side", from = edit.Free_Ep{pt = {600, 1}}, to = edit.Free_Ep{pt = {610, 1}}, z = "4"},
	}
	shapes := [1]dg.Shape_Def{diag_shape()}
	r: Rig
	testing.expect(t, rig_open(&r, shapes[:], els[:], conns[:]), "session")
	defer rig_close(&r)
	def, dst := rig_export(&r, {})
	explicit, est := rig_export(&r, {scene = "main"})
	testing.expect_value(t, dst, Status.Ok)
	testing.expect_value(t, est, Status.Ok)
	expect_bytes(t, explicit, def)
	for m in ([]string{"M0 0 L", "M100 0 L", "M400 0 L", "M500 1 L"}) {
		testing.expectf(t, strings.contains(def, m), "default scene lacks %q in %q", m, def)
	}
	for m in ([]string{"M200 0 L", "M300 0 L", "M600 1 L"}) {
		testing.expectf(t, !strings.contains(def, m), "default scene has %q in %q", m, def)
	}
	side, sst := rig_export(&r, {scene = "side"})
	testing.expect_value(t, sst, Status.Ok)
	testing.expect(t, strings.contains(side, "M200 0 L") && strings.contains(side, "M600 1 L"), side)
	testing.expect(t, !strings.contains(side, "M0 0 L") && !strings.contains(side, "M500 1 L"), side)
	// An absent scene is an empty document, not an error.
	ghost, gst := rig_export(&r, {scene = "ghost", padding = 0.0})
	testing.expect_value(t, gst, Status.Ok)
	testing.expect_value(t, ghost, "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 0 0\"></svg>")
	// Negative padding clamps to zero.
	neg, nst := rig_export(&r, {padding = -50.0})
	zero, zst := rig_export(&r, {padding = 0.0})
	testing.expect_value(t, nst, Status.Ok)
	testing.expect_value(t, zst, Status.Ok)
	expect_bytes(t, neg, zero)
	// The box covers the default-scene lines (x 0..510, y 0..10) plus half a unit of stroke on
	// each side, includes the locked element and excludes the hidden and other-scene items.
	testing.expect(t, strings.contains(zero, "viewBox=\"-0.5 -0.5 511 11\""), zero)
}

@(test)
obstacles_follow_storage_order_and_items_follow_paint_order :: proc(t: ^testing.T) {
	els := [5]edit.Element {
		{id = "b", shape = "s", x = 0, w = 10, h = 10, z = "2"},
		{id = "a", shape = "s", x = 100, w = 10, h = 10, z = "1"},
		{id = "hid", shape = "s", x = 200, w = 10, h = 10, z = "0", hidden = true},
		{id = "oth", scene = "side", shape = "s", x = 300, w = 10, h = 10, z = "0"},
		{id = "c", shape = "s", x = 400, w = 10, h = 10, z = "0"},
	}
	shapes := [1]dg.Shape_Def{diag_shape()}
	r: Rig
	testing.expect(t, rig_open(&r, shapes[:], els[:], nil), "session")
	defer rig_close(&r)
	snap := edit.snapshot(&r.sess)
	opts: Options
	c: Ctx
	defer ctx_destroy(&c)
	testing.expect_value(t, ctx_setup(&c, snap, &opts, context.allocator), Status.Ok)
	testing.expect_value(t, len(c.obstacles), 3)
	if len(c.obstacles) == 3 {
		testing.expect(t, c.obstacles[0] == dg.element_world_aabb(&snap.geo.elements[0], 0), "first obstacle is b")
		testing.expect(t, c.obstacles[1] == dg.element_world_aabb(&snap.geo.elements[1], 0), "second obstacle is a")
		testing.expect(t, c.obstacles[2] == dg.element_world_aabb(&snap.geo.elements[4], 0), "third obstacle is c")
	}
	testing.expect_value(t, len(c.items), 3)
	if len(c.items) == 3 {
		testing.expect_value(t, c.items[0].id, "c")
		testing.expect_value(t, c.items[1].id, "a")
		testing.expect_value(t, c.items[2].id, "b")
	}
}

// ---------------------------------------------------------------------------------------
// Styles.
// ---------------------------------------------------------------------------------------

@(test)
class_chains_longer_than_256_missing_ids_and_cycles :: proc(t: ^testing.T) {
	// A 300 deep chain: the root's fill and width survive 299 intermediate classes.
	styles := make([]edit.Style_Class, 301, context.temp_allocator)
	styles[300] = edit.Style_Class {
		id      = "k",
		extends = "ghost",
		style   = edit.Visual_Style{fill = "#111111"},
	}
	for i in 0 ..< 300 {
		styles[i].id = fmt.tprintf("s%d", i)
		if i == 0 {
			styles[i].style = edit.Visual_Style {
				fill         = "#abcdef",
				stroke_width = 3.0,
			}
		} else {
			styles[i].extends = styles[i - 1].id
			styles[i].style = edit.Visual_Style {
				opacity = 0.75,
			}
		}
	}
	els := [3]edit.Element {
		{id = "deep", shape = "s", w = 100, h = 100, z = "a", class = "s299"},
		{id = "none", shape = "s", x = 200, w = 100, h = 100, z = "b", class = "does-not-exist"},
		{id = "orphan", shape = "s", x = 400, w = 100, h = 100, z = "c", class = "k"},
	}
	shapes := [1]dg.Shape_Def{diag_shape()}
	r: Rig
	testing.expect(t, rig_open(&r, shapes[:], els[:], nil, styles), "session")
	defer rig_close(&r)
	out, st := rig_export(&r, {})
	testing.expect_value(t, st, Status.Ok)
	testing.expect(t, strings.contains(out, "fill=\"#abcdef\" stroke=\"#000000\" stroke-width=\"3\" opacity=\"0.75\"/>"), out)
	testing.expect(t, strings.contains(out, "fill=\"#ffffff\" stroke=\"#000000\"/>"), out)
	testing.expect(t, strings.contains(out, "fill=\"#111111\" stroke=\"#000000\"/>"), out)
}

FILL_CMDS := [2]dg.Path_Cmd {
	{kind = .Move_To, c = {dg.coord_lit(0), dg.coord_lit(0), {}, {}, {}, {}}},
	{kind = .Ln_To, c = {dg.coord_var("w"), dg.coord_var("h"), {}, {}, {}, {}}},
}
FILL_PATHS := [6]dg.Path_Def {
	{fill = .Norm, cmds = FILL_CMDS[:]},
	{fill = .None, cmds = FILL_CMDS[:]},
	{fill = .Lighten, cmds = FILL_CMDS[:]},
	{fill = .Lighten_Less, cmds = FILL_CMDS[:]},
	{fill = .Darken, cmds = FILL_CMDS[:]},
	{fill = .Darken_Less, cmds = FILL_CMDS[:]},
}

@(test)
all_path_fill_modes_in_full_export :: proc(t: ^testing.T) {
	els := [1]edit.Element{{id = "e", shape = "f", w = 10, h = 10, z = "a", style = edit.Visual_Style{fill = "#808080"}}}
	shapes := [1]dg.Shape_Def{{id = "f", default_size = {10, 10}, path_lst = FILL_PATHS[:]}}
	r: Rig
	testing.expect(t, rig_open(&r, shapes[:], els[:], nil), "session")
	defer rig_close(&r)
	out, st := rig_export(&r, {})
	testing.expect_value(t, st, Status.Ok)
	want := []string {
		"fill=\"#808080\" stroke",
		"fill=\"none\" stroke",
		"fill=\"#b3b3b3\" stroke",
		"fill=\"#999999\" stroke",
		"fill=\"#4d4d4d\" stroke",
		"fill=\"#666666\" stroke",
	}
	last := -1
	for w in want {
		at := strings.index(out, w)
		testing.expectf(t, at > last, "%q at %d not after %d in %q", w, at, last, out)
		last = at
	}
	testing.expect_value(t, strings.count(out, "<path "), 6)
}

@(test)
missing_shape_dash_rules :: proc(t: ^testing.T) {
	empty := [0]f64{}
	one := [1]f64{2}
	els := [3]edit.Element {
		{id = "plain", shape = "nope", w = 10, h = 10, z = "a"},
		{id = "empty", shape = "nope", x = 100, w = 10, h = 10, z = "b", style = edit.Visual_Style{stroke_dash_array = empty[:]}},
		{id = "dash", shape = "nope", x = 200, w = 10, h = 10, z = "c", style = edit.Visual_Style{stroke_dash_array = one[:]}},
	}
	r: Rig
	testing.expect(t, rig_open(&r, nil, els[:], nil), "session")
	defer rig_close(&r)
	out, st := rig_export(&r, {})
	testing.expect_value(t, st, Status.Ok)
	// Only the element without any dash array gets the fallback dashes, appended last.
	testing.expect_value(t, strings.count(out, "stroke-dasharray=\"4,4\"/>"), 1)
	testing.expect(t, strings.contains(out, "stroke-dasharray=\"\"/>"), out)
	testing.expect(t, strings.contains(out, "stroke-dasharray=\"2\"/>"), out)
}

@(test)
signed_zero_and_special_numbers_survive_styles :: proc(t: ^testing.T) {
	neg_zero := transmute(f64)u64(0x8000000000000000)
	els := [1]edit.Element{{id = "e", shape = "s", w = 10, h = 10, z = "a", style = edit.Visual_Style{stroke_width = neg_zero, opacity = 1e21, stroke_dash_offset = 1.5e-7}}}
	shapes := [1]dg.Shape_Def{diag_shape()}
	r: Rig
	testing.expect(t, rig_open(&r, shapes[:], els[:], nil), "session")
	defer rig_close(&r)
	out, st := rig_export(&r, {})
	testing.expect_value(t, st, Status.Ok)
	testing.expect(
		t,
		strings.contains(out, "stroke-width=\"-0\" stroke-dashoffset=\"0.00000015\" opacity=\"1000000000000000000000\"/>"),
		out,
	)
}

// ---------------------------------------------------------------------------------------
// Ownership.
// ---------------------------------------------------------------------------------------

@(test)
output_outlives_session_and_catalog :: proc(t: ^testing.T) {
	els := [1]edit.Element{{id = "e", shape = "s", w = 100, h = 100, z = "a"}}
	shapes := [1]dg.Shape_Def{diag_shape()}
	r: Rig
	testing.expect(t, rig_open(&r, shapes[:], els[:], nil), "session")
	out, st := export_svg(edit.snapshot(&r.sess), {}, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	want := strings.clone(string(out.bytes), context.temp_allocator)
	rig_close(&r)
	r.catalog.shapes = nil
	r.catalog = {}
	r.doc = {}
	testing.expect_value(t, string(out.bytes), want)
	svg_destroy(&out)
	testing.expect(t, out.bytes == nil, "destroy clears the result")
	svg_destroy(&out)
}

@(test)
allocation_failure_sweep_covers_attached_routes :: proc(t: ^testing.T) {
	c: Case3
	testing.expect(t, case3_open(&c), "session")
	defer edit.session_destroy(&c.sess)
	snap := edit.snapshot(&c.sess)
	opts := case3_options(&c)
	ref_out, ref_st := export_svg(snap, opts, context.allocator)
	defer svg_destroy(&ref_out)
	testing.expect_value(t, ref_st, Status.Ok)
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
	failures := 0
	for k in 0 ..< 100_000 {
		fa.count = 0
		fa.fail_at = k
		fa.failed = false
		out, st := export_svg(snap, opts, alloc)
		if !fa.failed {
			testing.expect_value(t, st, Status.Ok)
			expect_bytes(t, string(out.bytes), ref)
			svg_destroy(&out)
			succeeded = true
			break
		}
		failures += 1
		testing.expectf(t, st == .Out_Of_Memory, "failing allocation %d gave %v", k, st)
		testing.expect_value(t, len(out.bytes), 0)
		testing.expect_value(t, len(track.allocation_map), 0)
	}
	testing.expect(t, succeeded, "sweep reached a successful export")
	testing.expect(t, failures > 20, "the rich scene exercises many allocations")
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

Peak_Alloc :: struct {
	backing: mem.Allocator,
	live:    int,
	peak:    int,
}

peak_alloc_proc :: proc(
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
	p := (^Peak_Alloc)(data)
	result, err := p.backing.procedure(p.backing.data, mode, size, alignment, old_memory, old_size, loc)
	if err == nil {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed:
			p.live += 1
		case .Free:
			p.live -= 1
		case .Resize, .Resize_Non_Zeroed:
			if old_memory == nil {p.live += 1}
		}
		p.peak = max(p.peak, p.live)
	}
	return result, err
}

// Peak number of simultaneously live allocations while exporting `n` elements and `n / 4`
// connectors of one shape. Scratch is per item, so this must not depend on `n`.
peak_live_for :: proc(n: int) -> (peak, live_after: int, out_len: int) {
	els := make([]edit.Element, n, context.temp_allocator)
	lab := [1]edit.Label_Entry{{"main", "label & text"}}
	for i in 0 ..< n {
		els[i] = edit.Element {
			id     = fmt.tprintf("e%d", i),
			shape  = "s",
			x      = f64(i * 20),
			w      = 10,
			h      = 10,
			z      = fmt.tprintf("%04d", i % 7),
			labels = lab[:],
		}
	}
	conns := make([]edit.Connector, n / 4, context.temp_allocator)
	for i in 0 ..< len(conns) {
		conns[i] = edit.Connector {
			id    = fmt.tprintf("c%d", i),
			from  = edit.Free_Ep{pt = {f64(i), 0}},
			to    = edit.Free_Ep{pt = {f64(i * 3), 90}},
			heads = dg.Arrowheads{end = dg.Arrowhead_Kind.Triangle},
			z     = "0003",
		}
	}
	shapes := [1]dg.Shape_Def{diag_shape()}
	r: Rig
	if !rig_open(&r, shapes[:], els, conns) {return -1, -1, 0}
	defer rig_close(&r)
	pa := Peak_Alloc {
		backing = context.allocator,
	}
	alloc := mem.Allocator {
		procedure = peak_alloc_proc,
		data      = &pa,
	}
	out, st := export_svg(edit.snapshot(&r.sess), {}, alloc)
	if st != .Ok {return -1, -1, 0}
	out_len = len(out.bytes)
	svg_destroy(&out)
	return pa.peak, pa.live, out_len
}

@(test)
scratch_is_bounded_across_many_items :: proc(t: ^testing.T) {
	small_peak, small_live, small_len := peak_live_for(8)
	big_peak, big_live, big_len := peak_live_for(400)
	testing.expect(t, small_peak > 0 && big_peak > 0, "exports succeeded")
	testing.expect_value(t, small_live, 0)
	testing.expect_value(t, big_live, 0)
	testing.expect(t, big_len > 20 * small_len, "the larger scene is much larger")
	// Live allocations are a small constant: item list, obstacles, class chain, route storage,
	// flatten arrays, evaluator scratch, one shape and the output buffer.
	testing.expectf(t, big_peak <= small_peak + 2, "peak live allocations grew from %d to %d", small_peak, big_peak)
	testing.expect(t, big_peak < 64, "scratch is a bounded set of buffers")
}
