#+build darwin
package editor_video

import d "decisions"
import paint "../rich_paint"
import pb "../../vendor/gekko/pixel_buffer"

// Project the full content area, independently intersecting the already
// validated paint clip. Callers must also check the live placement token,
// display stamp and actual target before handing off the region.
content_region :: proc(req: paint.Media_Request) -> (pb.Region,d.Axis_Status) {
	w,h := req.pixels.x,req.pixels.y
	if w < 1 || h < 1 || w > 16384 || h > 16384 {return {},.Invalid}
	box,covered := paint.rect_pixel_box(req.clip,req.logical.x,req.logical.y,w,h)
	if !covered || box != req.clip_px {return {},.Invalid}
	slot := req.slot
	bottom := slot.y+slot.height
	if slot.width >= 48 && slot.height >= 32 {bottom -= 20}
	x,xs := d.project_axis(slot.x,slot.x+slot.width,req.logical.x,i64(box.left),i64(box.right),i64(w))
	y,ys := d.project_axis(slot.y,bottom,req.logical.y,i64(box.top),i64(box.bottom),i64(h))
	if xs == .Invalid || ys == .Invalid {return {},.Invalid}
	if xs == .Empty || ys == .Empty {return {},.Empty}
	return {
		destination={x.origin,y.origin,x.extent,y.extent},
		clip={x.clip_origin,y.clip_origin,x.clip_extent,y.clip_extent},
		orientation=.Identity,
	},.Visible
}
