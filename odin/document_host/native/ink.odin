#+build darwin
package document_host_native

import rl "../../rich_layout"

// Straight RGBA in [0, 1]. Zero caret alpha hides the caret.
Ink :: struct {text, background, selection, caret, divider, action_fill, action_text: rl.Color}

DEFAULT_INK :: Ink{
	text = {0, 0, 0, 1},
	background = {0.97, 0.97, 0.96, 1},
	selection = rl.DEFAULT_SELECTION,
	caret = {0, 0, 0, 1},
	divider = {0.65, 0.65, 0.65, 1},
	action_fill = {0.88, 0.88, 0.87, 1},
	action_text = {0, 0, 0, 1},
}

@(private)
ink_valid :: proc(i: Ink) -> bool {
	for color in ([7]rl.Color{i.text, i.background, i.selection, i.caret, i.divider, i.action_fill, i.action_text}) {
		for channel in color {
			if !(channel >= 0 && channel <= 1) {return false}
		}
	}
	return true
}

@(private)
surface_ink :: proc(s: ^Surface) -> Ink {
	return s.ink if s.has_ink else DEFAULT_INK
}

surface_set_ink :: proc(s: ^Surface, ink: Ink) -> Error {
	if s == nil || !s.ready || !ink_valid(ink) {return .Bad_Input}
	if s.has_ink && s.ink == ink {return .None}
	s.ink, s.has_ink = ink, true
	s.warm_valid, s.has_stamp, s.prepared = false, false, false
	return .None
}
