#+build darwin
#+test
package composer_native

// Embedded panes in a host window. Expected coordinates are literals or widths
// the test shapes itself.

import "core:math"
import "core:strings"
import "core:testing"
import composer ".."
import gm "../../../vendor/gekko/gpu"
import ime "../../../vendor/gekko/ime"
import text "../../../vendor/gekko/text"

@(private="file")
Fill :: struct {rect: gm.Rect, rgba: [4]f32}

@(private="file")
Run :: struct {value: string, x, top, height, size: f64}

@(private="file")
Recording :: struct {
 fills: [dynamic]Fill,
 runs: [dynamic]Run,
}

@(private="file")
record_fill :: proc(user: rawptr, rect, clip: gm.Rect, rgba: [4]f32) -> bool {
 _, err := append(&(^Recording)(user).fills, Fill{rect, rgba})
 return err == nil
}

@(private="file")
record_text :: proc(user: rawptr, value: string, x, top, height, size: f64, clip: gm.Rect, rgba: [4]f32) -> bool {
 copied, cerr := strings.clone(value)
 if cerr != nil {return false}
 _, err := append(&(^Recording)(user).runs, Run{copied, x, top, height, size})
 return err == nil
}

@(private="file")
recording_destroy :: proc(r: ^Recording) {
 for run in r.runs {delete(run.value)}
 delete(r.runs)
 delete(r.fills)
 r^ = {}
}

@(private="file")
paint :: proc(t: ^testing.T, a: ^Adapter, r: ^Recording, scale: f64) {
 recording_destroy(r)
 testing.expect(t, embedded_paint(a, {user = r, scale = scale, fill = record_fill, text = record_text}))
}

@(private="file")
Rig :: struct {
 c: composer.Controller,
 a: Adapter,
 submitted: int,
 id: u64,
 text: string,
}

@(private="file")
rig_submitted :: proc(user: rawptr, event: composer.Submitted) {
 r := (^Rig)(user)
 r.submitted += 1
 r.id = event.id
 delete(r.text)
 r.text = strings.clone(event.text)
}

// Body (100, 50, 300, 201) with a focused draft.
@(private="file")
rig_open :: proc(t: ^testing.T) -> (r: ^Rig, ok: bool) {
 r = new(Rig)
 if !testing.expect_value(t, composer.controller_init(&r.c, composer.config_default()), .None) {free(r); return nil, false}
 if !testing.expect(t, embedded_open(&r.a, &r.c, rig_submitted, r)) {composer.controller_destroy(&r.c); free(r); return nil, false}
 testing.expect(t, embedded_layout(&r.a, 100, 50, 300, 201))
 testing.expect(t, embedded_set_focus(&r.a, true))
 testing.expect(t, embedded_prepare(&r.a))
 return r, true
}

@(private="file")
rig_close :: proc(t: ^testing.T, r: ^Rig) {
 testing.expect(t, embedded_close(&r.a))
 composer.controller_destroy(&r.c)
 delete(r.text)
 free(r)
}

@(private="file")
near :: proc(t: ^testing.T, got, want: f64, loc := #caller_location) {
 testing.expectf(t, abs(got - want) < 1e-6, "got %v want %v", got, want, loc = loc)
}

// The history background is the first recorded fill.
@(private="file")
history_edge :: proc(r: ^Recording) -> f64 {
 return r.fills[0].rect.y + r.fills[0].rect.height
}

@(test)
embedded_panes_follow_body_origin :: proc(t: ^testing.T) {
 r, ok := rig_open(t)
 if !ok {return}
 defer rig_close(t, r)
 history, input, panes := sync_panes(&r.a)
 testing.expect(t, panes)
 testing.expect_value(t, history, Pane{100, 50, 300, 100.5})
 testing.expect_value(t, input.y, 150.5)
 caret, _, found := draft_caret_rect(&r.a, 0)
 testing.expect(t, found)
 near(t, caret.x, 106)
 near(t, caret.y, 156.5)
 testing.expect_value(t, route_pick(&r.a, 110, 150.4), r.a.history_target)
 testing.expect_value(t, route_pick(&r.a, 110, 150.6), r.a.editor_target)
 testing.expect(t, r.a.history_target != r.a.editor_target)
 _, hit := embedded_scroll(&r.a, 99, 60, -10)
 testing.expect(t, !hit)
 testing.expect(t, !embedded_input_hit(&r.a, 110, 150.4) && embedded_input_hit(&r.a, 110, 150.6))
 rec: Recording
 defer recording_destroy(&rec)
 paint(t, &r.a, &rec, 1)
 near(t, history_edge(&rec), 150)
 paint(t, &r.a, &rec, 2)
 near(t, history_edge(&rec), 150.5)
}

@(test)
embedded_rows_share_one_height :: proc(t: ^testing.T) {
 r, ok := rig_open(t)
 if !ok {return}
 defer rig_close(t, r)
 testing.expect_value(t, embedded_insert(&r.a, "a\nb", ime.MISSING), Edit_Outcome.Applied)
 caret, _, found := draft_caret_rect(&r.a, 2)
 testing.expect(t, found)
 near(t, caret.y, 176.5)
 near(t, caret.height, 20)
 upper, a_ok := draft_hit_test(&r.a, 106, 175)
 lower, b_ok := draft_hit_test(&r.a, 106, 178)
 testing.expect(t, a_ok && b_ok)
 testing.expect(t, upper.utf16_offset <= 1)
 testing.expect(t, lower.utf16_offset >= 2)
 rec: Recording
 defer recording_destroy(&rec)
 paint(t, &r.a, &rec, 2)
 found_b := false
 for run in rec.runs {
  if run.value != "b" {continue}
  found_b = true
  near(t, run.top, 176.5)
  near(t, run.height, 20)
 }
 testing.expect(t, found_b)
}

@(private="file")
append_row :: proc(t: ^testing.T, a: ^Adapter, chunk: string) {
 id, err, accepted := start_stream(a)
 testing.expect(t, accepted && err == .None)
 found, aerr, ran := append_by_id(a, id, chunk)
 testing.expect(t, ran && found && aerr == .None)
 finished, done := finish_by_id(a, id)
 testing.expect(t, finished && done)
}

@(test)
embedded_follow_and_anchor :: proc(t: ^testing.T) {
 r, ok := rig_open(t)
 if !ok {return}
 defer rig_close(t, r)
 line: text.Line
 testing.expect_value(t, text.line_init(&line, "row", "", 14), text.Error.None)
 row := text.line_metrics(&line).height
 text.line_destroy(&line)
 for _ in 0 ..< 40 {append_row(t, &r.a, "row")}
 testing.expect(t, embedded_prepare(&r.a))
 near(t, r.a.history_layout.scroll_y, 40 * row - 100.5)

 changed, hit := embedded_scroll(&r.a, 110, 100, 50)
 testing.expect(t, changed && hit && !r.a.follow)
 held := r.a.history_layout.scroll_y
 near(t, held, 40 * row - 150.5)
 append_row(t, &r.a, "row")
 testing.expect(t, embedded_prepare(&r.a))
 near(t, r.a.history_layout.scroll_y, held)

 _, _ = embedded_scroll(&r.a, 110, 100, -10000)
 testing.expect(t, r.a.follow)
 append_row(t, &r.a, "row")
 testing.expect(t, embedded_prepare(&r.a))
 near(t, r.a.history_layout.scroll_y, 42 * row - 100.5)

 // Thirty input lines: 600 points of content in a viewport of 100.5 - 12.
 lines := strings.repeat("x\n", 29)
 defer delete(lines)
 whole := strings.concatenate({lines, "x"})
 defer delete(whole)
 testing.expect_value(t, embedded_insert(&r.a, whole, ime.MISSING), Edit_Outcome.Applied)
 embedded_reveal(&r.a)
 near(t, r.a.editor_scroll_y, 511.5)
}

@(test)
embedded_preedit_and_submit :: proc(t: ^testing.T) {
 r, ok := rig_open(t)
 if !ok {return}
 defer rig_close(t, r)
 testing.expect_value(t, embedded_insert(&r.a, "A\U0001F600", ime.MISSING), Edit_Outcome.Applied)
 testing.expect_value(t, embedded_mark(&r.a, "かな", {2, 0}, ime.MISSING), Edit_Outcome.Applied)
 testing.expect_value(t, marked_of(&r.a), ime.Range{3, 2})
 testing.expect_value(t, len(composer.controller_draft(&r.c)), 5)
 marked_part, sub := substring_of(&r.a, {3, 2})
 testing.expect(t, sub && marked_part == "かな")
 result, err, accepted := submit(&r.a)
 testing.expect(t, accepted && err == .None && result == .Deferred)
 testing.expect_value(t, r.submitted, 0)

 testing.expect_value(t, embedded_insert(&r.a, "仮名", ime.MISSING), Edit_Outcome.Applied)
 testing.expect_value(t, len(composer.controller_draft(&r.c)), 11)
 testing.expect_value(t, marked_of(&r.a), ime.MISSING)
 result, err, accepted = submit(&r.a)
 testing.expect(t, accepted && err == .None && result == .Submitted)
 testing.expect_value(t, r.submitted, 1)
 testing.expect_value(t, r.id, u64(0))
 testing.expect_value(t, r.text, "A\U0001F600仮名")
 testing.expect_value(t, composer.controller_draft(&r.c), "")
 undone, uerr := composer.controller_undo(&r.c)
 testing.expect(t, undone && uerr == .None)
 testing.expect_value(t, len(composer.controller_draft(&r.c)), 11)

 draft := strings.clone(composer.controller_draft(&r.c))
 defer delete(draft)
 testing.expect_value(t, embedded_mark(&r.a, "に", {1, 0}, ime.MISSING), Edit_Outcome.Applied)
 testing.expect(t, embedded_set_focus(&r.a, false))
 testing.expect(t, !composer.controller_marked(&r.c))
 testing.expect_value(t, composer.controller_draft(&r.c), draft)
}

@(test)
embedded_long_line_is_bounded :: proc(t: ^testing.T) {
 r, ok := rig_open(t)
 if !ok {return}
 defer rig_close(t, r)
 long := strings.repeat("abcdefghij", 20_000)
 defer delete(long)
 testing.expect_value(t, len(long), 200_000)
 testing.expect_value(t, embedded_insert(&r.a, long, ime.MISSING), Edit_Outcome.Applied)
 rec: Recording
 defer recording_destroy(&rec)
 paint(t, &r.a, &rec, 2)
 painted := 0
 for run in rec.runs {
  line: text.Line
  testing.expect_value(t, text.line_init(&line, run.value, "", run.size), text.Error.None)
  width := text.line_metrics(&line).advance * 2
  text.line_destroy(&line)
  testing.expectf(t, width <= 8192 && !math.is_nan(width), "run of %d bytes is %v pixels wide", len(run.value), width)
  testing.expect(t, strings.has_prefix(long, run.value) && len(run.value) > 0)
  painted += 1
 }
 testing.expect(t, painted > 0)
}

@(private="file")
marked_of :: proc(a: ^Adapter) -> ime.Range {
 v, ok := embedded_snapshot(a)
 if !ok || !v.has_mark {return ime.MISSING}
 r, _ := ime.bytes_to_range(v.text, v.mark_lo, v.mark_hi)
 return r
}

@(private="file")
substring_of :: proc(a: ^Adapter, r: ime.Range) -> (string, bool) {
 v, ok := embedded_snapshot(a)
 if !ok {return "", false}
 lo, hi, rok := ime.range_to_bytes(v.text, r)
 if !rok || lo >= hi {return "", false}
 return v.text[lo:hi], true
}
