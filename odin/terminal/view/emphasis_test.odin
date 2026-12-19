#+test
#+build darwin
package terminal_view

// Independent emphasis checks on the real offscreen Metal rig from gpu_test.odin (a missing
// device fails; nothing is skipped). Assertions are measured from pixels and from the
// view's own counters, never from the mapping under test:
//   * slant: the top-minus-bottom horizontal centroid of identical glyphs shifts right
//     against the plain control by at least half a logical point;
//   * weight: coverage mass grows for bold over plain and combined over italic;
//   * neighbors: text left and right of the styled run keeps its mass and centroid;
//   * work: a styled row costs one sprite on a cold draw and none when warm;
//   * invalidation: flipping only an attribute of the same bytes replaces the entry.

import "core:math"
import "core:fmt"
import "core:strings"
import "core:testing"
import "../../document"
import text "../../../vendor/gekko/text"
import term ".."

// Four rows with identical glyphs and neighbors, differing only in the SGR on the sample.
emphasis_output :: proc() -> string {
	return "xx MMMMMM tail p\n" +
	       "xx \x1b[1mMMMMMM\x1b[0m tail b\n" +
	       "xx \x1b[3mMMMMMM\x1b[0m tail i\n" +
	       "xx \x1b[1;3mMMMMMM\x1b[0m tail c\n"
}

ROW_NEEDLES :: [4]string{"xx MMMMMM tail p", "xx MMMMMM tail b", "xx MMMMMM tail i", "xx MMMMMM tail c"}

Ink_Stats :: struct {
	mass:     f64, // coverage above the clear color, summed
	cx:       f64, // horizontal centroid (device px)
	top_cx:   f64, // centroid of the top quarter of the inked rows
	bot_cx:   f64, // centroid of the bottom quarter
	rows:     int, // inked rows
	ink_rows: [2]int, // first and last inked row (device px)
}

// coverage is the red-channel lift over the clear color; FG is neutral so any channel works.
@(private = "file")
coverage :: proc(img: Shot, x, y: int) -> f64 {
	return f64(max(0, pixel(img, x, y)[0] - byte_of(BG)[0]))
}

measure :: proc(img: Shot, b: Box) -> (m: Ink_Stats) {
	first, last := -1, -1
	for y in max(b.t, 0) ..< min(b.b, img.h) {
		row := 0.0
		for x in max(b.l, 0) ..< min(b.r, img.w) {
			row += coverage(img, x, y)
		}
		if row > 0 {
			if first < 0 {
				first = y
			}
			last = y
		}
	}
	if first < 0 {
		return
	}
	m.ink_rows = {first, last}
	m.rows = last - first + 1
	band := max(1, m.rows / 4)
	tm, bm: f64
	for y in first ..= last {
		for x in max(b.l, 0) ..< min(b.r, img.w) {
			c := coverage(img, x, y)
			m.mass += c
			m.cx += c * f64(x)
			if y < first + band {
				m.top_cx += c * f64(x)
				tm += c
			}
			if y > last - band {
				m.bot_cx += c * f64(x)
				bm += c
			}
		}
	}
	if m.mass > 0 {
		m.cx /= m.mass
	}
	if tm > 0 {
		m.top_cx /= tm
	}
	if bm > 0 {
		m.bot_cx /= bm
	}
	return
}

// A generous box around the sample: one cell of slack on each side for legitimate overhang
// that still excludes the neighbors (a space separates them from the M run).
@(private = "file")
sample_box :: proc(g: ^Rig, geo: Row_Geo, scale: f64) -> Box {
	s := geo
	s.off = geo.off + 3
	s.to = s.off + 6
	b := span_box(g, s, scale)
	pad := int(math.round(g.v.char_w * 0.4 * scale)) // under half a cell: never reaches a neighbor glyph
	return Box{b.l - pad, b.t, b.r + pad, b.b}
}

@(private = "file")
neighbor_box :: proc(g: ^Rig, geo: Row_Geo, scale: f64, from, n: int) -> Box {
	s := geo
	s.off = geo.off + uint(from)
	s.to = s.off + uint(n)
	return span_box(g, s, scale)
}

check_emphasis_pixels :: proc(t: ^testing.T, scale: f64) {
	g: Rig
	if !rig_open(t, &g, transcript = emphasis_output()) {
		return
	}
	defer rig_close(t, &g)
	img, ok := render(t, &g, LW, LH, scale)
	if !ok {
		return
	}
	testing.expect_value(t, outside_content(img, scale), 0) // bounds: nothing leaves the clip

	geo: [4]Row_Geo
	for needle, i in ROW_NEEDLES {
		r, found := locate(&g, needle)
		if !testing.expect(t, found, "styled row located") {
			return
		}
		geo[i] = r
	}
	st: [4]Ink_Stats
	for i in 0 ..< 4 {
		st[i] = measure(img, sample_box(&g, geo[i], scale))
		testing.expectf(t, st[i].mass > 0 && st[i].rows > 4, "row %d has sample ink (mass %v rows %d)", i, st[i].mass, st[i].rows)
	}
	plain, bold, italic, both := st[0], st[1], st[2], st[3]
	fmt.printf("emphasis scale=%v plain=%v bold=%v italic=%v combined=%v\n", scale, plain, bold, italic, both)
	slant :: proc(s: Ink_Stats) -> f64 {
		return s.top_cx - s.bot_cx
	}
	// Slant: at least 0.5 logical pt more top-versus-bottom shift than the control, and
	// the shift is to the right. A uniform translation leaves the difference unchanged.
	min_shift := 0.5 * scale
	testing.expectf(t, slant(italic) - slant(plain) >= min_shift, "italic slant %v vs plain %v (need +%v)", slant(italic), slant(plain), min_shift)
	testing.expectf(t, slant(both) - slant(bold) >= min_shift, "combined slant %v vs bold %v (need +%v)", slant(both), slant(bold), min_shift)
	testing.expectf(t, abs(slant(bold) - slant(plain)) < min_shift, "bold alone must not slant: %v vs %v", slant(bold), slant(plain))
	// Weight: strictly more coverage, upright bold keeps the plain slant.
	testing.expectf(t, bold.mass > plain.mass * 1.02, "bold mass %v vs plain %v", bold.mass, plain.mass)
	testing.expectf(t, both.mass > italic.mass * 1.02, "combined mass %v vs italic %v", both.mass, italic.mass)
	testing.expectf(t, abs(italic.mass - plain.mass) < plain.mass * 0.15, "oblique alone keeps weight: %v vs %v", italic.mass, plain.mass)
	// Baseline: the bottom of the ink does not move by more than one device pixel.
	// Rows sit at different device y, so compare the bottom relative to each row's own box top.
	plain_top := sample_box(&g, geo[0], scale).t
	for i in 1 ..< 4 {
		rel := st[i].ink_rows[1] - sample_box(&g, geo[i], scale).t
		want := plain.ink_rows[1] - plain_top
		testing.expectf(t, abs(rel - want) <= 1, "row %d baseline moved: %d vs %d", i, rel, want)
	}

	// Unchanged neighbors on both sides: same mass (2 percent) and centroid (1 device pixel)
	// as the control. "xx " precedes the sample and " tail" follows it.
	for part in ([2][2]int{{0, 2}, {10, 4}}) {
		ref := measure(img, neighbor_box(&g, geo[0], scale, part[0], part[1]))
		testing.expectf(t, ref.mass > 0, "control neighbor at %d has ink", part[0])
		for i in 1 ..< 4 {
			got := measure(img, neighbor_box(&g, geo[i], scale, part[0], part[1]))
			testing.expectf(t, abs(got.mass - ref.mass) <= ref.mass * 0.02, "row %d neighbor %d mass %v vs %v", i, part[0], got.mass, ref.mass)
			testing.expectf(t, abs(got.cx - ref.cx) <= 1, "row %d neighbor %d moved %v vs %v", i, part[0], got.cx, ref.cx)
		}
	}

	// Positions: every byte boundary of the row has an identical caret in all four rows.
	for k in 0 ..= len(ROW_NEEDLES[0]) {
		want := caret_x(geo[0].e, k)
		for i in 1 ..< 4 {
			testing.expectf(t, caret_x(geo[i].e, k) == want, "caret %d differs in row %d", k, i)
		}
	}
	for i in 0 ..< 4 {
		testing.expect_value(t, geo[i].e.sprite_ok, true)
	}
}

@(test)
gpu_emphasis_pixels_1x :: proc(t: ^testing.T) {
	check_emphasis_pixels(t, 1)
}

@(test)
gpu_emphasis_pixels_2x :: proc(t: ^testing.T) {
	check_emphasis_pixels(t, 2)
}

// Work per styled row: one sprite on a cold draw, none when warm, one again after a scale
// change. Counted from the view's own statistics between frames of an unchanged session.
@(test)
gpu_emphasis_row_work_is_one_sprite_per_row :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = emphasis_output()) {
		return
	}
	defer rig_close(t, &g)
	if _, ok := render(t, &g, LW, LH, 1); !ok {
		return
	}
	for needle in ROW_NEEDLES {
		r, found := locate(&g, needle)
		if !testing.expect(t, found) {
			return
		}
		// One image per entry: the entry owns exactly one sprite and it is current.
		testing.expect(t, r.e.sprite_ok && r.e.scale == g.v.scale)
	}
	made, shaped, rast := g.v.stats.sprites_made, g.v.stats.rows_shaped, g.v.stats.rows_rasterized
	testing.expect_value(t, made, rast) // every sprite came from exactly one raster call
	if _, ok := render(t, &g, LW, LH, 1); !ok {
		return
	}
	testing.expect_value(t, g.v.stats.sprites_made, made) // warm: no new sprite
	testing.expect_value(t, g.v.stats.rows_rasterized, rast)
	testing.expect_value(t, g.v.stats.rows_shaped, shaped) // warm: no reshape
	retired := g.v.stats.sprites_retired
	testing.expect_value(t, retired, u64(0)) // warm: nothing retired
	textured_rows, live_labels := 0, 0
	for row in g.v.first ..< g.v.end {
		if e, ok := g.v.cache[row]; ok && e.sprite.texture != nil {
			textured_rows += 1
		}
	}
	for _, l in g.v.labels {
		if sprite_live(l.sprite) {
			live_labels += 1
		}
	}
	if _, ok := render(t, &g, LW, LH, 2); !ok {
		return
	}
	visible := u64(g.v.end - g.v.first)
	testing.expect(t, g.v.stats.sprites_made - made >= 4 && g.v.stats.sprites_made - made <= visible, "rescale rebuilds each visible row once")
	testing.expect_value(t, g.v.stats.sprites_made - made, g.v.stats.rows_rasterized - rast)
	testing.expect_value(t, g.v.stats.rows_shaped, shaped) // rescale reuses the shaped lines
	// Each old row image is retired once; label images (hop badges, header) share the counter
	// and are counted from the labels that were live before the rescale. Empty rows hold a
	// textureless image that nothing pins.
	testing.expect_value(t, g.v.stats.sprites_retired - retired, u64(textured_rows) + u64(live_labels))
}

// Same bytes, same revision, only a pen attribute flips in the borrowed span: the entry
// must be replaced and its ink must change. Defeating invalidation reuses the old sprite.
@(test)
gpu_emphasis_attribute_change_invalidates_the_row :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = emphasis_output()) {
		return
	}
	defer rig_close(t, &g)
	before, ok := render(t, &g, LW, LH, 1)
	if !ok {
		return
	}
	r, found := locate(&g, ROW_NEEDLES[0])
	if !testing.expect(t, found) {
		return
	}
	old := r.e
	shaped := g.v.stats.rows_shaped
	base := measure(before, sample_box(&g, r, 1))

	// Borrow the spans freshly and add italic to every piece overlapping the sample. A
	// plain row has no span of its own, so find a span on another row to prove the mapping
	// fixture; here we flip the row-2 italic span off and the row-0 text stays upright.
	spans := term.session_spans(&g.s)
	flipped := 0
	r2, f2 := locate(&g, ROW_NEEDLES[2])
	if !testing.expect(t, f2) {
		return
	}
	for &sp in spans {
		if sp.from >= r2.off && sp.to <= r2.to && .Italic in sp.pen.attrs {
			sp.pen.attrs -= {.Italic}
			flipped += 1
		}
	}
	testing.expect(t, flipped > 0, "the italic span exists in the session")
	row2 := document.document_line_at_offset(term.session_document(&g.s), r2.off)
	stale := view_row_entry(&g.v, row2)
	testing.expect(t, stale != nil)
	testing.expect_value(t, stale.sprite_ok, false) // a rebuilt entry has no ink yet
	for p in stale.pieces {
		testing.expect(t, !p.style.italic, "rebuilt pieces carry the new attributes")
	}
	testing.expect(t, g.v.stats.rows_shaped > shaped, "the attribute change reshaped exactly the changed row")
	testing.expect_value(t, g.v.stats.rows_shaped - shaped, u64(1))
	after, ok2 := render(t, &g, LW, LH, 1)
	if !ok2 {
		return
	}
	r2, _ = locate(&g, ROW_NEEDLES[2])
	now := measure(after, sample_box(&g, r2, 1))
	// The un-italicized row now has the upright slant of the control.
	testing.expectf(t, abs((now.top_cx - now.bot_cx) - (base.top_cx - base.bot_cx)) < 0.5, "stale italic ink survived: %v vs %v", now.top_cx - now.bot_cx, base.top_cx - base.bot_cx)
	// The unrelated row kept its identity.
	r0, _ := locate(&g, ROW_NEEDLES[0])
	testing.expect(t, r0.e == old, "unchanged row keeps its entry")
}

// Admission bound: scrolling over many distinct rows never lets the cache exceed the limit.
@(test)
gpu_emphasis_cache_stays_bounded_over_a_long_document :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, 600, emphasis_output()) {
		return
	}
	defer rig_close(t, &g)
	if _, ok := render(t, &g, LW, LH, 1); !ok {
		return
	}
	rows := view_rows(&g.v)
	for row := uint(0); row < rows; row += 1 {
		view_row_entry(&g.v, row)
		limit, lok := view_limit(&g.v)
		testing.expect(t, lok)
		if !testing.expectf(t, len(g.v.cache) <= limit, "row %d: %d entries over limit %d", row, len(g.v.cache), limit) {
			return
		}
	}
	// A row past the document is rejected rather than clamped to the last line.
	testing.expect(t, view_row_entry(&g.v, rows) == nil)
	testing.expect(t, view_row_entry(&g.v, rows + 100) == nil)
}

// Failure never publishes ink: without a painter ensure returns false and leaves the entry
// geometry-only; the shaped entry remains usable for hit testing.
@(test)
emphasis_ensure_without_painter_publishes_nothing :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	if term.session_init(&s, term.Config{cwd = "/", home = "/", generation = 1}) != .None {
		testing.fail_now(t, "session_init failed")
	}
	defer term.session_destroy(&s)
	testing.expect(t, view_init(&v, &s))
	defer view_destroy(&v)
	testing.expect(t, !entry_ensure_sprites(&v, nil))
	e := Row_Entry{}
	testing.expect(t, !entry_ensure_sprites(&v, &e)) // !line_ok
	e.line_ok = true
	testing.expect(t, !entry_ensure_sprites(&v, &e)) // no painter
	testing.expect(t, !e.sprite_ok)
	e.invalid = true
	e.sprite_ok = true
	e.scale = v.scale
	testing.expect(t, !entry_ensure_sprites(&v, &e)) // guard precedes even a warm hit
}

// ---------------------------------------------------------------------------
// E7 matrix: adjacent distinct colors, alternating flags, independent 22/23
// resets, blink invalidation scope, concealed decorations, selection-only
// zero work, a span crossing LF, canonical hit round trips and scrolled-crop
// overhang. Every group logs its boxes, deltas and tolerances.

// One proc (not a const) so the overhang row can be wider than the viewport:
// 90 italic glyphs cannot fit LW-2*PAD, so horizontal scrolling really engages.
e7_output :: proc() -> string {
	return strings.concatenate({
		"xx \x1b[31mMMMM \x1b[32mMMMM \x1b[34mMMMM\x1b[0m tailpcol\n",
		"xx \x1b[1;31mMMMM \x1b[3;32mMMMM \x1b[1;3;34mMMMM\x1b[0m tailmix\n",
		"xx \x1b[1mMMMMMM\x1b[22mMMMMMM tail22\n",
		"xx \x1b[1mMM\x1b[0mMM\x1b[1mMM\x1b[0mMM tailalt\n",
		"xx \x1b[3mMMMMMM\x1b[23mMMMMMM tail23\n",
		"xx \x1b[5mMMMMMM\x1b[0m tailbl\n",
		"xx \x1b[5;4;9mMMMMMM\x1b[0m tailbu\n",
		"xx \x1b[8;4;9mMMMMMM\x1b[0m tailcn\n",
		"xx \x1b[4;9mMMMMMM\x1b[0m tailus\n",
		"pre \x1b[1;3mMMMMMM\nxx MMMMMMMMMMMM\x1b[0m tailx\n",
		"xx \x1b[3m", strings.repeat("M", 90, context.temp_allocator), "\x1b[0m tailov\n",
		"xx MMMMMM tail p\n",
	}, context.temp_allocator)
}

@(private = "file")
e7_measure :: proc(g: ^Rig, img: Shot, geo: Row_Geo, scale: f64, from, n: int) -> Ink_Stats {
	return measure(img, neighbor_box(g, geo, scale, from, n))
}

@(private = "file")
e7_ink_extent :: proc(img: Shot, b: Box) -> (first, last: int) {
	first, last = -1, -1
	for y in max(b.t, 0) ..< min(b.b, img.h) {
		for x in max(b.l, 0) ..< min(b.r, img.w) {
			if coverage(img, x, y) > 0 {
				if first < 0 || x < first {first = x}
				if x > last {last = x}
			}
		}
	}
	return
}

check_emphasis_matrix :: proc(t: ^testing.T, scale: f64) {
	g: Rig
	if !rig_open(t, &g, transcript = e7_output()) {return}
	defer rig_close(t, &g)
	img, ok := render(t, &g, LW, LH, scale)
	if !ok {return}
	testing.expect_value(t, outside_content(img, scale), 0)
	plain_geo, found := locate(&g, "xx MMMMMM tail p")
	if !testing.expect(t, found) {return}
	plain_mass := e7_measure(&g, img, plain_geo, scale, 3, 6).mass
	testing.expect(t, plain_mass > 0)

	// Adjacent distinct colors mixed with bold/italic segments keep their own ink.
	{
		geo, f := locate(&g, "xx MMMM MMMM MMMM tailpcol")
		if testing.expect(t, f, "color row located") {
			segs := [3][2]int{{3, 4}, {8, 4}, {13, 4}}
			for seg, si in segs {
				b := neighbor_box(&g, geo, scale, seg[0], seg[1])
				m := measure(img, b)
				testing.expectf(t, m.mass > 0, "color seg %d mass=%v box=%v tol=gt0", si, m.mass, b)
				reds, greens, blues := 0, 0, 0
				for y in b.t ..< b.b {
					for x in b.l ..< b.r {
						p := pixel(img, x, y)
						// Argmax partition: the Nord palette gaps are uneven
						// (red #bf616a: R-G 94; green #a3be8c: G-R only 27;
						// blue #81a1c1: B-G 32), so fixed per-channel gaps
						// would count blue glyphs as green. Hue order is
						// preserved under AA blending over the dark BG.
						if p[0] >= p[1] && p[0] >= p[2] && p[0] - max(p[1], p[2]) > 40 {reds += 1}
						if p[1] > p[0] && p[1] >= p[2] && p[1] - min(p[0], p[2]) > 12 {greens += 1}
						if p[2] > p[0] && p[2] > p[1] && p[2] - max(p[0], p[1]) > 15 {blues += 1}
					}
				}
				fmt.printf("emphasis_e7_colors scale=%v seg=%d box=%v mass=%v r=%d g=%d b=%d\n", scale, si, b, m.mass, reds, greens, blues)
				testing.expectf(t, reds + greens + blues > 0, "seg %d ink visible", si)
				if si == 0 {testing.expect(t, reds >= greens && reds >= blues)}
				if si == 1 {testing.expect(t, greens >= reds && greens >= blues)}
				if si == 2 {testing.expect(t, blues >= reds && blues >= greens)}
			}
		}
	}

	// Distinct colors mixed with bold / italic / bold+italic flags: each
	// segment keeps its hue and gains its flag's weight or slant. Controls
	// are the same-color plain segments on the tailpcol row (coverage is
	// red-channel lift, so a blue segment can never outweigh a plain FG
	// control), measured in a padded box: the segments are space-separated
	// and the pad (< half a cell) captures italic overhang without reaching
	// a neighbor glyph, exactly as in sample_box for the base rows.
	{
		geo, f := locate(&g, "xx MMMM MMMM MMMM tailmix")
		pgeo, pf := locate(&g, "xx MMMM MMMM MMMM tailpcol")
		if testing.expect(t, f && pf, "color+flag rows located") {
			padded :: proc(img: Shot, g: ^Rig, geo: Row_Geo, scale: f64, from, n: int) -> Ink_Stats {
				b := neighbor_box(g, geo, scale, from, n)
				pad := int(math.round(g.v.char_w * 0.4 * scale))
				return measure(img, Box{b.l - pad, b.t, b.r + pad, b.b})
			}
			segs := [3][2]int{{3, 4}, {8, 4}, {13, 4}} // bold red, italic green, bold+italic blue
			for seg, si in segs {
				b := neighbor_box(&g, geo, scale, seg[0], seg[1])
				m := padded(img, &g, geo, scale, seg[0], seg[1])
				plain_seg := padded(img, &g, pgeo, scale, seg[0], seg[1])
				plain_slant := plain_seg.top_cx - plain_seg.bot_cx
				reds, greens, blues := 0, 0, 0
				for y in b.t ..< b.b {
					for x in b.l ..< b.r {
						p := pixel(img, x, y)
						if p[0] >= p[1] && p[0] >= p[2] && p[0] - max(p[1], p[2]) > 40 {reds += 1}
						if p[1] > p[0] && p[1] >= p[2] && p[1] - min(p[0], p[2]) > 12 {greens += 1}
						if p[2] > p[0] && p[2] > p[1] && p[2] - max(p[0], p[1]) > 15 {blues += 1}
					}
				}
				slant := m.top_cx - m.bot_cx
				fmt.printf("emphasis_e7_colorflags scale=%v seg=%d box=%v mass=%v plain_same_color=%v slant=%v plain_slant=%v r=%d g=%d b=%d\n", scale, si, b, m.mass, plain_seg.mass, slant, plain_slant, reds, greens, blues)
				testing.expectf(t, m.mass > 0, "color+flag seg %d mass %v", si, m.mass)
				if si == 0 {
					testing.expect(t, reds >= greens && reds >= blues, "bold red segment hue")
					testing.expectf(t, m.mass > plain_seg.mass * 1.02, "bold red mass %v vs plain red %v tol=plus2pct", m.mass, plain_seg.mass)
				}
				if si == 1 {
					testing.expect(t, greens >= reds && greens >= blues, "italic green segment hue")
					testing.expectf(t, slant - plain_slant >= 0.5 * scale, "italic green slant %v vs plain green %v tol=%v", slant, plain_slant, 0.5 * scale)
				}
				if si == 2 {
					testing.expect(t, blues >= reds && blues >= greens, "bold+italic blue segment hue")
					testing.expectf(t, m.mass > plain_seg.mass * 1.02, "bold+italic blue mass %v vs plain blue %v tol=plus2pct", m.mass, plain_seg.mass)
					testing.expectf(t, slant - plain_slant >= 0.5 * scale, "bold+italic blue slant %v vs plain blue %v tol=%v", slant, plain_slant, 0.5 * scale)
				}
			}
		}
	}

	// SGR 22 ends bold only: first half heavier than the reset half, reset half
	// matches the plain control mass within 15%.
	{
		geo, f := locate(&g, "xx MMMMMMMMMMMM tail22")
		if testing.expect(t, f, "22 row located") {
			bold := e7_measure(&g, img, geo, scale, 3, 6)
			reset := e7_measure(&g, img, geo, scale, 9, 6)
			// Visible row: "xx " (3) + 6 bold M + 6 reset M.
			testing.expectf(t, bold.mass > reset.mass * 1.02, "22 bold=%v reset=%v tol=plus2pct", bold.mass, reset.mass)
			testing.expectf(t, abs(reset.mass - plain_mass) <= plain_mass * 0.15, "22 reset vs plain %v vs %v tol=15pct", reset.mass, plain_mass)
			fmt.printf("emphasis_e7_sgr22 scale=%v bold=%v reset=%v plain=%v\n", scale, bold.mass, reset.mass, plain_mass)
		}
	}
	// SGR 23 ends italic only: first half slants, reset half does not.
	{
		geo, f := locate(&g, "xx MMMMMMMMMMMM tail23")
		if testing.expect(t, f, "23 row located") {
			it := e7_measure(&g, img, geo, scale, 3, 6)
			reset := e7_measure(&g, img, geo, scale, 9, 6)
			si := it.top_cx - it.bot_cx
			sr := reset.top_cx - reset.bot_cx
			testing.expectf(t, si - sr >= 0.5 * scale, "23 slant italic=%v reset=%v tol=%v", si, sr, 0.5 * scale)
			fmt.printf("emphasis_e7_sgr23 scale=%v slant_it=%v slant_reset=%v tol=%v\n", scale, si, sr, 0.5 * scale)
		}
	}

	// Equal-color alternating flags: bold pairs outweigh plain pairs, gaps stay plain.
	{
		geo, f := locate(&g, "xx MMMMMMMM tailalt")
		if testing.expect(t, f, "alternating row located") {
			b1 := e7_measure(&g, img, geo, scale, 3, 2)
			p1 := e7_measure(&g, img, geo, scale, 5, 2)
			b2 := e7_measure(&g, img, geo, scale, 7, 2)
			p2 := e7_measure(&g, img, geo, scale, 9, 2)
			testing.expectf(t, b1.mass > p1.mass * 1.02 && b2.mass > p2.mass * 1.02, "alternating bold %v/%v plain %v/%v tol=plus2pct", b1.mass, b2.mass, p1.mass, p2.mass)
			testing.expectf(t, abs(p1.mass - p2.mass) <= plain_mass * 0.15, "plain gaps %v vs %v tol=15pct-of-6M", p1.mass, p2.mass)
			fmt.printf("emphasis_e7_alternating scale=%v b1=%v p1=%v b2=%v p2=%v\n", scale, b1.mass, p1.mass, b2.mass, p2.mass)
		}
	}

	// Blink: off hides only the blinking rows and reshapes exactly those rows.
	// The tailbu row also carries underline+strike: blink-off hides its
	// decorations too, blink-on brings glyphs and decorations back.
	{
		below_glyph :: proc(g: ^Rig, geo: Row_Geo, scale: f64) -> Box {
			b := neighbor_box(g, geo, scale, 3, 6)
			return Box{b.l, b.t + int((g.v.row_h - ROW_GAP) * scale) - int(3 * scale), b.r, b.b}
		}
		geo, f := locate(&g, "xx MMMMMM tailbl")
		bgeo, bf := locate(&g, "xx MMMMMM tailbu")
		if testing.expect(t, f && bf, "blink rows located") {
			on := e7_measure(&g, img, geo, scale, 3, 6)
			testing.expect(t, on.mass > 0)
			bu_on := e7_measure(&g, img, bgeo, scale, 3, 6)
			testing.expectf(t, bu_on.mass > 0, "blink+underline/strike on mass %v", bu_on.mass)
			testing.expectf(t, count(img, below_glyph(&g, bgeo, scale), not_bg) > 0, "blink-off row decoration ink while on scale=%v", scale)
			shaped := g.v.stats.rows_shaped
			g.v.blink_on = false
			off_img, ok2 := render(t, &g, LW, LH, scale)
			if testing.expect(t, ok2) {
				// The blink toggle rebuilds (and frees) the blink row entries,
				// so re-locate them instead of measuring through stale geos.
				geo_off, fo := locate(&g, "xx MMMMMM tailbl")
				bgeo_off, bfo := locate(&g, "xx MMMMMM tailbu")
				plain_off, fp := locate(&g, "xx MMMMMM tail p")
				if testing.expect(t, fo && bfo && fp) {
					off := e7_measure(&g, off_img, geo_off, scale, 3, 6)
					testing.expect_value(t, off.mass, 0.0)
					bu_off := e7_measure(&g, off_img, bgeo_off, scale, 3, 6)
					testing.expect_value(t, bu_off.mass, 0.0)
					testing.expect_value(t, count(off_img, below_glyph(&g, bgeo_off, scale), not_bg), 0)
					// Exactly the two blink rows (tailbl, tailbu) reshape.
					testing.expect_value(t, g.v.stats.rows_shaped - shaped, u64(2))
					p_now := e7_measure(&g, off_img, plain_off, scale, 3, 6)
					testing.expectf(t, abs(p_now.mass - plain_mass) <= plain_mass * 0.02, "plain row untouched by blink off: %v vs %v tol=2pct", p_now.mass, plain_mass)
					fmt.printf("emphasis_e7_blink scale=%v on=%v off=%v bu_on=%v bu_off=%v plain=%v shaped_delta=%d tol=2rows\n", scale, on.mass, off.mass, bu_on.mass, bu_off.mass, p_now.mass, g.v.stats.rows_shaped - shaped)
				}
			}
			g.v.blink_on = true
			back, ok3 := render(t, &g, LW, LH, scale)
			if testing.expect(t, ok3) {
				geo_on, fon := locate(&g, "xx MMMMMM tailbl")
				bgeo_on, bfon := locate(&g, "xx MMMMMM tailbu")
				if testing.expect(t, fon && bfon) {
					again := e7_measure(&g, back, geo_on, scale, 3, 6)
					testing.expectf(t, abs(again.mass - on.mass) <= on.mass * 0.02, "blink restored %v vs %v tol=2pct", again.mass, on.mass)
					bu_again := e7_measure(&g, back, bgeo_on, scale, 3, 6)
					testing.expectf(t, abs(bu_again.mass - bu_on.mass) <= bu_on.mass * 0.02, "blink+decoration restored %v vs %v tol=2pct", bu_again.mass, bu_on.mass)
					testing.expectf(t, count(back, below_glyph(&g, bgeo_on, scale), not_bg) > 0, "blink+decoration ink restored scale=%v", scale)
				}
			}
		}
	}

	// Concealed: neither glyph nor underline/strike ink; unconcealed row keeps them.
	{
		cgeo, cf := locate(&g, "xx MMMMMM tailcn")
		ugeo, uf := locate(&g, "xx MMMMMM tailus")
		if testing.expect(t, cf && uf, "conceal/underline rows located") {
			cn := e7_measure(&g, img, cgeo, scale, 3, 6)
			testing.expect_value(t, cn.mass, 0.0)
			us := e7_measure(&g, img, ugeo, scale, 3, 6)
			testing.expectf(t, us.mass > 0, "underline/strike row mass %v", us.mass)
			// Decoration ink below the glyph band: present for ugeo, absent for cgeo.
			below :: proc(g: ^Rig, geo: Row_Geo, scale: f64) -> Box {
				b := neighbor_box(g, geo, scale, 3, 6)
				return Box{b.l, b.t + int((g.v.row_h - ROW_GAP) * scale) - int(3 * scale), b.r, b.b}
			}
			testing.expectf(t, count(img, below(&g, ugeo, scale), not_bg) > 0, "underline ink below glyphs scale=%v", scale)
			testing.expect_value(t, count(img, below(&g, cgeo, scale), not_bg), 0)
			fmt.printf("emphasis_e7_conceal scale=%v concealed=%v decorated=%v\n", scale, cn.mass, us.mass)
		}
	}

	// A span crossing LF styles the continuation row (bold+italic slant+weight).
	{
		geo, f := locate(&g, "xx MMMMMMMMMMMM tailx")
		if testing.expect(t, f, "cross-LF row located") {
			cross := e7_measure(&g, img, geo, scale, 3, 12)
			sp := cross.top_cx - cross.bot_cx
			plain_st := e7_measure(&g, img, plain_geo, scale, 3, 6)
			sp_plain := plain_st.top_cx - plain_st.bot_cx
			// 12 styled glyphs vs the 6-glyph plain control: per-glyph bold
			// weight alone (~1.46x) puts the total near 2.9x; require >2x.
			testing.expectf(t, cross.mass > plain_mass * 2.0, "cross-LF bold mass %v vs plain6 %v tol=2x", cross.mass, plain_mass)
			testing.expectf(t, sp - sp_plain >= 0.5 * scale, "cross-LF italic slant %v vs %v tol=%v", sp, sp_plain, 0.5 * scale)
			fmt.printf("emphasis_e7_crosslf scale=%v mass=%v slant=%v plain_slant=%v\n", scale, cross.mass, sp, sp_plain)
		}
	}

	// Canonical hit round trips on the four base emphasis rows.
	for needle in ([2]string{"xx MMMMMM tail p", "xx MMMMMMMMMMMM tail22"}) {
		geo, f := locate(&g, needle)
		if !testing.expect(t, f) {return}
		prev_x := -1.0
		for k in 0 ..= len(needle) {
			cx := caret_x(geo.e, k)
			if k == 0 || cx != prev_x {
				hit, herr := text.hit_test(&geo.e.line, cx)
				testing.expectf(t, herr == .None && hit.byte_offset == src_to_disp(&geo.e.layout, k), "hit round trip %q k=%d hit=%d want=%d err=%v tol=exact", needle, k, hit.byte_offset, src_to_disp(&geo.e.layout, k), herr)
			}
			prev_x = cx
		}
	}

	// Selection alone adds no shaping or raster work.
	{
		geo, f := locate(&g, "xx MMMMMM tail p")
		if testing.expect(t, f) {
			before := g.v.stats
			term.session_select(&g.s, geo.off + 3, geo.off + 9)
			sel_img, ok2 := render(t, &g, LW, LH, scale)
			if testing.expect(t, ok2) {
				testing.expect_value(t, g.v.stats.rows_shaped, before.rows_shaped)
				testing.expect_value(t, g.v.stats.rows_rasterized, before.rows_rasterized)
				testing.expect_value(t, g.v.stats.sprites_made, before.sprites_made)
				b := neighbor_box(&g, geo, scale, 3, 6)
				testing.expectf(t, count(sel_img, b, bluish) > 5, "selection fill scale=%v", scale)
				fmt.printf("emphasis_e7_selection_only scale=%v shaped_delta=0 raster_delta=0 box=%v\n", scale, b)
			}
			term.session_select(&g.s, term.session_len(&g.s), term.session_len(&g.s))
		}
	}

	// Overhang vs scrolled crop on the wide italic row (90 glyphs, wider than
	// the viewport): the sample's ink extent relative to its caret box is
	// invariant under an actual horizontal scroll. The scroll offset must
	// survive encode (scroll_x stays 24, box shifts left) before any reset.
	{
		run := strings.repeat("M", 90, context.temp_allocator)
		geo, f := locate(&g, run)
		if testing.expect(t, f, "overhang wide row located") {
			// Sample well inside the run (glyphs 30..36) so neither crop clips it.
			base_box := neighbor_box(&g, geo, scale, 30, 6)
			f0, l0 := e7_ink_extent(img, base_box)
			base := measure(img, base_box)
			testing.expect(t, base.mass > 0 && f0 >= 0)
			g.v.scroll_x = 24
			scrolled, ok2 := render(t, &g, LW, LH, scale)
			if testing.expect(t, ok2) {
				testing.expectf(t, g.v.scroll_x == 24, "scroll_x survived encode: %v tol=exact24", g.v.scroll_x)
				geo2, f2 := locate(&g, run)
				if testing.expect(t, f2, "overhang row re-located scrolled") {
					sb := neighbor_box(&g, geo2, scale, 30, 6)
					f1, l1 := e7_ink_extent(scrolled, sb)
					now := measure(scrolled, sb)
					testing.expectf(t, sb.l < base_box.l, "scrolled box shifted left: sb_l=%d base_l=%d", sb.l, base_box.l)
					testing.expectf(t, abs((base_box.l - sb.l) - int(24 * scale)) <= 2, "box shift %d vs %d tol=2px", base_box.l - sb.l, int(24 * scale))
					testing.expectf(t, abs((f0 - base_box.l) - (f1 - sb.l)) <= 1, "left overhang %d vs %d tol=1px", f0 - base_box.l, f1 - sb.l)
					testing.expectf(t, abs((l0 - base_box.l) - (l1 - sb.l)) <= 1, "right overhang %d vs %d tol=1px", l0 - base_box.l, l1 - sb.l)
					testing.expectf(t, abs(now.mass - base.mass) <= base.mass * 0.02, "scrolled mass %v vs %v tol=2pct", now.mass, base.mass)
					fmt.printf("emphasis_e7_overhang scale=%v base=[%d,%d] scrolled=[%d,%d] box_l=%d sb_l=%d scroll_x=%v tol=1px mass=%v/%v\n", scale, f0, l0, f1, l1, base_box.l, sb.l, g.v.scroll_x, base.mass, now.mass)
				}
			}
			g.v.scroll_x = 0
		}
	}
}

@(test)
gpu_emphasis_matrix_1x :: proc(t: ^testing.T) { check_emphasis_matrix(t, 1) }

@(test)
gpu_emphasis_matrix_2x :: proc(t: ^testing.T) { check_emphasis_matrix(t, 2) }
