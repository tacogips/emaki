#+build darwin
#+test
package rich_paint

// Mixed styles from source bytes to Metal pixels (run-design.md). A real store,
// command state, layout and paint plan are compared with literal styles and a
// separate CTLine built from fixture fonts. Expected pens, sprites, strips and
// pixels never come from the view, the draw list or the painter cache. The cache
// is only read to resolve the literal key of each expected glyph.

import "core:math"
import "core:testing"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import NS "core:sys/darwin/Foundation"
import r "../rich"
import cm "../rich_commands"
import rl "../rich_layout"
import t_ "../typography"
import gm "../../vendor/gekko/gpu"

@(private = "file")
BODY :: "Z\n猫\tHHH"
@(private = "file")
LOGICAL := [2]f64{200, 80}
@(private = "file")
VIEWPORT := rl.IRect{10, 6, 160, 66}
@(private = "file")
ORIGIN := [2]f64{3, 2}
// Z, then the cat and the three Hs. Tab spaces have no ink.
@(private = "file")
INKED :: 5

@(private = "file")
BLACK :: Color{0, 0, 0, 1}
@(private = "file")
PURPLE :: Color{0.5, 0, 0.5, 1}

// One attribute range of a reference line in hand mapped UTF-16 offsets.
@(private = "file")
Trait_Range :: struct {
	from, to:     int,
	bold, italic: bool,
	size:         f64,
}

@(private = "file")
Ref_Glyph :: struct {
	id:     CG.Glyph,
	font:   CT.FontRef, // borrowed from the line
	name:   string,
	size:   f32,
	unit:   int,
	x, y:   f64, // CTLine position
}

@(private = "file")
Ref_Line :: struct {
	line:                   CT.LineRef,
	glyphs:                 [dynamic]Ref_Glyph,
	width, ascent, descent: f64,
}

@(private = "file")
ref_line :: proc(tt: ^testing.T, body: string, ranges: []Trait_Range) -> (out: Ref_Line, ok: bool) {
	text := CF.StringCreateWithBytes(nil, (^CF.UInt8)(raw_data(body)), CF.Index(len(body)), CF.StringEncoding(0x08000100), false)
	defer CF.Release(CF.TypeRef(text))
	mutable := CF.AttributedStringCreateMutable(nil, 0)
	defer CF.Release(CF.TypeRef(mutable))
	CF.AttributedStringReplaceString(mutable, CF.Range{0, 0}, text)
	family := "Helvetica"
	name := CF.StringCreateWithBytes(nil, (^CF.UInt8)(raw_data(family)), CF.Index(len(family)), CF.StringEncoding(0x08000100), false)
	defer CF.Release(CF.TypeRef(name))
	for span in ranges {
		font := CT.FontCreateWithName(name, CG.Float(span.size), nil)
		traits: CT.FontSymbolicTraits
		if span.bold {traits += {.Bold}}
		if span.italic {traits += {.Italic}}
		if traits != {} {
			traited := CT.FontCreateCopyWithSymbolicTraits(font, CG.Float(span.size), nil, traits, {.Bold, .Italic})
			if !testing.expect(tt, traited != nil) {
				CF.Release(CF.TypeRef(font))
				return
			}
			CF.Release(CF.TypeRef(font))
			font = traited
		}
		CF.AttributedStringSetAttribute(mutable, CF.Range{CF.Index(span.from), CF.Index(span.to - span.from)}, CT.kFontAttributeName, rawptr(font))
		CF.Release(CF.TypeRef(font))
	}
	frozen := CF.AttributedStringCreateCopy(nil, mutable)
	defer CF.Release(CF.TypeRef(frozen))
	out.line = CT.LineCreateWithAttributedString(frozen)
	if !testing.expect(tt, out.line != nil) {return}
	ascent, descent, leading: CG.Float
	out.width = f64(CT.LineGetTypographicBounds(out.line, &ascent, &descent, &leading))
	out.ascent, out.descent = f64(ascent), f64(descent)
	out.glyphs = make([dynamic]Ref_Glyph, context.temp_allocator)
	runs := CT.LineGetGlyphRuns(out.line)
	for i in 0 ..< int(CF.ArrayGetCount(runs)) {
		run := CT.RunRef(CF.ArrayGetValueAtIndex(runs, CF.Index(i)))
		font := CT.FontRef(CF.DictionaryGetValue(CT.RunGetAttributes(run), rawptr(CT.kFontAttributeName)))
		postscript := CT.FontCopyPostScriptName(font)
		buffer := make([]u8, 256, context.temp_allocator)
		used: CF.Index
		count := CF.StringGetLength(CF.StringRef(postscript))
		CF.StringGetBytes(CF.StringRef(postscript), {0, count}, CF.StringEncoding(0x08000100), 0, false, &buffer[0], 256, &used)
		CF.Release(CF.TypeRef(postscript))
		size: f32
		for j in 0 ..< int(CT.RunGetGlyphCount(run)) {
			one := CF.Range{CF.Index(j), 1}
			id: CG.Glyph
			position: CG.Point
			unit: CF.Index
			CT.RunGetGlyphs(run, one, &id)
			CT.RunGetPositions(run, one, &position)
			CT.RunGetStringIndices(run, one, &unit)
			for span in ranges {
				if int(unit) >= span.from && int(unit) < span.to {size = f32(span.size)}
			}
			append(&out.glyphs, Ref_Glyph{id, font, string(buffer[:used]), size, int(unit), f64(position.x), f64(position.y)})
		}
	}
	return out, true
}

@(private = "file")
ref_destroy :: proc(line: ^Ref_Line) {
	if line.line != nil {CF.Release(CF.TypeRef(line.line))}
	line^ = {}
}

// One expected glyph in target coordinates.
@(private = "file")
Expected :: struct {
	ref:                Ref_Glyph,
	pen:                [2]f64,
	advance:            f64,
	row_top, row_height: f64,
	color:              Color,
}

// The layout keeps View coordinates in f32: row top + centered ascent and
// descent, alignment from the typographic width, then native offsets.
@(private = "file")
place :: proc(line: Ref_Line, index: int, row_y, height: f32, center: bool, color: Color) -> Expected {
	g := line.glyphs[index]
	ascent, descent := f32(line.ascent), f32(line.descent)
	baseline := row_y + (height - ascent - descent) / 2 + ascent
	left := f32(VIEWPORT.x)
	if center {
		left += (f32(VIEWPORT.w) - f32(line.width)) / 2
	}
	x := left + f32(g.x)
	y := baseline - f32(g.y)
	next := line.width
	if index + 1 < len(line.glyphs) {next = line.glyphs[index + 1].x}
	return Expected {
		ref = g,
		pen = {f64(x) + ORIGIN.x, f64(y) + ORIGIN.y},
		advance = next - g.x,
		row_top = f64(row_y) + ORIGIN.y,
		row_height = f64(height),
		color = color,
	}
}

@(private = "file")
quarter :: proc(pen, scale: f64) -> (whole: i64, phase: int) {
	q := i64(math.floor(pen * scale * 4 + 0.5))
	whole = i64(math.floor(f64(q) / 4))
	return whole, int(q - whole * 4)
}

// A bitmap drawn only by CoreText. Each glyph sits on the quarter pixel its pen
// rounds to, which is the documented raster phase.
@(private = "file")
coretext_image :: proc(glyphs: []Expected, scale: f64, background: [3]u8, colors: []Color) -> Image {
	w, h := int(LOGICAL.x * scale), int(LOGICAL.y * scale)
	bgra := make([]u8, w * h * 4, context.temp_allocator)
	for i in 0 ..< w * h {
		bgra[4 * i + 0], bgra[4 * i + 1], bgra[4 * i + 2], bgra[4 * i + 3] = background[2], background[1], background[0], 255
	}
	space := CG.ColorSpaceCreateDeviceRGB()
	defer CG.ColorSpaceRelease(space)
	info := CG.BitmapInfo(u32(CG.ImageAlphaInfo.PremultipliedFirst) | u32(CG.BitmapInfo.ByteOrder32Little))
	ctx := CG.BitmapContextCreate(raw_data(bgra), uint(w), uint(h), 8, uint(w * 4), space, info)
	defer CG.ContextRelease(ctx)
	CG.ContextSetAllowsAntialiasing(ctx, true)
	CG.ContextSetShouldAntialias(ctx, true)
	CG.ContextSetAllowsFontSmoothing(ctx, false)
	CG.ContextSetShouldSmoothFonts(ctx, false)
	CG.ContextScaleCTM(ctx, CG.Float(scale), CG.Float(scale))
	for g, i in glyphs {
		c := colors[i]
		CG.ContextSetRGBFillColor(ctx, CG.Float(c[0]), CG.Float(c[1]), CG.Float(c[2]), CG.Float(c[3]))
		id := g.ref.id
		x := math.floor(g.pen.x * scale * 4 + 0.5) / 4 / scale
		y := math.floor(g.pen.y * scale * 4 + 0.5) / 4 / scale
		position := CG.Point{CG.Float(x), CG.Float(LOGICAL.y - y)}
		CT.FontDrawGlyphs(g.ref.font, &id, &position, 1, ctx)
	}
	CG.ContextFlush(ctx)
	for i in 0 ..< w * h {
		bgra[4 * i], bgra[4 * i + 2] = bgra[4 * i + 2], bgra[4 * i]
	}
	return Image{w = w, h = h, px = bgra}
}

@(private = "file")
pixel_center_inside :: proc(rect: gm.Rect, x, y: int, scale, margin: f64) -> bool {
	px, py := (f64(x) + 0.5) / scale, (f64(y) + 0.5) / scale
	return px >= rect.x - margin && px < rect.x + rect.width + margin && py >= rect.y - margin && py < rect.y + rect.height + margin
}

@(private = "file")
near_rect :: proc(tt: ^testing.T, got, want: gm.Rect, loc := #caller_location) {
	testing.expectf(tt, abs(got.x - want.x) <= 1.0 / 64 && abs(got.y - want.y) <= 1.0 / 64 && abs(got.width - want.width) <= 1.0 / 64 && abs(got.height - want.height) <= 1.0 / 64, "rect %v, want %v", got, want, loc = loc)
}

// build_styled restores the mixed spans into a real store and command state.
// `colors` are the literal colors of the three Hs.
@(private = "file")
build_styled :: proc(tt: ^testing.T, l: ^Layout, colors: [3]Color) -> (view: rl.View, ok: bool) {
	spans := []r.Rich_Span {
		{from = 0, to = 1, font_size = {true, 24}, color = {true, PURPLE}},
		{from = 2, to = 9, bold = {true, true}, italic = {true, true}, underline = {true, true}, strike = {true, true}},
		{from = 5, to = 7, bold = {true, false}, italic = {true, false}, underline = {true, false}, strike = {true, false}},
		{from = 6, to = 7, color = {true, colors[0]}},
		{from = 7, to = 8, color = {true, colors[1]}},
		{from = 8, to = 9, color = {true, colors[2]}},
	}
	blocks := []r.Block_Entry{{line = 1, layout = {align = .Center}}}
	store: r.Rich_Store
	r.store_init(&store)
	defer r.store_destroy(&store)
	if !testing.expect_value(tt, r.store_restore(&store, BODY, spans, blocks, nil), r.Error.None) {return}
	editor: cm.Rich_Commands
	if !testing.expect_value(tt, cm.init(&editor, BODY, &store), cm.Error.None) {return}
	defer cm.destroy(&editor)
	font, status := t_.named_font("Helvetica")
	if !testing.expect_value(tt, status, t_.Status.Ok) {return}
	options := rl.Options {
		inputs     = rl.Inputs{viewport = VIEWPORT, wrap_width = VIEWPORT.w, wrap = true},
		font       = t_.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		foreground = BLACK,
	}
	if !testing.expect_value(tt, rl.build_commands(&l.plan, &l.work, &editor, options), rl.Error.None) {return}
	return rl.view(&l.plan), true
}

@(private = "file")
styled_params :: proc(view: rl.View, classes: []Segment_Class) -> Panel_Params {
	params := default_params(view, LOGICAL)
	params.origin = ORIGIN
	params.cursor = {}
	params.meta.classes = classes
	return params
}

// The first line is sized, so it is drawn after the ordinary second line.
@(private = "file")
CLASSES := [2]Segment_Class{{line = 0, bytes = {0, 1}, sized = true}, {line = 1, bytes = {2, 9}, sized = false}}

// expected_glyphs lists the inked glyphs in paint order: the cat and Hs of the
// ordinary row, then the sized Z.
@(private = "file")
expected_glyphs :: proc(z, mixed: Ref_Line, colors: [3]Color) -> (out: [INKED]Expected) {
	// The sized row is 24 * 20 / 16 = 30 high and the next row starts below it.
	z_y := f32(VIEWPORT.y)
	mixed_y := z_y + 30
	out[0] = place(mixed, 0, mixed_y, 20, true, BLACK)
	for i in 0 ..< 3 {
		out[1 + i] = place(mixed, 4 + i, mixed_y, 20, true, colors[i])
	}
	out[4] = place(z, 0, z_y, 30, false, PURPLE)
	return
}

// expected_strips derives the cat strip and the joined strip under the last two
// Hs from reference advances: underline cat, underline HH, strike cat, strike HH.
@(private = "file")
expected_strips :: proc(glyphs: [INKED]Expected) -> (out: [4]gm.Rect) {
	cat, second, third := glyphs[0], glyphs[2], glyphs[3]
	spans := [2][3]f64{{cat.pen.x, cat.advance, 0}, {second.pen.x, third.pen.x + third.advance - second.pen.x, 0}}
	faces := [2]Ref_Glyph{cat.ref, second.ref}
	baseline := cat.pen.y
	under := min(baseline + 1, cat.row_top + cat.row_height - 1)
	for span, i in spans {
		out[i] = gm.Rect{span[0], under, span[1], 1}
		through := baseline - 0.35 * f64(CT.FontGetAscent(faces[i].font)) - 0.5
		out[2 + i] = gm.Rect{span[0], through, span[1], 1}
	}
	return
}

@(private = "file")
check_view :: proc(tt: ^testing.T, view: rl.View, glyphs: [INKED]Expected, mixed: Ref_Line, colors: [3]Color) {
	lined := r.Opt(rl.Decoration){true, rl.Decoration{BLACK, 1}}
	both := rl.Style{weight = 700, italic = true, color = BLACK, underline = lined, strike = lined}
	styles := [5]rl.Style{both, {weight = 400, color = BLACK}, {weight = 400, color = colors[0]}, both, both}
	styles[3].color, styles[4].color = colors[1], colors[2]
	display := [5]rl.R{{0, 3}, {3, 6}, {6, 7}, {7, 8}, {8, 9}}
	source := [5]rl.R{{2, 5}, {5, 6}, {6, 7}, {7, 8}, {8, 9}}
	if !testing.expect_value(tt, len(view.rows), 2) {return}
	testing.expect_value(tt, len(view.backgrounds), 0)
	covered: [9]bool
	units := 0
	for piece in view.rows[1].pieces {
		k := 0
		for k < 4 && piece.display.from >= display[k].to {k += 1}
		testing.expect_value(tt, piece.style, styles[k])
		testing.expect(tt, piece.display.to <= display[k].to)
		for g in piece.glyphs {
			testing.expect_value(tt, g.bytes, source[k])
			if !testing.expect(tt, units < len(mixed.glyphs)) {return}
			want := mixed.glyphs[units]
			units += 1
			testing.expect_value(tt, g.id, u16(want.id))
			testing.expect_value(tt, view.faces[g.face].postscript_name, want.name)
			testing.expect_value(tt, view.faces[g.face].size, want.size)
			for i in g.display.from ..< g.display.to {covered[i] = true}
		}
	}
	testing.expect_value(tt, units, len(mixed.glyphs))
	for value in covered {testing.expect(tt, value)}
	// Pens of every inked glyph, in View coordinates plus the panel origin.
	found := 0
	for &row, ri in view.rows {
		for &piece, pi in row.pieces {
			for g, gi in piece.glyphs {
				origin := rl.glyph_origin(view, ri, pi, gi)
				for want in glyphs {
					pen := [2]f64{f64(origin.x) + ORIGIN.x, f64(origin.y) + ORIGIN.y}
					if g.id == u16(want.ref.id) && abs(pen.x - want.pen.x) <= 1.0 / 64 && abs(pen.y - want.pen.y) <= 1.0 / 64 {
						found += 1
						break
					}
				}
			}
		}
	}
	testing.expect_value(tt, found, INKED)
}

@(private = "file")
check_prepared :: proc(tt: ^testing.T, rig: ^Rig, view: rl.View, scale: f64, glyphs: [INKED]Expected, strips: [4]gm.Rect) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	of, ok := open_frame(tt, rig, LOGICAL, scale)
	if !ok {return}
	defer close_frame(rig, of)
	params := styled_params(view, CLASSES[:])
	_, err := prepare_panel(&rig.painter, of.frame, view, &params)
	if !testing.expect_value(tt, err, Error.None) {return}
	fr := frame_slabs(rig, of)
	if !testing.expect_value(tt, len(fr.draws), INKED) || !testing.expect_value(tt, len(fr.quads), 4) {return}
	// Ordinary ink, its underline and strike, then the sized ink.
	if testing.expect_value(tt, len(fr.spans), 3) {
		testing.expect_value(tt, fr.spans[0], Span{.Sprite, 0, 4})
		testing.expect_value(tt, fr.spans[1], Span{.Quad, 0, 4})
		testing.expect_value(tt, fr.spans[2], Span{.Sprite, 4, 1})
	}
	for quad, i in fr.quads {
		near_rect(tt, quad.bounds, strips[i])
		testing.expect_value(tt, quad.rgba, BLACK)
	}
	s := u32(scale)
	for want, i in glyphs {
		fid := -1
		for font, n in rig.painter.fonts {
			if font.name == want.ref.name && font.size == want.ref.size {fid = n}
		}
		if !testing.expectf(tt, fid >= 0, "no painter font %s", want.ref.name) {continue}
		wx, phx := quarter(want.pen.x, scale)
		wy, phy := quarter(want.pen.y, scale)
		key := make_key(.Glyph, u32(fid), u64(want.ref.id), {phx, phy}, {scale, scale}, want.color)
		id, cached := rig.painter.index[key]
		if !testing.expectf(tt, cached, "glyph %d: no raster for the literal color and phase", i) {continue}
		entry := rig.painter.entries[id]
		draw := fr.draws[i]
		testing.expect_value(tt, draw.page, entry.page)
		testing.expect_value(tt, draw.atlas, [2]i32{entry.x, entry.y})
		testing.expect_value(tt, draw.size, [2]i32{entry.width, entry.height})
		testing.expect_value(tt, draw.origin, [2]i32{i32(wx) + entry.left, i32(wy) + entry.top})
		// Translated viewport {13, 8, 160, 66}.
		testing.expect_value(tt, draw.scissor, [4]u32{13 * s, 8 * s, 173 * s, 74 * s})
	}
}

@(private = "file")
check_pixels :: proc(tt: ^testing.T, img: Image, scale: f64, glyphs: [INKED]Expected, strips: [4]gm.Rect) {
	list := glyphs
	colors: [INKED]Color
	for g, i in glyphs {colors[i] = g.color}
	surface := [3]u8{u8(clear_byte(0)), u8(clear_byte(1)), u8(clear_byte(2))}
	ref := coretext_image(list[:], scale, surface, colors[:])
	for strip in strips {
		for y in 0 ..< ref.h {
			for x in 0 ..< ref.w {
				if pixel_center_inside(strip, x, y, scale, 0) {
					o := 4 * (y * ref.w + x)
					ref.px[o], ref.px[o + 1], ref.px[o + 2] = 0, 0, 0
				}
			}
		}
	}
	coverage: [INKED]Image
	for i in 0 ..< INKED {
		white := [1]Color{{1, 1, 1, 1}}
		coverage[i] = coretext_image(list[i:i + 1], scale, {}, white[:])
	}
	interior_total := 0
	for want, i in glyphs {
		box := gm.Pixel_Box {
			int(math.floor(want.pen.x * scale)),
			int(math.floor(want.row_top * scale)),
			int(math.ceil((want.pen.x + want.advance) * scale)),
			int(math.ceil((want.row_top + want.row_height) * scale)),
		}
		testing.expectf(tt, ink_in(ref, box) > 0 && ink_in(img, box) > 0, "run %d at %vx: missing ink", i, scale)
		total, count, interior := 0, 0, 0
		for y in box.top ..< box.bottom {
			for x in box.left ..< box.right {
				if is_clear(ref, x, y) && is_clear(img, x, y) {continue}
				got, expected := pixel(img, x, y), pixel(ref, x, y)
				for k in 0 ..< 3 {total += abs(got[k] - expected[k])}
				count += 1
			}
		}
		testing.expectf(tt, count > 0 && f64(total) / f64(max(count, 1) * 3) < 24, "run %d at %vx: mean difference %v", i, scale, f64(total) / f64(max(count, 1) * 3))
		// Fully covered pixels of this glyph alone follow source-over exactly once.
		for y in 0 ..< img.h {
			scan: for x in 0 ..< img.w {
				if pixel(coverage[i], x, y)[0] != 255 {continue}
				for other, j in coverage {
					if j != i && pixel(other, x, y)[0] != 0 {continue scan}
				}
				for strip in strips {
					if pixel_center_inside(strip, x, y, scale, 1 / scale) {continue scan}
				}
				interior += 1
				got := pixel(img, x, y)
				alpha := f64(want.color[3])
				for k in 0 ..< 3 {
					expected := f64(want.color[k]) * 255 * alpha + f64(surface[k]) * (1 - alpha)
					if abs(f64(got[k]) - expected) > 2 {
						testing.expectf(tt, false, "run %d at %vx pixel %d,%d channel %d: got %d want %v", i, scale, x, y, k, got[k], expected)
						return
					}
				}
			}
		}
		if scale == 2 {
			testing.expectf(tt, interior > 0, "run %d: no interior sample", i)
		}
		interior_total += interior
	}
	testing.expect(tt, interior_total > 0)
	// Strips are solid where literal, absent under the tab and the undecorated H.
	for strip in strips {
		x := int((strip.x + strip.width / 2) * scale)
		y := int(math.ceil(strip.y * scale - 0.5))
		got := pixel(img, x, y)
		testing.expectf(tt, got[0] <= 2 && got[1] <= 2 && got[2] <= 2, "strip %v at %vx: %v", strip, scale, got)
	}
	cat, plain := glyphs[0], glyphs[1]
	tab_middle := int((cat.pen.x + cat.advance + plain.pen.x) / 2 * scale)
	plain_middle := int((plain.pen.x + plain.advance / 2) * scale)
	under := int(math.ceil(strips[0].y * scale - 0.5))
	through := int(math.ceil(strips[3].y * scale - 0.5))
	testing.expect(tt, is_clear(img, tab_middle, under))
	testing.expect(tt, is_clear(img, tab_middle, through))
	testing.expect(tt, is_clear(img, plain_middle, under))
}

@(private = "file")
reference_lines :: proc(tt: ^testing.T) -> (z, mixed: Ref_Line, ok: bool) {
	z, ok = ref_line(tt, "Z", {{0, 1, false, false, 24}})
	if !ok {return}
	// UTF-16: cat 0, tab spaces 1..3, Hs 4..6.
	mixed, ok = ref_line(tt, "猫   HHH", {{0, 1, true, true, 16}, {1, 5, false, false, 16}, {5, 7, true, true, 16}})
	if ok {
		ok = testing.expect_value(tt, len(mixed.glyphs), 7) && testing.expect_value(tt, len(z.glyphs), 1)
		for g, i in mixed.glyphs {
			ok &&= testing.expect_value(tt, g.unit, i)
		}
	}
	return
}

@(test)
styled_runs_reach_literal_pens_sprites_strips_and_pixels :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	z, mixed, ok := reference_lines(tt)
	defer ref_destroy(&z)
	defer ref_destroy(&mixed)
	if !ok {return}

	first := [3]Color{{1, 0, 0, 1}, {0, 0.6, 0, 1}, {0, 0, 1, 1}}
	rgb := [3]Color{{0, 0.4, 0.8, 1}, {0.8, 0, 0.4, 1}, {0.4, 0.8, 0, 1}}
	alpha := rgb
	for &color in alpha {color[3] = 0.5}
	sets := [4][3]Color{first, rgb, alpha, first}

	for scale in SCALES {
		for colors, pass in sets {
			lay: Layout
			if !layout_init(tt, &lay) {return}
			defer layout_destroy(&lay)
			view, built := build_styled(tt, &lay, colors)
			if !built {return}
			glyphs := expected_glyphs(z, mixed, colors)
			strips := expected_strips(glyphs)
			check_view(tt, view, glyphs, mixed, colors)

			before := painter_stats(&rig.painter)
			check_prepared(tt, &rig, view, scale, glyphs, strips)
			after := painter_stats(&rig.painter)
			switch pass {
			case 1, 2:
				// New colors miss while the unchanged cat and Z stay warm.
				testing.expect(tt, after.glyph_misses > before.glyph_misses)
				testing.expect(tt, after.glyph_hits > before.glyph_hits)
			case 3:
				testing.expect_value(tt, after.glyph_misses, before.glyph_misses)
				testing.expect_value(tt, after.uploads, before.uploads)
			}

			params := styled_params(view, CLASSES[:])
			img, rendered := render(tt, &rig, LOGICAL, scale, []Panel_Case{{view, params}})
			if !rendered {continue}
			check_pixels(tt, img, scale, glyphs, strips)
		}
	}
}

@(test)
styled_runs_clip_cuts_ink_without_moving_it :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	z, mixed, ok := reference_lines(tt)
	defer ref_destroy(&z)
	defer ref_destroy(&mixed)
	if !ok {return}
	colors := [3]Color{{1, 0, 0, 1}, {0, 0.6, 0, 1}, {0, 0, 1, 1}}
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := build_styled(tt, &lay, colors)
	if !built {return}
	glyphs := expected_glyphs(z, mixed, colors)
	cut := glyphs[2].pen.x + glyphs[2].advance / 2

	for scale in SCALES {
		whole := styled_params(view, CLASSES[:])
		full, full_ok := render(tt, &rig, LOGICAL, scale, []Panel_Case{{view, whole}})
		clipped := whole
		clipped.clip = gm.Rect{0, 0, cut, LOGICAL.y}
		img, img_ok := render(tt, &rig, LOGICAL, scale, []Panel_Case{{view, clipped}})
		if !full_ok || !img_ok {continue}
		edge := int(math.ceil(cut * scale - 0.5))
		row_top, row_bottom := int(glyphs[2].row_top * scale), int(math.ceil((glyphs[2].row_top + glyphs[2].row_height) * scale))
		testing.expect(tt, ink_in(full, {edge, row_top, img.w, row_bottom}) > 0)
		testing.expect_value(tt, ink_in(img, {edge, 0, img.w, img.h}), 0)
		mismatches := 0
		for y in 0 ..< img.h {
			for x in 0 ..< edge {
				if pixel(img, x, y) != pixel(full, x, y) {mismatches += 1}
			}
		}
		testing.expect_value(tt, mismatches, 0)
	}
}
