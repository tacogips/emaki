#+build darwin
#+test
package composer_native

import "core:mem"
import "core:testing"
import composer ".."
import sh "../../stream_history"
import stream "../../stream"
import ime "../../../vendor/gekko/ime"
import text "../../../vendor/gekko/text"

// ---- helpers shared with the other history tests -------------------------------------

// One visible row: its entry, source range, geometry and width.
Shown_Row :: struct {entry, start, end: int, y, height, clip_top, clip_bottom, advance: f64}

@(private="file")
Shown_Collect :: struct {a: ^Adapter, rows: [dynamic]Shown_Row, ok: bool}

@(private="file")
shown_row :: proc(user: rawptr, r: Row_View) -> bool {
 c := (^Shown_Collect)(user)
 shape, err := history_row_shape(&c.a.history_layout, r.line, r.row)
 if err != .None {c.ok = false; return false}
 start := history_row_start(r.line, r.row)
 end := r.line.end if r.last else r.line.start + history_source_end(r.line, r.row)
 append(&c.rows, Shown_Row{r.entry, start, end, r.y, r.height, r.clip_top, r.clip_bottom, text.line_metrics(shape).advance})
 return true
}

// The caller frees the rows.
history_shown :: proc(t: ^testing.T, a: ^Adapter, loc := #caller_location) -> [dynamic]Shown_Row {
 c := Shown_Collect{a = a, ok = true}
 testing.expect(t, history_visit(a, &c, shown_row) && c.ok, "the visible rows cannot be laid out", loc = loc)
 return c.rows
}

// Fills the history with count entries "row" and lays them out. Returns the content height.
history_fill :: proc(t: ^testing.T, a: ^Adapter, count: int, size: f64) -> f64 {
 for _ in 0 ..< count {
  id, err, ok := start_stream(a)
  testing.expect(t, ok && err == .None)
  found, aerr, ran := append_by_id(a, id, "row")
  testing.expect(t, found && ran && aerr == .None)
 }
 testing.expect_value(t, history_refresh(a, size), text.Error.None)
 return history_content_height(&a.history_layout)
}

@(private="file")
history_append :: proc(t: ^testing.T, a: ^Adapter, id: u64, chunk: string) {
 found, err, ran := append_by_id(a, id, chunk)
 testing.expect(t, found && ran && err == .None)
}

@(private="file")
history_start :: proc(t: ^testing.T, a: ^Adapter) -> u64 {
 id, err, accepted := start_stream(a)
 testing.expect(t, accepted && err == .None)
 return id
}

@(private="file")
append_row :: proc(t: ^testing.T, a: ^Adapter, chunk: string) {
 id := history_start(t, a)
 history_append(t, a, id, chunk)
 finished, done := finish_by_id(a, id)
 testing.expect(t, finished && done)
}

// An adapter that only has what a refresh needs.
Bare :: struct {c: composer.Controller, a: Adapter}

bare_open :: proc(t: ^testing.T, b: ^Bare, mode: composer.Mode, allocator := context.allocator) -> bool {
 cfg := composer.config_default()
 cfg.mode = mode
 if !testing.expect(t, composer.controller_init(&b.c, cfg) == .None) {return false}
 b.a = Adapter{controller = &b.c, allocator = allocator, dirty_all = true}
 b.a.dirty_ids = make([dynamic]u64, allocator)
 history_layout_init(&b.a.history_layout, allocator)
 history_set_pane_metrics(&b.a.history_layout, 1000, 0, 0)
 return true
}

bare_close :: proc(b: ^Bare) {
 history_overlay_free(&b.a)
 history_layout_destroy(&b.a.history_layout)
 delete(b.a.history_cuts)
 delete(b.a.dirty_ids)
 composer.controller_destroy(&b.c)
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

// ---- tests ----------------------------------------------------------------------------

@(test)
history_rows_shape_and_anchor :: proc(t: ^testing.T) {
 b: Bare
 if !bare_open(t, &b, .Code) {return}
 defer bare_close(&b)
 a, layout := &b.a, &b.a.history_layout
 for chunk in ([]string{"first", "second"}) {
  id := history_start(t, a)
  history_append(t, a, id, chunk)
 }
 testing.expect_value(t, history_refresh(a, 16), text.Error.None)
 if !testing.expect_value(t, len(layout.chunks), 2) {return}
 rows := history_shown(t, a)
 defer delete(rows)
 if !testing.expect_value(t, len(rows), 2) {return}
 testing.expect(t, rows[0].advance > 0 && rows[1].advance > rows[0].advance)
 height := rows[0].height
 testing.expect(t, height > 0)
 history_set_pane_metrics(layout, height, 20, 0)
 testing.expect(t, history_wheel(a, height))
 testing.expect(t, layout.anchor.valid && layout.anchor.pos.entry == 1)
 saved := layout.anchor
 history_set_pane_metrics(layout, height * 0.5, 25, 0)
 testing.expect_value(t, history_refresh(a, 16), text.Error.None)
 testing.expect(t, layout.anchor.pos == saved.pos)
 after := history_shown(t, a)
 defer delete(after)
 testing.expect(t, len(after) == 1 && after[0].entry == 1 && after[0].clip_top >= 0 && after[0].clip_bottom <= layout.history_height)
}

@(test)
history_failed_shape_does_not_publish :: proc(t: ^testing.T) {
 f := History_Test_Allocator{backing = context.allocator}
 b: Bare
 if !bare_open(t, &b, .Code, mem.Allocator{history_test_allocate, &f}) {return}
 defer bare_close(&b)
 a, layout := &b.a, &b.a.history_layout
 id := history_start(t, a)
 history_append(t, a, id, "good")
 testing.expect_value(t, history_refresh(a, 16), text.Error.None)
 before := len(layout.cache)
 other := history_start(t, a)
 history_append(t, a, other, "next")
 offset := layout.scroll_y
 f.fail = true
 testing.expect_value(t, history_refresh(a, 16), text.Error.Allocation)
 f.fail = false
 testing.expect(t, len(layout.cache) == before && layout.scroll_y == offset && a.history_pending)
 testing.expect_value(t, history_refresh(a, 16), text.Error.None)
 testing.expect(t, len(layout.chunks) == 2 && len(layout.cache) == 2)
 // A separator that the shaper refuses is shown as a replacement, not refused.
 history_append(t, a, other, "\u2028end")
 testing.expect_value(t, history_refresh(a, 16), text.Error.None)
}

@(test)
history_refresh_streams_and_retry :: proc(t: ^testing.T) {
 for mode in ([]composer.Mode{.Code, .Rich}) {
  f := History_Test_Allocator{backing = context.allocator}
  b: Bare
  if !bare_open(t, &b, mode, mem.Allocator{history_test_allocate, &f}) {continue}
  defer bare_close(&b)
  a, layout := &b.a, &b.a.history_layout
  first := history_start(t, a)
  second := history_start(t, a)
  testing.expect(t, first != second)
  history_append(t, a, first, "one\ntail")
  history_append(t, a, second, "other")
  testing.expect_value(t, history_refresh(a, 16), text.Error.None)
  rows := history_shown(t, a)
  testing.expect_value(t, len(rows), 3)
  delete(rows)
  unrelated := layout.chunks[1]
  offset := layout.scroll_y
  history_append(t, a, first, "\nnext")
  layout.work = {}
  f.fail = true
  testing.expect_value(t, history_refresh(a, 16), text.Error.Allocation)
  f.fail = false
  testing.expect(t, len(a.dirty_ids) == 1 && a.dirty_ids[0] == first)
  testing.expect(t, layout.chunks[1] == unrelated && layout.scroll_y == offset)
  testing.expect_value(t, history_refresh(a, 16), text.Error.None)
  rows = history_shown(t, a)
  testing.expect_value(t, len(rows), 4)
  delete(rows)
  testing.expect(t, layout.chunks[1] == unrelated)
  // Only the chunk that grew is measured again.
  testing.expect_value(t, layout.work.measured, u64(len("one\ntail\nnext")))
  layout.work = {}
  found, ok := finish_by_id(a, first)
  testing.expect(t, found && ok)
  testing.expect_value(t, history_refresh(a, 16), text.Error.None)
  testing.expect(t, layout.work.measured == 0 && layout.work.scanned == 0)
 }
}

@(test)
history_refresh_interleaves_dirty_and_clean_rows :: proc(t: ^testing.T) {
 b: Bare
 if !bare_open(t, &b, .Code) {return}
 defer bare_close(&b)
 a, layout := &b.a, &b.a.history_layout
 empty_a := history_start(t, a)
 mid := history_start(t, a)
 empty_b := history_start(t, a)
 last := history_start(t, a)
 history_append(t, a, mid, "x\ny")
 history_append(t, a, last, "z")
 testing.expect_value(t, history_refresh(a, 16), text.Error.None)
 // Rows: empty_a, x, y, empty_b, z.
 rows := history_shown(t, a)
 defer delete(rows)
 if !testing.expect_value(t, len(rows), 5) {return}
 testing.expect(t, rows[0].entry == int(empty_a) && rows[3].entry == int(empty_b))

 // Only the middle entry is dirty; empty and unchanged neighbours keep their chunks.
 history_append(t, a, mid, "\nw")
 layout.work = {}
 testing.expect_value(t, history_refresh(a, 16), text.Error.None)
 grown := history_shown(t, a)
 defer delete(grown)
 if !testing.expect_value(t, len(grown), 6) {return}
 testing.expect(t, grown[3].entry == int(mid) && grown[4].entry == int(empty_b) && grown[5].entry == int(last))
 testing.expect_value(t, layout.work.measured, u64(len("x\ny\nw")))

 // A refresh with nothing dirty scans and measures nothing.
 layout.work = {}
 testing.expect_value(t, history_refresh(a, 16), text.Error.None)
 testing.expect(t, layout.work.scanned == 0 && layout.work.measured == 0)

 // A trailing break adds an empty row.
 history_append(t, a, last, "\n")
 testing.expect_value(t, history_refresh(a, 16), text.Error.None)
 more := history_shown(t, a)
 defer delete(more)
 testing.expect(t, len(more) == 7 && more[6].entry == int(last) && more[6].start == more[6].end)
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
 b: Bare
 if !bare_open(t, &b, .Code) {return}
 defer bare_close(&b)
 a := &b.a
 id := history_start(t, a)
 history_append(t, a, id, "one\r\ntwo\rthree\nfour")
 testing.expect_value(t, history_refresh(a, 16), text.Error.None)
 rows := history_shown(t, a)
 testing.expect_value(t, len(rows), 4)
 delete(rows)
 history_append(t, a, id, "\r\nfive")
 testing.expect_value(t, history_refresh(a, 16), text.Error.None)
 rows = history_shown(t, a)
 testing.expect_value(t, len(rows), 5)
 delete(rows)
}

// Chunks, offset, anchor and visible rows of a view that grew must equal those of
// one built from nothing from the same controller, metrics and font.
@(private="file")
history_matches_cold :: proc(t: ^testing.T, a: ^Adapter, label: string, held: sh.Anchor, following: bool, restyled := false, loc := #caller_location) {
 live := &a.history_layout
 cold, err := new(Adapter)
 if !testing.expect(t, err == nil && cold != nil, "setup: cold adapter", loc = loc) {return}
 defer free(cold)
 cold.controller, cold.allocator, cold.dirty_all, cold.follow = a.controller, context.allocator, true, following
 cold.dirty_ids = make([dynamic]u64)
 defer delete(cold.dirty_ids)
 history_layout_init(&cold.history_layout)
 defer history_layout_destroy(&cold.history_layout)
 history_set_pane_metrics(&cold.history_layout, live.history_height, live.editor_height, live.pane_width)
 if !following {cold.history_layout.anchor = held}
 if !testing.expect_value(t, history_refresh(cold, live.font_size), text.Error.None, loc = loc) {return}
 // After another width or font the chunks above the pane keep their old heights
 // as estimates, so only what the pane shows can be compared.
 if !restyled {near(t, live.scroll_y, cold.history_layout.scroll_y, loc = loc)}
 testing.expectf(t, len(live.chunks) == len(cold.history_layout.chunks), "%s: %d chunks, cold %d", label, len(live.chunks), len(cold.history_layout.chunks), loc = loc)
 for x, i in live.chunks {
  if i >= len(cold.history_layout.chunks) {break}
  y := cold.history_layout.chunks[i]
  testing.expectf(t, x.entry == y.entry && x.start == y.start && x.end == y.end && x.lines == y.lines && x.open == y.open, "%s: chunk %d is %v, cold %v", label, i, x, y, loc = loc)
 }
 got := history_shown(t, a, loc)
 defer delete(got)
 want := history_shown(t, cold, loc)
 defer delete(want)
 if !testing.expectf(t, len(got) == len(want), "%s: %d rows, cold %d", label, len(got), len(want), loc = loc) {return}
 for row, i in got {
  w := want[i]
  same := row.entry == w.entry && row.start == w.start && row.end == w.end && abs(row.y - w.y) < 1e-6 &&
   abs(row.height - w.height) < 1e-6 && abs(row.advance - w.advance) < 1e-6
  testing.expectf(t, same, "%s: row %d is %v, cold %v", label, i, row, w, loc = loc)
 }
}

@(private="file")
history_cold_comparisons :: proc(t: ^testing.T) {
 r, ok := rig_open(t)
 if !ok {return}
 defer rig_close(t, r)
 a, layout := &r.a, &r.a.history_layout

 // Split CRLF after the dirty notifications were cleared.
 first := history_start(t, a)
 history_append(t, a, first, "a\r")
 for _ in 0 ..< 12 {append_row(t, a, "neighbor")}
 testing.expect(t, embedded_prepare(a))
 history_matches_cold(t, a, "trailing CR", layout.anchor, true)
 history_append(t, a, first, "\nb")
 testing.expect(t, clear_dirty(a))
 testing.expect(t, embedded_prepare(a))
 history_matches_cold(t, a, "split CRLF, notifications cleared", layout.anchor, true)

 // Empty rows, grown across every kind of break.
 gaps := history_start(t, a)
 for chunk in ([]string{"\n", "\n", "x\r", "\n", "\r", "\n", "y\r", "z"}) {
  history_append(t, a, gaps, chunk)
  testing.expect(t, embedded_prepare(a))
  history_matches_cold(t, a, "empty rows", layout.anchor, true)
 }

 // Held position while following is off, then following again. Start from the bottom by
 // scrolling, so this does not depend on what follow did before.
 _, _ = embedded_scroll(a, 110, 100, -10000)
 changed, hit := embedded_scroll(a, 110, 100, 90)
 testing.expect(t, changed && hit && !a.follow)
 held := layout.anchor
 history_append(t, a, first, " more")
 append_row(t, a, "after")
 testing.expect(t, embedded_prepare(a))
 history_matches_cold(t, a, "anchored", held, false)
 _, _ = embedded_scroll(a, 110, 100, -10000)
 append_row(t, a, "followed")
 testing.expect(t, embedded_prepare(a))
 testing.expect(t, a.follow)
 history_matches_cold(t, a, "follow", layout.anchor, true)

 // Widths that wrap; cuts must stay on cluster boundaries. Then another font size.
 wide := history_start(t, a)
 history_append(t, a, wide, "é😀漢字abc é😀漢字abc é😀漢字abc")
 width, height, editor := layout.pane_width, layout.history_height, layout.editor_height
 for w in ([]f64{24, 40, 90, width}) {
  history_set_pane_metrics(layout, height, editor, w)
  history_append(t, a, wide, "é")
  testing.expect_value(t, history_refresh(a, a.editor_font_size), text.Error.None)
  history_matches_cold(t, a, "width", layout.anchor, true, true)
 }
 for size in ([]f64{23, DEFAULT_FONT_SIZE}) {
  gen := layout.gen
  testing.expect_value(t, history_refresh(a, size), text.Error.None)
  testing.expect(t, layout.gen != gen, "a font change kept the old measurements")
  history_matches_cold(t, a, "font", layout.anchor, true, true)
 }

 // Another controller reuses the same entry ids for different content.
 other: composer.Controller
 if !testing.expect_value(t, composer.controller_init(&other, composer.config_default()), .None) {return}
 defer composer.controller_destroy(&other)
 for content in ([]string{"other\r\nrows", "é\n\nz", "tail"}) {
  id, err := composer.controller_start_stream(&other)
  testing.expect(t, err == .None)
  found, aerr := composer.controller_append_by_id(&other, id, content)
  testing.expect(t, found && aerr == .None)
 }
 a.controller = &other
 testing.expect(t, embedded_prepare(a))
 testing.expect_value(t, len(layout.chunks), 3)
 history_matches_cold(t, a, "replaced controller", layout.anchor, true)
 // Back to the rig's controller before other is destroyed.
 a.controller = &r.c
 testing.expect(t, embedded_prepare(a))
 history_matches_cold(t, a, "restored controller", layout.anchor, true)
}

// A dirty id that cannot be stored must force every entry to be looked at, never leave one stale.
@(private="file")
history_refused_dirty_id :: proc(t: ^testing.T) {
 r, ok := rig_open(t)
 if !ok {return}
 defer rig_close(t, r)
 a, layout := &r.a, &r.a.history_layout
 id := history_start(t, a)
 history_append(t, a, id, "row")
 for _ in 0 ..< 8 {append_row(t, a, "neighbor")}
 testing.expect(t, embedded_prepare(a))
 refusing := History_Test_Allocator{backing = a.allocator, fail = true}
 delete(a.dirty_ids)
 a.dirty_ids = make([dynamic]u64, mem.Allocator{history_test_allocate, &refusing})
 history_append(t, a, id, " grown")
 testing.expect(t, refusing.calls > 0 && len(a.dirty_ids) == 0 && a.dirty_all && a.history_rebuild)
 testing.expect(t, embedded_prepare(a))
 history_matches_cold(t, a, "refused dirty id", layout.anchor, true)
 delete(a.dirty_ids)
 a.dirty_ids = make([dynamic]u64, a.allocator)
}

@(private="file")
history_clean_work_regression :: proc(t: ^testing.T, count: int) {
 r, ok := rig_open(t)
 if !ok {return}
 defer rig_close(t, r)
 ids := make([]u64, count)
 defer delete(ids)
 for &id in ids {
  id = history_start(t, &r.a)
  history_append(t, &r.a, id, "row")
 }
 testing.expect(t, embedded_prepare(&r.a))
 layout := &r.a.history_layout
 layout.work = {}
 testing.expect(t, embedded_prepare(&r.a))
 testing.expect(t, layout.work.scanned == 0 && layout.work.measured == 0)
 testing.expect_value(t, embedded_insert(&r.a, "draft", ime.MISSING), Edit_Outcome.Applied)
 layout.work = {}
 testing.expect(t, embedded_prepare(&r.a))
 testing.expect(t, layout.work.scanned == 0 && layout.work.measured == 0)
 // One entry far above the pane grows: it alone is scanned and nothing is measured.
 history_append(t, &r.a, ids[count / 2], "x")
 testing.expect(t, clear_dirty(&r.a))
 layout.work = {}
 testing.expect(t, embedded_prepare(&r.a))
 testing.expectf(t, layout.work.scanned == u64(len("rowx")) && layout.work.measured == 0, "n=%d: %v", count, layout.work)
 for id in ids {history_append(t, &r.a, id, "y")}
 layout.work = {}
 testing.expect(t, embedded_prepare(&r.a))
 testing.expectf(t, layout.work.scanned == u64(count * len("rowy") + 1) && layout.work.measured <= 8 * u64(len("rowxy")), "n=%d many: %v", count, layout.work)
 testing.expect(t, history_changed(&r.a))
 layout.work = {}
 testing.expect(t, embedded_prepare(&r.a))
 testing.expectf(t, layout.work.scanned == 0 && layout.work.measured == 0, "n=%d changed: %v", count, layout.work)
}

// Every allocation of a refresh refused in turn: the offset, anchor and selection stay
// and the retry equals a cold view. Nothing leaks.
@(private="file")
history_late_failure_regression :: proc(t: ^testing.T, count: int) {
 witnessed := 0
 for fail_at in 1 ..= 200 {
  track: mem.Tracking_Allocator
  mem.tracking_allocator_init(&track, context.allocator)
  defer mem.tracking_allocator_destroy(&track)
  // lifetime: the layout keeps a pointer to counting until rig_close below destroys it.
  counting := History_Test_Allocator{backing = mem.tracking_allocator(&track)}
  r, ok := rig_open(t)
  if !ok {return}
  a, layout := &r.a, &r.a.history_layout
  history_layout_destroy(layout)
  history_layout_init(layout, mem.Allocator{history_test_allocate, &counting})
  testing.expect(t, embedded_layout(a, 100, 50, 300, 201))
  ids := make([]u64, count)
  defer delete(ids)
  for &id in ids {
   id = history_start(t, a)
   history_append(t, a, id, "row")
  }
  testing.expect(t, embedded_prepare(a))
  // A small step, so that the changed entries stay inside the pane.
  _, hit := embedded_scroll(a, 110, 100, 10)
  testing.expect(t, hit)
  for id in ids[count - 2:] {history_append(t, a, id, "x\nmore")}
  anchor, scroll, state := layout.anchor, layout.scroll_y, a.history
  counting.calls, counting.fail_at = 0, fail_at
  success := embedded_prepare(a)
  reached := counting.calls >= fail_at
  counting.fail_at = 0
  if !success {
   witnessed += 1
   testing.expect(t, layout.anchor == anchor && layout.scroll_y == scroll && a.history == state && a.history_pending)
   testing.expect(t, embedded_prepare(a))
   history_matches_cold(t, a, "late failure retry", layout.anchor, a.follow)
  }
  rig_close(t, r)
  testing.expect_value(t, len(track.allocation_map), 0)
  testing.expect_value(t, len(track.bad_free_array), 0)
  if !reached {break}
 }
 testing.expect(t, witnessed > 0)
}

@(private="file")
split_crlf_anchor_regression :: proc(t: ^testing.T, suffix: string, full: bool) {
 r, ok := rig_open(t)
 if !ok {return}
 defer rig_close(t, r)
 id := history_start(t, &r.a)
 history_append(t, &r.a, id, "a\r")
 for _ in 0 ..< 20 {append_row(t, &r.a, "neighbor")}
 testing.expect(t, embedded_prepare(&r.a))
 layout := &r.a.history_layout
 _, _ = embedded_scroll(&r.a, 110, 100, 10000)
 rows := history_shown(t, &r.a)
 if !testing.expect(t, len(rows) >= 3) {delete(rows); return}
 first, empty := rows[0].height, rows[1].height
 delete(rows)
 target := first + empty * 0.5
 changed, hit := embedded_scroll(&r.a, 110, 100, layout.scroll_y - target)
 testing.expect(t, changed && hit && !r.a.follow)
 testing.expect(t, layout.anchor.valid && layout.anchor.pos == sh.Pos{int(id), 2} && layout.anchor.inset > 0)
 inset, scroll := layout.anchor.inset, layout.scroll_y
 if full {
  found, aerr := composer.controller_append_by_id(&r.c, id, suffix)
  testing.expect(t, found && aerr == .None && history_changed(&r.a))
 } else {
  history_append(t, &r.a, id, suffix)
 }
 fail := History_Test_Allocator{backing = layout.allocator, fail = true}
 original := layout.allocator
 layout.allocator = {procedure = history_test_allocate, data = &fail}
 testing.expect(t, !embedded_prepare(&r.a))
 layout.allocator = original
 testing.expect(t, layout.anchor.pos == sh.Pos{int(id), 2})
 near(t, layout.scroll_y, scroll)
 testing.expect(t, embedded_prepare(&r.a))
 testing.expect(t, layout.anchor.valid && layout.anchor.pos == sh.Pos{int(id), 3})
 near(t, layout.anchor.inset, inset)
 after := history_shown(t, &r.a)
 defer delete(after)
 testing.expect(t, len(after) > 1 && after[0].start == 3 && after[0].clip_top == 0 && after[0].clip_bottom > 0)
 near(t, layout.scroll_y, first + inset)
}

@(private="file")
split_crlf_regression :: proc(t: ^testing.T, count: int) {
 r, ok := rig_open(t)
 if !ok {return}
 defer rig_close(t, r)
 for _ in 0 ..< count {
  id := history_start(t, &r.a)
  history_append(t, &r.a, id, "a\r")
  testing.expect(t, embedded_prepare(&r.a))
  history_append(t, &r.a, id, "\nb")
  testing.expect(t, embedded_prepare(&r.a))
  finished, done := finish_by_id(&r.a, id)
  testing.expect(t, finished && done)
 }
 layout := &r.a.history_layout
 if !testing.expect_value(t, len(layout.chunks), count) {return}
 for c in layout.chunks {
  v, _ := stream.stream_entry_at(&r.c.history, uint(c.entry))
  end, next, last := sh.next_line(v.content, c, c.start)
  testing.expect(t, c.lines == 2 && end == 1 && next == 3 && !last && c.end == 4)
 }
}

@(test)
history_incremental_matches_cold :: proc(t: ^testing.T) {
 for n in ([3]int{100, 500, 1000}) {history_clean_work_regression(t, n)}
 for n in ([2]int{3, 100}) {history_late_failure_regression(t, n)}
 split_crlf_anchor_regression(t, "\nb", false)
 split_crlf_anchor_regression(t, "\n", false)
 split_crlf_anchor_regression(t, "\nb", true)
 split_crlf_anchor_regression(t, "\n", true)
 split_crlf_regression(t, 1)
 split_crlf_regression(t, 100)
 history_cold_comparisons(t)
 history_refused_dirty_id(t)
}
