#+build darwin
#+test
package editor_video

import "core:testing"
import paint "../rich_paint"
import d "decisions"
import pb "../../vendor/gekko/pixel_buffer"

@(test)
native_region_retains_negative_destination_and_excludes_controls :: proc(t: ^testing.T) {
	req := paint.Media_Request{
		slot={-10,-2,100,60},clip={2,4,60,50},clip_px={4,12,124,162},
		logical={100,80},pixels={200,240},scale={2,3},
	}
	r,s := content_region(req)
	testing.expect_value(t,s,d.Axis_Status.Visible)
	testing.expect_value(t,r.destination,pb.Pixel_Rect{-20,-6,200,120})
	testing.expect_value(t,r.clip,pb.Pixel_Rect{4,12,120,102})
	testing.expect_value(t,r.orientation,pb.Orientation.Identity)
	req.clip_px.bottom -= 1
	_,s = content_region(req)
	testing.expect_value(t,s,d.Axis_Status.Invalid)
	req.clip = {0,40,60,10}
	req.clip_px = {0,120,120,150}
	_,s = content_region(req)
	testing.expect_value(t,s,d.Axis_Status.Empty)
	req.slot.width = 47
	req.clip.width = 37
	req.clip_px.right = 74
	r,s = content_region(req)
	testing.expect_value(t,s,d.Axis_Status.Visible)
	testing.expect_value(t,r.destination.height,i64(180))
	testing.expect_value(t,r.clip,pb.Pixel_Rect{0,120,74,30})
}
