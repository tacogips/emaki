#+build darwin
#+test
package rich_paint

// Line background, highlight and mark from one real rl.build, read back from Metal. The text
// is one row of ten letters and the samples lie above their ink. Paint order is line, highlight,
// mark. With opaque colors each region shows the topmost fill that covers it.

import "core:testing"
import dec "../decor"
import r "../rich"
import rl "../rich_layout"
import t_ "../typography"

@(test)
line_highlight_and_mark_paint_in_build_order :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	font, st := t_.named_font("Helvetica")
	if !testing.expect_value(tt, st, t_.Status.Ok) {return}
	LINE :: rl.Color{1, 0, 0, 1}
	HIGH :: rl.Color{0, 1, 0, 1}
	MARK :: rl.Color{0, 0, 1, 1}
	// Bytes 0..2 plain line, 2..5 highlight, 5..7 mark over highlight, 7..8 mark, 8..10 line.
	spans := [1]r.Rich_Span{{from = 2, to = 7, highlight = {true, HIGH}}}
	marks := [1]dec.Mark{{from = 5, to = 8, style = {background = MARK}}}
	formats := [1]dec.Resolved_Line_Format{{line = 0, style = {background = LINE}}}
	options := rl.Options {
		inputs     = rl.Inputs{viewport = {0, 0, 160, 40}, wrap_width = 160, wrap = true},
		font       = t_.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		foreground = rl.Color{0, 0, 0, 1},
		marks      = marks[:],
		formats    = formats[:],
	}
	body := "aaaaaaaaaa"
	if !testing.expect_value(tt, rl.build(&lay.plan, &lay.work, {text = body, spans = spans[:]}, options), rl.Error.None) {return}
	view := rl.view(&lay.plan)
	if !testing.expect_value(tt, len(view.rows), 1) {return}
	logical := [2]f64{160, 40}
	// The Helvetica "a" advances 1139/2048 em: 8.9 points at size 16, so byte n starts at 8.9 n.
	// y = 2 is above the x-height, clear of ink. y = 30 is below the only row.
	Sample :: struct {
		x, y: f64,
		want: rl.Color,
		what: string,
	}
	BACK :: rl.Color{0.9, 0.85, 0.7, 1}
	samples := [?]Sample {
		{9, 2, LINE, "line background before the highlight"},
		{30, 2, HIGH, "highlight over the line background"},
		{53, 2, MARK, "mark over the highlight"},
		{66, 2, MARK, "mark over the line background"},
		{80, 2, LINE, "line background after the mark"},
		{150, 2, LINE, "line background past the text"},
		{30, 30, BACK, "below the row"},
	}
	for scale in SCALES {
		params := default_params(view, logical)
		params.cursor = {}
		img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
		if !ok {return}
		for s in samples {
			got := pixel(img, int(s.x * scale), int(s.y * scale))
			for k in 0 ..< 3 {
				want := int(s.want[k] * 255 + 0.5)
				testing.expectf(tt, abs(got[k] - want) <= 1, "%s at %vx: channel %d is %d, want %d", s.what, scale, k, got[k], want)
			}
		}
	}
}
