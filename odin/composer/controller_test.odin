#+test
package composer

import "core:testing"
import document "../document"

@(test)
controller_lifecycle :: proc(t: ^testing.T) {
 c: Controller
 cfg := config_default()
 cfg.mode = .Rich
 err := controller_init(&c, cfg)
 testing.expect_value(t, err, .None)
 if err != .None { return }
 testing.expect_value(t, controller_mode(&c), Mode.Rich)
 testing.expect(t, !controller_focused(&c) && controller_draft(&c) == "")
 controller_set_focus(&c, true)
 testing.expect(t, controller_focused(&c))
 controller_set_focus(&c, false)
 testing.expect(t, !controller_focused(&c))
 selection := controller_selection(&c)
 testing.expect(t, selection.anchor == 0 && selection.head == 0)
 controller_destroy(&c)
 testing.expect(t, !controller_focused(&c))
}

@(test)
controller_local_history :: proc(t: ^testing.T) {
 for mode in ([]Mode{.Code, .Rich}) {
  c: Controller
  cfg := config_default()
  cfg.mode = mode
  err := controller_init(&c, cfg)
  testing.expect_value(t, err, .None)
  if err != .None { continue }
  applied, _ := controller_insert(&c, "日本語😀")
  testing.expect(t, !applied && controller_draft(&c) == "")
  controller_set_focus(&c, true)
  applied, _ = controller_insert(&c, "日本語😀")
  testing.expect(t, applied && controller_draft(&c) == "日本語😀")
  applied, _ = controller_undo(&c)
  testing.expect(t, applied && controller_draft(&c) == "")
  applied, _ = controller_redo(&c)
  testing.expect(t, applied && controller_draft(&c) == "日本語😀")
  controller_destroy(&c)
 }
}

@(test)
controller_marked_japanese_retry :: proc(t: ^testing.T) {
 for mode in ([]Mode{.Code, .Rich}) {
  c: Controller
  cfg := config_default()
  cfg.mode = mode
  if controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  controller_set_focus(&c, true)
  ok, _ := controller_insert(&c, "abc")
  testing.expect(t, ok)
  err := controller_set_marked(&c, "日本", document.Selection{anchor = 0, head = 6}, true, 1, 2)
  testing.expect_value(t, err, .None)
  testing.expect(t, controller_preview(&c) == "a日本c" && controller_draft(&c) == "abc")
  err = controller_set_marked(&c, "語", document.Selection{anchor = 1, head = 1}, false, 0, 0)
  testing.expect(t, err == .Invalid_Data && controller_preview(&c) == "a日本c")
  err = controller_set_marked(&c, "日本語", document.Selection{anchor = 9, head = 9}, false, 0, 0)
  testing.expect_value(t, err, .None)
  ok, err = controller_commit_preedit(&c)
  testing.expect(t, ok && err == .None && controller_draft(&c) == "a日本語c" && !controller_marked(&c))
  controller_destroy(&c)
 }
}

@(test)
controller_cancel_preedit_after_blur :: proc(t: ^testing.T) {
 for mode in ([]Mode{.Code, .Rich}) {
  c: Controller
  cfg := config_default()
  cfg.mode = mode
  if controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  controller_set_focus(&c, true)
  ok, err := controller_insert(&c, "日本😀")
  testing.expect(t, ok && err == .None)
  err = controller_set_marked(&c, "語", document.selection_cursor(3), true, 0, 0)
  testing.expect(t, err == .None && controller_marked(&c))
  controller_set_focus(&c, false)
  controller_cancel_preedit(&c)
  testing.expect(t, !controller_marked(&c) && controller_draft(&c) == "日本😀" && controller_preview(&c) == "日本😀")
  controller_destroy(&c)
 }
}

@(test)
controller_submitted_after_stream :: proc(t: ^testing.T) {
 for mode in ([]Mode{.Code, .Rich}) {
  c: Controller
  cfg := config_default()
  cfg.mode = mode
  if controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  _, start_err := controller_start_stream(&c)
  testing.expect(t, start_err == .None)
  controller_set_focus(&c, true)
  ok, edit_err := controller_insert(&c, "日本語😀\n")
  testing.expect(t, ok && edit_err == .None)
  result, submitted, err := controller_submit(&c)
  testing.expect(t, result == .Submitted && err == .None && submitted.id == 1 && submitted.text == "日本語😀\n")
  testing.expect(t, controller_draft(&c) == "")
  result, _, err = controller_submit(&c)
  testing.expect(t, result == .Empty && err == .None)
  controller_destroy(&c)
 }
}

@(test)
controller_clear_undo_branch :: proc(t: ^testing.T) {
 for mode in ([]Mode{.Code, .Rich}) {
  c: Controller
  cfg := config_default()
  cfg.mode = mode
  if controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  controller_set_focus(&c, true)
  ok, _ := controller_insert(&c, "draft")
  testing.expect(t, ok)
  result, _, err := controller_submit(&c)
  testing.expect(t, result == .Submitted && err == .None)
  ok, _ = controller_undo(&c)
  testing.expect(t, ok && controller_draft(&c) == "draft")
  ok, _ = controller_redo(&c)
  testing.expect(t, ok && controller_draft(&c) == "")
  ok, _ = controller_undo(&c)
  testing.expect(t, ok && controller_draft(&c) == "draft")
  ok, _ = controller_insert(&c, "!")
  testing.expect(t, ok && controller_draft(&c) == "draft!")
  ok, _ = controller_redo(&c)
  testing.expect(t, !ok && controller_history_count(&c) == 1)
  controller_destroy(&c)
 }
}

@(test)
controller_submit_waits_for_composition :: proc(t: ^testing.T) {
 for mode in ([]Mode{.Code, .Rich}) {
  c: Controller
  cfg := config_default()
  cfg.mode = mode
  if controller_init(&c, cfg) != .None { testing.expect(t, false); continue }
  controller_set_focus(&c, true)
  ok, err := controller_insert(&c, "日😀")
  testing.expect(t, ok && err == .None)
  err = controller_set_marked(&c, "本", document.Selection{anchor = 3, head = 3}, false, 0, 0)
  testing.expect(t, err == .None)
  result, _, submit_err := controller_submit(&c)
  testing.expect(t, result == .Deferred && submit_err == .None && controller_history_count(&c) == 0 && controller_draft(&c) == "日😀")
  ok, err = controller_commit_preedit(&c)
  testing.expect(t, ok && err == .None)
  submitted: Submitted
  result, submitted, submit_err = controller_submit(&c)
  testing.expect(t, result == .Submitted && submit_err == .None && submitted.id == 0 && submitted.text == "日😀本" && controller_draft(&c) == "")
  controller_destroy(&c)
 }
}

@(test)
controller_instances_have_independent_history :: proc(t: ^testing.T) {
 for mode in ([]Mode{.Code, .Rich}) {
  first, second: Controller
  cfg := config_default(); cfg.mode = mode
  first_err := controller_init(&first, cfg)
  testing.expect(t, first_err == .None)
  if first_err != .None { continue }
  second_err := controller_init(&second, cfg)
  testing.expect(t, second_err == .None)
  if second_err != .None { controller_destroy(&first); continue }
  controller_set_focus(&first, true)
  controller_set_focus(&second, true)
  result, _, err := controller_submit(&first)
  testing.expect(t, result == .Empty && err == .None && controller_history_count(&first) == 0)
  ok, edit_err := controller_insert(&first, "日本😀")
  testing.expect(t, ok && edit_err == .None)
  ok, edit_err = controller_insert(&second, "別の文")
  testing.expect(t, ok && edit_err == .None)
  submitted: Submitted
  result, submitted, err = controller_submit(&first)
  testing.expect(t, result == .Submitted && err == .None && submitted.id == 0 && submitted.text == "日本😀")
  testing.expect(t, controller_draft(&second) == "別の文" && controller_history_count(&second) == 0)
  result, submitted, err = controller_submit(&second)
  testing.expect(t, result == .Submitted && err == .None && submitted.id == 0 && submitted.text == "別の文")
  entry, found := controller_history_entry_by_id(&first, 0)
  testing.expect(t, found && entry.content == "日本😀")
  controller_destroy(&second)
  controller_destroy(&first)
 }
}
