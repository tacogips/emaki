#+build darwin
// Replays canvas.qnt traces on the real workspace: three panes (Draw, Diagram, Rich) on a
// headless strip host, driven through the pointer router and the strip key path.
package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import drawing "../../drawing"
import edit "../../diagram_edit"
import gtools "../../diagram_tools"
import strip "../../strip"
import sw "../../strip_window"
import gtext "../../../vendor/gekko/text"
import graph "../diagram_pane"
import host ".."
import q "../../../vendor/raven/quint-odin"

Run :: struct {
	ws:    host.Workspace,
	app:   sw.App,
	up:    bool, // the host is initialized
	clock: u64,
}

PANES := [3]string{"draw", "diagram", "other"}

text_make :: proc(_: rawptr, _: string, _: f64, _: [4]f32, _: [2]f64) -> (sw.Text_Made, bool) {
	return {sprite = {ready = true}, bytes = 64, ascent = 10, descent = 3, advance = 7}, true
}

text_drop :: proc(_: rawptr, _: ^gtext.Sprite) {}

tick :: proc(s: ^Run) -> u64 {
	s.clock += 1000
	return s.clock
}

// One frame of the strip, as the window draws it after damage.
publish :: proc(s: ^Run) -> bool {
	h := &s.app.host
	seq := u32(h.lc.created) + 1
	now := tick(s)
	m := sw.Metrics_In{width = 960, height = 600, scale = 1, pixel_w = 960, pixel_h = 600, revision = 1}
	s.ws.frame = {valid = true, seq = seq, slot = -1}
	sw.host_damage(h)
	attempt, idx := sw.host_begin_attempt(h, now, seq, m)
	if attempt != .Go {return false}
	_ = sw.host_encoded(h, idx)
	sw.host_end_attempt(h, now)
	sw.host_reconcile(h, u32(h.cnt.commits) + 1)
	if h.lc.slots[idx].state == .Submitted {_ = sw.host_complete(h, idx, h.lc.slots[idx].inc, true)}
	host.frame_end(&s.ws)
	return true
}

start :: proc(s: ^Run, row: q.Row) -> bool {
	w := strip.proportion(1, 2)
	specs := [3]host.Pane_Spec{
		{kind = .Draw, title = "Draw", width = w},
		{kind = .Diagram, title = "Diagram", width = w, diagram_ops = #load("../consumer/flowchart.json", string)},
		{kind = .Rich, title = "Rich", width = w, rich_text = "rich"},
	}
	if host.init(&s.ws, {}, specs[:]) != .None {return false}
	h := &s.app.host
	env := sw.Env{text = {make = text_make, destroy = text_drop}}
	if sw.host_init(h, env, host.strip_config()) != .Ok {return false}
	s.up = true
	sw.host_resize(h, {width = 960, height = 600, scale = 1, pixel_w = 960, pixel_h = 600, revision = 1}, tick(s))
	if host.attach(&s.ws, &s.app, tick(s)) != .None {return false}
	for i in 0 ..< s.ws.nboxes {h.recs[i].ops.draw = nil} // real strip layout, no GPU
	sw.host_focus(h, true, tick(s))
	s.ws.have_metrics = true
	if !publish(s) {return false}
	// Each canvas drag then adds one shape: Pen in Draw, the rectangle in Diagram.
	diagram := s.ws.boxes[1]
	cat := graph.active_catalog(&diagram.graph)
	for i in 0 ..< gtools.action_count(cat) {
		a := gtools.action_at(cat, i)
		if a.kind == .Shape && a.shape == gtools.default_shape(cat) {
			host.canvas_activate(diagram, i)
			return publish(s)
		}
	}
	return false
}

finish :: proc(s: ^Run) -> bool {
	if s.up {
		h := &s.app.host
		sw.host_close(h)
		host.drain_pointer(&s.ws, tick(s))
		if !sw.host_destroy(h) {return false}
		s.ws.attached, s.ws.app = false, nil
	}
	return host.destroy(&s.ws) == .None
}

box_of :: proc(s: ^Run, name: string) -> ^host.Pane_Box {
	for pane, i in PANES {
		if pane == name {return s.ws.boxes[i]}
	}
	return nil
}

focused :: proc(s: ^Run) -> ^host.Pane_Box {
	for b in s.ws.boxes[:s.ws.nboxes] {
		if b.focused {return b}
	}
	return nil
}

field :: proc(row: q.Row, name: string) -> string {
	v, _ := row[name].(string)
	return v
}

pointer :: proc(s: ^Run, phase: sw.Pointer_Phase, at: [2]f64) {
	h := &s.app.host
	p := sw.Pointer_In{phase = phase, button = .Left, pos = at}
	#partial switch phase {
	case .Down:
		p.token, p.click_count = h.next_token, 1
		h.next_token += 1
	case .Move:
		p.any_button = true
	}
	_ = host.route_pointer(&s.ws, p, tick(s))
}

canvas_point :: proc(b: ^host.Pane_Box, x, y: f64) -> [2]f64 {
	return {b.body_clip.x + x, b.body_clip.y + y}
}

// The centre of the Undo tool of a pane, taken from its laid out band.
undo_point :: proc(b: ^host.Pane_Box) -> (at: [2]f64, ok: bool) {
	for i in 0 ..< b.tools.count {
		label, _ := host.canvas_tool_label(b, i)
		if label != "Undo" {continue}
		cell := host.canvas_tool_cell(b, i)
		return {cell.x + cell.w / 2, cell.y + cell.h / 2}, cell.w > 0
	}
	return
}

key :: proc(s: ^Run, code: u16, mods: sw.Mods = {}) {
	_ = sw.host_key(&s.app.host, {code = code, mods = mods}, tick(s))
}

held_box: ^host.Pane_Box // the pane that got the latest Down

focus_step :: proc(s: ^Run, row: q.Row) -> bool {
	b := box_of(s, field(row, "arg"))
	if b == nil {return false}
	if host.focus(&s.ws, s.ws.dec_keys[b.spec_index], tick(s)) != .None {return false}
	// The strip scrolls to the focused pane with an animation: draw until it rests, so that
	// the pane and its tools are on screen.
	if !publish(s) {return false}
	for n := 0; s.app.host.anim && n < 100; n += 1 {
		if !publish(s) {return false}
	}
	return true
}

down_step :: proc(s: ^Run, row: q.Row) -> bool {
	held_box = box_of(s, field(row, "arg"))
	if held_box == nil || !publish(s) {return false}
	pointer(s, .Down, canvas_point(held_box, 30, 16))
	return true
}

press_step :: proc(s: ^Run, row: q.Row) -> bool {
	held_box = box_of(s, field(row, "arg"))
	if held_box == nil || !publish(s) {return false}
	at, ok := undo_point(held_box)
	if !ok {return false}
	pointer(s, .Down, at)
	return true
}

move_step :: proc(s: ^Run, row: q.Row) -> bool {
	_ = publish(s)
	pointer(s, .Move, canvas_point(held_box, 102, 48))
	return true
}

up_step :: proc(s: ^Run, row: q.Row) -> bool {
	_ = publish(s)
	at := canvas_point(held_box, 121, 68)
	// A release over the pressed tool, or elsewhere on the canvas.
	if field(row, "arg") == "same" && held_box.gesture.route == .Button {
		at, _ = undo_point(held_box)
	}
	pointer(s, .Up, at)
	return true
}

key_step :: proc(s: ^Run, row: q.Row) -> bool {
	_ = publish(s)
	switch field(row, "arg") {
	case "undo": key(s, 6, {.Command})
	case "redo": key(s, 6, {.Command, .Shift})
	case "space": key(s, 49)
	case "escape": key(s, 53)
	case: return false
	}
	return true
}

space_up_step :: proc(s: ^Run, row: q.Row) -> bool {
	_ = host.space_up(&s.ws)
	return true
}

route_name :: proc(r: host.Canvas_Route) -> string {
	switch r {
	case .None: return "none"
	case .Canvas: return "canvas"
	case .Pan: return "pan"
	case .Button: return "button"
	case .Middle: return "middle"
	}
	return ""
}

depths :: proc(b: ^host.Pane_Box) -> (undo, redo: int) {
	if b.kind == .Draw {return drawing.history_depths(&b.doc)}
	info := edit.history_info(&b.graph.session, false)
	return info.undo_depth, info.redo_depth
}

matches :: proc(s: ^Run, row: q.Row) -> bool {
	panes, pok := row["panes"].(q.Row)
	if !pok {return false}
	entries, eok := panes["#map"].(json.Array)
	if !eok {return false}
	for entry in entries {
		pair, ok := entry.(json.Array)
		if !ok || len(pair) != 2 {return false}
		name, _ := pair[0].(string)
		want, wok := pair[1].(q.Row)
		b := box_of(s, name)
		if !wok || b == nil {return false}
		undo, redo := depths(b)
		wu, uok := q.integer(want["undo"])
		wr, rok := q.integer(want["redo"])
		route, _ := want["route"].(string)
		space, _ := want["space"].(json.Boolean)
		if !uok || !rok || int(wu) != undo || int(wr) != redo || route != route_name(b.gesture.route) || bool(space) != b.space.active {
			fmt.eprintfln("%s: model undo=%d redo=%d route=%s space=%v, real undo=%d redo=%d route=%v space=%v",
				name, wu, wr, route, space, undo, redo, b.gesture.route, b.space.active)
			return false
		}
	}
	f := focused(s)
	return f != nil && f == box_of(s, field(row, "focus")) && !s.ws.failed
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	m := q.Model(Run){selector = "op", matches = matches}
	m.actions = make(type_of(m.actions))
	defer delete(m.actions)
	m.actions["init"] = start
	m.actions["focus"], m.actions["down"], m.actions["press"] = focus_step, down_step, press_step
	m.actions["move"], m.actions["up"], m.actions["key"], m.actions["spaceUp"] = move_step, up_step, key_step, space_up_step
	for file in os.args[1:] {
		s: Run
		ok := q.replay(m, &s, file)
		if !finish(&s) || !ok {os.exit(1)}
		free_all(context.temp_allocator)
	}
	fmt.println("Replayed", len(os.args) - 1, "canvas traces")
}
