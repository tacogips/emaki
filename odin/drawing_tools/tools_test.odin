#+build darwin
#+test
package emaki_drawing_tools

import "core:testing"
import d "../drawing"
import g "../drawing_input"
import window "../../vendor/gekko/window"

@(test)
every_control_has_one_action :: proc(t: ^testing.T) {
	testing.expect_value(t, CTL_COUNT, 16)
	for c in Ctl {
		testing.expect(t, ctl_action(c) != nil)
		testing.expect(t, ctl_label(c) != "?" && ctl_cell_width(c) > 0)
	}
	testing.expect_value(t, ctl_action(.Arrow), Ctl_Action(g.Set_Tool{.Arrow}))
	testing.expect_value(t, ctl_action(.Redo), Ctl_Action(g.Toolbar{.Redo}))
}

@(test)
state_follows_facts :: proc(t: ^testing.T) {
	f := Facts{tool = .Rect, color = swatch_rgba(.Green), undo_depth = 1}
	testing.expect(t, ctl_state(f, .Rect).active && !ctl_state(f, .Pen).active)
	testing.expect(t, ctl_state(f, .Green).active && !ctl_state(f, .Cyan).active)
	testing.expect(t, ctl_state(f, .Undo).enabled && !ctl_state(f, .Redo).enabled)
	f.read_only = true
	testing.expect(t, !ctl_state(f, .Undo).enabled && ctl_state(f, .Zoom_Plus).enabled)
}

@(test)
swatches_by_hand :: proc(t: ^testing.T) {
	rgb :: proc(r, g, b: f32) -> d.Rgba {
		return {r / 255, g / 255, b / 255, 1}
	}
	testing.expect_value(t, swatch_rgba(.Cyan), rgb(136, 192, 208))
	testing.expect_value(t, swatch_rgba(.Green), rgb(163, 190, 140))
	testing.expect_value(t, swatch_rgba(.Red), rgb(191, 97, 106))
}

@(test)
keys_by_hand :: proc(t: ^testing.T) {
	down :: proc(code: u16, mods: window.Modifiers = {}, repeat := false) -> Key_Plan {
		return plan_key({kind = .Down, key_code = code, modifiers = mods, is_repeat = repeat})
	}
	testing.expect_value(t, down(window.KEY_Z, {.Command}), Key_Plan{.Undo, true})
	testing.expect_value(t, down(window.KEY_Z, {.Command, .Shift}), Key_Plan{.Redo, true})
	testing.expect_value(t, down(window.KEY_ESCAPE), Key_Plan{.Cancel, true})
	testing.expect_value(t, down(window.KEY_SPACE), Key_Plan{.Space_Down, true})
	testing.expect_value(t, down(window.KEY_SPACE, {}, true), Key_Plan{.None, true})
	testing.expect_value(t, down(window.KEY_SPACE, {.Shift}), Key_Plan{})
}
