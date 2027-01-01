#+build darwin
#+test
package rich_layout

// The caret stop before a zero-width replaced control sits at the right edge of
// the preceding content. Expected x values come from a separate gekko text line
// of that content, never from a rich_layout query. A literal U+200B has the
// same zero width and follows the same rule.

import "core:testing"
import r "../rich"
import gt "../../vendor/gekko/text"

@(private = "file")
Control_Case :: struct {
	text:     string,
	offset:   uint,
	// Content before the stop on its row, without controls, and its glyph count.
	before:   string,
	glyphs:   f32,
}

@(private = "file")
control_width :: proc(tt: ^testing.T, text: string) -> f32 {
	if len(text) == 0 {
		return 0
	}
	line: gt.Line
	if !testing.expect_value(tt, gt.line_init(&line, text, "", 16), gt.Error.None) {
		return -1
	}
	defer gt.line_destroy(&line)
	caret, err := gt.caret_at(&line, len(text))
	testing.expect_value(tt, err, gt.Error.None)
	return f32(caret.x)
}

@(private = "file")
control_close :: proc(a, b: f32) -> bool {
	return abs(a - b) < 0.05
}

@(private = "file")
control_expect_x :: proc(tt: ^testing.T, v: View, offset: uint, want: f32, label: string, loc := #caller_location) {
	for row in v.rows {
		for position in row.positions {
			if position.offset == offset && !position.secondary {
				testing.expectf(tt, control_close(position.x, want), "%q offset %d: x %v, want %v", label, offset, position.x, want, loc = loc)
				return
			}
		}
	}
	testing.expectf(tt, false, "%q: no position at offset %d", label, offset, loc = loc)
}

@(test)
stops_before_replaced_controls_keep_the_preceding_edge :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)

	cases := []Control_Case {
		{"a\r", 0, "", 0},
		{"a\r", 1, "a", 1},
		{"ab\rcd", 2, "ab", 2},
		{"a\r\nb", 1, "a", 1},
		{"a\r\nb", 3, "", 0},
		{"\r", 0, "", 0},
		{"a\r\r", 1, "a", 1},
		{"a\r\r", 2, "a", 1},
		{"a\u200B", 1, "a", 1},
	}
	for tracking in ([]f32{0, 3}) {
		options := test_options(300)
		options.font.tracking = tracking
		for c in cases {
			if !build_text(tt, &p, &w, c.text, options) {
				return
			}
			control_expect_x(tt, view(&p), c.offset, control_width(tt, c.before) + tracking * c.glyphs, c.text)
		}

		// Selection and right alignment use the same edge.
		a_width := control_width(tt, "a") + tracking
		selected := Content{text = "a\r", selection = {anchor = 0, head = 1}}
		if !testing.expect_value(tt, build(&p, &w, selected, options), Error.None) {
			return
		}
		rows := view(&p).rows
		if !testing.expect(tt, len(rows) == 1 && len(rows[0].selection_local) == 1) {
			return
		}
		testing.expect(tt, control_close(rows[0].selection_local[0].w, a_width))
		blocks := []r.Block_Entry{{0, r.Block_Layout{align = .Right}}}
		if !testing.expect_value(tt, build(&p, &w, Content{text = "a\r", blocks = blocks}, options), Error.None) {
			return
		}
		testing.expect(tt, control_close(view(&p).rows[0].origin_x, 300 - a_width))
		control_expect_x(tt, view(&p), 1, 300, "right aligned")
	}

	// Cold, warm and rewrapped cached builds agree with the uncached workspace.
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	a_width := control_width(tt, "a")
	for width in ([]i32{300, 300, 200}) {
		if !frame(tt, &rig, Content{text = "a\r"}, test_options(width), "control stop") {
			return
		}
		control_expect_x(tt, view(&rig.cached_plan), 0, 0, "cached")
		control_expect_x(tt, view(&rig.cached_plan), 1, a_width, "cached")
	}
}
