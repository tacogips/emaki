#+test
package composer

import "core:mem"
import "core:testing"
import "../document"

Fail_Allocator :: struct { backing: mem.Allocator, calls, fail_at: int, failed: bool }
fail_allocator_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
 f := (^Fail_Allocator)(data)
 #partial switch mode {
 case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
  f.calls += 1
  if f.calls == f.fail_at { f.failed = true; return nil, .Out_Of_Memory }
 }
 return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
append_growth_failure_preserves_existing_content :: proc(t: ^testing.T) {
 f := Fail_Allocator{backing = context.allocator}
 a := mem.Allocator{procedure = fail_allocator_proc, data = &f}
 c: Controller
 testing.expect_value(t, controller_init(&c, config_default(), a), .None)
 defer controller_destroy(&c)
 id, err := controller_start_stream(&c)
 testing.expect(t, err == .None)
 ok, append_err := controller_append_by_id(&c, id, "日本😀")
 testing.expect(t, ok && append_err == .None)
 arm_failure(&f, 1)
 chunk := "a very long continuation that exceeds the initial buffer capacity 日本語😀 and requires growing the existing stream entry"
 ok, append_err = controller_append_by_id(&c, id, chunk)
 testing.expect(t, f.failed && !ok && append_err != .None)
 entry, found := controller_history_entry_by_id(&c, id)
 testing.expect(t, found && entry.content == "日本😀" && entry.streaming)
 arm_failure(&f, 0)
 ok, append_err = controller_append_by_id(&c, id, chunk)
 testing.expect(t, ok && append_err == .None)
 entry, found = controller_history_entry_by_id(&c, id)
 testing.expect(t, found && entry.content == "日本😀a very long continuation that exceeds the initial buffer capacity 日本語😀 and requires growing the existing stream entry")
}
@(test)
append_spare_capacity_then_growth_retry :: proc(t: ^testing.T) {
 f := Fail_Allocator{backing = context.allocator}
 a := mem.Allocator{procedure = fail_allocator_proc, data = &f}
 c: Controller
 testing.expect_value(t, controller_init(&c, config_default(), a), .None)
 defer controller_destroy(&c)
 id, err := controller_start_stream(&c)
 testing.expect(t, err == .None)
 ok, append_err := controller_append_by_id(&c, id, "a")
 testing.expect(t, ok && append_err == .None)
 // The stream's first allocation has room for sixteen single-byte tokens.
 for _ in 1..<16 {
  arm_failure(&f, 1)
  ok, append_err = controller_append_by_id(&c, id, "a")
  testing.expect(t, ok && append_err == .None && !f.failed && f.calls == 0)
 }
 arm_failure(&f, 1)
 ok, append_err = controller_append_by_id(&c, id, "a")
 testing.expect(t, !ok && append_err != .None && f.failed)
 entry, found := controller_history_entry_by_id(&c, id)
 testing.expect(t, found && entry.content == "aaaaaaaaaaaaaaaa" && entry.streaming)
 arm_failure(&f, 0)
 ok, append_err = controller_append_by_id(&c, id, "a")
 testing.expect(t, ok && append_err == .None)
 entry, found = controller_history_entry_by_id(&c, id)
 testing.expect(t, found && entry.content == "aaaaaaaaaaaaaaaaa" && entry.streaming)
}
arm_failure :: proc(f: ^Fail_Allocator, n: int) { f.calls = 0; f.fail_at = n; f.failed = false }

@(test)
public_allocator_failure_sweep :: proc(t: ^testing.T) {
 for mode in ([]Mode{.Code, .Rich}) {
  for operation in 0..<6 {
   for ordinal in 1..<65 {
    tracker: mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracker, context.allocator)
    f := Fail_Allocator{backing = mem.tracking_allocator(&tracker)}
    a := mem.Allocator{procedure = fail_allocator_proc, data = &f}
    cfg := config_default(); cfg.mode = mode
    c: Controller
    if operation == 0 { arm_failure(&f, ordinal) }
    init_err := controller_init(&c, cfg, a)
    hit := f.failed
    arm_failure(&f, 0)
    if init_err != .None {
     testing.expect(t, operation == 0 && hit)
     testing.expect_value(t, controller_init(&c, cfg, a), .None)
    }
    controller_set_focus(&c, true)
    if operation != 1 { ok, err := controller_insert(&c, "日本語😀"); testing.expect(t, ok && err == .None) }
    if operation == 3 || operation == 4 || operation == 5 {
     _, err := controller_start_stream(&c); testing.expect(t, err == .None)
     if operation == 3 { ok, e := controller_append_by_id(&c, 0, "snapshot"); testing.expect(t, ok && e == .None) }
    }
    if operation != 0 { arm_failure(&f, ordinal) }
    switch operation {
    case 0:
    case 1:
     ok, err := controller_insert(&c, "日本語😀")
     hit = f.failed
     if err != .None { testing.expect(t, !ok && controller_draft(&c) == ""); arm_failure(&f, 0); ok, err = controller_insert(&c, "日本語😀"); testing.expect(t, ok && err == .None) }
    case 2:
     result, submitted, err := controller_submit(&c)
     hit = f.failed
     if err != .None {
      testing.expect(t, result == .Deferred && controller_draft(&c) == "日本語😀" && controller_history_count(&c) == 0)
      arm_failure(&f, 0)
      result, submitted, err = controller_submit(&c)
      testing.expect(t, result == .Submitted && err == .None && submitted.id == 0 && submitted.text == "日本語😀")
      entry, found := controller_history_entry_by_id(&c, submitted.id)
      testing.expect(t, found && entry.id == submitted.id && entry.content == submitted.text && controller_draft(&c) == "")
      result, _, err = controller_submit(&c)
      testing.expect(t, result == .Empty && err == .None && controller_history_count(&c) == 1)
     }
    case 3:
     s: History_Snapshot
     err := controller_snapshot(&c, &s, a)
     hit = f.failed
     if err == .None { history_snapshot_destroy(&s) } else {
      testing.expect(t, controller_draft(&c) == "日本語😀")
      arm_failure(&f, 0); err = controller_snapshot(&c, &s, a)
      testing.expect(t, err == .None)
      if err == .None { history_snapshot_destroy(&s) }
     }
    case 4:
     _, err := controller_start_stream(&c)
     hit = f.failed
     if err != .None { testing.expect(t, controller_history_count(&c) == 1); arm_failure(&f, 0); _, err = controller_start_stream(&c); testing.expect(t, err == .None) }
    case 5:
     ok, err := controller_append_by_id(&c, 0, "返信😀")
     hit = f.failed
     if err != .None {
      entry, found := controller_history_entry_by_id(&c, 0)
      testing.expect(t, found && entry.content == "")
      arm_failure(&f, 0); ok, err = controller_append_by_id(&c, 0, "返信😀")
      testing.expect(t, ok && err == .None)
     }
    }
    arm_failure(&f, 0)
    controller_destroy(&c)
    testing.expect(t, len(tracker.allocation_map) == 0 && len(tracker.bad_free_array) == 0)
    mem.tracking_allocator_destroy(&tracker)
    if !hit { break }
   }
  }
 }
}

@(test)
marked_splice_allocation_failure_keeps_preview :: proc(t: ^testing.T) {
 f := Fail_Allocator{backing = context.allocator}
 // lifetime: f owns the allocator state until the controller is destroyed.
 allocator := mem.Allocator{procedure = fail_allocator_proc, data = &f}
 c: Controller
 if !testing.expect(t, controller_init(&c, config_default(), allocator) == .None) {return}
 defer controller_destroy(&c)
 controller_set_focus(&c, true)
 ok, err := controller_insert(&c, "abcd")
 testing.expect(t, ok && err == .None)
 rel := document.selection_cursor(1)
 testing.expect_value(t, controller_set_marked(&c, "xy", rel, true, 3, 3), Edit_Error.None)
 for ordinal in 1..=3 {
  arm_failure(&f, ordinal)
  testing.expect_value(t, controller_replace_marked(&c, "W", rel, 4, 6), Edit_Error.Out_Of_Memory)
  lo, hi, marked := controller_mark_range(&c)
  testing.expect(t, f.failed && marked && lo == 3 && hi == 5)
  testing.expect_value(t, controller_preview(&c), "abcxyd")
  testing.expect_value(t, controller_draft(&c), "abcd")
 }
 arm_failure(&f, 1)
 ok, err = controller_commit_marked_range(&c, "W", 4, 6)
 testing.expect(t, !ok && f.failed && err == .Out_Of_Memory)
 testing.expect_value(t, controller_preview(&c), "abcxyd")
 arm_failure(&f, 0)
 ok, err = controller_commit_marked_range(&c, "W", 4, 6)
 testing.expect(t, ok && err == .None && !controller_marked(&c))
 testing.expect_value(t, controller_draft(&c), "abcxW")
}
