#+test
package lasso

// Independent differential tests. The reference below shares no code with
// geometry.odin: it clips each polygon edge against the box with exact
// Liang-Barsky fractions, tests boundary membership by clipping against a
// point box and counts even-odd ray crossings by cross-multiplying. It runs
// on small coordinates in i64; the production code is then run on the same
// shape translated and scaled toward the i32 limits, which must not change
// the answer (this catches narrowing and product-overflow mutants).

import "core:testing"

@(private = "file")
Frac :: struct {
	n, d: i64, // d > 0
}

@(private = "file")
frac_less :: proc(a, b: Frac) -> bool {
	return a.n * b.d < b.n * a.d
}

@(private = "file")
frac_of :: proc(n, d: i64) -> Frac {
	if d < 0 {
		return Frac{-n, -d}
	}
	return Frac{n, d}
}

@(private = "file")
ref_segment_hits_box :: proc(a, b: [2]i64, lo, hi: [2]i64) -> bool {
	t_in := Frac{0, 1}
	t_out := Frac{1, 1}
	for axis in 0 ..< 2 {
		d := b[axis] - a[axis]
		if d == 0 {
			if a[axis] < lo[axis] || a[axis] > hi[axis] {
				return false
			}
			continue
		}
		t1 := frac_of(lo[axis] - a[axis], d)
		t2 := frac_of(hi[axis] - a[axis], d)
		enter, leave := t1, t2
		if frac_less(t2, t1) {
			enter, leave = t2, t1
		}
		if frac_less(t_in, enter) {
			t_in = enter
		}
		if frac_less(leave, t_out) {
			t_out = leave
		}
	}
	return !frac_less(t_out, t_in)
}

@(private = "file")
ref_inside :: proc(poly: [][2]i64, p: [2]i64) -> bool {
	n := len(poly)
	crossings := 0
	for i in 0 ..< n {
		a := poly[i]
		b := poly[(i + 1) % n]
		if ref_segment_hits_box(a, b, p, p) {
			return true
		}
		if (a[1] <= p[1]) != (b[1] <= p[1]) {
			// x of the crossing is a.x + (p.y-a.y)*(b.x-a.x)/(b.y-a.y);
			// compare with p.x without division.
			dy := b[1] - a[1]
			lhs := (p[1] - a[1]) * (b[0] - a[0]) // x_int - a.x = lhs/dy
			rhs := (p[0] - a[0]) * dy
			x_gt := lhs > rhs if dy > 0 else lhs < rhs
			if x_gt {
				crossings += 1
			}
		}
	}
	return crossings % 2 == 1
}

@(private = "file")
ref_overlaps :: proc(poly: [][2]i64, lo, hi: [2]i64) -> bool {
	n := len(poly)
	for v in poly {
		if v[0] >= lo[0] && v[0] <= hi[0] && v[1] >= lo[1] && v[1] <= hi[1] {
			return true
		}
	}
	for i in 0 ..< n {
		if ref_segment_hits_box(poly[i], poly[(i + 1) % n], lo, hi) {
			return true
		}
	}
	// No vertex in the box and no edge touches it: the box lies wholly in one
	// face of the boundary, so one corner decides.
	return ref_inside(poly, lo)
}

@(private = "file")
lcg :: proc(s: ^u64) -> u64 {
	s^ = s^ * 6364136223846793005 + 1442695040888963407
	return s^ >> 33
}

@(private = "file")
rand_range :: proc(s: ^u64, lo, hi: i64) -> i64 {
	return lo + i64(lcg(s) % u64(hi - lo + 1))
}

// transform maps a small coordinate into i32 by scale then shift.
@(private = "file")
transform :: proc(v, scale, shift: i64) -> i32 {
	return i32(v * scale + shift)
}

@(test)
random_shapes_match_independent_clipping_reference :: proc(t: ^testing.T) {
	seed: u64 = 0x1a550
	// scale*5+|shift| must stay within i32: 4e8*5 + 1.9e8 < 2^31.
	Variant :: struct {
		scale, shift: i64,
	}
	variants := [?]Variant{{1, 0}, {1, 2_000_000_000}, {1, -2_000_000_000}, {400_000_000, 0}, {400_000_000, 140_000_000}, {-400_000_000, 0}}
	bad := 0
	hits := 0
	for _ in 0 ..< 6000 {
		n := int(rand_range(&seed, 3, 6))
		poly: [6][2]i64
		for i in 0 ..< n {
			poly[i] = {rand_range(&seed, -5, 5), rand_range(&seed, -5, 5)}
		}
		x0 := rand_range(&seed, -5, 5)
		x1 := rand_range(&seed, x0, 5)
		y0 := rand_range(&seed, -5, 5)
		y1 := rand_range(&seed, y0, 5)
		want := ref_overlaps(poly[:n], {x0, y0}, {x1, y1})
		if want {
			hits += 1
		}
		for v in variants {
			pts: [6]Point
			for i in 0 ..< n {
				pts[i] = Point{transform(poly[i][0], v.scale, v.shift), transform(poly[i][1], v.scale, -v.shift / 2)}
			}
			// A negative scale mirrors the shape, so an ordered box must be
			// re-ordered after the transform.
			bx0 := transform(x0, v.scale, v.shift)
			bx1 := transform(x1, v.scale, v.shift)
			by0 := transform(y0, v.scale, -v.shift / 2)
			by1 := transform(y1, v.scale, -v.shift / 2)
			box := Box{min(bx0, bx1), min(by0, by1), max(bx0, bx1), max(by0, by1)}
			if overlaps(pts[:n], box) != want {
				bad += 1
			}
		}
	}
	testing.expect_value(t, bad, 0)
	// The generator must exercise both outcomes in volume.
	testing.expect(t, hits > 600 && hits < 5700)
}

@(test)
limit_corner_polygons_touch_exactly :: proc(t: ^testing.T) {
	lo, hi := min(i32), max(i32)
	tri := []Point{{lo, lo}, {hi, lo}, {hi, hi}} // diagonal from (lo,lo) to (hi,hi)
	// Points on the closing diagonal touch; one step off it on the far side
	// of the triangle (above the diagonal, x < y) misses.
	testing.expect(t, overlaps(tri, Box{0, 0, 0, 0}))
	testing.expect(t, overlaps(tri, Box{1, 0, 1, 0}))
	testing.expect(t, !overlaps(tri, Box{0, 1, 0, 1}))
	testing.expect(t, !overlaps(tri, Box{lo, hi, lo, hi}))
	testing.expect(t, overlaps(tri, Box{hi, hi, hi, hi}))
	testing.expect(t, overlaps(tri, Box{hi, lo, hi, lo}))
	testing.expect(t, !overlaps(tri, Box{lo, lo + 1, lo, lo + 1}))
	testing.expect(t, overlaps(tri, Box{lo, lo, lo, lo}))
	// Full-range box: reversed centre arithmetic must not wrap.
	testing.expect(t, overlaps([]Point{{0, 0}, {1, 0}, {0, 1}}, Box{lo, lo, hi, hi}))
	// Collinear polygon that only touches a box at its last sample.
	testing.expect(t, overlaps([]Point{{lo, 0}, {-1, 0}, {0, 0}}, Box{0, -1, 1, 1}))
	testing.expect(t, !overlaps([]Point{{lo, 0}, {-2, 0}, {-1, 0}}, Box{0, -1, 1, 1}))
}

// Extraction must agree with the reference on hit membership, order,
// media identifiers and crop for random target soups.
@(test)
extraction_matches_reference_hits :: proc(t: ^testing.T) {
	seed: u64 = 0xe8a
	blocks := []Block{{1, "A. B. C."}, {2, "x!y?z"}, {3, ""}}
	bad := 0
	for _ in 0 ..< 600 {
		n := int(rand_range(&seed, 3, 5))
		poly: [5]Point
		rpoly: [5][2]i64
		for i in 0 ..< n {
			x, y := rand_range(&seed, -6, 6), rand_range(&seed, -6, 6)
			poly[i] = Point{i32(x), i32(y)}
			rpoly[i] = {x, y}
		}
		targets: [8]Target
		tn := int(rand_range(&seed, 0, 8))
		for i in 0 ..< tn {
			x0 := rand_range(&seed, -6, 6)
			x1 := rand_range(&seed, x0, 6)
			y0 := rand_range(&seed, -6, 6)
			y1 := rand_range(&seed, y0, 6)
			box := Box{i32(x0), i32(y0), i32(x1), i32(y1)}
			if rand_range(&seed, 0, 1) == 0 {
				targets[i] = text_target(u64(rand_range(&seed, 1, 3)), 0, 1, box)
			} else {
				targets[i] = media_target(u64(rand_range(&seed, 1, 3)), box)
			}
		}
		sel, err := extract(poly[:n], targets[:tn], blocks, context.allocator)
		if err != .None {
			bad += 1
			continue
		}
		media: [8]u64
		mn := 0
		texts := 0
		ids: [8]u64
		nids := 0
		any_hit := false
		crop: Box
		for i in 0 ..< tn {
			b := targets[i].box
			if !ref_overlaps(rpoly[:n], {i64(b.x0), i64(b.y0)}, {i64(b.x1), i64(b.y1)}) {
				continue
			}
			crop = b if !any_hit else Box{min(crop.x0, b.x0), min(crop.y0, b.y0), max(crop.x1, b.x1), max(crop.y1, b.y1)}
			any_hit = true
			if targets[i].kind == .Media {
				media[mn] = targets[i].id
				mn += 1
			} else {
				texts += 1
				// Reference grouping: distinct text block ids by first hit.
				seen := false
				for k in 0 ..< nids {
					seen = seen || ids[k] == targets[i].id
				}
				if !seen {
					ids[nids] = targets[i].id
					nids += 1
				}
			}
		}
		ok := sel.has_crop == any_hit && len(sel.media) == mn && (!any_hit || sel.crop == crop) && (texts > 0) == (len(sel.ranges) > 0)
		ok = ok && len(sel.ranges) == nids
		for k in 0 ..< min(nids, len(sel.ranges)) {
			ok = ok && sel.ranges[k].id == ids[k]
		}
		for i in 0 ..< min(mn, len(sel.media)) {
			ok = ok && sel.media[i] == media[i]
		}
		if !ok {
			bad += 1
		}
		selection_destroy(&sel)
	}
	testing.expect_value(t, bad, 0)
}
