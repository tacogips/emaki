#+build darwin
#+test
package emaki_diagram_view

// CPU contract tests: colors, styles, conversion, handle inversion, ordering, limits,
// atomic failure and reuse. Ordering tests prepare through a real renderer and painters but
// only inspect the retained generation; pixels are checked in gpu_test.odin.

import "core:math"
import "core:testing"
import dg "../diagram"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"

// ---------------------------------------------------------------------------------------
// Colors and styles.
// ---------------------------------------------------------------------------------------

@(test)
hex_colors :: proc(t: ^testing.T) {
	c, ok := parse_hex_color("#f008", 0.5)
	testing.expect(t, ok)
	testing.expect_value(t, c[0], f32(1))
	testing.expect_value(t, c[1], f32(0))
	testing.expect(t, abs(f64(c[3]) - 0.26666668) < 1e-6)

	c, ok = parse_hex_color("#102030", 1)
	testing.expect(t, ok)
	testing.expect(t, abs(f64(c[0]) - 16.0 / 255.0) < 1e-6)
	testing.expect(t, abs(f64(c[1]) - 32.0 / 255.0) < 1e-6)
	testing.expect(t, abs(f64(c[2]) - 48.0 / 255.0) < 1e-6)
	testing.expect_value(t, c[3], f32(1))

	// RRGGBBAA: alpha multiplied once by the opacity.
	c, ok = parse_hex_color("#ff000080", 0.5)
	testing.expect(t, ok)
	testing.expect(t, abs(f64(c[3]) - 128.0 / 255.0 * 0.5) < 1e-6)

	c, ok = parse_hex_color("#fff", 7)
	testing.expect(t, ok)
	testing.expect_value(t, c[3], f32(1))
	c, ok = parse_hex_color("#fff", -3)
	testing.expect(t, ok)
	testing.expect_value(t, c[3], f32(0))

	for bad in ([]string{"", "#", "fff", "#ff", "#12345", "#gg0000", "#ff00000", "red", "#12345678a"}) {
		_, bok := parse_hex_color(bad, 1)
		testing.expectf(t, !bok, "%q must be rejected", bad)
	}
	_, nan_ok := parse_hex_color("#fff", math.nan_f64())
	testing.expect(t, !nan_ok)
}

@(test)
fill_shades :: proc(t: ^testing.T) {
	base := Rgba{1, 0, 0, 0.5} // HSL lightness 0.5
	want := [dg.Path_Fill]f64 {
		.Norm         = 0.5,
		.None         = 0,
		.Lighten      = 0.7,
		.Lighten_Less = 0.6,
		.Darken       = 0.3,
		.Darken_Less  = 0.4,
	}
	for mode in dg.Path_Fill {
		c, ok := shade_fill_color(base, mode)
		if mode == .None {
			testing.expect(t, !ok)
			continue
		}
		testing.expect(t, ok)
		testing.expect_value(t, c[3], f32(0.5))
		l := rgba_to_hsl(c)[2]
		testing.expectf(t, abs(l - want[mode]) < 1e-6, "mode %v lightness %v want %v", mode, l, want[mode])
	}
}

@(test)
dash_resolution :: proc(t: ^testing.T) {
	out := make([dynamic]f64, context.temp_allocator)
	f: Style_Fields
	phase := resolve_dash(&f, false, 2, &out)
	testing.expect_value(t, len(out), 0)
	testing.expect_value(t, phase, 0.0)

	f.dash_preset = Dash_Preset.Dashed
	f.dash_phase = -3.0
	phase = resolve_dash(&f, false, 2, &out)
	testing.expect_value(t, len(out), 2)
	testing.expect_value(t, out[0], 12.0)
	testing.expect_value(t, out[1], 8.0)
	testing.expect_value(t, phase, -6.0)

	f.dash_preset = Dash_Preset.Dotted
	resolve_dash(&f, false, 2, &out)
	testing.expect_value(t, out[0], 2.0)
	testing.expect_value(t, out[1], 6.0)

	// An explicit empty array overrides every preset.
	f.dash_array = []f64{}
	phase = resolve_dash(&f, true, 2, &out)
	testing.expect_value(t, len(out), 0)

	// Odd arrays pass through; nonpositive entries select solid.
	f.dash_array = []f64{1, 2, 3}
	resolve_dash(&f, false, 1, &out)
	testing.expect_value(t, len(out), 3)
	f.dash_array = []f64{4, 0}
	resolve_dash(&f, false, 1, &out)
	testing.expect_value(t, len(out), 0)

	// A missing shape is dashed [6, 4] unless an explicit style says otherwise.
	g: Style_Fields
	resolve_dash(&g, true, 1, &out)
	testing.expect_value(t, len(out), 2)
	testing.expect_value(t, out[0], 6.0)
}

@(test)
style_chain_and_cycles :: proc(t: ^testing.T) {
	styles := [2]dg.Style_Class{{id = "A", extends = "B"}, {id = "B", extends = "A"}}
	doc := dg.Diagram_Doc {
		styles = styles[:],
	}
	classes := [2]Style_Entry{{id = "A", fields = Style_Fields{fill = "#111111"}}, {id = "B", fields = Style_Fields{fill = "#222222", stroke = "#333333"}}}
	inline := [1]Style_Entry{{id = "e1", fields = Style_Fields{opacity = 0.5}}}
	in_ := Sidecar_Input {
		classes  = classes[:],
		elements = inline[:],
	}
	sc: Sidecar
	defer sidecar_destroy(&sc)
	testing.expect_value(t, sidecar_build(&sc, &in_, DEFAULT_LIMITS, context.allocator), Error.None)

	f := resolve_fields(&doc, &sc, "rect", false, "A", "e1", false)
	fill, has_fill := f.fill.?
	testing.expect(t, has_fill)
	testing.expect_value(t, fill, "#111111") // the child wins over its ancestor
	stroke, has_stroke := f.stroke.?
	testing.expect(t, has_stroke)
	testing.expect_value(t, stroke, "#333333") // the ancestor supplies what the child lacks
	op, has_op := f.opacity.?
	testing.expect(t, has_op)
	testing.expect_value(t, op, 0.5)

	// A missing class ends the walk; the other element has no inline entry.
	g := resolve_fields(&doc, &sc, "rect", false, "Z", "other", false)
	_, has := g.fill.?
	testing.expect(t, !has)
}

@(test)
sidecar_rejects_bad_input :: proc(t: ^testing.T) {
	dup := [2]Style_Entry{{id = "x"}, {id = "x"}}
	in_ := Sidecar_Input {
		elements = dup[:],
	}
	sc: Sidecar
	testing.expect_value(t, sidecar_build(&sc, &in_, DEFAULT_LIMITS, context.allocator), Error.Bad_Input)
	sidecar_destroy(&sc)

	bad := [1]Style_Entry{{id = "x", fields = Style_Fields{opacity = math.nan_f64()}}}
	in_ = Sidecar_Input {
		elements = bad[:],
	}
	testing.expect_value(t, sidecar_build(&sc, &in_, DEFAULT_LIMITS, context.allocator), Error.Bad_Input)
	sidecar_destroy(&sc)

	labels := [1]Label_Entry{{id = "x", slot = "main", text = "0123456789"}}
	in_ = Sidecar_Input {
		element_labels = labels[:],
	}
	lim := DEFAULT_LIMITS
	lim.label_bytes = 10
	testing.expect_value(t, sidecar_build(&sc, &in_, lim, context.allocator), Error.None) // inclusive
	sidecar_destroy(&sc)
	lim.label_bytes = 9
	testing.expect_value(t, sidecar_build(&sc, &in_, lim, context.allocator), Error.Limit)
	sidecar_destroy(&sc)
}

// ---------------------------------------------------------------------------------------
// Conversion.
// ---------------------------------------------------------------------------------------

@(private = "file")
conv_init :: proc() -> Conv {
	return Conv{cmds = make([dynamic]paths.Command, 0, 16, context.temp_allocator), limit = 1000, arc_limit = 4096, max_scale = 1}
}

@(test)
arc_chords_bound_the_error :: proc(t: ^testing.T) {
	for r in ([]f64{0.5, 10, 1000, 20000}) {
		n, ok := arc_chord_count({r, r / 2}, 2 * math.PI, 1, 1, 4096)
		testing.expect(t, ok)
		d := 2 * math.PI / f64(n)
		testing.expectf(t, d <= math.PI / 2 + 1e-12, "step %v", d)
		testing.expectf(t, r * d * d / 8 <= 1.0 / 16.0 + 1e-12, "r=%v n=%v error %v", r, n, r * d * d / 8)
	}
	_, ok := arc_chord_count({1e9, 1e9}, 2 * math.PI, 1, 1, 4096)
	testing.expect(t, !ok) // excess subdivision is rejected, not truncated
	_, ok = arc_chord_count({1, 1}, math.inf_f64(1), 1, 1, 4096)
	testing.expect(t, !ok)
}

@(test)
conversion_applies_flip_rotation_and_camera_once :: proc(t: ^testing.T) {
	el := dg.Element {
		x      = 10,
		y      = 20,
		w      = 100,
		h      = 40,
		rot    = 30,
		flip_x = true,
	}
	pj := Projection{{5, 7}, dg.camera_make(200, -100, 15000), 1.5}
	cmds := [3]dg.Eval_Cmd{{kind = .Move_To, p = {0, 0}}, {kind = .Quad_To, p = {100, 40}, c1 = {50, 0}}, {kind = .Close}}
	c := conv_init()
	conv_local(&c, &pj, &el, cmds[:])
	testing.expect_value(t, c.err, Error.None)
	testing.expect_value(t, len(c.cmds), 3)
	testing.expect_value(t, c.cmds[0].verb, paths.Verb.Move)
	testing.expect_value(t, c.cmds[1].verb, paths.Verb.Quadratic)
	testing.expect_value(t, c.cmds[2].verb, paths.Verb.Close)

	expect_point :: proc(tt: ^testing.T, e: ^dg.Element, local: [2]f64, got: paths.Point) {
		wx, wy := dg.element_world(e, local.x, local.y)
		// origin + (world - pan / 100) * zoom with zoom 1.5 and pan (2, -1) world units.
		ex := 5.0 + (wx - 2.0) * 1.5
		ey := 7.0 + (wy + 1.0) * 1.5
		testing.expectf(tt, abs(got.x - ex) < 1e-9 && abs(got.y - ey) < 1e-9, "got %v want %v", got, [2]f64{ex, ey})
	}
	expect_point(t, &el, {0, 0}, c.cmds[0].p[0])
	expect_point(t, &el, {50, 0}, c.cmds[1].p[0]) // control first
	expect_point(t, &el, {100, 40}, c.cmds[1].p[1])
}

@(test)
arcs_keep_endpoint_sign_and_degeneracy :: proc(t: ^testing.T) {
	el := dg.Element{x = 0, y = 0, w = 100, h = 40}
	pj := Projection{{0, 0}, dg.camera_default(), 1}
	arc := dg.Eval_Cmd {
		kind      = .Arc_To,
		p         = {0, 20},
		radii     = {50, 20},
		center    = {50, 20},
		start_rad = 0,
		sweep_rad = -math.PI,
	}
	cmds := [2]dg.Eval_Cmd{{kind = .Move_To, p = {100, 20}}, arc}
	c := conv_init()
	conv_local(&c, &pj, &el, cmds[:])
	testing.expect_value(t, c.err, Error.None)
	testing.expect(t, len(c.cmds) > 3)
	last := c.cmds[len(c.cmds) - 1]
	testing.expect_value(t, last.verb, paths.Verb.Line)
	testing.expect_value(t, last.p[0].x, 0.0) // the evaluated endpoint, bit for bit
	testing.expect_value(t, last.p[0].y, 20.0)
	// A negative sweep leaves the start toward smaller local y (screen up).
	testing.expect(t, c.cmds[1].p[0].y < 20.0)
	for cm in c.cmds[1:] {
		dx := (cm.p[0].x - 50) / 50
		dy := (cm.p[0].y - 20) / 20
		testing.expectf(t, abs(dx * dx + dy * dy - 1) < 1e-9, "point off the ellipse: %v", cm.p[0])
	}

	// Zero sweep and nonpositive radii draw nothing; nonfinite data is rejected.
	zero := arc
	zero.sweep_rad = 0
	c = conv_init()
	conv_local(&c, &pj, &el, []dg.Eval_Cmd{{kind = .Move_To, p = {100, 20}}, zero})
	testing.expect_value(t, len(c.cmds), 1)
	flat := arc
	flat.radii = {0, 20}
	c = conv_init()
	conv_local(&c, &pj, &el, []dg.Eval_Cmd{{kind = .Move_To, p = {100, 20}}, flat})
	testing.expect_value(t, len(c.cmds), 1)
	bad := arc
	bad.sweep_rad = math.nan_f64()
	c = conv_init()
	conv_local(&c, &pj, &el, []dg.Eval_Cmd{{kind = .Move_To, p = {100, 20}}, bad})
	testing.expect_value(t, c.err, Error.Bad_Input)

	// Command ceiling is inclusive and never truncates silently.
	c = conv_init()
	c.limit = 2
	conv_move(&c, {0, 0})
	conv_line(&c, {1, 1})
	testing.expect_value(t, c.err, Error.None)
	conv_line(&c, {2, 2})
	testing.expect_value(t, c.err, Error.Limit)
}

// ---------------------------------------------------------------------------------------
// Selection handle inversion.
// ---------------------------------------------------------------------------------------

@(test)
handle_centers_invert_exactly :: proc(t: ^testing.T) {
	el := dg.Element {
		id  = "h",
		x   = 40,
		y   = 30,
		w   = 100,
		h   = 40,
		rot = 37,
	}
	origin := [2]f64{13.5, 7.25}
	for zoom in ([]u32{500, 10000, 13750, 160000}) {
		cam := dg.camera_make(1234, -567, zoom)
		z := dg.camera_zoom_f64(cam)
		resize, rotate := handle_screen_centers(&el, cam, origin)
		hs := dg.selection_handles_world(&el, z)
		for i in 0 ..< 8 {
			wx, wy := dg.camera_screen_to_world_f64(cam, resize[i].x - origin.x, resize[i].y - origin.y)
			testing.expectf(t, abs(wx - hs.resize[i].x) < 1e-8 * max(1.0, abs(wx)) && abs(wy - hs.resize[i].y) < 1e-8 * max(1.0, abs(wy)), "zoom %v handle %d", z, i)
		}
		// The rotate handle sits 24 screen points beyond north along the rotated up axis.
		dist := math.hypot(rotate.x - resize[1].x, rotate.y - resize[1].y)
		testing.expectf(t, abs(dist - 24) < 1e-7, "zoom %v displacement %v", z, dist)
		if z >= 1 {
			for i in 0 ..< 8 {
				hit := pick_handle(&el, nil, cam, origin, resize[i])
				testing.expect_value(t, hit.kind, dg.Selection_Hit_Kind.Resize)
				testing.expect_value(t, hit.index, i)
			}
			hit := pick_handle(&el, nil, cam, origin, rotate)
			testing.expect_value(t, hit.kind, dg.Selection_Hit_Kind.Rotate)
			// Adjustment handles take precedence over a coincident resize handle.
			adj := [1]dg.Evaluated_Handle{{index = 3, world_x = hs.resize[0].x, world_y = hs.resize[0].y}}
			hit = pick_handle(&el, adj[:], cam, origin, resize[0])
			testing.expect_value(t, hit.kind, dg.Selection_Hit_Kind.Adjust)
			testing.expect_value(t, hit.index, 3)
		}
		locked := el
		locked.locked = true
		hit := pick_handle(&locked, nil, cam, origin, rotate)
		testing.expect_value(t, hit.kind, dg.Selection_Hit_Kind.None)
	}
}

@(test)
tied_handle_centers_resolve_to_the_first :: proc(t: ^testing.T) {
	// A zero width box ties Nw/N/Ne and Sw/S/Se; the clockwise-from-Nw order decides.
	el := dg.Element{id = "z", x = 10, y = 10, w = 0, h = 40}
	cam := dg.camera_default()
	resize, _ := handle_screen_centers(&el, cam, {0, 0})
	hit := pick_handle(&el, nil, cam, {0, 0}, resize[1])
	testing.expect_value(t, hit.kind, dg.Selection_Hit_Kind.Resize)
	testing.expect_value(t, hit.index, 0)
}

// ---------------------------------------------------------------------------------------
// Ordering, visibility, previews, limits and reuse.
// ---------------------------------------------------------------------------------------

Order_Fixture :: struct {
	els:   [7]dg.Element,
	conns: [1]dg.Connector,
	fills: [7]Style_Entry,
	doc:   dg.Diagram_Doc,
	cat:   dg.Shape_Catalog,
	side:  Sidecar_Input,
}

order_fixture :: proc(f: ^Order_Fixture) {
	f.els = {
		{id = "b", shape = "rect", x = 30, y = 5, w = 20, h = 20, z = "1"},
		{id = "a", shape = "rect", x = 5, y = 5, w = 20, h = 20, z = "1"},
		{id = "e", shape = "rect", x = 55, y = 5, w = 20, h = 20, z = "2"},
		{id = "d", shape = "rect", x = 5, y = 30, w = 20, h = 20, z = "10"},
		{id = "h", shape = "rect", x = 30, y = 30, w = 20, h = 20, z = "3", hidden = true},
		{id = "o", shape = "rect", x = 55, y = 30, w = 20, h = 20, z = "4", scene = "s2"},
		{id = "far", shape = "rect", x = 5000, y = 5000, w = 20, h = 20, z = "5"},
	}
	f.conns = {{id = "c", z = "0", from = dg.Free_Endpoint{pt = {1, 1}}, to = dg.Free_Endpoint{pt = {60, 40}}}}
	f.fills = {
		{id = "a", fields = Style_Fields{fill = "#ff0000"}},
		{id = "b", fields = Style_Fields{fill = "#00ff00"}},
		{id = "d", fields = Style_Fields{fill = "#0000ff"}},
		{id = "e", fields = Style_Fields{fill = "#ffff00"}},
		{id = "h", fields = Style_Fields{fill = "#ffffff"}},
		{id = "o", fields = Style_Fields{fill = "#ffffff"}},
		{id = "far", fields = Style_Fields{fill = "#ffffff"}},
	}
	f.doc = dg.Diagram_Doc {
		elements   = f.els[:],
		connectors = f.conns[:],
	}
	f.cat = fixture_catalog()
	f.side = Sidecar_Input {
		elements = f.fills[:],
	}
}

@(test)
paint_order_is_z_then_id_across_kinds :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Order_Fixture
	order_fixture(&fx)
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	f := rig.view.current
	if !testing.expect(t, f != nil) {return}

	// Lexical z: "0" (connector), "1" (a before b), "10", "2". Hidden, other-scene and
	// off-screen items are absent.
	want := [5]Rgba{{0.15, 0.15, 0.15, 1}, {1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}, {1, 1, 0, 1}}
	if !testing.expect_value(t, len(f.draws), 5) {return}
	for i in 0 ..< 5 {
		testing.expectf(t, f.draws[i].color == want[i], "draw %d color %v want %v", i, f.draws[i].color, want[i])
	}
	testing.expect_value(t, f.items, 5)
	// The grid comes first as one quad span, then all path draws as one coalesced span.
	if testing.expect_value(t, len(f.spans), 2) {
		testing.expect_value(t, f.spans[0].kind, Op_Kind.Quads)
		testing.expect_value(t, f.spans[0].count, 20)
		testing.expect_value(t, f.spans[1].kind, Op_Kind.Paths)
		testing.expect_value(t, f.spans[1].count, 5)
	}
}

@(test)
grid_counts_and_step_doubling :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	doc: dg.Diagram_Doc
	cat := fixture_catalog()
	cases := [3]struct {
		zoom:  u32,
		quads: int,
	}{{10000, 20}, {13750, 12}, {500, 117}}
	for c, i in cases {
		in_ := fixture_input(&doc, &cat, nil, c.zoom, 1, u64(i + 1))
		// Keep the far edges off exact multiples of the grid step.
		in_.size = {97, 65}
		testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
		testing.expectf(t, len(rig.view.current.quads) == c.quads, "zoom %d: %d dots, want %d", c.zoom, len(rig.view.current.quads), c.quads)
	}
	// An empty clip draws nothing and still publishes.
	in_ := fixture_input(&doc, &cat, nil, 10000, 1, 9)
	in_.clip = metal.Rect{0, 0, 0, 0}
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	testing.expect_value(t, len(rig.view.current.spans), 0)

	// The dot ceiling is inclusive.
	in_ = fixture_input(&doc, &cat, nil, 10000, 1, 10)
	rig.view.limits.grid_dots = 20
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	rig.view.limits.grid_dots = 19
	in_.scene_revision = 11
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.Limit)
}

@(test)
overlay_selection_previews_and_order :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Order_Fixture
	order_fixture(&fx)
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	base_quads := len(rig.view.current.quads)
	base_draws := len(rig.view.current.draws)

	selected := [1]string{"a"}
	previews := [1]Preview_Element{{id = "p", element = dg.Element{id = "p", shape = "rect", x = 40, y = 40, w = 20, h = 10, z = "0"}}}
	ov := Overlay {
		selected_ids      = selected[:],
		hovered_port      = Port_Ref{"a", "n"},
		marquee_world     = dg.World_Rect{2, 2, 30, 20},
		preview_elements  = previews[:],
		preview_connector = Preview_Connector{from = {1, 1}, to = {30, 30}, routing = .Orthogonal},
	}
	in_.overlay = &ov
	in_.overlay_revision = 1
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	f := rig.view.current
	// Eight resize squares plus the rotate square.
	testing.expect_value(t, len(f.quads), base_quads + 9)
	// Outline, hovered port ring, preview fill, marquee, preview connector.
	testing.expect_value(t, len(f.draws), base_draws + 5)
	n := len(f.draws)
	testing.expect(t, f.draws[n - 3].color == BLUE(0.2))
	testing.expect(t, f.draws[n - 2].color == BLUE(1.0))
	testing.expect(t, f.draws[n - 1].color == BLUE(1.0))
	// The hovered ring is orange and sits inside the selected item's group, before the
	// next item (b, green).
	ring := -1
	for d, i in f.draws {
		if d.color == ORANGE(1.0) {ring = i}
	}
	testing.expect(t, ring >= 0)
	testing.expect(t, f.draws[ring + 1].color == (Rgba{0, 1, 0, 1}))
}

@(test)
unchanged_inputs_do_no_work :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Order_Fixture
	order_fixture(&fx)
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	cur := rig.view.current
	before := rig.view.stats
	for _ in 0 ..< 1000 {
		testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	}
	testing.expect(t, rig.view.current == cur)
	testing.expect_value(t, rig.view.stats.evaluations, before.evaluations)
	testing.expect_value(t, rig.view.stats.paths_built, before.paths_built)
	testing.expect_value(t, rig.view.stats.scene_builds, before.scene_builds)
	testing.expect_value(t, rig.view.stats.prepares, before.prepares)
	testing.expect_value(t, rig.view.stats.reuses, before.reuses + 1000)

	// A camera change prepares a new generation but keeps the scene.
	in_.camera = dg.camera_make(100, 0, 10000)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	testing.expect(t, rig.view.current != cur)
	testing.expect_value(t, rig.view.stats.scene_builds, before.scene_builds)
}

@(test)
rejection_preserves_the_published_generation :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Order_Fixture
	order_fixture(&fx)
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	cur := rig.view.current
	gen := rig.view.generation
	scene := rig.view.scene

	// Item ceiling: exact is accepted, one under is rejected.
	// Six items are in the scene (five elements and the connector); `far` is off screen.
	rig.view.limits.items = 6
	in_.scene_revision = 2
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	rig.view.limits.items = 5
	in_.scene_revision = 3
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.Limit)
	testing.expect(t, rig.view.current != nil && rig.view.generation == gen + 1)
	cur = rig.view.current
	gen = rig.view.generation
	scene = rig.view.scene
	rig.view.limits.items = DEFAULT_LIMITS.items

	// Nonfinite geometry is rejected before anything is published.
	fx.els[0].x = math.nan_f64()
	in_.scene_revision = 4
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.Bad_Input)
	fx.els[0].x = 30
	testing.expect(t, rig.view.current == cur && rig.view.generation == gen && rig.view.scene == scene)

	// The painter's whole-pass draw ceiling rejects the whole candidate.
	rig.pp.limits.draws = 4
	in_.scene_revision = 5
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.Limit)
	testing.expect(t, rig.view.current == cur && rig.view.generation == gen)
	rig.pp.limits.draws = paths.DEFAULT_LIMITS.draws
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None) // retry succeeds
	testing.expect_value(t, rig.view.generation, gen + 1)
	testing.expect(t, rig.view.stats.rejected >= 3)
}

@(test)
generations_are_bounded_and_never_wait :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Order_Fixture
	order_fixture(&fx)
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	first: ^Frame
	for i in 0 ..< 3 {
		in_.camera = dg.camera_make(i64(100 * i), 0, 10000)
		testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
		rig.view.current.in_flight = 1 // pretend the host still holds a submission
		if i == 0 {first = rig.view.current}
	}
	in_.camera = dg.camera_make(500, 0, 10000)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.Busy)
	testing.expect_value(t, len(rig.view.retired), 2)
	// Completion releases the oldest retired generation; the retry then succeeds.
	view_submission_done(&rig.view, Submission{frame = first})
	testing.expect_value(t, len(rig.view.retired), 1)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	for f in rig.view.retired {
		f.in_flight = 0
	}
	rig.view.current.in_flight = 0
}

@(test)
no_encoder_work_when_nothing_is_prepared :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	_, e := view_encode(&rig.view, nil, paths.Target{logical = {10, 10}, pixels = {10, 10}})
	testing.expect_value(t, e, Error.Not_Ready)
}
