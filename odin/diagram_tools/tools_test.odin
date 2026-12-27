#+build darwin
#+test
package emaki_diagram_tools

import "core:testing"
import cat "../diagram_catalog"
import input "../diagram_input"
import window "../../vendor/gekko/window"

@(private = "file")
builtin :: proc(t: ^testing.T, out: ^cat.Load_Result) -> bool {
	return testing.expect(t, cat.load_builtin(out, context.allocator))
}

@(test)
actions_in_order :: proc(t: ^testing.T) {
	lib: cat.Load_Result
	defer cat.load_result_destroy(&lib)
	if !builtin(t, &lib) {return}
	c := &lib.catalog
	testing.expect_value(t, action_count(c), 21)
	label :: proc(c: ^cat.Catalog, i: int) -> string {return action_label(c, action_at(c, i))}
	// The catalog keeps the shapes sorted by id.
	testing.expect_value(t, label(c, 0), "Select")
	testing.expect_value(t, label(c, 1), "Arrow")
	testing.expect_value(t, label(c, 4), "Diamond")
	testing.expect_value(t, label(c, 9), "Rect")
	testing.expect_value(t, label(c, 12), "Straight")
	testing.expect_value(t, label(c, 20), "Fit")
}

@(test)
keys_by_hand :: proc(t: ^testing.T) {
	down :: proc(code: u16, mods: window.Modifiers = {}) -> Key_Plan {
		return plan_key({kind = .Down, key_code = code, modifiers = mods}, "", false, false)
	}
	testing.expect_value(t, down(window.KEY_Z, {.Command}).cmd, input.Command.Undo)
	testing.expect_value(t, down(window.KEY_Z, {.Command, .Shift}).cmd, input.Command.Redo)
	testing.expect_value(t, down(window.KEY_2).tool, input.Tool_Kind.Insert)
	testing.expect_value(t, down(window.KEY_H).cmd, input.Command.Flip_H)
	testing.expect_value(t, down(window.KEY_0).cmd, input.Command.Fit)
}

@(test)
drafting_swallows_chords :: proc(t: ^testing.T) {
	k := window.Key{kind = .Down, key_code = window.KEY_Z, modifiers = {.Command}}
	p := plan_key(k, "", true, false)
	testing.expect_value(t, p.kind, Plan_Kind.None)
	testing.expect(t, p.consume)
}

@(test)
cycle_wraps :: proc(t: ^testing.T) {
	testing.expect_value(t, cycle_shape(0, -1, 11), 10)
	testing.expect_value(t, cycle_shape(10, 1, 11), 0)
}
