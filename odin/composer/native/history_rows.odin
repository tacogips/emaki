#+build darwin
package composer_native

// The wrapped rows of one chunk. A row is shaped on its own, from exactly the
// string that is painted, so that paint, hit testing, shading, the caret, labels
// and lasso boxes share one geometry.

import code_rows "../../code_rows"
import mv "../../metalview"
import sh "../../stream_history"
import stream "../../stream"
import text "../../../vendor/gekko/text"

// One visual row: display[from:to] of its line, shaped when first needed.
History_Row :: struct {
 from, to: int,
 line: text.Line,
 ready: bool,
}

// A hard line, or the part of one that lies in the chunk. start and end are
// entry relative source bytes.
History_Line :: struct {
 start, end: int,
 dmap: mv.Display_Map,
 rows: [dynamic]History_Row,
 row_height, height: f64,
}

// lifetime: heap items of History_Layout.cache; a text.Line is never copied.
Chunk_Layout :: struct {
 entry, start, end: int,
 column: u8,
 gen: u32,
 lines: [dynamic]History_Line,
 height: f64,
 stamp: u64,
}

// One visible row. Borrowed for the callback. y is relative to the pane top.
Row_View :: struct {
 entry: int,
 line: ^History_Line,
 row: ^History_Row,
 last: bool, // the last row of its line
 y, height, clip_top, clip_bottom: f64,
}

@(private)
chunk_layout_free :: proc(layout: ^History_Layout, item: ^Chunk_Layout) {
 for &line in item.lines {
  for &row in line.rows {text.line_destroy(&row.line)}
  delete(line.rows)
  mv.display_map_destroy(&line.dmap)
 }
 delete(item.lines)
 free(item, layout.allocator)
}

@(private)
history_cache_clear :: proc(layout: ^History_Layout) {
 for item in layout.cache {chunk_layout_free(layout, item)}
 clear(&layout.cache)
}

// Shapes live for the chunks that the last two prepares used.
@(private)
history_sweep :: proc(layout: ^History_Layout) {
 kept := 0
 for item in layout.cache {
  if item.gen != layout.gen || item.stamp + 1 < layout.stamp {
   chunk_layout_free(layout, item)
   continue
  }
  layout.cache[kept] = item
  kept += 1
 }
 resize(&layout.cache, kept)
}

@(private)
entry_content :: proc(a: ^Adapter, entry: int) -> (string, bool) {
 v, ok := stream.stream_entry_at(&a.controller.history, uint(max(entry, 0)))
 return v.content, ok && entry >= 0
}

// The display offsets at which a shaped line wraps.
@(private)
history_breaks :: proc(layout: ^History_Layout, display: string, out: ^[dynamic]int) -> (height: f64, err: text.Error) {
 line: text.Line
 text.line_init_font(&line, display, &layout.font, layout.allocator) or_return
 defer text.line_destroy(&line)
 stops := text.line_stops(&line)
 if len(stops) < 2 {return text.line_metrics(&line).height, .None}
 cells, cerr := make([]code_rows.Cell, len(stops) - 1, layout.allocator)
 if cerr != nil {return 0, .Allocation}
 defer delete(cells, layout.allocator)
 for i in 0 ..< len(cells) {
  from, to := stops[i], stops[i + 1]
  space := to.byte_offset > from.byte_offset
  for k in from.byte_offset ..< to.byte_offset {
   if display[k] != ' ' {space = false; break}
  }
  cells[i] = {left = min(from.primary, to.primary), right = max(from.primary, to.primary), space = space}
 }
 breaks := make([dynamic]int, layout.allocator)
 defer delete(breaks)
 if code_rows.breaks(cells, layout.width, &breaks) != .None {return 0, .Allocation}
 for i in 1 ..< len(breaks) - 1 {
  if _, aerr := append(out, stops[breaks[i]].byte_offset); aerr != nil {return 0, .Allocation}
 }
 return text.line_metrics(&line).height, .None
}

// Lays out one line into a zero record. On error the caller frees it with the item.
@(private)
history_line_build :: proc(layout: ^History_Layout, line: ^History_Line, source: string, column: int) -> text.Error {
 switch mv.display_map_init(&line.dmap, source, false, layout.allocator, column) {
 case .None:
 case .Allocation: return .Allocation
 case .Too_Large: return .Too_Large
 case .Invalid_UTF8: return .Invalid_UTF8
 }
 display := line.dmap.display
 cuts := make([dynamic]int, layout.allocator)
 defer delete(cuts)
 measured: f64
 if len(display) > 0 {
  metrics := text.font_measure(&layout.font, display) or_return
  measured = metrics.height
  if layout.width > 0 && metrics.advance > layout.width {
   measured = history_breaks(layout, display, &cuts) or_return
  }
 }
 rows, rerr := make([dynamic]History_Row, 0, len(cuts) + 1, layout.allocator)
 if rerr != nil {return .Allocation}
 line.rows = rows
 from := 0
 for at in cuts {
  append(&line.rows, History_Row{from = from, to = at})
  from = at
 }
 append(&line.rows, History_Row{from = from, to = len(display)})
 line.row_height = max(measured, layout.row)
 line.height = f64(len(line.rows)) * line.row_height
 return .None
}

// The cached layout of chunk ci, built when missing. Nil when it cannot be built.
@(private)
history_chunk_layout :: proc(a: ^Adapter, ci: int) -> (result: ^Chunk_Layout, err: text.Error) {
 layout := &a.history_layout
 if ci < 0 || ci >= len(layout.chunks) || !layout.font_ready {return nil, .Bad_Input}
 c := layout.chunks[ci]
 for item in layout.cache {
  if item.entry == c.entry && item.start == c.start && item.end == c.end && item.column == c.column && item.gen == layout.gen {
   item.stamp = layout.stamp
   return item, .None
  }
 }
 content, found := entry_content(a, c.entry)
 if !found || c.end > len(content) {return nil, .Bad_Input}
 if reserve(&layout.cache, len(layout.cache) + 1) != nil {return nil, .Allocation}
 item, ierr := new(Chunk_Layout, layout.allocator)
 if ierr != nil {return nil, .Allocation}
 item.entry, item.start, item.end, item.column = c.entry, c.start, c.end, c.column
 item.gen, item.stamp = layout.gen, layout.stamp
 lines, lerr := make([dynamic]History_Line, 0, max(c.lines, 1), layout.allocator)
 if lerr != nil {
  free(item, layout.allocator)
  return nil, .Allocation
 }
 item.lines = lines
 at := c.start
 column := int(c.column)
 for {
  end, next, last := sh.next_line(content, c, at)
  if _, aerr := append(&item.lines, History_Line{start = at, end = end}); aerr != nil {
   chunk_layout_free(layout, item)
   return nil, .Allocation
  }
  line := &item.lines[len(item.lines) - 1]
  if berr := history_line_build(layout, line, content[at:end], column); berr != .None {
   chunk_layout_free(layout, item)
   return nil, berr
  }
  item.height += line.height
  if last {break}
  at, column = next, 0
 }
 append(&layout.cache, item)
 return item, .None
}

// The shape of a row, built when first needed. An empty row has an empty line.
@(private)
history_row_shape :: proc(layout: ^History_Layout, line: ^History_Line, row: ^History_Row) -> (^text.Line, text.Error) {
 if !row.ready {
  if row.to > row.from {
   if err := text.line_init_font(&row.line, line.dmap.display[row.from:row.to], &layout.font, layout.allocator); err != .None {
    row.line = {}
    return nil, err
   }
  }
  row.ready = true
 }
 return &row.line, .None
}

// The callbacks of sh.Geometry. err keeps the first failure of a layout.
@(private)
History_Ctx :: struct {
 a: ^Adapter,
 err: text.Error,
}

@(private)
history_geometry :: proc(ctx: ^History_Ctx) -> sh.Geometry {
 return {user = ctx, measure = history_measure, row_at = history_row_at, row_of = history_row_of}
}

@(private)
history_item :: proc(user: rawptr, chunk: int) -> (^Chunk_Layout, bool) {
 ctx := (^History_Ctx)(user)
 item, err := history_chunk_layout(ctx.a, chunk)
 if err != .None {
  ctx.err = err
  return nil, false
 }
 return item, true
}

@(private)
history_measure :: proc(user: rawptr, chunk: int) -> (f64, bool) {
 item, ok := history_item(user, chunk)
 if !ok {return 0, false}
 return item.height, true
}

// The row at y points below the top of the chunk, clamped to its rows.
@(private)
history_row_in :: proc(item: ^Chunk_Layout, y: f64) -> (line, row: int, top: f64) {
 above := 0.0
 for &l, i in item.lines {
  if y < above + l.height || i == len(item.lines) - 1 {
   k := 0
   if l.row_height > 0 && y > above {k = min(int((y - above) / l.row_height), len(l.rows) - 1)}
   return i, k, above + f64(k) * l.row_height
  }
  above += l.height
 }
 return 0, 0, 0
}

// The source offset at which a row starts.
@(private)
history_row_start :: proc(line: ^History_Line, row: ^History_Row) -> int {
 return line.start + mv.source_of_display(&line.dmap, row.from)
}

@(private)
history_row_at :: proc(user: rawptr, chunk: int, y: f64) -> (sh.Pos, f64, f64, bool) {
 item, ok := history_item(user, chunk)
 if !ok {return {}, 0, 0, false}
 li, k, top := history_row_in(item, y)
 line := &item.lines[li]
 return {item.entry, history_row_start(line, &line.rows[k])}, top, line.row_height, true
}

// The line, row and top of the row that owns a byte: the later row at an inner break.
@(private)
history_owner :: proc(item: ^Chunk_Layout, byte: int) -> (line, row: int, top: f64) {
 above := 0.0
 for i in 0 ..< len(item.lines) - 1 {
  if byte < item.lines[i + 1].start {break}
  above += item.lines[i].height
  line = i + 1
 }
 l := &item.lines[line]
 display := mv.display_of_source(&l.dmap, byte - l.start)
 for r, k in l.rows {
  if r.from <= display {row = k}
 }
 return line, row, above + f64(row) * l.row_height
}

@(private)
history_row_of :: proc(user: rawptr, chunk: int, pos: sh.Pos) -> (f64, f64, bool) {
 item, ok := history_item(user, chunk)
 if !ok {return 0, 0, false}
 li, _, top := history_owner(item, pos.byte)
 return top, item.lines[li].row_height, true
}

// The first chunk that reaches below the offset, and its top.
@(private)
history_first_visible :: proc(layout: ^History_Layout) -> (chunk: int, top: f64) {
 n := len(layout.chunks)
 chunk, top = clamp(layout.view, 0, max(n - 1, 0)), layout.view_top
 if n == 0 {return 0, 0}
 for chunk > 0 && top > layout.scroll_y {
  chunk -= 1
  top -= layout.chunks[chunk].height
 }
 for chunk < n - 1 && top + layout.chunks[chunk].height <= layout.scroll_y {
  top += layout.chunks[chunk].height
  chunk += 1
 }
 return
}

// Visit the visible rows in source order. The callback must not refresh.
history_visit :: proc(a: ^Adapter, user: rawptr, visit: proc(user: rawptr, r: Row_View) -> bool) -> bool {
 if a == nil || a.controller == nil || visit == nil {return false}
 layout := &a.history_layout
 i, top := history_first_visible(layout)
 for ; i < len(layout.chunks) && top - layout.scroll_y < layout.history_height; i += 1 {
  item, err := history_chunk_layout(a, i)
  if err != .None {return false}
  y := top - layout.scroll_y
  for &line in item.lines {
   for &row, k in line.rows {
    if y >= layout.history_height {break}
    lo, hi := max(0, y), min(layout.history_height, y + line.row_height)
    if hi > lo {
     if !visit(user, {entry = item.entry, line = &line, row = &row, last = k == len(line.rows) - 1, y = y, height = line.row_height, clip_top = lo, clip_bottom = hi}) {
      return false
     }
    }
    y += line.row_height
   }
  }
  top += layout.chunks[i].height
 }
 return true
}

// The stop of a shaped row nearest to x, as a source offset of the entry. Only
// boundaries of the source count, so the inside of a tab is never answered. An
// owned answer is not the start of the next row.
@(private)
history_nearest :: proc(layout: ^History_Layout, line: ^History_Line, k: int, x: f64, owned: bool) -> (int, bool) {
 row := &line.rows[k]
 shape, err := history_row_shape(layout, line, row)
 if err != .None {return 0, false}
 best := history_row_start(line, row)
 distance := max(f64)
 for stop in text.line_stops(shape) {
  display := row.from + stop.byte_offset
  if owned && k < len(line.rows) - 1 && display >= row.to {continue}
  source := mv.source_of_display(&line.dmap, display)
  if mv.display_of_source(&line.dmap, source) != display {continue}
  if d := abs(stop.primary - x); d < distance {
   best, distance = line.start + source, d
  }
 }
 return best, true
}

// The position of a point of the content: x from the text origin, y from the top
// of the history. It is clamped to the content.
@(private)
history_position_at :: proc(a: ^Adapter, x, y: f64, owned: bool) -> (sh.Pos, bool) {
 layout := &a.history_layout
 n := len(layout.chunks)
 if n == 0 {return {}, false}
 i, top := history_first_visible(layout)
 for i > 0 && y < top {
  i -= 1
  if _, err := history_chunk_layout(a, i); err != .None {return {}, false}
  top -= layout.chunks[i].height
 }
 for i < n - 1 && y >= top + layout.chunks[i].height {
  top += layout.chunks[i].height
  i += 1
 }
 item, err := history_chunk_layout(a, i)
 if err != .None {return {}, false}
 li, k, _ := history_row_in(item, max(0, y - top))
 if y >= top + item.height {
  li = len(item.lines) - 1
  k = len(item.lines[li].rows) - 1
 }
 byte, ok := history_nearest(layout, &item.lines[li], k, x, owned)
 return {item.entry, byte}, ok
}

// The position under a window point, clamped to the content.
history_hit :: proc(a: ^Adapter, x, y: f64) -> (sh.Pos, bool) {
 pane, ok := history_pane_rect(a)
 if !ok {return {}, false}
 return history_position_at(a, x - pane.x - PANE_PAD, a.history_layout.scroll_y + (y - pane.y), false)
}

// The chunk, line, row and content top of a position.
@(private)
History_At :: struct {
 chunk, line, row: int,
 item: ^Chunk_Layout,
 top: f64, // of the row, from the top of the history
}

@(private)
history_locate :: proc(a: ^Adapter, pos: sh.Pos) -> (at: History_At, ok: bool) {
 ci := sh.index_find(&a.history_layout.index, pos)
 if ci < 0 {return {}, false}
 item, err := history_chunk_layout(a, ci)
 if err != .None {return {}, false}
 li, k, top := history_owner(item, pos.byte)
 return {ci, li, k, item, sh.index_top(&a.history_layout.index, ci) + top}, true
}

// The x of a position in its row, from the text origin.
@(private)
history_x_of :: proc(a: ^Adapter, at: History_At, byte: int) -> (f64, bool) {
 line := &at.item.lines[at.line]
 row := &line.rows[at.row]
 shape, err := history_row_shape(&a.history_layout, line, row)
 if err != .None {return 0, false}
 if row.to == row.from {return 0, true}
 display := mv.display_of_source(&line.dmap, byte - line.start)
 caret, cerr := text.caret_at(shape, clamp(display - row.from, 0, row.to - row.from))
 if cerr != .None {return 0, false}
 return caret.x, true
}

// The caret of a position in window points, unclipped.
history_caret :: proc(a: ^Adapter, pos: sh.Pos) -> (Draft_Rect, bool) {
 pane, ok := history_pane_rect(a)
 if !ok {return {}, false}
 at, found := history_locate(a, pos)
 if !found {return {}, false}
 x, xok := history_x_of(a, at, pos.byte)
 if !xok {return {}, false}
 return {pane.x + PANE_PAD + x, pane.y + at.top - a.history_layout.scroll_y, 1, at.item.lines[at.line].row_height}, true
}

// The x spans, from the text origin, of the part of a row inside [lo, hi). A
// selection that goes on past the line gets a tail on its last row.
history_boxes :: proc(a: ^Adapter, r: Row_View, lo, hi: sh.Pos, out: ^[dynamic][2]f64) -> bool {
 clear(out)
 if r.entry < lo.entry || r.entry > hi.entry || lo == hi {return true}
 line := r.line
 content, found := entry_content(a, r.entry)
 if !found {return false}
 from := lo.byte if r.entry == lo.entry else 0
 to := hi.byte if r.entry == hi.entry else sh.cut_end(a.history_cuts[:], r.entry, len(content))
 if to < line.start || from > line.end {return true}
 row := r.row
 d0 := mv.display_of_source(&line.dmap, max(from, line.start) - line.start)
 d1 := mv.display_of_source(&line.dmap, clamp(to, line.start, line.end) - line.start)
 a0, a1 := max(d0, row.from), min(d1, row.to)
 // A hard line break, or the join with the next entry, lies inside the range.
 tail := r.last && from <= line.end && (to > line.end || r.entry < hi.entry && to <= line.end)
 if a1 <= a0 && !tail {return true}
 shape, err := history_row_shape(&a.history_layout, line, row)
 if err != .None {return false}
 stops := text.line_stops(shape)
 end := text.line_metrics(shape).advance
 left, right := end, end
 if a1 > a0 {
  // The whole of every cluster that holds a selected byte.
  first, last := 0.0, end
  for stop in stops {
   if stop.byte_offset <= a0 - row.from {first = stop.primary}
   if stop.byte_offset >= a1 - row.from {last = stop.primary; break}
  }
  left, right = min(first, last), max(first, last)
 }
 if tail {right = max(right, end) + HISTORY_TAIL}
 if right > left {
  if _, aerr := append(out, [2]f64{left, right}); aerr != nil {return false}
 }
 return true
}

HISTORY_TAIL :: 6.0

// The boundary before or after byte inside a line, or false at its edge.
@(private)
history_step_in_line :: proc(a: ^Adapter, line: ^History_Line, byte: int, forward: bool) -> (result: int, ok: bool) {
 display := mv.display_of_source(&line.dmap, byte - line.start)
 for k in 0 ..< len(line.rows) {
  index := k if forward else len(line.rows) - 1 - k
  row := &line.rows[index]
  if forward && row.to <= display || !forward && row.from >= display {continue}
  shape, err := history_row_shape(&a.history_layout, line, row)
  if err != .None {return 0, false}
  stops := text.line_stops(shape)
  for j in 0 ..< len(stops) {
   stop := stops[j if forward else len(stops) - 1 - j]
   d := row.from + stop.byte_offset
   if forward && d <= display || !forward && d >= display {continue}
   source := mv.source_of_display(&line.dmap, d)
   if mv.display_of_source(&line.dmap, source) != d {continue}
   return line.start + source, true
  }
 }
 return 0, false
}

// One cluster, hard break or entry join from pos. At an end of the history the
// position stays.
@(private)
history_step :: proc(a: ^Adapter, pos: sh.Pos, forward: bool) -> (sh.Pos, bool) {
 at, found := history_locate(a, pos)
 if !found {return pos, false}
 line := &at.item.lines[at.line]
 c := a.history_layout.chunks[at.chunk]
 entries := int(stream.stream_count(&a.controller.history))
 if forward {
  if pos.byte < line.end {
   byte, ok := history_step_in_line(a, line, pos.byte, true)
   return {pos.entry, byte if ok else line.end}, true
  }
  if at.line + 1 < len(at.item.lines) {return {pos.entry, at.item.lines[at.line + 1].start}, true}
  if !c.open {return {pos.entry, c.next}, true}
  if pos.entry + 1 < entries {return {pos.entry + 1, 0}, true}
  return pos, true
 }
 if pos.byte > line.start {
  byte, ok := history_step_in_line(a, line, pos.byte, false)
  return {pos.entry, byte if ok else line.start}, true
 }
 if at.line > 0 {return {pos.entry, at.item.lines[at.line - 1].end}, true}
 if at.chunk > 0 && a.history_layout.chunks[at.chunk - 1].entry == pos.entry {
  prev := a.history_layout.chunks[at.chunk - 1]
  // A break separates the chunks: its start is the previous position.
  if prev.end < pos.byte {return {pos.entry, prev.end}, true}
  // A cut inside a line: one cluster back in the previous chunk.
  item, err := history_chunk_layout(a, at.chunk - 1)
  if err != .None {return pos, false}
  last := &item.lines[len(item.lines) - 1]
  byte, ok := history_step_in_line(a, last, pos.byte, false)
  return {pos.entry, byte if ok else last.start}, true
 }
 if pos.entry > 0 {
  content, ok := entry_content(a, pos.entry - 1)
  if !ok {return pos, false}
  return {pos.entry - 1, len(content)}, true
 }
 return pos, true
}

// The start or end of the hard line of pos, across the chunks a long line is cut into.
@(private)
history_line_edge :: proc(a: ^Adapter, pos: sh.Pos, end: bool) -> (sh.Pos, bool) {
 content, found := entry_content(a, pos.entry)
 if !found {return pos, false}
 at := pos.byte
 if end {
  for at < len(content) && content[at] != '\n' && content[at] != '\r' {at += 1}
  return {pos.entry, at}, true
 }
 for at > 0 && content[at - 1] != '\n' && content[at - 1] != '\r' {at -= 1}
 return {pos.entry, at}, true
}
