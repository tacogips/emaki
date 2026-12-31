#+build darwin
package rich_layout_integration

import "core:math"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import r "../../odin/rich"
import l "../../odin/rich_layout"

// Offscreen comparison of the resolved native faces and glyph advances with a
// separate CoreText reference. The reference never uses a typesetter or line.
// It asks CTFont for glyph IDs and advances of single characters, so it does not
// share the shaping path of odin/rich_layout. Line metrics come from
// CTFontGetAscent and CTFontGetDescent on the same separately built fonts.

foreign import ref_coretext "system:CoreText.framework"

@(private = "file")
Size :: struct {
	width, height: CG.Float,
}

@(default_calling_convention = "c")
foreign ref_coretext {
	@(link_name = "CTFontCreateCopyWithAttributes")
	ref_font_copy :: proc(font: rawptr, size: CG.Float, transform: rawptr, attributes: rawptr) -> rawptr ---
	@(link_name = "CTFontCreateCopyWithSymbolicTraits")
	ref_font_traits :: proc(font: rawptr, size: CG.Float, transform: rawptr, value, mask: u32) -> rawptr ---
	@(link_name = "CTFontCopyPostScriptName")
	ref_font_postscript :: proc(font: rawptr) -> rawptr ---
	@(link_name = "CTFontGetSize")
	ref_font_size :: proc(font: rawptr) -> CG.Float ---
	@(link_name = "CTFontGetGlyphsForCharacters")
	ref_font_glyphs :: proc(font: rawptr, characters: ^u16, glyphs: ^u16, count: CF.Index) -> bool ---
	@(link_name = "CTFontGetAdvancesForGlyphs")
	ref_font_advances :: proc(font: rawptr, orientation: u32, glyphs: ^u16, advances: ^Size, count: CF.Index) -> CG.Float ---
	@(link_name = "CTFontGetAscent")
	ref_font_ascent :: proc(font: rawptr) -> CG.Float ---
	@(link_name = "CTFontGetDescent")
	ref_font_descent :: proc(font: rawptr) -> CG.Float ---
}

@(private = "file")
Reference :: struct {
	name:            string,
	size:            f32,
	advance:         f32,
	ascent, descent: f32,
}

// reference_for builds the font of one style straight from the UI font and reads
// the name, size, line metrics and advance of the ASCII character `ch` from
// CTFont alone.
@(private = "file")
reference_for :: proc(base_size, size: f32, bold, italic: bool, ch: u16) -> (out: Reference, ok: bool) {
	base := rawptr(CT.FontCreateUIFontForLanguage(.System, CG.Float(base_size), nil))
	if base == nil {return}
	defer CF.Release(base)
	font := ref_font_copy(base, CG.Float(size), nil, nil)
	if font == nil {return}
	if bold || italic {
		traits := u32(0)
		if italic {traits |= 1}
		if bold {traits |= 2}
		if traited := ref_font_traits(font, CG.Float(size), nil, traits, 3); traited != nil {
			CF.Release(font)
			font = traited
		}
	}
	defer CF.Release(font)
	chars := [1]u16{ch}
	glyphs: [1]u16
	if !ref_font_glyphs(font, &chars[0], &glyphs[0], 1) {return}
	advances: [1]Size
	ref_font_advances(font, 0, &glyphs[0], &advances[0], 1)
	name_ref := ref_font_postscript(font)
	if name_ref == nil {return}
	defer CF.Release(name_ref)
	buffer: [128]u8
	used: CF.Index
	count := CF.StringGetLength(CF.StringRef(name_ref))
	if CF.StringGetBytes(CF.StringRef(name_ref), {0, count}, CF.StringEncoding(0x08000100), 0, false, &buffer[0], len(buffer), &used) != count {return}
	out.size = f32(ref_font_size(font))
	out.advance = f32(advances[0].width)
	out.ascent = f32(ref_font_ascent(font))
	out.descent = f32(ref_font_descent(font))
	ok = true
	// The name slice points at the stack buffer, so copy it out before returning.
	copy_name(&out, buffer[:used])
	return
}

@(private = "file", thread_local)
name_store: [8][128]u8
@(private = "file", thread_local)
name_next: int

@(private = "file")
copy_name :: proc(out: ^Reference, bytes: []u8) {
	// Each thread owns its slots, so a returned name outlives the stack buffer.
	slot := &name_store[name_next % len(name_store)]
	name_next += 1
	copy(slot[:], bytes)
	out.name = string(slot[:len(bytes)])
}

// face_glyph finds the glyph that covers one source byte.
@(private = "file")
face_glyph :: proc(view: l.View, byte_index: uint) -> (glyph: l.Glyph, found: bool) {
	for row in view.rows {
		for piece in row.pieces {
			for g in piece.glyphs {
				if g.bytes.from <= byte_index && byte_index < g.bytes.to {
					return g, true
				}
			}
		}
	}
	return
}

@(test)
native_faces_and_advances_match_coretext_reference :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	if !testing.expect_value(t, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)

	// Four digits with plain, bold, italic and bold italic spans, then a sized
	// digit. Digits have equal design advances, so a face mix up cannot hide.
	spans := []r.Rich_Span{
		{from = 1, to = 2, bold = {true, true}},
		{from = 2, to = 3, italic = {true, true}},
		{from = 3, to = 4, bold = {true, true}, italic = {true, true}},
		{from = 4, to = 5, font_size = {true, 20}},
	}
	options := options_for(600)
	options.font.weight = 400
	options.font.italic = false
	options.font.tracking = 0
	options.inputs.wrap = false
	if !testing.expect_value(t, l.build(&p, &w, {text = "00000", spans = spans}, options), l.Error.None) {return}
	view := l.view(&p)

	base := options.font.size
	Case :: struct {
		bold, italic: bool,
		size:         f32,
	}
	cases := [5]Case{{false, false, base}, {true, false, base}, {false, true, base}, {true, true, base}, {false, false, 20}}
	names: [5]string
	for c, i in cases {
		want, ok := reference_for(base, c.size, c.bold, c.italic, '0')
		if !testing.expect(t, ok) {return}
		glyph, found := face_glyph(view, uint(i))
		if !testing.expect(t, found) {return}
		if !testing.expect(t, glyph.face < uint(len(view.faces))) {return}
		face := view.faces[glyph.face]
		testing.expect_value(t, face.postscript_name, want.name)
		testing.expect_value(t, face.size, want.size)
		testing.expect(t, math.abs(glyph.advance.x - want.advance) <= 1.0 / 64.0)
		names[i] = want.name
	}
	// The styles must resolve to different native faces, not one repeated face.
	testing.expect(t, names[0] != names[1])
	testing.expect(t, names[0] != names[2])
	testing.expect(t, names[1] != names[3])
	testing.expect(t, names[2] != names[3])
}

// Relative explicit styles on a tab. A bold run with an explicit bold off on the
// tab expansion resolves the tab to the regular face while neighbors stay bold.
@(test)
tab_explicit_style_selects_regular_native_face :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	if !testing.expect_value(t, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	spans := []r.Rich_Span{
		{from = 0, to = 3, bold = {true, true}},
		{from = 1, to = 2, bold = {true, false}},
	}
	options := options_for(600)
	options.font.weight = 400
	options.font.italic = false
	options.font.tracking = 0
	options.inputs.wrap = false
	if !testing.expect_value(t, l.build(&p, &w, {text = "0\t0", spans = spans}, options), l.Error.None) {return}
	view := l.view(&p)
	base := options.font.size
	regular, regular_ok := reference_for(base, base, false, false, ' ')
	bold, bold_ok := reference_for(base, base, true, false, '0')
	if !testing.expect(t, regular_ok && bold_ok) {return}
	first, first_ok := face_glyph(view, 0)
	tab, tab_ok := face_glyph(view, 1)
	last, last_ok := face_glyph(view, 2)
	if !testing.expect(t, first_ok && tab_ok && last_ok) {return}
	testing.expect_value(t, view.faces[first.face].postscript_name, bold.name)
	testing.expect_value(t, view.faces[tab.face].postscript_name, regular.name)
	testing.expect_value(t, view.faces[last.face].postscript_name, bold.name)
	testing.expect(t, regular.name != bold.name)
	// The tab expansion advance is the regular space advance for each column.
	testing.expect(t, math.abs(tab.advance.x - regular.advance) <= 1.0 / 64.0)
}

// Row heights and baselines for a base row, a styled row, a row with a 20 point
// span and an empty row. The line height is set explicitly, and a mixed row takes
// the largest ascent and descent of its reference fonts.
@(test)
row_baselines_and_heights_match_coretext_reference :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	if !testing.expect_value(t, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)

	// Lines: "0", "000" at bytes 2..5, "00" at 6..8 and an empty last line.
	spans := []r.Rich_Span{
		{from = 2, to = 3, bold = {true, true}},
		{from = 3, to = 4, italic = {true, true}},
		{from = 4, to = 5, bold = {true, true}, italic = {true, true}},
		{from = 7, to = 8, font_size = {true, 20}},
	}
	options := options_for(600)
	options.font.weight = 400
	options.font.italic = false
	options.font.tracking = 0
	options.font.line_height = 24
	options.inputs.wrap = false
	if !testing.expect_value(t, l.build(&p, &w, {text = "0\n000\n00\n", spans = spans}, options), l.Error.None) {return}
	view := l.view(&p)
	if !testing.expect_value(t, len(view.rows), 4) {return}

	base := options.font.size
	plain, plain_ok := reference_for(base, base, false, false, '0')
	bold, bold_ok := reference_for(base, base, true, false, '0')
	italic, italic_ok := reference_for(base, base, false, true, '0')
	both, both_ok := reference_for(base, base, true, true, '0')
	large, large_ok := reference_for(base, 20, false, false, '0')
	if !testing.expect(t, plain_ok && bold_ok && italic_ok && both_ok && large_ok) {return}
	// The 20 point reference must differ, or the sized row would prove nothing.
	testing.expect(t, large.ascent - plain.ascent > 1.0 / 64.0)

	Expected :: struct {
		height, ascent, descent: f32,
	}
	expected := [4]Expected{
		{24, plain.ascent, plain.descent},
		{24, max(bold.ascent, italic.ascent, both.ascent), max(bold.descent, italic.descent, both.descent)},
		{20 * 24 / base, max(plain.ascent, large.ascent), max(plain.descent, large.descent)},
		{24, plain.ascent, plain.descent},
	}
	for want, i in expected {
		row := view.rows[i]
		testing.expect(t, math.abs(row.height - want.height) <= 1.0 / 64.0)
		baseline := l.row_top(view, i) + (want.height - want.ascent - want.descent) / 2 + want.ascent
		testing.expect(t, math.abs(l.row_baseline(view, i) - baseline) <= 1.0 / 64.0)
	}
}
