#+test
package pdf_source

import "core:math"
import "core:testing"
import page "../page"

rect :: proc(x, y, w, h: f64) -> Rect {
	return Rect{Point{x, y}, Size{w, h}}
}

@(test)
rect_validation :: proc(t: ^testing.T) {
	testing.expect(t, rect_valid(rect(0, 0, 612, 792)))
	testing.expect(t, rect_valid(rect(-50, 50, 0.5, 0.5)))
	testing.expect(t, !rect_valid(rect(0, 0, 0, 10)))
	testing.expect(t, !rect_valid(rect(0, 0, 10, -1)))
	for bad in ([3]f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}) {
		testing.expect(t, !rect_valid(rect(bad, 0, 10, 10)))
		testing.expect(t, !rect_valid(rect(0, bad, 10, 10)))
		testing.expect(t, !rect_valid(rect(0, 0, bad, 10)))
		testing.expect(t, !rect_valid(rect(0, 0, 10, bad)))
	}
	// CGRectNull shape: infinite origin, zero size.
	testing.expect(t, !rect_valid(rect(math.inf_f64(1), math.inf_f64(1), 0, 0)))
	// Endpoint overflow: finite parts whose sum is infinite.
	testing.expect(t, !rect_valid(rect(1.7e308, 0, 1.7e308, 1)))
	// An endpoint that rounds back to the origin is not strictly ordered.
	testing.expect(t, !rect_valid(rect(1.0e300, 0, 1.0, 1)))
}

@(test)
intersection_cases :: proc(t: ^testing.T) {
	media := rect(0, 0, 240, 180)
	r, ok := rect_intersect(rect(10, 20, 30, 40), media)
	testing.expect(t, ok && r == rect(10, 20, 30, 40))
	r, ok = rect_intersect(rect(200, 150, 200, 150), media)
	testing.expect(t, ok && r == rect(200, 150, 40, 30))
	r, ok = rect_intersect(rect(-50, -50, 350, 350), media)
	testing.expect(t, ok && r == media)
	// Offset and negative origins.
	r, ok = rect_intersect(rect(-100, -100, 150, 150), rect(-20, -30, 100, 100))
	testing.expect(t, ok && r == rect(-20, -30, 70, 80))
	// Disjoint, touching, and invalid inputs.
	_, ok = rect_intersect(rect(500, 500, 100, 100), media)
	testing.expect(t, !ok)
	_, ok = rect_intersect(rect(240, 0, 10, 180), media)
	testing.expect(t, !ok)
	_, ok = rect_intersect(rect(math.nan_f64(), 0, 10, 10), media)
	testing.expect(t, !ok)
	_, ok = rect_intersect(media, rect(0, 0, math.inf_f64(1), 10))
	testing.expect(t, !ok)
	// Tiny positive overlap survives.
	r, ok = rect_intersect(rect(0, 0, 1, 1), rect(0.5, 0.5, 1, 1))
	testing.expect(t, ok && r == rect(0.5, 0.5, 0.5, 0.5))
}

@(test)
box_selection_and_fallback :: proc(t: ^testing.T) {
	media := rect(0, 0, 300, 200)
	kind, box := select_box(rect(40, 90, 200, 80), media)
	testing.expect(t, kind == .Crop && box == rect(40, 90, 200, 80))
	// Absent, partially overlapping, touching and disjoint crops.
	kind, box = select_box(rect(0, 0, 0, 0), media)
	testing.expect(t, kind == .Media && box == media)
	kind, box = select_box(rect(250, 150, 100, 100), media)
	testing.expect(t, kind == .Crop && box == rect(250, 150, 50, 50))
	kind, box = select_box(rect(300, 0, 10, 200), media)
	testing.expect(t, kind == .Media && box == media)
	kind, box = select_box(rect(1000, 1000, 10, 10), media)
	testing.expect(t, kind == .Media && box == media)
}

@(test)
rotation_and_display_size :: proc(t: ^testing.T) {
	cases := [?]struct {
		input:   i32,
		deg:     i32,
		quarter: bool,
	}{{0, 0, true}, {90, 90, true}, {-90, 270, true}, {450, 90, true}, {-360, 0, true}, {45, 45, false}, {-1, 359, false}}
	for c in cases {
		deg, quarter := normalize_rotation(c.input)
		testing.expect_value(t, deg, c.deg)
		testing.expect_value(t, quarter, c.quarter)
	}
	box := rect(0, 0, 300, 200)
	w, h, ok := display_size(box, 0)
	testing.expect(t, ok && w == 300 && h == 200)
	w, h, ok = display_size(box, 90)
	testing.expect(t, ok && w == 200 && h == 300)
	w, h, ok = display_size(box, -90)
	testing.expect(t, ok && w == 200 && h == 300)
	_, _, ok = display_size(box, 45)
	testing.expect(t, !ok)
	// Dimensions that cannot stay finite and positive in f32.
	_, _, ok = display_size(rect(0, 0, 1.0e300, 1), 0)
	testing.expect(t, !ok)
	_, _, ok = display_size(rect(0, 0, 1.0e-300, 1), 0)
	testing.expect(t, !ok)
	_, _, ok = display_size(rect(0, 0, 0, 1), 0)
	testing.expect(t, !ok)
}

// Independent oracle: the ideal top-left display maps from design.md for a crop-local
// bottom-left point in a w by h box, with the display extent they imply.
ideal_top_left :: proc(rotation: i32, x, y, w, h: f64) -> (dx, dy, dw, dh: f64) {
	switch rotation {
	case 0:
		return x, h - y, w, h
	case 90:
		return y, x, h, w
	case 180:
		return w - x, y, w, h
	}
	return h - y, w - x, h, w
}

// Production-style transform to bottom-left display space for each quarter turn.
ideal_transform :: proc(rotation: i32, w, h: f64) -> Affine {
	switch rotation {
	case 0:
		return IDENTITY
	case 90:
		return Affine{0, -1, 1, 0, 0, w}
	case 180:
		return Affine{-1, 0, 0, -1, w, h}
	}
	return Affine{0, 1, -1, 0, h, 0}
}

oracle_norm :: proc(rotation: i32, x0, y0, x1, y1, w, h: f64) -> page.Norm_Rect {
	xs := [4]f64{x0, x1, x1, x0}
	ys := [4]f64{y0, y0, y1, y1}
	lo_x, lo_y := math.inf_f64(1), math.inf_f64(1)
	hi_x, hi_y := math.inf_f64(-1), math.inf_f64(-1)
	dw, dh: f64
	for i in 0 ..< 4 {
		px, py: f64
		px, py, dw, dh = ideal_top_left(rotation, xs[i], ys[i], w, h)
		lo_x, hi_x = min(lo_x, px), max(hi_x, px)
		lo_y, hi_y = min(lo_y, py), max(hi_y, py)
	}
	s := f64(page.NORM_SCALE)
	return page.Norm_Rect{u16(math.floor(lo_x / dw * s)), u16(math.floor(lo_y / dh * s)), u16(math.ceil(hi_x / dw * s)), u16(math.ceil(hi_y / dh * s))}
}

@(test)
norm_matches_the_ideal_rotation_maps :: proc(t: ^testing.T) {
	w, h := 300.0, 200.0
	rects := [?][4]f64{{40, 30, 100, 90}, {0, 0, 300, 200}, {10, 150, 290, 160}, {120, 80, 180, 120}}
	for rotation in ([4]i32{0, 90, 180, 270}) {
		dw, dh := w, h
		if rotation == 90 || rotation == 270 {
			dw, dh = h, w
		}
		tf := ideal_transform(rotation, w, h)
		for r in rects {
			got, ok := norm_from_page(tf, Bounds{r[0], r[1], r[2], r[3]}, dw, dh)
			testing.expect(t, ok)
			want := oracle_norm(rotation, r[0], r[1], r[2], r[3], w, h)
			testing.expect_value(t, got, want)
			testing.expect(t, page.norm_rect_has_area(got))
			// Inverse: the selected page-space bounds contain the original rectangle.
			back, bok := page_from_norm(tf, got, dw, dh, rect(0, 0, w, h))
			testing.expect(t, bok)
			testing.expect(t, back.x0 <= r[0] + 0.05 * w && back.y0 <= r[1] + 0.05 * h)
			testing.expect(t, back.x1 + 0.05 * w >= r[2] && back.y1 + 0.05 * h >= r[3])
		}
	}
}

@(test)
norm_rejects_empty_and_invalid :: proc(t: ^testing.T) {
	// Entirely outside the display.
	_, ok := norm_from_page(IDENTITY, Bounds{400, 10, 500, 20}, 300, 200)
	testing.expect(t, !ok)
	// Zero extent, nonfinite coordinates and a nonpositive display.
	_, ok = norm_from_page(IDENTITY, Bounds{10, 10, 10, 20}, 300, 200)
	testing.expect(t, !ok)
	_, ok = norm_from_page(IDENTITY, Bounds{math.nan_f64(), 0, 10, 10}, 300, 200)
	testing.expect(t, !ok)
	_, ok = norm_from_page(IDENTITY, Bounds{0, 0, 10, 10}, 0, 200)
	testing.expect(t, !ok)
	// Partial overlap is clipped to the display.
	r, pok := norm_from_page(IDENTITY, Bounds{-50, -50, 150, 100}, 300, 200)
	testing.expect(t, pok)
	testing.expect_value(t, r, page.Norm_Rect{0, 5000, 5000, 10000})
	// A singular transform has no inverse.
	_, ok = page_from_norm(Affine{0, 0, 0, 0, 0, 0}, page.Norm_Rect{0, 0, 100, 100}, 300, 200, rect(0, 0, 300, 200))
	testing.expect(t, !ok)
	// Malformed region rectangles.
	_, ok = page_from_norm(IDENTITY, page.Norm_Rect{100, 0, 50, 100}, 300, 200, rect(0, 0, 300, 200))
	testing.expect(t, !ok)
	_, ok = page_from_norm(IDENTITY, page.Norm_Rect{0, 0, 10001, 100}, 300, 200, rect(0, 0, 300, 200))
	testing.expect(t, !ok)
}

@(test)
affine_concat_applies_first_then_second :: proc(t: ^testing.T) {
	scale := Affine{2, 0, 0, 3, 0, 0}
	shift := Affine{1, 0, 0, 1, 10, 20}
	x, y := affine_apply(affine_concat(scale, shift), 1, 1)
	testing.expect_value(t, x, 12.0)
	testing.expect_value(t, y, 23.0)
	x, y = affine_apply(affine_concat(shift, scale), 1, 1)
	testing.expect_value(t, x, 22.0)
	testing.expect_value(t, y, 63.0)
}
