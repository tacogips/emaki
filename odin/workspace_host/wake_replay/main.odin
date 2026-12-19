package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import dec "../decision"
import q "../../../vendor/raven/quint-odin"

Run :: struct {
	wake: dec.Wake,
	live, dispatch: bool,
	deliveries: u64,
}

// Each alternative changes exactly one identity field.
tickets := [5]dec.Wake_Ticket{{}, {9,1,1}, {10,1,1}, {9,2,1}, {9,1,2}}

integer :: proc(v: json.Value) -> (i128, bool) {
	if n,ok := v.(i64); ok {return i128(n), true}
	obj,ok := v.(q.Row)
	if !ok || len(obj) != 1 {return 0,false}
	text,parsed := obj["#bigint"].(string)
	if !parsed {return 0,false}
	return q.big_to_i128(q.Big_Int(text))
}

unsigned :: proc(v: json.Value) -> (u64, bool) {
	n, ok := integer(v)
	if !ok || n < 0 || n > i128(max(u64)) {return 0,false}
	return u64(n),true
}

act :: proc(x: ^Run, r: q.Row) -> bool {
	n, ok := unsigned(r["ticket"])
	busy, valid := r["busy"].(bool)
	op := r["op"].(string)
	if !valid || !ok || n >= len(tickets) || (n == 0) != (op == "init") {return false}
	x.dispatch = false
	switch op {
	case "init": x^ = {live=true}
	case "arm":
		if x.live {
			x.wake = {ticket=tickets[n], armed=true}
			x.deliveries = 0
		}
	case "stop", "cancel":
		if op == "stop" {x.live = false}
		x.wake = {}
	case "fire", "poll":
		x.dispatch = dec.wake_claim(&x.wake, tickets[n], x.live, op=="fire", busy)
		if x.dispatch {x.deliveries += 1}
	case: return false
	}
	return true
}

matches :: proc(x: ^Run, r: q.Row) -> bool {
	armed, a := unsigned(r["armed"])
	count, c := unsigned(r["deliveries"])
	return a && c && armed < len(tickets) && tickets[armed] == x.wake.ticket &&
	       x.wake.armed == (armed != 0) && count == x.deliveries &&
	       r["due"].(bool) == x.wake.due && r["live"].(bool) == x.live &&
	       r["dispatch"].(bool) == x.dispatch
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	m := q.Model(Run){selector="op",matches=matches}
	m.actions = make(type_of(m.actions))
	defer delete(m.actions)
	for op in ([6]string{"init","arm","stop","cancel","fire","poll"}) {m.actions[op] = act}
	for file in os.args[1:] {
		x: Run
		if !q.replay(m,&x,file) {os.exit(1)}
	}
	fmt.println("Replayed",len(os.args)-1,"traces")
}
