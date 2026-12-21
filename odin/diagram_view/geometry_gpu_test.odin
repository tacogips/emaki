#+build darwin
#+test
package emaki_diagram_view

// Real offscreen Metal readback of shape geometry against literal expectations derived from
// the shape definitions by hand. Every sampled pixel is an interior sample far from any edge.
// A hole under the even-odd fill rule, a cubic circle, a horizontal flip and a quarter turn
// each have one pixel that is red only when the production geometry is right and one that is
// the clear color only then. The scale is 1 and the zoom is 1, so a world point (x, y) lands on
// the pixel floor(x + 3.25), floor(y + 2.5).

import "core:fmt"
import "core:testing"
import dg "../diagram"

@(private = "file")
lit :: proc "contextless" (v: i64) -> dg.Coord {
	return dg.Coord{lit = v}
}

@(private = "file")
cmd :: proc "contextless" (kind: dg.Path_Cmd_Kind, a, b, c, d, e, f: i64) -> dg.Path_Cmd {
	return dg.Path_Cmd{kind = kind, c = {lit(a), lit(b), lit(c), lit(d), lit(e), lit(f)}}
}

// Two squares wound the same way in one path. The inner one is a hole only under even-odd.
@(private = "file")
frame_cmds := [11]dg.Path_Cmd {
	cmd(.Move_To, 0, 0, 0, 0, 0, 0),
	cmd(.Ln_To, 100, 0, 0, 0, 0, 0),
	cmd(.Ln_To, 100, 100, 0, 0, 0, 0),
	cmd(.Ln_To, 0, 100, 0, 0, 0, 0),
	{kind = .Close},
	cmd(.Move_To, 25, 25, 0, 0, 0, 0),
	cmd(.Ln_To, 75, 25, 0, 0, 0, 0),
	cmd(.Ln_To, 75, 75, 0, 0, 0, 0),
	cmd(.Ln_To, 25, 75, 0, 0, 0, 0),
	{kind = .Close},
	{kind = .Close},
}

// A triangle whose apex is the middle of the right edge.
@(private = "file")
tri_cmds := [4]dg.Path_Cmd{cmd(.Move_To, 0, 0, 0, 0, 0, 0), cmd(.Ln_To, 100, 50, 0, 0, 0, 0), cmd(.Ln_To, 0, 100, 0, 0, 0, 0), {kind = .Close}}

// A circle of radius 500 in a 1000 square from four cubic curves (kappa 0.5523).
@(private = "file")
disc_cmds := [6]dg.Path_Cmd {
	cmd(.Move_To, 1000, 500, 0, 0, 0, 0),
	cmd(.Cubic_Bez_To, 1000, 776, 776, 1000, 500, 1000),
	cmd(.Cubic_Bez_To, 224, 1000, 0, 776, 0, 500),
	cmd(.Cubic_Bez_To, 0, 224, 224, 0, 500, 0),
	cmd(.Cubic_Bez_To, 776, 0, 1000, 224, 1000, 500),
	{kind = .Close},
}

@(private = "file")
rect_cmds_geo := [5]dg.Path_Cmd{cmd(.Move_To, 0, 0, 0, 0, 0, 0), cmd(.Ln_To, 100, 0, 0, 0, 0, 0), cmd(.Ln_To, 100, 100, 0, 0, 0, 0), cmd(.Ln_To, 0, 100, 0, 0, 0, 0), {kind = .Close}}

// A triangle whose apex is the middle of the bottom edge.
@(private = "file")
wedge_cmds := [4]dg.Path_Cmd{cmd(.Move_To, 0, 0, 0, 0, 0, 0), cmd(.Ln_To, 100, 0, 0, 0, 0, 0), cmd(.Ln_To, 50, 100, 0, 0, 0, 0), {kind = .Close}}

@(private = "file")
geo_paths := [5]dg.Path_Def {
	{w = i64(100), h = i64(100), fill = .Norm, no_stroke = true, cmds = frame_cmds[:10]},
	{w = i64(100), h = i64(100), fill = .Norm, no_stroke = true, cmds = tri_cmds[:]},
	{w = i64(1000), h = i64(1000), fill = .Norm, no_stroke = true, cmds = disc_cmds[:]},
	{w = i64(100), h = i64(100), fill = .Norm, no_stroke = true, cmds = rect_cmds_geo[:]},
	{w = i64(100), h = i64(100), fill = .Norm, no_stroke = true, cmds = wedge_cmds[:]},
}

@(private = "file")
geo_shapes := [5]dg.Shape_Def {
	{id = "frame", default_size = {40, 40}, path_lst = geo_paths[0:1]},
	{id = "tri", default_size = {40, 20}, path_lst = geo_paths[1:2]},
	{id = "disc", default_size = {40, 40}, path_lst = geo_paths[2:3]},
	{id = "bar", default_size = {40, 20}, path_lst = geo_paths[3:4]},
	{id = "wedge", default_size = {40, 40}, path_lst = geo_paths[4:5]},
}

@(private = "file")
geo_fill := [1]Style_Entry{{id = "e", fields = Style_Fields{fill = "#ff0000"}}}

// Renders one red element and returns the image. The element id is always "e". The scene
// revision keys the cached scene, so each render on one rig takes a new revision from its test.
@(private = "file")
render_one :: proc(t: ^testing.T, rig: ^Rig, el: dg.Element, revision: u64) -> (img: Image, ok: bool) {
	els := [1]dg.Element{el}
	doc := dg.Diagram_Doc {
		elements = els[:],
	}
	cat := dg.Shape_Catalog {
		shapes = geo_shapes[:],
	}
	side := Sidecar_Input {
		elements = geo_fill[:],
	}
	in_ := fixture_input(&doc, &cat, &side, 10000, 1, revision)
	return render_input(t, rig, &in_)
}

@(private = "file")
expect_red :: proc(t: ^testing.T, img: Image, x, y: int, what: string) {
	i := 4 * (y * img.w + x)
	r, g, b := int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])
	testing.expectf(t, r >= 253 && g <= 2 && b <= 2, "%s: pixel (%d,%d) is (%d,%d,%d), want red", what, x, y, r, g, b)
}

@(private = "file")
expect_clear :: proc(t: ^testing.T, img: Image, x, y: int, what: string) {
	i := 4 * (y * img.w + x)
	r, g, b := int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])
	testing.expectf(t, abs(r - 51) <= 1 && abs(g - 102) <= 1 && abs(b - 153) <= 1, "%s: pixel (%d,%d) is (%d,%d,%d), want the clear color", what, x, y, r, g, b)
}

@(test)
even_odd_fill_leaves_a_same_direction_inner_contour_as_a_hole :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// Element 10..50 square. The inner contour covers world 20..40.
	img, ok := render_one(t, &rig, dg.Element{id = "e", shape = "frame", x = 10, y = 10, w = 40, h = 40, z = "1"}, 1)
	if !ok {return}
	expect_red(t, img, 16, 32, "ring between the contours") // world (13, 30)
	expect_red(t, img, 33, 15, "top of the ring") // world (30, 13)
	expect_clear(t, img, 33, 32, "hole at the center") // world (30, 30)
	expect_clear(t, img, 2, 2, "outside the shape")
}

@(test)
cubic_curves_draw_a_circle_not_a_polygon :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// Radius 20 around world (30, 30). The diagonal pixel at world (18.25, 18) is 16.8 away
	// and a diamond through the four axis points would exclude it. The corner is 26 away.
	img, ok := render_one(t, &rig, dg.Element{id = "e", shape = "disc", x = 10, y = 10, w = 40, h = 40, z = "1"}, 1)
	if !ok {return}
	expect_red(t, img, 33, 32, "center")
	expect_red(t, img, 21, 20, "diagonal inside the arc")
	expect_red(t, img, 45, 44, "opposite diagonal inside the arc")
	expect_clear(t, img, 14, 14, "bounding box corner")
	expect_clear(t, img, 52, 44, "bounding box corner on the other side")
}

@(test)
flip_x_mirrors_the_apex_and_rotation_turns_a_bar_upright :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// The apex is at the right edge. Mirrored, the base is on the right and the apex on the
	// left. World (47, 24) is inside only for the mirrored triangle and (13, 24) only for the
	// plain one.
	plain, ok := render_one(t, &rig, dg.Element{id = "e", shape = "tri", x = 10, y = 20, w = 40, h = 20, z = "1"}, 1)
	if !ok {return}
	expect_red(t, plain, 16, 26, "plain base side")
	expect_clear(t, plain, 50, 26, "plain beyond the apex")
	flipped, ok2 := render_one(t, &rig, dg.Element{id = "e", shape = "tri", x = 10, y = 20, w = 40, h = 20, flip_x = true, z = "1"}, 2)
	if !ok2 {return}
	expect_red(t, flipped, 50, 26, "mirrored base side")
	expect_clear(t, flipped, 16, 26, "mirrored beyond the apex")

	// A 40 by 20 bar centered on world (30, 30). A quarter turn makes it 20 wide and 40 tall.
	flat, ok3 := render_one(t, &rig, dg.Element{id = "e", shape = "bar", x = 10, y = 20, w = 40, h = 20, z = "1"}, 3)
	if !ok3 {return}
	expect_red(t, flat, 16, 32, "flat bar left end")
	expect_clear(t, flat, 33, 15, "flat bar above")
	upright, ok4 := render_one(t, &rig, dg.Element{id = "e", shape = "bar", x = 10, y = 20, w = 40, h = 20, rot = 90, z = "1"}, 4)
	if !ok4 {return}
	expect_red(t, upright, 33, 15, "turned bar top end")
	expect_red(t, upright, 33, 49, "turned bar bottom end")
	expect_clear(t, upright, 16, 32, "turned bar left of the center")
}

@(test)
flip_y_moves_the_wedge_apex_to_the_top :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// A 40 square at world 10..50. The apex is at the bottom middle. The left edge runs from the
	// top left corner to the apex, so world (16, 13) is inside the plain wedge and world (16, 47)
	// is outside it. Flipped vertically, the two swap.
	plain, ok := render_one(t, &rig, dg.Element{id = "e", shape = "wedge", x = 10, y = 10, w = 40, h = 40, z = "1"}, 1)
	if !ok {return}
	expect_red(t, plain, 19, 15, "plain top left") // world (16, 13)
	expect_clear(t, plain, 19, 49, "plain bottom left") // world (16, 47)
	flipped, ok2 := render_one(t, &rig, dg.Element{id = "e", shape = "wedge", x = 10, y = 10, w = 40, h = 40, flip_y = true, z = "1"}, 2)
	if !ok2 {return}
	expect_clear(t, flipped, 19, 15, "flipped top left")
	expect_red(t, flipped, 19, 49, "flipped bottom left")
}

@(test)
start_and_open_arrowheads_have_the_expected_footprint :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// A width 4 line from world (10, 30) to (90, 30). The head size is 4 * 4 = 16. The start
	// triangle has its tip at x 10 and its base at x 26 with a half width of 8, so it points
	// away from the line. The end head is open, two strokes from (74, 38) and (74, 22) to the
	// tip (90, 30), and nothing fills the space between them.
	conns := [1]dg.Connector {
		{
			id = "c",
			z = "1",
			from = dg.Free_Endpoint{pt = {10, 30}},
			to = dg.Free_Endpoint{pt = {90, 30}},
			style = dg.Visual_Style{stroke_width = 4.0},
			heads = dg.Arrowheads{start = dg.Arrowhead_Kind.Triangle, end = dg.Arrowhead_Kind.Open},
		},
	}
	doc := dg.Diagram_Doc {
		connectors = conns[:],
	}
	cat := fixture_catalog()
	side := Sidecar_Input{}
	in_ := fixture_input(&doc, &cat, &side, 10000, 1, 1)
	img, ok := render_input(t, &rig, &in_)
	if !ok {return}
	ink :: proc(t: ^testing.T, img: Image, x, y: int, what: string) {
		i := 4 * (y * img.w + x)
		r := int(img.px[i])
		testing.expectf(t, abs(r - 38) <= 6, "%s: pixel (%d,%d) red channel %d, want the connector gray", what, x, y, r)
	}
	// Pixel (floor(x + 3.25), floor(y + 2.5)) holds world (x, y).
	ink(t, img, 25, 35, "start head below the line") // world (22, 33), half width there is 6
	ink(t, img, 25, 29, "start head above the line") // world (22, 27)
	expect_clear(t, img, 23, 39, "below the start head") // world (20, 37), half width there is 5
	expect_clear(t, img, 10, 35, "beyond the start tip") // world (7, 33)
	ink(t, img, 85, 36, "open head lower stroke") // world (82, 34)
	expect_clear(t, img, 79, 35, "inside the open head") // world (76, 33)
}

// ---------------------------------------------------------------------------------------
// Every arrowhead kind at each end alone. Offsets are tabulated by hand from the Rust
// arrowhead_geometry for a width 4 stroke, so the head size is 16 and the stroke half width is 2.
// A sample is (back, side) in world units from the tip. Back runs from the tip toward the line
// and a negative back lies beyond the tip. A side is mirrored to both sides of the shaft. The
// shaft covers side -2 to 2, so every nonzero sample uses side 3 or more. World (x, y) lands on
// pixel (x + 3, y + 2) for whole numbers.
// ---------------------------------------------------------------------------------------

@(private = "file")
Head_Sample :: struct {
	back, side: int,
	ink:        bool,
}

@(private = "file")
tri_samples := [?]Head_Sample{{10, 3, true}, {15, 6, true}, {3, 7, false}, {10, 9, false}, {-4, 4, false}, {19, 3, false}, {21, 6, false}}

@(private = "file")
dot_samples := [?]Head_Sample{{8, 3, true}, {8, 6, true}, {3, 3, true}, {13, 3, true}, {1, 10, false}, {8, 13, false}, {-4, 4, false}, {20, 3, false}}

@(private = "file")
open_samples := [?]Head_Sample{{8, 4, true}, {12, 6, true}, {14, 3, false}, {8, 9, false}, {-5, 4, false}, {20, 5, false}}

@(private = "file")
diamond_samples := [?]Head_Sample{{8, 3, true}, {8, 6, true}, {5, 3, true}, {11, 3, true}, {2, 8, false}, {14, 8, false}, {20, 4, false}, {-5, 4, false}}

@(private = "file")
diamond_open_samples := [?]Head_Sample{{4, 4, true}, {12, 4, true}, {8, 3, false}, {2, 8, false}, {14, 8, false}, {20, 4, false}, {-5, 4, false}}

@(private = "file")
circle_samples := [?]Head_Sample{{8, 8, true}, {8, 7, true}, {3, 5, true}, {8, 3, false}, {8, 13, false}, {-4, 4, false}, {20, 3, false}}

@(private = "file")
bar_samples := [?]Head_Sample{{0, 5, true}, {0, 6, true}, {1, 5, true}, {8, 5, false}, {-6, 5, false}, {0, 12, false}}

@(private = "file")
crow_samples := [?]Head_Sample{{8, 4, true}, {12, 6, true}, {14, 3, false}, {8, 9, false}, {-5, 4, false}, {20, 5, false}}

@(private = "file")
Head_Case :: struct {
	kind:    dg.Arrowhead_Kind,
	samples: []Head_Sample,
}

@(private = "file")
head_cases := [?]Head_Case {
	{.Arrow, tri_samples[:]},
	{.Triangle, tri_samples[:]},
	{.Dot, dot_samples[:]},
	{.Open, open_samples[:]},
	{.Diamond, diamond_samples[:]},
	{.Diamond_Open, diamond_open_samples[:]},
	{.Circle, circle_samples[:]},
	{.Bar, bar_samples[:]},
	{.Crow_Foot, crow_samples[:]},
}

// On 2, off 14, on 48, off 14 then repeating gives a gap from back 2 to 16 at both tips of the
// 80 unit line, with a 2 unit dash right at each tip.
@(private = "file")
gap_dash := [4]f64{2, 14, 48, 14}

@(private = "file")
head_ink :: proc(t: ^testing.T, img: Image, wx, wy: int, what: string) {
	px, py := wx + 3, wy + 2
	if !testing.expectf(t, px >= 0 && py >= 0 && px < img.w && py < img.h, "%s: pixel (%d,%d) is outside the image", what, px, py) {return}
	r := int(img.px[4 * (py * img.w + px)])
	testing.expectf(t, abs(r - 38) <= 6, "%s: pixel (%d,%d) red channel %d, want the connector gray", what, px, py, r)
}

@(private = "file")
head_clear :: proc(t: ^testing.T, img: Image, wx, wy: int, what: string) {
	px, py := wx + 3, wy + 2
	if !testing.expectf(t, px >= 0 && py >= 0 && px < img.w && py < img.h, "%s: pixel (%d,%d) is outside the image", what, px, py) {return}
	expect_clear(t, img, px, py, what)
}

// Checks the samples around the tip at world x 10 (start) or 90 (end) on both sides of the
// shaft. With `as_absent` every sample must be clear.
@(private = "file")
check_samples :: proc(t: ^testing.T, img: Image, samples: []Head_Sample, at_start: bool, as_absent: bool, name: string) {
	for s in samples {
		wx := 10 + s.back if at_start else 90 - s.back
		for sign in ([2]int{1, -1}) {
			wy := 30 + sign * s.side
			what := fmt.tprintf("%s %s back %d side %d", name, "start" if at_start else "end", s.back, sign * s.side)
			if s.ink && !as_absent {
				head_ink(t, img, wx, wy, what)
			} else {
				head_clear(t, img, wx, wy, what)
			}
		}
	}
}

@(private = "file")
render_heads :: proc(t: ^testing.T, rig: ^Rig, start, end: Maybe(dg.Arrowhead_Kind), dashed: bool, revision: u64) -> (Image, bool) {
	conns := [1]dg.Connector {
		{
			id = "c",
			z = "1",
			from = dg.Free_Endpoint{pt = {10, 30}},
			to = dg.Free_Endpoint{pt = {90, 30}},
			style = dg.Visual_Style{stroke_width = 4.0},
			heads = dg.Arrowheads{start = start, end = end},
		},
	}
	doc := dg.Diagram_Doc {
		connectors = conns[:],
	}
	cat := fixture_catalog()
	entries := [1]Style_Entry{{id = "c", fields = Style_Fields{dash_array = gap_dash[:]}}}
	side := Sidecar_Input{}
	if dashed {side.connectors = entries[:]}
	in_ := fixture_input(&doc, &cat, &side, 10000, 1, revision)
	return render_input(t, rig, &in_)
}

@(test)
each_arrowhead_kind_has_its_footprint_at_the_start_and_at_the_end_alone :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	rev := u64(0)
	for hc in head_cases {
		name := fmt.tprintf("%v", hc.kind)
		rev += 1
		at_start, ok := render_heads(t, &rig, hc.kind, nil, false, rev)
		if !ok {return}
		check_samples(t, at_start, hc.samples, true, false, name)
		check_samples(t, at_start, hc.samples, false, true, fmt.tprintf("%s opposite end", name))
		rev += 1
		at_end, ok2 := render_heads(t, &rig, nil, hc.kind, false, rev)
		if !ok2 {return}
		check_samples(t, at_end, hc.samples, false, false, name)
		check_samples(t, at_end, hc.samples, true, true, fmt.tprintf("%s opposite start", name))
	}
}

@(test)
absent_and_none_arrowheads_paint_nothing_beside_the_shaft :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	none := dg.Arrowhead_Kind.None
	starts := [3]Maybe(dg.Arrowhead_Kind){nil, none, none}
	ends := [3]Maybe(dg.Arrowhead_Kind){nil, none, nil}
	for i in 0 ..< 3 {
		img, ok := render_heads(t, &rig, starts[i], ends[i], false, u64(i + 1))
		if !ok {return}
		head_ink(t, img, 50, 30, "shaft midpoint")
		check_samples(t, img, tri_samples[:], true, true, "absent")
		check_samples(t, img, tri_samples[:], false, true, "absent")
		check_samples(t, img, bar_samples[:], true, true, "absent")
		check_samples(t, img, bar_samples[:], false, true, "absent")
	}
}

@(test)
crow_foot_stem_shows_in_a_shaft_gap_where_open_has_none :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// The gap runs from back 2 to 16 at both tips. The crow foot stem runs along the shaft from
	// the tip to back 16, so it fills the gap and an open head leaves it clear.
	crow := dg.Arrowhead_Kind.Crow_Foot
	open := dg.Arrowhead_Kind.Open
	crow_end, ok := render_heads(t, &rig, nil, crow, true, 1)
	if !ok {return}
	head_ink(t, crow_end, 90 - 8, 30, "crow foot stem in the end gap")
	head_ink(t, crow_end, 90 - 12, 30, "crow foot stem near the base")
	head_clear(t, crow_end, 10 + 8, 30, "no stem in the start gap")
	open_end, ok2 := render_heads(t, &rig, nil, open, true, 2)
	if !ok2 {return}
	head_clear(t, open_end, 90 - 8, 30, "open head leaves the end gap clear")
	head_ink(t, open_end, 90 - 8, 34, "open head stroke")
	crow_start, ok3 := render_heads(t, &rig, crow, nil, true, 3)
	if !ok3 {return}
	head_ink(t, crow_start, 10 + 8, 30, "crow foot stem in the start gap")
	head_clear(t, crow_start, 90 - 8, 30, "no stem in the end gap")
	open_start, ok4 := render_heads(t, &rig, open, nil, true, 4)
	if !ok4 {return}
	head_clear(t, open_start, 10 + 8, 30, "open head leaves the start gap clear")
}

// ---- adjust diamonds ------------------------------------------------------------------------------
//
// One adjustable shape whose only handle sits at the center of its box, 20 world units from every
// resize square. Element "e" covers world 10..50 and element "f" covers 52..92 (both 40 square),
// so the centers are the pixels (33, 32) and (75, 32). The diamond has a radius of 5 points: its
// center and the point (35, 32) are orange, the point (37, 36) lies inside the 5 point square but
// outside the diamond and keeps the red fill. Orange is hsl(0.1, 0.9, 0.5), which is (242, 150, 13).

@(private = "file")
adj_handles := [1]dg.Adjust_Handle{dg.Xy_Handle{x = lit(2000), y = lit(2000)}}

@(private = "file")
adj_shapes := [1]dg.Shape_Def{{id = "adj", default_size = {40, 40}, ah_lst = adj_handles[:], path_lst = geo_paths[3:4]}}

@(private = "file")
adj_fill := [2]Style_Entry{{id = "e", fields = Style_Fields{fill = "#ff0000"}}, {id = "f", fields = Style_Fields{fill = "#ff0000"}}}

@(private = "file")
render_selected :: proc(t: ^testing.T, rig: ^Rig, selected: []string, overlay_rev: u64) -> (img: Image, ok: bool) {
	els := [2]dg.Element{{id = "e", shape = "adj", x = 10, y = 10, w = 40, h = 40, z = "1"}, {id = "f", shape = "adj", x = 52, y = 10, w = 40, h = 40, z = "2"}}
	doc := dg.Diagram_Doc {
		elements = els[:],
	}
	cat := dg.Shape_Catalog {
		shapes = adj_shapes[:],
	}
	side := Sidecar_Input {
		elements = adj_fill[:],
	}
	in_ := fixture_input(&doc, &cat, &side, 10000, 1, 1)
	ov := Overlay {
		selected_ids = selected,
	}
	in_.overlay = &ov
	in_.overlay_revision = overlay_rev
	return render_input(t, rig, &in_)
}

@(private = "file")
expect_orange :: proc(t: ^testing.T, img: Image, x, y: int, what: string) {
	i := 4 * (y * img.w + x)
	r, g, b := int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])
	testing.expectf(t, abs(r - 242) <= 3 && abs(g - 150) <= 3 && abs(b - 13) <= 3, "%s: pixel (%d,%d) is (%d,%d,%d), want orange", what, x, y, r, g, b)
}

@(test)
single_selection_paints_the_diamond_handle_and_other_selections_do_not :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	one := [1]string{"e"}
	img, ok := render_selected(t, &rig, one[:], 1)
	if !ok {return}
	expect_orange(t, img, 33, 32, "diamond center")
	expect_orange(t, img, 35, 32, "diamond arm")
	expect_orange(t, img, 34, 33, "diamond inside the slope")
	expect_red(t, img, 37, 36, "corner of the 5 point square lies outside the diamond")
	expect_red(t, img, 40, 32, "beyond the right tip")
	expect_red(t, img, 75, 32, "the unselected element has no diamond")

	none := [0]string{}
	img, ok = render_selected(t, &rig, none[:], 2)
	if !ok {return}
	expect_red(t, img, 33, 32, "unselected center")
	expect_red(t, img, 75, 32, "unselected center of the other element")

	both := [2]string{"e", "f"}
	img, ok = render_selected(t, &rig, both[:], 3)
	if !ok {return}
	expect_red(t, img, 33, 32, "multi selection paints no diamond")
	expect_red(t, img, 75, 32, "multi selection paints no diamond on the other element")

	other := [1]string{"f"}
	img, ok = render_selected(t, &rig, other[:], 4)
	if !ok {return}
	expect_orange(t, img, 75, 32, "the selected element's diamond follows the selection")
	expect_red(t, img, 33, 32, "the deselected element loses it")
}
