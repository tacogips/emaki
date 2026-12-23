#+build darwin
#+test
package composer_native

// Rich draft queries follow the drawn visual rows. Expected points come from
// separate glyph measurements, the typography line height and literal pane
// arithmetic, never from another draft query.

import "base:runtime"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import composer ".."
import document "../../document"
import typography "../../typography"
import ime "../../../vendor/gekko/ime"
import text "../../../vendor/gekko/text"
import ui "../../../vendor/gekko/ui"
import win "../../../vendor/gekko/window"

@(private="file")
Fixture :: struct {
 c: composer.Controller,
 probe: Submit_Probe,
 a: Adapter,
 row, one: f64,
 narrow, wide: int,
}

@(private="file")
measure :: proc(t: ^testing.T, value: string) -> f64 {
 line: text.Line
 testing.expect_value(t, text.line_init(&line, value, "", 14), text.Error.None)
 defer text.line_destroy(&line)
 caret, err := text.caret_at(&line, len(value))
 testing.expect_value(t, err, text.Error.None)
 return caret.x
}

// narrow fits exactly one emoji and wide fits two.
@(private="file")
fixture_init :: proc(t: ^testing.T, f: ^Fixture) -> bool {
 cfg := composer.config_default(); cfg.mode = .Rich
 if composer.controller_init(&f.c, cfg) != .None {testing.expect(t, false); return false}
 f.a = bound_adapter(&f.c, &f.probe)
 f.a.editor_font_size = 14
 history_layout_init(&f.a.history_layout)
 composer.controller_set_focus(&f.c, true)
 f.row = f64(typography.resolved_line_height(typography.text_style(14, 400)))
 f.one = measure(t, "😀")
 two := measure(t, "😀😀")
 f.narrow = int(f.one) + 1
 f.wide = int(two) + 2
 testing.expect(t, f64(f.narrow) < two)
 testing.expect(t, f.row > 0 && f.row < 29)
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
type_text :: proc(t: ^testing.T, f: ^Fixture, value: string) {
 draft := composer.controller_draft(&f.c)
 applied, err := composer.controller_replace(&f.c, document.Edit{0, uint(len(draft)), value}, document.selection_cursor(uint(len(value))))
 testing.expect(t, applied && err == .None)
}

// Equal panes of 200 points put the input origin at (6, 106) with height 88.
@(private="file")
set_inner :: proc(t: ^testing.T, f: ^Fixture, inner: int, revision: u64) {
 testing.expect(t, update_layout(&f.a, win.Metrics{width = f64(inner + 12), height = 200, revision = revision}))
}

@(private="file")
near :: proc(a, b: f64) -> bool {return abs(a - b) < 0.5}

@(private="file")
caret_is :: proc(t: ^testing.T, f: ^Fixture, units: uint, x, y, height: f64, loc := #caller_location) {
 rect, actual, ok := draft_caret_rect(&f.a, units)
 testing.expectf(t, ok && actual == units && rect.width == 1 && near(rect.x, x) && near(rect.y, y) && near(rect.height, height),
  "unit %v: %v %v %v, want (%v, %v) height %v", units, rect, actual, ok, x, y, height, loc = loc)
}

@(private="file")
no_caret :: proc(t: ^testing.T, f: ^Fixture, units: uint, loc := #caller_location) {
 rect, _, ok := draft_caret_rect(&f.a, units)
 testing.expectf(t, !ok && rect == {}, "unit %v answered %v", units, rect, loc = loc)
}

@(private="file")
hit_is :: proc(t: ^testing.T, f: ^Fixture, x, y: f64, byte_offset, units: uint, loc := #caller_location) {
 hit, ok := draft_hit_test(&f.a, x, y)
 testing.expectf(t, ok && hit == Draft_Hit{byte_offset, units}, "(%v, %v): %v %v, want %v %v", x, y, hit, ok, byte_offset, units, loc = loc)
}

@(private="file")
no_hit :: proc(t: ^testing.T, f: ^Fixture, x, y: f64, loc := #caller_location) {
 hit, ok := draft_hit_test(&f.a, x, y)
 testing.expectf(t, !ok, "(%v, %v) answered %v", x, y, hit, loc = loc)
}

@(test)
rich_queries_follow_the_wrapped_row_and_resize :: proc(t: ^testing.T) {
 f: Fixture
 if !fixture_init(t, &f) {return}
 defer fixture_destroy(&f)
 type_text(t, &f, "😀😀")
 set_inner(t, &f,f.narrow, 1)
 row, one, edge := f.row, f.one, 6 + f64(f.narrow)
 caret_is(t, &f, 0, 6, 106, row)
 caret_is(t, &f, 2, 6, 106 + row, row)
 caret_is(t, &f, 4, 6 + one, 106 + row, row)
 for units in ([]uint{1, 3, 5, max(uint)}) {no_caret(t, &f, units)}
 // The first row cannot claim the shared offset of its continuation.
 hit_is(t, &f, edge - 0.25, 106 + row / 2, 0, 0)
 hit_is(t, &f, 6.25, 106 + row * 1.5, 4, 2)
 hit_is(t, &f, edge - 0.01, 106 + row * 1.5, 8, 4)
 hit_is(t, &f, 6, 106 + row, 4, 2)
 // Padding, the right edge and blank space below the rows all miss.
 no_hit(t, &f, 5.99, 106)
 no_hit(t, &f, 6, 105.99)
 no_hit(t, &f, edge, 106 + row / 2)
 no_hit(t, &f, 6.25, 106 + row * 2 + 0.01)
 no_hit(t, &f, 6.25, 194)
 // A resize is visible before any redraw.
 set_inner(t, &f,f.wide, 2)
 caret_is(t, &f, 2, 6 + one, 106, row)
 no_hit(t, &f, 6.25, 106 + row * 1.5)
 testing.expect(t, update_layout(&f.a, win.Metrics{width = 0, height = 200, revision = 3}))
 no_caret(t, &f, 0)
 no_hit(t, &f, 6.25, 110)
 set_inner(t, &f,f.narrow, 4)
 caret_is(t, &f, 2, 6, 106 + row, row)
}

@(private="file")
scaled_scene :: proc(scene: ^ui.Window, left, top, width, height: f32) -> (history, editor: ui.ID, ok: bool) {
 ui.window_init(scene)
 h, hok := ui.window_allocate_id(scene)
 e, eok := ui.window_allocate_id(scene)
 if !hok || !eok {return 0, 0, false}
 if ui.begin_frame(scene, ui.Rect{0, 0, 640, 420}) != .None {return 0, 0, false}
 if ui.add_target(scene, h, ui.Rect{0, 0, 640, 40}, .Ordinary, true, ui.Color{}) != .None {ui.abort_frame(scene); return 0, 0, false}
 if ui.add_target(scene, e, ui.Rect{left, top, width, height}, .Ordinary, true, ui.Color{}) != .None {ui.abort_frame(scene); return 0, 0, false}
 if _, err := ui.commit_frame(scene); err != .None {return 0, 0, false}
 return h, e, true
}

@(test)
rich_queries_scroll_at_a_nonzero_scaled_origin :: proc(t: ^testing.T) {
 f: Fixture
 if !fixture_init(t, &f) {return}
 defer fixture_destroy(&f)
 lines := strings.repeat("\nx", 8, context.temp_allocator)
 type_text(t, &f, strings.concatenate({"😀😀", lines}, context.temp_allocator))
 row, pane_w := f.row, f32(f.narrow + 12)
 // Logical origin (26, 46) and inner height 60 at both scales.
 for scale in ([2]f32{2, 1}) {
  scene: ui.Window
  history, editor, built := scaled_scene(&scene, 20 * scale, 40 * scale, pane_w * scale, 72 * scale)
  testing.expect(t, built)
  f.a.editor_scroll_y = 0
  testing.expect(t, configure_routing(&f.a, &scene, history, editor, f64(scale), 0))
  caret_is(t, &f, 2, 26, 46 + row, row)
  hit_is(t, &f, 26.25, 46 + row * 1.5, 4, 2)
  route_scroll(nil, &f.a, win.Scroll{x = 30, y = 50, dy = -row / 2, precise = true})
  testing.expect(t, near(f.a.editor_scroll_y, row / 2))
  caret_is(t, &f, 0, 26, 46, row / 2)
  caret_is(t, &f, 2, 26, 46 + row / 2, row)
  hit_is(t, &f, 26.25, 46 + row, 4, 2)
  hit_is(t, &f, 26.25, 46 + row / 4, 0, 0)
  f.a.editor_scroll_y = row
  no_caret(t, &f, 0)
  caret_is(t, &f, 2, 26, 46, row)
  hit_is(t, &f, 26.25, 46 + row / 2, 4, 2)
  // The continuation owns the shared offset even when it is clipped away.
  f.a.editor_scroll_y = row * 2
  no_caret(t, &f, 2)
  f.a.scene = nil
  ui.window_close(&scene)
 }
}

@(test)
rich_queries_use_the_marked_preview :: proc(t: ^testing.T) {
 f: Fixture
 if !fixture_init(t, &f) {return}
 defer fixture_destroy(&f)
 type_text(t, &f, "😀Xz")
 set_inner(t, &f,f.narrow, 1)
 selection := composer.controller_selection(&f.c)
 testing.expect_value(t, composer.controller_set_marked(&f.c, "😀", document.Selection{anchor = 4, head = 4}, true, 4, 5), composer.Edit_Error.None)
 row := f.row
 testing.expect(t, composer.controller_preview(&f.c) == "😀😀z")
 testing.expect_value(t, composer.controller_preedit_selection(&f.c).head, 8)
 caret_is(t, &f, 2, 6, 106 + row, row)
 caret_is(t, &f, 4, 6, 106 + row * 2, row)
 hit_is(t, &f, 6.25, 106 + row * 2.5, 8, 4)
 // Unit 3 splits the preview surrogate pair although the draft has a stop there.
 no_caret(t, &f, 3)
 testing.expect(t, composer.controller_draft(&f.c) == "😀Xz" && composer.controller_marked(&f.c))
 testing.expect_value(t, composer.controller_selection(&f.c), selection)
 composer.controller_cancel_preedit(&f.c)
 _, actual, ok := draft_caret_rect(&f.a, 3)
 testing.expect(t, ok && actual == 3)
}

@(test)
rich_queries_keep_paragraph_and_grapheme_boundaries :: proc(t: ^testing.T) {
 f: Fixture
 if !fixture_init(t, &f) {return}
 defer fixture_destroy(&f)
 set_inner(t, &f,200, 1)
 row := f.row
 // The empty draft has one stop.
 caret_is(t, &f, 0, 6, 106, row)
 hit_is(t, &f, 150, 106 + row / 2, 0, 0)

 type_text(t, &f, "a\r\nb\n")
 a_width := measure(t, "a")
 caret_is(t, &f, 0, 6, 106, row)
 caret_is(t, &f, 1, 6 + a_width, 106, row)
 no_caret(t, &f, 2)
 caret_is(t, &f, 3, 6, 106 + row, row)
 caret_is(t, &f, 5, 6, 106 + row * 2, row)
 hit_is(t, &f, 200, 106 + row / 2, 1, 1)
 hit_is(t, &f, 200, 106 + row * 1.5, 4, 4)
 hit_is(t, &f, 200, 106 + row * 2.5, 5, 5)

 type_text(t, &f, "\n\n")
 for units in ([]uint{0, 1, 2}) {
  y := 106 + row * f64(units)
  caret_is(t, &f, units, 6, y, row)
  hit_is(t, &f, 100, y + row / 2, units, units)
 }

 type_text(t, &f, "e\u0301")
 no_caret(t, &f, 1)
 _, actual, ok := draft_caret_rect(&f.a, 2)
 testing.expect(t, ok && actual == 2)
 hit_is(t, &f, 200, 106 + row / 2, 3, 2)
}

// Every stop of a wrapped draft with a trailing newline maps back to itself.
@(test)
rich_caret_rectangles_round_trip_through_hits :: proc(t: ^testing.T) {
 f: Fixture
 if !fixture_init(t, &f) {return}
 defer fixture_destroy(&f)
 type_text(t, &f, "😀😀\n")
 set_inner(t, &f,f.narrow, 1)
 for want in ([]Draft_Hit{{0, 0}, {4, 2}, {8, 4}, {9, 5}}) {
  rect, _, ok := draft_caret_rect(&f.a, want.utf16_offset)
  if !testing.expectf(t, ok, "no rectangle for %v", want) {continue}
  hit_is(t, &f, rect.x, rect.y + rect.height / 2, want.byte_offset, want.utf16_offset)
 }
}

// The native range is validated in full before the insertion point is queried.
@(test)
rich_native_ranges_reject_overflow_and_split_units :: proc(t: ^testing.T) {
 value := "😀😀"
 Case :: struct {location, length: uint, ok: bool}
 for k in ([]Case{
  {0, 0, true}, {2, 2, true}, {4, 0, true},
  {ime.NOT_FOUND, 0, false}, {1, 0, false}, {0, 1, false}, {5, 0, false}, {4, 1, false}, {1, max(uint), false},
 }) {
  _, _, ok := projection_range(value, NS._NSRange{NS.UInteger(k.location), NS.UInteger(k.length)})
  testing.expectf(t, ok == k.ok, "range %v", k)
 }
}

@(private="file")
Failing :: struct {
 backing: runtime.Allocator,
 fail: bool,
}

@(private="file")
failing_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
 f := (^Failing)(data)
 if f.fail {
  #partial switch mode {
  case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed: return nil, .Out_Of_Memory
  }
 }
 return f.backing.procedure(f.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
rich_queries_refuse_without_changing_the_draft :: proc(t: ^testing.T) {
 for marked in ([2]bool{false, true}) {
  f: Fixture
  if !fixture_init(t, &f) {continue}
  failing := Failing{backing = context.allocator}
  f.a.allocator = runtime.Allocator{failing_proc, &failing}
  type_text(t, &f, "😀😀")
  set_inner(t, &f,f.narrow, 1)
  if marked {
   testing.expect_value(t, composer.controller_set_marked(&f.c, "m", document.Selection{anchor = 1, head = 1}, false, 0, 0), composer.Edit_Error.None)
  }
  selection := composer.controller_selection(&f.c)
  row := f.row
  caret_is(t, &f, 2, 6, 106 + row, row)

  f.a.busy = true
  no_caret(t, &f, 2)
  no_hit(t, &f, 6.25, 106 + row * 1.5)
  f.a.busy = false

  failing.fail = true
  no_caret(t, &f, 2)
  no_hit(t, &f, 6.25, 106 + row * 1.5)
  failing.fail = false
  caret_is(t, &f, 2, 6, 106 + row, row)
  hit_is(t, &f, 6.25, 106 + row * 1.5, 4, 2)

  // A 12 point pane has no inner width.
  set_inner(t, &f,0, 2)
  no_caret(t, &f, 2)
  no_hit(t, &f, 6, 106)
  set_inner(t, &f,f.narrow, 3)
  hit_is(t, &f, 6.25, 106 + row * 1.5, 4, 2)

  // A committed scene without the editor target answers nothing.
  scene: ui.Window
  history, editor, built := scaled_scene(&scene, 0, 40, f32(f.narrow + 12), 72)
  testing.expect(t, built)
  testing.expect(t, configure_routing(&f.a, &scene, history, editor, 1, 0))
  f.a.editor_target = editor + 1000
  no_caret(t, &f, 2)
  no_hit(t, &f, 6.25, 46 + row * 1.5)
  f.a.editor_target = editor
  caret_is(t, &f, 2, 6, 46 + row, row)

  testing.expect(t, composer.controller_draft(&f.c) == "😀😀")
  testing.expect_value(t, composer.controller_marked(&f.c), marked)
  testing.expect_value(t, composer.controller_selection(&f.c), selection)
  f.a.scene = nil
  ui.window_close(&scene)
  fixture_destroy(&f)
 }
}
