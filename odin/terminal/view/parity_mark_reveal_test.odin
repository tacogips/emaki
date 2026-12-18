#+test
#+build darwin
package terminal_view

import "core:fmt"
import "core:strings"
import "core:testing"
import "../../document"
import term ".."
import "../../../vendor/gekko/ime"

// A preedit changes no core revision; it must still reveal the prompt row.
@(test)
parity_mark_reveals_scrolled_prompt :: proc(t: ^testing.T) {
 s: term.Session
 v: View
 if !testing.expect(t, term.session_init(&s, term.Config{cwd = "/", home = "/", generation = 1}) == .None) {return}
 defer term.session_destroy(&s)
 if !testing.expect(t, view_init(&v, &s)) {return}
 defer view_destroy(&v)
 term.session_set_focus(&s, true)
 if !testing.expect(t, view_proj_start(&v)) {return}
 v.have_metrics = true
 v.m.width = 200
 v.m.height = HEADER_H + 2 * PAD + 16
 v.row_h = 16
 v.font_ok = true
 v.scroll_y = 0
 v.reveal_x = false
 rev := term.session_revision(&s)
 selection := term.session_selection(&s)
 before := string(term.session_text(&s))
 proj_changed(&v, .Mark, {}, ime.View{text = "日", sel_lo = 3, sel_hi = 3, has_mark = true, mark_lo = 0, mark_hi = 3})
 testing.expect(t, v.proj.has_mark && v.proj.composing)
 testing.expect_value(t, v.scroll_y, f64(32))
 testing.expect_value(t, v.first, 2)
 testing.expect_value(t, v.end, 3)
 testing.expect(t, v.reveal_x)
 testing.expect_value(t, term.session_revision(&s), rev)
 testing.expect_value(t, term.session_selection(&s), selection)
 testing.expect_value(t, term.session_input(&s), "")
 testing.expect_value(t, string(v.proj.live[:]), "日")
 testing.expect_value(t, v.proj.live_sel, [2]int{3, 3})
 testing.expect_value(t, v.proj.mark_hi, 3)
 testing.expect_value(t, term.session_owner(&s), term.Owner.Composing)
 // A second mark must reveal again even though the core token is unchanged.
 v.scroll_y = 0
 v.reveal_x = false
 proj_changed(&v, .Mark, {}, ime.View{text = "日😀", sel_lo = 7, sel_hi = 7, has_mark = true, mark_lo = 3, mark_hi = 7})
 testing.expect_value(t, string(v.proj.live[:]), "日😀")
 testing.expect_value(t, v.proj.live_sel, [2]int{7, 7})
 testing.expect_value(t, v.proj.mark_lo, 3)
 testing.expect_value(t, v.proj.mark_hi, 7)
 testing.expect_value(t, v.scroll_y, f64(32))
 testing.expect(t, v.reveal_x && !v.proj.dirty && !v.proj.pending_cancel)
 testing.expect_value(t, string(term.session_text(&s)), before)
 testing.expect_value(t, term.session_revision(&s), rev)
 testing.expect_value(t, term.session_selection(&s), selection)
}

// Rendered mark reveal: a mark made while the prompt is scrolled out of the
// viewport brings the prompt row back on the next real frame, paints the
// preedit underline there, and leaves the core untouched.
check_mark_reveal_rendered :: proc(t: ^testing.T, scale: f64) {
	g: Rig
	if !rig_open(t, &g, 120) {return}
	defer rig_close(t, &g)
	if _, ok := render(t, &g, LW, LH, scale); !ok {return}
	if !testing.expect(t, view_proj_start(&g.v)) {return}
	g.v.scroll_y = 0
	g.v.scroll_x = 0
	p := view_ime_session(&g.v)
	if !testing.expect(t, ime.mark_text(p, "日本語", ime.Range{3, 0}, ime.MISSING) == .None) {return}
	testing.expect(t, g.v.proj.composing && g.v.reveal_x)
	rev := term.session_revision(&g.s)
	img, ok := render(t, &g, LW, LH, scale)
	if !testing.expect(t, ok) {return}
	prompt_row := document.document_line_at_offset(term.session_document(&g.s), term.session_prompt_start(&g.s))
	testing.expectf(t, prompt_row >= g.v.first && prompt_row < g.v.end, "prompt row %d visible in [%d,%d) scale=%v", prompt_row, g.v.first, g.v.end, scale)
	c, _ := view_content(&g.v)
	top := c.y + f64(prompt_row) * g.v.row_h - g.v.scroll_y
	// Full row height: the underline quad sits at baseline+2 near the row
	// bottom, so excluding ROW_GAP clips it again at 1x.
	row_box := box_of(c.x, top, c.w, g.v.row_h, scale)
	testing.expectf(t, count(img, row_box, yellow) > 4, "preedit underline painted scale=%v box=%v", scale, row_box)
	testing.expect_value(t, outside_content(img, scale), 0)
	testing.expect_value(t, term.session_revision(&g.s), rev)
	testing.expect_value(t, term.session_input(&g.s), "ls")
}

@(test)
parity_mark_reveal_rendered_1x :: proc(t: ^testing.T) { check_mark_reveal_rendered(t, 1) }

@(test)
parity_mark_reveal_rendered_2x :: proc(t: ^testing.T) { check_mark_reveal_rendered(t, 2) }

// Horizontal reveal during encode invalidates a live Hop capture: the frame
// that reveals is rejected, Hop ends, and the next frame encodes cleanly
// with no badges.
check_mark_reveal_hop_invalidation :: proc(t: ^testing.T, scale: f64) {
	g: Rig
	if !rig_open(t, &g, 40) {return}
	defer rig_close(t, &g)
	long := strings.repeat("word ", 60, context.temp_allocator)
	term.session_insert_text(&g.s, long)
	if _, ok := render(t, &g, LW, LH, scale); !ok {return}
	term.session_key(&g.s, "escape", false)
	if _, ok := render(t, &g, LW, LH, scale); !ok {return}
	// Start Hop while scrolled at 0 with the caret far off-screen right, so
	// the snapshot records scroll_x == 0. Nothing moves scroll_x by hand
	// afterwards: reveal_x itself must move it during the next encode,
	// which is what invalidates the snapshot.
	g.v.scroll_x = 0
	g.v.reveal_x = false
	head := term.session_selection(&g.s).head
	he, _, _, hcx, hok := caret_geo(&g, head)
	c0, cok := view_content(&g.v)
	if testing.expect(t, hok && cok && he != nil) {
		testing.expectf(t, hcx + g.v.char_w > g.v.scroll_x + c0.w, "caret off-screen right cx=%v char_w=%v scroll_x=%v view_w=%v", hcx, g.v.char_w, g.v.scroll_x, c0.w)
	}
	testing.expect_value(t, view_hop_start(&g.v, .Word), Hop_Outcome.Started)
	testing.expect_value(t, g.v.hop_scroll[0], 0.0)
	if _, ok := render(t, &g, LW, LH, scale); !ok {return}
	testing.expect(t, g.v.hop_active)
	testing.expect_value(t, term.session_owner(&g.s), term.Owner.Hop)
	// The snapshot is still live and scroll_x unmoved entering the revealing
	// frame; only reveal_x (set just below) can invalidate it.
	testing.expect(t, hop_snapshot_live(&g.v), "Hop snapshot live before reveal")
	testing.expect_value(t, g.v.scroll_x, 0.0)
	he2, _, _, hcx2, hok2 := caret_geo(&g, head)
	testing.expect(t, hok2 && he2 == he && hcx2 == hcx, "same caret geometry before reveal")
	before_scroll := g.v.scroll_x
	g.v.reveal_x = true
	testing.expect(t, !encode_unsubmitted(t, &g), "revealing frame rejects stale Hop")
	testing.expect(t, !g.v.hop_active, "Hop cancelled by horizontal reveal")
	testing.expect(t, term.session_owner(&g.s) != term.Owner.Hop)
	testing.expectf(t, g.v.scroll_x > before_scroll, "reveal_x moved scroll_x %v -> %v", before_scroll, g.v.scroll_x)
	testing.expectf(t, hcx >= g.v.scroll_x && hcx + g.v.char_w <= g.v.scroll_x + c0.w + 0.01, "caret revealed inside view cx=%v char_w=%v scroll_x=%v view_w=%v", hcx, g.v.char_w, g.v.scroll_x, c0.w)
	fmt.printf("hop_reveal scale=%v scroll_x=%v->%v cx=%v char_w=%v view_w=%v\n", scale, before_scroll, g.v.scroll_x, hcx, g.v.char_w, c0.w)
	img, ok := render(t, &g, LW, LH, scale)
	if testing.expect(t, ok) {
		c, _ := content_rect(LW, LH)
		testing.expect_value(t, count(img, box_of(c.x, c.y, c.w, c.h, scale), yellow), 0)
		testing.expect(t, g.v.scroll_x > 0, "caret column revealed after Hop ended")
	}
}

@(test)
parity_hop_invalidated_by_horizontal_reveal_1x :: proc(t: ^testing.T) { check_mark_reveal_hop_invalidation(t, 1) }

@(test)
parity_hop_invalidated_by_horizontal_reveal_2x :: proc(t: ^testing.T) { check_mark_reveal_hop_invalidation(t, 2) }
