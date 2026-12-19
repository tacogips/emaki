package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:reflect"
import dec "../decision"
import q "../../../vendor/raven/quint-odin"

Run :: struct {
	panes, prior_panes: [2]dec.Pane,
	state, prior: dec.State,
	fx: dec.Outcome,
	// Only the decision is observable here. Native teardown separately
	// witnesses component destruction and the allocator freeing the box.
	releases: [2]int,
}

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

act :: proc(x: ^Run, row: q.Row) -> bool {
	op := row["op"].(string)
	id, id_ok := unsigned(row["id"])
	arg, arg_ok := integer(row["arg"])
	inc, inc_ok := unsigned(row["incarnation"])
	w, w_ok := unsigned(row["witness"])
	if !id_ok || !arg_ok || !inc_ok || !w_ok {return false}
	if op == "init" {
		if id != 0 || w != 0 || arg <= 0 || arg > i128(max(u64)) {return false}
		x.state = dec.init(x.panes[:], []u64{1,2}, 1)
		x.state.interval = u64(arg)
		x.panes[0].issued, x.panes[0].retired = inc, inc
		x.panes[0].bridge_gone = true
	}
	x.prior_panes = x.panes
	x.prior = x.state
	x.prior.panes = x.prior_panes[:]
	if op == "init" {return true}
	action, valid := reflect.enum_from_name(dec.Action,op)
	if !valid {return false}
	x.fx = dec.apply(&x.state,action,id,arg,inc,w)
	matched := x.fx.release == 0
	for p,j in x.panes {
		if x.fx.release == p.key {
			if matched {return false}
			matched = true
			x.releases[j] += 1
		}
		ready := !p.live && p.permitted && p.bridge_gone && !p.ime_pinned && p.x == 0 && p.y == 0 &&
		         x.state.authorization.key != p.key && x.state.callback_borrow.key != p.key
		if x.releases[j] != int(ready) || p.freed != ready {return false}
	}
	return matched
}

num :: proc(r: q.Row, name: string, actual: u64) -> bool {
	n,ok := unsigned(r[name])
	if !ok || n != actual {fmt.eprintln(name, "Odin",actual,"trace",n);return false}
	return true
}

flag :: proc(r: q.Row, name: string, actual: bool) -> bool {
	b,ok := r[name].(bool)
	if !ok || b != actual {fmt.eprintln(name, "Odin",actual,"trace",b);return false}
	return true
}

pane :: proc(v: json.Value, p: dec.Pane) -> bool {
	r,ok := v.(q.Row)
	return ok && len(r) == 12 && flag(r,"live",p.live) && num(r,"tier",u64(p.tier)) &&
	       num(r,"x",p.x) && num(r,"y",p.y) && num(r,"xInc",p.x_inc) && num(r,"yInc",p.y_inc) &&
	       num(r,"issued",p.issued) && num(r,"retired",p.retired) && flag(r,"permitted",p.permitted) &&
	       flag(r,"freed",p.freed) && flag(r,"imePinned",p.ime_pinned) && flag(r,"bridgeGone",p.bridge_gone)
}

authority :: proc(v: json.Value, a: dec.Authority) -> bool {
	r,ok := v.(q.Row)
	return ok && len(r) == 5 && num(r,"key",a.key) && num(r,"token",a.token) &&
	       num(r,"interval",a.interval) && num(r,"kind",a.kind) && flag(r,"blocked",a.blocked)
}

state :: proc(v: json.Value, s: ^dec.State) -> bool {
	r,ok := v.(q.Row)
	if !ok || len(r) != 16 {return false}
	panes,valid := r["panes"].(json.Array)
	if !valid || len(panes) != len(s.panes) {return false}
	for p,j in s.panes {if !pane(panes[j],p) {return false}}
	queue,list := r["queue"].(json.Array)
	if !list || len(queue) != s.count {return false}
	for e,j in s.queue[:s.count] {
		t,obj := queue[j].(q.Row)
		if !obj || len(t) != 5 || !num(t,"key",e.key) || !num(t,"token",e.token) ||
		    !num(t,"interval",e.interval) || !num(t,"button",e.button) || !num(t,"kind",e.kind) {return false}
	}
	return num(r,"selected",s.selected) && flag(r,"active",s.active) && flag(r,"stopped",s.stopped) &&
	       num(r,"press",s.press) && num(r,"lastPress",s.last_press) && flag(r,"terminated",s.terminated) &&
	       num(r,"held",s.held) && num(r,"token",s.token) && num(r,"offered",s.offered) &&
	       num(r,"offerToken",s.offer_token) && num(r,"lastToken",s.last_token) && num(r,"interval",s.interval) &&
	       authority(r["authorization"],s.authorization) && authority(r["callbackBorrow"],s.callback_borrow)
}

matches :: proc(x: ^Run, row: q.Row) -> bool {
	if !state(row["prior"],&x.prior) {fmt.eprintln("prior mismatch");return false}
	if !state(row["st"],&x.state) {fmt.eprintln("state mismatch");return false}
	f := x.fx
	r,ok := row["fx"].(q.Row)
	return ok && len(r) == 21 && num(r,"mount",f.mount) && num(r,"unmount",f.unmount) &&
	       num(r,"delivered",f.delivered) && num(r,"cancel",f.cancel) && num(r,"blur",f.blur) &&
	       num(r,"gain",f.gain) && num(r,"pair",f.pair) && num(r,"acquired",f.acquired) &&
	       num(r,"pin",f.pin) && flag(r,"limit",f.limit) && flag(r,"pressure",f.pressure) &&
	       num(r,"done",u64(f.done)) && num(r,"disposition",f.disposition) && flag(r,"acknowledge",f.acknowledge) &&
	       num(r,"release",f.release) && num(r,"controllerUp",f.controller_up) &&
	       num(r,"controllerCategory",f.controller_category) && flag(r,"intervalLimit",f.interval_limit) &&
	       num(r,"terminalDelivery",f.terminal_delivery) && flag(r,"terminalMissing",f.terminal_missing) &&
	       num(r,"offerCleanup",f.offer_cleanup)
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	m := q.Model(Run){selector="op",matches=matches}
	m.actions = make(type_of(m.actions))
	defer delete(m.actions)
	m.actions["init"] = act
	for action in dec.Action {m.actions[fmt.tprintf("%v", action)] = act}
	for file in os.args[1:] {
		x: Run
		if !q.replay(m,&x,file) {os.exit(1)}
	}
	fmt.println("Replayed",len(os.args)-1,"traces")
}
