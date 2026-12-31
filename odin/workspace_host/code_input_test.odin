#+test
#+build darwin
package emaki_workspace_host

import "core:testing"
import events "../../vendor/gekko/tests/command_keys/events"
import NS "core:sys/darwin/Foundation"
import ce "../code_editor"
import ed "../editor"
import hl "../highlight"
import re "../rich_editor"
import sw "../strip_window"

@(test)
code_focused_commands :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Code) {return}
	e,h := &ws.boxes[0].eng,&app.host
	if !testing.expect(t,sw.host_key(h,{code=0,text="日本😀"},1)) {return}
	testing.expect_value(t,ed.engine_text(e),"日本😀")
	// Map by layout even when the physical letter disagrees. Suppress
	// fallback on nonletters, including a multi-unit surrogate pair.
	for letter in ([3]string{"😀","猫","aa"}) {
		chars := NS.String.alloc()->initWithOdinString(letter)
		if !testing.expect(t,chars != nil) {return}
		defer chars->release()
		answers := events.Answers{type=events.DOWN, flags=events.COMMAND, command=chars}
		ev := events.event(&answers)
		defer events.dispose(ev)
		testing.expect_value(t,sw.event_shortcut(ev),rune(-1))
		testing.expect(t,!sw.host_key(h,{code=0,mods={.Command},shortcut=sw.event_shortcut(ev)},2))
	}
	testing.expect_value(t,ed.engine_selected_text(e),"")
	plain := NS.String.alloc()->initWithOdinString("ち")
	if !testing.expect(t,plain != nil) {return}
	defer plain->release()
	answers := events.Answers{type=events.DOWN, flags=events.COMMAND, plain=plain, command=NS.AT("A")}
	ev := events.event(&answers)
	defer events.dispose(ev)
	if !testing.expect(t,sw.host_key(h,{code=7,mods={.Command},shortcut=sw.event_shortcut(ev)},2)) {return}
	testing.expect_value(t,ed.engine_selected_text(e),"日本😀")
	testing.expect(t,sw.host_key(h,{code=7,text="x"},3))
	testing.expect_value(t,ed.engine_text(e),"x")
	testing.expect(t,sw.host_key(h,{code=6,mods={.Command}},4))
	testing.expect_value(t,ed.engine_text(e),"日本😀")
	testing.expect(t,sw.host_key(h,{code=6,mods={.Command,.Shift}},5))
	testing.expect_value(t,ed.engine_text(e),"x")
	sw.host_focus(h,false,6)
	testing.expect(t,!sw.host_key(h,{code=6,mods={.Command}},7))
	testing.expect_value(t,ed.engine_text(e),"x")
}

@(test)
code_clipboard_transactions :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Code) {return}
	b := ws.boxes[0]
	e := &b.eng
	if !testing.expect(t,sw.host_key(&app.host,{code=0,text="a猫😀b"},1)) {return}
	ed.engine_set_selection(e,{8,1})
	Board :: struct {
		data: [32]u8,
		n,reads,writes: int,
		reject,absent: bool,
	}
	board: Board
	clip := re.Clipboard{
		user=&board,
		read=proc(user: rawptr) -> (string,bool,bool) {
			c := (^Board)(user)
			c.reads += 1
			return string(c.data[:c.n]),!c.absent,!c.reject
		},
		write=proc(user: rawptr, value: string) -> bool {
			c := (^Board)(user)
			c.writes += 1
			if c.reject || len(value) > len(c.data) {return false}
			c.n = copy(c.data[:],value)
			return true
		},
	}
	cut := sw.Key_Event{code=7,mods={.Command}}
	paste := sw.Key_Event{code=9,mods={.Command}}
	rev := ed.engine_revision(e)
	testing.expect(t,!code_shortcut(b,{code=7,mods={.Command,.Shift}},clip).handled)
	testing.expect(t,!code_shortcut(b,{code=9,mods={.Command,.Control}},clip).handled)
	ed.engine_set_read_only(e,true)
	testing.expect(t,code_shortcut(b,cut,clip).handled && code_shortcut(b,paste,clip).handled)
	testing.expect(t,board.writes == 0 && board.reads == 0)
	ed.engine_set_read_only(e,false)
	board.reject = true
	testing.expect(t,!code_shortcut(b,cut,clip).damage && !code_shortcut(b,paste,clip).damage)
	testing.expect(t,board.writes == 1 && board.reads == 1)
	board.reject = false
	testing.expect(t,!code_shortcut(b,paste,clip).damage) // empty
	testing.expect(t,!code_shortcut(b,{code=8,mods={.Command}},clip).damage)
	testing.expect_value(t,string(board.data[:board.n]),"猫😀")
	board.absent = true
	testing.expect(t,!code_shortcut(b,paste,clip).damage)
	board.absent = false
	testing.expect_value(t,ed.engine_revision(e),rev)
	testing.expect_value(t,ed.engine_selection(e),{8,1})
	testing.expect(t,code_shortcut(b,cut,clip).damage)
	testing.expect_value(t,ed.engine_text(e),"ab")
	testing.expect(t,!code_shortcut(b,cut,clip).damage && board.writes == 3)
	testing.expect(t,sw.host_key(&app.host,{code=6,mods={.Command}},2))
	testing.expect_value(t,ed.engine_selection(e),{8,1})
	board.n = copy(board.data[:],"文\r\n🙂")
	testing.expect(t,code_shortcut(b,paste,clip).damage)
	testing.expect_value(t,ed.engine_text(e),"a文\r\n🙂b")
	testing.expect_value(t,ed.engine_selection(e),{10,10})
	testing.expect(t,sw.host_key(&app.host,{code=6,mods={.Command}},3))
	testing.expect_value(t,ed.engine_text(e),"a猫😀b")
	testing.expect_value(t,ed.engine_selection(e),{8,1})
	testing.expect(t,!ws.failed)
}

@(test)
code_readline_commands :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Code) {return}
	h,e := &app.host,&ws.boxes[0].eng
	if !testing.expect(t,sw.host_key(h,{text="a猫\nb_文!!　"},1)) {return}
	if !testing.expect(t,sw.host_key(h,{code=2,shortcut='a',mods={.Control}},2)) {return}
	testing.expect_value(t,ed.engine_selection(e),{5,5})
	testing.expect(t,sw.host_key(h,{code=14,mods={.Control,.Shift}},3))
	testing.expect_value(t,ed.engine_selected_text(e),"b_文!!　")
	testing.expect(t,sw.host_key(h,{code=13,mods={.Control}},4))
	testing.expect_value(t,ed.engine_text(e),"a猫\n")
	testing.expect(t,sw.host_key(h,{code=6,mods={.Command}},5))
	ed.engine_set_selection(e,{15,15})
	testing.expect(t,sw.host_key(h,{code=13,mods={.Control}},6))
	testing.expect_value(t,ed.engine_text(e),"a猫\nb_文")
	testing.expect(t,sw.host_key(h,{code=13,mods={.Control}},7))
	testing.expect_value(t,ed.engine_text(e),"a猫\n")
	testing.expect(t,sw.host_key(h,{code=11,mods={.Control}},8))
	testing.expect(t,sw.host_key(h,{code=40,mods={.Control}},9))
	testing.expect_value(t,ed.engine_text(e),"a猫")
	testing.expect(t,sw.host_key(h,{code=32,mods={.Control}},10))
	testing.expect_value(t,ed.engine_text(e),"")
	testing.expect(t,sw.host_key(h,{code=48,text="\t"},11))
	testing.expect_value(t,ed.engine_text(e),"\t")
	testing.expect(t,!sw.host_key(h,{code=4,mods={.Control,.Option}},12))
	testing.expect(t,!sw.host_key(h,{code=4,shortcut=-1,mods={.Control}},13))
	ed.engine_set_read_only(e,true)
	testing.expect(t,!sw.host_key(h,{code=4,mods={.Control}},14))
	testing.expect_value(t,ed.engine_text(e),"\t")
}

@(test)
code_readline_vim_precedence :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Code) {return}
	h,e := &app.host,&ws.boxes[0].eng
	if !testing.expect_value(t,ed.engine_set_vim_enabled(e,true),ed.Error.None) {return}
	testing.expect(t,sw.host_key(h,{code=34,text="i"},1))
	testing.expect(t,sw.host_key(h,{text="cat 猫"},2))
	testing.expect(t,sw.host_key(h,{code=13,mods={.Control}},3))
	testing.expect_value(t,ed.engine_text(e),"cat ")
	answers := events.Answers{type=events.DOWN, flags=events.CONTROL, command=NS.AT("[")}
	ev := events.event(&answers)
	defer events.dispose(ev)
	testing.expect(t,sw.host_key(h,{code=33,shortcut=sw.event_shortcut(ev,true),mods={.Control}},4))
	testing.expect(t,!ed.engine_allows_text_input(e))
	_ = sw.host_key(h,{code=13,mods={.Control}},5)
	testing.expect_value(t,ed.engine_text(e),"cat ")
	testing.expect(t,sw.host_key(h,{code=32,text="u"},6))
	testing.expect_value(t,ed.engine_text(e),"cat 猫")
	testing.expect(t,sw.host_key(h,{code=15,mods={.Control}},7))
	testing.expect_value(t,ed.engine_text(e),"cat ")
}

@(test)
rich_readline_routing :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Rich) {return}
	h,p := &app.host,&ws.boxes[0].panel
	ws.metrics = {width=960,height=600,scale=1,pixel_w=960,pixel_h=600,revision=1}
	if !testing.expect(t,sw.host_key(h,{text="foo 猫"},1)) {return}
	testing.expect(t,sw.host_key(h,{code=0,shortcut='w',mods={.Control}},2))
	testing.expect_value(t,re.state(p).content.text,"foo ")
	testing.expect(t,sw.host_key(h,{code=0,mods={.Control,.Shift}},3))
	testing.expect_value(t,re.state(p).content.selection,{4,0})
}

@(test)
code_format_undo :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Code) {return}
	h,e := &app.host,&ws.boxes[0].eng
	if !testing.expect_value(t,ed.engine_set_language(e,.Json),ed.Error.None) {return}
	input := "[\"猫\",1]"
	formatted := "[\n  \"猫\",\n  1\n]\n"
	if !testing.expect(t,sw.host_key(h,{text=input},1)) {return}
	ed.engine_set_selection(e,{5,2})
	fmt_key := sw.Key_In{code=7,shortcut='f',mods={.Command,.Shift}}
	if !testing.expect(t,sw.host_key(h,fmt_key,2)) {return}
	testing.expect_value(t,ed.engine_text(e),formatted)
	testing.expect_value(t,ed.engine_selection(e),{uint(len(formatted)),uint(len(formatted))})
	rev := ed.engine_revision(e)
	testing.expect(t,sw.host_key(h,fmt_key,3))
	testing.expect_value(t,ed.engine_revision(e),rev)
	testing.expect(t,sw.host_key(h,{code=6,mods={.Command}},4))
	testing.expect_value(t,ed.engine_selection(e),{5,2})
	testing.expect_value(t,ed.engine_text(e),input)
	ed.engine_set_read_only(e,true)
	testing.expect(t,sw.host_key(h,fmt_key,5))
	testing.expect_value(t,ed.engine_text(e),input)
	ed.engine_set_read_only(e,false)
	testing.expect(t,sw.host_key(h,{code=6,mods={.Command,.Shift}},6))
	testing.expect_value(t,ed.engine_text(e),formatted)
}

@(test)
code_format_invalid_json :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Code) {return}
	h,b := &app.host,ws.boxes[0]
	e := &b.eng
	if !testing.expect_value(t,ed.engine_set_language(e,.Json),ed.Error.None) {return}
	input := "[\"猫\",]  "
	if !testing.expect(t,sw.host_key(h,{text=input},1)) {return}
	ed.engine_set_selection(e,{5,2})
	rev := ed.engine_revision(e)
	testing.expect(t,sw.host_key(h,{code=3,mods={.Command,.Shift}},2))
	testing.expect_value(t,ed.engine_text(e),input)
	testing.expect_value(t,ed.engine_revision(e),rev)
	testing.expect_value(t,ed.engine_selection(e),{5,2})
	testing.expect_value(t,code_format_note(b),"Byte 7 · expected JSON value")
	testing.expect(t,sw.host_key(h,{code=6,mods={.Command}},3))
	testing.expect_value(t,ed.engine_text(e),"")
	testing.expect_value(t,code_format_note(b),"")
}

@(test)
code_format_languages :: proc(t: ^testing.T) {
	Case :: struct {lang: hl.Language_Id, before, after: string}
	for c in ([4]Case{
		{.Rust,"{\nx\n}\n","{\n    x\n}\n"},
		{.TypeScript,"{\nx\n}\n","{\n    x\n}\n"},
		{.Markdown,"a  \n\n\n b\n","a\n\n b\n"},
		{.PlainText,"é \t\n  x","é\n  x"},
	}) {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t,&ws,&app)
		if !pointer_fixture(t,&ws,&app,.Code) {return}
		h,b := &app.host,ws.boxes[0]
		e := &b.eng
		if !testing.expect_value(t,ed.engine_set_language(e,c.lang),ed.Error.None) {return}
		if !testing.expect(t,sw.host_key(h,{text=c.before},1)) {return}
		testing.expect(t,sw.host_key(h,{code=3,mods={.Command,.Shift}},2))
		testing.expect_value(t,ed.engine_text(e),c.after)
		ed.engine_set_selection(e,{0,0})
		testing.expect(t,!code_format(b).damage)
		testing.expect_value(t,ed.engine_selection(e),{0,0})
		testing.expect(t,sw.host_key(h,{code=6,mods={.Command}},3))
		testing.expect_value(t,ed.engine_text(e),c.before)
	}
}

@(test)
code_vim_format :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Code) {return}
	h,e := &app.host,&ws.boxes[0].eng
	if !testing.expect_value(t,ed.engine_set_language(e,.Json),ed.Error.None) {return}
	input := "[\"猫\",1]"
	formatted := "[\n  \"猫\",\n  1\n]\n"
	if !testing.expect(t,sw.host_key(h,{text=input},1)) {return}
	if !testing.expect_value(t,ed.engine_set_vim_enabled(e,true),ed.Error.None) {return}
	now := u64(2)
	commands := []string{":format other",":format",":format"}
	for command, i in commands {
		before := ed.engine_revision(e)
		for j in 0..<len(command) {
			testing.expect(t,sw.host_key(h,{text=command[j:j+1]},now))
			now += 1
		}
		testing.expect_value(t,ed.engine_revision(e),before)
		testing.expect(t,sw.host_key(h,{code=36},now))
		now += 1
		testing.expect_value(t,ed.engine_text(e),input if i == 0 else formatted)
		if i != 1 {testing.expect_value(t,ed.engine_revision(e),before)}
	}
	testing.expect(t,sw.host_key(h,{text="u"},now))
	testing.expect_value(t,ed.engine_text(e),input)
	testing.expect(t,sw.host_key(h,{code=15,mods={.Control}},now+1))
	testing.expect_value(t,ed.engine_text(e),formatted)
}

// Maps the Rust dispatch and vim_tests assertions for the modal text gate, the
// Escape mapping and the single undo entry of dd onto the real host_key entry.
@(test)
code_vim_gate_escape_and_undo :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Code) {return}
	h,e := &app.host,&ws.boxes[0].eng
	if !testing.expect(t,sw.host_key(h,{text="one\ntwo"},1)) {return}
	ed.engine_set_selection(e,{0,0})
	rev := ed.engine_revision(e)
	// Without Vim a plain Escape is not a Vim key and never edits.
	_ = sw.host_key(h,{code=53},2)
	testing.expect_value(t,ed.engine_text(e),"one\ntwo")
	testing.expect_value(t,ed.engine_revision(e),rev)
	if !testing.expect_value(t,ed.engine_set_vim_enabled(e,true),ed.Error.None) {return}
	snap,present := ed.engine_vim_snapshot(e)
	testing.expect(t,present && snap.mode == .Normal)
	testing.expect(t,!ed.engine_allows_text_input(e))
	// Insert mode opens the text gate and typed text reaches the document.
	testing.expect(t,sw.host_key(h,{code=34,text="i"},3))
	testing.expect(t,ed.engine_allows_text_input(e))
	testing.expect(t,sw.host_key(h,{text="x"},4))
	testing.expect_value(t,ed.engine_text(e),"xone\ntwo")
	// Command-Escape is not the Vim Escape and leaves Insert mode alone.
	_ = sw.host_key(h,{code=53,mods={.Command}},5)
	snap,_ = ed.engine_vim_snapshot(e)
	testing.expect(t,snap.mode == .Insert)
	testing.expect(t,ed.engine_allows_text_input(e))
	// Plain Escape returns to Normal and closes the gate again.
	testing.expect(t,sw.host_key(h,{code=53},6))
	snap,_ = ed.engine_vim_snapshot(e)
	testing.expect(t,snap.mode == .Normal)
	testing.expect(t,!ed.engine_allows_text_input(e))
	// An Ex prompt keeps text out of the document until Escape cancels it.
	before := ed.engine_revision(e)
	testing.expect(t,sw.host_key(h,{text=":"},7))
	testing.expect(t,!ed.engine_allows_text_input(e))
	testing.expect(t,sw.host_key(h,{text="x"},8))
	testing.expect_value(t,ed.engine_text(e),"xone\ntwo")
	testing.expect(t,sw.host_key(h,{code=53},9))
	snap,_ = ed.engine_vim_snapshot(e)
	testing.expect(t,snap.mode == .Normal)
	testing.expect_value(t,ed.engine_revision(e),before)
	// dd is one undo entry.
	ed.engine_set_selection(e,{0,0})
	testing.expect(t,sw.host_key(h,{text="d"},10))
	testing.expect(t,sw.host_key(h,{text="d"},11))
	testing.expect_value(t,ed.engine_text(e),"two")
	testing.expect(t,sw.host_key(h,{text="u"},12))
	testing.expect_value(t,ed.engine_text(e),"xone\ntwo")
	testing.expect(t,!ws.failed)
}

// The pane runs the shared keymap and editor on its own fields.
@(test)
code_pane_shares_the_editor :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Code) {return}
	h,b := &app.host,ws.boxes[0]
	e := &b.eng
	if !testing.expect_value(t,ed.engine_set_language(e,.Json),ed.Error.None) {return}
	if !testing.expect(t,sw.host_key(h,{text="[1,]"},1)) {return}
	refs := code_host_refs(b)
	testing.expect(t,refs.engine == e && refs.hop == &b.hop && !refs.composing)
	testing.expect(t,sw.host_key(h,{code=3,mods={.Command,.Shift}},2))
	testing.expect_value(t,ce.diagnostic_text(refs),code_format_note(b))
	testing.expect_value(t,code_format_note(b),"Byte 3 · expected JSON value")
	// Unmapped chords stay with the strip and never edit.
	rev := ed.engine_revision(e)
	for mods in ([2]sw.Mods{{.Command},{.Command,.Shift}}) {
		testing.expect(t,!code_shortcut(b,{code=38,shortcut='j',mods=mods},{}).handled)
		testing.expect(t,!code_shortcut(b,{shortcut=-1,mods=mods},{}).handled)
	}
	testing.expect_value(t,ed.engine_revision(e),rev)
	// Return is consumed on a read-only document and edits nothing.
	ed.engine_set_read_only(e,true)
	testing.expect(t,code_key(b,{code=36}).handled)
	testing.expect_value(t,ed.engine_text(e),"[1,]")
	testing.expect(t,!ws.failed)
}

@(test)
workspace_board_is_exclusive :: proc(t: ^testing.T) {
	ws: Workspace
	b := Pane_Box{ws=&ws}
	native := workspace_clipboard(&b)
	testing.expect(t,native.read == rich_clip_read && native.write == rich_clip_write)
	for mask in 0..<4 {
		board := re.Clipboard{user=&ws}
		if mask & 1 != 0 {board.read = proc(_:rawptr) -> (string,bool,bool) {return "",false,false}}
		if mask & 2 != 0 {board.write = proc(_:rawptr,_:string) -> bool {return false}}
		ws.cfg.clipboard = board
		for kind in ([2]Kind{.Code,.Rich}) {
			b.kind = kind
			got := workspace_clipboard(&b)
			testing.expect(t,got.user == board.user && got.read == board.read && got.write == board.write)
		}
	}
	b.ws = nil
	detached := workspace_clipboard(&b)
	testing.expect(t,detached.read == nil && detached.write == nil)
}
