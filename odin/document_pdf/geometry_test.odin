#+build darwin
#+test
package document_pdf

// Boundary vectors of the integer rules that proofs/Verified.lean states. The expected
// values are written by hand, not computed by the code under test.

import "core:testing"

@(test)
geometry_translation_commutes_with_intersection_vectors :: proc(t: ^testing.T) {
	boxes := [?]Irect{
		{0, 0, 10, 10},
		{5, 5, 15, 15},
		{10, 0, 20, 10}, // shares an edge with the first
		{-8, -8, -2, -2},
		{3, 3, 3, 9}, // empty
		{-5, 2, 30, 4},
	}
	origins := [?][2]i64{{0, 0}, {7, -3}, {-12, 20}, {COORD_LIMIT / 2, 1}}
	for a in boxes {
		for b in boxes {
			for o in origins {
				ta, ok1 := irect_translate(a, o.x, o.y)
				tb, ok2 := irect_translate(b, o.x, o.y)
				testing.expect(t, ok1 && ok2)
				whole, ok3 := irect_translate(irect_intersect(a, b), o.x, o.y)
				if !ok3 {
					continue
				}
				moved := irect_intersect(ta, tb)
				// Emptiness agrees and nonempty boxes are equal.
				testing.expect_value(t, irect_empty(whole), irect_empty(moved))
				if !irect_empty(whole) {
					testing.expect_value(t, whole, moved)
				}
			}
		}
	}
	shared := irect_intersect(Irect{0, 0, 10, 10}, Irect{10, 0, 20, 10})
	testing.expect(t, irect_empty(shared), "a shared edge admits nothing")
	testing.expect(t, irect_contains(Irect{0, 0, 10, 10}, 9, 9) && !irect_contains(Irect{0, 0, 10, 10}, 10, 9) && !irect_contains(Irect{0, 0, 10, 10}, 9, 10), "half open edges")
	testing.expect(t, irect_contains(Irect{0, 0, 10, 10}, 0, 0) && !irect_contains(Irect{0, 0, 10, 10}, -1, 0), "lower edge belongs to the box")
}

@(test)
geometry_admission_edges_and_inverse_points :: proc(t: ^testing.T) {
	slot := Irect{0, 40, 100, 160}
	pub := Irect{0, 40, 100, 100} // the published clip cuts the lower part
	pane := Irect{0, 0, 90, 200}
	target := Irect{0, 0, 140, 120}
	adm := admit_slot(slot, pub, pane, target, 20, -10)
	testing.expect(t, adm.ok)
	testing.expect_value(t, adm.full, Irect{20, 30, 120, 150})
	testing.expect_value(t, adm.visible, Irect{20, 30, 90, 90})
	// Every admitted point maps back into the original slot and published clip.
	for y in i64(25) ..< 95 {
		for x in i64(15) ..< 95 {
			if irect_contains(adm.visible, x, y) {
				lx, ly, ok := to_local(x, y, 20, -10)
				testing.expect(t, ok && irect_contains(slot, lx, ly) && irect_contains(pub, lx, ly))
			}
		}
	}
	// The edges: the last column and row inside, the next outside.
	testing.expect(t, irect_contains(adm.visible, 89, 89) && !irect_contains(adm.visible, 90, 89) && !irect_contains(adm.visible, 89, 90))
	testing.expect(t, irect_contains(adm.visible, 20, 30) && !irect_contains(adm.visible, 19, 30) && !irect_contains(adm.visible, 20, 29))
	// An empty clip leaves the slot full but admits nothing.
	away := admit_slot(slot, pub, Irect{200, 0, 300, 100}, target, 20, -10)
	testing.expect(t, away.ok && irect_empty(away.visible) && !irect_empty(away.full))
	// A negative origin moves the slot above the target.
	neg := admit_slot(slot, pub, pane, target, 0, -200)
	testing.expect(t, neg.ok && irect_empty(neg.visible))
	// Refusals: an empty slot, a coordinate beyond the limit and an overflowing sum.
	testing.expect(t, !admit_slot(Irect{5, 5, 5, 9}, pub, pane, target, 0, 0).ok)
	testing.expect(t, !admit_slot(Irect{0, 0, COORD_LIMIT + 1, 5}, pub, pane, target, 0, 0).ok)
	testing.expect(t, !admit_slot(slot, pub, pane, target, COORD_LIMIT, 0).ok)
	_, _, ok := to_local(COORD_LIMIT + 1, 0, 0, 0)
	testing.expect(t, !ok)
}

@(test)
geometry_generation_never_wraps_and_excludes_receipts :: proc(t: ^testing.T) {
	g, ok := advance_generation(0)
	testing.expect(t, ok && g == 1)
	g, ok = advance_generation(max(u64) - 1)
	testing.expect(t, ok && g == max(u64))
	g, ok = advance_generation(max(u64))
	testing.expect(t, !ok && g == max(u64), "exhaustion neither wraps nor advances")
	cur := Receipt{generation = 5}
	testing.expect(t, receipt_valid(Receipt{generation = 5}, cur))
	testing.expect(t, !receipt_valid(Receipt{generation = 4}, cur), "an older generation is excluded")
	testing.expect(t, !receipt_valid(Receipt{generation = 6}, cur), "a newer generation is excluded")
	testing.expect(t, !receipt_valid(Receipt{generation = 5, released = true}, cur), "a released receipt is excluded")
	testing.expect(t, !receipt_valid(Receipt{generation = 5}, Receipt{generation = 5, released = true}), "a released panel excludes every receipt")
	// Restoring old bytes or dimensions never revives a receipt: only the generation counts.
	next, _ := advance_generation(cur.generation)
	testing.expect(t, !receipt_valid(cur, Receipt{generation = next}))
	testing.expect(t, !irect_valid(Irect{-COORD_LIMIT - 1, 0, 0, 0}))
}
