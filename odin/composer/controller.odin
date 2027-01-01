package composer

import "base:runtime"
import "core:unicode/utf8"
import document "../document"
import editor "../editor"
import stream "../stream"
import rich_commands "../rich_commands"

Mode :: enum u8 { Code, Rich }

Config :: struct {
 mode: Mode,
 editor: editor.Config,
}

config_default :: proc() -> Config {
 return Config{mode = .Code, editor = editor.config_default()}
}

// A Controller must remain at the same address from initialization to destruction.
// Its allocators must support freeing and outlive the controller. Draft borrows
// expire on mutation or destruction. Access must be serialized by the caller.
Controller :: struct {
 history: stream.Stream,
 engines: [2]editor.Engine,
 engine_index: int,
 riches: [2]rich_commands.Rich_Commands,
 rich_index: int,
 rich_checkpoint: bool,
 rich_before_clear: bool,
 mode: Mode,
 focused: bool,
 ready: bool,
 allocator: runtime.Allocator,
 map_allocator: runtime.Allocator,
 preedit: []u8,
 preview: []u8,
 mark_from, mark_to: uint, // the committed bytes that preedit replaces
 span_from, span_to: uint, // the marked part of preedit; the rest is text the input method replaced
 preedit_selection: document.Selection,
 marked: bool,
 mark_serial: u64,
}

controller_init :: proc(c: ^Controller, config: Config, allocator := context.allocator, map_allocator: runtime.Allocator = {}) -> editor.Error {
 assert(!c.ready)
 c^ = {}
 stream.stream_init(&c.history, allocator)
 maps := map_allocator
 if maps.procedure == nil { maps = context.allocator }
 err := editor.engine_init(&c.engines[c.engine_index], "", config.editor, allocator, maps)
 if err != .None {
  stream.stream_destroy(&c.history)
  c^ = {}
  return err
 }
 if config.mode == .Rich {
  rerr := rich_commands.init(&c.riches[c.rich_index], "", nil, allocator)
  if rerr != .None {
   editor.engine_destroy(&c.engines[c.engine_index])
   stream.stream_destroy(&c.history)
   c^ = {}
   if rerr == .Out_Of_Memory { return .Out_Of_Memory }
   return .Invalid_Config
  }
 }
 c.allocator = allocator
 c.map_allocator = maps
 c.mode = config.mode
 c.ready = true
 return .None
}

controller_destroy :: proc(c: ^Controller) {
 if !c.ready { return }
 controller_cancel_preedit(c)
 if c.mode == .Rich {
  rich_commands.destroy(&c.riches[c.rich_index])
  if c.rich_checkpoint { rich_commands.destroy(&c.riches[1-c.rich_index]) }
 }
 editor.engine_destroy(&c.engines[c.engine_index])
 stream.stream_destroy(&c.history)
 c^ = {}
}

controller_mode :: proc(c: ^Controller) -> Mode {
 assert(c.ready)
 return c.mode
}

// The live Code draft engine, or nil when the controller is not ready, is Rich,
// is unfocused or has a mark. The pointer expires at the next submit.
controller_code_engine :: proc(c: ^Controller) -> ^editor.Engine {
 if c == nil || !c.ready || c.mode != .Code || !c.focused || c.marked { return nil }
 return &c.engines[c.engine_index]
}

controller_focused :: proc(c: ^Controller) -> bool {
 return c.ready && c.focused
}

controller_set_focus :: proc(c: ^Controller, focused: bool) {
 assert(c.ready)
 if c.focused && !focused { editor.engine_on_blur(&c.engines[c.engine_index]) }
 c.focused = focused
}

controller_draft :: proc(c: ^Controller) -> string {
 assert(c.ready)
 if c.mode == .Rich { return rich_commands.text(&c.riches[c.rich_index]) }
 return editor.engine_text(&c.engines[c.engine_index])
}

controller_selection :: proc(c: ^Controller) -> document.Selection {
 assert(c.ready)
 if c.mode == .Rich { return rich_commands.selection(&c.riches[c.rich_index]) }
 return editor.engine_selection(&c.engines[c.engine_index])
}

// Mutations are focus gated. Both engines stage edits before publishing them.
Edit_Error :: enum { None, Invalid_Utf8, Invalid_Data, Overflow, Out_Of_Memory }

rich_error :: proc(e: rich_commands.Error) -> Edit_Error {
 #partial switch e {
 case .None: return .None
 case .Invalid_Utf8: return .Invalid_Utf8
 case .Overflow, .Id_Exhausted: return .Overflow
 case .Out_Of_Memory: return .Out_Of_Memory
 case: return .Invalid_Data
 }
}
editor_error :: proc(e: editor.Error) -> Edit_Error {
 #partial switch e {
 case .None: return .None
 case .Invalid_Utf8: return .Invalid_Utf8
 case .Overflow: return .Overflow
 case .Out_Of_Memory: return .Out_Of_Memory
 case: return .Invalid_Data
 }
}
controller_set_selection :: proc(c: ^Controller, selection: document.Selection) {
 assert(c.ready)
 if !c.focused { return }
 if c.mode == .Rich { rich_commands.set_selection(&c.riches[c.rich_index], selection) } else { editor.engine_set_selection(&c.engines[c.engine_index], selection) }
}
controller_replace :: proc(c: ^Controller, change: document.Edit, next: document.Selection) -> (bool, Edit_Error) {
 assert(c.ready)
 if !c.focused { return false, .None }
 if c.mode == .Rich {
  ok, err := rich_commands.edit(&c.riches[c.rich_index], change, next, .Input_Type)
  if ok && err == .None && c.rich_checkpoint && c.rich_before_clear {
   rich_commands.destroy(&c.riches[1-c.rich_index])
   c.rich_checkpoint = false
   c.rich_before_clear = false
  }
  return ok, rich_error(err)
 }
 ok, err := editor.engine_apply_edit(&c.engines[c.engine_index], change, next, .Input_Type, true)
 return ok, editor_error(err)
}
controller_insert :: proc(c: ^Controller, text: string) -> (bool, Edit_Error) {
 sel := controller_selection(c)
 from, to := document.selection_from(sel), document.selection_to(sel)
 if uint(len(text)) > max(uint) - from { return false, .Overflow }
 return controller_replace(c, document.Edit{from, to, text}, document.selection_cursor(from + uint(len(text))))
}
controller_toggle_style :: proc(c: ^Controller, style: rich_commands.Inline_Style) -> (bool, Edit_Error) {
 assert(c.ready)
 if !c.focused || c.mode != .Rich { return false, .None }
 ok, err := rich_commands.toggle_style(&c.riches[c.rich_index], style)
 if ok && err == .None && c.rich_checkpoint && c.rich_before_clear {
  rich_commands.destroy(&c.riches[1-c.rich_index])
  c.rich_checkpoint = false
  c.rich_before_clear = false
 }
 return ok, rich_error(err)
}
controller_undo :: proc(c: ^Controller) -> (bool, Edit_Error) {
 assert(c.ready)
 if !c.focused { return false, .None }
 if c.mode == .Rich {
  ok, err := rich_commands.undo(&c.riches[c.rich_index])
  if !ok && err == .None && c.rich_checkpoint && !c.rich_before_clear {
   c.rich_index = 1-c.rich_index
   c.rich_before_clear = true
   return true, .None
  }
  return ok, rich_error(err)
 }
 ok, err := editor.engine_undo(&c.engines[c.engine_index])
 return ok, editor_error(err)
}
controller_redo :: proc(c: ^Controller) -> (bool, Edit_Error) {
 assert(c.ready)
 if !c.focused { return false, .None }
 if c.mode == .Rich {
  if c.rich_checkpoint && c.rich_before_clear {
   ok, err := rich_commands.redo(&c.riches[c.rich_index])
   if ok || err != .None { return ok, rich_error(err) }
   c.rich_index = 1-c.rich_index
   c.rich_before_clear = false
   return true, .None
  }
  ok, err := rich_commands.redo(&c.riches[c.rich_index])
  return ok, rich_error(err)
 }
 ok, err := editor.engine_redo(&c.engines[c.engine_index])
 return ok, editor_error(err)
}

// Preview borrows remain valid until the next successful composition update.
controller_preview :: proc(c: ^Controller) -> string {
 if c.marked { return string(c.preview) }
 return controller_draft(c)
}
controller_marked :: proc(c: ^Controller) -> bool { return c.marked }
controller_preedit_selection :: proc(c: ^Controller) -> document.Selection {
 if c.marked { return c.preedit_selection }
 return controller_selection(c)
}
controller_mark_range :: proc(c: ^Controller) -> (uint, uint, bool) {
 if !c.marked { return 0, 0, false }
 return c.mark_from + c.span_from, c.mark_from + c.span_to, true
}
controller_cancel_preedit :: proc(c: ^Controller) {
 if !c.marked { return }
 delete(c.preedit, c.allocator)
 delete(c.preview, c.allocator)
 c.preedit = nil
 c.preview = nil
 c.marked = false
 c.mark_serial += 1
}

// An explicit range is in committed UTF-8 bytes. A missing range uses the
// active mark or the committed selection. Selection offsets are relative to text.
controller_set_marked :: proc(c: ^Controller, text: string, relative: document.Selection, explicit: bool, initial_from, initial_to: uint) -> Edit_Error {
 from, to := initial_from, initial_to
 assert(c.ready)
 if !c.focused { return .None }
 if !utf8.valid_string(text) { return .Invalid_Utf8 }
 if !explicit {
  if c.marked {
   lo, hi, _ := controller_mark_range(c)
   return controller_replace_marked(c, text, relative, lo, hi)
  }
  sel := controller_selection(c)
  from, to = document.selection_from(sel), document.selection_to(sel)
 }
 draft := controller_draft(c)
 if from > to || to > uint(len(draft)) || relative.anchor > uint(len(text)) || relative.head > uint(len(text)) { return .Invalid_Data }
 if !utf8.valid_string(draft[:int(from)]) || !utf8.valid_string(draft[:int(to)]) || !utf8.valid_string(text[:int(relative.anchor)]) || !utf8.valid_string(text[:int(relative.head)]) { return .Invalid_Data }
 if uint(len(text)) > max(uint) - (uint(len(draft)) - (to-from)) { return .Overflow }
 size := uint(len(draft)) - (to-from) + uint(len(text))
 if size > uint(max(int)) { return .Overflow }
 mark, err := make([]u8, len(text), c.allocator)
 if err != nil { return .Out_Of_Memory }
 projection, perr := make([]u8, int(size), c.allocator)
 if perr != nil { delete(mark, c.allocator); return .Out_Of_Memory }
 copy(mark, transmute([]u8)text)
 copy(projection[:int(from)], transmute([]u8)draft[:int(from)])
 copy(projection[int(from):], mark)
 copy(projection[int(from)+len(text):], transmute([]u8)draft[int(to):])
 controller_cancel_preedit(c)
 c.preedit, c.preview = mark, projection
 c.mark_from, c.mark_to = from, to
 c.span_from, c.span_to = 0, uint(len(text))
 c.preedit_selection = document.Selection{anchor = from + relative.anchor, head = from + relative.head}
 c.marked = true
 c.mark_serial += 1
 return .None
}
controller_commit_preedit :: proc(c: ^Controller) -> (bool, Edit_Error) {
 if !c.marked || !c.focused { return false, .None }
 if string(c.preedit) == controller_draft(c)[c.mark_from:c.mark_to] {
  at := c.mark_to
  controller_cancel_preedit(c)
  controller_set_selection(c, document.selection_cursor(at))
  return true, .None
 }
 ok, err := controller_replace(c, document.Edit{c.mark_from, c.mark_to, string(c.preedit)}, c.preedit_selection)
 if err == .None && ok { controller_cancel_preedit(c) }
 return ok, err
}

// One edit of the preview while a mark is live, as an edit of the committed draft.
@(private)
Marked_Splice :: struct {
 from, to: uint,     // committed bytes to replace
 body: []u8,         // their replacement, owned by the caller
 at: uint,           // where text starts inside body
}

// Replacing [lo, hi) of the preview by text equals replacing [from, to) of the draft by
// body (Composer.lean, splice_preview). Allocates only body and changes nothing.
@(private)
marked_splice :: proc(c: ^Controller, text: string, lo, hi: uint) -> (s: Marked_Splice, err: Edit_Error) {
 preview := string(c.preview)
 if !utf8.valid_string(text) { return {}, .Invalid_Utf8 }
 if lo > hi || hi > uint(len(preview)) { return {}, .Invalid_Data }
 if !utf8.valid_string(preview[:int(lo)]) || !utf8.valid_string(preview[:int(hi)]) { return {}, .Invalid_Data }
 end := c.mark_from + uint(len(c.preedit)) // controller_set_marked checked this sum
 s.from = min(lo, c.mark_from)
 s.to = c.mark_to + (max(hi, end) - end)   // the tail of the preview is the tail of the draft
 tail := max(hi, end)
 s.at = lo - s.from
 kept := s.at + (tail - hi)
 if uint(len(text)) > uint(max(int)) - kept { return {}, .Overflow }
 body, aerr := make([]u8, int(kept) + len(text), c.allocator)
 if aerr != nil { return {}, .Out_Of_Memory }
 copy(body, transmute([]u8)preview[int(s.from):int(lo)])
 copy(body[int(s.at):], transmute([]u8)text)
 copy(body[int(s.at) + len(text):], transmute([]u8)preview[int(hi):int(tail)])
 s.body = body
 return s, .None
}

// Replace preview bytes [lo, hi) of a live composition; the new mark covers exactly text.
controller_replace_marked :: proc(c: ^Controller, text: string, relative: document.Selection, lo, hi: uint) -> Edit_Error {
 if !c.marked || !c.focused { return .None }
 if relative.anchor > uint(len(text)) || relative.head > uint(len(text)) { return .Invalid_Data }
 s, err := marked_splice(c, text, lo, hi)
 if err != .None { return err }
 defer delete(s.body, c.allocator)
 inner := document.Selection{anchor = s.at + relative.anchor, head = s.at + relative.head}
 at := s.at
 err = controller_set_marked(c, string(s.body), inner, true, s.from, s.to)
 if err != .None { return err }
 c.span_from, c.span_to = at, at + uint(len(text))
 return .None
}

// Commit text for preview bytes [lo, hi) of a live composition as one edit and end it.
// On failure the composition is unchanged.
controller_commit_marked_range :: proc(c: ^Controller, text: string, lo, hi: uint) -> (bool, Edit_Error) {
 if !c.marked || !c.focused { return false, .None }
 s, err := marked_splice(c, text, lo, hi)
 if err != .None { return false, err }
 defer delete(s.body, c.allocator)
 if controller_draft(c)[int(s.from):int(s.to)] == string(s.body) {
  controller_cancel_preedit(c) // nothing changes: no undo step
  controller_set_selection(c, document.selection_cursor(lo + uint(len(text))))
  return true, .None
 }
 ok, cerr := controller_replace(c, document.Edit{s.from, s.to, string(s.body)}, document.selection_cursor(lo + uint(len(text))))
 if ok && cerr == .None { controller_cancel_preedit(c) }
 return ok, cerr
}

// Commit a replacement for the active mark without changing the preview on failure.
controller_commit_marked_text :: proc(c: ^Controller, text: string) -> (bool, Edit_Error) {
 lo, hi, ok := controller_mark_range(c)
 if !ok { return false, .None }
 return controller_commit_marked_range(c, text, lo, hi)
}

// Submitted content borrows history storage until the next mutation.
Submitted :: struct { id: u64, text: string }
Submit_Result :: enum { Empty, Deferred, Submitted }

controller_submit :: proc(c: ^Controller) -> (Submit_Result, Submitted, Edit_Error) {
 assert(c.ready)
 if !c.focused || c.marked { return .Deferred, {}, .None }
 draft := controller_draft(c)
 if len(draft) == 0 { return .Empty, {}, .None }
 if c.mode == .Code {
  other := 1-c.engine_index
  err := editor.engine_clone(&c.engines[other], &c.engines[c.engine_index], c.allocator, c.map_allocator)
  if err != .None { return .Deferred, {}, editor_error(err) }
  applied, clear_err := editor.engine_apply_edit(&c.engines[other], document.Edit{0, uint(len(draft)), ""}, document.selection_cursor(0), .Programmatic, true)
  err = clear_err
  if !applied && err == .None { err = .Invalid_Config }
  if err != .None { editor.engine_destroy(&c.engines[other]); return .Deferred, {}, editor_error(err) }
  id, ok, serr := submit_history(&c.history, draft)
  if !ok || serr != .None { editor.engine_destroy(&c.engines[other]); return .Deferred, {}, .Out_Of_Memory }
  editor.engine_destroy(&c.engines[c.engine_index])
  c.engine_index = other
  entry, found := stream.stream_entry_by_id(&c.history, id)
  assert(found)
  return .Submitted, Submitted{id, entry.content}, .None
 }
 // The spare owner is retained until staging succeeds.
 other := 1-c.rich_index
 if c.rich_checkpoint { rich_commands.destroy(&c.riches[other]); c.rich_checkpoint = false }
 err := rich_commands.init(&c.riches[other], "", nil, c.allocator)
 if err != .None { return .Deferred, {}, rich_error(err) }
 id, ok, serr := submit_history(&c.history, draft)
 if !ok || serr != .None { rich_commands.destroy(&c.riches[other]); return .Deferred, {}, .Out_Of_Memory }
 c.rich_checkpoint = true
 c.rich_before_clear = false
 c.rich_index = other
 entry, found := stream.stream_entry_by_id(&c.history, id)
 assert(found)
 return .Submitted, Submitted{id, entry.content}, .None
}

// The draft and mark borrow the controller until its next mutation. The range is
// relative to the committed draft and is independent of view focus.
Recovery_View :: struct {
 committed, marked: string,
 from, to: uint,
 revision, mark_serial: u64,
}

controller_recovery :: proc(c: ^Controller) -> Recovery_View {
 if c == nil || !c.ready || c.mode != .Code { return {} }
 value := Recovery_View{committed = controller_draft(c),
  revision = editor.engine_revision(&c.engines[c.engine_index]), mark_serial = c.mark_serial}
 if c.marked {
  value.marked = string(c.preedit)
  value.from, value.to = c.mark_from, c.mark_to
 }
 return value
}

controller_restore :: proc(c: ^Controller, text: string) -> (bool, Edit_Error) {
 if c == nil || !c.ready || c.mode != .Code || c.marked { return false, .Invalid_Data }
 engine := &c.engines[c.engine_index]
 ok, err := editor.engine_apply_edit(engine,
  document.Edit{0, uint(len(editor.engine_text(engine))), text},
  document.selection_cursor(uint(len(text))), .Programmatic, true)
 return ok, editor_error(err)
}
