#+build darwin
package composer_native

// A composer pane inside a window that another host owns. The host keeps the
// window, view, selectors, renderer, glyph cache and frame. These procedures
// never call a window, take the responder or open an encoder. Coordinates are
// window points with y down. See docs/migration/emaki-stream-pane.md.

import "../../key_rules"
import "core:math"
import "core:unicode/utf8"
import composer ".."
import document "../../document"
import editor "../../editor"
import editor_scene "../../editor_scene"
import heightmap "../../heightmap"
import sh "../../stream_history"
import gm "../../../vendor/gekko/gpu"
import ime "../../../vendor/gekko/ime"
import text "../../../vendor/gekko/text"
import ui "../../../vendor/gekko/ui"

UNDERLINE_HEIGHT :: 1.5
// The glyph cache rejects a bitmap wider than 16384 pixels.
LINE_PIXEL_LIMIT :: 8192.0
// Native shaping grows much faster than the line: 200,000 bytes take minutes.
// An embedded pane shapes at most this prefix of a hard line, which is already
// far wider than a pane. Text past it is clipped, as long lines are.
LINE_BYTE_LIMIT :: 4096

// Coordinates are window points with y down. Bytes are borrowed for the call.
Paint_Sink :: struct {
 user: rawptr,
 scale: f64, // pixels per point, positive
 mark: proc(user: rawptr), // record the paint position before Hop labels
 undo: proc(user: rawptr) -> bool, // withdraw the labels, or refuse the frame
 fill: proc(user: rawptr, rect, clip: gm.Rect, rgba: [4]f32) -> bool,
 text: proc(user: rawptr, value: string, x, top, height, size: f64, clip: gm.Rect, rgba: [4]f32) -> bool,
}

Edit_Outcome :: enum u8 {Refused, Applied, Failed} // Failed is allocation or overflow

embedded_open :: proc(a: ^Adapter, c: ^composer.Controller, on_submitted: proc(user: rawptr, event: composer.Submitted), user: rawptr, allocator := context.allocator, hooks: ime.Hooks = {}) -> bool {
 if a == nil || c == nil || !c.ready || composer.controller_mode(c) != .Code || a.controller != nil || a.busy {return false}
 a^ = {}
 if ime.session_init(&a.session, "", 0, 0, hooks, a, allocator) != .None {
  a^ = {}
  return false
 }
 a.controller = c
 a.on_submitted = on_submitted
 a.user = user
 a.allocator = allocator
 a.embedded, a.follow, a.dirty_all = true, true, true
 a.editor_font_size = DEFAULT_FONT_SIZE
 a.dirty_ids = make([dynamic]u64, allocator)
 a.history_cuts = make([dynamic]sh.Cut, allocator)
 history_layout_init(&a.history_layout, allocator)
 ui.window_init(&a.render.scene_ui, allocator)
 a.render.ui_ready = true
 editor_scene.adapter_init(&a.render.code, 1, editor_scene.style_default())
 return true
}

// Refused while busy, pinned by a conversion or bound to a view.
embedded_close :: proc(a: ^Adapter) -> bool {
 if a == nil || a.controller == nil || !a.embedded {return false}
 if a.busy || a.session.pins != 0 || a.session.busy != 0 || a.session.bound {return false}
 ime.session_destroy(&a.session)
 render_close(a)
 history_overlay_free(a)
 history_layout_destroy(&a.history_layout)
 delete(a.history_cuts)
 delete(a.dirty_ids)
 a^ = {}
 return true
}

@(private)
embedded_ready :: proc(a: ^Adapter) -> bool {
 return a != nil && a.controller != nil && a.embedded && !a.busy
}

// False for an empty body, which keeps no pane or hit target.
embedded_layout :: proc(a: ^Adapter, x, y, w, h: f64) -> bool {
 if !embedded_ready(a) {return false}
 finite := !math.is_nan(x) && !math.is_nan(y) && !math.is_inf(x) && !math.is_inf(y)
 a.origin_x, a.origin_y = x, y
 a.layout_width, a.layout_height = w if finite else 0, h if finite else 0
 _, input, ok := sync_panes(a)
 if !ok {return false}
 limit := input_scroll_limit(embedded_content_height(a), input.h, true)
 a.editor_content_height = embedded_content_height(a)
 a.editor_scroll_y = clamp(a.editor_scroll_y, 0, limit)
 apply_follow(a)
 return true
}

// Losing focus commits the draft before releasing focus.
embedded_set_focus :: proc(a: ^Adapter, focused: bool) -> bool {
 if !embedded_ready(a) {return false}
 if !focused && !commit_mark(a) {return false}
 if !focused {history_vim_blur(a)}
 composer.controller_set_focus(a.controller, focused)
 repaint(a)
 return true
}

// The offset of a following view is the limit. Otherwise the anchored offset
// stays, bounded by the limit. See followOffset in ../Composer.lean.
history_follow_offset :: proc(offset, limit: f64, follow: bool) -> f64 {
 if follow {return max(0, limit)}
 return clamp(offset, 0, max(0, limit))
}

@(private)
apply_follow :: proc(a: ^Adapter) {
 ix := &a.history_layout.index
 sh.index_seek(ix, history_follow_offset(ix.scroll_y, sh.index_limit(ix), sh.following(a.history)))
}

// Refresh the history rows. A failure keeps the dirty entries for a retry.
embedded_prepare :: proc(a: ^Adapter) -> bool {
 if !embedded_ready(a) {return false}
 return history_refresh(a, a.editor_font_size) == .None
}

@(private)
embedded_row_height :: proc(a: ^Adapter) -> f64 {
 if !a.embedded {return 0}
 c := a.controller
 return f64(heightmap.text_height(editor.engine_heightmap(&c.engines[c.engine_index]), 0))
}

// One row per hard line of the preview, broken as the input is painted.
@(private)
embedded_content_height :: proc(a: ^Adapter) -> f64 {
 value := composer.controller_preview(a.controller)
 rows := 1
 start := 0
 for {
  _, next, last := hard_line(value, start)
  if last {break}
  rows += 1
  start = next
 }
 return f64(rows) * embedded_row_height(a)
}

@(private)
hard_line :: proc(value: string, start: int) -> (end, next: int, last: bool) {
 end = start
 for end < len(value) && value[end] != '\n' && value[end] != '\r' {end += 1}
 if end == len(value) {return end, end, true}
 next = end + 1
 if value[end] == '\r' && next < len(value) && value[next] == '\n' {next += 1}
 return end, next, false
}

// The bytes of one hard line that an embedded pane hands to the shaper.
@(private)
shaped_prefix :: proc(value: string, limit: int) -> string {
 if limit <= 0 || len(value) <= limit {return value}
 n := limit
 for n > 0 && !utf8.rune_start(value[n]) {n -= 1}
 return value[:n]
}

@(private)
line_limit :: proc(a: ^Adapter) -> int {
 return LINE_BYTE_LIMIT if a.embedded else 0
}

// The prefix of value whose shaped width fits the glyph cache. The caller
// destroys the returned line when shaped is true.
@(private)
fit_line :: proc(a: ^Adapter, value: string, scale: f64, line: ^text.Line) -> (prefix: string, shaped, ok: bool) {
 prefix = shaped_prefix(value, LINE_BYTE_LIMIT)
 for len(prefix) > 0 {
  if text.line_init(line, prefix, "", a.editor_font_size, a.allocator) != .None {return "", false, false}
  width := text.line_metrics(line).advance * scale
  if width <= LINE_PIXEL_LIMIT {return prefix, true, true}
  text.line_destroy(line)
  n := min(int(f64(len(prefix)) * LINE_PIXEL_LIMIT / width), len(prefix) - 1)
  for n > 0 && !utf8.rune_start(prefix[n]) {n -= 1}
  prefix = prefix[:n]
 }
 return "", false, true
}

@(private)
sink_line :: proc(a: ^Adapter, sink: Paint_Sink, value: string, x, top, height: f64, clip: gm.Rect, rgba: [4]f32) -> bool {
 line: text.Line
 prefix, shaped, ok := fit_line(a, value, sink.scale, &line)
 if !ok {return false}
 if !shaped {return true}
 text.line_destroy(&line)
 return sink.text(sink.user, prefix, x, top, height, a.editor_font_size, clip, rgba)
}

@(private)
Embedded_Paint :: struct {
 a: ^Adapter,
 sink: Paint_Sink,
 pane: Pane,
 ok: bool,
}

@(private)
embedded_history_row :: proc(user: rawptr, v: Row_View) -> bool {
 p := (^Embedded_Paint)(user)
 shape, err := history_row_shape(&p.a.history_layout, v.line, v.row)
 if err != .None {p.ok = false; return false}
 if v.row.to == v.row.from {return true}
 clip := gm.Rect{p.pane.x, p.pane.y + v.clip_top, p.pane.w, v.clip_bottom - v.clip_top}
 x, top := p.pane.x + PANE_PAD, p.pane.y + v.y
 value := v.line.dmap.display[v.row.from:v.row.to]
 painted := false
 if text.line_metrics(shape).advance * p.sink.scale <= LINE_PIXEL_LIMIT {
  painted = p.sink.text(p.sink.user, value, x, top, v.height, p.a.editor_font_size, clip, HISTORY_FOREGROUND)
 } else {
  painted = sink_line(p.a, p.sink, value, x, top, v.height, clip, HISTORY_FOREGROUND)
 }
 if !painted {p.ok = false}
 return painted
}

// Backgrounds, history rows, selection, input text, mark underline, caret.
embedded_paint :: proc(a: ^Adapter, sink: Paint_Sink) -> bool {
 if !embedded_ready(a) || sink.fill == nil || sink.text == nil || !(sink.scale > 0) {return false}
 history, input, ok := sync_panes(a)
 if !ok {return true}
 // The shared edge is snapped to a whole drawable row for backgrounds only.
 edge := math.floor(input.y * sink.scale) / sink.scale
 bottom := input.y + input.h
 top_back := gm.Rect{history.x, history.y, history.w, edge - history.y}
 input_back := gm.Rect{input.x, edge, input.w, bottom - edge}
 if !sink.fill(sink.user, top_back, top_back, HISTORY_BACKGROUND_RGBA) ||
    !sink.fill(sink.user, input_back, input_back, EDITOR_BACKGROUND) {return false}
 p := Embedded_Paint{a = a, sink = sink, pane = history, ok = true}
 if !history_paint_under(a, sink) {return false}
 if !history_visit(a, &p, embedded_history_row) || !p.ok {return false}
 if !history_paint_over(a, sink) {return false}

 inner := Pane{a.editor_x, a.editor_y, input.w - 2 * PANE_PAD, input.h - 2 * PANE_PAD_Y}
 if !(inner.w > 0) || !(inner.h > 0) {return true}
 clip := gm.Rect{inner.x, inner.y, inner.w, inner.h}
 c := a.controller
 eng := &c.engines[c.engine_index]
 quads := make([dynamic]gm.Quad, a.allocator)
 defer delete(quads)
 if !build_code_decorations(a, eng, input, &quads) {return false}
 caret_color := a.render.code.style.caret
 is_caret :: proc(rgba, caret: [4]f32) -> bool {return rgba == caret || rgba == EDITOR_FOREGROUND}
 for q in quads {
  if !is_caret(q.rgba, caret_color) && !sink.fill(sink.user, q.bounds, q.clip, q.rgba) {return false}
 }

 value := composer.controller_preview(c)
 row_h := embedded_row_height(a)
 if !(row_h > 0) {return false}
 mark_from, mark_to, marked := composer.controller_mark_range(c)
 start, row := 0, 0
 for {
  end, next, last := hard_line(value, start)
  top := f64(row) * row_h - a.editor_scroll_y
  if top >= inner.h {break}
  if top + row_h > 0 && end > start {
   if !sink_line(a, sink, value[start:end], inner.x, inner.y + top, row_h, clip, EDITOR_FOREGROUND) {return false}
  }
  if marked && top + row_h > 0 {
   from, to := max(int(mark_from), start), min(int(mark_to), end)
   if from < to && !underline(a, sink, value[start:end], from - start, to - start, inner.x, inner.y + top + row_h - UNDERLINE_HEIGHT, clip) {return false}
  }
  if last {break}
  start = next
  row += 1
 }
 for q in quads {
  if is_caret(q.rgba, caret_color) && !sink.fill(sink.user, q.bounds, q.clip, q.rgba) {return false}
 }
 return true
}

@(private)
underline :: proc(a: ^Adapter, sink: Paint_Sink, value: string, from, to: int, x, y: f64, clip: gm.Rect) -> bool {
 line: text.Line
 prefix, shaped, ok := fit_line(a, value, sink.scale, &line)
 if !ok {return false}
 if !shaped {return true}
 defer text.line_destroy(&line)
 lo, lerr := text.caret_at(&line, min(from, len(prefix)))
 hi, herr := text.caret_at(&line, min(to, len(prefix)))
 if lerr != .None || herr != .None {return false}
 left, right := min(lo.x, hi.x), max(lo.x, hi.x)
 if !(right > left) {return true}
 rect := gm.Rect{x + left, y, right - left, UNDERLINE_HEIGHT}
 return sink.fill(sink.user, rect, clip, EDITOR_FOREGROUND)
}

// Scroll the half under the point. dy is in points, positive toward the start.
embedded_scroll :: proc(a: ^Adapter, x, y, dy: f64) -> (changed, hit: bool) {
 if !embedded_ready(a) || math.is_nan(dy) || math.is_inf(dy) {return false, false}
 _, input, ok := sync_panes(a)
 if !ok {return false, false}
 target := route_pick(a, x, y)
 if target == ui.NO_ID {return false, false}
 if target == a.history_target {
  changed = history_wheel(a, -dy)
 } else {
  a.editor_content_height = embedded_content_height(a)
  old := a.editor_scroll_y
  a.editor_scroll_y = clamp(old - dy, 0, input_scroll_limit(a.editor_content_height, input.h, true))
  changed = old != a.editor_scroll_y
 }
 if changed {repaint(a)}
 return changed, true
}

embedded_input_hit :: proc(a: ^Adapter, x, y: f64) -> bool {
 if !embedded_ready(a) {return false}
 if _, _, ok := sync_panes(a); !ok {return false}
 return route_pick(a, x, y) == a.editor_target && a.editor_target != ui.NO_ID
}

// Place the caret at the point, or move the selection head there.
embedded_place :: proc(a: ^Adapter, x, y: f64, extend: bool) -> bool {
 if !embedded_ready(a) || !composer.controller_focused(a.controller) || composer.controller_marked(a.controller) {return false}
 at, ok := draft_hit_test(a, x, y)
 if !ok {return false}
 next := document.selection_cursor(at.byte_offset)
 if extend {next = {anchor = composer.controller_selection(a.controller).anchor, head = at.byte_offset}}
 composer.controller_set_selection(a.controller, next)
 repaint(a)
 return true
}

// Scroll the input so that the caret row is inside the inset viewport.
embedded_reveal :: proc(a: ^Adapter) {
 if !embedded_ready(a) {return}
 _, input, ok := sync_panes(a)
 if !ok {return}
 value := composer.controller_preview(a.controller)
 head := int(composer.controller_preedit_selection(a.controller).head)
 row, start := 0, 0
 for {
  end, next, last := hard_line(value, start)
  if head <= end || last {break}
  row += 1
  start = next
 }
 row_h := embedded_row_height(a)
 viewport := max(0, input.h - 2 * PANE_PAD_Y)
 top := f64(row) * row_h
 offset := a.editor_scroll_y
 if top + row_h > offset + viewport {offset = top + row_h - viewport}
 if top < offset {offset = top}
 a.editor_content_height = embedded_content_height(a)
 offset = clamp(offset, 0, input_scroll_limit(a.editor_content_height, input.h, true))
 if offset != a.editor_scroll_y {
  a.editor_scroll_y = offset
  repaint(a)
 }
}

@(private)
edit_outcome :: proc(a: ^Adapter, applied: bool, e: composer.Edit_Error) -> Edit_Outcome {
 if e == .Out_Of_Memory || e == .Overflow {return .Failed}
 if !applied || e != .None {return .Refused}
 repaint(a)
 return .Applied
}

// Text for the committed selection, the mark, or an explicit preview range. During a
// mark either form commits the whole composition as one edit.
embedded_insert :: proc(a: ^Adapter, value: string, r: ime.Range) -> Edit_Outcome {
 if a == nil || a.controller == nil || a.busy || !composer.controller_focused(a.controller) {return .Refused}
 c := a.controller
 from, to: uint
 if ime.is_missing(r) {
  if composer.controller_marked(c) {
   // A marked insertion replaces the original committed range.
   ok, e := composer.controller_commit_marked_text(c, value)
   return edit_outcome(a, ok, e)
  }
  selection := composer.controller_selection(c)
  from, to = document.selection_from(selection), document.selection_to(selection)
 } else {
  valid: bool
  from, to, valid = preview_range(composer.controller_preview(c), r)
  if !valid {return .Refused}
  if composer.controller_marked(c) {
   ok, e := composer.controller_commit_marked_range(c, value, from, to)
   return edit_outcome(a, ok, e)
  }
 }
 if uint(len(value)) > max(uint) - from {return .Failed}
 ok, e := composer.controller_replace(c, document.Edit{from, to, value}, document.selection_cursor(from + uint(len(value))))
 return edit_outcome(a, ok, e)
}

// Ends preedit before inserting the control, with the caret beyond any selected clause.
embedded_control :: proc(a: ^Adapter, c: key_rules.Control) -> Edit_Outcome {
	if a == nil || a.controller == nil || a.busy || !composer.controller_focused(a.controller) {return .Refused}
	if _, end, marked := composer.controller_mark_range(a.controller); marked {
		outcome := embedded_unmark(a)
		if outcome != .Applied {return outcome}
		composer.controller_set_selection(a.controller, document.selection_cursor(end))
	}
	if text := key_rules.control_value(c); text != "" {
		return embedded_insert(a, text, ime.MISSING)
	}
	return .Applied
}

// selected is relative to value and r is a preview range, both in UTF-16 units.
embedded_mark :: proc(a: ^Adapter, value: string, selected, r: ime.Range) -> Edit_Outcome {
 if a == nil || a.controller == nil || a.busy || !composer.controller_focused(a.controller) {return .Refused}
 lo, hi: uint
 valid := true
 if ime.is_missing(selected) {
  lo = uint(len(value))
  hi = lo
 } else {
  lo, hi, valid = preview_range(value, selected)
  if !valid {return .Refused}
 }
 explicit := !ime.is_missing(r)
 from, to: uint
 if explicit {
  from, to, valid = preview_range(composer.controller_preview(a.controller), r)
  if !valid {return .Refused}
 }
 history_vim_boundary(a)
 // An empty mark ends the composition: only the deletion of its target remains.
 if value == "" {return embedded_insert(a, value, r)}
 if explicit && composer.controller_marked(a.controller) {
  e := composer.controller_replace_marked(a.controller, value, document.Selection{anchor = lo, head = hi}, from, to)
  return edit_outcome(a, e == .None, e)
 }
 e := composer.controller_set_marked(a.controller, value, document.Selection{anchor = lo, head = hi}, explicit, from, to)
 return edit_outcome(a, e == .None, e)
}

embedded_unmark :: proc(a: ^Adapter) -> Edit_Outcome {
 if a == nil || a.controller == nil || a.busy {return .Refused}
 ok, e := composer.controller_commit_preedit(a.controller)
 return edit_outcome(a, ok, e)
}

embedded_commit :: proc(a: ^Adapter) -> bool {
 if !embedded_ready(a) || !commit_mark(a) {return false}
 repaint(a)
 return true
}

embedded_undo_mark :: proc(a: ^Adapter) {
 if !embedded_ready(a) || !composer.controller_marked(a.controller) {return}
 at := a.controller.mark_from
 _ = cancel_mark(a)
 composer.controller_set_selection(a.controller, document.selection_cursor(at))
 repaint(a)
}

// The input method already knows about its own cancellation.
embedded_cancel :: proc(a: ^Adapter, host := true) -> bool {
 if a == nil || a.controller == nil || a.busy || !composer.controller_marked(a.controller) {return false}
 if host {_ = cancel_mark(a)} else {composer.controller_cancel_preedit(a.controller)}
 repaint(a)
 return true
}

// UTF-16 units to preview bytes; a stale or split range cannot edit the draft.
@(private)
preview_range :: proc(value: string, r: ime.Range) -> (from, to: uint, ok: bool) {
 lo, hi := ime.range_to_bytes(value, r) or_return
 return uint(lo), uint(hi), true
}

// The visible projection, its selection and mark in bytes, borrowed until the next mutation.
embedded_snapshot :: proc(a: ^Adapter) -> (ime.View, bool) {
 if a == nil || a.controller == nil {return {}, false}
 s := composer.controller_preedit_selection(a.controller)
 v := ime.View{text = composer.controller_preview(a.controller), sel_lo = int(document.selection_from(s)), sel_hi = int(document.selection_to(s))}
 if from, to, ok := composer.controller_mark_range(a.controller); ok {
  v.has_mark, v.mark_lo, v.mark_hi = true, int(from), int(to)
 }
 return v, true
}
