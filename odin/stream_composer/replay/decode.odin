package main

import "core:mem"
import q "../../../vendor/raven/quint-odin"

// No pointers into the per-step decoder survive an action. The longest
// generated payload fits 40 steps of four octets each; a copied span can
// additionally cross up to three entry separators.
Payload :: struct {n: int, data: [256]u8}
Message :: struct {id: u64,user,live: bool,body: Payload}
Log :: struct {n: int,items: [4]Message}
Pos :: struct {id,off: int}
View :: struct {
	rich,opened,focus,marked,sel_on: bool,
	epoch: int,
	draft,redo,clip: Payload,
	first,last: Pos,
	entries,events: Log,
}
Action :: struct {op: string,who,target,token,fault: int}
Outcome :: struct {changed: bool,receipt: int,failed: bool}
Expected :: struct {
	prev,owners: [2]View,
	outcome: Outcome,
	steps: int,
}

decode_action :: proc(row: q.Record,a: mem.Allocator) -> (r: Action,err: q.Decode_Error) {
	q.require_exact_fields(row,{"input","outcome","steps","prev","owners"}) or_return
	v := q.expect_record(q.field_value(row,"input")) or_return
	q.require_exact_fields(v,{"op","who","target","token","fault"}) or_return
	r.op = q.expect_string(q.field_value(v,"op")) or_return
	r.who = q.expect_int(q.field_value(v,"who"),int) or_return
	r.target = q.expect_int(q.field_value(v,"target"),int) or_return
	r.token = q.expect_int(q.field_value(v,"token"),int) or_return
	r.fault = q.expect_int(q.field_value(v,"fault"),int) or_return
	return
}

payload :: proc(v: q.Value) -> (r: Payload,err: q.Decode_Error) {
	l := q.expect_list(v) or_return
	if len(l)>len(r.data) {return {},q.Decode_Fault{.Overflow,"payload",0}}
	r.n = len(l)
	for b,i in l {r.data[i] = q.expect_int(b,u8) or_return}
	return
}

messages :: proc(v: q.Value) -> (r: Log,err: q.Decode_Error) {
	l := q.expect_list(v) or_return
	if len(l)>len(r.items) {return {},q.Decode_Fault{.Overflow,"messages",0}}
	r.n = len(l)
	for el,i in l {
		item := q.expect_record(el) or_return
		q.require_exact_fields(item,{"id","user","live","body"}) or_return
		m := &r.items[i]
		m.id = q.expect_int(q.field_value(item,"id"),u64) or_return
		m.user = q.expect_bool(q.field_value(item,"user")) or_return
		m.live = q.expect_bool(q.field_value(item,"live")) or_return
		m.body = payload(q.field_value(item,"body")) or_return
	}
	return
}

pos :: proc(v: q.Value) -> (r: Pos,err: q.Decode_Error) {
	item := q.expect_record(v) or_return
	q.require_exact_fields(item,{"id","off"}) or_return
	r.id = q.expect_int(q.field_value(item,"id"),int) or_return
	r.off = q.expect_int(q.field_value(item,"off"),int) or_return
	return
}

views :: proc(v: q.Value) -> (r: [2]View,err: q.Decode_Error) {
	l := q.expect_list(v) or_return
	if len(l)!=2 {return {},q.Decode_Fault{.Bad_Trace,"owner count",0}}
	for el,i in l {
		item := q.expect_record(el) or_return
		q.require_exact_fields(item,{"rich","opened","epoch","focus","marked","draft","redo","entries","events","selOn","first","last","clip"}) or_return
		s := &r[i]
		s.rich = q.expect_bool(q.field_value(item,"rich")) or_return
		s.opened = q.expect_bool(q.field_value(item,"opened")) or_return
		s.marked = q.expect_bool(q.field_value(item,"marked")) or_return
		s.focus = q.expect_bool(q.field_value(item,"focus")) or_return
		s.sel_on = q.expect_bool(q.field_value(item,"selOn")) or_return
		s.epoch = q.expect_int(q.field_value(item,"epoch"),int) or_return
		s.draft = payload(q.field_value(item,"draft")) or_return
		s.redo = payload(q.field_value(item,"redo")) or_return
		s.clip = payload(q.field_value(item,"clip")) or_return
		s.first = pos(q.field_value(item,"first")) or_return
		s.last = pos(q.field_value(item,"last")) or_return
		s.entries = messages(q.field_value(item,"entries")) or_return
		s.events = messages(q.field_value(item,"events")) or_return
	}
	return
}

decode_expected :: proc(row: q.Record,a: mem.Allocator) -> (r: Expected,err: q.Decode_Error) {
	r.prev = views(q.field_value(row,"prev")) or_return
	r.owners = views(q.field_value(row,"owners")) or_return
	r.steps = q.expect_int(q.field_value(row,"steps"),int) or_return
	v := q.expect_record(q.field_value(row,"outcome")) or_return
	q.require_exact_fields(v,{"changed","receipt","failed"}) or_return
	r.outcome.changed = q.expect_bool(q.field_value(v,"changed")) or_return
	r.outcome.failed = q.expect_bool(q.field_value(v,"failed")) or_return
	r.outcome.receipt = q.expect_int(q.field_value(v,"receipt"),int) or_return
	return
}
