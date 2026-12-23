#+test
package document_view

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "../heightmap"
import "../stream"

// numbered builds "0\n1\n...\n{n-1}" (n lines).
numbered :: proc(n: int) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	for i in 0 ..< n {
		if i > 0 {
			strings.write_byte(&b, '\n')
		}
		fmt.sbprintf(&b, "%d", i)
	}
	return strings.to_string(b)
}

@(test)
anchor_follows_entry_after_earlier_entry_grows :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	one := [2]stream.Entry_View{{id = 1, role = .Assistant, content = "first", streaming = true}, {id = 2, role = .User, content = "visible\nsecond\nthird\nfourth"}}
	v := open_entries(t, one[:])
	defer destroy(&v)
	testing.expect_value(t, set_viewport_height(&v, 20), Error.None)
	ls, _ := line_start(&v, 1)
	testing.expect_value(t, scroll_to(&v, ls + 2), Error.None)
	top, _ := scroll_top(&v)
	testing.expect_value(t, top, f32(22))
	grown := [2]stream.Entry_View{{id = 1, role = .Assistant, content = "first\nnew", streaming = true}, one[1]}
	testing.expect_value(t, refresh_entries(&v, grown[:], 1), Error.None)
	ls2, _ := line_start(&v, 2)
	top, _ = scroll_top(&v)
	testing.expect_value(t, top, ls2 + 2)
	// the correction is pending until a stable final measure
	g := generation(&v)
	needs, g2, err := measure(&v, g, nil, true)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, needs, false)
	testing.expect_value(t, g2, g)
	top, _ = scroll_top(&v)
	testing.expect_value(t, top, ls2 + 2)
}

@(test)
scroll_position_queries_are_value_reads :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	entries := [2]stream.Entry_View{{id = 4, content = "a\nb"}, {id = 9, content = "c\nd\ne"}}
	v := open_entries(t, entries[:])
	defer destroy(&v)
	testing.expect_value(t, set_viewport_height(&v, 20), Error.None)
	g := generation(&v)
	waiting, pending := pending_anchor(&v)
	testing.expect(t, pending)
	id, rel, found := entry_at_line(&v, 3)
	testing.expect(t, found && id == 9 && rel == 1)
	first, count, known := entry_extent(&v, 9)
	testing.expect(t, known && first == 2 && count == 3)
	_, _, known = entry_extent(&v, 5)
	testing.expect(t, !known)
	again, still := pending_anchor(&v)
	testing.expect(t, still && again == waiting)
	testing.expect_value(t, generation(&v), g)
	line, placed := anchor_line(true, 2, 3, 7, 0, 5)
	testing.expect(t, placed && line == 4)
	line, placed = anchor_line(false, 0, 0, 0, 7, 5)
	testing.expect(t, placed && line == 4)
	_, placed = anchor_line(false, 0, 0, 0, 0, 0)
	testing.expect(t, !placed)
}

@(test)
bottom_stays_pinned_when_stream_grows :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a := [1]stream.Entry_View{{id = 0, content = numbered(20)}}
	v := open_entries(t, a[:])
	defer destroy(&v)
	_ = set_viewport_height(&v, 40)
	_ = scroll_to(&v, math.inf_f32(1))
	b := [1]stream.Entry_View{{id = 0, content = numbered(30)}}
	testing.expect_value(t, refresh_entries(&v, b[:], 1), Error.None)
	top, _ := scroll_top(&v)
	vh, _ := viewport_height(&v)
	total, _ := total_height(&v)
	testing.expect_value(t, top + vh, total)
}

@(test)
top_line_preserved_by_a_longer_document :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a := [1]stream.Entry_View{{id = 0, content = numbered(20)}}
	v := open_entries(t, a[:])
	defer destroy(&v)
	_ = set_viewport_height(&v, 40)
	l4, _ := line_start(&v, 4)
	_ = scroll_to(&v, l4 + 2)
	top, _ := scroll_top(&v)
	b := [1]stream.Entry_View{{id = 0, content = numbered(35)}}
	testing.expect_value(t, refresh_entries(&v, b[:], 1), Error.None)
	after, _ := scroll_top(&v)
	testing.expect_value(t, after, top)
}

@(test)
missing_entry_falls_back_to_the_absolute_line_and_recovers :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a := [3]stream.Entry_View{{id = 1, content = numbered(5)}, {id = 2, content = numbered(5)}, {id = 3, content = numbered(5)}}
	v := open_entries(t, a[:])
	defer destroy(&v)
	_ = set_viewport_height(&v, 40)
	l7, _ := line_start(&v, 7)
	_ = scroll_to(&v, l7)
	// entry 2 disappears: the original absolute line 7 is used
	b := [2]stream.Entry_View{a[0], a[2]}
	testing.expect_value(t, refresh_entries(&v, b[:], 1), Error.None)
	top, _ := scroll_top(&v)
	testing.expect_value(t, top, l7)
	// it returns before any measure: the pending anchor now finds it again
	testing.expect_value(t, refresh_entries(&v, a[:], 2), Error.None)
	top, _ = scroll_top(&v)
	testing.expect_value(t, top, l7)
}

@(test)
measure_tuples_and_stale_batches :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	g := generation(&v)
	updates := [1]heightmap.Text_Update{{line = 0, height = 80}}
	needs, g2, err := measure(&v, g, updates[:], true)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, needs, true)
	testing.expect_value(t, g2, g + 1)
	// the same complete override set on the next pass is stable
	g3: u64
	needs, g3, err = measure(&v, g2, updates[:], true)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, needs, false)
	testing.expect_value(t, g3, g2)
	// a stale batch is obsolete and changes nothing
	_, cur, serr := measure(&v, g, updates[:], true)
	testing.expect_value(t, serr, Error.Obsolete)
	testing.expect_value(t, cur, g2)
	// invalid batches leave every state intact
	bad := [2]heightmap.Text_Update{{line = 1, height = 30}, {line = 1, height = 40}}
	_, _, berr := measure(&v, g2, bad[:], true)
	testing.expect_value(t, berr, Error.Invalid_Data)
	nan := [1]heightmap.Text_Update{{line = 0, height = math.nan_f32()}}
	_, _, berr = measure(&v, g2, nan[:], true)
	testing.expect_value(t, berr, Error.Invalid_Data)
	range := [1]heightmap.Text_Update{{line = 99, height = 30}}
	_, _, berr = measure(&v, g2, range[:], true)
	testing.expect_value(t, berr, Error.Invalid_Data)
	testing.expect_value(t, generation(&v), g2)
	ls, _ := line_start(&v, 1)
	testing.expect_value(t, ls, f32(80))
	// an empty complete set clears the overrides
	needs, _, _ = measure(&v, g2, nil, true)
	testing.expect_value(t, needs, true)
}

@(test)
viewport_and_scroll_guards :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	g := generation(&v)
	testing.expect_value(t, set_viewport_height(&v, math.nan_f32()), Error.Invalid_Data)
	testing.expect_value(t, set_viewport_height(&v, 0), Error.Invalid_Data)
	testing.expect_value(t, set_viewport_height(&v, -3), Error.Invalid_Data)
	testing.expect_value(t, set_viewport_height(&v, math.inf_f32(1)), Error.Invalid_Data)
	testing.expect_value(t, scroll_to(&v, math.nan_f32()), Error.Invalid_Data)
	testing.expect_value(t, generation(&v), g)
	// equal height does nothing; a change advances once
	cur, _ := viewport_height(&v)
	testing.expect_value(t, set_viewport_height(&v, cur), Error.None)
	testing.expect_value(t, generation(&v), g)
	testing.expect_value(t, set_viewport_height(&v, 25), Error.None)
	testing.expect_value(t, generation(&v), g + 1)
	// The old viewport was larger than the document, so the capture was
	// bottom-pinned: the scroll is now the new maximum (60 - 25 = 35).
	top, _ := scroll_top(&v)
	testing.expect_value(t, top, f32(35))
	// negative infinity clamps to zero and changes the scroll once
	testing.expect_value(t, scroll_to(&v, math.inf_f32(-1)), Error.None)
	top, _ = scroll_top(&v)
	testing.expect_value(t, top, f32(0))
	testing.expect_value(t, generation(&v), g + 2)
	// the same scroll again changes nothing
	testing.expect_value(t, scroll_to(&v, math.inf_f32(-1)), Error.None)
	testing.expect_value(t, generation(&v), g + 2)
}
