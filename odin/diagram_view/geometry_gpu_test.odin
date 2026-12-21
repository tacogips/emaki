#+build darwin
#+test
package emaki_diagram_view

// Real offscreen Metal readback of shape geometry against literal expectations derived from
// the shape definitions by hand. Every sampled pixel is an interior sample far from any edge.
// A hole under the even-odd fill rule, a cubic circle, a horizontal flip and a quarter turn
// each have one pixel that is red only when the production geometry is right and one that is
// the clear color only then. The scale is 1 and the zoom is 1, so a world point (x, y) lands on
// the pixel floor(x + 3.25), floor(y + 2.5).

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
