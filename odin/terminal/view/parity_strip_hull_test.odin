#+test
#+build darwin
package terminal_view

import "core:strings"
import "core:testing"
import text "../../../vendor/gekko/text"

// The selected byte hull must include every intersecting visual island,
// including a secondary bidi caret and intervals touching the crop edge.
@(test)
parity_strip_hull_bidi_and_edges :: proc(t: ^testing.T) {
	stops := []text.Stop{
		{byte_offset = 0, primary = 0},
		{byte_offset = 1, primary = 10},
		{byte_offset = 3, primary = 90, secondary = 15, has_secondary = true},
		{byte_offset = 4, primary = 100},
		{byte_offset = 5, primary = 5},
		{byte_offset = 6, primary = 0},
	}
	cases := []struct {left, right: f64, first, last: int}{
		{12, 13, 1, 4},
		{100, 100, 2, 4},
		{101, 120, -1, -1},
		{-10, -1, -1, -1},
	}
	for c in cases {
		first, last := strip_hull(stops, c.left, c.right)
		testing.expect_value(t, first, c.first)
		testing.expect_value(t, last, c.last)
	}
	first, last := strip_hull(stops[:1], 0, 100)
	testing.expect(t, first == -1 && last == -1)
}

// Crop alignment must preserve both bidi caret positions and byte offsets;
// an exactly one-pixel displacement is allowed, but a larger one is not.
@(test)
parity_strip_alignment_secondary_and_tolerance :: proc(t: ^testing.T) {
 full := []text.Stop{
  {byte_offset = 10, primary = 20, secondary = 25, has_secondary = true},
  {byte_offset = 12, primary = 30},
 }
 part := []text.Stop{
  {byte_offset = 0, primary = 5, secondary = 10, has_secondary = true},
  {byte_offset = 2, primary = 15},
 }
 testing.expect(t, aligned_strip(full, part, 0, 1, 10, 2, 0, 30))
 testing.expect(t, aligned_strip(full, part, 0, 1, 10, 2, 0, 31))
 testing.expect(t, !aligned_strip(full, part, 0, 1, 10, 2, 0, 31.01))
 part[0].secondary = 11
 testing.expect(t, !aligned_strip(full, part, 0, 1, 10, 2, 0, 30))
 part[0].secondary = 10
 part[1].byte_offset = 3
 testing.expect(t, !aligned_strip(full, part, 0, 1, 10, 2, 0, 30))
 part[1].byte_offset = 2
 part[0].has_secondary = false
 testing.expect(t, !aligned_strip(full, part, 0, 1, 10, 2, 0, 30))
}

// Over-budget refusal on the real build_strip path: a shaped line whose two
// Hebrew islands sit at opposite ends of a >256 KiB run has a byte hull wider
// than STRIP_BYTE_LIMIT for any strip covering both islands. build_strip
// must refuse before rasterizing, leaving the slot untouched, while the
// hull helper itself spans both islands. The intervening bulk is extended
// grapheme clusters (one caret stop each, see vs16_cluster in
// strips_test.odin): full-line shaping is quadratic in stops (measured in
// parity/implementation.md), and a plain glyph-per-stop run of this byte
// length cannot shape inside the verify gate's time budget.
@(test)
parity_strip_hull_over_budget_refusal_real_line :: proc(t: ^testing.T) {
	cl := vs16_cluster(16000) // 48,001 bytes, one stop interval
	mid := strings.concatenate({cl, cl, cl, cl, cl, cl}, context.temp_allocator)
	s := strings.concatenate({"שלום", mid, "שלום"}, context.temp_allocator)
	testing.expect(t, len(s) > STRIP_BYTE_LIMIT)
	full: text.Line
	if !testing.expect(t, text.line_init(&full, s, FONT_FAMILY, FONT_SIZE) == .None) {return}
	defer text.line_destroy(&full)
	stops := text.line_stops(&full)
	first, last := strip_hull(stops, -32, text.line_metrics(&full).advance + 32)
	testing.expectf(t, first == 0 && stops[last].byte_offset - stops[first].byte_offset > STRIP_BYTE_LIMIT,
		"hull spans both islands: first=%d last=%d bytes=%d limit=%d", first, last, stops[last].byte_offset - stops[first].byte_offset, STRIP_BYTE_LIMIT)
	v := View{allocator = context.allocator, scale = {1, 1}}
	e := Row_Entry{line = full}
	e.layout.disp = make([dynamic]u8, 0, len(s), context.temp_allocator)
	append(&e.layout.disp, ..transmute([]u8)s)
	slot: Strip
	// A strip covering the whole line (both islands plus the intervening run)
	// exceeds the byte budget: refusal, no raster, slot untouched.
	ok := build_strip(&v, &e, &slot, 0, 0, 3_000_000)
	testing.expectf(t, !ok, "over-budget hull must refuse")
	testing.expect(t, slot.sprite.texture == nil && slot.from == 0 && slot.to == 0 && slot.pen_x == 0)
}
