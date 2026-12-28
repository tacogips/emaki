#+build darwin
#+test
package composer_native

// The wrapped history as a user sees it: rows, selection, keys and copy.
// Expected values are literals or widths the test shapes itself.

import "core:mem"
import "core:strings"
import "core:testing"
import composer ".."
import sh "../../stream_history"
import text "../../../vendor/gekko/text"

// An embedded adapter. It stays where it was opened.
@(private="file")
View_Rig :: struct {c: composer.Controller, a: Adapter}

// The history pane is the upper half: (0, 0, width, 100.5) for this height.
@(private="file")
VIEW_HEIGHT :: 201.0

@(private="file")
view_submitted :: proc(user: rawptr, event: composer.Submitted) {}

@(private="file")
view_open :: proc(t: ^testing.T, r: ^View_Rig, width: f64 = 300, allocator := context.allocator) -> bool {
 if !testing.expect(t, composer.controller_init(&r.c, composer.config_default()) == .None) {return false}
 if !testing.expect(t, embedded_open(&r.a, &r.c, view_submitted, nil, allocator)) {
  composer.controller_destroy(&r.c)
  return false
 }
 testing.expect(t, embedded_layout(&r.a, 0, 0, width, VIEW_HEIGHT))
 testing.expect(t, embedded_set_focus(&r.a, true))
 testing.expect(t, embedded_prepare(&r.a))
 return true
}

@(private="file")
view_close :: proc(t: ^testing.T, r: ^View_Rig) {
 testing.expect(t, embedded_close(&r.a))
 composer.controller_destroy(&r.c)
}

@(private="file")
add :: proc(t: ^testing.T, a: ^Adapter, value: string, finish := true) -> u64 {
 id, err, accepted := start_stream(a)
 testing.expect(t, accepted && err == .None)
 if len(value) > 0 {more(t, a, id, value)}
 if finish {
  finished, done := finish_by_id(a, id)
  testing.expect(t, finished && done)
 }
 return id
}

@(private="file")
more :: proc(t: ^testing.T, a: ^Adapter, id: u64, value: string) {
 found, err, ran := append_by_id(a, id, value)
 testing.expect(t, found && ran && err == .None)
}

@(private="file")
prepare :: proc(t: ^testing.T, a: ^Adapter, loc := #caller_location) {
 testing.expect(t, embedded_prepare(a), "prepare", loc = loc)
}

@(private="file")
advance_of :: proc(t: ^testing.T, a: ^Adapter, value: string) -> f64 {
 m, err := text.font_measure(&a.history_layout.font, value)
 testing.expect_value(t, err, text.Error.None)
 return m.advance
}

// The window point of a position, in the middle of its row.
@(private="file")
point :: proc(t: ^testing.T, a: ^Adapter, pos: sh.Pos, loc := #caller_location) -> (f64, f64) {
 caret, ok := history_caret(a, pos)
 testing.expect(t, ok, "no caret", loc = loc)
 return caret.x + 0.1, caret.y + caret.height / 2
}

@(private="file")
select :: proc(t: ^testing.T, a: ^Adapter, from, to: sh.Pos, loc := #caller_location) {
 x, y := point(t, a, from, loc)
 testing.expect(t, history_press(a, x, y, false), "press", loc = loc)
 x, y = point(t, a, to, loc)
 testing.expect(t, history_drag(a, x, y) && history_release(a, x, y), "drag", loc = loc)
 testing.expect_value(t, a.history.anchor, from, loc = loc)
 testing.expect_value(t, a.history.head, to, loc = loc)
}

// lifetime: value is owned by the Board until board_destroy.
@(private="file")
Board :: struct {value: string, writes: int}

@(private="file")
board_write :: proc(user: rawptr, value: string) -> bool {
 b := (^Board)(user)
 copied, err := strings.clone(value)
 if err != nil {return false}
 delete(b.value)
 b.value, b.writes = copied, b.writes + 1
 return true
}

@(private="file")
expect_copy :: proc(t: ^testing.T, a: ^Adapter, want: string, loc := #caller_location) {
 board: Board
 defer delete(board.value)
 copied, err := history_copy(a, &board, board_write)
 testing.expect(t, copied && err == .None, "copy", loc = loc)
 testing.expect_value(t, board.value, want, loc = loc)
}

// The selection boxes of the first visible row that has any.
@(private="file")
Box_Probe :: struct {a: ^Adapter, lo, hi: sh.Pos, boxes: [dynamic][2]f64, first: [2]f64, count: int, ok: bool}

@(private="file")
box_row :: proc(user: rawptr, r: Row_View) -> bool {
 p := (^Box_Probe)(user)
 if !history_boxes(p.a, r, p.lo, p.hi, &p.boxes) {p.ok = false; return false}
 for box in p.boxes {
  if p.count == 0 {p.first = box}
  p.count += 1
 }
 return true
}

@(private="file")
first_box :: proc(t: ^testing.T, a: ^Adapter) -> (box: [2]f64, count: int) {
 lo, hi, _ := sh.selected(a.history)
 p := Box_Probe{a = a, lo = lo, hi = hi, ok = true}
 defer delete(p.boxes)
 testing.expect(t, history_visit(a, &p, box_row) && p.ok)
 return p.first, p.count
}

@(test)
history_wraps_by_hand :: proc(t: ^testing.T) {
 r: View_Rig
 if !view_open(t, &r) {return}
 defer view_close(t, &r)
 a := &r.a
 width := advance_of(t, a, "alpha ") + advance_of(t, a, "beta") + 0.5
 testing.expect(t, embedded_layout(a, 0, 0, width + 2 * PANE_PAD, VIEW_HEIGHT))
 content := "alpha beta gamma"
 add(t, a, content)
 prepare(t, a)
 rows := history_shown(t, a)
 defer delete(rows)
 if !testing.expect_value(t, len(rows), 2) {return}
 testing.expect_value(t, content[rows[0].start:rows[0].end], "alpha beta ")
 testing.expect_value(t, content[rows[1].start:rows[1].end], "gamma")
 testing.expect_value(t, rows[1].y, rows[0].y + rows[0].height)
 // Only the trailing space may hang over the edge.
 testing.expect(t, rows[0].advance <= width + advance_of(t, a, " ") && rows[1].advance <= width)
}

@(test)
history_mixed_text :: proc(t: ^testing.T) {
 r: View_Rig
 if !view_open(t, &r) {return}
 defer view_close(t, &r)
 a := &r.a
 width := advance_of(t, a, "日本語の文") + 0.5
 testing.expect(t, embedded_layout(a, 0, 0, width + 2 * PANE_PAD, VIEW_HEIGHT))
 japanese := "日本語の文章を折り返して表示する"
 add(t, a, japanese)
 prepare(t, a)
 {
  rows := history_shown(t, a)
  defer delete(rows)
  testing.expect(t, len(rows) > 1)
  at := 0
  for row in rows {
   testing.expect(t, row.start == at && row.end > at && row.end % 3 == 0, "a row holds whole characters")
   testing.expect(t, row.advance <= width)
   at = row.end
  }
  testing.expect_value(t, at, len(japanese))
 }
 testing.expect(t, embedded_layout(a, 0, 0, 600, VIEW_HEIGHT))
 add(t, a, "a\tb")
 add(t, a, "x\u2028y")
 add(t, a, "e\u0301z")
 prepare(t, a)
 origin, ok := history_caret(a, {1, 0})
 after, bok := history_caret(a, {1, 2})
 if !testing.expect(t, ok && bok) {return}
 testing.expect(t, abs(after.x - origin.x - advance_of(t, a, "a   ")) < 0.01, "b stands at the fourth column")
 item, err := history_chunk_layout(a, 2)
 if !testing.expect_value(t, err, text.Error.None) {return}
 testing.expect_value(t, item.lines[0].dmap.display, "x\ufffdy")
 select(t, a, {2, 0}, {2, 5})
 expect_copy(t, a, "x\u2028y")
 // Half a cluster shades and copies differently: the box is the whole cluster.
 select(t, a, {3, 0}, {3, 3})
 whole, _ := first_box(t, a)
 a.history.head = {3, 1}
 half, _ := first_box(t, a)
 testing.expect(t, whole[1] > whole[0])
 testing.expect_value(t, half, whole)
}

@(test)
history_selection_survives_output :: proc(t: ^testing.T) {
 r: View_Rig
 if !view_open(t, &r) {return}
 defer view_close(t, &r)
 a := &r.a
 first := add(t, a, "first line", false)
 second := add(t, a, "second", false)
 prepare(t, a)
 select(t, a, {0, 2}, {1, 3})
 expect_copy(t, a, "rst line\nsec")
 before := a.history
 more(t, a, second, " grows")
 prepare(t, a)
 expect_copy(t, a, "rst line\nsec")
 more(t, a, first, " and more\nand a line")
 prepare(t, a)
 expect_copy(t, a, "rst line\nsec")
 add(t, a, "third")
 prepare(t, a)
 expect_copy(t, a, "rst line\nsec")
 testing.expect_value(t, a.history.anchor, before.anchor)
 testing.expect_value(t, a.history.head, before.head)
}

@(test)
history_highlight_covers_clusters :: proc(t: ^testing.T) {
 r: View_Rig
 if !view_open(t, &r) {return}
 defer view_close(t, &r)
 a := &r.a
 id := add(t, a, "e", false)
 prepare(t, a)
 select(t, a, {0, 0}, {0, 1})
 plain, n := first_box(t, a)
 testing.expect_value(t, n, 1)
 testing.expect(t, plain[1] - plain[0] > 0)
 more(t, a, id, "\u0301")
 prepare(t, a)
 box, count := first_box(t, a)
 testing.expect_value(t, count, 1)
 testing.expect(t, box[1] - box[0] >= advance_of(t, a, "e") - 0.01, "the selected letter keeps a box")
 expect_copy(t, a, "e")
}

@(test)
history_drag_holds_the_view :: proc(t: ^testing.T) {
 r: View_Rig
 if !view_open(t, &r) {return}
 defer view_close(t, &r)
 a, layout := &r.a, &r.a.history_layout
 for _ in 0 ..< 40 {add(t, a, "row")}
 prepare(t, a)
 testing.expect_value(t, layout.scroll_y, sh.index_limit(&layout.index))
 testing.expect(t, history_press(a, 20, 90, false))
 pressed, offset := a.history.head, layout.scroll_y
 for _ in 0 ..< 20 {add(t, a, "row")}
 prepare(t, a)
 testing.expect_value(t, layout.scroll_y, offset)
 testing.expect(t, history_drag(a, 20, 90))
 testing.expect_value(t, a.history.head, pressed)
 testing.expect_value(t, layout.scroll_y, offset)
 testing.expect(t, history_release(a, 20, 90))
 testing.expect(t, !a.history.follow, "output arrived, so the view is no longer at the end")
 add(t, a, "row")
 prepare(t, a)
 testing.expect_value(t, layout.scroll_y, offset)
 testing.expect(t, history_wheel(a, 100000))
 testing.expect(t, a.history.follow)
 // The pane holds its left and top edge, not its right and bottom edge.
 pane, shown := history_pane_rect(a)
 testing.expect(t, shown)
 testing.expect(t, history_press(a, pane.x, pane.y, false) && history_release(a, pane.x, pane.y), "left and top edge")
 testing.expect(t, !history_press(a, pane.x + pane.w, pane.y, false), "right edge")
 testing.expect(t, !history_press(a, pane.x, pane.y + pane.h, false), "bottom edge")
 add(t, a, "row")
 prepare(t, a)
 testing.expect_value(t, layout.scroll_y, sh.index_limit(&layout.index))
}

@(test)
history_keys_walk :: proc(t: ^testing.T) {
 r: View_Rig
 if !view_open(t, &r) {return}
 defer view_close(t, &r)
 a := &r.a
 add(t, a, "ab e\u0301\r\n日本")
 add(t, a, "\tz")
 prepare(t, a)
 stops := []sh.Pos{{0, 0}, {0, 1}, {0, 2}, {0, 3}, {0, 6}, {0, 8}, {0, 11}, {0, 14}, {1, 0}, {1, 1}, {1, 2}}
 a.history.active = true
 for want in stops[1:] {
  testing.expect(t, history_key(a, .Right, false))
  testing.expect_value(t, a.history.head, want)
 }
 testing.expect(t, history_key(a, .Right, false))
 testing.expect_value(t, a.history.head, stops[len(stops) - 1])
 #reverse for want in stops[:len(stops) - 1] {
  testing.expect(t, history_key(a, .Left, false))
  testing.expect_value(t, a.history.head, want)
 }
 testing.expect(t, history_key(a, .Left, false))
 testing.expect_value(t, a.history.head, sh.Pos{0, 0})
 testing.expect(t, history_key(a, .End, false))
 testing.expect_value(t, a.history.head, sh.Pos{0, 6})
 testing.expect(t, history_key(a, .Home, true))
 expect_copy(t, a, "ab e\u0301")
 // Wrapped rows: "aaaa " and "bbbb" of one line, then the next entry.
 width := advance_of(t, a, "aaaa ") + 0.5
 testing.expect(t, embedded_layout(a, 0, 0, width + 2 * PANE_PAD, VIEW_HEIGHT))
 add(t, a, "aaaa bbbb")
 add(t, a, "cc")
 prepare(t, a)
 sh.place(&a.history, {2, 0}, false)
 a.history_goal = {}
 for want in ([]sh.Pos{{2, 5}, {3, 0}}) {
  testing.expect(t, history_key(a, .Down, false))
  testing.expect_value(t, a.history.head, want)
 }
 for want in ([]sh.Pos{{2, 5}, {2, 0}}) {
  testing.expect(t, history_key(a, .Up, false))
  testing.expect_value(t, a.history.head, want)
 }
}

@(test)
history_resize_keeps_the_top :: proc(t: ^testing.T) {
 r: View_Rig
 if !view_open(t, &r) {return}
 defer view_close(t, &r)
 a, layout := &r.a, &r.a.history_layout
 for _ in 0 ..< 20 {add(t, a, "one two three four five six seven eight nine ten eleven twelve")}
 prepare(t, a)
 testing.expect(t, history_wheel(a, -200))
 testing.expect(t, !a.history.follow && layout.anchor.valid)
 held := layout.anchor.pos
 for width in ([]f64{140, 90, 420}) {
  testing.expect(t, embedded_layout(a, 0, 0, width, VIEW_HEIGHT))
  prepare(t, a)
  rows := history_shown(t, a)
  defer delete(rows)
  if !testing.expect(t, len(rows) > 0) {return}
  top := rows[0]
  testing.expectf(t, top.entry == held.entry && top.start <= held.byte && held.byte <= top.end,
   "width %v: top row %v:%v..%v lost %v", width, top.entry, top.start, top.end, held)
  testing.expect_value(t, layout.anchor.pos, held)
 }
}

@(test)
history_cache_is_bounded :: proc(t: ^testing.T) {
 track: mem.Tracking_Allocator
 mem.tracking_allocator_init(&track, context.allocator)
 defer mem.tracking_allocator_destroy(&track)
 b: Bare
 if !bare_open(t, &b, .Code, mem.tracking_allocator(&track)) {return}
 defer bare_close(&b)
 a, layout := &b.a, &b.a.history_layout
 source, serr := strings.repeat("x\n", 50_000)
 if !testing.expect(t, serr == nil) {return}
 defer delete(source)
 add(t, a, source)
 history_set_pane_metrics(layout, 100, 0, 0)
 testing.expect_value(t, history_refresh(a, 14), text.Error.None)
 rows := history_shown(t, a)
 delete(rows)
 worst, bytes := 0, i64(0)
 heaviest := u64(0)
 // Up through the whole history in long steps, then on in short ones.
 for step in 0 ..< 700 {
  delta := -(f64(2500) * layout.row) / 25 if step < 500 else 3 * layout.row
  history_wheel(a, delta)
  layout.work = {}
  testing.expect_value(t, history_refresh(a, 14), text.Error.None)
  shown := history_shown(t, a)
  delete(shown)
  first, top := history_first_visible(layout)
  visible := 0
  for i := first; i < len(layout.chunks) && top - layout.scroll_y < layout.history_height; i += 1 {
   visible += 1
   top += layout.chunks[i].height
  }
  worst = max(worst, len(layout.cache) - visible)
  heaviest = max(heaviest, layout.work.measured)
  bytes = max(bytes, track.current_memory_allocated)
 }
 testing.expectf(t, worst <= 2, "%v chunks cached beyond the visible ones", worst)
 testing.expectf(t, heaviest <= 2 * 64, "one prepare measured %v bytes", heaviest)
 testing.expectf(t, bytes < 4 << 20, "%v tracked bytes", bytes)
}

// ---- refusals --------------------------------------------------------------------------

@(private="file")
Refusal :: struct {
 t: ^testing.T,
 a: ^Adapter,
 f: ^History_Test_Allocator,
}

// What a refused operation must leave as it was.
@(private="file")
Kept :: struct {state: sh.State, offset: f64, pick, labels: bool}

@(private="file")
kept :: proc(a: ^Adapter) -> Kept {
 _, pick := history_pick(a)
 return {a.history, a.history_layout.scroll_y, pick, history_hop_active(a)}
}

// Refuses the first, then the second allocation of run and so on, until run
// completes without meeting a refusal. reset restores the start between tries.
@(private="file")
refuse_each :: proc(r: Refusal, name: string, reset: proc(r: Refusal), run: proc(r: Refusal) -> bool) {
 refused := 0
 for k := 1; k < 2000; k += 1 {
  reset(r)
  before := kept(r.a)
  r.f.calls, r.f.fail_at = 0, k
  done := run(r)
  met := r.f.calls >= k
  r.f.fail_at = 0
  if !done {
   refused += 1
   testing.expectf(r.t, met, "%s failed without a refusal", name)
   testing.expectf(r.t, kept(r.a) == before, "%s: allocation %v changed the state", name, k)
   reset(r)
   testing.expectf(r.t, run(r), "%s: no retry after allocation %v", name, k)
  }
  if !met {
   testing.expectf(r.t, done, "%s does not succeed", name)
   testing.expectf(r.t, refused > 0, "%s: no refusal was seen", name)
   return
  }
 }
 testing.expectf(r.t, false, "%s never completes", name)
}

// No layout shapes, no selection, no overlay.
@(private="file")
reset_cold :: proc(r: Refusal) {
 a := r.a
 history_overlay_free(a)
 a.history.anchor, a.history.head, a.history.held, a.history.active = {}, {}, .None, false
 clear(&a.history_cuts)
 history_cache_clear(&a.history_layout)
}

@(private="file")
run_press :: proc(r: Refusal) -> bool {
 if !history_press(r.a, 20, 5, false) {return false}
 history_end_hold(r.a)
 return true
}

@(private="file")
reset_selected :: proc(r: Refusal) {
 reset_cold(r)
 testing.expect(r.t, history_select_all(r.a))
}

@(private="file")
run_copy :: proc(r: Refusal) -> bool {
 board: Board
 defer delete(board.value)
 copied, _ := history_copy(r.a, &board, board_write)
 return copied && board.value == "alpha beta\ngamma delta"
}

@(private="file")
run_hop :: proc(r: Refusal) -> bool {
 return history_hop_start(r.a) && history_hop_active(r.a)
}

// A stroke around both rows.
@(private="file")
run_lasso :: proc(r: Refusal) -> bool {
 a := r.a
 if !history_press(a, 1, 1, false, true) {return false}
 _ = history_drag(a, 280, 1)
 _ = history_drag(a, 280, 90)
 _ = history_release(a, 1, 90)
 testing.expect(r.t, a.history.held == .None && !a.history_lasso.drawing, "the stroke ends")
 _, picked := history_pick(a)
 return picked
}

@(private="file")
reset_dirty :: proc(r: Refusal) {
 reset_cold(r)
 mark_dirty(r.a, 0)
 r.a.dirty_all = true
}

@(private="file")
run_refresh :: proc(r: Refusal) -> bool {
 if history_refresh(r.a, r.a.editor_font_size) != .None {return false}
 shown := 0
 return history_visit(r.a, &shown, proc(user: rawptr, row: Row_View) -> bool {return true})
}

@(test)
history_refusals :: proc(t: ^testing.T) {
 f := History_Test_Allocator{backing = context.allocator}
 r: View_Rig
 if !view_open(t, &r, 300, mem.Allocator{history_test_allocate, &f}) {return}
 defer view_close(t, &r)
 add(t, &r.a, "alpha beta")
 add(t, &r.a, "gamma delta", false)
 prepare(t, &r.a)
 probe := Refusal{t, &r.a, &f}
 refuse_each(probe, "press", reset_cold, run_press)
 refuse_each(probe, "copy", reset_selected, run_copy)
 refuse_each(probe, "hop", reset_cold, run_hop)
 refuse_each(probe, "lasso", reset_cold, run_lasso)
 refuse_each(probe, "refresh", reset_dirty, run_refresh)
}
