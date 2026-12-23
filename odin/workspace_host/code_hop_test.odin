#+test
#+build darwin
package emaki_workspace_host

import "core:testing"
import ce "../code_editor"
import "../document"
import ed "../editor"
import sw "../strip_window"

// Command-J is also the strip Focus_Pane_Down chord, which host_key offers to
// the strip before the pane. These tests therefore start Hop through code_key,
// the pane entry point that dispatch_pane_event calls, and send every later key
// through host_key. Whether the strip lets Command-J reach a Code pane is a
// separate design requirement recorded in code_input_review.md.
HOP_CHORD :: sw.Key_Event{code=38,shortcut='j',mods={.Command}}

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
	start := code_key(b,HOP_CHORD)
	testing.expect(t,start.handled && start.damage && code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{0,0})
	// A repeated chord neither restarts nor jumps and does not edit.
	again := code_key(b,HOP_CHORD)
	testing.expect(t,!again.handled && code_hop_active(b))
	// A non-text key leaves the session live and never moves the caret.
	testing.expect(t,!sw.host_key(h,{code=124},2))
	testing.expect(t,code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{0,0})
	// Escape cancels without moving or editing.
	testing.expect(t,sw.host_key(h,{code=53},3))
	testing.expect(t,!code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{0,0})
	// The second label jumps to the second word start.
	_ = code_key(b,HOP_CHORD)
	testing.expect(t,sw.host_key(h,{text="s"},4))
	testing.expect(t,!code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{6,6})
	testing.expect_value(t,ed.engine_revision(e),rev)
	testing.expect_value(t,ed.engine_text(e),"ab cd ef")
	// The first label jumps to the first word start.
	ed.engine_set_selection(e,{0,0})
	_ = code_key(b,HOP_CHORD)
	testing.expect(t,sw.host_key(h,{text="a"},5))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{3,3})
	// A key outside the labels cancels and is not inserted.
	ed.engine_set_selection(e,{0,0})
	_ = code_key(b,HOP_CHORD)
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
	_ = code_key(b,HOP_CHORD)
	_,err := ed.engine_insert_text(e,"x")
	testing.expect_value(t,err,ed.Error.None)
	testing.expect(t,sw.host_key(h,{text="a"},2))
	testing.expect(t,!code_hop_active(b))
	testing.expect_value(t,ed.engine_text(e),"xab cd ef")
	testing.expect_value(t,ed.engine_selection(e),document.Selection{1,1})
	// An invalid scalar cancels and is consumed.
	_ = code_key(b,HOP_CHORD)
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
	reply = code_key(b,HOP_CHORD)
	testing.expect(t,reply.handled && !code_hop_active(b))
	testing.expect_value(t,ed.engine_selection(e),document.Selection{3,3})
	// No target cancels at once and changes nothing.
	ed.engine_select_all(e)
	_,err = ed.engine_insert_text(e,"ab")
	testing.expect_value(t,err,ed.Error.None)
	ed.engine_set_selection(e,{0,0})
	rev := ed.engine_revision(e)
	reply = code_key(b,HOP_CHORD)
	testing.expect(t,reply.handled && !code_hop_active(b))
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
	_ = code_key(b,HOP_CHORD)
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
	_ = code_key(b,HOP_CHORD)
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
	_ = code_key(b,HOP_CHORD)
	testing.expect(t,code_hop_active(b))
	_ = code_key(b,enter)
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
	_ = code_key(b,HOP_CHORD)
	testing.expect(t,code_hop_active(b))
	pane_focus(b.host_id,b,false)
	testing.expect(t,!code_hop_active(b))
	pane_focus(b.host_id,b,true)
	testing.expect(t,sw.host_key(h,{text="a"},2))
	testing.expect_value(t,ed.engine_text(e),"aab cd ef")
	ed.engine_set_selection(e,{0,0})
	_ = code_key(b,HOP_CHORD)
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
	_ = code_key(b,HOP_CHORD)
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
