#+feature dynamic-literals
package main

import "core:encoding/json"
import "core:os"
import h ".."
import q "../../../vendor/raven/quint-odin"

State :: struct {
	ring: h.Ring(3, i64),
	doc: i64,
	changed: bool,
}

start :: proc(s: ^State, row: q.Row) -> bool {
	s^ = {}
	return true
}

edit :: proc(s: ^State, row: q.Row) -> bool {
	d, ok := q.integer(row["delta"])
	if !ok || (d != -2 && d != 0 && d != 1) {return false}
	s.changed = d != 0
	if s.changed {
		h.record(&s.ring, s.doc)
		s.doc += d
	}
	return true
}

travel :: proc(s: ^State, row: q.Row) -> bool {
	s.changed = h.step(&s.ring, &s.doc, .Undo if row["op"].(string) == "undo" else .Redo)
	return true
}

// Walk both directions on independent copies, including one unavailable step.
matches :: proc(s: ^State, row: q.Row) -> bool {
	doc, ok := q.integer(row["doc"])
	changed, valid := row["changed"].(bool)
	if !ok || !valid || doc != s.doc || changed != s.changed {return false}
	for name, k in ([2]string{"past", "future"}) {
		stack, list := row[name].(json.Array)
		if !list {return false}
		copy := s^
		direction := h.Direction.Undo if k == 0 else h.Direction.Redo
		for i := len(stack)-1; i >= 0; i -= 1 {
			v, good := q.integer(stack[i])
			if !good || !h.step(&copy.ring, &copy.doc, direction) || v != copy.doc {return false}
		}
		if h.step(&copy.ring, &copy.doc, direction) {return false}
	}
	return true
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	model := q.Model(State){selector="op", matches=matches,
		actions={"init"=start,"edit"=edit,"undo"=travel,"redo"=travel}}
	defer delete(model.actions)
	for file in os.args[1:] {
		s: State
		defer free_all(context.temp_allocator)
		if !q.replay(model, &s, file) {os.exit(1)}
	}
}
