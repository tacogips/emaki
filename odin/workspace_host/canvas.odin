#+build darwin
package emaki_workspace_host

// The tool band, the gesture and the keys that the Draw and Diagram panes share. A
// gesture belongs to the pane that got the Down until its Up or until it is cancelled by
// blur, scrolling offscreen, Escape, undo or a resize. The controllers of the pane do the
// editing: sketch.odin for Draw, diagram_edit.odin for Diagram.

import controls "../controls"
import sw "../strip_window"
import ui "../../vendor/gekko/ui"
import window "../../vendor/gekko/window"
import di "../diagram_input"
import drawing_input "../drawing_input"
import dtools "../drawing_tools"
import catalog "../diagram_catalog"
import gtools "../diagram_tools"
import graph "./diagram_pane"
import band "./tool_band"
import dec "./decision"

Canvas_Route :: enum u8 {
	None,
	Canvas,
	Pan,
	Button,
	Middle,
}

Canvas_Gesture :: struct {
	route:    Canvas_Route,
	token:    u64, // controller token of a Canvas or Pan route
	pressed:  int, // tool index of a Button route
	revision: u64, // band layout the press was made on
	last:     [2]f64, // window point of the latest canvas sample
}

Canvas_Tools :: struct {
	widths:   [band.MAX_TOOLS]f64, // measured once in canvas_tools_init
	cells:    [band.MAX_TOOLS]dec.Rect, // relative to the band
	count, measured_count: int,
	height:   f64,
	laid:     [2]f64, // body size the cells were laid out for
	revision: u64, // advances with every layout
}

TOOL_LABEL_SIZE :: 11.0
@(private = "file")
canvas_tool_spec :: proc(chip: bool) -> controls.Spec {
	sides := [2]f64{controls.SWATCH, controls.SWATCH} if chip else {}
	return {pad = controls.EDGE, icon = sides, gap = controls.COMPACT_GAP}
}

// The Draw toolbar in the order of Rust. Undo and Redo come before Zoom and the pane
// has no Save, unlike the drawing window.
DRAW_TOOLS := [15]dtools.Ctl{
	.Select, .Pen, .Rect, .Ellipse, .Line, .Arrow, .Cyan, .Green, .Red,
	.Width_Minus, .Width_Plus, .Undo, .Redo, .Zoom_Minus, .Zoom_Plus,
}

@(private = "file")
is_swatch :: proc(c: dtools.Ctl) -> bool {
	return c == .Cyan || c == .Green || c == .Red
}

// Counts and measures the labels. False when the toolbar does not fit the band arrays.
canvas_tools_init :: proc(b: ^Pane_Box) -> bool {
	t := &b.tools
	#partial switch b.kind {
	case .Draw:
		if len(DRAW_TOOLS) > band.MAX_TOOLS {return false}
		t.count = len(DRAW_TOOLS)
	case .Diagram:
		t.count = min(band.MAX_TOOLS, gtools.action_count(graph.active_catalog(&b.graph)))
	case:
		return true
	}
	t.measured_count = t.count
	for i in 0 ..< t.count {
		label, chip := canvas_tool_label(b, i)
		t.widths[i] = controls.natural_width(measure_text(label, TOOL_LABEL_SIZE), canvas_tool_spec(chip))
	}
	return true
}

canvas_diagram_action :: proc(cat: ^catalog.Catalog, i: int, count := band.MAX_TOOLS) -> gtools.Action {
	shapes := len(catalog.view(cat).shapes)
	fixed := len(gtools.Action_Kind) - 1
	shown := min(shapes, max(0, count - fixed))
	return gtools.action_at(cat, i + shapes - shown if i > shown else i)
}

// A label borrowed from the constants or from the pane's catalog.
canvas_tool_label :: proc(b: ^Pane_Box, i: int) -> (label: string, chip: bool) {
	if b.kind == .Draw {
		c := DRAW_TOOLS[i]
		return dtools.ctl_label(c), is_swatch(c)
	}
	cat := graph.active_catalog(&b.graph)
	return gtools.action_label(cat, canvas_diagram_action(cat, i, b.tools.count)), false
}

// Takes the tool band off the top of the body. The cells are laid out again only when the
// size of the body changes.
canvas_bands :: proc(b: ^Pane_Box) {
	t := &b.tools
	if t.measured_count == 0 {return}
	size := [2]f64{b.body.w, b.body.h}
	if size != t.laid {
		t.laid = size
		t.count = t.measured_count
		t.height = band.layout_band(t.widths[:t.count], size.x, size.y, t.cells[:t.count])
		if b.kind == .Diagram && t.height == 0 {
			// Remove shape cells first when the band would leave too little canvas.
			fixed := len(gtools.Action_Kind) - 1
			widths := t.widths
			for t.count > fixed && t.height == 0 {
				t.count -= 1
				copy(widths[t.count - fixed + 1:t.count], t.widths[t.measured_count - fixed + 1:t.measured_count])
				t.height = band.layout_band(widths[:t.count], size.x, size.y, t.cells[:t.count])
			}
		}
		t.revision += 1
	}
	b.tool_rect = {b.body.x, b.body.y, b.body.w, t.height}
	b.body.y += t.height
	b.body.h -= t.height
}

canvas_tool_cell :: proc(b: ^Pane_Box, i: int) -> dec.Rect {
	cell := b.tools.cells[i]
	if !(cell.w > 0) {return {}}
	return {b.tool_rect.x + cell.x, b.tool_rect.y + cell.y, cell.w, cell.h}
}

@(private = "file")
tool_clip :: proc(b: ^Pane_Box) -> dec.Rect {
	p := b.placement.clip
	return dec.rect_intersect(b.tool_rect, {p.x, p.y, p.width, p.height})
}

// The tool under a window point, or -1.
canvas_tool_at :: proc(b: ^Pane_Box, point: [2]f64) -> int {
	if b.tools.height <= 0 {return -1}
	clip := tool_clip(b)
	if !ui.area_contains(clip, point.x, point.y) {return -1}
	for i in 0 ..< b.tools.count {
		cell := canvas_tool_cell(b, i)
		if cell.w > 0 && ui.area_contains(cell, point.x, point.y) {return i}
	}
	return -1
}

// Ends the route, whatever it is, and nothing else. Space and a label draft stay.
canvas_cancel :: proc(b: ^Pane_Box) {
	g := &b.gesture
	switch g.route {
	case .None:
		return
	case .Button:
	case .Canvas, .Pan, .Middle:
		if g.route == .Middle && b.ws.middle.key == b.ws.dec_keys[b.spec_index] {b.ws.middle = {}}
		if b.kind == .Draw {
			if b.draw_ready {_ = drawing_input.dispatch(&b.ctrl, drawing_input.Cancel{})}
		} else if g.route != .Middle || g.token != 0 {
			diagram_exit(b, g.token, .Middle if g.route == .Middle else di.Mouse_Button.Left)
		}
	}
	g^ = {}
}

// The only way to Undo and Redo, for keys and tools. A live drag ends first, also when
// the history is empty.
canvas_undo :: proc(b: ^Pane_Box, redo: bool) -> (changed: bool) {
	if b.gesture.route != .Button {canvas_cancel(b)}
	if b.kind == .Draw {
		result := drawing_input.dispatch(&b.ctrl, drawing_input.Toolbar{.Redo if redo else .Undo})
		if result.err != .None {
			fail(b.ws, .Component)
			return false
		}
		return .Changed in result.events
	}
	_, changed = graph.run(&b.graph, gtools.command_plan(.Redo if redo else .Undo, true))
	return changed
}

// Escape ends the gesture, a pressed tool, a label draft and an armed Space.
canvas_escape :: proc(b: ^Pane_Box) -> (changed: bool) {
	canvas_cancel(b) // also a pressed tool
	if b.kind == .Diagram {
		_, changed = graph.run(&b.graph, gtools.command_plan(.Escape, false))
	}
	space_disarm(b, false)
	return changed
}

// A tool acts on release over itself; disabled tools do nothing.
canvas_activate :: proc(b: ^Pane_Box, i: int) {
	if b.kind == .Draw {
		sketch_activate(b, DRAW_TOOLS[i])
	} else {
		diagram_activate(b, i)
	}
}

canvas_pointer :: proc(b: ^Pane_Box, ev: sw.Pointer_Event) -> sw.Reply {
	g := &b.gesture
	switch ev.phase {
	case .Down:
		if g.route != .None {canvas_cancel(b)}
		if i := canvas_tool_at(b, ev.window); i >= 0 {
			g^ = {route = .Button, pressed = i, revision = b.tools.revision}
			return {handled = true, damage = true, capture = .Acquire}
		}
	case .Move:
		if g.route == .None || g.route == .Button {return {handled = true}}
	case .Up:
		if g.route == .Button {
			held := g^
			g^ = {}
			if held.revision == b.tools.revision && canvas_tool_at(b, ev.window) == held.pressed {canvas_activate(b, held.pressed)}
			return {handled = true, damage = true, capture = .Release}
		}
		if g.route == .None {return {handled = true, capture = .Release}}
	}
	// A move to where the pointer already is changes nothing on screen.
	still := ev.phase == .Move && ev.window == g.last
	reply := sketch_pointer(b, ev) if b.kind == .Draw else diagram_pointer(b, ev)
	if g.route != .None {g.last = ev.window}
	if still {reply.damage = false}
	return reply
}

canvas_window_key :: proc(ev: sw.Key_Event) -> window.Key {
	mods: window.Modifiers
	if .Shift in ev.mods {mods += {.Shift}}
	if .Control in ev.mods {mods += {.Control}}
	if .Option in ev.mods {mods += {.Option}}
	if .Command in ev.mods {mods += {.Command}}
	return {kind = .Down, key_code = ev.code, modifiers = mods, is_repeat = ev.is_repeat}
}

// Damage covers a cancelled preview or a released tool highlight as well as a change the
// pane reports, because the cancel runs before the pane can notice it.
canvas_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	route := b.gesture.route
	reply := sketch_key(b, ev) if b.kind == .Draw else diagram_key(b, ev)
	if b.gesture.route != route {reply.damage = true}
	return reply
}

// Only a Diagram label draft takes text.
canvas_text :: proc(b: ^Pane_Box, text: string) -> sw.Reply {
	if b.kind != .Diagram || !graph.drafting(&b.graph) || !gtools.text_printable(text) {return {}}
	ok, changed := graph.run(&b.graph, {kind = .Text, text = text})
	canvas_settle(b)
	return {handled = ok, damage = changed}
}

// The Diagram controller ends a drag on its own for some keys and edits; the route
// follows. A pressed tool is not a controller drag and stays.
canvas_settle :: proc(b: ^Pane_Box) {
	if b.kind != .Diagram {return}
	if b.gesture.route == .Middle && b.gesture.token == 0 && graph.drafting(&b.graph) {return}
	if b.graph.ctrl.drag.kind == .None && b.gesture.route != .Button {
		if b.gesture.route == .Middle {middle_cancel(b)}
		b.gesture = {}
	}
}

canvas_tool_state :: proc(b: ^Pane_Box, i: int) -> (enabled, active: bool) {
	if b.kind == .Draw {
		st := dtools.ctl_state(sketch_facts(b), DRAW_TOOLS[i])
		return st.enabled, st.active
	}
	cat := graph.active_catalog(&b.graph)
	st := gtools.action_state(cat, graph.facts(&b.graph), canvas_diagram_action(cat, i, b.tools.count))
	return st.enabled, st.active
}

canvas_tools_paint :: proc(b: ^Pane_Box, c: ^sw.Canvas) -> bool {
	if b.tools.height <= 0 {return true}
	clip := tool_clip(b)
	if dec.rect_empty(clip) {return true}
	saved := c.clip
	defer c.clip = saved
	c.clip = to_sw_rect(clip)
	ok := sw.canvas_fill(c, to_sw_rect(b.tool_rect), CHROME_BG)
	g := b.gesture
	for i in 0 ..< b.tools.count {
		cell := canvas_tool_cell(b, i)
		if !(cell.w > 0) {continue}
		enabled, active := canvas_tool_state(b, i)
		bg := TOOL_BG
		if active {bg = TOOL_SELECTED}
		if g.route == .Button && g.pressed == i && g.revision == b.tools.revision {bg = TOOL_PRESSED}
		ok = sw.canvas_fill(c, to_sw_rect(cell), bg) && ok
		label, chip := canvas_tool_label(b, i)
		p, drawn := sw.canvas_label(c, label, to_sw_rect(cell), canvas_tool_spec(chip), TOOL_LABEL_SIZE, CHROME_TEXT if enabled else HINT_TEXT)
		if drawn && chip {
			rgba := dtools.swatch_rgba(dtools.ctl_swatch(DRAW_TOOLS[i]))
			ok = sw.canvas_fill(c, {p.icon.x, p.icon.y, p.icon.w, p.icon.h}, {rgba[0], rgba[1], rgba[2], 1}) && ok
		}
		ok = drawn && ok
	}
	return ok
}
