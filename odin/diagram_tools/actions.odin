#+build darwin
package emaki_diagram_tools

// The toolbar of the diagram canvas as one ordered list, shared by the menu of the diagram
// window and the tool band of the workspace Diagram pane. Pure: the catalog supplies the
// shapes, the caller the facts.

import cat "../diagram_catalog"
import input "../diagram_input"

DEFAULT_SHAPE :: "flowchart/rect"

Action_Kind :: enum u8 {
	Select,
	Shape,
	Straight,
	Orthogonal,
	Flip_H,
	Flip_V,
	Undo,
	Redo,
	Zoom_Out,
	Zoom_In,
	Fit,
}

Action :: struct {
	kind:  Action_Kind,
	shape: int, // indexes the catalog, for .Shape only
}

Facts :: struct {
	tool:     input.Tool_Kind,
	shape:    string, // the inserted shape id, for .Insert
	can_undo: bool,
	can_redo: bool,
}

State :: struct {
	enabled: bool,
	active:  bool,
}

// The fixed actions plus one per catalog shape.
action_count :: proc(c: ^cat.Catalog) -> int {
	return len(Action_Kind) - 1 + len(cat.view(c).shapes)
}

// The i'th action in toolbar order: Select, the shapes in catalog order, then the rest.
action_at :: proc(c: ^cat.Catalog, i: int) -> Action {
	shapes := len(cat.view(c).shapes)
	if i <= 0 {
		return {.Select, 0}
	}
	if i <= shapes {
		return {.Shape, i - 1}
	}
	return {Action_Kind(int(Action_Kind.Straight) + i - shapes - 1), 0}
}

// The stable key of a fixed action; a shape action has none.
action_key :: proc(k: Action_Kind) -> string {
	switch k {
	case .Select:
		return "select"
	case .Shape:
	case .Straight:
		return "straight"
	case .Orthogonal:
		return "orthogonal"
	case .Flip_H:
		return "flip_h"
	case .Flip_V:
		return "flip_v"
	case .Undo:
		return "undo"
	case .Redo:
		return "redo"
	case .Zoom_Out:
		return "zoom_out"
	case .Zoom_In:
		return "zoom_in"
	case .Fit:
		return "fit"
	}
	return ""
}

// The display name, borrowed from the constants or from the catalog.
action_label :: proc(c: ^cat.Catalog, a: Action) -> string {
	switch a.kind {
	case .Select:
		return "Select"
	case .Shape:
		id := cat.view(c).shapes[a.shape].id
		if meta := cat.get_meta(c, id); meta != nil && meta.name != "" {
			return meta.name
		}
		return id
	case .Straight:
		return "Straight"
	case .Orthogonal:
		return "Orthogonal"
	case .Flip_H:
		return "Flip H"
	case .Flip_V:
		return "Flip V"
	case .Undo:
		return "Undo"
	case .Redo:
		return "Redo"
	case .Zoom_Out:
		return "−"
	case .Zoom_In:
		return "+"
	case .Fit:
		return "Fit"
	}
	return ""
}

action_plan :: proc(a: Action) -> Key_Plan {
	tool :: proc(kind: input.Tool_Kind) -> Key_Plan {
		return Key_Plan{kind = .Tool, tool = kind, mutating = kind != .Select, consume = true}
	}
	switch a.kind {
	case .Select:
		return tool(.Select)
	case .Shape:
		return tool(.Insert)
	case .Straight:
		return tool(.Connect_Straight)
	case .Orthogonal:
		return tool(.Connect_Orthogonal)
	case .Flip_H:
		return command_plan(.Flip_H, true)
	case .Flip_V:
		return command_plan(.Flip_V, true)
	case .Undo:
		return command_plan(.Undo, true)
	case .Redo:
		return command_plan(.Redo, true)
	case .Zoom_Out:
		return command_plan(.Zoom_Out, false)
	case .Zoom_In:
		return command_plan(.Zoom_In, false)
	case .Fit:
		return command_plan(.Fit, false)
	}
	return {}
}

action_state :: proc(c: ^cat.Catalog, f: Facts, a: Action) -> State {
	st := State{enabled = true}
	switch a.kind {
	case .Select:
		st.active = f.tool == .Select
	case .Shape:
		st.active = f.tool == .Insert && cat.view(c).shapes[a.shape].id == f.shape
	case .Straight:
		st.active = f.tool == .Connect_Straight
	case .Orthogonal:
		st.active = f.tool == .Connect_Orthogonal
	case .Undo:
		st.enabled = f.can_undo
	case .Redo:
		st.enabled = f.can_redo
	case .Flip_H, .Flip_V, .Zoom_Out, .Zoom_In, .Fit:
	}
	return st
}

default_shape :: proc(c: ^cat.Catalog) -> int {
	i, ok := cat.find_index(c, DEFAULT_SHAPE)
	return i if ok else 0
}

// The next or previous shape, wrapping at both ends.
cycle_shape :: proc(index, delta, count: int) -> int {
	if count <= 0 {
		return 0
	}
	return ((index + delta) % count + count) % count
}
