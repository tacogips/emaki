#+build darwin
#+test
package pdf_source

import "core:testing"
import page "../page"
import fx "fixture"

// Expected display rectangle of a page-space placement through the independent oracle: crop
// the placement to the crop box, make it crop-local, then apply the ideal rotation map.
expected_region :: proc(p: [4]f64, rotation: int, crop: [4]int) -> (r: page.Norm_Rect, visible: bool) {
	cx0, cy0, cx1, cy1 := f64(crop[0]), f64(crop[1]), f64(crop[2]), f64(crop[3])
	x0, y0 := max(p[0], cx0), max(p[1], cy0)
	x1, y1 := min(p[2], cx1), min(p[3], cy1)
	if !(x1 > x0) || !(y1 > y0) {
		return {}, false
	}
	return oracle_norm(i32(rotation), x0 - cx0, y0 - cy0, x1 - cx0, y1 - cy0, cx1 - cx0, cy1 - cy0), true
}

near :: proc(a, b: page.Norm_Rect, tolerance: u16) -> bool {
	close_to :: proc(x, y, tol: u16) -> bool {
		return x <= y + tol && y <= x + tol
	}
	return close_to(a.x0, b.x0, tolerance) && close_to(a.y0, b.y0, tolerance) && close_to(a.x1, b.x1, tolerance) && close_to(a.y1, b.y1, tolerance)
}

check_kind :: proc(t: ^testing.T, kind: fx.Image_Kind, rotation: int, crop: [4]int, has_crop: bool) {
	data := fx.images(kind, rotation, crop, has_crop)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	lease, res := page.page_source_image_regions(page_source(s), 0)
	defer page.image_region_lease_release(&lease)
	testing.expect_value(t, res, page.Resource_Error.None)

	box := crop
	if !has_crop {
		box = FULL_CROP
	}
	placements := fx.image_placements(kind)
	want := make([dynamic]page.Norm_Rect)
	defer delete(want)
	for i in 0 ..< placements.count {
		if r, visible := expected_region(placements.rects[i], rotation, box); visible {
			append(&want, r)
		}
	}
	testing.expect_value(t, len(lease.regions), len(want))
	if len(lease.regions) != len(want) {
		return
	}
	for region, i in lease.regions {
		testing.expect_value(t, region.id, u32(i)) // sequential zero-based IDs in paint order
		testing.expect(t, page.norm_rect_has_area(region.rect))
		testing.expect(t, near(region.rect, want[i], 2), "image placement differs from the oracle")
	}
}

@(test)
single_image_under_cm_in_every_orientation :: proc(t: ^testing.T) {
	for rotation in ([4]int{0, 90, 180, 270}) {
		check_kind(t, .Single, rotation, FULL_CROP, false)
		check_kind(t, .Single, rotation, [4]int{30, 90, 250, 170}, true)
	}
}

@(test)
repeated_and_nested_placements :: proc(t: ^testing.T) {
	check_kind(t, .Repeated, 0, FULL_CROP, false)
	check_kind(t, .Repeated, 90, FULL_CROP, false)
	check_kind(t, .Nested_Form, 0, FULL_CROP, false)
	check_kind(t, .Nested_Form, 270, [4]int{0, 0, 200, 150}, true)
}

@(test)
cropped_out_images_are_not_reported :: proc(t: ^testing.T) {
	// The repeated image at (200,20)-(230,50) lies outside this crop; the others remain.
	check_kind(t, .Repeated, 0, [4]int{0, 60, 150, 200}, true)
	// Entirely outside: the lease is empty but still a successful lease.
	check_kind(t, .Single, 0, [4]int{200, 0, 300, 60}, true)
}

@(test)
negative_controls_and_cycles :: proc(t: ^testing.T) {
	check_kind(t, .Unused, 0, FULL_CROP, false)
	check_kind(t, .Vector_Only, 0, FULL_CROP, false)
	// A form that paints itself terminates with its one real image.
	check_kind(t, .Cyclic_Form, 0, FULL_CROP, false)
}

@(test)
image_scan_failures_are_not_allocation_failures :: proc(t: ^testing.T) {
	data := fx.images(.Single, 0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	defer hooks = {}
	hooks.fail_scan_nil = true
	lease, res := page.page_source_image_regions(page_source(s), 0)
	defer page.image_region_lease_release(&lease)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(lease.regions), 0)
	hooks = {}
	again, ares := page.page_source_image_regions(page_source(s), 0)
	defer page.image_region_lease_release(&again)
	testing.expect_value(t, ares, page.Resource_Error.None)
	testing.expect_value(t, len(again.regions), 1)
}

@(test)
pages_out_of_range_have_empty_image_leases :: proc(t: ^testing.T) {
	data := fx.images(.Single, 0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	lease, res := page.page_source_image_regions(page_source(s), 9)
	defer page.image_region_lease_release(&lease)
	testing.expect(t, res == .None && len(lease.regions) == 0)
}

@(test)
transformed_form_clips_the_image_before_page_rotation :: proc(t: ^testing.T) {
	for angle in ([4]int{0,90,180,270}) {
		check_kind(t, .Clipped_Form, angle, FULL_CROP, false)
		check_kind(t, .Clipped_Form, angle, [4]int{42,74,75,120}, true)
	}
}
