#+test
#+build darwin
package emaki_workspace_host

import "core:testing"
import ce "../code_editor"
import "../document"
import ed "../editor"
import strip "../strip"
import sw "../strip_window"

// Command-J is also the strip Focus_Pane_Down chord. host_key gives it to a focused
// Code pane, so these tests start Hop and send every later key through host_key.
HOP_KEY_IN :: sw.Key_In{code=38,shortcut='j',mods={.Command}}

hop_fixture :: proc(t: ^testing.T, ws: ^Workspace, app: ^sw.App, seed: string) -> bool {
	if !pointer_fixture(t,ws,app,.Code) {return false}
	if !testing.expect(t,sw.host_key(&app.host,{text=seed},1)) {return false}
	ed.engine_set_selection(&ws.boxes[0].eng,{0,0})
	return true
}

// Targets are ranked nearest first and the Rust labels give a and s to the
// first two. Expected bytes are counted by hand from "ab cd ef". The word
// starts are 3 and 6 and the head word at 0 is excluded.
@(test)
code_hop_select_cancel_and_repeat :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !hop_fixture(t,&ws,&app,"ab cd ef") {return}
	b := ws.boxes[0]
	h,e := &app.host,&b.eng
	rev := ed.engine_revision(e)
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,1) && code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{0,0})
	// A repeated chord neither restarts nor jumps and does not edit.
	testing.expect(t,!sw.host_key(h,HOP_KEY_IN,1) && code_hop_active(b))
	// A non-text key leaves the session live and never moves the caret.
	testing.expect(t,!sw.host_key(h,{code=124},2))
	testing.expect(t,code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{0,0})
	// Escape cancels without moving or editing.
	testing.expect(t,sw.host_key(h,{code=53},3))
	testing.expect(t,!code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{0,0})
	// The second label jumps to the second word start.
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,4))
	testing.expect(t,sw.host_key(h,{text="s"},4))
	testing.expect(t,!code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{6,6})
	testing.expect_value(t,ed.engine_revision(e),rev)
	testing.expect_value(t,ed.engine_text(e),"ab cd ef")
	// The first label jumps to the first word start.
	ed.engine_set_selection(e,{0,0})
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,5))
	testing.expect(t,sw.host_key(h,{text="a"},5))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{3,3})
	// A key outside the labels cancels and is not inserted.
	ed.engine_set_selection(e,{0,0})
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,6))
	testing.expect(t,sw.host_key(h,{text="q"},6))
	testing.expect(t,!code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{0,0})
	testing.expect_value(t,ed.engine_revision(e),rev)
	// After the session ends the same key is ordinary text.
	testing.expect(t,sw.host_key(h,{text="q"},7))
	testing.expect_value(t,ed.engine_text(e),"qab cd ef")
	testing.expect(t,!ws.failed)
}

@(test)
code_hop_stale_invalid_and_trivial :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !hop_fixture(t,&ws,&app,"ab cd ef") {return}
	b := ws.boxes[0]
	h,e := &app.host,&b.eng
	// An edit between start and key makes the session stale. The key is
	// consumed and the jump never happens.
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,1))
	_,err := ed.engine_insert_text(e,"x")
	testing.expect_value(t,err,ed.Error.None)
	testing.expect(t,sw.host_key(h,{text="a"},2))
	testing.expect(t,!code_hop_active(b))
	testing.expect_value(t,ed.engine_text(e),"xab cd ef")
	testing.expect_value(t,ed.engine_selection(e),document.Selection{1,1})
	// An invalid scalar cancels and is consumed.
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,3))
	testing.expect(t,code_hop_active(b))
	reply,owned := code_hop_text(b,"\xff")
	testing.expect(t,owned && reply.handled && !code_hop_active(b))
	testing.expect_value(t,ed.engine_text(e),"xab cd ef")
	// Text with no live session is not owned.
	_,owned = code_hop_text(b,"a")
	testing.expect(t,!owned)
	// One target jumps at once. The head word is excluded.
	ed.engine_select_all(e)
	_,err = ed.engine_insert_text(e,"ab cd")
	testing.expect_value(t,err,ed.Error.None)
	ed.engine_set_selection(e,{0,0})
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,4) && !code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{3,3})
	// No target cancels at once and changes nothing.
	ed.engine_select_all(e)
	_,err = ed.engine_insert_text(e,"ab")
	testing.expect_value(t,err,ed.Error.None)
	ed.engine_set_selection(e,{0,0})
	rev := ed.engine_revision(e)
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,5) && !code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{0,0})
	testing.expect_value(t,ed.engine_revision(e),rev)
	testing.expect(t,!ws.failed)
}

// Hop keys run before Vim. After a jump the mode and text are untouched, where
// the Vim substitute key would have edited the document.
@(test)
code_hop_precedes_vim :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !hop_fixture(t,&ws,&app,"ab cd ef") {return}
	b := ws.boxes[0]
	h,e := &app.host,&b.eng
	if !testing.expect_value(t,ed.engine_set_vim_enabled(e,true),ed.Error.None) {return}
	rev := ed.engine_revision(e)
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,1))
	testing.expect(t,sw.host_key(h,{text="s"},2))
	snap,present := ed.engine_vim_snapshot(e)
	testing.expect(t,present && snap.mode == .Normal)
	testing.expect_value(t,ed.engine_selection(e),document.Selection{6,6})
	testing.expect_value(t,ed.engine_text(e),"ab cd ef")
	testing.expect_value(t,ed.engine_revision(e),rev)
	// Escape cancels the hop and leaves Insert mode alone.
	testing.expect(t,sw.host_key(h,{code=34,text="i"},3))
	snap,_ = ed.engine_vim_snapshot(e)
	testing.expect(t,snap.mode == .Insert)
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,3))
	testing.expect(t,code_hop_active(b))
	testing.expect(t,sw.host_key(h,{code=53},4))
	snap,_ = ed.engine_vim_snapshot(e)
	testing.expect(t,snap.mode == .Insert && !code_hop_active(b))
	testing.expect(t,!ws.failed)
}

Submit_Recorder :: struct {
	calls: int,
	index: int,
	key:   u64,
}

record_submit :: proc(user: rawptr, index: int, key: u64) {
	r := (^Submit_Recorder)(user)
	r.calls += 1
	r.index = index
	r.key = key
}

@(test)
code_command_enter_submits :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !hop_fixture(t,&ws,&app,"ab cd ef") {return}
	b := ws.boxes[0]
	h,e := &app.host,&b.eng
	enter := sw.Key_Event{code=36,mods={.Command}}
	// With no observer the key is still consumed and inserts nothing.
	testing.expect(t,sw.host_key(h,{code=36,mods={.Command}},2))
	testing.expect_value(t,ed.engine_text(e),"ab cd ef")
	rec: Submit_Recorder
	ws.cfg.observer = Observer{user=&rec,submitted=record_submit}
	rev := ed.engine_revision(e)
	testing.expect(t,sw.host_key(h,{code=36,mods={.Command}},3))
	testing.expect_value(t,rec.calls,1)
	testing.expect_value(t,rec.index,0)
	testing.expect_value(t,rec.key,ws.dec_keys[0])
	// A repeat submits again. The keypad Enter submits too.
	testing.expect(t,sw.host_key(h,{code=36,mods={.Command},is_repeat=true},4))
	testing.expect(t,sw.host_key(h,{code=76,mods={.Command}},5))
	testing.expect_value(t,rec.calls,3)
	// Read-only still submits and never edits.
	ed.engine_set_read_only(e,true)
	testing.expect(t,code_key(b,enter).handled)
	testing.expect_value(t,rec.calls,4)
	ed.engine_set_read_only(e,false)
	testing.expect_value(t,ed.engine_text(e),"ab cd ef")
	testing.expect_value(t,ed.engine_revision(e),rev)
	// Plain Enter still inserts a newline and does not submit.
	testing.expect(t,sw.host_key(h,{code=36},6))
	testing.expect_value(t,ed.engine_text(e),"\nab cd ef")
	testing.expect_value(t,rec.calls,4)
	// A live hop session owns the key first, as in Rust.
	ed.engine_set_selection(e,{1,1})
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,7))
	testing.expect(t,code_hop_active(b))
	_ = sw.host_key(h,{code=36,mods={.Command}},8)
	testing.expect_value(t,rec.calls,4)
	testing.expect(t,!ws.failed)
}

// Blur and offscreen placement end a live session, so the next keystroke after
// refocus edits text instead of selecting a label.
@(test)
code_hop_cancelled_by_blur_and_offscreen :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !hop_fixture(t,&ws,&app,"ab cd ef") {return}
	b := ws.boxes[0]
	h,e := &app.host,&b.eng
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,1))
	testing.expect(t,code_hop_active(b))
	pane_focus(b.host_id,b,false)
	testing.expect(t,!code_hop_active(b))
	pane_focus(b.host_id,b,true)
	testing.expect(t,sw.host_key(h,{text="a"},2))
	testing.expect_value(t,ed.engine_text(e),"aab cd ef")
	ed.engine_set_selection(e,{0,0})
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,3))
	testing.expect(t,code_hop_active(b))
	pane_visibility(b.host_id,b,.Offscreen)
	testing.expect(t,!code_hop_active(b))
	testing.expect(t,!ws.failed)
}

// A direct edit makes the session stale. The shared paint gate cancels it
// before any label is placed.
@(test)
code_hop_stale_badges_are_cancelled :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !hop_fixture(t,&ws,&app,"ab cd ef") {return}
	b := ws.boxes[0]
	e := &b.eng
	testing.expect(t,sw.host_key(&app.host,HOP_KEY_IN,1))
	testing.expect(t,ce.hop_badges_visible(&b.hop,e,true,false))
	testing.expect(t,!ce.hop_badges_visible(&b.hop,e,false,false))
	testing.expect(t,!ce.hop_badges_visible(&b.hop,e,true,true))
	_,err := ed.engine_insert_text(e,"x")
	testing.expect_value(t,err,ed.Error.None)
	testing.expect(t,!ce.hop_badges_visible(&b.hop,e,true,false))
	badges: [dynamic]ce.Badge
	defer delete(badges)
	testing.expect(t,ce.hop_place_badges(&b.hop,e,nil,{0,0,100,100},CODE_GUTTER,{0,0,100,100},
		true,false,ce.hop_style_default(),code_badge_measure,e,&badges))
	testing.expect(t,len(badges) == 0 && !code_hop_active(b))
	testing.expect(t,!ws.failed)
}

// Only Command alone is the Hop and submit chord (Mods has just Shift, Control, Option and
// Command). Any extra modifier falls through, matching the exact sets of code_shortcut.
@(test)
code_hop_chords_reject_extra_modifiers :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !hop_fixture(t,&ws,&app,"ab cd ef") {return}
	b := ws.boxes[0]
	extras := [?]sw.Mods{{.Command,.Shift},{.Command,.Option},{.Command,.Control},{.Command,.Shift,.Option,.Control}}
	codes := [?]u16{36,76,38}
	for mods in extras {
		for code in codes {
			ev := sw.Key_Event{code=code,mods=mods}
			if code == 38 {ev.shortcut = 'j'}
			reply,owned := code_hop_key(b,ev)
			testing.expectf(t,!owned && !reply.handled,"mods %v code %d was captured",mods,code)
			testing.expect(t,!code_hop_active(b))
		}
	}
}

// Code on top of a Document in one column, so a leaked Focus_Pane_Down would be visible.
// The chord resolves through the layout and the hardware fallback like other shortcuts.
@(test)
code_hop_cmd_j_through_host_key :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Code,second=true) {return}
	b := ws.boxes[0]
	h,e := &app.host,&b.eng
	code_id := h.recs[0].id
	// Stacking pulls the right pane into the focused column and activates it, so step back up.
	if !testing.expect_value(t,sw.host_command(h,strip.cmd_focus_column(0),1),sw.Host_Status.Ok) {return}
	if !testing.expect_value(t,sw.host_command(h,strip.cmd_consume_right_into_focused(),1),sw.Host_Status.Ok) {return}
	if !testing.expect_value(t,sw.host_command(h,strip.cmd_focus_pane_step(-1),1),sw.Host_Status.Ok) {return}
	if !testing.expect(t,h.fchild_has && h.fchild == code_id) {return}
	ed.engine_select_all(e)
	_,err := ed.engine_insert_text(e,"ab cd ef")
	testing.expect_value(t,err,ed.Error.None)
	ed.engine_set_selection(e,{0,0})
	rev := ed.engine_revision(e)

	testing.expect(t,sw.host_key(h,HOP_KEY_IN,2) && code_hop_active(b))
	testing.expect(t,!sw.host_key(h,HOP_KEY_IN,3) && code_hop_active(b))
	testing.expect_value(t,h.fchild,code_id)
	testing.expect(t,sw.host_key(h,{text="s"},4) && !code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{6,6})
	testing.expect_value(t,ed.engine_text(e),"ab cd ef")
	testing.expect_value(t,ed.engine_revision(e),rev)

	// No layout data, then a layout that puts j on another key.
	for k in ([2]sw.Key_In{{code=38,mods={.Command}},{code=8,shortcut='j',mods={.Command}}}) {
		ed.engine_set_selection(e,{0,0})
		testing.expect(t,sw.host_key(h,k,5) && code_hop_active(b))
		testing.expect(t,sw.host_key(h,{code=53},6) && !code_hop_active(b))
	}
	// Another letter on the physical J key, and every extra modifier.
	others := [?]sw.Key_In{
		{code=38,shortcut='q',mods={.Command}},
		{code=38,shortcut='j',mods={.Command,.Shift}},
		{code=38,shortcut='j',mods={.Command,.Option}},
		{code=38,shortcut='j',mods={.Command,.Control}},
	}
	for k in others {
		testing.expectf(t,!sw.host_key(h,k,7) && !code_hop_active(b),"%v started hop",k)
		testing.expect_value(t,h.fchild,code_id)
	}
	// An inactive window takes neither meaning.
	sw.host_focus(h,false,8)
	testing.expect(t,!sw.host_key(h,HOP_KEY_IN,9) && !code_hop_active(b))
	sw.host_focus(h,true,10)
	testing.expect_value(t,h.fchild,code_id)
	// In Overview the chord belongs to the strip.
	testing.expect(t,sw.host_key(h,{code=31,mods={.Command}},11))
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,12) && !code_hop_active(b))
	testing.expect(t,sw.host_key(h,{code=31,mods={.Command}},13))
	testing.expect_value(t,h.fchild,h.recs[1].id)
	testing.expect_value(t,ed.engine_revision(e),rev)
	testing.expect(t,!ws.failed)
}

// A focused Document keeps Command-J as Focus_Pane_Down. Command-K still leaves a
// Code pane, which cancels its live session.
@(test)
non_code_cmd_j_preserves_focus_pane_down :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document,second=true,second_kind=.Code) {return}
	b := ws.boxes[1]
	h := &app.host
	document_id,code_id := h.recs[0].id,h.recs[1].id
	if !testing.expect_value(t,sw.host_command(h,strip.cmd_focus_column(0),1),sw.Host_Status.Ok) {return}
	if !testing.expect_value(t,sw.host_command(h,strip.cmd_consume_right_into_focused(),1),sw.Host_Status.Ok) {return}
	if !testing.expect_value(t,sw.host_command(h,strip.cmd_focus_pane_step(-1),1),sw.Host_Status.Ok) {return}
	if !testing.expect(t,h.fchild_has && h.fchild == document_id) {return}
	// The fixture gives a Code pane no text, and a Hop without targets ends at once.
	_,err := ed.engine_insert_text(&b.eng,"ab cd ef")
	testing.expect_value(t,err,ed.Error.None)
	ed.engine_set_selection(&b.eng,{0,0})

	testing.expect(t,sw.host_key(h,HOP_KEY_IN,2))
	testing.expect_value(t,h.fchild,code_id)
	testing.expect(t,!code_hop_active(b))
	testing.expect(t,sw.host_key(h,HOP_KEY_IN,3) && code_hop_active(b))
	testing.expect(t,sw.host_key(h,{code=40,mods={.Command}},4))
	testing.expect_value(t,h.fchild,document_id)
	testing.expect(t,!code_hop_active(b))
	testing.expect(t,!ws.failed)
}
