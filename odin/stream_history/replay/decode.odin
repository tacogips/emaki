package main

import "core:mem"
import q "../../../vendor/raven/quint-odin"

// Decoded slices and strings borrow the driver's step allocator and trace.
Input :: struct { e, b, token, delta: int, extend: bool }
Pos_Expected :: struct { e, b: int }
Entry_Expected :: struct { text: []int, live: bool }
State_Expected :: struct { entries: []Entry_Expected, anchor, head: Pos_Expected, active, follow: bool, held, offset: int }
Shown :: struct { limit: int, copied: []int }
Action :: struct { op: string, inp: Input }
Expected :: struct { st: State_Expected, shown: Shown }

bad :: proc(detail: string) -> q.Decode_Error {
 return q.Decode_Fault{.Bad_Trace, detail, 0}
}

bounded :: proc(v: q.Value, lowest, highest: int) -> (n: int, err: q.Decode_Error) {
 n = q.expect_int(v, int) or_return
 if n < lowest || n > highest { return 0, bad("integer outside the history model bound") }
 return n, nil
}

decode_tokens :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
 list := q.expect_list(v) or_return
 if len(list) > 64 { return nil, bad("token list too long") }
 out = q.alloc_slice(int, len(list), a) or_return
 for item, i in list { out[i] = bounded(item, 1, 2) or_return }
 return out, nil
}

decode_pos :: proc(v: q.Value) -> (r: Pos_Expected, err: q.Decode_Error) {
 rec := q.expect_record(v) or_return
 q.require_exact_fields(rec, {"e", "b"}) or_return
 r.e = bounded(q.field_value(rec, "e"), 0, 1) or_return
 r.b = bounded(q.field_value(rec, "b"), 0, 16) or_return
 return r, nil
}

decode_state :: proc(v: q.Value, a: mem.Allocator) -> (r: State_Expected, err: q.Decode_Error) {
 rec := q.expect_record(v) or_return
 q.require_exact_fields(rec, {"entries", "anchor", "head", "active", "follow", "held", "cut", "top", "offset"}) or_return
 list := q.expect_list(q.field_value(rec, "entries")) or_return
 if len(list) > 2 { return r, bad("too many entries") }
 r.entries = q.alloc_slice(Entry_Expected, len(list), a) or_return
 for item, i in list {
  er := q.expect_record(item) or_return
  q.require_exact_fields(er, {"text", "live"}) or_return
  r.entries[i].text = decode_tokens(q.field_value(er, "text"), a) or_return
  r.entries[i].live = q.expect_bool(q.field_value(er, "live")) or_return
 }
 r.anchor = decode_pos(q.field_value(rec, "anchor")) or_return
 r.head = decode_pos(q.field_value(rec, "head")) or_return
 r.active = q.expect_bool(q.field_value(rec, "active")) or_return
 r.follow = q.expect_bool(q.field_value(rec, "follow")) or_return
 r.held = bounded(q.field_value(rec, "held"), 0, 3) or_return
 r.offset = bounded(q.field_value(rec, "offset"), 0, 32) or_return
 return r, nil
}

decode_input :: proc(v: q.Value) -> (r: Input, err: q.Decode_Error) {
 rec := q.expect_record(v) or_return
 q.require_exact_fields(rec, {"e", "b", "token", "delta", "extend"}) or_return
 r.e = bounded(q.field_value(rec, "e"), 0, 1) or_return
 r.b = bounded(q.field_value(rec, "b"), 0, 16) or_return
 r.token = bounded(q.field_value(rec, "token"), 0, 2) or_return
 r.delta = bounded(q.field_value(rec, "delta"), -3, 3) or_return
 r.extend = q.expect_bool(q.field_value(rec, "extend")) or_return
 return r, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
 q.require_exact_fields(row, {"op", "inp", "st", "pre", "shown"}) or_return
 r.op = q.expect_string(q.field_value(row, "op")) or_return
 switch r.op {
 case "init", "start", "submit", "append", "press", "drag", "release", "holdEnd", "wheel", "move", "selectAll", "lasso", "hop", "leave":
 case: return r, bad("unknown operation")
 }
 r.inp = decode_input(q.field_value(row, "inp")) or_return
 return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
 r.st = decode_state(q.field_value(row, "st"), a) or_return
 shown := q.expect_record(q.field_value(row, "shown")) or_return
 q.require_exact_fields(shown, {"limit", "copied"}) or_return
 r.shown.limit = bounded(q.field_value(shown, "limit"), 0, 32) or_return
 r.shown.copied = decode_tokens(q.field_value(shown, "copied"), a) or_return
 return r, nil
}
