#+test
package emaki_code_editor

import "core:math"
import "core:testing"
import ci "../code_input"
import "../document"
import ed "../editor"
import "../workspace_host/code_ime"
import ime "../../vendor/gekko/ime"

NO_CLIP := ci.Clipboard{}
CMD :: ci.Key_Mods{cmd = true}

@(private)
measure_units :: proc(_: rawptr, text: string, _: f64) -> (f64, bool) {
	return f64(len(text)) * 10, true
}

@(private)
badges_of :: proc(ce: ^Editor, focused: bool, out: ^[dynamic]Badge) -> bool {
	rows: [dynamic]ed.Visible_Row
	defer delete(rows)
	e := visible_engine(ce)
	ed.engine_visible_rows(e, &rows)
	return hop_place_badges(&ce.hop, e, rows[:], {0, 0, 400, 200}, 30, {0, 0, 400, 200},
		focused, composing(ce), hop_style_default(), measure_units, nil, out)
}

@(test)
lifecycle_releases_every_part :: proc(t: ^testing.T) {
	ce: Editor
	testing.expect(t, destroy(&ce))
	testing.expect_value(t, init(&ce, "a", config_default()), ed.Error.None)
	testing.expect(t, ce.ready && ce.hop.ready)
	testing.expect(t, destroy(&ce))
	testing.expect(t, !ce.ready && !ce.hop.ready)
	testing.expect_value(t, init(&ce, "\xff", config_default()), ed.Error.Invalid_Utf8)
	testing.expect(t, !ce.ready && !ce.hop.ready)
}

@(test)
hop_places_nearest_last_and_clears :: proc(t: ^testing.T) {
	ce: Editor
	if !testing.expect_value(t, init(&ce, "ab cd ef", config_default()), ed.Error.None) {return}
	defer destroy(&ce)
	out: [dynamic]Badge
	defer delete(out)
	start := handle_key(&ce, "j", CMD, NO_CLIP)
	testing.expect(t, start.owned && start.handled && start.damage)
	testing.expect(t, badges_of(&ce, true, &out))
	testing.expect_value(t, len(out), 2)
	if len(out) != 2 {return}
	testing.expect_value(t, badge_label(&out[0]), "s")
	testing.expect_value(t, badge_label(&out[1]), "a")
	testing.expect_value(t, out[1].rect, Rect{60, 0, 16, 20})
	testing.expect_value(t, out[0].rect, Rect{90, 0, 16, 20})
	// Blur.
	testing.expect(t, badges_of(&ce, false, &out))
	testing.expect(t, len(out) == 0 && !badges_visible_now(&ce))
	// Stale revision.
	_ = handle_key(&ce, "j", CMD, NO_CLIP)
	_, err := ed.engine_insert_text(&ce.engine, "x")
	testing.expect_value(t, err, ed.Error.None)
	testing.expect(t, !badges_visible_now(&ce))
	testing.expect(t, badges_of(&ce, true, &out))
	testing.expect_value(t, len(out), 0)
	// Jump and Escape.
	ed.engine_set_selection(&ce.engine, {0, 0})
	_ = handle_key(&ce, "j", CMD, NO_CLIP)
	rev := ed.engine_revision(&ce.engine)
	jump := handle_text(&ce, "a")
	testing.expect(t, jump.owned && !jump.changed)
	testing.expect_value(t, ed.engine_revision(&ce.engine), rev)
	testing.expect(t, ed.engine_selection(&ce.engine).head != 0)
	testing.expect(t, badges_of(&ce, true, &out))
	testing.expect_value(t, len(out), 0)
	ed.engine_set_selection(&ce.engine, {0, 0})
	_ = handle_key(&ce, "j", CMD, NO_CLIP)
	held := handle_key(&ce, "right", {}, NO_CLIP)
	testing.expect(t, held.owned && !held.handled)
	escape := handle_key(&ce, "escape", {}, NO_CLIP)
	testing.expect(t, escape.handled && badges_of(&ce, true, &out))
	testing.expect_value(t, len(out), 0)
}

@(private)
badges_visible_now :: proc(ce: ^Editor) -> bool {
	return hop_badges_visible(&ce.hop, &ce.engine, true, false)
}

// The owned editor's blur ends the session itself, before any paint gate runs.
@(test)
blur_cancels_a_live_hop_session :: proc(t: ^testing.T) {
	ce: Editor
	if !testing.expect_value(t, init(&ce, "ab cd ef", config_default()), ed.Error.None) {return}
	defer destroy(&ce)
	_ = handle_key(&ce, "j", CMD, NO_CLIP)
	if !testing.expect(t, badges_visible_now(&ce)) {return}
	blur(&ce)
	testing.expect(t, !badges_visible_now(&ce))
	// The former label key is ordinary text now, not a jump.
	_ = handle_text(&ce, "a")
	testing.expect_value(t, ed.engine_text(&ce.engine), "aab cd ef")
}

@(test)
clip_bounds_every_badge :: proc(t: ^testing.T) {
	ce: Editor
	if !testing.expect_value(t, init(&ce, "ab cd ef", config_default()), ed.Error.None) {return}
	defer destroy(&ce)
	rows: [dynamic]ed.Visible_Row
	defer delete(rows)
	out: [dynamic]Badge
	defer delete(out)
	_ = handle_key(&ce, "j", CMD, NO_CLIP)
	ed.engine_visible_rows(&ce.engine, &rows)
	testing.expect(t, hop_place_badges(&ce.hop, &ce.engine, rows[:], {0, 0, 400, 200}, 30, {0, 0, 65, 10},
		true, false, hop_style_default(), measure_units, nil, &out))
	testing.expect_value(t, len(out), 1)
	if len(out) == 1 {testing.expect_value(t, out[0].rect, Rect{60, 0, 5, 10})}
}

@(test)
submit_and_chords_are_exact :: proc(t: ^testing.T) {
	ce: Editor
	if !testing.expect_value(t, init(&ce, "ab cd", {read_only = true}), ed.Error.None) {return}
	defer destroy(&ce)
	out := handle_key(&ce, "enter", CMD, NO_CLIP)
	testing.expect(t, out.submitted && out.handled && !out.changed)
	for mods in ([]ci.Key_Mods{{cmd = true, shift = true}, {cmd = true, alt = true}, {cmd = true, ctrl = true}}) {
		for key in ([]string{"enter", "j"}) {
			other := handle_key(&ce, key, mods, NO_CLIP)
			testing.expect(t, !other.owned && !other.submitted && !other.handled)
		}
	}
	testing.expect_value(t, ed.engine_text(&ce.engine), "ab cd")
}

@(test)
format_note_follows_the_revision :: proc(t: ^testing.T) {
	ce: Editor
	if !testing.expect_value(t, init(&ce, "[1,]", {language = .Json}), ed.Error.None) {return}
	defer destroy(&ce)
	out := handle_key(&ce, "f", {cmd = true, shift = true}, NO_CLIP)
	testing.expect(t, out.handled && out.diagnostic_changed && !out.changed)
	testing.expect_value(t, ed.engine_text(&ce.engine), "[1,]")
	testing.expect(t, diagnostic_text(refs(&ce)) != "")
	_, _ = ed.engine_insert_text(&ce.engine, " ")
	testing.expect_value(t, diagnostic_text(refs(&ce)), "")
}

@(test)
vim_delete_line_format_and_read_only :: proc(t: ^testing.T) {
	ce: Editor
	if !testing.expect_value(t, init(&ce, "one\ntwo", {vim = true}), ed.Error.None) {return}
	defer destroy(&ce)
	for key in ([]string{"d", "d"}) {_ = handle_key(&ce, key, {}, NO_CLIP)}
	testing.expect_value(t, ed.engine_text(&ce.engine), "two")
	_ = handle_key(&ce, "u", {}, NO_CLIP)
	testing.expect_value(t, ed.engine_text(&ce.engine), "one\ntwo")
	ed.engine_set_read_only(&ce.engine, true)
	for key in ([]string{"d", "d", "u"}) {_ = handle_key(&ce, key, {}, NO_CLIP)}
	testing.expect_value(t, ed.engine_text(&ce.engine), "one\ntwo")
}

@(test)
composition_keeps_escape_and_keys :: proc(t: ^testing.T) {
	ce: Editor
	if !testing.expect_value(t, init(&ce, "ab cd", {vim = true}), ed.Error.None) {return}
	defer destroy(&ce)
	mode := handle_key(&ce, "i", {}, NO_CLIP)
	testing.expect(t, mode.vim_changed)
	if !testing.expect_value(t, attach_ime(&ce, {}), ime.Error.None) {return}
	code_ime.publish(&ce.ime)
	scope := code_ime.capture(&ce.ime)
	testing.expect_value(t, code_ime.mark(&ce.ime, scope, "か", ime.MISSING, ime.MISSING), code_ime.Refusal.None)
	testing.expect(t, composing(&ce))
	for key in ([]string{"escape", "backspace", "enter"}) {
		out := handle_key(&ce, key, {}, NO_CLIP)
		testing.expectf(t, !out.owned && !out.handled, "%s was taken from the input method", key)
	}
	snap, _ := ed.engine_vim_snapshot(&ce.engine)
	testing.expect(t, snap.mode == .Insert)
	blur(&ce)
	testing.expect(t, !composing(&ce))
	testing.expect_value(t, ed.engine_text(&ce.engine), "ab cd")
	testing.expect_value(t, ed.engine_selection(&ce.engine), document.Selection{0, 0})
	out := handle_key(&ce, "escape", {}, NO_CLIP)
	testing.expect(t, out.handled)
	snap, _ = ed.engine_vim_snapshot(&ce.engine)
	testing.expect(t, snap.mode == .Normal)
}

@(private)
measure_refuses :: proc(_: rawptr, _: string, _: f64) -> (f64, bool) {
	return 0, false
}

@(private)
measure_infinite :: proc(_: rawptr, _: string, _: f64) -> (f64, bool) {
	return math.inf_f64(1), true
}

@(private)
measure_nan :: proc(_: rawptr, _: string, _: f64) -> (f64, bool) {
	return math.nan_f64(), true
}

@(private)
Sink_Log :: struct {
	fills, texts:             int,
	reject_fill, reject_text: bool,
	labels:                   [8]u8,
	n:                        int,
	last_x:                   f64,
}

@(private)
logging_sink :: proc(log: ^Sink_Log) -> Overlay_Sink {
	return {
		user = log,
		fill = proc(user: rawptr, _: Rect, _: [4]f32) -> bool {
			log := (^Sink_Log)(user)
			log.fills += 1
			return !log.reject_fill
		},
		text = proc(user: rawptr, s: string, x, _, _, _: f64, _: [4]f32) -> (f64, bool) {
			log := (^Sink_Log)(user)
			log.texts += 1
			log.n += copy(log.labels[log.n:], s)
			log.last_x = x
			return 0, !log.reject_text
		},
	}
}

// A shaping or drawing failure is reported and never painted as success.
@(test)
overlay_reports_measure_and_sink_failures :: proc(t: ^testing.T) {
	ce: Editor
	if !testing.expect_value(t, init(&ce, "ab cd ef", config_default()), ed.Error.None) {return}
	defer destroy(&ce)
	rows: [dynamic]ed.Visible_Row
	defer delete(rows)
	out: [dynamic]Badge
	defer delete(out)
	_ = handle_key(&ce, "j", CMD, NO_CLIP)
	ed.engine_visible_rows(&ce.engine, &rows)
	style := hop_style_default()
	for measure in ([]Measure_Proc{measure_refuses, measure_infinite, measure_nan}) {
		testing.expect(t, !hop_place_badges(&ce.hop, &ce.engine, rows[:], {0, 0, 400, 200}, 30, {0, 0, 400, 200},
			true, false, style, measure, nil, &out))
		testing.expect_value(t, len(out), 0)
	}
	testing.expect(t, hop_place_badges(&ce.hop, &ce.engine, rows[:], {0, 0, 400, 200}, 30, {0, 0, 400, 200},
		true, false, style, measure_units, nil, &out))
	if !testing.expect_value(t, len(out), 2) {return}

	painted: Sink_Log
	testing.expect(t, hop_paint_badges(out[:], 13.5, style, logging_sink(&painted)))
	testing.expect(t, painted.fills == 2 && painted.texts == 2)
	// Farthest first, so the nearest label is painted last at its padded origin.
	testing.expect_value(t, string(painted.labels[:painted.n]), "sa")
	testing.expect_value(t, painted.last_x, 60 + style.pad_x)

	no_fill := Sink_Log{reject_fill = true}
	testing.expect(t, !hop_paint_badges(out[:], 13.5, style, logging_sink(&no_fill)))
	testing.expect(t, no_fill.fills == 1 && no_fill.texts == 0)
	no_text := Sink_Log{reject_text = true}
	testing.expect(t, !hop_paint_badges(out[:], 13.5, style, logging_sink(&no_text)))
	testing.expect(t, no_text.fills == 1 && no_text.texts == 1)
}

// Malformed committed bytes cancel the session and are not inserted.
@(test)
hop_consumes_a_malformed_label :: proc(t: ^testing.T) {
	ce: Editor
	if !testing.expect_value(t, init(&ce, "ab cd ef", config_default()), ed.Error.None) {return}
	defer destroy(&ce)
	_ = handle_key(&ce, "j", CMD, NO_CLIP)
	rev := ed.engine_revision(&ce.engine)
	out := handle_text(&ce, "\xff")
	testing.expect(t, out.owned && out.handled && out.damage && !out.changed)
	testing.expect(t, !badges_visible_now(&ce))
	testing.expect_value(t, ed.engine_revision(&ce.engine), rev)
	testing.expect_value(t, ed.engine_text(&ce.engine), "ab cd ef")
}
