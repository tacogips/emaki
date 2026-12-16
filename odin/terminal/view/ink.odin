#+build darwin
package terminal_view

import text "../../../vendor/gekko/text"

// row_ink maps one resolved pen style to the Gekko ink of a run: RGB is copied, hidden
// ink has alpha 0 and no flags, visible ink has alpha 1 (input alpha is ignored), Bold
// and Oblique follow the visible bold and italic attributes. `omit` is true when the
// result equals the plain default (FG, no flags), so the run can be dropped.
row_ink :: proc(s: Pen_Style) -> (rgba: Rgba, flags: text.Emphasis_Flags, omit: bool) {
	rgba = s.ink
	if s.hidden {
		rgba.a = 0
	} else {
		rgba.a = 1
		if s.bold {
			flags += {.Bold}
		}
		if s.italic {
			flags += {.Oblique}
		}
	}
	omit = rgba == FG && flags == {}
	return
}
