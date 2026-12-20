package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import dec "../decision"
import q "../../../vendor/raven/quint-odin"

State :: struct {
	pair, live, embed: bool,
	held: int,
	generation, queued: u64,
	requested, current, pending: int,
	manual, dragging: bool,
	viewport, camera: int,
}

number :: proc(v: json.Value) -> int {
	if n, ok := v.(i64); ok {return int(n)}
	if obj, ok := v.(q.Row); ok && len(obj) == 1 {
		if s, parsed := obj["#bigint"].(string); parsed {
			if n, valid := q.to_int(q.Big_Int(s)); valid {return n}
		}
	}
	return min(int)
}

act :: proc(s: ^State, r: q.Row) -> bool {
	switch r["op"].(string) {
	case "init":
		if "selected" in r {
			s^ = {embed=true}
		} else if "generation" in r {
			s^ = {pair=true, generation=1, live=true}
		} else {
			s^ = {viewport=1, camera=1}
		}
	case "press":
		d := number(r["button"])
		if !s.embed || s.held != 0 || (d != 1 && d != -1) {return false}
		s.held = d
	case "release":
		d := number(r["button"])
		if !s.embed || d < -1 || d > 1 {return false}
		s.current = int(dec.turn_embed(u32(s.current),2,s.held,d))
		s.held = 0
	case "hide":
		if !s.embed {return false}
		s.held = 0
	case "layout":
		s.viewport = number(r["viewport"])
		s.dragging = r["dragging"].(bool)
		if s.viewport != 1 && s.viewport != 2 {return false}
		if dec.refit_on_layout(s.manual, s.viewport != s.camera, s.dragging) {s.camera = s.viewport}
	case "navigate": s.manual, s.camera = true, 3
	case "fitNow": s.manual, s.dragging, s.camera = false, false, s.viewport
	case "queue":
		s.requested, s.queued = number(r["requested"]), s.generation
		if !s.live || s.requested < -1 || s.requested > 5 {return false}
	case "dispatch":
		if dec.accept_page(s.live, true, true, s.generation, s.queued, 1, 1, u32(s.requested), 5) {
			s.current = s.requested
		}
		s.requested, s.queued = 0, 0
	case "frame":
		delta := number(r["deltaArg"])
		if !s.live || (delta != 1 && delta != -1) || s.pending + delta < 0 {return false}
		s.pending += delta
	case "closePair":
		if dec.can_close_pair(2, 0, s.pending) {s.live = false}
	case "reopen":
		if s.live {return false}
		s.generation += 1
		s.live, s.current = true, 0
	case: return false
	}
	return true
}

matches :: proc(s: ^State, r: q.Row) -> bool {
	if s.embed {return s.current == number(r["selected"]) && s.held == number(r["held"])}
	if s.pair {
		return s.live == r["live"].(bool) && int(s.generation) == number(r["generation"]) &&
		       s.pending == number(r["pending"]) && s.current == number(r["current"]) &&
		       s.requested == number(r["requested"]) && int(s.queued) == number(r["queued"])
	}
	return s.manual == r["manual"].(bool) && s.dragging == r["dragging"].(bool) &&
	       s.camera == number(r["camera"]) && s.viewport == number(r["viewport"])
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	m := q.Model(State){selector="op",matches=matches}
	m.actions = make(type_of(m.actions))
	defer delete(m.actions)
	for op in ([]string{"init","press","release","hide","layout","navigate","fitNow","queue","dispatch","frame","closePair","reopen"}) {
		m.actions[op] = act
	}
	for file in os.args[1:] {
		s: State
		if !q.replay(m,&s,file) {os.exit(1)}
	}
	fmt.println("Replayed", len(os.args)-1, "navigation traces")
}
