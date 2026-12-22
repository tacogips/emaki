#+build darwin
#+test
package composer_native

// Equal pane fixtures. Rectangles, pixel rows and limits are literals from
// ../pane-design.md, not values computed by the production geometry helpers.

import "core:strings"
import "core:testing"
import composer ".."
import editor_scene "../../editor_scene"
import gm "../../../vendor/gekko/gpu"
import ui "../../../vendor/gekko/ui"
import win "../../../vendor/gekko/window"
import text "../../../vendor/gekko/text"

@(private="file")
sized :: proc(width, height: f64, revision: u64) -> win.Metrics {
 return {width = width, height = height, revision = revision}
}

@(private="file")
near :: proc(a, b: f64) -> bool {return abs(a - b) < 1e-9}

@(private="file")
Fixture :: struct {
 c: composer.Controller,
 probe: Submit_Probe,
 a: Adapter,
}

@(private="file")
fixture_init :: proc(t: ^testing.T, f: ^Fixture, mode: composer.Mode) -> bool {
 cfg := composer.config_default(); cfg.mode = mode
 if composer.controller_init(&f.c, cfg) != .None { testing.expect(t, false); return false }
 f.a = bound_adapter(&f.c, &f.probe)
 f.a.editor_font_size = 14
 history_layout_init(&f.a.history_layout)
 composer.controller_set_focus(&f.c, true)
 return true
}

@(private="file")
fixture_destroy :: proc(f: ^Fixture) {
 render_close(&f.a)
 history_layout_destroy(&f.a.history_layout)
 delete(f.a.dirty_ids)
 composer.controller_destroy(&f.c)
}

@(private="file")
fill_input :: proc(t: ^testing.T, f: ^Fixture) {
 lines := strings.repeat("line\n", 30, context.temp_allocator)
 applied, _ := composer.controller_insert(&f.c, lines)
 testing.expect(t, applied)
}

// Returns the total height of the shaped rows.
@(private="file")
fill_history :: proc(t: ^testing.T, f: ^Fixture) -> (total: f64) {
 for i in 0 ..< 30 {
  testing.expect_value(t, history_layout_shape_row(&f.a.history_layout, "row", 0, 3, 14, u64(i)), text.Error.None)
  total += f.a.history_layout.rows[i].height
 }
 return
}

@(private="file")
wheel :: proc(f: ^Fixture, y, dy: f64) {
 route_scroll(nil, &f.a, win.Scroll{x = 20, y = y, dy = dy, precise = true})
}

@(test)
equal_panes_split_points_and_pixel_rows :: proc(t: ^testing.T) {
 Case :: struct {width, height: f64, pixel_height: int, half: f64, top_rows, bottom_rows: f64}
 cases := [?]Case{
  {640, 420, 420, 210, 210, 210},
  {600, 301, 301, 150.5, 150, 151},
  {600, 301, 602, 150.5, 301, 301},
  {600, 301, 451, 150.5, 225, 226},
 }
 for mode in both_modes {
  for k in cases {
   f: Fixture
   if !fixture_init(t, &f, mode) {continue}
   testing.expect(t, update_layout(&f.a, sized(k.width, k.height, 1)))
   history, input, ok := sync_panes(&f.a)
   testing.expect(t, ok)
   testing.expect_value(t, history, Pane{0, 0, k.width, k.half})
   testing.expect_value(t, input, Pane{0, k.half, k.width, k.half})
   testing.expect_value(t, f.a.editor_x, 6)
   testing.expect_value(t, f.a.editor_y, k.half + 6)
   top, bottom := raster_panes(history, input, k.height, k.pixel_height)
   ratio := f64(k.pixel_height) / k.height
   testing.expect(t, near(top.h * ratio, k.top_rows) && near(bottom.y * ratio, k.top_rows))
   testing.expect(t, near(bottom.h * ratio, k.bottom_rows))
   fixture_destroy(&f)
  }
 }
}

@(test)
equal_panes_route_boundaries_and_resize :: proc(t: ^testing.T) {
 Owner :: enum {Miss, History, Input}
 Point :: struct {x, y: f64, owner: Owner}
 points := [?]Point{
  {20, 0, .History}, {20, 150.499, .History}, {20, 150.5, .Input}, {20, 150.501, .Input},
  {20, 300.999, .Input}, {20, 301, .Miss}, {20, -1, .Miss},
  {-1, 10, .Miss}, {0, 10, .History}, {599.999, 10, .History}, {600, 10, .Miss},
 }
 for mode in both_modes {
  f: Fixture
  if !fixture_init(t, &f, mode) {continue}
  testing.expect(t, update_layout(&f.a, sized(640, 420, 1)))
  testing.expect(t, f.a.history_target != ui.NO_ID && f.a.editor_target != ui.NO_ID && f.a.history_target != f.a.editor_target)
  testing.expect_value(t, route_pick(&f.a, 20, 180), f.a.history_target)
  testing.expect(t, update_layout(&f.a, sized(600, 301, 2)))
  testing.expect_value(t, route_pick(&f.a, 20, 180), f.a.editor_target)
  for p in points {
   want: ui.ID = ui.NO_ID
   if p.owner == .History {want = f.a.history_target}
   if p.owner == .Input {want = f.a.editor_target}
   testing.expectf(t, route_pick(&f.a, p.x, p.y) == want, "%v: point %v", mode, p)
  }
  // A stale revision keeps the current panes.
  testing.expect(t, !update_layout(&f.a, sized(640, 420, 1)))
  testing.expect_value(t, f.a.history_layout.history_height, 150.5)
  testing.expect_value(t, route_pick(&f.a, 20, 180), f.a.editor_target)
  fixture_destroy(&f)
 }
}

@(test)
equal_panes_scroll_limits_before_and_after_paint :: proc(t: ^testing.T) {
 for mode in both_modes {
  f: Fixture
  if !fixture_init(t, &f, mode) {continue}
  fill_input(t, &f)
  rows := fill_history(t, &f)
  testing.expect(t, update_layout(&f.a, sized(600, 301, 1)))
  wheel(&f, 150.499, -10)
  testing.expect_value(t, f.a.history_layout.scroll_y, 10)
  testing.expect_value(t, f.a.editor_scroll_y, 0)
  wheel(&f, 150.5, -10)
  testing.expect_value(t, f.a.history_layout.scroll_y, 10)
  testing.expect_value(t, f.a.editor_scroll_y, 10)
  wheel(&f, 200, -100000)
  content := f.a.editor_content_height
  testing.expect(t, content > 400)
  testing.expect(t, near(f.a.editor_scroll_y, content - 138.5))
  wheel(&f, 0, -100000)
  testing.expect(t, near(f.a.history_layout.scroll_y, rows - 150.5))

  // The layout half of a paint leaves both limits unchanged.
  testing.expect(t, apply_layout(&f.a, sized(600, 301, 2)))
  _, input, ok := sync_panes(&f.a)
  testing.expect(t, ok)
  if mode == .Rich {
   _, built := build_rich(&f.a, input, &f.c.riches[f.c.rich_index])
   testing.expect(t, built)
  }
  testing.expect(t, near(f.a.editor_content_height, content))
  testing.expect(t, near(f.a.editor_scroll_y, content - 138.5))
  wheel(&f, 200, -100000)
  testing.expect(t, near(f.a.editor_scroll_y, content - 138.5))
  testing.expect(t, near(f.a.history_layout.scroll_y, rows - 150.5))

  // Presses move neither offset nor the selection without a native responder.
  selection := composer.controller_selection(&f.c)
  input_y, history_y := f.a.editor_scroll_y, f.a.history_layout.scroll_y
  route_pointer(nil, &f.a, win.Pointer{kind = .Down, x = 20, y = 10})
  testing.expect(t, composer.controller_focused(&f.c))
  route_pointer(nil, &f.a, win.Pointer{kind = .Down, x = 20, y = 200})
  testing.expect(t, !composer.controller_focused(&f.c))
  testing.expect_value(t, composer.controller_selection(&f.c), selection)
  testing.expect_value(t, f.a.editor_scroll_y, input_y)
  testing.expect_value(t, f.a.history_layout.scroll_y, history_y)

  // Growth clamps both offsets before any paint.
  testing.expect(t, update_layout(&f.a, sized(600, 4000, 3)))
  testing.expect_value(t, f.a.editor_scroll_y, 0)
  testing.expect_value(t, f.a.history_layout.scroll_y, 0)
  fixture_destroy(&f)
 }
}

@(test)
equal_panes_move_the_caret_with_the_input :: proc(t: ^testing.T) {
 for mode in both_modes {
  f: Fixture
  if !fixture_init(t, &f, mode) {continue}
  applied, _ := composer.controller_insert(&f.c, "x")
  testing.expect(t, applied)
  testing.expect(t, update_layout(&f.a, sized(640, 420, 1)))
  rect, _, ok := draft_caret_rect(&f.a, 0)
  testing.expect(t, ok && rect.x == 6 && rect.y == 216)
  testing.expect(t, update_layout(&f.a, sized(600, 301, 2)))
  rect, _, ok = draft_caret_rect(&f.a, 0)
  testing.expect(t, ok && rect.x == 6 && rect.y == 156.5)
  hit, hok := draft_hit_test(&f.a, 6, 160)
  testing.expect(t, hok && hit.byte_offset == 0)
  fixture_destroy(&f)
 }
}

@(test)
equal_panes_shrink_to_zero_and_restore :: proc(t: ^testing.T) {
 for mode in both_modes {
  f: Fixture
  if !fixture_init(t, &f, mode) {continue}
  fill_input(t, &f)
  testing.expect(t, update_layout(&f.a, sized(600, 1, 1)))
  testing.expect_value(t, f.a.history_layout.history_height, 0.5)
  testing.expect_value(t, f.a.history_layout.editor_height, 0.5)
  testing.expect_value(t, route_pick(&f.a, 0, 0.25), f.a.history_target)
  testing.expect_value(t, route_pick(&f.a, 0, 0.5), f.a.editor_target)
  testing.expect_value(t, route_pick(&f.a, 0, 1), ui.NO_ID)

  // A 12 point input pane has no inner height, so the limit is the content.
  testing.expect(t, update_layout(&f.a, sized(600, 24, 2)))
  wheel(&f, 20, -100000)
  testing.expect(t, f.a.editor_content_height > 400)
  testing.expect(t, near(f.a.editor_scroll_y, f.a.editor_content_height))

  for empty, i in ([2][2]f64{{0, 301}, {600, 0}}) {
   testing.expect(t, update_layout(&f.a, sized(empty.x, empty.y, u64(3 + i))))
   testing.expect_value(t, route_pick(&f.a, 0, 0), ui.NO_ID)
   testing.expect_value(t, f.a.history_layout.history_height, 0)
   testing.expect_value(t, f.a.history_layout.editor_height, 0)
   _, _, caret := draft_caret_rect(&f.a, 0)
   _, hit := draft_hit_test(&f.a, 6, 6)
   testing.expect(t, !caret && !hit)
   before := f.a.editor_scroll_y
   wheel(&f, 0, 100000)
   testing.expect_value(t, f.a.editor_scroll_y, before)
  }
  testing.expect(t, update_layout(&f.a, sized(600, 301, 5)))
  testing.expect_value(t, route_pick(&f.a, 20, 200), f.a.editor_target)
  testing.expect(t, near(f.a.editor_scroll_y, f.a.editor_content_height - 138.5))
  fixture_destroy(&f)
 }
}

@(test)
equal_panes_keep_each_empty_sibling_independent :: proc(t: ^testing.T) {
 for mode in both_modes {
  // Empty input beside overflowing history.
  f: Fixture
  if !fixture_init(t, &f, mode) {continue}
  rows := fill_history(t, &f)
  testing.expect(t, update_layout(&f.a, sized(600, 301, 1)))
  wheel(&f, 200, -100000)
  testing.expect_value(t, f.a.editor_scroll_y, 0)
  wheel(&f, 10, -100000)
  testing.expect(t, near(f.a.history_layout.scroll_y, rows - 150.5))
  fixture_destroy(&f)
  // Empty history beside overflowing input.
  g: Fixture
  if !fixture_init(t, &g, mode) {continue}
  fill_input(t, &g)
  testing.expect(t, update_layout(&g.a, sized(600, 301, 1)))
  wheel(&g, 10, -100000)
  testing.expect_value(t, g.a.history_layout.scroll_y, 0)
  wheel(&g, 200, -100000)
  testing.expect(t, near(g.a.editor_scroll_y, g.a.editor_content_height - 138.5))
  fixture_destroy(&g)
 }
}

@(test)
resize_hook_publishes_panes_before_paint :: proc(t: ^testing.T) {
 host_resize :: proc(w: ^win.Window, user: rawptr, metrics: win.Metrics) {}
 testing.expect(t, routing_hooks(win.Hooks{resize = host_resize}).resize == host_resize)
 for mode in both_modes {
  f: Fixture
  if !fixture_init(t, &f, mode) {continue}
  hooks := routing_hooks({})
  before := f.a.render.requested
  hooks.resize(nil, &f.a, sized(640, 420, 1))
  testing.expect_value(t, f.a.history_layout.history_height, 210)
  testing.expect_value(t, f.a.editor_y, 216)
  hooks.resize(nil, &f.a, sized(600, 301, 2))
  testing.expect_value(t, f.a.history_layout.history_height, 150.5)
  testing.expect_value(t, f.a.editor_y, 156.5)
  testing.expect_value(t, f.a.render.requested, before + 2)
  fixture_destroy(&f)
 }
}

@(test)
busy_and_detached_adapters_reject_focus_and_layout :: proc(t: ^testing.T) {
 detached: Adapter
 testing.expect(t, !update_layout(&detached, sized(640, 420, 1)))
 testing.expect(t, !update_layout(nil, sized(640, 420, 1)))
 for mode in both_modes {
  f: Fixture
  if !fixture_init(t, &f, mode) {continue}
  f.a.busy = true
  testing.expect(t, !set_focus(&f.a, true))
  testing.expect(t, !set_focus(&f.a, false))
  testing.expect(t, composer.controller_focused(&f.c))
  f.a.busy = false
  fixture_destroy(&f)
 }
}

// The logical flag is set but there is no native responder, so no caret is built.
// The Rich caret color is set during a GPU draw and is not reached here.
@(test)
code_caret_needs_the_native_responder :: proc(t: ^testing.T) {
 f: Fixture
 if !fixture_init(t, &f, .Code) {return}
 defer fixture_destroy(&f)
 ui.window_init(&f.a.render.scene_ui)
 f.a.render.ui_ready = true
 editor_scene.adapter_init(&f.a.render.code, 1, editor_scene.style_default())
 testing.expect(t, update_layout(&f.a, sized(600, 301, 1)))
 _, input, ok := sync_panes(&f.a)
 testing.expect(t, ok && composer.controller_focused(&f.c))
 quads := make([dynamic]gm.Quad)
 defer delete(quads)
 testing.expect(t, build_code_decorations(&f.a, &f.c.engines[f.c.engine_index], input, &quads))
 testing.expect_value(t, len(quads), 0)
}

@(test)
explicit_routing_replaces_equal_panes_only_on_success :: proc(t: ^testing.T) {
 for mode in both_modes {
  f: Fixture
  if !fixture_init(t, &f, mode) {continue}
  testing.expect(t, update_layout(&f.a, sized(600, 301, 1)))
  scene: ui.Window
  history, editor, built := routing_scene(&scene)
  testing.expect(t, built)
  testing.expect(t, !configure_routing(&f.a, &scene, history, history, 2, 400))
  testing.expect_value(t, f.a.history_layout.history_height, 150.5)
  testing.expect_value(t, route_pick(&f.a, 20, 150.5), f.a.editor_target)
  testing.expect(t, configure_routing(&f.a, &scene, history, editor, 2, 400))
  testing.expect(t, !update_layout(&f.a, sized(600, 100, 2)))
  testing.expect_value(t, f.a.history_layout.history_height, 130)
  testing.expect_value(t, f.a.history_layout.editor_height, 80)
  testing.expect_value(t, route_pick(&f.a, 20, 150.5), editor)
  ui.window_close(&scene)
  fixture_destroy(&f)
 }
}
