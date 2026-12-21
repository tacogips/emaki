#+build darwin
package main

// Real hidden native check of the ordinary rich editor (run_window, unattended).
// check.py runs this executable as a separate, bounded child, one mode per process:
//
//   edit      replace 東京 by 京都 in 東京です through the native insertion selector,
//             then close after a later completed frame
//   stop      the callback closes at once: no edit, no further callback
//   range     an invalid replacement range is refused and changes nothing
//   reject    conflicting flags are rejected before any native setup
//
// The window is created but never ordered, shown, made key or activated. The driver
// runs from Gekko's unattended service (one action per turn, gated on observed
// completed frames) and acts only on the borrowed owned window. No window enumeration,
// no posted event, no clipboard, no timer. Every turn budget fails on exhaustion.
// Output is PASS/FAIL lines; the exit status is nonzero on any failure.

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import re "../../../odin/rich_editor"
import typography "../../../odin/typography"
import gpu "../../../vendor/gekko/gpu"
import win "../../../vendor/gekko/window"

TURN_BUDGET :: 4000
// Deliberately conflicting activation flag for the rejection control; the run is
// refused before any native setup, so nothing is ever shown or activated.
CONFLICT :: true
ORIGINAL :: "東京です"
EDITED :: "京都です"

Probe :: struct {
	mode:            string,
	panel:           ^re.Panel,
	turns, phase:    int,
	calls:           int, // callback invocations
	calls_after_stop: int,
	mark:            u32,
	notifications:   int, // client notifications that reported a change
	exhausted:       bool,
	not_inert:       bool, // an observation found visibility, key status, main status or an active process
	before_ok, after_ok, edited_frame: bool,
	stopped:         bool,
	forbidden0:      u32,
}

failures: int

check :: proc(cond: bool, label: string) {
	if cond {
		fmt.printfln("PASS %s", label)
	} else {
		fmt.printfln("FAIL %s", label)
		failures += 1
	}
}

viewport :: proc(user: rawptr, m: win.Metrics, active: bool) -> re.Viewport {
	margin := min(32.0, m.width / 8, m.height / 8)
	box := gpu.Rect{margin, margin, m.width - 2 * margin, m.height - 2 * margin}
	return re.Viewport{bounds = box, clip = box, metrics = m, focused = true}
}

notify :: proc(user: rawptr, r: re.Result) {
	p := (^Probe)(user)
	if r.changed && p.calls > 0 {p.notifications += 1} // only changes reported after the first delivery
}

make_panel :: proc(p: ^re.Panel, text: string) -> bool {
	font, status := typography.named_font("Hiragino Sans")
	if status != typography.Status.Ok {
		font, status = typography.named_font("Helvetica")
	}
	if status != typography.Status.Ok {
		fmt.eprintln("font unavailable")
		return false
	}
	style := re.Style {
		font = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1,
		wrap = true,
		cursor = .Bar,
		foreground = {0, 0, 0, 1},
		caret = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}
	return re.init(p, text, nil, style) == .None
}

panel_text :: proc(p: ^re.Panel) -> string {
	return re.state(p).content.text
}

// A UTF-8 NSString; NS.AT would interpret non-ASCII bytes as MacOS Roman.
utf8 :: proc(s: string) -> ^NS.Object {
	o := NS.String.alloc()->initWithBytes(raw_data(s), NS.UInteger(len(s)), NS.UTF8StringEncoding)
	return (^NS.Object)(o)
}

stop :: proc(p: ^Probe, w: ^win.Window) {
	p.stopped = true
	win.request_close(w)
}

// One service turn: at most one action, only after a new completed frame.
drive :: proc(user: rawptr, w: ^win.Window) {
	p := (^Probe)(user)
	NS.scoped_autoreleasepool()
	p.calls += 1
	if p.stopped {p.calls_after_stop += 1;return}
	p.turns += 1
	if p.turns > TURN_BUDGET {
		p.exhausted = true
		stop(p, w)
		return
	}
	snap := win.gpu_snapshot(w)
	if snap.failed != 0 {stop(p, w);return}
	if snap.finished == 0 || (p.phase > 0 && snap.finished <= p.mark) {return}
	st := win.unattended_window_state(w)
	if st.visible || st.key || st.main || !win.unattended_process_inert() {p.not_inert = true}
	view := (^NS.Object)(win.native_view(w))
	if view == nil {stop(p, w);return}
	p.mark = snap.finished
	switch p.mode {
	case "edit":
		switch p.phase {
		case 0:
			p.before_ok = panel_text(p.panel) == ORIGINAL
			intrinsics.objc_send(nil, view, "insertText:replacementRange:", NS.id(utf8("京都")), NS._NSRange{0, 2})
			p.after_ok = panel_text(p.panel) == EDITED
		case 1: // a later completed frame painted the edited document
			p.edited_frame = panel_text(p.panel) == EDITED
			stop(p, w)
		}
	case "stop":
		stop(p, w)
	case "range":
		switch p.phase {
		case 0:
			intrinsics.objc_send(nil, view, "insertText:replacementRange:", NS.id(utf8("X")), NS._NSRange{100, 5})
			p.after_ok = panel_text(p.panel) == ORIGINAL
			stop(p, w) // a refused edit paints nothing new, so no later frame is awaited
		}
	}
	p.phase += 1
}

run :: proc(mode: string) {
	panel: re.Panel
	if !make_panel(&panel, ORIGINAL) {
		check(false, "panel init")
		return
	}
	p := Probe{mode = mode, panel = &panel, forbidden0 = win.unattended_forbidden_count()}
	client := re.Client{user = &p, viewport = viewport, notify = notify, driver = {&p, drive}}
	cfg := win.Config{title = "Emaki silent editor check", width = 640, height = 240, unattended = true}
	if mode == "reject" {
		cfg.activate = CONFLICT
		r, err := re.run_window(&panel, cfg, client)
		check(err == .Invalid && r.failure == .Bad_Config, "mixed unattended and activate rejected before setup")
		check(p.calls == 0 && p.turns == 0, "no delivery after rejection")
		check(panel_text(&panel) == ORIGINAL && panel.adapters == 0, "rejection leaves panel untouched and unpinned")
		r, err =re.run_window(&panel, win.Config{title = "x", width = 640, height = 240}, re.Client{user = &p, viewport = viewport, driver = {&p, drive}})
		check(err == .Invalid && r.failure == .Bad_Config && p.calls == 0, "driver without unattended rejected")
		check(re.destroy(&panel) == .None, "panel destroyed")
		return
	}
	r, err := re.run_window(&panel, cfg, client)
	fmt.printfln("  mode=%s err=%v failure=%v gpu=%v turns=%d calls=%d", mode, err, r.failure, r.gpu, p.turns, p.calls)
	check(err == .None && win.result_ok(r) && r.failure == .None, "run succeeded without failure")
	check(!p.exhausted, "turn budget not exhausted")
	check(!p.not_inert, "window stayed invisible, non-key, non-main; process inert")
	check(win.unattended_forbidden_count() == p.forbidden0, "no forbidden desktop operation")
	check(r.gpu.failed == 0 && r.gpu.submitted >= 1 && r.gpu.submitted == r.gpu.finished && r.gpu.finished == r.gpu.completed, "balanced GPU counts, no failure")
	check(p.calls_after_stop == 0, "no callback after stop")
	calls := p.calls
	bytes_after := strings.clone(panel_text(&panel)) // the panel's own storage may change below
	defer delete(bytes_after)
	gen_after := panel.generation
	switch mode {
	case "edit":
		check(p.before_ok, "document was 東京です before the edit")
		check(p.after_ok, "native insertion produced exactly 京都です")
		check(p.notifications >= 1, "edit notified the client")
		check(p.edited_frame && p.phase == 2, "a later completed frame painted the edit before close")
		check(bytes_after == EDITED, "final document is 京都です")
	case "stop":
		check(p.phase == 1 && bytes_after == ORIGINAL && p.notifications == 0, "stop inside the callback: no edit, no notification")
		check(p.stopped && p.calls_after_stop == 0 && p.phase == 1, "stop acted once, at the first completed frame")
	case "range":
		check(p.after_ok && bytes_after == ORIGINAL && p.notifications == 0, "invalid range refused, bytes unchanged")
	}
	// Late delivery after teardown: the grant is closed and the document cannot change.
	late := re.dispatch(&panel, re.Event{kind = .Insert, text = "遅"})
	check(!late.changed && panel_text(&panel) == bytes_after && panel.generation == gen_after, "late insertion after teardown changes nothing")
	check(!panel.grant && panel.adapters == 0, "grant closed and adapter unpinned")
	check(p.calls == calls, "no callback after teardown")
	check(re.destroy(&panel) == .None, "panel destroyed")
}

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintln("usage: silent-editor edit|stop|range|reject")
		os.exit(2)
	}
	run(os.args[1])
	if failures != 0 {
		fmt.printfln("FAILED %d", failures)
		os.exit(1)
	}
	fmt.println("silent editor native: ok")
}
