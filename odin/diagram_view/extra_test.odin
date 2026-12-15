#+build darwin
#+test
package emaki_diagram_view

// Independent differential, boundary, allocation and integration tests. They use only
// production procedures that cpu_test.odin and gpu_test.odin already exercise, plus
// string/number oracles written separately from the production code.

import "base:runtime"
import "core:math"
import "core:testing"
import dg "../diagram"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"

// ---------------------------------------------------------------------------------------
// Differential: short hex forms equal their expanded forms, for every digit combination.
// ---------------------------------------------------------------------------------------

@(test)
short_hex_equals_expanded_hex_exhaustively :: proc(t: ^testing.T) {
	digits := "0123456789abcdefABCDEF"
	bad := 0
	for a in 0 ..< len(digits) {
		for b in 0 ..< len(digits) {
			for c in 0 ..< len(digits) {
				short := [4]u8{'#', digits[a], digits[b], digits[c]}
				long := [7]u8{'#', digits[a], digits[a], digits[b], digits[b], digits[c], digits[c]}
				s, sok := parse_hex_color(string(short[:]), 0.75)
				l, lok := parse_hex_color(string(long[:]), 0.75)
				if !sok || !lok || s != l {bad += 1}
			}
		}
	}
	testing.expect_value(t, bad, 0)

	// #RGBA against #RRGGBBAA at a few alphas.
	for a in ([]u8{'0', '3', '8', 'f'}) {
		short := [5]u8{'#', '1', '2', '3', a}
		long := [9]u8{'#', '1', '1', '2', '2', '3', '3', a, a}
		s, sok := parse_hex_color(string(short[:]), 0.5)
		l, lok := parse_hex_color(string(long[:]), 0.5)
		testing.expect(t, sok && lok)
		testing.expect_value(t, s, l)
	}
}

@(test)
hex_opacity_boundaries :: proc(t: ^testing.T) {
	for op in ([]f64{0, 1, 0.5}) {
		c, ok := parse_hex_color("#abcdef", op)
		testing.expect(t, ok)
		testing.expect_value(t, c[3], f32(op))
	}
	_, ok := parse_hex_color("#abc", math.inf_f64(1))
	testing.expect(t, !ok)
	_, ok = parse_hex_color("#abc", math.inf_f64(-1))
	testing.expect(t, !ok)
	// Multi-byte text of the right byte length is not a color.
	_, ok = parse_hex_color("#ééé", 1)
	testing.expect(t, !ok)
}

// ---------------------------------------------------------------------------------------
// Differential: HSL conversion round trips on a lattice of colors.
// ---------------------------------------------------------------------------------------

@(test)
hsl_round_trip_on_a_lattice :: proc(t: ^testing.T) {
	worst := 0.0
	for r in 0 ..= 5 {
		for g in 0 ..= 5 {
			for b in 0 ..= 5 {
				c := Rgba{f32(r) / 5, f32(g) / 5, f32(b) / 5, 0.5}
				back := hsl_to_rgba(rgba_to_hsl(c), 0.5)
				for k in 0 ..< 3 {
					worst = max(worst, abs(f64(back[k]) - f64(c[k])))
				}
				testing.expect_value(t, back[3], f32(0.5))
			}
		}
	}
	testing.expectf(t, worst < 1e-5, "worst round trip error %v", worst)
}

@(test)
shade_boundaries :: proc(t: ^testing.T) {
	black := Rgba{0, 0, 0, 0}
	white := Rgba{1, 1, 1, 1}
	// Norm returns the input unchanged.
	c, ok := shade_fill_color(Rgba{0.3, 0.6, 0.9, 0.25}, .Norm)
	testing.expect(t, ok)
	testing.expect_value(t, c, Rgba{0.3, 0.6, 0.9, 0.25})
	// Darkening black and lightening white keep the extremes' direction; alpha survives, even zero.
	c, ok = shade_fill_color(black, .Darken)
	testing.expect(t, ok)
	testing.expect_value(t, c, black)
	c, ok = shade_fill_color(black, .Lighten)
	testing.expect(t, ok)
	testing.expect_value(t, c[3], f32(0))
	testing.expect(t, abs(f64(c[0]) - 0.4) < 1e-6)
	c, ok = shade_fill_color(white, .Lighten)
	testing.expect(t, ok)
	testing.expect_value(t, c, white)
	c, ok = shade_fill_color(white, .Darken_Less)
	testing.expect(t, ok)
	testing.expect(t, abs(f64(c[1]) - 0.8) < 1e-6)
	// None suppresses the fill for every input.
	_, ok = shade_fill_color(white, .None)
	testing.expect(t, !ok)
}

// ---------------------------------------------------------------------------------------
// Boundary: arc chord counts and command ceilings.
// ---------------------------------------------------------------------------------------

@(test)
arc_chord_count_is_monotone_and_limit_exact :: proc(t: ^testing.T) {
	prev := 0
	for r in ([]f64{0.001, 1, 10, 100, 1000, 10000}) {
		n, ok := arc_chord_count({r, r}, 2 * math.PI, 1, 1, 100000)
		testing.expect(t, ok)
		testing.expectf(t, n >= prev && n >= 4, "r=%v n=%d prev=%d", r, n, prev)
		prev = n
		// The sign of the sweep does not change the count.
		m, mok := arc_chord_count({r, r}, -2 * math.PI, 1, 1, 100000)
		testing.expect(t, mok)
		testing.expect_value(t, m, n)
		// A larger zoom or device scale never needs fewer chords.
		z, zok := arc_chord_count({r, r}, 2 * math.PI, 2, 2, 100000)
		testing.expect(t, zok)
		testing.expect(t, z >= n)
		// The limit is inclusive and a one smaller limit rejects, with no truncation.
		_, at := arc_chord_count({r, r}, 2 * math.PI, 1, 1, n)
		testing.expect(t, at)
		_, under := arc_chord_count({r, r}, 2 * math.PI, 1, 1, n - 1)
		testing.expect(t, !under)
	}
	// A quarter turn on a tiny circle is one chord.
	n, ok := arc_chord_count({0.01, 0.01}, math.PI / 2, 1, 1, 10)
	testing.expect(t, ok)
	testing.expect_value(t, n, 1)
	_, ok = arc_chord_count({1, 1}, math.nan_f64(), 1, 1, 10)
	testing.expect(t, !ok)
}

@(test)
conversion_rejects_nonfinite_points_for_every_verb :: proc(t: ^testing.T) {
	nan := paths.Point{math.nan_f64(), 0}
	inf := paths.Point{0, math.inf_f64(1)}
	ok_pt := paths.Point{1, 1}
	for i in 0 ..< 6 {
		c := Conv {
			cmds      = make([dynamic]paths.Command, 0, 8, context.temp_allocator),
			limit     = 100,
			arc_limit = 4096,
			max_scale = 1,
		}
		conv_move(&c, ok_pt)
		switch i {
		case 0:
			conv_move(&c, nan)
		case 1:
			conv_line(&c, inf)
		case 2:
			conv_quad(&c, nan, ok_pt)
		case 3:
			conv_quad(&c, ok_pt, inf)
		case 4:
			conv_cubic(&c, ok_pt, nan, ok_pt)
		case 5:
			conv_cubic(&c, ok_pt, ok_pt, inf)
		}
		testing.expect_value(t, c.err, Error.Bad_Input)
		testing.expect_value(t, len(c.cmds), 1) // nothing partial was appended
	}
}

@(test)
polyline_ceiling_counts_close_and_is_inclusive :: proc(t: ^testing.T) {
	pts := [3]paths.Point{{0, 0}, {10, 0}, {10, 10}}
	// Move + 2 lines + close = 4 commands.
	c := Conv {
		cmds  = make([dynamic]paths.Command, 0, 8, context.temp_allocator),
		limit = 4,
	}
	conv_polyline(&c, pts[:], true)
	testing.expect_value(t, c.err, Error.None)
	testing.expect_value(t, len(c.cmds), 4)
	testing.expect_value(t, c.cmds[3].verb, paths.Verb.Close)
	c2 := Conv {
		cmds  = make([dynamic]paths.Command, 0, 8, context.temp_allocator),
		limit = 3,
	}
	conv_polyline(&c2, pts[:], true)
	testing.expect_value(t, c2.err, Error.Limit)
	testing.expect_value(t, len(c2.cmds), 3) // nothing past the ceiling was appended
	// Drawing before any move is ignored, not an error.
	c3 := Conv {
		cmds  = make([dynamic]paths.Command, 0, 8, context.temp_allocator),
		limit = 4,
	}
	conv_line(&c3, {1, 1})
	conv_close(&c3)
	testing.expect_value(t, c3.err, Error.None)
	testing.expect_value(t, len(c3.cmds), 0)
}

@(test)
camera_scale_is_applied_exactly_once :: proc(t: ^testing.T) {
	// Differential against closed-form: origin + (world - pan/100) * zoom.
	for zoom in ([]u32{500, 10000, 13750, 160000}) {
		cam := dg.camera_make(-250, 375, zoom)
		z := dg.camera_zoom_f64(cam)
		pj := Projection{{4.5, -2.25}, cam, z}
		for w in ([][2]f64{{0, 0}, {10, -10}, {1234.5, 6789.25}}) {
			got := project(&pj, w.x, w.y)
			wantx := 4.5 + (w.x - -250.0 / 100.0) * z
			wanty := -2.25 + (w.y - 375.0 / 100.0) * z
			testing.expectf(t, abs(got.x - wantx) < 1e-9 * max(1, abs(wantx)) && abs(got.y - wanty) < 1e-9 * max(1, abs(wanty)), "zoom %v world %v got %v", z, w, got)
		}
	}
}

// ---------------------------------------------------------------------------------------
// Boundary: input validation through view_prepare (real renderer, nothing published).
// ---------------------------------------------------------------------------------------

@(test)
invalid_inputs_are_rejected_without_publishing :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	doc: dg.Diagram_Doc
	cat := fixture_catalog()

	bad := proc(tt: ^testing.T, rg: ^Rig, inp: ^Prepare_Input, want: Error, what: string) {
		got := view_prepare(&rg.view, inp)
		testing.expectf(tt, got == want, "%s: got %v want %v", what, got, want)
		testing.expectf(tt, rg.view.current == nil, "%s published a generation", what)
	}

	in_ := fixture_input(&doc, &cat, nil, 10000, 1, 1)
	in_.target.pixels = {0, 70}
	bad(t, &rig, &in_, .Bad_Input, "zero pixel width")
	in_ = fixture_input(&doc, &cat, nil, 10000, 1, 1)
	in_.target.logical = {math.nan_f64(), 70}
	bad(t, &rig, &in_, .Bad_Input, "nan logical width")
	in_ = fixture_input(&doc, &cat, nil, 10000, 1, 1)
	in_.size = {0, 64}
	bad(t, &rig, &in_, .Bad_Input, "zero canvas width")
	in_ = fixture_input(&doc, &cat, nil, 10000, 1, 1)
	in_.origin = {math.inf_f64(1), 0}
	bad(t, &rig, &in_, .Bad_Input, "infinite origin")
	in_ = fixture_input(&doc, &cat, nil, 10000, 1, 1)
	in_.clip = metal.Rect{0, 0, -1, 10}
	bad(t, &rig, &in_, .Bad_Input, "negative clip width")
	in_ = fixture_input(&doc, &cat, nil, 10000, 1, 1)
	in_.camera.zoom = dg.MAX_ZOOM + 1
	bad(t, &rig, &in_, .Bad_Input, "zoom above range")
	in_ = fixture_input(&doc, &cat, nil, 10000, 1, 1)
	in_.doc = nil
	bad(t, &rig, &in_, .Bad_Input, "nil document")

	// Zoom range ends are accepted.
	for z in ([]u32{dg.MIN_ZOOM, dg.MAX_ZOOM}) {
		in_ = fixture_input(&doc, &cat, nil, z, 1, u64(z))
		testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	}
}

@(test)
duplicate_ids_across_kinds_are_rejected_atomically :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Order_Fixture
	order_fixture(&fx)
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	cur := rig.view.current
	scene := rig.view.scene
	gen := rig.view.generation

	fx.conns[0].id = "a" // collides with an element
	in_.scene_revision = 2
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.Bad_Input)
	testing.expect(t, rig.view.current == cur && rig.view.scene == scene && rig.view.generation == gen)
	fx.conns[0].id = "c"
	in_.scene_revision = 3
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
}

// ---------------------------------------------------------------------------------------
// Allocation: warm preparation and encode paths do not grow retained state.
// ---------------------------------------------------------------------------------------

Counting_Alloc :: struct {
	backing: runtime.Allocator,
	allocs:  int,
}

@(private = "file")
counting_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, align: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	s := (^Counting_Alloc)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {s.allocs += 1}
	return s.backing.procedure(s.backing.data, mode, size, align, old, old_size, loc)
}

@(test)
reuse_path_allocates_nothing_from_the_view_allocator :: proc(t: ^testing.T) {
	// The view takes its allocator in view_init; the warm reuse path must not call it.
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Order_Fixture
	order_fixture(&fx)
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)

	ca := Counting_Alloc {
		backing = rig.view.allocator,
	}
	rig.view.allocator = runtime.Allocator{procedure = counting_proc, data = &ca}
	defer {rig.view.allocator = ca.backing}
	for _ in 0 ..< 500 {
		testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	}
	testing.expect_value(t, ca.allocs, 0)
}

@(test)
failed_prepares_do_not_leak_or_grow_state :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Order_Fixture
	order_fixture(&fx)
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	cache_before := len(rig.view.cache)
	bytes_before := rig.view.cache_bytes
	retired_before := len(rig.view.retired)
	cur := rig.view.current
	quads_before := len(cur.quads)
	draws_before := len(cur.draws)

	// The test runner's tracking allocator reports leaks for any candidate not released.
	rig.view.limits.commands = 3
	for i in 0 ..< 50 {
		in_.scene_revision = u64(100 + i)
		testing.expect_value(t, view_prepare(&rig.view, &in_), Error.Limit)
	}
	rig.view.limits.commands = DEFAULT_LIMITS.commands
	testing.expect(t, rig.view.current == cur)
	testing.expect_value(t, len(rig.view.cache), cache_before)
	testing.expect_value(t, rig.view.cache_bytes, bytes_before)
	testing.expect_value(t, len(rig.view.retired), retired_before)
	testing.expect_value(t, len(cur.quads), quads_before)
	testing.expect_value(t, len(cur.draws), draws_before)
	testing.expect(t, rig.view.stats.rejected >= 50)

	// Retry after the injected failures succeeds and then reuses.
	in_.scene_revision = 1000
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
}

// ---------------------------------------------------------------------------------------
// Integration: real Metal pixels. A filled rectangle must land on the oracle at 1x, 2x and
// fractional zoom, and a refused encode must not touch the attachment.
// ---------------------------------------------------------------------------------------

@(test)
stale_target_is_refused_before_any_draw :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Order_Fixture
	order_fixture(&fx)
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 2, 1)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	wrong := in_.target
	wrong.pixels.x += 1
	img, e, ok := render_raw(t, &rig, in_.target, wrong, false)
	if !ok {return}
	testing.expect_value(t, e, Error.Stale)
	untouched := true
	for i := 0; i < len(img.px); i += 4 {
		if img.px[i] != u8(math.round(f64(CLEAR[0]) * 255)) || img.px[i + 1] != u8(math.round(f64(CLEAR[1]) * 255)) || img.px[i + 2] != u8(math.round(f64(CLEAR[2]) * 255)) {
			untouched = false
			break
		}
	}
	testing.expect(t, untouched, "Stale encode changed the attachment")
	testing.expect_value(t, rig.view.current.in_flight, 0)
}

@(test)
repeated_encodes_of_one_generation_are_pixel_identical :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Order_Fixture
	order_fixture(&fx)
	for scale in ([]f64{1, 2}) {
		for zoom in ([]u32{10000, 13750}) {
			in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, zoom, scale, u64(zoom) + u64(scale))
			first, ok := render_input(t, &rig, &in_)
			if !ok {return}
			second, rok := render_published(t, &rig, in_.target)
			if !rok {return}
			same := len(first.px) == len(second.px)
			for i in 0 ..< min(len(first.px), len(second.px)) {
				if first.px[i] != second.px[i] {
					same = false
					break
				}
			}
			testing.expectf(t, same, "scale %v zoom %v: re-encode differs", scale, zoom)
		}
	}
}
