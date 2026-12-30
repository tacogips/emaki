#+build darwin
// The controls of the drawing toolbar, shared by the drawing window and the
// workspace Draw pane: identity, label, action, state and names. No window, no
// layout and no paint.
package emaki_drawing_tools

import d "../drawing"
import g "../drawing_input"

Ctl :: enum u8 {
	Select,
	Pen,
	Rect,
	Ellipse,
	Line,
	Arrow,
	Cyan,
	Green,
	Red,
	Width_Minus,
	Width_Plus,
	Zoom_Minus,
	Zoom_Plus,
	Undo,
	Redo,
	Save,
}

CTL_COUNT :: len(Ctl)

ctl_label :: proc(c: Ctl) -> string {
	switch c {
	case .Select:
		return "Select"
	case .Pen:
		return "Pen"
	case .Rect:
		return "Rect"
	case .Ellipse:
		return "Ellipse"
	case .Line:
		return "Line"
	case .Arrow:
		return "Arrow"
	case .Cyan:
		return "Cyan"
	case .Green:
		return "Green"
	case .Red:
		return "Red"
	case .Width_Minus:
		return "Width -"
	case .Width_Plus:
		return "Width +"
	case .Zoom_Minus:
		return "Zoom -"
	case .Zoom_Plus:
		return "Zoom +"
	case .Undo:
		return "Undo"
	case .Redo:
		return "Redo"
	case .Save:
		return "Save"
	}
	return "?"
}

ctl_cell_width :: proc(c: Ctl) -> f64 {
	switch c {
	case .Select, .Pen, .Rect, .Ellipse, .Line, .Arrow:
		return 56
	case .Cyan, .Green, .Red:
		return 74
	case .Width_Minus, .Width_Plus, .Zoom_Minus, .Zoom_Plus:
		return 68
	case .Undo, .Redo, .Save:
		return 54
	}
	return 0
}

// What a control does, independent of how it is reached.
Ctl_Action :: union {
	g.Set_Tool,
	g.Set_Color,
	g.Toolbar,
	Save_Request,
}

Save_Request :: struct {}

ctl_action :: proc(c: Ctl) -> Ctl_Action {
	switch c {
	case .Select:
		return g.Set_Tool{.Select}
	case .Pen:
		return g.Set_Tool{.Pen}
	case .Rect:
		return g.Set_Tool{.Rect}
	case .Ellipse:
		return g.Set_Tool{.Ellipse}
	case .Line:
		return g.Set_Tool{.Line}
	case .Arrow:
		return g.Set_Tool{.Arrow}
	case .Cyan:
		return g.Set_Color{.Cyan}
	case .Green:
		return g.Set_Color{.Green}
	case .Red:
		return g.Set_Color{.Red}
	case .Width_Minus:
		return g.Toolbar{.Thin}
	case .Width_Plus:
		return g.Toolbar{.Thick}
	case .Zoom_Minus:
		return g.Toolbar{.Zoom_Out}
	case .Zoom_Plus:
		return g.Toolbar{.Zoom_In}
	case .Undo:
		return g.Toolbar{.Undo}
	case .Redo:
		return g.Toolbar{.Redo}
	case .Save:
		return Save_Request{}
	}
	return nil
}

// Whether a control mutates the document or its editing state (blocked in read-only).
ctl_mutating :: proc "contextless" (c: Ctl) -> bool {
	switch c {
	case .Zoom_Minus, .Zoom_Plus:
		return false
	case .Select, .Pen, .Rect, .Ellipse, .Line, .Arrow, .Cyan, .Green, .Red, .Width_Minus, .Width_Plus, .Undo, .Redo, .Save:
		return true
	}
	return true
}

// Facts the toolbar shows. Read from the live document and the host, copied per use.
Facts :: struct {
	tool:        d.Draw_Tool,
	color:       d.Rgba,
	width:       f32,
	zoom:        f32,
	undo_depth:  int,
	redo_depth:  int,
	read_only:   bool,
	demo:        bool,
	dirty:       bool,
	save_ok:     bool, // save authority and not busy
	captured:    bool,
}

Ctl_State :: struct {
	enabled: bool,
	active:  bool,
}

// The controller's swatch colors, computed the same way (run-time f32 division of the byte
// channels) so an active swatch compares bit-exactly with the document's active color.
swatch_rgba :: proc "contextless" (s: g.Swatch) -> d.Rgba {
	ch :: proc "contextless" (v: u8) -> f32 {
		return f32(v) / 255
	}
	switch s {
	case .Cyan:
		return d.Rgba{ch(136), ch(192), ch(208), ch(255)}
	case .Green:
		return d.Rgba{ch(163), ch(190), ch(140), ch(255)}
	case .Red:
		return d.Rgba{ch(191), ch(97), ch(106), ch(255)}
	}
	return {}
}

ctl_swatch :: proc "contextless" (c: Ctl) -> g.Swatch {
	switch c {
	case .Green:
		return .Green
	case .Red:
		return .Red
	case .Select, .Pen, .Rect, .Ellipse, .Line, .Arrow, .Cyan, .Width_Minus, .Width_Plus, .Zoom_Minus, .Zoom_Plus, .Undo, .Redo, .Save:
	}
	return .Cyan
}

swatch_matches :: proc "contextless" (color: d.Rgba, s: g.Swatch) -> bool {
	c := swatch_rgba(s)
	return color[0] == c[0] && color[1] == c[1] && color[2] == c[2]
}

ctl_state :: proc "contextless" (f: Facts, c: Ctl) -> Ctl_State {
	st := Ctl_State {
		enabled = true,
	}
	switch c {
	case .Select:
		st.active = f.tool == .Select
	case .Pen:
		st.active = f.tool == .Pen
	case .Rect:
		st.active = f.tool == .Rect
	case .Ellipse:
		st.active = f.tool == .Ellipse
	case .Line:
		st.active = f.tool == .Line
	case .Arrow:
		st.active = f.tool == .Arrow
	case .Cyan:
		st.active = swatch_matches(f.color, .Cyan)
	case .Green:
		st.active = swatch_matches(f.color, .Green)
	case .Red:
		st.active = swatch_matches(f.color, .Red)
	case .Width_Minus, .Width_Plus, .Zoom_Minus, .Zoom_Plus:
	case .Undo:
		st.enabled = f.undo_depth > 0
	case .Redo:
		st.enabled = f.redo_depth > 0
	case .Save:
		st.enabled = f.save_ok && f.dirty
	}
	if f.read_only && ctl_mutating(c) {
		st.enabled = false
	}
	return st
}

tool_name :: proc(t: d.Draw_Tool) -> string {
	switch t {
	case .Select:
		return "Select"
	case .Pen:
		return "Pen"
	case .Rect:
		return "Rect"
	case .Ellipse:
		return "Ellipse"
	case .Line:
		return "Line"
	case .Arrow:
		return "Arrow"
	}
	return "?"
}

color_name :: proc(f: Facts) -> string {
	switch {
	case swatch_matches(f.color, .Cyan):
		return "Cyan"
	case swatch_matches(f.color, .Green):
		return "Green"
	case swatch_matches(f.color, .Red):
		return "Red"
	}
	return "Custom"
}
