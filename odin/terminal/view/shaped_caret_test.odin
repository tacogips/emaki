#+test
#+build darwin
package terminal_view

import "core:testing"
import text "../../../vendor/gekko/text"
import term ".."

// Probe the first character and the following space at a bidi boundary.
// The independent reference uses the known affinity of each test string.
// No scalar in these fixtures needs display substitution.
@(test)
shaped_caret_pixels :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, 0, "e\u0301W\nאבג\nabc אבג xyz\nabc י\u05b8 xyz\nabc יא\u0301 xyz\n") {return}
	defer rig_close(t, &g)
	term.session_insert_text(&g.s, " tail אבג end")
	term.session_key(&g.s, "escape", false)
	Case :: struct {
		needle: string,
		start, end: int,
		a, b: text.Affinity,
		rtl: bool,
	}
	cases := [?]Case{
		{"e\u0301W", 0, 3, .Primary, .Primary, false},
		{"אבג", 0, 2, .Primary, .Primary, true},
		{"abc אבג xyz", 4, 6, .Secondary, .Primary, true},
		{"abc אבג xyz", 10, 11, .Secondary, .Primary, false},
		// The first visual glyph can be a displaced combining mark.
		{"abc י\u05b8 xyz", 4, 8, .Secondary, .Primary, true},
		{"abc יא\u0301 xyz", 6, 10, .Primary, .Primary, true},
		{"tail אבג end", 5, 7, .Secondary, .Primary, true},
		{"tail אבג end", 11, 12, .Secondary, .Primary, false},
	}
	for scale in ([2]f64{1, 2}) {
		_, ready := render(t, &g, LW, LH, scale)
		if !ready {return}
		for sample in cases {
			for underline in ([2]bool{false, true}) {
				term.session_set_focus(&g.s, true)
				geo, found := locate(&g, sample.needle)
				if !testing.expect(t, found) {return}
				offset := geo.off + uint(sample.start)
				term.session_select(&g.s, offset, offset)
				if underline {term.session_key(&g.s, "d", false)}
				shape := term.session_cursor_shape(&g.s)
				if !testing.expect(t, shape == (.Underline if underline else .Block)) {return}
				image, ok := render(t, &g, LW, LH, scale)
				if !ok {return}
				geo, found = locate(&g, sample.needle)
				if !testing.expect(t, found) {return}
				local := int(geo.off - geo.e.from)
				a, ea := text.caret_at(&geo.e.line, local+sample.start, sample.a)
				b, eb := text.caret_at(&geo.e.line, local+sample.end, sample.b)
				if !testing.expectf(t, ea == .None && eb == .None && abs(a.x-b.x) > 3, "%v %v %v %v %v", sample, a, b, ea, eb) {return}
				testing.expectf(t, (a.x > b.x) == sample.rtl, "%v %v %v", sample, a, b)
				h := g.v.row_h - ROW_GAP
				y := geo.top + h - 2 if underline else geo.top
				box := box_of(geo.x0 + min(a.x,b.x), y, abs(a.x-b.x), 2 if underline else h, scale)
				term.session_set_focus(&g.s, false)
				blur, bok := render(t, &g, LW, LH, scale)
				if !bok {return}
				if !testing.expect(t, box.l >= 0 && box.r <= image.w && box.t >= 0 && box.b <= image.h) {return}
				painted, outside, stale, stem := 0, 0, 0, 0
				for x in 0..<image.w {
					covered := false
					for py in box.t..<box.b {
						p, q := pixel(image,x,py), pixel(blur,x,py)
						if (cyan(q) if underline else near(q, BLOCK_CARET)) {stale += 1}
						// A vowel mark can cover part of the underline. Require a cyan shift
						// from the same pixel without focus, even through antialiased ink.
						if underline && p[1]-q[1] > 80 && p[2]-p[0] > 40 {covered = true}
						if (cyan(p) if underline else near(p, BLOCK_CARET)) {covered = true}
						if box.l <= x && x < box.r {
							stem = max(stem, min(p[1], q[1]))
						}
					}
					if covered {
						if box.l <= x && x < box.r {painted += 1} else {outside += 1}
					}
				}
				testing.expectf(t, painted >= box.r-box.l-2 && outside == 0 && stale == 0,
					"%v %v %vx box=%v painted=%d outside=%d stale=%d", sample, shape, scale, box, painted, outside, stale)
				if !underline && sample.needle[sample.start] != ' ' {testing.expectf(t, stem > 120, "%v %vx peak green %d", sample, scale, stem)}
			}
		}
	}
}
