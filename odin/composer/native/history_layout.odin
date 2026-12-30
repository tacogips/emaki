#+build darwin
package composer_native

// The wrapped history. odin/stream_history cuts it into bounded chunks and keeps
// the offset; this file measures and shapes the chunks that touch the pane.

import composer ".."
import sh "../../stream_history"
import text "../../../vendor/gekko/text"

// lifetime: owned by Adapter. source is borrowed and compared only.
History_Layout :: struct {
 using index: sh.Index,
 editor_height: f64,
 font: text.Font,
 font_size: f64,
 font_ready: bool,
 pane_width: f64, // the history pane, 0 before the first layout
 width: f64, // wrap width of the chunks, 0 for no wrapping
 cache: [dynamic]^Chunk_Layout, // lifetime: freed by the sweep or by destroy
 stamp: u64,
 source: ^composer.Controller,
}

history_layout_init :: proc(layout: ^History_Layout, allocator := context.allocator) {
 sh.index_init(&layout.index, allocator)
 layout.cache = make([dynamic]^Chunk_Layout, allocator)
}

history_layout_destroy :: proc(layout: ^History_Layout) {
 history_cache_clear(layout)
 delete(layout.cache)
 text.font_destroy(&layout.font)
 sh.index_destroy(&layout.index)
 layout^ = {}
}

history_content_height :: proc(layout: ^History_Layout) -> f64 {
 return layout.total
}

// Both heights and the width of the panes. It is called several times per frame
// and does nothing for unchanged values. The anchor stays.
history_set_pane_metrics :: proc(layout: ^History_Layout, history_height, editor_height: f64, width := -1.0) {
 history, editor := max(0, history_height), max(0, editor_height)
 if width >= 0 {layout.pane_width = width}
 if history == layout.history_height && editor == layout.editor_height {return}
 layout.history_height, layout.editor_height = history, editor
 layout.scroll_y = history_follow_offset(layout.scroll_y, sh.index_limit(&layout.index), false)
}

// Length of the hard line break at i: "\r\n", "\r" or "\n"; zero otherwise.
@(private)
history_break_len :: proc(content: string, i: int) -> int {
 return sh.break_len(content, i)
}

// Another controller: its history has other bytes under the same positions.
@(private)
history_forget :: proc(a: ^Adapter) {
 history_overlay_free(a)
 clear(&a.history_cuts)
 a.history.anchor, a.history.head = {}, {}
 a.history.active = false
 a.history.held = .None
 history_cache_clear(&a.history_layout)
 sh.index_clear(&a.history_layout.index)
}

// The whole prepare of the history, for both hosts: font, wrap width, chunks and
// offset. A failure keeps the dirty entries for a retry and moves nothing.
history_refresh :: proc(a: ^Adapter, size: f64) -> text.Error {
 if a == nil || a.controller == nil {return .Bad_Input}
 layout := &a.history_layout
 restyle := false
 if !layout.font_ready || layout.font_size != size {
  font: text.Font
  text.font_init(&font, "", size, layout.allocator) or_return
  sample, serr := text.font_measure(&font, "Ag")
  if serr != .None {
   text.font_destroy(&font)
   return serr
  }
  text.font_destroy(&layout.font)
  layout.font = font
  layout.font_size, layout.font_ready = size, true
  layout.row = sample.height
  restyle = true
 }
 width := max(0, layout.pane_width - 2 * PANE_PAD)
 if width != layout.width {
  layout.width = width
  restyle = true
  history_overlay_cancel(a)
 }
 if restyle {
  history_cache_clear(layout)
  sh.index_restyle(&layout.index, layout.row)
 }
 if layout.source != a.controller {
  if layout.source != nil {history_forget(a)}
  layout.source = a.controller
 }
 // A host that cleared the notifications leaves no ids to name what changed.
 dirty_all := a.dirty_all || a.history_rebuild || a.history_pending && len(a.dirty_ids) == 0
 switch sh.index_sync(&layout.index, &a.controller.history, a.dirty_ids[:], dirty_all) {
 case .None:
 case .Out_Of_Memory: return .Allocation
 case .Invalid: return .Bad_Input
 }
 layout.stamp += 1
 saved := layout.anchor
 history_anchor_break(a)
 ctx := History_Ctx{a = a}
 g := history_geometry(&ctx)
 if sh.following(a.history) {
  end, ok := sh.index_measure_end(&layout.index, g)
  if !ok {
   layout.anchor = saved
   return history_error(ctx.err) // the offset has not moved
  }
  apply_follow(a)
  if layout.scroll_y == sh.index_limit(&layout.index) {layout.anchor = end}
 } else if !sh.index_settle(&layout.index, g) {
  layout.anchor = saved
  return history_error(ctx.err)
 }
 history_sweep(layout)
 clear(&a.dirty_ids)
 a.dirty_all = false
 a.history_pending, a.history_rebuild = false, false
 return .None
}

// A CR at the top edge got its LF: the anchored empty line now starts past it.
@(private)
history_anchor_break :: proc(a: ^Adapter) {
 anchor := &a.history_layout.anchor
 if !anchor.valid {return}
 content, found := entry_content(a, anchor.pos.entry)
 b := anchor.pos.byte
 if found && b > 0 && b < len(content) && content[b - 1] == '\r' && content[b] == '\n' {anchor.pos.byte = b + 1}
}

@(private)
history_error :: proc(err: text.Error) -> text.Error {
 return err if err != .None else .Allocation
}
