#+build darwin
#+test
package vim_route

import "core:testing"
import "core:unicode/utf8"
import "../../editor"
import "../../vim"

base_facts :: proc() -> Facts {
	return Facts{has_event = true, alive = true, vim = true, focused = true}
}

@(test)
test_decide_priority_table :: proc(t: ^testing.T) {
	f := base_facts()
	testing.expect_value(t, decide(f), Route.Engine) // text forbidden: engine

	f.allows_text = true
	testing.expect_value(t, decide(f), Route.Gekko)

	f.escape = true
	testing.expect_value(t, decide(f), Route.Engine) // idle Escape in Insert is captured

	f.marked = true
	testing.expect_value(t, decide(f), Route.Gekko) // marked Escape is deferred

	f.command = true
	testing.expect_value(t, decide(f), Route.Shortcut) // Command beats everything

	f = base_facts()
	f.marked = true // permission lost: marked but text forbidden
	testing.expect_value(t, decide(f), Route.Engine)

	// every fatal fact ignores
	for i in 0 ..< 4 {
		g := base_facts()
		g.allows_text = true
		switch i {
		case 0:
			g.alive = false
		case 1:
			g.nested = true
		case 2:
			g.busy = true
		case 3:
			g.focused = false
		}
		testing.expect_value(t, decide(g), Route.Ignore)
	}
	testing.expect_value(t, decide(Facts{vim = true, alive = true, focused = true}), Route.Ignore) // nil event

	// disabled Vim always goes to Gekko, never to Shortcut or Engine
	d := Facts{has_event = true, command = true, escape = true}
	testing.expect_value(t, decide(d), Route.Gekko)
}

@(test)
test_decide_exhaustive_exclusivity :: proc(t: ^testing.T) {
	// Every one of the 2^10 fact combinations yields exactly one route, Command never
	// reaches the engine while Vim is on, a marked permitted key never reaches the engine.
	for bits in 0 ..< 1024 {
		f := Facts {
			has_event   = bits & 1 != 0,
			alive       = bits & 2 != 0,
			nested      = bits & 4 != 0,
			busy        = bits & 8 != 0,
			vim         = bits & 16 != 0,
			focused     = bits & 32 != 0,
			command     = bits & 64 != 0,
			escape      = bits & 128 != 0,
			marked      = bits & 256 != 0,
			allows_text = bits & 512 != 0,
		}
		r := decide(f)
		if f.command && f.vim && r == .Engine {
			testing.fail_now(t, "Command reached the engine")
		}
		if f.marked && f.allows_text && f.vim && r == .Engine {
			testing.fail_now(t, "a marked permitted key reached the engine")
		}
		if !f.has_event && r != .Ignore {
			testing.fail_now(t, "nil event executed")
		}
		if r == .Engine && !(f.vim && f.alive && f.focused && !f.nested && !f.busy) {
			testing.fail_now(t, "engine route without live facts")
		}
	}
}

@(test)
test_decode_modal :: proc(t: ^testing.T) {
	k, c, kind := decode_modal({chars = "\x1b", key_code = KEY_ESCAPE})
	testing.expect(t, k == "escape" && !c && kind == .Escape, "escape key code")
	k, c, kind = decode_modal({chars = "\x1b", key_code = 33, control = true})
	testing.expect(t, k == "[" && c && kind == .Escape, "ctrl-[ by control byte")
	k, c, kind = decode_modal({chars = "[", key_code = 33, control = true})
	testing.expect(t, k == "[" && c && kind == .Escape, "ctrl-[ by letter")
	k, c, kind = decode_modal({chars = "r", control = true})
	testing.expect(t, k == "r" && c && kind == .Key, "ctrl-r")
	k, c, kind = decode_modal({chars = "\x12", control = true})
	testing.expect(t, k == "r" && c && kind == .Key, "ctrl-r from a control byte")
	k, c, kind = decode_modal({chars = "G", shift = true})
	testing.expect(t, k == "G" && !c && kind == .Key, "shift case is preserved")
	k, _, kind = decode_modal({chars = ":", shift = true})
	testing.expect(t, k == ":" && kind == .Key, "colon")
	k, _, kind = decode_modal({chars = "\r", key_code = KEY_RETURN})
	testing.expect(t, k == "enter" && kind == .Key, "return")
	k, _, kind = decode_modal({chars = "\r", key_code = KEY_KEYPAD_ENTER})
	testing.expect(t, k == "enter" && kind == .Key, "keypad enter")
	k, _, kind = decode_modal({chars = "\x7f", key_code = KEY_BACKSPACE})
	testing.expect(t, k == "backspace" && kind == .Key, "backspace")
	k, _, kind = decode_modal({chars = "あ"})
	testing.expect(t, k == "あ" && kind == .Key, "one multibyte scalar")

	bad := []Key_Event {
		{chars = ""},
		{chars = "ab"}, // ambiguous multi-scalar input is never truncated
		{chars = "\xff"}, // malformed
		{chars = ""}, // forward delete
		{chars = ""}, // up arrow
		{chars = ""}, // F1
		{chars = "\t", key_code = KEY_TAB},
		{chars = "x", option = true},
		{chars = "z", command = true},
	}
	for ev in bad {
		_, _, kind = decode_modal(ev)
		testing.expectf(t, kind == .Unmapped, "%v must be unmapped", ev)
	}
}

@(test)
test_read_only_allowlist :: proc(t: ^testing.T) {
	normal := Mode_Facts{mode = .Normal}
	for k in ([]string{"h", "j", "k", "l", "0", "5", "w", "b", "e", "G", "g", "y", "v", "V", ":", "/", "?", "n", "N", "$", "^", "escape"}) {
		testing.expectf(t, read_only_allows(normal, k, false), "%q is allowed", k)
	}
	for k in ([]string{"u", "x", "p", "o", "O", "d", "c", "i", "a", "A", "I", "q", "backspace", "enter"}) {
		testing.expectf(t, !read_only_allows(normal, k, false), "%q is denied", k)
	}
	testing.expect(t, !read_only_allows(normal, "r", true), "ctrl-r (redo) is denied")
	testing.expect(t, !read_only_allows(normal, "x", true), "unknown ctrl is denied")
	testing.expect(t, read_only_allows(normal, "[", true), "ctrl-[ is allowed")

	visual := Mode_Facts{mode = .Visual}
	testing.expect(t, !read_only_allows(visual, "d", false), "visual delete is denied")
	testing.expect(t, !read_only_allows(visual, "u", false), "visual u falls through to undo and is denied")
	testing.expect(t, read_only_allows(visual, "l", false), "visual navigation")
	testing.expect(t, read_only_allows(Mode_Facts{mode = .Visual_Line}, "y", false), "visual yank")

	op_d := Mode_Facts{mode = .Operator_Pending, pending_last = 'd'}
	testing.expect(t, !read_only_allows(op_d, "d", false), "dd is denied")
	testing.expect(t, !read_only_allows(op_d, "w", false), "dw is denied")
	testing.expect(t, read_only_allows(op_d, "escape", false), "escape cancels")
	op_y := Mode_Facts{mode = .Operator_Pending, pending_last = 'y'}
	testing.expect(t, read_only_allows(op_y, "y", false), "yy is a yank")
	op_digit := Mode_Facts{mode = .Operator_Pending, pending_last = '2'}
	testing.expect(t, !read_only_allows(op_digit, "w", false), "unusual pending digit fails closed")
	testing.expect(t, read_only_allows(Mode_Facts{mode = .Normal, pending_last = 'g'}, "g", false), "gg")

	testing.expect(t, !read_only_allows(Mode_Facts{mode = .Insert}, "a", false), "insert text is denied")
	testing.expect(t, read_only_allows(Mode_Facts{mode = .Normal, prompt = true}, "u", false), "prompt u is text")
}

@(test)
test_ex_classification :: proc(t: ^testing.T) {
	testing.expect_value(t, classify_ex("", "", false), Ex_Action.None)
	testing.expect_value(t, classify_ex("w", "", false), Ex_Action.Save)
	testing.expect_value(t, classify_ex("write", "  ", false), Ex_Action.Save)
	testing.expect_value(t, classify_ex("w", "", true), Ex_Action.Read_Only)
	testing.expect_value(t, classify_ex("w", "other.txt", false), Ex_Action.Unsupported)
	testing.expect_value(t, classify_ex("w!", "", false), Ex_Action.Unsupported)
	testing.expect_value(t, classify_ex("q", "", false), Ex_Action.Unsupported)
	testing.expect_value(t, classify_ex("wq", "", false), Ex_Action.Unsupported)
	testing.expect_value(t, classify_ex("format", "", false), Ex_Action.Unsupported)
	testing.expect_value(t, classify_ex("format", " ", false, true), Ex_Action.Format)
	testing.expect_value(t, classify_ex("format", "", true, true), Ex_Action.Read_Only)
	testing.expect_value(t, classify_ex("format", "file", false, true), Ex_Action.Unsupported)

	buf: [MSG_MAX]u8
	m := ex_message(buf[:], .Unsupported, "q", "")
	testing.expect_value(t, m, "unsupported command: :q")
	long: [200]u8
	for i in 0 ..< len(long) {
		long[i] = 0xE3 if i % 3 == 0 else (0x81 if i % 3 == 1 else 0x82) // あ repeated
	}
	m = ex_message(buf[:], .Unsupported, "x", string(long[:198]))
	testing.expect(t, len(m) <= MSG_MAX && utf8.valid_string(m), "bounded UTF-8 diagnostic")
}

@(test)
test_status_text_prompt_tail_and_truncation :: proc(t: ^testing.T) {
	buf: [16]u8
	s := status_text(vim.Snapshot{label = "NORMAL"}, buf[:])
	testing.expect_value(t, s, "-- NORMAL --")
	s = status_text(vim.Snapshot{label = "NORMAL", pending = "2d"}, buf[:])
	testing.expect_value(t, s, "-- NORMAL -- 2d")
	s = status_text(vim.Snapshot{has_prompt = true, prompt_kind = .Search_Forward, prompt_text = "abc"}, buf[:])
	testing.expect_value(t, s, "/abc")
	s = status_text(vim.Snapshot{has_prompt = true, prompt_kind = .Ex, prompt_text = "0123456789あいうえお"}, buf[:])
	testing.expect(t, utf8.valid_string(s) && len(s) <= len(buf) && s[0] == ':', "prompt prefix retained")
	testing.expect(t, len(s) > 6 && s[len(s) - 6:] == "えお", "the prompt tail stays visible")
}

// ---- real engine -----------------------------------------------------------------------

make_engine :: proc(t: ^testing.T, e: ^editor.Engine, text: string) {
	cfg := editor.config_default()
	cfg.vim_enabled = true
	if err := editor.engine_init(e, text, cfg); err != .None {
		testing.fail_now(t, "engine_init failed")
	}
}

send :: proc(e: ^editor.Engine, keys: ..string) {
	for k in keys {
		dispatch_key(e, k, false)
	}
}

@(test)
test_dispatch_edit_and_restore :: proc(t: ^testing.T) {
	e: editor.Engine
	make_engine(t, &e, "abc\n")
	defer editor.engine_destroy(&e)

	d := dispatch_key(&e, "x", false)
	testing.expect(t, d.ran && d.err == .None && d.consumed && !d.denied, "x dispatches once")
	testing.expect(t, d.rev_after == d.rev_before + 1 && !d.restored, "an edit is not a restore")
	testing.expect_value(t, editor.engine_text(&e), "bc\n")

	d = dispatch_key(&e, "u", false)
	testing.expect(t, d.ran && d.restored, "undo is classified as a restore")
	testing.expect_value(t, editor.engine_text(&e), "abc\n")

	d = dispatch_key(&e, "r", true)
	testing.expect(t, d.ran && d.restored, "redo is classified as a restore")
	testing.expect_value(t, editor.engine_text(&e), "bc\n")
}

@(test)
test_dispatch_modal_change_at_equal_revision :: proc(t: ^testing.T) {
	e: editor.Engine
	make_engine(t, &e, "abc\n")
	defer editor.engine_destroy(&e)
	d := dispatch_key(&e, "d", false)
	testing.expect(t, d.rev_after == d.rev_before, "no edit")
	testing.expect(t, d.mode_before == .Normal && d.mode_after == .Operator_Pending, "mode changed")
	testing.expect(t, d.shape_before == .Block && d.shape_after == .Underline, "shape changed")
	testing.expect(t, needs_damage(d, false), "a modal change needs damage at an equal revision")
	d = dispatch_key(&e, "escape", false)
	testing.expect(t, d.mode_after == .Normal && d.shape_after == .Block, "escape returns to Normal")
}

@(test)
test_dispatch_read_only_denies_without_effect :: proc(t: ^testing.T) {
	// Populate undo and redo history on a writable engine, then flip read-only.
	e: editor.Engine
	make_engine(t, &e, "abc\n")
	defer editor.engine_destroy(&e)
	send(&e, "x", "x", "u")
	editor.engine_set_read_only(&e, true)
	text := editor.engine_text(&e)
	rev := editor.engine_revision(&e)
	h := editor.engine_history(&e)
	_ = h

	for k in ([]string{"x", "u", "p", "o", "O", "i", "d"}) {
		d := dispatch_key(&e, k, false)
		testing.expectf(t, d.denied && !d.ran, "%q must be denied before the reducer", k)
	}
	d := dispatch_key(&e, "r", true)
	testing.expect(t, d.denied && !d.ran, "ctrl-r must be denied")
	testing.expect_value(t, editor.engine_revision(&e), rev)
	testing.expect_value(t, editor.engine_text(&e), text)

	d = dispatch_key(&e, "l", false)
	testing.expect(t, d.ran && !d.denied, "navigation is allowed")
	d = dispatch_key(&e, ":", false)
	send(&e, "w")
	d = dispatch_key(&e, "enter", false)
	testing.expect_value(t, d.ex, Ex_Action.Read_Only)
	testing.expect(t, dispatch_message(&d) != "", "an explicit diagnostic")
}

@(test)
test_dispatch_ex_save_and_unsupported :: proc(t: ^testing.T) {
	e: editor.Engine
	make_engine(t, &e, "abc\n")
	defer editor.engine_destroy(&e)

	send(&e, ":", "w")
	d := dispatch_key(&e, "enter", false)
	testing.expect_value(t, d.ex, Ex_Action.Save)

	send(&e, ":", "q")
	d = dispatch_key(&e, "enter", false)
	testing.expect_value(t, d.ex, Ex_Action.Unsupported)
	testing.expect_value(t, dispatch_message(&d), "unsupported command: :q")

	send(&e, ":", "w", " ", "f")
	d = dispatch_key(&e, "enter", false)
	testing.expect_value(t, d.ex, Ex_Action.Unsupported)

	send(&e, ":", "2")
	d = dispatch_key(&e, "enter", false)
	testing.expect_value(t, d.ex, Ex_Action.None) // numeric jump is a controller effect
	send(&e, ":", "n", "o", "h")
	d = dispatch_key(&e, "enter", false)
	testing.expect_value(t, d.ex, Ex_Action.None)
}

@(test)
test_dispatch_disabled_is_inert :: proc(t: ^testing.T) {
	e: editor.Engine
	if err := editor.engine_init(&e, "abc", editor.config_default()); err != .None {
		testing.fail_now(t, "engine_init failed")
	}
	defer editor.engine_destroy(&e)
	d := dispatch_key(&e, "x", false)
	testing.expect(t, !d.ran && !d.denied, "disabled Vim never dispatches")
	testing.expect_value(t, editor.engine_text(&e), "abc")
}

@(test)
test_deliver_counts_exactly_one_owner :: proc(t: ^testing.T) {
	Spy :: struct {
		shortcut, gekko, finish: int,
	}
	spy: Spy
	deps := Deps {
		user = &spy,
		shortcut = proc(u: rawptr, ev: Key_Event) {(^Spy)(u).shortcut += 1},
		gekko = proc(u: rawptr, ev: Key_Event) {(^Spy)(u).gekko += 1},
		finish_mark = proc(u: rawptr) -> bool {(^Spy)(u).finish += 1; return true},
	}
	e: editor.Engine
	make_engine(t, &e, "abc\n")
	defer editor.engine_destroy(&e)

	// Normal: `i` is engine; the resulting Insert allows text.
	f := base_facts()
	out := deliver(&e, nil, f, Key_Event{chars = "i"}, deps)
	// settle with a nil Sync is only valid when nothing changed; `i` moves nothing.
	testing.expect(t, out.route == .Engine && out.dispatch.ran, "i is engine")
	testing.expect(t, spy.shortcut + spy.gekko == 0, "no second owner")

	f.allows_text = editor.engine_allows_text_input(&e)
	testing.expect(t, f.allows_text, "Insert allows text")
	out = deliver(&e, nil, f, Key_Event{chars = "q"}, deps)
	testing.expect(t, out.route == .Gekko && spy.gekko == 1 && !out.dispatch.ran, "typing goes to Gekko once")

	f.marked = true
	out = deliver(&e, nil, f, Key_Event{chars = "\x1b", key_code = KEY_ESCAPE}, deps)
	testing.expect(t, out.route == .Gekko && spy.gekko == 2, "marked Escape is deferred to the input method")
	testing.expect_value(t, editor.engine_cursor_shape(&e), vim.Cursor_Shape.Bar)

	f.marked = false
	f.command = true
	out = deliver(&e, nil, f, Key_Event{chars = "z", command = true}, deps)
	testing.expect(t, out.route == .Shortcut && spy.shortcut == 1 && spy.gekko == 2, "Command is the shortcut owner")
}
