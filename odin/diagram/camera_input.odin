// Checked input transforms for diagram editors. Origin is the world point
// at screen (0,0). A renderer using (world + offset)*zoom passes -offset.
package diagram

@(private = "file")
representable :: #force_inline proc "contextless" (v: $T) -> bool where T == i128 || T == f64 {
	when T == i128 {
		return v >= i128(min(i64)) && v <= i128(max(i64))
	} else {
		return is_finite(v)
	}
}

// Keep operation order identical for both conventions. i128 holds the
// widened product and division truncates toward zero. Floating hosts use
// scale=1 and pass the actual (already clamped) positive zoom factors.
@(private = "file")
reanchor :: #force_inline proc "contextless" (origin, cursor: [2]$T, scale, before, after: T) -> ([2]T, bool) where T == i128 || T == f64 {
	next: [2]T
	for s, i in cursor {
		world := origin[i] + s*scale/before
		if !representable(world) {return origin,false}
		next[i] = world - s*scale/after
		if !representable(next[i]) {return origin,false}
	}
	if before == after {return origin,true}
	return next,true
}

camera_zoom_at_checked :: proc "contextless" (c: Diagram_Camera, p: Fp_Pt, zoom: u32) -> (Diagram_Camera, bool) {
	z := clamp_zoom(zoom)
	next, ok := reanchor([2]i128{i128(c.pan_x),i128(c.pan_y)}, {i128(p.x),i128(p.y)}, ZOOM_SCALE, safe_zoom(c.zoom), i128(z))
	if !ok {return c,false}
	return Diagram_Camera{i64(next.x),i64(next.y),z},true
}

camera_screen_to_world_checked :: proc "contextless" (c: Diagram_Camera, p: Fp_Pt) -> (Fp_Pt, bool) {
	z := safe_zoom(c.zoom)
	x := i128(c.pan_x) + i128(p.x)*ZOOM_SCALE/z
	y := i128(c.pan_y) + i128(p.y)*ZOOM_SCALE/z
	if !representable(x) || !representable(y) {return {},false}
	return Fp_Pt{i64(x),i64(y)},true
}

camera_reanchor_f64 :: proc "contextless" (origin, cursor: [2]f64, before, after: f64) -> ([2]f64, bool) {
	if !is_finite(before) || !is_finite(after) || before <= 0 || after <= 0 {return origin,false}
	return reanchor(origin,cursor,1,before,after)
}

// Translate from the initial press, never the last preview. The caller
// owns capture, snapping, document bounds, history and commit/cancellation.
// ticks/scale is the positive zoom frozen at pointer down.
camera_drag_origin :: proc "contextless" (initial, press, cursor: [2]f64, ticks, scale: u32) -> ([2]f64, bool) {
	if ticks == 0 || scale == 0 {return initial,false}
	next := initial + (cursor - press)*f64(scale)/f64(ticks)
	if !is_finite(next.x) || !is_finite(next.y) {return initial,false}
	return next,true
}
