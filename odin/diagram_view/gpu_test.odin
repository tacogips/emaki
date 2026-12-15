#+build darwin
#+test
package emaki_diagram_view

// Real offscreen Metal readback of the production painter against independent oracles at
// 1x, 2x and an unequal rounded backing scale, with camera zoom 1 and 1.375. Missing Metal
// or a failed command buffer fails the test: there is no skip path.

import "core:math"
import "core:testing"
import dg "../diagram"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"

SCALES :: [3]f64{1.0, 2.0, 1.37} // 1.37 rounds to unequal horizontal and vertical ratios
ZOOMS :: [2]u32{10000, 13750}

Pixel_Fixture :: struct {
	els:    [2]dg.Element,
	fills:  [2]Style_Entry,
	labels: [1]Label_Entry,
	doc:    dg.Diagram_Doc,
	cat:    dg.Shape_Catalog,
	side:   Sidecar_Input,
}

// Two overlapping translucent rectangles. Edges avoid exact multiples of 1/8 pixel so no
// sample sits on an edge. `swap` exchanges the z order.
pixel_fixture :: proc(f: ^Pixel_Fixture, swap: bool, label: string) {
	za, zb := "1", "2"
	if swap {za, zb = "2", "1"}
	f.els = {
		{id = "a", shape = "rect", x = 5.3, y = 5.7, w = 40.3, h = 30.1, z = za},
		{id = "b", shape = "rect", x = 25.7, y = 15.3, w = 40.9, h = 30.7, z = zb},
	}
	f.fills = {
		{id = "a", fields = Style_Fields{fill = "#ff0000", opacity = 0.5}},
		{id = "b", fields = Style_Fields{fill = "#0000ff", opacity = 0.5}},
	}
	f.doc = dg.Diagram_Doc {
		elements = f.els[:],
	}
	f.cat = fixture_catalog()
	f.side = Sidecar_Input {
		elements = f.fills[:],
	}
	if len(label) > 0 {
		f.labels = {{id = "b", slot = "main", text = label}}
		f.side.element_labels = f.labels[:]
	}
}

// Effective clip: target ∩ host clip ∩ canvas.
oracle_clip :: proc(in_: ^Prepare_Input) -> metal.Rect {
	return rect_intersect(rect_intersect(metal.Rect{0, 0, in_.target.logical.x, in_.target.logical.y}, in_.clip), metal.Rect{in_.origin.x, in_.origin.y, in_.size.x, in_.size.y})
}

paint_oracle :: proc(o: ^Oracle, f: ^Pixel_Fixture, in_: ^Prepare_Input) {
	zoom := dg.camera_zoom_f64(in_.camera)
	eff := oracle_clip(in_)
	logical := in_.target.logical
	sx := f64(o.w) / logical.x
	sy := f64(o.h) / logical.y
	pan := [2]f64{f64(in_.camera.pan_x) / 100.0, f64(in_.camera.pan_y) / 100.0}
	to_logical :: proc(org, pn: [2]f64, zm, wx, wy: f64) -> [2]f64 {
		return {org.x + (wx - pn.x) * zm, org.y + (wy - pn.y) * zm}
	}
	// Grid: multiples of the step in the visible world rectangle, 1 x 1 points, gray 0.35.
	step := 20.0
	for step * zoom < 8 {step *= 2}
	vis_r := in_.size.x / zoom + pan.x
	vis_b := in_.size.y / zoom + pan.y
	for i := int(math.ceil(pan.x / step)); f64(i) * step <= vis_r; i += 1 {
		for j := int(math.ceil(pan.y / step)); f64(j) * step <= vis_b; j += 1 {
			p := to_logical(in_.origin, pan, zoom, f64(i) * step, f64(j) * step)
			oracle_quad(o, p.x, p.y, 1, 1, logical, {0.5, 0.5, 0.5, 0.35}, eff)
		}
	}
	// Items by (z, id) bytes.
	order := [2]int{0, 1}
	if f.els[0].z > f.els[1].z {order = {1, 0}}
	for idx in order {
		el := f.els[idx]
		a := to_logical(in_.origin, pan, zoom, el.x, el.y)
		b := to_logical(in_.origin, pan, zoom, el.x + el.w, el.y + el.h)
		color := [4]f32{1, 0, 0, 0.5} if el.id == "a" else [4]f32{0, 0, 1, 0.5}
		oracle_rect_fill(o, a.x * sx, a.y * sy, b.x * sx, b.y * sy, color, logical, eff)
		if label, ok := sidecar_label_for_test(f, el.id); ok {
			oracle_label(o, in_, a, b, label, 14 * zoom)
		}
	}
}

@(private = "file")
sidecar_label_for_test :: proc(f: ^Pixel_Fixture, id: string) -> (string, bool) {
	for l in f.side.element_labels {
		if l.id == id {return l.text, true}
	}
	return "", false
}

// An independently placed Gekko bitmap: shape, rasterize at the target scale, snap the pen
// and baseline once, then composite the premultiplied texels over the clip box.
oracle_label :: proc(o: ^Oracle, in_: ^Prepare_Input, a, b: [2]f64, str: string, font_pt: f64, idx := 0, count := 1) {
	size := max(font_pt, 1.0)
	line: text.Line
	if text.line_init(&line, str, "", size) != .None {return}
	defer text.line_destroy(&line)
	scale, sok := text.scale_for_target(in_.target.logical.x, in_.target.logical.y, o.w, o.h)
	if !sok {return}
	bm: text.Bitmap
	if text.rasterize(&bm, &line, {0.15, 0.15, 0.15, 1}, scale) != .None {return}
	defer text.bitmap_destroy(&bm)
	m := text.line_metrics(&line)
	bounds := rect_from_corners(paths.Point{a.x, a.y}, paths.Point{b.x, b.y})
	line_h := 1.2 * size
	// Visual line `idx` of `count`: the block is centered, lines are 1.2 x size apart.
	y0 := bounds.y + (bounds.height - line_h * f64(count)) / 2 + line_h * f64(idx)
	baseline := text.baseline_y(m, y0, line_h)
	pen := text.centered_pen_x(m, bounds.x + bounds.width / 2)
	ox := int(math.floor(pen * scale.x + 0.5)) + bm.left
	oy := int(math.floor(baseline * scale.y + 0.5)) + bm.top
	clip := rect_intersect(oracle_clip(in_), bounds)
	if rect_empty(clip) {return}
	lw, lh := in_.target.logical.x, in_.target.logical.y
	cx0 := max(int(math.ceil(clip.x / lw * f64(o.w) - 0.5)), 0)
	cy0 := max(int(math.ceil(clip.y / lh * f64(o.h) - 0.5)), 0)
	cx1 := min(int(math.ceil((clip.x + clip.width) / lw * f64(o.w) - 0.5)), o.w)
	cy1 := min(int(math.ceil((clip.y + clip.height) / lh * f64(o.h) - 0.5)), o.h)
	for sy in 0 ..< bm.height {
		for sx in 0 ..< bm.width {
			x, y := ox + sx, oy + sy
			if x < cx0 || x >= cx1 || y < cy0 || y >= cy1 {continue}
			i := sy * bm.stride + 4 * sx
			pa := f64(bm.pixels[i + 3]) / 255.0
			if pa == 0 {continue}
			prem := [3]f64{f64(bm.pixels[i + 2]) / 255.0, f64(bm.pixels[i + 1]) / 255.0, f64(bm.pixels[i + 0]) / 255.0}
			d := &o.px[y * o.w + x]
			for k in 0 ..< 3 {
				d[k] = math.round((prem[k] + d[k] * (1 - pa)) * 255) / 255
			}
			d[3] = math.round((pa + d[3] * (1 - pa)) * 255) / 255
		}
	}
}

@(test)
fills_match_the_oracle_at_every_scale_and_zoom :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	rev := u64(0)
	for scale in SCALES {
		for zoom in ZOOMS {
			for variant in 0 ..< 3 {
				fx: Pixel_Fixture
				pixel_fixture(&fx, false, "")
				rev += 1
				in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, zoom, scale, rev)
				if variant == 1 {in_.clip = metal.Rect{20.5, 10.25, 40.3, 30.2}} // all four clip edges inside
				img, ok := render_input_variant(t, &rig, &in_, variant == 2)
				if !ok {return}
				o := oracle_init(img.w, img.h)
				paint_oracle(&o, &fx, &in_)
				what := "scale/zoom/variant"
				if !compare_image(t, img, o, 2, what) {
					testing.expectf(t, false, "scale %v zoom %v variant %d", scale, zoom, variant)
					return
				}
				free_all(context.temp_allocator)
			}
		}
	}
}

@(private = "file")
render_input_variant :: proc(t: ^testing.T, r: ^Rig, in_: ^Prepare_Input, narrow_first: bool) -> (Image, bool) {
	if e := view_prepare(&r.view, in_); !testing.expectf(t, e == .None, "view_prepare: %v", e) {return {}, false}
	img, e, ok := render_raw(t, r, in_.target, in_.target, narrow_first)
	if !ok {return {}, false}
	if !testing.expectf(t, e == .None, "view_encode: %v", e) {return {}, false}
	return img, true
}

@(test)
reversing_the_order_changes_the_overlap :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Pixel_Fixture
	pixel_fixture(&fx, false, "")
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	img1, ok1 := render_input(t, &rig, &in_)
	if !ok1 {return}
	fy: Pixel_Fixture
	pixel_fixture(&fy, true, "")
	in2 := fixture_input(&fy.doc, &fy.cat, &fy.side, 10000, 1, 2)
	img2, ok2 := render_input(t, &rig, &in2)
	if !ok2 {return}
	// A pixel deep inside the overlap: world (40, 25) -> logical (43.25, 27.5).
	i := 4 * (27 * img1.w + 43)
	differs := false
	for k in 0 ..< 3 {
		if abs(int(img1.px[i + k]) - int(img2.px[i + k])) > 20 {differs = true}
	}
	testing.expect(t, differs, "overlap must depend on paint order")
}

@(test)
labels_are_real_glyphs_placed_between_paths :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	rev := u64(0)
	for scale in ([]f64{1.0, 2.0}) {
		for zoom in ZOOMS {
			fx: Pixel_Fixture
			pixel_fixture(&fx, false, "Hi")
			rev += 1
			in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, zoom, scale, rev)
			img, ok := render_input(t, &rig, &in_)
			if !ok {return}
			testing.expect(t, len(rig.view.current.sprites) >= 1)
			o := oracle_init(img.w, img.h)
			paint_oracle(&o, &fx, &in_)
			if !compare_image(t, img, o, 3, "label") {
				testing.expectf(t, false, "scale %v zoom %v", scale, zoom)
				return
			}
			free_all(context.temp_allocator)
		}
	}
}

@(test)
sprites_are_cached_across_unrelated_changes :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Pixel_Fixture
	pixel_fixture(&fx, false, "Hi")
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 2, 1)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	made := rig.view.stats.sprites_made
	testing.expect(t, made >= 1)
	// A pan changes the geometry, not the glyphs: the sprite is reused, not shaped again.
	in_.camera = dg.camera_make(300, 200, 10000)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	testing.expect_value(t, rig.view.stats.sprites_made, made)
	testing.expect(t, rig.view.stats.sprite_hits >= 1)
	bytes := rig.view.cache_bytes
	testing.expect(t, bytes > 0)
	// Scrolling the only label out of view evicts the entry once it is no longer used.
	in_.camera = dg.camera_make(900000, 900000, 10000)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	testing.expect_value(t, len(rig.view.cache), 0)
	testing.expect_value(t, rig.view.cache_bytes, u64(0))
}

@(test)
wrapped_unicode_makes_one_sprite_per_visual_line :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Pixel_Fixture
	pixel_fixture(&fx, false, "héllo wörld 日本語\ncafé au lait")
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 2, 1)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	f := rig.view.current
	if !testing.expect(t, f != nil) {return}
	// The hard break and the narrow box give several visual lines, each shaped once. The
	// box is short, so only the middle lines intersect it; every drawn sprite stays inside
	// the target.
	testing.expect(t, rig.view.stats.sprites_made >= 3)
	testing.expect(t, len(f.sprites) >= 1)
	for op in f.sprites {
		sc := op.scissor
		testing.expect(t, sc[0] >= 0 && sc[1] >= 0 && sc[2] <= f.target.pixels.x && sc[3] <= f.target.pixels.y && sc[0] < sc[2] && sc[1] < sc[3])
	}
	// Invalid UTF-8 is rejected without publishing.
	cur := rig.view.current
	bad := "\xff\xfe"
	pixel_fixture(&fx, false, bad)
	in_.scene_revision = 2
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.Bad_Input)
	testing.expect(t, rig.view.current == cur)
}

@(test)
connector_dashes_and_heads_reach_the_target :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	conns := [1]dg.Connector {
		{
			id = "c",
			z = "1",
			from = dg.Free_Endpoint{pt = {10, 30}},
			to = dg.Free_Endpoint{pt = {90, 30}},
			style = dg.Visual_Style{stroke_width = 4.0},
			heads = dg.Arrowheads{end = dg.Arrowhead_Kind.Triangle},
		},
	}
	styles := [1]Style_Entry{{id = "c", fields = Style_Fields{dash_preset = Dash_Preset.Dashed}}}
	doc := dg.Diagram_Doc {
		connectors = conns[:],
	}
	cat := fixture_catalog()
	side := Sidecar_Input {
		connectors = styles[:],
	}
	in_ := fixture_input(&doc, &cat, &side, 10000, 1, 1)
	img, ok := render_input(t, &rig, &in_)
	if !ok {return}
	at :: proc(img: Image, x, y: int) -> [3]int {
		i := 4 * (y * img.w + x)
		return {int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
	}
	gray := int(math.round(0.15 * 255))
	clear_px := [3]int{int(math.round(f64(CLEAR[0]) * 255)), int(math.round(f64(CLEAR[1]) * 255)), int(math.round(f64(CLEAR[2]) * 255))}
	// World y 30 is logical row 32.5. Dashes [6, 4] start at logical x 13.25: on for
	// [13.25, 19.25) and [23.25, 29.25), off between.
	for x in 15 ..= 17 {
		p := at(img, x, 32)
		testing.expectf(t, abs(p[0] - gray) <= 4 && abs(p[1] - gray) <= 4, "dash at x=%d: %v", x, p)
	}
	for x in 20 ..= 22 {
		p := at(img, x, 32)
		testing.expectf(t, p == clear_px, "gap at x=%d: %v", x, p)
	}
	// Inside the filled triangle head that ends at logical x 93.25.
	p := at(img, 85, 32)
	testing.expectf(t, abs(p[0] - gray) <= 4, "head: %v", p)
}

@(test)
rejection_leaves_the_published_image_untouched :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Pixel_Fixture
	pixel_fixture(&fx, false, "Hi")
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 2, 1)
	img1, ok := render_input(t, &rig, &in_)
	if !ok {return}
	cache_before := rig.view.cache_bytes
	keys_before := len(rig.view.cache)

	// A candidate that fails late (whole-pass path ceiling) after sprites were created.
	fy: Pixel_Fixture
	pixel_fixture(&fy, true, "Different words")
	in2 := fixture_input(&fy.doc, &fy.cat, &fy.side, 13750, 2, 2)
	rig.pp.limits.draws = 1
	testing.expect_value(t, view_prepare(&rig.view, &in2), Error.Limit)
	rig.pp.limits.draws = paths.DEFAULT_LIMITS.draws
	testing.expect_value(t, rig.view.cache_bytes, cache_before)
	testing.expect_value(t, len(rig.view.cache), keys_before)

	img2, ok2 := render_published(t, &rig, in_.target)
	if !ok2 {return}
	testing.expect(t, len(img1.px) == len(img2.px))
	same := true
	for i in 0 ..< len(img1.px) {
		if img1.px[i] != img2.px[i] {same = false}
	}
	testing.expect(t, same, "the previous generation must encode unchanged")

	// A stale target is refused before any setter: nothing is drawn.
	other := in_.target
	other.pixels.x += 1
	img3, enc_err, ok3 := render_raw(t, &rig, in_.target, other, false)
	if !ok3 {return}
	testing.expect_value(t, enc_err, Error.Stale)
	clear := CLEAR
	untouched := true
	for i in 0 ..< img3.w * img3.h {
		for k in 0 ..< 4 {
			if int(img3.px[4 * i + k]) != int(math.round(f64(clear[k]) * 255)) {untouched = false}
		}
	}
	testing.expect(t, untouched, "a refused encode must not touch the attachment")
}

@(test)
many_warm_encodes_allocate_nothing_new :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Pixel_Fixture
	pixel_fixture(&fx, false, "Hi")
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 2, 1)
	img, ok := render_input(t, &rig, &in_)
	if !ok {return}
	_ = img
	before := rig.view.stats
	cur := rig.view.current
	prepared_before := len(cur.prepared)
	for _ in 0 ..< 200 {
		testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
		_, _, rok := render_raw(t, &rig, in_.target, in_.target, false)
		if !rok {return}
	}
	testing.expect(t, rig.view.current == cur)
	testing.expect_value(t, len(cur.prepared), prepared_before)
	testing.expect_value(t, rig.view.stats.paths_built, before.paths_built)
	testing.expect_value(t, rig.view.stats.sprites_made, before.sprites_made)
	testing.expect_value(t, rig.view.stats.evaluations, before.evaluations)
	testing.expect_value(t, rig.view.stats.encodes, before.encodes + 200)
	testing.expect_value(t, cur.in_flight, 0) // every submission completed and was reported
}
