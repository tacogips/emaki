package editor_video_decisions

import "core:math"

// Destination stays unclamped so clipping cannot rescale the video.
Region_Axis :: struct {
	origin,extent: i64,
	clip_origin,clip_extent: i64,
}

Axis_Status :: enum { Invalid, Empty, Visible }

EDGE_LIMIT :: 1 << 52

// The validated integer domain matches Geometry.lean. No subtraction is
// performed before both endpoints and the caller's pixel clip are checked.
region_axis :: proc(lo,hi,clip_lo,clip_hi,target: i64) -> (Region_Axis,Axis_Status) {
	if target < 1 || target > 16384 || lo < -EDGE_LIMIT || hi > EDGE_LIMIT ||
	   lo > hi || clip_lo < 0 || clip_hi > target || clip_lo > clip_hi {return {},.Invalid}
	left,right := max(lo,clip_lo),min(hi,clip_hi)
	if left >= right {return {},.Empty}
	return {lo,hi-lo,left,right-left},.Visible
}

// Round an edge at pixel centers. The division must precede scaling.
@(private)
device_edge :: proc(edge,logical: f64,target: i64) -> (i64,bool) {
	p := math.ceil(edge/logical*f64(target)-0.5)
	if math.is_nan(p) || abs(p) > EDGE_LIMIT {return 0,false}
	return i64(p),true
}

project_axis :: proc(start,end,logical: f64,clip_lo,clip_hi,target: i64) -> (Region_Axis,Axis_Status) {
	if !(logical > 0) || math.is_inf(logical) || !(start < end) ||
	   target < 1 || target > 16384 {return {},.Invalid}
	lo,a := device_edge(start,logical,target)
	hi,b := device_edge(end,logical,target)
	if !a || !b {return {},.Invalid}
	return region_axis(lo,hi,clip_lo,clip_hi,target)
}
