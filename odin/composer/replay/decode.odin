package main

import "core:mem"
import q "../../../vendor/raven/quint-odin"

// Decoded slices and strings borrow the driver's step allocator and trace.
Input :: struct { kind, token, id: int, fail, flag: bool }
Entry :: struct { id: int, role: string, text: []int, live: bool }
State_Expected :: struct { kind: int, focus, mark: bool, draft: []int, entries: []Entry, next: int }
Result_Expected :: struct { status: string, matched, applied, event: bool, id: int, text: []int }
Action :: struct { op: string, inp: Input }
Expected :: struct { op: string, inp: Input, st, pre: State_Expected, res: Result_Expected }

bad :: proc(detail: string) -> q.Decode_Error {
 return q.Decode_Fault{.Bad_Trace, detail, 0}
}

bounded :: proc(v: q.Value, maximum: int) -> (n: int, err: q.Decode_Error) {
 n = q.expect_int(v, int) or_return
 if n < 0 || n > maximum { return 0, bad("integer outside composer model bound") }
 return n, nil
}

decode_tokens :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
 list := q.expect_list(v) or_return
 // A transcript entry can grow once per transition; cap allocation independently
 // of the JSON parser's own limits.
 if len(list) > 4096 { return nil, bad("token list too long") }
 out = q.alloc_slice(int, len(list), a) or_return
 for item, i in list {
  out[i] = bounded(item, 2) or_return
  if out[i] == 0 { return nil, bad("zero is not a text token") }
 }
 return out, nil
}

decode_input :: proc(v: q.Value) -> (r: Input, err: q.Decode_Error) {
 rec := q.expect_record(v) or_return
 q.require_exact_fields(rec, {"kind", "token", "id", "fail", "flag"}) or_return
 r.kind = bounded(q.field_value(rec, "kind"), 1) or_return
 r.token = bounded(q.field_value(rec, "token"), 2) or_return
 r.id = bounded(q.field_value(rec, "id"), 3) or_return
 r.fail = q.expect_bool(q.field_value(rec, "fail")) or_return
 r.flag = q.expect_bool(q.field_value(rec, "flag")) or_return
 return r, nil
}

decode_state :: proc(v: q.Value, a: mem.Allocator) -> (r: State_Expected, err: q.Decode_Error) {
 rec := q.expect_record(v) or_return
 q.require_exact_fields(rec, {"kind", "focus", "mark", "draft", "entries", "next"}) or_return
 r.kind = bounded(q.field_value(rec, "kind"), 1) or_return
 r.focus = q.expect_bool(q.field_value(rec, "focus")) or_return
 r.mark = q.expect_bool(q.field_value(rec, "mark")) or_return
 r.draft = decode_tokens(q.field_value(rec, "draft"), a) or_return
 if len(r.draft) > 1 { return r, bad("draft exceeds model bound") }
 list := q.expect_list(q.field_value(rec, "entries")) or_return
 if len(list) > 3 { return r, bad("too many entries") }
 r.entries = q.alloc_slice(Entry, len(list), a) or_return
 for item, i in list {
  er := q.expect_record(item) or_return
  q.require_exact_fields(er, {"id", "role", "text", "live"}) or_return
  r.entries[i].id = bounded(q.field_value(er, "id"), 2) or_return
  r.entries[i].role = q.expect_string(q.field_value(er, "role")) or_return
  if r.entries[i].role != "user" && r.entries[i].role != "assistant" { return r, bad("unknown role") }
  r.entries[i].text = decode_tokens(q.field_value(er, "text"), a) or_return
  r.entries[i].live = q.expect_bool(q.field_value(er, "live")) or_return
 }
 r.next = bounded(q.field_value(rec, "next"), 3) or_return
 return r, nil
}

decode_result :: proc(v: q.Value, a: mem.Allocator) -> (r: Result_Expected, err: q.Decode_Error) {
 rec := q.expect_record(v) or_return
 q.require_exact_fields(rec, {"status", "matched", "applied", "event", "id", "text"}) or_return
 r.status = q.expect_string(q.field_value(rec, "status")) or_return
 switch r.status {
 case "ok", "unfocused", "deferred", "empty", "bounded", "allocation", "submitted", "started":
 case: return r, bad("unknown result status")
 }
 r.matched = q.expect_bool(q.field_value(rec, "matched")) or_return
 r.applied = q.expect_bool(q.field_value(rec, "applied")) or_return
 r.event = q.expect_bool(q.field_value(rec, "event")) or_return
 r.id = bounded(q.field_value(rec, "id"), 3) or_return
 r.text = decode_tokens(q.field_value(rec, "text"), a) or_return
 return r, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
 q.require_exact_fields(row, {"op", "inp", "st", "pre", "res"}) or_return
 r.op = q.expect_string(q.field_value(row, "op")) or_return
 switch r.op {
 case "init", "kind", "focus", "mark", "edit", "submit", "start", "append", "finish":
 case: return r, bad("unknown operation")
 }
 r.inp = decode_input(q.field_value(row, "inp")) or_return
 return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
 action := decode_action(row, a) or_return
 r.op, r.inp = action.op, action.inp
 r.st = decode_state(q.field_value(row, "st"), a) or_return
 r.pre = decode_state(q.field_value(row, "pre"), a) or_return
 r.res = decode_result(q.field_value(row, "res"), a) or_return
 return r, nil
}
