package main

// Drives the real stream, index, selection state and copy with the traces of
// ../history.qnt. A line is one point high. The native decision of
// history_follow_offset is not part of this replay: a following step seeks to
// the limit here.
import "core:os"
import sh ".."
import stream "../../stream"
import q "../../../vendor/raven/quint-odin"

State :: struct {
 s: stream.Stream,
 ix: sh.Index,
 st: sh.State,
 cuts: [dynamic]sh.Cut,
 ready: bool,
}

// The byte at which line n of the chunk starts, and whether that line exists.
line_start :: proc(s: ^State, c: sh.Chunk, n: int) -> (start, lines: int) {
 v, _ := stream.stream_entry_at(&s.s, uint(c.entry))
 at, count := c.start, 0
 start = c.start
 for {
  _, next, last := sh.next_line(v.content, c, at)
  if count <= n {start = at}
  count += 1
  if last {break}
  at = next
 }
 return start, count
}

measure :: proc(user: rawptr, chunk: int) -> (f64, bool) {
 s := (^State)(user)
 return f64(s.ix.chunks[chunk].lines), true
}

row_at :: proc(user: rawptr, chunk: int, y: f64) -> (sh.Pos, f64, f64, bool) {
 s := (^State)(user)
 c := s.ix.chunks[chunk]
 row := clamp(int(y), 0, c.lines - 1)
 start, _ := line_start(s, c, row)
 return {c.entry, start}, f64(row), 1, true
}

row_of :: proc(user: rawptr, chunk: int, pos: sh.Pos) -> (f64, f64, bool) {
 s := (^State)(user)
 c := s.ix.chunks[chunk]
 v, _ := stream.stream_entry_at(&s.s, uint(c.entry))
 at, row := c.start, 0
 for {
  _, next, last := sh.next_line(v.content, c, at)
  if last || pos.byte < next {break}
  at = next
  row += 1
 }
 return f64(row), 1, true
}

geometry :: proc(s: ^State) -> sh.Geometry {
 return {user = s, measure = measure, row_at = row_at, row_of = row_of}
}

frozen :: proc(s: ^State) -> bool {
 lo, hi, _ := sh.selected(s.st)
 return sh.freeze(&s.cuts, &s.s, lo, hi) == .None
}

// One prepare, as the adapter does it.
prepare :: proc(s: ^State, dirty: []u64) -> bool {
 if sh.index_sync(&s.ix, &s.s, dirty, false) != .None {return false}
 g := geometry(s)
 if !sh.following(s.st) {return sh.index_settle(&s.ix, g)}
 end := sh.index_measure_end(&s.ix, g) or_return
 sh.index_seek(&s.ix, sh.index_limit(&s.ix))
 s.ix.anchor = end
 return true
}

apply_init :: proc(s: ^State, a: Action) -> bool {
 if a.op != "init" {return false}
 stream.stream_init(&s.s)
 sh.index_init(&s.ix, context.allocator)
 s.cuts = make([dynamic]sh.Cut)
 s.ix.history_height = 3
 s.st.follow = true
 s.ready = true
 return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
 at := sh.Pos{a.inp.e, a.inp.b}
 dirty: [1]u64
 changed := 0
 switch a.op {
 case "start":
  if _, err := stream.stream_start_stream(&s.s); err != .None {return false}
 case "submit":
  if _, ok, err := stream.stream_submit_text(&s.s, "a"); !ok || err != .None {return false}
 case "append":
  text := "a" if a.inp.token == 1 else "\n"
  if ok, err := stream.stream_append_by_id(&s.s, u64(a.inp.e), text); !ok || err != .None {return false}
  dirty[0], changed = u64(a.inp.e), 1
 case "press":
  sh.press(&s.st, at, a.inp.extend)
  if !frozen(s) {return false}
 case "drag":
  if s.st.held == .Drag {
   sh.drag(&s.st, at)
   if !frozen(s) {return false}
  }
 case "release":
  if s.st.held == .Drag {sh.hold_end(&s.st, sh.index_at_end(&s.ix))}
 case "holdEnd":
  if s.st.held == .Lasso || s.st.held == .Hop {sh.hold_end(&s.st, sh.index_at_end(&s.ix))}
 case "wheel":
  if _, ok := sh.index_scroll(&s.ix, geometry(s), f64(a.inp.delta)); !ok {return false}
  sh.scrolled(&s.st, sh.index_at_end(&s.ix))
 case "move":
  sh.place(&s.st, at, a.inp.extend)
  if !frozen(s) {return false}
 case "selectAll":
  clear(&s.cuts)
  last := int(stream.stream_count(&s.s)) - 1
  v, found := stream.stream_entry_at(&s.s, uint(last))
  if !found {return false}
  sh.place(&s.st, {}, false)
  sh.place(&s.st, {last, len(v.content)}, true)
  if !frozen(s) {return false}
 case "lasso": sh.hold_begin(&s.st, .Lasso)
 case "hop": sh.hold_begin(&s.st, .Hop)
 case "leave": sh.leave(&s.st)
 case: return false
 }
 return prepare(s, dirty[:changed])
}

tokens_equal :: proc(text: string, tokens: []int) -> bool {
 if len(text) != len(tokens) {return false}
 for t, i in tokens {
  if text[i] != ('a' if t == 1 else '\n') {return false}
 }
 return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
 ok := true
 ok = q.check_field(diffs, "st.anchor.e", e.st.anchor.e, s.st.anchor.entry) && ok
 ok = q.check_field(diffs, "st.anchor.b", e.st.anchor.b, s.st.anchor.byte) && ok
 ok = q.check_field(diffs, "st.head.e", e.st.head.e, s.st.head.entry) && ok
 ok = q.check_field(diffs, "st.head.b", e.st.head.b, s.st.head.byte) && ok
 ok = q.check_field(diffs, "st.active", e.st.active, s.st.active) && ok
 ok = q.check_field(diffs, "st.follow", e.st.follow, s.st.follow) && ok
 ok = q.check_field(diffs, "st.held", e.st.held, int(s.st.held)) && ok
 ok = q.check_field(diffs, "st.offset", e.st.offset, int(s.ix.scroll_y)) && ok
 ok = q.check_field(diffs, "shown.limit", e.shown.limit, int(sh.index_limit(&s.ix))) && ok
 ok = q.check_field(diffs, "st.entries.length", len(e.st.entries), int(stream.stream_count(&s.s))) && ok
 copied := ""
 if stream.stream_count(&s.s) > 0 {
  lo, hi, _ := sh.selected(s.st)
  text, _, err := sh.copy_range(&s.s, lo, hi, s.cuts[:], context.temp_allocator)
  ok = q.check_field(diffs, "copy.error", sh.Error.None, err) && ok
  copied = text
 }
 ok = q.check_field(diffs, "shown.copied", true, tokens_equal(copied, e.shown.copied)) && ok
 return ok
}

action_name :: proc(a: Action) -> string {return a.op}

cleanup :: proc(s: ^State) {
 if !s.ready {return}
 delete(s.cuts)
 sh.index_destroy(&s.ix)
 stream.stream_destroy(&s.s)
}

main :: proc() {
 driver := q.Driver(State, Expected, Action){name = "history", decode_action = decode_action, decode_expected = decode_expected, apply_init = apply_init, apply_step = apply_step, compare = compare, action_name = action_name, cleanup = cleanup}
 os.exit(q.run_cli(driver))
}
