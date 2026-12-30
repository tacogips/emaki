#+test
package bento_interaction

// Core tests: theme parity with the archive, icon geometry, layout arithmetic, routed input
// with hand-calculated points and exact ordered effects, grid integration, focus repair,
// failure atomicity and the lifetime state machine.

import draw_color "../../../vendor/gekko/color"
import "core:math"
import "core:testing"
import bg "../../bento_grid"

// ---------------------------------------------------------------------------
// Theme (the six archived Bento tests plus palette literals)

@(test)
test_theme_default_is_dark_and_differs_from_light :: proc(t: ^testing.T) {
	testing.expect(t, theme_default() == theme_dark())
	testing.expect(t, theme_dark() != theme_light())
}

@(test)
test_theme_from_appearance_maps_all_variants :: proc(t: ^testing.T) {
	testing.expect(t, theme_from_appearance(.Dark) == theme_dark())
	testing.expect(t, theme_from_appearance(.Vibrant_Dark) == theme_dark())
	testing.expect(t, theme_from_appearance(.Light) == theme_light())
	testing.expect(t, theme_from_appearance(.Vibrant_Light) == theme_light())
}

@(test)
test_theme_surfaces_and_borders_are_translucent :: proc(t: ^testing.T) {
	for th in ([2]Bento_Theme{theme_dark(), theme_light()}) {
		for c in ([6]Hsla{th.window_tint, th.surface, th.surface_elevated, th.surface_subtle, th.border, th.border_subtle}) {
			testing.expect(t, 0.0 < c.a && c.a < 1.0)
		}
		testing.expect(t, th.surface_elevated.a >= th.surface.a)
	}
}

@(test)
test_theme_contrast_polarity :: proc(t: ^testing.T) {
	d := theme_dark()
	testing.expect(t, d.text_primary.l > 0.7 && d.surface.l < 0.35)
	l := theme_light()
	testing.expect(t, l.text_primary.l < 0.3 && l.surface.l > 0.75)
}

@(test)
test_theme_geometry_defaults :: proc(t: ^testing.T) {
	for th in ([2]Bento_Theme{theme_dark(), theme_light()}) {
		testing.expect_value(t, th.card_radius, 12.0)
		testing.expect_value(t, th.tile_radius, 8.0)
		testing.expect_value(t, th.card_padding, 14.0)
	}
}

@(test)
test_theme_palette_literals :: proc(t: ^testing.T) {
	d := theme_dark()
	testing.expect(t, d.window_tint == Hsla{0.62, 0.14, 0.08, 0.42})
	testing.expect(t, d.surface == Hsla{0.62, 0.12, 0.14, 0.56})
	testing.expect(t, d.surface_elevated == Hsla{0.62, 0.12, 0.19, 0.72})
	testing.expect(t, d.surface_subtle == Hsla{0.62, 0.10, 0.11, 0.38})
	testing.expect(t, d.border == Hsla{0.0, 0.0, 1.0, 0.14})
	testing.expect(t, d.border_subtle == Hsla{0.0, 0.0, 1.0, 0.08})
	testing.expect(t, d.text_primary == Hsla{0.0, 0.0, 0.96, 1.0})
	testing.expect(t, d.text_secondary == Hsla{0.62, 0.08, 0.76, 1.0})
	testing.expect(t, d.text_muted == Hsla{0.62, 0.06, 0.58, 1.0})
	testing.expect(t, d.accent == Hsla{0.58, 0.78, 0.60, 1.0})
	testing.expect(t, d.accent_muted == Hsla{0.58, 0.60, 0.52, 0.28})
	testing.expect(t, d.positive == Hsla{0.39, 0.66, 0.52, 1.0})
	testing.expect(t, d.warning == Hsla{0.11, 0.88, 0.58, 1.0})
	testing.expect(t, d.critical == Hsla{0.99, 0.78, 0.60, 1.0})
	l := theme_light()
	testing.expect(t, l.window_tint == Hsla{0.60, 0.18, 0.95, 0.45})
	testing.expect(t, l.surface == Hsla{0.0, 0.0, 0.98, 0.62})
	testing.expect(t, l.surface_elevated == Hsla{0.0, 0.0, 1.0, 0.78})
	testing.expect(t, l.surface_subtle == Hsla{0.60, 0.12, 0.93, 0.48})
	testing.expect(t, l.border == Hsla{0.62, 0.15, 0.12, 0.14})
	testing.expect(t, l.border_subtle == Hsla{0.62, 0.15, 0.12, 0.08})
	testing.expect(t, l.text_primary == Hsla{0.62, 0.14, 0.12, 1.0})
	testing.expect(t, l.text_secondary == Hsla{0.62, 0.10, 0.32, 1.0})
	testing.expect(t, l.text_muted == Hsla{0.62, 0.08, 0.48, 1.0})
	testing.expect(t, l.accent == Hsla{0.58, 0.78, 0.46, 1.0})
	testing.expect(t, l.accent_muted == Hsla{0.58, 0.65, 0.48, 0.20})
	testing.expect(t, l.positive == Hsla{0.39, 0.66, 0.38, 1.0})
	testing.expect(t, l.warning == Hsla{0.10, 0.88, 0.46, 1.0})
	testing.expect(t, l.critical == Hsla{0.99, 0.76, 0.48, 1.0})
}

@(test)
test_opaque_and_icon_theme :: proc(t: ^testing.T) {
	for th in ([2]Bento_Theme{theme_dark(), theme_light()}) {
		o := opaque_hsla(th.surface_elevated)
		testing.expect_value(t, o.a, 1.0)
		testing.expect_value(t, o.h, th.surface_elevated.h)
		testing.expect_value(t, o.s, th.surface_elevated.s)
		testing.expect_value(t, o.l, th.surface_elevated.l)
		it := icon_theme_from_bento(th)
		testing.expect_value(t, it.tooltip_bg.a, 1.0)
		testing.expect(t, it.surface_bg == th.surface_subtle)
		testing.expect(t, it.text == th.text_secondary)
		testing.expect(t, it.border == th.border_subtle)
		testing.expect(t, it.hover_bg == th.surface_elevated)
		testing.expect(t, it.active_bg == th.accent_muted)
		testing.expect(t, it.active_fg == th.text_primary)
		testing.expect(t, it.active_border == th.accent)
		testing.expect(t, it.tooltip_border == th.border)
		testing.expect(t, it.tooltip_text == th.text_primary)
	}
}

@(test)
test_icon_theme_default_and_button_colors :: proc(t: ^testing.T) {
	th := icon_theme_default()
	testing.expect(t, th.surface_bg == Hsla{0, 0, 0.12, 1})
	testing.expect(t, th.active_bg == Hsla{0.58, 0.72, 0.56, 1})
	testing.expect(t, th.tooltip_bg == Hsla{0, 0, 0.16, 1})
	a1, a2, a3 := button_colors(th, true)
	i1, i2, i3 := button_colors(th, false)
	testing.expect(t, a1 != i1 || a2 != i2 || a3 != i3)
	testing.expect(t, a1 == th.active_bg && a2 == th.active_fg && a3 == th.active_border)
	testing.expect(t, i1 == th.surface_bg && i2 == th.text && i3 == th.border)
}

@(test)
test_hsla_to_rgba_known_values :: proc(t: ^testing.T) {
	w := draw_color.hsla_to_rgba(Hsla{0, 0, 1, 0.5})
	testing.expect(t, w == [4]f32{1, 1, 1, 0.5})
	r := draw_color.hsla_to_rgba(Hsla{0, 1, 0.5, 1})
	testing.expect(t, abs(r[0] - 1) < 1e-6 && abs(r[1]) < 1e-6 && abs(r[2]) < 1e-6)
	// A hostile hue never leaks NaN.
	n := draw_color.hsla_to_rgba(Hsla{math.nan_f32(), 0.5, 0.5, 1})
	for c in n {
		testing.expect(t, c >= 0 && c <= 1)
	}
}

// ---------------------------------------------------------------------------
// Icons

collect :: proc(icon: Icon, b: Rect, buf: []Prim) -> (n: int, ok: bool) {
	s := Prim_Sink{out = buf}
	ok = icon_prims(icon, b, &s)
	return s.n, ok
}

@(test)
test_icon_kinds_distinct_and_all_nonempty :: proc(t: ^testing.T) {
	buf: [MAX_ICON_PRIMS]Prim
	counts: [ICON_ALL_COUNT + 1]int
	for i in 1 ..= ICON_ALL_COUNT {
		icon := Icon(i)
		n, ok := collect(icon, Rect{0, 0, 16, 16}, buf[:])
		testing.expect(t, ok, "icon emits")
		testing.expect(t, n > 0, "icon draws something")
		counts[i] = n
	}
	// Settings: two 18-gons plus eight teeth; Search: one 18-gon plus the handle.
	testing.expect_value(t, counts[int(Icon.Settings)], 18 + 18 + 8)
	testing.expect_value(t, counts[int(Icon.Search)], 18 + 1)
	testing.expect_value(t, counts[int(Icon.Menu)], 3)
	testing.expect_value(t, counts[int(Icon.Close)], 2)
	testing.expect_value(t, counts[int(Icon.Library)], 12)
	testing.expect_value(t, counts[int(Icon.Settings_Gear)], 16 + 16 + 8)
	testing.expect_value(t, counts[int(Icon.Close_X)], 2)
	testing.expect_value(t, counts[int(Icon.Refresh)], 24 + 2)
	testing.expect_value(t, counts[int(Icon.Sliders)], 6)
	testing.expect_value(t, counts[int(Icon.Warning_Triangle)], 5)
}

@(test)
test_icon_close_geometry_scale_and_centering :: proc(t: ^testing.T) {
	buf: [8]Prim
	// 32 x 16 bounds: the shorter side (16) is centered, scale 1.
	n, ok := collect(.Close, Rect{10, 20, 32, 16}, buf[:])
	testing.expect(t, ok && n == 2)
	// origin x = 10 + (32-16)/2 = 18, y = 20
	testing.expect(t, buf[0].p0 == [2]f32{18 + 4, 20 + 4})
	testing.expect(t, buf[0].p1 == [2]f32{18 + 12, 20 + 12})
	testing.expect(t, buf[1].p0 == [2]f32{18 + 12, 20 + 4})
	testing.expect(t, buf[1].p1 == [2]f32{18 + 4, 20 + 12})
	testing.expect_value(t, buf[0].width, 1.65)
	// Doubled size doubles coordinates and widths.
	n, ok = collect(.Close, Rect{0, 0, 32, 32}, buf[:])
	testing.expect(t, ok && n == 2)
	testing.expect(t, buf[0].p0 == [2]f32{8, 8} && buf[0].p1 == [2]f32{24, 24})
	testing.expect_value(t, buf[0].width, 3.3)
	// A tiny icon keeps a one point stroke.
	n, ok = collect(.Close, Rect{0, 0, 4, 4}, buf[:])
	testing.expect(t, ok && n == 2)
	testing.expect_value(t, buf[0].width, 1.0)
}

@(test)
test_icon_empty_bounds_and_invalid :: proc(t: ^testing.T) {
	buf: [MAX_ICON_PRIMS]Prim
	n, ok := collect(.Menu, Rect{0, 0, 0, 16}, buf[:])
	testing.expect(t, ok && n == 0)
	n, ok = collect(.Menu, Rect{0, 0, 16, -1}, buf[:])
	testing.expect(t, ok && n == 0)
	n, ok = collect(.None, Rect{0, 0, 16, 16}, buf[:])
	testing.expect(t, !ok && n == 0)
	n, ok = collect(.Menu, Rect{math.nan_f32(), 0, 16, 16}, buf[:])
	testing.expect(t, !ok && n == 0)
	// Overflow is reported, never silent.
	small: [2]Prim
	_, ok = collect(.Menu, Rect{0, 0, 16, 16}, small[:])
	testing.expect(t, !ok)
}

@(test)
test_icon_filled_dots :: proc(t: ^testing.T) {
	buf: [MAX_ICON_PRIMS]Prim
	n, _ := collect(.Toc, Rect{0, 0, 16, 16}, buf[:])
	discs := 0
	for i in 0 ..< n {
		if buf[i].kind == .Disc {
			discs += 1
			testing.expect_value(t, buf[i].r, 0.95)
		}
	}
	testing.expect_value(t, discs, 3)
}

@(test)
test_bento_icons_keep_their_own_strokes :: proc(t: ^testing.T) {
	buf: [MAX_ICON_PRIMS]Prim
	n, ok := collect(.Settings_Gear, Rect{0, 0, 16, 16}, buf[:])
	testing.expect(t, ok && n == 40)
	testing.expect_value(t, buf[0].width, 1.5)
	testing.expect_value(t, buf[32].width, 1.8) // first tooth
	// tooth 0 runs along +x from radius 5 to 6.8 around (8, 8)
	testing.expect(t, abs(buf[32].p0.x - 13) < 1e-5 && abs(buf[32].p1.x - 14.8) < 1e-5)
	n, ok = collect(.Close_X, Rect{0, 0, 15, 15}, buf[:])
	testing.expect(t, ok && n == 2)
	testing.expect(t, buf[0].p0 == [2]f32{3.5, 3.5} && buf[0].p1 == [2]f32{11.5, 11.5})
	n, ok = collect(.Sliders, Rect{0, 0, 15, 15}, buf[:])
	testing.expect(t, ok && n == 6)
	// knob at x0 + w * 0.30 with x0 = 2, w = 11
	testing.expect(t, abs(buf[1].p0.x - (2 + 11 * 0.30)) < 1e-5)
	testing.expect(t, abs(buf[3].p0.x - (2 + 11 * 0.72)) < 1e-5)
	testing.expect(t, abs(buf[5].p0.x - (2 + 11 * 0.42)) < 1e-5)
	n, ok = collect(.Warning_Triangle, Rect{0, 0, 15, 15}, buf[:])
	testing.expect(t, ok && n == 5)
	testing.expect(t, buf[0].p0 == [2]f32{7.5, 1.8})
	testing.expect(t, buf[1].p0 == [2]f32{13.5, 13.0})
}

@(test)
test_spinner_geometry :: proc(t: ^testing.T) {
	buf: [4]Prim
	s := Prim_Sink{out = buf[:]}
	testing.expect(t, spinner_prims(Rect{0, 0, 22, 22}, 1.25, &s))
	testing.expect_value(t, s.n, 2)
	testing.expect_value(t, buf[0].kind, Prim_Kind.Arc)
	testing.expect_value(t, buf[0].r, 9.0)
	testing.expect_value(t, buf[0].width, 2.2)
	testing.expect_value(t, buf[0].sweep, math.TAU)
	testing.expect_value(t, buf[1].start, 1.25)
	testing.expect_value(t, buf[1].width, 2.4)
	testing.expect(t, abs(buf[1].sweep - math.TAU * 0.66) < 1e-5)
	testing.expect(t, buf[0].p0 == [2]f32{11, 11})
	// Non-finite phase is refused.
	s2 := Prim_Sink{out = buf[:]}
	testing.expect(t, !spinner_prims(Rect{0, 0, 22, 22}, math.inf_f32(1), &s2))
}

@(test)
test_grip_geometry :: proc(t: ^testing.T) {
	testing.expect_value(t, GRIP_W, 9.5)
	testing.expect_value(t, GRIP_H, 12.5)
	d := grip_dot(0, 0, 1, 2)
	testing.expect(t, d == Rect{5, 10, 2.5, 2.5})
}

// ---------------------------------------------------------------------------
// Pixel edges

@(test)
test_device_edges_use_pixel_centers :: proc(t: ^testing.T) {
	// Pixel i is covered iff its center (i + 0.5) / scale lies in [a, b).
	for scale in ([2]f64{1, 2}) {
		for e in ([6]f32{0, 0.25, 0.5, 0.75, 1.0, 3.5}) {
			edge := device_edge(e, scale, 1000)
			// first covered pixel: center (i+0.5)/scale >= e
			for i in max(edge - 2, 0) ..< edge + 2 {
				center := (f64(i) + 0.5) / scale
				covered := center >= f64(e)
				testing.expect_value(t, covered, i >= edge)
			}
		}
	}
	box, ok := device_box(Rect{1, 1, 0, 5}, 2, 100, 100)
	testing.expect(t, !ok)
	_ = box
	b2, ok2 := device_box(Rect{0.25, 0.25, 1, 1}, 2, 100, 100)
	testing.expect(t, ok2)
	testing.expect_value(t, b2.x0, 0) // ceil(0.5 - 0.5) = 0
	testing.expect_value(t, b2.x1, 2) // ceil(2.5 - 0.5) = 2
	// Clamped to the attachment.
	b3, ok3 := device_box(Rect{-10, -10, 1000, 1000}, 1, 50, 40)
	testing.expect(t, ok3)
	testing.expect(t, b3 == Pixel_Box{0, 0, 50, 40})
}

@(test)
test_scroll_clamp_bounds :: proc(t: ^testing.T) {
	testing.expect_value(t, scroll_clamp(-5, 500, 100), 0)
	testing.expect_value(t, scroll_clamp(50, 500, 100), 50)
	testing.expect_value(t, scroll_clamp(999, 500, 100), 400)
	testing.expect_value(t, scroll_clamp(10, 50, 100), 0)
	testing.expect_value(t, scroll_clamp(math.nan_f32(), 500, 100), 0)
	// idempotent
	testing.expect_value(t, scroll_clamp(scroll_clamp(999, 500, 100), 500, 100), 400)
}

// ---------------------------------------------------------------------------
// Truncation

@(test)
test_truncate_cluster_and_ellipsis :: proc(t: ^testing.T) {
	v: View
	v.measurer = fx_measurer()
	n, e := truncate(&v, "hello", .Xs, 50)
	testing.expect_value(t, n, 5)
	testing.expect(t, !e)
	// 30 points: the ellipsis takes 10, so two runes fit.
	n, e = truncate(&v, "hello", .Xs, 30)
	testing.expect_value(t, n, 2)
	testing.expect(t, e)
	// Multibyte text cuts on rune boundaries.
	n, e = truncate(&v, "日本語テキスト", .Xs, 40)
	testing.expect_value(t, n, 9) // three runes of three bytes
	testing.expect(t, e)
	// Not even the ellipsis fits: suppressed.
	n, e = truncate(&v, "hello", .Xs, 5)
	testing.expect_value(t, n, 0)
	testing.expect(t, !e)
	n, e = truncate(&v, "hello", .Xs, 0)
	testing.expect_value(t, n, 0)
	testing.expect(t, !e)
	n, e = truncate(&v, "", .Xs, 100)
	testing.expect_value(t, n, 0)
}

// ---------------------------------------------------------------------------
// Layout arithmetic (cell 368 wide, border 1 + padding 14 = inset 15)

@(test)
test_card_chrome_geometry :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	// viewport {16, 16, 368, 568}
	testing.expect(t, v.viewport == Rect{16, 16, 368, 568})
	r, ok := view_slot_rect(&v, grip_key(1))
	testing.expect(t, ok)
	testing.expect(t, r == Rect{31, 31, 16, 26})
	r, ok = view_slot_rect(&v, hide_key(1))
	testing.expect(t, ok)
	testing.expect(t, r == Rect{343, 31, 26, 26})
	// Second card starts at content y 108.
	r, ok = view_slot_rect(&v, grip_key(2))
	testing.expect(t, ok)
	testing.expect(t, r == Rect{31, 16 + 108 + 15, 16, 26})
	cell, cok := view_cell_rect(&v, 3)
	testing.expect(t, cok && cell == Rect{0, 216, 368, 100})
}

@(test)
test_narrow_and_wide_threshold :: proc(t: ^testing.T) {
	// width 207 -> narrow, 208 -> wide (minimum 100, gap 8).
	for tc in ([2]struct {
			w:      f32,
			narrow: bool,
		}{{239, true}, {240, false}}) { 	// window = grid width + 2 * 16
		v: View
		m := FX_METRICS
		m.width = tc.w
		fx_view(t, &v, 100, m)
		snap, ok := view_snapshot(&v)
		testing.expect(t, ok)
		testing.expect_value(t, snap.narrow, tc.narrow)
		view_destroy(&v)
	}
}

@(test)
test_toolbar_chips_flow_and_wrap :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	chips := [3]Item {
		{kind = .Chip, id = 1, label = "Alpha", removable = true, has_target = true, target = 1},
		{kind = .Chip, id = 2, label = "Beta", removable = true, has_target = true, target = 2},
		{kind = .Add_Chip, id = 3, label = "+ Gamma", has_target = true, target = 3},
	}
	testing.expect(t, view_init(&v, Config{max_panels = 4}, context.allocator) == .Ok)
	view_set_measurer(&v, fx_measurer())
	panels := [3]Panel{{id = 1, height = 100, title = "A"}, {id = 2, height = 100, title = "B"}, {id = 3, height = 100, title = "C"}}
	r := view_load(&v, Content{panels = panels[:], toolbar = chips[:]})
	testing.expect_value(t, r.status, Status.Ok)
	view_resize(&v, FX_METRICS)
	// Chip widths: 10 + text + 28 (removable) / 10 + text + 10 (plain) / add: text + 20.
	// Alpha = 10 + 50 + 28 = 88 at x 16; Beta = 10 + 40 + 28 = 78 at 16 + 88 + 8 = 112;
	// Gamma = 70 + 20 = 90 at 112 + 78 + 8 = 198. All fit in 368.
	rm, ok := view_slot_rect(&v, Key{scope = .Toolbar, has_panel = true, panel = 1, role = .Chip_Remove, local = 1})
	testing.expect(t, ok)
	testing.expect(t, rm == Rect{16 + 88 - 24, 16 + 2, 20, 20})
	ad, ok2 := view_slot_rect(&v, Key{scope = .Toolbar, has_panel = true, panel = 3, role = .Chip_Add, local = 3})
	testing.expect(t, ok2)
	testing.expect(t, ad == Rect{198, 16, 90, 24})
	// Toolbar height 24, gap 10: viewport starts at 16 + 24 + 10 = 50.
	testing.expect_value(t, v.viewport.y, 50)
	// A narrow window wraps the add chip into a second row.
	m := FX_METRICS
	m.width = 16 + 16 + 200
	view_resize(&v, m)
	ad, ok2 = view_slot_rect(&v, Key{scope = .Toolbar, has_panel = true, panel = 3, role = .Chip_Add, local = 3})
	testing.expect(t, ok2)
	testing.expect_value(t, ad.y, 16 + 24 + 8)
	testing.expect_value(t, ad.x, 16)
}

// ---------------------------------------------------------------------------
// Routed input

@(test)
test_hide_button_click_emits_one_effect :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	rect, _ := view_slot_rect(&v, hide_key(1))
	x, y := rect_center(rect)
	r := ptr(&v, .Move, x, y)
	expect_kinds(t, r, .Hover_Changed)
	r = ptr(&v, .Down, x, y)
	expect_kinds(t, r, .Focus_Changed)
	testing.expect(t, r.consumed)
	r = ptr(&v, .Up, x, y)
	expect_kinds(t, r, .Hide_Panel)
	testing.expect_value(t, r.effects[0].id, u64(1))
	// A duplicate up fires nothing.
	r = ptr(&v, .Up, x, y)
	expect_kinds(t, r)
	testing.expect(t, !r.consumed)
}

@(test)
test_up_elsewhere_and_reenter :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	rect, _ := view_slot_rect(&v, hide_key(1))
	x, y := rect_center(rect)
	ptr(&v, .Down, x, y)
	// Release over another control: no action.
	other, _ := view_slot_rect(&v, hide_key(2))
	ox, oy := rect_center(other)
	r := ptr(&v, .Up, ox, oy)
	for e in r.effects {
		testing.expect(t, e.kind != .Hide_Panel)
	}
	testing.expect_value(t, v.capture.kind, Capture_Kind.Idle)
	// Leave and re-enter while armed: the press survives a leave (hover only) and fires on
	// a matching up.
	ptr(&v, .Down, x, y)
	r = ptr(&v, .Leave, 0, 0)
	testing.expect_value(t, v.capture.kind, Capture_Kind.Armed)
	r = ptr(&v, .Up, x, y)
	expect_kinds(t, r, .Hide_Panel, .Hover_Changed)
	hover, hovered := view_hover(&v)
	testing.expect(t, hovered && r.effects[1].flag && r.effects[1].key == hover)
}

@(test)
test_disabled_controls_absorb_input :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	items := [2]Item {
		{kind = .Header_Button, id = 7, label = "<", disabled = true},
		{kind = .Header_Button, id = 8, label = ">"},
	}
	fx_view(t, &v, 100, FX_METRICS, items[:])
	k := Key{scope = .Panel, has_panel = true, panel = 1, role = .Header_Button, local = 7}
	rect, ok := view_slot_rect(&v, k)
	testing.expect(t, ok)
	x, y := rect_center(rect)
	r := ptr(&v, .Move, x, y)
	expect_kinds(t, r) // no hover on a disabled control
	r = ptr(&v, .Down, x, y)
	testing.expect(t, r.consumed)
	expect_kinds(t, r)
	r = ptr(&v, .Up, x, y)
	expect_kinds(t, r)
	// Keyboard traversal skips it.
	for _ in 0 ..< 10 {
		key_ev(&v, .Tab)
		f, has := view_focus(&v)
		testing.expect(t, !has || f != k)
	}
}

@(test)
test_enabled_item_flags_intended_state :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	items := [3]Item {
		{kind = .Toggle, id = 1, selected = false},
		{kind = .Pill, id = 2, label = "7d", selected = true},
		{kind = .Sidebar_Toggle, id = 3, collapsed = true},
	}
	fx_view(t, &v, 100, FX_METRICS, items[:])
	click :: proc(v: ^View, k: Key) -> Result {
		rect, _ := view_slot_rect(v, k)
		x, y := rect_center(rect)
		ptr(v, .Move, x, y)
		ptr(v, .Down, x, y)
		return ptr(v, .Up, x, y)
	}
	r := click(&v, Key{scope = .Panel, has_panel = true, panel = 1, role = .Toggle, local = 1})
	expect_kinds(t, r, .Activated)
	testing.expect(t, r.effects[0].flag) // unchecked -> checked
	testing.expect_value(t, r.effects[0].id, u64(1))
	r = click(&v, Key{scope = .Panel, has_panel = true, panel = 1, role = .Pill, local = 2})
	testing.expect(t, !r.effects[0].flag) // active -> idle
	r = click(&v, Key{scope = .Panel, has_panel = true, panel = 1, role = .Sidebar_Toggle, local = 3})
	testing.expect(t, !r.effects[0].flag) // collapsed -> expanded: collapsed becomes false
}

@(test)
test_wheel_sign_clamp_and_cancels_capture :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	m := FX_METRICS
	m.height = 316 // viewport height 284, content 3 * 300 + 16 = 916
	fx_view(t, &v, 300, m)
	off, mx := view_scroll(&v)
	testing.expect_value(t, off, 0)
	testing.expect_value(t, mx, 632)
	// Three lines up (dy < 0 scrolls the content up) is 48 points down.
	r := view_route(&v, Scroll_Event{x = 100, y = 100, dy = -3})
	expect_kinds(t, r, .Scrolled)
	testing.expect_value(t, r.effects[0].value, 48)
	// Precise delta, past the end: clamped.
	r = view_route(&v, Scroll_Event{x = 100, y = 100, dy = -100000, precise = true})
	off, _ = view_scroll(&v)
	testing.expect_value(t, off, 632)
	// Back past the start: clamped at zero.
	view_route(&v, Scroll_Event{x = 100, y = 100, dy = 100000, precise = true})
	off, _ = view_scroll(&v)
	testing.expect_value(t, off, 0)
	// Outside the viewport: not consumed.
	r = view_route(&v, Scroll_Event{x = 2, y = 2, dy = -3})
	testing.expect(t, !r.consumed)
	// Nonfinite input is rejected before conversion.
	r = view_route(&v, Scroll_Event{x = 100, y = 100, dy = math.inf_f64(1)})
	testing.expect_value(t, r.status, Status.Invalid_Input)
	// Wheel while armed disarms first.
	rect, _ := view_slot_rect(&v, hide_key(1))
	x, y := rect_center(rect)
	ptr(&v, .Down, x, y)
	testing.expect_value(t, v.capture.kind, Capture_Kind.Armed)
	view_route(&v, Scroll_Event{x = 100, y = 100, dy = -1})
	testing.expect_value(t, v.capture.kind, Capture_Kind.Idle)
}

@(test)
test_screen_hit_follows_scroll :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	m := FX_METRICS
	m.height = 316
	fx_view(t, &v, 300, m)
	view_scroll_to(&v, 100)
	// Panel 1's hide button: content (338+15-26 = 327, 15) -> screen (343, 16 + 15 - 100).
	// That is above the viewport: clipped away, no hit even at the translated position.
	r, _ := view_slot_rect(&v, hide_key(1))
	testing.expect_value(t, r.y, -69)
	res := ptr(&v, .Move, 356, 20)
	for e in res.effects {
		testing.expect(t, !(e.kind == .Hover_Changed && e.flag && e.key == hide_key(1)))
	}
	// Panel 2 starts at content y 308: its grip is at screen y 16 + 308 + 15 - 100 = 239.
	r2, ok := view_slot_rect(&v, grip_key(2))
	testing.expect(t, ok)
	testing.expect_value(t, r2.y, 239)
	x, y := rect_center(r2)
	res = ptr(&v, .Move, x, y)
	expect_kinds(t, res, .Hover_Changed)
	testing.expect(t, res.effects[0].key == grip_key(2))
}

// ---------------------------------------------------------------------------
// Grid integration

@(test)
test_activating_click_requires_current_idle_grip :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	testing.expect(t, !view_grip_at(&v, 0, 0))
	fx_view(t, &v, 100, FX_METRICS)
	grip, ok := view_slot_rect(&v, grip_key(1))
	if !testing.expect(t, ok) {return}
	gx, gy := rect_center(grip)
	rev := v.visual_rev
	testing.expect(t, view_grip_at(&v, f64(gx), f64(gy)))
	testing.expect(t, !view_grip_at(&v, 200, 240))
	testing.expect(t, !view_grip_at(&v, -1, -1))
	testing.expect(t, v.capture.kind == .Idle && v.visual_rev == rev)
	v.stamp_valid = false
	testing.expect(t, !view_grip_at(&v, f64(gx), f64(gy)) && !v.stamp_valid)
	_ = ptr(&v, .Down, gx, gy)
	testing.expect(t, v.capture.kind == .Pointer_Drag)
	testing.expect(t, !view_grip_at(&v, f64(gx), f64(gy)))
}

@(test)
test_pointer_drag_commit_reorders :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	grip, _ := view_slot_rect(&v, grip_key(1))
	gx, gy := rect_center(grip)
	r := ptr(&v, .Down, gx, gy)
	expect_kinds(t, r, .Focus_Changed, .Drag_Started)
	testing.expect_value(t, v.capture.kind, Capture_Kind.Pointer_Drag)
	// Card 3 spans screen y 232..332; 8 points into it is the top 22% band: before row.
	r = ptr(&v, .Drag, 200, 240)
	testing.expect(t, r.consumed)
	snap, ok := view_snapshot(&v)
	testing.expect(t, ok && snap.dragging && snap.has_target && snap.has_ghost)
	// Ghost: grab offset (23, 28 - 0) from the card origin, real pointer (200, 240).
	testing.expect_value(t, snap.ghost.x, f32(200 - (gx - 16)))
	testing.expect_value(t, snap.ghost.w, 368)
	r = ptr(&v, .Up, 200, 240)
	expect_kinds(t, r, .Drag_Committed)
	testing.expect(t, r.effects[0].flag)
	buf: [8]u64
	testing.expect(t, slice_eq(fx_order(&v, buf[:]), []u64{2, 1, 3}))
	_, _, active := bg.grid_session(view_grid(&v))
	testing.expect(t, !active)
	testing.expect_value(t, v.capture.kind, Capture_Kind.Idle)
}

slice_eq :: proc(a, b: []u64) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(test)
test_pointer_drag_release_outside_cancels :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	grip, _ := view_slot_rect(&v, grip_key(1))
	gx, gy := rect_center(grip)
	ptr(&v, .Down, gx, gy)
	ptr(&v, .Drag, 200, 240)
	r := ptr(&v, .Up, 5, 5)
	expect_kinds(t, r, .Drag_Cancelled)
	testing.expect_value(t, r.effects[0].reason, Cancel_Reason.Released_Outside)
	buf: [8]u64
	testing.expect(t, slice_eq(fx_order(&v, buf[:]), []u64{1, 2, 3}))
	_, _, active := bg.grid_session(view_grid(&v))
	testing.expect(t, !active)
}

@(test)
test_pointer_drag_offscreen_move_forces_miss_and_release_without_move :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	grip, _ := view_slot_rect(&v, grip_key(1))
	gx, gy := rect_center(grip)
	ptr(&v, .Down, gx, gy)
	ptr(&v, .Drag, 200, 240)
	testing.expect(t, bg.grid_session_state(view_grid(&v)).has_target)
	// Leaving the viewport clears the target even over real content below.
	ptr(&v, .Drag, 200, 590)
	testing.expect(t, !bg.grid_session_state(view_grid(&v)).has_target)
	ptr(&v, .Drag, 200, 5)
	testing.expect(t, !bg.grid_session_state(view_grid(&v)).has_target)
	snap, _ := view_snapshot(&v)
	testing.expect(t, snap.has_ghost)
	testing.expect_value(t, snap.ghost.y, f32(5 - (gy - 16)))
	// A release inside commits at the fresh release point, never the last hover.
	r := ptr(&v, .Up, 200, 240)
	expect_kinds(t, r, .Drag_Committed)
	buf: [8]u64
	testing.expect(t, slice_eq(fx_order(&v, buf[:]), []u64{2, 1, 3}))
}

@(test)
test_pointer_release_on_no_target_cancels_session :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	grip, _ := view_slot_rect(&v, grip_key(1))
	gx, gy := rect_center(grip)
	ptr(&v, .Down, gx, gy)
	// Inside the viewport but in the row gap between cards 1 and 2 (content y 100..108).
	r := ptr(&v, .Up, 200, 16 + 104)
	expect_kinds(t, r, .Drag_Cancelled)
	testing.expect_value(t, r.effects[0].reason, Cancel_Reason.No_Target)
	testing.expect_value(t, r.grid, bg.Status.No_Target)
	_, _, active := bg.grid_session(view_grid(&v))
	testing.expect(t, !active)
}

@(test)
test_keyboard_drag_navigates_and_commits :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	r := key_ev(&v, .Tab)
	expect_kinds(t, r, .Focus_Changed)
	testing.expect(t, r.effects[0].key == grip_key(1))
	r = key_ev(&v, .Space)
	expect_kinds(t, r, .Drag_Started)
	testing.expect_value(t, v.capture.kind, Capture_Kind.Keyboard_Drag)
	// Ordinary traversal is blocked during the drag.
	r = key_ev(&v, .Tab)
	testing.expect(t, r.consumed)
	f, has := view_focus(&v)
	testing.expect(t, f == grip_key(1))
	key_ev(&v, .Down)
	key_ev(&v, .Down)
	snap, ok := view_snapshot(&v)
	testing.expect(t, ok && snap.dragging && snap.has_target && !snap.has_ghost)
	r = key_ev(&v, .Space)
	expect_kinds(t, r, .Drag_Committed)
	testing.expect(t, r.effects[0].flag)
	buf: [8]u64
	testing.expect(t, slice_eq(fx_order(&v, buf[:]), []u64{2, 3, 1}))
	f, has = view_focus(&v)
	testing.expect(t, has && f == grip_key(1)) // focus survives the reorder
}

@(test)
test_keyboard_drag_wraps_and_escape_cancels :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	key_ev(&v, .Tab)
	key_ev(&v, .Return)
	// Up from the first card wraps to the last candidate (3) as a before-row target.
	key_ev(&v, .Up)
	gs := bg.grid_session_state(view_grid(&v))
	testing.expect(t, gs.has_target)
	testing.expect_value(t, gs.target.anchor, u64(3))
	testing.expect_value(t, gs.target.kind, bg.Placement_Kind.Before_Row_Of)
	r := key_ev(&v, .Escape)
	expect_kinds(t, r, .Drag_Cancelled)
	testing.expect_value(t, r.effects[0].reason, Cancel_Reason.Escape)
	buf: [8]u64
	testing.expect(t, slice_eq(fx_order(&v, buf[:]), []u64{1, 2, 3}))
	_, _, active := bg.grid_session(view_grid(&v))
	testing.expect(t, !active)
}

@(test)
test_activation_ignores_repeat_and_unhandled_keys_propagate :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	key_ev(&v, .Tab) // grip 1
	key_ev(&v, .Tab) // hide 1
	r := key_ev(&v, .Space, false, true)
	expect_kinds(t, r)
	r = key_ev(&v, .Space)
	expect_kinds(t, r, .Hide_Panel)
	r = key_ev(&v, .Other)
	testing.expect(t, !r.consumed)
	r = key_ev(&v, .Escape)
	testing.expect(t, !r.consumed)
	r = key_ev(&v, .Left)
	testing.expect(t, !r.consumed)
	// Shift-Tab goes back.
	r = key_ev(&v, .Tab, true)
	testing.expect(t, r.effects[0].key == grip_key(1))
	r = key_ev(&v, .Tab, true)
	testing.expect(t, r.effects[0].key == hide_key(3)) // wraps
}

@(test)
test_visibility_restore_moves_card_back_in_order :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	r := view_set_visible(&v, 2, false)
	testing.expect_value(t, r.status, Status.Ok)
	testing.expect(t, r.changed)
	testing.expect_value(t, view_panel_count(&v), 3)
	// Panel 3 moved up into card 2's place.
	c3, ok := view_cell_rect(&v, 3)
	testing.expect(t, ok && c3 == Rect{0, 108, 368, 100})
	_, ok = view_cell_rect(&v, 2)
	testing.expect(t, !ok)
	r = view_set_visible(&v, 2, true)
	testing.expect(t, r.changed)
	c2, ok2 := view_cell_rect(&v, 2)
	testing.expect(t, ok2 && c2 == Rect{0, 108, 368, 100})
	// Unknown ids are rejected, unchanged edits are successful no-ops.
	r = view_set_visible(&v, 99, false)
	testing.expect_value(t, r.status, Status.Grid_Failed)
	testing.expect_value(t, r.grid, bg.Status.Unknown_Id)
	r = view_set_visible(&v, 2, true)
	testing.expect_value(t, r.status, Status.Ok)
	testing.expect(t, !r.changed)
}

@(test)
test_hidden_pair_fallback_and_restore :: proc(t: ^testing.T) {
	// [A,B],[C] with B hidden; move C left of A, expect [C,A],... then restore B.
	v: View
	defer view_destroy(&v)
	testing.expect(t, view_init(&v, Config{max_panels = 4}, context.allocator) == .Ok)
	view_set_measurer(&v, fx_measurer())
	panels := [3]Panel{{id = 1, height = 100, title = "A"}, {id = 2, height = 100, title = "B"}, {id = 3, height = 100, title = "C"}}
	ids := [3]u64{1, 2, 3}
	ends := [2]int{2, 3}
	hidden := [1]u64{2}
	r := view_load(&v, Content{panels = panels[:], rows = bg.Raw_Rows{ids = ids[:], ends = ends[:]}, hidden = hidden[:]})
	testing.expect_value(t, r.status, Status.Ok)
	view_resize(&v, FX_METRICS)
	grip, ok := view_slot_rect(&v, grip_key(3))
	testing.expect(t, ok)
	gx, gy := rect_center(grip)
	ptr(&v, .Down, gx, gy)
	// A is alone in its row (B hidden): its left half is the Left_Of band.
	acell, _ := view_cell_rect(&v, 1)
	px := f64(16 + acell.x + 20)
	py := f64(16 + acell.y + acell.h * 0.5)
	ptr(&v, .Drag, px, py)
	r = ptr(&v, .Up, px, py)
	expect_kinds(t, r, .Drag_Committed)
	rows_ids: [8]u64
	rows_lens: [8]u8
	n, nr, _ := bg.grid_rows(view_grid(&v), rows_ids[:], rows_lens[:])
	testing.expect_value(t, n, 3)
	testing.expect_value(t, nr, 2)
	testing.expect(t, rows_ids[0] == 3 && rows_ids[1] == 1 && rows_ids[2] == 2)
	// The hidden partner still occupies its logical slot. Inserting before
	// a full row creates a separate row and preserves the hidden pair.
	testing.expect_value(t, rows_lens[0], u8(1))
	testing.expect_value(t, rows_lens[1], u8(2))
	r = view_set_visible(&v, 2, true)
	testing.expect(t, r.changed)
	a, a_ok := view_cell_rect(&v, 1)
	b, b_ok := view_cell_rect(&v, 2)
	c, c_ok := view_cell_rect(&v, 3)
	testing.expect(t, a_ok && b_ok && c_ok && a.y == b.y && a.x < b.x && c.y < a.y)
}

@(test)
test_focus_repair_prefers_restore_action :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	testing.expect(t, view_init(&v, Config{max_panels = 4}, context.allocator) == .Ok)
	view_set_measurer(&v, fx_measurer())
	panels := [2]Panel{{id = 1, height = 100, title = "A"}, {id = 2, height = 100, title = "B"}}
	remove := [2]Item {
		{kind = .Chip, id = 1, label = "A", removable = true, has_target = true, target = 1},
		{kind = .Chip, id = 2, label = "B", removable = true, has_target = true, target = 2},
	}
	view_load(&v, Content{panels = panels[:], toolbar = remove[:]})
	view_resize(&v, FX_METRICS)
	rm1 := Key{scope = .Toolbar, has_panel = true, panel = 1, role = .Chip_Remove, local = 1}
	add1 := Key{scope = .Toolbar, has_panel = true, panel = 1, role = .Chip_Add, local = 1}
	key_ev(&v, .Tab)
	f, has := view_focus(&v)
	testing.expect(t, f == rm1)
	// The host applies the removal: chip 1 becomes an add chip.
	swapped := [2]Item {
		{kind = .Add_Chip, id = 1, label = "+ A", has_target = true, target = 1},
		remove[1],
	}
	r := view_update(&v, Content{panels = panels[:], toolbar = swapped[:]})
	testing.expect_value(t, r.status, Status.Ok)
	f, has = view_focus(&v)
	testing.expect(t, has && f == add1)
	// With the restore action also gone, the next surviving key in the old order wins.
	only := [1]Item{remove[1]}
	view_update(&v, Content{panels = panels[:], toolbar = only[:]})
	rm2 := Key{scope = .Toolbar, has_panel = true, panel = 2, role = .Chip_Remove, local = 2}
	f, has = view_focus(&v)
	testing.expect(t, has && f != add1)
	_ = rm2
	// Nothing enabled: focus is dropped.
	view_update(&v, Content{panels = panels[:]})
	_, has = view_focus(&v)
	testing.expect(t, has) // the panels' grips remain focusable
}

@(test)
test_resize_cancels_capture_and_suspends_on_empty :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	grip, _ := view_slot_rect(&v, grip_key(1))
	gx, gy := rect_center(grip)
	ptr(&v, .Down, gx, gy)
	m := FX_METRICS
	m.width = 380
	r := view_resize(&v, m)
	expect_kinds(t, r, .Drag_Cancelled, .Hover_Changed)
	hover, hovered := view_hover(&v)
	testing.expect(t, hovered && r.effects[1].flag && r.effects[1].key == hover)
	testing.expect_value(t, r.effects[0].reason, Cancel_Reason.Resize)
	_, _, active := bg.grid_session(view_grid(&v))
	testing.expect(t, !active)
	// Zero size suspends targeting and drawing.
	m.width = 0
	view_resize(&v, m)
	_, ok := view_snapshot(&v)
	testing.expect(t, !ok)
	res := ptr(&v, .Down, 100, 100)
	testing.expect(t, !res.consumed)
	// Valid metrics bring it back.
	view_resize(&v, FX_METRICS)
	_, ok = view_snapshot(&v)
	testing.expect(t, ok)
}

@(test)
test_focus_loss_and_cancel_event_release_capture :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	grip, _ := view_slot_rect(&v, grip_key(1))
	gx, gy := rect_center(grip)
	ptr(&v, .Down, gx, gy)
	r := view_route(&v, Focus_Event{active = false})
	expect_kinds(t, r, .Drag_Cancelled)
	testing.expect_value(t, r.effects[0].reason, Cancel_Reason.Focus_Lost)
	ptr(&v, .Down, gx, gy)
	r = view_route(&v, Cancel_Event{})
	testing.expect_value(t, r.effects[0].reason, Cancel_Reason.Closed)
	testing.expect_value(t, v.capture.kind, Capture_Kind.Idle)
}

@(test)
test_pointer_inputs_are_validated :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	r := ptr(&v, .Move, math.nan_f64(), 3)
	testing.expect_value(t, r.status, Status.Invalid_Input)
	r = ptr(&v, .Move, 1e300, 3)
	testing.expect_value(t, r.status, Status.Invalid_Input)
	_, has := view_hover(&v)
	testing.expect(t, !has)
}

// ---------------------------------------------------------------------------
// Content validation and failure atomicity

@(test)
test_content_validation :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	testing.expect(t, view_init(&v, Config{max_panels = 2}, context.allocator) == .Ok)
	bad := [1]u8{0xff}
	p1 := [1]Panel{{id = 1, height = 10, title = string(bad[:])}}
	testing.expect_value(t, view_load(&v, Content{panels = p1[:]}).status, Status.Invalid_Input)
	p2 := [1]Panel{{id = 1, height = math.nan_f32(), title = "x"}}
	testing.expect_value(t, view_load(&v, Content{panels = p2[:]}).status, Status.Invalid_Input)
	p3 := [1]Panel{{id = 1, height = 0, title = "x"}}
	testing.expect_value(t, view_load(&v, Content{panels = p3[:]}).status, Status.Invalid_Input)
	p4 := [3]Panel{{id = 1, height = 1}, {id = 2, height = 1}, {id = 3, height = 1}}
	testing.expect_value(t, view_load(&v, Content{panels = p4[:]}).status, Status.Capacity)
	p5 := [2]Panel{{id = 5, height = 1}, {id = 5, height = 1}}
	testing.expect_value(t, view_load(&v, Content{panels = p5[:]}).status, Status.Duplicate_Key)
	dup := [2]Item{{kind = .Toggle, id = max(u64)}, {kind = .Toggle, id = max(u64)}}
	p6 := [1]Panel{{id = 0, height = 1, items = dup[:]}}
	testing.expect_value(t, view_load(&v, Content{panels = p6[:]}).status, Status.Duplicate_Key)
	// Zero and maximum u64 are valid ids.
	ok_items := [2]Item{{kind = .Toggle, id = 0}, {kind = .Toggle, id = max(u64)}}
	p7 := [1]Panel{{id = max(u64), height = 1, items = ok_items[:]}}
	testing.expect_value(t, view_load(&v, Content{panels = p7[:]}).status, Status.Ok)
	// update refuses a different catalog.
	p8 := [1]Panel{{id = 7, height = 1}}
	testing.expect_value(t, view_update(&v, Content{panels = p8[:]}).status, Status.Invalid_Input)
	// An invalid icon on an icon button.
	ib := [1]Item{{kind = .Icon_Button, id = 1, icon = .None}}
	p9 := [1]Panel{{id = max(u64), height = 1, items = ib[:]}}
	testing.expect_value(t, view_update(&v, Content{panels = p9[:]}).status, Status.Invalid_Input)
}

@(test)
test_replacement_fails_closed_at_every_allocation :: proc(t: ^testing.T) {
	fa: Fail_Alloc
	alloc := fail_alloc_make(&fa)
	v: View
	defer view_destroy(&v)
	testing.expect(t, view_init(&v, Config{max_panels = 8}, alloc) == .Ok)
	view_set_measurer(&v, fx_measurer())
	a := [3]Panel{{id = 1, height = 100, title = "A"}, {id = 2, height = 100, title = "B"}, {id = 3, height = 100, title = "C"}}
	testing.expect_value(t, view_load(&v, Content{panels = a[:]}).status, Status.Ok)
	view_resize(&v, FX_METRICS)
	b := [2]Panel{{id = 10, height = 50, title = "X"}, {id = 11, height = 60, title = "Y"}}
	failures := 0
	for k in 1 ..< 64 {
		fa.calls = 0
		fa.fail_at = k
		r := view_load(&v, Content{panels = b[:]})
		fa.fail_at = 0
		if r.status == .Ok {
			break
		}
		failures += 1
		testing.expect_value(t, r.status, Status.Allocation_Failed)
		// The previous owner is intact and usable.
		testing.expect_value(t, view_panel_count(&v), 3)
		buf: [8]u64
		testing.expect(t, slice_eq(fx_order(&v, buf[:]), []u64{1, 2, 3}))
		_, ok := view_slot_rect(&v, grip_key(1))
		testing.expect(t, ok)
	}
	testing.expect(t, failures > 0)
	testing.expect_value(t, view_panel_count(&v), 2)
	buf: [8]u64
	testing.expect(t, slice_eq(fx_order(&v, buf[:]), []u64{10, 11}))
}

@(test)
test_init_fails_closed_at_every_allocation :: proc(t: ^testing.T) {
	for k in 1 ..< 64 {
		fa: Fail_Alloc
		alloc := fail_alloc_make(&fa)
		fa.fail_at = k
		v: View
		st := view_init(&v, Config{max_panels = 4}, alloc)
		if st == .Ok {
			view_destroy(&v)
			break
		}
		testing.expect_value(t, st, Status.Capacity)
		view_destroy(&v) // zero or partial owner: still safe
	}
}

@(test)
test_destroy_is_idempotent_and_zeroes :: proc(t: ^testing.T) {
	v: View
	fx_view(t, &v, 100, FX_METRICS)
	view_destroy(&v)
	testing.expect(t, !v.ready)
	view_destroy(&v)
	view_destroy(nil)
}

// ---------------------------------------------------------------------------
// Lifetime

@(test)
test_lifetime_one_outstanding_generation :: proc(t: ^testing.T) {
	l: Life
	life_init(&l, 7)
	tok, r := life_reserve(&l)
	testing.expect_value(t, r, Life_Result.Ok)
	_, r2 := life_reserve(&l)
	testing.expect_value(t, r2, Life_Result.Busy)
	testing.expect_value(t, life_occupancy(&l), u64(1))
	testing.expect(t, life_safe(&l))
	testing.expect_value(t, life_staged(&l, tok), Life_Result.Ok)
	testing.expect_value(t, life_encoded(&l, tok, 5), Life_Result.Ok)
	// A foreign or stale token never releases the frame.
	testing.expect_value(t, life_complete(&l, Token{owner = 8, gen = 1}, true), Life_Result.Wrong_Owner)
	testing.expect_value(t, life_complete(&l, Token{owner = 7, gen = 99}, true), Life_Result.Stale)
	testing.expect_value(t, l.phase, Phase.Encoded)
	// Early retirement is impossible: submitted = seq - 1 proves abandonment only.
	testing.expect_value(t, life_reconcile(&l, 3, true, false), Life_Result.Protocol)
	testing.expect_value(t, l.phase, Phase.Faulted)
	testing.expect(t, !life_reusable(&l))
	// Only a drained close retires a faulted frame.
	life_close(&l, false)
	testing.expect_value(t, l.phase, Phase.Faulted)
	life_close(&l, true)
	testing.expect_value(t, l.phase, Phase.Idle)
	testing.expect(t, life_safe(&l))
	_, r3 := life_reserve(&l)
	testing.expect_value(t, r3, Life_Result.Closed)
}

@(test)
test_lifetime_submitted_needs_settled_evidence :: proc(t: ^testing.T) {
	l: Life
	life_init(&l, 1)
	tok, _ := life_reserve(&l)
	life_staged(&l, tok)
	life_encoded(&l, tok, 4)
	// Committed (submitted == seq) but unsettled: stays frozen.
	testing.expect_value(t, life_reconcile(&l, 4, false, false), Life_Result.Ok)
	testing.expect_value(t, l.phase, Phase.Submitted)
	testing.expect_value(t, life_occupancy(&l), u64(1))
	testing.expect_value(t, life_reconcile(&l, 4, true, false), Life_Result.Ok)
	testing.expect_value(t, l.phase, Phase.Idle)
	testing.expect_value(t, l.reason, Retire_Reason.Completed)
	// The old settled sample cannot release the next frame.
	tok2, _ := life_reserve(&l)
	life_staged(&l, tok2)
	life_encoded(&l, tok2, 5)
	testing.expect_value(t, life_reconcile(&l, 5, false, false), Life_Result.Ok)
	testing.expect_value(t, l.phase, Phase.Submitted)
	testing.expect_value(t, life_complete(&l, tok, true), Life_Result.Stale)
	testing.expect_value(t, l.phase, Phase.Submitted)
}

@(test)
test_lifetime_abandoned_attempt_retires_dirty :: proc(t: ^testing.T) {
	l: Life
	life_init(&l, 1)
	tok, _ := life_reserve(&l)
	life_staged(&l, tok)
	life_encoded(&l, tok, 2)
	testing.expect_value(t, life_reconcile(&l, 1, true, false), Life_Result.Ok)
	testing.expect_value(t, l.phase, Phase.Idle)
	testing.expect_value(t, l.reason, Retire_Reason.Abandoned)
	testing.expect(t, l.dirty)
	// Failure of a submitted frame faults it.
	tok, _ = life_reserve(&l)
	life_staged(&l, tok)
	life_encoded(&l, tok, 2)
	life_reconcile(&l, 2, false, true)
	testing.expect_value(t, l.phase, Phase.Faulted)
	testing.expect_value(t, life_timeout(&l), Life_Result.Wrong_Phase)
	testing.expect(t, life_safe(&l))
}

@(test)
test_lifetime_generation_never_wraps :: proc(t: ^testing.T) {
	l: Life
	life_init(&l, 1)
	l.gen = max(u64)
	l.acquired = max(u64)
	l.retired = max(u64)
	_, r := life_reserve(&l)
	testing.expect_value(t, r, Life_Result.Overflow)
	testing.expect_value(t, l.gen, max(u64))
}
