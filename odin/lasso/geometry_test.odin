#+test
package lasso

import "core:testing"

// Expected values come from the Rust tests, from inclusive interval
// arithmetic and from hand-worked geometry, not from the implementation.

@(test)
rust_overlap_cases :: proc(t: ^testing.T) {
	testing.expect(t, overlaps([]Point{{1, 1}, {2, 1}, {1, 2}}, Box{0, 0, 100, 100}))
	testing.expect(t, overlaps([]Point{{0, 0}, {30, 0}, {30, 30}, {0, 30}}, Box{10, 10, 20, 20}))
	testing.expect(t, overlaps([]Point{{-10, -9}, {-9, -10}, {30, 29}, {29, 30}}, Box{0, 0, 20, 20}))
	testing.expect(t, !overlaps([]Point{{30, 30}, {40, 30}, {40, 40}}, Box{0, 0, 20, 20}))
	testing.expect(t, overlaps([]Point{{min(i32), min(i32)}, {max(i32), min(i32)}, {max(i32), max(i32)}}, Box{0, 0, 1, 1}))
}

@(test)
short_polygons_never_overlap :: proc(t: ^testing.T) {
	box := Box{-10, -10, 10, 10}
	testing.expect(t, !overlaps(nil, box))
	testing.expect(t, !overlaps([]Point{{0, 0}}, box))
	testing.expect(t, !overlaps([]Point{{0, 0}, {1, 1}}, box))
	testing.expect(t, overlaps([]Point{{0, 0}, {1, 1}, {2, 2}}, box)) // three samples are enough
}

// Exhaust every ordered rectangle polygon against every ordered box on a
// small signed grid, including zero-width and zero-height cases. The closed
// shapes intersect exactly when both axis intervals intersect inclusively.
@(test)
grid_matches_inclusive_interval_intersection :: proc(t: ^testing.T) {
	lo :: -2
	hi :: 2
	bad := 0
	for px0 in lo ..= hi {
		for px1 in px0 ..= hi {
			for py0 in lo ..= hi {
				for py1 in py0 ..= hi {
					poly := []Point {
						{i32(px0), i32(py0)},
						{i32(px1), i32(py0)},
						{i32(px1), i32(py1)},
						{i32(px0), i32(py1)},
					}
					for bx0 in lo ..= hi {
						for bx1 in bx0 ..= hi {
							for by0 in lo ..= hi {
								for by1 in by0 ..= hi {
									want := px0 <= bx1 && bx0 <= px1 && py0 <= by1 && by0 <= py1
									got := overlaps(poly, Box{i32(bx0), i32(by0), i32(bx1), i32(by1)})
									if got != want {
										bad += 1
									}
								}
							}
						}
					}
				}
			}
		}
	}
	testing.expect_value(t, bad, 0)
}

@(test)
inclusive_touch_cases :: proc(t: ^testing.T) {
	tri := []Point{{0, 0}, {10, 0}, {10, 10}}
	testing.expect(t, overlaps(tri, Box{10, 10, 12, 12})) // vertex touch
	testing.expect(t, overlaps(tri, Box{10, 3, 14, 4})) // edge x = 10
	testing.expect(t, overlaps(tri, Box{-5, 0, 0, 0})) // zero-height box at a vertex
	testing.expect(t, !overlaps(tri, Box{11, 0, 12, 1}))
	testing.expect(t, !overlaps(tri, Box{0, 1, 0, 5})) // above the hypotenuse side, left of it
	// Collinear but disjoint edges.
	testing.expect(t, !overlaps([]Point{{0, 0}, {5, 0}, {0, 5}}, Box{6, 0, 8, 2}))
	// Collinear overlapping edge.
	testing.expect(t, overlaps([]Point{{0, 0}, {5, 0}, {0, 5}}, Box{4, -3, 8, 0}))
	// Point box and line box.
	testing.expect(t, overlaps(tri, Box{5, 2, 5, 2}))
	testing.expect(t, !overlaps(tri, Box{5, 7, 5, 7}))
	testing.expect(t, overlaps(tri, Box{2, 1, 2, 1})) // inside
}

@(test)
closing_edge_concave_and_bow_tie :: proc(t: ^testing.T) {
	// The closing edge (last to first) is the only edge reaching the box.
	testing.expect(t, overlaps([]Point{{0, 0}, {0, 20}, {20, 20}}, Box{9, 9, 11, 11})) // diagonal closes (20,20)->(0,0)
	// U shape: the notch is outside.
	u := []Point{{0, 0}, {10, 0}, {10, 10}, {7, 10}, {7, 3}, {3, 3}, {3, 10}, {0, 10}}
	testing.expect(t, !overlaps(u, Box{4, 5, 6, 8}))
	testing.expect(t, overlaps(u, Box{4, 1, 6, 2}))
	testing.expect(t, overlaps(u, Box{2, 8, 2, 9})) // left arm
	// Bow tie, either winding.
	bow := []Point{{0, 0}, {10, 10}, {10, 0}, {0, 10}}
	testing.expect(t, overlaps(bow, Box{4, 4, 6, 6}))
	testing.expect(t, !overlaps(bow, Box{4, 0, 6, 1}))
	rev := []Point{{0, 10}, {10, 0}, {10, 10}, {0, 0}}
	testing.expect(t, overlaps(rev, Box{4, 4, 6, 6}))
	testing.expect(t, !overlaps(rev, Box{4, 0, 6, 1}))
	// Duplicates and zero area.
	testing.expect(t, overlaps([]Point{{3, 3}, {3, 3}, {3, 3}}, Box{3, 3, 3, 3}))
	testing.expect(t, !overlaps([]Point{{3, 3}, {3, 3}, {3, 3}}, Box{4, 3, 5, 3}))
	testing.expect(t, overlaps([]Point{{0, 0}, {10, 10}, {5, 5}}, Box{7, 7, 8, 8})) // collinear degenerate
	testing.expect(t, !overlaps([]Point{{0, 0}, {10, 10}, {5, 5}}, Box{7, 9, 8, 10}))
}

@(test)
reversed_raw_boxes_are_preserved :: proc(t: ^testing.T) {
	// Raw endpoint order as in Rust: the closed-box vertex test fails for a
	// reversed box, but a corner or an edge can still witness.
	poly := []Point{{0, 0}, {30, 0}, {30, 30}, {0, 30}}
	testing.expect(t, overlaps(poly, Box{20, 20, 10, 10})) // corners lie inside the polygon
	testing.expect(t, !overlaps(poly, Box{200, 20, 100, 10}))
	// A point polygon at the integer center (15,15) of the reversed box is the
	// only witness: no corner, edge or closed-box vertex test reaches it.
	testing.expect(t, overlaps([]Point{{15, 15}, {15, 15}, {15, 15}}, Box{20, 20, 10, 10}))
	testing.expect(t, !overlaps([]Point{{16, 16}, {16, 16}, {16, 16}}, Box{20, 20, 10, 10}))
}

@(test)
negative_and_odd_centers_truncate_toward_zero :: proc(t: ^testing.T) {
	// Reversed raw boxes make the center the only witness for a point
	// polygon. (0 + -3) / 2 truncates to -1 (a floor would give -2).
	testing.expect(t, overlaps([]Point{{-1, -1}, {-1, -1}, {-1, -1}}, Box{0, 0, -3, -3}))
	testing.expect(t, !overlaps([]Point{{-2, -2}, {-2, -2}, {-2, -2}}, Box{0, 0, -3, -3}))
	testing.expect(t, overlaps([]Point{{1, 1}, {1, 1}, {1, 1}}, Box{3, 3, 0, 0}))
	testing.expect(t, !overlaps([]Point{{2, 2}, {2, 2}, {2, 2}}, Box{3, 3, 0, 0}))
	// Ordered negative boxes behave normally.
	testing.expect(t, overlaps([]Point{{-1, -1}, {0, -1}, {-1, 0}}, Box{-3, -3, 0, 0}))
	testing.expect(t, !overlaps([]Point{{-2, -3}, {-2, -3}, {-2, -3}}, Box{-1, -1, 0, 0}))
}

@(test)
full_i32_range_does_not_wrap :: proc(t: ^testing.T) {
	lo, hi := min(i32), max(i32)
	// Largest determinant: three corners of the full square.
	tri := []Point{{lo, lo}, {hi, lo}, {hi, hi}} // region y <= x
	testing.expect(t, overlaps(tri, Box{hi - 1, hi - 1, hi, hi}))
	testing.expect(t, overlaps(tri, Box{lo, lo, lo, lo}))
	testing.expect(t, overlaps(tri, Box{0, -5, 1, -4}))
	testing.expect(t, !overlaps(tri, Box{-5, 5, -4, 6})) // above the diagonal
	testing.expect(t, !overlaps(tri, Box{lo, hi, lo, hi})) // (min,max) is far above
	testing.expect(t, overlaps(tri, Box{lo, lo + 1, lo + 1, lo + 1})) // touches along y = x near the start
	// Anti-diagonal of the full square.
	anti := []Point{{lo, hi}, {hi, lo}, {hi, hi}}
	testing.expect(t, overlaps(anti, Box{hi, hi, hi, hi}))
	testing.expect(t, !overlaps(anti, Box{lo, lo, lo, lo}))
	// Extreme coordinates on a box: center sum stays in i64.
	testing.expect(t, overlaps([]Point{{-1, -1}, {1, -1}, {0, 1}}, Box{lo, lo, hi, hi}))
	testing.expect(t, overlaps([]Point{{lo, lo}, {lo, lo}, {lo, lo}}, Box{lo, lo, lo, lo}))
	testing.expect(t, !overlaps([]Point{{lo, lo}, {lo, lo}, {lo, lo}}, Box{lo + 1, lo, hi, hi}))
}

// The mutants a lazy implementation would introduce must all fail the
// cases above; assert the exact witnesses here so a regression names itself.
@(test)
mutation_witnesses :: proc(t: ^testing.T) {
	// Strict-edge mutant: an edge-only touch must count.
	testing.expect(t, overlaps([]Point{{0, 0}, {10, 0}, {0, 10}}, Box{10, 0, 20, 0}))
	// Narrow-product mutant: i32 products of these differences wrap.
	big := []Point{{min(i32), 0}, {max(i32), 0}, {0, max(i32)}}
	testing.expect(t, overlaps(big, Box{0, 1, 0, 1}))
	testing.expect(t, !overlaps(big, Box{max(i32) - 1, max(i32) - 1, max(i32), max(i32)}))
}
