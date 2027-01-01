#+build darwin
package composer_native

// What lies over and under the history rows: selection shading, the lasso, the
// hop labels and the history caret.

import "core:math"
import "core:unicode/utf8"
import "core:strings"
import composer ".."
import document "../../document"
import mv "../../metalview"
import text "../../../vendor/gekko/text"
import hp "../../hop/session"
import "../../lasso"
import sh "../../stream_history"
import gm "../../../vendor/gekko/gpu"

HISTORY_SELECTION :: [4]f32{0.24, 0.46, 0.86, 0.30}
HISTORY_INACTIVE :: [4]f32{0.5, 0.5, 0.5, 0.25}
HISTORY_PICK :: [4]f32{0.24, 0.46, 0.86, 0.35}
HISTORY_BADGE :: [4]f32{0.98, 0.78, 0.16, 1}
HISTORY_BADGE_TEXT :: [4]f32{0.08, 0.09, 0.12, 1}
HISTORY_BADGE_PAD :: 3.0

Hop_Span :: struct {
 doc_from: uint,
 pos: sh.Pos,
}

// lifetime: doc and spans are an owned snapshot of the visible rows; freed when the session ends.
History_Hop :: struct {
 session: hp.Session,
 doc: document.Document,
 spans: [dynamic]Hop_Span,
 up: bool,
}

History_Lasso :: struct {
 on: bool,
 drawing: bool,
 stroke: lasso.Controller,
 pick: lasso.Selection,
 done: bool,
 width, height: f64, // of the pane when the stroke began
}

History_Goal :: struct {
 set: bool,
 x: f64,
}

history_hop_active :: proc(a: ^Adapter) -> bool {
 return a != nil && a.history_hop.up
}

// Frees the snapshot and the session, leaving the hold for the caller.
@(private)
history_hop_end :: proc(a: ^Adapter) {
 h := &a.history_hop
 if !h.up {return}
 hp.session_destroy(&h.session)
 document.document_destroy(&h.doc)
 delete(h.spans)
 h^ = {}
 if a.history.held == .Hop {
  sh.hold_end(&a.history, sh.index_at_end(&a.history_layout.index))
 }
 repaint(a)
}

// The visible source, one line per hard line. A wrapped line stays one line.
@(private)
History_Snapshot_Build :: struct {
 a: ^Adapter,
 text: strings.Builder,
 spans: [dynamic]Hop_Span,
 line: ^History_Line,
 ok: bool,
}

@(private)
history_snapshot_row :: proc(user: rawptr, r: Row_View) -> bool {
 b := (^History_Snapshot_Build)(user)
 content, found := entry_content(b.a, r.entry)
 if !found {b.ok = false; return false}
 from := history_row_start(r.line, r.row)
 to := r.line.end if r.last else r.line.start + history_source_end(r.line, r.row)
 if from > to || to > len(content) {b.ok = false; return false}
 if r.line != b.line {
  if b.line != nil {strings.write_byte(&b.text, '\n')}
  b.line = r.line
  if _, err := append(&b.spans, Hop_Span{uint(strings.builder_len(b.text)), {r.entry, from}}); err != nil {b.ok = false; return false}
 }
 if strings.write_string(&b.text, content[from:to]) != to - from {b.ok = false; return false}
 return true
}

// The offset inside the line at which a row ends.
@(private)
history_source_end :: proc(line: ^History_Line, row: ^History_Row) -> int {
 return mv.source_of_display(&line.dmap, row.to)
}

@(private)
text_advance :: proc(shape: ^text.Line) -> f64 {
 return text.line_metrics(shape).advance
}

// Labels on the visible words. False if they cannot be shown.
history_hop_start :: proc(a: ^Adapter) -> bool {
 if a == nil || a.controller == nil || composer_marked(a) || !history_ready(a) || len(a.history_layout.chunks) == 0 {return false}
 history_hop_end(a)
 history_stroke_cancel(a)
 h := &a.history_hop
 b := History_Snapshot_Build{a = a, ok = true}
 builder, berr := strings.builder_make(a.allocator)
 if berr != nil {return false}
 b.text = builder
 defer strings.builder_destroy(&b.text)
 b.spans = make([dynamic]Hop_Span, a.allocator)
 if !history_visit(a, &b, history_snapshot_row) || !b.ok || len(b.spans) == 0 {
  delete(b.spans)
  return false
 }
 if document.document_init(&h.doc, strings.to_string(b.text), a.allocator) != .None {
  delete(b.spans)
  return false
 }
 if hp.session_init(&h.session, hp.DEFAULT_KEYS, a.allocator, .Rust) != .None {
  document.document_destroy(&h.doc)
  delete(b.spans)
  return false
 }
 h.spans, h.up = b.spans, true
 head := history_snapshot_byte(a, a.history.head)
 res, err := hp.session_start(&h.session, &h.doc, .Word, {head = head, row_from = 0, row_to = max(uint)}, 0)
 if err != .None || res.kind == .Cancel {
  history_hop_end(a)
  return false
 }
 if res.kind == .Jump {
  history_hop_jump(a, res.byte)
  return true
 }
 sh.hold_begin(&a.history, .Hop)
 repaint(a)
 return true
}

@(private)
composer_marked :: proc(a: ^Adapter) -> bool {
 return composer.controller_marked(a.controller)
}

// The snapshot byte of a position, or the nearer end of the snapshot.
@(private)
history_snapshot_byte :: proc(a: ^Adapter, pos: sh.Pos) -> uint {
 h := &a.history_hop
 size := uint(document.document_len(&h.doc))
 if len(h.spans) == 0 || sh.pos_less(pos, h.spans[0].pos) {return 0}
 i := len(h.spans) - 1
 for i > 0 && sh.pos_less(pos, h.spans[i].pos) {i -= 1}
 span := h.spans[i]
 end := h.spans[i + 1].doc_from - 1 if i + 1 < len(h.spans) else size
 if pos.entry != span.pos.entry {return end}
 return min(span.doc_from + uint(pos.byte - span.pos.byte), end)
}

@(private)
history_snapshot_pos :: proc(a: ^Adapter, byte: uint) -> (sh.Pos, bool) {
 h := &a.history_hop
 for i := len(h.spans) - 1; i >= 0; i -= 1 {
  span := h.spans[i]
  if span.doc_from <= byte {return {span.pos.entry, span.pos.byte + int(byte - span.doc_from)}, true}
 }
 return {}, false
}

@(private)
history_hop_jump :: proc(a: ^Adapter, byte: uint) {
 pos, ok := history_snapshot_pos(a, byte)
 history_hop_end(a)
 if !ok {return}
 next := a.history
 sh.place(&next, pos, false)
 if !history_commit(a, next) {return}
 history_pick_drop(a)
 repaint(a)
}

// The first scalar of value is a label key. True while the labels own the text.
history_hop_text :: proc(a: ^Adapter, value: string) -> bool {
 if !history_hop_active(a) || len(value) == 0 {return false}
 scalar, width := utf8.decode_rune_in_string(value)
 if scalar == utf8.RUNE_ERROR && width <= 1 {scalar = -1}
 h := &a.history_hop
 res, err := hp.session_feed(&h.session, &h.doc, scalar, 0)
 if err != .None {
  history_hop_end(a)
  return true
 }
 switch res.kind {
 case .Jump: history_hop_jump(a, res.byte)
 case .Cancel: history_hop_end(a)
 case .Pending: repaint(a)
 }
 return true
}

// ---- lasso ----------------------------------------------------------------------------

history_lasso_set :: proc(a: ^Adapter, on: bool) {
 if a == nil || a.controller == nil {return}
 a.history_lasso.on = on
 if !on {
  history_stroke_cancel(a)
  history_end_hold(a)
  history_pick_drop(a)
 }
 repaint(a)
}

history_pick :: proc(a: ^Adapter) -> (^lasso.Selection, bool) {
 if a == nil || !a.history_lasso.done {return nil, false}
 return &a.history_lasso.pick, true
}

@(private)
history_pick_drop :: proc(a: ^Adapter) {
 lasso.selection_destroy(&a.history_lasso.pick)
 a.history_lasso.done = false
}

@(private)
history_stroke_cancel :: proc(a: ^Adapter) {
 l := &a.history_lasso
 if !l.drawing {return}
 event := lasso.controller_escape(&l.stroke)
 lasso.selection_destroy(&event.selection)
 l.drawing = false
}

// Ends live labels and a live stroke. The caller ends the hold.
@(private)
history_overlay_cancel :: proc(a: ^Adapter) {
 history_hop_end(a)
 if a.history_lasso.drawing {
  history_stroke_cancel(a)
  sh.hold_end(&a.history, sh.index_at_end(&a.history_layout.index))
 }
}

history_overlay_free :: proc(a: ^Adapter) {
 history_vim_free(a)
 history_hop_end(a)
 history_stroke_cancel(a)
 lasso.controller_destroy(&a.history_lasso.stroke)
 history_pick_drop(a)
 a.history_lasso = {}
}

@(private)
history_stroke_start :: proc(a: ^Adapter, pane: Pane, x, y: f64) -> bool {
 l := &a.history_lasso
 if l.stroke.allocator.procedure == nil {lasso.controller_init(&l.stroke, a.allocator)}
 point, ok := lasso.local_point_from_window(x, y, pane.x, pane.y)
 if !ok {return false}
 history_stroke_cancel(a)
 event, err := lasso.controller_start(&l.stroke, point)
 lasso.selection_destroy(&event.selection)
 if err != .None {return false}
 l.drawing = true
 l.width, l.height = pane.w, pane.h
 history_pick_drop(a)
 sh.hold_begin(&a.history, .Lasso)
 repaint(a)
 return true
}

@(private)
history_stroke_point :: proc(a: ^Adapter, x, y: f64) -> (lasso.Point, bool) {
 pane, ok := history_pane_rect(a)
 l := &a.history_lasso
 // A resize during a stroke cancels it.
 if !ok || pane.w != l.width || pane.h != l.height {return {}, false}
 return lasso.local_point_from_window(x, y, pane.x, pane.y)
}

@(private)
history_stroke_move :: proc(a: ^Adapter, x, y: f64) -> bool {
 if !a.history_lasso.drawing {return false}
 point, ok := history_stroke_point(a, x, y)
 if !ok || lasso.controller_move(&a.history_lasso.stroke, point) != .None {
  history_stroke_cancel(a)
  history_end_hold(a)
  return false
 }
 repaint(a)
 return true
}

// The visible rows as lasso targets and the complete entries they belong to.
@(private)
History_Targets :: struct {
 a: ^Adapter,
 targets: [dynamic]lasso.Target,
 blocks: [dynamic]lasso.Block,
 ok: bool,
}

@(private)
history_target_row :: proc(user: rawptr, r: Row_View) -> bool {
 t := (^History_Targets)(user)
 layout := &t.a.history_layout
 shape, err := history_row_shape(layout, r.line, r.row)
 if err != .None {t.ok = false; return false}
 width := text_advance(shape)
 content, found := entry_content(t.a, r.entry)
 if !found {t.ok = false; return false}
 from := history_row_start(r.line, r.row)
 to := r.line.end if r.last else r.line.start + history_source_end(r.line, r.row)
 if from < to && width > 0 {
  box := lasso.Box{
   i32(math.floor(f64(PANE_PAD))), i32(math.floor(r.clip_top)),
   i32(math.ceil(PANE_PAD + min(width, layout.width if layout.width > 0 else width))), i32(math.ceil(r.clip_bottom)),
  }
  if _, aerr := append(&t.targets, lasso.Target{box = box, kind = .Text, id = u64(r.entry), from = uint(from), to = uint(to)}); aerr != nil {t.ok = false; return false}
 }
 if len(t.blocks) == 0 || t.blocks[len(t.blocks) - 1].id != u64(r.entry) {
  if _, aerr := append(&t.blocks, lasso.Block{u64(r.entry), content}); aerr != nil {t.ok = false; return false}
 }
 return true
}

@(private)
history_stroke_release :: proc(a: ^Adapter, x, y: f64) -> bool {
 l := &a.history_lasso
 if !l.drawing {
  history_end_hold(a)
  return false
 }
 point, ok := history_stroke_point(a, x, y)
 if !ok || !history_ready(a) {
  history_stroke_cancel(a)
  history_end_hold(a)
  return false
 }
 t := History_Targets{a = a, ok = true}
 t.targets = make([dynamic]lasso.Target, a.allocator)
 t.blocks = make([dynamic]lasso.Block, a.allocator)
 defer {
  delete(t.targets)
  delete(t.blocks)
 }
 built := history_visit(a, &t, history_target_row) && t.ok
 if built {
  surface := lasso.Surface{frame = lasso.Frame{revision = 1, targets = t.targets[:]}, snapshot = lasso.Snapshot{revision = 1, blocks = t.blocks[:]}}
  event, err := lasso.controller_release(&l.stroke, point, surface)
  if err == .None && event.kind == .Emitted {
   lasso.selection_take(&l.pick, &event.selection)
   l.done = true
  }
  lasso.selection_destroy(&event.selection)
 }
 // An error or a pending result is cancelled.
 history_stroke_cancel(a)
 l.drawing = false
 history_end_hold(a)
 repaint(a)
 return true
}

// ---- paint ----------------------------------------------------------------------------

@(private)
History_Under :: struct {
 a: ^Adapter,
 sink: Paint_Sink,
 pane: Pane,
 lo, hi: sh.Pos,
 boxes: [dynamic][2]f64,
 hits: [dynamic][2]int,
 ok: bool,
}

@(private)
history_row_clip :: proc(pane: Pane, r: Row_View) -> gm.Rect {
 return {pane.x, pane.y + r.clip_top, pane.w, r.clip_bottom - r.clip_top}
}

@(private)
history_under_row :: proc(user: rawptr, r: Row_View) -> bool {
 p := (^History_Under)(user)
 a := p.a
 clip := history_row_clip(p.pane, r)
 x := p.pane.x + PANE_PAD
 if !history_paint_search(p, r, clip) {p.ok = false; return false}
 if _, _, chosen := sh.selected(a.history); chosen {
  if !history_boxes(a, r, p.lo, p.hi, &p.boxes) {p.ok = false; return false}
  rgba := HISTORY_SELECTION if a.history.active else HISTORY_INACTIVE
  for box in p.boxes {
   if !p.sink.fill(p.sink.user, {x + box[0], p.pane.y + r.y, box[1] - box[0], r.height}, clip, rgba) {p.ok = false; return false}
  }
 }
 if !history_paint_marks(p, r, clip) {p.ok = false; return false}
 return true
}

// The retained pick, or what a live stroke overlaps.
@(private)
history_paint_marks :: proc(p: ^History_Under, r: Row_View, clip: gm.Rect) -> bool {
 a := p.a
 l := &a.history_lasso
 if !l.done && !l.drawing {return true}
 from := history_row_start(r.line, r.row)
 to := r.line.end if r.last else r.line.start + history_source_end(r.line, r.row)
 shape, err := history_row_shape(&a.history_layout, r.line, r.row)
 if err != .None {return false}
 x := p.pane.x + PANE_PAD
 width := text_advance(shape)
 if l.drawing {
  poly := lasso.controller_points(&l.stroke)
  box := lasso.Box{i32(PANE_PAD), i32(r.clip_top), i32(PANE_PAD + width), i32(r.clip_bottom)}
  if len(poly) >= 3 && from < to && lasso.overlaps(poly, box) {
   return p.sink.fill(p.sink.user, {x, p.pane.y + r.y, width, r.height}, clip, HISTORY_PICK)
  }
  return true
 }
 for range in l.pick.ranges {
  if range.id != u64(r.entry) || range.from >= uint(to) || range.to <= uint(from) {continue}
  if !history_boxes(a, r, {r.entry, int(range.from)}, {r.entry, int(range.to)}, &p.boxes) {return false}
  for box in p.boxes {
   if !p.sink.fill(p.sink.user, {x + box[0], p.pane.y + r.y, box[1] - box[0], r.height}, clip, HISTORY_PICK) {return false}
  }
 }
 return true
}

// Selection, pick, live hits and the history caret.
history_paint_under :: proc(a: ^Adapter, sink: Paint_Sink) -> bool {
 pane, ok := history_pane_rect(a)
 if !ok {return true}
 lo, hi, chosen := sh.selected(a.history)
 p := History_Under{a = a, sink = sink, pane = pane, lo = lo, hi = hi, ok = true}
 p.boxes = make([dynamic][2]f64, a.allocator)
 defer delete(p.boxes)
 p.hits = make([dynamic][2]int, a.allocator)
 defer delete(p.hits)
 if !history_visit(a, &p, history_under_row) || !p.ok {return false}
 if a.history.active && !chosen && composer.controller_focused(a.controller) {
  if rect, found := history_caret(a, a.history.head); found {
   clip := gm.Rect{pane.x, pane.y, pane.w, pane.h}
   if rect.y + rect.height > pane.y && rect.y < pane.y + pane.h {
    if !sink.fill(sink.user, {rect.x, rect.y, rect.width, rect.height}, clip, EDITOR_FOREGROUND) {return false}
   }
  }
 }
 return true
}

// The stroke and the hop labels, over the text.
history_paint_over :: proc(a: ^Adapter, sink: Paint_Sink) -> bool {
 pane, ok := history_pane_rect(a)
 if !ok {return true}
 clip := gm.Rect{pane.x, pane.y, pane.w, pane.h}
 if a.history_lasso.drawing {
  poly := lasso.controller_points(&a.history_lasso.stroke)
  for i in 1 ..< len(poly) {
   if !history_segment(sink, pane, clip, poly[i - 1], poly[i]) {return false}
  }
 }
 if !history_paint_replies(a, sink, pane) || !history_paint_vim(a, sink, pane) {return false}
 if !history_hop_active(a) {return true}
 can_undo := sink.mark != nil && sink.undo != nil
 if can_undo {sink.mark(sink.user)}
 if history_paint_labels(a, sink, pane, clip) {return true}
 if !can_undo || !sink.undo(sink.user) {return false}
 history_hop_end(a)
 return true
}

@(private = "file")
history_paint_labels :: proc(a: ^Adapter, sink: Paint_Sink, pane: Pane, clip: gm.Rect) -> bool {
 h := &a.history_hop
 // The last rank first, so that the nearest label paints last.
 for i := int(hp.session_count(&h.session)) - 1; i >= 0; i -= 1 {
  target, found := hp.session_target(&h.session, uint(i))
  if !found {continue}
  pos, mapped := history_snapshot_pos(a, target.byte)
  if !mapped {continue}
  rect, at_ok := history_caret(a, pos)
  if !at_ok {return false}
  if rect.y + rect.height <= pane.y || rect.y >= pane.y + pane.h {continue}
  label: [64]u8
  n := hp.label_write(label[:], hp.session_suffix(&h.session, uint(i)))
  value := string(label[:n])
  metrics, merr := text.font_measure(&a.history_layout.font, value)
  if merr != .None {return false}
  badge := gm.Rect{rect.x, rect.y, metrics.advance + 2 * HISTORY_BADGE_PAD, rect.height}
  if !sink.fill(sink.user, badge, clip, HISTORY_BADGE) {return false}
  x := rect.x + HISTORY_BADGE_PAD
  for len(value) > 0 {
   width := hp.label_run(value)
   run := value[:width]
   if !sink.text(sink.user, run, x, rect.y, rect.height, a.history_layout.font_size, clip, HISTORY_BADGE_TEXT) {return false}
   m, err := text.font_measure(&a.history_layout.font, run)
   if err != .None {return false}
   x += m.advance
   value = value[width:]
  }
 }
 return true
}

// A dotted segment of the stroke.
@(private)
history_segment :: proc(sink: Paint_Sink, pane: Pane, clip: gm.Rect, from, to: lasso.Point) -> bool {
 dx, dy := f64(to.x - from.x), f64(to.y - from.y)
 length := math.sqrt(dx * dx + dy * dy)
 steps := clamp(int(length / 4), 0, 512)
 for i in 0 ..= steps {
  t := f64(i) / f64(max(steps, 1))
  x, y := f64(from.x) + dx * t, f64(from.y) + dy * t
  if !sink.fill(sink.user, {pane.x + x - 1, pane.y + y - 1, 2, 2}, clip, HISTORY_PICK) {return false}
 }
 return true
}
