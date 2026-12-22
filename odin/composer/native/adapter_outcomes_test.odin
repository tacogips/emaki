#+build darwin
#+test
package composer_native

import "base:runtime"
import "core:testing"
import composer ".."
import ui "../../../vendor/gekko/ui"
import win "../../../vendor/gekko/window"
import text "../../../vendor/gekko/text"

// These tests run without a window. They drive the adapter state that the native
// callbacks use and cover both composer kinds.
both_modes :: [2]composer.Mode{.Code, .Rich}

@(test)
native_submit_notifies_for_both_kinds :: proc(t: ^testing.T) {
 for mode in both_modes {
  c: composer.Controller
  cfg := composer.config_default(); cfg.mode = mode
  if composer.controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  composer.controller_set_focus(&c, true)
  applied, _ := composer.controller_insert(&c, "hello")
  testing.expect(t, applied)
  probe: Submit_Probe
  a := bound_adapter(&c, &probe)
  probe.adapter = &a
  before := a.render.requested
  result, err, accepted := submit(&a)
  testing.expect(t, accepted && err == .None && result == .Submitted)
  testing.expect_value(t, probe.calls, 1)
  testing.expect(t, probe.text_ok && probe.reentry_rejected && !a.busy)
  testing.expect(t, a.render.requested == before + 1)
  delete(a.dirty_ids)
  composer.controller_destroy(&c)
 }
}

@(test)
native_unfocused_submit_keeps_live_draft_for_both_kinds :: proc(t: ^testing.T) {
 for mode in both_modes {
  c: composer.Controller
  cfg := composer.config_default(); cfg.mode = mode
  if composer.controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  composer.controller_set_focus(&c, true)
  applied, _ := composer.controller_insert(&c, "下書き😀")
  testing.expect(t, applied)
  composer.controller_set_focus(&c, false)
  probe: Submit_Probe
  a := bound_adapter(&c, &probe)
  probe.adapter = &a
  result, err, accepted := submit(&a)
  testing.expect(t, accepted && err == .None && result == .Deferred)
  testing.expect_value(t, probe.calls, 0)
  testing.expect(t, composer.controller_draft(&c) == "下書き😀" && composer.controller_history_count(&c) == 0)
  ids, all := dirty_entries(&a)
  testing.expect(t, len(ids) == 0 && !all)
  composer.controller_set_focus(&c, true)
  result, err, accepted = submit(&a)
  testing.expect(t, accepted && err == .None && result == .Submitted)
  delete(a.dirty_ids)
  composer.controller_destroy(&c)
 }
}

@(test)
native_empty_submit_changes_nothing_for_both_kinds :: proc(t: ^testing.T) {
 for mode in both_modes {
  c: composer.Controller
  cfg := composer.config_default(); cfg.mode = mode
  if composer.controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  composer.controller_set_focus(&c, true)
  probe: Submit_Probe
  a := bound_adapter(&c, &probe)
  probe.adapter = &a
  before := a.render.requested
  result, _, accepted := submit(&a)
  testing.expect(t, accepted && result != .Submitted)
  testing.expect_value(t, probe.calls, 0)
  testing.expect(t, composer.controller_history_count(&c) == 0 && a.render.requested == before)
  ids, _ := dirty_entries(&a)
  testing.expect(t, len(ids) == 0)
  delete(a.dirty_ids)
  composer.controller_destroy(&c)
 }
}

@(test)
native_stream_lifecycle_and_errors_for_both_kinds :: proc(t: ^testing.T) {
 for mode in both_modes {
  c: composer.Controller
  cfg := composer.config_default(); cfg.mode = mode
  if composer.controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  probe: Submit_Probe
  a := bound_adapter(&c, &probe)
  probe.adapter = &a
  id, err, accepted := start_stream(&a)
  testing.expect(t, accepted && err == .None && id == 0)
  ids, all := dirty_entries(&a)
  testing.expect(t, len(ids) == 1 && ids[0] == id && !all)
  testing.expect(t, clear_dirty(&a))
  before := a.render.requested
  applied, aerr, accepted2 := append_by_id(&a, id, "二😀")
  testing.expect(t, applied && aerr == .None && accepted2)
  testing.expect(t, a.render.requested == before + 1)
  ids, _ = dirty_entries(&a)
  testing.expect(t, len(ids) == 1 && ids[0] == id)
  testing.expect(t, clear_dirty(&a))
  // Unknown ids and invalid UTF-8 leave the view clean.
  before = a.render.requested
  applied, aerr, _ = append_by_id(&a, 999, "x")
  testing.expect(t, !applied && aerr == .None)
  bad_bytes := [2]u8{0xff, 0xfe}
  bad := transmute(string)runtime.Raw_String{raw_data(bad_bytes[:]), len(bad_bytes)}
  applied, aerr, _ = append_by_id(&a, id, bad)
  testing.expect(t, !applied && aerr == .Invalid_Utf8)
  found, _ := finish_by_id(&a, 999)
  testing.expect(t, !found)
  ids, _ = dirty_entries(&a)
  testing.expect(t, len(ids) == 0 && a.render.requested == before)
  entry, ok := composer.controller_history_entry_by_id(&c, id)
  testing.expect(t, ok && entry.content == "二😀" && entry.streaming)
  // Finish marks the entry dirty and late appends are ignored.
  found, accepted = finish_by_id(&a, id)
  testing.expect(t, found && accepted)
  ids, _ = dirty_entries(&a)
  testing.expect(t, len(ids) == 1 && ids[0] == id)
  applied, aerr, _ = append_by_id(&a, id, "late")
  testing.expect(t, !applied && aerr == .None)
  entry, ok = composer.controller_history_entry_by_id(&c, id)
  testing.expect(t, ok && entry.content == "二😀" && !entry.streaming)
  delete(a.dirty_ids)
  composer.controller_destroy(&c)
 }
}

@(test)
native_snapshot_is_owned_and_released_for_both_kinds :: proc(t: ^testing.T) {
 for mode in both_modes {
  c: composer.Controller
  cfg := composer.config_default(); cfg.mode = mode
  if composer.controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  probe: Submit_Probe
  a := bound_adapter(&c, &probe)
  probe.adapter = &a
  id, _, _ := start_stream(&a)
  _, _, _ = append_by_id(&a, id, "一")
  snap: composer.History_Snapshot
  err, accepted := snapshot(&a, &snap)
  testing.expect(t, err == .None && accepted)
  _, _, _ = append_by_id(&a, id, "続")
  old, found := composer.history_snapshot_entry_by_id(&snap, id)
  testing.expect(t, found && old.content == "一")
  live, live_found := composer.controller_history_entry_by_id(&c, id)
  testing.expect(t, live_found && live.content == "一続")
  composer.history_snapshot_destroy(&snap)
  _, accepted = snapshot(nil, &snap)
  testing.expect(t, !accepted)
  delete(a.dirty_ids)
  composer.controller_destroy(&c)
 }
}

@(test)
native_busy_adapter_refuses_every_mutation :: proc(t: ^testing.T) {
 c: composer.Controller
 testing.expect_value(t, composer.controller_init(&c, composer.config_default()), .None)
 defer composer.controller_destroy(&c)
 probe: Submit_Probe
 a := bound_adapter(&c, &probe)
 defer delete(a.dirty_ids)
 a.busy = true
 _, _, accepted := start_stream(&a)
 testing.expect(t, !accepted)
 _, _, accepted = append_by_id(&a, 0, "x")
 testing.expect(t, !accepted)
 _, accepted = finish_by_id(&a, 0)
 testing.expect(t, !accepted)
 testing.expect(t, !clear_dirty(&a))
 testing.expect(t, composer.controller_history_count(&c) == 0)
}

@(test)
native_routing_guards_and_blur :: proc(t: ^testing.T) {
 for mode in both_modes {
  c: composer.Controller
  cfg := composer.config_default(); cfg.mode = mode
  if composer.controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  probe: Submit_Probe
  a := bound_adapter(&c, &probe)
  probe.adapter = &a
  scene: ui.Window
  testing.expect(t, !configure_routing(&a, nil, 1, 2, 1, 0))
  testing.expect(t, !configure_routing(&a, &scene, 0, 2, 1, 0))
  testing.expect(t, !configure_routing(&a, &scene, 1, 1, 1, 0))
  testing.expect(t, !configure_routing(&a, &scene, 1, 2, 0, 0))
  testing.expect(t, !configure_routing(nil, &scene, 1, 2, 1, 0))
  testing.expect(t, a.scene == nil)
  // Key events reach the native view only while it is first responder.
  testing.expect(t, !route_key(nil, &a, win.Key{kind = .Down}))
  testing.expect(t, !route_key(nil, nil, win.Key{kind = .Down}))
  route_scroll(nil, nil, win.Scroll{})
  // Losing window focus blurs the controller and requests a repaint.
  composer.controller_set_focus(&c, true)
  before := a.render.requested
  route_focus(nil, &a, true)
  testing.expect(t, composer.controller_focused(&c) && a.render.requested == before)
  route_focus(nil, &a, false)
  testing.expect(t, !composer.controller_focused(&c) && a.render.requested == before + 1)
  // A busy adapter ignores window focus changes.
  composer.controller_set_focus(&c, true)
  a.busy = true
  route_focus(nil, &a, false)
  testing.expect(t, composer.controller_focused(&c))
  a.busy = false
  delete(a.dirty_ids)
  composer.controller_destroy(&c)
 }
}

// A committed two pane scene with the history above the editor, as the host builds it.
routing_scene :: proc(scene: ^ui.Window) -> (history, editor: ui.ID, ok: bool) {
 ui.window_init(scene)
 h, hok := ui.window_allocate_id(scene)
 e, eok := ui.window_allocate_id(scene)
 if !hok || !eok {return 0, 0, false}
 if ui.begin_frame(scene, ui.Rect{0, 0, 640, 420}) != .None {return 0, 0, false}
 if ui.add_target(scene, h, ui.Rect{0, 0, 640, 260}, .Ordinary, true, ui.Color{}) != .None {ui.abort_frame(scene); return 0, 0, false}
 if ui.add_target(scene, e, ui.Rect{0, 260, 640, 160}, .Ordinary, true, ui.Color{}) != .None {ui.abort_frame(scene); return 0, 0, false}
 if _, err := ui.commit_frame(scene); err != .None {return 0, 0, false}
 return h, e, true
}

@(test)
native_scroll_routes_by_pane_with_scene_scale :: proc(t: ^testing.T) {
 for mode in both_modes {
  c: composer.Controller
  cfg := composer.config_default(); cfg.mode = mode
  if composer.controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  probe: Submit_Probe
  a := bound_adapter(&c, &probe)
  probe.adapter = &a
  scene: ui.Window
  history, editor, built := routing_scene(&scene)
  testing.expect(t, built)
  // The scene is built in pixels at twice the logical scale, so logical y 200 is pixel 400.
  testing.expect(t, configure_routing(&a, &scene, history, editor, 2, 400))
  a.editor_font_size = 10
  // Panes are published in logical points with the history above the editor.
  testing.expect_value(t, a.history_layout.history_height, 130)
  testing.expect_value(t, a.history_layout.editor_height, 80)
  testing.expect_value(t, a.editor_y, 130 + PANE_PAD)
  before := a.render.requested
  // A line wheel step over the editor moves by the font size and repaints.
  route_scroll(nil, &a, win.Scroll{x = 100, y = 200, dy = -3})
  testing.expect_value(t, a.editor_scroll_y, 30)
  testing.expect_value(t, a.render.requested, before + 1)
  // Precise deltas apply unscaled and clamp to content minus pane height.
  route_scroll(nil, &a, win.Scroll{x = 100, y = 200, dy = -900, precise = true})
  testing.expect_value(t, a.editor_scroll_y, 320)
  route_scroll(nil, &a, win.Scroll{x = 100, y = 200, dy = 900, precise = true})
  testing.expect_value(t, a.editor_scroll_y, 0)
  testing.expect_value(t, a.render.requested, before + 3)
  // A clamped scroll changes nothing and does not repaint.
  route_scroll(nil, &a, win.Scroll{x = 100, y = 200, dy = 5, precise = true})
  testing.expect_value(t, a.render.requested, before + 3)
  // Scrolling the empty history never moves the editor and does not repaint.
  route_scroll(nil, &a, win.Scroll{x = 100, y = 50, dy = -3})
  testing.expect_value(t, a.editor_scroll_y, 0)
  testing.expect_value(t, a.history_layout.scroll_y, 0)
  testing.expect_value(t, a.render.requested, before + 3)
  // Outside every pane the event is counted and ignored.
  route_scroll(nil, &a, win.Scroll{x = 900, y = 900, dy = -3})
  testing.expect_value(t, a.editor_scroll_y, 0)
  testing.expect_value(t, a.scroll_receipts, 6)
  testing.expect(t, composer.controller_draft(&c) == "" && probe.calls == 0)
  ui.window_close(&scene)
  delete(a.dirty_ids)
  composer.controller_destroy(&c)
 }
}

@(test)
native_history_scroll_moves_only_the_history_pane_for_both_kinds :: proc(t: ^testing.T) {
 for mode in both_modes {
  c: composer.Controller
  cfg := composer.config_default(); cfg.mode = mode
  if composer.controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  probe: Submit_Probe
  a := bound_adapter(&c, &probe)
  probe.adapter = &a
  history_layout_init(&a.history_layout)
  scene: ui.Window
  history, editor, built := routing_scene(&scene)
  testing.expect(t, built)
  testing.expect(t, configure_routing(&a, &scene, history, editor, 2, 400))
  a.editor_font_size = 10
  // Twenty shaped rows overflow the 130 point history pane.
  total := 0.0
  for i in 0 ..< 20 {
   testing.expect_value(t, history_layout_shape_row(&a.history_layout, "row", 0, 3, 10, u64(i)), text.Error.None)
   total += a.history_layout.rows[i].height
  }
  testing.expect(t, total > a.history_layout.history_height)
  limit := total - a.history_layout.history_height
  before := a.render.requested
  // A line step moves by the font size and repaints. The editor offset never changes.
  route_scroll(nil, &a, win.Scroll{x = 100, y = 50, dy = -2})
  testing.expect_value(t, a.history_layout.scroll_y, 20)
  testing.expect_value(t, a.editor_scroll_y, 0)
  testing.expect_value(t, a.render.requested, before + 1)
  // Precise deltas clamp at the end of the content.
  route_scroll(nil, &a, win.Scroll{x = 100, y = 50, dy = -100000, precise = true})
  testing.expect_value(t, a.history_layout.scroll_y, limit)
  testing.expect_value(t, a.render.requested, before + 2)
  // A clamped scroll changes nothing and does not repaint.
  route_scroll(nil, &a, win.Scroll{x = 100, y = 50, dy = -5, precise = true})
  testing.expect_value(t, a.render.requested, before + 2)
  route_scroll(nil, &a, win.Scroll{x = 100, y = 50, dy = 100000, precise = true})
  testing.expect_value(t, a.history_layout.scroll_y, 0)
  testing.expect_value(t, a.render.requested, before + 3)
  testing.expect_value(t, a.editor_scroll_y, 0)
  ui.window_close(&scene)
  delete(a.dirty_ids)
  history_layout_destroy(&a.history_layout)
  composer.controller_destroy(&c)
 }
}

@(test)
native_pointer_routing_needs_the_native_responder :: proc(t: ^testing.T) {
 for mode in both_modes {
  c: composer.Controller
  cfg := composer.config_default(); cfg.mode = mode
  if composer.controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  probe: Submit_Probe
  a := bound_adapter(&c, &probe)
  probe.adapter = &a
  scene: ui.Window
  history, editor, built := routing_scene(&scene)
  testing.expect(t, built)
  testing.expect(t, configure_routing(&a, &scene, history, editor, 2, 400))
  before := a.render.requested
  // Pointer events over the history never take focus or repaint.
  route_pointer(nil, &a, win.Pointer{kind = .Down, x = 100, y = 50})
  testing.expect(t, !composer.controller_focused(&c))
  testing.expect_value(t, a.render.requested, before)
  // Non down events over the editor are ignored.
  route_pointer(nil, &a, win.Pointer{kind = .Up, x = 100, y = 200})
  testing.expect(t, !composer.controller_focused(&c))
  testing.expect_value(t, a.render.requested, before)
  // Without a native first responder a press cannot grant focus, so the controller stays blurred.
  route_pointer(nil, &a, win.Pointer{kind = .Down, x = 100, y = 200})
  testing.expect(t, !composer.controller_focused(&c))
  testing.expect_value(t, a.pointer_receipts, 3)
  testing.expect(t, composer.controller_draft(&c) == "" && probe.calls == 0)
  // A nil user pointer is ignored.
  route_pointer(nil, nil, win.Pointer{kind = .Down})
  ui.window_close(&scene)
  delete(a.dirty_ids)
  composer.controller_destroy(&c)
 }
}

@(test)
native_routing_hooks_install_every_route_and_keep_host_close :: proc(t: ^testing.T) {
 merged := routing_hooks(win.Hooks{close = host_close})
 testing.expect(t, merged.pointer != nil && merged.scroll != nil && merged.key != nil)
 testing.expect(t, merged.focus != nil && merged.draw != nil && merged.disposition != nil)
 testing.expect(t, merged.close == host_close && merged.resize != nil)
 unset := routing_hooks({})
 testing.expect(t, unset.close == route_close && unset.resize == route_resize)
}

host_close :: proc(w: ^win.Window, user: rawptr, nat: win.Native, reason: win.Reason) {}
