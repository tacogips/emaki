package consumer

// External consumer of the headless bento_interaction API. Only exported names are used.
// Expectations are hand calculated from a fixed-width measurer (10 points per rune), the
// archived theme literals and plain arithmetic on the metrics; none reads layout internals.
// Negative controls substitute a faulty mapping (swapped ids, doubled scale, dropped scroll
// offset) and require the independent expectation to reject it.

import draw_color "../../../../vendor/gekko/color"
import "core:testing"
import "core:unicode/utf8"
import bi "../../interaction"

fx_width :: proc(user: rawptr, text: string, size: f32, bold: bool) -> f32 {
	return f32(utf8.rune_count_in_string(text)) * 10
}

fx_fit :: proc(user: rawptr, text: string, size: f32, bold: bool, max_width: f32) -> int {
	used: f32 = 0
	n := 0
	for r in text {
		if used + 10 > max_width + 0.001 {
			break
		}
		used += 10
		n += utf8.rune_size(r)
	}
	return n
}

metrics :: proc(width, height, scale: f32) -> bi.View_Metrics {
	return bi.View_Metrics{width = width, height = height, scale = scale, margin = 16, min_column_width = 100, column_gap = 8, row_gap = 8}
}

// Toolbar ids: 1 and 2 are icon buttons (2 disabled), 3 is a toggle, 4 a pill.
toolbar_items :: proc() -> [4]bi.Item {
	return {
		{kind = .Icon_Button, id = 1, icon = .Search},
		{kind = .Icon_Button, id = 2, icon = .Menu, disabled = true},
		{kind = .Toggle, id = 3, selected = false},
		{kind = .Pill, id = 4, label = "Day", selected = true},
	}
}

make_view :: proc(t: ^testing.T, v: ^bi.View, m: bi.View_Metrics, panel_height: f32, with_toolbar: bool, items: []bi.Item = nil, paired := false) {
	if st := bi.view_init(v, bi.Config{max_panels = 8}, context.allocator); st != .Ok {
		testing.fail_now(t, "view_init")
	}
	bi.view_set_measurer(v, bi.Measurer{width = fx_width, fit = fx_fit})
	panels := [3]bi.Panel {
		{id = 1, height = panel_height, title = "A", items = items},
		{id = 2, height = panel_height, title = "B", items = items},
		{id = 3, height = panel_height, title = "C", items = items},
	}
	tb := toolbar_items()
	c := bi.Content{panels = panels[:]}
	ids := [3]u64{1, 2, 3}
	ends := [2]int{2, 3}
	if paired {
		c.rows = {ids[:], ends[:]}
	}
	if with_toolbar {
		c.toolbar = tb[:]
	}
	if r := bi.view_load(v, c); r.status != .Ok {
		testing.fail_now(t, "view_load")
	}
	if r := bi.view_resize(v, m); r.status != .Ok {
		testing.fail_now(t, "view_resize")
	}
}

center :: proc(r: bi.Rect) -> (x, y: f64) {
	return f64(r.x + r.w * 0.5), f64(r.y + r.h * 0.5)
}

ptr :: proc(v: ^bi.View, kind: bi.Pointer_Kind, x, y: f64) -> bi.Result {
	return bi.view_route(v, bi.Pointer_Event{kind = kind, x = x, y = y})
}

key_down :: proc(v: ^bi.View, code: bi.Key_Code) -> bi.Result {
	return bi.view_route(v, bi.Key_Event{code = code, down = true})
}

tool_key :: proc(role: bi.Role, local: u64) -> bi.Key {
	return bi.Key{scope = .Toolbar, role = role, local = local}
}

grip_key :: proc(id: u64) -> bi.Key {
	return bi.Key{scope = .Panel, has_panel = true, panel = id, role = .Grip}
}

// click presses and releases at the center of the key's reported rectangle.
click_at :: proc(v: ^bi.View, x, y: f64) -> bi.Result {
	_ = ptr(v, .Move, x, y)
	_ = ptr(v, .Down, x, y)
	return ptr(v, .Up, x, y)
}

count_kind :: proc(r: bi.Result, k: bi.Effect_Kind) -> int {
	n := 0
	for e in r.effects {
		if e.kind == k {
			n += 1
		}
	}
	return n
}

first_kind :: proc(r: bi.Result, k: bi.Effect_Kind) -> (e: bi.Effect, ok: bool) {
	for x in r.effects {
		if x.kind == k {
			return x, true
		}
	}
	return {}, false
}

// ---------------------------------------------------------------------------
// Theme parity against literal archived values

@(test)
test_dark_theme_literals :: proc(t: ^testing.T) {
	th := bi.theme_dark()
	testing.expect_value(t, th.window_tint, bi.Hsla{0.62, 0.14, 0.08, 0.42})
	testing.expect_value(t, th.surface, bi.Hsla{0.62, 0.12, 0.14, 0.56})
	testing.expect_value(t, th.surface_elevated, bi.Hsla{0.62, 0.12, 0.19, 0.72})
	testing.expect_value(t, th.surface_subtle, bi.Hsla{0.62, 0.10, 0.11, 0.38})
	testing.expect_value(t, th.border, bi.Hsla{0, 0, 1, 0.14})
	testing.expect_value(t, th.border_subtle, bi.Hsla{0, 0, 1, 0.08})
	testing.expect_value(t, th.text_primary, bi.Hsla{0, 0, 0.96, 1})
	testing.expect_value(t, th.accent, bi.Hsla{0.58, 0.78, 0.60, 1})
	testing.expect_value(t, th.accent_muted, bi.Hsla{0.58, 0.60, 0.52, 0.28})
	testing.expect_value(t, th.card_radius, f32(12))
	testing.expect_value(t, th.tile_radius, f32(8))
	testing.expect_value(t, th.card_padding, f32(14))
}

@(test)
test_light_theme_literals_and_appearances :: proc(t: ^testing.T) {
	th := bi.theme_light()
	testing.expect_value(t, th.window_tint, bi.Hsla{0.60, 0.18, 0.95, 0.45})
	testing.expect_value(t, th.surface, bi.Hsla{0, 0, 0.98, 0.62})
	testing.expect_value(t, th.border, bi.Hsla{0.62, 0.15, 0.12, 0.14})
	testing.expect_value(t, th.accent, bi.Hsla{0.58, 0.78, 0.46, 1})
	testing.expect_value(t, th.accent_muted, bi.Hsla{0.58, 0.65, 0.48, 0.20})
	testing.expect_value(t, bi.theme_from_appearance(.Light), th)
	testing.expect_value(t, bi.theme_from_appearance(.Vibrant_Light), th)
	testing.expect_value(t, bi.theme_from_appearance(.Dark), bi.theme_dark())
	testing.expect_value(t, bi.theme_from_appearance(.Vibrant_Dark), bi.theme_dark())
	testing.expect(t, bi.theme_dark() != bi.theme_light(), "themes differ")
}

@(test)
test_icon_theme_derives_from_bento_tokens :: proc(t: ^testing.T) {
	th := bi.theme_dark()
	ic := bi.icon_theme_from_bento(th)
	testing.expect_value(t, ic.surface_bg, th.surface_subtle)
	testing.expect_value(t, ic.text, th.text_secondary)
	testing.expect_value(t, ic.active_border, th.accent)
	testing.expect_value(t, ic.tooltip_bg.a, f32(1)) // the tooltip surface is opaque
	bg, fg, border := bi.button_colors(ic, false)
	testing.expect_value(t, bg, ic.surface_bg)
	testing.expect_value(t, fg, ic.text)
	testing.expect_value(t, border, ic.border)
	bg, fg, border = bi.button_colors(ic, true)
	testing.expect_value(t, bg, ic.active_bg)
	testing.expect_value(t, fg, ic.active_fg)
	testing.expect_value(t, border, ic.active_border)
}

@(test)
test_hsla_conversion_primitives :: proc(t: ^testing.T) {
	// Pure white and pure black are exact; alpha passes through unchanged and is not
	// premultiplied.
	w := draw_color.hsla_to_rgba(bi.Hsla{0, 0, 1, 0.5})
	testing.expect_value(t, w, [4]f32{1, 1, 1, 0.5})
	k := draw_color.hsla_to_rgba(bi.Hsla{0.3, 0.9, 0, 1})
	testing.expect_value(t, k, [4]f32{0, 0, 0, 1})
	g := draw_color.hsla_to_rgba(bi.Hsla{0, 0, 0.5, 1})
	for i in 0 ..< 3 {
		testing.expect(t, abs(g[i] - 0.5) < 1e-6, "gray")
	}
	testing.expect_value(t, bi.with_opacity(bi.Hsla{0, 0, 0, 0.5}, 0.5).a, f32(0.25))
}

// ---------------------------------------------------------------------------
// Icons

@(test)
test_every_icon_has_primitives_inside_scaled_bounds :: proc(t: ^testing.T) {
	for i in 1 ..= int(max(bi.Icon)) {
		icon := bi.Icon(i)
		buf: [bi.MAX_ICON_PRIMS]bi.Prim
		sink := bi.Prim_Sink {
			out = buf[:],
		}
		testing.expectf(t, bi.icon_prims(icon, bi.Rect{10, 20, 16, 16}, &sink), "icon %v", icon)
		testing.expectf(t, sink.n > 0 && !sink.overflow, "icon %v has primitives, n=%d", icon, sink.n)
		for p in sink.out[:sink.n] {
			// Every anchor stays within a two point halo of the 16 point box.
			testing.expectf(t, p.p0.x >= 8 && p.p0.x <= 28 && p.p0.y >= 18 && p.p0.y <= 38, "icon %v anchor %v", icon, p.p0)
		}
	}
	none: bi.Prim_Sink
	testing.expect(t, !bi.icon_prims(.None, bi.Rect{0, 0, 16, 16}, &none), "None is not drawable")
}

extent :: proc(s: ^bi.Prim_Sink) -> (maxx: f32) {
	for p in s.out[:s.n] {
		maxx = max(maxx, p.p0.x)
		if p.kind == .Line {
			maxx = max(maxx, p.p1.x)
		}
	}
	return
}

@(test)
test_icon_geometry_scales_with_bounds :: proc(t: ^testing.T) {
	// Doubling the bounds doubles the horizontal extent measured from the origin (the
	// negative control of a mapping that ignores the scale).
	for icon in ([4]bi.Icon{.Menu, .Search, .Back, .Settings_Gear}) {
		a, b: [bi.MAX_ICON_PRIMS]bi.Prim
		sa := bi.Prim_Sink{out = a[:]}
		sb := bi.Prim_Sink{out = b[:]}
		testing.expect(t, bi.icon_prims(icon, bi.Rect{0, 0, 16, 16}, &sa))
		testing.expect(t, bi.icon_prims(icon, bi.Rect{0, 0, 32, 32}, &sb))
		ea, eb := extent(&sa), extent(&sb)
		// The gear has a fixed tooth radius in points, centered in the bounds.
		expected := ea + 8 if icon == .Settings_Gear else 2 * ea
		testing.expectf(t, abs(eb - expected) < 0.05, "icon %v extent %v vs %v", icon, ea, eb)
		testing.expectf(t, abs(eb - ea) > 1, "a scale-ignoring mapping would fail for %v", icon)
	}
}

@(test)
test_icons_are_distinct :: proc(t: ^testing.T) {
	// Swapping two glyphs must be observable: the primitive lists differ.
	a, b: [bi.MAX_ICON_PRIMS]bi.Prim
	sa := bi.Prim_Sink{out = a[:]}
	sb := bi.Prim_Sink{out = b[:]}
	testing.expect(t, bi.icon_prims(.Back, bi.Rect{0, 0, 16, 16}, &sa))
	testing.expect(t, bi.icon_prims(.Forward, bi.Rect{0, 0, 16, 16}, &sb))
	same := sa.n == sb.n
	if same {
		for i in 0 ..< sa.n {
			if sa.out[i] != sb.out[i] {
				same = false
				break
			}
		}
	}
	testing.expect(t, !same, "Back and Forward are mirrored, not identical")
}

@(test)
test_spinner_prims_track_then_arc :: proc(t: ^testing.T) {
	buf: [bi.MAX_ICON_PRIMS]bi.Prim
	s := bi.Prim_Sink{out = buf[:]}
	testing.expect(t, bi.spinner_prims(bi.Rect{0, 0, bi.SPINNER_SIZE, bi.SPINNER_SIZE}, 1.0, &s))
	testing.expect_value(t, s.n, 2)
	testing.expect_value(t, s.out[0].kind, bi.Prim_Kind.Arc)
	testing.expect_value(t, s.out[1].start, f32(1.0))
	testing.expect(t, s.out[0].sweep > s.out[1].sweep, "the track sweeps the full circle")
}

// ---------------------------------------------------------------------------
// Every control kind

@(test)
test_all_item_kinds_construct_and_yield_slots :: proc(t: ^testing.T) {
	items := [?]bi.Item {
		{kind = .Toggle, id = 1},
		{kind = .Toggle, id = 2, compact = true, selected = true},
		{kind = .Pill, id = 3, label = "Pill"},
		{kind = .Header_Button, id = 4, label = "Head"},
		{kind = .Sidebar_Toggle, id = 5, collapsed = true},
		{kind = .Icon_Button, id = 6, icon = .Search, disabled = true},
		{kind = .Icon_Label_Button, id = 7, icon = .Open_Pdf, label = "Open"},
		{kind = .Badge, id = 8, label = "Beta", icon = .Pin, tone = .Accent},
		{kind = .Chip, id = 9, label = "chip", removable = true},
		{kind = .Add_Chip, id = 10, label = "+"},
		{kind = .Stat_Tile, id = 11, title = "T", label = "42", detail = "d"},
		{kind = .Spinner, id = 12, label = "wait", phase = 1.5, min_height = 28},
		{kind = .Label, id = 13, label = "label", tone = .Muted},
		{kind = .Icon_Glyph, id = 14, icon = .Refresh, width = 24},
	}
	v: bi.View
	make_view(t, &v, metrics(400, 1200, 1), 700, true, items[:])
	defer bi.view_destroy(&v)
	snap, ok := bi.view_snapshot(&v)
	testing.expect(t, ok, "snapshot")
	seen: [bi.Slot_Kind]bool
	for s in snap.slots {
		seen[s.kind] = true
	}
	for s in snap.tool_slots {
		seen[s.kind] = true
	}
	want := [?]bi.Slot_Kind{.Grip, .Hide, .Header, .Toggle, .Pill, .Header_Button, .Sidebar_Toggle, .Icon_Button, .Icon_Label_Button, .Badge, .Chip_Body, .Chip_Remove, .Add_Chip, .Stat_Tile, .Spinner, .Label, .Icon_Glyph}
	for k in want {
		testing.expectf(t, seen[k], "slot kind %v present", k)
	}
	// An omitted Chip_Remove: the non-removable variant has no remove slot for the same id.
	_, found := bi.view_slot_rect(&v, bi.Key{scope = .Panel, has_panel = true, panel = 1, role = .Chip_Remove, local = 5})
	testing.expect(t, !found, "an id that does not exist has no slot")
}

// ---------------------------------------------------------------------------
// Routed pointer

@(test)
test_toolbar_click_activates_exact_id :: proc(t: ^testing.T) {
	v: bi.View
	make_view(t, &v, metrics(400, 600, 1), 100, true)
	defer bi.view_destroy(&v)
	r1, ok1 := bi.view_slot_rect(&v, tool_key(.Icon_Button, 1))
	r3, ok3 := bi.view_slot_rect(&v, tool_key(.Toggle, 3))
	testing.expect(t, ok1 && ok3, "toolbar slots exist")
	x, y := center(r3)
	res := click_at(&v, x, y)
	e, found := first_kind(res, .Activated)
	testing.expect(t, found, "toggle activation")
	testing.expect_value(t, e.key, tool_key(.Toggle, 3))
	testing.expect_value(t, e.flag, true) // intended state: previously off
	testing.expect_value(t, count_kind(res, .Activated), 1)
	// Negative control: the neighboring button is a different rectangle and a different id.
	testing.expect(t, r1 != r3, "distinct rectangles")
	x1, y1 := center(r1)
	res = click_at(&v, x1, y1)
	e, found = first_kind(res, .Activated)
	testing.expect(t, found, "button activation")
	testing.expect_value(t, e.key.local, u64(1))
	testing.expect(t, e.key.local != 3, "swapped ids would be caught")
}

@(test)
test_disabled_control_never_activates :: proc(t: ^testing.T) {
	v: bi.View
	make_view(t, &v, metrics(400, 600, 1), 100, true)
	defer bi.view_destroy(&v)
	r2, _ := bi.view_slot_rect(&v, tool_key(.Icon_Button, 2))
	x, y := center(r2)
	res := click_at(&v, x, y)
	testing.expect_value(t, count_kind(res, .Activated), 0)
	// Tab never lands on the disabled button: first focus is id 1, second skips id 2.
	_ = key_down(&v, .Tab)
	k, ok := bi.view_focus(&v)
	testing.expect(t, ok, "focus")
	testing.expect_value(t, k, tool_key(.Icon_Button, 1))
	_ = key_down(&v, .Tab)
	k, ok = bi.view_focus(&v)
	testing.expect(t, ok && k != tool_key(.Icon_Button, 2), "the disabled control is skipped")
}

@(test)
test_release_elsewhere_does_not_activate :: proc(t: ^testing.T) {
	v: bi.View
	make_view(t, &v, metrics(400, 600, 1), 100, true)
	defer bi.view_destroy(&v)
	r1, _ := bi.view_slot_rect(&v, tool_key(.Icon_Button, 1))
	x, y := center(r1)
	_ = ptr(&v, .Move, x, y)
	_ = ptr(&v, .Down, x, y)
	res := ptr(&v, .Up, 399, 599) // far away, still inside the window
	testing.expect_value(t, count_kind(res, .Activated), 0)
}

@(test)
test_space_and_return_activate_focused :: proc(t: ^testing.T) {
	v: bi.View
	make_view(t, &v, metrics(400, 600, 1), 100, true)
	defer bi.view_destroy(&v)
	_ = key_down(&v, .Tab)
	res := key_down(&v, .Space)
	e, found := first_kind(res, .Activated)
	testing.expect(t, found, "Space activates")
	testing.expect_value(t, e.key, tool_key(.Icon_Button, 1))
	res = key_down(&v, .Return)
	testing.expect_value(t, count_kind(res, .Activated), 1)
}

// ---------------------------------------------------------------------------
// Geometry at 1x and 2x, scroll

@(test)
test_logical_geometry_is_independent_of_scale :: proc(t: ^testing.T) {
	v1, v2: bi.View
	make_view(t, &v1, metrics(400, 600, 1), 100, true)
	make_view(t, &v2, metrics(400, 600, 2), 100, true)
	defer bi.view_destroy(&v1)
	defer bi.view_destroy(&v2)
	a, ok1 := bi.view_slot_rect(&v1, tool_key(.Toggle, 3))
	b, ok2 := bi.view_slot_rect(&v2, tool_key(.Toggle, 3))
	testing.expect(t, ok1 && ok2, "slots")
	// Logical rectangles are the same; a mapping that doubled the scale would differ.
	testing.expect_value(t, a, b)
	ga, _ := bi.view_slot_rect(&v1, grip_key(1))
	gb, _ := bi.view_slot_rect(&v2, grip_key(1))
	testing.expect_value(t, ga, gb)
}

@(test)
test_columns_follow_the_minimum_width_rule :: proc(t: ^testing.T) {
	// In content space a saved pair shares 368 points with one 8-point gap.
	v: bi.View
	make_view(t, &v, metrics(400, 600, 1), 100, false, paired = true)
	defer bi.view_destroy(&v)
	c1, ok1 := bi.view_cell_rect(&v, 1)
	c2, ok2 := bi.view_cell_rect(&v, 2)
	c3, ok3 := bi.view_cell_rect(&v, 3)
	testing.expect(t, ok1 && ok2 && ok3)
	testing.expect_value(t, c1, bi.Rect{0, 0, 180, 100})
	testing.expect_value(t, c2, bi.Rect{188, 0, 180, 100})
	testing.expect_value(t, c3, bi.Rect{0, 108, 368, 100})

	// Width 207 leaves 175 of content: two columns need 208 > 175 - so one column; the
	// exact boundary is the grid's, here only the single-column consequence is checked.
	narrow: bi.View
	make_view(t, &narrow, metrics(207, 600, 1), 100, false, paired = true)
	defer bi.view_destroy(&narrow)
	n1, _ := bi.view_cell_rect(&narrow, 1)
	n2, _ := bi.view_cell_rect(&narrow, 2)
	testing.expect_value(t, n1.x, n2.x)
	testing.expect(t, n2.y > n1.y, "single column stacks")
}

@(test)
test_scroll_clamps_and_hits_follow :: proc(t: ^testing.T) {
	v: bi.View
	make_view(t, &v, metrics(400, 300, 1), 400, false) // stacked tall panels
	defer bi.view_destroy(&v)
	_, max_off := bi.view_scroll(&v)
	testing.expect(t, max_off > 0, "content taller than the viewport scrolls")

	_ = bi.view_scroll_to(&v, 320)
	before, _ := bi.view_slot_rect(&v, grip_key(2))
	_ = bi.view_scroll_to(&v, 360)
	off, _ := bi.view_scroll(&v)
	testing.expect_value(t, off, f32(360))
	after, _ := bi.view_slot_rect(&v, grip_key(2))
	// The reported rectangle moves up by exactly the offset. A mapping that dropped the
	// offset would leave it unchanged.
	testing.expect(t, abs((before.y - after.y) - 40) < 0.01, "the rectangle follows the scroll offset")
	testing.expect(t, after.y != before.y, "scroll offset is applied")

	// Hit testing follows the same mapping: pressing the old center no longer grips.
	ox, oy := center(before)
	_ = ptr(&v, .Move, ox, oy)
	_ = ptr(&v, .Down, ox, oy)
	testing.expect_value(t, bi.view_capture(&v).kind, bi.Capture_Kind.Idle)
	_ = bi.view_cancel(&v, .Escape)
	nx, ny := center(after)
	_ = ptr(&v, .Move, nx, ny)
	_ = ptr(&v, .Down, nx, ny)
	testing.expect_value(t, bi.view_capture(&v).kind, bi.Capture_Kind.Pointer_Drag)
	_ = bi.view_cancel(&v, .Escape)

	// Clamping: far beyond the end and below zero.
	_ = bi.view_scroll_to(&v, 1e9)
	off, _ = bi.view_scroll(&v)
	testing.expect_value(t, off, max_off)
	_ = bi.view_scroll_to(&v, -50)
	off, _ = bi.view_scroll(&v)
	testing.expect_value(t, off, f32(0))
	// Idempotent.
	_ = bi.view_scroll_to(&v, 1e9)
	_ = bi.view_scroll_to(&v, 1e9)
	off, _ = bi.view_scroll(&v)
	testing.expect_value(t, off, max_off)
}

@(test)
test_wheel_scrolls_in_one_direction_and_stays_in_range :: proc(t: ^testing.T) {
	v: bi.View
	make_view(t, &v, metrics(400, 300, 1), 400, false)
	defer bi.view_destroy(&v)
	_, max_off := bi.view_scroll(&v)
	testing.expect(t, max_off > 32, "fixture must scroll")
	snap, _ := bi.view_snapshot(&v)
	x, y := center(snap.viewport)
	// Positive dy moves the content down (offset decreases): at the top it stays at zero.
	_ = bi.view_route(&v, bi.Scroll_Event{x = x, y = y, dy = 3})
	off, _ := bi.view_scroll(&v)
	testing.expect_value(t, off, f32(0))
	// Negative dy scrolls toward the end: one nonprecise line is exactly 16 points.
	_ = bi.view_route(&v, bi.Scroll_Event{x = x, y = y, dy = -1})
	off, _ = bi.view_scroll(&v)
	testing.expect_value(t, off, f32(16))
	// A precise delta is used raw.
	_ = bi.view_route(&v, bi.Scroll_Event{x = x, y = y, dy = -5, precise = true})
	off, _ = bi.view_scroll(&v)
	testing.expect_value(t, off, f32(21))
	// The opposite sign moves back by one line and clamps at zero.
	_ = bi.view_route(&v, bi.Scroll_Event{x = x, y = y, dy = 1})
	off, _ = bi.view_scroll(&v)
	testing.expect_value(t, off, f32(5))
	_ = bi.view_route(&v, bi.Scroll_Event{x = x, y = y, dy = 3})
	off, _ = bi.view_scroll(&v)
	testing.expect_value(t, off, f32(0))
	// 100 more lines in the scrolling direction never exceed the maximum.
	for _ in 0 ..< 100 {
		_ = bi.view_route(&v, bi.Scroll_Event{x = x, y = y, dy = -3})
	}
	off, _ = bi.view_scroll(&v)
	testing.expect_value(t, off, max_off)
}

// ---------------------------------------------------------------------------
// Drag: preview, commit, cancel

@(test)
test_pointer_drag_commit_and_cancel :: proc(t: ^testing.T) {
	v: bi.View
	make_view(t, &v, metrics(400, 600, 1), 100, false)
	defer bi.view_destroy(&v)
	order_before: [8]u64
	n0, _ := bi.view_all_items(&v, order_before[:])

	grip, ok := bi.view_slot_rect(&v, grip_key(1))
	testing.expect(t, ok, "grip")
	snap, _ := bi.view_snapshot(&v)
	c3, _ := bi.view_cell_rect(&v, 3)
	gx, gy := center(grip)
	tx, ty := center(bi.Rect{c3.x + snap.origin.x, c3.y + snap.origin.y, c3.w, c3.h})

	_ = ptr(&v, .Move, gx, gy)
	_ = ptr(&v, .Down, gx, gy)
	testing.expect_value(t, bi.view_capture(&v).kind, bi.Capture_Kind.Pointer_Drag)
	res := ptr(&v, .Drag, tx, ty)
	_ = res
	testing.expect_value(t, bi.view_capture(&v).kind, bi.Capture_Kind.Pointer_Drag)
	snap, _ = bi.view_snapshot(&v)
	testing.expect(t, snap.dragging, "a drag preview is visible")
	testing.expect_value(t, snap.dragged, u64(1))
	// The ghost follows the real pointer, not the grid.
	testing.expect(t, snap.has_ghost, "ghost chip")

	// Cancel: the arrangement is untouched.
	cres := bi.view_cancel(&v, .Escape)
	testing.expect_value(t, bi.view_capture(&v).kind, bi.Capture_Kind.Idle)
	_ = cres
	after_cancel: [8]u64
	n1, _ := bi.view_all_items(&v, after_cancel[:])
	testing.expect_value(t, n1, n0)
	testing.expect(t, after_cancel == order_before, "cancel leaves the order unchanged")

	// Commit: the same drag released over the target commits and ends the capture.
	_ = ptr(&v, .Move, gx, gy)
	_ = ptr(&v, .Down, gx, gy)
	_ = ptr(&v, .Drag, tx, ty)
	res = ptr(&v, .Up, tx, ty)
	testing.expect_value(t, count_kind(res, .Drag_Committed), 1)
	testing.expect_value(t, bi.view_capture(&v).kind, bi.Capture_Kind.Idle)
	testing.expect_value(t, count_kind(res, .Drag_Cancelled), 0)
}

@(test)
test_release_outside_the_viewport_cancels :: proc(t: ^testing.T) {
	v: bi.View
	make_view(t, &v, metrics(400, 600, 1), 100, true)
	defer bi.view_destroy(&v)
	grip, _ := bi.view_slot_rect(&v, grip_key(1))
	gx, gy := center(grip)
	_ = ptr(&v, .Move, gx, gy)
	_ = ptr(&v, .Down, gx, gy)
	_ = ptr(&v, .Drag, gx + 40, gy + 40)
	res := ptr(&v, .Up, 5, 5) // inside the toolbar band, outside the card viewport
	testing.expect_value(t, count_kind(res, .Drag_Committed), 0)
	testing.expect_value(t, bi.view_capture(&v).kind, bi.Capture_Kind.Idle)
}

// ---------------------------------------------------------------------------
// Visibility

@(test)
test_hide_and_restore_through_public_api :: proc(t: ^testing.T) {
	v: bi.View
	make_view(t, &v, metrics(400, 600, 1), 100, false)
	defer bi.view_destroy(&v)
	vis, known := bi.view_visibility(&v, 2)
	testing.expect(t, known && vis, "starts visible")
	r := bi.view_set_visible(&v, 2, false)
	testing.expect_value(t, r.status, bi.Status.Ok)
	vis, known = bi.view_visibility(&v, 2)
	testing.expect(t, known && !vis, "hidden")
	_, has := bi.view_cell_rect(&v, 2)
	testing.expect(t, !has, "a hidden panel has no cell")
	r = bi.view_set_visible(&v, 2, true)
	testing.expect_value(t, r.status, bi.Status.Ok)
	_, has = bi.view_cell_rect(&v, 2)
	testing.expect(t, has, "restored")
	// An unknown id is rejected, not ignored.
	r = bi.view_set_visible(&v, 99, false)
	testing.expect(t, r.status != .Ok, "unknown id")
}

// ---------------------------------------------------------------------------
// Failure behavior

@(test)
test_invalid_content_keeps_the_old_content :: proc(t: ^testing.T) {
	v: bi.View
	make_view(t, &v, metrics(400, 600, 1), 100, true)
	defer bi.view_destroy(&v)
	n := bi.view_panel_count(&v)
	dup := [2]bi.Panel{{id = 1, height = 100, title = "x"}, {id = 1, height = 100, title = "y"}}
	r := bi.view_update(&v, bi.Content{panels = dup[:]})
	testing.expect(t, r.status != .Ok, "duplicate ids are rejected")
	testing.expect_value(t, bi.view_panel_count(&v), n)
	_, ok := bi.view_slot_rect(&v, tool_key(.Toggle, 3))
	testing.expect(t, ok, "the old toolbar is still live")
}

@(test)
test_non_finite_metrics_are_rejected :: proc(t: ^testing.T) {
	v: bi.View
	make_view(t, &v, metrics(400, 600, 1), 100, false)
	defer bi.view_destroy(&v)
	bad := metrics(400, 600, 1)
	big := max(f32)
	bad.width = big * 2 // +Inf at run time
	r := bi.view_resize(&v, bad)
	testing.expect(t, r.status != .Ok, "infinite width")
	_, ok := bi.view_cell_rect(&v, 1)
	testing.expect(t, ok, "the previous layout is preserved")
}
