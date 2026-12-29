package drawing

// Zoom about a canvas-local point. Invalid input leaves the camera untouched.
zoom_at :: proc "contextless" (camera: ^Canvas_Camera, at: Pt, factor: f32) -> bool {
	if camera == nil || !finite(factor) || factor <= 0 {return false}
	world, ok := screen_to_world(camera^, at)
	if !ok {return false}
	next := camera^
	next.zoom = f32(clamp(f64(next.zoom) * f64(factor), 0.2, 4.0))
	if next.zoom != camera.zoom {
		next.pan_x = world.x - at.x / next.zoom
		next.pan_y = world.y - at.y / next.zoom
	}
	if !camera_finite(next) {return false}
	camera^ = next
	return true
}
