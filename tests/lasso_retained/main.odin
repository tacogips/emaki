#+feature dynamic-literals
package main

import l "../../odin/lasso"
import q "../../vendor/raven/quint-odin"
import "core:os"
import "core:fmt"

State :: struct {
	pick: l.Selection,
	attempts: int,
	accept, copied, wrong: bool,
}

write :: proc(user: rawptr, text: string) -> bool {
	s := (^State)(user)
	s.attempts += 1
	if text != "東京\n大阪" {s.wrong = true}
	return s.accept
}

apply :: proc(s: ^State, row: q.Row) -> bool {
	op, ok := row["op"].(string)
	if !ok {return false}
	s.copied = false
	switch op {
	case "init", "clear":
		l.selection_destroy(&s.pick)
	case "acquire":
		// A C-shaped polygon around the first and last line only.
		poly := []l.Point{{0,0},{80,0},{80,9},{3,9},{3,31},{80,31},{80,40},{0,40}}
		targets := []l.Target{
			{{10,1,60,8},.Text,1,0,6},
			{{10,12,60,28},.Text,2,0,8},
			{{10,32,60,39},.Text,3,0,6},
		}
		blocks := []l.Block{{1,"東京"},{2,"excluded"},{3,"大阪"}}
		owned, err := l.extract(poly, targets, blocks, context.allocator)
		if err != .None {return false}
		defer l.selection_destroy(&owned)
		l.selection_take(&s.pick, &owned)
		if len(owned.ranges) != 0 || len(owned.text) != 0 {return false}
		for t,i in targets {
			if l.selection_marks(&s.pick,t) != (i != 1) {return false}
		}
		if l.selection_marks(&s.pick, {{},.Text,1,6,7}) ||
		   l.selection_marks(&s.pick, {{},.Text,1,2,2}) ||
		   l.selection_marks(&s.pick, {{},.Media,1,0,0}) {return false}
	case "copy", "reject":
		s.accept = op == "copy"
		s.copied = l.selection_copy(&s.pick,s,write)
	case: return false
	}
	return true
}

matches :: proc(s: ^State, row: q.Row) -> bool {
	held,a := row["held"].(bool)
	copied,b := row["copied"].(bool)
	attempts,c := q.integer(row["attempts"])
	return a && b && c && !s.wrong && held == (len(s.pick.text) != 0) &&
	       copied == s.copied && attempts == i64(s.attempts)
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	m := q.Model(State){selector="op", matches=matches,
	                    actions={"init"=apply,"clear"=apply,"acquire"=apply,"copy"=apply,"reject"=apply}}
	defer delete(m.actions)
	for file in os.args[1:] {
		s: State
		defer free_all(context.temp_allocator)
		ok := q.replay(m,&s,file)
		l.selection_destroy(&s.pick)
		if !ok {os.exit(1)}
	}
	fmt.println("Replayed retained lasso histories", len(os.args)-1)
}
