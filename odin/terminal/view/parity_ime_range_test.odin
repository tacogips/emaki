#+test
#+build darwin
package terminal_view

import "core:testing"
import "core:math"
import term ".."
import "../../../vendor/gekko/ime"

@(test)
parity_ime_geometry_checks_prompt_row :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	if !testing.expect(t, view_proj_start(&g.v)) {return}
	_, rendered := render(t, &g, LW, LH, 1)
	if !testing.expect(t, rendered) {return}
	iv := ime.View{text = term.session_input(&g.s)}
	r, _, ok := proj_caret(&g.v, iv, 0, 0)
	if !testing.expect(t, ok) {return}
	pos, hit := proj_hit(&g.v, iv, ime.Point{r.x, r.y})
	testing.expect(t, hit)
	testing.expect_value(t, pos, 0)
	_, hit = proj_hit(&g.v, iv, ime.Point{r.x, r.y + r.h})
	testing.expect(t, !hit)
	_, hit = proj_hit(&g.v, iv, ime.Point{r.x, 0})
	testing.expect(t, !hit)
	_, hit = proj_hit(&g.v, ime.View{text = "wrong"}, ime.Point{r.x, r.y})
	testing.expect(t, !hit)
	g.v.scroll_x = math.inf_f64(1)
	_, hit = proj_hit(&g.v, iv, ime.Point{r.x, r.y})
	testing.expect(t, !hit)
}

@(test)
parity_ime_ranges_are_scalar_aligned :: proc(t: ^testing.T) {
	s := "a😀b"
	testing.expect(t, proj_range_valid(s, 1, 5))
	testing.expect(t, proj_range_valid(s, 6, 6))
	testing.expect(t, !proj_range_valid(s, -1, 1))
	testing.expect(t, !proj_range_valid(s, 2, 5))
	testing.expect(t, !proj_range_valid(s, 1, 4))
	testing.expect(t, !proj_range_valid(s, 5, 7))
	testing.expect(t, !proj_range_valid(s, 5, 1))
}

// Malformed callback views must never publish preedit or edit the core.
@(test)
parity_ime_callback_rejects_invalid_views :: proc(t: ^testing.T) {
 cases := [11]ime.View{
  {text = "a😀b", sel_lo = 2, sel_hi = 5, has_mark = true, mark_lo = 1, mark_hi = 5},
  {text = "a😀b", sel_lo = 1, sel_hi = 5, has_mark = true, mark_lo = 1, mark_hi = 4},
  {text = "a😀b", sel_lo = 1, sel_hi = 4},
  {text = "\xff", sel_lo = 0, sel_hi = 1},
  {text = "a\rb", sel_lo = 1, sel_hi = 1, has_mark = true, mark_lo = 0, mark_hi = 1},
  {text = "a\nb", sel_lo = 1, sel_hi = 1, has_mark = true, mark_lo = 0, mark_hi = 1},
  {text = "a\x00b", sel_lo = 1, sel_hi = 1, has_mark = true, mark_lo = 0, mark_hi = 1},
  {text = "\xff", sel_lo = 0, sel_hi = 1, has_mark = true, mark_lo = 0, mark_hi = 1},
  {text = "a\rb", sel_lo = 1, sel_hi = 1},
  {text = "a\nb", sel_lo = 1, sel_hi = 1},
  {text = "a\x00b", sel_lo = 1, sel_hi = 1},
 }
 for candidate in cases {
  s: term.Session
  v: View
  if !testing.expect(t, term.session_init(&s, term.Config{cwd = "/", home = "/", generation = 1}) == .None) {return}
  if !testing.expect(t, view_init(&v, &s)) {term.session_destroy(&s); return}
  term.session_set_focus(&s, true)
  term.session_insert_text(&s, "abc")
  if !testing.expect(t, view_proj_start(&v)) {view_destroy(&v); term.session_destroy(&s); return}
  rev := term.session_revision(&s)
  selection := term.session_selection(&s)
  kind := ime.Change_Kind.Commit
  if candidate.has_mark {kind = .Mark}
  proj_changed(&v, kind, {}, candidate)
  testing.expect(t, v.proj.pending_cancel && v.proj.dirty)
  testing.expect(t, !v.proj.has_mark && !v.proj.composing && len(v.proj.live) == 0)
  testing.expect_value(t, term.session_input(&s), "abc")
  testing.expect_value(t, term.session_revision(&s), rev)
  testing.expect_value(t, term.session_selection(&s), selection)
  testing.expect_value(t, term.session_owner(&s), term.Owner.Ordinary)
  view_destroy(&v)
  term.session_destroy(&s)
 }
}

// A malformed update during a real marked session must preserve the core and
// the previous preedit until deferred cancellation, then allow a fresh mark.
@(test)
parity_ime_invalid_active_mark_recovers :: proc(t: ^testing.T) {
 s: term.Session
 v: View
 if !testing.expect(t, term.session_init(&s, term.Config{cwd = "/", home = "/", generation = 1}) == .None) {return}
 defer term.session_destroy(&s)
 if !testing.expect(t, view_init(&v, &s)) {return}
 defer view_destroy(&v)
 term.session_set_focus(&s, true)
 term.session_insert_text(&s, "abc")
 if !testing.expect(t, view_proj_start(&v)) {return}
 p := view_ime_session(&v)
 if !testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) == .None) {return}
 rev := term.session_revision(&s)
 selection := term.session_selection(&s)
 before := string(v.proj.live[:])
 if !testing.expect_value(t, before, "abc日") {return}
 proj_changed(&v, .Mark, {}, ime.View{text = "a😀", sel_lo = 2, sel_hi = 2, has_mark = true, mark_lo = 1, mark_hi = 5})
 testing.expect(t, v.proj.pending_cancel && v.proj.dirty && v.proj.composing && v.proj.has_mark)
 testing.expect_value(t, string(v.proj.live[:]), "abc日")
 testing.expect_value(t, term.session_input(&s), "abc")
 testing.expect_value(t, term.session_revision(&s), rev)
 testing.expect_value(t, term.session_selection(&s), selection)
 testing.expect_value(t, term.session_owner(&s), term.Owner.Composing)
 view_proj_flush(&v)
 testing.expect(t, !v.proj.pending_cancel && !v.proj.composing && !v.proj.has_mark)
 testing.expect_value(t, term.session_owner(&s), term.Owner.Ordinary)
 testing.expect_value(t, term.session_input(&s), "abc")
 testing.expect(t, view_text_permitted(&v))
 testing.expect(t, ime.mark_text(p, "語", ime.Range{1, 0}, ime.MISSING) == .None)
 testing.expect(t, v.proj.composing && v.proj.has_mark)
 testing.expect_value(t, term.session_revision(&s), rev)
}
