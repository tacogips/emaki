// Replays mount.qnt traces through the production decisions. Inputs come from
// `last`. Recorded state and effect are only compared, never applied.
package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import d "../../../../odin/workspace_host/video/decisions"
import q "../../../../vendor/raven/quint-odin"

Run :: struct {
	s: d.State,
	effect: d.Effect,
	captures, wakes, abandons, released: u64,
}

unsigned :: proc(v: json.Value) -> (u64, bool) {
	if n, ok := v.(i64); ok {return u64(n), n >= 0}
	obj, ok := v.(q.Row)
	if !ok || len(obj) != 1 {return 0, false}
	text, parsed := obj["#bigint"].(string)
	if !parsed {return 0, false}
	n, fits := q.big_to_i128(q.Big_Int(text))
	if !fits || n < 0 || n > i128(max(u64)) {return 0, false}
	return u64(n), true
}

OPS := [9]string{"observe", "gate", "captureDone", "append", "encoded", "retire", "poll", "wake", "close"}

act :: proc(x: ^Run, r: q.Row) -> bool {
	last, ok := r["last"].(q.Row)
	// A closed input shape catches drift between the model and this driver.
	if !ok || len(last) != 10 {return false}
	op, named := last["op"].(string)
	if !named {return false}
	if op == "init" {
		x^ = {s = d.init()}
		return true
	}
	if op == "saturate" {
		x.s.epoch = max(u64) - 1
		x.effect = .None
		return true
	}
	in_: d.Input
	found := false
	for name, i in OPS {
		if name == op {in_.op, found = d.Op(i), true}
	}
	arg, numbered := unsigned(last["arg"])
	if !found || !numbered {return false}
	in_.generation = arg
	flags := [8]^bool{&in_.eligible, &in_.visible, &in_.current, &in_.clear, &in_.receipt, &in_.submitted, &in_.success, &in_.ok}
	names := [8]string{"eligible", "visible", "current", "clear", "receipt", "submitted", "success", "ok"}
	for name, i in names {
		value, present := last[name].(bool)
		if !present {return false}
		flags[i]^ = value
	}
	x.effect = d.step(&x.s, in_)
	#partial switch x.effect {
	case .Capture: x.captures += 1
	case .Wake: x.wakes += 1
	case .Abandon: x.abandons += 1
	case .Released, .Report_Discard: x.released += 1
	}
	return true
}

matches :: proc(x: ^Run, r: q.Row) -> bool {
	st, ok := r["st"].(q.Row)
	effect, named := r["effect"].(string)
	if !ok || !named || len(st) != 14 || effect != fmt.tprint(x.effect) {return false}
	numbers := [9]u64{x.s.epoch, x.s.generation, x.s.attempted, x.s.failed, x.s.capture, x.captures, x.wakes, x.abandons, x.released}
	labels := [9]string{"epoch", "generation", "attempted", "failed", "capture", "captures", "wakes", "abandons", "released"}
	for label, i in labels {
		value, valid := unsigned(st[label])
		if !valid || value != numbers[i] {return false}
	}
	bits := [4]bool{x.s.owed, x.s.woke, x.s.deferred, x.s.closing}
	bit_names := [4]string{"owed", "woke", "deferred", "closing"}
	for label, i in bit_names {
		value, valid := st[label].(bool)
		if !valid || value != bits[i] {return false}
	}
	region, valid := st["region"].(string)
	return valid && region == fmt.tprint(x.s.region)
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	// Every operation shares one action that reads the recorded inputs.
	m := q.Model(Run){selector = "op", matches = matches}
	m.actions = make(type_of(m.actions))
	defer delete(m.actions)
	for name in OPS {m.actions[name] = act}
	m.actions["init"] = act
	m.actions["saturate"] = act
	for file in os.args[1:] {
		x: Run
		if !q.replay(m, &x, file) {os.exit(1)}
		free_all(context.temp_allocator)
	}
	fmt.println("Replayed", len(os.args)-1, "traces")
}
