#+build darwin
package rich_paint

// Real offscreen Metal tests at 1x and 2x: ordering, clipping, text against independent
// CoreText draws, media callbacks, failure atomicity, lifetime and cache pressure.
// A missing Metal device fails these tests; it is never a skip.

import "core:log"
import "core:math"
import "core:testing"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import NS "core:sys/darwin/Foundation"
import rl "../rich_layout"
import metal "../../vendor/gekko/metal"
import MTL "vendor:darwin/Metal"

// ---------------------------------------------------------------------------
// Ordering of the prepared operation sequence (inspected on the frame slabs)

@(test)
backgrounds_keep_literal_order_and_multiplicity :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	of, ok := open_frame(tt, &rig, {200, 100}, 1)
	if !ok {return}
	defer close_frame(&rig, of)

	red := Color{1, 0, 0, 0.5}
	blue := Color{0, 0, 1, 0.5}
	backgrounds := []rl.Background{{rl.Rect{0, 0, 20, 20}, red}, {rl.Rect{5, 5, 20, 20}, blue}, {rl.Rect{0, 0, 20, 20}, red}}
	marked := []rl.Rect{{0, 30, 12, 20}}
	row := rl.Row {
		y        = 30,
		height   = 20,
		baseline = 45,
		marked   = marked,
	}
	row.caret.present = true
	row.caret.value = rl.Rect{50, 30, 2, 20}
	rows := []rl.Row{row}
	view := synthetic_view(rl.IRect{0, 0, 100, 50}, rows, backgrounds)
	params := default_params(view, {200, 100})
	params.origin = {10, 5}
	_, err := prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.None)
	fr := frame_slabs(&rig, of)
	if !testing.expect_value(tt, len(fr.quads), 5) {return}
	// Identical translucent fills are separate operations: multiplicity is preserved.
	testing.expect_value(tt, fr.quads[0].bounds, metal.Rect{10, 5, 20, 20})
	testing.expect_value(tt, fr.quads[1].bounds, metal.Rect{15, 10, 20, 20})
	testing.expect_value(tt, fr.quads[2].bounds, metal.Rect{10, 5, 20, 20})
	testing.expect_value(tt, fr.quads[0].rgba, red)
	testing.expect_value(tt, fr.quads[1].rgba, blue)
	// Composition strip: min(baseline + 1, row bottom - 2) = 46, two points thick.
	testing.expect_value(tt, fr.quads[3].bounds, metal.Rect{10, 51, 12, 2})
	testing.expect_value(tt, fr.quads[3].rgba, params.composition)
	// The caret is last and above everything else.
	testing.expect_value(tt, fr.quads[4].bounds, metal.Rect{60, 35, 2, 20})
	testing.expect_value(tt, fr.quads[4].rgba, params.cursor)
	for q in fr.quads {
		testing.expect_value(tt, q.clip, metal.Rect{10, 5, 100, 50})
	}
	// One panel: every operation is a quad, adjacent, so exactly one span.
	testing.expect_value(tt, len(fr.spans), 1)
	testing.expect_value(tt, fr.spans[0], Span{.Quad, 0, 5})
	testing.expect(tt, ledger_safe(&rig.painter.ledger))
}

@(test)
selection_replacement_needs_provenance_and_applies_exactly_once :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	of, ok := open_frame(tt, &rig, {200, 100}, 1)
	if !ok {return}
	defer close_frame(&rig, of)

	a := Color{1, 0, 0, 0.5}
	sel := Color{0, 1, 0, 0.5}
	c := Color{0, 0, 1, 0.5}
	backgrounds := []rl.Background{{rl.Rect{0, 0, 10, 10}, a}, {rl.Rect{0, 10, 90, 10}, sel}, {rl.Rect{0, 20, 10, 10}, c}}
	view := synthetic_view(rl.IRect{0, 0, 100, 50}, nil, backgrounds)
	params := default_params(view, {200, 100})

	// Substitution requested without producer metadata: explicit failure, nothing changed.
	params.meta.selection = .Edited
	_, err := prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.Missing_Provenance)
	fr := frame_slabs(&rig, of)
	testing.expect_value(tt, len(fr.quads), 0)
	testing.expect_value(tt, len(fr.panels), 0)

	// Two ordered visual rectangles replace the single logical fill at index 1.
	rects := []rl.Rect{{0, 10, 30, 10}, {60, 10, 30, 10}}
	params.meta.edits = []Background_Edit{{at = 1, remove = 1, rects = rects, color = sel}}
	_, err = prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.None)
	if !testing.expect_value(tt, len(fr.quads), 4) {return}
	testing.expect_value(tt, fr.quads[0].rgba, a)
	testing.expect_value(tt, fr.quads[1].bounds, metal.Rect{0, 10, 30, 10})
	testing.expect_value(tt, fr.quads[2].bounds, metal.Rect{60, 10, 30, 10})
	testing.expect_value(tt, fr.quads[3].rgba, c)

	// A native plan must not carry edits.
	params.meta.selection = .Native
	_, err = prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.Bad_Meta)
	testing.expect_value(tt, len(fr.quads), 4)
	testing.expect_value(tt, len(fr.panels), 1)
}

@(test)
decorations_use_advance_intervals_and_never_bridge_gaps :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	of, ok := open_frame(tt, &rig, {200, 100}, 1)
	if !ok {return}
	defer close_frame(&rig, of)

	// Glyph ink is transparent: only the decoration colors paint.
	faces := []rl.Face{{"Helvetica", 16}}
	deco := rl.Decoration{Color{1, 0, 0, 1}, 1.5}
	glyphs := []rl.Glyph {
		{face = 0, origin = {0, 15}, advance = {6, 0}},
		{face = 0, origin = {6, 15}, advance = {6, 0}}, // touches the first: merged
		{face = 0, origin = {20, 15}, advance = {6, 0}}, // gap before: separate strip
		{face = 0, origin = {40, 15}, advance = {-6, 0}}, // reversed endpoints are normalized
	}
	piece := rl.Piece {
		glyphs = glyphs,
	}
	piece.style.color = Color{0, 0, 0, 0}
	piece.style.underline.present = true
	piece.style.underline.value = deco
	pieces := []rl.Piece{piece}
	row := rl.Row {
		y        = 0,
		height   = 20,
		baseline = 15,
		pieces   = pieces,
	}
	view := synthetic_view(rl.IRect{0, 0, 100, 20}, []rl.Row{row}, nil)
	view.faces = faces
	params := default_params(view, {200, 100})
	_, err := prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.None)
	fr := frame_slabs(&rig, of)
	if !testing.expect_value(tt, len(fr.quads), 3) {return}
	// y = min(baseline + 1, row bottom - thickness) = min(16, 18.5) = 16.
	testing.expect_value(tt, fr.quads[0].bounds, metal.Rect{0, 16, 12, 1.5})
	testing.expect_value(tt, fr.quads[1].bounds, metal.Rect{20, 16, 6, 1.5})
	testing.expect_value(tt, fr.quads[2].bounds, metal.Rect{34, 16, 6, 1.5})

	// Zero thickness emits nothing.
	piece.style.underline.value.thickness = 0
	zero := rl.Row {
		baseline = 15,
		height   = 20,
		pieces   = []rl.Piece{piece},
	}
	view2 := synthetic_view(rl.IRect{0, 0, 100, 20}, []rl.Row{zero}, nil)
	view2.faces = faces
	before := len(fr.quads)
	_, err = prepare_panel(&rig.painter, of.frame, view2, &params)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, len(fr.quads), before)
}

@(test)
invalid_inputs_publish_nothing :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	of, ok := open_frame(tt, &rig, {200, 100}, 2)
	if !ok {return}
	defer close_frame(&rig, of)

	view := synthetic_view(rl.IRect{0, 0, 100, 50}, nil, []rl.Background{{rl.Rect{0, 0, 10, 10}, Color{1, 0, 0, 1}}})
	params := default_params(view, {200, 100})
	fr := frame_slabs(&rig, of)

	params.origin = {math.nan_f64(), 0}
	_, err := prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.Bad_Input)
	params.origin = {}
	params.content_key += 1
	_, err = prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.Stale)
	params.content_key = view.inputs.content_key
	bad_color := synthetic_view(rl.IRect{0, 0, 100, 50}, nil, []rl.Background{{rl.Rect{0, 0, 10, 10}, Color{2, 0, 0, 1}}})
	_, err = prepare_panel(&rig.painter, of.frame, bad_color, &params)
	testing.expect_value(tt, err, Error.Bad_Input)

	// A face CoreText cannot reproduce exactly is an error, never a silent fallback.
	glyph := rl.Glyph {
		face   = 0,
		origin = {5, 15},
	}
	piece := rl.Piece {
		glyphs = []rl.Glyph{glyph},
	}
	piece.style.color = Color{0, 0, 0, 1}
	row := rl.Row {
		height   = 20,
		baseline = 15,
		pieces   = []rl.Piece{piece},
	}
	missing := synthetic_view(rl.IRect{0, 0, 100, 50}, []rl.Row{row}, nil)
	missing.faces = []rl.Face{{"No-Such-Face-Name", 16}}
	_, err = prepare_panel(&rig.painter, of.frame, missing, &params)
	testing.expect(tt, err == .Bad_Face || err == .Face_Substituted, "unknown face must fail explicitly")
	missing.faces = nil
	_, err = prepare_panel(&rig.painter, of.frame, missing, &params)
	testing.expect_value(tt, err, Error.Bad_Face)

	testing.expect_value(tt, len(fr.quads), 0)
	testing.expect_value(tt, len(fr.draws), 0)
	testing.expect_value(tt, len(fr.panels), 0)
	testing.expect(tt, ledger_safe(&rig.painter.ledger))
	// The frame is still usable afterwards.
	_, err = prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, len(fr.quads), 1)
}

// ---------------------------------------------------------------------------
// Pixels

@(test)
quads_blend_in_order_with_exact_clipping_at_both_scales :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{60, 40}
	for scale in SCALES {
		red := Color{1, 0, 0, 0.5}
		blue := Color{0, 0, 1, 0.5}
		// Two identical translucent fills and one overlapping fill between them.
		bgs := []rl.Background{{rl.Rect{2, 2, 20, 20}, red}, {rl.Rect{10, 10, 20, 20}, blue}, {rl.Rect{2, 2, 20, 20}, red}}
		view := synthetic_view(rl.IRect{0, 0, 60, 40}, nil, bgs)
		params := default_params(view, logical)
		params.origin = {1.25, 0.5}
		// Fractional ancestor clip and a negative-looking origin via the clip's left edge.
		params.clip = metal.Rect{4.3, 3.1, 20.4, 18.7}
		img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
		if !ok {continue}
		w, h := img.w, img.h
		clip_box, cok := rect_pixel_box(rect_intersect(params.clip, metal.Rect{0, 0, logical.x, logical.y}), logical.x, logical.y, w, h)
		testing.expect(tt, cok)
		testing.expectf(tt, ink_outside(img, clip_box) == 0, "scale %v: pixels written outside the clip box %v", scale, clip_box)
		testing.expectf(tt, ink_in(img, clip_box) > 0, "scale %v: no ink inside the clip", scale)
		// Source-over of red over blue over red, written out independently, at one sample.
		sx, sy := int(math.round(12 * scale)), int(math.round(12 * scale))
		got := pixel(img, sx, sy)
		want: [3]f64
		base := [3]f64{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2])}
		for layer in ([?]Color{red, blue, red}) {
			for k in 0 ..< 3 {
				base[k] = f64(layer[k]) * f64(layer[3]) + base[k] * (1 - f64(layer[3]))
			}
		}
		want = base
		for k in 0 ..< 3 {
			testing.expectf(tt, abs(got[k] - int(math.round(want[k] * 255))) <= 2, "scale %v channel %d: got %d want %v", scale, k, got[k], want[k] * 255)
		}
	}
}

@(private = "file")
JAPANESE_MIXED :: "日本語 Latin مرحبا שלום 123 é 😀 end"

// A reference drawn by CoreText directly from the same IDs and pens, with no painter code.
@(private = "file")
reference_image :: proc(view: rl.View, origin: [2]f64, logical: [2]f64, px: [2]int) -> (img: Image) {
	img = Image {
		w  = px.x,
		h  = px.y,
		px = make([]u8, px.x * px.y * 4, context.temp_allocator),
	}
	bgra := make([]u8, px.x * px.y * 4, context.temp_allocator)
	for i in 0 ..< px.x * px.y {
		bgra[4 * i + 0] = u8(clear_byte(2))
		bgra[4 * i + 1] = u8(clear_byte(1))
		bgra[4 * i + 2] = u8(clear_byte(0))
		bgra[4 * i + 3] = u8(clear_byte(3))
	}
	space := CG.ColorSpaceCreateDeviceRGB()
	defer CG.ColorSpaceRelease(space)
	info := CG.BitmapInfo(u32(CG.ImageAlphaInfo.PremultipliedFirst) | u32(CG.BitmapInfo.ByteOrder32Little))
	ctx := CG.BitmapContextCreate(raw_data(bgra), uint(px.x), uint(px.y), 8, uint(px.x * 4), space, info)
	defer CG.ContextRelease(ctx)
	CG.ContextSetAllowsFontSmoothing(ctx, false)
	CG.ContextSetShouldSmoothFonts(ctx, false)
	sx, sy := f64(px.x) / logical.x, f64(px.y) / logical.y
	CG.ContextScaleCTM(ctx, CG.Float(sx), CG.Float(sy))
	fonts := make([]CT.FontRef, len(view.faces), context.temp_allocator)
	for face, i in view.faces {
		name := CF.StringCreateWithBytes(nil, (^CF.UInt8)(raw_data(face.postscript_name)), CF.Index(len(face.postscript_name)), CF.StringEncoding(CF.StringBuiltInEncodings.UTF8), false)
		fonts[i] = CT.FontCreateWithName(name, f64(face.size), nil)
		CF.Release(CF.TypeRef(name))
	}
	defer for f in fonts {
		if f != nil {CF.Release(CF.TypeRef(f))}
	}
	for row in view.rows {
		for piece in row.pieces {
			c := piece.style.color
			CG.ContextSetRGBFillColor(ctx, CG.Float(c[0]), CG.Float(c[1]), CG.Float(c[2]), CG.Float(c[3]))
			for g in piece.glyphs {
				id := CG.Glyph(g.id)
				pos := CG.Point{f64(g.origin.x) + origin.x, logical.y - (f64(g.origin.y) + origin.y)}
				CT.FontDrawGlyphs(fonts[g.face], &id, &pos, 1, ctx)
			}
		}
	}
	CG.ContextFlush(ctx)
	for i in 0 ..< px.x * px.y {
		img.px[4 * i + 0] = bgra[4 * i + 2]
		img.px[4 * i + 1] = bgra[4 * i + 1]
		img.px[4 * i + 2] = bgra[4 * i + 0]
		img.px[4 * i + 3] = bgra[4 * i + 3]
	}
	return img
}

// mean_ink_difference averages the per-channel absolute difference over every pixel either
// image changed from the clear color.
@(private = "file")
mean_ink_difference :: proc(a, b: Image) -> (mean: f64, union_pixels: int) {
	total := 0
	for y in 0 ..< a.h {
		for x in 0 ..< a.w {
			if is_clear(a, x, y) && is_clear(b, x, y) {
				continue
			}
			union_pixels += 1
			pa, pb := pixel(a, x, y), pixel(b, x, y)
			for k in 0 ..< 3 {
				total += abs(pa[k] - pb[k])
			}
		}
	}
	if union_pixels == 0 {
		return 0, 0
	}
	return f64(total) / f64(union_pixels * 3), union_pixels
}

@(test)
japanese_mixed_direction_text_matches_direct_coretext :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, JAPANESE_MIXED, 0, 240, 100)
	if !built {return}
	testing.expect(tt, len(view.faces) >= 2, "fallback faces expected for Japanese, Arabic, Hebrew and emoji")
	logical := [2]f64{240, 100}
	for scale in SCALES {
		for origin in ([?][2]f64{{0, 0}, {3.4, 2.7}}) { 	// deliberately shifted x/y offsets
			params := default_params(view, logical)
			params.origin = origin
			img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
			if !ok {continue}
			ref := reference_image(view, origin, logical, {img.w, img.h})
			mean, count := mean_ink_difference(img, ref)
			testing.expectf(tt, count > 100, "scale %v origin %v: too little ink (%d pixels)", scale, origin, count)
			// The bound is a regression guard; the measured delta is logged so it can be tightened.
				log.infof("rich_paint coretext delta scale=%vx origin=%v mean=%.3f ink_pixels=%d", scale, origin, mean, count)
				testing.expectf(tt, mean < 24,"scale %v origin %v: mean difference %v from direct CoreText", scale, origin, mean)
			// Source text cannot change body pixels. View.text is read only to slice the cluster
				// of a glyph, to re-find a hidden fallback face once (font_resolve); it never maps
				// text to glyphs, and a resolved face is cached per painter.
			other := view
			other.text = "completely different source"
			again, ok2 := render(tt, &rig, logical, scale, []Panel_Case{{other, params}})
			if ok2 {
				testing.expect_value(tt, string(again.px), string(img.px))
			}
		}
	}
}

@(test)
text_stays_inside_fractional_clips_and_adjacent_panels_share_edges :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, "Clipping 日本語 clipping clipping clipping", 0, 200, 60)
	if !built {return}
	logical := [2]f64{200, 60}
	for scale in SCALES {
		left := default_params(view, logical)
		left.clip = metal.Rect{0, 0, 70.5, 60}
		right := default_params(view, logical)
		right.clip = metal.Rect{70.5, 0, 129.5, 60}
		img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, left}, {view, right}})
		if !ok {continue}
		whole := default_params(view, logical)
		full, ok2 := render(tt, &rig, logical, scale, []Panel_Case{{view, whole}})
		if !ok2 {continue}
		// Two adjacent clipped panels reproduce the unclipped panel except that a glyph
		// overlapping the seam is drawn twice with partial coverage; away from the seam
		// every pixel agrees exactly (no gap, no shifted sampling origin).
		seam := int(math.ceil(70.5 * scale - 0.5))
		mismatches := 0
		for y in 0 ..< img.h {
			for x in 0 ..< img.w {
				if abs(x - seam) <= 1 {
					continue
				}
				if pixel(img, x, y) != pixel(full, x, y) {
					mismatches += 1
				}
			}
		}
		testing.expectf(tt, mismatches == 0, "scale %v: %d pixels differ from the single panel away from the seam", scale, mismatches)
		// A single fractional clip never writes outside its pixel box.
		clip := metal.Rect{10.3, 4.2, 40.6, 30.1}
		p := default_params(view, logical)
		p.clip = clip
		clipped, ok3 := render(tt, &rig, logical, scale, []Panel_Case{{view, p}})
		if !ok3 {continue}
		box, bok := rect_pixel_box(clip, logical.x, logical.y, clipped.w, clipped.h)
		testing.expect(tt, bok)
		testing.expect_value(tt, ink_outside(clipped, box), 0)
		testing.expect(tt, ink_in(clipped, box) > 0)
	}
}

@(test)
gutter_labels_one_per_logical_line_and_never_cross_the_seam :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	body := "one wrapped line that is long enough to wrap around twice or more\n\nthird 日本語"
	view, built := layout_build(tt, &lay, body, 40, 120, 160)
	if !built {return}
	eligible := 0
	for row in view.rows {
		if row.visual.wrap_index == 0 {
			eligible += 1
		}
	}
	testing.expect(tt, len(view.rows) > eligible, "the first line must wrap into continuation rows")
	logical := [2]f64{200, 160}
	for scale in SCALES {
		params := default_params(view, logical)
		params.gutter = Gutter{true, "Helvetica", 16, 20, Color{0.8, 0.8, 0.8, 1}, Color{0, 0, 0.6, 1}}
		pool := NS.AutoreleasePool.alloc()->init()
		of, ok := open_frame(tt, &rig, logical, scale)
		if !ok {
			pool->drain()
			continue
		}
		_, err := prepare_panel(&rig.painter, of.frame, view, &params)
		testing.expect_value(tt, err, Error.None)
		fr := frame_slabs(&rig, of)
		gutter_mask := metal.Rect{0, 0, GUTTER_WIDTH, 160}
		labels := 0
		seam_px := u32(metal.edge_to_pixel(GUTTER_WIDTH, logical.x, fr.pixels.x))
		for d in fr.draws {
			// A label is clipped to the gutter: its visible box ends at the seam.
			if d.scissor[2] <= seam_px {
				labels += 1
			}
		}
		testing.expect_value(tt, labels, eligible)
		testing.expect(tt, len(fr.quads) >= 1)
		testing.expect_value(tt, fr.quads[0].bounds, gutter_mask) // the fill is first
		close_frame(&rig, of)
		pool->drain()

		img, rok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
		if !rok {continue}
		seam := int(math.ceil(40 * scale - 0.5))
		// Label ink exists left of the seam; the gutter fill is the only change there.
		// The fill is grey, so only a real label raster yields blue-dominant pixels.
		blue := 0
		for y in 0 ..< img.h {
			for x in 0 ..< seam {
				pxl := pixel(img, x, y)
				if pxl[2] > pxl[0] + 60 && pxl[2] > pxl[1] + 60 {
					blue += 1
				}
			}
		}
		testing.expect(tt, blue > 6 * eligible, "every label must leave blue ink in the gutter")
		// Text ink never enters the gutter: the gutter pixels hold only fill and labels,
		// whose colors differ from the text color.
		for y in 0 ..< img.h {
			for x in 0 ..< seam {
				pxl := pixel(img, x, y)
				testing.expect(tt, !(pxl[0] < 20 && pxl[1] < 20 && pxl[2] < 20), "black text pixel inside the gutter")
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Media

Media_Log :: struct {
	requests: [dynamic]Media_Request,
	fail_at:  int, // 1-based index of the call that fails; 0 never
	rig:      ^Rig,
	color:    Color,
}

media_draw :: proc(user: rawptr, enc: ^MTL.RenderCommandEncoder, request: ^Media_Request) -> bool {
	log := (^Media_Log)(user)
	append(&log.requests, request^)
	if log.fail_at != 0 && len(log.requests) == log.fail_at {
		return false
	}
	// The callback switches pipelines; the scissor was already set to the clip.
	quad := metal.Quad {
		bounds = request.slot,
		clip   = request.clip,
		rgba   = log.color,
	}
	metal.emit_quads(&log.rig.renderer, enc, request.logical, request.pixels, []metal.Quad{quad}, nil)
	return true
}

@(test)
media_slots_are_clipped_ordered_above_the_caret_and_failures_poison :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{100, 60}
	for scale in SCALES {
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		raw := []rl.Media{{7, rl.IRect{10, -10, 30, 40}}, {9, rl.IRect{60, 5, 20, 20}}, {11, rl.IRect{500, 5, 20, 20}}}
		// Published slots are the raw slots clipped to the viewport; 11 is fully hidden.
		pub := []rl.Media{{7, rl.IRect{10, 0, 30, 30}}, {9, rl.IRect{60, 5, 20, 20}}}
		row := rl.Row {
			height   = 20,
			baseline = 15,
		}
		row.caret.present = true
		row.caret.value = rl.Rect{12, 2, 2, 20}
		view := synthetic_view(rl.IRect{0, 0, 100, 30}, []rl.Row{row}, nil)
		view.media = pub
		view.raw_media = raw
		log := Media_Log {
			rig   = &rig,
			color = Color{0, 0.8, 0, 1},
		}
		log.requests = make([dynamic]Media_Request, context.allocator)
		defer delete(log.requests)
		params := default_params(view, logical)
		params.media = Media_Provider{&log, media_draw}
		img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
		if !ok {continue}
		if !testing.expect_value(tt, len(log.requests), 2) {continue}
		// Provider order is the raw order; the callback receives the FULL slot and the clip.
		testing.expect_value(tt, log.requests[0].id, 7)
		testing.expect_value(tt, log.requests[0].slot, metal.Rect{10, -10, 30, 40})
		testing.expect_value(tt, log.requests[0].clip, metal.Rect{10, 0, 30, 30})
		testing.expect_value(tt, log.requests[1].id, 9)
		testing.expect_value(tt, log.requests[1].clip, metal.Rect{60, 5, 20, 20})
		// Pixels: media covers the caret (drawn last) and stays inside the visible clip.
		inside := pixel(img, int(math.round(13 * scale)), int(math.round(10 * scale)))
		testing.expect_value(tt, inside[1], int(math.round(0.8 * 255)))
		box0, _ := rect_pixel_box(metal.Rect{10, 0, 30, 30}, logical.x, logical.y, img.w, img.h)
		box1, _ := rect_pixel_box(metal.Rect{60, 5, 20, 20}, logical.x, logical.y, img.w, img.h)
		testing.expect_value(tt, ink_in(img, box0) > 0, true)
		testing.expect_value(tt, ink_outside(img, metal.Pixel_Box{0, 0, box1.right, box0.bottom}), 0)

		// Mismatched pairs: a published slot without a raw slot.
		view.media = []rl.Media{{99, rl.IRect{0, 0, 5, 5}}}
		_, err := render_expect_prepare_error(tt, &rig, logical, scale, view, params)
		testing.expect_value(tt, err, Error.Mismatch)
	}
}

render_expect_prepare_error :: proc(tt: ^testing.T, r: ^Rig, logical: [2]f64, scale: f64, view: rl.View, params: Panel_Params) -> (Panel_Handle, Error) {
	of, ok := open_frame(tt, r, logical, scale)
	if !ok {return {}, .Bad_Input}
	defer close_frame(r, of)
	p := params
	return prepare_panel(&r.painter, of.frame, view, &p)
}

@(test)
callback_failure_poisons_the_frame_and_abort_releases_every_pin :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{100, 60}
	of, ok := open_frame(tt, &rig, logical, 1)
	if !ok {return}
	defer close_frame(&rig, of)
	view := synthetic_view(rl.IRect{0, 0, 100, 30}, nil, []rl.Background{{rl.Rect{0, 0, 10, 10}, Color{1, 0, 0, 1}}})
	view.media = []rl.Media{{1, rl.IRect{0, 0, 10, 10}}}
	view.raw_media = view.media
	log := Media_Log {
		rig     = &rig,
		color   = Color{0, 1, 0, 1},
		fail_at = 1,
	}
	log.requests = make([dynamic]Media_Request, context.allocator)
	defer delete(log.requests)
	params := default_params(view, logical)
	params.media = Media_Provider{&log, media_draw}
	first, e1 := prepare_panel(&rig.painter, of.frame, view, &params)
	second, e2 := prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, e1, Error.None)
	testing.expect_value(tt, e2, Error.None)
	enc := of.cmd->renderCommandEncoderWithDescriptor(of.rpd)
	if !testing.expect(tt, enc != nil) {return}
	testing.expect_value(tt, encode_panel(&rig.painter, first, enc), Error.Callback)
	// Poisoned: no more panels, no submit; only abort.
	testing.expect_value(tt, encode_panel(&rig.painter, second, enc), Error.Poisoned)
	_, sub := submit(&rig.painter, of.frame)
	testing.expect_value(tt, sub, Error.Poisoned)
	_, e3 := prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, e3, Error.Poisoned)
	enc->endEncoding()
	testing.expect_value(tt, abort(&rig.painter, of.frame), Error.None)
	testing.expect_value(tt, abort(&rig.painter, of.frame), Error.Stale)
	testing.expect(tt, ledger_safe(&rig.painter.ledger))
	testing.expect_value(tt, painter_stats(&rig.painter).aborted, 1)
}

// ---------------------------------------------------------------------------
// Lifetime, completion order and cache

Layout_Hook :: struct {
	lay: ^Layout,
}

destroy_layout_hook :: proc(user: rawptr) {
	hook := (^Layout_Hook)(user)
	layout_destroy(hook.lay)
	hook.lay^ = {}
}

@(test)
prepared_panels_do_not_depend_on_the_layout_after_prepare :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{200, 60}
	reference: Image
	{
		lay: Layout
		if !layout_init(tt, &lay) {return}
		defer layout_destroy(&lay)
		view, built := layout_build(tt, &lay, "Lifetime 日本語", 0, 200, 60)
		if !built {return}
		img, ok := render(tt, &rig, logical, 2, []Panel_Case{{view, default_params(view, logical)}})
		if !ok {return}
		reference = img
	}
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, "Lifetime 日本語", 0, 200, 60)
	if !built {return}
	hook := Layout_Hook{&lay}
	img, ok := render(tt, &rig, logical, 2, []Panel_Case{{view, default_params(view, logical)}}, destroy_layout_hook, &hook)
	if !ok {return}
	testing.expect_value(tt, string(img.px), string(reference.px))
}

@(test)
two_outstanding_frames_complete_out_of_order_and_pins_hold_until_then :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, "pinned 日本語", 0, 200, 60)
	if !built {return}
	logical := [2]f64{200, 60}
	params := default_params(view, logical)

	a, aok := open_frame(tt, &rig, logical, 2)
	if !aok {return}
	defer close_frame(&rig, a)
	b, bok := open_frame(tt, &rig, logical, 2)
	if !bok {return}
	defer close_frame(&rig, b)
	c, cok := open_frame(tt, &rig, logical, 2) // third frame to be aborted unsubmitted
	if !cok {return}
	defer close_frame(&rig, c)

	frames := [3]Open_Frame{a, b, c}
	tokens: [2]Token
	rbs: [2]Readback
	defer for rb in rbs {
		if rb.buffer != nil {
			rb.buffer->release()
		}
	}
	for i in 0 ..< 3 {
		ph, err := prepare_panel(&rig.painter, frames[i].frame, view, &params)
		testing.expect_value(tt, err, Error.None)
		enc := frames[i].cmd->renderCommandEncoderWithDescriptor(frames[i].rpd)
		testing.expect_value(tt, encode_panel(&rig.painter, ph, enc), Error.None)
		testing.expect_value(tt, encode_panel(&rig.painter, ph, enc), Error.Wrong_Phase) // duplicate
		enc->endEncoding()
		if i < 2 {
			rok: bool
			rbs[i], rok = readback_encode(tt, &rig, frames[i].cmd, frames[i].tr)
			if !rok {return}
			token, serr := submit(&rig.painter, frames[i].frame)
			testing.expect_value(tt, serr, Error.None)
			tokens[i] = token
			frames[i].cmd->commit() // both stay outstanding until the waits below
		}
	}
	for i in 0 ..< 2 {
		frames[i].cmd->waitUntilCompleted()
		testing.expect_value(tt, frames[i].cmd->status(), MTL.CommandBufferStatus.Completed)
	}
	// Page pins: every used page is pinned by all three frames, so none can be reset.
	entries_before := len(rig.painter.index)
	testing.expect(tt, entries_before > 0)
	used_pages := 0
	for pg, i in rig.painter.pages {
		if pg.texture != nil {
			used_pages += 1
			testing.expect_value(tt, ledger_pins(&rig.painter.ledger, u32(i)), 3)
			testing.expect_value(tt, atlas_reset_page(&rig.painter, u32(i)), Error.Pinned)
		}
	}
	testing.expect(tt, used_pages > 0)
	testing.expect_value(tt, painter_trim(&rig.painter), 0)
	// Both submitted frames drew into their own targets: read both back and compare.
	for k in 0 ..< 2 {
		img := readback_decode(rbs[k])
		testing.expect(tt, img.w > 0)
		ink := 0
		for y in 0 ..< img.h {
			for x in 0 ..< img.w {
				if !is_clear(img, x, y) {
					ink += 1
				}
			}
		}
		testing.expect(tt, ink > 0, "frame must contain text ink")
	}
	testing.expect_value(tt, string(readback_decode(rbs[0]).px), string(readback_decode(rbs[1]).px))
	// Foreign and stale tokens never change ownership.
	other_owner := tokens[0]
	other_owner.owner += 1
	testing.expect_value(tt, complete(&rig.painter, other_owner), Error.Foreign)
	testing.expect_value(tt, abort(&rig.painter, c.frame), Error.None) // abandon the unsubmitted one
	// Reverse completion order.
	testing.expect_value(tt, complete(&rig.painter, tokens[1]), Error.None)
	testing.expect_value(tt, complete(&rig.painter, tokens[1]), Error.Stale)
	for pg, i in rig.painter.pages {
		if pg.texture != nil {
			testing.expect_value(tt, ledger_pins(&rig.painter.ledger, u32(i)), 1)
			testing.expect_value(tt, atlas_reset_page(&rig.painter, u32(i)), Error.Pinned)
		}
	}
	testing.expect_value(tt, complete(&rig.painter, tokens[0]), Error.None)
	for pg, i in rig.painter.pages {
		if pg.texture != nil {
			testing.expect_value(tt, ledger_pins(&rig.painter.ledger, u32(i)), 0)
		}
	}
	testing.expect_value(tt, painter_trim(&rig.painter), used_pages) // nothing pins them now
	testing.expect(tt, ledger_safe(&rig.painter.ledger))
	testing.expect_value(tt, painter_stats(&rig.painter).retired, 2)
}

@(test)
warm_frames_reuse_residents_without_rastering_or_uploading :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, "warm warm 日本語 warm", 0, 200, 60)
	if !built {return}
	logical := [2]f64{200, 60}
	params := default_params(view, logical)
	first, ok := render(tt, &rig, logical, 2, []Panel_Case{{view, params}})
	if !ok {return}
	cold := painter_stats(&rig.painter)
	bytes, entries := painter_cache_bytes(&rig.painter)
	testing.expect(tt, cold.glyph_misses > 0 && cold.uploads > 0)
	second, ok2 := render(tt, &rig, logical, 2, []Panel_Case{{view, params}})
	if !ok2 {return}
	warm := painter_stats(&rig.painter)
	testing.expect_value(tt, warm.glyph_misses, cold.glyph_misses)
	testing.expect_value(tt, warm.uploads, cold.uploads)
	testing.expect(tt, warm.glyph_hits > cold.glyph_hits)
	bytes2, entries2 := painter_cache_bytes(&rig.painter)
	testing.expect_value(tt, bytes2, bytes)
	testing.expect_value(tt, entries2, entries)
	testing.expect_value(tt, string(second.px), string(first.px))
}

@(test)
cache_pressure_rejects_pinned_overflow_and_evicts_only_unpinned :: proc(tt: ^testing.T) {
	limits := DEFAULT_LIMITS
	limits.max_cache_entries = 6
	rig: Rig
	if !rig_init(tt, &rig, limits) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{200, 40}
	lay_a: Layout
	if !layout_init(tt, &lay_a) {return}
	defer layout_destroy(&lay_a)
	too_many, built := layout_build(tt, &lay_a, "abcdefghijklmnop", 0, 200, 40)
	if !built {return}
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		of, ok := open_frame(tt, &rig, logical, 1)
		if !ok {return}
		defer close_frame(&rig, of)
		params := default_params(too_many, logical)
		_, err := prepare_panel(&rig.painter, of.frame, too_many, &params)
		testing.expect_value(tt, err, Error.Limit)
		fr := frame_slabs(&rig, of)
		testing.expect_value(tt, len(fr.draws), 0)
		testing.expect_value(tt, len(fr.panels), 0)
		testing.expect_value(tt, len(rig.painter.scratch_pages), 0) // holds released on failure
		testing.expect(tt, ledger_safe(&rig.painter.ledger))
		_, entries := painter_cache_bytes(&rig.painter)
		testing.expect(tt, entries <= limits.max_cache_entries)
	}
	// After the failed frame is gone, small texts succeed and later ones evict older residents.
	lay_b: Layout
	if !layout_init(tt, &lay_b) {return}
	defer layout_destroy(&lay_b)
	first, fb := layout_build(tt, &lay_b, "abcd", 0, 200, 40)
	if !fb {return}
	if _, ok := render(tt, &rig, logical, 1, []Panel_Case{{first, default_params(first, logical)}}); !ok {return}
	lay_c: Layout
	if !layout_init(tt, &lay_c) {return}
	defer layout_destroy(&lay_c)
	second, sb := layout_build(tt, &lay_c, "wxyz", 0, 200, 40)
	if !sb {return}
	if _, ok := render(tt, &rig, logical, 1, []Panel_Case{{second, default_params(second, logical)}}); !ok {return}
	testing.expect(tt, painter_stats(&rig.painter).evictions > 0)
	_, entries := painter_cache_bytes(&rig.painter)
	testing.expect(tt, entries <= limits.max_cache_entries)
}
