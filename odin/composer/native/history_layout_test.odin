#+build darwin
#+test
package composer_native

import "core:testing"
import "core:mem"
import composer ".."
import text "../../../vendor/gekko/text"

@(test)
history_rows_shape_and_anchor :: proc(t: ^testing.T) {
 layout: History_Layout
 history_layout_init(&layout)
 defer history_layout_destroy(&layout)
 testing.expect_value(t, history_layout_shape_row(&layout, "first", 0, 5, 16, 7), text.Error.None)
 testing.expect_value(t, history_layout_shape_row(&layout, "second", 0, 6, 16, 8), text.Error.None)
 if !testing.expect(t, len(layout.rows) == 2) {return}
 testing.expect(t, layout.copied_bytes == 11 && layout.shaped_bytes == 11)
 testing.expect(t, text.line_metrics(&layout.rows[0].shape).advance > 0)
 testing.expect(t, len(text.line_stops(&layout.rows[0].shape)) > 1)
 height := layout.rows[0].height
 testing.expect(t, height > 0)
 history_set_pane_metrics(&layout, height, 20)
 history_scroll(&layout, -height, true, height)
 testing.expect(t, layout.anchor.valid && layout.anchor.entry_id == 8)
 saved := layout.anchor
 history_set_pane_metrics(&layout, height * 0.5, 25)
 testing.expect(t, layout.anchor.entry_id == saved.entry_id && layout.anchor.byte_offset == saved.byte_offset)
 visible, ok := history_visible_row(&layout, 1)
 testing.expect(t, ok && visible.clip_top >= 0 && visible.clip_bottom <= layout.history_height)
 testing.expect(t, layout.copied_bytes == 11 && layout.shaped_bytes == 11)
}

@(test)
history_failed_shape_does_not_publish :: proc(t: ^testing.T) {
 layout: History_Layout
 history_layout_init(&layout)
 defer history_layout_destroy(&layout)
 testing.expect_value(t, history_layout_shape_row(&layout, "good", 0, 4, 16, 1), text.Error.None)
 before := layout.rows[0]
 testing.expect_value(t, history_layout_shape_row(&layout, "bad\nrow", 0, 7, 16, 2), text.Error.Hard_Break)
 testing.expect(t, len(layout.rows) == 1 && layout.rows[0] == before)
 testing.expect(t, layout.copied_bytes == 4 && layout.shaped_bytes == 4)
 testing.expect_value(t, history_layout_shape_row(&layout, "retry", 0, 5, 16, 2), text.Error.None)
 testing.expect(t, len(layout.rows) == 2 && layout.rows[1].entry_id == 2)
}

History_Test_Allocator :: struct { backing: mem.Allocator, fail: bool, fail_at, calls: int }
history_test_allocate :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
 f := (^History_Test_Allocator)(data)
 #partial switch mode {
 case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
  f.calls += 1
  if f.fail || (f.fail_at > 0 && f.calls == f.fail_at) {return nil, .Out_Of_Memory}
 }
 return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
history_refresh_streams_and_retry :: proc(t: ^testing.T) {
 for mode in ([]composer.Mode{.Code, .Rich}) {
  c: composer.Controller
  cfg := composer.config_default()
  cfg.mode = mode
  if !testing.expect(t, composer.controller_init(&c, cfg) == .None) {continue}
  f := History_Test_Allocator{backing = context.allocator}
  allocator := mem.Allocator{procedure = history_test_allocate, data = &f}
  a := Adapter{controller = &c, allocator = allocator, dirty_all = true}
  a.dirty_ids = make([dynamic]u64, allocator)
  history_layout_init(&a.history_layout, allocator)
  first, e1, ok1 := start_stream(&a)
  second, e2, ok2 := start_stream(&a)
  testing.expect(t, ok1 && ok2 && e1 == .None && e2 == .None && first != second)
  found, err, ok := append_by_id(&a, first, "one\ntail")
  testing.expect(t, found && err == .None && ok)
  found, err, ok = append_by_id(&a, second, "other")
  testing.expect(t, found && err == .None && ok)
  testing.expect_value(t, history_refresh(&a, 16), text.Error.None)
  if !testing.expect(t, len(a.history_layout.rows) == 3) {
   history_layout_destroy(&a.history_layout); delete(a.dirty_ids); composer.controller_destroy(&c); continue
  }
  complete := a.history_layout.rows[0]
  unrelated := a.history_layout.rows[2]
  copied := a.history_layout.copied_bytes
  shaped := a.history_layout.shaped_bytes
  found, err, ok = append_by_id(&a, first, "\nnext")
  testing.expect(t, found && err == .None && ok)
  f.fail = true
  testing.expect_value(t, history_refresh(&a, 16), text.Error.Allocation)
  f.fail = false
  testing.expect(t, len(a.dirty_ids) == 1 && a.dirty_ids[0] == first)
  testing.expect(t, a.history_layout.rows[0] == complete && a.history_layout.rows[2] == unrelated)
  testing.expect(t, a.history_layout.copied_bytes == copied && a.history_layout.shaped_bytes == shaped)
  testing.expect_value(t, history_refresh(&a, 16), text.Error.None)
  testing.expect(t, len(a.history_layout.rows) == 4)
  if len(a.history_layout.rows) == 4 {
   testing.expect(t, a.history_layout.rows[0] == complete && a.history_layout.rows[3] == unrelated)
  }
  testing.expect(t, a.history_layout.copied_bytes == copied + 4 && a.history_layout.shaped_bytes == shaped + 4)
  copied = a.history_layout.copied_bytes
  shaped = a.history_layout.shaped_bytes
  found, ok = finish_by_id(&a, first)
  testing.expect(t, found && ok)
  testing.expect_value(t, history_refresh(&a, 16), text.Error.None)
  testing.expect(t, a.history_layout.rows[0] == complete && a.history_layout.rows[3] == unrelated)
  testing.expect(t, a.history_layout.copied_bytes == copied && a.history_layout.shaped_bytes == shaped)
  history_layout_destroy(&a.history_layout)
  delete(a.dirty_ids)
  composer.controller_destroy(&c)
 }
}

@(test)
history_refresh_interleaves_dirty_and_clean_rows :: proc(t: ^testing.T) {
 c: composer.Controller
 cfg := composer.config_default()
 if !testing.expect(t, composer.controller_init(&c, cfg) == .None) {return}
 a := Adapter{controller = &c, allocator = context.allocator, dirty_all = true}
 a.dirty_ids = make([dynamic]u64, context.allocator)
 history_layout_init(&a.history_layout, context.allocator)
 defer {history_layout_destroy(&a.history_layout); delete(a.dirty_ids); composer.controller_destroy(&c)}
 empty_a, e1, ok1 := start_stream(&a)
 mid, e2, ok2 := start_stream(&a)
 empty_b, e3, ok3 := start_stream(&a)
 last, e4, ok4 := start_stream(&a)
 testing.expect(t, ok1 && ok2 && ok3 && ok4 && e1 == .None && e2 == .None && e3 == .None && e4 == .None)
 found, err, ok := append_by_id(&a, mid, "x\ny")
 testing.expect(t, found && err == .None && ok)
 found, err, ok = append_by_id(&a, last, "z")
 testing.expect(t, found && err == .None && ok)
 testing.expect_value(t, history_refresh(&a, 16), text.Error.None)
 // Rows: empty_a, x, y, empty_b, z.
 if !testing.expect_value(t, len(a.history_layout.rows), 5) {return}
 rows: [5]^History_Row
 for i in 0 ..< 5 {rows[i] = a.history_layout.rows[i]}
 testing.expect(t, rows[0].entry_id == empty_a && rows[3].entry_id == empty_b)
 copied := a.history_layout.copied_bytes
 shaped := a.history_layout.shaped_bytes

 // Only the middle entry is dirty; empty and unchanged neighbours keep their rows.
 found, err, ok = append_by_id(&a, mid, "\nw")
 testing.expect(t, found && err == .None && ok)
 testing.expect_value(t, history_refresh(&a, 16), text.Error.None)
 if !testing.expect_value(t, len(a.history_layout.rows), 6) {return}
 testing.expect(t, a.history_layout.rows[0] == rows[0])
 testing.expect(t, a.history_layout.rows[1] == rows[1])
 testing.expect(t, a.history_layout.rows[2] == rows[2])
 testing.expect(t, a.history_layout.rows[3].entry_id == mid)
 testing.expect(t, a.history_layout.rows[4] == rows[3])
 testing.expect(t, a.history_layout.rows[5] == rows[4])
 testing.expect(t, a.history_layout.copied_bytes == copied + 1 && a.history_layout.shaped_bytes == shaped + 1)

 // A refresh with nothing dirty reuses every row, including the empty ones.
 copied = a.history_layout.copied_bytes
 shaped = a.history_layout.shaped_bytes
 before: [6]^History_Row
 for i in 0 ..< 6 {before[i] = a.history_layout.rows[i]}
 testing.expect_value(t, history_refresh(&a, 16), text.Error.None)
 if !testing.expect_value(t, len(a.history_layout.rows), 6) {return}
 for i in 0 ..< 6 {testing.expect(t, a.history_layout.rows[i] == before[i])}
 testing.expect(t, a.history_layout.copied_bytes == copied && a.history_layout.shaped_bytes == shaped)

 // Appending after a trailing break to an entry that ended with one adds an empty-start row.
 found, err, ok = append_by_id(&a, last, "\n")
 testing.expect(t, found && err == .None && ok)
 testing.expect_value(t, history_refresh(&a, 16), text.Error.None)
 if !testing.expect_value(t, len(a.history_layout.rows), 7) {return}
 for i in 0 ..< 6 {testing.expect(t, a.history_layout.rows[i] == before[i])}
 testing.expect(t, a.history_layout.rows[6].entry_id == last)
 testing.expect(t, a.history_layout.copied_bytes == copied && a.history_layout.shaped_bytes == shaped)
}

@(test)
history_break_len_recognizes_cr_forms :: proc(t: ^testing.T) {
 testing.expect_value(t, history_break_len("a\r\nb", 1), 2)
 testing.expect_value(t, history_break_len("a\rb", 1), 1)
 testing.expect_value(t, history_break_len("a\nb", 1), 1)
 testing.expect_value(t, history_break_len("a\r", 1), 1)
 testing.expect_value(t, history_break_len("ab", 1), 0)
 testing.expect_value(t, history_break_len("ab", 2), 0)
}

@(test)
history_refresh_splits_carriage_returns :: proc(t: ^testing.T) {
 c: composer.Controller
 cfg := composer.config_default()
 if !testing.expect(t, composer.controller_init(&c, cfg) == .None) {return}
 a := Adapter{controller = &c, allocator = context.allocator, dirty_all = true}
 a.dirty_ids = make([dynamic]u64, context.allocator)
 history_layout_init(&a.history_layout, context.allocator)
 defer {history_layout_destroy(&a.history_layout); delete(a.dirty_ids); composer.controller_destroy(&c)}
 id, e, ok := start_stream(&a)
 testing.expect(t, ok && e == .None)
 found, err, aok := append_by_id(&a, id, "one\r\ntwo\rthree\nfour")
 testing.expect(t, found && err == .None && aok)
 testing.expect_value(t, history_refresh(&a, 16), text.Error.None)
 testing.expect_value(t, len(a.history_layout.rows), 4)
 found, err, aok = append_by_id(&a, id, "\r\nfive")
 testing.expect(t, found && err == .None && aok)
 testing.expect_value(t, history_refresh(&a, 16), text.Error.None)
 testing.expect_value(t, len(a.history_layout.rows), 5)
}
