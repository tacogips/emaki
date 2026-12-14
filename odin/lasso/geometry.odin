// Package lasso is the headless document-surface lasso: signed closed-polygon
// hit testing, sentence expansion over valid UTF-8, atomic selection
// extraction and a revision-gated pointer controller. It imports only Odin
// base/core: no layout engine, Metal or AppKit. The rich_layout adapter lives
// in the child package lasso/layout. See design.md and implementation.md.
//
// Ownership. Every borrowed slice (polygon, targets, blocks, snapshots) is
// read only during the synchronous call that receives it. Owned outputs
// (Selection, the Controller point storage) carry or store an explicit
// allocator that outlives them and are released by their destroy procedure.
package lasso

// Point is a signed local sample. The full i32 range is meaningful.
Point :: struct {
	x, y: i32,
}

// Box is a closed rectangle given by raw endpoints. Ordered boxes
// (x0 <= x1, y0 <= y1) are the extraction contract; a reversed box is
// processed exactly like the Rust original (corners and edges raw).
Box :: struct {
	x0, y0, x1, y1: i32,
}

// Widening is mandatory: operands are lifted to i128 before any subtraction
// or multiplication. For i32 endpoints a difference is at most
// D = 2^32-1 in magnitude, a product at most D*D < 2^64 and the determinant
// at most 2*D*D < 2^66, far inside i128.
@(private)
cross :: proc "contextless" (a, b, c: Point) -> i128 {
	return (i128(b.x) - i128(a.x)) * (i128(c.y) - i128(a.y)) - (i128(b.y) - i128(a.y)) * (i128(c.x) - i128(a.x))
}

@(private)
sign :: proc "contextless" (v: i128) -> int {
	if v > 0 {
		return 1
	}
	if v < 0 {
		return -1
	}
	return 0
}

// Inclusive: a point on the segment, endpoints included. A point segment
// (a == b) contains exactly that point.
@(private)
on_segment :: proc "contextless" (a, b, p: Point) -> bool {
	return cross(a, b, p) == 0 && min(a.x, b.x) <= p.x && p.x <= max(a.x, b.x) && min(a.y, b.y) <= p.y && p.y <= max(a.y, b.y)
}

@(private)
segments_touch :: proc "contextless" (a, b, c, d: Point) -> bool {
	ab_c := sign(cross(a, b, c))
	ab_d := sign(cross(a, b, d))
	cd_a := sign(cross(c, d, a))
	cd_b := sign(cross(c, d, b))
	if ab_c * ab_d < 0 && cd_a * cd_b < 0 {
		return true
	}
	return on_segment(a, b, c) || on_segment(a, b, d) || on_segment(c, d, a) || on_segment(c, d, b)
}

// Boundary-inclusive even-odd containment. poly has at least one point.
@(private)
inside :: proc "contextless" (poly: []Point, p: Point) -> bool {
	result := false
	n := len(poly)
	for i in 0 ..< n {
		a := poly[i]
		b := poly[i + 1 if i + 1 < n else 0]
		if on_segment(a, b, p) {
			return true
		}
		if (a.y > p.y) != (b.y > p.y) {
			side := cross(a, b, p)
			if (b.y > a.y && side > 0) || (b.y < a.y && side < 0) {
				result = !result
			}
		}
	}
	return result
}

@(private)
box_has :: proc "contextless" (b: Box, p: Point) -> bool {
	return b.x0 <= p.x && p.x <= b.x1 && b.y0 <= p.y && p.y <= b.y1
}

// overlaps reports whether the closed polygon (last sample joins the first)
// and the closed box share a point. Fewer than three samples never overlap.
// Any witness suffices: a box corner or integer center inside the polygon, a
// polygon vertex inside the box, or an edge pair touching. O(len(poly))
// time, O(1) scratch, no allocation.
overlaps :: proc(poly: []Point, box: Box) -> bool {
	if len(poly) < 3 {
		return false
	}
	corners := [4]Point{{box.x0, box.y0}, {box.x1, box.y0}, {box.x1, box.y1}, {box.x0, box.y1}}
	// i64 sums lie in [-2^32, 2^32-2]; the truncating half fits i32.
	center := Point{i32((i64(box.x0) + i64(box.x1)) / 2), i32((i64(box.y0) + i64(box.y1)) / 2)}
	for c in corners {
		if inside(poly, c) {
			return true
		}
	}
	if inside(poly, center) {
		return true
	}
	for v in poly {
		if box_has(box, v) {
			return true
		}
	}
	n := len(poly)
	for i in 0 ..< n {
		a := poly[i]
		b := poly[i + 1 if i + 1 < n else 0]
		for k in 0 ..< 4 {
			if segments_touch(a, b, corners[k], corners[(k + 1) % 4]) {
				return true
			}
		}
	}
	return false
}
