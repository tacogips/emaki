#+build darwin
#+test
package emaki_diagram_window

import "core:testing"
import window "../../vendor/gekko/window"

// ---- CLI ---------------------------------------------------------------------------------

cli_of :: proc(args: ..string) -> Cli {
	return parse_cli(args)
}

@(test)
cli_accepts_the_documented_forms :: proc(t: ^testing.T) {
	c := cli_of("p", "a.jsonl")
	testing.expect(t, c.ok && c.mode == .Edit && c.path == "a.jsonl" && !c.read_only)
	c = cli_of("p", "--read-only", "a.jsonl")
	testing.expect(t, c.ok && c.read_only && c.path == "a.jsonl")
	c = cli_of("p", "--read-only", "--", "-odd")
	testing.expect(t, c.ok && c.read_only && c.path == "-odd")
	c = cli_of("p", "--", "a.jsonl")
	testing.expect(t, c.ok && c.path == "a.jsonl")
	c = cli_of("p", "--smoke")
	testing.expect(t, c.ok && c.mode == .Smoke)
}

@(test)
cli_rejects_every_invalid_form_before_io :: proc(t: ^testing.T) {
	bad := [][]string {
		[]string{"p"},
		[]string{"p", ""},
		[]string{"p", "--"},
		[]string{"p", "--", ""},
		[]string{"p", "-x", "a"},
		[]string{"p", "-"},
		[]string{"p", "a", "b"},
		[]string{"p", "--read-only"},
		[]string{"p", "--read-only", "--read-only", "a"},
		[]string{"p", "--smoke", "--smoke"},
		[]string{"p", "--smoke", "a"},
		[]string{"p", "a", "--smoke"},
		[]string{"p", "--smoke", "--read-only"},
		[]string{"p", "--", "a", "b"},
	}
	for args, i in bad {
		c := parse_cli(args)
		testing.expectf(t, !c.ok && c.msg != "", "form %d must be rejected", i)
	}
}

// ---- keys --------------------------------------------------------------------------------

key :: proc(code: u16, mods: window.Modifiers = {}, repeat := false, kind := window.Key_Kind.Down) -> window.Key {
	return window.Key{kind = kind, key_code = code, modifiers = mods, is_repeat = repeat}
}

@(test)
document_shortcuts_map_to_commands :: proc(t: ^testing.T) {
	p := plan_key(key(window.KEY_A, {.Command}), "", false, false)
	testing.expect(t, p.kind == .Command && p.cmd == .Select_All && !p.mutating)
	p = plan_key(key(window.KEY_Z, {.Command}), "", false, false)
	testing.expect(t, p.kind == .Command && p.cmd == .Undo && p.mutating)
	p = plan_key(key(window.KEY_Z, {.Control}), "", false, false)
	testing.expect(t, p.kind == .Command && p.cmd == .Undo)
	p = plan_key(key(window.KEY_Z, {.Command, .Shift}), "", false, false)
	testing.expect(t, p.kind == .Command && p.cmd == .Redo)
	p = plan_key(key(window.KEY_DELETE), "", false, false)
	testing.expect(t, p.kind == .Command && p.cmd == .Delete && p.mutating)
	p = plan_key(key(window.KEY_FORWARD_DELETE), "", false, false)
	testing.expect(t, p.kind == .Command && p.cmd == .Delete)
	p = plan_key(key(window.KEY_ESCAPE), "", false, false)
	testing.expect(t, p.kind == .Command && p.cmd == .Escape)
	p = plan_key(key(window.KEY_H), "", false, false)
	testing.expect(t, p.cmd == .Flip_H && p.mutating)
	p = plan_key(key(window.KEY_V), "", false, false)
	testing.expect(t, p.cmd == .Flip_V)
	p = plan_key(key(window.KEY_MINUS), "", false, false)
	testing.expect(t, p.cmd == .Zoom_Out && !p.mutating)
	p = plan_key(key(window.KEY_EQUAL, {.Shift}), "", false, false)
	testing.expect(t, p.cmd == .Zoom_In)
	p = plan_key(key(window.KEY_0), "", false, false)
	testing.expect(t, p.cmd == .Fit)
}

@(test)
tool_shortcuts_and_save :: proc(t: ^testing.T) {
	p := plan_key(key(window.KEY_1), "", false, false)
	testing.expect(t, p.kind == .Tool && p.tool == .Select && !p.mutating)
	p = plan_key(key(window.KEY_2), "", false, false)
	testing.expect(t, p.kind == .Tool && p.tool == .Insert && p.mutating)
	p = plan_key(key(window.KEY_3), "", false, false)
	testing.expect(t, p.tool == .Connect_Straight)
	p = plan_key(key(window.KEY_4), "", false, false)
	testing.expect(t, p.tool == .Connect_Orthogonal)
	p = plan_key(key(window.KEY_LEFT_BRACKET), "", false, false)
	testing.expect(t, p.kind == .Cycle && p.delta == -1)
	p = plan_key(key(window.KEY_RIGHT_BRACKET), "", false, false)
	testing.expect(t, p.kind == .Cycle && p.delta == 1)
	p = plan_key(key(window.KEY_S, {.Command}), "", false, false)
	testing.expect(t, p.kind == .Save && p.consume)
	p = plan_key(key(window.KEY_S, {.Command}, true), "", false, false) // key repeat
	testing.expect(t, p.kind == .None && p.consume, "Cmd+S fires once per press")
	p = plan_key(key(window.KEY_S, {.Command, .Option}), "", false, false)
	testing.expect(t, p.kind == .Save)
	p = plan_key(key(window.KEY_1, {.Command}), "", false, false)
	testing.expect(t, p.kind == .None && !p.consume, "modified digits are not tool keys")
}

@(test)
space_controls_pan_and_flags_are_ignored :: proc(t: ^testing.T) {
	p := plan_key(key(window.KEY_SPACE), " ", false, false)
	testing.expect(t, p.cmd == .Space_Down)
	p = plan_key(key(window.KEY_SPACE, {}, true), " ", false, false)
	testing.expect(t, p.kind == .None && p.consume)
	p = plan_key(key(window.KEY_SPACE, {}, false, .Up), "", false, true)
	testing.expect(t, p.cmd == .Space_Up)
	p = plan_key(key(window.KEY_SPACE, {}, false, .Up), "", false, false)
	testing.expect(t, p.kind == .None)
	p = plan_key(key(0, {}, false, .Flags_Changed), "", false, false)
	testing.expect(t, p.kind == .None && !p.consume)
	p = plan_key(key(200), "", false, false)
	testing.expect(t, p.kind == .None && !p.consume)
}

@(test)
draft_keys_have_first_refusal :: proc(t: ^testing.T) {
	p := plan_key(key(window.KEY_RETURN), "\r", true, false)
	testing.expect(t, p.cmd == .Enter)
	p = plan_key(key(window.KEY_ESCAPE), "", true, false)
	testing.expect(t, p.cmd == .Escape)
	p = plan_key(key(window.KEY_DELETE), "", true, false)
	testing.expect(t, p.cmd == .Backspace)
	p = plan_key(key(window.KEY_SPACE), " ", true, false)
	testing.expect(t, p.kind == .Text && p.text == " ", "a space is label text while drafting")
	p = plan_key(key(window.KEY_H), "h", true, false)
	testing.expect(t, p.kind == .Text && p.text == "h", "tool and flip shortcuts are suppressed")
	p = plan_key(key(window.KEY_1), "1", true, false)
	testing.expect(t, p.kind == .Text && p.text == "1")
	p = plan_key(key(window.KEY_Z, {.Command}), "z", true, false)
	testing.expect(t, p.kind == .None && p.consume, "undo is swallowed while drafting")
	p = plan_key(key(window.KEY_S, {.Command}), "s", true, false)
	testing.expect(t, p.kind == .None && p.consume)
	p = plan_key(key(0), "", true, false) // nil event: no characters
	testing.expect(t, p.kind == .None && p.consume)
	p = plan_key(key(123, {.Function, .Numeric_Pad}), "\uF702", true, false)
	testing.expect(t, p.kind == .None, "function keys are never text")
	p = plan_key(key(window.KEY_H), "日本", true, false)
	testing.expect(t, p.kind == .Text && p.text == "日本")
}

@(test)
printable_text_filter :: proc(t: ^testing.T) {
	testing.expect(t, text_printable("a b"))
	testing.expect(t, text_printable("日本語 é"))
	testing.expect(t, !text_printable(""))
	testing.expect(t, !text_printable("\n"))
	testing.expect(t, !text_printable("\x7f"))
	testing.expect(t, !text_printable("a\x01"))
	testing.expect(t, !text_printable("\xff"))
	testing.expect(t, !text_printable("\uF700"))
	testing.expect(t, !text_printable("\u0085"))
}

// ---- scroll and pointer ------------------------------------------------------------------

@(test)
scroll_signs_units_and_zoom_selection :: proc(t: ^testing.T) {
	w, ok := plan_scroll(window.Scroll{x = 10, y = 20, dx = 1, dy = -2, precise = true})
	testing.expect(t, ok && w.delta == [2]f64{-1, 2} && !w.zoom && w.pos == [2]f64{10, 20})
	w, ok = plan_scroll(window.Scroll{x = 1, y = 2, dx = 1, dy = -2, precise = false})
	testing.expect(t, ok && w.delta == [2]f64{-40, 80}, "line units are multiplied by 40")
	w, ok = plan_scroll(window.Scroll{dy = 1, modifiers = {.Command}})
	testing.expect(t, ok && w.zoom)
	w, ok = plan_scroll(window.Scroll{dy = 1, modifiers = {.Control}})
	testing.expect(t, ok && w.zoom)
	w, ok = plan_scroll(window.Scroll{dy = 1, modifiers = {.Shift, .Option}})
	testing.expect(t, ok && !w.zoom)
	zero_f := f64(0)
	nan := zero_f / zero_f
	_, ok = plan_scroll(window.Scroll{dy = nan})
	testing.expect(t, !ok)
	_, ok = plan_scroll(window.Scroll{x = nan})
	testing.expect(t, !ok)
	_, ok = plan_scroll(window.Scroll{dy = 1.0e300})
	testing.expect(t, !ok)
}

@(test)
canvas_and_metrics_predicates :: proc(t: ^testing.T) {
	testing.expect(t, canvas_contains(0, 0, 10, 10))
	testing.expect(t, !canvas_contains(10, 5, 10, 10))
	testing.expect(t, !canvas_contains(-0.5, 5, 10, 10))
	testing.expect(t, point_ok(5, 5) && !point_ok(1.0e9, 0))
	testing.expect(t, metrics_ok(HEADLESS_METRICS))
	zero := HEADLESS_METRICS
	zero.width = 0
	testing.expect(t, !metrics_ok(zero))
	zero = HEADLESS_METRICS
	zero.pixel_h = 0
	testing.expect(t, !metrics_ok(zero))
}
