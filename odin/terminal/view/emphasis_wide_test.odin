#+test
#+build darwin
package terminal_view

// Wide, combining and emoji rows under bold on the real offscreen Metal rig. Each case pairs
// a plain control row with a bold row of identical glyphs. Independent assertions from
// pixels and the view's own entries:
//   * weight: coverage mass of the sample grows (cases with a guaranteed glyph);
//   * neighbors: the text before and after the sample keeps mass and centroid;
//   * positions: every character boundary has the same caret in both rows;
//   * bounds: nothing leaves the content clip; both entries own a current sprite.
// Emoji ink depends on the installed color font, so that case checks positions, bounds and
// sprites only and makes no mass claim.

import "core:math"
import "core:testing"
import "core:unicode/utf8"

Wide_Case :: struct {
	name:         string,
	transcript:   string,
	plain:        string, // visible text of the control row
	styled:       string, // visible text of the styled row
	sample_off:   int, // byte offset of the sample inside the row
	sample_len:   int,
	tail_off:     int, // byte offset of the trailing neighbor
	tail_len:     int,
	expect_ink:   bool,
}

WIDE_CASES :: [3]Wide_Case {
	{
		name       = "japanese",
		transcript = "xx 日本語 tail p\nxx \x1b[1m日本語\x1b[0m tail b\n",
		plain      = "xx 日本語 tail p",
		styled     = "xx 日本語 tail b",
		sample_off = 3,
		sample_len = 9,
		tail_off   = 12,
		tail_len   = 5,
		expect_ink = true,
	},
	{
		name       = "combining",
		transcript = "xx éé tail p\nxx \x1b[1méé\x1b[0m tail b\n",
		plain      = "xx éé tail p",
		styled     = "xx éé tail b",
		sample_off = 3,
		sample_len = 6,
		tail_off   = 9,
		tail_len   = 5,
		expect_ink = true,
	},
	{
		name       = "emoji",
		transcript = "xx 😀😀 tail p\nxx \x1b[1m😀😀\x1b[0m tail b\n",
		plain      = "xx 😀😀 tail p",
		styled     = "xx 😀😀 tail b",
		sample_off = 3,
		sample_len = 8,
		tail_off   = 11,
		tail_len   = 5,
		expect_ink = false,
	},
}

@(private = "file")
wide_box :: proc(g: ^Rig, geo: Row_Geo, scale: f64, from, n: int, pad_cells: f64) -> Box {
	s := geo
	s.off = geo.off + uint(from)
	s.to = s.off + uint(n)
	b := span_box(g, s, scale)
	pad := int(math.round(g.v.char_w * pad_cells * scale))
	return Box{b.l - pad, b.t, b.r + pad, b.b}
}

check_wide_case :: proc(t: ^testing.T, c: Wide_Case, scale: f64) {
	g: Rig
	if !rig_open(t, &g, transcript = c.transcript) {
		return
	}
	defer rig_close(t, &g)
	img, ok := render(t, &g, LW, LH, scale)
	if !ok {
		return
	}
	testing.expect_value(t, outside_content(img, scale), 0)
	pg, pfound := locate(&g, c.plain)
	if !testing.expectf(t, pfound, "%s: control row located", c.name) {
		return
	}
	sg, sfound := locate(&g, c.styled)
	if !testing.expectf(t, sfound, "%s: styled row located", c.name) {
		return
	}
	testing.expectf(t, pg.e != sg.e, "%s: rows are distinct entries", c.name)
	testing.expectf(t, pg.e.sprite_ok && sg.e.sprite_ok, "%s: both rows own a current sprite", c.name)

	// Positions: same caret at every character boundary and at the end.
	for _, k in c.plain {
		a, b := caret_x(pg.e, k), caret_x(sg.e, k)
		testing.expectf(t, a == b, "%s: caret at byte %d differs: %v vs %v", c.name, k, a, b)
	}
	testing.expectf(t, caret_x(pg.e, len(c.plain)) == caret_x(sg.e, len(c.styled)), "%s: row end moved", c.name)
	testing.expectf(t, utf8.rune_count_in_string(c.plain) == utf8.rune_count_in_string(c.styled), "%s: fixture rows differ in length", c.name)

	// Neighbors: a half-cell margin never reaches into the sample.
	for part in ([2][2]int{{0, 3}, {c.tail_off, c.tail_len}}) {
		ref := measure(img, wide_box(&g, pg, scale, part[0], part[1], 0))
		got := measure(img, wide_box(&g, sg, scale, part[0], part[1], 0))
		testing.expectf(t, ref.mass > 0, "%s: control neighbor at %d has ink", c.name, part[0])
		testing.expectf(t, abs(got.mass - ref.mass) <= ref.mass * 0.02, "%s: neighbor %d mass %v vs %v", c.name, part[0], got.mass, ref.mass)
		testing.expectf(t, abs(got.cx - ref.cx) <= 1, "%s: neighbor %d moved %v vs %v", c.name, part[0], got.cx, ref.cx)
	}

	if c.expect_ink {
		plain := measure(img, wide_box(&g, pg, scale, c.sample_off, c.sample_len, 0.25))
		bold := measure(img, wide_box(&g, sg, scale, c.sample_off, c.sample_len, 0.25))
		testing.expectf(t, plain.mass > 0, "%s: control sample has ink", c.name)
		testing.expectf(t, bold.mass > plain.mass * 1.02, "%s: bold mass %v vs plain %v", c.name, bold.mass, plain.mass)
	}
}

@(test)
gpu_emphasis_wide_rows_1x :: proc(t: ^testing.T) {
	for c in WIDE_CASES {
		check_wide_case(t, c, 1)
	}
}

@(test)
gpu_emphasis_wide_rows_2x :: proc(t: ^testing.T) {
	for c in WIDE_CASES {
		check_wide_case(t, c, 2)
	}
}
