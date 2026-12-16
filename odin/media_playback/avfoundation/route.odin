package avfoundation

import mp ".."

// Route_Input contains measured decoder properties. Classification never maps a
// pixel buffer or dereferences its base address.
Route_Input :: struct {
	prefer_native, image_present, bgra, planar, opaque, surface: bool,
	planes: u32,
	natural_w, natural_h, image_w, image_h, output_w, output_h: u32,
	rotation: Rotation,
	left, right, top, bottom, pitch, size: u64,
}

Route_Kind :: enum u8 { Rejected, Native, Software }
Route_Plan :: struct {
	kind: Route_Kind,
	reason: mp.Fallback_Reason,
	err: mp.Error,
	offset, span: u64,
}

// classify checks the active rectangle before deciding whether it can be used
// directly. Fallback reasons are ordered so diagnostics remain deterministic.
classify :: proc(i: Route_Input) -> Route_Plan {
	if !i.image_present {return {err = .Decode}}
	if !i.bgra || i.planar || i.planes != 0 || i.natural_w == 0 || i.natural_h == 0 ||
	   i.natural_w > 16384 || i.natural_h > 16384 ||
	   i.image_w != i.natural_w || i.image_h != i.natural_h ||
	   u8(i.rotation) > u8(Rotation.R270) {
		return {err = .Unsupported}
	}
	_, _, err := mp.layout(i.output_w, i.output_h)
	if err != .None {return {err = err}}
	offset, span, bounds_err := active_bounds(i.natural_w, i.natural_h, i.left, i.right, i.top, i.bottom, i.pitch, i.size)
	if bounds_err != .None {return {err = bounds_err}}
	plan := Route_Plan{kind = .Software, offset = offset, span = span}
	switch {
	case !i.prefer_native: plan.reason = .Requested
	case i.rotation != .R0 || i.output_w != i.natural_w || i.output_h != i.natural_h: plan.reason = .Transform
	case !i.opaque: plan.reason = .Opacity
	case i.left != 0 || i.right != 0 || i.top != 0 || i.bottom != 0: plan.reason = .Extended
	case !i.surface: plan.reason = .Missing_Surface
	case: plan.kind = .Native
	}
	return plan
}
