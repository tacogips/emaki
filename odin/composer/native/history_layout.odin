#+build darwin
package composer_native

import "base:runtime"
import text "../../../vendor/gekko/text"
import composer ".."

// A row owns its shape at a stable address; byte offsets are relative to its entry.
History_Row :: struct {
 entry_id: u64,
 start, end: int,
 height: f64,
 shape: text.Line,
}

History_Layout :: struct {
 allocator: runtime.Allocator,
 rows: [dynamic]^History_Row,
 copied_bytes, shaped_bytes: u64,
 scroll_y, history_height, editor_height: f64,
 anchor: History_Anchor,
 font_size: f64,
 // Longest prefix of a row that is shaped, in bytes. Zero shapes whole rows.
 shape_limit: int,
}

history_layout_init :: proc(layout: ^History_Layout, allocator := context.allocator) {
 layout.allocator = allocator
 layout.rows = make([dynamic]^History_Row, allocator)
}

history_layout_destroy :: proc(layout: ^History_Layout) {
 for row in layout.rows {
  text.line_destroy(&row.shape)
  free(row, layout.allocator)
 }
 delete(layout.rows)
 layout^ = {}
}

// Shape a single source row before publishing it to the layout. On failure the
// existing rows remain untouched and the caller can retry its dirty entry.
history_layout_shape_row :: proc(layout: ^History_Layout, source: string, start, end: int, size: f64, entry_id: u64 = 0) -> text.Error {
 if start < 0 || end < start || end > len(source) {return .Bad_Input}
 row, alloc_err := new(History_Row, layout.allocator)
 if alloc_err != nil {return .Allocation}
 row.entry_id = entry_id
 row.start, row.end = start, end
 err := text.line_init(&row.shape, shaped_prefix(source[start:end], layout.shape_limit), "", size, layout.allocator)
 if err != .None {
  free(row, layout.allocator)
  return err
 }
 row.height = max(0, text.line_metrics(&row.shape).height)
 _, append_err := append(&layout.rows, row)
 if append_err != nil {
  text.line_destroy(&row.shape)
  free(row, layout.allocator)
  return .Allocation
 }
 layout.copied_bytes += u64(end - start)
 layout.shaped_bytes += u64(end - start)
 return .None
}

// The byte position identifies the row containing the top edge after reflow.
History_Anchor :: struct {
 valid: bool,
 entry_id: u64,
 byte_offset: int,
 inset: f64,
}

History_Visible_Row :: struct {
 row: ^History_Row,
 y, clip_top, clip_bottom: f64,
}

history_content_height :: proc(layout: ^History_Layout) -> f64 {
 height: f64
 for row in layout.rows {height += row.height}
 return height
}

history_capture_anchor :: proc(layout: ^History_Layout) {
 layout.anchor = {}
 y: f64
 for row in layout.rows {
  if row.height > 0 && layout.scroll_y < y + row.height {
   layout.anchor = {true, row.entry_id, row.start, layout.scroll_y - y}
   return
  }
  y += row.height
 }
}

// Call after replacing reflowed rows; the saved byte may now lie within a row.
history_restore_anchor :: proc(layout: ^History_Layout) {
 y: f64
 found := false
 if layout.anchor.valid {
  for row in layout.rows {
   if row.entry_id == layout.anchor.entry_id && row.start <= layout.anchor.byte_offset &&
      (layout.anchor.byte_offset < row.end || row.start == row.end && row.start == layout.anchor.byte_offset) {
    layout.scroll_y = y + clamp(layout.anchor.inset, 0, max(0, row.height))
    found = true
    break
   }
   y += row.height
  }
 }
 if !found {layout.scroll_y = 0}
 layout.scroll_y = clamp(layout.scroll_y, 0, max(0, history_content_height(layout) - layout.history_height))
 history_capture_anchor(layout)
}

history_set_pane_metrics :: proc(layout: ^History_Layout, history_height, editor_height: f64) {
 layout.history_height = max(0, history_height)
 layout.editor_height = max(0, editor_height)
 history_restore_anchor(layout)
}

history_scroll :: proc(layout: ^History_Layout, dy: f64, precise: bool, row_height: f64) -> bool {
 delta := dy
 if !precise {delta *= max(0, row_height)}
 old := layout.scroll_y
 layout.scroll_y = clamp(old - delta, 0, max(0, history_content_height(layout) - layout.history_height))
 history_capture_anchor(layout)
 return old != layout.scroll_y
}

// Iterate in source order. Clipping coordinates are relative to the history pane.
history_visible_row :: proc(layout: ^History_Layout, index: int) -> (History_Visible_Row, bool) {
 if index < 0 || index >= len(layout.rows) {return {}, false}
 y := -layout.scroll_y
 for i in 0 ..< index {y += layout.rows[i].height}
 row := layout.rows[index]
 top, bottom := max(0, y), min(layout.history_height, y + row.height)
 if bottom <= top {return {}, false}
 return {row, y, top, bottom}, true
}

// Build a replacement pointer list before retiring any published shapes.
history_refresh :: proc(a: ^Adapter, size: f64) -> text.Error {
 if a == nil || a.controller == nil {return .Bad_Input}
 layout := &a.history_layout
 staged: History_Layout
 history_layout_init(&staged, layout.allocator)
 staged.shape_limit = layout.shape_limit
 committed := false
 defer {
  if !committed {
   for row in staged.rows {
    borrowed := false
    for old in layout.rows {if old == row {borrowed = true; break}}
    if !borrowed {text.line_destroy(&row.shape); free(row, layout.allocator)}
   }
   delete(staged.rows)
  }
 }
 for i in 0 ..< composer.controller_history_count(a.controller) {
  entry, found := composer.controller_history_entry_at(a.controller, i)
  if !found {return .Bad_Input}
  dirty := a.dirty_all || layout.font_size != size
  for id in a.dirty_ids {if id == entry.id {dirty = true; break}}
  start := 0
  reached_end := false
  has_rows := false
  for old in layout.rows {
   if old.entry_id != entry.id {continue}
   has_rows = true
   // Complete paragraphs survive append. The final open paragraph is reshaped
   // only when the entry grew past it; content is append-only, so a row that
   // already ends at the content end is unchanged (e.g. after finish).
   stable := !a.dirty_all && layout.font_size == size
   closed := history_break_len(entry.content, old.end) > 0
   unchanged := old.end == len(entry.content)
   reuse := !dirty || (stable && (closed || unchanged))
   if !reuse {break}
   _, err := append(&staged.rows, old)
   if err != nil {return .Allocation}
   if unchanged {reached_end = true}
   start = old.end
   start += history_break_len(entry.content, start)
  }
  if reached_end || (!dirty && has_rows) {continue}
  for start <= len(entry.content) {
   end := start
   for end < len(entry.content) && history_break_len(entry.content, end) == 0 {end += 1}
   err := history_layout_shape_row(&staged, entry.content, start, end, size, entry.id)
   if err != .None {return err}
   if end == len(entry.content) {break}
   start = end + history_break_len(entry.content, end)
  }
 }
 history_capture_anchor(layout)
 for old in layout.rows {
  retained := false
  for row in staged.rows {if row == old {retained = true; break}}
  if !retained {text.line_destroy(&old.shape); free(old, layout.allocator)}
 }
 delete(layout.rows)
 layout.rows = staged.rows
 layout.copied_bytes += staged.copied_bytes
 layout.shaped_bytes += staged.shaped_bytes
 layout.font_size = size
 history_restore_anchor(layout)
 clear(&a.dirty_ids)
 a.dirty_all = false
 committed = true
 return .None
}

// Length of the hard line break at i: "\r\n", "\r" or "\n"; zero otherwise.
@(private)
history_break_len :: proc(content: string, i: int) -> int {
 if i < 0 || i >= len(content) {return 0}
 if content[i] == '\r' {return i+1 < len(content) && content[i+1] == '\n' ? 2 : 1}
 return content[i] == '\n' ? 1 : 0
}

// Visit visible rows in source order without repeatedly scanning earlier rows.
// The row and its shape are borrowed only for the duration of the callback.
history_visit_visible :: proc(layout: ^History_Layout, user: rawptr, visit: proc(user: rawptr, row: History_Visible_Row) -> bool) -> bool {
 if layout == nil || visit == nil {return false}
 y := -layout.scroll_y
 for row in layout.rows {
  if y >= layout.history_height {break}
  top, bottom := max(0, y), min(layout.history_height, y + row.height)
  if bottom > top {
   if !visit(user, History_Visible_Row{row, y, top, bottom}) {return false}
  }
  y += row.height
 }
 return true
}
