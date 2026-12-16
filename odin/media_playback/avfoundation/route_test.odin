#+test
package avfoundation

import "core:testing"
import mp ".."

@(test)
route_measured_layout_and_precedence :: proc(t: ^testing.T) {
	i := Route_Input{prefer_native = true, image_present = true, bgra = true, opaque = true, surface = true,
		natural_w = 318, natural_h = 192, image_w = 318, image_h = 192,
		output_w = 318, output_h = 192, pitch = 1280, size = 191*1280+1272}
	p := classify(i)
	testing.expect_value(t, p.kind, Route_Kind.Native)
	testing.expect_value(t, p.span, i.size)
	i.size -= 1
	testing.expect_value(t, classify(i).err, mp.Error.Truncated)
	i.size += 1
	i.prefer_native = false
	i.opaque = false
	i.surface = false
	testing.expect_value(t, classify(i).reason, mp.Fallback_Reason.Requested)
	i.prefer_native = true
	i.output_w = 160
	testing.expect_value(t, classify(i).reason, mp.Fallback_Reason.Transform)
	i.output_w = 318
	testing.expect_value(t, classify(i).reason, mp.Fallback_Reason.Opacity)
	i.opaque = true
	testing.expect_value(t, classify(i).reason, mp.Fallback_Reason.Missing_Surface)
	i.left = 1
	i.pitch = 1280
	i.size = 192*1280
	testing.expect_value(t, classify(i).reason, mp.Fallback_Reason.Extended)
	i.image_present = false
	testing.expect_value(t, classify(i).err, mp.Error.Decode)
}

// Malformed measured layouts must be rejected even if software was requested;
// fallback cannot make a malformed buffer safe to read.
@(test)
route_rejects_invalid_measurements_before_fallback :: proc(t: ^testing.T) {
	base := Route_Input{image_present = true, bgra = true, opaque = true, surface = true,
		natural_w = 2, natural_h = 2, image_w = 2, image_h = 2,
		output_w = 2, output_h = 2, pitch = 8, size = 16}
	i := base
	i.bgra = false
	p := classify(i)
	testing.expect_value(t, p.kind, Route_Kind.Rejected)
	testing.expect_value(t, p.err, mp.Error.Unsupported)
	i = base; i.planar = true
	testing.expect_value(t, classify(i).err, mp.Error.Unsupported)
	i = base; i.planes = 1
	testing.expect_value(t, classify(i).err, mp.Error.Unsupported)
	i = base; i.image_w = 3
	testing.expect_value(t, classify(i).err, mp.Error.Unsupported)
	i = base; i.image_h = 3
	testing.expect_value(t, classify(i).err, mp.Error.Unsupported)
	i = base; i.pitch = 7
	testing.expect_value(t, classify(i).err, mp.Error.Metadata)
	i = base; i.size = 15
	p = classify(i)
	testing.expect_value(t, p.kind, Route_Kind.Rejected)
	testing.expect_value(t, p.err, mp.Error.Truncated)
	testing.expect_value(t, p.offset, u64(0))
	testing.expect_value(t, p.span, u64(0))
}

// Every combination must choose the first applicable reviewed fallback reason.
// Keep the allocation valid even when extended pixels are present.
@(test)
route_all_fallback_combinations :: proc(t: ^testing.T) {
	for mask in 0..<32 {
		i := Route_Input{prefer_native = mask & 1 == 0, image_present = true,
			bgra = true, opaque = mask & 4 == 0, surface = mask & 16 == 0,
			natural_w = 2, natural_h = 2, image_w = 2, image_h = 2,
			output_w = 2, output_h = 2, pitch = 12, size = 24}
		if mask & 2 != 0 {i.output_w = 1}
		if mask & 8 != 0 {i.left = 1}
		p := classify(i)
		expected_kind := Route_Kind.Software
		expected_reason := mp.Fallback_Reason.Requested
		if mask & 1 != 0 {} else if mask & 2 != 0 {
			expected_reason = .Transform
		} else if mask & 4 != 0 {
			expected_reason = .Opacity
		} else if mask & 8 != 0 {
			expected_reason = .Extended
		} else if mask & 16 != 0 {
			expected_reason = .Missing_Surface
		} else {
			expected_kind = .Native
			expected_reason = .None
		}
		testing.expect_value(t, p.err, mp.Error.None)
		testing.expect_value(t, p.kind, expected_kind)
		testing.expect_value(t, p.reason, expected_reason)
	}
}
