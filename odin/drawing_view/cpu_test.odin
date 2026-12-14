#+build darwin
package drawing_view

// CPU-only tests: bit classification, finite-domain validation at and one past every
// ceiling, the grid index interval against a brute-force enumeration, checked arithmetic
// and the lifecycle reducer. No Metal device is needed.

import "core:math"
import "core:testing"
import d "../drawing"
import i "../drawing_input"
import lc "lifecycle"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"

f32_bits :: proc(b: u32) -> f32 {return transmute(f32)b}
f64_bits :: proc(b: u64) -> f64 {return transmute(f64)b}

NAN32 :: 0x7FC00000
INF32 :: 0x7F800000
NINF32 :: 0xFF800000
SUB32 :: 0x00000001
SUB32_MAX :: 0x007FFFFF
SUB32_NEG :: 0x80000001
MIN_NORMAL32 :: 0x00800000
MAX32 :: 0x7F7FFFFF
NEG_ZERO32 :: 0x80000000

@(test)
classification_uses_bit_tests :: proc(t: ^testing.T) {
	for b in ([?]u32{NAN32, INF32, NINF32, 0x7F800001}) {
		testing.expect_value(t, class_f32(f32_bits(b)), Class.Nonfinite)
	}
	for b in ([?]u32{SUB32, SUB32_MAX, SUB32_NEG, 0x807FFFFF}) {
		testing.expect_value(t, class_f32(f32_bits(b)), Class.Subnormal)
	}
	for b in ([?]u32{0, NEG_ZERO32, MIN_NORMAL32, MAX32, 0x3F800000}) {
		testing.expect_value(t, class_f32(f32_bits(b)), Class.Ok)
	}
	testing.expect_value(t, class_f64(f64_bits(0x7FF8000000000000)), Class.Nonfinite)
	testing.expect_value(t, class_f64(f64_bits(0xFFF0000000000000)), Class.Nonfinite)
	testing.expect_value(t, class_f64(f64_bits(1)), Class.Subnormal)
	testing.expect_value(t, class_f64(f64_bits(0x8000000000000000)), Class.Ok)
	testing.expect_value(t, class_f64(f64_bits(0x0010000000000000)), Class.Ok)
	testing.expect_value(t, check_f32(f32_bits(NEG_ZERO32)), Error.None)
	testing.expect_value(t, check_f32(f32_bits(SUB32)), Error.Bad_Input)
	testing.expect_value(t, check_coord_f32(f32_bits(MAX32)), Error.Limit)
	testing.expect_value(t, check_coord_f32(16777216), Error.None)
	testing.expect_value(t, check_coord_f32(-16777216), Error.None)
	testing.expect_value(t, check_coord_f32(16777218), Error.Limit)
	testing.expect_value(t, check_color({0, 1, 0.5, 1}), Error.None)
	testing.expect_value(t, check_color({0, 1, 1.0000001, 1}), Error.Bad_Input)
	testing.expect_value(t, check_color({f32_bits(SUB32), 0, 0, 1}), Error.Bad_Input)
	testing.expect_value(t, check_color({0, 0, f32_bits(NAN32), 1}), Error.Bad_Input)
}

// ---------------------------------------------------------------------------------------
// Geometry validation.
// ---------------------------------------------------------------------------------------

base_input :: proc() -> Prepare_Input {
	return Prepare_Input{camera = {0, 0, 1}, viewport = VIEWPORT, clip = metal.Rect{0, 0, 100, 70}, target = target_at(1)}
}

expect_geo :: proc(t: ^testing.T, in_: Prepare_Input, want: Error, what: string, loc := #caller_location) {
	x := in_
	_, e := validate_geometry(&x)
	testing.expectf(t, e == want, "%s: got %v want %v", what, e, want, loc = loc)
}

@(test)
geometry_validation_boundaries :: proc(t: ^testing.T) {
	expect_geo(t, base_input(), .None, "baseline")

	zoom :: proc(z: f32) -> Prepare_Input {
		in_ := base_input()
		in_.camera.zoom = z
		return in_
	}
	expect_geo(t, zoom(f32_bits(NAN32)), .Bad_Input, "zoom NaN")
	expect_geo(t, zoom(f32_bits(INF32)), .Bad_Input, "zoom inf")
	expect_geo(t, zoom(0), .Bad_Input, "zoom zero")
	expect_geo(t, zoom(f32_bits(NEG_ZERO32)), .Bad_Input, "zoom negative zero")
	expect_geo(t, zoom(-1), .Bad_Input, "zoom negative")
	expect_geo(t, zoom(f32_bits(SUB32)), .Bad_Input, "zoom subnormal")
	expect_geo(t, zoom(1.0 / 1024.0), .None, "minimum zoom")
	expect_geo(t, zoom(1.0 / 2048.0), .Limit, "below minimum zoom")
	expect_geo(t, zoom(256), .None, "maximum zoom")
	expect_geo(t, zoom(256.03125), .Limit, "above maximum zoom")
	expect_geo(t, zoom(f32_bits(MAX32)), .Limit, "largest finite zoom")

	pan :: proc(x, y: f32) -> Prepare_Input {
		in_ := base_input()
		in_.camera.pan_x = x
		in_.camera.pan_y = y
		return in_
	}
	expect_geo(t, pan(f32_bits(NEG_ZERO32), 0), .None, "signed zero pan")
	expect_geo(t, pan(f32_bits(NAN32), 0), .Bad_Input, "pan NaN")
	expect_geo(t, pan(0, f32_bits(SUB32_NEG)), .Bad_Input, "pan subnormal")
	expect_geo(t, pan(16777216, -16777216), .None, "pan at the bound")
	expect_geo(t, pan(16777218, 0), .Limit, "pan one over")
	expect_geo(t, pan(0, f32_bits(MAX32)), .Limit, "pan largest finite")

	rect :: proc(vp: bool, r: metal.Rect) -> Prepare_Input {
		in_ := base_input()
		if vp {in_.viewport = r} else {in_.clip = r}
		return in_
	}
	expect_geo(t, rect(true, {4, 4, -1, 10}), .Bad_Input, "negative viewport width")
	expect_geo(t, rect(false, {4, 4, 10, -1}), .Bad_Input, "negative clip height")
	expect_geo(t, rect(true, {math.nan_f64(), 0, 10, 10}), .Bad_Input, "viewport NaN")
	expect_geo(t, rect(false, {0, 0, math.inf_f64(1), 10}), .Bad_Input, "clip infinite width")
	expect_geo(t, rect(true, {f64_bits(1), 0, 10, 10}), .Bad_Input, "viewport subnormal origin")
	expect_geo(t, rect(true, {16777216, 0, 0, 10}), .None, "viewport at 2^24 with zero width")
	expect_geo(t, rect(true, {16777216, 0, 1, 10}), .Limit, "viewport far edge over 2^24")
	expect_geo(t, rect(false, {-16777217, 0, 1, 10}), .Limit, "clip origin below -2^24")
	expect_geo(t, rect(true, {0, 0, 0, 0}), .None, "zero viewport")
	// Width/height are components too: the far edge alone is not enough.
	expect_geo(t, rect(true, {-16777216, 0, 33554432, 10}), .Limit, "viewport width 2^25 with far edge at 2^24")
	expect_geo(t, rect(false, {0, -16777216, 10, 33554432}), .Limit, "clip height 2^25 with far edge at 2^24")
	expect_geo(t, rect(true, {-8388608, 0, 16777216, 10}), .None, "viewport width exactly 2^24")
	// Every Bad_Input outranks every Limit, whichever rectangle carries it.
	{
		in_ := base_input()
		in_.viewport = {0, 0, 33554432, 10} // Limit
		in_.clip = {math.nan_f64(), 0, 10, 10} // Bad_Input
		expect_geo(t, in_, .Bad_Input, "clip NaN outranks viewport Limit")
		in_.viewport = {16777216, 0, 1, 10} // Limit
		in_.clip = {0, 0, -1, 10} // Bad_Input
		expect_geo(t, in_, .Bad_Input, "clip negative extent outranks viewport Limit")
	}

	target :: proc(logical: [2]f64, pixels: [2]int) -> Prepare_Input {
		in_ := base_input()
		in_.target = paths.Target{logical, pixels}
		return in_
	}
	expect_geo(t, target({100, 70}, {0, 70}), .Bad_Input, "zero pixel axis")
	expect_geo(t, target({100, 0}, {100, 70}), .Bad_Input, "zero logical axis")
	expect_geo(t, target({100, -1}, {100, 70}), .Bad_Input, "negative logical axis")
	expect_geo(t, target({f64_bits(1), 70}, {100, 70}), .Bad_Input, "subnormal logical axis")
	expect_geo(t, target({math.nan_f64(), 70}, {100, 70}), .Bad_Input, "NaN logical axis")
	expect_geo(t, target({2048, 2048}, {16384, 16384}), .None, "16384 pixels at scale 8")
	expect_geo(t, target({2048, 2048}, {16385, 16384}), .Limit, "16385 pixels")
	expect_geo(t, target({0.0625, 100}, {1, 100}), .Limit, "logical below 1/8")
	expect_geo(t, target({131073, 100}, {131073, 100}), .Limit, "logical above 131072")
	expect_geo(t, target({100, 70}, {10, 70}), .Limit, "scale below 1/8")
	expect_geo(t, target({100, 70}, {1000, 70}), .Limit, "scale above 8")
	expect_geo(t, target({100.4, 70.2}, {201, 141}), .None, "rounded backing size")
	expect_geo(t, target({100, 70}, {800, 560}), .None, "scale exactly 8")
	expect_geo(t, target({100, 70}, {12, 70}), .Limit, "scale 0.12 below 1/8")
	expect_geo(t, target({96, 70}, {12, 70}), .None, "scale exactly 1/8")
}

@(test)
effective_rectangle_is_the_half_open_intersection :: proc(t: ^testing.T) {
	in_ := base_input()
	in_.viewport = {10, 5, 60, 40}
	in_.clip = {30, 0, 100, 30}
	g, e := validate_geometry(&in_)
	testing.expect_value(t, e, Error.None)
	testing.expect_value(t, g.eff, Box{30, 5, 70, 30})
	testing.expect(t, !g.empty, "nonempty intersection reported empty")
	in_.clip = {70, 0, 10, 10} // starts exactly where the viewport ends
	g, e = validate_geometry(&in_)
	testing.expect_value(t, e, Error.None)
	testing.expect(t, g.empty, "touching edges must be an empty intersection")
	in_.clip = {-100, -100, 10, 10}
	g, _ = validate_geometry(&in_)
	testing.expect(t, g.empty, "disjoint clip must be empty")
	in_.clip = {0, 0, 1000, 1000}
	in_.viewport = {90, 60, 50, 50} // clipped by the logical target
	g, _ = validate_geometry(&in_)
	testing.expect_value(t, g.eff, Box{90, 60, 100, 70})
}

// ---------------------------------------------------------------------------------------
// Scene validation and the application ceilings.
// ---------------------------------------------------------------------------------------

scene_error :: proc(t: ^testing.T, items: []d.Shape, pv: ^i.Preview = nil) -> (c: Counts, e: Error, ok: bool) {
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, items) {return}
	defer d.canvas_destroy(&doc)
	c, e = validate_scene(&doc, pv)
	return c, e, true
}

expect_scene :: proc(t: ^testing.T, items: []d.Shape, want: Error, what: string, loc := #caller_location) {
	_, e, ok := scene_error(t, items)
	if ok {testing.expectf(t, e == want, "%s: got %v want %v", what, e, want, loc = loc)}
}

@(test)
scene_validation_boundaries :: proc(t: ^testing.T) {
	line :: proc(a, b: d.Pt) -> []d.Shape {
		@(static) one: [1]d.Shape
		one[0] = d.Shape{id = 1, kind = d.Line{a, b}, stroke = RED, stroke_width = 2}
		return one[:]
	}
	expect_scene(t, line({0, 0}, {16777216, -16777216}), .None, "coordinate at 2^24")
	expect_scene(t, line({0, 0}, {16777218, 0}), .Limit, "coordinate one over")
	expect_scene(t, line({0, f32_bits(MAX32)}, {0, 0}), .Limit, "largest finite coordinate")
	expect_scene(t, line({f32_bits(SUB32), 0}, {0, 0}), .Bad_Input, "subnormal coordinate")
	expect_scene(t, line({f32_bits(NEG_ZERO32), 0}, {0, 0}), .None, "signed zero coordinate")

	styled :: proc(stroke: d.Rgba, fill: d.Opt(d.Rgba), width: f32) -> []d.Shape {
		@(static) one: [1]d.Shape
		one[0] = d.Shape{id = 1, kind = d.Line{{0, 0}, {1, 1}}, stroke = stroke, fill = fill, stroke_width = width}
		return one[:]
	}
	expect_scene(t, styled({0, 0, 0, 1.5}, {}, 1), .Bad_Input, "stroke alpha above one")
	expect_scene(t, styled({0, 0, 0, -0.0000001}, {}, 1), .Bad_Input, "stroke channel below zero")
	expect_scene(t, styled(RED, {true, {0, 0, 0, 1.0001}}, 1), .Bad_Input, "present fill out of range")
	expect_scene(t, styled(RED, {true, {0, 0, 0, 0.5}}, -3), .None, "restored negative width")
	expect_scene(t, styled(RED, {}, f32_bits(SUB32)), .Bad_Input, "subnormal width")
	expect_scene(t, styled({f32_bits(SUB32), 0, 0, 1}, {}, 1), .Bad_Input, "subnormal channel")
	expect_scene(t, styled(RED, {}, f32_bits(MAX32)), .None, "huge width is a path Limit, not input")

	// Text: far edges and label bytes.
	text_item :: proc(origin: d.Pt, w, h: f32, label: string) -> []d.Shape {
		@(static) one: [1]d.Shape
		one[0] = d.Shape{id = 1, kind = d.Text{origin = origin, w = w, h = h, label = label}, stroke = WHITE, stroke_width = 1}
		return one[:]
	}
	expect_scene(t, text_item({16777206, 0}, 10, 1, "x"), .None, "text far edge at 2^24")
	expect_scene(t, text_item({16777206, 0}, 12, 1, "x"), .Limit, "text far edge over")
	expect_scene(t, text_item({0, 0}, f32_bits(SUB32), 1, "x"), .Bad_Input, "text subnormal extent")
	expect_scene(t, text_item({-16777216, 0}, 33554432, 10, "x"), .Limit, "text width 2^25 with far edge at 2^24")
	expect_scene(t, text_item({16777216, 0}, -33554432, 10, "x"), .Limit, "text width -2^25 with far edge at -2^24")
	expect_scene(t, text_item({0, -16777216}, 10, 33554432, "x"), .Limit, "text height 2^25")

	big := make([]u8, MAX_LABEL_BYTES + 1)
	defer delete(big)
	for k in 0 ..< len(big) {big[k] = 'a'}
	expect_scene(t, text_item({0, 0}, 1, 1, string(big[:MAX_LABEL_BYTES])), .None, "label at 1 MiB")
	expect_scene(t, text_item({0, 0}, 1, 1, string(big[:MAX_LABEL_BYTES + 1])), .Limit, "label one byte over")
	two := []d.Shape {
		{id = 1, kind = d.Text{w = 1, h = 1, label = string(big[:MAX_LABEL_BYTES / 2])}, stroke = WHITE, stroke_width = 1},
		{id = 2, kind = d.Text{w = 1, h = 1, label = string(big[:MAX_LABEL_BYTES / 2 + 1])}, stroke = WHITE, stroke_width = 1},
	}
	expect_scene(t, two, .Limit, "label total one byte over")

	// Malformed UTF-8 never reaches Gekko.
	c: Counts
	testing.expect_value(t, validate_kind(d.Text{w = 1, h = 1, label = "\xff"}, &c), Error.Bad_Input)
	testing.expect_value(t, validate_kind(d.Text{w = 1, h = 1, label = "\xed\xa0\x80"}, &c), Error.Bad_Input)
	testing.expect_value(t, validate_kind(d.Text{w = 1, h = 1, label = "日本\x00語"}, &c), Error.None)
	// Nonfinite scalars are reachable only below the document restore check.
	testing.expect_value(t, validate_kind(d.Line{{f32_bits(NAN32), 0}, {0, 0}}, &c), Error.Bad_Input)
	testing.expect_value(t, validate_kind(d.Arrow{{0, 0}, {0, f32_bits(INF32)}}, &c), Error.Bad_Input)
	testing.expect_value(t, validate_kind(d.Freehand{points = []d.Pt{{0, 0}, {f32_bits(NINF32), 0}}}, &c), Error.Bad_Input)
	testing.expect_value(t, validate_kind(nil, &c), Error.Bad_Input)
}

@(test)
shape_and_point_ceilings_hold_exactly :: proc(t: ^testing.T) {
	shapes := make([]d.Shape, MAX_SHAPES + 1)
	defer delete(shapes)
	for k in 0 ..< len(shapes) {
		shapes[k] = d.Shape{id = u64(k + 1), kind = d.Line{{0, 0}, {1, 1}}, stroke = RED, stroke_width = 1}
	}
	expect_scene(t, shapes[:MAX_SHAPES], .None, "65536 shapes")
	expect_scene(t, shapes[:], .Limit, "65537 shapes")

	// The preview counts as a shape.
	pv := i.Preview{kind = d.Line{{0, 0}, {1, 1}}, stroke = RED, stroke_width = 1}
	_, e, ok := scene_error(t, shapes[:MAX_SHAPES], &pv)
	if ok {testing.expect_value(t, e, Error.Limit)}

	pts := make([]d.Pt, MAX_INPUT_POINTS + 1)
	defer delete(pts)
	one := []d.Shape{{id = 1, kind = d.Freehand{points = pts[:MAX_INPUT_POINTS]}, stroke = RED, stroke_width = 1}}
	expect_scene(t, one, .None, "1048576 freehand points")
	over := []d.Shape{{id = 1, kind = d.Freehand{points = pts[:]}, stroke = RED, stroke_width = 1}}
	expect_scene(t, over, .Limit, "1048577 freehand points")
	split := []d.Shape {
		{id = 1, kind = d.Freehand{points = pts[:MAX_INPUT_POINTS / 2]}, stroke = RED, stroke_width = 1},
		{id = 2, kind = d.Freehand{points = pts[:MAX_INPUT_POINTS / 2 + 1]}, stroke = RED, stroke_width = 1},
	}
	expect_scene(t, split, .Limit, "points summed across shapes")
}

@(test)
preview_validation_accepts_controller_previews_only :: proc(t: ^testing.T) {
	pv_with :: proc(t: ^testing.T, pv: i.Preview, want: Error, what: string, loc := #caller_location) {
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, nil) {return}
		defer d.canvas_destroy(&doc)
		p := pv
		_, e := validate_scene(&doc, &p)
		testing.expectf(t, e == want, "%s: got %v want %v", what, e, want, loc = loc)
	}
	ok_kind := d.Rect{{0, 0}, {5, 5}}
	pv_with(t, {kind = ok_kind, stroke = {1, 0, 0, 0.85}, stroke_width = 2.5}, .None, "controller preview")
	pv_with(t, {kind = ok_kind, stroke = RED, stroke_width = -4}, .None, "negative width takes the floor")
	// An absent fill's payload is ignored.
	pv_with(t, {kind = ok_kind, stroke = RED, fill = {false, {f32_bits(NAN32), 5, 5, 5}}, stroke_width = 1}, .None, "absent fill ignored")
	pv_with(t, {kind = ok_kind, stroke = RED, fill = {true, {0, 0, 0, 0.18}}, stroke_width = 1}, .Bad_Input, "present fill")
	pv_with(t, {kind = d.Text{w = 1, h = 1, label = "x"}, stroke = RED, stroke_width = 1}, .Bad_Input, "text preview")
	pv_with(t, {kind = nil, stroke = RED, stroke_width = 1}, .Bad_Input, "nil kind")
	pv_with(t, {kind = ok_kind, stroke = {f32_bits(NAN32), 0, 0, 1}, stroke_width = 1}, .Bad_Input, "NaN stroke")
	pv_with(t, {kind = ok_kind, stroke = RED, stroke_width = f32_bits(INF32)}, .Bad_Input, "infinite width")
	pv_with(t, {kind = d.Line{{0, 0}, {f32_bits(NAN32), 0}}, stroke = RED, stroke_width = 1}, .Bad_Input, "NaN point")
	pv_with(t, {kind = d.Line{{0, 0}, {16777218, 0}}, stroke = RED, stroke_width = 1}, .Limit, "point over 2^24")
}

// ---------------------------------------------------------------------------------------
// Grid interval against brute force.
// ---------------------------------------------------------------------------------------

@(test)
grid_interval_matches_brute_force :: proc(t: ^testing.T) {
	pans := [?]f64{-1000.25, -13.5, 0, 3.5, 24, 100000, -0.001}
	zooms := [?]f64{1.0 / 1024.0, 0.2, 0.25, 0.5, 1, 1.5, 4, 256}
	extents := [?]f64{1, 24, 100.5, 4000}
	los := [?]f64{0, 0.3, 1.5, 12, 99}
	checked := 0
	for pan in pans {
		for zoom in zooms {
			for extent in extents {
				for lo in los {
					hi := extent
					if !(lo < hi) {continue}
					r, e := grid_axis(pan, zoom, lo, hi)
					testing.expect_value(t, e, Error.None)
					step := max(24 * zoom, 8)
					testing.expectf(t, r.step == step, "step %v want %v", r.step, step)
					testing.expectf(t, r.phase >= 0 && r.phase < step, "phase %v outside [0, %v)", r.phase, step)
					want_phase := rem_euclid(-pan * zoom, step)
					testing.expectf(t, abs(r.phase - want_phase) < 1e-9, "phase %v want %v", r.phase, want_phase)

					// Brute force over every k that can possibly matter.
					kmax := int(extent / step) + 4
					exact := make([dynamic]u64, context.temp_allocator)
					for k in 0 ..< kmax {
						p := r.phase + f64(k) * step
						if p > lo - GRID_DOT && p < hi && p < extent {append(&exact, u64(k))}
					}
					got := make([dynamic]u64, context.temp_allocator)
					for k in r.first ..< r.first + r.count {
						p := r.phase + f64(k) * step
						if grid_hit(p, lo, hi, extent) {append(&got, k)}
					}
					testing.expectf(t, len(got) == len(exact), "pan %v zoom %v extent %v lo %v: %d candidates pass, brute force finds %d", pan, zoom, extent, lo, len(got), len(exact))
					if len(got) == len(exact) {
						for k in 0 ..< len(got) {
							testing.expect_value(t, got[k], exact[k])
						}
					}
					// Padding is a superset and adds at most two indices.
					testing.expectf(t, u64(len(exact)) <= r.count && r.count <= u64(len(exact)) + 2 + 1, "padded count %d for %d exact", r.count, len(exact))
					bound := u64(math.ceil((hi - lo + GRID_DOT) / step)) + 3
					testing.expectf(t, r.count <= bound, "padded count %d above ceil bound %d", r.count, bound)
					checked += 1
				}
			}
		}
	}
	testing.expect(t, checked > 200, "grid enumeration covered too few cases")
}

@(test)
grid_guards_and_checked_arithmetic :: proc(t: ^testing.T) {
	_, ok := mul_ok(512, 512, MAX_GRID_CANDIDATES)
	testing.expect(t, ok, "512 x 512 is exactly the cap")
	_, ok = mul_ok(513, 512, MAX_GRID_CANDIDATES)
	testing.expect(t, !ok, "513 x 512 is one over")
	_, ok = mul_ok(max(u64), 2, max(u64))
	testing.expect(t, !ok, "product that would wrap")
	_, ok = mul_ok(12345, 0, 1)
	testing.expect(t, ok, "zero factor")
	s, ok2 := add_ok(MAX_INPUT_POINTS - 1, 1, MAX_INPUT_POINTS)
	testing.expect(t, ok2 && s == MAX_INPUT_POINTS, "sum at the cap")
	_, ok2 = add_ok(MAX_INPUT_POINTS, 1, MAX_INPUT_POINTS)
	testing.expect(t, !ok2, "sum one over")
	_, ok2 = add_ok(max(u64), max(u64), max(u64))
	testing.expect(t, !ok2, "sum that would wrap")

	// A huge viewport asks for far more than the cap: grid_axis stays exact, the product
	// guard rejects it before any iteration.
	ax, e := grid_axis(0, 1.0 / 1024.0, 0, 131072)
	testing.expect_value(t, e, Error.None)
	_, pok := mul_ok(ax.count, ax.count, MAX_GRID_CANDIDATES)
	testing.expect(t, !pok, "16384 x 16384 grid candidates were accepted")
	// Euclidean phase for a negative zero pan and a tiny negative remainder.
	testing.expect_value(t, euclid_mod(-0.0, 24), 0)
	testing.expect(t, euclid_mod(-1e-300, 24) < 24, "tiny negative remainder reached the modulus")
	testing.expect_value(t, euclid_mod(-1, 24), 23)
	testing.expect_value(t, euclid_mod(25, 24), 1)
}

// ---------------------------------------------------------------------------------------
// Lifecycle reducer.
// ---------------------------------------------------------------------------------------

@(test)
lifecycle_table_rows :: proc(t: ^testing.T) {
	s: lc.Slot
	step :: proc(s: ^lc.Slot, in_: lc.Input) -> lc.Result {
		return lc.step(s, in_, 3)
	}
	expect_ok :: proc(t: ^testing.T, s: lc.Slot) {
		testing.expect(t, lc.slot_consistent(s), "slot is inconsistent")
	}
	r := step(&s, {op = .Encode})
	testing.expect_value(t, r.err, lc.Error.Not_Ready)
	r = step(&s, {op = .Done, ticket = 1})
	testing.expect_value(t, r.err, lc.Error.Stale)
	r = step(&s, {op = .Prepare, outcome = .Allocation})
	testing.expect_value(t, r.err, lc.Error.Allocation)
	testing.expect_value(t, s, lc.Slot{})
	r = step(&s, {op = .Prepare})
	testing.expect(t, r.adopt && !r.release_old && r.err == .None, "first prepare")
	testing.expect_value(t, s.payload, u64(1))
	r = step(&s, {op = .Encode, outcome = .Stale})
	testing.expect_value(t, r.err, lc.Error.Stale)
	testing.expect_value(t, s.phase, lc.Phase.Ready)
	r = step(&s, {op = .Encode, empty = true})
	testing.expect(t, r.err == .None && r.ticket == 0 && s.serial == 0, "empty work consumed a ticket")
	r = step(&s, {op = .Encode, late = .Metal})
	testing.expect(t, r.err == .Metal && r.ticket == 1 && s.phase == .Held, "late error must return the live ticket")
	for op in ([?]lc.Op{.Prepare, .Encode, .Destroy}) {
		before := s
		r = step(&s, {op = op})
		testing.expect_value(t, r.err, lc.Error.Busy)
		testing.expect_value(t, s, before)
	}
	r = step(&s, {op = .Done, ticket = 2})
	testing.expect_value(t, r.err, lc.Error.Stale)
	r = step(&s, {op = .Done, ticket = 0})
	testing.expect_value(t, r.err, lc.Error.Stale)
	r = step(&s, {op = .Done, ticket = 1})
	testing.expect_value(t, r.err, lc.Error.None)
	r = step(&s, {op = .Done, ticket = 1})
	testing.expect_value(t, r.err, lc.Error.Stale)
	r = step(&s, {op = .Prepare})
	testing.expect(t, r.adopt && r.release_old, "replacement releases the old payload once")
	testing.expect_value(t, s.payload, u64(2))
	testing.expect_value(t, s.released, u64(1))
	r = step(&s, {op = .Destroy})
	testing.expect(t, r.err == .None && r.release_old && s.phase == .Empty && s.serial == 1, "destroy")
	r = step(&s, {op = .Destroy})
	testing.expect(t, r.err == .None && !r.release_old, "destroy is idempotent")
	expect_ok(t, s)
	// Exhaustion is Limit before any mutation.
	r = step(&s, {op = .Prepare})
	for k in 2 ..= 3 {
		r = step(&s, {op = .Encode})
		testing.expect_value(t, r.ticket, u64(k))
		r = step(&s, {op = .Done, ticket = u64(k)})
	}
	before := s
	r = step(&s, {op = .Encode})
	testing.expect_value(t, r.err, lc.Error.Limit)
	testing.expect_value(t, s, before)
	r = step(&s, {op = .Encode, empty = true})
	testing.expect_value(t, r.err, lc.Error.None)
}

@(test)
lifecycle_random_walk_preserves_the_model_invariants :: proc(t: ^testing.T) {
	slots: [2]lc.Slot
	seed: u64 = 12345
	next :: proc(seed: ^u64) -> u64 {
		seed^ = seed^ * 6364136223846793005 + 1442695040888963407
		return seed^ >> 33
	}
	errs := [?]lc.Error{.None, .None, .None, .None, .Bad_Input, .Not_Ready, .Stale, .Limit, .Allocation, .Paths, .Text, .Metal}
	lates := [?]lc.Error{.None, .None, .None, .Metal, .Paths, .Text}
	for _ in 0 ..< 20000 {
		k := int(next(&seed) % 2)
		in_ := lc.Input {
			op      = lc.Op(next(&seed) % 4),
			outcome = errs[next(&seed) % len(errs)],
			late    = lates[next(&seed) % len(lates)],
			empty   = next(&seed) % 4 == 0,
			ticket  = next(&seed) % 6,
		}
		before := slots[k]
		other := slots[1 - k]
		r := lc.step(&slots[k], in_, 5)
		testing.expect(t, lc.slot_consistent(slots[k]), "inconsistent slot")
		testing.expect_value(t, slots[1 - k], other)
		testing.expect(t, slots[k].serial >= before.serial, "serial decreased")
		issued := in_.op == .Encode && r.ticket != 0
		testing.expect_value(t, slots[k].serial, before.serial + (1 if issued else 0))
		if r.err != .None && !issued {testing.expect_value(t, slots[k], before)}
		if before.phase == .Held {
			testing.expect_value(t, slots[k].payload, before.payload)
			testing.expect_value(t, slots[k].released, before.released)
		}
		if r.ticket != 0 {testing.expect_value(t, r.ticket, slots[k].ticket)}
	}
}
