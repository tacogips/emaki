#+build darwin
package composer_native

// Native renderer. It records Gekko draw commands only: panes are quads, history and
// code text are Gekko text sprites, rich text goes through rich_layout and rich_paint,
// and code selection and caret rectangles come from editor_scene. No shader or direct
// Metal calls live here. A frame is aborted unless Gekko committed it and its painter
// pins are retired only after the GPU completion handler reported a terminal status.

import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import composer ".."
import editor "../../editor"
import editor_scene "../../editor_scene"
import heightmap "../../heightmap"
import rich "../../rich"
import rich_commands "../../rich_commands"
import rl "../../rich_layout"
import rp "../../rich_paint"
import typography "../../typography"
import gm "../../../vendor/gekko/gpu"
import text "../../../vendor/gekko/text"
import ui "../../../vendor/gekko/ui"
import win "../../../vendor/gekko/window"

SLOT_COUNT :: 3
PANE_PAD :: 6.0
DEFAULT_FONT_SIZE :: 14.0

HISTORY_BACKGROUND_RGBA :: [4]f32{0.97, 0.97, 0.98, 1}
HISTORY_BACKGROUND :: gm.Clear_Color{0.97, 0.97, 0.98, 1}
HISTORY_FOREGROUND :: [4]f32{0.10, 0.10, 0.12, 1}
EDITOR_BACKGROUND :: [4]f32{1, 1, 1, 1}
EDITOR_FOREGROUND :: [4]f32{0, 0, 0, 1}

Slot_Phase :: enum u8 {Free, Encoded, Committed}

GPU_NONE :: u32(0)
GPU_OK :: u32(1)
GPU_ERR :: u32(2)

// One submitted frame. phase is main-thread state; gpu and pending are written by
// the completion handler. Sprites stay alive until the GPU has finished the frame.
Slot :: struct {
 phase: Slot_Phase,
 gpu: u32,
 pending: ^gm.Command,
 block: ^NS.Block,
 frame: rp.Frame_Handle,
 has_frame: bool,
 token: rp.Token,
 has_token: bool,
 sequence: u32,
 sprites: [dynamic]^text.Sprite,
}

Render :: struct {
 renderer: ^gm.Renderer,
 tp: text.Painter,
 painter: rp.Painter,
 plan: rl.Plan,
 work: rl.Workspace,
 scene_ui: ui.Window,
 code: editor_scene.Adapter,
 tp_ready, painter_ready, work_ready, ui_ready: bool,
 slots: [SLOT_COUNT]Slot,
 layout_gen: u64,
 // leaked: a pinned frame could not be released; painters must not be destroyed.
 leaked, closed, redraw: bool,
 requested, painted, aborted, retired, failed: u64,
 capture_requested: bool,
 capture_info: win.Capture_Info,
 capture_status: win.Capture_Status,
}

Pane :: struct {x, y, w, h: f64}

render_bind :: proc(a: ^Adapter, renderer: ^gm.Renderer) -> bool {
 r := &a.render
 if renderer == nil || !gm.ready(renderer) {return false}
 if a.editor_font_size <= 0 {a.editor_font_size = DEFAULT_FONT_SIZE}
 if text.painter_init(&r.tp, renderer, a.allocator) != .None {return false}
 r.tp_ready = true
 if rp.painter_init(&r.painter, renderer, &r.tp, a.allocator) != .None {
  render_close(a)
  return false
 }
 r.painter_ready = true
 if !ensure_workspace(a) {
  render_close(a)
  return false
 }
 ui.window_init(&r.scene_ui, a.allocator)
 r.ui_ready = true
 style := editor_scene.style_default()
 editor_scene.adapter_init(&r.code, 1, style)
 r.renderer = renderer
 return true
}

// Layout needs no GPU, so scrolling may measure Rich rows before the first frame.
@(private)
ensure_workspace :: proc(a: ^Adapter) -> bool {
 r := &a.render
 if r.work_ready {return true}
 if rl.workspace_init(&r.work, a.allocator) != .None {return false}
 r.work_ready = true
 return true
}

// Idempotent. Call after the GPU is drained (the window close hook) or from detach.
render_close :: proc(a: ^Adapter) {
 r := &a.render
 drain_slots(a)
 for i in 0 ..< SLOT_COUNT {
  s := &r.slots[i]
  if s.phase == .Encoded {abort_slot(a, s)}
  if s.phase == .Committed {r.leaked = true}
  if s.phase != .Free {slot_release(a, s)}
 }
 if r.ui_ready {ui.window_close(&r.scene_ui)}
 if r.work_ready {rl.workspace_destroy(&r.work)}
 rl.plan_destroy(&r.plan)
 if !r.leaked {
  if r.painter_ready {_ = rp.painter_destroy(&r.painter)}
  if r.tp_ready {text.painter_destroy(&r.tp)}
 }
 r.painter_ready, r.tp_ready, r.work_ready, r.ui_ready = false, false, false, false
 r.renderer = nil
 r.closed = true
}

// Ask the next draw to stage a full-frame capture through the public window API.
request_capture :: proc(a: ^Adapter) {
 if a != nil {a.render.capture_requested = true; repaint(a)}
}

capture_result :: proc(a: ^Adapter) -> (win.Capture_Info, win.Capture_Status) {
 if a == nil {return {}, .Stale}
 return a.render.capture_info, a.render.capture_status
}

@(private)
scene_pane :: proc(a: ^Adapter, id: ui.ID) -> (Pane, bool) {
 if a.scene == nil || a.scene_scale <= 0 {return {}, false}
 c: ui.Command
 found := false
 if id != ui.NO_ID {
  for cmd in ui.window_commands(a.scene) {
   if cmd.kind == .Target && cmd.id == id {c, found = cmd, true; break}
  }
 }
 if !found || !(c.rect.width > 0) || !(c.rect.height > 0) {return {}, false}
 s := a.scene_scale
 return {f64(c.rect.left) / s, f64(c.rect.top) / s, f64(c.rect.width) / s, f64(c.rect.height) / s}, true
}

// Publish pane geometry used by IME queries and scrolling.
@(private)
sync_panes :: proc(a: ^Adapter) -> (history, editor_pane: Pane, ok: bool) {
 h, e: Pane
 if a.scene == nil {
  equal: bool
  h, e, equal = equal_panes(a.layout_width, a.layout_height)
  if equal {
   h.x, h.y = h.x + a.origin_x, h.y + a.origin_y
   e.x, e.y = e.x + a.origin_x, e.y + a.origin_y
  }
  a.layout_empty = !equal
  if !equal {
   // Empty panes keep no hit target or viewport from the previous size.
   a.history_target, a.editor_target = ui.NO_ID, ui.NO_ID
   history_set_pane_metrics(&a.history_layout, 0, 0, 0)
   return {}, {}, false
  }
  a.history_target, a.editor_target = EQUAL_HISTORY_TARGET, EQUAL_EDITOR_TARGET
 } else {
  hok, eok: bool
  h, hok = scene_pane(a, a.history_target)
  e, eok = scene_pane(a, a.editor_target)
  if !hok || !eok {return {}, {}, false}
 }
 a.editor_x = e.x + PANE_PAD
 a.editor_y = e.y + PANE_PAD
 history_set_pane_metrics(&a.history_layout, h.h, e.h, h.w)
 return h, e, true
}

@(private)
slot_complete :: proc "c" (user: rawptr, cmd: ^gm.Command) {
 context = runtime.default_context()
 s := (^Slot)(user)
 if cmd == nil {return}
 _, claimed := intrinsics.atomic_compare_exchange_strong_explicit(&s.pending, cmd, nil, .Acq_Rel, .Acquire)
 if !claimed {return}
 ok := gm.completed(cmd)
 intrinsics.atomic_store_explicit(&s.gpu, GPU_OK if ok else GPU_ERR, .Release)
}

@(private)
slot_release :: proc(a: ^Adapter, s: ^Slot) {
 if s.block != nil {s.block->release()}
 for sp in s.sprites {
  text.sprite_destroy(sp)
  free(sp, a.allocator)
 }
 delete(s.sprites)
 intrinsics.atomic_store_explicit(&s.pending, nil, .Release)
 s^ = {}
}

// The command buffer will never execute: discard the open painter frame.
@(private)
abort_slot :: proc(a: ^Adapter, s: ^Slot) {
 if s.has_frame {
  if rp.abort(&a.render.painter, s.frame) != .None {a.render.leaked = true}
  s.has_frame = false
 }
 a.render.aborted += 1
}

// Retire completed frames. Only a terminal GPU status releases pins and sprites.
@(private)
drain_slots :: proc(a: ^Adapter) {
 r := &a.render
 for i in 0 ..< SLOT_COUNT {
  s := &r.slots[i]
  if s.phase != .Committed {continue}
  st := intrinsics.atomic_load_explicit(&s.gpu, .Acquire)
  if st == GPU_NONE {continue}
  ok := st == GPU_OK
  if s.has_frame {
   token, err := rp.submit(&r.painter, s.frame)
   if err == .None {
    s.token, s.has_token = token, true
   } else {
    if rp.abort(&r.painter, s.frame) != .None {r.leaked = true}
    ok = false
   }
   s.has_frame = false
  }
  if s.has_token {
   if rp.complete(&r.painter, s.token) != .None {r.leaked = true; ok = false}
   s.has_token = false
  }
  slot_release(a, s)
  if ok {
   r.retired += 1
  } else {
   r.failed += 1
   r.redraw = true
  }
 }
}

@(private)
route_disposition :: proc(user: rawptr, sequence: u32, committed: bool) {
 a := (^Adapter)(user)
 if a == nil || a.controller == nil {return}
 r := &a.render
 for i in 0 ..< SLOT_COUNT {
  s := &r.slots[i]
  if s.phase != .Encoded || s.sequence != sequence {continue}
  if committed {
   s.phase = .Committed
   if s.has_frame {
    token, err := rp.submit(&r.painter, s.frame)
    if err == .None {
     s.token, s.has_token, s.has_frame = token, true, false
    }
   }
  } else {
   abort_slot(a, s)
   slot_release(a, s)
   r.redraw = true
  }
 }
 drain_slots(a)
 if r.redraw && a.window != nil {
  r.redraw = false
  win.request_display(a.window)
 }
}

@(private)
route_resize :: proc(w: ^win.Window, user: rawptr, metrics: win.Metrics) {
 a := (^Adapter)(user)
 if a == nil || a.controller == nil {return}
 if !update_layout(a, metrics) {repaint(a)}
}

@(private)
route_close :: proc(w: ^win.Window, user: rawptr, native: win.Native, reason: win.Reason) {
 a := (^Adapter)(user)
 if a == nil || a.controller == nil {return}
 NS.scoped_autoreleasepool()
 render_close(a)
}

@(private)
route_draw :: proc(w: ^win.Window, user: rawptr, f: win.Frame) -> bool {
 a := (^Adapter)(user)
 if a == nil || a.controller == nil {return false}
 if a.busy {return win.defer_frame(w)}
 NS.scoped_autoreleasepool()
 return draw_frame(a, w, f)
}

@(private)
Paint_Row_Context :: struct {
 a: ^Adapter,
 slot: ^Slot,
 pane: Pane,
 draws: ^[dynamic]text.Draw,
 scale: [2]f64,
 ok: bool,
}

@(private)
make_sprite :: proc(a: ^Adapter, s: ^Slot, line: ^text.Line, rgba: [4]f32, scale: [2]f64) -> (^text.Sprite, bool) {
 bm: text.Bitmap
 if text.rasterize(&bm, line, rgba, scale, a.allocator) != .None {return nil, false}
 defer text.bitmap_destroy(&bm)
 sp, merr := new(text.Sprite, a.allocator)
 if merr != nil {return nil, false}
 if text.upload(sp, &a.render.tp, &bm) != .None {
  free(sp, a.allocator)
  return nil, false
 }
 if _, aerr := append(&s.sprites, sp); aerr != nil {
  text.sprite_destroy(sp)
  free(sp, a.allocator)
  return nil, false
 }
 return sp, true
}

@(private)
paint_history_row :: proc(user: rawptr, v: Row_View) -> bool {
 c := (^Paint_Row_Context)(user)
 // The snapped pane may end a fraction above the logical history viewport.
 bottom := min(v.clip_bottom, c.pane.h)
 if v.row.to == v.row.from || bottom <= v.clip_top {return true}
 shape, err := history_row_shape(&c.a.history_layout, v.line, v.row)
 if err != .None {c.ok = false; return false}
 if shape.ct_line == nil {return true}
 sp, ok := make_sprite(c.a, c.slot, shape, HISTORY_FOREGROUND, c.scale)
 if !ok {c.ok = false; return false}
 m := text.line_metrics(shape)
 base := text.baseline_y(m, c.pane.y + v.y, v.height)
 clip := gm.Rect{c.pane.x, c.pane.y + v.clip_top, c.pane.w, bottom - v.clip_top}
 _, aerr := append(c.draws, text.Draw{sprite = sp, baseline = {c.pane.x + PANE_PAD, base}, clip = clip})
 if aerr != nil {c.ok = false; return false}
 return true
}

// The sink of the history's shading and labels in a windowed pane: fills become
// quads and labels become text draws.
@(private)
Sink_Target :: struct {
 a: ^Adapter,
 slot: ^Slot,
 quads: ^[dynamic]gm.Quad,
 draws: ^[dynamic]text.Draw,
 scale: [2]f64,
}

@(private)
sink_quad :: proc(user: rawptr, rect, clip: gm.Rect, rgba: [4]f32) -> bool {
 t := (^Sink_Target)(user)
 _, err := append(t.quads, gm.Quad{bounds = rect, clip = clip, rgba = rgba})
 return err == nil
}

@(private)
sink_label :: proc(user: rawptr, value: string, x, top, height, size: f64, clip: gm.Rect, rgba: [4]f32) -> bool {
 t := (^Sink_Target)(user)
 if t.draws == nil {return false}
 line: text.Line
 if text.line_init(&line, value, "", size, t.a.allocator) != .None {return false}
 defer text.line_destroy(&line)
 if line.ct_line == nil {return true}
 sp, ok := make_sprite(t.a, t.slot, &line, rgba, t.scale)
 if !ok {return false}
 base := text.baseline_y(text.line_metrics(&line), top, height)
 _, err := append(t.draws, text.Draw{sprite = sp, baseline = {x, base}, clip = clip})
 return err == nil
}

// Shape and rasterize the visible draft lines. Row geometry is the engine heightmap's
// so it agrees with the editor_scene selection and caret rectangles.
@(private)
paint_code_text :: proc(a: ^Adapter, s: ^Slot, eng: ^editor.Engine, pane: Pane, scale: [2]f64, draws: ^[dynamic]text.Draw) -> bool {
 value := composer.controller_preview(a.controller)
 row_h := f64(heightmap.text_height(editor.engine_heightmap(eng), 0))
 if !(row_h > 0) {return false}
 inner := Pane{a.editor_x, a.editor_y, pane.w - 2 * PANE_PAD, pane.h - 2 * PANE_PAD}
 if !(inner.w > 0) || !(inner.h > 0) {return true}
 clip := gm.Rect{inner.x, inner.y, inner.w, inner.h}
 start, row := 0, 0
 for {
  end := start
  for end < len(value) && value[end] != '\n' && value[end] != '\r' {end += 1}
  top := f64(row) * row_h - a.editor_scroll_y
  if top >= inner.h {break}
  if top + row_h > 0 && end > start {
   line: text.Line
   if text.line_init(&line, value[start:end], "", a.editor_font_size, a.allocator) != .None {return false}
   sp, ok := make_sprite(a, s, &line, EDITOR_FOREGROUND, scale)
   m := text.line_metrics(&line)
   text.line_destroy(&line)
   if !ok {return false}
   base := text.baseline_y(m, inner.y + top, row_h)
   if _, aerr := append(draws, text.Draw{sprite = sp, baseline = {inner.x, base}, clip = clip}); aerr != nil {return false}
  }
  if end == len(value) {break}
  start = end + 1
  if value[end] == '\r' && start < len(value) && value[start] == '\n' {start += 1}
  row += 1
 }
 return true
}

@(private)
code_measure :: proc(user: rawptr, row: uint, value: string, offset: uint) -> (f32, bool) {
 a := (^Adapter)(user)
 line: text.Line
 if offset > uint(len(value)) {return 0, false}
 shown := shaped_prefix(value, line_limit(a))
 if text.line_init(&line, shown, "", a.editor_font_size, a.allocator) != .None {return 0, false}
 defer text.line_destroy(&line)
 caret, err := text.caret_at(&line, min(int(offset), len(shown)))
 if err != .None {return 0, false}
 return f32(caret.x), true
}

// Build selection and caret rectangles with editor_scene into a private ui window.
@(private)
build_code_decorations :: proc(a: ^Adapter, eng: ^editor.Engine, pane: Pane, quads: ^[dynamic]gm.Quad) -> bool {
 r := &a.render
 c := a.controller
 focused := native_focused(a)
 marked := composer.controller_marked(c)
 inner_w, inner_h := f32(pane.w - 2 * PANE_PAD), f32(pane.h - 2 * PANE_PAD)
 if !(inner_w > 0) || !(inner_h > 0) {return true}
 editor.engine_set_viewport_height(eng, inner_h)
 editor.engine_scroll_by(eng, f32(a.editor_scroll_y) - editor.engine_scroll_top(eng))
 r.code.focused = focused
 r.code.caret_visible = focused && !marked
 r.code.redraw = true
 shaper := editor_scene.Shaper{user = a, measure = code_measure}
 area := ui.Rect{0, 0, inner_w, inner_h}
 if editor_scene.adapter_build(&r.code, eng, &r.scene_ui, area, area, shaper) != .None {return false}
 if editor_scene.adapter_commit(&r.code, eng, shaper, &r.scene_ui) != .None {return false}
 clip := gm.Rect{a.editor_x, a.editor_y, f64(inner_w), f64(inner_h)}
 if !marked {
  for cmd in ui.window_commands(&r.scene_ui) {
   if cmd.kind != .Decoration || cmd.shape != .Rectangle {continue}
   q := gm.Quad{
    bounds = {a.editor_x + f64(cmd.rect.left), a.editor_y + f64(cmd.rect.top), f64(cmd.rect.width), f64(cmd.rect.height)},
    clip = clip,
    rgba = cmd.color,
   }
   if _, err := append(quads, q); err != nil {return false}
  }
 } else if focused {
  // The engine document excludes preedit text; mark the preedit head from the preview.
  s := composer.controller_preedit_selection(c)
  value := composer.controller_preview(c)
  rect, _, ok := draft_caret_rect(a, rich_commands.byte_to_utf16(value, s.head))
  if ok {
   q := gm.Quad{bounds = {rect.x, rect.y, rect.width, rect.height}, clip = clip, rgba = EDITOR_FOREGROUND}
   if _, err := append(quads, q); err != nil {return false}
  }
 }
 return true
}

// Segments are keyed by (line, segment bytes) in increasing order; sized segments are
// justified blocks or segments overlapped by a font-size span. The caller owns the array and
// deletes it: its capacity is one entry per row, so a slice of it would not release it whole.
@(private)
derive_classes :: proc(a: ^Adapter, o: ^rich_commands.Rich_Commands, v: rl.View) -> ([dynamic]rp.Segment_Class, bool) {
 spans := rich.spans(&o.store)
 out, merr := make([dynamic]rp.Segment_Class, 0, len(v.rows), a.allocator)
 if merr != nil {return nil, false}
 for row in v.rows {
  if row.block.present {continue}
  n := len(out)
  if n > 0 && out[n - 1].line == row.visual.line && out[n - 1].bytes == row.segment {continue}
  sized := rich.block(&o.store, row.visual.line).align == .Justify
  if !sized {
   for sp in spans {
    if sp.font_size.present && sp.from < sp.to && max(sp.from, row.segment.from) < min(sp.to, row.segment.to) {
     sized = true
     break
    }
   }
  }
  if _, aerr := append(&out, rp.Segment_Class{line = row.visual.line, bytes = row.segment, sized = sized}); aerr != nil {
   delete(out)
   return nil, false
  }
 }
 return out, true
}

// lifetime: painter is the adapter's painter, borrowed only for the call that passes this value.
@(private)
Panel_Target :: struct {
 painter: ^rp.Painter,
 frame: rp.Frame_Handle,
}

@(private)
prepare_on_painter :: proc(target: Panel_Target, view: rl.View, params: ^rp.Panel_Params) -> (rp.Panel_Handle, rp.Error) {
 return rp.prepare_panel(target.painter, target.frame, view, params)
}

// Classifies the view and prepares the editor panel from it. The class buffer lives only for
// this call: prepare copies everything it keeps.
// lifetime: a, o and view are borrowed for the call. The class buffer is owned and deleted here and
// only lent to prepare. target belongs to the caller and is not kept.
@(private)
prepare_rich_panel :: proc(
 a: ^Adapter, o: ^rich_commands.Rich_Commands, view: rl.View, pane: Pane,
 target: $T, prepare: proc(target: T, view: rl.View, params: ^rp.Panel_Params) -> (rp.Panel_Handle, rp.Error),
) -> (rp.Panel_Handle, bool) {
 classes, cok := derive_classes(a, o, view)
 if !cok {return {}, false}
 defer delete(classes)
 cursor := EDITOR_FOREGROUND
 if !native_focused(a) {cursor[3] = 0}
 bounds := gm.Rect{a.editor_x, a.editor_y, pane.w - 2 * PANE_PAD, pane.h - 2 * PANE_PAD}
 params := rp.Panel_Params{
  origin = {a.editor_x, a.editor_y},
  bounds = bounds,
  clip = bounds,
  composition = {0.2, 0.4, 0.9, 1},
  cursor = cursor,
  content_key = view.inputs.content_key,
  font_key = view.inputs.font_key,
  meta = rp.Paint_Meta{classes = classes[:], selection = .Native},
 }
 handle, err := prepare(target, view, &params)
 if err != .None {return {}, false}
 return handle, true
}

// Build a throwaway rich document holding the draft with the active preedit marked.
@(private)
rich_preedit_preview :: proc(a: ^Adapter, out: ^rich_commands.Rich_Commands) -> bool {
 c := a.controller
 draft := composer.controller_draft(c)
 from, to, ok := composer.controller_mark_range(c)
 if !ok {return false}
 preedit := composer.controller_preview(c)[from:to]
 if rich_commands.init(out, draft, nil, a.allocator) != .None {return false}
 sel := composer.controller_preedit_selection(c)
 rel := rich_commands.bytes_range_to_utf16(preedit, {sel.anchor - from, sel.head - from})
 target := rich_commands.bytes_range_to_utf16(draft, {c.mark_from, c.mark_to})
 applied, err := rich_commands.replace_ime(out, {true, target}, preedit, .Mark, {true, rel})
 return applied && err == .None
}

// The one document choice shared by drawing, measuring and draft queries. The
// caller owns preview and destroys it after the layout has been built.
@(private)
rich_document :: proc(a: ^Adapter, preview: ^rich_commands.Rich_Commands) -> (^rich_commands.Rich_Commands, bool) {
 if !composer.controller_marked(a.controller) {return &a.controller.riches[a.controller.rich_index], true}
 // The committed rich document does not hold the preedit; show it in a preview.
 if !rich_preedit_preview(a, preview) {return nil, false}
 return preview, true
}

// One layout of the rich draft at the current offset, with the total row height.
@(private)
layout_rich :: proc(a: ^Adapter, o: ^rich_commands.Rich_Commands, w, h: i32) -> (rl.View, f64, bool) {
 r := &a.render
 if !ensure_workspace(a) {return {}, 0, false}
 size := a.editor_font_size if a.editor_font_size > 0 else DEFAULT_FONT_SIZE
 content := rl.content(o)
 r.layout_gen += 1
 options := rl.Options{
  inputs = rl.Inputs{
   doc_version = rich_commands.revision(o),
   font_key = u64(size * 100) + 1,
   content_key = r.layout_gen,
   viewport = rl.IRect{0, 0, w, h},
   scroll_y = f32(a.editor_scroll_y),
   wrap_width = w,
   wrap = true,
   marked = content.marked,
   selection = content.selection,
  },
  font = typography.text_style(f32(size), 400),
  cursor = .Bar,
  foreground = rl.Color(EDITOR_FOREGROUND),
 }
 if rl.build_commands(&r.plan, &r.work, o, options) != .None {return {}, 0, false}
 view := rl.view(&r.plan)
 total: f64
 for height in view.heights {total += f64(height)}
 return view, total, true
}

// Lay out the rich draft for the editor pane, clamping scroll once the height is known.
@(private)
build_rich :: proc(a: ^Adapter, pane: Pane, o: ^rich_commands.Rich_Commands) -> (rl.View, bool) {
 inner_w, inner_h := pane.w - 2 * PANE_PAD, pane.h - 2 * PANE_PAD
 // Empty, NaN and unrepresentable sizes are refused before the conversion.
 if !(inner_w >= 1 && inner_w < f64(max(i32))) || !(inner_h >= 1 && inner_h < f64(max(i32))) {return {}, false}
 w, h := i32(inner_w), i32(inner_h)
 for _ in 0 ..< 2 {
  view, total, ok := layout_rich(a, o, w, h)
  if !ok {return {}, false}
  a.editor_content_height = total
  // The equal layout never takes its limit from the truncated viewport.
  limit := input_scroll_limit(total, pane.h, true) if a.scene == nil else max(0, total - f64(h))
  if a.editor_scroll_y <= limit {return view, true}
  a.editor_scroll_y = limit
 }
 return {}, false
}

@(private)
draw_frame :: proc(a: ^Adapter, w: ^win.Window, f: win.Frame) -> bool {
 r := &a.render
 if r.closed || f.renderer == nil || f.pass == nil || f.command_buffer == nil {return false}
 if r.renderer == nil && !render_bind(a, f.renderer) {return false}
 if r.renderer != f.renderer {return false}
 drain_slots(a)
 apply_layout(a, f.metrics)
 history_pane, editor_pane, panes_ok := sync_panes(a)
 target := gm.color_target(f.pass)
 if target == nil {return false}
 pixels := gm.target_size(target)
 logical := [2]f64{f.metrics.width, f.metrics.height}
 if !panes_ok || !(logical.x > 0) || !(logical.y > 0) || pixels.x <= 0 || pixels.y <= 0 {return win.defer_frame(w)}
 scale, scale_ok := text.scale_for_target(logical.x, logical.y, pixels.x, pixels.y)
 if !scale_ok {return false}

 index := -1
 for i in 0 ..< SLOT_COUNT {
  if r.slots[i].phase == .Free {index = i; break}
 }
 if index < 0 {
  // Capacity pressure: keep demand and retry from the next disposition.
  r.redraw = true
  return win.defer_frame(w)
 }
 s := &r.slots[index]
 s.sprites = make([dynamic]^text.Sprite, a.allocator)

 // A failed refresh keeps the dirty entries so a later draw retries them.
 if history_refresh(a, a.editor_font_size) != .None {
  slot_release(a, s)
  r.failed += 1
  r.redraw = true
  return win.defer_frame(w)
 }

 history_draws := make([dynamic]text.Draw, a.allocator)
 editor_draws := make([dynamic]text.Draw, a.allocator)
 quads := make([dynamic]gm.Quad, a.allocator)
 defer {
  delete(history_draws)
  delete(editor_draws)
  delete(quads)
 }
 fail :: proc(a: ^Adapter, s: ^Slot) -> bool {
  abort_slot(a, s)
  slot_release(a, s)
  a.render.failed += 1
  a.render.redraw = true
  return false
 }

 history_back, editor_back := history_pane, editor_pane
 if a.scene == nil {history_back, editor_back = raster_panes(history_pane, editor_pane, logical.y, int(pixels.y))}

 _, _ = append(&quads, gm.Quad{
  bounds = {history_back.x, history_back.y, history_back.w, history_back.h},
  clip = {history_back.x, history_back.y, history_back.w, history_back.h},
  rgba = HISTORY_BACKGROUND_RGBA,
 })
 _, _ = append(&quads, gm.Quad{
  bounds = {editor_back.x, editor_back.y, editor_back.w, editor_back.h},
  clip = {editor_back.x, editor_back.y, editor_back.w, editor_back.h},
  rgba = EDITOR_BACKGROUND,
 })
 decorations := make([dynamic]gm.Quad, a.allocator)
 defer delete(decorations)
 under := Sink_Target{a = a, slot = s, quads = &quads, scale = scale}
 if !history_paint_under(a, {user = &under, scale = scale.x, fill = sink_quad, text = sink_label}) {return fail(a, s)}
 ctx := Paint_Row_Context{a = a, slot = s, pane = history_back, draws = &history_draws, scale = scale, ok = true}
 if !history_visit(a, &ctx, paint_history_row) || !ctx.ok {return fail(a, s)}
 over_quads := make([dynamic]gm.Quad, a.allocator)
 over_draws := make([dynamic]text.Draw, a.allocator)
 defer {
  delete(over_quads)
  delete(over_draws)
 }
 over := Sink_Target{a = a, slot = s, quads = &over_quads, draws = &over_draws, scale = scale}
 if !history_paint_over(a, {user = &over, scale = scale.x, fill = sink_quad, text = sink_label}) {return fail(a, s)}

 preview: rich_commands.Rich_Commands
 defer rich_commands.destroy(&preview)
 panel: rp.Panel_Handle
 rich_mode := composer.controller_mode(a.controller) == .Rich
 // A Rich viewport that truncates to nothing is skipped; both backgrounds still draw.
 rich_panel := rich_mode && i32(editor_pane.w - 2 * PANE_PAD) > 0 && i32(editor_pane.h - 2 * PANE_PAD) > 0
 if rich_panel {
  o, chosen := rich_document(a, &preview)
  if !chosen {return fail(a, s)}
  view, ok := build_rich(a, editor_pane, o)
  if !ok {return fail(a, s)}
  frame, berr := rp.begin_frame(&r.painter, f.command_buffer, f.pass, target, logical, true, HISTORY_BACKGROUND)
  if berr != .None {return fail(a, s)}
  s.frame, s.has_frame = frame, true
  handle, ok_panel := prepare_rich_panel(a, o, view, editor_pane, Panel_Target{&r.painter, frame}, prepare_on_painter)
  if !ok_panel {return fail(a, s)}
  panel = handle
 } else if !rich_mode {
  eng := &a.controller.engines[a.controller.engine_index]
  if !paint_code_text(a, s, eng, editor_pane, scale, &editor_draws) {return fail(a, s)}
  if !build_code_decorations(a, eng, editor_pane, &decorations) {return fail(a, s)}
 }

 enc := gm.begin_clear(r.renderer, f.command_buffer, f.pass, pixels, HISTORY_BACKGROUND)
 if enc == nil {return fail(a, s)}
 gm.emit_quads(r.renderer, enc, logical, pixels, quads[:], nil)
 encoded := true
 if len(history_draws) > 0 {
  encoded = text.emit_draws(&r.tp, enc, target, logical, history_draws[:]) == .None
 }
 if encoded && rich_panel {
  encoded = rp.encode_panel(&r.painter, panel, enc) == .None
 } else if encoded && len(editor_draws) > 0 {
  encoded = text.emit_draws(&r.tp, enc, target, logical, editor_draws[:]) == .None
 }
 if encoded && len(decorations) > 0 {
  gm.restore_full(enc, pixels)
  gm.emit_quads(r.renderer, enc, logical, pixels, decorations[:], nil)
 }
 if encoded && len(over_quads) > 0 {
  gm.restore_full(enc, pixels)
  gm.emit_quads(r.renderer, enc, logical, pixels, over_quads[:], nil)
 }
 if encoded && len(over_draws) > 0 {
  encoded = text.emit_draws(&r.tp, enc, target, logical, over_draws[:]) == .None
 }
 gm.end_overlay(enc)
 if !encoded {return fail(a, s)}

 block := NS.Block_createLocalWithParam(s, slot_complete)
 if block == nil {return fail(a, s)}
 s.block = block
 s.sequence = f.sequence
 s.phase = .Encoded
 intrinsics.atomic_store_explicit(&s.gpu, GPU_NONE, .Release)
 intrinsics.atomic_store_explicit(&s.pending, f.command_buffer, .Release)
 if !gm.on_complete(f.command_buffer, block) {
  // Nothing can commit this buffer after rejection.
  s.phase = .Free
  return fail(a, s)
 }
 if r.capture_requested {
  r.capture_requested = false
  r.capture_info, r.capture_status = win.stage_frame_capture(w)
 }
 r.painted += 1
 return true
}
