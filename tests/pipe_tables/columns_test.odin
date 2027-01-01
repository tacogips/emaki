#+test
package pipe_tables_test

import "core:testing"
import mk "../../odin/markup"
import mv "../../odin/markup_view"

@(test)
columns_share_the_pane :: proc(t: ^testing.T) {
	widths := [3]i64{100, 400, 400}
	out: [3]i64
	for c in ([4]struct{pane: i64, want: [3]i64}{
		{600, {100, 250, 250}}, {601, {100, 251, 250}}, {599, {100, 250, 249}}, {900, {100, 400, 400}},
	}) {
		testing.expect(t, mv.share_units(widths[:], c.pane, out[:]))
		testing.expect_value(t, out, c.want)
	}
	large := [2]i64{6400, 6400}
	testing.expect(t, !mv.share_columns(large[:], 3071, out[:2]))
	testing.expect(t, mv.share_columns(large[:], 3072, out[:2]))
	testing.expect(t, out[0] == 1536 && out[1] == 1536)
	// Direct search is independent of the binary-search implementation.
	for n in 1 ..= 4 {
		for code in 0 ..< (1 << uint(3 * n)) {
			values, result, expected: [4]i64
			total: i64
			for i in 0 ..< n {
				values[i] = i64((code >> uint(i * 3)) & 7)
				total += values[i]
			}
			for pane in i64(0) ..= total + 1 {
				left := pane
				expected = {}
				for cap in i64(1) ..= 7 {
					for v, i in values[:n] {
						if v >= cap && left > 0 {expected[i] += 1; left -= 1}
					}
				}
				if !testing.expect(t, mv.share_units(values[:n], pane, result[:n]) && result == expected) {return}
			}
		}
	}
}

@(test)
caller_text_makes_a_view :: proc(t: ^testing.T) {
	v: mv.View
	defer mv.destroy(&v)
	s := "outside\n> a    日本\nx    "
	cells := [4]mv.Cell{{10, 11}, {15, 21}, {22, 23}, {27, 27}}
	rows := [2]mv.Placed_Row{{1, 8, cells[:2]}, {2, 22, cells[2:]}}
	tables := [1]mv.Placed_Table{{2, nil, rows[:]}}
	testing.expect_value(t, mv.init_tables(&v, s, tables[:], context.allocator), mv.Error.None)
	testing.expect_value(t, mv.text(&v), s)
	testing.expect(t, len(v.rows) == 2 && len(v.cells) == 4 && len(v.shifts) == 0)
}

@(test)
bad_places_are_refused :: proc(t: ^testing.T) {
	for ranges in ([6][2]mv.Cell{
		{{0, 2}, {5, 8}}, {{0, 1}, {6, 8}}, {{0, 1}, {5, 7}},
		{{0, 1}, {5, 9}}, {{2, 1}, {5, 8}}, {{0, 1}, {0, 8}},
	}) {
		v: mv.View
		defer mv.destroy(&v)
		cells := ranges
		row := [1]mv.Placed_Row{{0, 0, cells[:]}}
		table := [1]mv.Placed_Table{{2, nil, row[:]}}
		testing.expect_value(t, mv.init_tables(&v, "a    日", table[:], context.allocator), mv.Error.Invalid)
	}
}

@(test)
view_rolls_back_every_refused_allocation :: proc(t: ^testing.T) {
	tab: mk.Pipe_Table
	defer mk.pipe_table_destroy(&tab)
	if !read(t, &tab, SAMPLE) {return}
	cells := [2]mv.Cell{{0, 1}, {5, 8}}
	row := [1]mv.Placed_Row{{0, 0, cells[:]}}
	table := [1]mv.Placed_Table{{2, nil, row[:]}}
	for mode in 0 ..< 2 {
		success := false
		for n in 1 ..< 1000 {
			// lifetime: f stays alive through construction and destruction.
			f := Fail{n, 0, context.allocator}
			v: mv.View
			e := mv.init_tables(&v, "a    日", table[:], {fail_alloc, &f}) if mode == 0 else
				mv.init_pipe_table(&v, &tab, {}, {fail_alloc, &f})
			if e == .None {
				mv.destroy(&v)
				success = true
				break
			}
			if !testing.expectf(t, e == .Out_Of_Memory && !v.ready, "allocation %d: %v", n, e) {return}
		}
		testing.expect(t, success)
	}
}
