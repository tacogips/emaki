#+build darwin
package rich_layout_integration

import "core:encoding/json"
import "core:log"
import "core:math"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import r "../../odin/rich"
import codec "../../odin/rich_codec"
import c "../../odin/rich_commands"
import l "../../odin/rich_layout"
import ty "../../odin/typography"

// Font size limits of font_rules.rs through the public editor and planner. The
// expected faces, glyphs, advances and line metrics come from fresh CTFonts
// requested by name at literal sizes. No CTLine, typesetter, planner output or
// production helper contributes to an expectation.

foreign import clamp_system "system:System.framework"

@(default_calling_convention = "c")
foreign clamp_system {
	@(link_name = "sysctlbyname")
	clamp_sysctl :: proc(name: cstring, old: rawptr, old_len: ^uint, new: rawptr, new_len: uint) -> i32 ---
}

@(private = "file")
TOLERANCE :: 1.0 / 64.0

@(private = "file")
MENLO :: "Menlo"

@(private = "file")
MISSING :: "Emaki Missing Family 7f3a"

@(private = "file")
Control :: struct {
	name, family:             string, // temp allocator
	size:                     f32,
	glyph:                    u16,
	advance, ascent, descent: f32,
}

@(private = "file")
Cell :: struct {
	from, length: uint,
	control:      Control,
	weight:       f32,
	italic:       bool,
}

@(private = "file")
Want_Row :: struct {
	segment: l.R,
	height:  f32,
	cells:   []Cell,
}

@(private = "file")
cf_text :: proc(text: string) -> rawptr {
	bytes := transmute([]u8)text
	return rawptr(CF.StringCreateWithBytes(nil, raw_data(bytes), CF.Index(len(bytes)), CF.StringEncoding(0x08000100), false))
}

// Takes ownership of `ref`.
@(private = "file")
take_string :: proc(ref: rawptr) -> string {
	if ref == nil {return ""}
	defer CF.Release(auto_cast ref)
	buffer: [256]u8
	used: CF.Index
	count := CF.StringGetLength(CF.StringRef(ref))
	if CF.StringGetBytes(CF.StringRef(ref), {0, count}, CF.StringEncoding(0x08000100), 0, false, &buffer[0], len(buffer), &used) != count {
		return ""
	}
	return strings.clone(string(buffer[:used]), context.temp_allocator)
}

// Reads one borrowed font. `covered` is false when it has no glyph for `ch`.
@(private = "file")
read_control :: proc(font: rawptr, ch: u16) -> (out: Control, covered: bool) {
	chars := [1]u16{ch}
	glyphs: [1]u16
	covered = ref_font_glyphs(font, &chars[0], &glyphs[0], 1) && glyphs[0] != 0
	advance: struct {
		width, height: CG.Float,
	}
	ref_font_advances(font, 0, &glyphs[0], auto_cast &advance, 1)
	out.name = take_string(ref_font_postscript(font))
	out.family = take_string(auto_cast CT.FontCopyFamilyName(CT.FontRef(font)))
	out.size = f32(ref_font_size(font))
	out.glyph = glyphs[0]
	out.advance = f32(advance.width)
	out.ascent = f32(ref_font_ascent(font))
	out.descent = f32(ref_font_descent(font))
	return
}

// Explicit PostScript request. A substituted or uncovered face is reported as a
// failure and never stands in for the requested one.
@(private = "file")
named_control :: proc(t: ^testing.T, name: string, size: f32) -> (out: Control, ok: bool) {
	request := cf_text(name)
	if !testing.expect(t, request != nil) {return}
	defer CF.Release(auto_cast request)
	font := rawptr(CT.FontCreateWithName(CF.StringRef(request), CG.Float(size), nil))
	if !testing.expectf(t, font != nil, "gap: no font for %s", name) {return}
	defer CF.Release(auto_cast font)
	covered: bool
	out, covered = read_control(font, '0')
	ok = testing.expectf(t, covered && out.name == name && out.size == size,
		"gap: requested %s at %v, got %s at %v", name, size, out.name, out.size)
	return
}

// A separate family descriptor request. CoreText may substitute another family.
@(private = "file")
family_control :: proc(t: ^testing.T, family: string, size: f32) -> (out: Control, ok: bool) {
	name := cf_text(family)
	if !testing.expect(t, name != nil) {return}
	defer CF.Release(auto_cast name)
	keys := [1]rawptr{rawptr(CT.kFontFamilyNameAttribute)}
	values := [1]rawptr{name}
	dict := CF.DictionaryCreate(nil, &keys[0], &values[0], 1, &CF.kTypeDictionaryKeyCallBacks, &CF.kTypeDictionaryValueCallBacks)
	if !testing.expect(t, rawptr(dict) != nil) {return}
	defer CF.Release(auto_cast rawptr(dict))
	descriptor := CT.FontDescriptorCreateWithAttributes(dict)
	if !testing.expect(t, rawptr(descriptor) != nil) {return}
	defer CF.Release(auto_cast rawptr(descriptor))
	font := rawptr(CT.FontCreateWithFontDescriptor(descriptor, CG.Float(size), nil))
	if !testing.expect(t, font != nil) {return}
	defer CF.Release(auto_cast font)
	covered: bool
	out, covered = read_control(font, '0')
	ok = testing.expect(t, covered && out.size == size)
	return
}

@(private = "file")
log_environment :: proc(face: Control) {
	buffer: [64]u8
	length := uint(len(buffer))
	version := "unknown"
	if clamp_sysctl("kern.osproductversion", &buffer[0], &length, nil, 0) == 0 && length > 0 {
		version = string(buffer[:length - 1])
	}
	log.infof("macOS %s resolved %s (%s) at %v", version, face.name, face.family, face.size)
}

@(private = "file")
close_to :: proc(t: ^testing.T, got, want: f32, what: string, row: int, loc := #caller_location) {
	testing.expectf(t, math.abs(got - want) <= TOLERANCE, "row %d %s: got %v want %v", row, what, got, want, loc = loc)
}

@(private = "file")
options_of :: proc(families: string, base: f32 = 16) -> l.Options {
	options := options_for(4000)
	options.inputs.viewport = {0, 0, 4000, 8000}
	options.inputs.wrap = false
	options.font.size = base
	options.font.weight = 400
	options.font.italic = false
	options.font.tracking = 0
	options.font.line_height = 24
	options.font.family = ty.Font_Slot{kind = .Named, name = families}
	return options
}

// Checks every row and glyph. Tops accumulate from the fixed origin 0.
@(private = "file")
check_view :: proc(t: ^testing.T, view: l.View, rows: []Want_Row) {
	if !testing.expect_value(t, len(view.rows), len(rows)) {return}
	top: f32
	for want, i in rows {
		row := view.rows[i]
		testing.expect_value(t, row.segment, want.segment)
		ascent, descent: f32
		for cell in want.cells {
			ascent = max(ascent, cell.control.ascent)
			descent = max(descent, cell.control.descent)
		}
		close_to(t, row.height, want.height, "height", i)
		close_to(t, l.row_top(view, i), top, "top", i)
		close_to(t, l.row_baseline(view, i), top + (want.height - ascent - descent) / 2 + ascent, "baseline", i)
		top += want.height

		seen: [8]bool
		count := 0
		for piece in row.pieces {
			for glyph in piece.glyphs {
				count += 1
				found := false
				for cell, k in want.cells {
					if glyph.bytes.from != cell.from {continue}
					found = true
					testing.expect(t, !seen[k])
					seen[k] = true
					testing.expect_value(t, glyph.bytes.to, cell.from + cell.length)
					if !testing.expect(t, glyph.face < uint(len(view.faces))) {return}
					face := view.faces[glyph.face]
					testing.expect_value(t, face.postscript_name, cell.control.name)
					testing.expect_value(t, face.size, cell.control.size)
					testing.expect_value(t, u16(glyph.id), cell.control.glyph)
					testing.expect_value(t, piece.style.weight, cell.weight)
					testing.expect_value(t, piece.style.italic, cell.italic)
					close_to(t, glyph.advance.x, cell.control.advance, "advance", i)
				}
				testing.expect(t, found)
			}
		}
		testing.expect_value(t, count, len(want.cells))
	}
}

// Twelve isolated rows: absent, below, at, inside and above both limits.
@(private = "file")
MATRIX_TEXT :: "0\n0\n0\n0\n0\n0\n0\n0\n0\n0\n0\n0"
@(private = "file")
STORED := [12]f32{0, -8, 0, 0.75, 1, 1.25, 14.5, 24, 399.75, 400, 400.25, 800}
@(private = "file")
REQUESTED := [12]f32{16, 1, 1, 1, 1, 1.25, 14.5, 24, 399.75, 400, 400, 400}
@(private = "file")
HEIGHTS := [12]f32{24, 24, 24, 24, 24, 24, 24, 36, 599.625, 600, 600, 600}

@(private = "file")
matrix_spans :: proc() -> (spans: [12]r.Rich_Span) {
	for &span, i in spans {
		span.from, span.to = uint(2 * i), uint(2 * i + 1)
		// Row 0 keeps an absent size. Explicit false styles must survive saves
		// without changing the regular face.
		if i > 0 {span.font_size = {true, STORED[i]}}
		if i % 3 == 0 {span.bold = {true, false}}
		if i % 4 == 0 {span.italic = {true, false}}
		if i % 5 == 0 {span.underline = {true, true}}
	}
	return
}

@(private = "file")
check_pure_sizes :: proc(t: ^testing.T, spans: []r.Rich_Span) {
	a := context.allocator
	tabs, te := l.expand_tabs(MATRIX_TEXT, a)
	if !testing.expect_value(t, te, l.Error.None) {return}
	defer l.expanded_destroy(&tabs, a)
	sizes, se := l.size_ranges_for_segment(MATRIX_TEXT, {0, 23}, tabs, spans, 16, a)
	defer l.free_slice(sizes, a)
	if !testing.expect_value(t, se, l.Error.None) || !testing.expect_value(t, len(sizes), 11) {return}
	fragments, fe := l.size_fragments(MATRIX_TEXT, sizes, 16, a)
	defer l.free_slice(fragments, a)
	if !testing.expect_value(t, fe, l.Error.None) || !testing.expect_value(t, len(fragments), 22) {return}
	testing.expect_value(t, fragments[0], l.Size_Range{{0, 2}, 16})
	for i in 1 ..< 12 {
		from := uint(2 * i)
		want := l.Size_Range{{from, from + 1}, REQUESTED[i]}
		testing.expect_value(t, sizes[i - 1], want)
		testing.expect_value(t, fragments[2 * i - 1], want)
		if i < 11 {testing.expect_value(t, fragments[2 * i], l.Size_Range{{from + 1, from + 2}, 16})}
	}
}

// Inspects the serialized fontSize members with the generic JSON reader.
@(private = "file")
check_wire_sizes :: proc(t: ^testing.T, encoded: string, want: []r.Rich_Span) {
	value, err := json.parse_string(encoded)
	defer json.destroy_value(value)
	if !testing.expect_value(t, err, json.Error.None) {return}
	root, root_ok := value.(json.Object)
	if !testing.expect(t, root_ok) {return}
	spans, spans_ok := root["spans"].(json.Array)
	if !testing.expect(t, spans_ok) || !testing.expect_value(t, len(spans), len(want)) {return}
	for item, i in spans {
		span, span_ok := item.(json.Object)
		if !testing.expect(t, span_ok) {return}
		size, present := span["fontSize"]
		if !testing.expect(t, present) {return}
		if want[i].font_size.present {
			number, number_ok := size.(json.Float)
			testing.expect(t, number_ok)
			testing.expect_value(t, f32(number), want[i].font_size.value)
		} else {
			_, is_null := size.(json.Null)
			testing.expect(t, is_null)
		}
	}
}

// Live, loaded and reloaded editors keep raw spans and render the same limits.
@(private = "file")
run_matrix :: proc(t: ^testing.T, families: string) {
	controls: [12]Control
	for size, i in REQUESTED {
		ok: bool
		controls[i], ok = named_control(t, "Menlo-Regular", size)
		if !ok {return}
	}
	log_environment(controls[1])
	cells: [12]Cell
	rows: [12]Want_Row
	for i in 0 ..< 12 {
		from := uint(2 * i)
		cells[i] = {from, 1, controls[i], 400, false}
		rows[i] = {{from, from + 1}, HEIGHTS[i], cells[i:i + 1]}
	}

	raw := matrix_spans()
	store: r.Rich_Store
	r.store_init(&store)
	defer r.store_destroy(&store)
	if !testing.expect_value(t, r.store_restore(&store, MATRIX_TEXT, raw[:], nil, nil), r.Error.None) {return}

	w: l.Workspace
	if !testing.expect_value(t, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	encoded: [2]codec.Encoded
	defer codec.encoded_destroy(&encoded[0])
	defer codec.encoded_destroy(&encoded[1])

	for pass in 0 ..< 3 {
		editor: c.Rich_Commands
		if pass == 0 {
			if !testing.expect_value(t, c.init(&editor, MATRIX_TEXT, &store), c.Error.None) {return}
		} else {
			if !testing.expect_value(t, c.init(&editor, ""), c.Error.None) {return}
		}
		defer c.destroy(&editor)
		if pass > 0 {
			result := c.load_json(&editor, codec.json(&encoded[pass - 1]))
			if !testing.expect_value(t, result.code, codec.Error.None) {return}
		}
		testing.expect_value(t, c.text(&editor), MATRIX_TEXT)
		before := c.spans(&editor)
		if !testing.expect_value(t, len(before), len(raw)) {return}
		for span, i in before {testing.expect_value(t, span, raw[i])}
		check_pure_sizes(t, before)

		options := options_of(families)
		options.inputs.content_key = u64(pass + 1)
		p: l.Plan
		defer l.plan_destroy(&p)
		if !testing.expect_value(t, l.build_commands(&p, &w, &editor, options), l.Error.None) {return}
		check_view(t, l.view(&p), rows[:])

		testing.expect_value(t, c.text(&editor), MATRIX_TEXT)
		after := c.spans(&editor)
		if !testing.expect_value(t, len(after), len(raw)) {return}
		for span, i in after {testing.expect_value(t, span, raw[i])}
		if pass < 2 {
			if !testing.expect_value(t, c.to_json(&editor, &encoded[pass]).code, codec.Error.None) {return}
			check_wire_sizes(t, codec.json(&encoded[pass]), raw[:])
		}
	}
	testing.expect_value(t, codec.json(&encoded[0]), codec.json(&encoded[1]))
}

@(test)
clamped_sizes_match_coretext_across_saves :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	run_matrix(t, MENLO)
}

@(test)
clamped_sizes_survive_a_missing_first_family :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	absent, absent_ok := family_control(t, MISSING, 16)
	later, later_ok := family_control(t, "Courier New", 16)
	if !absent_ok || !later_ok {return}
	if !testing.expect(t, absent.family != MISSING) {return}
	if !testing.expect_value(t, later.family, "Courier New") {return}
	run_matrix(t, "\"Emaki Missing Family 7f3a\", Menlo, \"Courier New\"")
}

// With no installed family the first request is kept and CoreText substitutes.
@(test)
clamped_sizes_follow_os_substitution :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	small, small_ok := family_control(t, MISSING, 1)
	large, large_ok := family_control(t, MISSING, 400)
	if !small_ok || !large_ok {return}
	if !testing.expect(t, small.family != MISSING && large.family != MISSING) {return}
	log.infof("OS substitution for %s: %s and %s", MISSING, small.name, large.name)

	w: l.Workspace
	if !testing.expect_value(t, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	spans := []r.Rich_Span{
		{from = 0, to = 1, font_size = {true, 0}},
		{from = 2, to = 3, font_size = {true, 800}},
	}
	options := options_of("\"Emaki Missing Family 7f3a\", \"Emaki Missing Family 91bc\"")
	if !testing.expect_value(t, l.build(&p, &w, {text = "0\n0", spans = spans}, options), l.Error.None) {return}
	first := []Cell{{0, 1, small, 400, false}}
	second := []Cell{{2, 1, large, 400, false}}
	check_view(t, l.view(&p), {{{0, 1}, 24, first}, {{2, 3}, 600, second}})
}

// U+D55C is absent from Menlo, so both limits need a substituted covering face.
@(test)
clamped_sizes_apply_to_glyph_fallback :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	text := cf_text("\ud55c")
	if !testing.expect(t, text != nil) {return}
	defer CF.Release(auto_cast text)
	menlo_name := cf_text("Menlo-Regular")
	if !testing.expect(t, menlo_name != nil) {return}
	defer CF.Release(auto_cast menlo_name)

	sizes := [2]f32{1, 400}
	fallback: [2]Control
	for size, i in sizes {
		menlo := rawptr(CT.FontCreateWithName(CF.StringRef(menlo_name), CG.Float(size), nil))
		if !testing.expect(t, menlo != nil) {return}
		defer CF.Release(auto_cast menlo)
		base, base_covers := read_control(menlo, 0xD55C)
		if !testing.expect(t, base.name == "Menlo-Regular" && base.size == size && !base_covers) {return}
		font := rawptr(CT.FontCreateForString(CT.FontRef(menlo), CF.StringRef(text), {0, 1}))
		if !testing.expect(t, font != nil) {return}
		defer CF.Release(auto_cast font)
		covered: bool
		fallback[i], covered = read_control(font, 0xD55C)
		if !testing.expect(t, covered && fallback[i].name != base.name && fallback[i].size == size) {return}
		log_environment(fallback[i])
	}

	w: l.Workspace
	if !testing.expect_value(t, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	spans := []r.Rich_Span{
		{from = 0, to = 3, font_size = {true, 0}},
		{from = 4, to = 7, font_size = {true, 800}},
	}
	if !testing.expect_value(t, l.build(&p, &w, {text = "\ud55c\n\ud55c", spans = spans}, options_of(MENLO)), l.Error.None) {return}
	first := []Cell{{0, 3, fallback[0], 400, false}}
	second := []Cell{{4, 3, fallback[1], 400, false}}
	check_view(t, l.view(&p), {{{0, 3}, 24, first}, {{4, 7}, 600, second}})
}

// Base, smallest and largest sizes share rows. Overlaps follow store order.
@(test)
clamped_sizes_mix_and_reset_between_rows :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	base, base_ok := named_control(t, "Menlo-Regular", 16)
	small, small_ok := named_control(t, "Menlo-Regular", 1)
	large, large_ok := named_control(t, "Menlo-Regular", 400)
	if !base_ok || !small_ok || !large_ok {return}

	w: l.Workspace
	if !testing.expect_value(t, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	spans := []r.Rich_Span{
		{from = 2, to = 4, font_size = {true, 800}},
		{from = 1, to = 3, font_size = {true, 0}},
		{from = 6, to = 8, font_size = {true, 0}},
		{from = 7, to = 9, font_size = {true, 800}},
	}
	if !testing.expect_value(t, l.build(&p, &w, {text = "0000\n0000\n0", spans = spans}, options_of(MENLO)), l.Error.None) {return}
	first := []Cell{{0, 1, base, 400, false}, {1, 1, small, 400, false}, {2, 1, small, 400, false}, {3, 1, large, 400, false}}
	second := []Cell{{5, 1, base, 400, false}, {6, 1, small, 400, false}, {7, 1, large, 400, false}, {8, 1, large, 400, false}}
	third := []Cell{{10, 1, base, 400, false}}
	check_view(t, l.view(&p), {{{0, 4}, 600, first}, {{5, 9}, 600, second}, {{10, 11}, 24, third}})
}

// An absent size keeps a base beyond the explicit limit.
@(test)
absent_size_keeps_an_oversized_base :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	base, base_ok := named_control(t, "Menlo-Regular", 401)
	large, large_ok := named_control(t, "Menlo-Regular", 400)
	if !base_ok || !large_ok {return}
	w: l.Workspace
	if !testing.expect_value(t, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	spans := []r.Rich_Span{{from = 2, to = 3, font_size = {true, 800}}}
	if !testing.expect_value(t, l.build(&p, &w, {text = "0\n0", spans = spans}, options_of(MENLO, 401)), l.Error.None) {return}
	first := []Cell{{0, 1, base, 400, false}}
	second := []Cell{{2, 1, large, 400, false}}
	check_view(t, l.view(&p), {{{0, 1}, 24, first}, {{2, 3}, 24, second}})
}

// The representable neighbors of each limit, without rounding toward it.
@(test)
adjacent_floats_clamp_only_outside_the_limits :: proc(t: ^testing.T) {
	one, limit := transmute(u32)f32(1), transmute(u32)f32(400)
	cases := [4][2]f32{
		{transmute(f32)(one - 1), 1},
		{transmute(f32)(one + 1), transmute(f32)(one + 1)},
		{transmute(f32)(limit - 1), transmute(f32)(limit - 1)},
		{transmute(f32)(limit + 1), 400},
	}
	testing.expect(t, cases[0][0] < 1 && cases[1][0] > 1 && cases[2][0] < 400 && cases[3][0] > 400)
	for item in cases {
		testing.expect_value(t, l.effective_font_size({true, item[0]}, 401), item[1])
		sizes := []l.Size_Range{{{0, 1}, item[0]}}
		fragments, err := l.size_fragments("00", sizes, 401, context.allocator)
		defer l.free_slice(fragments, context.allocator)
		if !testing.expect_value(t, err, l.Error.None) || !testing.expect_value(t, len(fragments), 2) {return}
		testing.expect_value(t, fragments[0], l.Size_Range{{0, 1}, item[1]})
		testing.expect_value(t, fragments[1], l.Size_Range{{1, 2}, 401})
	}
	testing.expect_value(t, l.effective_font_size({}, 401), f32(401))
}

// Menlo has weights 400 and 700. A weight of 550 ties to Regular or Italic, and
// anything above it selects Bold. Explicit span values replace inherited ones.
@(test)
clamped_sizes_preserve_weight_and_style :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	names := [4]string{"Menlo-Regular", "Menlo-Bold", "Menlo-Italic", "Menlo-BoldItalic"}
	controls: [2][4]Control // size, then bold bit 0 and italic bit 1
	limits := [2]f32{1, 400}
	for size, s in limits {
		for name, f in names {
			ok: bool
			controls[s][f], ok = named_control(t, name, size)
			if !ok {return}
		}
	}
	w: l.Workspace
	if !testing.expect_value(t, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)

	Base :: struct {
		weight:       f32,
		italic, bold: bool,
	}
	bases := [5]Base {
		{550, false, false},
		{550.5, false, true},
		{599.5, false, true},
		{600, false, true},
		{600, true, true},
	}
	// Rows per size: inherited, italic, bold italic, both false, bold only.
	stored := [2]f32{0, 800}
	heights := [2]f32{24, 600}
	for base in bases {
		spans: [10]r.Rich_Span
		cells: [10]Cell
		rows: [10]Want_Row
		for i in 0 ..< 10 {
			s, kind := i / 5, i % 5
			from := uint(2 * i)
			span := r.Rich_Span{from = from, to = from + 1, font_size = {true, stored[s]}}
			weight, italic, bold := base.weight, base.italic, base.bold
			switch kind {
			case 1:
				span.italic = {true, true}
				italic = true
			case 2:
				span.bold, span.italic = {true, true}, {true, true}
				weight, italic, bold = 700, true, true
			case 3:
				span.bold, span.italic = {true, false}, {true, false}
				weight, italic, bold = 400, false, false
			case 4:
				span.bold = {true, true}
				weight, bold = 700, true
			}
			spans[i] = span
			face := (1 if bold else 0) + (2 if italic else 0)
			cells[i] = {from, 1, controls[s][face], weight, italic}
			rows[i] = {{from, from + 1}, heights[s], cells[i:i + 1]}
		}
		options := options_of(MENLO)
		options.font.weight = base.weight
		options.font.italic = base.italic
		p: l.Plan
		defer l.plan_destroy(&p)
		text := "0\n0\n0\n0\n0\n0\n0\n0\n0\n0"
		if !testing.expect_value(t, l.build(&p, &w, {text = text, spans = spans[:]}, options), l.Error.None) {return}
		check_view(t, l.view(&p), rows[:])
	}
}

// Nonfinite sizes and unusable bases are rejected and the plan stays published.
@(test)
malformed_sizes_keep_the_previous_plan :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	large, large_ok := named_control(t, "Menlo-Regular", 400)
	if !large_ok {return}
	w: l.Workspace
	if !testing.expect_value(t, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	good := []r.Rich_Span{{from = 0, to = 1, font_size = {true, 800}}}
	if !testing.expect_value(t, l.build(&p, &w, {text = "0", spans = good}, options_of(MENLO)), l.Error.None) {return}
	cells := []Cell{{0, 1, large, 400, false}}
	rows := []Want_Row{{{0, 1}, 600, cells}}
	published := raw_data(l.view(&p).rows)

	nan, inf, negative_inf := transmute(f32)u32(0x7fc00000), transmute(f32)u32(0x7f800000), transmute(f32)u32(0xff800000)
	bad_sizes := [3]f32{nan, inf, negative_inf}
	for size in bad_sizes {
		spans := []r.Rich_Span{{from = 0, to = 1, font_size = {true, size}}}
		testing.expect_value(t, l.build(&p, &w, {text = "0", spans = spans}, options_of(MENLO)), l.Error.Invalid_Data)
		testing.expect(t, raw_data(l.view(&p).rows) == published)
		check_view(t, l.view(&p), rows)
	}
	bad_bases := [5]f32{0, -1, nan, inf, negative_inf}
	for base in bad_bases {
		testing.expect_value(t, l.build(&p, &w, {text = "0", spans = good}, options_of(MENLO, base)), l.Error.Invalid_Data)
		testing.expect(t, raw_data(l.view(&p).rows) == published)
		check_view(t, l.view(&p), rows)
	}
}

// Literal limits written into saved JSON load raw. Malformed JSON changes nothing.
@(test)
edited_saved_sizes_reload_without_rewriting :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	large, large_ok := named_control(t, "Menlo-Regular", 400)
	small, small_ok := named_control(t, "Menlo-Regular", 1)
	saved_size, saved_ok := named_control(t, "Menlo-Regular", 24)
	if !large_ok || !small_ok || !saved_ok {return}

	raw := []r.Rich_Span{{from = 0, to = 1, font_size = {true, 24}}}
	store: r.Rich_Store
	r.store_init(&store)
	defer r.store_destroy(&store)
	if !testing.expect_value(t, r.store_restore(&store, "0", raw, nil, nil), r.Error.None) {return}
	live: c.Rich_Commands
	if !testing.expect_value(t, c.init(&live, "0", &store), c.Error.None) {return}
	defer c.destroy(&live)
	saved: codec.Encoded
	defer codec.encoded_destroy(&saved)
	if !testing.expect_value(t, c.to_json(&live, &saved).code, codec.Error.None) {return}
	if !testing.expect(t, strings.contains(codec.json(&saved), "\"fontSize\":24")) {return}

	w: l.Workspace
	if !testing.expect_value(t, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)

	Edit :: struct {
		literal:     string,
		raw, height: f32,
		control:     Control,
	}
	edits := [3]Edit{
		{"\"fontSize\":24", 24, 36, saved_size},
		{"\"fontSize\":0", 0, 24, small},
		{"\"fontSize\":800", 800, 600, large},
	}
	for edit, index in edits {
		input, allocated := strings.replace_all(codec.json(&saved), "\"fontSize\":24", edit.literal)
		defer if allocated {delete(input)}
		editor: c.Rich_Commands
		if !testing.expect_value(t, c.init(&editor, ""), c.Error.None) {return}
		defer c.destroy(&editor)
		if !testing.expect_value(t, c.load_json(&editor, input).code, codec.Error.None) {return}
		want := []r.Rich_Span{{from = 0, to = 1, font_size = {true, edit.raw}}}

		malformed := [3]string{"{", "\"fontSize\":1e999", "\"fontSize\":\"large\""}
		for bad, k in malformed {
			broken, broke := bad, false
			if k > 0 {broken, broke = strings.replace_all(input, edit.literal, bad)}
			defer if broke {delete(broken)}
			testing.expect(t, c.load_json(&editor, broken).code != codec.Error.None)
		}

		for pass in 0 ..< 2 {
			testing.expect_value(t, c.text(&editor), "0")
			spans := c.spans(&editor)
			if !testing.expect_value(t, len(spans), 1) {return}
			testing.expect_value(t, spans[0], want[0])
			options := options_of(MENLO)
			options.inputs.content_key = u64(2 * index + pass + 1)
			p: l.Plan
			defer l.plan_destroy(&p)
			if !testing.expect_value(t, l.build_commands(&p, &w, &editor, options), l.Error.None) {return}
			cells := []Cell{{0, 1, edit.control, 400, false}}
			check_view(t, l.view(&p), {{{0, 1}, edit.height, cells}})
			after := c.spans(&editor)
			if !testing.expect_value(t, len(after), 1) {return}
			testing.expect_value(t, after[0], want[0])

			again: codec.Encoded
			defer codec.encoded_destroy(&again)
			if !testing.expect_value(t, c.to_json(&editor, &again).code, codec.Error.None) {return}
			check_wire_sizes(t, codec.json(&again), want)
			if !testing.expect_value(t, c.load_json(&editor, codec.json(&again)).code, codec.Error.None) {return}
		}
	}
}
