#+build darwin
package main

import "core:fmt"
import "core:os"
import ed "../../editor"
import re "../../rich_editor"
import strip "../../strip"
import host ".."
import q "../../../vendor/raven/quint-odin"

Run :: struct {
	ws: host.Workspace,
	board: string,
	accepted: bool,
	writes, deletions: int,
}

write :: proc(user: rawptr, text: string) -> bool {
	s := (^Run)(user)
	if !s.accepted {return false}
	// Never retain a borrow into an editor after its next mutation.
	switch text {
	case "A": s.board = "A"
	case "B": s.board = "B"
	case: return false
	}
	s.writes += 1
	return true
}

read :: proc(user: rawptr) -> (string, bool, bool) {
	s := (^Run)(user)
	if !s.accepted {return "",false,false}
	return s.board, s.board != "", true
}

start :: proc(s: ^Run, row: q.Row) -> bool {
	w := strip.proportion(1,2)
	specs := [2]host.Pane_Spec{
		{kind=.Code, title="Code", width=w, code_text="A"},
		{kind=.Rich, title="Rich", width=w, rich_text="B"},
	}
	if host.init(&s.ws, {clipboard=re.Clipboard{}}, specs[:]) != .None {return false}
	b := s.ws.boxes[1]
	vp := re.Viewport{bounds={0,0,400,300},clip={0,0,400,300},metrics={400,300,1,400,300,1},focused=true}
	return re.configure(&b.panel,vp,b.rich_style).err == .None
}

number :: proc(r:q.Row, name:string) -> int {
	v,ok := r[name].(q.Row)
	if !ok {return -1}
	n,valid := q.to_int(q.Big_Int(v["#bigint"].(string)))
	return n if valid else -1
}

value :: proc(s: string) -> int {
	switch s {
	case "": return 0
	case "A": return 1
	case "B": return 2
	}
	return -1
}

edit :: proc(s: ^Run, row: q.Row) -> bool {
	s.accepted = row["success"].(bool)
	board := re.Clipboard{}
	if row["availableBoard"].(bool) {board = {user=s,write=write,read=read}}
	s.ws.cfg.clipboard = board
	cmd := number(row,"command")
	if cmd < 0 || cmd > 2 {return false}
	keys := [3]string{"c","x","v"}
	if row["codePane"].(bool) {
		b := s.ws.boxes[0]
		clip := host.workspace_clipboard(b)
		had := len(ed.engine_text(&b.eng)) > 0
		for k in ([2]rune{'a',rune(keys[cmd][0])}) {
			if !host.code_shortcut(b,{mods={.Command},shortcut=k},clip).handled {return false}
		}
		if had && len(ed.engine_text(&b.eng)) == 0 {s.deletions += 1}
	} else {
		b := s.ws.boxes[1]
		had := len(re.state(&b.panel).content.text) > 0
		for k in ([2]string{"a",keys[cmd]}) {
			if re.layout(&b.panel) != .None {return false}
			re.dispatch(&b.panel,{kind=.Key,key=k,mods={.Command}},host.workspace_clipboard(b))
		}
		if had && len(re.state(&b.panel).content.text) == 0 {s.deletions += 1}
	}
	return true
}

matches :: proc(s:^Run, row:q.Row) -> bool {
	return number(row,"code") == value(ed.engine_text(&s.ws.boxes[0].eng)) &&
	       number(row,"rich") == value(re.state(&s.ws.boxes[1].panel).content.text) &&
	       number(row,"board") == value(s.board) && number(row,"writes") == s.writes &&
	       number(row,"deletions") == s.deletions && !row["blockedChange"].(bool)
}

main :: proc() {
	if len(os.args)<2 {os.exit(2)}
	m := q.Model(Run){selector="actionName",matches=matches}
	m.actions = make(type_of(m.actions))
	defer delete(m.actions)
	m.actions["init"],m.actions["edit"] = start,edit
	for file in os.args[1:] {
		s: Run
		ok := q.replay(m,&s,file)
		if host.destroy(&s.ws) != .None || !ok {os.exit(1)}
		free_all(context.temp_allocator)
	}
	fmt.println("Replayed",len(os.args)-1,"clipboard traces")
}
