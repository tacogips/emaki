package main

import "core:mem"
import "core:fmt"
import "core:os"
import composer ".."
import document "../../document"
import q "../../../vendor/raven/quint-odin"

Fail_Allocator :: struct { backing: mem.Allocator, armed: bool, rejected: bool }
fail_alloc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
 f := (^Fail_Allocator)(data)
 #partial switch mode {
 case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
  if f.armed { f.rejected = true; return nil, .Out_Of_Memory }
 }
 return f.backing.procedure(f.backing.data, mode, size, alignment, old, old_size, loc)
}
State :: struct {
 c: composer.Controller,
 alloc: Fail_Allocator,
 ready: bool,
 result: Result_Expected,
 event_text: string,
}
token_text :: proc(t: int) -> string {
 switch t { case 1: return "a"; case 2: return "b"; case: return "" }
}
apply_init :: proc(s: ^State, a: Action) -> bool {
 if a.op != "init" { return false }
 s.alloc.backing = context.allocator
 allocator := mem.Allocator{procedure = fail_alloc, data = &s.alloc}
 if composer.controller_init(&s.c, composer.config_default(), allocator) != .None { return false }
 s.ready = true
 s.result.status = "ok"
 return true
}
apply_step :: proc(s: ^State, a: Action) -> bool {
 s.result = {status = "ok"}
 s.event_text = ""
 s.alloc.armed = a.inp.fail
 s.alloc.rejected = false
 defer s.alloc.armed = false
 switch a.op {
 case "kind":
  // Mode is configured when constructing a fresh controller. The model only
  // permits this transition while all other state is still initial.
  composer.controller_destroy(&s.c)
  s.ready = false
  cfg := composer.config_default()
  cfg.mode = composer.Mode(a.inp.kind)
  allocator := mem.Allocator{procedure = fail_alloc, data = &s.alloc}
  if composer.controller_init(&s.c, cfg, allocator) != .None { return false }
  s.ready = true
 case "focus": composer.controller_set_focus(&s.c, a.inp.flag)
 case "mark":
  if a.inp.flag {
   if composer.controller_set_marked(&s.c, "", document.selection_cursor(0), false, 0, 0) != .None { return false }
  } else { composer.controller_cancel_preedit(&s.c) }
 case "edit":
  if composer.controller_focused(&s.c) && !composer.controller_marked(&s.c) {
   draft := composer.controller_draft(&s.c)
   _, err := composer.controller_replace(&s.c, document.Edit{0, uint(len(draft)), token_text(a.inp.token)}, document.selection_cursor(uint(len(token_text(a.inp.token)))))
   if err != .None { s.result.status = "allocation" }
  }
 case "submit":
  if !composer.controller_focused(&s.c) { s.result.status = "unfocused"; break }
  if composer.controller_history_count(&s.c) >= 3 && !composer.controller_marked(&s.c) && len(composer.controller_draft(&s.c)) > 0 { s.result.status = "bounded"; break }
  result, event, err := composer.controller_submit(&s.c)
  if err != .None { s.result.status = "allocation" } else {
   switch result {
   case .Empty: s.result.status = "empty"
   case .Deferred: s.result.status = "deferred"
   case .Submitted: s.result.status = "submitted"; s.result.event = true; s.result.id = int(event.id); s.event_text = event.text
   }
  }
 case "start":
  if composer.controller_history_count(&s.c) >= 3 { s.result.status = "bounded"; break }
  id, err := composer.controller_start_stream(&s.c)
  if err != .None { s.result.status = "allocation" } else { s.result.status = "started"; s.result.id = int(id) }
 case "append":
  matched, err := composer.controller_append_by_id(&s.c, u64(a.inp.id), token_text(a.inp.token))
  s.result.matched = matched
  s.result.applied = matched && err == .None
  if err != .None { s.result.status = "allocation" }
 case "finish":
  s.result.matched = composer.controller_finish_by_id(&s.c, u64(a.inp.id))
  s.result.applied = s.result.matched
 case: return false
 }
 return true
}
tokens_equal :: proc(text: string, tokens: []int) -> bool {
 if len(text) != len(tokens) { return false }
 for t, i in tokens { if text[i:i+1] != token_text(t) { return false } }
 return true
}
compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
 ok := true
 ok = q.check_field(diffs, "st.kind", e.st.kind, int(composer.controller_mode(&s.c))) && ok
 ok = q.check_field(diffs, "st.focus", e.st.focus, composer.controller_focused(&s.c)) && ok
 ok = q.check_field(diffs, "st.mark", e.st.mark, composer.controller_marked(&s.c)) && ok
 ok = q.check_field(diffs, "st.draft", true, tokens_equal(composer.controller_draft(&s.c), e.st.draft)) && ok
 count := int(composer.controller_history_count(&s.c))
 ok = q.check_field(diffs, "st.entries.length", len(e.st.entries), count) && ok
 ok = q.check_field(diffs, "st.next", e.st.next, count) && ok
 for entry, i in e.st.entries {
  if i >= count { break }
  actual, found := composer.controller_history_entry_at(&s.c, uint(i))
  prefix := fmt.tprintf("st.entries[%d]", i)
  ok = q.check_field(diffs, fmt.tprintf("%s.found", prefix), true, found) && ok
  ok = q.check_field(diffs, fmt.tprintf("%s.id", prefix), entry.id, int(actual.id)) && ok
  role := "user" if actual.role == .User else "assistant"
  ok = q.check_field(diffs, fmt.tprintf("%s.role", prefix), entry.role, role) && ok
  ok = q.check_field(diffs, fmt.tprintf("%s.text", prefix), true, tokens_equal(actual.content, entry.text)) && ok
  ok = q.check_field(diffs, fmt.tprintf("%s.live", prefix), entry.live, actual.streaming) && ok
 }
 // A modeled allocation error is valid only if the real allocator rejected a call.
 if e.res.status == "allocation" {
  ok = q.check_field(diffs, "allocation.rejected", true, s.alloc.rejected) && ok
 } else if e.res.status == "ok" {
  ok = q.check_field(diffs, "allocation.rejected", false, s.alloc.rejected) && ok
 }
 ok = q.check_field(diffs, "res.status", e.res.status, s.result.status) && ok
 ok = q.check_field(diffs, "res.matched", e.res.matched, s.result.matched) && ok
 ok = q.check_field(diffs, "res.applied", e.res.applied, s.result.applied) && ok
 ok = q.check_field(diffs, "res.event", e.res.event, s.result.event) && ok
 ok = q.check_field(diffs, "res.id", e.res.id, s.result.id) && ok
 ok = q.check_field(diffs, "res.text", true, tokens_equal(s.event_text, e.res.text)) && ok
 return ok
}
action_name :: proc(a: Action) -> string { return a.op }
cleanup :: proc(s: ^State) { if s.ready { composer.controller_destroy(&s.c) } }
main :: proc() {
 driver := q.Driver(State, Expected, Action){name = "composer", decode_action = decode_action, decode_expected = decode_expected, apply_init = apply_init, apply_step = apply_step, compare = compare, action_name = action_name, cleanup = cleanup}
 os.exit(q.run_cli(driver))
}
