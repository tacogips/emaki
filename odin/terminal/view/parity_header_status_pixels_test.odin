#+test
#+build darwin
package terminal_view

// Rendered V1 header acceptance: the running/cancelling status must appear as
// accent ink left of the Hop button at 1x and 2x, be absent while idle, and an
// intermediate width must show the mode badge clipped before the hint without
// leaking ink past the reserved right edge (button/status reserve).

import "core:fmt"
import "core:strings"
import "core:testing"
import term ".."

@(private = "file")
parity_status_drawn :: proc(v: ^View, prefix: string) -> bool {
	for key, &label in v.labels {
		if !strings.has_prefix(key, prefix) {continue}
		for draw in v.draws {
			if draw.sprite == &label.sprite {return true}
		}
	}
	return false
}

@(private = "file")
accent_px :: proc(p: [4]int) -> bool {
	return abs(p[0] - 136) <= 5 && abs(p[1] - 192) <= 5 && abs(p[2] - 208) <= 5
}

@(private = "file")
header_accent_right_of :: proc(img: Shot, scale, from_x: f64) -> int {
	b := box_of(from_x, 0, LW, HEADER_H, scale)
	b2 := Box{b.l, b.t, min(b.r, img.w), b.b}
	return count(img, b2, accent_px)
}

check_header_status_pixels :: proc(t: ^testing.T, scale: f64) {
	// Idle control on a fresh rig: no accent ink right of the mode badge.
	{
		g: Rig
		if !rig_open(t, &g) {return}
		img, ok := render(t, &g, 1200, LH, scale)
		if testing.expect(t, ok) {
			bx, _, _, _ := button_rect(1200)
			n := header_accent_right_of(img, scale, bx - 260)
			testing.expect_value(t, n, 0)
		}
		rig_close(t, &g)
	}
	for cancelling in ([2]bool{false, true}) {
		g: Rig
		if !rig_open(t, &g) {return}
		defer rig_close(t, &g)
		term.session_insert_text(&g.s, "x")
		req, st, _ := term.session_submit(&g.s, 2)
		if !testing.expect_value(t, st, term.Submit_Status.Dispatched) {term.request_destroy(&req); return}
		phase_label := "running…"
		if cancelling {
			_, changed := term.session_cancel(&g.s)
			testing.expect(t, changed)
			phase_label = "cancelling…"
		}
		img, ok := render(t, &g, 1200, LH, scale)
		if testing.expect(t, ok) {
			bx, _, _, _ := button_rect(1200)
			n := header_accent_right_of(img, scale, bx - 260)
			// At 1x the small status label anti-aliases to ~8-10 solid accent
			// pixels (measured); the idle control above is exactly 0.
			testing.expectf(t, n > int(4 * scale), "status %q accent pixels=%d near button x=%v scale=%v", phase_label, n, bx, scale)
			fmt.printf("header_status scale=%v cancelling=%v accent=%d bx=%v\n", scale, cancelling, n, bx)
			// The status sprite is actually drawn in this frame, not only cached.
			testing.expect(t, parity_status_drawn(&g.v, phase_label))
		}
		term.request_destroy(&req)
	}
}

@(test)
parity_header_status_pixels_1x :: proc(t: ^testing.T) { check_header_status_pixels(t, 1) }

@(test)
parity_header_status_pixels_2x :: proc(t: ^testing.T) { check_header_status_pixels(t, 2) }

// Intermediate width: mode fits, hint is clipped by the right reserve, and no
// header ink crosses that reserve. Width chosen from the measured wide labels.
check_header_intermediate_clip :: proc(t: ^testing.T, scale: f64) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	wide, ok := render(t, &g, 1200, LH, scale)
	if !testing.expect(t, ok) {return}
	mode_w, hint_w := 0.0, 0.0
	for key, l in g.v.labels {
		if strings.has_prefix(key, "TERM: ") {mode_w = l.w}
		if strings.has_prefix(key, HINT_TEXT) {hint_w = l.w}
	}
	if !testing.expect(t, mode_w > 0 && hint_w > mode_w, "wide labels measured") {return}
	// Residual right edge for mode+partial hint but not the whole hint.
	width := min(PAD + mode_w + 30, 2 * PAD + BUTTON_W - 4)
	right := width - PAD // button hidden at this width, so reserve ends at w-PAD
	if !testing.expect(t, width < 2 * PAD + BUTTON_W, "button hidden at intermediate width") {return}
	img, ok2 := render(t, &g, width, LH, scale)
	if !testing.expect(t, ok2) {return}
	testing.expect(t, parity_status_drawn(&g.v, "TERM: "), "mode badge drawn at intermediate width")
	// Mode badge accent ink is present at the left.
	testing.expectf(t, count(img, box_of(PAD, 0, mode_w, HEADER_H, scale), accent_px) > 5, "mode badge pixels at width %v scale %v", width, scale)
	// Nothing but header background at or beyond the right reserve.
	rx := int(right * scale)
	leak := 0
	for y in 0 ..< int(HEADER_H * scale) {
		for x in rx ..< img.w {
			if !near(pixel(img, x, y), HEADER_BG, 2) {leak += 1}
		}
	}
	testing.expect_value(t, leak, 0)
	// The hint is clipped: intermediate header ink is strictly less than wide.
	inter_ink := count(img, Box{0, 0, img.w, int(HEADER_H * scale)}, not_header)
	wide_ink := count(wide, box_of(0, 0, width, HEADER_H, scale), not_header)
	testing.expectf(t, inter_ink > 10 && inter_ink <= wide_ink, "clipped hint ink=%d wide-same-width=%d mode_w=%v hint_w=%v width=%v scale=%v", inter_ink, wide_ink, mode_w, hint_w, width, scale)
	fmt.printf("header_clip scale=%v width=%v right=%v mode_w=%v hint_w=%v ink=%d wide=%d\n", scale, width, right, mode_w, hint_w, inter_ink, wide_ink)
}

@(test)
parity_header_intermediate_clip_1x :: proc(t: ^testing.T) { check_header_intermediate_clip(t, 1) }

@(test)
parity_header_intermediate_clip_2x :: proc(t: ^testing.T) { check_header_intermediate_clip(t, 2) }
