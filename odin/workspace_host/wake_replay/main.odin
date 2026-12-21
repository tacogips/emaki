#+build darwin
package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import dec "../decision"
import win "../../../vendor/gekko/window"
import q "../../../vendor/raven/quint-odin"

Run :: struct {
	wake: dec.Wake,
	live, dispatch: bool,
	deliveries, now: u64,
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
	t, timed := unsigned(r["now"])
	busy, valid := r["busy"].(bool)
	op := r["op"].(string)
	if !valid || !ok || !timed || n >= len(tickets) || (n == 0) != (op == "init") {return false}
	// Only a sweep moves the model clock.
	if op != "sweep" && t != x.now {return false}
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
	case "sweep":
		x.now = t
		x.dispatch = dec.wake_sweep(&x.wake, tickets[n], x.live, x.now, busy)
		if x.dispatch {x.deliveries += 1}
	case: return false
	}
	return true
}

matches :: proc(x: ^Run, r: q.Row) -> bool {
	armed, a := unsigned(r["armed"])
	count, c := unsigned(r["deliveries"])
	now, t := unsigned(r["now"])
	return a && c && t && armed < len(tickets) && tickets[armed] == x.wake.ticket &&
	       x.wake.armed == (armed != 0) && count == x.deliveries && now == x.now &&
	       r["due"].(bool) == x.wake.due && r["live"].(bool) == x.live &&
	       r["dispatch"].(bool) == x.dispatch
}

// Unattended polling never renews Gekko's no-commit budget. Service keeps
// running every turn until the budget is gone, then the loop must stop with
// Stalled. renew injects the defect this control must reject.
STALL_STEP_NS :: i64(250_000_000)

stall :: proc(renew: bool) -> win.Failure {
	progress_ns, now_ns: i64
	armed := dec.Wake{ticket=tickets[1], armed=true}
	service_calls := 0
	for _ in 0 ..< 1000 {
		now_ns += STALL_STEP_NS
		expired := win.unattended_stall_expired(now_ns - progress_ns)
		action := win.unattended_turn_decide({live=true, stalled=expired})
		if action == .Exit {return .None}
		eligible := win.unattended_service_eligible({hook=true, enabled=true, init_ok=true,
		                                             loop_active=true, live=true, expired=expired})
		if action == .Stall {
			// Service ran every turn until the budget was gone, then stopped.
			if eligible || service_calls == 0 || now_ns <= win.UNATTENDED_STALL_NS {return .None}
			return .Stalled
		}
		if eligible {
			service_calls += 1
			// Sweeping with no due work and no submission is a poll, not progress.
			_ = dec.wake_sweep(&armed, tickets[1], true, 0, false)
			if renew {progress_ns = now_ns}
		}
	}
	return .None
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	if os.args[1] == "--stall" || os.args[1] == "--stall-renewed" {
		got := stall(os.args[1] == "--stall-renewed")
		fmt.println("Stall outcome",got)
		os.exit(0 if got == .Stalled else 1)
	}
	m := q.Model(Run){selector="op",matches=matches}
	m.actions = make(type_of(m.actions))
	defer delete(m.actions)
	for op in ([7]string{"init","arm","stop","cancel","fire","poll","sweep"}) {m.actions[op] = act}
	for file in os.args[1:] {
		x: Run
		if !q.replay(m,&x,file) {os.exit(1)}
	}
	fmt.println("Replayed",len(os.args)-1,"traces")
}
