#+build darwin
package composer_native

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ui "../../../vendor/gekko/ui"
import win "../../../vendor/gekko/window"
import composer ".."
import document "../../document"

// The host supplies the committed scene and its coordinate scale (pixels per
// logical point if the scene is built in pixels, otherwise 1).
configure_routing :: proc(a: ^Adapter, scene: ^ui.Window, history, editor: ui.ID, scale, editor_content_height: f64) -> bool {
 if a == nil || scene == nil || history == 0 || editor == 0 || history == editor || scale <= 0 {return false}
 a.scene = scene
 a.history_target = history
 a.editor_target = editor
 a.scene_scale = scale
 a.editor_content_height = editor_content_height
 _, _, _ = sync_panes(a)
 repaint(a)
 return true
}

// Merge these callbacks into the host's lifecycle and draw hooks. The user
// pointer passed to window.run must be the attached adapter.
routing_hooks :: proc(h: win.Hooks) -> win.Hooks {
 result := h
 result.pointer = route_pointer
 result.scroll = route_scroll
 result.key = route_key
 result.focus = route_focus
 result.draw = route_draw
 result.disposition = route_disposition
 if result.resize == nil {result.resize = route_resize}
 if result.close == nil {result.close = route_close}
 if result.close_request == nil {result.close_request = route_close_request}
 return result
}

@(private)
route_close_request :: proc(w: ^win.Window, user: rawptr, _: win.Close_Request) -> win.Close_Answer {
 a := (^Adapter)(user)
 if a == nil || a.controller == nil {return .Allow}
 return .Allow if !a.busy && commit_mark(a) else .Refuse
}

@(private)
route_pick :: proc(a: ^Adapter, x, y: f64) -> ui.ID {
 if a == nil {return 0}
 if a.scene == nil {
  history, input, ok := equal_panes(a.layout_width, a.layout_height)
  local_x, local_y := x - a.origin_x, y - a.origin_y
  if !ok || !(local_x >= 0 && local_x < history.w && local_y >= 0) {return 0}
  if local_y < input.y {return a.history_target}
  return a.editor_target if local_y < input.y + input.h else 0
 }
 if a.scene_scale <= 0 {return 0}
 return ui.window_pick(a.scene, ui.Point{f32(x * a.scene_scale), f32(y * a.scene_scale)}).id
}

@(private)
route_pointer :: proc(w: ^win.Window, user: rawptr, e: win.Pointer) {
 a := (^Adapter)(user)
 if a == nil || a.controller == nil {return}
 a.pointer_receipts += 1
 if e.kind != .Down {
  // A drag or a stroke that began in the history owns the pointer.
  if a.history.held == .Drag || a.history.held == .Lasso {
   if e.kind == .Up {_ = history_release(a, e.x, e.y)} else if e.kind == .Drag {_ = history_drag(a, e.x, e.y)}
  }
  return
 }
 if composer.controller_marked(a.controller) {
  // A press in the editor can ask the responder to return focus after a
  // refused focus request. Place the caret only after settling the mark.
  if !composer.controller_focused(a.controller) && a.editor_target != 0 &&
     route_pick(a, e.x, e.y) == a.editor_target && !set_focus(a, true) {return}
  if !commit_mark(a) {return}
  repaint(a)
 }
 if a.history_target != 0 && route_pick(a, e.x, e.y) == a.history_target {
  _ = history_press(a, e.x, e.y, .Shift in e.modifiers, .Option in e.modifiers)
  return
 }
 if target := route_pick(a, e.x, e.y); target == ui.NO_ID || target != a.editor_target {return}
 if !set_focus(a, true) {return}
 history_leave(a)
 hit, ok := draft_hit_test(a, e.x, e.y)
 if ok {
  composer.controller_set_selection(a.controller, document.selection_cursor(hit.byte_offset))
  repaint(a)
 }
}

@(private)
route_scroll :: proc(w: ^win.Window, user: rawptr, e: win.Scroll) {
 a := (^Adapter)(user)
 if a == nil || a.controller == nil {return}
 a.scroll_receipts += 1
 target := route_pick(a, e.x, e.y)
 if target == ui.NO_ID {return}
 if target == a.history_target {
  step := e.dy if e.precise else e.dy * max(0, a.editor_font_size)
  if history_wheel(a, -step) {repaint(a)}
 } else if target == a.editor_target {
  delta := e.dy
  if !e.precise {delta *= max(0, a.editor_font_size)}
  equal := a.scene == nil
  if equal {
   if content, ok := input_content_height(a, a.layout_width); ok {a.editor_content_height = content}
  }
  old := a.editor_scroll_y
  a.editor_scroll_y = clamp(old - delta, 0, input_scroll_limit(a.editor_content_height, a.history_layout.editor_height, equal))
  if old != a.editor_scroll_y {repaint(a)}
 }
}

@(private)
route_key :: proc(w: ^win.Window, user: rawptr, e: win.Key) -> bool {
 a := (^Adapter)(user)
 if a == nil || a.controller == nil {return false}
 if e.kind != .Down || e.event == nil || !native_focused(a) {return false}
 intrinsics.objc_send(nil, (^NS.Object)(a.native.view), "keyDown:", (^NS.Object)(e.event))
 return true
}

@(private)
route_focus :: proc(w: ^win.Window, user: rawptr, active: bool) {
 a := (^Adapter)(user)
 if a == nil || a.controller == nil || a.busy {return}
 if active {return}
 if w != nil && !w.native_state.focus.key && composer.controller_marked(a.controller) {
  history_cancel(a)
  history_vim_blur(a)
 } else {
  _ = blur(a)
 }
 repaint(a)
}
