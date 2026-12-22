#+build darwin
package composer_native

import "base:runtime"
import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import ObjC "core:sys/darwin/ObjectiveC"
import document "../../document"
import ime "../../../vendor/gekko/ime"
import composer ".."
import stream "../../stream"
import rich_commands "../../rich_commands"
import win "../../../vendor/gekko/window"
import ui "../../../vendor/gekko/ui"

// Adapter borrows the controller, window, callback, and callback user until detach.
// It must remain at a stable address while attached.
Adapter :: struct {
 controller: ^composer.Controller,
 window: ^win.Window,
 on_submitted: proc(user: rawptr, event: composer.Submitted),
 user: rawptr,
 busy: bool,
 dirty_ids: [dynamic]u64,
 dirty_all: bool,
 history_layout: History_Layout,
 allocator: runtime.Allocator,
 native: win.Native,
 session: ime.Session,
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
}

// Install the text input protocol on the window view before registration.
install_text_client :: proc(cls: NS.Class) -> bool {
 if ime.install(cls) != .None {return false}
 // Route keyDown: through the adapter so shortcuts and Return reach the product first;
 // plain keys still flow to the IME's own implementation.
 key_sel := ObjC.sel_registerName("keyDown:")
 previous := ObjC.class_replaceMethod(cls, key_sel, auto_cast native_key_down, "v@:@")
 if previous == nil {return false}
 ime_key_down = cast(type_of(ime_key_down))rawptr(previous)
 key_installed := ObjC.class_getInstanceMethod(cls, key_sel)
 if key_installed == nil || rawptr(ObjC.method_getImplementation(key_installed)) != rawptr(native_key_down) {return false}
 items := [?]struct{name: cstring, imp: rawptr}{
  {"insertText:replacementRange:", auto_cast native_insert},
  {"setMarkedText:selectedRange:replacementRange:", auto_cast native_mark},
  {"unmarkText", auto_cast native_unmark},
  {"selectedRange", auto_cast native_selected_range},
  {"markedRange", auto_cast native_marked_range},
  {"hasMarkedText", auto_cast native_has_mark},
  {"attributedSubstringForProposedRange:actualRange:", auto_cast native_substring},
  {"firstRectForCharacterRange:actualRange:", auto_cast native_first_rect},
  {"characterIndexForPoint:", auto_cast native_character_index},
  {"cancelOperation:", auto_cast native_cancel},
 }
 for item in items {
  sel := ObjC.sel_registerName(item.name)
  m := ObjC.class_getInstanceMethod(cls, sel)
  if m == nil {return false}
  encoding := ObjC.method_getTypeEncoding(m)
  if encoding == nil {return false}
  ObjC.class_replaceMethod(cls, sel, auto_cast item.imp, encoding)
  installed := ObjC.class_getInstanceMethod(cls, sel)
  if installed == nil || rawptr(ObjC.method_getImplementation(installed)) != item.imp {return false}
 }
 for item in ([1]struct{name, encoding: cstring, imp: rawptr}{
  {"performKeyEquivalent:", "B@:@", auto_cast native_key_equivalent},
 }) {
  sel := ObjC.sel_registerName(item.name)
  ObjC.class_replaceMethod(cls, sel, auto_cast item.imp, item.encoding)
  installed := ObjC.class_getInstanceMethod(cls, sel)
  if installed == nil || rawptr(ObjC.method_getImplementation(installed)) != item.imp {return false}
 }
 return true
}

// Bind only after both the IME slot and the native responder are acquired.
attach :: proc(a: ^Adapter, controller: ^composer.Controller, w: ^win.Window, native: win.Native, on_submitted: proc(user: rawptr, event: composer.Submitted), user: rawptr, allocator := context.allocator) -> bool {
 if a == nil || controller == nil || w == nil || native.window == nil || native.view == nil || a.controller != nil || a.busy {return false}
 a.busy = true
 defer a.busy = false
 if ime.session_init(&a.session, "", 0, 0, {}, a, allocator) != .None {return false}
 if ime.attach(rawptr(native.view), &a.session) != .None {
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
 history_layout_init(&a.history_layout, allocator)
 a.dirty_all = true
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
 return intrinsics.objc_send(bool, native.window, "makeFirstResponder:", native.view) && intrinsics.objc_send(rawptr, native.window, "firstResponder") == rawptr(native.view)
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
 composer.controller_set_focus(a.controller, granted)
 repaint(a)
 return !focused || granted
}

detach :: proc(a: ^Adapter) -> bool {
 if a == nil || a.controller == nil || a.busy {return false}
 a.busy = true
 if ime.detach(rawptr(a.native.view)) != .None {a.busy = false; return false}
 composer.controller_set_focus(a.controller, false)
 ime.session_destroy(&a.session)
 render_close(a)
 history_layout_destroy(&a.history_layout)
 delete(a.dirty_ids)
 a^ = {}
 return true
}

// Dirty tracking is conservative if allocating an ID fails.
@(private)
mark_dirty :: proc(a: ^Adapter, id: u64) {
 for existing in a.dirty_ids { if existing == id { return } }
 _, err := append(&a.dirty_ids, id)
 if err != nil { a.dirty_all = true }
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
 a.dirty_all = true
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
 clear(&a.dirty_ids)
 a.dirty_all = false
 return true
}

// Convert an AppKit range against the complete visible projection. Bounds are
// checked before conversion so overflow or a stale range cannot edit the draft.
@(private)
projection_range :: proc(value: string, r: NS._NSRange) -> (from, to: uint, ok: bool) {
 start, length := uint(r.location), uint(r.length)
 if start == ime.NOT_FOUND || length > max(uint) - start { return 0, 0, false }
 end := start + length
 if end > rich_commands.byte_to_utf16(value, uint(len(value))) { return 0, 0, false }
 from = rich_commands.utf16_to_byte(value, start)
 to = rich_commands.utf16_to_byte(value, end)
 if rich_commands.byte_to_utf16(value, from) != start || rich_commands.byte_to_utf16(value, to) != end {return 0, 0, false}
 return from, to, true
}

@(private)
native_adapter :: proc "contextless" (view: rawptr) -> ^Adapter {
 s := ime.bound_session(view)
 if s == nil {return nil}
 return (^Adapter)(s.user)
}

@(private)
native_focused :: proc(a: ^Adapter) -> bool {
 return a != nil && a.controller != nil && a.native.window != nil && a.native.view != nil &&
  composer.controller_focused(a.controller) &&
  intrinsics.objc_send(rawptr, a.native.window, "firstResponder") == rawptr(a.native.view)
}

@(private)
native_insert :: proc "c" (view: rawptr, sel: NS.SEL, value: rawptr, range: NS._NSRange) {
 context = runtime.default_context()
 a := native_adapter(view)
 if a != nil {a.input_events += 1}
 if a == nil || a.busy || !native_focused(a) {return}
 a.text_receipts += 1
 text, err := ime.ns_to_utf8(value, a.allocator)
 if err != .None {return}
 defer delete(text, a.allocator)
 c := a.controller
 from, to: uint
 if uint(range.location) == ime.NOT_FOUND {
  if composer.controller_marked(c) {
   // A marked insertion replaces the original committed range.
   ok, e := composer.controller_commit_marked_text(c, string(text))
   if ok && e == .None {repaint(a)}
   return
  }
  selection := composer.controller_selection(c)
  from, to = document.selection_from(selection), document.selection_to(selection)
 } else {
  if composer.controller_marked(c) {return}
  valid: bool
  from, to, valid = projection_range(composer.controller_preview(c), range)
  if !valid {return}
 }
 if uint(len(text)) > max(uint)-from {return}
 ok, e := composer.controller_replace(c, document.Edit{from, to, string(text)}, document.selection_cursor(from+uint(len(text))))
 if ok && e == .None {repaint(a)}
}

@(private)
native_mark :: proc "c" (view: rawptr, sel: NS.SEL, value: rawptr, selected, range: NS._NSRange) {
 context = runtime.default_context()
 a := native_adapter(view)
 if a != nil {a.input_events += 1}
 if a == nil || a.busy || !native_focused(a) {return}
 text, err := ime.ns_to_utf8(value, a.allocator)
 if err != .None {return}
 defer delete(text, a.allocator)
 lo, hi: uint
 valid := true
 if uint(selected.location) == ime.NOT_FOUND {
  lo = uint(len(text))
  hi = lo
 } else {
  lo, hi, valid = projection_range(string(text), selected)
  if !valid {return}
 }
 explicit := uint(range.location) != ime.NOT_FOUND
 from, to: uint
 if explicit {
  if composer.controller_marked(a.controller) {return}
  from, to, valid = projection_range(composer.controller_preview(a.controller), range)
  if !valid {return}
 }
 if composer.controller_set_marked(a.controller, string(text), document.Selection{anchor = lo, head = hi}, explicit, from, to) == .None {repaint(a)}
}

@(private)
native_unmark :: proc "c" (view: rawptr, sel: NS.SEL) {
 context = runtime.default_context()
 a := native_adapter(view)
 if a != nil {a.input_events += 1}
 if a == nil || a.busy || !native_focused(a) {return}
 ok, err := composer.controller_commit_preedit(a.controller)
 if ok && err == .None {repaint(a)}
}

@(private)
native_cancel :: proc "c" (view: rawptr, sel: NS.SEL, sender: rawptr) {
 context = runtime.default_context()
 a := native_adapter(view)
 if a != nil {a.input_events += 1}
 if a == nil || a.busy || !native_focused(a) {return}
 composer.controller_cancel_preedit(a.controller)
 repaint(a)
}

@(private)
native_range :: proc(c: ^composer.Controller, from, to: uint) -> NS._NSRange {
 value := composer.controller_preview(c)
 lo := rich_commands.byte_to_utf16(value, from)
 hi := rich_commands.byte_to_utf16(value, to)
 return NS._NSRange{auto_cast lo, auto_cast (hi-lo)}
}
@(private)
native_selected_range :: proc "c" (view: rawptr, sel: NS.SEL) -> NS._NSRange {
 context = runtime.default_context()
 a := native_adapter(view)
 if a == nil || a.controller == nil {return NS._NSRange{auto_cast ime.NOT_FOUND, 0}}
 s := composer.controller_preedit_selection(a.controller)
 return native_range(a.controller, document.selection_from(s), document.selection_to(s))
}
@(private)
native_marked_range :: proc "c" (view: rawptr, sel: NS.SEL) -> NS._NSRange {
 context = runtime.default_context()
 a := native_adapter(view)
 if a == nil || a.controller == nil {return NS._NSRange{auto_cast ime.NOT_FOUND, 0}}
 from, to, ok := composer.controller_mark_range(a.controller)
 if !ok {return NS._NSRange{auto_cast ime.NOT_FOUND, 0}}
 return native_range(a.controller, from, to)
}
@(private)
native_has_mark :: proc "c" (view: rawptr, sel: NS.SEL) -> bool {
 context = runtime.default_context()
 a := native_adapter(view)
 return a != nil && a.controller != nil && composer.controller_marked(a.controller)
}
@(private)
native_substring :: proc "c" (view: rawptr, sel: NS.SEL, r: NS._NSRange, actual: ^NS._NSRange) -> rawptr {
 context = runtime.default_context()
 if actual != nil {actual^ = NS._NSRange{auto_cast ime.NOT_FOUND, 0}}
 a := native_adapter(view)
 if a == nil || a.controller == nil {return nil}
 value := composer.controller_preview(a.controller)
 from, to, ok := projection_range(value, r)
 if !ok || from >= to {return nil}
 // Reject ranges that split a UTF-16 surrogate pair.
 if rich_commands.byte_to_utf16(value, from) != uint(r.location) || rich_commands.byte_to_utf16(value, to) != uint(r.location)+uint(r.length) {return nil}
 str := NS.String.alloc()->initWithBytes(raw_data(value[from:to]), NS.UInteger(to-from), NS.UTF8StringEncoding)
 if str == nil {return nil}
 result := NS.AttributedString.alloc()->initWithString(str)
 (^NS.Object)(str)->release()
 if result == nil {return nil}
 if actual != nil {actual^ = r}
 return rawptr((^NS.Object)(result)->autorelease())
}
@(private)
native_first_rect :: proc "c" (view: rawptr, sel: NS.SEL, r: NS._NSRange, actual: ^NS._NSRange) -> NS.Rect {
 context = runtime.default_context()
 if actual != nil {actual^ = NS._NSRange{auto_cast ime.NOT_FOUND, 0}}
 a := native_adapter(view)
 if a == nil || a.busy || !native_focused(a) {return {}}
 _, _, valid := projection_range(composer.controller_preview(a.controller), r)
 if !valid {return {}}
 rect, offset, ok := draft_caret_rect(a, uint(r.location))
 if !ok {return {}}
 bounds := intrinsics.objc_send(NS.Rect, (^NS.Object)(a.native.view), "bounds")
 local := NS.Rect{origin = {NS.Float(f64(bounds.origin.x) + rect.x), NS.Float(f64(bounds.origin.y) + f64(bounds.size.height) - rect.y - rect.height)}, size = {NS.Float(rect.width), NS.Float(rect.height)}}
 window_rect := intrinsics.objc_send(NS.Rect, (^NS.Object)(a.native.view), "convertRect:toView:", local, (^NS.Object)(nil))
 screen := intrinsics.objc_send(NS.Rect, (^NS.Object)(a.native.window), "convertRectToScreen:", window_rect)
 if actual != nil {actual^ = NS._NSRange{auto_cast offset, 0}}
 return screen
}

@(private)
native_character_index :: proc "c" (view: rawptr, sel: NS.SEL, point: NS.Point) -> NS.UInteger {
 context = runtime.default_context()
 a := native_adapter(view)
 if a == nil || a.busy || !native_focused(a) {return NS.UInteger(ime.NOT_FOUND)}
 screen := NS.Rect{origin = point, size = {0, 0}}
 window_rect := intrinsics.objc_send(NS.Rect, (^NS.Object)(a.native.window), "convertRectFromScreen:", screen)
 local := intrinsics.objc_send(NS.Rect, (^NS.Object)(a.native.view), "convertRect:fromView:", window_rect, (^NS.Object)(nil))
 bounds := intrinsics.objc_send(NS.Rect, (^NS.Object)(a.native.view), "bounds")
 hit, ok := draft_hit_test(a, f64(local.origin.x - bounds.origin.x), f64(bounds.size.height - (local.origin.y - bounds.origin.y)))
 if !ok {return NS.UInteger(ime.NOT_FOUND)}
 return NS.UInteger(hit.utf16_offset)
}

// AppKit modifier masks and macOS virtual key codes.
@(private) COMMAND_MASK :: u64(1 << 20)
@(private) CONTROL_MASK :: u64(1 << 18)
@(private) SHIFT_MASK :: u64(1 << 17)
@(private) KEY_RETURN :: 36
@(private) KEY_ENTER :: 76
@(private) KEY_Z :: 6
@(private) KEY_ESCAPE :: 53

@(private)
native_shortcut :: proc(a: ^Adapter, event: rawptr) -> bool {
 if a == nil || a.busy || event == nil || !native_focused(a) {return false}
 ev := (^AK.Event)(event)
 flags := transmute(u64)ev->modifierFlags()
 code := u16(ev->keyCode())
 if flags & COMMAND_MASK == 0 {return false}
 if code == KEY_RETURN || code == KEY_ENTER {_, _, _ = submit(a); return true}
 if code == KEY_Z {
  if flags & SHIFT_MASK != 0 {_, _ = composer.controller_redo(a.controller)} else {_, _ = composer.controller_undo(a.controller)}
  repaint(a)
  return true
 }
 return false
}
@(private)
native_key_equivalent :: proc "c" (view: rawptr, sel: NS.SEL, event: rawptr) -> bool {
 context = runtime.default_context()
 return native_shortcut(native_adapter(view), event)
}
@(private)
ime_key_down: proc "c" (view: rawptr, sel: NS.SEL, event: rawptr)

@(private)
native_key_down :: proc "c" (view: rawptr, sel: NS.SEL, event: rawptr) {
 context = runtime.default_context()
 a := native_adapter(view)
 if a != nil && a.controller != nil {a.key_receipts += 1}
 if native_shortcut(a, event) {return}
 if !native_focused(a) {return}
 ev := (^AK.Event)(event)
 if u16(ev->keyCode()) == KEY_ESCAPE {composer.controller_cancel_preedit(a.controller); repaint(a); return}
 // Plain Return is a newline edit. During preedit it belongs to the input method,
 // which commits the composition through insertText:/unmarkText.
 if !composer.controller_marked(a.controller) && (u16(ev->keyCode()) == KEY_RETURN || u16(ev->keyCode()) == KEY_ENTER) && transmute(u64)ev->modifierFlags() & COMMAND_MASK == 0 {
  newline := NS.String.alloc()->initWithBytes(raw_data(string("\n")), 1, NS.UTF8StringEncoding)
  if newline != nil {
   native_insert(view, sel, rawptr(newline), NS._NSRange{auto_cast ime.NOT_FOUND, 0})
   (^NS.Object)(newline)->release()
  }
  return
 }
 before := a.input_events
 if ime_key_down != nil {
  ime_key_down(view, sel, event)
 } else {
  array := intrinsics.objc_send(rawptr, (^NS.Object)(ObjC.objc_getClass("NSArray")), "arrayWithObject:", event)
  intrinsics.objc_send(nil, (^NS.Object)(view), "interpretKeyEvents:", array)
 }
 // The system input context may drop an event it did not originate. A plain printable
 // key that produced no input callback and no marked text is committed from the event.
 if a.input_events == before && !composer.controller_marked(a.controller) && transmute(u64)ev->modifierFlags() & (CONTROL_MASK | COMMAND_MASK) == 0 {
  chars := intrinsics.objc_send(rawptr, (^NS.Object)(event), "characters")
  if chars == nil {return}
  text, err := ime.ns_to_utf8(chars, a.allocator)
  if err != .None {return}
  defer delete(text, a.allocator)
  if len(text) == 0 {return}
  for r in string(text) {
   if r < 0x20 || r == 0x7f || (r >= 0xF700 && r <= 0xF8FF) {return}
  }
  native_insert(view, sel, chars, NS._NSRange{auto_cast ime.NOT_FOUND, 0})
 }
}
