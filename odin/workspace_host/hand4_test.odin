#+test
#+build darwin
package emaki_workspace_host

import "core:testing"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import events "../../vendor/gekko/tests/command_keys/events"
import win "../../vendor/gekko/window"
import ime "../../vendor/gekko/ime"
import ed "../editor"
import "../composer"
import cn "../composer/native"
import re "../rich_editor"
import sw "../strip_window"
import "./code_ime"
import dec "./decision"

@(test)
kana_shortcuts :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Code) {return}
	testing.expect(t, sw.host_key(&app.host, {text = "猫"}, 1))
	app.cfg.user = &ws
	plain := NS.String.alloc()->initWithOdinString("つ")
	if !testing.expect(t, plain != nil) {return}
	defer plain->release()
	answers := events.Answers{type = events.DOWN, flags = events.COMMAND, code = 6, plain = plain, command = NS.AT("z")}
	event := events.event(&answers)
	defer events.dispose(event)
	testing.expect(t, client_shortcut(&app, event))
	testing.expect_value(t, ed.engine_text(&ws.boxes[0].eng), "")
}

@(test)
marked_digit_moves_focus :: proc(t: ^testing.T) {
	digit_fixture(t, false)
}

@(test)
marked_digit_refused :: proc(t: ^testing.T) {
	digit_fixture(t, true)
}

@(private = "file")
digit_fixture :: proc(t: ^testing.T, refused: bool) {
	NS.scoped_autoreleasepool()
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Code, second = true) {return}
	b := ws.boxes[0]
	if !compose_fixture(t, b) {return}
	defer code_ime.released(&b.ime)
	ws.text_client.owner = b
	defer ws.text_client.owner = nil
	if refused {ed.engine_history(&b.eng).budget = 0}
	scope := code_ime.capture(&b.ime)
	if !testing.expect_value(t, code_ime.mark(&b.ime, scope, "かな", {0, 1}, ime.MISSING), code_ime.Refusal.None) {return}
	app.cfg.user = &ws
	plain := NS.String.alloc()->initWithOdinString("ふ")
	if !testing.expect(t, plain != nil) {return}
	defer plain->release()
	answers := events.Answers{type = events.DOWN, flags = events.COMMAND, code = 19, plain = plain, command = NS.AT("2")}
	event := events.event(&answers)
	defer events.dispose(event)
	testing.expect(t, client_shortcut(&app, event))
	testing.expect_value(t, dec.focus(&ws.st), ws.dec_keys[0 if refused else 1])
	testing.expect(t, workspace_key(nil, &app, {kind = .Down, key_code = 19, modifiers = {.Command}, event = auto_cast event}))
	testing.expect_value(t, code_composing(b), refused)
	testing.expect_value(t, ed.engine_text(&b.eng), "" if refused else "かな")
	if !refused {
		undone, err := ed.engine_undo(&b.eng)
		testing.expect(t, undone && err == .None)
		testing.expect_value(t, ed.engine_text(&b.eng), "")
	}
}

@(test)
stale_return :: proc(t: ^testing.T) {
	for value in ([5]string{"\r", "\n", "\r\n", "\x03", "\x01"}) {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t, &ws, &app)
		if !pointer_fixture(t, &ws, &app, .Code) {return}
		b := ws.boxes[0]
		if !compose_fixture(t, b) {return}
		defer code_ime.released(&b.ime)
		scope := code_ime.capture(&b.ime)
		if !testing.expect_value(t, code_ime.mark(&b.ime, scope, "かな", {0, 1}, ime.MISSING), code_ime.Refusal.None) {return}
		testing.expect_value(t, code_insert_message(b, scope, {kind = .Insert, text = value, replacement = ime.MISSING}), code_ime.Refusal.None)
		testing.expect_value(t, ed.engine_text(&b.eng), "かな" if value == "\x01" else "かな\n")
		if value != "\x01" {
			undone, err := ed.engine_undo(&b.eng)
		testing.expect(t, undone && err == .None)
			testing.expect_value(t, ed.engine_text(&b.eng), "かな")
		}
		undone, err := ed.engine_undo(&b.eng)
		testing.expect(t, undone && err == .None)
		testing.expect_value(t, ed.engine_text(&b.eng), "")
	}
}

@(test)
stale_return_refused :: proc(t: ^testing.T) {
	for readonly in ([2]bool{false, true}) {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t, &ws, &app)
		if !pointer_fixture(t, &ws, &app, .Code) {return}
		b := ws.boxes[0]
		if !compose_fixture(t, b) {return}
		defer code_ime.released(&b.ime)
		scope := code_ime.capture(&b.ime)
		if !testing.expect_value(t, code_ime.mark(&b.ime, scope, "かな", {0, 1}, ime.MISSING), code_ime.Refusal.None) {return}
		if readonly {
			ed.engine_set_read_only(&b.eng, true)
		} else {
			ed.engine_history(&b.eng).budget = 0
		}
		refused := code_insert_message(b, scope, {kind = .Insert, text = "\r", replacement = ime.MISSING})
		testing.expect_value(t, refused, .Read_Only if readonly else .Rejected)
		testing.expect_value(t, code_composing(b), !readonly)
		testing.expect_value(t, ed.engine_text(&b.eng), "")
		testing.expect_value(t, ed.engine_text(code_engine(b)), "" if readonly else "かな")
	}
}

@(test)
marked_known_chords :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Code) {return}
	b := ws.boxes[0]
	if !compose_fixture(t, b) {return}
	defer code_ime.released(&b.ime)
	ws.text_client.owner = b
	defer ws.text_client.owner = nil
	app.cfg.user = &ws
	scope := code_ime.capture(&b.ime)
	if !testing.expect_value(t, code_ime.mark(&b.ime, scope, "かな", {0, 1}, ime.MISSING), code_ime.Refusal.None) {return}
	for entry in ([6]struct {code: u16, letter: ^NS.String}{
		{0, NS.AT("a")}, {8, NS.AT("c")}, {7, NS.AT("x")},
		{38, NS.AT("j")}, {1, NS.AT("s")}, {36, NS.AT("\r")},
	}) {
		answers := events.Answers{type = events.DOWN, flags = events.COMMAND, code = entry.code, command = entry.letter}
		event := events.event(&answers)
		defer events.dispose(event)
		testing.expect(t, client_shortcut(&app, event))
		testing.expect(t, code_composing(b))
		testing.expect_value(t, ed.engine_text(&b.eng), "")
	}
	testing.expect_value(t, ws.save_note, u64(0))
}

@(test)
quit_without_menu :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Code) {return}
	b := ws.boxes[0]
	if !compose_fixture(t, b) {return}
	defer code_ime.released(&b.ime)
	ws.text_client.owner = b
	defer ws.text_client.owner = nil
	app.cfg.user = &ws
	if !testing.expect_value(t, code_ime.mark(&b.ime, code_ime.capture(&b.ime), "かな", {0, 1}, ime.MISSING), code_ime.Refusal.None) {return}
	closes := 0
	// lifetime: the fixture owns the backend, window, and close counter during Quit.
	backend := win.Backend{
		data = &closes,
		modal_busy = proc(_: ^win.Backend, _: ^win.Window) -> bool {return false},
		close_now = proc(b: ^win.Backend, _: ^win.Window) {(^int)(b.data)^ += 1},
	}
	w := win.Window{b = &backend, ctx = context, user = &app, phase = .Live, callbacks = true,
		hooks = {close_request = workspace_close_request}}
	answers := events.Answers{type = events.DOWN, flags = events.COMMAND, code = 12, command = NS.AT("q")}
	event := events.event(&answers)
	defer events.dispose(event)
	testing.expect(t, !client_shortcut(&app, event))
	testing.expect_value(t, closes, 0)
	testing.expect(t, workspace_key(&w, &app, {kind = .Down, key_code = 12, modifiers = {.Command}, event = auto_cast event}))
	testing.expect_value(t, closes, 1)
	testing.expect(t, !code_composing(b))
	testing.expect_value(t, ed.engine_text(&b.eng), "かな")
}

@(test)
marked_digit_in_rich_and_stream :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for kind in ([2]Kind{.Rich, .Stream}) {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t, &ws, &app)
		if !pointer_fixture(t, &ws, &app, kind, second = true) {return}
		b := ws.boxes[0]
		if kind == .Rich {
			b.panel.focused = true
			result := re.dispatch(&b.panel, {kind = .Mark, text = "かな"})
			if !testing.expect_value(t, result.err, re.Error.None) {return}
		} else {
			composer.controller_set_focus(&b.stream.controller, true)
			if !testing.expect_value(t, cn.embedded_mark(&b.stream.adapter, "かな", {0, 1}, ime.MISSING), cn.Edit_Outcome.Applied) {return}
		}
		if !testing.expectf(t, pane_composing(b), "%v fixture must start with a mark", kind) {return}
		app.cfg.user = &ws
		ws.text_client.owner = b
		defer ws.text_client.owner = nil
		answers := events.Answers{type = events.DOWN, flags = events.COMMAND, code = 19, command = NS.AT("2")}
		event := events.event(&answers)
		defer events.dispose(event)
		testing.expect(t, client_shortcut(&app, event))
		testing.expect_value(t, dec.focus(&ws.st), ws.dec_keys[1])
		testing.expect(t, !pane_composing(b))
		committed := re.state(&b.panel).content.text if kind == .Rich else composer.controller_draft(&b.stream.controller)
		testing.expect_value(t, committed, "かな")
	}
}

@(test)
marked_key_up_is_inert :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Code) {return}
	b := ws.boxes[0]
	if !compose_fixture(t, b) {return}
	defer code_ime.released(&b.ime)
	ws.text_client.owner = b
	defer ws.text_client.owner = nil
	app.cfg.user = &ws
	if !testing.expect_value(t, code_ime.mark(&b.ime, code_ime.capture(&b.ime), "かな", {0, 1}, ime.MISSING), code_ime.Refusal.None) {return}
	for row in ([2]struct {letter: ^NS.String, code: u16}{{NS.AT("z"), 6}, {NS.AT("v"), 9}}) {
		event := AK.Event.keyEventWithType(.KeyUp, {}, {.Command}, 0, 0, nil, row.letter, row.letter, false, row.code)
		if !testing.expect(t, event != nil) {return}
		testing.expect(t, !workspace_key(nil, &app, {kind = .Up, key_code = row.code, modifiers = {.Command}, event = auto_cast event}))
		testing.expect(t, code_composing(b))
	}
}

@(test)
undone_mark_is_drawn_away :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for kind in ([2]Kind{.Rich, .Stream}) {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t, &ws, &app)
		if !pointer_fixture(t, &ws, &app, kind) {return}
		b := ws.boxes[0]
		if kind == .Rich {
			b.panel.focused = true
			result := re.dispatch(&b.panel, {kind = .Mark, text = "かな"})
			if !testing.expect_value(t, result.err, re.Error.None) {return}
		} else {
			composer.controller_set_focus(&b.stream.controller, true)
			if !testing.expect_value(t, cn.embedded_mark(&b.stream.adapter, "かな", {0, 1}, ime.MISSING), cn.Edit_Outcome.Applied) {return}
		}
		app.cfg.user = &ws
		ws.text_client.owner = b
		defer ws.text_client.owner = nil
		app.host.lc.phase = .Live
		before := app.host.lc.gen
		answers := events.Answers{type = events.DOWN, flags = events.COMMAND, code = 6, command = NS.AT("z")}
		event := events.event(&answers)
		defer events.dispose(event)
		testing.expect(t, client_shortcut(&app, event))
		testing.expect(t, !pane_composing(b))
		testing.expectf(t, app.host.lc.gen > before, "%v asked for no frame after the mark was undone", kind)
	}
}
