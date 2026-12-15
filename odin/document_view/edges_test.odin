#+test
package document_view

import "core:math"
import "core:testing"
import "../decor"
import "../heightmap"
import "../rich"
import "../stream"

// Edge cases named by design.md: exact f32 equality for needs_reprepaint (no
// EPSILON tolerance), the bottom threshold at top + viewport >= total - 0.5,
// deletion of an entry ahead of the anchor, and overlapping rich marks.

// next_up / next_down move a finite positive f32 by exactly one ulp.
next_up :: proc(x: f32) -> f32 {
	return transmute(f32)(transmute(u32)x + 1)
}

next_down :: proc(x: f32) -> f32 {
	return transmute(f32)(transmute(u32)x - 1)
}

@(test)
sub_epsilon_height_change_still_needs_reprepaint :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a := [1]stream.Entry_View{{id = 0, content = numbered(3)}}
	v := open_entries(t, a[:])
	defer destroy(&v)
	testing.expect_value(t, set_viewport_height(&v, 20), Error.None)

	g := generation(&v)
	first := [1]heightmap.Text_Update{{line = 0, height = 0.5}}
	needs, g1, err := measure(&v, g, first[:], true)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, needs)
	testing.expect_value(t, g1, g + 1)

	// A one-ulp change of an override differs by far less than the map's
	// EPSILON, yet it is a different map: the result is exact, not tolerant.
	bumped := next_up(f32(0.5))
	testing.expect(t, bumped > 0.5)
	testing.expect(t, bumped - 0.5 < heightmap.EPSILON)
	second := [1]heightmap.Text_Update{{line = 0, height = bumped}}
	g2, g3: u64
	needs, g2, err = measure(&v, g1, second[:], true)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, needs)
	testing.expect_value(t, g2, g1 + 1)

	// the identical complete set is stable and the pending correction ends
	needs, g3, err = measure(&v, g2, second[:], true)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !needs)
	testing.expect_value(t, g3, g2)
}

@(test)
bottom_threshold_is_half_a_pixel_inclusive :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// 5 lines of 20px: total 100, viewport 20, max scroll 80. A top of 79.5
	// satisfies top + viewport == total - 0.5 exactly (pinned); one ulp
	// below does not (anchored by line).
	a := [1]stream.Entry_View{{id = 0, content = numbered(5)}}
	b := [1]stream.Entry_View{{id = 0, content = numbered(8)}}
	for pinned in ([2]bool{true, false}) {
		v := open_entries(t, a[:])
		testing.expect_value(t, set_viewport_height(&v, 20), Error.None)
		total, _ := total_height(&v)
		testing.expect_value(t, total, f32(100))
		start := f32(79.5)
		if !pinned {
			start = next_down(start)
		}
		testing.expect_value(t, scroll_to(&v, start), Error.None)
		top, _ := scroll_top(&v)
		testing.expect_value(t, top, start)
		testing.expect_value(t, refresh_entries(&v, b[:], 1), Error.None)
		top, _ = scroll_top(&v)
		if pinned {
			total, _ = total_height(&v)
			testing.expect_value(t, top, total - 20) // followed the new bottom
		} else {
			testing.expect_value(t, top, start) // kept its line and offset
		}
		destroy(&v)
	}
}

@(test)
anchor_survives_deletion_of_an_earlier_entry :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	c := [3]stream.Entry_View{{id = 1, content = numbered(5)}, {id = 2, content = numbered(5)}, {id = 3, content = numbered(5)}}
	v := open_entries(t, c[:])
	defer destroy(&v)
	testing.expect_value(t, set_viewport_height(&v, 20), Error.None)
	// entry 3, relative line 2 (absolute line 12)
	l12, _ := line_start(&v, 12)
	testing.expect_value(t, scroll_to(&v, l12), Error.None)
	// entry 1 is deleted: entry 3 now starts at line 5 and keeps its local line
	d := [2]stream.Entry_View{c[1], c[2]}
	testing.expect_value(t, refresh_entries(&v, d[:], 1), Error.None)
	l7, _ := line_start(&v, 7)
	top, _ := scroll_top(&v)
	testing.expect_value(t, top, l7)
	e, ok := entry(&v, 3)
	testing.expect(t, ok)
	testing.expect_value(t, e.first_line, uint(5))
	_, gone := entry(&v, 1)
	testing.expect(t, !gone)
}

@(test)
overlapping_rich_marks_keep_store_order_and_independent_fields :: proc(t: ^testing.T) {
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	ok1, _ := rich.add_span(&store, rich.Rich_Span{from = 0, to = 3, bold = {true, true}}, 4)
	ok2, _ := rich.add_span(&store, rich.Rich_Span{from = 1, to = 4, italic = {true, true}}, 4)
	testing.expect(t, ok1 && ok2)
	v := open(t)
	defer destroy(&v)
	_, err := set_source(&v, Rich_Source{text = "abcd", store = &store})
	testing.expect_value(t, err, Error.None)
	c, _ := mark_count(&v, .Rich)
	testing.expect_value(t, c, uint(2))
	m0, ok := mark_at(&v, .Rich, 0)
	testing.expect(t, ok)
	m1, ok1b := mark_at(&v, .Rich, 1)
	testing.expect(t, ok1b)
	// store order is preserved and each mark carries only its own fields, so
	// the later span's absent weight never erases the earlier bold
	testing.expect_value(t, m0.from, uint(0))
	testing.expect_value(t, m0.to, uint(3))
	testing.expect_value(t, m1.from, uint(1))
	testing.expect_value(t, m1.to, uint(4))
	w0, w0ok := m0.style.weight.?
	testing.expect(t, w0ok)
	testing.expect_value(t, w0, decor.Font_Weight.Bold)
	testing.expect(t, m0.style.font_style == nil)
	testing.expect(t, m1.style.weight == nil)
	s1, s1ok := m1.style.font_style.?
	testing.expect(t, s1ok)
	testing.expect_value(t, s1, decor.Font_Style.Italic)
	// a search layer keeps its own owner on top of both
	n, _ := search(&v, "bc")
	testing.expect_value(t, n, uint(1))
	c, _ = mark_count(&v, .Rich)
	testing.expect_value(t, c, uint(2))
}

@(test)
nan_scroll_and_infinite_scroll_clamp_through_the_engine :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a := [1]stream.Entry_View{{id = 0, content = numbered(20)}}
	v := open_entries(t, a[:])
	defer destroy(&v)
	testing.expect_value(t, set_viewport_height(&v, 40), Error.None)
	g := generation(&v)
	testing.expect_value(t, scroll_to(&v, math.nan_f32()), Error.Invalid_Data)
	testing.expect_value(t, generation(&v), g)
	testing.expect_value(t, scroll_to(&v, math.inf_f32(-1)), Error.None)
	top, _ := scroll_top(&v)
	testing.expect_value(t, top, f32(0))
}
