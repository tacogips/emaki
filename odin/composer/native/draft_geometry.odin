#+build darwin
package composer_native

import cf "../../caret_follow"
import composer ".."
import text "../../../vendor/gekko/text"
import rich_commands "../../rich_commands"
import rl "../../rich_layout"
import win "../../../vendor/gekko/window"

// Geometry is in view-local points, with y increasing downward. Both modes read
// the current preview, so marked text and committed text agree. Rich answers come
// from the renderer's visual rows. Code answers shape each hard line.
Draft_Rect :: struct { x, y, width, height: f64 }
Draft_Hit :: struct { byte_offset, utf16_offset: uint }

draft_caret_rect :: proc(a: ^Adapter, offset_utf16: uint) -> (Draft_Rect, uint, bool) {
 if a == nil || a.controller == nil || a.editor_font_size <= 0 {return {}, 0, false}
 if composer.controller_mode(a.controller) == .Rich {return rich_caret_rect(a, offset_utf16)}
 if a.layout_empty && a.scene == nil {return {}, 0, false}
 value := composer.controller_preview(a.controller)
 if offset_utf16 > rich_commands.byte_to_utf16(value, uint(len(value))) {return {}, 0, false}
 target := rich_commands.utf16_to_byte(value, offset_utf16)
 if rich_commands.byte_to_utf16(value, target) != offset_utf16 {return {}, 0, false}
 start := 0
 y := a.editor_y - a.editor_scroll_y
 row_h := embedded_row_height(a)
 for {
  end := start
  for end < len(value) && value[end] != '\n' && value[end] != '\r' {end += 1}
  line: text.Line
  shown := shaped_prefix(value[start:end], line_limit(a))
  if text.line_init(&line, shown, "", a.editor_font_size, a.allocator) != .None {return {}, 0, false}
  height := row_h if a.embedded else text.line_metrics(&line).height
  if int(target) <= end {
   caret, err := text.caret_at(&line, min(int(target)-start, len(shown)))
   text.line_destroy(&line)
   if err != .None {return {}, 0, false}
   // Past the shaped prefix the caret sits at its clipped end.
   actual := target if int(target)-start > len(shown) else uint(start + caret.byte_offset)
   return {a.editor_x + caret.x, y, 1, height}, rich_commands.byte_to_utf16(value, actual), true
  }
  text.line_destroy(&line)
  if end == len(value) {return {}, 0, false}
  start = end + 1
  if value[end] == '\r' && start < len(value) && value[start] == '\n' {start += 1}
  y += height
 }
}

draft_hit_test :: proc(a: ^Adapter, x, y: f64) -> (Draft_Hit, bool) {
 if a == nil || a.controller == nil || a.editor_font_size <= 0 {return {}, false}
 if composer.controller_mode(a.controller) == .Rich {return rich_hit_test(a, x, y)}
 if a.layout_empty && a.scene == nil {return {}, false}
 value := composer.controller_preview(a.controller)
 start := 0
 top := a.editor_y - a.editor_scroll_y
 row_h := embedded_row_height(a)
 for {
  end := start
  for end < len(value) && value[end] != '\n' && value[end] != '\r' {end += 1}
  line: text.Line
  if text.line_init(&line, shaped_prefix(value[start:end], line_limit(a)), "", a.editor_font_size, a.allocator) != .None {return {}, false}
  height := row_h if a.embedded else text.line_metrics(&line).height
  if y < top + height || end == len(value) {
   hit, err := text.hit_test(&line, x - a.editor_x)
   text.line_destroy(&line)
   if err != .None {return {}, false}
   offset := uint(start + hit.byte_offset)
   return {offset, rich_commands.byte_to_utf16(value, offset)}, true
  }
  text.line_destroy(&line)
  start = end + 1
  if value[end] == '\r' && start < len(value) && value[start] == '\n' {start += 1}
  top += height
 }
}

// A CR and its LF are one grapheme although layout splits paragraphs at the LF.
@(private="file")
inside_crlf :: proc(value: string, offset: uint) -> bool {
 return offset > 0 && offset < uint(len(value)) && value[offset - 1] == '\r' && value[offset] == '\n'
}

// Resolve the live panes and lay the preview out the way the renderer does. The
// view borrows the adapter plan and must be consumed before the next build.
@(private="file")
rich_query :: proc(a: ^Adapter, preview: ^rich_commands.Rich_Commands) -> (rl.View, bool) {
 if a.busy {return {}, false}
 _, pane, ok := sync_panes(a)
 if !ok || !(abs(a.editor_x) < f64(max(i32))) || !(abs(a.editor_y) < f64(max(i32))) {return {}, false}
 o, chosen := rich_document(a, preview)
 if !chosen {return {}, false}
 view, built := build_rich(a, pane, o)
 if !built || view.text != composer.controller_preview(a.controller) {return {}, false}
 return view, true
}

// Only an exact primary stop answers. A wrapped row does not emit its end, so
// the continuation owns the shared offset even when it is clipped away.
@(private="file")
rich_caret_rect :: proc(a: ^Adapter, offset_utf16: uint) -> (Draft_Rect, uint, bool) {
 caret, clip, ok := rich_caret_position(a, offset_utf16)
 if !ok {return {}, 0, false}
 top, bottom := max(caret.y, clip.y), min(caret.y + caret.height, clip.y + clip.h)
 // The insertion point may touch either side edge but needs visible height.
 if !(caret.x >= clip.x && caret.x <= clip.x + clip.w && bottom > top) {return {}, 0, false}
 return {caret.x, top, caret.width, bottom - top}, offset_utf16, true
}

@(private="file")
rich_caret_position :: proc(a: ^Adapter, offset_utf16: uint) -> (Draft_Rect, Pane, bool) {
 value := composer.controller_preview(a.controller)
 if offset_utf16 > rich_commands.byte_to_utf16(value, uint(len(value))) {return {}, {}, false}
 target := rich_commands.utf16_to_byte(value, offset_utf16)
 if rich_commands.byte_to_utf16(value, target) != offset_utf16 || inside_crlf(value, target) {return {}, {}, false}
 preview: rich_commands.Rich_Commands
 defer rich_commands.destroy(&preview)
 view, ok := rich_query(a, &preview)
 if !ok {return {}, {}, false}
 clip := Pane{a.editor_x, a.editor_y, f64(view.inputs.viewport.w), f64(view.inputs.viewport.h)}
 for row, i in view.rows {
  for p in row.positions {
   if p.secondary || p.offset != target || p.units != offset_utf16 {continue}
   return {a.editor_x + f64(p.x), a.editor_y + f64(rl.row_top(view, i)), 1, f64(row.height)}, clip, true
  }
 }
 return {}, {}, false
}

draft_mark_rect :: proc(a: ^Adapter, offset_utf16: uint) -> (Draft_Rect, bool) {
 if a == nil || a.controller == nil || a.editor_font_size <= 0 {return {}, false}
 if _, _, ok := sync_panes(a); !ok {return {}, false}
 caret: Draft_Rect
 ok: bool
 if composer.controller_mode(a.controller) == .Rich {
  caret, _, ok = rich_caret_position(a, offset_utf16)
 } else {
  offset: uint
  caret, offset, ok = draft_caret_rect(a, offset_utf16)
  ok = ok && offset >= offset_utf16
 }
 if !ok {return {}, false}
 return clip_mark_caret(a, caret)
}

@(private)
clip_mark_caret :: proc(a: ^Adapter, caret: Draft_Rect) -> (Draft_Rect, bool) {
 _, pane, ok := sync_panes(a)
 if !ok {return {}, false}
 if a.scene != nil {
  pane, ok = scene_pane(a, a.editor_target, clipped = true)
  if !ok {return {}, false}
 }
 if a.window != nil {
  if m, current := win.current_metrics(a.window); current {
   x, y := max(0, pane.x), max(0, pane.y)
   pane = {x, y, min(m.width, pane.x + pane.w) - x, min(m.height, pane.y + pane.h) - y}
  }
 }
 r, visible := cf.clamp_visible({caret.x, caret.y, caret.width, caret.height}, {pane.x, pane.y, pane.w, pane.h})
 return {r.x, r.y, r.w, r.h}, visible
}

@(private="file")
rich_hit_test :: proc(a: ^Adapter, x, y: f64) -> (Draft_Hit, bool) {
 preview: rich_commands.Rich_Commands
 defer rich_commands.destroy(&preview)
 view, ok := rich_query(a, &preview)
 if !ok {return {}, false}
 point := rl.Point{f32(x - a.editor_x), f32(y - a.editor_y)}
 hit, found := rl.hit_test(&a.render.plan, view.inputs, point)
 if !found {return {}, false}
 best := hit.position
 if inside_crlf(view.text, best.offset) {
  // Take the nearest legal stop of the same row with the layout tie rules.
  found = false
  for p in view.rows[hit.row].positions {
   if inside_crlf(view.text, p.offset) {continue}
   d, bd := abs(p.x - point.x), abs(best.x - point.x)
   if !found || d < bd || d == bd && (p.offset < best.offset || p.offset == best.offset && !p.secondary && best.secondary) {
    best, found = p, true
   }
  }
  if !found {return {}, false}
 }
 return {best.offset, best.units}, true
}
