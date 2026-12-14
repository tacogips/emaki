// camera.odin: fixed-point camera transforms (camera.rs). All procedures are pure value
// operations and never allocate.
package diagram

Fp_Pt :: struct {
	x, y: i64,
}

Fp_Rect :: struct {
	min_x, min_y, max_x, max_y: i64,
}

// Pan in hundredths of a world unit, zoom in units of 1/10_000. Build with camera_make so the
// zoom is clamped to [MIN_ZOOM, MAX_ZOOM]; a zero zoom field is treated as MIN_ZOOM by the
// inverse transforms instead of dividing by zero.
Diagram_Camera :: struct {
	pan_x, pan_y: i64,
	zoom:         u32,
}

camera_default :: proc "contextless" () -> Diagram_Camera {
	return Diagram_Camera{0, 0, ZOOM_SCALE}
}

clamp_zoom :: proc "contextless" (z: u32) -> u32 {
	if z < MIN_ZOOM {return MIN_ZOOM}
	if z > MAX_ZOOM {return MAX_ZOOM}
	return z
}

camera_make :: proc "contextless" (pan_x, pan_y: i64, zoom: u32) -> Diagram_Camera {
	return Diagram_Camera{pan_x, pan_y, clamp_zoom(zoom)}
}

@(private = "file")
safe_zoom :: #force_inline proc "contextless" (z: u32) -> i128 {
	if z == 0 {return MIN_ZOOM}
	return i128(z)
}

// T((v - pan) * zoom / 10000)
@(private = "file")
w2s_axis :: #force_inline proc "contextless" (v, pan: i64, zoom: u32) -> i64 {
	return i64((i128(v) - i128(pan)) * i128(zoom) / ZOOM_SCALE)
}

// pan + T(v * 10000 / zoom)
@(private = "file")
s2w_axis :: #force_inline proc "contextless" (v, pan: i64, zoom: u32) -> i64 {
	return i64(i128(v) * ZOOM_SCALE / safe_zoom(zoom) + i128(pan))
}

camera_world_to_screen :: proc "contextless" (c: Diagram_Camera, p: Fp_Pt) -> Fp_Pt {
	return Fp_Pt{w2s_axis(p.x, c.pan_x, c.zoom), w2s_axis(p.y, c.pan_y, c.zoom)}
}

camera_screen_to_world :: proc "contextless" (c: Diagram_Camera, p: Fp_Pt) -> Fp_Pt {
	return Fp_Pt{s2w_axis(p.x, c.pan_x, c.zoom), s2w_axis(p.y, c.pan_y, c.zoom)}
}

// Changes zoom while keeping the world point under screen point `p` fixed (up to the truncated
// inverse term, which is reused exactly so the anchor cancels).
camera_zoom_at :: proc "contextless" (c: Diagram_Camera, p: Fp_Pt, zoom: u32) -> Diagram_Camera {
	z := clamp_zoom(zoom)
	world := camera_screen_to_world(c, p)
	axis :: proc "contextless" (v, w: i64, z: u32) -> i64 {
		return i64(i128(w) - i128(v) * ZOOM_SCALE / i128(z))
	}
	return Diagram_Camera{axis(p.x, world.x, z), axis(p.y, world.y, z), z}
}

camera_fit_to_bounds :: proc "contextless" (b: Fp_Rect, vw, vh, margin: i64) -> Diagram_Camera {
	width := max(i128(b.max_x) - i128(b.min_x), 1)
	height := max(i128(b.max_y) - i128(b.min_y), 1)
	usable_w := max(i128(vw) - 2 * i128(margin), 0)
	usable_h := max(i128(vh) - 2 * i128(margin), 0)
	zw := usable_w * ZOOM_SCALE / width
	zh := usable_h * ZOOM_SCALE / height
	zr := min(zw, zh)
	zr = max(zr, MIN_ZOOM)
	zr = min(zr, MAX_ZOOM)
	z := u32(zr)
	axis :: proc "contextless" (lo, hi, viewport: i64, z: u32) -> i64 {
		return i64((i128(lo) + i128(hi)) / 2 - i128(viewport) * ZOOM_SCALE / (2 * i128(z)))
	}
	return Diagram_Camera{axis(b.min_x, b.max_x, vw, z), axis(b.min_y, b.max_y, vh, z), z}
}

camera_zoom_f64 :: proc "contextless" (c: Diagram_Camera) -> f64 {
	return f64(c.zoom) / f64(ZOOM_SCALE)
}

camera_from_f64 :: proc "contextless" (x, y, zoom: f64) -> Diagram_Camera {
	return camera_make(fp100(x), fp100(y), sat_u32(round_half_away(zoom * f64(ZOOM_SCALE))))
}

camera_world_to_screen_f64 :: proc "contextless" (c: Diagram_Camera, x, y: f64) -> (f64, f64) {
	z := camera_zoom_f64(c)
	return (x - f64(c.pan_x) / 100.0) * z, (y - f64(c.pan_y) / 100.0) * z
}

camera_screen_to_world_f64 :: proc "contextless" (c: Diagram_Camera, x, y: f64) -> (f64, f64) {
	z := camera_zoom_f64(c)
	return x / z + f64(c.pan_x) / 100.0, y / z + f64(c.pan_y) / 100.0
}

// (x, y, right, bottom): inverse of the origin then of the viewport corner.
camera_visible_world_rect :: proc "contextless" (c: Diagram_Camera, vw, vh: f64) -> (f64, f64, f64, f64) {
	x, y := camera_screen_to_world_f64(c, 0.0, 0.0)
	r, b := camera_screen_to_world_f64(c, vw, vh)
	return x, y, r, b
}
