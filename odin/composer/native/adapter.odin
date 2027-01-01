#+build darwin
package composer_native

import "../../key_rules"
import cf "../../caret_follow"
import "base:runtime"
import "core:unicode/utf8"
import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import ime "../../../vendor/gekko/ime"
import composer ".."
import document "../../document"
import stream "../../stream"
import rich_commands "../../rich_commands"
import sh "../../stream_history"
import win "../../../vendor/gekko/window"
import ui "../../../vendor/gekko/ui"

// Adapter borrows the controller, window, callback, and callback user until detach.
// It must remain at a stable address while attached.
Adapter :: struct {
 caret_follow: cf.Follow,
 controller: ^composer.Controller,
 window: ^win.Window,
 on_submitted: proc(user: rawptr, event: composer.Submitted),
 user: rawptr,
 busy: bool,
 dirty_ids: [dynamic]u64,
 dirty_all: bool,
 history_pending, history_rebuild: bool,
 history_layout: History_Layout,
 allocator: runtime.Allocator,
 native: win.Native,
 session: ime.Session,
 // A detach requested while Gekko pinned the session; `settled` finishes it.
 detach_pending: bool,
 // The key event handed to the input method, and input_events when it was.
 pending_event: rawptr,
 events_before: u64,
 // Editor origin and scroll are in view-local points, with y increasing downward.
 editor_x, editor_y, editor_scroll_y, editor_font_size: f64,
 scene: ^ui.Window,
 history_target, editor_target: ui.ID,
 scene_scale, editor_content_height: f64,
 // Equal pane layout, used while no scene is configured.
 layout_width, layout_height: f64,
 layout_revision: u64,
 layout_empty: bool,
 pointer_receipts, scroll_receipts, key_receipts, text_receipts: u64,
 // Counts every text-input callback so a key that produced none can be recognised.
 input_events: u64,
 render: Render,
 // Embedded panes (embedded.odin) share a host's window. The origin places the
 // equal panes in that window.
 embedded: bool,
 origin_x, origin_y: f64,
 // Selection, holds and follow of the history (history_input.odin).
 using history: sh.State,
 history_cuts: [dynamic]sh.Cut,
 history_hop: History_Hop,
 history_lasso: History_Lasso,
 history_goal: History_Goal,
 history_vim: History_Vim,
 // Windowed panes only: the host's clipboard for Command-C. nil refuses the chord.
 clip_user: rawptr,
 clip_write: proc(user: rawptr, value: string) -> bool,
}

// Install Gekko's text client on the window view class before registration.
install_text_client :: proc(cls: NS.Class) -> bool {
 return ime.install_routed(cls) == .None
}

@(private)
route := ime.Route {
 permit = route_permit,
 deliver = route_deliver,
 key = route_text_key,
 equivalent = route_equivalent,
 snapshot = route_snapshot,
 settled = route_settled,
}

// Bind only after both the IME slot and the native responder are acquired.
attach :: proc(a: ^Adapter, controller: ^composer.Controller, w: ^win.Window, native: win.Native, on_submitted: proc(user: rawptr, event: composer.Submitted), user: rawptr, allocator := context.allocator) -> bool {
 if a == nil || controller == nil || w == nil || native.window == nil || native.view == nil || a.controller != nil || a.busy {return false}
 a.busy = true
 defer a.busy = false
 if ime.session_init(&a.session, "", 0, 0, {caret = route_caret, hit = route_hit}, a, allocator) != .None {return false}
 if ime.session_set_route(&a.session, route) != .None || ime.attach(rawptr(native.view), &a.session) != .None {
  ime.session_destroy(&a.session)
  return false
 }
 if !acquire_responder(native) {
  ime.detach(rawptr(native.view))
  ime.session_destroy(&a.session)
  return false
 }
 a.controller = controller
 a.window = w
 a.native = native
 a.on_submitted = on_submitted
 a.user = user
 a.allocator = allocator
 a.dirty_ids = make([dynamic]u64, allocator)
 a.history_cuts = make([dynamic]sh.Cut, allocator)
 history_layout_init(&a.history_layout, allocator)
 a.dirty_all, a.follow = true, true
 if a.editor_font_size <= 0 {a.editor_font_size = DEFAULT_FONT_SIZE}
 // Metrics not yet published arrive through the resize hook or the first frame.
 if metrics, ok := win.current_metrics(w); ok {apply_layout(a, metrics)}
 // The first frame must consume any history already present in the controller.
 repaint(a)
 return true
}

// AppKit must accept the request and name exactly this view.
@(private)
acquire_responder :: proc(native: win.Native) -> bool {
 return win.focus_content(native)
}

// The composer's focus request: forwards focus to the attached editor view.
set_focus :: proc(a: ^Adapter, focused: bool) -> bool {
 if a == nil || a.controller == nil || a.busy {return false}
 a.busy = true
 defer a.busy = false
 granted := false
 if focused {
  granted = acquire_responder(a.native)
 }
 // A refused grant is not a blur: the preedit stays.
 if focused {composer.controller_set_focus(a.controller, granted)} else if !blur(a) {return false}
 repaint(a)
 return !focused || granted
}

// A detach requested inside a text callback returns false and finishes when that
// callback has unwound, leaving the adapter zeroed (controller == nil). One asked
// for while busy or inside a query returns false and records nothing: call again.
detach :: proc(a: ^Adapter) -> bool {
 if a == nil || a.controller == nil {return false}
 if a.session.pins != 0 {a.detach_pending = true; return false}
 if a.busy || a.session.busy != 0 {return false}
 a.busy = true
 if !commit_mark(a) {a.busy = false; return false}
 view := rawptr(a.native.view)
 if ime.detach(view) != .None {a.busy = false; return false}
 composer.controller_cancel_preedit(a.controller)
 composer.controller_set_focus(a.controller, false)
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
blur :: proc(a: ^Adapter) -> bool {
 if !commit_mark(a) {return false}
 history_cancel(a)
 history_vim_blur(a)
 composer.controller_set_focus(a.controller, false)
 return true
}

// Gekko reads session.last after the delivery to learn that the document refused the text.
@(private)
deliver_outcome :: proc(a: ^Adapter, outcome: Edit_Outcome) -> bool {
 if outcome != .Applied && a.session.last == .None {a.session.last = .Rejected if outcome == .Refused else .Allocation}
 return outcome == .Applied
}

// The composer's document lives outside the Gekko session.
@(private)
report_mark_end :: proc(a: ^Adapter) {
 ime.composition_ended(&a.session)
}

@(private)
commit_mark :: proc(a: ^Adapter) -> bool {
 if !composer.controller_marked(a.controller) {return true}
 ok, err := composer.controller_commit_preedit(a.controller)
 if !ok || err != .None {return false}
 report_mark_end(a)
 return true
}

@(private)
cancel_mark :: proc(a: ^Adapter) -> bool {
 if !composer.controller_marked(a.controller) {return false}
 composer.controller_cancel_preedit(a.controller)
 report_mark_end(a)
 return true
}

// Dirty tracking is conservative if allocating an ID fails.
@(private)
mark_dirty :: proc(a: ^Adapter, id: u64) {
 a.history_vim.stale = true
 a.history_pending = true
 for existing in a.dirty_ids { if existing == id { return } }
 _, err := append(&a.dirty_ids, id)
 if err != nil { a.dirty_all = true; a.history_rebuild = true }
}

@(private)
repaint :: proc(a: ^Adapter) {
 // Every mutation that changes visible content requests a draw on the main thread.
 a.render.requested += 1
 if a.window != nil { win.request_display(a.window) }
}

// Invalidate cached history after a controller mutation made outside this adapter.
// The next successful refresh rebuilds the rows before clearing the dirty flag.
history_changed :: proc(a: ^Adapter) -> bool {
 if a == nil || a.controller == nil {return false}
 a.history_vim.stale = true
 a.dirty_all = true
 a.history_pending, a.history_rebuild = true, true
 repaint(a)
 return true
}

start_stream :: proc(a: ^Adapter) -> (u64, stream.Error, bool) {
 if a == nil || a.controller == nil || a.busy { return 0, .None, false }
 a.busy = true
 defer a.busy = false
 id, err := composer.controller_start_stream(a.controller)
 if err == .None { mark_dirty(a, id); repaint(a) }
 return id, err, true
}

append_by_id :: proc(a: ^Adapter, id: u64, chunk: string) -> (bool, stream.Error, bool) {
 if a == nil || a.controller == nil || a.busy { return false, .None, false }
 a.busy = true
 defer a.busy = false
 found, err := composer.controller_append_by_id(a.controller, id, chunk)
 if found && err == .None { mark_dirty(a, id); repaint(a) }
 return found, err, true
}

finish_by_id :: proc(a: ^Adapter, id: u64) -> (bool, bool) {
 if a == nil || a.controller == nil || a.busy { return false, false }
 a.busy = true
 defer a.busy = false
 found := composer.controller_finish_by_id(a.controller, id)
 if found { mark_dirty(a, id); repaint(a) }
 return found, true
}

submit :: proc(a: ^Adapter) -> (composer.Submit_Result, composer.Edit_Error, bool) {
 if a == nil || a.controller == nil || a.busy { return .Deferred, .None, false }
 a.busy = true
 defer a.busy = false
 result, event, err := composer.controller_submit(a.controller)
 if result == .Submitted && err == .None {
  mark_dirty(a, event.id)
  if a.embedded {a.editor_scroll_y = 0}
  if a.on_submitted != nil { a.on_submitted(a.user, event) }
  repaint(a)
 }
 return result, err, true
}

snapshot :: proc(a: ^Adapter, dst: ^composer.History_Snapshot, allocator := context.allocator) -> (stream.Error, bool) {
 if a == nil || a.controller == nil || dst == nil { return .None, false }
 return composer.controller_snapshot(a.controller, dst, allocator), true
}

// A renderer borrows this list until the next adapter mutation. A full refresh
// supersedes individual IDs when dirty tracking could not allocate.
dirty_entries :: proc(a: ^Adapter) -> ([]u64, bool) {
 if a == nil { return nil, false }
 return a.dirty_ids[:], a.dirty_all
}

// Clear only after the renderer has successfully consumed the dirty entries.
clear_dirty :: proc(a: ^Adapter) -> bool {
 if a == nil || a.busy { return false }
 // The history has not seen these yet; it then looks at every entry.
 if a.history_pending {a.history_rebuild = true}
 clear(&a.dirty_ids)
 a.dirty_all = false
 return true
}

@(private)
native_focused :: proc(a: ^Adapter) -> bool {
 // An embedded pane has no responder of its own. The host decides native focus.
 if a != nil && a.embedded {return a.controller != nil && composer.controller_focused(a.controller)}
 return a != nil && a.controller != nil && a.native.window != nil && a.native.view != nil &&
  composer.controller_focused(a.controller) &&
  intrinsics.objc_send(rawptr, a.native.window, "firstResponder") == rawptr(a.native.view)
}

// AppKit modifier masks and macOS virtual key codes.
@(private) COMMAND_MASK :: u64(1 << 20)
@(private) CONTROL_MASK :: u64(1 << 18)
@(private) OPTION_MASK :: u64(1 << 19)
@(private) SHIFT_MASK :: u64(1 << 17)

@(private)
native_shortcut :: proc(a: ^Adapter, event: rawptr) -> bool {
 if a == nil || a.busy || event == nil || !native_focused(a) {return false}
 ev := (^AK.Event)(event)
 flags := transmute(u64)ev->modifierFlags()
 code := u16(ev->keyCode())
 if flags & COMMAND_MASK == 0 {return false}
 if code == win.KEY_RETURN || code == win.KEY_KEYPAD_ENTER {history_leave(a); _, _, _ = submit(a); return true}
 letter, _ := key_rules.command_character(event)
 if letter == 'c' || letter == 'a' || letter == 'j' {
  return history_shortcut(a, letter) || composer.controller_marked(a.controller)
 }
 if letter == 'z' {
  if composer.controller_marked(a.controller) {
   at := a.controller.mark_from
   _ = cancel_mark(a)
   if flags & SHIFT_MASK == 0 {
    composer.controller_set_selection(a.controller, document.selection_cursor(at))
   }
   repaint(a)
   return true
  }
  history_leave(a)
  if flags & SHIFT_MASK != 0 {_, _ = composer.controller_redo(a.controller)} else {_, _ = composer.controller_undo(a.controller)}
  repaint(a)
  return true
 }
 return false
}
// Command chords of the history of a windowed pane. Nothing is taken during a
// composition, and Command-C and Command-A only while the history owns the keys.
@(private)
history_shortcut :: proc(a: ^Adapter, letter: rune) -> bool {
 if a.embedded || a.history_layout.chunks == nil || composer.controller_marked(a.controller) {return false}
 switch letter {
 case 'j':
  return history_hop_start(a)
 case 'a':
  return a.history.active && history_key(a, .Select_All, false)
 case 'c':
  if !history_can_copy(a) || a.clip_write == nil {return false}
  _, _ = history_copy(a, a.clip_user, a.clip_write)
  return true
 }
 return false
}

// ---- route ----------------------------------------------------------------------------

@(private)
route_adapter :: proc "contextless" (user: rawptr) -> ^Adapter {
 return (^Adapter)(user)
}

@(private)
route_permit :: proc(user: rawptr, kind: ime.Message_Kind) -> bool {
 a := route_adapter(user)
 if a.detach_pending {return false}
 #partial switch kind {
 case .Insert, .Mark, .Unmark, .Cancel:
  a.input_events += 1
 }
 return true
}

@(private)
route_deliver :: proc(user: rawptr, m: ime.Message) -> ime.Delivery {
 a := route_adapter(user)
 if a.busy || !native_focused(a) {return .Refused}
 #partial switch m.kind {
 case .Insert:
  a.text_receipts += 1
  if history_hop_text(a, m.text) || history_vim_key(a, 0, m.text, false, false, false) {return .Handled}
  outcome: Edit_Outcome
  if c := key_rules.control_text(m.text); composer.controller_marked(a.controller) && c != .Text {
   outcome = embedded_control(a, c)
  } else {
   outcome = embedded_insert(a, m.text, m.replacement)
  }
  if deliver_outcome(a, outcome) {history_leave(a)}
 case .Mark:
  if deliver_outcome(a, embedded_mark(a, m.text, m.selected, m.replacement)) {history_leave(a)}
 case .Unmark:
  marked := composer.controller_marked(a.controller)
  outcome := embedded_unmark(a)
  if marked {_ = deliver_outcome(a, outcome)}
 case .Command:
  if composer.controller_marked(a.controller) {
   name := ime.selector_name(m.selector)
   if name == "noop:" {return .Handled}
   c := key_rules.Control.Other
   if op, ok := ime.edit_command(name); ok {
    #partial switch op.op {
    case .Newline: c = .Newline
    case .Tab: c = .Tab
    case .Select_All: return .Handled
    }
   }
   _ = deliver_outcome(a, embedded_control(a, c))
  }
 case .Cancel:
  composer.controller_cancel_preedit(a.controller)
  repaint(a)
 }
 return .Handled
}

// Shortcuts and Return reach the product first; plain keys flow to the input method.
@(private)
route_text_key :: proc(user: rawptr, event: rawptr, _: ime.Key_State) -> ime.Key_Route {
 a := route_adapter(user)
 if a.detach_pending {return .Consumed}
 a.key_receipts += 1
 if key_rules.quit_key(event) {
  if a.window != nil {win.perform_close(a.window)}
  return .Consumed
 }
 if native_shortcut(a, event) || !native_focused(a) {return .Consumed}
 ev := (^AK.Event)(event)
 code := u16(ev->keyCode())
 flags := transmute(u64)ev->modifierFlags()
 if flags & COMMAND_MASK != 0 {
  if letter, ok := key_rules.command_character(event); ok && key_rules.printable(letter) {return .Consumed}
 }
 if history_route_key(a, code, flags) {return .Consumed}
 if flags & (COMMAND_MASK | CONTROL_MASK) == 0 && (history_hop_active(a) || history_vim_live(a)) {
  chars := intrinsics.objc_send(rawptr, (^NS.Object)(event), "characters")
  value, err := ime.ns_to_utf8(chars, a.allocator)
  if err == .None {
   defer delete(value, a.allocator)
   buf: [4]u8
   text := history_command_text(a, event, string(value), &buf)
   if !history_hop_text(a, text) {
    _ = history_vim_key(a, code, text, flags & SHIFT_MASK != 0, false, flags & OPTION_MASK != 0)
   }
  }
  return .Consumed
 }
 if code == win.KEY_ESCAPE {_ = cancel_mark(a); repaint(a); return .Consumed}
 // Plain Return is a newline edit. During preedit it belongs to the input method,
 // which commits the composition through insertText:/unmarkText.
 if !composer.controller_marked(a.controller) && (code == win.KEY_RETURN || code == win.KEY_KEYPAD_ENTER) && transmute(u64)ev->modifierFlags() & COMMAND_MASK == 0 {
  a.input_events += 1
  if !a.busy {
   a.text_receipts += 1
   if embedded_insert(a, "\n", ime.MISSING) == .Applied {history_leave(a)}
  }
  return .Consumed
 }
 a.pending_event, a.events_before = event, a.input_events
 return .Interpret
}

@(private)
route_equivalent :: proc(user: rawptr, event: rawptr, _: ime.Key_State) -> bool {
 a := route_adapter(user)
 return !a.detach_pending && !key_rules.quit_key(event) && native_shortcut(a, event)
}

@(private)
route_snapshot :: proc(user: rawptr) -> (ime.View, bool) {
 return embedded_snapshot(route_adapter(user))
}

// The system input context may drop an event it did not originate. A plain printable
// key that produced no input callback and no marked text is committed from the event.
@(private)
commit_dropped_key :: proc(a: ^Adapter, event: rawptr) {
 ev := (^AK.Event)(event)
 if a.input_events != a.events_before || composer.controller_marked(a.controller) || transmute(u64)ev->modifierFlags() & (CONTROL_MASK | COMMAND_MASK) != 0 {return}
 chars := intrinsics.objc_send(rawptr, (^NS.Object)(event), "characters")
 if chars == nil {return}
 text, err := ime.ns_to_utf8(chars, a.allocator)
 if err != .None {return}
 defer delete(text, a.allocator)
 if len(text) == 0 {return}
 for r in string(text) {
  if r < 0x20 || r == 0x7f || (r >= 0xF700 && r <= 0xF8FF) {return}
 }
 a.input_events += 1
 if a.busy || !native_focused(a) {return}
 a.text_receipts += 1
 if history_hop_text(a, string(text)) || history_vim_key(a, 0, string(text), false, false, false) {return}
 if embedded_insert(a, string(text), ime.MISSING) == .Applied {history_leave(a)}
}

// The last use of the adapter in a callback: a deferred detach zeroes it.
@(private)
route_settled :: proc(user: rawptr) {
 a := route_adapter(user)
 event := a.pending_event
 a.pending_event = nil
 if a.detach_pending {
  if !detach(a) {a.detach_pending = false}
  return
 }
 if event != nil {commit_dropped_key(a, event)}
}

// ---- query hooks ----------------------------------------------------------------------

@(private)
route_caret :: proc(user: rawptr, v: ime.View, lo, hi: int) -> (rect: ime.Rect, actual_hi: int, ok: bool) {
 a := route_adapter(user)
 if a.busy || !native_focused(a) {return {}, 0, false}
 want := ime.bytes_to_range(v.text, lo, hi) or_return
 draft, offset, cok := draft_caret_rect(a, want.location)
 // Past the shaped prefix the caret sits at its clipped end, which may lie before the request.
 if cok && rich_commands.utf16_to_byte(v.text, offset) < uint(lo) {return {}, 0, false}
 visible := cok
 if cf.inside_mark(v, lo, hi) {
  if cok {
   draft, cok = clip_mark_caret(a, draft)
  } else {
   draft, cok = draft_mark_rect(a, want.location)
  }
 }
 if !cok {return {}, 0, false}
 screen := ime.view_to_screen(rawptr(a.native.view), {draft.x, draft.y, draft.width, draft.height}) or_return
 if !visible {return screen, hi, true}
 _, width := utf8.decode_rune_in_string(v.text[lo:])
 return screen, min(hi, lo + width), true
}

@(private)
route_hit :: proc(user: rawptr, v: ime.View, p: ime.Point) -> (offset: int, ok: bool) {
 a := route_adapter(user)
 if a.busy || !native_focused(a) {return 0, false}
 local := ime.screen_to_view(rawptr(a.native.view), p) or_return
 hit := draft_hit_test(a, local.x, local.y) or_return
 return int(hit.byte_offset), true
}

// Route named keys before taking printable characters from the event.
@(private)
history_route_key :: proc(a: ^Adapter, code: u16, flags: u64) -> bool {
 if a.embedded || a.history_layout.chunks == nil || composer.controller_marked(a.controller) {return false}
 if history_hop_active(a) {
  if code == win.KEY_ESCAPE {_ = history_escape(a); return true}
  return false // the label key is read from the event below
 }
 if !a.history.active {return code == win.KEY_ESCAPE && history_escape(a)}
 if flags & (COMMAND_MASK | CONTROL_MASK) != 0 {
  if flags & COMMAND_MASK == 0 && code == win.KEY_LEFT_BRACKET {
   return history_vim_key(a, code, "[", false, true, false)
  }
  history_leave(a)
  return false
 }
 if code == win.KEY_ESCAPE && history_escape_overlay(a) {return true}
 key: History_Key
 switch code {
 case win.KEY_LEFT: key = .Left
 case win.KEY_RIGHT: key = .Right
 case win.KEY_UP: key = .Up
 case win.KEY_DOWN: key = .Down
 case win.KEY_HOME: key = .Home
 case win.KEY_END: key = .End
 case win.KEY_ESCAPE, win.KEY_RETURN, win.KEY_KEYPAD_ENTER, win.KEY_DELETE:
  return history_vim_key(a, code, "", flags & SHIFT_MASK != 0, false, flags & OPTION_MASK != 0)
 case: return false
 }
 _ = history_key(a, key, flags & SHIFT_MASK != 0)
 return true
}
