#+build darwin
package video_pass

import "core:math"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"
import pb "../../vendor/gekko/pixel_buffer"
import d "decisions"

// Clip in device pixels first. A full parent must preserve the exact
// published logical coordinates, including fractional origins.
@(private)
narrow :: proc(req: rp.Media_Request, parent: gpu.Pixel_Box) -> (rp.Media_Request, bool, rp.Error) {
	l, p := req.logical, req.pixels
	box, ok := rp.rect_pixel_box(req.clip, l.x, l.y, p.x, p.y)
	if !ok || box != req.clip_px || !rp.rect_finite(req.slot) || rp.rect_empty(req.slot) ||
	   parent.left < 0 || parent.top < 0 || parent.right > p.x || parent.bottom > p.y ||
	   parent.left > parent.right || parent.top > parent.bottom {
		return {}, false, .Bad_Input
	}
	if (parent == gpu.Pixel_Box{0, 0, p.x, p.y}) {return req, true, .None}
	out := req
	out.clip_px = {max(box.left, parent.left), max(box.top, parent.top),
	               min(box.right, parent.right), min(box.bottom, parent.bottom)}
	if rp.box_empty(out.clip_px) {return {}, false, .None}
	left := f64(parent.left) / f64(p.x) * l.x
	top := f64(parent.top) / f64(p.y) * l.y
	right := f64(parent.right) / f64(p.x) * l.x
	bottom := f64(parent.bottom) / f64(p.y) * l.y
	out.clip = rp.rect_intersect(req.clip, {left, top, right-left, bottom-top})
	actual, visible := rp.rect_pixel_box(out.clip, l.x, l.y, p.x, p.y)
	if !visible || actual != out.clip_px {return {}, false, .Bad_Input}
	return out, true, .None
}

@(private)
signed_edge :: proc(edge, extent: f64, pixels: int) -> (i64, bool) {
	if !rp.finite64(edge) || !rp.finite64(extent) || extent <= 0 || pixels <= 0 || pixels > 16384 {
		return 0, false
	}
	x := math.ceil((edge / extent) * f64(pixels) - 0.5)
	if !rp.finite64(x) || abs(x) > f64(d.AXIS_LIMIT) {return 0, false}
	return i64(x), true
}

// Never clamp the destination. Cropping it would stretch the visible UVs.
@(private)
content_region :: proc(req: rp.Media_Request) -> (pb.Region, bool, rp.Error) {
	s, l, p, b := req.slot, req.logical, req.pixels, req.clip_px
	h := s.height
	if s.width >= 48 && h >= 32 {h -= 20}
	x0, a := signed_edge(s.x, l.x, p.x)
	x1, c := signed_edge(s.x+s.width, l.x, p.x)
	y0, e := signed_edge(s.y, l.y, p.y)
	y1, f := signed_edge(s.y+h, l.y, p.y)
	if !a || !c || !e || !f || x1 < x0 || y1 < y0 {return {}, false, .Bad_Input}
	x, vx := d.clip_axis({x0, x1}, {i64(b.left), i64(b.right)}, i64(p.x))
	y, vy := d.clip_axis({y0, y1}, {i64(b.top), i64(b.bottom)}, i64(p.y))
	if !vx || !vy {return {}, false, .None}
	return {{x0, y0, x1-x0, y1-y0}, {x.lo, y.lo, x.hi-x.lo, y.hi-y.lo}, .Identity}, true, .None
}
