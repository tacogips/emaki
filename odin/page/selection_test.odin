#+test
package page

import "core:mem"
import "core:testing"

// A present embed id of zero must survive unchanged.
CTX := Lasso_Ctx {
	source_rev = 0x1122_3344_5566_7788,
	abs_page   = 4,
	embed_id   = u64(0),
}

// "Alpha. Beta two." has words Alpha [0,5), Beta [7,11), two [12,15); "Gamma" has [0,5).
Fixture :: struct {
	w0:     [3]Word_Box,
	w1:     [1]Word_Box,
	blocks: [2]Text_Block,
}

fixture_init :: proc(f: ^Fixture) -> Text_Layer {
	f.w0 = {{0, 5, {0, 0, 1000, 1000}}, {7, 11, {2000, 0, 3000, 1000}}, {12, 15, {4000, 0, 5000, 1000}}}
	f.w1 = {{0, 5, {0, 2000, 1000, 3000}}}
	f.blocks[0] = Text_Block {
		id    = 10,
		text  = "Alpha. Beta two.",
		words = f.w0[:],
	}
	f.blocks[1] = Text_Block {
		id    = 11,
		text  = "Gamma",
		words = f.w1[:],
	}
	return Text_Layer{blocks = f.blocks[:]}
}

expect_ranges :: proc(t: ^testing.T, got: [dynamic]Block_Range, want: []Block_Range, loc := #caller_location) {
	testing.expectf(t, len(got) == len(want), "range count %d want %d", len(got), len(want), loc = loc)
	if len(got) != len(want) {
		return
	}
	for w, i in want {
		testing.expectf(t, got[i] == w, "range %d: %v want %v", i, got[i], w, loc = loc)
	}
}

@(test)
test_lasso_single_sentence :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	f: Fixture
	layer := fixture_init(&f)
	poly := poly_rect(1900, 0, 3100, 1500)
	sel, ok, res := select_lasso(layer, nil, poly[:], CTX, a)
	testing.expect(t, ok)
	testing.expect_value(t, res, Resource_Error.None)
	defer selection_destroy(&sel)

	testing.expect_value(t, sel.source_rev, CTX.source_rev)
	testing.expect_value(t, sel.abs_page, u32(4))
	id, has_id := sel.embed_id.?
	testing.expect(t, has_id)
	testing.expect_value(t, id, u64(0))
	expect_ranges(t, sel.raw_ranges, {{10, 7, 11}})
	expect_ranges(t, sel.expanded_ranges, {{10, 7, 16}})
	testing.expect_value(t, sel.text, "Beta two.")
	// Beta and the unhit word "two" inside the same sentence.
	testing.expect_value(t, len(sel.rects), 2)
	if len(sel.rects) == 2 {
		testing.expect_value(t, sel.rects[0], Norm_Rect{2000, 0, 3000, 1000})
		testing.expect_value(t, sel.rects[1], Norm_Rect{4000, 0, 5000, 1000})
	}
	// No image hit: the polygon bounding box becomes the crop.
	crop, has_crop := sel.crop_rect.?
	testing.expect(t, has_crop)
	testing.expect_value(t, crop, Norm_Rect{1900, 0, 3100, 1500})
	testing.expect_value(t, len(sel.image_regions), 0)
}

@(test)
test_lasso_two_blocks_two_spans :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	f: Fixture
	layer := fixture_init(&f)
	poly := poly_rect(0, 800, 3100, 2500)
	sel, ok, res := select_lasso(layer, nil, poly[:], CTX, a)
	testing.expect(t, ok)
	testing.expect_value(t, res, Resource_Error.None)
	defer selection_destroy(&sel)

	expect_ranges(t, sel.raw_ranges, {{10, 0, 5}, {10, 7, 11}, {11, 0, 5}})
	// "Alpha." and "Beta two." stay separate (6 < 7), then the second block.
	expect_ranges(t, sel.expanded_ranges, {{10, 0, 6}, {10, 7, 16}, {11, 0, 5}})
	testing.expect_value(t, sel.text, "Alpha.\nBeta two.\nGamma")
	testing.expect_value(t, len(sel.rects), 4)
}

@(test)
test_lasso_merges_within_block_only :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	f: Fixture
	layer := fixture_init(&f)
	// Beta and two share a sentence: one merged interval, unhit words still contribute.
	poly := poly_rect(1900, 0, 5100, 1500)
	sel, ok, res := select_lasso(layer, nil, poly[:], CTX, a)
	testing.expect(t, ok)
	testing.expect_value(t, res, Resource_Error.None)
	expect_ranges(t, sel.raw_ranges, {{10, 7, 11}, {10, 12, 15}})
	expect_ranges(t, sel.expanded_ranges, {{10, 7, 16}})
	testing.expect_value(t, sel.text, "Beta two.")
	testing.expect_value(t, len(sel.rects), 2)
	selection_destroy(&sel)

	// Equal block ids in different positions are never merged.
	w := [?]Word_Box{{0, 2, {0, 0, 1000, 1000}}}
	blocks := [?]Text_Block{{id = 1, text = "ab", words = w[:]}, {id = 1, text = "ab", words = w[:]}}
	two := Text_Layer {
		blocks = blocks[:],
	}
	poly2 := poly_rect(0, 0, 500, 500)
	sel, ok, res = select_lasso(two, nil, poly2[:], CTX, a)
	testing.expect(t, ok)
	expect_ranges(t, sel.expanded_ranges, {{1, 0, 2}, {1, 0, 2}})
	testing.expect_value(t, sel.text, "ab\nab")
	testing.expect_value(t, len(sel.rects), 2)
	selection_destroy(&sel)
}

@(test)
test_lasso_image_versus_crop :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	f: Fixture
	layer := fixture_init(&f)
	regions := [?]Image_Region{{1, {6000, 6000, 7000, 7000}}, {2, {100, 6000, 200, 6100}}, {3, {6500, 6500, 8000, 8000}}}

	// An image hit suppresses the crop and copies overlapping regions in order.
	poly := poly_rect(5900, 5900, 7100, 7100)
	sel, ok, res := select_lasso(layer, regions[:], poly[:], CTX, a)
	testing.expect(t, ok)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(sel.image_regions), 2)
	if len(sel.image_regions) == 2 {
		testing.expect_value(t, sel.image_regions[0].id, u32(1))
		testing.expect_value(t, sel.image_regions[1].id, u32(3))
	}
	_, has_crop := sel.crop_rect.?
	testing.expect(t, !has_crop)
	// A valid lasso with no text hit still returns a selection.
	testing.expect_value(t, len(sel.raw_ranges), 0)
	testing.expect_value(t, sel.text, "")
	selection_destroy(&sel)

	// Text and image hits together: the image still wins over the crop.
	poly2 := poly_rect(0, 0, 7100, 7100)
	sel, ok, res = select_lasso(layer, regions[:], poly2[:], CTX, a)
	testing.expect(t, ok)
	testing.expect(t, len(sel.raw_ranges) > 0)
	_, has_crop = sel.crop_rect.?
	testing.expect(t, !has_crop)
	selection_destroy(&sel)

	// No hit anywhere: crop from the bounding box.
	poly3 := poly_rect(9000, 9000, 9500, 9500)
	sel, ok, res = select_lasso(layer, regions[:], poly3[:], CTX, a)
	testing.expect(t, ok)
	testing.expect_value(t, len(sel.image_regions), 0)
	crop, has := sel.crop_rect.?
	testing.expect(t, has)
	testing.expect_value(t, crop, Norm_Rect{9000, 9000, 9500, 9500})
	selection_destroy(&sel)

	// Out-of-range polygon: the bounding box is not well formed, so no crop.
	big := [3]Norm_Pt{{0, 0}, {20000, 0}, {0, 20000}}
	sel, ok, res = select_lasso(nil, nil, big[:], CTX, a)
	testing.expect(t, ok)
	_, has_crop = sel.crop_rect.?
	testing.expect(t, !has_crop)
	selection_destroy(&sel)
}

@(test)
test_lasso_no_layer_and_absent_embed_id :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	poly := poly_rect(100, 100, 200, 300)
	ctx := Lasso_Ctx {
		source_rev = 5,
		abs_page   = 9,
	}
	sel, ok, res := select_lasso(nil, nil, poly[:], ctx, a)
	defer selection_destroy(&sel)
	testing.expect(t, ok)
	testing.expect_value(t, res, Resource_Error.None)
	_, has_id := sel.embed_id.?
	testing.expect(t, !has_id)
	crop, has_crop := sel.crop_rect.?
	testing.expect(t, has_crop)
	testing.expect_value(t, crop, Norm_Rect{100, 100, 200, 300})
	testing.expect_value(t, sel.source_rev, u64(5))
	testing.expect_value(t, sel.abs_page, u32(9))
}

@(test)
test_lasso_invalid_polygons_allocate_nothing :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	f: Fixture
	layer := fixture_init(&f)
	before := tr.total_allocation_count

	two := [2]Norm_Pt{{0, 0}, {100, 100}}
	collinear := [3]Norm_Pt{{0, 0}, {100, 100}, {200, 200}}
	bow_tie := [4]Norm_Pt{{0, 0}, {1000, 1000}, {1000, 0}, {0, 1000}} // cancelling crossings
	repeated := [3]Norm_Pt{{5, 5}, {5, 5}, {5, 5}}
	zero_area_back := [4]Norm_Pt{{0, 0}, {500, 500}, {500, 500}, {0, 0}}
	bad := [?][]Norm_Pt{nil, two[:], collinear[:], bow_tie[:], repeated[:], zero_area_back[:]}
	for poly, i in bad {
		_, ok, res := select_lasso(layer, nil, poly, CTX, a)
		testing.expectf(t, !ok && res == .None, "polygon %d should be rejected", i)
		testing.expect(t, !lasso_polygon_valid(poly))
	}
	testing.expect_value(t, tr.total_allocation_count, before)
}

@(test)
test_lasso_valid_polygons :: proc(t: ^testing.T) {
	// Repeated vertices are fine when the area is nonzero; either winding is accepted.
	rep := [5]Norm_Pt{{0, 0}, {0, 0}, {1000, 0}, {1000, 1000}, {0, 1000}}
	testing.expect(t, lasso_polygon_valid(rep[:]))
	ccw := poly_rect(0, 0, 10, 10)
	cw := [4]Norm_Pt{ccw[3], ccw[2], ccw[1], ccw[0]}
	testing.expect(t, lasso_polygon_valid(ccw[:]))
	testing.expect(t, lasso_polygon_valid(cw[:]))
	// Maximal coordinates: the shoelace sum is exact in i128.
	huge := [3]Norm_Pt{{0, 0}, {65535, 0}, {65535, 65535}}
	testing.expect(t, lasso_polygon_valid(huge[:]))
}

@(test)
test_lasso_winding_independent :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	f: Fixture
	layer := fixture_init(&f)
	ccw := poly_rect(0, 800, 3100, 2500)
	cw := [4]Norm_Pt{ccw[3], ccw[2], ccw[1], ccw[0]}
	s1, ok1, _ := select_lasso(layer, nil, ccw[:], CTX, a)
	s2, ok2, _ := select_lasso(layer, nil, cw[:], CTX, a)
	testing.expect(t, ok1 && ok2)
	testing.expect_value(t, s1.text, s2.text)
	testing.expect_value(t, len(s1.rects), len(s2.rects))
	testing.expect_value(t, len(s1.raw_ranges), len(s2.raw_ranges))
	selection_destroy(&s1)
	selection_destroy(&s2)
}

@(test)
test_lasso_japanese_sentence :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	// 猫です。(0..12) 犬です。(12..24): hitting 犬 stops backward at 。 (bytes 9..12).
	words := [?]Word_Box{{12, 15, {0, 0, 1000, 1000}}}
	blocks := [?]Text_Block{{id = 7, text = "猫です。犬です。", words = words[:]}}
	layer := Text_Layer {
		blocks = blocks[:],
	}
	poly := poly_rect(0, 0, 1000, 1000)
	sel, ok, res := select_lasso(layer, nil, poly[:], CTX, a)
	defer selection_destroy(&sel)
	testing.expect(t, ok)
	testing.expect_value(t, res, Resource_Error.None)
	expect_ranges(t, sel.expanded_ranges, {{7, 12, 24}})
	testing.expect_value(t, sel.text, "犬です。")
}

// Two blocks whose hit word expands to a whitespace-only (empty) span still join with LF.
@(test)
test_lasso_joins_empty_spans :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	w0 := [?]Word_Box{{2, 3, {0, 0, 1000, 1000}}}
	w1 := [?]Word_Box{{2, 3, {0, 2000, 1000, 3000}}}
	blocks := [?]Text_Block{{id = 1, text = "x.  ", words = w0[:]}, {id = 2, text = "x.  ", words = w1[:]}}
	layer := Text_Layer {
		blocks = blocks[:],
	}
	poly := poly_rect(0, 0, 1000, 3000)
	sel, ok, res := select_lasso(layer, nil, poly[:], CTX, a)
	defer selection_destroy(&sel)
	testing.expect(t, ok)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(sel.expanded_ranges), 2)
	testing.expect_value(t, sel.text, "\n")
}

expand_text :: proc(text: string, s, e: uint) -> string {
	a, b := expand_sentence(text, s, e)
	return text[a:b]
}

@(test)
test_expand_sentence_rules :: proc(t: ^testing.T) {
	// Adjacent sentences without spaces.
	testing.expect_value(t, expand_text("One.Two.", 4, 7), "Two.")
	testing.expect_value(t, expand_text("One.Two.", 0, 3), "One.")
	// All six terminators plus LF.
	testing.expect_value(t, expand_text("a! b? c. d。 e！ f？ g\nh", 3, 4), "b?")
	testing.expect_value(t, expand_text("a! b? c. d。 e！ f？ g\nh", 6, 7), "c.")
	// 。 occupies bytes 10..13; the end offset 12 is mid-scalar and floors to 10.
	testing.expect_value(t, expand_text("a! b? c. d。 e！ f？ g\nh", 9, 12), "d。")
	testing.expect_value(t, expand_text("a! b? c. d。 e！ f？ g\nh", 14, 15), "e！")
	testing.expect_value(t, expand_text("a! b? c. d。 e！ f？ g\nh", 19, 20), "f？")
	testing.expect_value(t, expand_text("a! b? c. d。 e！ f？ g\nh", 24, 25), "g\n")
	testing.expect_value(t, expand_text("a! b? c. d。 e！ f？ g\nh", 26, 27), "h")
	// Trailing LF is preserved; leading Unicode whitespace is trimmed.
	testing.expect_value(t, expand_text("Go\n", 0, 2), "Go\n")
	testing.expect_value(t, expand_text("x\ny", 2, 3), "y")
	// U+3000 is 3 bytes (2..5), then a space, B is at 6.
	testing.expect_value(t, expand_text("A.　 B", 6, 7), "B")
	// U+00A0 is 2 bytes (2..4), U+2003 is 3 bytes (4..7), B is at 7.
	testing.expect_value(t, expand_text("A.  B.", 7, 8), "B.")
	// A hit already ending on a terminator does not spill into the next sentence.
	lo0, hi0 := expand_sentence("One. Two.", 0, 4)
	testing.expect(t, lo0 == 0 && hi0 == 4)
	// Trailing whitespace stays: no terminator, so the sentence runs to EOF.
	testing.expect_value(t, expand_text("abc  ", 0, 3), "abc  ")
	// An empty hit scans right from t.
	testing.expect_value(t, expand_text("ab. cd.", 1, 1), "ab.")
	// Whitespace-only expansion collapses to an empty span, which is preserved.
	a, b := expand_sentence("x.  ", 2, 3)
	testing.expect_value(t, a, b)
	// Never slices at an unsafe offset: mid-scalar, reversed and out-of-range offsets.
	testing.expect_value(t, expand_text("猫", 1, 2), "猫")
	testing.expect_value(t, expand_text("猫", 0, 100), "猫")
	testing.expect_value(t, expand_text("猫", 100, 200), "猫")
	// The reversed end is raised to the start of the second cat at byte 4.
	lo, hi := expand_sentence("猫.猫", 5, 2)
	testing.expect(t, lo == 4 && hi == 7)
	testing.expect_value(t, expand_text("猫.猫", 5, 2), "猫")
	testing.expect_value(t, expand_text("", 0, 0), "")
	testing.expect_value(t, expand_text("", 3, 9), "")
}

@(test)
test_lasso_unvalidated_words_do_not_trap :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	// Mid-scalar, reversed and out-of-range byte ranges are accepted without slicing at an
	// unsafe offset (the layer was never validated).
	words := [?]Word_Box{{1, 2, {0, 0, 100, 100}}, {5, 1, {0, 0, 100, 100}}, {0, 400, {0, 0, 100, 100}}}
	blocks := [?]Text_Block{{id = 3, text = "猫猫", words = words[:]}}
	layer := Text_Layer {
		blocks = blocks[:],
	}
	poly := poly_rect(0, 0, 200, 200)
	sel, ok, res := select_lasso(layer, nil, poly[:], CTX, a)
	defer selection_destroy(&sel)
	testing.expect(t, ok)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(sel.raw_ranges), 3)
	testing.expect_value(t, sel.text, "猫猫")
	testing.expect_value(t, len(sel.expanded_ranges), 1)
}

@(test)
test_geometry_edge_cases :: proc(t: ^testing.T) {
	// Box [10,20]^2.
	box := Norm_Rect{10, 10, 20, 20}

	// Edge-only crossing: a thin horizontal sliver whose vertices, the box corners and the
	// box midpoint are all outside, yet the edges cross.
	sliver := poly_rect(0, 18, 30, 19)
	testing.expect(t, rect_overlaps_polygon(box, sliver[:]))

	// Point contact at a corner is inclusive; one unit away is not a hit.
	touch := [3]Norm_Pt{{20, 20}, {30, 20}, {30, 30}}
	testing.expect(t, rect_overlaps_polygon(box, touch[:]))
	apart := [3]Norm_Pt{{21, 20}, {30, 20}, {30, 30}}
	testing.expect(t, !rect_overlaps_polygon(box, apart[:]))

	// Edge contact along a side.
	side := poly_rect(20, 0, 30, 30)
	testing.expect(t, rect_overlaps_polygon(box, side[:]))
	far := poly_rect(21, 0, 30, 30)
	testing.expect(t, !rect_overlaps_polygon(box, far[:]))

	// Polygon strictly inside the box (vertex-in-box), and box strictly inside the polygon.
	inner := poly_rect(12, 12, 14, 14)
	testing.expect(t, rect_overlaps_polygon(box, inner[:]))
	outer := poly_rect(0, 0, 100, 100)
	testing.expect(t, rect_overlaps_polygon(box, outer[:]))

	// Degenerate boxes are kept: a point and a segment.
	pt := Norm_Rect{15, 15, 15, 15}
	testing.expect(t, rect_overlaps_polygon(pt, outer[:]))
	testing.expect(t, !rect_overlaps_polygon(Norm_Rect{200, 200, 200, 200}, outer[:]))
	seg := Norm_Rect{0, 50, 200, 50}
	testing.expect(t, rect_overlaps_polygon(seg, outer[:]))
	// A degenerate box that only touches the polygon boundary.
	testing.expect(t, rect_overlaps_polygon(Norm_Rect{100, 50, 100, 50}, outer[:]))
	testing.expect(t, !rect_overlaps_polygon(Norm_Rect{101, 50, 101, 50}, outer[:]))

	// Collinear but disjoint segments do not intersect; collinear overlapping ones do.
	testing.expect(t, !segments_intersect({0, 0}, {10, 0}, {11, 0}, {20, 0}))
	testing.expect(t, segments_intersect({0, 0}, {10, 0}, {10, 0}, {20, 0}))
	testing.expect(t, segments_intersect({0, 0}, {10, 0}, {5, 0}, {20, 0}))
	testing.expect(t, segments_intersect({0, 0}, {10, 10}, {0, 10}, {10, 0}))
	testing.expect(t, !segments_intersect({0, 0}, {10, 0}, {0, 1}, {10, 1}))

	// Reversed raw rectangle keeps Rust semantics (no swap): its edges still cross the sliver,
	// but a polygon strictly inside it is missed because contains_pt is empty and no corner,
	// center or edge touches the polygon.
	testing.expect(t, rect_overlaps_polygon(Norm_Rect{20, 20, 10, 10}, sliver[:]))
	testing.expect(t, !rect_overlaps_polygon(Norm_Rect{20, 20, 10, 10}, inner[:]))
	testing.expect(t, rect_overlaps_polygon(Norm_Rect{10, 10, 20, 20}, inner[:]))

	// Fewer than three vertices never overlap, even with a vertex inside or an edge crossing.
	one := [1]Norm_Pt{{5, 5}}
	two := [2]Norm_Pt{{0, 5}, {20, 5}}
	testing.expect(t, !rect_overlaps_polygon(Norm_Rect{0, 0, 10, 10}, one[:]))
	testing.expect(t, !rect_overlaps_polygon(Norm_Rect{0, 0, 10, 10}, two[:]))
	testing.expect(t, !rect_overlaps_polygon(Norm_Rect{0, 0, 10, 10}, nil))

	// Bow tie (self-crossing, zero shoelace sum) is invalid but the even-odd inside test is
	// still defined for a nonzero-area self-crossing polygon.
	crossing := [5]Norm_Pt{{0, 0}, {100, 0}, {0, 100}, {100, 100}, {0, 50}}
	testing.expect(t, lasso_polygon_valid(crossing[:]))
}

// Exhaust a small grid of rectangular lassos and boxes against closed interval
// intersection, independently of the polygon implementation.
@(test)
test_rect_lasso_grid_matches_interval_intersection :: proc(t: ^testing.T) {
	cases := 0
	for px0 in 0 ..< 5 {
		for px1 in px0 + 1 ..< 5 {
			for py0 in 0 ..< 5 {
				for py1 in py0 + 1 ..< 5 {
					poly := poly_rect(u16(px0), u16(py0), u16(px1), u16(py1))
					for bx0 in 0 ..< 5 {
						for bx1 in bx0 ..< 5 {
							for by0 in 0 ..< 5 {
								for by1 in by0 ..< 5 {
									want := bx0 <= px1 && px0 <= bx1 && by0 <= py1 && py0 <= by1
									box := Norm_Rect{u16(bx0), u16(by0), u16(bx1), u16(by1)}
									got := rect_overlaps_polygon(box, poly[:])
									if got != want {
										testing.expectf(t, false, "poly (%d,%d)-(%d,%d) box %v: got %v want %v", px0, py0, px1, py1, box, got, want)
									}
									cases += 1
								}
							}
						}
					}
				}
			}
		}
	}
	testing.expect_value(t, cases, 100 * 225)
}

// Fail the n-th allocation for every n.
@(test)
test_lasso_allocation_failures :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	a := fail_alloc_make(&fa, base)

	f: Fixture
	layer := fixture_init(&f)
	regions := [?]Image_Region{{1, {0, 0, 4000, 4000}}}
	poly := poly_rect(0, 800, 3100, 2500)

	failures := 0
	succeeded := false
	for n in 1 ..= 200 {
		arm(&fa, n)
		sel, ok, res := select_lasso(layer, regions[:], poly[:], CTX, a)
		if fa.failed {
			failures += 1
			testing.expect(t, !ok)
			testing.expect_value(t, res, Resource_Error.Out_Of_Memory)
			testing.expect_value(t, len(sel.raw_ranges), 0)
			testing.expect_value(t, sel.text, "")
		} else {
			testing.expect(t, ok)
			testing.expect_value(t, res, Resource_Error.None)
			testing.expect_value(t, sel.text, "Alpha.\nBeta two.\nGamma")
			selection_destroy(&sel)
			succeeded = true
			break
		}
	}
	testing.expect(t, failures > 0)
	testing.expect(t, succeeded)
}

// The selection is independent of every borrowed input: scribble over the layer text, the
// words and the polygon after the call.
@(test)
test_selection_outlives_inputs :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	text := [?]u8{'H', 'i', '.', ' ', 'Y', 'o', '.'}
	words := [?]Word_Box{{4, 6, {0, 0, 100, 100}}}
	blocks := [?]Text_Block{{id = 1, text = string(text[:]), words = words[:]}}
	layer := Text_Layer {
		blocks = blocks[:],
	}
	poly := poly_rect(0, 0, 200, 200)
	sel, ok, _ := select_lasso(layer, nil, poly[:], CTX, a)
	defer selection_destroy(&sel)
	testing.expect(t, ok)
	for i in 0 ..< len(text) {
		text[i] = 'Z'
	}
	words[0].rect = {}
	poly[0] = {}
	testing.expect_value(t, sel.text, "Yo.")
	testing.expect_value(t, sel.rects[0], Norm_Rect{0, 0, 100, 100})
}
