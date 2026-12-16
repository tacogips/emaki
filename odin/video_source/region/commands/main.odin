package main

import "core:fmt"
import "core:mem"
import "core:os"
import d "../../decisions"
import q "../../../../vendor/raven/quint-odin"

Action :: struct {op: string, i,j,k: int}
Slot :: struct {phase,gen,stamp,route,cmd: int}
View :: struct {
	owner,cap,serial,display: int,
	disposed: bool,
	slots: [2]Slot,
	stages: [2]int,
	acquires,drops,imports,retires,binds,releases,publishes: int,
	status,cleanup: string,
	publish: bool,
}
State :: struct {
	v: View,
	slots: [2]d.Slot,
	keys,old,previous_owner: [2]d.Receipt,
	used: int,
}

init :: proc(st: ^State,a: Action) -> bool {
	st^ = {}
	st.v.status,st.v.cleanup = "Ok","Ok"
	return a == Action{op = "init"}
}

draw :: proc(st: ^State,a: Action) -> bool {
	v := &st.v
	if a.i < 1 || a.i > 2 || v.stages[a.i-1] > 1 || a.j < 0 || a.j > 6 ||
	   a.k == 0 || a.k < -2 || a.k > 2 {return false}
	switch d.preflight(a.j != 0,st.used,v.cap) {
	case .Input: v.status = "Input"; return true
	case .Full: v.status = "Full"; return true
	case .Ok:
	}
	if v.display == 0 {v.status = "Unavailable"; return true}
	v.acquires += 1
	defer v.drops += 1
	index := 0 if st.slots[0].phase == .Vacant else 1
	if index >= v.cap || st.slots[index].phase != .Vacant {return false}
	gen := st.slots[index].generation+1
	ticket := d.import_effect(gen,{session = u64(v.owner), sequence = u64(v.display)},u8(abs(a.k)),a.j != 1)
	if ticket.phase == .Vacant {v.status = "Mapping"; return true}
	st.used += 1
	v.imports += 1
	st.old[index] = st.keys[index]
	st.keys[index] = {u64(v.owner),gen,u32(index),ticket.stamp,ticket.route}
	errors := [7]string{"Input","Mapping","Ok","Ok","Dimensions","Device","Encoding"}
	v.status = errors[a.j]
	effect := d.region_effect(ticket.phase,v.status == "Ok",a.j == 2)
	ticket.phase = effect.phase
	if effect.bound {
		v.binds += 1
		v.slots[index].cmd = a.i
		v.stages[a.i-1] = 1
	}
	if effect.cancel {
		res := d.cancel_effect(ticket.phase,a.k > 0)
		ticket.phase = res.phase
		if res.retired {
			st.used -= 1
			v.retires += 1
		} else {
			v.cleanup = "Phase"
		}
	}
	st.slots[index] = ticket
	return true
}

fresh :: proc(st: ^State,key: d.Receipt) -> bool {
	return key.stamp.session == u64(st.v.owner) && st.v.display != 0 &&
	       key.stamp.sequence == u64(st.v.display) && !st.v.disposed
}

command :: proc(st: ^State,a: Action) -> bool {
	if a.i < 1 || a.i > 2 || a.j < 2 || a.j > 5 || a.k != 0 {return false}
	stage := &st.v.stages[a.i-1]
	if a.j == 2 || a.j == 5 {
		if stage^ != 1 {return false}
	} else if stage^ != 2 {return false}
	if a.j == 2 {
		for slot,n in st.v.slots {
			if slot.cmd != a.i {continue}
			key := st.keys[n]
			if d.receipt_gate(u64(st.v.owner),st.slots[:st.v.cap],key,.Current) != .Ok || !fresh(st,key) {return false}
		}
	}
	stage^ = a.j
	return true
}

observe :: proc(st: ^State,a: Action) -> bool {
	v := &st.v
	n := a.i
	if n < 0 || n >= v.cap || a.j < 0 || a.j > 4 || a.k != 0 {return false}
	key := st.keys[n]
	if key.generation == 0 {return false}
	switch a.j {
	case 1:
		key = st.old[n]
		if key.generation == 0 {key.owner = u64(v.owner)}
	case 2: key.owner -= 1
	case 3: key.stamp.sequence += 1
	case 4: key.route = 3-key.route
	}
	op := d.Operation.Current
	if a.op == "discard" {op = .Discard}
	if a.op == "poll" {op = .Poll}
	switch d.receipt_gate(u64(v.owner),st.slots[:v.cap],key,op) {
	case .Owner: v.status = "Owner"; return true
	case .Duplicate: v.status = "Duplicate"; return true
	case .Stale: v.status = "Stale"; return true
	case .Phase: v.status = "Phase"; return true
	case .Ok:
	}
	phase := st.slots[n].phase
	cmd := v.slots[n].cmd
	stage := 0
	if cmd != 0 {stage = v.stages[cmd-1]}
	result: d.Poll_Effect
	switch op {
	case .Current:
		v.status = "Current" if fresh(st,key) else "Expired"
		return true
	case .Discard:
		result = d.cancel_effect(phase,phase == .Ready || stage == 5)
		if !result.retired {v.status = "Phase"}
	case .Poll:
		obs := d.Poll_Result.Pending
		if stage == 3 {obs = .Ok}
		if stage == 4 {obs = .GPU_Error}
		result = d.poll_effect(phase,obs,fresh(st,key))
		if obs == .Pending {v.status = "Pending"}
		if obs == .GPU_Error {v.status = "GPU_Error"}
	}
	st.slots[n].phase = result.phase
	if result.publishable {v.publishes += 1; v.publish = true}
	if result.retired {
		st.used -= 1
		v.retires += 1
		if cmd != 0 {
			v.slots[n].cmd = 0
			v.releases += 1
			if v.slots[1-n].cmd != cmd {v.stages[cmd-1] = 0}
		}
	}
	return true
}

apply :: proc(st: ^State,a: Action) -> bool {
	v := &st.v
	v.status,v.cleanup,v.publish = "Ok","Ok",false
	if a.op == "open" {
		if v.cap != 0 || a.i < 1 || a.i > 2 || a.j != 0 || a.k != 0 {return false}
		v.cap,v.disposed = a.i,false
		v.owner += 1
		// Keep the actual last receipt per slot, including its old stamp
		// and route. The next owner can legitimately reuse generation one.
		st.previous_owner = st.keys
		st.slots,st.keys,st.old = {},{},{}
		return true
	}
	if v.cap == 0 {return false}
	switch a.op {
	case "draw": return draw(st,a)
	case "command": return command(st,a)
	case "poll","discard","current": return observe(st,a)
	case "close":
		if st.used == 0 {v.cap,v.display = 0,0} else {v.status = "Busy"}
	case "show","seek","dispose","replace":
		if v.disposed && a.op != "replace" {return false}
		v.serial += 1
		v.display = v.serial if a.op == "show" || a.op == "replace" else 0
		v.disposed = a.op == "dispose"
	case: return false
	}
	return a.i == 0 && a.j == 0 && a.k == 0
}

step :: proc(st: ^State,a: Action) -> bool {
	if !apply(st,a) {return false}
	// Check the real retained keys in addition to the forged-owner action.
	// Owner rejection must precede range, generation, stamp and phase checks.
	if st.v.cap > 0 {
		for key in st.previous_owner {
			if key.generation == 0 {continue}
			for op in d.Operation {
				if d.receipt_gate(u64(st.v.owner),st.slots[:st.v.cap],key,op) != .Owner {return false}
			}
		}
	}
	for slot,n in st.slots {
		v := &st.v.slots[n]
		v.phase,v.gen = int(slot.phase),int(slot.generation)
		v.stamp,v.route = 0,0
		if slot.phase != .Vacant {v.stamp,v.route = int(slot.stamp.sequence),int(slot.route)}
	}
	return st.used == st.v.imports-st.v.retires
}

text :: proc(row: q.Record, name: string, alloc: mem.Allocator) -> (value: string, err: q.Decode_Error) {
	v := q.expect_string(q.require_field(row,name) or_return) or_return
	return fmt.aprintf("%s",v,allocator = alloc), {}
}

integer :: proc(row: q.Record, name: string) -> (value: int, err: q.Decode_Error) {
	return q.expect_int(q.require_field(row,name) or_return,int)
}

decode :: proc(row: q.Record, alloc: mem.Allocator) -> (a: Action, err: q.Decode_Error) {
	q.require_exact_fields(row,{"op","i","j","k","s","status","cleanup","publish"}) or_return
	a.op = text(row,"op",alloc) or_return
	a.i = integer(row,"i") or_return
	a.j = integer(row,"j") or_return
	a.k = integer(row,"k") or_return
	return a, {}
}

expected :: proc(row: q.Record, alloc: mem.Allocator) -> (e: View, err: q.Decode_Error) {
	s := q.expect_record(q.require_field(row,"s") or_return) or_return
	q.require_exact_fields(s,{"owner", "cap", "serial", "display", "disposed", "acquires", "drops", "imports", "retires", "binds", "releases", "publishes", "a", "b", "x", "y"}) or_return
	e.owner = integer(s,"owner") or_return
	e.cap = integer(s,"cap") or_return
	e.serial = integer(s,"serial") or_return
	e.display = integer(s,"display") or_return
	e.disposed = q.expect_bool(q.require_field(s,"disposed") or_return) or_return
	e.acquires = integer(s,"acquires") or_return
	e.drops = integer(s,"drops") or_return
	e.imports = integer(s,"imports") or_return
	e.retires = integer(s,"retires") or_return
	e.binds = integer(s,"binds") or_return
	e.releases = integer(s,"releases") or_return
	e.publishes = integer(s,"publishes") or_return
	e.status = text(row,"status",alloc) or_return
	e.cleanup = text(row,"cleanup",alloc) or_return
	e.publish = q.expect_bool(q.require_field(row,"publish") or_return) or_return
	e.stages[0] = integer(s,"x") or_return
	e.stages[1] = integer(s,"y") or_return
	for key,n in ([2]string{"a","b"}) {
		slot := q.expect_record(q.require_field(s,key) or_return) or_return
		q.require_exact_fields(slot,{"phase", "gen", "stamp", "route", "cmd"}) or_return
		e.slots[n].phase = integer(slot,"phase") or_return
		e.slots[n].gen = integer(slot,"gen") or_return
		e.slots[n].stamp = integer(slot,"stamp") or_return
		e.slots[n].route = integer(slot,"route") or_return
		e.slots[n].cmd = integer(slot,"cmd") or_return
	}
	return e, {}
}

compare :: proc(st: ^State,e: View,diffs: ^[dynamic]q.Field_Diff) -> bool {
	v := st.v
	if !q.check_field(diffs,"status",e.status,v.status) {return false}
	if !q.check_field(diffs,"cleanup",e.cleanup,v.cleanup) {return false}
	if !q.check_field(diffs,"publish",e.publish,v.publish) {return false}
	if !q.check_field(diffs,"owner",e.owner,v.owner) {return false}
	if !q.check_field(diffs,"cap",e.cap,v.cap) {return false}
	if !q.check_field(diffs,"serial",e.serial,v.serial) {return false}
	if !q.check_field(diffs,"display",e.display,v.display) {return false}
	if !q.check_field(diffs,"disposed",e.disposed,v.disposed) {return false}
	if !q.check_field(diffs,"acquires",e.acquires,v.acquires) {return false}
	if !q.check_field(diffs,"drops",e.drops,v.drops) {return false}
	if !q.check_field(diffs,"imports",e.imports,v.imports) {return false}
	if !q.check_field(diffs,"retires",e.retires,v.retires) {return false}
	if !q.check_field(diffs,"binds",e.binds,v.binds) {return false}
	if !q.check_field(diffs,"releases",e.releases,v.releases) {return false}
	if !q.check_field(diffs,"publishes",e.publishes,v.publishes) {return false}
	if !q.check_field(diffs,"stages[0]",e.stages[0],v.stages[0]) {return false}
	if !q.check_field(diffs,"stages[1]",e.stages[1],v.stages[1]) {return false}
	if !q.check_field(diffs,"slots[0].phase",e.slots[0].phase,v.slots[0].phase) {return false}
	if !q.check_field(diffs,"slots[0].gen",e.slots[0].gen,v.slots[0].gen) {return false}
	if !q.check_field(diffs,"slots[0].stamp",e.slots[0].stamp,v.slots[0].stamp) {return false}
	if !q.check_field(diffs,"slots[0].route",e.slots[0].route,v.slots[0].route) {return false}
	if !q.check_field(diffs,"slots[0].cmd",e.slots[0].cmd,v.slots[0].cmd) {return false}
	if !q.check_field(diffs,"slots[1].phase",e.slots[1].phase,v.slots[1].phase) {return false}
	if !q.check_field(diffs,"slots[1].gen",e.slots[1].gen,v.slots[1].gen) {return false}
	if !q.check_field(diffs,"slots[1].stamp",e.slots[1].stamp,v.slots[1].stamp) {return false}
	if !q.check_field(diffs,"slots[1].route",e.slots[1].route,v.slots[1].route) {return false}
	if !q.check_field(diffs,"slots[1].cmd",e.slots[1].cmd,v.slots[1].cmd) {return false}
	return true
}

cleanup :: proc(st: ^State) {}
name :: proc(a: Action) -> string {return a.op}
main :: proc() {
	driver := q.Driver(State,View,Action){
		name = "commands", decode_action = decode, decode_expected = expected,
		apply_init = init, apply_step = step, compare = compare, cleanup = cleanup, action_name = name,
	}
	os.exit(q.run_cli(driver))
}
