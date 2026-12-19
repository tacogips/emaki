#+test
#+build darwin
package terminal_view

import "base:runtime"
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

// Screen conversion faults: a converter that refuses, or returns nonfinite
// geometry, must fail proj_caret/proj_hit without touching the projection.
@(private = "file")
parity_screen_fail :: proc(user: rawptr, x, y, w, h: f64) -> (f64, f64, f64, f64, bool) {
	return x, y, w, h, false
}

@(private = "file")
parity_screen_nan :: proc(user: rawptr, x, y, w, h: f64) -> (f64, f64, f64, f64, bool) {
	return math.nan_f64(), y, w, h, true
}

@(test)
parity_ime_geometry_multibyte_and_screen_faults :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		g: Rig
		if !rig_open(t, &g) {continue}
		defer rig_close(t, &g)
		term.session_insert_text(&g.s, "a😀b日")
		tail := term.session_input(&g.s)
		if !testing.expect(t, view_proj_start(&g.v)) {continue}
		if _, rendered := render(t, &g, LW, LH, scale); !rendered {continue}
		iv := ime.View{text = tail}
		// Caret geometry at every scalar boundary: monotone x, exact hit round trips.
		prev_x := -1.0
		for off := 0; off <= len(tail); {
			r, hi, ok := proj_caret(&g.v, iv, off, off)
			if !testing.expectf(t, ok && hi == off, "proj_caret scale=%v off=%d ok=%v hi=%d", scale, off, ok, hi) {break}
			testing.expectf(t, r.x >= prev_x, "caret x monotone scale=%v off=%d x=%v prev=%v", scale, off, r.x, prev_x)
			testing.expectf(t, r.w == 0 && r.h == g.v.row_h, "collapsed caret rect scale=%v off=%d r=%v", scale, off, r)
			prev_x = r.x
			if off < len(tail) {
				pos, hit := proj_hit(&g.v, iv, ime.Point{r.x, r.y + r.h / 2})
				testing.expectf(t, hit && pos == off, "hit round trip scale=%v off=%d pos=%d hit=%v", scale, off, pos, hit)
				// Range width to the next boundary is the shaped advance to it.
				next := off + 1
				for next < len(tail) && tail[next] & 0xC0 == 0x80 {next += 1}
				rn, _, nok := proj_caret(&g.v, iv, next, next)
				wr, _, wok := proj_caret(&g.v, iv, off, next)
				testing.expect(t, nok && wok)
				testing.expectf(t, abs(wr.w - (rn.x - r.x)) <= 1 && wr.w > 0, "range width scale=%v off=%d w=%v dx=%v tol=1", scale, off, wr.w, rn.x - r.x)
				off = next
			} else {off += 1}
		}
		// Logical geometry is scale-invariant: the full-tail width at 2x matches 1x
		// through the same shaped line (checked by re-rendering inside this loop
		// with fresh rigs per scale and comparing against the recorded 1x value).
		rfull, _, okf := proj_caret(&g.v, iv, 0, len(tail))
		testing.expect(t, okf && rfull.w > 0)
		if scale == 1 {
			parity_ime_width_1x = rfull.w
		} else {
			testing.expectf(t, parity_ime_width_1x > 0 && abs(rfull.w - parity_ime_width_1x) <= 1, "2x width %v vs 1x %v tol=1 logical pt", rfull.w, parity_ime_width_1x)
		}
		// Surrogate-split ranges are refused by the geometry probes too.
		for bad in ([2][2]int{{2, 6}, {4, 4}}) {
			_, _, badok := proj_caret(&g.v, iv, bad[0], bad[1])
			testing.expectf(t, !badok, "proj_caret rejects mid-emoji range %v scale=%v", bad, scale)
		}
		// Screen conversion refusal and nonfinite conversion both fail closed.
		g.v.to_screen, g.v.from_screen = parity_screen_fail, parity_screen_fail
		_, _, ok1 := proj_caret(&g.v, iv, 0, 0)
		_, hit1 := proj_hit(&g.v, iv, ime.Point{10, 50})
		testing.expect(t, !ok1 && !hit1)
		g.v.to_screen, g.v.from_screen = parity_screen_nan, parity_screen_nan
		_, _, ok2 := proj_caret(&g.v, iv, 0, 0)
		_, hit2 := proj_hit(&g.v, iv, ime.Point{10, 50})
		testing.expect(t, !ok2 && !hit2)
		g.v.to_screen, g.v.from_screen = nil, nil
		_, _, ok3 := proj_caret(&g.v, iv, 0, 0)
		testing.expect(t, ok3, "geometry recovers after converter faults cleared")
	}
}

@(private)
parity_ime_width_1x: f64

// Composing (marked) geometry uses the live spliced source: caret rects for
// the marked range resolve against the provisional text, and an invalid
// committing view increments proj.rejects exactly once per refusal.
@(test)
parity_ime_composing_geometry_and_reject_count :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	term.session_insert_text(&g.s, "ab")
	if !testing.expect(t, view_proj_start(&g.v)) {return}
	p := view_ime_session(&g.v)
	if !testing.expect(t, ime.mark_text(p, "e\u0301日", ime.Range{3, 0}, ime.MISSING) == .None) {return}
	testing.expect(t, g.v.proj.composing && g.v.proj.has_mark)
	if _, rendered := render(t, &g, LW, LH, 1); !rendered {return}
	live := string(g.v.proj.live[:])
	iv := ime.View{text = live}
	lo := g.v.proj.mark_lo
	r, hi, ok := proj_caret(&g.v, iv, lo, g.v.proj.mark_hi)
	testing.expectf(t, ok && hi == g.v.proj.mark_hi && r.w > 0, "marked range geometry live=%q r=%v ok=%v", live, r, ok)
	pos, hit := proj_hit(&g.v, iv, ime.Point{r.x, r.y + r.h / 2})
	testing.expectf(t, hit && pos == lo, "marked hit round trip pos=%d want=%d hit=%v", pos, lo, hit)
	// A committing view with a mid-scalar selection is rejected and counted.
	rejects := g.v.proj.rejects
	proj_changed(&g.v, .Commit, {}, ime.View{text = "a😀b", sel_lo = 2, sel_hi = 2})
	testing.expect_value(t, g.v.proj.rejects, rejects + 1)
	testing.expect(t, g.v.proj.dirty && g.v.proj.pending_cancel)
	testing.expect_value(t, term.session_input(&g.s), "lsab")
}

// proj_changed OOM on the mark path rolls back: previous live bytes and the
// core are preserved, the projection is dirty/pending-cancel, and a retry
// after restoring the allocator publishes the mark.
@(private = "file")
Parity_Fault :: struct {
	backing: runtime.Allocator,
	countdown: int,
	hit: bool,
}

@(private = "file")
parity_fault_proc :: proc(
	data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int,
	old_memory: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	f := (^Parity_Fault)(data)
	if size > 0 && f.countdown > 0 {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			f.countdown -= 1
			if f.countdown == 0 {
				f.hit = true
				return nil, .Out_Of_Memory
			}
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
parity_ime_mark_oom_rolls_back :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	if !testing.expect(t, term.session_init(&s, term.Config{cwd = "/", home = "/", generation = 1}) == .None) {return}
	defer term.session_destroy(&s)
	if !testing.expect(t, view_init(&v, &s)) {return}
	defer view_destroy(&v)
	term.session_set_focus(&s, true)
	term.session_insert_text(&s, "abc")
	if !testing.expect(t, view_proj_start(&v)) {return}
	rev := term.session_revision(&s)
	sel := term.session_selection(&s)
	orig := v.allocator
	f := Parity_Fault{backing = orig}
	v.allocator = runtime.Allocator{procedure = parity_fault_proc, data = &f}
	f.countdown = 1
	proj_changed(&v, .Mark, {}, ime.View{text = "abc日", sel_lo = 6, sel_hi = 6, has_mark = true, mark_lo = 3, mark_hi = 6})
	f.countdown = 0
	v.allocator = orig
	testing.expect(t, f.hit)
	testing.expect(t, v.proj.pending_cancel && v.proj.dirty)
	testing.expect(t, !v.proj.has_mark && !v.proj.composing && len(v.proj.live) == 0)
	testing.expect_value(t, term.session_input(&s), "abc")
	testing.expect_value(t, term.session_revision(&s), rev)
	testing.expect(t, term.session_selection(&s) == sel)
	testing.expect_value(t, term.session_owner(&s), term.Owner.Ordinary)
	// Flush cancels/resyncs, then the identical mark publishes.
	view_proj_flush(&v)
	testing.expect(t, !v.proj.pending_cancel && view_proj_valid(&v))
	proj_changed(&v, .Mark, {}, ime.View{text = "abc日", sel_lo = 6, sel_hi = 6, has_mark = true, mark_lo = 3, mark_hi = 6})
	testing.expect(t, v.proj.composing && v.proj.has_mark && !v.proj.dirty)
	testing.expect_value(t, string(v.proj.live[:]), "abc日")
	testing.expect_value(t, term.session_revision(&s), rev)
}
