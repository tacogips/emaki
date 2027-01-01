#+build darwin
#+test
package emaki_diagram_view

// Paint order, fill rules, dash phase, occlusion, selection handles, labels and frame
// composition of the Rust `paint_diagram` pass. Expected sequences, boxes, dash tables and
// pixels are written out by hand from the Rust render.rs and the fixture geometry. The only
// borrowed oracle is `oracle_label`, which places a Gekko bitmap independently of the view.
// Unless noted the scale and zoom are 1, so world (x, y) is logical (x + 3.25, y + 2.5).

import "core:math"
import "core:testing"
import dg "../diagram"
import paths "../../vendor/gekko/paths"

@(private = "file")
lit :: proc "contextless" (v: i64) -> dg.Coord {
	return dg.Coord{lit = v}
}

@(private = "file")
cmd :: proc "contextless" (kind: dg.Path_Cmd_Kind, x, y: i64) -> dg.Path_Cmd {
	return dg.Path_Cmd{kind = kind, c = {lit(x), lit(y), {}, {}, {}, {}}}
}

@(private = "file")
outer_cmds := [5]dg.Path_Cmd{cmd(.Move_To, 0, 0), cmd(.Ln_To, 100, 0), cmd(.Ln_To, 100, 100), cmd(.Ln_To, 0, 100), {kind = .Close}}

@(private = "file")
inner_cmds := [5]dg.Path_Cmd{cmd(.Move_To, 25, 25), cmd(.Ln_To, 75, 25), cmd(.Ln_To, 75, 75), cmd(.Ln_To, 25, 75), {kind = .Close}}

// Two filled and stroked paths, so fill and stroke of one path and the path order are visible.
@(private = "file")
two_paths := [2]dg.Path_Def {
	{w = i64(100), h = i64(100), fill = .Norm, cmds = outer_cmds[:]},
	{w = i64(100), h = i64(100), fill = .Darken, cmds = inner_cmds[:]},
}

@(private = "file")
box_paths := [1]dg.Path_Def{{w = i64(100), h = i64(100), fill = .Norm, no_stroke = true, cmds = outer_cmds[:]}}

@(private = "file")
two_ports := [1]dg.Port_Def{{id = "n", x = {is_var = true, name = "hc"}, y = {lit = 0}}}

// The handle sits at local (20, 15), the center of the 40 by 30 box.
@(private = "file")
two_handles := [1]dg.Adjust_Handle{dg.Xy_Handle{x = lit(2000), y = lit(1500)}}

@(private = "file")
order_shapes := [3]dg.Shape_Def {
	{
		id = "two",
		default_size = {40, 30},
		text_rect = dg.Text_Rect_Def{l = {lit = 0}, t = {lit = 0}, r = {is_var = true, name = "r"}, b = {is_var = true, name = "b"}},
		ports = two_ports[:],
		ah_lst = two_handles[:],
		path_lst = two_paths[:],
	},
	{id = "preview", default_size = {40, 20}, path_lst = two_paths[0:1]},
	{id = "plain", default_size = {40, 20}, path_lst = box_paths[:]},
}

// ---- command boundary ---------------------------------------------------------------------

@(private = "file")
Want :: struct {
	kind:  Op_Kind,
	color: Rgba, // unused for sprites
	rule:  paths.Fill_Rule, // paths only
	box:   [4]f64, // quads: exact bounds. paths: pixel box. sprites: {center x, center y, min width, max width}
	what:  string,
}

@(private = "file")
Got :: struct {
	kind:  Op_Kind,
	color: Rgba,
	rule:  paths.Fill_Rule,
	box:   [4]f64,
}

// Expands the tagged spans back into the exact operation sequence.
@(private = "file")
expand :: proc(f: ^Frame) -> []Got {
	out := make([dynamic]Got, context.temp_allocator)
	for sp in f.spans {
		for i in sp.first ..< sp.first + sp.count {
			switch sp.kind {
			case .Quads:
				q := f.quads[i]
				append(&out, Got{kind = .Quads, color = q.rgba, box = {q.bounds.x, q.bounds.y, q.bounds.width, q.bounds.height}})
			case .Paths:
				d := f.draws[i]
				b := d.prepared.box
				append(&out, Got{kind = .Paths, color = d.color, rule = d.prepared.rule, box = {f64(b[0]), f64(b[1]), f64(b[2]), f64(b[3])}})
			case .Sprites:
				s := f.sprites[i].scissor
				append(&out, Got{kind = .Sprites, box = {f64(s[0]), f64(s[1]), f64(s[2]), f64(s[3])}})
			}
		}
	}
	return out[:]
}

@(private = "file")
same_color :: proc(a, b: Rgba) -> bool {
	for k in 0 ..< 4 {
		if abs(a[k] - b[k]) > 0.005 {return false}
	}
	return true
}

@(test)
frame_operations_follow_the_rust_paint_pass_one_by_one :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)

	els := [2]dg.Element {
		{id = "e", shape = "two", x = 20, y = 40, w = 40, h = 30, z = "1"},
		{id = "m", shape = "nope", x = 100, y = 100, w = 60, h = 30, z = "3"},
	}
	conns := [1]dg.Connector {
		{
			id = "c",
			z = "2",
			from = dg.Free_Endpoint{pt = {90, 60}},
			to = dg.Free_Endpoint{pt = {170, 60}},
			style = dg.Visual_Style{stroke_width = 2.0},
			heads = dg.Arrowheads{start = dg.Arrowhead_Kind.Triangle, end = dg.Arrowhead_Kind.Triangle},
		},
	}
	doc := dg.Diagram_Doc{elements = els[:], connectors = conns[:]}
	cat := dg.Shape_Catalog{shapes = order_shapes[:]}
	element_styles := [1]Style_Entry{{id = "e", fields = Style_Fields{fill = "#ff0000", stroke = "#00ff00"}}}
	connector_styles := [1]Style_Entry{{id = "c", fields = Style_Fields{stroke = "#00ffff"}}}
	element_labels := [2]Label_Entry{{id = "e", slot = "main", text = "L"}, {id = "m", slot = "main", text = "I"}}
	connector_labels := [1]Label_Entry{{id = "c", text = "C"}}
	side := Sidecar_Input {
		elements = element_styles[:],
		connectors = connector_styles[:],
		element_labels = element_labels[:],
		connector_labels = connector_labels[:],
	}
	selected := [1]string{"e"}
	previews := [1]Preview_Element{{id = "p", element = dg.Element{id = "p", shape = "preview", x = 20, y = 100, w = 40, h = 20, z = "0"}}}
	ov := Overlay {
		selected_ids      = selected[:],
		show_ports_for    = "e",
		marquee_world     = dg.World_Rect{80, 130, 120, 150},
		preview_elements  = previews[:],
		preview_connector = Preview_Connector{from = {130, 140}, to = {170, 155}, routing = .Orthogonal},
	}
	in_ := fixture_input(&doc, &cat, &side, 10000, 1, 1)
	in_.size = {196, 164}
	in_.clip = {0, 0, 200, 170}
	in_.target = paths.Target{logical = {200, 170}, pixels = {200, 170}}
	in_.overlay = &ov
	in_.overlay_revision = 1
	if !testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None) {return}

	red := Rgba{1, 0, 0, 1}
	dark_red := Rgba{0.6, 0, 0, 1}
	green := Rgba{0, 1, 0, 1}
	cyan := Rgba{0, 1, 1, 1}
	gray := Rgba{0.15, 0.15, 0.15, 1}
	blue := Rgba{0.1, 0.42, 0.9, 1}
	orange := Rgba{0.95, 0.59, 0.05, 1}
	square :: proc(cx, cy: f64, color: Rgba, what: string) -> Want {
		return Want{kind = .Quads, color = color, box = {cx - 4.5, cy - 4.5, 9, 9}, what = what}
	}
	want := [?]Want {
		// Element e: each path fills then strokes, then label, outline, diamond, squares, ports.
		{.Paths, red, .Even_Odd, {23.25, 42.5, 63.25, 72.5}, "e path 0 fill"},
		{.Paths, green, .Nonzero, {23.25, 42.5, 63.25, 72.5}, "e path 0 stroke"},
		{.Paths, dark_red, .Even_Odd, {33.25, 50, 53.25, 65}, "e path 1 fill"},
		{.Paths, green, .Nonzero, {33.25, 50, 53.25, 65}, "e path 1 stroke"},
		{.Sprites, {}, .Even_Odd, {43.25, 57.5, 1, 40}, "e label"},
		{.Paths, blue, .Nonzero, {23.25, 42.5, 63.25, 72.5}, "selection outline"},
		{.Paths, orange, .Nonzero, {38.25, 52.5, 48.25, 62.5}, "adjust diamond"},
		square(23.25, 42.5, blue, "nw"),
		square(43.25, 42.5, blue, "n"),
		square(63.25, 42.5, blue, "ne"),
		square(63.25, 57.5, blue, "e"),
		square(63.25, 72.5, blue, "se"),
		square(43.25, 72.5, blue, "s"),
		square(23.25, 72.5, blue, "sw"),
		square(23.25, 57.5, blue, "w"),
		square(43.25, 18.5, blue, "rotate"),
		{.Paths, blue, .Nonzero, {37.25, 36.5, 49.25, 48.5}, "port ring"},
		// Connector: the shaft on both sides of the label, label, start head, end head. The Rust
		// program drew one shaft through the label. The gap is the 14 point C, about 10 wide,
		// with 3 points of room on each side, around x 133.25.
		{.Paths, cyan, .Nonzero, {93.25, 61.5, 125.25, 63.5}, "shaft before the label"},
		{.Paths, cyan, .Nonzero, {141.25, 61.5, 173.25, 63.5}, "shaft after the label"},
		{.Sprites, {}, .Even_Odd, {133.25, 62.5, 1, 40}, "connector label"},
		{.Paths, cyan, .Nonzero, {93.25, 58.5, 101.25, 66.5}, "start head"},
		{.Paths, cyan, .Nonzero, {165.25, 58.5, 173.25, 66.5}, "end head"},
		// Missing shape: dashed fallback outline, slot label, then the shape name.
		{.Paths, gray, .Nonzero, {103.25, 102.5, 163.25, 132.5}, "fallback outline"},
		{.Sprites, {}, .Even_Odd, {133.25, 117.5, 1, 14}, "fallback slot label"},
		{.Sprites, {}, .Even_Odd, {133.25, 117.5, 18, 60}, "fallback shape name"},
		// Previews, marquee, preview connector.
		{.Paths, {0.1, 0.42, 0.9, 0.2}, .Even_Odd, {23.25, 102.5, 63.25, 122.5}, "preview fill"},
		{.Paths, {0.1, 0.42, 0.9, 0.7}, .Nonzero, {23.25, 102.5, 63.25, 122.5}, "preview stroke"},
		{.Paths, blue, .Nonzero, {83.25, 132.5, 123.25, 152.5}, "marquee"},
		// The path is 55 long and its [4, 3] dashes end at length 53, so ink stops at y 155.5.
		{.Paths, blue, .Nonzero, {133.25, 142.5, 173.25, 155.5}, "preview connector"},
	}

	got := expand(rig.view.current)
	// Grid prefix: x 0..180 and y 0..160 in steps of 20 world units.
	GRID :: 10 * 9
	if !testing.expect_value(t, len(got), GRID + len(want)) {return}
	for i in 0 ..< GRID {
		g := got[i]
		testing.expectf(t, g.kind == .Quads && same_color(g.color, {0.5, 0.5, 0.5, 0.35}) && g.box[2] == 1 && g.box[3] == 1, "op %d is not a grid dot: %v", i, g)
	}
	for w, i in want {
		g := got[GRID + i]
		if !testing.expectf(t, g.kind == w.kind, "%s: kind %v want %v", w.what, g.kind, w.kind) {continue}
		switch w.kind {
		case .Quads:
			testing.expectf(t, same_color(g.color, w.color), "%s: color %v want %v", w.what, g.color, w.color)
			for k in 0 ..< 4 {
				testing.expectf(t, abs(g.box[k] - w.box[k]) < 1e-3, "%s: bounds %v want %v", w.what, g.box, w.box)
			}
		case .Paths:
			testing.expectf(t, same_color(g.color, w.color), "%s: color %v want %v", w.what, g.color, w.color)
			testing.expectf(t, g.rule == w.rule, "%s: fill rule %v want %v", w.what, g.rule, w.rule)
			for k in 0 ..< 4 {
				testing.expectf(t, abs(g.box[k] - w.box[k]) <= 1.5, "%s: pixel box %v want %v", w.what, g.box, w.box)
			}
		case .Sprites:
			cx, cy := (g.box[0] + g.box[2]) / 2, (g.box[1] + g.box[3]) / 2
			width := g.box[2] - g.box[0]
			testing.expectf(t, abs(cx - w.box[0]) <= 6 && abs(cy - w.box[1]) <= 6, "%s: center (%v, %v) want (%v, %v)", w.what, cx, cy, w.box[0], w.box[1])
			testing.expectf(t, width >= w.box[2] && width <= w.box[3], "%s: width %v", w.what, width)
		}
	}
}

// ---- dash phase ---------------------------------------------------------------------------

@(private = "file")
pixel :: proc(img: Image, x, y: int) -> [3]int {
	i := 4 * (y * img.w + x)
	return {int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
}

// Checks one fully covered pixel row against a hand-written dash table with one character per
// logical point from the path start at logical x 13.25. Coverage comes from the four sample
// columns of each pixel, none of which lands on a dash boundary.
@(private = "file")
expect_dash_row :: proc(t: ^testing.T, img: Image, row, x0, x1: int, length: f64, table: string, phase: int, rgb: [3]f64, what: string) {
	for x in x0 ..< x1 {
		n := 0
		for i in 0 ..< 4 {
			s := f64(x) + f64(2 * i + 1) * 0.125 - 13.25
			if s < 0 || s >= length {continue}
			k := (int(math.floor(s)) + phase) %% len(table)
			if table[k] == '1' {n += 1}
		}
		cover := f64(n) / 4
		got := pixel(img, x, row)
		clear := CLEAR
		for c in 0 ..< 3 {
			want := int(math.round((rgb[c] * cover + f64(clear[c]) * (1 - cover)) * 255))
			if !testing.expectf(t, abs(got[c] - want) <= 2, "%s: pixel (%d,%d) channel %d got %d want %d", what, x, row, c, got[c], want) {return}
		}
	}
}

@(private = "file")
Dash_Case :: struct {
	dash:  []f64,
	phase: Maybe(f64),
	zoom:  u32,
	table: string,
	shift: int, // logical points
	what:  string,
}

@(private = "file")
dash_6_4 := [2]f64{6, 4}
@(private = "file")
dash_3 := [1]f64{3}
@(private = "file")
dash_5_2_1 := [3]f64{5, 2, 1}
@(private = "file")
dash_3_2 := [2]f64{3, 2}

@(test)
dash_phase_shifts_the_pattern_and_scales_with_zoom :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	cases := [?]Dash_Case {
		{dash_6_4[:], nil, 10000, "1111110000", 0, "no phase"},
		{dash_6_4[:], 3.0, 10000, "1111110000", 3, "positive phase"},
		{dash_6_4[:], -3.0, 10000, "1111110000", -3, "negative phase"},
		{dash_3[:], nil, 10000, "111000", 0, "one entry repeats"},
		{dash_5_2_1[:], nil, 10000, "1111100100000110", 0, "odd count repeats"},
		{dash_3_2[:], 1.5, 20000, "1111110000", 3, "world lengths and phase times zoom 2"},
	}
	for c, i in cases {
		// At zoom 2 the world line is halved so the logical line stays 13.25..93.25 on row 32.
		k := 1.0 if c.zoom == 10000 else 0.5
		conns := [1]dg.Connector {
			{
				id = "c",
				z = "1",
				from = dg.Free_Endpoint{pt = {10 * k, 30 * k}},
				to = dg.Free_Endpoint{pt = {90 * k, 30 * k}},
				style = dg.Visual_Style{stroke_width = 4.0 * k},
			},
		}
		doc := dg.Diagram_Doc{connectors = conns[:]}
		cat := fixture_catalog()
		styles := [1]Style_Entry{{id = "c", fields = Style_Fields{dash_array = c.dash, dash_phase = c.phase}}}
		side := Sidecar_Input{connectors = styles[:]}
		in_ := fixture_input(&doc, &cat, &side, c.zoom, 1, u64(i + 1))
		img, ok := render_input(t, &rig, &in_)
		if !ok {return}
		expect_dash_row(t, img, 32, 10, 97, 80, c.table, c.shift, {0.15, 0.15, 0.15}, c.what)
		free_all(context.temp_allocator)
	}
}

@(test)
marquee_and_preview_connector_dashes_stay_four_three_at_any_zoom :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	doc: dg.Diagram_Doc
	cat := fixture_catalog()
	for zoom, i in ([2]u32{10000, 20000}) {
		k := 1.0 if zoom == 10000 else 0.5
		// Marquee top edge on logical row 12 from x 13.25 to 73.25. Preview connector on row 32
		// from x 13.25 to 93.25.
		ov := Overlay {
			marquee_world     = dg.World_Rect{10 * k, 10 * k, 70 * k, 22 * k},
			preview_connector = Preview_Connector{from = {10 * k, 30 * k}, to = {90 * k, 30 * k}, routing = .Straight},
		}
		in_ := fixture_input(&doc, &cat, nil, zoom, 1, u64(i + 1))
		in_.overlay = &ov
		in_.overlay_revision = u64(i + 1)
		img, ok := render_input(t, &rig, &in_)
		if !ok {return}
		blue := [3]f64{0.1, 0.42, 0.9}
		expect_dash_row(t, img, 12, 15, 72, 60, "1111000", 0, blue, "marquee top edge")
		expect_dash_row(t, img, 32, 10, 97, 80, "1111000", 0, blue, "preview connector")
		free_all(context.temp_allocator)
	}
}

// ---- crossing, occlusion, composition -----------------------------------------------------

@(private = "file")
expect_rgb :: proc(t: ^testing.T, img: Image, x, y: int, want: [3]int, what: string) {
	got := pixel(img, x, y)
	testing.expectf(t, abs(got[0] - want[0]) <= 2 && abs(got[1] - want[1]) <= 2 && abs(got[2] - want[2]) <= 2, "%s: pixel (%d,%d) is %v, want %v", what, x, y, got, want)
}

@(private = "file")
RED_PX :: [3]int{255, 0, 0}
@(private = "file")
GREEN_PX :: [3]int{0, 255, 0}
@(private = "file")
BLUE_PX :: [3]int{0, 0, 255}
@(private = "file")
CLEAR_PX :: [3]int{51, 102, 153}
@(private = "file")
HANDLE_PX :: [3]int{26, 107, 230}

@(test)
crossing_connectors_and_an_element_paint_by_z_then_id :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// A horizontal and a vertical 8 wide connector cross at world (50, 30), pixel (53, 32).
	// An element covers world x 65..80 over the horizontal one, pixel (75, 32).
	Case :: struct {
		zh, zv, ze: string,
		cross, over: [3]int,
		what: string,
	}
	cases := [?]Case {
		{"1", "2", "3", BLUE_PX, GREEN_PX, "vertical above horizontal, element on top"},
		{"2", "1", "0", RED_PX, RED_PX, "horizontal above vertical, element below"},
		{"1", "1", "1", BLUE_PX, GREEN_PX, "equal z falls back to the id: h < v < x"},
	}
	for c, i in cases {
		els := [1]dg.Element{{id = "x", shape = "plain", x = 65, y = 20, w = 15, h = 20, z = c.ze}}
		conns := [2]dg.Connector {
			{id = "h", z = c.zh, from = dg.Free_Endpoint{pt = {10, 30}}, to = dg.Free_Endpoint{pt = {90, 30}}, style = dg.Visual_Style{stroke_width = 8.0}},
			{id = "v", z = c.zv, from = dg.Free_Endpoint{pt = {50, 5}}, to = dg.Free_Endpoint{pt = {50, 55}}, style = dg.Visual_Style{stroke_width = 8.0}},
		}
		doc := dg.Diagram_Doc{elements = els[:], connectors = conns[:]}
		cat := dg.Shape_Catalog{shapes = order_shapes[:]}
		fills := [1]Style_Entry{{id = "x", fields = Style_Fields{fill = "#00ff00"}}}
		strokes := [2]Style_Entry{{id = "h", fields = Style_Fields{stroke = "#ff0000"}}, {id = "v", fields = Style_Fields{stroke = "#0000ff"}}}
		side := Sidecar_Input{elements = fills[:], connectors = strokes[:]}
		in_ := fixture_input(&doc, &cat, &side, 10000, 1, u64(i + 1))
		img, ok := render_input(t, &rig, &in_)
		if !ok {return}
		expect_rgb(t, img, 53, 32, c.cross, c.what)
		expect_rgb(t, img, 75, 32, c.over, c.what)
		expect_rgb(t, img, 30, 32, RED_PX, "horizontal alone")
		expect_rgb(t, img, 53, 15, BLUE_PX, "vertical alone")
		free_all(context.temp_allocator)
	}
}

@(test)
selection_squares_follow_rotation_and_outline_joins_them :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// A 40 by 20 element centered on world (50, 40), turned a quarter. It covers world x 40..60
	// and y 20..60. The handle centers below are logical. Rotate sits 10 + 24 along rotated up,
	// which points to +x.
	els := [1]dg.Element{{id = "e", shape = "plain", x = 30, y = 30, w = 40, h = 20, rot = 90, z = "1"}}
	doc := dg.Diagram_Doc{elements = els[:]}
	cat := dg.Shape_Catalog{shapes = order_shapes[:]}
	fills := [1]Style_Entry{{id = "e", fields = Style_Fields{fill = "#ff0000"}}}
	side := Sidecar_Input{elements = fills[:]}
	selected := [1]string{"e"}
	ov := Overlay{selected_ids = selected[:]}
	in_ := fixture_input(&doc, &cat, &side, 10000, 1, 1)
	in_.overlay = &ov
	in_.overlay_revision = 1
	// The default 64 point canvas ends at y 66.5 and would clip the lower squares, which reach 67.
	in_.size = {96, 80}
	in_.clip = {0, 0, 100, 90}
	in_.target = paths.Target{logical = {100, 90}, pixels = {100, 90}}
	img, ok := render_input(t, &rig, &in_)
	if !ok {return}
	// A 9 point square at center c holds the pixels ceil(c - 5) ..< ceil(c + 4).
	centers := [9][2]f64 {
		{63.25, 22.5}, {63.25, 42.5}, {63.25, 62.5}, {53.25, 62.5}, {43.25, 62.5},
		{43.25, 42.5}, {43.25, 22.5}, {53.25, 22.5}, {87.25, 42.5},
	}
	for c in centers {
		x0, x1 := int(math.ceil(c.x - 5)), int(math.ceil(c.x + 4))
		y0, y1 := int(math.ceil(c.y - 5)), int(math.ceil(c.y + 4))
		for y in y0 ..< y1 {
			for x in x0 ..< x1 {
				expect_rgb(t, img, x, y, HANDLE_PX, "handle square")
			}
		}
		for p in ([4][2]int{{x0 - 1, y0 - 1}, {x1, y0 - 1}, {x0 - 1, y1}, {x1, y1}}) {
			testing.expectf(t, pixel(img, p.x, p.y) != HANDLE_PX, "square at %v reaches pixel %v", c, p)
		}
	}
	// The one point outline covers three of four sample columns of pixel x 43 on the left edge.
	edge := pixel(img, 43, 32)
	testing.expectf(t, edge[2] > 150 && edge[0] < 100, "outline left edge %v", edge)
	expect_rgb(t, img, 48, 32, RED_PX, "element interior")
	expect_rgb(t, img, 36, 42, CLEAR_PX, "left of the turned element")
}

@(test)
a_later_item_covers_an_earlier_selection_handle :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// "e" covers world 10..40. Its SE square is centered on logical (43.25, 42.5). "f" covers
	// world 35..60 and lies above or below it.
	for z, i in ([2]string{"2", "0"}) {
		els := [2]dg.Element {
			{id = "e", shape = "plain", x = 10, y = 10, w = 30, h = 30, z = "1"},
			{id = "f", shape = "plain", x = 35, y = 35, w = 25, h = 20, z = z},
		}
		doc := dg.Diagram_Doc{elements = els[:]}
		cat := dg.Shape_Catalog{shapes = order_shapes[:]}
		fills := [2]Style_Entry{{id = "e", fields = Style_Fields{fill = "#ff0000"}}, {id = "f", fields = Style_Fields{fill = "#00ff00"}}}
		side := Sidecar_Input{elements = fills[:]}
		selected := [1]string{"e"}
		ov := Overlay{selected_ids = selected[:]}
		in_ := fixture_input(&doc, &cat, &side, 10000, 1, u64(i + 1))
		in_.overlay = &ov
		in_.overlay_revision = u64(i + 1)
		img, ok := render_input(t, &rig, &in_)
		if !ok {return}
		// Pixel (45, 44) is inside both the SE square and "f".
		expect_rgb(t, img, 45, 44, GREEN_PX if z == "2" else HANDLE_PX, z)
		free_all(context.temp_allocator)
	}
}

@(test)
grid_lies_under_items_and_previews_lie_over_them :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	els := [1]dg.Element{{id = "e", shape = "plain", x = 10, y = 10, w = 50, h = 40, z = "1"}}
	doc := dg.Diagram_Doc{elements = els[:]}
	cat := dg.Shape_Catalog{shapes = order_shapes[:]}
	fills := [1]Style_Entry{{id = "e", fields = Style_Fields{fill = "#ff0000"}}}
	side := Sidecar_Input{elements = fills[:]}
	previews := [1]Preview_Element{{id = "p", element = dg.Element{id = "p", shape = "preview", x = 30, y = 24, w = 50, h = 20, z = "0"}}}
	ov := Overlay{preview_elements = previews[:]}
	in_ := fixture_input(&doc, &cat, &side, 10000, 1, 1)
	in_.overlay = &ov
	in_.overlay_revision = 1
	img, ok := render_input(t, &rig, &in_)
	if !ok {return}
	// The dot at world (20, 20) is hidden by the element. The dot at (80, 60) is over the clear
	// color: gray 0.5 at alpha 0.35.
	expect_rgb(t, img, 23, 22, RED_PX, "dot under the element")
	expect_rgb(t, img, 83, 62, {78, 111, 144}, "dot on the background")
	// Blue at alpha 0.2 over red although the preview z is lower.
	expect_rgb(t, img, 44, 36, {209, 21, 46}, "preview over the committed element")
}

// ---- style values -------------------------------------------------------------------------

@(test)
a_miter_limit_below_one_bevels_the_corner_and_still_draws :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// A 40 square at logical 13.25..53.25 by 12.5..52.5 with an 8 wide red outline. A miter
	// reaches the outer corner pixel (10, 9). A bevel cuts it off.
	for limit, i in ([2]f64{4, 0.5}) {
		els := [1]dg.Element{{id = "e", shape = "preview", x = 10, y = 10, w = 40, h = 40, style = dg.Visual_Style{stroke_width = 8.0}, z = "1"}}
		doc := dg.Diagram_Doc{elements = els[:]}
		cat := dg.Shape_Catalog{shapes = order_shapes[:]}
		styles := [1]Style_Entry{{id = "e", fields = Style_Fields{stroke = "#ff0000", miter_limit = limit}}}
		side := Sidecar_Input{elements = styles[:]}
		in_ := fixture_input(&doc, &cat, &side, 10000, 1, u64(i + 1))
		img, ok := render_input(t, &rig, &in_)
		if !ok {return}
		expect_rgb(t, img, 10, 9, RED_PX if limit == 4 else CLEAR_PX, "outer miter corner")
		expect_rgb(t, img, 10, 32, RED_PX, "left edge")
		free_all(context.temp_allocator)
	}
}

// ---- labels -------------------------------------------------------------------------------

@(test)
connector_label_paints_over_the_shaft_and_under_both_heads :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// Width 6 gives heads of size 24 and half base 12. The line runs from logical (20.25, 62.5)
	// to (186.25, 62.5) and the label box is 200 by 24 around the middle (103.25, 62.5).
	conns := [1]dg.Connector {
		{
			id = "c",
			z = "1",
			from = dg.Free_Endpoint{pt = {17, 60}},
			to = dg.Free_Endpoint{pt = {183, 60}},
			style = dg.Visual_Style{stroke_width = 6.0},
			heads = dg.Arrowheads{start = dg.Arrowhead_Kind.Triangle, end = dg.Arrowhead_Kind.Triangle},
		},
	}
	doc := dg.Diagram_Doc{connectors = conns[:]}
	cat := fixture_catalog()
	strokes := [1]Style_Entry{{id = "c", fields = Style_Fields{stroke = "#ff0000", font_size = 40.0}}}
	labels := [1]Label_Entry{{id = "c", text = "MMMM"}}
	side := Sidecar_Input{connectors = strokes[:], connector_labels = labels[:]}
	in_ := fixture_input(&doc, &cat, &side, 10000, 1, 1)
	in_.size = {196, 100}
	in_.clip = {0, 0, 200, 110}
	in_.target = paths.Target{logical = {200, 110}, pixels = {200, 110}}
	img, ok := render_input(t, &rig, &in_)
	if !ok {return}
	glyphs := oracle_init(img.w, img.h)
	oracle_label(&glyphs, &in_, {3.25, 50.5}, {203.25, 74.5}, "MMMM", 40)
	in_gap, on_left, on_right := 0, 0, 0
	for y in 0 ..< img.h {
		for x in 0 ..< img.w {
			// Only texels with full glyph coverage, which show exactly the label gray.
			p := glyphs.px[y * img.w + x]
			if abs(p[0] - 0.15) > 0.003 || abs(p[2] - 0.15) > 0.003 {continue}
			px, py := f64(x) + 0.5, f64(y) + 0.5
			// Half height of the heads at this column, with a one point safety margin.
			half := max((px - 20.25) / 2 if px <= 43 else 0, (186.25 - px) / 2 if px >= 163.5 else 0) - 1
			if abs(py - 62.5) <= half {
				if px < 103.25 {on_left += 1} else {on_right += 1}
				expect_rgb(t, img, x, y, RED_PX, "head painted over the label")
			} else if px > 69 && px < 137 && abs(py - 62.5) <= 2 {
				in_gap += 1
				expect_rgb(t, img, x, y, {38, 38, 38}, "label centered in the shaft gap")
			}
		}
	}
	testing.expectf(t, in_gap > 0 && on_left > 0 && on_right > 0, "no discriminating glyph pixels: gap %d left head %d right head %d", in_gap, on_left, on_right)
}

@(test)
editing_draft_replaces_the_stored_label_including_an_empty_draft :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	for draft, i in ([2]string{"XY", ""}) {
		stored: Pixel_Fixture
		pixel_fixture(&stored, false, "stored")
		ov := Overlay{editing_label = Editing_Label{id = "b", text = draft}}
		in_ := fixture_input(&stored.doc, &stored.cat, &stored.side, 10000, 2, 1)
		in_.overlay = &ov
		in_.overlay_revision = u64(i + 1)
		img, ok := render_input(t, &rig, &in_)
		if !ok {return}
		shown: Pixel_Fixture
		pixel_fixture(&shown, false, draft)
		o := oracle_init(img.w, img.h)
		paint_oracle(&o, &shown, &in_)
		if !compare_image(t, img, o, 3, "editing draft") {return}
		free_all(context.temp_allocator)
	}
}

@(test)
missing_shape_name_is_painted_at_twelve_world_points :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// No grid dot lies inside world 22..58 by 22..38, so the interior holds only the name.
	els := [1]dg.Element{{id = "e", shape = "nope", x = 22, y = 22, w = 36, h = 16, z = "1"}}
	doc := dg.Diagram_Doc{elements = els[:]}
	cat := fixture_catalog()
	in_ := fixture_input(&doc, &cat, nil, 10000, 2, 1)
	img, ok := render_input(t, &rig, &in_)
	if !ok {return}
	o := oracle_init(img.w, img.h)
	oracle_label(&o, &in_, {25.25, 24.5}, {61.25, 40.5}, "nope", 12)
	inked := 0
	// Interior pixels at scale 2, three logical points inside the dashed outline.
	for y in 55 ..< 75 {
		for x in 57 ..< 116 {
			want := o.px[y * o.w + x]
			got := pixel(img, x, y)
			if int(math.round(want[2] * 255)) != CLEAR_PX[2] {inked += 1}
			for c in 0 ..< 3 {
				if !testing.expectf(t, abs(got[c] - int(math.round(want[c] * 255))) <= 3, "name pixel (%d,%d) is %v", x, y, got) {return}
			}
		}
	}
	testing.expect(t, inked > 20, "the oracle drew no name")
}
