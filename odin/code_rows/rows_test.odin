#+test
package emaki_code_rows

import "core:math/rand"
import "core:slice"
import "core:testing"

// Cells of width 10 for a string: a space is a space cluster.
@(private = "file")
ten :: proc(s: string) -> (out: [dynamic]Cell) {
	for r, i in s {append(&out, Cell{f64(10 * i), f64(10 * (i + 1)), r == ' '})}
	return
}

@(private = "file")
broke :: proc(t: ^testing.T, text: string, width: f64, want: []int, loc := #caller_location) {
	cells := ten(text)
	defer delete(cells)
	out: [dynamic]int
	defer delete(out)
	testing.expect_value(t, breaks(cells[:], width, &out), Error.None, loc)
	testing.expectf(t, slice.equal(out[:], want), "%q at %v: got %v want %v", text, width, out[:], want, loc = loc)
}

@(test)
breaks_by_hand :: proc(t: ^testing.T) {
	broke(t, "ab cd ef", 50, {0, 6, 8})
	broke(t, "ab cd ef", 20, {0, 3, 6, 8})
	broke(t, "ab cdef", 50, {0, 3, 7}) // back to the word start, not at the overflow
	broke(t, "    abc", 60, {0, 6, 7})
	broke(t, "abcdef", 25, {0, 2, 4, 6})
	broke(t, "a", 5, {0, 1})
	broke(t, "", 50, {0, 0})
}

@(test)
breaks_hang_spaces :: proc(t: ^testing.T) {
	broke(t, "ab     c", 20, {0, 7, 8})
}

// The three Lean properties written as a quadratic search.
@(private = "file")
naive :: proc(cells: []Cell, width: f64) -> (out: [dynamic]int) {
	n := len(cells)
	append(&out, 0)
	a := 0
	for a < n {
		e := -1
		for i in a + 1 ..< n {
			if !cells[i].space && !(cells[i].right - cells[a].left <= width) {
				e = i
				break
			}
		}
		if e < 0 {break}
		b := e
		for c := e; c > a; c -= 1 {
			if cells[c].space || !cells[c - 1].space {continue}
			occupied := false
			for k in a ..< c {
				if !cells[k].space {occupied = true}
			}
			if occupied {
				b = c
				break
			}
		}
		append(&out, b)
		a = b
	}
	append(&out, n)
	return
}

@(test)
breaks_match_a_naive_oracle :: proc(t: ^testing.T) {
	rand.reset(0x5ee0_c0de)
	out: [dynamic]int
	defer delete(out)
	cells: [dynamic]Cell
	defer delete(cells)
	for round in 0 ..< 10_000 {
		clear(&cells)
		x := 0.0
		for _ in 0 ..< rand.int_max(31) {
			w := f64(1 + rand.int_max(12))
			append(&cells, Cell{x, x + w, rand.int_max(3) == 0})
			x += w
		}
		width := f64(rand.int_max(60))
		if !testing.expect_value(t, breaks(cells[:], width, &out), Error.None) {return}
		want := naive(cells[:], width)
		defer delete(want)
		if !testing.expectf(t, slice.equal(out[:], want[:]), "round %d width %v: got %v want %v", round, width, out[:], want[:]) {return}
	}
}

@(test)
row_owner_at_a_break :: proc(t: ^testing.T) {
	lines := []int{0, 6, 8}
	testing.expect_value(t, row_of(lines, 0), 0)
	testing.expect_value(t, row_of(lines, 5), 0)
	testing.expect_value(t, row_of(lines, 6), 1)
	testing.expect_value(t, row_of(lines, 8), 1)
	testing.expect_value(t, row_at(0, 18, 3), 0)
	testing.expect_value(t, row_at(18, 18, 3), 1)
	testing.expect_value(t, row_at(999, 18, 3), 2)
	testing.expect_value(t, row_at(-4, 18, 3), 0)
}
