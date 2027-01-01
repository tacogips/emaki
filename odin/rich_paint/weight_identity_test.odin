#+build darwin
#+test
package rich_paint

// Exact face identity through paint (weight-identity.md). References are built
// and drawn here with CoreText only: no production resolution, bounds or raster
// helper takes part in the expected pixels.

import "core:dynlib"
import "core:fmt"
import "core:log"
import "core:math"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import NS "core:sys/darwin/Foundation"
import rich "../rich"
import rl "../rich_layout"
import t_ "../typography"

foreign import wi_coretext "system:CoreText.framework"
foreign import wi_corefoundation "system:CoreFoundation.framework"

// Same symbols and types as rich_layout declares them.
@(default_calling_convention = "c")
foreign wi_coretext {
	@(link_name = "CTFontCopyFontDescriptor")
	wi_font_descriptor :: proc(font: rawptr) -> rawptr ---
	@(link_name = "CTFontDescriptorCreateCopyWithVariation")
	wi_descriptor_variation :: proc(original: rawptr, identifier: rawptr, value: CG.Float) -> rawptr ---
	@(link_name = "CTFontCreateCopyWithAttributes")
	wi_copy_attributes :: proc(font: rawptr, size: CG.Float, transform: rawptr, attributes: rawptr) -> rawptr ---
	@(link_name = "CTFontCopyVariationAxes")
	wi_variation_axes :: proc(font: rawptr) -> rawptr ---
	@(link_name = "CTTypesetterCreateWithAttributedStringAndOptions")
	wi_typesetter_create :: proc(text: rawptr, options: rawptr) -> rawptr ---
	@(link_name = "CTTypesetterCreateLine")
	wi_typesetter_line :: proc(typesetter: rawptr, range: CF.Range) -> rawptr ---
	@(link_name = "CTRunGetGlyphs")
	wi_run_glyphs :: proc(run: rawptr, range: CF.Range, buffer: ^u16) ---
	@(link_name = "CTRunGetAttributes")
	wi_run_attributes :: proc(run: rawptr) -> rawptr ---
	@(link_name = "CTFontDescriptorCreateMatchingFontDescriptors")
	wi_descriptor_matching :: proc(descriptor: rawptr, mandatory: rawptr) -> rawptr ---
	@(link_name = "CTFontCopyVariation")
	wi_font_variation :: proc(font: rawptr) -> rawptr ---
	@(link_name = "CTFontCopyTraits")
	wi_font_traits :: proc(font: rawptr) -> rawptr ---
	@(link_name = "CTFontGetSymbolicTraits")
	wi_font_symbolic :: proc(font: rawptr) -> u32 ---
}

// Key constants rich_layout already declares as foreign globals. A second
// declaration fails to link under -o:speed, so they are looked up by name.
@(private = "file")
WI_Keys :: struct {
	axis_identifier, axis_default, weight_trait: rawptr,
}

@(private = "file")
wi_keys :: proc(tt: ^testing.T) -> (keys: WI_Keys, ok: bool) {
	library, loaded := dynlib.load_library("/System/Library/Frameworks/CoreText.framework/CoreText")
	if !testing.expect(tt, loaded, "CoreText must load") {
		return {}, false
	}
	// The framework stays linked, so its constants outlive this handle.
	defer dynlib.unload_library(library)
	names := [3]string{"kCTFontVariationAxisIdentifierKey", "kCTFontVariationAxisDefaultValueKey", "kCTFontWeightTrait"}
	values: [3]rawptr
	for name, i in names {
		address, found := dynlib.symbol_address(library, name)
		if found && address != nil {
			values[i] = (^rawptr)(address)^
		}
		if !testing.expectf(tt, values[i] != nil, "CoreText symbol %s is missing", name) {
			return {}, false
		}
	}
	return WI_Keys{values[0], values[1], values[2]}, true
}

@(default_calling_convention = "c")
foreign wi_corefoundation {
	@(link_name = "CFDictionaryGetValue")
	wi_dictionary_value :: proc(dict: rawptr, key: rawptr) -> rawptr ---
	@(link_name = "CFNumberCreate")
	wi_number_create :: proc(allocator: rawptr, kind: CF.Index, value: rawptr) -> rawptr ---
	@(link_name = "CFEqual")
	wi_equal :: proc(lhs, rhs: rawptr) -> u8 ---
	@(link_name = "CFNumberGetValue")
	wi_number_value :: proc(number: rawptr, kind: CF.Index, value: rawptr) -> u8 ---
}

@(private = "file")
WGHT :: i64(0x77676874)
@(private = "file")
LOGICAL := [2]f64{240, 40}

@(private = "file")
wi_release :: proc(object: rawptr) {
	if object != nil {
		CF.Release(CF.TypeRef(object))
	}
}

// The system UI font at a numeric wght coordinate, +1.
@(private = "file")
wi_system_font :: proc(weight: f64, italic: bool, size: f64 = 16) -> rawptr {
	font := rawptr(CT.FontCreateUIFontForLanguage(.System, CG.Float(size), nil))
	if italic {
		slanted := rawptr(CT.FontCreateCopyWithSymbolicTraits(CT.FontRef(font), CG.Float(size), nil, {.Italic}, {.Italic}))
		wi_release(font)
		font = slanted
	}
	defer wi_release(font)
	return wi_varied(font, weight, size)
}

// A +1 copy of `font` at a numeric wght coordinate.
@(private = "file")
wi_varied :: proc(font: rawptr, weight, size: f64) -> rawptr {
	tag := WGHT
	key := wi_number_create(nil, CF.Index(4), &tag)
	defer wi_release(key)
	descriptor := wi_font_descriptor(font)
	defer wi_release(descriptor)
	varied := wi_descriptor_variation(descriptor, key, CG.Float(weight))
	defer wi_release(varied)
	return wi_copy_attributes(font, CG.Float(size), nil, varied)
}

@(private = "file")
wi_build :: proc(tt: ^testing.T, l: ^Layout, body, family: string, weight: f32, italic := false, spans: []rich.Rich_Span = nil) -> (rl.View, bool) {
	font: t_.Font_Slot
	if len(family) > 0 {
		named, status := t_.named_font(family)
		if status != .Ok {
			return {}, false
		}
		font = named
	}
	options := rl.Options {
		inputs     = rl.Inputs{viewport = rl.IRect{0, 0, 240, 40}, wrap_width = 240},
		font       = t_.Text_Style_Spec{size = 16, weight = weight, line_height = 20, italic = italic, family = font},
		foreground = rl.Color{0, 0, 0, 1},
	}
	if !testing.expect_value(tt, rl.build(&l.plan, &l.work, rl.Content{text = body, spans = spans}, options), rl.Error.None) {
		return {}, false
	}
	return rl.view(&l.plan), true
}

@(private = "file")
wi_wght :: proc(identity: rl.Face_Identity) -> (index: int, value: f64, ok: bool) {
	axes := identity.axes
	for i in 0 ..< int(identity.axis_count) {
		if axes[i].id == WGHT {
			return i, axes[i].value, true
		}
	}
	return 0, 0, false
}

// Draws the View's glyph IDs with one caller supplied font per glyph, at pens
// rounded here to the nearest quarter device pixel. The pass or fail reference
// draws onto the clear color. `transparent` draws onto nothing and composites
// afterwards, which only the failure diagnostics use.
@(private = "file")
wi_reference :: proc(view: rl.View, fonts: []rawptr, scale: f64, transparent := false) -> (img: Image) {
	w, h := int(LOGICAL.x * scale), int(LOGICAL.y * scale)
	img = Image{w, h, make([]u8, w * h * 4, context.temp_allocator)}
	for i in 0 ..< w * h {
		for k in 0 ..< 4 {
			img.px[4 * i + k] = 0 if transparent else u8(clear_byte(k))
		}
	}
	space := CG.ColorSpaceCreateDeviceRGB()
	defer CG.ColorSpaceRelease(space)
	// RGBA premultiplied last, the layout of the decoded readback.
	ctx := CG.BitmapContextCreate(raw_data(img.px), uint(w), uint(h), 8, uint(w * 4), space, CG.BitmapInfo(u32(CG.ImageAlphaInfo.PremultipliedLast)))
	defer CG.ContextRelease(ctx)
	CG.ContextSetAllowsFontSmoothing(ctx, false)
	CG.ContextSetShouldSmoothFonts(ctx, false)
	CG.ContextSetRGBFillColor(ctx, 0, 0, 0, 1)
	CG.ContextScaleCTM(ctx, CG.Float(scale), CG.Float(scale))
	n := 0
	for &row, ri in view.rows {
		for &piece, pi in row.pieces {
			for g, gi in piece.glyphs {
				pen := rl.glyph_origin(view, ri, pi, gi)
				if n >= len(fonts) {
					break
				}
				id := CG.Glyph(g.id)
				x := math.floor(f64(pen.x) * scale * 4 + 0.5) / (4 * scale)
				y := math.floor(f64(pen.y) * scale * 4 + 0.5) / (4 * scale)
				position := CG.Point{x, LOGICAL.y - y}
				CT.FontDrawGlyphs(CT.FontRef(fonts[n]), &id, &position, 1, ctx)
				n += 1
			}
		}
	}
	CG.ContextFlush(ctx)
	if transparent {
		for i in 0 ..< w * h {
			rest := 255 - int(img.px[4 * i + 3])
			for k in 0 ..< 4 {
				img.px[4 * i + k] = u8(min(int(img.px[4 * i + k]) + (clear_byte(k) * rest + 127) / 255, 255))
			}
		}
	}
	return img
}

@(private = "file")
wi_glyph_count :: proc(view: rl.View) -> (n: int) {
	for row in view.rows {
		for piece in row.pieces {
			n += len(piece.glyphs)
		}
	}
	return
}

// Mean channel difference over pixels either image inked.
@(private = "file")
wi_difference :: proc(a, b: Image) -> f64 {
	total, count := 0, 0
	for y in 0 ..< a.h {
		for x in 0 ..< a.w {
			if is_clear(a, x, y) && is_clear(b, x, y) {
				continue
			}
			count += 1
			pa, pb := pixel(a, x, y), pixel(b, x, y)
			for k in 0 ..< 3 {
				total += abs(pa[k] - pb[k])
			}
		}
	}
	return f64(total) / f64(max(count, 1) * 3)
}

// The CoreText references hold glyph ink only. A View built with the default
// collapsed selection also carries a caret, so it is painted transparent here.
@(private = "file")
wi_render :: proc(tt: ^testing.T, r: ^Rig, view: rl.View, scale: f64, hook: proc(user: rawptr) = nil, user: rawptr = nil) -> (Image, bool) {
	params := default_params(view, LOGICAL)
	params.cursor = {}
	return render(tt, r, LOGICAL, scale, []Panel_Case{{view, params}}, hook, user)
}

@(private = "file")
wi_drop_layout :: proc(user: rawptr) {
	layout_destroy((^Layout)(user))
}

@(test)
system_weights_paint_their_exact_hidden_faces :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig, other: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	if !rig_init(tt, &other) {return}
	defer rig_destroy(tt, &other)
	weights := [4]f32{400, 500, 600, 700}
	body := "Hamburgefonstiv 0123"
	for italic in ([]bool{false, true}) {
		layouts: [4]Layout
		views: [4]rl.View
		defer for &l in layouts {
			layout_destroy(&l)
		}
		for weight, i in weights {
			if !layout_init(tt, &layouts[i]) {return}
			view, built := wi_build(tt, &layouts[i], body, "", weight, italic)
			if !built {return}
			views[i] = view
			if !testing.expect(tt, len(view.faces) == 1 && len(view.details) == 1) {return}
			testing.expectf(tt, strings.has_prefix(view.faces[0].postscript_name, "."), "weight %v must use a hidden face, got %s", weight, view.faces[0].postscript_name)
			_, coordinate, has := wi_wght(view.details[0].identity)
			testing.expectf(tt, has && coordinate == f64(weight), "weight %v: coordinate %v", weight, coordinate)
			testing.expect_value(tt, view.details[0].identity.italic, italic)
		}
		for scale in SCALES {
			first: [4]Image
			for i in 0 ..< 4 {
				img, ok := wi_render(tt, &rig, views[i], scale)
				if !ok {return}
				first[i] = img
				errors: [4]f64
				for weight, j in weights {
					font := wi_system_font(f64(weight), italic)
					fonts := make([]rawptr, wi_glyph_count(views[i]), context.temp_allocator)
					for &f in fonts {
						f = font
					}
					errors[j] = wi_difference(img, wi_reference(views[i], fonts, scale))
					wi_release(font)
				}
				for j in 0 ..< 4 {
					if j != i {
						testing.expectf(tt, errors[i] * 2 < errors[j], "weight %v italic %v at %vx: differences %v", weights[i], italic, scale, errors)
					}
				}
			}
			// Reverse order, warm and in a painter that met the faces the other way.
			uploads := rig.painter.stats.uploads
			for k in 0 ..< 4 {
				i := 3 - k
				warm, ok := wi_render(tt, &rig, views[i], scale)
				reversed, ok2 := wi_render(tt, &other, views[i], scale)
				if !ok || !ok2 {return}
				testing.expect(tt, string(warm.px) == string(first[i].px), "a warm frame must restore its own ink")
				testing.expect(tt, string(reversed.px) == string(first[i].px), "insertion order must not change ink")
			}
			testing.expect_value(tt, rig.painter.stats.uploads, uploads)
		}
		// Layout destruction between prepare and encode, then eviction.
		for scale in SCALES {
			before, ok := wi_render(tt, &rig, views[1], scale)
			if !ok {return}
			// Clearing the layout cache releases its retained faces. The View stays
			// usable and a cold rebuild in the same workspace paints the same.
			testing.expect_value(tt, rl.workspace_cache_clear(&layouts[1].work), rl.Error.None)
			painter_trim(&rig.painter)
			cleared, cleared_ok := wi_render(tt, &rig, views[1], scale)
			if !cleared_ok {return}
			testing.expect(tt, string(cleared.px) == string(before.px), "a cleared layout cache must not change the View's ink")
			recold, recold_built := wi_build(tt, &layouts[1], body, "", 500, italic)
			if !recold_built {return}
			views[1] = recold
			recold_img, recold_ok := wi_render(tt, &rig, recold, scale)
			if !recold_ok {return}
			testing.expect(tt, string(recold_img.px) == string(before.px), "a cold rebuild must paint the same")
			painter_trim(&rig.painter)
			after, ok2 := wi_render(tt, &rig, views[1], scale, wi_drop_layout, &layouts[1])
			if !ok2 {return}
			testing.expect(tt, string(after.px) == string(before.px), "rerasterized ink must match")
			if !layout_init(tt, &layouts[1]) {return}
			rebuilt, built := wi_build(tt, &layouts[1], body, "", 500, italic)
			if !built {return}
			views[1] = rebuilt
			again, ok3 := wi_render(tt, &rig, rebuilt, scale)
			if !ok3 {return}
			testing.expect(tt, string(again.px) == string(before.px), "a fresh build must paint the same")
		}
	}
}

// The system UI base at `weight`, its bold trait copy and every family member,
// each retuned to that weight. The caller releases each.
@(private = "file")
wi_system_bases :: proc(weight: f64) -> []rawptr {
	bases := make([dynamic]rawptr, context.temp_allocator)
	append(&bases, wi_system_font(weight, false))
	ui := rawptr(CT.FontCreateUIFontForLanguage(.System, 16, nil))
	defer wi_release(ui)
	bold := rawptr(CT.FontCreateCopyWithSymbolicTraits(CT.FontRef(ui), 16, nil, {.Bold}, {.Bold}))
	if bold != nil {
		append(&bases, wi_varied(bold, weight, 16))
		wi_release(bold)
	}
	family := rawptr(CT.FontCopyFamilyName(CT.FontRef(ui)))
	defer wi_release(family)
	keys := [1]rawptr{rawptr(CT.kFontFamilyNameAttribute)}
	values := [1]rawptr{family}
	dict := CF.DictionaryCreate(nil, &keys[0], &values[0], 1, &CF.kTypeDictionaryKeyCallBacks, &CF.kTypeDictionaryValueCallBacks)
	defer wi_release(rawptr(dict))
	descriptor := rawptr(CT.FontDescriptorCreateWithAttributes(dict))
	defer wi_release(descriptor)
	matches := wi_descriptor_matching(descriptor, nil)
	if matches == nil {
		return bases[:]
	}
	defer wi_release(matches)
	for i in 0 ..< int(CF.ArrayGetCount(CF.ArrayRef(matches))) {
		member := rawptr(CF.ArrayGetValueAtIndex(CF.ArrayRef(matches), CF.Index(i)))
		font := rawptr(CT.FontCreateWithFontDescriptor(auto_cast member, 16, nil))
		append(&bases, wi_varied(font, weight, 16))
		wi_release(font)
	}
	return bases[:]
}

// CoreText's own line for `body` set entirely in `base`, +1.
@(private = "file")
wi_line :: proc(body: string, base: rawptr) -> rawptr {
	text := rawptr(CF.StringCreateWithBytes(nil, (^CF.UInt8)(raw_data(body)), CF.Index(len(body)), CF.StringEncoding(CF.StringBuiltInEncodings.UTF8), false))
	defer wi_release(text)
	attributed := CF.AttributedStringCreateMutable(nil, 0)
	defer wi_release(rawptr(attributed))
	CF.AttributedStringReplaceString(attributed, CF.Range{0, 0}, CF.StringRef(text))
	units := CF.StringGetLength(CF.StringRef(text))
	CF.AttributedStringSetAttribute(attributed, CF.Range{0, units}, CT.kFontAttributeName, base)
	typesetter := wi_typesetter_create(rawptr(attributed), nil)
	defer wi_release(typesetter)
	return wi_typesetter_line(typesetter, CF.Range{0, units})
}

// What CoreText reports for a font, read here and not by rich_layout.
@(private = "file")
WI_Face :: struct {
	italic, has_trait: bool,
	trait:             f64,
	count:             int,
	ids:               [32]i64,
	values:            [32]f64,
}

@(private = "file")
wi_read :: proc(number: rawptr, kind: CF.Index, out: rawptr) -> bool {
	return number != nil && wi_number_value(number, kind, out) != 0
}

@(private = "file")
wi_observe :: proc(font: rawptr, keys: WI_Keys) -> (face: WI_Face, ok: bool) {
	face.italic = wi_font_symbolic(font) & 1 != 0
	traits := wi_font_traits(font)
	defer wi_release(traits)
	if traits != nil {
		if number := wi_dictionary_value(traits, keys.weight_trait); number != nil {
			face.has_trait = true
			if !wi_read(number, CF.Index(6), &face.trait) {
				return face, false
			}
		}
	}
	axes := wi_variation_axes(font)
	if axes == nil {
		return face, true
	}
	defer wi_release(axes)
	face.count = int(CF.ArrayGetCount(CF.ArrayRef(axes)))
	if face.count > len(face.ids) {
		return face, false
	}
	variation := wi_font_variation(font)
	defer wi_release(variation)
	for i in 0 ..< face.count {
		entry := rawptr(CF.ArrayGetValueAtIndex(CF.ArrayRef(axes), CF.Index(i)))
		if !wi_read(wi_dictionary_value(entry, keys.axis_identifier), CF.Index(4), &face.ids[i]) ||
		   !wi_read(wi_dictionary_value(entry, keys.axis_default), CF.Index(6), &face.values[i]) {
			return face, false
		}
		if variation == nil {
			continue
		}
		key := wi_number_create(nil, CF.Index(4), &face.ids[i])
		number := wi_dictionary_value(variation, key)
		wi_release(key)
		if number != nil && !wi_read(number, CF.Index(6), &face.values[i]) {
			return face, false
		}
	}
	return face, true
}

// Slant, weight trait and every axis coordinate must equal the View's detail.
@(private = "file")
wi_same_identity :: proc(face: WI_Face, want: rl.Face_Identity) -> bool {
	if face.italic != want.italic || face.has_trait != want.has_trait || face.trait != want.trait || face.count != int(want.axis_count) {
		return false
	}
	axes := want.axes
	for i in 0 ..< face.count {
		found := false
		for j in 0 ..< int(want.axis_count) {
			found |= axes[j].id == face.ids[i] && axes[j].value == face.values[i]
		}
		if !found {
			return false
		}
	}
	return true
}

// "tag=value" for each axis of an identity.
@(private = "file")
wi_axis_text :: proc(identity: rl.Face_Identity) -> string {
	b := strings.builder_make(context.temp_allocator)
	axes := identity.axes
	for i in 0 ..< int(identity.axis_count) {
		id := axes[i].id
		tag := [4]u8{u8(id >> 24), u8(id >> 16), u8(id >> 8), u8(id)}
		fmt.sbprintf(&b, "%s=%v ", string(tag[:]), axes[i].value)
	}
	return strings.to_string(b)
}

// One run font per View glyph, only when the line's glyph IDs, PostScript names,
// sizes, slant, weight traits and variation coordinates all agree with the View.
// The first difference is added to `seen`.
@(private = "file")
wi_line_fonts :: proc(line: rawptr, view: rl.View, keys: WI_Keys, seen: ^strings.Builder) -> (fonts: []rawptr, ok: bool) {
	glyphs := make([dynamic]rl.Glyph, context.temp_allocator)
	for row in view.rows {
		for piece in row.pieces {
			append(&glyphs, ..piece.glyphs)
		}
	}
	out := make([dynamic]rawptr, context.temp_allocator)
	runs := CT.LineGetGlyphRuns(CT.LineRef(line))
	for r in 0 ..< int(CF.ArrayGetCount(runs)) {
		run := rawptr(CF.ArrayGetValueAtIndex(runs, CF.Index(r)))
		count := int(CT.RunGetGlyphCount(CT.RunRef(run)))
		ids := make([]u16, count, context.temp_allocator)
		wi_run_glyphs(run, CF.Range{0, 0}, raw_data(ids))
		font := wi_dictionary_value(wi_run_attributes(run), rawptr(CT.kFontAttributeName))
		name := rawptr(CT.FontCopyPostScriptName(CT.FontRef(font)))
		defer wi_release(name)
		for id in ids {
			n := len(out)
			if n >= len(glyphs) || glyphs[n].id != id {
				fmt.sbprintf(seen, "[glyph %d differs]", n)
				return nil, false
			}
			face := view.faces[glyphs[n].face]
			want := rawptr(CF.StringCreateWithBytes(nil, (^CF.UInt8)(raw_data(face.postscript_name)), CF.Index(len(face.postscript_name)), CF.StringEncoding(CF.StringBuiltInEncodings.UTF8), false))
			same := wi_equal(name, want) != 0 && f64(CT.FontGetSize(CT.FontRef(font))) == f64(face.size)
			wi_release(want)
			if !same {
				shown: [256]u8
				used: CF.Index
				units := CF.StringGetLength(CF.StringRef(name))
				CF.StringGetBytes(CF.StringRef(name), {0, units}, CF.StringEncoding(CF.StringBuiltInEncodings.UTF8), 0, false, &shown[0], CF.Index(len(shown)), &used)
				fmt.sbprintf(seen, "[glyph %d uses %s]", n, string(shown[:int(used)]))
				return nil, false
			}
			observed, readable := wi_observe(font, keys)
			if len(view.details) != len(view.faces) || !readable || !wi_same_identity(observed, view.details[glyphs[n].face].identity) {
				fmt.sbprintf(seen, "[glyph %d identity differs: trait %v italic %v axes %v]", n, observed.trait, observed.italic, observed.values[:clamp(observed.count, 0, 32)])
				return nil, false
			}
			append(&out, font)
		}
	}
	if len(out) != len(glyphs) {
		fmt.sbprintf(seen, "[%d of %d glyphs]", len(out), len(glyphs))
		return nil, false
	}
	return out[:], true
}

// The View reduced to the glyphs of one face, with that face's reference fonts.
@(private = "file")
wi_only :: proc(view: rl.View, fonts: []rawptr, face: uint) -> (only: rl.View, kept_fonts: []rawptr) {
	chosen := make([dynamic]rawptr, context.temp_allocator)
	rows := slice.clone(view.rows, context.temp_allocator)
	n := 0
	for &row in rows {
		pieces := slice.clone(row.pieces, context.temp_allocator)
		for &piece in pieces {
			glyphs := make([dynamic]rl.Glyph, context.temp_allocator)
			for g in piece.glyphs {
				if g.face == face {
					append(&glyphs, g)
					append(&chosen, fonts[n])
				}
				n += 1
			}
			piece.glyphs = glyphs[:]
		}
		row.pieces = pieces
	}
	only = view
	only.rows = rows
	return only, chosen[:]
}

// Ink count and half-open ink box {left, top, right, bottom}.
@(private = "file")
wi_ink :: proc(img: Image) -> (count: int, box: [4]int) {
	box = {img.w, img.h, 0, 0}
	for y in 0 ..< img.h {
		for x in 0 ..< img.w {
			if !is_clear(img, x, y) {
				count += 1
				box = {min(box[0], x), min(box[1], y), max(box[2], x + 1), max(box[3], y + 1)}
			}
		}
	}
	return
}

// Mean difference with `a` moved by (dx, dy), over pixels either image inked.
@(private = "file")
wi_shifted :: proc(a, b: Image, dx, dy: int) -> f64 {
	total, count := 0, 0
	for y in 1 ..< a.h - 1 {
		for x in 1 ..< a.w - 1 {
			if is_clear(a, x + dx, y + dy) && is_clear(b, x, y) {
				continue
			}
			count += 1
			pa, pb := pixel(a, x + dx, y + dy), pixel(b, x, y)
			for k in 0 ..< 3 {
				total += abs(pa[k] - pb[k])
			}
		}
	}
	return f64(total) / f64(max(count, 1) * 3)
}

// Logged only when the comparison fails, one line per face and never an
// assertion. d is against direct CoreText, comp against composited CoreText.
// Then ink counts and boxes (painter/direct), the best one-pixel shift, signed
// RGBA means (painter minus direct), the first pen phase and the axes.
@(private = "file")
wi_diagnose :: proc(tt: ^testing.T, r: ^Rig, view: rl.View, fonts: []rawptr, scale: f64) {
	for face, f in view.faces {
		only, chosen := wi_only(view, fonts, uint(f))
		if len(chosen) == 0 {
			continue
		}
		got, ok := wi_render(tt, r, only, scale)
		if !ok {
			return
		}
		direct := wi_reference(only, chosen, scale)
		composited := wi_reference(only, chosen, scale, true)
		sum: [4]int
		count, worst := 0, 0
		for y in 0 ..< got.h {
			for x in 0 ..< got.w {
				if is_clear(got, x, y) && is_clear(direct, x, y) {
					continue
				}
				count += 1
				a, b := pixel(got, x, y), pixel(direct, x, y)
				for k in 0 ..< 4 {
					sum[k] += a[k] - b[k]
					worst = max(worst, abs(a[k] - b[k]))
				}
			}
		}
		signed: [4]f64
		for k in 0 ..< 4 {
			signed[k] = f64(sum[k]) / f64(max(count, 1))
		}
		shift: [2]int
		shifted := wi_shifted(got, direct, 0, 0)
		for dy in -1 ..= 1 {
			for dx in -1 ..= 1 {
				if score := wi_shifted(got, direct, dx, dy); score < shifted {
					shift, shifted = {dx, dy}, score
				}
			}
		}
		pen: [2]int
		find: for &row, ri in only.rows {
			for &piece, pi in row.pieces {
				if len(piece.glyphs) > 0 {
					origin := rl.glyph_origin(only, ri, pi, 0)
					pen = {int(math.floor(f64(origin.x) * scale * 4 + 0.5)) %% 4, int(math.floor(f64(origin.y) * scale * 4 + 0.5)) %% 4}
					break find
				}
			}
		}
		got_count, got_box := wi_ink(got)
		ref_count, ref_box := wi_ink(direct)
		log.infof(
			"wi %vx %s d=%.2f comp=%.2f ink=%d/%d box=%v/%v shift=%v:%.2f rgba=%.1f max=%d q=%v %s",
			scale,
			face.postscript_name,
			wi_difference(got, direct),
			wi_difference(got, composited),
			got_count,
			ref_count,
			got_box,
			ref_box,
			shift,
			shifted,
			signed,
			worst,
			pen,
			wi_axis_text(view.details[f].identity),
		)
	}
}

@(test)
fallback_clusters_keep_their_exact_faces :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	body := "Ab 日本 😀"
	view, built := wi_build(tt, &lay, body, "", 500)
	if !built {return}
	testing.expect(tt, len(view.faces) >= 3, "Latin, Japanese and emoji faces expected")

	// CoreText fallback depends on the cascade of its base, and several system
	// instances share the requested weight. The reference is an independently
	// typeset line whose runs carry the glyphs, names and sizes the View reports.
	lines := make([dynamic]rawptr, context.temp_allocator)
	defer for line in lines {
		wi_release(line)
	}
	fonts: []rawptr // borrowed from `lines`
	keys, resolved := wi_keys(tt)
	if !resolved {return}
	seen := strings.builder_make(context.temp_allocator)
	for base in wi_system_bases(500) {
		defer wi_release(base)
		if fonts != nil {
			continue
		}
		line := wi_line(body, base)
		append(&lines, line)
		if found, matched := wi_line_fonts(line, view, keys, &seen); matched {
			fonts = found
		}
	}
	if !testing.expectf(tt, fonts != nil, "no CoreText line uses the View faces %v, saw %s", view.faces, strings.to_string(seen)) {return}
	for scale in SCALES {
		cold, ok := wi_render(tt, &rig, view, scale)
		warm, ok2 := wi_render(tt, &rig, view, scale)
		if !ok || !ok2 {return}
		difference := wi_difference(cold, wi_reference(view, fonts, scale))
		if !(difference < 8) {
			wi_diagnose(tt, &rig, view, fonts, scale)
		}
		testing.expectf(tt, difference < 8, "%vx: fallback ink differs from CoreText by %v", scale, difference)
		testing.expect(tt, string(warm.px) == string(cold.px))
		// The panel starts at its clip edge, so the leading caret uses a
		// 1 by 20 logical box. Hiding it changes no pixel outside that box.
		shown, ok3 := render(tt, &rig, LOGICAL, scale, []Panel_Case{{view, default_params(view, LOGICAL)}})
		if !ok3 {return}
		wrong, outside := 0, 0
		for y in 0 ..< shown.h {
			for x in 0 ..< shown.w {
				if x < int(1 * scale) && y < int(20 * scale) {
					wrong += int(pixel(shown, x, y) != [4]int{0, 0, 0, 255})
				} else {
					outside += int(pixel(shown, x, y) != pixel(cold, x, y))
				}
			}
		}
		testing.expectf(tt, wrong == 0 && outside == 0, "%vx: caret box has %d other pixels, %d changed outside", scale, wrong, outside)
	}
}

// Requires a real installed pair with one PostScript name and size but two
// effective coordinates. Without one this fails and says what was searched.
@(test)
equal_names_with_distinct_coordinates_do_not_alias :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	names, err := rl.enumerate_families(context.temp_allocator)
	if !testing.expect_value(tt, err, rl.Error.None) {return}
	families := make([dynamic]string, context.temp_allocator)
	append(&families, "") // system UI
	for name in names {
		cf := rawptr(CF.StringCreateWithBytes(nil, (^CF.UInt8)(raw_data(name)), CF.Index(len(name)), CF.StringEncoding(CF.StringBuiltInEncodings.UTF8), false))
		font := rawptr(CT.FontCreateWithName(CF.StringRef(cf), 16, nil))
		axes := wi_variation_axes(font)
		if axes != nil && CF.ArrayGetCount(CF.ArrayRef(axes)) > 0 {
			append(&families, name)
		}
		wi_release(axes)
		wi_release(font)
		wi_release(cf)
	}
	a, b: Layout
	if !layout_init(tt, &a) {return}
	defer layout_destroy(&a)
	if !layout_init(tt, &b) {return}
	defer layout_destroy(&b)
	for family in families {
		first, built := wi_build(tt, &a, "Hamburgefonstiv", family, 400)
		if !built {continue}
		// Widely separated coordinates first, so a found pair also has to differ in ink.
		for weight in ([]f32{700, 500, 450.25, 400.5, 400.1, 400.01, 400.001}) {
			second, built2 := wi_build(tt, &b, "Hamburgefonstiv", family, weight)
			if !built2 {continue}
			if len(first.details) != 1 || len(second.details) != 1 || first.faces[0] != second.faces[0] || first.details[0].identity == second.details[0].identity {
				continue
			}
			for scale in SCALES {
				x, ok := wi_render(tt, &rig, first, scale)
				y, ok2 := wi_render(tt, &rig, second, scale)
				z, ok3 := wi_render(tt, &rig, first, scale)
				if !ok || !ok2 || !ok3 {return}
				testing.expect(tt, string(x.px) == string(z.px), "the first coordinate must be restored")
				if weight >= 450 {
					testing.expect(tt, string(x.px) != string(y.px), "distinct coordinates must paint distinct ink")
				}
			}
			testing.expect_value(tt, len(rig.painter.fonts), 2)
			return
		}
	}
	testing.expectf(tt, false, "no equal-name collision among %d variable families", len(families))
}

@(test)
invalid_face_requests_fail_cold_and_warm :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := wi_build(tt, &lay, "Hamburgefonstiv", "", 500)
	if !built {return}
	if !testing.expect(tt, len(view.faces) == 1 && len(view.details) == 1) {return}
	face, good := view.faces[0], view.details[0]
	axis, _, has := wi_wght(good.identity)
	if !testing.expect(tt, has) {return}

	Case :: struct {
		face:   rl.Face,
		detail: rl.Face_Detail,
		want:   Error,
	}
	cases: [8]Case
	for &c in cases {
		c = Case{face, good, .Face_Substituted}
	}
	cases[0].detail.identity.axes[axis].value = math.nan_f64()
	cases[0].want = .Bad_Face
	cases[1].detail.origin.weight = math.inf_f32(1)
	cases[1].want = .Bad_Face
	cases[2].face.size = 0
	cases[2].want = .Bad_Face
	cases[3].face.postscript_name = ""
	cases[3].want = .Bad_Face
	cases[4].detail.identity.axes[axis].value = 1e9
	cases[5].detail.identity.axis_count = 0
	cases[5].detail.identity.axes = {}
	cases[6].detail.identity.italic = true
	cases[7].face.postscript_name = "No-Such-Face-Name"

	p := &rig.painter
	for pass in 0 ..< 2 {
		resident := len(p.fonts)
		for &c, i in cases {
			_, err := font_resolve(p, c.face.postscript_name, c.face.size, "H", &c.detail)
			testing.expectf(tt, err == c.want, "pass %d case %d: %v", pass, i, err)
		}
		testing.expect_value(tt, len(p.fonts), resident)
		if pass > 0 {break}

		saved := p.allocator
		p.allocator = mem.Allocator{wi_failing_allocator, nil}
		_, oom := font_resolve(p, face.postscript_name, face.size, "H", &good)
		p.allocator = saved
		testing.expect_value(tt, oom, Error.Out_Of_Memory)
		limit := p.limits.max_fonts
		p.limits.max_fonts = 0
		_, full := font_resolve(p, face.postscript_name, face.size, "H", &good)
		p.limits.max_fonts = limit
		testing.expect_value(tt, full, Error.Limit)
		testing.expect_value(tt, len(p.fonts), 0)
		id, ok := font_resolve(p, face.postscript_name, face.size, "H", &good)
		testing.expect_value(tt, ok, Error.None)
		again, hit := font_resolve(p, face.postscript_name, face.size, "H", &good)
		testing.expect_value(tt, hit, Error.None)
		testing.expect_value(tt, again, id)
	}

	// A misaligned detail slice publishes nothing and leaves the frame usable.
	of, opened := open_frame(tt, &rig, LOGICAL, 1)
	if !opened {return}
	defer close_frame(&rig, of)
	bad := view
	bad.details = []rl.Face_Detail{good, good}
	params := default_params(view, LOGICAL)
	_, err := prepare_panel(p, of.frame, bad, &params)
	testing.expect_value(tt, err, Error.Bad_Face)
	testing.expect_value(tt, len(frame_slabs(&rig, of).draws), 0)
	_, err = prepare_panel(p, of.frame, view, &params)
	testing.expect_value(tt, err, Error.None)
}

@(private = "file")
wi_named_font :: proc(name: string, size: f64) -> rawptr {
	cf := rawptr(CF.StringCreateWithBytes(nil, (^CF.UInt8)(raw_data(name)), CF.Index(len(name)), CF.StringEncoding(CF.StringBuiltInEncodings.UTF8), false))
	defer wi_release(cf)
	return rawptr(CT.FontCreateWithName(CF.StringRef(cf), CG.Float(size), nil))
}

// Public static faces and hidden system faces with a second span size, so one
// View holds two sizes of one weight.
@(test)
static_faces_and_size_overrides_paint_their_exact_faces :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	weights := [3]f32{400, 500, 700}
	static_names := [3]string{"HelveticaNeue", "HelveticaNeue-Medium", "HelveticaNeue-Bold"}
	body := "Hamburg 0123"
	spans := [1]rich.Rich_Span{{from = 8, to = 12, font_size = {true, 24}}}
	for family in ([]string{"Helvetica Neue", ""}) {
		for weight, i in weights {
			lay: Layout
			if !layout_init(tt, &lay) {return}
			defer layout_destroy(&lay)
			view, built := wi_build(tt, &lay, body, family, weight, false, spans[:])
			if !built {return}
			if !testing.expect(tt, len(view.faces) == 2 && len(view.details) == 2, "one face per size expected") {return}
			testing.expect(tt, view.faces[0].size + view.faces[1].size == 40)
			if len(family) > 0 {
				for face in view.faces {
					testing.expect_value(tt, face.postscript_name, static_names[i])
				}
			}
			for scale in SCALES {
				cold, ok := wi_render(tt, &rig, view, scale)
				warm, ok2 := wi_render(tt, &rig, view, scale)
				if !ok || !ok2 {return}
				testing.expect(tt, string(warm.px) == string(cold.px))
				errors: [3]f64
				for other, j in weights {
					small, large: rawptr
					if len(family) > 0 {
						small, large = wi_named_font(static_names[j], 16), wi_named_font(static_names[j], 24)
					} else {
						small, large = wi_system_font(f64(other), false, 16), wi_system_font(f64(other), false, 24)
					}
					fonts := make([dynamic]rawptr, context.temp_allocator)
					for row in view.rows {
						for piece in row.pieces {
							for g in piece.glyphs {
								append(&fonts, large if view.faces[g.face].size == 24 else small)
							}
						}
					}
					errors[j] = wi_difference(cold, wi_reference(view, fonts[:], scale))
					wi_release(small)
					wi_release(large)
				}
				for j in 0 ..< 3 {
					if j != i {
						testing.expectf(tt, errors[i] * 2 < errors[j], "family %q weight %v at %vx: differences %v", family, weight, scale, errors)
					}
				}
			}
		}
	}
}

// Negative controls for the production lookup the model replay drives: every
// single difference in the key must miss a resident record.
@(test)
lookup_admission_never_aliases_distinct_identities :: proc(tt: ^testing.T) {
	base: rl.Face_Detail
	base.identity.has_trait = true
	base.identity.trait = 0.23
	base.identity.axis_count = 2
	base.identity.axes[0] = rl.Face_Axis{1, 16}
	base.identity.axes[1] = rl.Face_Axis{2, 500}
	base.origin = rl.Face_Origin{system = true, base_size = 16, size = 16, weight = 500}
	fonts := []Font_Rec{{name = "Face", size = 16, enriched = true, identity = base.identity}}

	same := base
	same.origin.weight = 600 // a hint, not part of the key
	wi_expect_admission(tt, fonts, 2, "Face", 16, &same, .Hit)

	other: [5]rl.Face_Detail
	for &d in other {
		d = base
	}
	other[0].identity.italic = true
	other[1].identity.trait = 0.3
	other[2].identity.axes[1].value = 500.0000001
	other[3].identity.axis_count = 1
	other[3].identity.axes[1] = {}
	other[4].identity.has_trait = false
	other[4].identity.trait = 0
	for &d in other {
		wi_expect_admission(tt, fonts, 2, "Face", 16, &d, .Create)
		wi_expect_admission(tt, fonts, 1, "Face", 16, &d, .Limit)
	}
	wi_expect_admission(tt, fonts, 2, "Face", 17, &base, .Create)
	wi_expect_admission(tt, fonts, 2, "Other", 16, &base, .Create)

	// Records with and without a detail never serve each other.
	wi_expect_admission(tt, fonts, 2, "Face", 16, nil, .Create)
	legacy := []Font_Rec{{name = "Face", size = 16}}
	wi_expect_admission(tt, legacy, 2, "Face", 16, nil, .Hit)
	wi_expect_admission(tt, legacy, 2, "Face", 16, &base, .Create)

	bad: [4]rl.Face_Detail
	for &d in bad {
		d = base
	}
	bad[0].identity.axes[1].id = 1 // repeated axis
	bad[1].identity.axes[2].value = 1 // unused slot
	bad[2].identity.has_trait = false // trait without the flag
	bad[3].origin.system = false // named base without a name
	for &d in bad {
		wi_expect_admission(tt, fonts, 2, "Face", 16, &d, .Bad_Face)
	}
}

@(private = "file")
wi_expect_admission :: proc(tt: ^testing.T, fonts: []Font_Rec, max_fonts: int, name: string, size: f32, detail: ^rl.Face_Detail, want: Font_Admission, loc := #caller_location) {
	_, got := font_admit(fonts, max_fonts, name, size, detail)
	testing.expect_value(tt, got, want, loc = loc)
}

@(private = "file")
wi_failing_allocator :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		return nil, .Out_Of_Memory
	}
	return nil, nil
}
