#+build darwin
package drawing_view

// Native pixel tests: every row runs at 1x and 2x on real Metal with a private BGRA8Unorm
// target, a sentinel clear color, aligned shared blit rows and a terminal success check.
// Interior channels are compared within two byte levels; pixels the independent oracle
// leaves untouched must equal the clear color exactly.

import "core:math"
import "core:testing"
import d "../drawing"
import i "../drawing_input"
import lc "lifecycle"
import metal "../../vendor/gekko/metal"

VIEWPORT :: metal.Rect{4, 4, 92, 62}
SCALES :: [2]f64{1, 2}

input_of :: proc(
	doc: ^d.Canvas_Doc,
	scale: f64,
	camera := d.Canvas_Camera{0, 0, 1},
	viewport := VIEWPORT,
	clip := metal.Rect{0, 0, 100, 70},
	preview: ^i.Preview = nil,
) -> Prepare_Input {
	return Prepare_Input{doc = doc, preview = preview, camera = camera, viewport = viewport, clip = clip, target = target_at(scale)}
}

// viewport ∩ clip ∩ logical target, written out independently of box_intersect.
eff_of :: proc(vp, clip: metal.Rect, logical: [2]f64) -> metal.Rect {
	x0 := max(vp.x, clip.x, 0)
	y0 := max(vp.y, clip.y, 0)
	x1 := min(vp.x + vp.width, clip.x + clip.width, logical.x)
	y1 := min(vp.y + vp.height, clip.y + clip.height, logical.y)
	return metal.Rect{x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

rem_euclid :: proc(a, s: f64) -> f64 {
	r := a - math.floor(a / s) * s
	if r < 0 || r >= s {r = 0}
	return r
}

// Coverage of an opaque `color` along one line of pixels: sum of (px - clear) / (color - clear)
// on the channel with the largest contrast.
coverage_sum :: proc(img: Image, horizontal: bool, fixed, from, to: int, color: [3]u8) -> f64 {
	clr := clear_bytes()
	best := 0
	for k in 1 ..< 3 {
		if abs(int(color[k]) - int(clr[k])) > abs(int(color[best]) - int(clr[best])) {best = k}
	}
	den := f64(int(color[best]) - int(clr[best]))
	sum := 0.0
	for v in from ..< to {
		p := pixel(img, v, fixed) if horizontal else pixel(img, fixed, v)
		sum += f64(int(p[best]) - int(clr[best])) / den
	}
	return sum
}

// ---------------------------------------------------------------------------------------
// Grid and mask.
// ---------------------------------------------------------------------------------------

Grid_Case :: struct {
	name:     string,
	viewport: metal.Rect,
	clip:     metal.Rect,
	pan:      [2]f32,
	zoom:     f32,
}

@(test)
grid_matches_independent_loop :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	cases := [?]Grid_Case {
		{"origin", VIEWPORT, {0, 0, 100, 70}, {0, 0}, 1},
		{"nonzero origin, signed pan, fractional phase", {7.25, 3.5, 80, 55}, {0, 0, 100, 70}, {-13.5, 40.25}, 1},
		{"minimum spacing", VIEWPORT, {0, 0, 100, 70}, {5, -9}, 0.25},
		{"clip mask", VIEWPORT, {20, 15, 30, 25}, {3.5, 2}, 1.5},
		{"partial first dot", {4, 4, 60, 40}, {4.5, 4.5, 60, 40}, {0, 0}, 1},
	}
	for c in cases {
		for scale in SCALES {
			doc: d.Canvas_Doc
			if !make_doc(t, &doc, nil) {return}
			defer d.canvas_destroy(&doc)
			f: Frame
			defer frame_destroy(&f)
			in_ := input_of(&doc, scale, d.Canvas_Camera{c.pan[0], c.pan[1], c.zoom}, c.viewport, c.clip)
			img, ok := prepare_render(t, &r, &f, in_)
			if !ok {continue}

			o := oracle_init(in_.target.pixels.x, in_.target.pixels.y)
			eff := eff_of(c.viewport, c.clip, LOGICAL)
			step := max(24 * f64(c.zoom), 8)
			x0 := rem_euclid(-f64(c.pan[0]) * f64(c.zoom), step)
			y0 := rem_euclid(-f64(c.pan[1]) * f64(c.zoom), step)
			for x := x0; x < c.viewport.width; x += step {
				for y := y0; y < c.viewport.height; y += step {
					oracle_quad(&o, c.viewport.x + x, c.viewport.y + y, 1.5, 1.5, LOGICAL, GRID_COLOR, eff)
				}
			}
			compare_oracle(t, img, o, 2, c.name)
			testing.expectf(t, ink_count(img) > 0, "%s: grid painted nothing at %vx", c.name, scale)
		}
	}
}

@(test)
empty_and_disjoint_clips_succeed_with_no_work :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	clips := [?]metal.Rect{{20, 15, 0, 0}, {-50, -50, 10, 10}, {97, 67, 2, 2}}
	for clip in clips {
		for scale in SCALES {
			doc: d.Canvas_Doc
			shapes := []d.Shape{{id = 1, kind = d.Line{{0, 0}, {50, 50}}, stroke = RED, stroke_width = 3}}
			if !make_doc(t, &doc, shapes) {return}
			defer d.canvas_destroy(&doc)
			f: Frame
			defer frame_destroy(&f)
			in_ := input_of(&doc, scale, clip = clip)
			e := frame_prepare(&f, rig_painters(&r), in_)
			testing.expect_value(t, e, Error.None)
			testing.expect_value(t, f.storage.slot.phase, lc.Phase.Ready)
			img, enc_err, ok := render_frame(t, &r, &f, in_.target)
			if !ok {continue}
			testing.expect_value(t, enc_err, Error.None)
			testing.expectf(t, is_clear(img), "clip %v at %vx painted %d pixels", clip, scale, ink_count(img))
		}
	}
}

@(test)
clip_leaves_outside_pixels_untouched :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	shapes := []d.Shape {
		{id = 1, kind = d.Rect{{0, 0}, {80, 50}}, stroke = RED, fill = {true, {0, 0, 1, 0.5}}, stroke_width = 3},
		{id = 2, kind = d.Line{{0, 25}, {90, 25}}, stroke = GREEN, stroke_width = 3},
		{id = 3, kind = d.Text{origin = {5, 5}, w = 70, h = 20, label = "clipped label"}, stroke = WHITE, stroke_width = 1},
	}
	clip := metal.Rect{20, 15, 30, 25}
	for scale in SCALES {
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, shapes) {return}
		defer d.canvas_destroy(&doc)
		f: Frame
		defer frame_destroy(&f)
		img, ok := prepare_render(t, &r, &f, input_of(&doc, scale, clip = clip))
		if !ok {continue}
		testing.expectf(t, ink_count(img) > 0, "clipped scene painted nothing at %vx", scale)
		out := ink_outside(img, scale, 20, 15, 50, 40)
		testing.expectf(t, out == 0, "%d pixels outside the clip at %vx", out, scale)
	}
}

// ---------------------------------------------------------------------------------------
// Ordered translucent fills and strokes.
// ---------------------------------------------------------------------------------------

@(test)
overlapping_translucent_shapes_keep_submission_order :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	fill1 := [4]f32{0, 0, 1, 0.5}
	stroke1 := [4]f32{1, 0, 0, 0.5}
	fill2 := [4]f32{1, 1, 0, 0.5}
	stroke2 := [4]f32{0, 1, 0, 0.5}
	// Nonmonotone IDs; the second rectangle has reversed corners.
	shapes := []d.Shape {
		{id = 9, kind = d.Rect{{10, 10}, {50, 40}}, stroke = stroke1, fill = {true, fill1}, stroke_width = 2},
		{id = 3, kind = d.Rect{{70, 50}, {30, 20}}, stroke = stroke2, fill = {true, fill2}, stroke_width = 2},
	}
	for scale in SCALES {
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, shapes) {return}
		defer d.canvas_destroy(&doc)
		f: Frame
		defer frame_destroy(&f)
		img, ok := prepare_render(t, &r, &f, input_of(&doc, scale))
		if !ok {continue}
		expect_near(t, img, scale, 28.25, 28.25, seq(GRID_COLOR, fill1), "grid under fill")
		expect_near(t, img, scale, 20.5, 30.5, seq(fill1), "first fill only")
		expect_near(t, img, scale, 44.5, 34.5, seq(fill1, fill2), "fill over fill")
		expect_near(t, img, scale, 14.5, 34.5, seq(fill1, stroke1), "stroke over its own fill")
		expect_near(t, img, scale, 53.5, 34.5, seq(fill1, stroke1, fill2), "later fill over earlier stroke")
		expect_near(t, img, scale, 34.5, 34.5, seq(fill1, fill2, stroke2), "later stroke over both fills")
		expect_near(t, img, scale, 13.5, 34.5, seq(stroke1), "stroke outside its fill")
		expect_clear(t, img, scale, 95.5, 65.5, "viewport corner")
		expect_clear(t, img, scale, 2, 2, "outside the viewport")
	}
}

@(test)
reversed_rectangle_equals_normalized :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	a := []d.Shape{{id = 1, kind = d.Rect{{10, 10}, {50, 40}}, stroke = RED, fill = {true, {0, 0, 1, 0.4}}, stroke_width = 3}}
	b := []d.Shape{{id = 1, kind = d.Rect{{50, 40}, {10, 10}}, stroke = RED, fill = {true, {0, 0, 1, 0.4}}, stroke_width = 3}}
	for scale in SCALES {
		da, db: d.Canvas_Doc
		if !make_doc(t, &da, a) {return}
		defer d.canvas_destroy(&da)
		if !make_doc(t, &db, b) {return}
		defer d.canvas_destroy(&db)
		fa, fb: Frame
		defer frame_destroy(&fa)
		defer frame_destroy(&fb)
		ia, ok1 := prepare_render(t, &r, &fa, input_of(&da, scale))
		ib, ok2 := prepare_render(t, &r, &fb, input_of(&db, scale))
		if !ok1 || !ok2 {continue}
		testing.expect(t, images_equal(ia, ib), "reversed corners paint a different image")
		// Closed border: the corner joins.
		expect_near(t, ia, scale, 14, 14, seq({1, 0, 0, 1}), "mitered corner", 3)
		expect_near(t, ia, scale, 54, 44, seq({1, 0, 0, 1}), "opposite corner", 3)
	}
}

// ---------------------------------------------------------------------------------------
// Freehand, line, arrow, ellipse and the width floor.
// ---------------------------------------------------------------------------------------

@(test)
freehand_bends_and_lines :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	pts := []d.Pt{{10, 10}, {40, 10}, {40, 30}, {20, 45}}
	shapes := []d.Shape {
		{id = 1, kind = d.Freehand{points = pts}, stroke = RED, stroke_width = 3},
		{id = 2, kind = d.Line{{50, 20}, {90, 20}}, stroke = GREEN, stroke_width = 3},
		{id = 3, kind = d.Freehand{points = pts[:1]}, stroke = BLUE, stroke_width = 3}, // below two points: nothing
	}
	for scale in SCALES {
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, shapes) {return}
		defer d.canvas_destroy(&doc)
		f: Frame
		defer frame_destroy(&f)
		img, ok := prepare_render(t, &r, &f, input_of(&doc, scale))
		if !ok {continue}
		red := seq({1, 0, 0, 1})
		expect_near(t, img, scale, 29.0, 14.0, red, "first segment", 3)
		expect_near(t, img, scale, 44.0, 14.0, red, "bend corner", 3)
		expect_near(t, img, scale, 44.0, 24.0, red, "second segment", 3)
		expect_near(t, img, scale, 34.0, 41.5, red, "third segment", 4)
		expect_near(t, img, scale, 70.0, 24.0, seq({0, 1, 0, 1}), "line", 3)
		expect_clear(t, img, scale, 29.0, 22.0, "off the first segment")
		expect_clear(t, img, scale, 70.0, 30.0, "off the line")
	}
}

@(test)
width_floor_gives_one_logical_point :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	shapes := []d.Shape {
		{id = 1, kind = d.Line{{10, 10}, {60, 10}}, stroke = RED, stroke_width = 0.2},
		{id = 2, kind = d.Line{{10, 30}, {60, 30}}, stroke = RED, stroke_width = -5},
		{id = 3, kind = d.Line{{10, 50}, {60, 50}}, stroke = RED, stroke_width = 1},
	}
	for scale in SCALES {
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, shapes) {return}
		defer d.canvas_destroy(&doc)
		f: Frame
		defer frame_destroy(&f)
		img, ok := prepare_render(t, &r, &f, input_of(&doc, scale))
		if !ok {continue}
		x := int(35 * scale) + int(4 * scale)
		for yw in ([?]f64{10, 30, 50}) {
			yc := int((yw + 4) * scale)
			cov := coverage_sum(img, false, x, yc - 4, yc + 5, {255, 0, 0})
			testing.expectf(t, abs(cov - scale) < 0.3, "line at world y %v at %vx: coverage %v want %v", yw, scale, cov, scale)
		}
	}
}

@(test)
arrow_wings_and_single_coverage :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	a := d.Pt{10, 20}
	b := d.Pt{50, 20}
	for zoom in ([?]f32{1, 1.5}) {
		for scale in SCALES {
			z := f64(zoom)
			shapes := []d.Shape{{id = 1, kind = d.Arrow{a, b}, stroke = RED, stroke_width = 3}}
			doc: d.Canvas_Doc
			if !make_doc(t, &doc, shapes) {return}
			defer d.canvas_destroy(&doc)
			f: Frame
			defer frame_destroy(&f)
			img, ok := prepare_render(t, &r, &f, input_of(&doc, scale, d.Canvas_Camera{0, 0, zoom}))
			if !ok {continue}
			red := seq({1, 0, 0, 1})
			// Wing mid points: b - 5 (cos, sin)(a -/+ 0.45) in world units, angle zero.
			for sgn in ([?]f64{-1, 1}) {
				wx := f64(b.x) - 5 * math.cos(sgn * 0.45)
				wy := f64(b.y) - 5 * math.sin(sgn * 0.45)
				expect_near(t, img, scale, VIEWPORT.x + wx * z, VIEWPORT.y + wy * z, red, "wing", 4)
			}
			expect_near(t, img, scale, VIEWPORT.x + 30 * z, VIEWPORT.y + 20 * z, red, "shaft", 3)
			// Past the tip of each wing: untouched.
			tipx := f64(b.x) - 10 * math.cos(0.45) - 6
			expect_clear(t, img, scale, VIEWPORT.x + tipx * z, VIEWPORT.y + (f64(b.y) - 10 * math.sin(0.45) - 6) * z, "beyond the wing")
		}
	}
	// A translucent arrow is one stroke: the overlap of shaft and wings blends once.
	half := [4]f32{1, 0, 0, 0.5}
	shapes := []d.Shape{{id = 1, kind = d.Arrow{a, b}, stroke = half, stroke_width = 3}}
	for scale in SCALES {
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, shapes) {return}
		defer d.canvas_destroy(&doc)
		f: Frame
		defer frame_destroy(&f)
		img, ok := prepare_render(t, &r, &f, input_of(&doc, scale))
		if !ok {continue}
		expect_near(t, img, scale, VIEWPORT.x + f64(b.x) - 1, VIEWPORT.y + f64(b.y), seq(half), "shaft and wings overlap", 3)
	}
}

@(test)
ellipse_ignores_fill_and_hits_cardinal_vertices :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	shapes := []d.Shape{{id = 1, kind = d.Ellipse{{20, 20}, {60, 50}}, stroke = RED, fill = {true, BLUE}, stroke_width = 3}}
	for scale in SCALES {
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, shapes) {return}
		defer d.canvas_destroy(&doc)
		f: Frame
		defer frame_destroy(&f)
		img, ok := prepare_render(t, &r, &f, input_of(&doc, scale))
		if !ok {continue}
		red := seq({1, 0, 0, 1})
		expect_clear(t, img, scale, 44.0, 39.0, "center is not filled")
		expect_clear(t, img, scale, 59.0, 39.0, "inside the edge is not filled")
		// At +x the two butt caps of the open path leave a triangular
		// gap in the lower-right pixel. The chord slope in local
		// coordinates is (rx/ry)*tan(pi/28), independent of scale.
		gap := 0.5 * (20.0 / 15.0) * math.tan(math.PI / 28.0)
		seam := seq({1, 0, 0, f32(1 - gap)})
		expect_near(t, img, scale, 64.0, 39.0, seam, "+x vertex", 3)
		expect_near(t, img, scale, 24.0, 39.0, red, "-x vertex", 3)
		expect_near(t, img, scale, 44.0, 24.0, red, "top vertex", 3)
		expect_near(t, img, scale, 44.0, 54.0, red, "bottom vertex", 3)
	}
}

// ---------------------------------------------------------------------------------------
// Selection outline.
// ---------------------------------------------------------------------------------------

SELECT_BYTES :: [3]u8{235, 203, 139}

@(test)
selection_outline_gap_width_and_cover :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	high := d.ID_MAX - 2
	base := []d.Shape{{id = high, kind = d.Rect{{20, 20}, {40, 40}}, stroke = RED, stroke_width = 2}}
	for zoom in ([?]f32{1, 2}) {
		for scale in SCALES {
			cam := d.Canvas_Camera{0, 0, zoom}
			z := f64(zoom)
			doc: d.Canvas_Doc
			if !make_doc(t, &doc, base) {return}
			defer d.canvas_destroy(&doc)
			doc.selected_id = {true, high}
			f: Frame
			defer frame_destroy(&f)
			img, ok := prepare_render(t, &r, &f, input_of(&doc, scale, cam))
			if !ok {continue}
			// Outline: world 16..44, constant 1.5 logical points wide.
			left := int(math.floor((VIEWPORT.x + 16 * z) * scale))
			ymid := int(math.floor((VIEWPORT.y + 30 * z) * scale))
			cov := coverage_sum(img, true, ymid, left - 3, left + 3, SELECT_BYTES)
			testing.expectf(t, abs(cov - 1.5 * scale) < 0.35, "outline coverage %v want %v (zoom %v, %vx)", cov, 1.5 * scale, zoom, scale)
			// Four world units of gap to the shape's own stroke (world 20, half width 1).
			gapx := VIEWPORT.x + 18.0 * z
			expect_clear(t, img, scale, gapx, VIEWPORT.y + 30 * z, "gap between outline and stroke")
			// Nothing beyond the outline.
			expect_clear(t, img, scale, VIEWPORT.x + 14 * z, VIEWPORT.y + 30 * z, "outside the outline")
		}
	}

	// Absent and stale selection paint the same as no selection.
	for scale in SCALES {
		da, db, dc: d.Canvas_Doc
		if !make_doc(t, &da, base) || !make_doc(t, &db, base) || !make_doc(t, &dc, base) {return}
		defer d.canvas_destroy(&da)
		defer d.canvas_destroy(&db)
		defer d.canvas_destroy(&dc)
		db.selected_id = {true, 42}
		dc.selected_id = {true, high}
		fa, fb, fc: Frame
		defer frame_destroy(&fa)
		defer frame_destroy(&fb)
		defer frame_destroy(&fc)
		ia, ok1 := prepare_render(t, &r, &fa, input_of(&da, scale))
		ib, ok2 := prepare_render(t, &r, &fb, input_of(&db, scale))
		ic, ok3 := prepare_render(t, &r, &fc, input_of(&dc, scale))
		if !ok1 || !ok2 || !ok3 {continue}
		testing.expect(t, images_equal(ia, ib), "stale selection changed the image")
		testing.expect(t, !images_equal(ia, ic), "matching selection painted no outline")
	}

	// A later shape covers an earlier selection outline.
	covered := []d.Shape {
		{id = 1, kind = d.Rect{{20, 20}, {40, 40}}, stroke = RED, stroke_width = 2},
		{id = 2, kind = d.Rect{{5, 5}, {60, 60}}, stroke = WHITE, fill = {true, WHITE}, stroke_width = 2},
	}
	for scale in SCALES {
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, covered) {return}
		defer d.canvas_destroy(&doc)
		doc.selected_id = {true, 1}
		f: Frame
		defer frame_destroy(&f)
		img, ok := prepare_render(t, &r, &f, input_of(&doc, scale))
		if !ok {continue}
		expect_near(t, img, scale, 20.25, 34.5, seq(WHITE), "later shape over the outline")
	}
}

// ---------------------------------------------------------------------------------------
// Preview and cancellation with the real controller.
// ---------------------------------------------------------------------------------------

@(test)
preview_is_last_and_cancellation_removes_it :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	doc: d.Canvas_Doc
	if e := d.canvas_init(&doc, 1, "t"); !testing.expect_value(t, e, d.Error.None) {return}
	defer d.canvas_destroy(&doc)
	if _, e := d.add_shape(&doc, d.Rect{{5, 5}, {60, 60}}, {true, GREEN}); !testing.expect_value(t, e, d.Error.None) {return}
	c: i.Controller
	if e := i.init(&c, &doc, true); !testing.expect_value(t, e, d.Error.None) {return}
	defer i.destroy(&c)
	i.dispatch(&c, i.Set_Bounds{bounds = {true, i.Bounds{origin = {4, 4}, size = {92, 62}}}})
	i.dispatch(&c, i.Set_Tool{.Rect})

	for scale in SCALES {
		f: Frame
		defer frame_destroy(&f)
		// Baseline: no gesture, no preview.
		base, ok := prepare_render(t, &r, &f, input_of(&doc, scale))
		if !ok {continue}

		// Cancel and Focus_Lost both end the gesture.
		for ending in 0 ..< 2 {
			i.dispatch(&c, i.Down{.Left, {14, 14}})
			st := i.state(&c)
			i.dispatch(&c, i.Move{capture = st.left, position = {54, 44}})
			pv, pok := i.preview(&c)
			if !testing.expect(t, pok, "no preview during the gesture") {break}
			with_preview, ok2 := prepare_render(t, &r, &f, input_of(&doc, scale, preview = &pv))
			if !ok2 {break}
			testing.expect(t, !images_equal(base, with_preview), "preview painted nothing")
			// The preview is last: its edge blends over the opaque green fill.
			expect_near(t, with_preview, scale, 14.25, 34.5, seq(GREEN, pv.stroke), "preview over the fill", 3)
			testing.expect_value(t, pv.stroke[3], f32(0.85))

			if ending == 0 {
				i.dispatch(&c, i.Cancel{})
			} else {
				i.dispatch(&c, i.Focus_Lost{})
			}
			_, still := i.preview(&c)
			testing.expect(t, !still, "controller still previews after the gesture ended")
			after, ok3 := prepare_render(t, &r, &f, input_of(&doc, scale))
			if !ok3 {break}
			testing.expect(t, images_equal(base, after), "next frame kept the cancelled preview")
		}
	}
}
