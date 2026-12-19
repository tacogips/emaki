#+test
#+build darwin
package emaki_workspace_host

import "core:testing"
import NS "core:sys/darwin/Foundation"
import ed "../editor"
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
		testing.expect_value(t,shortcut_letter(chars),rune(-1))
		testing.expect(t,!sw.host_key(h,{code=0,mods={.Command},shortcut=shortcut_letter(chars)},2))
	}
	testing.expect_value(t,ed.engine_selected_text(e),"")
	if !testing.expect(t,sw.host_key(h,{code=7,mods={.Command},shortcut=shortcut_letter(NS.AT("A"))},2)) {return}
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
