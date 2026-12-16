#+build darwin
#+test
package video_pass

import "core:testing"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"
import pb "../../vendor/gekko/pixel_buffer"

@(test)
geometry_preserves_unclipped_destination :: proc(t: ^testing.T) {
	req := rp.Media_Request {
		slot = {-10, 10, 80, 60}, clip = {0, 10, 60, 40},
		clip_px = {0, 10, 60, 50}, logical = {100, 100}, pixels = {100, 100},
	}
	region, visible, err := content_region(req)
	testing.expect_value(t, err, rp.Error.None)
	testing.expect_value(t, visible, true)
	testing.expect_value(t, region, pb.Region{{-10, 10, 80, 40}, {0, 10, 60, 40}, .Identity})
	out, ok, narrow_err := narrow(req, gpu.Pixel_Box{20, 0, 50, 100})
	testing.expect_value(t, narrow_err, rp.Error.None)
	testing.expect_value(t, ok, true)
	testing.expect_value(t, out.clip_px, gpu.Pixel_Box{20, 10, 50, 50})
	region, visible, err = content_region(out)
	testing.expect_value(t, err, rp.Error.None)
	testing.expect_value(t, visible, true)
	testing.expect_value(t, region, pb.Region{{-10, 10, 80, 40}, {20, 10, 30, 40}, .Identity})
}

@(test)
geometry_full_parent_preserves_fractional_clip :: proc(t: ^testing.T) {
	req := rp.Media_Request {
		slot = {0, 0, 20, 20}, clip = {0.25, 1.25, 10, 10},
		clip_px = {0, 1, 10, 11}, logical = {100, 100}, pixels = {100, 100},
	}
	out, visible, err := narrow(req, gpu.Pixel_Box{0, 0, 100, 100})
	testing.expect_value(t, err, rp.Error.None)
	testing.expect_value(t, visible, true)
	testing.expect_value(t, out.clip, req.clip)
	testing.expect_value(t, out.clip_px, req.clip_px)
}

@(test)
geometry_rejects_inconsistent_clip_and_skips_disjoint_parent :: proc(t: ^testing.T) {
	req := rp.Media_Request {
		slot = {0, 0, 20, 20}, clip = {0, 0, 20, 20},
		clip_px = {0, 0, 20, 20}, logical = {100, 100}, pixels = {100, 100},
	}
	_, visible, err := narrow(req, gpu.Pixel_Box{30, 30, 40, 40})
	testing.expect_value(t, visible, false)
	testing.expect_value(t, err, rp.Error.None)
	req.clip_px.right = 19
	_, visible, err = narrow(req, gpu.Pixel_Box{0, 0, 100, 100})
	testing.expect_value(t, visible, false)
	testing.expect_value(t, err, rp.Error.Bad_Input)
}
