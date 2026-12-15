#+build darwin
#+test
package render_consumer

// Native pixel readback for the remaining bento controls at 1x and 2x, dark and light.
// Flat fills are compared with source-over values computed here from the archived theme
// literals. Glyph shapes are only discriminated by ink counts against the exact fill, never by
// reading painter geometry. Every group carries a negative control whose different or omitted
// content must fail the same oracle.

import "core:math"
import "core:testing"
import bv "../.."
import bi "../../interaction"

Env :: struct {
	th:       bi.Bento_Theme,
	ic:       bi.Icon_Theme,
	backdrop: bi.Hsla,
	bd:       [3]int,
	scale:    int,
}

env_make :: proc(dark: bool, scale: int) -> Env {
	e: Env
	e.th = bi.theme_dark() if dark else bi.theme_light()
	e.ic = bi.icon_theme_from_bento(e.th)
	e.backdrop = BACKDROP_DARK if dark else BACKDROP_LIGHT
	e.bd = rgb8(e.backdrop)
	e.scale = scale
	return e
}

// ink counts device pixels in a logical rectangle that differ from `base` by more than tol.
ink :: proc(img: Image, r: bi.Rect, base: [3]int, tol, scale: int) -> int {
	x0, y0 := max(int(r.x * f32(scale)), 0), max(int(r.y * f32(scale)), 0)
	x1, y1 := min(int((r.x + r.w) * f32(scale)), img.w), min(int((r.y + r.h) * f32(scale)), img.h)
	n := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			i := 4 * (y * img.w + x)
			p := [3]int{int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
			if !near(p, base, tol) {
				n += 1
			}
		}
	}
	return n
}

render_env :: proc(t: ^testing.T, f: ^Fixture, e: ^Env, controls: []bv.Standalone, tip := "", tip_rect := bi.Rect{}) -> (Image, bool) {
	in_ := scene(controls, &e.th, e.backdrop)
	in_.tooltip, in_.tooltip_rect = tip, tip_rect
	return render(t, f, in_, e.scale, e.backdrop)
}

each_env :: proc(t: ^testing.T, body: proc(t: ^testing.T, f: ^Fixture, e: ^Env)) {
	f: Fixture
	if !fixture_init(t, &f) {
		return
	}
	defer fixture_destroy(&f)
	for dark in ([2]bool{true, false}) {
		for scale in 1 ..= 2 {
			e := env_make(dark, scale)
			body(t, &f, &e)
		}
	}
}

// ---------------------------------------------------------------------------
// Grip

check_grip :: proc(t: ^testing.T, f: ^Fixture, e: ^Env) {
	ctrls := [2]bv.Standalone{{kind = .Grip, rect = {20, 20, 16, 40}}, {kind = .Grip, rect = {60, 20, 16, 40}, hovered = true}}
	img, ok := render_env(t, f, e, ctrls[:])
	if !ok {
		return
	}
	idle_want := over(e.bd, e.th.text_muted, bi.GRIP_OPACITY)
	hover_want := over(e.bd, e.th.text_secondary, bi.GRIP_OPACITY)
	testing.expect(t, !near(idle_want, hover_want, 3), "oracle separates idle from hovered grip")
	for g, gi in ctrls {
		gx := g.rect.x + (g.rect.w - bi.GRIP_W) * 0.5
		gy := g.rect.y + (g.rect.h - bi.GRIP_H) * 0.5
		for row in 0 ..< bi.GRIP_ROWS {
			for col in 0 ..< bi.GRIP_COLS {
				d := bi.grip_dot(gx, gy, col, row)
				cx, cy := f64(d.x + d.w * 0.5), f64(d.y + d.h * 0.5)
				got := pixel(img, cx, cy, e.scale)
				if e.scale == 2 {
					expect_px(t, img, cx, cy, 2, hover_want if gi == 1 else idle_want, 4, "grip dot")
				} else {
					testing.expectf(t, !near(got, e.bd, 3), "grip dot (%d,%d) of grip %d has ink at 1x", col, row, gi)
				}
			}
		}
		if e.scale == 2 {
			// The gap between the two dot columns is exactly the backdrop.
			expect_px(t, img, f64(gx + 3.75), f64(gy + 1.25), 2, e.bd, 2, "grip column gap")
		}
	}
	expect_px(t, img, 48, 40, e.scale, e.bd, 0, "between grips")
	expect_px(t, img, 150, 100, e.scale, e.bd, 0, "grip sentinel")
}

@(test)
test_grip_pixels :: proc(t: ^testing.T) {
	each_env(t, check_grip)
}

// ---------------------------------------------------------------------------
// Toggle knob ends

check_toggle :: proc(t: ^testing.T, f: ^Fixture, e: ^Env) {
	ctrls := [4]bv.Standalone {
		{kind = .Toggle, rect = {20, 10, 40, 22}},
		{kind = .Toggle, rect = {70, 10, 40, 22}, selected = true},
		{kind = .Toggle, rect = {120, 10, 30, 17}, compact = true},
		{kind = .Toggle, rect = {170, 10, 30, 17}, compact = true, selected = true},
	}
	img, ok := render_env(t, f, e, ctrls[:])
	if !ok {
		return
	}
	for c, i in ctrls {
		d: f32 = 13 if c.compact else 18
		track := e.th.positive if c.selected else e.th.border
		track_px := over(e.bd, track)
		knob_px := over(track_px, bi.hsla(0, 0, 1, 0.96))
		left := f64(c.rect.x + 2 + d * 0.5)
		right := f64(c.rect.x + c.rect.w - 2 - d * 0.5)
		cy := f64(c.rect.y + c.rect.h * 0.5)
		knob_at, bare_at := (right if c.selected else left), (left if c.selected else right)
		expect_px(t, img, knob_at, cy, e.scale, knob_px, 3, "toggle knob end")
		expect_px(t, img, bare_at, cy, e.scale, track_px, 3, "toggle bare track end")
		testing.expect(t, !near(knob_px, track_px, 6), "oracle separates knob from track")
		_ = i
	}
	expect_px(t, img, 120, 100, e.scale, e.bd, 0, "toggle sentinel")
}

@(test)
test_toggle_knob_pixels :: proc(t: ^testing.T) {
	each_env(t, check_toggle)
}

// ---------------------------------------------------------------------------
// Sidebar toggle fill

check_sidebar :: proc(t: ^testing.T, f: ^Fixture, e: ^Env) {
	ctrls := [2]bv.Standalone{{kind = .Sidebar_Toggle, rect = {20, 20, 32, 28}}, {kind = .Sidebar_Toggle, rect = {70, 20, 32, 28}, collapsed = true}}
	img, ok := render_env(t, f, e, ctrls[:])
	if !ok {
		return
	}
	shell_px := over(e.bd, e.th.surface_subtle)
	pane_px := over(shell_px, e.th.text_secondary, 0.45)
	testing.expect(t, !near(shell_px, pane_px, 6), "oracle separates pane fill from shell")
	for c, i in ctrls {
		gx, gy := c.rect.x + 8, c.rect.y + 8
		want := shell_px if c.collapsed else pane_px
		expect_px(t, img, f64(gx + 3), f64(gy + 6), e.scale, want, 3, "sidebar left pane")
		expect_px(t, img, f64(gx + 11), f64(gy + 6), e.scale, shell_px, 3, "sidebar right pane")
		_ = i
	}
}

@(test)
test_sidebar_fill_pixels :: proc(t: ^testing.T) {
	each_env(t, check_sidebar)
}

// ---------------------------------------------------------------------------
// Badge

check_badge :: proc(t: ^testing.T, f: ^Fixture, e: ^Env) {
	ctrls := [4]bv.Standalone {
		{kind = .Badge, rect = {8, 10, 52, 20}, tone = .Warning, icon = .Settings},
		{kind = .Badge, rect = {66, 10, 52, 20}, tone = .Positive},
		{kind = .Badge, rect = {124, 10, 52, 20}, tone = .Positive, label = "Ok"},
		{kind = .Badge, rect = {182, 10, 52, 20}, tone = .Warning, icon = .Settings, label = "Ok"},
	}
	img, ok := render_env(t, f, e, ctrls[:])
	if !ok {
		return
	}
	for c, i in ctrls {
		col := e.th.warning if c.tone == .Warning else e.th.positive
		fill := over(e.bd, bi.with_opacity(col, 0.16))
		testing.expect(t, !near(fill, e.bd, 4), "oracle separates badge fill from backdrop")
		expect_px(t, img, f64(c.rect.x + 3), f64(c.rect.y + 10), e.scale, fill, 3, "badge fill left")
		expect_px(t, img, f64(c.rect.x + c.rect.w - 4), f64(c.rect.y + 10), e.scale, fill, 3, "badge fill right")
		icon_box := bi.Rect{c.rect.x + 7, c.rect.y + 4.5, 11, 11}
		has_icon := c.icon != .None
		n_icon := ink(img, icon_box, fill, 6, e.scale)
		if has_icon {
			testing.expectf(t, n_icon > 6, "badge %d icon ink, %d pixels", i, n_icon)
		} else if len(c.label) == 0 {
			testing.expect_value(t, n_icon, 0)
		}
		if len(c.label) > 0 {
			tx := c.rect.x + 7 + (15 if has_icon else f32(0))
			n_text := ink(img, bi.Rect{tx, c.rect.y + 2, 24, 16}, fill, 6, e.scale)
			testing.expectf(t, n_text > 3, "badge %d text ink, %d pixels", i, n_text)
		}
	}
}

@(test)
test_badge_pixels :: proc(t: ^testing.T) {
	each_env(t, check_badge)
}

// ---------------------------------------------------------------------------
// Selected border and hover states, label ink

check_button_states :: proc(t: ^testing.T, f: ^Fixture, e: ^Env) {
	ctrls := [6]bv.Standalone {
		{kind = .Icon_Button, rect = {10, 10, 40, 30}, icon = .Search},
		{kind = .Icon_Button, rect = {60, 10, 40, 30}, icon = .Search, hovered = true},
		{kind = .Icon_Button, rect = {110, 10, 40, 30}, icon = .Search, selected = true},
		{kind = .Icon_Button, rect = {160, 10, 40, 30}, icon = .Search, selected = true, hovered = true},
		{kind = .Icon_Label_Button, rect = {10, 60, 100, 28}, icon = .Search, label = "Search"},
		{kind = .Icon_Button, rect = {120, 60, 40, 28}, icon = .Search},
	}
	img, ok := render_env(t, f, e, ctrls[:])
	if !ok {
		return
	}
	fills := [4][3]int{over(e.bd, e.ic.surface_bg), over(e.bd, e.ic.hover_bg), over(e.bd, e.ic.active_bg), over(e.bd, e.ic.active_bg)}
	for i in 0 ..< 4 {
		r := ctrls[i].rect
		expect_px(t, img, f64(r.x + 4), f64(r.y + 15), e.scale, fills[i], 3, "button state fill")
	}
	testing.expect(t, !near(fills[0], fills[1], 4), "oracle separates idle from hover")
	testing.expect(t, !near(fills[1], fills[2], 4), "oracle separates hover from selected")
	// Hover never changes a selected button.
	expect_px(t, img, 164, 25, e.scale, fills[3], 3, "selected stays selected under hover (a)")
	// Selected border is the accent over the fill; idle is the subtle border.
	sel_border := over(fills[2], e.ic.active_border)
	idle_border := over(fills[0], e.ic.border)
	testing.expect(t, !near(sel_border, idle_border, 6), "oracle separates selected from idle border")
	expect_px(t, img, 110.5, 25, e.scale, sel_border, 6, "selected border")
	expect_px(t, img, 10.5, 25, e.scale, idle_border, 6, "idle border")

	// Label ink: the labelled button has glyphs right of its icon, the icon-only one has none.
	label_box := bi.Rect{10 + 30, 60 + 6, 60, 16}
	icon_only := bi.Rect{120 + 30, 60 + 6, 8, 16}
	plain := over(e.bd, e.ic.surface_bg)
	n_label := ink(img, label_box, plain, 6, e.scale)
	n_empty := ink(img, icon_only, plain, 6, e.scale)
	testing.expectf(t, n_label > 10, "label ink, %d pixels", n_label)
	testing.expect_value(t, n_empty, 0)
	n_icon_a := ink(img, bi.Rect{10 + 9, 60 + 7, 14, 14}, plain, 6, e.scale)
	n_icon_b := ink(img, bi.Rect{120 + 12.5, 60 + 6.5, 15, 15}, plain, 6, e.scale)
	testing.expectf(t, n_icon_a > 8 && n_icon_b > 8, "icons present: %d %d", n_icon_a, n_icon_b)
}

@(test)
test_button_state_pixels :: proc(t: ^testing.T) {
	each_env(t, check_button_states)
}

// ---------------------------------------------------------------------------
// Stat tile, header

check_stat_tile :: proc(t: ^testing.T, f: ^Fixture, e: ^Env) {
	ctrls := [2]bv.Standalone {
		{kind = .Stat_Tile, rect = {10, 10, 100, 80}, title = "Title", label = "42", detail = "more"},
		{kind = .Stat_Tile, rect = {120, 10, 100, 80}, title = "Title", label = "42"},
	}
	img, ok := render_env(t, f, e, ctrls[:])
	if !ok {
		return
	}
	fill := over(e.bd, e.th.surface_subtle)
	for c, i in ctrls {
		r := c.rect
		expect_px(t, img, f64(r.x + 4), f64(r.y + 40), e.scale, fill, 3, "tile fill")
		title_n := ink(img, bi.Rect{r.x + 13, r.y + 11, 40, 16}, fill, 6, e.scale)
		value_n := ink(img, bi.Rect{r.x + 13, r.y + 29, 40, 28}, fill, 6, e.scale)
		detail_n := ink(img, bi.Rect{r.x + 13, r.y + 59, 60, 16}, fill, 6, e.scale)
		testing.expectf(t, title_n > 3 && value_n > 6, "tile %d title/value ink %d/%d", i, title_n, value_n)
		if len(c.detail) > 0 {
			testing.expectf(t, detail_n > 3, "tile detail ink %d", detail_n)
		} else {
			testing.expect_value(t, detail_n, 0)
		}
	}
}

@(test)
test_stat_tile_pixels :: proc(t: ^testing.T) {
	each_env(t, check_stat_tile)
}

check_header :: proc(t: ^testing.T, f: ^Fixture, e: ^Env) {
	ctrls := [1]bv.Standalone{{kind = .Header, rect = {10, 10, 220, 20}, label = "Title", detail = "Sub"}}
	img, ok := render_env(t, f, e, ctrls[:])
	if !ok {
		return
	}
	// Left title, right-aligned subtitle, nothing painted in between or around.
	left := ink(img, bi.Rect{10, 10, 60, 20}, e.bd, 6, e.scale)
	right := ink(img, bi.Rect{170, 10, 60, 20}, e.bd, 6, e.scale)
	mid := ink(img, bi.Rect{80, 10, 80, 20}, e.bd, 0, e.scale)
	testing.expectf(t, left > 6 && right > 3, "header ink %d/%d", left, right)
	testing.expect_value(t, mid, 0)
	// The subtitle ends at the right edge: its rightmost ink sits close to x = 230.
	last := 0.0
	for x in 0 ..< 240 * e.scale {
		for y in 10 * e.scale ..< 30 * e.scale {
			i := 4 * (y * img.w + x)
			if !near({int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}, e.bd, 6) {
				last = max(last, f64(x + 1) / f64(e.scale))
			}
		}
	}
	testing.expectf(t, last > 224 && last <= 230.5, "subtitle right edge at %v", last)
	expect_px(t, img, 120, 20, e.scale, e.bd, 0, "header has no fill")
	expect_px(t, img, 120, 60, e.scale, e.bd, 0, "below the header")
}

@(test)
test_header_pixels :: proc(t: ^testing.T) {
	each_env(t, check_header)
}

// ---------------------------------------------------------------------------
// Opaque tooltip over a translucent tile

check_tooltip :: proc(t: ^testing.T, f: ^Fixture, e: ^Env) {
	ctrls := [1]bv.Standalone{{kind = .Stat_Tile, rect = {10, 10, 100, 80}, title = "Title", label = "42", detail = "more"}}
	tip := bi.Rect{30, 30, 70, 22}
	img, ok := render_env(t, f, e, ctrls[:], "Tip", tip)
	if !ok {
		return
	}
	testing.expect_value(t, e.ic.tooltip_bg.a, f32(1))
	opaque := rgb8(e.ic.tooltip_bg)
	tile := over(e.bd, e.th.surface_subtle)
	translucent := over(tile, e.th.surface_elevated)
	_ = translucent
	// Opacity control: the same tooltip over the bare backdrop shows the same colour, so
	// nothing of the tile shows through it.
	bare, bare_ok := render_env(t, f, e, nil, "Tip", tip)
	if !bare_ok {
		return
	}
	testing.expectf(t, near(pixel(bare, 34, 41, e.scale), pixel(img, 34, 41, e.scale), 2), "tooltip over tile %v equals over backdrop %v", pixel(img, 34, 41, e.scale), pixel(bare, 34, 41, e.scale))
	expect_px(t, img, 34, 41, e.scale, opaque, 2, "tooltip over tile")
	expect_px(t, img, 96, 41, e.scale, opaque, 2, "tooltip right end")
	expect_px(t, img, 14, 70, e.scale, tile, 3, "tile beside tooltip")
	// Where the tooltip hangs off the tile the backdrop shows around it.
	expect_px(t, img, 28, 41, e.scale, tile, 3, "left of tooltip, still over the tile")
	n := ink(img, bi.Rect{39, 35, 40, 12}, opaque, 8, e.scale)
	testing.expectf(t, n > 3, "tooltip text ink %d", n)
}

@(test)
test_tooltip_opaque_pixels :: proc(t: ^testing.T) {
	each_env(t, check_tooltip)
}

// ---------------------------------------------------------------------------
// Spinner phases

check_spinner :: proc(t: ^testing.T, f: ^Fixture, e: ^Env) {
	mk :: proc(phase: f32) -> [1]bv.Standalone {
		return {{kind = .Spinner, rect = {20, 20, 120, 30}, label = "Go", phase = phase}}
	}
	a, b := mk(0), mk(math.PI)
	img0, ok0 := render_env(t, f, e, a[:])
	img0b, ok0b := render_env(t, f, e, a[:])
	img1, ok1 := render_env(t, f, e, b[:])
	if !(ok0 && ok0b && ok1) {
		return
	}
	box := bi.Rect{20, 20, 120, 30}
	n0 := ink(img0, box, e.bd, 6, e.scale)
	testing.expectf(t, n0 > 20, "spinner ink %d", n0)
	differ := 0
	for i in 0 ..< len(img0.px) {
		if img0.px[i] != img0b.px[i] {
			testing.fail_now(t, "same phase rendered twice differs")
		}
	}
	for i := 0; i < len(img0.px); i += 4 {
		if !near({int(img0.px[i]), int(img0.px[i + 1]), int(img0.px[i + 2])}, {int(img1.px[i]), int(img1.px[i + 1]), int(img1.px[i + 2])}, 6) {
			differ += 1
		}
	}
	testing.expectf(t, differ > 8 * e.scale, "arc phases differ by only %d pixels", differ)
}

@(test)
test_spinner_phase_pixels :: proc(t: ^testing.T) {
	each_env(t, check_spinner)
}

// ---------------------------------------------------------------------------
// Clipped text glyphs

check_clipped_text :: proc(t: ^testing.T, f: ^Fixture, e: ^Env) {
	ctrls := [2]bv.Standalone {
		{kind = .Label, rect = {20, 20, 200, 20}, clip = {20, 20, 50, 20}, label = "Clipped glyph run that is long"},
		{kind = .Label, rect = {20, 60, 200, 20}, label = "Clipped glyph run that is long"},
	}
	img, ok := render_env(t, f, e, ctrls[:])
	if !ok {
		return
	}
	inside := ink(img, bi.Rect{20, 20, 50, 20}, e.bd, 6, e.scale)
	outside := ink(img, bi.Rect{70, 20, 150, 20}, e.bd, 0, e.scale)
	free_inside := ink(img, bi.Rect{20, 60, 50, 20}, e.bd, 6, e.scale)
	free_outside := ink(img, bi.Rect{70, 60, 150, 20}, e.bd, 6, e.scale)
	testing.expectf(t, inside > 6, "ink inside the clip %d", inside)
	testing.expect_value(t, outside, 0)
	// The unclipped twin proves the text really reaches past the clip edge.
	testing.expectf(t, free_inside > 6 && free_outside > 20, "unclipped twin ink %d/%d", free_inside, free_outside)
}

@(test)
test_clipped_text_pixels :: proc(t: ^testing.T) {
	each_env(t, check_clipped_text)
}

// ---------------------------------------------------------------------------
// Oracle failure controls: omitting or swapping content must fail the same probes

@(test)
test_oracle_rejects_omitted_and_swapped :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {
		return
	}
	defer fixture_destroy(&f)
	for scale in 1 ..= 2 {
		e := env_make(true, scale)
		on := [1]bv.Standalone{{kind = .Toggle, rect = {20, 10, 40, 22}, selected = true}}
		off := [1]bv.Standalone{{kind = .Toggle, rect = {20, 10, 40, 22}}}
		img_on, ok1 := render_env(t, &f, &e, on[:])
		img_off, ok2 := render_env(t, &f, &e, off[:])
		img_none, ok3 := render_env(t, &f, &e, nil)
		if !(ok1 && ok2 && ok3) {
			return
		}
		track_on := over(e.bd, e.th.positive)
		knob_on := over(track_on, bi.hsla(0, 0, 1, 0.96))
		matches :: proc(img: Image, e: ^Env, want: [3]int) -> bool {
			return near(pixel(img, 20 + 40 - 2 - 9, 21, e.scale), want, 3) && near(pixel(img, 20 + 7, 21, e.scale), over(e.bd, e.th.positive), 3)
		}
		testing.expect(t, matches(img_on, &e, knob_on), "control: the real checked toggle passes")
		testing.expect(t, !matches(img_off, &e, knob_on), "unchecked toggle (swap) must fail the checked oracle")
		testing.expect(t, !matches(img_none, &e, knob_on), "omitted toggle must fail the checked oracle")
		// Theme swap: the light theme's positive track under the dark oracle.
		el := env_make(false, scale)
		img_light, ok4 := render_env(t, &f, &el, on[:])
		if ok4 {
			testing.expect(t, !matches(img_light, &e, knob_on), "swapped theme must fail the dark oracle")
		}
	}
}

// ---------------------------------------------------------------------------
// Drag preview through a real bi.View: placeholder skeleton bars, floating chip, layering

@(test)
test_drag_placeholder_chip_and_ghost :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {
		return
	}
	defer fixture_destroy(&f)
	v: bi.View
	if !testing.expect_value(t, bi.view_init(&v, bi.Config{max_panels = 4}, context.allocator), bi.Status.Ok) {
		return
	}
	defer bi.view_destroy(&v)
	bv.painter_attach(&f.p, &v)
	defer bv.painter_detach(&v)
	panels := [2]bi.Panel{{id = 1, height = 100, title = "One"}, {id = 2, height = 100, title = "Two"}}
	tools := [1]bi.Item{{kind = .Icon_Button, id = 1, icon = .Search}}
	for dark in ([2]bool{true, false}) {
		for scale in 1 ..= 2 {
			e := env_make(dark, scale)
			th := e.th
			ic := e.ic
			testing.expect_value(t, bi.view_load(&v, bi.Content{panels = panels[:], toolbar = tools[:]}).status, bi.Status.Ok)
			testing.expect_value(t, bi.view_set_theme(&v, th), bi.Status.Ok)
			testing.expect_value(t, bi.view_set_icon_theme(&v, ic), bi.Status.Ok)
			m := bi.View_Metrics{width = W, height = H, margin = 8, scale = f32(scale), min_column_width = 100, column_gap = 8, row_gap = 8}
			testing.expect_value(t, bi.view_resize(&v, m).status, bi.Status.Ok)
			input := bv.Scene_Input{view = &v, background = e.backdrop, has_background = true}

			grip, found := bi.view_slot_rect(&v, bi.Key{scope = .Panel, has_panel = true, panel = 1, role = .Grip})
			if !testing.expect(t, found, "grip") {
				return
			}
			tool, tool_found := bi.view_slot_rect(&v, bi.Key{scope = .Toolbar, role = .Icon_Button, local = 1})
			testing.expect(t, tool_found, "toolbar button")
			base, ok := render(t, &f, input, scale, e.backdrop)
			if !ok {
				return
			}
			gx, gy := f64(grip.x + grip.w * 0.5), f64(grip.y + grip.h * 0.5)
			_ = bi.view_route(&v, bi.Pointer_Event{kind = .Move, x = gx, y = gy})
			_ = bi.view_route(&v, bi.Pointer_Event{kind = .Down, x = gx, y = gy})
			// Carry over the second card.
			s0, s0ok := bi.view_snapshot(&v)
			if !testing.expect(t, s0ok && len(s0.panels) > 1, "second card visible") {
				return
			}
			c2 := bi.rect_offset(s0.panels[1].cell, s0.origin.x, s0.origin.y)
			c2 = bi.rect_intersect(c2, s0.viewport)
			// Keep the short "One" chip left of all skeleton probes.
			px, py := f64(c2.x + 40), f64(c2.y + c2.h * 0.5)
			_ = bi.view_route(&v, bi.Pointer_Event{kind = .Drag, x = px - 2, y = py - 2})
			_ = bi.view_route(&v, bi.Pointer_Event{kind = .Drag, x = px, y = py})
			snap, valid := bi.view_snapshot(&v)
			if !testing.expect(t, valid && snap.dragging && snap.has_ghost, "drag preview") {
				return
			}
			ghost := snap.ghost
			drag, ok2 := render(t, &f, input, scale, e.backdrop)
			if !ok2 {
				return
			}

			// Placeholder: three skeleton bars of 0.72, 0.52 and 0.85 of the inner width.
			found_ph := false
			for pl in snap.panels {
				if !pl.placeholder {
					continue
				}
				found_ph = true
				cell := bi.rect_offset(pl.cell, snap.origin.x, snap.origin.y)
				ix, iw := cell.x + 16, cell.w - 32
				fracs := [3]f32{0.72, 0.52, 0.85}
				y := cell.y + 46
				for fr, i in fracs {
					yc := f64(y + 5)
					inside := f64(ix + iw * fr - 8)
					beyond := f64(ix + iw * fr + 6)
					gap_y := f64(y + 14)
					testing.expectf(t, inside > f64(ghost.x + 70) || beyond < f64(ghost.x) || yc > f64(ghost.y + 32) || gap_y < f64(ghost.y), "chip %v clear of %v,%v..%v,%v", ghost, inside, yc, beyond, gap_y)
					bar := pixel(drag, inside, yc, scale)
					after := pixel(drag, beyond, yc, scale)
					gap := pixel(drag, inside, gap_y, scale)
					testing.expectf(t, !near(bar, gap, 3), "skeleton bar %d differs from the gap: %v vs %v", i, bar, gap)
					testing.expectf(t, near(after, gap, 3), "skeleton bar %d ends at its fraction: %v vs %v", i, after, gap)
					y += 18
				}
			}
			testing.expectf(t, found_ph, "placeholder cell present in the snapshot (target=%v panels=%v viewport=%v)", snap.has_target, snap.panels, snap.viewport)

			// Floating chip: pixels inside differ from the same place before the drag.
			cx, cy := f64(ghost.x + 8), f64(ghost.y + 16)
			// Move only the chip within the same target to measure its actual backdrop.
			_ = bi.view_route(&v, bi.Pointer_Event{kind = .Drag, x = px + 80, y = py})
			shifted, shift_ok := render(t, &f, input, scale, e.backdrop)
			if !shift_ok {
				return
			}
			under := pixel(shifted, cx, cy, scale)
			fill := over(under, th.surface_elevated)
			testing.expectf(t, near(pixel(drag, cx, cy, scale), fill, 2) && !near(under, fill, 1), "chip at %v,%v actual=%v expected=%v below=%v", cx, cy, pixel(drag, cx, cy, scale), fill, under)
			_ = bi.view_route(&v, bi.Pointer_Event{kind = .Drag, x = px, y = py})

			// Layering over the toolbar: the chip is the last thing painted, so moving the
			// pointer onto the toolbar button puts chip fill above the button glyph area.
			if tool_found {
				tx, ty := f64(tool.x + tool.w * 0.5), f64(tool.y + tool.h * 0.5)
				_ = bi.view_route(&v, bi.Pointer_Event{kind = .Drag, x = tx, y = ty})
				snap2, ok_snap := bi.view_snapshot(&v)
				if ok_snap && snap2.has_ghost {
					// Shift the pointer so the chip probe lands inside the button's flat interior.
					tx += f64((tool.x + 4) - (snap2.ghost.x + 8))
					ty += f64((tool.y + 10) - (snap2.ghost.y + 16))
					_ = bi.view_route(&v, bi.Pointer_Event{kind = .Drag, x = tx, y = ty})
					snap2, ok_snap = bi.view_snapshot(&v)
				}
				if testing.expect(t, ok_snap && snap2.has_ghost, "ghost over toolbar") {
					over_tool, ok3 := render(t, &f, input, scale, e.backdrop)
					if !ok3 {
						return
					}
					g := snap2.ghost
					// The chip is a 32-high label pill at the ghost origin, not the whole ghost rect.
					probe_x, probe_y := f64(g.x + 8), f64(g.y + 16)
					testing.expectf(t, f32(probe_x) > tool.x && f32(probe_x) < tool.x + tool.w && f32(probe_y) > tool.y && f32(probe_y) < tool.y + tool.h, "probe %v,%v inside toolbar button %v", probe_x, probe_y, tool)
					base_px := pixel(base, probe_x, probe_y, scale)
					// The scene's own toolbar compositing is the base; the layering oracle below is
					// relative to the pixel actually rendered before the drag.
					actual := pixel(over_tool, probe_x, probe_y, scale)
					testing.expectf(t, near(actual, over(base_px, th.surface_elevated), 2) && !near(actual, base_px, 2), "ghost is layered above the toolbar and cards (ghost=%v probe=%v,%v)", g, probe_x, probe_y)
				}
			}
			_ = bi.view_cancel(&v, .Escape)
			after_cancel, ok4 := render(t, &f, input, scale, e.backdrop)
			if !ok4 {
				return
			}
			// Cancel restores the baseline picture exactly.
			same := 0
			for b, i in base.px {
				if after_cancel.px[i] == b {
					same += 1
				}
			}
			testing.expect_value(t, same, len(base.px))
		}
	}
}
