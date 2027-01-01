#+build darwin
package main

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import host "emaki:workspace_host"
import re "emaki:rich_editor"
import ime "../../../vendor/gekko/ime"

test_string :: proc(s: string) -> ^NS.Object {
	obj := NS.String.alloc()->initWithBytes(raw_data(s),NS.UInteger(len(s)),NS.UTF8StringEncoding)
	(^NS.Object)(obj)->autorelease()
	return (^NS.Object)(obj)
}

exercise_text_client :: proc(ws: ^host.Workspace,b: ^host.Pane_Box,now: u64) -> (ok: bool) {
	NS.scoped_autoreleasepool()
	view := (^NS.Object)(ws.app.native.view)
	c := &ws.text_client
	step := "attach"
	defer if !ok {
		fmt.eprintfln("IME step %s failed owner=%v bound=%v status=%v focus=%v generation=%d/%d",step,c.owner == b,b.session_attached,b.bridge.session.last,b.focused,b.placement.generation,ws.app.host.hits_gen)
	}
	if c.owner != b || ime.bound_session(view) != &b.bridge.session {return false}
	missing := NS._NSRange{NS.UInteger(ime.NOT_FOUND),0}
	mark :: proc(c: ^host.Text_Client, view: ^NS.Object, text: string, n: int, repl: NS._NSRange) {
		obj := test_string(text)
		c.test_view,c.test_payload,c.test_sel = view,obj,intrinsics.objc_find_selector("setMarkedText:selectedRange:replacementRange:")
		intrinsics.objc_send(nil,view,"setMarkedText:selectedRange:replacementRange:",obj,NS._NSRange{NS.UInteger(n),0},repl)
	}
	step = "mark"
	mark(c,view,"にほん",3,missing)
	if !intrinsics.objc_send(bool,view,"hasMarkedText") || !b.panel.comp.active || !host.composing(ws) {return false}
	range := intrinsics.objc_send(NS._NSRange,view,"markedRange")
	if range.length != 3 {return false}
	step = "composition queries"
	selected := intrinsics.objc_send(NS._NSRange,view,"selectedRange")
	if selected.location != range.location+range.length {return false}
	actual: NS._NSRange
	sub := intrinsics.objc_send(^NS.Object,view,"attributedSubstringForProposedRange:actualRange:",range,&actual)
	if sub == nil || actual != range {return false}
	rect := intrinsics.objc_send(NS.Rect,view,"firstRectForCharacterRange:actualRange:",range,&actual)
	if rect.size.height <= 0 || actual.location == missing.location {return false}
	point := rect.origin
	point.y += rect.size.height/2
	idx := intrinsics.objc_send(NS.UInteger,view,"characterIndexForPoint:",point)
	if idx == missing.location {return false}
	step = "replace"
	mark(c,view,"日本",2,range)
	if !strings.contains(re.state(&b.panel).content.text,"日本") || !b.panel.comp.active {return false}
	// Re-select this pane's number so the rest of the scenario keeps the same owner.
	codes := [9]u16{18, 19, 20, 21, 23, 22, 26, 28, 25}
	if b.spec_index < 0 || b.spec_index >= len(codes) {return false}
	if !host.focus_command(ws,{kind=.Down,key_code=codes[b.spec_index],modifiers={.Command}},now) || host.composing(ws) {return false}
	if !send_equivalent(ws,6,"z") {return false}
	mark(c,view,"日本",2,missing)
	step = "cancel"
	c.test_view,c.test_payload,c.test_sel = view,nil,intrinsics.objc_find_selector("cancelOperation:")
	intrinsics.objc_send(nil,view,"cancelOperation:",(^NS.Object)(nil))
	original := ws.specs[b.spec_index].rich_text
	if host.composing(ws) || re.state(&b.panel).content.text != original {return false}
	step = "commit"
	mark(c,view,"にほん",3,missing)
	commit := test_string("日本語")
	c.test_view,c.test_payload,c.test_sel = view,commit,intrinsics.objc_find_selector("insertText:replacementRange:")
	intrinsics.objc_send(nil,view,"insertText:replacementRange:",commit,missing)
	if host.composing(ws) || !strings.contains(re.state(&b.panel).content.text,"日本語") {return false}
	step = "undo"
	if !send_equivalent(ws,6,"z") || re.state(&b.panel).content.text != original {return false}
	step = "bad UTF-16"
	lone := [1]u16{0xd800}
	bad := NS.String.alloc()->initWithCharacters(&lone[0],1)
	defer (^NS.Object)(bad)->release()
	c.test_view,c.test_payload,c.test_sel = view,bad,intrinsics.objc_find_selector("insertText:replacementRange:")
	intrinsics.objc_send(nil,view,"insertText:replacementRange:",bad,missing)
	if b.bridge.session.last != .Invalid_UTF8 || re.state(&b.panel).content.text != original {return false}
	step = "unmark"
	mark(c,view,"仮名",2,missing)
	c.test_view,c.test_payload,c.test_sel = view,nil,intrinsics.objc_find_selector("unmarkText")
	intrinsics.objc_send(nil,view,"unmarkText")
	if host.composing(ws) || !strings.contains(re.state(&b.panel).content.text,"仮名") {return false}
	if !send_equivalent(ws,6,"z") || re.state(&b.panel).content.text != original {return false}
	fmt.eprintln("workspace IME passed mark, replace, cancel, commit, undo and malformed UTF-16")
	return true
}

// Send an NSEvent to the installed shortcut handler. One invocation is
// permitted, and only for this view, selector and object.
send_equivalent :: proc(ws: ^host.Workspace, code: u16, chars: string, shift := false) -> bool {
	NS.scoped_autoreleasepool()
	view := (^NS.Object)(ws.app.native.view)
	text := test_string(chars)
	event := intrinsics.objc_send(^NS.Object,(^NS.Object)(intrinsics.objc_find_class("NSEvent")),
		"keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:",
		NS.UInteger(10),NS.Point{},NS.UInteger(1<<20 | (1<<17 if shift else 0)),f64(0),
		NS.Integer(ws.app.native.window->windowNumber()),rawptr(nil),text,text,bool(false),code)
	if event == nil {return false}
	c := &ws.text_client
	c.test_view,c.test_payload,c.test_sel = view,event,intrinsics.objc_find_selector("performKeyEquivalent:")
	defer {c.test_view,c.test_payload,c.test_sel = nil,nil,nil}
	return intrinsics.objc_send(bool,view,"performKeyEquivalent:",event) && c.test_sel == nil
}
