#+build darwin
#+test
package composer_native

// Embedded panes in a host window. Expected coordinates are literals or widths
// the test shapes itself.

import "base:runtime"
import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import composer ".."
import rich "../../rich"
import rp "../../rich_paint"
import rich_commands "../../rich_commands"
import rl "../../rich_layout"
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

// lifetime: user is the test's Recording, which outlives each synchronous embedded_paint.
@(private="file")
record_fill :: proc(user: rawptr, rect, clip: gm.Rect, rgba: [4]f32) -> bool {
 _, err := append(&(^Recording)(user).fills, Fill{rect, rgba})
 return err == nil
}

@(private="file")
// lifetime: user is the test's Recording; recording_destroy releases every run it accepted.
record_text :: proc(user: rawptr, value: string, x, top, height, size: f64, clip: gm.Rect, rgba: [4]f32) -> bool {
 copied, cerr := strings.clone(value)
 if cerr != nil {return false}
 if _, err := append(&(^Recording)(user).runs, Run{copied, x, top, height, size}); err != nil {
  delete(copied)
  return false
 }
 return true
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
 text: string, // owned by allocator
 allocator: mem.Allocator, // owns the Rig and text
 copy_refused: bool, // the last submission could not be copied
}

// The fixture allocation that was refused.
@(private="file")
Setup_Failure :: enum {None, Rig, Controller, Open, Lines, Whole, Ids, Long, Draft_Copy}

// lifetime: user is the Rig that owns this adapter; rig_close closes the adapter before freeing it.
@(private="file")
rig_submitted :: proc(user: rawptr, event: composer.Submitted) {
 r := (^Rig)(user)
 r.submitted += 1
 r.id = event.id
 delete(r.text, r.allocator)
 copied, err := strings.clone(event.text, r.allocator)
 r.copy_refused = err != nil
 r.text = "" if err != nil else copied
}

// A Rig with an open adapter. A failure releases whatever was made before it.
@(private="file")
rig_setup :: proc(allocator: mem.Allocator) -> (^Rig, Setup_Failure) {
 r, err := new(Rig, allocator)
 if err != nil || r == nil {return nil, .Rig}
 r.allocator = allocator
 if composer.controller_init(&r.c, composer.config_default()) != .None {free(r, allocator); return nil, .Controller}
 if !embedded_open(&r.a, &r.c, rig_submitted, r) {composer.controller_destroy(&r.c); free(r, allocator); return nil, .Open}
 return r, .None
}

// Body (100, 50, 300, 201) with a focused draft.
rig_open :: proc(t: ^testing.T) -> (r: ^Rig, ok: bool) {
 failure: Setup_Failure
 r, failure = rig_setup(context.allocator)
 if !testing.expectf(t, failure == .None, "setup: rig %v", failure) {return nil, false}
 testing.expect(t, embedded_layout(&r.a, 100, 50, 300, 201))
 testing.expect(t, embedded_set_focus(&r.a, true))
 testing.expect(t, embedded_prepare(&r.a))
 return r, true
}

rig_close :: proc(t: ^testing.T, r: ^Rig) {
 testing.expect(t, embedded_close(&r.a))
 composer.controller_destroy(&r.c)
 allocator := r.allocator
 delete(r.text, allocator)
 free(r, allocator)
}

// Thirty input lines.
@(private="file")
follow_draft :: proc(allocator: mem.Allocator) -> (string, Setup_Failure) {
 lines, err := strings.repeat("x\n", 29, allocator)
 if err != nil {return "", .Lines}
 defer delete(lines, allocator)
 whole, werr := strings.concatenate({lines, "x"}, allocator)
 if werr != nil {return "", .Whole}
 return whole, .None
}

@(private="file")
history_ids :: proc(count: int, allocator: mem.Allocator) -> ([]u64, Setup_Failure) {
 ids, err := make([]u64, count, allocator)
 if err != nil || len(ids) != count {return nil, .Ids}
 return ids, .None
}

@(private="file")
long_line :: proc(allocator: mem.Allocator) -> (string, Setup_Failure) {
 long, err := strings.repeat("abcdefghij", 20_000, allocator)
 if err != nil {return "", .Long}
 return long, .None
}

@(private="file")
draft_copy :: proc(source: string, allocator: mem.Allocator) -> (string, Setup_Failure) {
 draft, err := strings.clone(source, allocator)
 if err != nil {return "", .Draft_Copy}
 return draft, .None
}

// Every fixture allocation is refused alone: it is named, leaves nothing behind and succeeds
// when tried again.
@(private="file")
setup_refusals :: proc(t: ^testing.T) {
 track: mem.Tracking_Allocator
 mem.tracking_allocator_init(&track, context.allocator)
 defer mem.tracking_allocator_destroy(&track)
 // lifetime: the allocator below points at counting, which lives for this whole procedure.
 counting := History_Test_Allocator{backing = mem.tracking_allocator(&track)}
 allocator := mem.Allocator{history_test_allocate, &counting}
 refuse :: proc(counting: ^History_Test_Allocator, ordinal: int) {counting.calls, counting.fail_at = 0, ordinal}

 refuse(&counting, 1)
 r, failure := rig_setup(allocator)
 testing.expect_value(t, failure, Setup_Failure.Rig)
 testing.expect(t, r == nil && len(track.allocation_map) == 0)
 refuse(&counting, 0)
 r, failure = rig_setup(allocator)
 if !testing.expect_value(t, failure, Setup_Failure.None) {return}
 refuse(&counting, 1)
 rig_submitted(r, {id = 1, text = "refused"})
 testing.expect(t, r.copy_refused && r.text == "" && r.submitted == 1)
 refuse(&counting, 0)
 rig_submitted(r, {id = 2, text = "kept"})
 testing.expect(t, !r.copy_refused && r.text == "kept" && r.submitted == 2)
 rig_close(t, r)
 testing.expect_value(t, len(track.allocation_map), 0)

 for want, i in ([2]Setup_Failure{.Lines, .Whole}) {
  refuse(&counting, i + 1)
  whole, got := follow_draft(allocator)
  testing.expect_value(t, got, want)
  testing.expect(t, whole == "" && len(track.allocation_map) == 0)
 }
 refuse(&counting, 0)
 whole, got := follow_draft(allocator)
 testing.expect(t, got == .None && len(whole) == 59 && len(track.allocation_map) == 1)
 delete(whole, allocator)

 for count in ([3]int{100, 500, 1000}) {
  refuse(&counting, 1)
  ids, ids_got := history_ids(count, allocator)
  testing.expect_value(t, ids_got, Setup_Failure.Ids)
  testing.expect(t, ids == nil && len(track.allocation_map) == 0)
  refuse(&counting, 0)
  ids, ids_got = history_ids(count, allocator)
  testing.expect(t, ids_got == .None && len(ids) == count)
  delete(ids, allocator)
 }

 refuse(&counting, 1)
 long, long_got := long_line(allocator)
 testing.expect_value(t, long_got, Setup_Failure.Long)
 testing.expect(t, long == "" && len(track.allocation_map) == 0)
 refuse(&counting, 0)
 long, long_got = long_line(allocator)
 testing.expect(t, long_got == .None && len(long) == 200_000)
 delete(long, allocator)

 refuse(&counting, 1)
 draft, draft_got := draft_copy("draft", allocator)
 testing.expect_value(t, draft_got, Setup_Failure.Draft_Copy)
 testing.expect(t, draft == "" && len(track.allocation_map) == 0)
 refuse(&counting, 0)
 draft, draft_got = draft_copy("draft", allocator)
 testing.expect(t, draft_got == .None && draft == "draft")
 delete(draft, allocator)

 testing.expect_value(t, len(track.allocation_map), 0)
 testing.expect_value(t, len(track.bad_free_array), 0)
}

// Fills a recorder until its run list is full, so that the next run must grow it. Stops at the
// first refused transfer: nothing is then indexed and no loop waits for a length that cannot grow.
@(private="file")
recorder_seed :: proc(rec: ^Recording) -> bool {
 if !record_text(rec, "first", 0, 0, 1, 1, {}, {}) || len(rec.runs) == 0 {return false}
 for len(rec.runs) < cap(rec.runs) {if !record_text(rec, "fill", 0, 0, 1, 1, {}, {}) {return false}}
 return true
}

// A refused first list reservation, first clone or fill clone stops the seeding at once and leaves
// nothing behind.
@(private="file")
recorder_setup_refusals :: proc(t: ^testing.T) {
 // lifetime: track and both refusing allocators outlive every recording made in this procedure.
 track: mem.Tracking_Allocator
 mem.tracking_allocator_init(&track, context.allocator)
 defer mem.tracking_allocator_destroy(&track)
 tracked := mem.tracking_allocator(&track)
 Refused :: struct {list: bool, ordinal: int}
 for refused in ([3]Refused{{true, 1}, {false, 1}, {false, 2}}) {
  clones := History_Test_Allocator{backing = tracked}
  list := History_Test_Allocator{backing = tracked}
  target := &list if refused.list else &clones
  target.fail_at = refused.ordinal
  context.allocator = mem.Allocator{history_test_allocate, &clones}
  rec := Recording{runs = make([dynamic]Run, mem.Allocator{history_test_allocate, &list})}
  testing.expect(t, !recorder_seed(&rec))
  testing.expect_value(t, target.calls, refused.ordinal)
  recording_destroy(&rec)
  testing.expect_value(t, len(track.allocation_map), 0)
  testing.expect_value(t, len(track.bad_free_array), 0)
 }
}

// Refused growth of the run list strands no clone and changes no earlier run.
@(private="file")
recorder_refusal :: proc(t: ^testing.T) {
 track: mem.Tracking_Allocator
 mem.tracking_allocator_init(&track, context.allocator)
 defer mem.tracking_allocator_destroy(&track)
 context.allocator = mem.tracking_allocator(&track)
 // lifetime: rec.runs points at refusing until recording_destroy below.
 refusing := History_Test_Allocator{backing = context.allocator}
 rec := Recording{runs = make([dynamic]Run, mem.Allocator{history_test_allocate, &refusing})}
 defer recording_destroy(&rec)
 if !testing.expect(t, recorder_seed(&rec)) {return}
 count, live := len(rec.runs), len(track.allocation_map)
 refusing.fail = true
 testing.expect(t, !record_text(&rec, "stranded", 0, 0, 1, 1, {}, {}))
 testing.expect_value(t, len(track.allocation_map), live)
 if !testing.expect(t, count > 0 && len(rec.runs) == count) {return}
 testing.expect(t, rec.runs[0].value == "first" && rec.runs[count - 1].value != "stranded")
 refusing.fail = false
 testing.expect(t, record_text(&rec, "retried", 0, 0, 1, 1, {}, {}))
 testing.expect(t, len(rec.runs) == count + 1 && rec.runs[count].value == "retried")
 // One clone for the retry, and the grown list replaced the old one.
 testing.expect_value(t, len(track.allocation_map), live + 1)
 recording_destroy(&rec)
 testing.expect_value(t, len(track.allocation_map), 0)
 testing.expect_value(t, len(track.bad_free_array), 0)
}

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
 near(t, caret.x, 108) // The horizontal pane inset is eight points.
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
 expect_classes_released_whole(t, &r.a)
 setup_refusals(t)
 recorder_setup_refusals(t)
 recorder_refusal(t)
}

// Holds each allocation's size: a release must name its address and every byte.
@(private="file")
Class_Watch :: struct {
 backing: runtime.Allocator,
 live: map[rawptr]int,
 bad: int,
 refuse: bool,
 // Acquisitions and releases, with the address and size of the last of each.
 made, freed: int,
 made_at, freed_at: rawptr, // lifetime: addresses for comparison only, never dereferenced
 made_size, freed_size: int,
}

@(private="file")
class_watch_proc :: proc(
 data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int,
 old_memory: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
 w := (^Class_Watch)(data)
 if w.refuse && (mode == .Alloc || mode == .Alloc_Non_Zeroed) {return nil, .Out_Of_Memory}
 if mode == .Free && old_memory != nil {
  held, known := w.live[old_memory]
  if !known || held != old_size {w.bad += 1}
  delete_key(&w.live, old_memory)
  w.freed += 1
  w.freed_at, w.freed_size = old_memory, old_size
 }
 out, err := w.backing.procedure(w.backing.data, mode, size, alignment, old_memory, old_size, loc)
 if err == nil && (mode == .Alloc || mode == .Alloc_Non_Zeroed) && raw_data(out) != nil {
  w.live[raw_data(out)] = size
  w.made += 1
  w.made_at, w.made_size = raw_data(out), size
 }
 return out, err
}

// Wrapped and block rows leave the class buffer partly used; it is still released whole.
@(private="file")
expect_classes_released_whole :: proc(t: ^testing.T, a: ^Adapter) {
 o: rich_commands.Rich_Commands
 if !testing.expect_value(t, rich_commands.init(&o, "word word", nil), rich_commands.Error.None) {return}
 defer rich_commands.destroy(&o)
 wrapped, block: rl.Row
 wrapped.segment = {from = 0, to = 4}
 block.block = {present = true, value = 1}
 w := Class_Watch{backing = context.allocator, live = make(map[rawptr]int)}
 defer delete(w.live)
 owned := a.allocator
 defer a.allocator = owned
 a.allocator = {procedure = class_watch_proc, data = &w}
 cases := [][]rl.Row{{wrapped, wrapped, wrapped}, {wrapped, block, wrapped}, {block, block}}
 want := []int{1, 1, 0}
 for rows, i in cases {
  {
   classes, err := rp.classify_rows(&o.store, rows, a.allocator)
   testing.expect_value(t, err, rp.Error.None)
   testing.expectf(t, len(classes) == want[i], "case %d: %d classes", i, len(classes))
   for c in classes {testing.expect(t, c.bytes == wrapped.segment && !c.sized)}
   delete(classes)
  }
  testing.expectf(t, w.bad == 0 && len(w.live) == 0, "case %d: bad %d live %d", i, w.bad, len(w.live))
 }
 w.refuse = true
 classes, err := rp.classify_rows(&o.store, cases[0], a.allocator)
 testing.expect(t, err == .Out_Of_Memory && len(classes) == 0 && len(w.live) == 0, "a refused buffer yields nothing")
 w.refuse = false
 expect_preparation_releases_classes(t, a, &w)
}

// Stands in for the painter: it inspects the parameters while the class buffer is live.
// lifetime: watch points at the caller's Class_Watch, which outlives the synchronous call.
@(private="file")
Prepare_Probe :: struct {
 watch: ^Class_Watch,
 rows: int,
 calls: int,
 result: rp.Error,
}

@(private="file")
probe_prepare :: proc(probe: ^Prepare_Probe, view: rl.View, params: ^rp.Panel_Params) -> (rp.Panel_Handle, rp.Error) {
 t := (^testing.T)(context.user_ptr)
 probe.calls += 1
 classes := params.meta.classes
 _, live := probe.watch.live[raw_data(classes)]
 testing.expect(t, live, "the classes are live during preparation")
 want := [2]rp.Segment_Class{
  {line = 0, bytes = {from = 0, to = 4}, sized = true},
  {line = 0, bytes = {from = 5, to = 9}, sized = false},
 }
 testing.expect_value(t, len(classes), len(want))
 if len(classes) == len(want) {
  testing.expect_value(t, classes[0], want[0])
  testing.expect_value(t, classes[1], want[1])
 }
 testing.expect(t, len(classes) < probe.rows, "fewer classes than rows")
 testing.expect_value(t, params.meta.selection, rp.Selection_Mode.Native)
 testing.expect_value(t, len(params.meta.edits), 0)
 testing.expect(t, params.content_key == view.inputs.content_key && params.font_key == view.inputs.font_key)
 // A nonzero handle: the caller must not pass it on together with an error.
 return rp.Panel_Handle{index = 1}, probe.result
}

// The helper draw_frame uses releases the whole class buffer when preparation fails and succeeds.
@(private="file")
expect_preparation_releases_classes :: proc(t: ^testing.T, a: ^Adapter, w: ^Class_Watch) {
 store: rich.Rich_Store
 rich.store_init(&store)
 defer rich.store_destroy(&store)
 _, serr := rich.add_span(&store, rich.Rich_Span{from = 0, to = 4, font_size = rich.Opt(f32){true, 28}}, 9)
 if !testing.expect_value(t, serr, rich.Error.None) {return}
 o: rich_commands.Rich_Commands
 if !testing.expect_value(t, rich_commands.init(&o, "word word", &store), rich_commands.Error.None) {return}
 defer rich_commands.destroy(&o)
 first, second, block: rl.Row
 first.segment = {from = 0, to = 4}
 second.segment = {from = 5, to = 9}
 block.block = {present = true, value = 1}
 rows := []rl.Row{first, first, block, second, second}
 view := rl.View{rows = rows, inputs = {content_key = 7, font_key = 9}}
 pane := Pane{100, 50, 300, 100}
 context.user_ptr = t
 for result in ([2]rp.Error{.Metal, .None}) {
  probe := Prepare_Probe{watch = w, rows = len(rows), result = result}
  made, freed, bad := w.made, w.freed, w.bad
  probe_range :: proc(_: ^Prepare_Probe, v: rl.View, _: ^rp.Panel_Params) -> ([2]int, rp.Error) {
   return {0, len(v.rows)}, .None
  }
  handle, ok := prepare_rich_panel(a, &o, view, pane, &probe, probe_range, probe_prepare)
  testing.expect_value(t, probe.calls, 1)
  testing.expect_value(t, ok, result == .None)
  testing.expect_value(t, handle != rp.Panel_Handle{}, result == .None)
  testing.expect_value(t, w.made - made, 1)
  testing.expect_value(t, w.freed - freed, 1)
  testing.expect(t, w.freed_at == w.made_at, "the released address is the acquired one")
  testing.expect_value(t, w.made_size, len(rows) * size_of(rp.Segment_Class))
  testing.expect_value(t, w.freed_size, len(rows) * size_of(rp.Segment_Class))
  testing.expect_value(t, w.bad - bad, 0)
  testing.expect_value(t, len(w.live), 0)
 }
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
 whole, failure := follow_draft(context.allocator)
 if !testing.expectf(t, failure == .None, "setup: follow draft %v", failure) {return}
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

 testing.expect(t, !r.copy_refused)
 testing.expect_value(t, embedded_mark(&r.a, "に", {1, 0}, ime.MISSING), Edit_Outcome.Applied)
 testing.expect(t, embedded_set_focus(&r.a, false))
 testing.expect(t, !composer.controller_marked(&r.c))
 testing.expect_value(t, composer.controller_draft(&r.c), "A😀仮名に")
 testing.expect(t, embedded_set_focus(&r.a, true))
 undone, uerr = composer.controller_undo(&r.c)
 testing.expect(t, undone && uerr == .None)
 testing.expect_value(t, composer.controller_draft(&r.c), "A😀仮名")
}

@(test)
embedded_long_line_is_bounded :: proc(t: ^testing.T) {
 r, ok := rig_open(t)
 if !ok {return}
 defer rig_close(t, r)
 long, failure := long_line(context.allocator)
 if !testing.expectf(t, failure == .None, "setup: long line %v", failure) {return}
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
