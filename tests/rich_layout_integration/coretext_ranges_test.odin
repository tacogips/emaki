#+build darwin
#+test
package rich_layout_integration

import "core:fmt"
import "core:math"
import "core:slice"
import "core:testing"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import d "../../odin/document"
import r "../../odin/rich"
import l "../../odin/rich_layout"

// Comparison of real layout output with a second CoreText path. The reference
// builds its own attributed string from literal text and sizes and shapes it
// with CTLineCreateWithAttributedString. Only the fixture inputs are shared
// with rich_layout.build. See coretext-ranges.md.

foreign import cr_coretext "system:CoreText.framework"
foreign import cr_corefoundation "system:CoreFoundation.framework"

@(private = "file")
Run_Size :: struct {
	width, height: CG.Float,
}

@(default_calling_convention = "c")
foreign cr_coretext {
	@(link_name = "CTRunGetGlyphs")
	cr_run_glyphs :: proc(run: rawptr, range: CF.Range, buffer: ^u16) ---
	@(link_name = "CTRunGetPositions")
	cr_run_positions :: proc(run: rawptr, range: CF.Range, buffer: ^CG.Point) ---
	@(link_name = "CTRunGetAdvances")
	cr_run_advances :: proc(run: rawptr, range: CF.Range, buffer: ^Run_Size) ---
	@(link_name = "CTRunGetStringRange")
	cr_run_string_range :: proc(run: rawptr) -> CF.Range ---
	@(link_name = "CTRunGetStatus")
	cr_run_status :: proc(run: rawptr) -> u32 ---
	@(link_name = "CTRunGetAttributes")
	cr_run_attributes :: proc(run: rawptr) -> rawptr ---
}

@(default_calling_convention = "c")
foreign cr_corefoundation {
	@(link_name = "CFDictionaryGetValue")
	cr_dictionary_value :: proc(dict: rawptr, key: rawptr) -> rawptr ---
	@(link_name = "CFNumberCreate")
	cr_number_create :: proc(allocator: rawptr, kind: CF.Index, value: rawptr) -> rawptr ---
}

@(private = "file")
TOLERANCE :: f32(1.0 / 64.0)

// One glyph as seen by either side. x is relative to the row pen origin.
@(private = "file")
Seen :: struct {
	id:         u16,
	from, to:   uint, // logical UTF-8 bytes of the cluster
	rtl:        bool,
	name:       string,
	size:       f32,
	x, advance: f32,
}

@(private = "file")
Ref_Run :: struct {
	first, last: int,
	from:        uint,
	rtl:         bool,
}

@(private = "file")
Caret :: struct {
	offset, units: uint,
	x:             f32,
	secondary:     bool,
}

@(private = "file")
Reference_Line :: struct {
	glyphs: [dynamic]Seen,
	runs:   [dynamic]Ref_Run, // visual order
	carets: [dynamic]Caret, // by x, then byte, then primary first
	width:  f32, // without trailing whitespace
}

// A size override over literal byte offsets. from == to means none.
@(private = "file")
Sized :: struct {
	from, to: uint,
	size:     f32,
}

@(private = "file")
Mismatch :: struct {
	what:             string,
	index:            int,
	from, to:         uint,
	expected, actual: string,
}

// UTF-8 bytes and UTF-16 units at every scalar boundary, counted here.
@(private = "file")
boundaries :: proc(text: string) -> (bytes, units: [dynamic]uint) {
	bytes = make([dynamic]uint, context.temp_allocator)
	units = make([dynamic]uint, context.temp_allocator)
	unit: uint
	for ch, at in text {
		append(&bytes, uint(at))
		append(&units, unit)
		unit += 2 if ch >= 0x10000 else 1
	}
	append(&bytes, uint(len(text)))
	append(&units, unit)
	return
}

@(private = "file")
unit_of :: proc(bytes, units: []uint, byte_at: uint) -> (uint, bool) {
	for b, i in bytes {
		if b == byte_at {return units[i], true}
	}
	return 0, false
}

@(private = "file")
byte_of :: proc(bytes, units: []uint, unit: uint) -> (uint, bool) {
	for u, i in units {
		if u == unit {return bytes[i], true}
	}
	return 0, false
}

@(private = "file")
font_name :: proc(font: rawptr) -> (string, bool) {
	name := ref_font_postscript(font)
	if name == nil {return "", false}
	defer CF.Release(rawptr(name))
	buffer: [128]u8
	used: CF.Index
	count := CF.StringGetLength(CF.StringRef(name))
	if CF.StringGetBytes(CF.StringRef(name), {0, count}, CF.StringEncoding(0x08000100), 0, false, &buffer[0], len(buffer), &used) != count {
		return "", false
	}
	out := make([]u8, int(used), context.temp_allocator)
	copy(out, buffer[:used])
	return string(out), true
}

@(private = "file")
caret_less :: proc(lhs, rhs: Caret) -> bool {
	if lhs.x != rhs.x {return lhs.x < rhs.x}
	if lhs.offset != rhs.offset {return lhs.offset < rhs.offset}
	return !lhs.secondary && rhs.secondary
}

// Shapes `text` in the system UI font of `base` points with an optional size
// override. kern_off sets an explicit zero kern over the whole string.
@(private = "file")
shape :: proc(text: string, base: f32, sized: Sized = {}, kern_off := false) -> (out: Reference_Line, ok: bool) {
	out.glyphs = make([dynamic]Seen, context.temp_allocator)
	out.runs = make([dynamic]Ref_Run, context.temp_allocator)
	out.carets = make([dynamic]Caret, context.temp_allocator)
	bytes, units := boundaries(text)
	total := units[len(units) - 1]

	cf_text := CF.StringCreateWithBytes(nil, (^CF.UInt8)(raw_data(text)), CF.Index(len(text)), CF.StringEncoding(0x08000100), false)
	if cf_text == nil {return}
	defer CF.Release(rawptr(cf_text))
	mutable := CF.AttributedStringCreateMutable(nil, 0)
	if mutable == nil {return}
	defer CF.Release(rawptr(mutable))
	CF.AttributedStringReplaceString(mutable, CF.Range{0, 0}, cf_text)
	if uint(CF.AttributedStringGetLength(mutable)) != total {return}

	ui := rawptr(CT.FontCreateUIFontForLanguage(.System, CG.Float(base), nil))
	if ui == nil {return}
	defer CF.Release(rawptr(ui))
	regular := ref_font_copy(ui, CG.Float(base), nil, nil)
	if regular == nil {return}
	defer CF.Release(rawptr(regular))
	CF.AttributedStringSetAttribute(mutable, CF.Range{0, CF.Index(total)}, CT.kFontAttributeName, regular)
	if sized.from < sized.to {
		large := ref_font_copy(ui, CG.Float(sized.size), nil, nil)
		if large == nil {return}
		defer CF.Release(rawptr(large))
		from, from_ok := unit_of(bytes[:], units[:], sized.from)
		to, to_ok := unit_of(bytes[:], units[:], sized.to)
		if !from_ok || !to_ok {return}
		CF.AttributedStringSetAttribute(mutable, CF.Range{CF.Index(from), CF.Index(to - from)}, CT.kFontAttributeName, large)
	}
	if kern_off {
		zero: f64
		number := cr_number_create(nil, 6, &zero) // kCFNumberFloat64Type
		if number == nil {return}
		defer CF.Release(rawptr(number))
		// The system attribute key, declared once by the package so the linked
		// binary holds one definition of the symbol. No layout logic is shared.
		CF.AttributedStringSetAttribute(mutable, CF.Range{0, CF.Index(total)}, CT.kKernAttributeName, number)
	}
	frozen := CF.AttributedStringCreateCopy(nil, mutable)
	if frozen == nil {return}
	defer CF.Release(rawptr(frozen))
	line := CT.LineCreateWithAttributedString(frozen)
	if line == nil {return}
	defer CF.Release(rawptr(line))

	ascent, descent, leading: CG.Float
	width := CT.LineGetTypographicBounds(line, &ascent, &descent, &leading)
	out.width = f32(f64(width) - f64(CT.LineGetTrailingWhitespaceWidth(line)))

	runs := CT.LineGetGlyphRuns(line)
	if runs == nil {return}
	for run_index in 0 ..< int(CF.ArrayGetCount(runs)) {
		run := rawptr(CF.ArrayGetValueAtIndex(runs, CF.Index(run_index)))
		count := int(CT.RunGetGlyphCount(CT.RunRef(run)))
		if count <= 0 {continue}
		glyphs := make([]u16, count, context.temp_allocator)
		points := make([]CG.Point, count, context.temp_allocator)
		advances := make([]Run_Size, count, context.temp_allocator)
		indices := make([]CF.Index, count, context.temp_allocator)
		all := CF.Range{0, 0}
		cr_run_glyphs(run, all, raw_data(glyphs))
		cr_run_positions(run, all, raw_data(points))
		cr_run_advances(run, all, raw_data(advances))
		CT.RunGetStringIndices(CT.RunRef(run), all, raw_data(indices))
		span := cr_run_string_range(run)
		rtl := cr_run_status(run) & 1 != 0 // kCTRunStatusRightToLeft
		attributes := cr_run_attributes(run)
		if attributes == nil {return}
		font := cr_dictionary_value(attributes, rawptr(CT.kFontAttributeName))
		if font == nil {return}
		name, name_ok := font_name(font)
		if !name_ok {return}
		size := f32(ref_font_size(font))
		first := len(out.glyphs)
		for g in 0 ..< count {
			// The cluster ends at the next greater index of the run, or its end.
			end := span.location + span.length
			for other in indices {
				if other > indices[g] && other < end {end = other}
			}
			from, from_ok := byte_of(bytes[:], units[:], uint(indices[g]))
			to, to_ok := byte_of(bytes[:], units[:], uint(end))
			if !from_ok || !to_ok {return}
			append(&out.glyphs, Seen{glyphs[g], from, to, rtl, name, size, f32(points[g].x), f32(advances[g].width)})
		}
		run_from, run_ok := byte_of(bytes[:], units[:], uint(span.location))
		if !run_ok {return}
		append(&out.runs, Ref_Run{first, len(out.glyphs), run_from, rtl})
	}

	for unit, i in units {
		secondary: CG.Float
		primary := CT.LineGetOffsetForStringIndex(line, CF.Index(unit), &secondary)
		p, s := f32(primary), f32(secondary)
		append(&out.carets, Caret{bytes[i], unit, p, false})
		if abs(s - p) > 1e-4 {
			append(&out.carets, Caret{bytes[i], unit, s, true})
		}
	}
	slice.sort_by(out.carets[:], caret_less)
	ok = true
	return
}

// The public pieces of one row, flattened in paint order.
@(private = "file")
observe :: proc(test: ^testing.T, view: l.View, index: int) -> [dynamic]Seen {
	out := make([dynamic]Seen, context.temp_allocator)
	row := view.rows[index]
	for piece, j in row.pieces {
		for g, k in piece.glyphs {
			if !testing.expect(test, g.face < uint(len(view.faces))) {continue}
			// Without tabs the display range is the logical range.
			testing.expect_value(test, g.display, g.bytes)
			face := view.faces[g.face]
			append(&out, Seen{g.id, g.bytes.from, g.bytes.to, piece.rtl, face.postscript_name, face.size, l.glyph_origin(view, index, j, k).x - row.origin_x, g.advance.x})
		}
	}
	return out
}

@(private = "file")
close_to :: proc(expected, actual: f32) -> bool {
	// NaN and infinity fail this comparison.
	return abs(expected - actual) <= TOLERANCE
}

@(private = "file")
compare_line :: proc(want: Reference_Line, got: []Seen) -> (Mismatch, bool) {
	if len(want.glyphs) != len(got) {
		return {"count", -1, 0, 0, fmt.tprint(len(want.glyphs)), fmt.tprint(len(got))}, false
	}
	total: f64
	for w, i in want.glyphs {
		g := got[i]
		what, expected, actual := "", "", ""
		switch {
		case w.id != g.id:
			what, expected, actual = "id", fmt.tprint(w.id), fmt.tprint(g.id)
		case w.from != g.from || w.to != g.to:
			what, expected, actual = "range", fmt.tprint(w.from, w.to), fmt.tprint(g.from, g.to)
		case w.rtl != g.rtl:
			what, expected, actual = "direction", fmt.tprint(w.rtl), fmt.tprint(g.rtl)
		case w.size != g.size:
			what, expected, actual = "size", fmt.tprint(w.size), fmt.tprint(g.size)
		case w.name != g.name:
			what, expected, actual = "name", w.name, g.name
		case !close_to(w.x, g.x):
			what, expected, actual = "x", fmt.tprint(w.x), fmt.tprint(g.x)
		case !close_to(w.advance, g.advance):
			what, expected, actual = "advance", fmt.tprint(w.advance), fmt.tprint(g.advance)
		}
		if what != "" {
			return {what, i, w.from, w.to, expected, actual}, false
		}
		total += f64(g.advance)
	}
	if !close_to(want.width, f32(total)) {
		return {"width", -1, 0, 0, fmt.tprint(want.width), fmt.tprint(total)}, false
	}
	return {}, true
}

// One rectangle per native run that intersects [from, to), in logical order.
@(private = "file")
run_rects :: proc(want: Reference_Line, from, to: uint, origin_x, y, height: f32) -> [dynamic]l.Rect {
	runs := slice.clone(want.runs[:], context.temp_allocator)
	slice.sort_by(runs, proc(lhs, rhs: Ref_Run) -> bool {return lhs.from < rhs.from})
	out := make([dynamic]l.Rect, context.temp_allocator)
	for run in runs {
		left, right := max(f32), -max(f32)
		for g in want.glyphs[run.first:run.last] {
			if g.from < to && from < g.to {
				left = min(left, g.x, g.x + g.advance)
				right = max(right, g.x, g.x + g.advance)
			}
		}
		if left <= right {
			append(&out, l.Rect{origin_x + left, y, right - left, height})
		}
	}
	return out
}

@(private = "file")
compare_rects :: proc(want: []l.Rect, view: l.View, row: int) -> (Mismatch, bool) {
	count := len(view.rows[row].selection_local)
	if len(want) != count {
		return {"rect count", -1, 0, 0, fmt.tprint(len(want)), fmt.tprint(count)}, false
	}
	for w, i in want {
		g := l.row_selection_rect(view, row, i)
		if !close_to(w.x, g.x) || !close_to(w.x + w.w, g.x + g.w) || !close_to(w.y, g.y) || !close_to(w.y + w.h, g.y + g.h) {
			return {"rect edge", i, 0, 0, fmt.tprint(w), fmt.tprint(g)}, false
		}
	}
	return {}, true
}

@(private = "file")
report :: proc(test: ^testing.T, label: string, m: Mismatch, ok: bool) {
	testing.expectf(test, ok, "%s: %s at %d bytes [%d,%d) expected %s actual %s", label, m.what, m.index, m.from, m.to, m.expected, m.actual)
}

@(private = "file")
check_positions :: proc(test: ^testing.T, label: string, want: Reference_Line, row: l.Row) {
	if !testing.expectf(test, len(want.carets) == len(row.positions), "%s: caret count expected %v actual %v", label, want.carets[:], row.positions) {return}
	for w, i in want.carets {
		g := row.positions[i]
		same := w.offset == g.offset && w.units == g.units && w.secondary == g.secondary && close_to(row.origin_x + w.x, g.x)
		testing.expectf(test, same, "%s: caret %d expected %v actual %v origin %v", label, i, w, g, row.origin_x)
	}
}

// Nearest reference stop with ties to the lower byte, then the primary caret.
@(private = "file")
nearest :: proc(carets: []Caret, origin_x, x: f32) -> Caret {
	best := carets[0]
	for c in carets[1:] {
		dc, db := abs((origin_x + c.x) - x), abs((origin_x + best.x) - x)
		lower := c.offset < best.offset || (c.offset == best.offset && !c.secondary && best.secondary)
		if dc < db || (dc == db && lower) {
			best = c
		}
	}
	return best
}

// An integer edge is the floor of the native edge. One point of difference is
// allowed only when the native value is within tolerance of an integer.
@(private = "file")
floor_matches :: proc(native: f32, actual: f32) -> bool {
	floored := math.floor(native)
	if actual == floored {return true}
	near := abs(native - math.floor(native + 0.5)) <= TOLERANCE
	return near && abs(actual - floored) <= 1
}

// Expected IME output: left and right are row-relative native edges. The row
// and envelope are clipped to the viewport before the window translation.
@(private = "file")
compare_ime :: proc(
	got: l.Rect,
	left, right, row_y, height: f32,
	viewport: l.IRect,
	origin: l.Point,
) -> (Mismatch, bool) {
	vx, vy := f32(viewport.x), f32(viewport.y)
	edge_x, edge_y := vx + f32(viewport.w), vy + f32(viewport.h)
	top := max(math.floor(row_y), vy)
	bottom := min(math.floor(row_y) + math.floor(height), edge_y)
	local_left := got.x - origin.x
	local_right := local_left + got.w
	left_ok := floor_matches(vx + left, local_left) || (vx + left >= edge_x && local_left == edge_x)
	right_ok := floor_matches(vx + right, local_right) || (vx + right >= edge_x && local_right == edge_x)
	if !left_ok || !right_ok || local_right > edge_x || got.y - origin.y != top || got.h != bottom - top {
		expected := fmt.tprint("edges", vx + left, vx + right, "top", top, "height", bottom - top, "origin", origin)
		return {"ime", -1, 0, 0, expected, fmt.tprint(got)}, false
	}
	return {}, true
}

// Row-relative envelope of the cluster edges intersecting [from, to).
@(private = "file")
envelope :: proc(want: Reference_Line, from, to: uint) -> (left, right: f32) {
	left, right = max(f32), -max(f32)
	for g in want.glyphs {
		if g.from < to && from < g.to {
			left = min(left, g.x, g.x + g.advance)
			right = max(right, g.x, g.x + g.advance)
		}
	}
	return
}

@(private = "file")
range_options :: proc(size, line_height: f32, viewport: l.IRect, scroll: f32) -> l.Options {
	options := options_for(600)
	options.font.size = size
	options.font.weight = 400
	options.font.italic = false
	options.font.tracking = 0
	options.font.line_height = line_height
	options.inputs.wrap = false
	options.inputs.viewport = viewport
	options.inputs.scroll_y = scroll
	return options
}

@(test)
kerned_latin_matches_coretext_line :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	if !testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)

	text := "AVToWa"
	want, want_ok := shape(text, 32)
	unkerned, unkerned_ok := shape(text, 32, kern_off = true)
	if !testing.expect(test, want_ok && unkerned_ok) {return}
	// The witness: the same glyphs with a visibly different default width.
	if !testing.expect_value(test, len(want.glyphs), len(unkerned.glyphs)) {return}
	for g, i in want.glyphs {
		testing.expect_value(test, g.id, unkerned.glyphs[i].id)
	}
	testing.expectf(test, abs(want.width - unkerned.width) > 1.0 / 16.0, "no kerning witness, widths %v and %v", want.width, unkerned.width)

	viewport := l.IRect{30, 20, 500, 100}
	// The selection ends between the two glyphs of the first kerned pair.
	data := l.Content{text = text, selection = d.Selection{0, 1}}
	if !testing.expect_value(test, l.build(&p, &w, data, range_options(32, 40, viewport, 0)), l.Error.None) {return}
	view := l.view(&p)
	if !testing.expect_value(test, len(view.rows), 1) {return}
	row := view.rows[0]
	testing.expect_value(test, row.origin_x, f32(30))
	testing.expect(test, close_to(20, l.row_top(view, 0)) && close_to(40, row.height))

	got := observe(test, view, 0)
	m, ok := compare_line(want, got[:])
	report(test, "latin", m, ok)
	check_positions(test, "latin", want, row)

	// Endpoints come from CTLine offsets, not from glyph boxes.
	start, end := max(f32), max(f32)
	for c in want.carets {
		if c.offset == 0 && !c.secondary {start = c.x}
		if c.offset == 1 && !c.secondary {end = c.x}
	}
	selected := [1]l.Rect{{30 + start, 20, end - start, 40}}
	m, ok = compare_rects(selected[:], view, 0)
	report(test, "latin selection", m, ok)

	// Control: the comparator must see disabled kerning.
	m, ok = compare_line(unkerned, got[:])
	testing.expectf(test, !ok && (m.what == "x" || m.what == "advance"), "kerning control: %v", m)
}

@(private = "file")
MIXED :: "A日本😀אבגדZ"

@(test)
mixed_fallback_bidi_matches_coretext_line :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	if !testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)

	// בג occupies bytes [13,17) and UTF-16 units [6,8).
	bytes, units := boundaries(MIXED)
	cut_from, from_ok := unit_of(bytes[:], units[:], 13)
	cut_to, to_ok := unit_of(bytes[:], units[:], 17)
	testing.expect(test, from_ok && to_ok && cut_from == 6 && cut_to == 8)
	testing.expect_value(test, utf8.rune_count_in_string(MIXED), 9)

	sized := Sized{13, 17, 28}
	want, want_ok := shape(MIXED, 18, sized)
	uniform, uniform_ok := shape(MIXED, 18)
	if !testing.expect(test, want_ok && uniform_ok && len(want.glyphs) > 0) {return}

	// Witnesses, all from the reference.
	base_name := want.glyphs[0].name
	japanese, hebrew, emoji, after := 0, 0, 0, 0
	for g in want.glyphs {
		if g.from >= 1 && g.to <= 7 {
			japanese += 1
			testing.expectf(test, g.id != 0 && g.name != base_name, "no Japanese fallback, faces %s and %s", base_name, g.name)
		}
		if g.from >= 11 && g.to <= 19 {
			hebrew += 1
			testing.expectf(test, g.id != 0 && g.name != base_name && g.rtl, "no Hebrew RTL fallback, faces %s and %s", base_name, g.name)
			testing.expect_value(test, g.size, f32(28 if g.from >= 13 && g.to <= 17 else 18))
		}
		if g.from == 7 && g.to == 11 {emoji += 1}
		if g.from == 19 {after += 1}
	}
	testing.expect(test, japanese == 2 && hebrew == 4 && emoji == 1 && after == 1)
	rtl_starts := make([dynamic]uint, context.temp_allocator)
	for run in want.runs {
		if run.rtl {append(&rtl_starts, run.from)}
	}
	if !testing.expectf(test, len(rtl_starts) >= 3, "RTL span not split by size: %v", want.runs[:]) {return}
	for i in 1 ..< len(rtl_starts) {
		testing.expect(test, rtl_starts[i] < rtl_starts[i - 1])
	}
	testing.expectf(test, want.width - uniform.width > 1, "size cut has no effect, widths %v and %v", want.width, uniform.width)

	viewport := l.IRect{30, 20, 500, 100}
	spans := []r.Rich_Span{{from = 13, to = 17, font_size = {true, 28}}}
	height := f32(24) * 28 / 18
	// 本 through ב, across the RTL size cut.
	data := l.Content{text = MIXED, spans = spans, selection = d.Selection{4, 15}}
	if !testing.expect_value(test, l.build(&p, &w, data, range_options(18, 24, viewport, 0)), l.Error.None) {return}
	view := l.view(&p)
	if !testing.expect_value(test, len(view.rows), 1) {return}
	row := view.rows[0]
	testing.expect_value(test, row.origin_x, f32(30))
	testing.expect(test, close_to(20, l.row_top(view, 0)) && close_to(height, row.height))

	got := observe(test, view, 0)
	m, ok := compare_line(want, got[:])
	report(test, "mixed", m, ok)
	check_positions(test, "mixed", want, row)

	selected := run_rects(want, 4, 15, 30, l.row_top(view, 0), height)
	m, ok = compare_rects(selected[:], view, 0)
	report(test, "mixed selection", m, ok)
	ordered, alloc_err := make([]l.Rect, len(row.selection_local), context.temp_allocator)
	if !testing.expect_value(test, alloc_err, nil) {return}
	for i in 0 ..< len(ordered) {ordered[i] = l.row_selection_rect(view, 0, i)}
	slice.sort_by(ordered, proc(lhs, rhs: l.Rect) -> bool {return lhs.x < rhs.x})
	gaps := 0
	for i in 1 ..< len(ordered) {
		edge := ordered[i - 1].x + ordered[i - 1].w
		testing.expect(test, edge <= ordered[i].x + TOLERANCE)
		if ordered[i].x - edge > 1 {gaps += 1}
	}
	testing.expectf(test, len(ordered) >= 2 && gaps >= 1, "selection is not disjoint: %v", ordered)

	// Hits on either side of each caret midpoint and exactly on each caret.
	origin := l.Point{40.5, 11.25}
	probe_y := l.row_top(view, 0) + 12
	rtl_hits, late_hits := 0, 0
	probe :: proc(test: ^testing.T, p: ^l.Plan, want: Reference_Line, x, y: f32, origin: l.Point, window: bool) -> (uint, bool) {
		expected := nearest(want.carets[:], 30, x)
		live := l.view(p).inputs
		hit, hit_ok := l.hit_test(p, live, {x, y})
		if !testing.expect(test, hit_ok) {return 0, false}
		testing.expectf(test, hit.position.offset == expected.offset && hit.position.units == expected.units, "hit at %v expected %v actual %v", x, expected, hit.position)
		if window {
			units, units_ok := l.character_index_window(p, live, {x + origin.x, y + origin.y}, origin)
			testing.expectf(test, units_ok && units == expected.units, "window hit at %v expected %d actual %d", x, expected.units, units)
		}
		return expected.offset, true
	}
	for i in 0 ..< len(want.carets) {
		here := 30 + want.carets[i].x
		if here < 30 + want.width {
			probe(test, &p, want, here, probe_y, origin, false)
		}
		if i == 0 || want.carets[i].x - want.carets[i - 1].x <= 2 {continue}
		middle := 30 + (want.carets[i].x + want.carets[i - 1].x) / 2
		for x in ([2]f32{middle - 0.5, middle + 0.5}) {
			offset, hit := probe(test, &p, want, x, probe_y, origin, true)
			if hit && offset > 11 && offset < 19 {rtl_hits += 1}
			if hit && offset >= 11 {late_hits += 1}
		}
	}
	testing.expect(test, rtl_hits > 0 && late_hits > 0)
	for point in ([4]l.Point{{29.5, probe_y}, {530, probe_y}, {31, 19.5}, {31, 120}}) {
		_, hit := l.hit_test(&p, view.inputs, point)
		testing.expectf(test, !hit, "hit outside the viewport at %v", point)
	}

	// Control: dropping the window translation changes the reported offset.
	first := nearest(want.carets[:], 30, 31)
	shifted, shifted_ok := l.character_index_window(&p, view.inputs, {31 + origin.x, probe_y + origin.y}, {})
	testing.expectf(test, shifted_ok && shifted != first.units, "zero translation control: %d", shifted)

	// Control: a selection endpoint moved by one cluster is reported.
	moved: l.Plan
	defer l.plan_destroy(&moved)
	other := data
	other.selection = d.Selection{4, 17}
	if !testing.expect_value(test, l.build(&moved, &w, other, range_options(18, 24, viewport, 0)), l.Error.None) {return}
	m, ok = compare_rects(selected[:], l.view(&moved), 0)
	testing.expectf(test, !ok && (m.what == "rect edge" || m.what == "rect count"), "selection control: %v", m)

	// Only בג selected.
	other.selection = d.Selection{13, 17}
	if !testing.expect_value(test, l.build(&moved, &w, other, range_options(18, 24, viewport, 0)), l.Error.None) {return}
	cut := run_rects(want, 13, 17, 30, l.row_top(view, 0), height)
	testing.expect_value(test, len(cut), 1)
	m, ok = compare_rects(cut[:], l.view(&moved), 0)
	report(test, "cut selection", m, ok)

	// Control: a real build without the size span differs at ג.
	plain := data
	plain.spans = nil
	if !testing.expect_value(test, l.build(&moved, &w, plain, range_options(18, 24, viewport, 0)), l.Error.None) {return}
	plain_view := l.view(&moved)
	plain_got := observe(test, plain_view, 0)
	m, ok = compare_line(want, plain_got[:])
	testing.expectf(test, !ok && m.what == "size" && m.from == 15 && m.to == 17, "size control: %v", m)
}

@(test)
mixed_ime_bounds_match_coretext_and_clip :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	if !testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	want, want_ok := shape(MIXED, 18, Sized{13, 17, 28})
	if !testing.expect(test, want_ok) {return}

	spans := []r.Rich_Span{{from = 13, to = 17, font_size = {true, 28}}}
	data := l.Content{text = MIXED, spans = spans, selection = d.Selection{7, 11}}
	height := f32(24) * 28 / 18
	origin := l.Point{40.5, 11.25}
	emoji_left, emoji_right := envelope(want, 7, 11)
	wide := l.IRect{30, 20, 500, 100}
	// The right edge cuts through the middle of the emoji.
	narrow := l.IRect{30, 20, i32(math.floor((emoji_left + emoji_right) / 2)), 100}
	testing.expect(test, f32(narrow.w) > emoji_left + 1 && f32(narrow.w) < emoji_right - 1)
	caret := max(f32)
	for c in want.carets {
		if c.offset == 7 && !c.secondary {caret = c.x}
	}

	Query :: struct {
		from, to: uint, // UTF-16
		bytes:    l.R,
	}
	queries := [4]Query{{3, 5, {7, 11}}, {4, 5, {7, 11}}, {4, 4, {7, 7}}, {2, 7, {4, 15}}}
	for scroll in ([2]f32{0, 10}) {
		viewport := wide if scroll == 0 else narrow
		if !testing.expect_value(test, l.build(&p, &w, data, range_options(18, 24, viewport, scroll)), l.Error.None) {return}
		view := l.view(&p)
		row_y := f32(20) - scroll
		for query in queries {
			left, right := caret, caret
			if query.bytes.from < query.bytes.to {
				left, right = envelope(want, query.bytes.from, query.bytes.to)
			}
			got, got_ok := l.ime_bounds_window(&p, view.inputs, {query.from, query.to}, origin)
			if !testing.expectf(test, got_ok, "no IME bounds for %v", query) {continue}
			m, ok := compare_ime(got, left, right, row_y, height, viewport, origin)
			report(test, fmt.tprint("ime", query, "scroll", scroll), m, ok)
			if query.from == query.to {
				testing.expect_value(test, got.w, f32(0))
			}
			// Control: a query without the window translation is reported.
			bare, bare_ok := l.ime_bounds_window(&p, view.inputs, {query.from, query.to}, {})
			if testing.expect(test, bare_ok) {
				_, matches := compare_ime(bare, left, right, row_y, height, viewport, origin)
				testing.expect(test, !matches)
			}
		}
		_, reversed := l.ime_bounds_window(&p, view.inputs, {5, 3}, origin)
		testing.expect(test, !reversed)
		if scroll > 0 {
			clipped, clipped_ok := l.ime_bounds_window(&p, view.inputs, {3, 5}, origin)
			testing.expect(test, clipped_ok && clipped.w < math.floor(emoji_right) - math.floor(emoji_left))
			testing.expect(test, clipped.h < math.floor(height))
			// Z lies wholly beyond the right edge.
			_, beyond := l.ime_bounds_window(&p, view.inputs, {9, 10}, origin)
			testing.expect(test, !beyond)
			// Row selection is not clipped, unlike the IME output.
			row := view.rows[0]
			selected := run_rects(want, 7, 11, 30, row_y, height)
			m, ok := compare_rects(selected[:], view, 0)
			report(test, "unclipped selection", m, ok)
			if testing.expect_value(test, len(row.selection_local), 1) {
				rect := l.row_selection_rect(view, 0, 0)
				testing.expect(test, rect.x + rect.w > f32(viewport.x + viewport.w))
			}
		}
	}
}
