#+test
package bento_interaction

// Tooltip placement and dismissal, and mutable theme tokens, through the public view API.

import "core:testing"

TT_ID_IDLE :: 10
TT_ID_SELECTED :: 11
TT_ID_PLAIN :: 12

// tt_view loads a toolbar of three icon buttons: one idle with a description, one selected
// with a description and one without a description.
tt_view :: proc(t: ^testing.T, v: ^View, m: View_Metrics) {
	if view_init(v, Config{max_panels = 8}, context.allocator) != .Ok {
		testing.fail_now(t, "view_init")
	}
	view_set_measurer(v, fx_measurer())
	tools := [3]Item {
		{kind = .Icon_Button, id = TT_ID_IDLE, icon = .Search, description = "Search"},
		{kind = .Icon_Button, id = TT_ID_SELECTED, icon = .Menu, selected = true, description = "Menu opens"},
		{kind = .Icon_Button, id = TT_ID_PLAIN, icon = .Close},
	}
	panels := [1]Panel{{id = 1, height = 300, title = "A"}}
	if r := view_load(v, Content{panels = panels[:], toolbar = tools[:]}); r.status != .Ok {
		testing.fail_now(t, "view_load")
	}
	if r := view_resize(v, m); r.status != .Ok {
		testing.fail_now(t, "view_resize")
	}
}

tt_key :: proc(id: u64) -> Key {
	return Key{scope = .Toolbar, role = .Icon_Button, local = id}
}

tt_hover :: proc(t: ^testing.T, v: ^View, id: u64) -> Rect {
	rect, ok := view_slot_rect(v, tt_key(id))
	testing.expect(t, ok)
	x, y := rect_center(rect)
	ptr(v, .Move, x, y)
	return rect
}

@(test)
test_tooltip_follows_hover_on_idle_and_selected_buttons :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	tt_view(t, &v, FX_METRICS)
	snap, _ := view_snapshot(&v)
	testing.expect(t, !snap.tooltip.active)

	Case :: struct {
		id:   u64,
		text: string,
	}
	for want in ([2]Case{{TT_ID_IDLE, "Search"}, {TT_ID_SELECTED, "Menu opens"}}) {
		id := want.id
		rect := tt_hover(t, &v, id)
		snap, _ = view_snapshot(&v)
		testing.expectf(t, snap.tooltip.active, "no tooltip over %d", id)
		testing.expect(t, snap.tooltip.key == tt_key(id))
		// Fixed 10 point glyphs: text + 16 padding + 2 border, below the control.
		w := f32(len(want.text)) * 10 + 18
		testing.expect_value(t, snap.tooltip.rect.w, w)
		testing.expect_value(t, snap.tooltip.rect.h, 26)
		testing.expect_value(t, snap.tooltip.rect.x, rect.x)
		testing.expect_value(t, snap.tooltip.rect.y, rect.y + rect.h + 4)
	}

	// A control without a description shows none.
	tt_hover(t, &v, TT_ID_PLAIN)
	snap, _ = view_snapshot(&v)
	testing.expect(t, !snap.tooltip.active)
}

@(test)
test_tooltip_is_clamped_inside_the_window :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	m := FX_METRICS
	m.width = 100 // narrower than "Menu opens" (118 wide): width itself is capped
	tt_view(t, &v, m)
	tt_hover(t, &v, TT_ID_SELECTED)
	snap, _ := view_snapshot(&v)
	if !testing.expect(t, snap.tooltip.active) {
		return
	}
	r := snap.tooltip.rect
	testing.expect(t, r.x >= 0 && r.x + r.w <= m.width + 0.001)
	testing.expect(t, r.y >= 0 && r.y + r.h <= m.height + 0.001)
	testing.expect_value(t, r.w, 100)
}

@(test)
test_tooltip_is_dismissed_by_leave_press_scroll_and_relayout :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	tt_view(t, &v, FX_METRICS)

	shown :: proc(v: ^View) -> bool {
		snap, ok := view_snapshot(v)
		return ok && snap.tooltip.active
	}

	// Leave.
	rect := tt_hover(t, &v, TT_ID_IDLE)
	x, y := rect_center(rect)
	testing.expect(t, shown(&v))
	ptr(&v, .Leave, x, y)
	testing.expect(t, !shown(&v))

	// Press.
	tt_hover(t, &v, TT_ID_IDLE)
	testing.expect(t, shown(&v))
	ptr(&v, .Down, x, y)
	testing.expect(t, !shown(&v))
	ptr(&v, .Up, x, y)

	// Scroll. A dismissed tooltip stays dismissed while hover is unchanged; re-enter first.
	ptr(&v, .Leave, x, y)
	tt_hover(t, &v, TT_ID_IDLE)
	testing.expect(t, shown(&v))
	// The wheel acts on the scroll viewport, which excludes the toolbar the pointer rests on.
	vs, _ := view_snapshot(&v)
	vx, vy := rect_center(vs.viewport)
	view_route(&v, Scroll_Event{x = f64(vx), y = f64(vy), dy = -1})
	testing.expect(t, !shown(&v))

	// Relayout: a resize invalidates the hover geometry.
	ptr(&v, .Leave, x, y)
	tt_hover(t, &v, TT_ID_IDLE)
	testing.expect(t, shown(&v))
	m := FX_METRICS
	m.width = 300
	view_resize(&v, m)
	testing.expect(t, !shown(&v))
}

@(test)
test_custom_theme_and_icon_theme_tokens :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	tt_view(t, &v, FX_METRICS)

	th := theme_light()
	th.card_radius = 20
	th.accent = Hsla{0.1, 0.9, 0.5, 1}
	testing.expect_value(t, view_set_theme(&v, th), Status.Ok)
	snap, _ := view_snapshot(&v)
	testing.expect(t, snap.theme == th)
	// Until an independent icon theme is installed, icon tokens follow the Bento theme.
	testing.expect(t, snap.icon_theme == icon_theme_from_bento(th))

	ic := icon_theme_from_bento(theme_dark())
	ic.tooltip_bg = Hsla{0.3, 0.5, 0.4, 1}
	testing.expect_value(t, view_set_icon_theme(&v, ic), Status.Ok)
	snap, _ = view_snapshot(&v)
	testing.expect(t, snap.icon_theme == ic)

	// A later Bento theme change no longer overwrites the custom icon tokens.
	testing.expect_value(t, view_set_theme(&v, theme_dark()), Status.Ok)
	snap, _ = view_snapshot(&v)
	testing.expect(t, snap.theme == theme_dark())
	testing.expect(t, snap.icon_theme == ic)

	// A non-finite token is rejected and leaves the theme unchanged.
	bad := theme_dark()
	zero: f32 // a runtime zero: a literal 0 divisor may be rejected at compile time
	bad.card_radius = bad.card_radius / zero
	testing.expect_value(t, view_set_theme(&v, bad), Status.Invalid_Input)
	snap, _ = view_snapshot(&v)
	testing.expect(t, snap.theme == theme_dark())
}
