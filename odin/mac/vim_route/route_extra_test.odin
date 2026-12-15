#+build darwin
#+test
package vim_route

// Independent boundary, differential and allocation tests for the routing package. They use
// only the package's public behavior plus the engine, never the implementation's own tables.

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "../../editor"
import "../../vim"

@(test)
test_decode_modal_boundaries :: proc(t: ^testing.T) {
	// Function-key private-use scalars are never printable modal input.
	for s in ([]string{"", "", "", "", ""}) {
		_, _, pk := decode_modal({chars = s})
		testing.expectf(t, pk == .Unmapped, "private scalar %q is unmapped", s)
	}
	// The scalars just outside that range are ordinary.
	_, _, kind := decode_modal({chars = ""})
	testing.expect(t, kind == .Key, "below the function-key range")
	_, _, kind = decode_modal({chars = "豈"})
	testing.expect(t, kind == .Key, "above the function-key range")

	// A control byte with Control recovers the letter; Ctrl-C must not become Enter.
	k: string
	c: bool
	k, c, kind = decode_modal({chars = "\x03", control = true})
	testing.expect(t, k == "c" && c && kind == .Key, "ctrl-c from a control byte")
	k, c, kind = decode_modal({chars = "\x03"})
	testing.expect(t, k == "enter" && !c && kind == .Key, "keypad enter character without control")
	k, c, kind = decode_modal({chars = "\x08", control = true})
	testing.expect(t, k == "h" && c && kind == .Key, "ctrl-h is not backspace")
	k, c, kind = decode_modal({chars = "\x08"})
	testing.expect(t, k == "backspace" && !c, "plain 0x08 is backspace")
	k, c, kind = decode_modal({chars = "\x01", control = true})
	testing.expect(t, k == "a" && c, "lower bound ctrl-a")
	k, c, kind = decode_modal({chars = "\x1a", control = true})
	testing.expect(t, k == "z" && c, "upper bound ctrl-z")
	_, _, kind = decode_modal({chars = "\x1c", control = true})
	testing.expect(t, kind == .Unmapped, "ctrl-backslash is unknown")
	_, _, kind = decode_modal({chars = "\x00"})
	testing.expect(t, kind == .Unmapped, "NUL is unmapped")
	_, _, kind = decode_modal({chars = "\x7f"})
	testing.expect(t, kind == .Key, "delete character is backspace")

	// Truncated, overlong, surrogate and multi-scalar inputs are never truncated into a key.
	for s in ([]string{"\xe3", "\xe3\x81", "\xc0\xaf", "\xed\xa0\x80", "\xf4\x90\x80\x80", "あい", "á"}) {
		_, _, bk := decode_modal({chars = s})
		testing.expectf(t, bk == .Unmapped, "%q must be unmapped", s)
	}
	// A four-byte scalar is a single key.
	k, _, kind = decode_modal({chars = "😀"})
	testing.expect(t, k == "😀" && kind == .Key, "one four-byte scalar")
	// Key-code keys ignore modifiers.
	k, _, kind = decode_modal({chars = "\x1b", key_code = KEY_ESCAPE, option = true})
	testing.expect(t, k == "escape" && kind == .Escape, "escape key code ignores modifiers")
	// Command Escape is not an idle Escape.
	_, _, kind = decode_modal({chars = "\x1b", key_code = KEY_ESCAPE, command = true})
	testing.expect(t, kind == .Unmapped, "command escape is unmapped")
}

// Review finding 4: a modified Return/Enter/Backspace key code is never a plain prompt key.
@(test)
test_decode_modal_modified_keycodes :: proc(t: ^testing.T) {
	for code in ([]u16{KEY_RETURN, KEY_KEYPAD_ENTER, KEY_BACKSPACE}) {
		_, _, plain := decode_modal({chars = "\r", key_code = code})
		testing.expect(t, plain == .Key, "plain key code decodes")
		_, _, k1 := decode_modal({chars = "\r", key_code = code, option = true})
		_, _, k2 := decode_modal({chars = "\r", key_code = code, control = true})
		_, _, k3 := decode_modal({chars = "\r", key_code = code, command = true})
		testing.expect(t, k1 == .Unmapped && k2 == .Unmapped && k3 == .Unmapped, "modified key code is unmapped")
	}
}

PROBE_TEXT :: "abc def\nghi jkl\nmno\n"
PROBE_PRINTABLE :: " !\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~"

// One differential probe: the same prefix on a writable and a read-only engine, then one key.
// The expectation comes from observing the writable engine, not from the allowlist's own logic.
probe_read_only :: proc(t: ^testing.T, prefix: []string, key: string, ctrl: bool) {
	a, b: editor.Engine
	make_engine(t, &a, PROBE_TEXT)
	defer editor.engine_destroy(&a)
	make_engine(t, &b, PROBE_TEXT)
	defer editor.engine_destroy(&b)
	for k in prefix {
		dispatch_key(&a, k, false)
		dispatch_key(&b, k, false)
	}
	editor.engine_set_read_only(&b, true)

	snap, _ := editor.engine_vim_snapshot(&a)
	pl: u8
	if len(snap.pending) > 0 {
		pl = snap.pending[len(snap.pending) - 1]
	}
	allowed := read_only_allows(Mode_Facts{snap.mode, snap.has_prompt, pl}, key, ctrl)

	text0 := strings.clone(editor.engine_text(&b))
	defer delete(text0)
	rev0 := editor.engine_revision(&b)
	sel0 := editor.engine_selection(&b)

	da := dispatch_key(&a, key, ctrl)
	db := dispatch_key(&b, key, ctrl)
	if allowed {
		// An allowed key is a reviewed non-edit: it behaves identically either way.
		testing.expectf(t, !db.denied && db.ran, "prefix %v key %q ctrl %v must run read-only", prefix, key, ctrl)
		testing.expectf(t, da.rev_after == da.rev_before, "prefix %v key %q ctrl %v is allowed but edits", prefix, key, ctrl)
		testing.expectf(
			t,
			da.sel_after == db.sel_after && da.mode_after == db.mode_after && da.consumed == db.consumed,
			"prefix %v key %q diverges between writable and read-only",
			prefix,
			key,
		)
		testing.expect_value(t, editor.engine_text(&b), editor.engine_text(&a))
	} else {
		testing.expectf(t, db.denied && !db.ran, "prefix %v key %q ctrl %v must be denied", prefix, key, ctrl)
		testing.expect_value(t, editor.engine_revision(&b), rev0)
		testing.expect_value(t, editor.engine_selection(&b), sel0)
		testing.expect_value(t, editor.engine_text(&b), text0)
	}
}

@(test)
test_read_only_allowlist_never_edits :: proc(t: ^testing.T) {
	prefixes := [][]string {
		{},
		{"v"},
		{"V"},
		{"v", "l", "l"},
		{"d"},
		{"y"},
		{"c"},
		{"2"},
		{"2", "d"},
		{"g"},
		{"2", "g"},
		{"g", "2"},
		{":"},
		{":", "w"},
		{"/"},
		{"?", "a"},
		{"i"},
		{"j", "j", "l"},
	}
	printable := PROBE_PRINTABLE
	letters := "abcdefghijklmnopqrstuvwxyz"
	for p in prefixes {
		for i in 0 ..< len(PROBE_PRINTABLE) {
			probe_read_only(t, p, printable[i:i + 1], false)
		}
		for k in ([]string{"escape", "enter", "backspace"}) {
			probe_read_only(t, p, k, false)
		}
		for i in 0 ..< 26 {
			probe_read_only(t, p, letters[i:i + 1], true)
		}
		probe_read_only(t, p, "[", true)
	}
}

@(test)
test_dispatch_denial_preserves_both_history_stacks :: proc(t: ^testing.T) {
	e: editor.Engine
	make_engine(t, &e, "abcdef\n")
	defer editor.engine_destroy(&e)
	send(&e, "x", "x", "x", "u") // two undo entries and one redo entry
	editor.engine_set_read_only(&e, true)
	text0 := strings.clone(editor.engine_text(&e))
	defer delete(text0)
	rev0 := editor.engine_revision(&e)
	sel0 := editor.engine_selection(&e)
	for k in ([]string{"u", "x", "p", "P", "o", "O", "D", "C", "J", "r", "s", "S", "~"}) {
		d := dispatch_key(&e, k, false)
		testing.expectf(t, d.denied && !d.ran && !d.restored, "%q denied", k)
	}
	rd := dispatch_key(&e, "r", true)
	testing.expect(t, rd.denied && !rd.restored, "ctrl-r denied")
	testing.expect_value(t, editor.engine_revision(&e), rev0)
	testing.expect_value(t, editor.engine_text(&e), text0)
	testing.expect_value(t, editor.engine_selection(&e), sel0)

	// Back to writable: denial left the history intact, so one undo then one redo still work.
	editor.engine_set_read_only(&e, false)
	ud := dispatch_key(&e, "u", false)
	testing.expect(t, ud.ran && ud.restored, "undo stack survived denial")
	testing.expect_value(t, editor.engine_text(&e), "bcdef\n")
	rr := dispatch_key(&e, "r", true)
	testing.expect(t, rr.ran && rr.restored, "redo stack survived denial")
	testing.expect_value(t, editor.engine_text(&e), text0)
}

@(test)
test_status_text_bounds_never_split_scalars :: proc(t: ^testing.T) {
	snaps := []vim.Snapshot {
		{label = "NORMAL"},
		{label = "INSERT", pending = "2d", has_message = true, message = "あいう"},
		{has_prompt = true, prompt_kind = .Ex, prompt_text = "あいうえお😀abc"},
		{has_prompt = true, prompt_kind = .Search_Backward, prompt_text = "😀😀😀😀"},
		{has_prompt = true, prompt_kind = .Search_Forward, prompt_text = ""},
	}
	backing: [64]u8
	for snap in snaps {
		for n in 0 ..= 40 {
			s := status_text(snap, backing[:n])
			testing.expectf(t, len(s) <= n, "status within %d bytes", n)
			testing.expectf(t, utf8.valid_string(s), "valid UTF-8 at %d bytes", n)
		}
	}
	// A prompt keeps its newest scalar when the room holds exactly that scalar.
	snap := vim.Snapshot {
		has_prompt  = true,
		prompt_kind = .Ex,
		prompt_text = "abcあ",
	}
	s := status_text(snap, backing[:4]) // ':' plus three bytes: exactly 'あ'
	testing.expect_value(t, s, ":あ")
}

@(test)
test_ex_message_buffer_boundaries :: proc(t: ^testing.T) {
	backing: [MSG_MAX]u8
	for n in 0 ..= 30 {
		m := ex_message(backing[:n], .Unsupported, "あいう", "😀 arg")
		testing.expectf(t, len(m) <= n && utf8.valid_string(m), "bounded message at %d", n)
	}
	testing.expect_value(t, ex_message(backing[:], .Save, "w", ""), "")
	testing.expect_value(t, ex_message(backing[:], .None, "", ""), "")
	testing.expect(t, ex_message(backing[:], .Read_Only, "w", "") != "", "read-only diagnostic")
}

@(test)
test_deliver_boundaries :: proc(t: ^testing.T) {
	Spy :: struct {
		shortcut, gekko, finish: int,
		finish_ok:               bool,
	}
	spy := Spy {
		finish_ok = true,
	}
	deps := Deps {
		user = &spy,
		shortcut = proc(u: rawptr, ev: Key_Event) {(^Spy)(u).shortcut += 1},
		gekko = proc(u: rawptr, ev: Key_Event) {(^Spy)(u).gekko += 1},
		finish_mark = proc(u: rawptr) -> bool {
			s := (^Spy)(u)
			s.finish += 1
			return s.finish_ok
		},
	}
	e: editor.Engine
	make_engine(t, &e, "abc\n")
	defer editor.engine_destroy(&e)
	rev0 := editor.engine_revision(&e)

	// An undecodable key on the engine route is swallowed: no engine call, no host callback.
	out := deliver(&e, nil, base_facts(), Key_Event{chars = ""}, deps)
	testing.expect(t, out.route == .Engine && out.swallowed && !out.dispatch.ran, "arrow swallowed")
	testing.expect(t, spy.gekko + spy.shortcut + spy.finish == 0, "no host callback for a swallowed key")

	// Nil event, nested, busy, unfocused, dead: nothing executes.
	for i in 0 ..< 5 {
		f := base_facts()
		switch i {
		case 0:
			f.has_event = false
		case 1:
			f.nested = true
		case 2:
			f.busy = true
		case 3:
			f.focused = false
		case 4:
			f.alive = false
		}
		o := deliver(&e, nil, f, Key_Event{chars = "i"}, deps)
		testing.expectf(t, o.route == .Ignore && !o.dispatch.ran, "case %d ignored", i)
	}
	testing.expect_value(t, editor.engine_revision(&e), rev0)
	testing.expect_value(t, editor.engine_cursor_shape(&e), vim.Cursor_Shape.Block)

	// Engine route with a live mark and lost permission: finish first, once; a refusal stops it.
	mf := base_facts()
	mf.marked = true
	spy.finish_ok = false
	out = deliver(&e, nil, mf, Key_Event{chars = "d"}, deps)
	testing.expect(t, out.route == .Engine && !out.dispatch.ran && spy.finish == 1, "finish refusal stops the key")
	testing.expect_value(t, editor.engine_cursor_shape(&e), vim.Cursor_Shape.Block)
	spy.finish_ok = true
	out = deliver(&e, nil, mf, Key_Event{chars = "d"}, deps)
	testing.expect(t, out.dispatch.ran && spy.finish == 2, "finish once, then the engine")
	testing.expect_value(t, editor.engine_cursor_shape(&e), vim.Cursor_Shape.Underline)

	// Disabled Vim: Command is Gekko's, never the shortcut owner.
	spy = Spy {
		finish_ok = true,
	}
	g := Facts {
		has_event = true,
		command   = true,
	}
	out = deliver(&e, nil, g, Key_Event{chars = "z", command = true}, deps)
	testing.expect(t, out.route == .Gekko && spy.gekko == 1 && spy.shortcut == 0, "disabled routes to Gekko")

	// Missing callbacks are safe for every owner.
	none := Deps{}
	out = deliver(&e, nil, g, Key_Event{chars = "a"}, none)
	testing.expect(t, out.route == .Gekko, "nil gekko callback tolerated")
	g.vim = true
	g.focused = true
	g.alive = true
	out = deliver(&e, nil, g, Key_Event{chars = "z", command = true}, none)
	testing.expect(t, out.route == .Shortcut, "nil shortcut callback tolerated")
}
