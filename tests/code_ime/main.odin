#+build darwin
// Drives the installed NSTextInputClient selectors of the production workspace
// host on a never-shown window. Code and Rich are the two text owners and Draw
// has none. No input source, clipboard, activation or global event is used.
package main

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "emaki:controls"
import "emaki:document"
import ed "emaki:editor"
import el "emaki:editable_lasso"
import "emaki:lasso"
import re "emaki:rich_editor"
import strip "emaki:strip"
import sw "emaki:strip_window"
import host "emaki:workspace_host"
import "emaki:workspace_host/code_ime"
import gtext "../../vendor/gekko/text"
import ime "../../vendor/gekko/ime"
import win "../../vendor/gekko/window"

DRAW :: 0
CODE :: 1
RICH :: 2
SEED :: "A\U0001F600e\u0301Z"
RICH_SEED :: "rich seed"
ROW_HEIGHT :: 20.0
GUTTER :: controls.CODE_GUTTER_W
SENTINEL :: max(uint)

Reaction :: enum {Commit, Idle, Escape, Return_Commit, Blur_Cycle, To_Rich, Close}

Conversion :: enum {None, Focus_Rich, Blur_Cycle, Focus_Code}

Probe :: struct {
	mode: string,
	ws: ^host.Workspace,
	app: ^sw.App,
	step, interpreted, converted, checks: int,
	want: int, // expected text owner box, -1 for none
	reaction: Reaction,
	conversion: Conversion,
	old: code_ime.Scope,
	old_publication: u64,
	failed, finished: bool,
}

probe: Probe

expect :: proc(ok: bool, loc := #caller_location) -> bool {
	probe.checks += 1
	if !ok {
		probe.failed = true
		fmt.eprintfln("CODE_IME_FAIL step=%d %v", probe.step, loc)
	}
	return ok
}

scenario :: proc(name: string) {
	fmt.println("SCENARIO", name)
}

box :: proc(i: int) -> ^host.Pane_Box {return probe.ws.boxes[i]}
view :: proc() -> ^NS.Object {return (^NS.Object)(probe.ws.app.native.view)}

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

mark_object :: proc(obj: ^NS.Object, rel: NS._NSRange, repl: NS._NSRange) {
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

// A denied query gives no text, rectangle or index. selectedRange and markedRange repeat
// the last valid answer, which each caller compares itself.
queries_miss :: proc() -> bool {
	when host.QUERY_FIXTURE {host.query_calls = {}}
	actual := nsrange(0, 0)
	_, found := substring(nsrange(0, 1), &actual)
	if found || actual != missing() {return false}
	actual = nsrange(0, 0)
	rect := first_rect(nsrange(0, 1), &actual)
	ranges_ok := ime.bound_session(view()) != nil || selected() == missing() && marked() == missing() && !has_mark()
	ok := ranges_ok && actual == missing() &&
	      (rect == NS.Rect{}) && index_at(0, 0) == NS.UInteger(ime.NOT_FOUND)
	when host.QUERY_FIXTURE {ok = ok && host.query_calls == ([3]int{})}
	return ok
}

text :: proc() -> string {return ed.engine_text(&box(CODE).eng)}
shown :: proc() -> string {return ed.engine_text(host.code_engine(box(CODE)))}
selection :: proc() -> document.Selection {return ed.engine_selection(&box(CODE).eng)}
rich_text :: proc() -> string {return re.state(&box(RICH).panel).content.text}
undo_depth :: proc() -> uint {return document.history_undo_depth(ed.engine_history(&box(CODE).eng))}
redo_depth :: proc() -> uint {return document.history_redo_depth(ed.engine_history(&box(CODE).eng))}
composing :: proc() -> bool {return host.composing(probe.ws)}

Snapshot :: struct {
	text: string,
	sel: document.Selection,
	undo, redo: uint,
}

snapshot :: proc() -> Snapshot {
	return {strings.clone(text(), context.temp_allocator), selection(), undo_depth(), redo_depth()}
}

unchanged :: proc(s: Snapshot) -> bool {
	return text() == s.text && shown() == s.text && selection() == s.sel &&
	       undo_depth() == s.undo && redo_depth() == s.redo && !composing()
}

set_document :: proc(content: string, sel: document.Selection) {
	e := &box(CODE).eng
	ed.engine_select_all(e)
	_, err := ed.engine_insert_text(e, content)
	expect(err == .None)
	ed.engine_set_selection(e, sel)
	sw.host_damage(&probe.ws.app.host)
}

reset :: proc() {set_document(SEED, {8, 5})}

undo :: proc() {
	applied, err := ed.engine_undo(&box(CODE).eng)
	expect(applied && err == .None)
}

redo :: proc() {
	applied, err := ed.engine_redo(&box(CODE).eng)
	expect(applied && err == .None)
}

check_boundaries :: proc() {
	scenario("utf16_boundaries")
	reset()
	units := [6]uint{0, 1, 3, 4, 5, 6}
	bytes := [6]uint{0, 1, 5, 6, 8, 9}
	for u, i in units {
		ed.engine_set_selection(&box(CODE).eng, document.selection_cursor(bytes[i]))
		expect(selected() == nsrange(u, 0))
	}
	ed.engine_set_selection(&box(CODE).eng, {8, 5})
	expect(selected() == nsrange(3, 2) && !has_mark() && marked() == missing())
}

check_japanese :: proc() {
	scenario("japanese_composition")
	reset()
	depth := undo_depth()
	mark("かな", 1, 1)
	expect(shown() == "A\U0001F600かなZ" && text() == SEED && selection() == {8, 5})
	expect(has_mark() && composing() && marked() == nsrange(3, 2) && selected() == nsrange(4, 1))
	actual := missing()
	sub, ok := substring(nsrange(4, 1), &actual)
	expect(ok && sub == "な" && actual == nsrange(4, 1) && undo_depth() == depth)
	mark("かんじ")
	expect(marked() == nsrange(3, 3) && selected() == nsrange(6, 0) && undo_depth() == depth)
	insert("漢字")
	expect(text() == "A\U0001F600漢字Z" && shown() == text() && selection() == {11, 11})
	expect(selected() == nsrange(5, 0) && !has_mark() && undo_depth() == depth+1 && redo_depth() == 0)
	undo()
	expect(text() == SEED && selection() == {8, 5} && selected() == nsrange(3, 2))
	redo()
	expect(text() == "A\U0001F600漢字Z" && selection() == {11, 11})
}

check_cancel :: proc() {
	scenario("cancel_routes")
	reset()
	insert("x")
	undo()
	before := snapshot()
	expect(before.redo == 1)
	mark("かな")
	cancel()
	expect(unchanged(before))
	cancel()
	unmark()
	expect(unchanged(before))
	mark("かな")
	command(intrinsics.objc_find_selector("cancelOperation:"))
	expect(unchanged(before))
}

check_replacement :: proc() {
	scenario("explicit_replacement")
	reset()
	depth := undo_depth()
	mark("かな")
	mark_object(string_object("X"), missing(), nsrange(0, 1))
	expect(shown() == "X\U0001F600かなZ" && marked() == nsrange(0, 1) && undo_depth() == depth)
	unmark()
	expect(text() == "X\U0001F600かなZ" && !composing() && undo_depth() == depth+1)
	undo()
	expect(text() == SEED && selection() == {8, 5})

	scenario("repeated_marks")
	reset()
	depth = undo_depth()
	mark("かな")
	mark("かな")
	expect(shown() == "A\U0001F600かなZ" && marked() == nsrange(3, 2) && undo_depth() == depth)
	unmark()
	expect(undo_depth() == depth+1 && text() == "A\U0001F600かなZ")
	after := snapshot()
	unmark()
	expect(unchanged(after))
}

check_payloads :: proc() {
	scenario("empty_payload")
	reset()
	depth := undo_depth()
	mark("")
	expect(text() == "A\U0001F600Z" && selection() == {5, 5} && !composing() && undo_depth() == depth+1)
	reset()
	insert("")
	expect(text() == "A\U0001F600Z" && selection() == {5, 5})

	scenario("attributed_multiline")
	reset()
	attributed := NS.AttributedString.alloc()->initWithString((^NS.String)(string_object("x\ny")))
	(^NS.Object)(attributed)->autorelease()
	insert_object((^NS.Object)(attributed), missing())
	expect(text() == "A\U0001F600x\nyZ" && selection() == {8, 8})

	scenario("supplementary_selection")
	reset()
	mark("\U0001F600e\u0301", 2, 2)
	expect(marked() == nsrange(3, 4) && selected() == nsrange(5, 2))
	insert("\U0001F600e\u0301")
	expect(text() == "A\U0001F600\U0001F600e\u0301Z" && selection() == {12, 12})

	scenario("long_input")
	reset()
	long := strings.repeat("あ", 5000, context.temp_allocator)
	insert(long)
	expect(len(text()) == 5+len(long)+1 && selection() == document.selection_cursor(uint(5+len(long))))
}

check_refusals :: proc() {
	scenario("refusals")
	reset()
	before := snapshot()
	lone := [1]u16{0xD800}
	raw := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSString")), "alloc")
	malformed := intrinsics.objc_send(^NS.Object, raw, "initWithCharacters:length:", &lone[0], NS.UInteger(1))
	insert_object(malformed, missing())
	expect(unchanged(before))
	malformed->release()
	bad := [?]NS._NSRange{
		nsrange(2, 0), nsrange(1, 1), {NS.UInteger(ime.NOT_FOUND), 1}, nsrange(6, 1), nsrange(7, 0),
		nsrange(1, max(uint)),
	}
	for r in bad {
		insert_object(string_object("x"), r)
		expect(unchanged(before))
		mark_object(string_object("x"), missing(), r)
		expect(unchanged(before))
		actual := nsrange(0, 0)
		// Only this query is cut to the document and widened to whole characters.
		sub, found := substring(r, &actual)
		switch r {
		case nsrange(1, 1): expect(found && sub == "\U0001F600" && actual == nsrange(1, 2))
		case nsrange(1, max(uint)): expect(found && sub == "\U0001F600e\u0301Z" && actual == nsrange(1, 5))
		case: expect(!found && actual == missing())
		}
		actual = nsrange(0, 0)
		rect := first_rect(r, &actual)
		expect((rect == NS.Rect{}) && actual == missing())
	}
	mark("\U0001F600", 1, 0)
	expect(unchanged(before))
	mark("ab", 0, 9)
	expect(unchanged(before))
}

check_read_only :: proc() {
	scenario("read_only")
	reset()
	e := &box(CODE).eng
	before := snapshot()
	ed.engine_set_read_only(e, true)
	insert("x")
	mark("x")
	key(12, "q")
	expect(unchanged(before))
	ed.engine_set_read_only(e, false)
	mark("かな")
	ed.engine_set_read_only(e, true)
	unmark()
	expect(unchanged(before))
	ed.engine_set_read_only(e, false)
}

blur_mark :: proc() {
	w := probe.app.win
	focus_before := win.focus_state(w)
	defer win.focus_seed(w, focus_before.key, focus_before.responder)
	win.focus_seed(w, false, focus_before.responder)
	host.workspace_focus(w, probe.app, false)
	win.focus_seed(w, true, focus_before.responder)
	host.workspace_focus(w, probe.app, true)
	expect(has_mark())
}

check_rich_controls :: proc() {
	scenario("rich_stale_controls")
	original, err := strings.clone(rich_text(), context.allocator)
	if err != nil {expect(false); return}
	defer delete(original)
	for value in ([5]string{"\r", "\n", "\x03", "", "\x01"}) {
		expect(equivalent(0, "a"))
		mark_object(string_object("かな"), nsrange(0, 1), missing())
		blur_mark()
		if value == "" {command(intrinsics.objc_find_selector("insertNewline:"))} else {insert(value)}
		expect(!has_mark() && rich_text() == ("かな" if value == "\x01" else "かな\n"))
		if value != "\x01" {
			expect(equivalent(6, "z") && rich_text() == "かな")
		}
		expect(equivalent(6, "z") && rich_text() == original)
	}
}

check_keys :: proc() {
	scenario("printable_once")
	reset()
	probe.reaction = .Commit
	depth, interpreted := undo_depth(), probe.interpreted
	key(12, "q")
	expect(probe.interpreted == interpreted+1 && text() == "A\U0001F600qZ" && undo_depth() == depth+1)

	scenario("shortcuts_while_marked")
	reset()
	mark("かな")
	before := snapshot()
	visible := strings.clone(shown(), context.temp_allocator)
	_ = equivalent(0, "a")
	expect(shown() == visible && text() == before.text && selection() == before.sel && composing())
	_ = equivalent(6, "z")
	expect(!has_mark() && text() == SEED && selection() == {5, 5} &&
	       undo_depth() == before.undo)
	reset()
	mark("かな")
	probe.reaction, interpreted = .Idle, probe.interpreted
	key(51, "\x7f")
	expect(probe.interpreted == interpreted+1 && shown() == visible && composing())
	probe.reaction, interpreted = .Escape, probe.interpreted
	key(53, "\x1b")
	expect(probe.interpreted == interpreted+1 && text() == SEED && shown() == SEED && !composing())

	for value in ([5]string{"\r", "\n", "\x03", "", "\x01"}) {
		reset()
		mark_object(string_object("かな"), nsrange(0, 1), missing())
		blur_mark()
		if value == "" {command(intrinsics.objc_find_selector("insertNewline:"))} else {insert(value)}
		expect(!has_mark() && text() == ("A\U0001F600かなZ" if value == "\x01" else "A\U0001F600かな\nZ"))
		if value != "\x01" {
			expect(equivalent(6, "z") && text() == "A\U0001F600かなZ")
		}
		expect(equivalent(6, "z") && text() == SEED)
	}
	reset()
	mark("かな")
	interpreted = probe.interpreted
	for row in ([5]struct {code: u16, chars: string}{{0, "a"}, {8, "c"}, {38, "j"}, {1, "s"}, {36, "\r"}}) {
		command_key(row.code, row.chars)
	}
	expect(probe.interpreted == interpreted && has_mark() && shown() == visible)
	command_key(16, "y")
	expect(probe.interpreted == interpreted && has_mark() && shown() == visible)
	command_key(19, "2")
	expect(probe.interpreted == interpreted && !composing() && text() == "A\U0001F600かなZ")
	reset()
	scenario("handled_newline")
	reset()
	mark("かん")
	depth, interpreted = undo_depth(), probe.interpreted
	probe.reaction = .Return_Commit
	key(36, "\r")
	expect(probe.interpreted == interpreted+1 && text() == "A\U0001F600漢\nZ" && undo_depth() == depth+2)
}

check_vim :: proc() {
	scenario("vim_modes")
	reset()
	e := &box(CODE).eng
	expect(ed.engine_set_vim_enabled(e, true) == .None)
	before := snapshot()
	probe.reaction = .Commit
	interpreted := probe.interpreted
	mark("x")
	key(37, "l")
	expect(probe.interpreted == interpreted && text() == before.text && !composing())
	key(34, "i")
	expect(probe.interpreted == interpreted && text() == before.text)
	key(12, "q")
	expect(probe.interpreted == interpreted+1 && len(text()) == len(before.text)+1)
	expect(ed.engine_set_vim_enabled(e, false) == .None)
}

// Native delivery: performKeyEquivalent: reaches the focused Code pane through host_key.
start_hop :: proc() {
	expect(equivalent(38, "j") && host.code_hop_active(box(CODE)))
}

check_hop :: proc() {
	scenario("hop")
	set_document("aa bb cc dd", {0, 0})
	before := snapshot()
	probe.reaction = .Commit
	start_hop()
	expect(unchanged(before))
	interpreted := probe.interpreted
	key(53, "\x1b")
	expect(!host.code_hop_active(box(CODE)) && probe.interpreted == interpreted && unchanged(before))
	start_hop()
	mark("x")
	expect(!host.code_hop_active(box(CODE)) && composing())
	// The equivalent is consumed during composition without activating Hop.
	expect(equivalent(38, "j") && !host.code_hop_active(box(CODE)) && composing())
	cancel()
}

ignore_lasso :: proc(user: rawptr, ev: ^lasso.Event) {}

// Lasso stamps follow the painted engine, and a stroke never moves the
// selection or ends a composition.
check_lasso_projection :: proc() {
	scenario("lasso_projection")
	reset()
	b := box(CODE)
	h, err := host.attach_lasso(probe.ws, probe.ws.dec_keys[CODE], el.Sink{nil, ignore_lasso})
	if !expect(err == .None) {return}
	committed := host.lasso_inputs(b)
	mark("かな")
	marked_inputs := host.lasso_inputs(b)
	expect(marked_inputs != committed && marked_inputs.layout > committed.layout)
	expect(host.set_lasso_overlay(probe.ws, h, true) == .None)
	before := snapshot()
	visible := strings.clone(shown(), context.temp_allocator)
	at := [2]f64{b.body.x + GUTTER + 1, b.body.y + 1}
	reply := host.component_pointer(b, sw.Pointer_Event{phase = .Down, button = .Left, window = at})
	expect(reply.handled && el.phase(&b.lasso.att) == .Drawing)
	expect(composing() && shown() == visible && text() == before.text && selection() == before.sel)
	expect(host.set_lasso_overlay(probe.ws, h, false) == .None && el.phase(&b.lasso.att) == .Idle)
	cancel()
	// Cancelling restores the committed revision. Only the projection count
	// keeps a publication made before the mark from becoming current again.
	restored := host.lasso_inputs(b)
	expect(restored.source == committed.source && restored.layout > marked_inputs.layout)
	expect(host.detach_lasso(probe.ws, h) == .None)
}

prefix :: proc(s: string) -> f64 {
	if len(s) == 0 {return 0}
	line: gtext.Line
	if !expect(gtext.line_init(&line, s, "", f64(ed.engine_font_size(&box(CODE).eng))) == .None) {return 0}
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
	close :: proc(a, b: NS.Float) -> bool {return abs(f64(a)-f64(b)) < 0.5}
	return close(a.origin.x, b.origin.x) && close(a.origin.y, b.origin.y) &&
	       close(a.size.width, b.size.width) && close(a.size.height, b.size.height)
}

content_origin :: proc() -> (f64, f64) {
	b := box(CODE)
	return f64(f32(b.body.x + GUTTER)), f64(f32(b.body.y))
}

check_queries :: proc() {
	scenario("six_queries")
	reset()
	ed.engine_scroll_to(&box(CODE).eng, 0)
	x, y := content_origin()
	// A nonzero column origin separates window from pane coordinates. The exact
	// value follows the strip camera, which this fixture does not choose.
	expect(x > GUTTER)
	x0, x1 := x+prefix("A\U0001F600"), x+prefix("A\U0001F600e\u0301")
	actual := missing()
	rect := first_rect(nsrange(3, 2), &actual)
	expect(actual == nsrange(3, 2) && near(rect, screen(x0, y, x1-x0, ROW_HEIGHT)))
	expect(near(first_rect(nsrange(3, 2), nil), rect))
	caret := first_rect(nsrange(3, 0), &actual)
	expect(actual == nsrange(3, 0) && near(caret, screen(x0, y, 0, ROW_HEIGHT)))
	sub, ok := substring(nsrange(1, 2), nil)
	expect(ok && sub == "\U0001F600")
	mid := f64(rect.origin.y) + ROW_HEIGHT/2
	left := f64(rect.origin.x)
	expect(index_at(left+0.5, mid) == 3)
	expect(index_at(left - x0 + x - 5, mid) == NS.UInteger(ime.NOT_FOUND)) // gutter
	expect(index_at(math.nan_f64(), mid) == NS.UInteger(ime.NOT_FOUND))
	expect(index_at(left, math.inf_f64(1)) == NS.UInteger(ime.NOT_FOUND))
	expect(index_at(left, mid - 3*ROW_HEIGHT) == NS.UInteger(ime.NOT_FOUND)) // below the last row

	scenario("invalid_geometry")
	b := box(CODE)
	last_selected, last_marked := selected(), marked()
	b.adapter.has_geometry = false
	expect(queries_miss() && selected() == last_selected && marked() == last_marked)
	b.adapter.has_geometry = true
	expect(selected() == nsrange(3, 2))

	scenario("multiline_first_fragment")
	set_document("xy\nz", {0, 0})
	ed.engine_scroll_to(&b.eng, 0)
	rect = first_rect(nsrange(0, 4), &actual)
	expect(actual == nsrange(0, 2) && near(rect, screen(x, y, prefix("xy"), ROW_HEIGHT)))

	scenario("scrolled_and_clipped")
	set_document(strings.repeat("row\n", 200, context.temp_allocator), {0, 0})
	ed.engine_scroll_to(&b.eng, 30)
	rect = first_rect(nsrange(4, 1), &actual)
	expect(actual == nsrange(4, 1) && near(rect, screen(x, y, prefix("r"), 10)))
	rect = first_rect(nsrange(0, 1), &actual)
	expect((rect == NS.Rect{}) && actual == missing())
	probe_rect := screen(x+0.5, y+1, 0, 0)
	expect(index_at(f64(probe_rect.origin.x), f64(probe_rect.origin.y)) == 4)
	ed.engine_scroll_to(&b.eng, 0)
}

check_nested :: proc() {
	before := snapshot()
	rich := strings.clone(rich_text(), context.temp_allocator)
	// A standalone callback during the pinned, revoked interpretation.
	insert("late")
	mark("late")
	expect(queries_miss())
	expect(text() == before.text && rich_text() == rich)
}

interpret :: proc "c" (self: rawptr, _: NS.SEL, events: rawptr) {
	w := win.bound_window(self)
	if w == nil || events == nil {return}
	context = w.ctx
	probe.interpreted += 1
	b := box(CODE)
	switch probe.reaction {
	case .Commit:
		event := intrinsics.objc_send(^NS.Object, (^NS.Object)(events), "firstObject")
		insert_object(intrinsics.objc_send(^NS.Object, event, "characters"), missing())
	case .Idle:
	case .Escape:
		command(intrinsics.objc_find_selector("cancelOperation:"))
	case .Return_Commit:
		insert("漢")
		command(intrinsics.objc_find_selector("insertNewline:"))
	case .Blur_Cycle:
		mark("か")
		expect(composing() && b.ime.session.pins > 0)
		host.workspace_focus(w, probe.app, false)
		expect(has_mark() && shown() == "A😀かZ" && text() == SEED)
		mark("か")
		host.workspace_focus(w, probe.app, true)
		expect(ime.bound_session(self) == &b.ime.session && composing())
	case .To_Rich:
		mark("か")
		expect(composing())
		expect(host.focus(probe.ws, probe.ws.dec_keys[RICH], sw.now_ms(probe.app)) == .None)
		expect(ime.bound_session(self) == &b.ime.session)
		check_nested()
	case .Close:
		mark("か")
		expect(composing())
		win.request_close(w)
		insert("late")
		expect(text() == SEED)
		// The view is still bound here. Every query must miss once stopped.
		expect(w.stopped && queries_miss())
		probe.finished = true
	}
}

// An NSString whose length runs a workspace transition during conversion.
converting_length :: proc "c" (self: rawptr, _: NS.SEL) -> NS.UInteger {
	w := probe.app.win
	context = w.ctx
	probe.converted += 1
	ws := probe.ws
	// Nested delivery and queries are refused while the payload converts.
	if probe.conversion != .None {
		before := strings.clone(text(), context.temp_allocator)
		rich := strings.clone(rich_text(), context.temp_allocator)
		insert("nested")
		expect(text() == before && rich_text() == rich)
	}
	now := sw.now_ms(probe.app)
	switch probe.conversion {
	case .None:
	case .Focus_Rich: expect(host.focus(ws, ws.dec_keys[RICH], now) == .None)
	case .Focus_Code: expect(host.focus(ws, ws.dec_keys[CODE], now) == .None)
	case .Blur_Cycle:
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
		cls = ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSString"), "EmakiConvertingString", 0)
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
	context = probe.app.win.ctx
	discard_probe.calls += 1
	// Gekko may send before detach. Neither pane may receive the late text.
	insert("late")
}

probe_invalidate :: proc "c" (self: rawptr, _: NS.SEL) {}

install_input_context :: proc(cls: NS.Class) -> bool {
	sel := ObjC.sel_registerName("inputContext")
	discard_probe.next = auto_cast ObjC.class_getMethodImplementation(ObjC.class_getSuperclass(cls), sel)
	fake := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiDiscardContext", 0)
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

// An old Code scope stays refused wherever focus has moved.
old_scope_refused :: proc() -> bool {
	b := box(CODE)
	before := snapshot()
	refusal := code_ime.insert(&b.ime, probe.old, "old", ime.MISSING)
	return !code_ime.current(&b.ime, probe.old) && refusal == .Stale && unchanged(before)
}

// Each step runs after the previous publication settles.
advance :: proc() -> bool {
	b := box(CODE)
	switch probe.step {
	case 0:
		check_boundaries()
		check_japanese()
		check_cancel()
		check_replacement()
		check_payloads()
		check_refusals()
		check_read_only()
		check_keys()
		check_vim()
		check_hop()
		check_lasso_projection()
		check_queries()
		scenario("resize_revision")
		reset()
		published := probe.ws.metrics
		m := published
		m.revision += 1
		host.workspace_resize(probe.app.win, probe.app, m)
		expect(queries_miss())
		// The window never issued this revision. Restore its own metrics so that
		// later frames are admitted and publish again.
		probe.ws.metrics, probe.ws.metrics_revision = published, published.revision
	case 1:
		expect(selected() == nsrange(3, 2))
		scenario("code_rich_code")
		discard_probe.armed, discard_probe.calls = true, 0
		mark("かな")
		cancel()
		expect(discard_probe.calls == 0 && !has_mark() && text() == SEED)
		mark("かな")
		_ = equivalent(6, "z")
		expect(!has_mark() && discard_probe.calls == 1 && text() == SEED && selection() == {5, 5})
		reset()
		mark("かな")
		_ = equivalent(9, "v")
		expect(!has_mark() && discard_probe.calls == 2 && text() == "A😀かなPZ")
		reset()
		discard_probe.calls = 0
		mark("かな")
		at := [2]f64{b.body.x + GUTTER + 1, b.body.y + 1}
		depth := undo_depth()
		budget := b.eng.history.budget
		b.eng.history.budget = 0
		refused := host.component_pointer(b, sw.Pointer_Event{phase=.Down, button=.Left, window=at})
		expect(refused.handled && has_mark() && discard_probe.calls == 0 && text() == SEED && undo_depth() == depth)
		b.eng.history.budget = budget
		_ = host.component_pointer(b, sw.Pointer_Event{phase = .Down, button = .Left, window = at})
		_ = host.component_pointer(b, sw.Pointer_Event{phase = .Up, button = .Left, window = at})
		expect(!has_mark() && discard_probe.calls == 1 && text() == "A😀かなZ" && undo_depth() == depth + 1)
		undo()
		discard_probe.calls = 0
		reset()
		mark("かな")
		probe.old = code_ime.capture(&b.ime)
		probe.old_publication = b.ime.publication
		focus_pane(RICH)
	case 2:
		discard_probe.armed = false
		expect(discard_probe.calls == 1 && rich_text() == RICH_SEED)
		expect(!composing() && text() == "A😀かなZ" && selection() == {11, 11} && old_scope_refused())
		before := snapshot()
		insert("R")
		expect(strings.contains(rich_text(), "R") && unchanged(before) && old_scope_refused())
		focus_pane(CODE)
	case 3:
		expect(b.ime.publication > probe.old_publication && old_scope_refused())
		rich := strings.clone(rich_text(), context.temp_allocator)
		reset()
		insert("C")
		expect(text() == "A\U0001F600CZ" && rich_text() == rich)
		scenario("rich_code_rich")
		focus_pane(RICH)
	case 4:
		check_rich_controls()
		rich := strings.clone(rich_text(), context.temp_allocator)
		discard_probe.armed, discard_probe.calls = true, 0
		mark("かな")
		expect(has_mark())
		cancel()
		expect(discard_probe.calls == 0 && !has_mark() && rich_text() == rich)
		mark("かな")
		_ = equivalent(6, "z")
		expect(!has_mark() && discard_probe.calls == 1 && rich_text() == rich)
		mark("かな")
		_ = equivalent(9, "v")
		expect(!has_mark() && discard_probe.calls == 2 && strings.contains(rich_text(), "かなP"))
		discard_probe.calls = 0
		mark("かな")
		rb := box(RICH)
		at := [2]f64{rb.body.x + GUTTER + 1, rb.body.y + 4}
		_ = host.component_pointer(rb, sw.Pointer_Event{phase = .Down, button = .Left, window = at})
		_ = host.component_pointer(rb, sw.Pointer_Event{phase = .Up, button = .Left, window = at})
		expect(!has_mark() && discard_probe.calls == 1 && !strings.contains(rich_text(), "late"))
		discard_probe.calls = 0
		mark("かな")
		expect(has_mark())
		focus_pane(CODE)
	case 5:
		discard_probe.armed = false
		expect(discard_probe.calls == 1 && text() == "A\U0001F600CZ" && !strings.contains(rich_text(), "late"))
		reset()
		probe.old = code_ime.capture(&b.ime)
		focus_pane(RICH)
	case 6:
		rich := strings.clone(rich_text(), context.temp_allocator)
		insert("S")
		expect(rich_text() != rich && text() == SEED && old_scope_refused())
		scenario("draw_has_no_client")
		focus_pane(DRAW)
	case 7:
		expect(ime.bound_session(view()) == nil && queries_miss())
		rich := strings.clone(rich_text(), context.temp_allocator)
		before := snapshot()
		insert("D")
		mark("D")
		key(12, "q")
		expect(unchanged(before) && rich_text() == rich && old_scope_refused())
		focus_pane(CODE)
	case 8:
		scenario("blur_during_interpretation")
		reset()
		probe.old = code_ime.capture(&b.ime)
		probe.old_publication = b.ime.publication
		probe.reaction = .Blur_Cycle
		key(12, "q")
		expect(text() == SEED && shown() == "A😀かZ" && composing() && !probe.ws.st.panes[CODE].ime_pinned)
		depth := undo_depth()
		unmark()
		expect(text() == "A😀かZ" && !composing() && undo_depth() == depth + 1)
		probe.want = CODE
	case 9:
		expect(b.ime.publication == probe.old_publication)
		reset()
		insert("n")
		expect(text() == "A\U0001F600nZ")
		scenario("focus_during_interpretation")
		reset()
		probe.old = code_ime.capture(&b.ime)
		probe.reaction = .To_Rich
		rich := strings.clone(rich_text(), context.temp_allocator)
		key(12, "q")
		expect(text() == "A😀かZ" && !composing() && rich_text() == rich)
		probe.want = RICH
	case 10:
		expect(old_scope_refused())
		insert("T")
		expect(strings.contains(rich_text(), "T") && text() == "A😀かZ")
		scenario("focus_during_rich_conversion")
		rich := strings.clone(rich_text(), context.temp_allocator)
		converted := probe.converted
		probe.conversion = .Focus_Code
		insert_object(converting_object(), missing())
		expect(probe.converted > converted && rich_text() == rich && text() == "A😀かZ")
		probe.want = CODE
	case 11:
		scenario("blur_during_code_conversion")
		reset()
		probe.old = code_ime.capture(&b.ime)
		before := snapshot()
		converted := probe.converted
		probe.conversion = .Blur_Cycle
		insert_object(converting_object(), missing())
		expect(probe.converted > converted && unchanged(before))
		probe.want = CODE
	case 12:
		expect(old_scope_refused())
		scenario("focus_during_code_conversion")
		reset()
		before := snapshot()
		rich := strings.clone(rich_text(), context.temp_allocator)
		probe.conversion = .Focus_Rich
		mark_object(converting_object(), missing(), missing())
		expect(unchanged(before) && rich_text() == rich)
		probe.want = RICH
	case 13:
		focus_pane(CODE)
	case 14:
		scenario("late_text_after_pane_change")
		reset()
		mark("かな")
		expect(composing())
		discard_probe.armed, discard_probe.calls = true, 0
		focus_pane(RICH)
	case 15:
		discard_probe.armed = false
		expect(discard_probe.calls == 1)
		expect(!composing() && text() == "A😀かなZ" && !strings.contains(rich_text(), "late"))
		focus_pane(CODE)
	case 16:
		scenario("conversion_failure")
		reset()
		before := snapshot()
		lone := [1]u16{0xd800}
		bad := NS.String.alloc()->initWithCharacters(&lone[0], 1)
		insert_object((^NS.Object)(bad), missing())
		(^NS.Object)(bad)->release()
		expect(unchanged(before) && box(CODE).ime.session.last == .Invalid_UTF8 && !probe.ws.st.panes[CODE].ime_pinned)
		insert("n")
		expect(text() == "A\U0001F600nZ")
	case 17:
		scenario("close_during_interpretation")
		discard_probe.armed, discard_probe.calls = true, 0
		reset()
		probe.reaction = .Close
		key(12, "q")
		return false
	case:
		return false
	}
	return true
}

quit_probe :: proc(w: ^win.Window, user: rawptr, request: win.Close_Request) -> win.Close_Answer {
	expect(!probe.finished && composing() && !probe.ws.st.panes[CODE].ime_pinned)
	answer := host.workspace_close_request(w, user, request)
	expect(answer == .Allow && !composing() && text() == "A😀かなZ")
	probe.finished = true
	return answer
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
	if probe.mode == "never" {
		// Code was never attached. Teardown must still release it.
		expect(!box(CODE).session_attached && !box(CODE).ime.inited)
		scenario("never_attached")
		probe.finished = true
		win.request_close(app.win)
		expect(app.win.stopped && queries_miss())
		return false
	}
	if probe.mode == "quit" {
		scenario("quit_without_menu")
		reset()
		mark("かな")
		w := app.win
		w.hooks.close_request = quit_probe
		expect(!equivalent(12, "q") && !probe.finished && has_mark())
		before := probe.interpreted
		command_key(12, "q")
		expect(w.stopped && probe.finished && probe.interpreted == before)
		if !w.stopped {win.request_close(w)}
		return false
	}
	more := advance()
	probe.step += 1
	return more
}

// Native close has already released the window, view and ws.app here, so no
// selector can be sent. Stopped queries are asserted before teardown.
verdict :: proc(ws: ^host.Workspace, app: ^sw.App, r: win.Result) -> bool {
	expect(ws.text_client.owner == nil && !ws.ime_registered)
	if probe.mode == "full" {expect(discard_probe.calls == 1)}
	return true
}

main :: proc() {
	if len(os.args) != 2 || os.args[1] != "full" && os.args[1] != "never" && os.args[1] != "quit" {os.exit(2)}
	probe.mode = os.args[1]
	probe.want = CODE if probe.mode != "never" else -1
	specs := [?]host.Pane_Spec{
		{kind=.Draw, title="Sketch", width=strip.proportion(1, 3)},
		{kind=.Code, title="Code", code_text=SEED, width=strip.proportion(1, 3)},
		{kind=.Rich, title="Notes", rich_text=RICH_SEED, width=strip.proportion(1, 3)},
	}
	ws: host.Workspace
	title := "Code" if probe.mode != "never" else "Sketch"
	clip := re.Clipboard{read=proc(_: rawptr) -> (string, bool, bool) {return "P", true, true}}
	if host.init(&ws, {requested_title=title, clipboard=clip}, specs[:]) != .None {os.exit(1)}
	r, ok := host.run_window(&ws, {title="Emaki code IME", width=1200, height=600, smoke=true,
		smoke_installer=install, tick=tick, verdict=verdict, inert_required={.Init, .Service, .Draw, .Close}})
	if discard_probe.object != nil {discard_probe.object->release()}
	clean := host.destroy(&ws)
	fmt.eprintfln("CODE_IME checks=%d failed=%v finished=%v clean=%v released=%d",
		probe.checks, probe.failed, probe.finished, clean, r.released)
	if !ok || probe.failed || !probe.finished || clean != .None || r.released != len(specs) || r.failed != 0 {os.exit(1)}
	fmt.println("CODE_IME_OK", probe.mode)
}
