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
import "core:testing"
import "../../document"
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
