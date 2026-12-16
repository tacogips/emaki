package editor_video_decisions

import "core:math"

// Rectangles and points use window points and half-open edges. The caller
// establishes pixel coverage and sibling ordering before using this result.
Control_Rect :: struct { x, y, w, h: f64 }
Control_Hit :: enum { None, Toggle, Seek }

control_hit :: proc(slot, clip: Control_Rect, x, y: f64) -> (Control_Hit, f64) {
	values := [10]f64{slot.x, slot.y, slot.w, slot.h, clip.x, clip.y, clip.w, clip.h, x, y}
	for v in values {
		if math.is_nan(v) || math.is_inf(v) {return .None, 0}
	}
	if slot.w < 48 || slot.h < 32 || clip.w <= 0 || clip.h <= 0 {return .None, 0}
	right, bottom := slot.x + slot.w, slot.y + slot.h
	clip_right, clip_bottom := clip.x + clip.w, clip.y + clip.h
	if math.is_inf(right) || math.is_inf(bottom) || math.is_inf(clip_right) || math.is_inf(clip_bottom) {return .None, 0}
	if x < slot.x || x >= right || y < bottom-20 || y >= bottom ||
		x < clip.x || x >= clip_right || y < clip.y || y >= clip_bottom {return .None, 0}
	if x < slot.x+24 {return .Toggle, 0}
	return .Seek, (x - (slot.x+24)) / (slot.w-24)
}
