#+test
#+build darwin
package terminal_view

import "core:testing"
import text "../../../vendor/gekko/text"
import term ".."
import "../../vim"

// Compare focused and blurred Metal frames. The current-row overlay also
// changes on focus, so measure it in a blank column of the very same row.
@(test)
caret_shape_matrix :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, 0, "TranscriptW\n") {return}
	defer rig_close(t, &g)
	term.session_insert_text(&g.s, " PromptW")
	for scale in ([2]f64{1, 2}) {
		_, ready := render(t, &g, LW, LH, scale)
		if !ready {return}
		for needle in ([]string{"TranscriptW", "PromptW"}) {
			for eol in ([2]bool{false, true}) {
				for mode in ([]vim.Mode{.Insert, .Normal, .Operator_Pending, .Visual}) {
					if mode == .Visual && eol {continue}
					term.session_set_focus(&g.s, true)
					term.session_key(&g.s, "escape", false)
					if mode == .Insert {term.session_key(&g.s, "i", false)}
					if mode == .Visual {term.session_key(&g.s, "v", false)}
					if mode == .Operator_Pending {term.session_key(&g.s, "d", false)}
					if !testing.expect_value(t, term.session_vim_snapshot(&g.s).mode, mode) {return}
					geo, found := locate(&g, needle)
					if !testing.expect(t, found) {return}
					head := geo.to if eol else geo.to-1
					term.session_select(&g.s, geo.to if mode == .Visual else head, head)
					selection := term.session_selection(&g.s)
					shot, ok := render(t, &g, LW, LH, scale)
					if !ok {return}
					geo, found = locate(&g, needle)
					if !testing.expect(t, found && geo.to == geo.e.from + uint(len(geo.e.src))) {return}
					pen, err := text.caret_at(&geo.e.line, int(head-geo.e.from))
					if !testing.expect(t, err == .None) {return}
					advance := geo.e.line.metrics.advance
					w := g.v.char_w if eol else advance-pen.x
					h := g.v.row_h - ROW_GAP
					x := geo.x0 + pen.x
					y := geo.top
					if mode == .Insert {w = 2}
					if mode == .Operator_Pending {y += h-2; h = 2}
					box := box_of(x, y, w, h, scale)
					term.session_set_focus(&g.s, false)
					blur, bok := render(t, &g, LW, LH, scale)
					if !bok {return}
					other, present := locate(&g, needle)
					if !testing.expect(t, present && geo.x0 == other.x0 && geo.top == other.top &&
						advance == other.e.line.metrics.advance && selection == term.session_selection(&g.s)) {return}
					is_block := mode == .Normal || mode == .Visual
					row := box_of(PAD, geo.top, LW-2*PAD, g.v.row_h-ROW_GAP, scale)
					if !testing.expect(t, row.t >= 0 && row.b <= shot.h && box.r+4 < row.r && box.l > row.l) {return}
					colored, escaped, stale, stems := 0, 0, 0, 0
					for py in row.t..<row.b {
						for px in row.l..<row.r {
							a, b := pixel(shot, px, py), pixel(blur, px, py)
							inside := box.l <= px && px < box.r && box.t <= py && py < box.b
							painted := near(a, BLOCK_CARET) if is_block else cyan(a)
							ghost := near(b, BLOCK_CARET) if is_block else cyan(b)
							if ghost {stale += 1}
							if painted {
								if inside {colored += 1} else {escaped += 1}
							}
							if inside && min(a[1], b[1]) > 120 {stems += 1}
						}
					}
					// The neighboring column is empty even when W is selected.
					mid := (box.t + box.b)/2
					// The insert bar can cut through W. Sample beyond both.
					neighbor := max(box.r, int((geo.x0+advance)*scale)+1) + 2
					if !testing.expect(t, neighbor < row.r-4) {return}
					testing.expect_value(t, pixel(shot, neighbor, mid), pixel(shot, row.r-4, mid))
					testing.expect_value(t, pixel(blur, neighbor, mid), pixel(blur, row.r-4, mid))
					testing.expectf(t, colored >= 3 && escaped == 0 && stale == 0,
						"%s %v eol=%t %vx box=%v colored=%d escaped=%d stale=%d",
						needle, mode, eol, scale, box, colored, escaped, stale)
					if is_block && !eol {testing.expect(t, stems > 0)}
				}
			}
		}
	}
}
