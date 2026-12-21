package pdf_embed

// coords.odin: crop mapping between slot-local samples and absolute page coordinates.
//
// A sample inside the visible crop first becomes q in [0, 10000] through
// page.norm_pt_from_local on the uncut content extent. The absolute coordinate is
// a + floor(q * (b - a) / 10000) for the crop edges [a, b]. Products stay below
// 10000 * 10000 and the proof in proofs/Embed.lean covers the integer rules.
// Float rounding inside page.norm_pt_from_local stays outside that proof.

import page "../page"

// Largest number of retained gesture samples. The last sample is replaced beyond it.
MAX_POINTS :: 1024

FULL_CROP :: page.Norm_Rect{0, 0, 10000, 10000}

// crop_axis maps a clamped q onto an absolute axis value.
crop_axis :: proc(q: u16, a, b: u16) -> u16 {
	qq := u64(min(q, 10000))
	lo := u64(a)
	hi := u64(b)
	if hi < lo {
		hi = lo
	}
	return u16(lo + qq * (hi - lo) / 10000)
}

// crop_point maps a crop-relative point to a full page point.
crop_point :: proc(p: page.Norm_Pt, crop: page.Norm_Rect) -> page.Norm_Pt {
	return page.Norm_Pt{crop_axis(p.x, crop.x0, crop.x1), crop_axis(p.y, crop.y0, crop.y1)}
}

// crop_valid accepts an ordered rectangle with area inside the page.
crop_valid :: proc(c: page.Norm_Rect) -> bool {
	return c.x0 < c.x1 && c.y0 < c.y1 && c.x1 <= 10000 && c.y1 <= 10000
}

// Rect is a logical rectangle with a top left origin.
Rect :: struct {
	x, y, w, h: f32,
}

rect_finite :: proc(r: Rect) -> bool {
	return page.finite_f32(r.x) && page.finite_f32(r.y) && page.finite_f32(r.w) && page.finite_f32(r.h) && page.finite_f32(r.x + r.w) && page.finite_f32(r.y + r.h)
}

rect_has_area :: proc(r: Rect) -> bool {
	return rect_finite(r) && r.w > 0 && r.h > 0
}

rect_contains :: proc(r: Rect, x, y: f32) -> bool {
	return x >= r.x && y >= r.y && x <= r.x + r.w && y <= r.y + r.h
}

rect_intersect :: proc(a, b: Rect) -> Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.w, b.x + b.w)
	y1 := min(a.y + a.h, b.y + b.h)
	if x1 <= x0 || y1 <= y0 {
		return {}
	}
	return Rect{x0, y0, x1 - x0, y1 - y0}
}

// sample_to_page maps a slot sample to a full page point. The content rectangle is the
// uncut fitted crop. Samples outside it clamp onto the crop edge when clamp is set and
// are rejected otherwise.
sample_to_page :: proc(content: Rect, crop: page.Norm_Rect, x, y: f32, clamp: bool) -> (page.Norm_Pt, bool) {
	if !page.finite_f32(x) || !page.finite_f32(y) || !rect_has_area(content) {
		return {}, false
	}
	if !clamp && !rect_contains(content, x, y) {
		return {}, false
	}
	q := page.norm_pt_from_local(x - content.x, y - content.y, content.w, content.h)
	return crop_point(q, crop), true
}

// page_to_content maps a full page rectangle to content space after clipping it to
// the crop. A rectangle outside the crop yields false.
page_rect_to_content :: proc(content: Rect, crop: page.Norm_Rect, r: page.Norm_Rect) -> (Rect, bool) {
	x0 := max(r.x0, crop.x0)
	y0 := max(r.y0, crop.y0)
	x1 := min(r.x1, crop.x1)
	y1 := min(r.y1, crop.y1)
	if x0 >= x1 || y0 >= y1 || !rect_has_area(content) {
		return {}, false
	}
	cw := f32(crop.x1 - crop.x0)
	ch := f32(crop.y1 - crop.y0)
	return Rect {
			content.x + content.w * f32(x0 - crop.x0) / cw,
			content.y + content.h * f32(y0 - crop.y0) / ch,
			content.w * f32(x1 - x0) / cw,
			content.h * f32(y1 - y0) / ch,
		},
		true
}

// fit_crop fits a crop of the given pixel aspect inside the slot and centres it.
fit_content :: proc(slot: Rect, aspect_w, aspect_h: f32) -> (Rect, bool) {
	if !rect_has_area(slot) || !page.finite_f32(aspect_w) || !page.finite_f32(aspect_h) || aspect_w <= 0 || aspect_h <= 0 {
		return {}, false
	}
	s := min(slot.w / aspect_w, slot.h / aspect_h)
	w := aspect_w * s
	h := aspect_h * s
	if !(w > 0) || !(h > 0) {
		return {}, false
	}
	return Rect{slot.x + (slot.w - w) / 2, slot.y + (slot.h - h) / 2, w, h}, true
}
