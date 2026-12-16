#+test
#+build darwin
package terminal_view

import "core:testing"
import "core:math"
import term ".."
import "../../../vendor/gekko/ime"
import window "../../../vendor/gekko/window"

@(test)
parity_button_visibility_and_style :: proc(t: ^testing.T) {
 testing.expect(t, !button_visible(2 * PAD + BUTTON_W - 1))
 testing.expect(t, button_visible(2 * PAD + BUTTON_W))
 testing.expect(t, !button_visible(math.nan_f64()))
 ink, bg, _, _ := slot_style(.Button)
 testing.expect_value(t, ink, HOP_FG)
 testing.expect_value(t, bg, HOP_BG)
}

// A button-shaped region must only respond once the header can contain it.
@(test)
parity_pointer_button_width_boundary :: proc(t: ^testing.T) {
 s: term.Session
 v: View
 if !testing.expect(t, term.session_init(&s, term.Config{cwd = "/", home = "/", generation = 1}) == .None) {return}
 defer term.session_destroy(&s)
 if !testing.expect(t, view_init(&v, &s)) {return}
 defer view_destroy(&v)
 v.have_metrics = true
 v.m.height = 300
 widths := [2]f64{2 * PAD + BUTTON_W - 1, 2 * PAD + BUTTON_W}
 for width in widths {
  v.m.width = width
  x, y, w, h := button_rect(width)
  r := view_pointer(&v, window.Pointer{kind = .Down, x = x + w/2, y = y + h/2})
  testing.expect_value(t, r.button, width >= 2 * PAD + BUTTON_W)
 }
 invalid_widths := [4]f64{0, -1, math.inf_f64(1), math.inf_f64(-1)}
 for width in invalid_widths {
  testing.expect(t, !button_visible(width))
  v.m.width = width
  r := view_pointer(&v, window.Pointer{kind = .Down, x = 20, y = 20})
  testing.expect(t, !r.button && !v.drag)
 }
}

// Header clicks must not select, and composition owns even the Hop button.
@(test)
parity_pointer_respects_content_and_composition :: proc(t: ^testing.T) {
 s: term.Session
 v: View
 if !testing.expect(t, term.session_init(&s, term.Config{cwd = "/", home = "/", generation = 1}) == .None) {return}
 defer term.session_destroy(&s)
 if !testing.expect(t, view_init(&v, &s)) {return}
 defer view_destroy(&v)
 if !testing.expect(t, view_measure(&v)) {return}
 if !testing.expect(t, view_resize(&v, {width = 400, height = 300, scale = 1})) {return}
 term.session_set_focus(&s, true)
 term.session_insert_text(&s, "abc")
 c, cok := view_content(&v)
 if !testing.expect(t, cok) {return}
 _, hit := view_hit(&v, c.x + 1, c.y + 1)
 if !testing.expect(t, hit, "content hit must succeed before boundary checks") {return}
 before := term.session_selection(&s)
 rev := term.session_revision(&s)
 points := [3][2]f64{{1, 1}, {1, 100}, {200, 1}}
 for point in points {
  r := view_pointer(&v, window.Pointer{kind = .Down, x = point[0], y = point[1]})
  testing.expect(t, !r.handled && !r.button && !v.drag)
  testing.expect_value(t, term.session_selection(&s), before)
  testing.expect_value(t, term.session_revision(&s), rev)
 }
 bx, by, bw, bh := button_rect(v.m.width)
 r := view_pointer(&v, window.Pointer{kind = .Down, x = bx + bw/2, y = by + bh/2})
 testing.expect(t, r.handled && r.button)
 if !testing.expect(t, view_proj_start(&v)) {return}
 p := view_ime_session(&v)
 if !testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) == .None) {return}
 testing.expect_value(t, term.session_owner(&s), term.Owner.Composing)
 r = view_pointer(&v, window.Pointer{kind = .Down, x = bx + bw/2, y = by + bh/2})
 testing.expect(t, r.handled && !r.button && !v.drag)
 testing.expect_value(t, term.session_selection(&s), before)
 testing.expect_value(t, term.session_revision(&s), rev)
}

@(test)
parity_pointer_rejects_invalid_and_pending :: proc(t: ^testing.T) {
 s: term.Session
 v: View
 if !testing.expect(t, term.session_init(&s, term.Config{cwd = "/", home = "/", generation = 1}) == .None) {return}
 defer term.session_destroy(&s)
 if !testing.expect(t, view_init(&v, &s)) {return}
 defer view_destroy(&v)
 if !testing.expect(t, view_measure(&v)) {return}
 if !testing.expect(t, view_resize(&v, {width = 400, height = 300, scale = 1})) {return}
 term.session_set_focus(&s, true)
 term.session_insert_text(&s, "abcdef")
 c, cok := view_content(&v)
 if !testing.expect(t, cok) {return}
 _, hit := view_hit(&v, c.x + 1, c.y + 1)
 if !testing.expect(t, hit, "content hit must succeed before drag checks") {return}
 invalid := [2]f64{math.nan_f64(), math.inf_f64(1)}
 for x in invalid {
  r := view_pointer(&v, window.Pointer{kind = .Down, x = x, y = 100})
  testing.expect(t, !r.handled && !v.drag)
 }
 v.proj.pending_cancel = true
 bx, by, bw, bh := button_rect(v.m.width)
 r := view_pointer(&v, window.Pointer{kind = .Down, x = bx + bw/2, y = by + bh/2})
 testing.expect(t, r.handled && !r.button)
 v.drag = true
 before := term.session_selection(&s)
 r = view_pointer(&v, window.Pointer{kind = .Drag, x = c.x + 1, y = c.y + 1})
 testing.expect(t, !r.handled)
 testing.expect_value(t, term.session_selection(&s), before)
 v.proj.pending_cancel = false
 v.proj.composing = true
 r = view_pointer(&v, window.Pointer{kind = .Drag, x = c.x + 1, y = c.y + 1})
 testing.expect(t, !r.handled)
 testing.expect_value(t, term.session_selection(&s), before)
 v.proj.composing = false
}
