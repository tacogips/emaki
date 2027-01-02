#+build darwin
// Drives the installed NSTextInputClient selectors of the workspace Stream pane
// on a never-shown window. Draw has no text client and Code is the other owner.
// No input source, shared clipboard, activation or global event is used.
package main

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "emaki:composer"
import "emaki:controls"
import "emaki:document"
import ed "emaki:editor"
import re "emaki:rich_editor"
import "emaki:stream"
import strip "emaki:strip"
import sw "emaki:strip_window"
import host "emaki:workspace_host"
import gtext "../../vendor/gekko/text"
import ime "../../vendor/gekko/ime"
import win "../../vendor/gekko/window"

DRAW :: 0
STREAM :: 1
CODE :: 2
SENTINEL :: max(uint)
INSET :: controls.EDGE
INSET_Y :: controls.STANDARD_GAP
ROW_HEIGHT :: 20.0
FONT_SIZE :: 14.0

Reaction :: enum {Commit, Newline, Idle, Close}
Conversion :: enum {None, Blur_Cycle}

Probe :: struct {
	mode: string,
	ws: ^host.Workspace,
	app: ^sw.App,
	step, interpreted, converted, checks: int,
	want: int, // expected text owner box, -1 for none
	reaction: Reaction,
	conversion: Conversion,
	submits, calls, calls_at_close: int,
	submitted_id, reply: u64,
	submitted: [256]u8,
	submitted_len: int,
	failed, finished: bool,
}

probe: Probe

expect :: proc(ok: bool, loc := #caller_location) -> bool {
	probe.checks += 1
	if !ok {
		probe.failed = true
		fmt.eprintfln("STREAM_PANE_FAIL step=%d %v", probe.step, loc)
	}
	return ok
}

scenario :: proc(name: string) {fmt.println("SCENARIO", name)}

box :: proc(i: int) -> ^host.Pane_Box {return probe.ws.boxes[i]}
view :: proc() -> ^NS.Object {return (^NS.Object)(probe.ws.app.native.view)}
controller :: proc() -> ^composer.Controller {return &box(STREAM).stream.controller}
draft :: proc() -> string {return composer.controller_draft(controller())}
count :: proc() -> uint {return composer.controller_history_count(controller())}
entry :: proc(i: uint) -> composer.History_Entry {
	e, ok := composer.controller_history_entry_at(controller(), i)
	expect(ok)
	return e
}
code_text :: proc() -> string {return ed.engine_text(&box(CODE).eng)}

// --- observer ---------------------------------------------------------------

submitted :: proc(user: rawptr, index: int, key, id: u64, text: string) {
	probe.submits += 1
	probe.submitted_id = id
	probe.submitted_len = copy(probe.submitted[:], text)
	reply, err := host.stream_start(probe.ws, key)
	expect(index == STREAM && err == .None)
	probe.reply = reply
}

// The full run replies and finishes on the second call. The close run leaves the
// stream open and keeps asking.
service :: proc(user: rawptr, key: u64, now: u64) -> bool {
	probe.calls += 1
	// The open stream of the close run is written once, so that frames settle.
	if probe.mode == "close" && probe.calls > 1 {return true}
	applied, err := host.stream_append(probe.ws, key, probe.reply, "reply ")
	if probe.mode == "close" {
		expect(applied && err == .None)
		return true
	}
	expect(applied && err == .None)
	finished, ferr := host.stream_finish(probe.ws, key, probe.reply)
	expect(finished && ferr == .None)
	return false
}

// --- selectors --------------------------------------------------------------

string_object :: proc(s: string) -> ^NS.Object {
	obj := NS.String.alloc()->initWithBytes(raw_data(s), NS.UInteger(len(s)), NS.UTF8StringEncoding)
	(^NS.Object)(obj)->autorelease()
	return (^NS.Object)(obj)
}

// One-shot authorization for exactly this selector and payload.
authorize :: proc(payload: rawptr, sel: NS.SEL) {
	c := &probe.ws.text_client
	c.test_view, c.test_payload, c.test_sel = view(), payload, sel
}

missing :: proc() -> NS._NSRange {return host.missing_range()}
nsrange :: proc(loc, len: uint) -> NS._NSRange {return {NS.UInteger(loc), NS.UInteger(len)}}

mark_object :: proc(obj: ^NS.Object, rel, repl: NS._NSRange) {
	authorize(obj, intrinsics.objc_find_selector("setMarkedText:selectedRange:replacementRange:"))
	intrinsics.objc_send(nil, view(), "setMarkedText:selectedRange:replacementRange:", obj, rel, repl)
}

mark :: proc(text: string, rel_loc: uint = SENTINEL, rel_len: uint = 0) {
	rel := missing() if rel_loc == SENTINEL else nsrange(rel_loc, rel_len)
	mark_object(string_object(text), rel, missing())
}

insert_object :: proc(obj: ^NS.Object, repl: NS._NSRange) {
	authorize(obj, intrinsics.objc_find_selector("insertText:replacementRange:"))
	intrinsics.objc_send(nil, view(), "insertText:replacementRange:", obj, repl)
}

insert :: proc(text: string) {insert_object(string_object(text), missing())}

unmark :: proc() {
	authorize(nil, intrinsics.objc_find_selector("unmarkText"))
	intrinsics.objc_send(nil, view(), "unmarkText")
}

cancel :: proc() {
	authorize(nil, intrinsics.objc_find_selector("cancelOperation:"))
	intrinsics.objc_send(nil, view(), "cancelOperation:", rawptr(nil))
}

command :: proc(sel: NS.SEL) {
	authorize(rawptr(sel), intrinsics.objc_find_selector("doCommandBySelector:"))
	intrinsics.objc_send(nil, view(), "doCommandBySelector:", sel)
}

key_event :: proc(code: u16, chars: string, flags: NS.UInteger) -> ^NS.Object {
	typed := string_object(chars)
	return intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSEvent")),
		"keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:",
		NS.UInteger(10), NS.Point{}, flags, f64(0),
		NS.Integer(probe.ws.app.native.window->windowNumber()), rawptr(nil), typed, typed, bool(false), code)
}

key :: proc(code: u16, chars: string) {
	event := key_event(code, chars, 0)
	authorize(event, intrinsics.objc_find_selector("keyDown:"))
	intrinsics.objc_send(nil, view(), "keyDown:", event)
}

// A Command chord.
equivalent :: proc(code: u16, chars: string) -> bool {
	event := key_event(code, chars, 1 << 20)
	authorize(event, intrinsics.objc_find_selector("performKeyEquivalent:"))
	return intrinsics.objc_send(bool, view(), "performKeyEquivalent:", event)
}

command_key :: proc(code: u16, chars: string) {
	event := key_event(code, chars, 1 << 20)
	authorize(event, intrinsics.objc_find_selector("keyDown:"))
	intrinsics.objc_send(nil, view(), "keyDown:", event)
}

selected :: proc() -> NS._NSRange {return intrinsics.objc_send(NS._NSRange, view(), "selectedRange")}
marked :: proc() -> NS._NSRange {return intrinsics.objc_send(NS._NSRange, view(), "markedRange")}
has_mark :: proc() -> bool {return intrinsics.objc_send(bool, view(), "hasMarkedText")}

substring :: proc(r: NS._NSRange, actual: ^NS._NSRange) -> (string, bool) {
	obj := intrinsics.objc_send(^NS.AttributedString, view(), "attributedSubstringForProposedRange:actualRange:", r, actual)
	if obj == nil {return "", false}
	return obj->string()->odinString(), true
}

first_rect :: proc(r: NS._NSRange, actual: ^NS._NSRange) -> NS.Rect {
	return intrinsics.objc_send(NS.Rect, view(), "firstRectForCharacterRange:actualRange:", r, actual)
}

index_at :: proc(x, y: f64) -> NS.UInteger {
	return intrinsics.objc_send(NS.UInteger, view(), "characterIndexForPoint:", NS.Point{NS.Float(x), NS.Float(y)})
}

interpret :: proc "c" (self: rawptr, _: NS.SEL, events: rawptr) {
	w := win.bound_window(self)
	if w == nil || events == nil {return}
	context = w.ctx
	probe.interpreted += 1
	switch probe.reaction {
	case .Commit:
		event := intrinsics.objc_send(^NS.Object, (^NS.Object)(events), "firstObject")
		insert_object(intrinsics.objc_send(^NS.Object, event, "characters"), missing())
	case .Newline:
		command(intrinsics.objc_find_selector("insertNewline:"))
	case .Idle:
	case .Close:
		mark("か")
		expect(has_mark())
		probe.calls_at_close = probe.calls
		win.request_close(w)
		insert("late")
		expect(w.stopped && draft() == "")
		probe.finished = true
	}
}

// An NSString whose length runs a workspace transition during conversion.
converting_length :: proc "c" (self: rawptr, _: NS.SEL) -> NS.UInteger {
	w := probe.app.win
	context = w.ctx
	probe.converted += 1
	if probe.conversion == .Blur_Cycle {
		before := strings.clone(draft(), context.temp_allocator)
		insert("nested")
		expect(draft() == before)
		host.workspace_focus(w, probe.app, false)
		host.workspace_focus(w, probe.app, true)
	}
	probe.conversion = .None
	return 1
}

converting_characters :: proc "c" (self: rawptr, _: NS.SEL, out: [^]u16, range: NS._NSRange) {
	for i in 0 ..< int(range.length) {out[i] = 'x'}
}

converting_character :: proc "c" (self: rawptr, _: NS.SEL, index: NS.UInteger) -> u16 {return 'x'}

converting_object :: proc() -> ^NS.Object {
	@(static) cls: NS.Class
	if cls == nil {
		cls = ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSString"), "EmakiStreamConvertingString", 0)
		ok := bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("length"), auto_cast converting_length, "Q@:")) &&
		      bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("getCharacters:range:"), auto_cast converting_characters, "v@:^S{_NSRange=QQ}")) &&
		      bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("characterAtIndex:"), auto_cast converting_character, "S@:Q"))
		expect(ok)
		ObjC.objc_registerClassPair(cls)
	}
	obj := (^NS.Object)(ObjC.class_createInstance(cls, 0))
	obj->autorelease()
	return obj
}

// An input context that answers a discard with a late insertion, while armed.
Discard_Probe :: struct {
	armed: bool,
	calls: int,
	object: ^NS.Object,
	next: proc "c" (self: rawptr, sel: NS.SEL) -> rawptr,
}
discard_probe: Discard_Probe

probe_input_context :: proc "c" (self: rawptr, sel: NS.SEL) -> rawptr {
	if discard_probe.armed {return rawptr(discard_probe.object)}
	return discard_probe.next(self, sel)
}

probe_discard :: proc "c" (self: rawptr, _: NS.SEL) {
	context = probe.ws.app.win.ctx
	discard_probe.calls += 1
	// Gekko may send before detach. Neither pane may receive the late text.
	insert("late")
}

probe_invalidate :: proc "c" (self: rawptr, _: NS.SEL) {}

install_input_context :: proc(cls: NS.Class) -> bool {
	sel := ObjC.sel_registerName("inputContext")
	discard_probe.next = auto_cast ObjC.class_getMethodImplementation(ObjC.class_getSuperclass(cls), sel)
	fake := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiStreamDiscardContext", 0)
	ok := bool(ObjC.class_addMethod(fake, ObjC.sel_registerName("discardMarkedText"), auto_cast probe_discard, "v@:")) &&
	      bool(ObjC.class_addMethod(fake, ObjC.sel_registerName("invalidateCharacterCoordinates"), auto_cast probe_invalidate, "v@:"))
	ObjC.objc_registerClassPair(fake)
	discard_probe.object = (^NS.Object)(ObjC.class_createInstance(fake, 0))
	return ok && discard_probe.object != nil && bool(ObjC.class_addMethod(cls, sel, auto_cast probe_input_context, "@@:"))
}

install :: proc(cls: NS.Class) -> bool {
	return host.install_text_client(cls) && install_input_context(cls) && bool(ObjC.class_addMethod(cls,
		ObjC.sel_registerName("interpretKeyEvents:"), auto_cast interpret, "v@:@"))
}

// --- scenarios --------------------------------------------------------------

clear_draft :: proc() {
	_ = equivalent(0, "a")
	command(intrinsics.objc_find_selector("cancelOperation:"))
	insert_object(string_object(""), missing())
	expect(draft() == "")
}

set_draft :: proc(value: string) {
	clear_draft()
	insert(value)
	expect(draft() == value)
}

check_boundaries :: proc() {
	scenario("utf16_boundaries")
	set_draft("A\U0001F600e\u0301Z")
	units := [6]uint{0, 1, 3, 4, 5, 6}
	bytes := [6]uint{0, 1, 5, 6, 8, 9}
	for u, i in units {
		composer.controller_set_selection(controller(), document.selection_cursor(bytes[i]))
		expect(selected() == nsrange(u, 0))
	}
	composer.controller_set_selection(controller(), {8, 5})
	expect(selected() == nsrange(3, 2) && !has_mark() && marked() == missing())
	actual := missing()
	sub, ok := substring(nsrange(1, 2), &actual)
	expect(ok && sub == "\U0001F600" && actual == nsrange(1, 2))
}

check_japanese :: proc() {
	scenario("japanese_composition")
	set_draft("A")
	mark("かな", 1, 1)
	expect(draft() == "A" && has_mark() && marked() == nsrange(1, 2) && selected() == nsrange(2, 1))
	actual := missing()
	sub, ok := substring(nsrange(2, 1), &actual)
	expect(ok && sub == "な" && actual == nsrange(2, 1))
	mark("かんじ")
	expect(marked() == nsrange(1, 3) && selected() == nsrange(4, 0) && draft() == "A")
	insert("漢字")
	expect(draft() == "A漢字" && !has_mark() && selected() == nsrange(3, 0))
	_ = equivalent(6, "z")
	expect(draft() == "A")
}

check_equal_reconversion :: proc() {
	discard_probe.armed, discard_probe.calls = true, 0
	defer discard_probe.armed = false
	for commit in ([2]bool{true, false}) {
		set_draft("A日本Z")
		composer.controller_set_selection(controller(), {1, 7})
		mark("日本", 0, 2)
		expect(has_mark() && selected() == nsrange(1, 2))
		if commit {insert("日本")} else {unmark()}
		expect(draft() == "A日本Z" && !has_mark() && selected() == nsrange(3, 0))
		expect(discard_probe.calls == 0)
		_ = equivalent(6, "z")
		expect(draft() == "")
	}
}

check_cancel :: proc() {
	scenario("cancel_routes")
	discard_probe.armed, discard_probe.calls = true, 0
	defer discard_probe.armed = false
	set_draft("A")
	mark("かな")
	cancel()
	expect(draft() == "A" && !has_mark())
	mark("かな")
	command(intrinsics.objc_find_selector("cancelOperation:"))
	expect(draft() == "A" && !has_mark())
	cancel()
	unmark()
	expect(draft() == "A")
	mark("か")
	unmark()
	expect(draft() == "Aか" && !has_mark() && discard_probe.calls == 0)
}

check_refusals :: proc() {
	scenario("refusals")
	set_draft("A\U0001F600Z")
	lone := [1]u16{0xD800}
	raw := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSString")), "alloc")
	malformed := intrinsics.objc_send(^NS.Object, raw, "initWithCharacters:length:", &lone[0], NS.UInteger(1))
	insert_object(malformed, missing())
	expect(draft() == "A\U0001F600Z")
	malformed->release()
	bad := [?]NS._NSRange{nsrange(2, 0), nsrange(1, 1), nsrange(9, 0), nsrange(1, max(uint))}
	for r in bad {
		insert_object(string_object("x"), r)
		mark_object(string_object("x"), missing(), r)
		expect(draft() == "A\U0001F600Z" && !has_mark())
		actual := nsrange(0, 0)
		sub, found := substring(r, &actual)
		switch r {
		case nsrange(1, 1): expect(found && sub == "\U0001F600" && actual == nsrange(1, 2))
		case nsrange(1, max(uint)): expect(found && sub == "\U0001F600Z" && actual == nsrange(1, 3))
		case: expect(!found && actual == missing())
		}
	}
	mark("か")
	mark_object(string_object("x"), missing(), nsrange(0, 1))
	expect(marked() == nsrange(0, 1) && draft() == "A\U0001F600Z")
	value, ok := substring(nsrange(0, 5), nil)
	expect(ok && value == "x\U0001F600Zか")
	cancel()
}

check_marked_shortcuts :: proc() {
	scenario("shortcuts_while_marked")
	discard_probe.armed, discard_probe.calls = true, 0
	defer discard_probe.armed = false
	set_draft("A")
	mark("かな")
	submits := probe.submits
	_ = equivalent(0, "a")
	_ = equivalent(36, "\r")
	expect(has_mark() && draft() == "A" && marked() == nsrange(1, 2) && probe.submits == submits)
	_ = equivalent(6, "z")
	expect(!has_mark() && draft() == "A" && selected() == nsrange(1, 0) && discard_probe.calls == 1)
	mark("かな")
	_ = equivalent(9, "v")
	expect(!has_mark() && draft() == "AかなP" && discard_probe.calls == 2)
	for value in ([5]string{"\r", "\n", "\x03", "", "\x01"}) {
		set_draft("A")
		mark("かな", 0, 1)
		w := probe.app.win
		focus_before := win.focus_state(w)
		defer win.focus_seed(w, focus_before.key, focus_before.responder)
		win.focus_seed(w, false, focus_before.responder)
		host.workspace_focus(w, probe.app, false)
		win.focus_seed(w, true, focus_before.responder)
		host.workspace_focus(w, probe.app, true)
		expect(has_mark())
		if value == "" {command(intrinsics.objc_find_selector("insertNewline:"))} else {insert(value)}
		expect(!has_mark() && draft() == ("Aかな" if value == "\x01" else "Aかな\n"))
		if value != "\x01" {
			expect(equivalent(6, "z") && draft() == "Aかな")
		}
		expect(equivalent(6, "z") && draft() == "A")
	}
	set_draft("A")
	mark("かな")
	before_keys := probe.interpreted
	command_key(0, "a")
	command_key(8, "c")
	command_key(16, "y")
	expect(probe.interpreted == before_keys && has_mark() && draft() == "A")
	cancel()
	set_draft("A")
	discard_probe.calls = 0
	mark("かな")
	probe.reaction = .Idle
	interpreted := probe.interpreted
	key(53, "\x1b")
	expect(probe.interpreted == interpreted+1 && has_mark() && draft() == "A" && discard_probe.calls == 0)
	cancel()
	expect(!has_mark() && discard_probe.calls == 0)
	// lifetime: the Stream controller owns the engine through this press and has not submitted.
	e := composer.controller_code_engine(controller())
	if !expect(e != nil) {return}
	mark("かな")
	b := box(STREAM)
	at := [2]f64{b.body.x + INSET + 1, b.body.y + b.body.h * 0.75}
	ed.engine_set_read_only(e, true)
	refused := host.component_pointer(b, sw.Pointer_Event{phase=.Down, button=.Left, window=at})
	expect(refused.handled && has_mark() && draft() == "A" && discard_probe.calls == 0)
	ed.engine_set_read_only(e, false)
	reply := host.component_pointer(b, sw.Pointer_Event{phase = .Down, button = .Left, window = at})
	expect(reply.handled && !has_mark() && discard_probe.calls == 1 && draft() == "Aかな")
	_ = host.component_pointer(b, sw.Pointer_Event{phase = .Up, button = .Left, window = at})
}

check_submit :: proc() {
	scenario("return_and_submit")
	set_draft("")
	probe.reaction = .Commit
	interpreted := probe.interpreted
	key(4, "h")
	expect(probe.interpreted == interpreted+1 && draft() == "h")
	probe.reaction = .Newline
	key(36, "\r")
	expect(draft() == "h\n" && probe.submits == 0)
	insert("送信")
	_ = equivalent(36, "\r")
	expect(probe.submits == 1 && string(probe.submitted[:probe.submitted_len]) == "h\n送信" && draft() == "")
	if expect(count() == 2) {
		first := entry(0)
		expect(first.id == probe.submitted_id && first.role == stream.Role.User && first.content == "h\n送信")
	}
}

// Runs once the service cadence has called the observer.
check_reply :: proc() {
	scenario("callback_starts_stream")
	if expect(count() == 2) {
		reply := entry(1)
		expect(reply.id == probe.reply && reply.role == stream.Role.Assistant && reply.content == "reply " && !reply.streaming)
	}
	applied, err := host.stream_append(probe.ws, probe.ws.dec_keys[STREAM], probe.reply, "late")
	expect(!applied && err == .None)
}

width :: proc(s: string) -> f64 {
	line: gtext.Line
	if !expect(gtext.line_init(&line, s, "", FONT_SIZE) == .None) {return 0}
	defer gtext.line_destroy(&line)
	return gtext.line_metrics(&line).advance
}

// Screen rectangle of a window rectangle given in top-left logical points.
screen :: proc(x, y, w, h: f64) -> NS.Rect {
	origin := intrinsics.objc_send(NS.Point, (^NS.Object)(probe.ws.app.native.window), "convertPointToScreen:", NS.Point{})
	r: NS.Rect
	r.origin = {origin.x + NS.Float(x), origin.y + NS.Float(probe.ws.metrics.height - y - h)}
	r.size = {NS.Float(w), NS.Float(h)}
	return r
}

near :: proc(a, b: NS.Rect) -> bool {
	close :: proc(a, b: NS.Float) -> bool {return abs(f64(a)-f64(b)) < 0.51}
	return close(a.origin.x, b.origin.x) && close(a.origin.y, b.origin.y) &&
	       close(a.size.width, b.size.width) && close(a.size.height, b.size.height)
}

check_queries :: proc() {
	scenario("queries_and_rectangle")
	set_draft("abc")
	b := box(STREAM)
	x := b.body.x + INSET
	y := b.body.y + b.body.h/2 + INSET_Y
	actual := missing()
	rect := first_rect(nsrange(1, 0), &actual)
	want := screen(x + width("a"), y, 1, ROW_HEIGHT) // the caret is one point wide
	if !expect(actual == nsrange(1, 0) && near(rect, want)) {
		fmt.eprintfln("rect %v want %v", rect, want)
	}
	mid := f64(rect.origin.y) + ROW_HEIGHT/2
	expect(index_at(f64(rect.origin.x)+0.5, mid) == 1)
	expect(index_at(f64(rect.origin.x), mid + b.body.h) == NS.UInteger(ime.NOT_FOUND))
}

// Code and Stream own the view in turn and neither writes the other.
check_code :: proc() {
	stream_draft := strings.clone(draft(), context.temp_allocator)
	before := len(code_text())
	insert("C")
	expect(len(code_text()) == before+1 && draft() == stream_draft)
}

settled :: proc(ws: ^host.Workspace, app: ^sw.App) -> bool {
	h := &app.host
	if !ws.published || ws.published_metrics != ws.metrics || h.lc.ack < h.lc.demand ||
	   sw.lc_occupied(&h.lc) != 0 || !h.hits_ok || h.anim || h.sched.has || h.cnt.completions == 0 {return false}
	want := box(probe.want) if probe.want >= 0 else nil
	return ws.text_client.owner == want && !ws.ime_pending_detach
}

focus_pane :: proc(i: int) {
	expect(host.focus(probe.ws, probe.ws.dec_keys[i], sw.now_ms(probe.app)) == .None)
	probe.want = -1 if i == DRAW else i
}

// Each step runs after the previous publication settles.
advance_full :: proc() -> bool {
	switch probe.step {
	case 0:
		check_boundaries()
		check_japanese()
		check_equal_reconversion()
		check_cancel()
		check_refusals()
		check_marked_shortcuts()
		check_submit()
	case 1:
		// The reply arrives from the service cadence, not from this step.
		if probe.calls == 0 {
			probe.step -= 1
			sw.host_damage(&probe.ws.app.host)
			return true
		}
		check_reply()
		check_queries()
	case 2:
		scenario("stream_code_stream")
		set_draft("kept")
		discard_probe.armed, discard_probe.calls = true, 0
		mark("か")
		focus_pane(CODE)
	case 3:
		discard_probe.armed = false
		expect(discard_probe.calls == 1 && code_text() == "fn")
		expect(draft() == "keptか" && !composer.controller_marked(controller()))
		check_code()
		focus_pane(STREAM)
	case 4:
		before := strings.clone(code_text(), context.temp_allocator)
		insert("S")
		expect(draft() == "keptかS" && code_text() == before)
		scenario("blur_during_conversion")
		probe.conversion = .Blur_Cycle
		converted := probe.converted
		insert_object(converting_object(), missing())
		expect(probe.converted > converted && draft() == "keptかS")
	case 5:
		scenario("draft_kept")
		discard_probe.armed, discard_probe.calls = true, 0
		composer.controller_set_selection(controller(), {7, 8})
		mark("S", 0, 1)
		expect(has_mark())
		focus_pane(DRAW)
	case 6:
		discard_probe.armed = false
		expect(discard_probe.calls == 1 && !composer.controller_marked(controller()))
		expect(composer.controller_selection(controller()) == document.selection_cursor(8))
		expect(ime.bound_session(view()) == nil && draft() == "keptかS")
		insert("D")
		expect(draft() == "keptかS")
		focus_pane(STREAM)
	case 7:
		insert("!")
		expect(draft() == "keptかS!")
		probe.finished = true
		win.request_close(probe.app.win)
		return false
	case:
		return false
	}
	return true
}

advance_close :: proc() -> bool {
	switch probe.step {
	case 0:
		set_draft("go")
		_ = equivalent(36, "\r")
		expect(probe.submits == 1 && count() == 2 && entry(1).streaming)
	case:
		if probe.calls == 0 {
			sw.host_damage(&probe.ws.app.host)
			return true
		}
		expect(entry(1).streaming)
		probe.reaction = .Close
		discard_probe.armed, discard_probe.calls = true, 0
		mark("か")
		key(51, "\x7f")
		return false
	}
	return true
}

tick :: proc(ws: ^host.Workspace, app: ^sw.App, now: u64) -> bool {
	probe.ws, probe.app = ws, app
	if now > 60000 || ws.failed || app.host.failed || probe.failed {
		expect(!probe.failed && !ws.failed && now <= 60000)
		win.request_close(app.win)
		return false
	}
	if !app.host.active {
		host.workspace_focus(app.win, app, true)
		return true
	}
	if !settled(ws, app) {return true}
	NS.scoped_autoreleasepool()
	more := advance_close() if probe.mode == "close" else advance_full()
	probe.step += 1
	return more
}

verdict :: proc(ws: ^host.Workspace, app: ^sw.App, r: win.Result) -> bool {
	expect(ws.text_client.owner == nil && !ws.ime_registered)
	if probe.mode == "close" && !expect(discard_probe.calls == 1) {
		fmt.eprintfln("Stream close sent %d discards", discard_probe.calls)
	}
	expect(r.gpu.submitted == r.gpu.finished && r.gpu.failed == 0)
	return true
}

main :: proc() {
	if len(os.args) != 2 || os.args[1] != "full" && os.args[1] != "close" {os.exit(2)}
	probe.mode = os.args[1]
	probe.want = STREAM
	specs := [?]host.Pane_Spec{
		{kind=.Draw, title="Sketch", width=strip.proportion(1, 3)},
		{kind=.Stream, title="Stream", width=strip.proportion(1, 3)},
		{kind=.Code, title="Code", code_text="fn", width=strip.proportion(1, 3)},
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	ws: host.Workspace
	cfg := host.Config{
		requested_title = "Stream",
		observer = {stream_submitted = submitted, stream_service = service},
		clipboard = re.Clipboard{read=proc(_: rawptr) -> (string, bool, bool) {return "P", true, true}},
	}
	if host.init(&ws, cfg, specs[:], mem.tracking_allocator(&track)) != .None {os.exit(1)}
	key := ws.dec_keys[STREAM]
	r, ok := host.run_window(&ws, {title="Emaki stream pane", width=1200, height=600, smoke=true,
		smoke_installer=install, tick=tick, verdict=verdict, inert_required={.Init, .Service, .Draw, .Close}})
	if discard_probe.object != nil {discard_probe.object->release()}
	_, late := host.stream_append(&ws, key, probe.reply, "late")
	expect(late == .Stale)
	if probe.mode == "close" {expect(probe.calls > 0 && probe.calls == probe.calls_at_close)}
	clean := host.destroy(&ws)
	_, gone := host.stream_append(&ws, key, probe.reply, "late")
	expect(gone == .Invalid)
	leaks := len(track.allocation_map)
	for _, leak in track.allocation_map {fmt.eprintfln("STREAM_PANE_LEAK %d bytes at %v", leak.size, leak.location)}
	expect(leaks == 0 && len(track.bad_free_array) == 0)
	fmt.eprintfln("STREAM_PANE checks=%d failed=%v finished=%v clean=%v released=%d submitted=%d finished_gpu=%d",
		probe.checks, probe.failed, probe.finished, clean, r.released, r.submitted, r.finished)
	if !ok || probe.failed || !probe.finished || clean != .None || r.released != len(specs) ||
	   r.failed != 0 || r.submitted != r.finished {os.exit(1)}
	fmt.println("STREAM_PANE_OK", probe.mode)
}
