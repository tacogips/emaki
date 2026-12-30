#+build darwin
package composer_native

// Pointer, keys and copy of the history. No procedure here reads or writes the
// draft, mark or selection of the input, or the input method session.

import "../../lasso"
import ui "../../../vendor/gekko/ui"
import sh "../../stream_history"
import stream "../../stream"

History_Key :: enum u8 {
 Left,
 Right,
 Up,
 Down,
 Home,
 End,
 Select_All,
}

// The history pane in window points, as last laid out.
@(private)
history_pane_rect :: proc(a: ^Adapter) -> (Pane, bool) {
 history, _, ok := sync_panes(a)
 return history, ok
}

// Every entry point starts from a current layout; without one nothing changes.
@(private)
history_ready :: proc(a: ^Adapter) -> bool {
 if a == nil || a.controller == nil || a.busy || !(a.editor_font_size > 0) {return false}
 if _, ok := history_pane_rect(a); !ok {return false}
 return history_refresh(a, a.editor_font_size) == .None
}

// Commits a new selection state once its cuts are recorded.
@(private)
history_commit :: proc(a: ^Adapter, next: sh.State) -> bool {
 lo, hi, _ := sh.selected(next)
 if sh.freeze(&a.history_cuts, &a.controller.history, lo, hi) != .None {return false}
 a.history = next
 return true
}

// True when a hold starts: the host captures the pointer. option draws a lasso
// for this stroke only.
history_press :: proc(a: ^Adapter, x, y: f64, extend: bool, option := false) -> bool {
 // An adapter without a history does no work.
 if a == nil || a.controller == nil || stream.stream_count(&a.controller.history) == 0 {return false}
 if !history_ready(a) || len(a.history_layout.chunks) == 0 {return false}
 pane, ok := history_pane_rect(a)
 if !ok || !ui.area_contains(pane, x, y) {return false}
 history_hop_end(a)
 history_vim_boundary(a)
 a.history_goal.set = false
 if a.history_lasso.on || option {return history_stroke_start(a, pane, x, y)}
 at, found := history_hit(a, x, y)
 if !found {return false}
 next := a.history
 sh.press(&next, at, extend)
 if !history_commit(a, next) {return false}
 history_pick_drop(a)
 repaint(a)
 return true
}

history_drag :: proc(a: ^Adapter, x, y: f64) -> bool {
 if a == nil || a.history.held == .None {return false}
 if a.history.held == .Lasso {return history_stroke_move(a, x, y)}
 if a.history.held != .Drag || !history_ready(a) {return false}
 pane, ok := history_pane_rect(a)
 if !ok {return false}
 // Outside the pane the point stays where it is in the content, and the view
 // follows it there.
 at, found := history_position_at(a, x - pane.x - PANE_PAD, a.history_layout.scroll_y + (y - pane.y), false)
 if !found {return false}
 next := a.history
 sh.drag(&next, at)
 if !history_commit(a, next) {return false}
 if y < pane.y || y >= pane.y + pane.h {
  ctx := History_Ctx{a = a}
  if _, shown := sh.index_reveal(&a.history_layout.index, history_geometry(&ctx), at); !shown {return false}
 }
 repaint(a)
 return true
}

history_release :: proc(a: ^Adapter, x, y: f64) -> bool {
 if a == nil || a.history.held == .None {return false}
 if a.history.held == .Lasso {return history_stroke_release(a, x, y)}
 if a.history.held != .Drag {return false}
 _ = history_drag(a, x, y)
 history_end_hold(a)
 return true
}

// Ends a hold. The view follows again only if it is at the end of what has
// arrived meanwhile.
@(private)
history_end_hold :: proc(a: ^Adapter) {
 if a.history.held == .None {return}
 _ = history_ready(a)
 sh.hold_end(&a.history, sh.index_at_end(&a.history_layout.index))
 repaint(a)
}

// Ends any hold, keeping the selection and the pick.
history_cancel :: proc(a: ^Adapter) {
 if a == nil || a.controller == nil {return}
 history_overlay_cancel(a)
 history_end_hold(a)
}

// A wheel step over the history; delta is added to the offset.
@(private)
history_wheel :: proc(a: ^Adapter, delta: f64) -> bool {
 if a == nil || a.controller == nil || !a.history_layout.font_ready && !history_ready(a) {return false}
 history_overlay_cancel(a)
 ctx := History_Ctx{a = a}
 changed, ok := sh.index_scroll(&a.history_layout.index, history_geometry(&ctx), delta)
 if !ok {return false}
 sh.scrolled(&a.history, sh.index_at_end(&a.history_layout.index))
 return changed
}

// False when the key moves nothing, for an empty history.
history_key :: proc(a: ^Adapter, key: History_Key, extend: bool) -> bool {
 if a == nil || a.history_vim.ctl.prompt_active {return false}
 if !history_ready(a) || len(a.history_layout.chunks) == 0 {return false}
 head := a.history.head
 lo, hi, chosen := sh.selected(a.history)
 goal := a.history_goal
 to := head
 ok := true
 switch key {
 case .Left:
  if !extend && chosen {to = lo} else {to, ok = history_step(a, head, false)}
 case .Right:
  if !extend && chosen {to = hi} else {to, ok = history_step(a, head, true)}
 case .Home: to, ok = history_line_edge(a, head, false)
 case .End: to, ok = history_line_edge(a, head, true)
 case .Up, .Down: to, ok = history_vertical(a, head, key == .Down, &goal)
 case .Select_All:
  return history_select_all(a)
 }
 if !ok {return false}
 next := a.history
 sh.place(&next, to, extend)
 if !history_commit(a, next) {return false}
 a.history_goal = goal if key == .Up || key == .Down else {}
 history_reveal(a, to)
 history_pick_drop(a)
 repaint(a)
 return true
}

@(private)
history_reveal :: proc(a: ^Adapter, pos: sh.Pos) {
 ctx := History_Ctx{a = a}
 if _, ok := sh.index_reveal(&a.history_layout.index, history_geometry(&ctx), pos); !ok {return}
 sh.scrolled(&a.history, sh.index_at_end(&a.history_layout.index))
}

// One visual row up or down, keeping the x of the first such step.
@(private)
history_vertical :: proc(a: ^Adapter, from: sh.Pos, down: bool, goal: ^History_Goal) -> (sh.Pos, bool) {
 at, found := history_locate(a, from)
 if !found {return from, false}
 if !goal.set {
  x, ok := history_x_of(a, at, from.byte)
  if !ok {return from, false}
  goal^ = {true, x}
 }
 height := at.item.lines[at.line].row_height
 y := at.top + height + 0.5 if down else at.top - 0.5
 ix := &a.history_layout.index
 last := len(ix.chunks) - 1
 if y < 0 {return {}, true}
 if y >= sh.index_top(ix, last) + ix.chunks[last].height {
  c := ix.chunks[last]
  return {c.entry, c.end}, true
 }
 return history_position_at(a, goal.x, y, true)
}

@(private)
history_select_all :: proc(a: ^Adapter) -> bool {
 count := int(stream.stream_count(&a.controller.history))
 if count == 0 {return false}
 content, found := entry_content(a, count - 1)
 if !found {return false}
 next := a.history
 sh.place(&next, {}, false)
 sh.place(&next, {count - 1, len(content)}, true)
 // A new selection of everything cuts the streaming entries at what they hold now.
 cuts := make([dynamic]sh.Cut, a.allocator)
 if sh.freeze(&cuts, &a.controller.history, {}, next.head) != .None {
  delete(cuts)
  return false
 }
 delete(a.history_cuts)
 a.history_cuts = cuts
 a.history = next
 a.history_goal = {}
 history_pick_drop(a)
 repaint(a)
 return true
}

// Labels, then a stroke, then a pick, then the selection. False if none was there.
history_escape :: proc(a: ^Adapter) -> bool {
 if a == nil || a.controller == nil {return false}
 if history_escape_overlay(a) {return true}
 _, _, chosen := sh.selected(a.history)
 if !chosen {return false}
 sh.collapse(&a.history)
 repaint(a)
 return true
}

@(private)
history_escape_overlay :: proc(a: ^Adapter) -> bool {
 if history_hop_active(a) {
  history_hop_end(a)
  history_end_hold(a)
  repaint(a)
  return true
 }
 if a.history_lasso.drawing {
  history_stroke_cancel(a)
  history_end_hold(a)
  repaint(a)
  return true
 }
 if a.history_lasso.done {
  history_pick_drop(a)
  repaint(a)
  return true
 }
 return false
}

// The input owns the keys again. The selection stays.
history_leave :: proc(a: ^Adapter) {
 if a == nil || a.controller == nil {return}
 if history_hop_active(a) {
  history_hop_end(a)
  history_end_hold(a)
 }
 history_vim_boundary(a)
 sh.leave(&a.history)
 a.history_goal = {}
 repaint(a)
}

// A pick, or an active nonempty selection.
history_can_copy :: proc(a: ^Adapter) -> bool {
 if a == nil || a.controller == nil {return false}
 if a.history_lasso.done && len(a.history_lasso.pick.text) > 0 {return true}
 _, _, chosen := sh.selected(a.history)
 return a.history.active && chosen
}

// A refused write keeps everything.
history_copy :: proc(a: ^Adapter, user: rawptr, write: proc(user: rawptr, value: string) -> bool) -> (copied: bool, err: sh.Error) {
 if a == nil || a.controller == nil || write == nil {return false, .None}
 if a.history_lasso.done && len(a.history_lasso.pick.text) > 0 {
  return lasso.selection_copy(&a.history_lasso.pick, user, write), .None
 }
 lo, hi, chosen := sh.selected(a.history)
 if !chosen {return false, .None}
 value, any, cerr := sh.copy_range(&a.controller.history, lo, hi, a.history_cuts[:], a.allocator)
 if cerr != .None {return false, cerr}
 if !any {return false, .None}
 defer delete(value, a.allocator)
 return write(user, value), .None
}
