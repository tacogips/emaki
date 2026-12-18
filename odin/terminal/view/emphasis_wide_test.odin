#+test
#+build darwin
package terminal_view

// Wide, combining and emoji rows under bold, italic or bold+italic on the real offscreen
// Metal rig. Each case pairs a plain control row with a styled row of identical glyphs.
// Independent assertions from
// pixels and the view's own entries:
//   * weight: coverage mass of the sample grows (cases with a guaranteed glyph);
//   * neighbors: the text before and after the sample keeps mass and centroid;
//   * positions: every character boundary has the same caret in both rows;
//   * bounds: nothing leaves the content clip; both entries own a current sprite.
// Emoji ink depends on the installed color font, so that case checks positions, bounds and
// sprites only and makes no mass claim.

import "core:fmt"
import "core:math"
import "core:testing"
import "core:unicode/utf8"
import text "../../../vendor/gekko/text"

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
	// Italic-only samples gain slant, not weight: skip the mass-growth
	// assertion and require the slant delta instead. Bold+italic samples
	// set expect_slant without slant_only and must pass both.
	slant_only:   bool,
	expect_slant: bool,
	// Bidi/joining samples: the logical tail's visual box spans the sample
	// segment itself, so its pixel mass cannot be compared byte-wise.
	skip_tail_neighbor: bool,
	neighbor_tol_pct:   f64, // 0 selects the 2% default
	centroid_tol:       f64, // 0 selects the 1pt default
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

// stops_extent_box spans a sample by the shaped stops' own primary/secondary
// positions. For an RTL run caret_at anchors both logical ends at the run's
// left edge (see parity_caret_pixels_test), so span_box collapses to zero
// width there; the stops themselves still span the full visual run.
@(private = "file")
stops_extent_box :: proc(g: ^Rig, geo: Row_Geo, scale: f64, from, n: int, pad_cells: f64) -> (Box, bool) {
	base := int(geo.off - geo.e.from)
	d0 := src_to_disp(&geo.e.layout, base + from)
	d1 := src_to_disp(&geo.e.layout, base + from + n)
	lo, hi := max(f64), -max(f64)
	for st in text.line_stops(&geo.e.line) {
		if st.byte_offset < d0 || st.byte_offset > d1 {continue}
		lo = min(lo, st.primary)
		hi = max(hi, st.primary)
		if st.has_secondary {
			lo = min(lo, st.secondary)
			hi = max(hi, st.secondary)
		}
	}
	if hi <= lo {return {}, false}
	pad := g.v.char_w * pad_cells
	return box_of(geo.x0 + lo - pad, geo.top, (hi - lo) + 2 * pad, g.v.row_h - ROW_GAP, scale), true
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
	// (Sample overhang into a neighbor box is legitimate rendering; cases
	// with measured overhang carry looser tolerances above.)
	mass_tol := c.neighbor_tol_pct if c.neighbor_tol_pct > 0 else 0.02
	cent_tol := c.centroid_tol if c.centroid_tol > 0 else 1.0
	for part in ([2][2]int{{0, 3}, {c.tail_off, c.tail_len}}) {
		if c.skip_tail_neighbor && part[0] == c.tail_off {continue}
		ref := measure(img, wide_box(&g, pg, scale, part[0], part[1], 0))
		got := measure(img, wide_box(&g, sg, scale, part[0], part[1], 0))
		testing.expectf(t, ref.mass > 0, "%s: control neighbor at %d has ink", c.name, part[0])
		testing.expectf(t, abs(got.mass - ref.mass) <= ref.mass * mass_tol, "%s: neighbor %d mass %v vs %v tol=%v%%", c.name, part[0], got.mass, ref.mass, mass_tol * 100)
		testing.expectf(t, abs(got.cx - ref.cx) <= cent_tol, "%s: neighbor %d moved %v vs %v tol=%v", c.name, part[0], got.cx, ref.cx, cent_tol)
	}

	if c.expect_ink {
		// RTL samples collapse under span_box; the stops extent is wider there.
		pb := wide_box(&g, pg, scale, c.sample_off, c.sample_len, 0.25)
		if fb, fok := stops_extent_box(&g, pg, scale, c.sample_off, c.sample_len, 0.25); fok && fb.r - fb.l > pb.r - pb.l {pb = fb}
		sb := wide_box(&g, sg, scale, c.sample_off, c.sample_len, 0.25)
		if fb, fok := stops_extent_box(&g, sg, scale, c.sample_off, c.sample_len, 0.25); fok && fb.r - fb.l > sb.r - sb.l {sb = fb}
		plain := measure(img, pb)
		bold := measure(img, sb)
		testing.expectf(t, plain.mass > 0, "%s: control sample has ink", c.name)
		if !c.slant_only {
			testing.expectf(t, bold.mass > plain.mass * 1.02, "%s: bold mass %v vs plain %v", c.name, bold.mass, plain.mass)
		}
		if c.expect_slant {
			si := bold.top_cx - bold.bot_cx
			sp := plain.top_cx - plain.bot_cx
			testing.expectf(t, si - sp >= 0.5 * scale, "%s: slant styled %v vs plain %v tol=%v", c.name, si, sp, 0.5 * scale)
			fmt.printf("emphasis_wide_slant case=%s scale=%v styled=%v plain=%v tol=%v\n", c.name, scale, si, sp, 0.5 * scale)
		}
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

// E7 Unicode breadth beyond the base three cases: variation selectors, ZWJ
// sequences and joining script (positions/bounds, plus ink where a guaranteed
// glyph exists), a mark-only override collapse, a tab-expanded sample and a
// control-replacement sample. Each pairs a plain control row with a bold row.
E7_WIDE_CASES :: [10]Wide_Case {
	{
		name       = "variation-selector",
		transcript = "xx ✈️✈️ tail p\nxx \x1b[1m✈️✈️\x1b[0m tail b\n",
		plain      = "xx ✈️✈️ tail p",
		styled     = "xx ✈️✈️ tail b",
		sample_off = 3,
		sample_len = 12,
		tail_off   = 15,
		tail_len   = 5,
		expect_ink = false,
		// Measured 1x: tail mass differs 2.4%, centroid 1.1pt (emoji
		// overhang into the tail box differs plain vs bold).
		neighbor_tol_pct = 0.06,
		centroid_tol     = 2.5,
	},
	{
		name       = "zwj-emoji",
		transcript = "xx 👩‍💻👩‍💻 tail p\nxx \x1b[1m👩‍💻👩‍💻\x1b[0m tail b\n",
		plain      = "xx 👩‍💻👩‍💻 tail p",
		styled     = "xx 👩‍💻👩‍💻 tail b",
		sample_off = 3,
		sample_len = 22,
		tail_off   = 25,
		tail_len   = 5,
		expect_ink = false,
	},
	{
		name       = "joining-arabic",
		transcript = "xx مرحبامرحبا tail p\nxx \x1b[1mمرحبامرحبا\x1b[0m tail b\n",
		plain      = "xx مرحبامرحبا tail p",
		styled     = "xx مرحبامرحبا tail b",
		sample_off = 3,
		sample_len = 20,
		tail_off   = 23,
		tail_len   = 5,
		expect_ink = true,
		skip_tail_neighbor = true,
	},
	{
		name       = "mark-only",
		transcript = "xx ́́ tail p\nxx \x1b[1ḿ́\x1b[0m tail b\n",
		plain      = "xx ́́ tail p",
		styled     = "xx ́́ tail b",
		sample_off = 3,
		sample_len = 4,
		tail_off   = 7,
		tail_len   = 5,
		expect_ink = false,
	},
	{
		name       = "tab-sample",
		transcript = "xx\tMMMMMM tail p\nxx\t\x1b[1mMMMMMM\x1b[0m tail b\n",
		plain      = "xx\tMMMMMM tail p",
		styled     = "xx\tMMMMMM tail b",
		sample_off = 3,
		sample_len = 6,
		tail_off   = 9,
		tail_len   = 5,
		expect_ink = true,
	},
	{
		// Italic-only and bold+italic on wide Japanese: italic gains slant
		// (not weight), bold+italic gains both, positions unchanged.
		name       = "japanese-italic",
		transcript = "xx 日本語 tail p\nxx \x1b[3m日本語\x1b[0m tail i\n",
		plain      = "xx 日本語 tail p",
		styled     = "xx 日本語 tail i",
		sample_off = 3,
		sample_len = 9,
		tail_off   = 12,
		tail_len   = 5,
		expect_ink = true,
		slant_only   = true,
		expect_slant = true,
		// Measured (bsn446oa log): italic shear of the preceding wide
		// sample legitimately overhangs into the tail box: tail mass
		// +2.8% (1x) / +2.4% (2x), centroid <=1.1 device px.
		neighbor_tol_pct = 0.06,
		centroid_tol     = 2.5,
	},
	{
		name       = "japanese-bolditalic",
		transcript = "xx 日本語 tail p\nxx \x1b[1;3m日本語\x1b[0m tail c\n",
		plain      = "xx 日本語 tail p",
		styled     = "xx 日本語 tail c",
		sample_off = 3,
		sample_len = 9,
		tail_off   = 12,
		tail_len   = 5,
		expect_ink   = true,
		expect_slant = true,
		// Measured: bold+italic overhang into the tail box: tail mass
		// +8.1% (1x) / +6.8% (2x), centroid shift 1.7 / 2.9 device px.
		neighbor_tol_pct = 0.10,
		centroid_tol     = 3.5,
	},
	{
		// Italic-only and bold+italic on decomposed combining sequences.
		name       = "combining-italic",
		transcript = "xx éé tail p\nxx \x1b[3méé\x1b[0m tail i\n",
		plain      = "xx éé tail p",
		styled     = "xx éé tail i",
		sample_off = 3,
		sample_len = 6,
		tail_off   = 9,
		tail_len   = 5,
		expect_ink   = true,
		slant_only   = true,
		expect_slant = true,
	},
	{
		name       = "combining-bolditalic",
		transcript = "xx éé tail p\nxx \x1b[1;3méé\x1b[0m tail c\n",
		plain      = "xx éé tail p",
		styled     = "xx éé tail c",
		sample_off = 3,
		sample_len = 6,
		tail_off   = 9,
		tail_len   = 5,
		expect_ink   = true,
		expect_slant = true,
		// Measured: bold+italic overhang into the tail box: tail mass
		// +2.8% (1x) / +3.1% (2x), centroid shift <=1.4 device px.
		neighbor_tol_pct = 0.06,
		centroid_tol     = 2.0,
	},
	{
		// U+2028 survives the decoder as a scalar and layout shows it as one
		// U+FFFD cell. (C0/C1 controls such as BEL and NEL are discarded by
		// the decoder and never reach the row; see sgr.odin.)
		name       = "control-sample",
		transcript = "xx \u2028MMMMMM tail p\nxx \u2028\x1b[1mMMMMMM\x1b[0m tail b\n",
		plain      = "xx \u2028MMMMMM tail p",
		styled     = "xx \u2028MMMMMM tail b",
		sample_off = 6,
		sample_len = 6,
		tail_off   = 12,
		tail_len   = 5,
		expect_ink = true,
	},
}

@(test)
gpu_emphasis_wide_unicode_matrix_1x :: proc(t: ^testing.T) {
	for c in E7_WIDE_CASES {
		check_wide_case(t, c, 1)
	}
}

@(test)
gpu_emphasis_wide_unicode_matrix_2x :: proc(t: ^testing.T) {
	for c in E7_WIDE_CASES {
		check_wide_case(t, c, 2)
	}
}
