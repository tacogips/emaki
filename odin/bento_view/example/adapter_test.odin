#+build darwin
#+test
package main

// Adapter and host-effect tests. No window and no GPU: window event structs go through the
// adapter into a real view, and app_apply_effects applies the copied effects to the host
// state. Each case has a negative arm that a broken adapter or host would fail.

import "core:testing"
import "core:unicode/utf8"
import bi "../interaction"
import window "../../../vendor/gekko/window"

t_width :: proc(user: rawptr, text: string, size: f32, bold: bool) -> f32 {
	return f32(utf8.rune_count_in_string(text)) * 7
}

t_fit :: proc(user: rawptr, text: string, size: f32, bold: bool, max_width: f32) -> int {
	used: f32 = 0
	n := 0
	for r in text {
		if used + 7 > max_width + 0.001 {
			break
		}
		used += 7
		n += utf8.rune_size(r)
	}
	return n
}

test_app_make :: proc(t: ^testing.T) -> ^App {
	a := new(App)
	if bi.view_init(&a.view, bi.Config{max_panels = PANEL_COUNT}, context.allocator) != .Ok {
		free(a)
		testing.fail_now(t, "view_init")
	}
	bi.view_set_measurer(&a.view, bi.Measurer{width = t_width, fit = t_fit})
	a.view_ready = true
	adapter_init(&a.ad, &a.view)
	data_init(&a.data)
	c := data_content(&a.data)
	if r := bi.view_load(&a.view, c); r.status != .Ok {
		bi.view_destroy(&a.view)
		free(a)
		testing.fail_now(t, "view_load")
	}
	out := adapter_resize(&a.ad, window.Metrics{width = 560, height = 900, scale = 1, pixel_w = 560, pixel_h = 900, revision = 1})
	testing.expect(t, !out.failed)
	return a
}

test_app_free :: proc(a: ^App) {
	bi.view_destroy(&a.view)
	free(a)
}

center_of :: proc(r: bi.Rect) -> (f64, f64) {
	return f64(r.x + r.w * 0.5), f64(r.y + r.h * 0.5)
}

// click sends Move, Down and Up through the adapter for a control and applies the effects
// once, like the GUI. It returns false when the control has no slot.
click :: proc(a: ^App, k: bi.Key) -> bool {
	r, ok := bi.view_slot_rect(&a.view, k)
	if !ok {
		return false
	}
	x, y := center_of(r)
	adapter_pointer(&a.ad, window.Pointer{kind = .Move, x = x, y = y})
	adapter_pointer(&a.ad, window.Pointer{kind = .Down, x = x, y = y, click_count = 1})
	adapter_pointer(&a.ad, window.Pointer{kind = .Up, x = x, y = y, click_count = 1})
	_ = app_apply_effects(a)
	return true
}

chip_remove_key :: proc(panel: u64) -> bi.Key {
	return bi.Key{scope = .Toolbar, has_panel = true, panel = panel, role = .Chip_Remove, local = ID_CHIP_BASE + panel - 1}
}

chip_add_key :: proc(panel: u64) -> bi.Key {
	return bi.Key{scope = .Toolbar, has_panel = true, panel = panel, role = .Chip_Add, local = ID_ADD_BASE + panel - 1}
}

@(test)
test_key_codes_map_exactly :: proc(t: ^testing.T) {
	testing.expect_value(t, key_code(window.KEY_TAB), bi.Key_Code.Tab)
	testing.expect_value(t, key_code(window.KEY_SPACE), bi.Key_Code.Space)
	testing.expect_value(t, key_code(window.KEY_RETURN), bi.Key_Code.Return)
	testing.expect_value(t, key_code(window.KEY_KEYPAD_ENTER), bi.Key_Code.Return)
	testing.expect_value(t, key_code(window.KEY_ESCAPE), bi.Key_Code.Escape)
	testing.expect_value(t, key_code(window.KEY_UP), bi.Key_Code.Up)
	testing.expect_value(t, key_code(window.KEY_DOWN), bi.Key_Code.Down)
	testing.expect_value(t, key_code(window.KEY_LEFT), bi.Key_Code.Left)
	testing.expect_value(t, key_code(window.KEY_RIGHT), bi.Key_Code.Right)
	testing.expect_value(t, key_code(0), bi.Key_Code.Other)
	testing.expect_value(t, key_code(window.KEY_UP + 1), bi.Key_Code.Other)
}

@(test)
test_adapter_ignores_flag_changes_and_unmapped_keys :: proc(t: ^testing.T) {
	a := test_app_make(t)
	defer test_app_free(a)
	before := a.ad.events
	out := adapter_key(&a.ad, window.Key{kind = .Flags_Changed, key_code = window.KEY_TAB})
	testing.expect(t, !out.consumed && !out.redraw)
	out = adapter_key(&a.ad, window.Key{kind = .Down, key_code = 0})
	testing.expect(t, !out.consumed && !out.redraw)
	testing.expect_value(t, a.ad.events, before)
	// A mapped key reaches the view: Tab focuses the first control.
	out = adapter_key(&a.ad, window.Key{kind = .Down, key_code = window.KEY_TAB})
	testing.expect(t, out.consumed)
	testing.expect_value(t, a.ad.events, before + 1)
	_, has := bi.view_focus(&a.view)
	testing.expect(t, has)
}

@(test)
test_wheel_sign_through_the_adapter_is_exact :: proc(t: ^testing.T) {
	a := test_app_make(t)
	defer test_app_free(a)
	// A short window so the content scrolls.
	adapter_resize(&a.ad, window.Metrics{width = 560, height = 300, scale = 1, pixel_w = 560, pixel_h = 300, revision = 2})
	snap, ok := bi.view_snapshot(&a.view)
	testing.expect(t, ok)
	x, y := center_of(snap.viewport)
	_, max_off := bi.view_scroll(&a.view)
	testing.expect(t, max_off > 32)
	adapter_scroll(&a.ad, window.Scroll{x = x, y = y, dy = 3})
	off, _ := bi.view_scroll(&a.view)
	testing.expect_value(t, off, f32(0))
	adapter_scroll(&a.ad, window.Scroll{x = x, y = y, dy = -2})
	off, _ = bi.view_scroll(&a.view)
	testing.expect_value(t, off, f32(32))
	adapter_scroll(&a.ad, window.Scroll{x = x, y = y, dy = -4, precise = true})
	off, _ = bi.view_scroll(&a.view)
	testing.expect_value(t, off, f32(36))
}

@(test)
test_toolbar_click_flips_theme_and_toggles_spinner :: proc(t: ^testing.T) {
	a := test_app_make(t)
	defer test_app_free(a)
	was := a.data.dark
	testing.expect(t, click(a, bi.Key{scope = .Toolbar, role = .Icon_Button, local = ID_THEME}))
	testing.expect(t, a.data.dark != was)
	spin := a.data.spin_on
	testing.expect(t, click(a, bi.Key{scope = .Toolbar, role = .Toggle, local = ID_SPIN}))
	testing.expect(t, a.data.spin_on != spin)
	rev := a.content_rev
	testing.expect(t, click(a, bi.Key{scope = .Toolbar, role = .Icon_Label_Button, local = ID_REFRESH}))
	testing.expect_value(t, a.data.refreshes, 1)
	testing.expect(t, a.content_rev > rev)
	testing.expect(t, !a.failed)
}

@(test)
test_panel_controls_change_host_state :: proc(t: ^testing.T) {
	a := test_app_make(t)
	defer test_app_free(a)
	menu := a.data.menu_on
	testing.expect(t, click(a, bi.Key{scope = .Panel, has_panel = true, panel = PANEL_CONTROLS, role = .Icon_Button, local = ID_IN_MENU}))
	testing.expect(t, a.data.menu_on != menu)
	collapsed := a.data.sidebar_collapsed
	testing.expect(t, click(a, bi.Key{scope = .Panel, has_panel = true, panel = PANEL_CONTROLS, role = .Sidebar_Toggle, local = ID_IN_SIDEBAR}))
	testing.expect(t, a.data.sidebar_collapsed != collapsed)
	testing.expect(t, click(a, bi.Key{scope = .Panel, has_panel = true, panel = PANEL_CONTROLS, role = .Header_Button, local = ID_IN_HEADER}))
	testing.expect_value(t, a.data.header_clicks, 1)
	testing.expect(t, click(a, bi.Key{scope = .Panel, has_panel = true, panel = PANEL_ACTIVITY, role = .Pill, local = 3}))
	testing.expect_value(t, a.data.pill, 1)
	testing.expect(t, !a.failed)
}

@(test)
test_disabled_control_click_has_no_effect :: proc(t: ^testing.T) {
	a := test_app_make(t)
	defer test_app_free(a)
	rev, activated := a.content_rev, a.ad.activated
	menu := a.data.menu_on
	testing.expect(t, click(a, bi.Key{scope = .Panel, has_panel = true, panel = PANEL_CONTROLS, role = .Icon_Button, local = 3}))
	testing.expect_value(t, a.ad.activated, activated)
	testing.expect_value(t, a.content_rev, rev)
	testing.expect_value(t, a.data.menu_on, menu)
}

@(test)
test_in_panel_chip_remove_edits_the_list_and_never_hides_the_panel :: proc(t: ^testing.T) {
	a := test_app_make(t)
	defer test_app_free(a)
	testing.expect(t, click(a, bi.Key{scope = .Panel, has_panel = true, panel = PANEL_BADGES, role = .Chip_Remove, local = ID_IN_ALPHA}))
	testing.expect(t, !a.data.alpha_on)
	vis, known := bi.view_visibility(&a.view, PANEL_BADGES)
	testing.expect(t, known && vis)
	testing.expect(t, click(a, bi.Key{scope = .Panel, has_panel = true, panel = PANEL_BADGES, role = .Chip_Add, local = ID_IN_ADD_ALPHA}))
	testing.expect(t, a.data.alpha_on)
}

@(test)
test_toolbar_chips_follow_visibility_and_focus_repairs_to_the_counterpart :: proc(t: ^testing.T) {
	a := test_app_make(t)
	defer test_app_free(a)
	// Both kinds exist exactly where the panel state says: only a remove chip while shown.
	_, rm_ok := bi.view_slot_rect(&a.view, chip_remove_key(5))
	_, add_ok := bi.view_slot_rect(&a.view, chip_add_key(5))
	testing.expect(t, rm_ok && !add_ok)
	testing.expect(t, click(a, chip_remove_key(5)))
	vis, known := bi.view_visibility(&a.view, 5)
	testing.expect(t, known && !vis)
	_, rm_ok = bi.view_slot_rect(&a.view, chip_remove_key(5))
	_, add_ok = bi.view_slot_rect(&a.view, chip_add_key(5))
	testing.expect(t, !rm_ok && add_ok)
	f, has := bi.view_focus(&a.view)
	testing.expect(t, has && f == chip_add_key(5))
	testing.expect(t, click(a, chip_add_key(5)))
	vis, known = bi.view_visibility(&a.view, 5)
	testing.expect(t, known && vis)
	f, has = bi.view_focus(&a.view)
	testing.expect(t, has && f == chip_remove_key(5))
	testing.expect(t, !a.failed)
}

@(test)
test_every_panel_can_be_hidden_and_restored_from_all_hidden :: proc(t: ^testing.T) {
	a := test_app_make(t)
	defer test_app_free(a)
	for id in 1 ..= u64(PANEL_COUNT) {
		testing.expect(t, click(a, chip_remove_key(id)))
	}
	for id in 1 ..= u64(PANEL_COUNT) {
		vis, known := bi.view_visibility(&a.view, id)
		testing.expect(t, known && !vis)
		_, add_ok := bi.view_slot_rect(&a.view, chip_add_key(id))
		testing.expect(t, add_ok)
	}
	testing.expect(t, click(a, chip_add_key(3)))
	vis, known := bi.view_visibility(&a.view, 3)
	testing.expect(t, known && vis)
	testing.expect(t, !a.failed)
}

@(test)
test_initial_arrangement_has_paired_and_single_rows :: proc(t: ^testing.T) {
	a := test_app_make(t)
	defer test_app_free(a)
	r1, ok1 := bi.view_cell_rect(&a.view, 1)
	r2, ok2 := bi.view_cell_rect(&a.view, 2)
	r5, ok5 := bi.view_cell_rect(&a.view, 5)
	testing.expect(t, ok1 && ok2 && ok5)
	testing.expect_value(t, r1.y, r2.y) // 1 and 2 share a row
	testing.expect(t, r5.y > r1.y) // 5 is alone on a later row
}

@(test)
test_smoke_scroll_survives_window_growth_and_content_rebuild :: proc(t: ^testing.T) {
	a := test_app_make(t)
	defer test_app_free(a)
	adapter_resize(&a.ad, window.Metrics{width = 628, height = 721, scale = 2, pixel_w = 1256, pixel_h = 1442, revision = 2})
	_, normal := bi.view_scroll(&a.view)
	testing.expect_value(t, normal, f32(0))

	a.smoke = true
	testing.expect(t, bi.view_load(&a.view, app_content(a)).status == .Ok)
	testing.expect(t, click(a, bi.Key{scope = .Toolbar, role = .Icon_Label_Button, local = ID_REFRESH}))
	testing.expect(t, click(a, bi.Key{scope = .Toolbar, role = .Toggle, local = ID_SPIN}))
	testing.expect(t, !a.failed && a.data.refreshes == 1 && !a.data.spin_on)
	snap, ok := bi.view_snapshot(&a.view)
	testing.expect(t, ok && snap.max_scroll >= 32)
	x, y := center_of(snap.viewport)
	adapter_scroll(&a.ad, window.Scroll{x = x, y = y, dy = -2})
	off, _ := bi.view_scroll(&a.view)
	testing.expect_value(t, off, f32(32))

	a.smoke = false
	testing.expect(t, bi.view_load(&a.view, app_content(a)).status == .Ok)
	_, restored := bi.view_scroll(&a.view)
	testing.expect_value(t, restored, normal)
}
