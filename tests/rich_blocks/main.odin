#+build darwin
// Drives the opted-in Rich pane of a never-shown window: the installed text client,
// the toolbar keys through the native key route, an injected chooser and both ways the
// pane lets go of its session. No sheet is ever begun. No input source, shared clipboard,
// activation or global event is used.
package main

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import rc "emaki:rich_commands"
import rich "emaki:rich"
import re "emaki:rich_editor"
import rt "emaki:rich_tools"
import strip "emaki:strip"
import sw "emaki:strip_window"
import host "emaki:workspace_host"
import ime "../../vendor/gekko/ime"
import win "../../vendor/gekko/window"

RICH :: 0
CODE :: 1
CHOSEN :: "/nonexistent/emaki/chosen.png"
COMMAND :: NS.UInteger(1 << 20)
OPTION :: NS.UInteger(1 << 19)

Probe :: struct {
	ws:           ^host.Workspace,
	app:          ^sw.App,
	step, checks: int,
	waits:        int,
	begins:       int,
	history:      int,
	want:         int, // expected text owner box, -1 for none
	failed, finished: bool,
}

probe: Probe

expect :: proc(ok: bool, loc := #caller_location) -> bool {
	probe.checks += 1
	if !ok {
		probe.failed = true
		fmt.eprintfln("RICH_BLOCKS_FAIL step=%d %v", probe.step, loc)
	}
	return ok
}

scenario :: proc(name: string) {fmt.println("SCENARIO", name)}

box :: proc(i: int) -> ^host.Pane_Box {return probe.ws.boxes[i]}
view :: proc() -> ^NS.Object {return (^NS.Object)(probe.ws.app.native.view)}
body :: proc() -> string {return re.state(&box(RICH).panel).content.text}
history :: proc() -> int {return re.state(&box(RICH).panel).history.undo}

chooser_begin :: proc(user: rawptr, media: rt.Media) -> (u64, bool) {
	probe.begins += 1
	return u64(probe.begins), true
}

chooser_poll :: proc(user: rawptr, request: u64, out: []u8) -> (rt.Choice, int) {
	return .Chosen, copy(out, CHOSEN)
}

chooser_cancel :: proc(user: rawptr, request: u64) {}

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

mark :: proc(text: string) {
	obj := string_object(text)
	authorize(obj, intrinsics.objc_find_selector("setMarkedText:selectedRange:replacementRange:"))
	intrinsics.objc_send(nil, view(), "setMarkedText:selectedRange:replacementRange:", obj, host.missing_range(), host.missing_range())
}

insert :: proc(text: string) {
	obj := string_object(text)
	authorize(obj, intrinsics.objc_find_selector("insertText:replacementRange:"))
	intrinsics.objc_send(nil, view(), "insertText:replacementRange:", obj, host.missing_range())
}

has_mark :: proc() -> bool {return intrinsics.objc_send(bool, view(), "hasMarkedText")}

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

equivalent :: proc(code: u16, chars: string, flags: NS.UInteger) -> bool {
	event := key_event(code, chars, flags)
	authorize(event, intrinsics.objc_find_selector("performKeyEquivalent:"))
	return intrinsics.objc_send(bool, view(), "performKeyEquivalent:", event)
}

// Nothing is interpreted by AppKit: a key that the pane leaves is dropped.
interpret :: proc "c" (self: rawptr, _: NS.SEL, events: rawptr) {}

install :: proc(cls: NS.Class) -> bool {
	return host.install_text_client(cls) && bool(ObjC.class_addMethod(cls,
		ObjC.sel_registerName("interpretKeyEvents:"), auto_cast interpret, "v@:@"))
}

// --- scenarios --------------------------------------------------------------

settled :: proc(ws: ^host.Workspace, app: ^sw.App) -> bool {
	h := &app.host
	if !ws.published || ws.published_metrics != ws.metrics || h.lc.ack < h.lc.demand ||
	   sw.lc_occupied(&h.lc) != 0 || !h.hits_ok || h.anim || h.sched.has || h.cnt.completions == 0 {return false}
	want := box(probe.want) if probe.want >= 0 else nil
	return ws.text_client.owner == want && !ws.ime_pending_detach
}

focus_pane :: proc(i: int) {
	expect(host.focus(probe.ws, probe.ws.dec_keys[i], sw.now_ms(probe.app)) == .None)
	probe.want = i
}

// Waits for the service turn that the condition needs.
await :: proc(ok: bool) -> bool {
	if ok {
		probe.waits = 0
		return true
	}
	probe.waits += 1
	if probe.waits > 400 {
		expect(false)
		return true
	}
	probe.step -= 1
	sw.host_damage(&probe.ws.app.host)
	return false
}

// Toolbar keys as AppKit delivers them: the chord as a key equivalent, the rest as keys.
chord :: proc() {expect(equivalent(17, "t", COMMAND | OPTION))}
right :: proc(times: int) {for _ in 0 ..< times {key(124, "\uF703")}}
press_key :: proc() {key(36, "\r")}

focused_button :: proc() -> (rt.Action, bool) {return rt.focused(&box(RICH).kit.tools)}

advance :: proc() -> bool {
	switch probe.step {
	case 0:
		scenario("compose")
		expect(box(RICH).kit != nil)
		mark("かな")
		expect(has_mark() && re.composing(&box(RICH).panel))
		// The toolbar is not offered during a mark.
		_ = equivalent(17, "t", COMMAND | OPTION)
		_, keyboard := focused_button()
		expect(!keyboard)
		insert("漢字")
		expect(!has_mark() && strings.contains(body(), "漢字"))
	case 1:
		scenario("chord_and_return")
		probe.history = history()
		before := strings.clone(body(), context.temp_allocator)
		chord()
		right(int(rt.Action.Right))
		action, keyboard := focused_button()
		expect(keyboard && action == .Right)
		press_key()
		expect(history() == probe.history + 1 && body() == before)
		blocks := rc.blocks(&box(RICH).panel.cmds)
		expect(len(blocks) == 1 && blocks[0].layout.align == rich.Block_Align.Right)
	case 2:
		scenario("chooser_key")
		probe.history = history()
		chord()
		// Keyboard mode starts at the last pressed button.
		right(int(rt.Action.Image) - int(rt.Action.Right))
		press_key()
		expect(probe.begins == 1)
	case 3:
		if !await(history() == probe.history + 1) {return true}
		scenario("blur_unbinds")
		chord()
		mark("か")
		focus_pane(CODE)
	case 4:
		_, keyboard := focused_button()
		expect(!keyboard && ime.bound_session(view()) != &box(RICH).bridge.session)
		expect(!box(RICH).session_attached)
		focus_pane(RICH)
	case 5:
		mark("か")
		expect(has_mark())
		scenario("close_while_composing")
		probe.finished = true
		win.request_close(probe.app.win)
		return false
	case:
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
	more := advance()
	probe.step += 1
	return more
}

verdict :: proc(ws: ^host.Workspace, app: ^sw.App, r: win.Result) -> bool {
	expect(ws.text_client.owner == nil && !ws.ime_registered)
	expect(r.gpu.submitted == r.gpu.finished && r.gpu.failed == 0)
	return true
}

main :: proc() {
	probe.want = RICH
	specs := [?]host.Pane_Spec{
		{kind=.Rich, title="Rich", rich_text="Field notes", width=strip.proportion(1, 2)},
		{kind=.Code, title="Code", code_text="fn", width=strip.proportion(1, 2)},
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	ws: host.Workspace
	cfg := host.Config{
		requested_title = "Rich",
		rich_editing = true,
		rich_chooser = {user = &probe, begin = chooser_begin, poll = chooser_poll, cancel = chooser_cancel},
		clipboard = re.Clipboard{},
	}
	if host.init(&ws, cfg, specs[:], mem.tracking_allocator(&track)) != .None {os.exit(1)}
	r, ok := host.run_window(&ws, {title="Emaki rich blocks", width=1200, height=600, smoke=true,
		smoke_installer=install, tick=tick, verdict=verdict, inert_required={.Init, .Service, .Draw, .Close}})
	clean := host.destroy(&ws)
	leaks := len(track.allocation_map)
	for _, leak in track.allocation_map {fmt.eprintfln("RICH_BLOCKS_LEAK %d bytes at %v", leak.size, leak.location)}
	expect(leaks == 0 && len(track.bad_free_array) == 0)
	fmt.eprintfln("RICH_BLOCKS checks=%d failed=%v finished=%v clean=%v released=%d submitted=%d finished_gpu=%d",
		probe.checks, probe.failed, probe.finished, clean, r.released, r.submitted, r.finished)
	if !ok || probe.failed || !probe.finished || clean != .None || r.released != len(specs) ||
	   r.failed != 0 || r.submitted != r.finished {os.exit(1)}
	fmt.println("RICH_BLOCKS_OK")
}
