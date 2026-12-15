#+build darwin
package pdf_reader

import "core:testing"
import metal "../../vendor/gekko/metal"

// Exercise the cache upload, image painter and reader ticket as one consumer.
// Cropping must preserve all samples, including interpolated texels, even at
// half-pixel ties. The independent oracle uses exact integer center coordinates.
@(test)
test_fractional_parent_clip_preserves_texels :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {
		return
	}
	defer rig_destroy(&rig)
	if !rig_gpu(t, &rig) {
		return
	}
	e: Env
	ready := env_init(t, &e, 5, rig.renderer.device)
	defer env_destroy(t, &e)
	if !ready {
		return
	}
	r: Reader
	if !gpu_reader(t, &e, &r) {
		return
	}
	defer reader_release(&r)

	// X scale 5/4, Y scale 3/2. All four clip edges hit pixel centers.
	p := gpu_params(1)
	p.pixels = {875, 1350}
	if !warm_frame(t, &rig, &e, &r, p) {
		return
	}
	full, full_ok := draw_params(t, &rig, &e, &r, p, nil)
	if !full_ok {
		return
	}
	p.clip = metal.Rect{102, 101, 400, 500}
	crop, crop_ok := draw_params(t, &rig, &e, &r, p, nil)
	if !crop_ok {
		return
	}
	// Independent palette probes also reject two identically blank or flipped frames.
	points, colors := QUADRANTS, QUADRANT_COLORS
	for pt, i in points {
		got := pixel_at(crop, pt.x * 5 / 4, pt.y * 3 / 2)
		testing.expectf(t, near(got, colors[i], 2), "quadrant %d got %v", i, got)
	}
	covered := 0
	for y in 0 ..< crop.h {
		for x in 0 ..< crop.w {
			// Logical center = ((2x+1)*2/5, (2y+1)/3).
			cx, cy := (2 * x + 1) * 2, 2 * y + 1
			want := clear_bytes()
			if 102 * 5 <= cx && cx < 502 * 5 && 101 * 3 <= cy && cy < 601 * 3 {
				want = pixel_at(full, x, y)
				covered += 1
			}
			got := pixel_at(crop, x, y)
			if got != want {
				testing.expectf(t, false, "pixel (%d,%d) got %v want %v", x, y, got, want)
				return
			}
		}
	}
	testing.expect_value(t, covered, 500 * 750)
	testing.expect_value(t, e.reg.live_leases, 0)
	testing.expect_value(t, e.reg.live_tickets, 0)
}
