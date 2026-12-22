#+build darwin
package composer_native

import composer ".."
import text "../../../vendor/gekko/text"
import rich_commands "../../rich_commands"

// Geometry is in view-local points, with y increasing downward. Each hard line
// is shaped from the current preview, so marked text and committed text agree.
Draft_Rect :: struct { x, y, width, height: f64 }
Draft_Hit :: struct { byte_offset, utf16_offset: uint }

draft_caret_rect :: proc(a: ^Adapter, offset_utf16: uint) -> (Draft_Rect, uint, bool) {
 if a == nil || a.controller == nil || a.editor_font_size <= 0 || a.layout_empty && a.scene == nil {return {}, 0, false}
 value := composer.controller_preview(a.controller)
 if offset_utf16 > rich_commands.byte_to_utf16(value, uint(len(value))) {return {}, 0, false}
 target := rich_commands.utf16_to_byte(value, offset_utf16)
 if rich_commands.byte_to_utf16(value, target) != offset_utf16 {return {}, 0, false}
 start := 0
 y := a.editor_y - a.editor_scroll_y
 for {
  end := start
  for end < len(value) && value[end] != '\n' && value[end] != '\r' {end += 1}
  line: text.Line
  if text.line_init(&line, value[start:end], "", a.editor_font_size, a.allocator) != .None {return {}, 0, false}
  height := text.line_metrics(&line).height
  if int(target) <= end {
   caret, err := text.caret_at(&line, int(target)-start)
   text.line_destroy(&line)
   if err != .None {return {}, 0, false}
   actual := uint(start + caret.byte_offset)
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
 if a == nil || a.controller == nil || a.editor_font_size <= 0 || a.layout_empty && a.scene == nil {return {}, false}
 value := composer.controller_preview(a.controller)
 start := 0
 top := a.editor_y - a.editor_scroll_y
 for {
  end := start
  for end < len(value) && value[end] != '\n' && value[end] != '\r' {end += 1}
  line: text.Line
  if text.line_init(&line, value[start:end], "", a.editor_font_size, a.allocator) != .None {return {}, false}
  height := text.line_metrics(&line).height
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
