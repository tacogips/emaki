#+test
#+build darwin
package terminal_view

import "core:fmt"
import "core:strings"
import "core:testing"
import term ".."

// Rendered-header helpers shared by the four narrow-header tests: every test
// asserts on readback pixels, not only on cached label keys. Ink means a
// pixel that is neither the header background nor the clear/content
// background: at widths <= 2*PAD the content rect is invalid and production
// encodes a suspended clear-only (BG) frame without ever reaching
// paint_header, so a narrow frame's header band is pure BG, not HEADER_BG.
@(private = "file")
narrow_header_ink :: proc(img: Shot, scale: f64) -> int {
	h := min(img.h, int(HEADER_H * scale))
	ink :: proc(p: [4]int) -> bool { return !near(p, HEADER_BG, 2) && !near(p, BG, 2) }
	return count(img, Box{0, 0, img.w, h}, ink)
}

@(private = "file")
narrow_accent_px :: proc(p: [4]int) -> bool {
	return abs(p[0] - 136) <= 5 && abs(p[1] - 192) <= 5 && abs(p[2] - 208) <= 5
}

@(private = "file")
parity_narrow_header_box :: proc(img: Shot, scale: f64) -> Box {
	return Box{0, 0, img.w, min(img.h, int(HEADER_H * scale))}
}

// narrow_status_drawn: the label sprite is in this frame's draw list.
@(private = "file")
narrow_status_drawn :: proc(v: ^View, prefix: string) -> bool {
	for key, &label in v.labels {
		if !strings.has_prefix(key, prefix) {continue}
		for draw in v.draws {
			if draw.sprite == &label.sprite {return true}
		}
	}
	return false
}

// A fresh narrow frame must not allocate the invisible button label, even while
// a running status competes for the same header space. Exercise real encoding.
@(test)
parity_narrow_header_does_not_build_hidden_button :: proc(t: ^testing.T) {
	scales := [2]f64{1, 2}
	for scale in scales {
		g: Rig
		if !rig_open(t, &g) {continue}
		term.session_insert_text(&g.s, "x")
		req, st, _ := term.session_submit(&g.s, 2)
		if testing.expect_value(t, st, term.Submit_Status.Dispatched) {
			img, ok := render(t, &g, 100, LH, scale)
			testing.expect(t, ok)
			if ok {
				// Rendered pixels, not only cached labels: the narrow header is
				// pure header background outside the clipped mode badge, with
				// no gold button ink and no running-status accent ink.
				testing.expect_value(t, img.w, int(100 * scale))
				testing.expect(t, near(pixel(img, 1, 1), HEADER_BG))
				gold, accent := 0, 0
				for y in 0 ..< int(HEADER_H * scale) {
					for x in 0 ..< img.w {
						px := pixel(img, x, y)
						if abs(px[0] - 235) <= 3 && abs(px[1] - 203) <= 3 && abs(px[2] - 139) <= 3 {gold += 1}
						if x >= int(90 * scale) && abs(px[0] - 136) <= 5 && abs(px[1] - 192) <= 5 && abs(px[2] - 208) <= 5 {accent += 1}
					}
				}
				testing.expect_value(t, gold, 0)
				testing.expect_value(t, accent, 0)
			}
			for key in g.v.labels {
				testing.expect(t, !strings.has_prefix(key, "Hop Jump (f)\x00"))
			}
			term.request_destroy(&req)
		}
		rig_close(t, &g)
	}
}

// Cancellation has a wider label than running and must obey the same fit rule.
@(test)
parity_cancelling_status_requires_space :: proc(t: ^testing.T) {
	scales := [2]f64{1, 2}
	widths := [3]f64{5, 20, 1200}
	for scale in scales {
		for width in widths {
			g: Rig
			if !rig_open(t, &g) {continue}
			term.session_insert_text(&g.s, "x")
			req, st, _ := term.session_submit(&g.s, 2)
			if testing.expect_value(t, st, term.Submit_Status.Dispatched) {
				_, changed := term.session_cancel(&g.s)
				testing.expect(t, changed)
				img, ok := render(t, &g, width, LH, scale)
				testing.expect(t, ok)
				found := false
				for key in g.v.labels {
					if strings.has_prefix(key, "cancelling…\x00") {found = true}
				}
				testing.expect_value(t, found, width == 1200)
				if ok {
					// Rendered pixels: hidden at narrow widths (suspended
					// clear-only frame: no header ink at all), accent status
					// ink at the wide control.
					ink := narrow_header_ink(img, scale)
					accent := count(img, parity_narrow_header_box(img, scale), narrow_accent_px)
					fmt.printf("narrow_header cancelling scale=%v width=%v ink=%d accent=%d\n", scale, width, ink, accent)
					if width == 1200 {
						testing.expectf(t, accent > int(4 * scale), "cancelling accent pixels=%d scale=%v", accent, scale)
						testing.expect(t, narrow_status_drawn(&g.v, "cancelling…"), "cancelling label drawn")
					} else {
						testing.expect_value(t, ink, 0)
						testing.expect_value(t, accent, 0)
					}
				}
				term.request_destroy(&req)
			}
			rig_close(t, &g)
		}
	}
}

// A running status should only be allocated when the header has space.
// Fresh caches and a wide positive control distinguish omission from failure.
@(test)
parity_header_status_requires_space :: proc(t: ^testing.T) {
	scales := [2]f64{1, 2}
	widths := [3]f64{5, 20, 1200}
	for scale in scales {
		for width in widths {
			g: Rig
			if !rig_open(t, &g) {continue}
			term.session_insert_text(&g.s, "x")
			req, st, _ := term.session_submit(&g.s, 2)
			if testing.expect_value(t, st, term.Submit_Status.Dispatched) {
				img, ok := render(t, &g, width, LH, scale)
				testing.expect(t, ok)
				found := false
				for key in g.v.labels {
					if strings.has_prefix(key, "running…\x00") {found = true}
				}
				testing.expect_value(t, found, width == 1200)
				if ok {
					ink := narrow_header_ink(img, scale)
					accent := count(img, parity_narrow_header_box(img, scale), narrow_accent_px)
					fmt.printf("narrow_header running scale=%v width=%v ink=%d accent=%d\n", scale, width, ink, accent)
					if width == 1200 {
						testing.expectf(t, accent > int(4 * scale), "running accent pixels=%d scale=%v", accent, scale)
						testing.expect(t, narrow_status_drawn(&g.v, "running…"), "running label drawn")
					} else {
						testing.expect_value(t, ink, 0)
						testing.expect_value(t, accent, 0)
					}
				}
				term.request_destroy(&req)
			}
			rig_close(t, &g)
		}
	}
}

// A running status can consume the entire header. A fresh cache makes an
// unexpected label allocation observable; a wide frame proves both labels
// are requested when space is available.
@(test)
parity_header_only_builds_labels_with_space :: proc(t: ^testing.T) {
	widths := [2]f64{20, 1200}
	scales := [2]f64{1, 2}
	for scale in scales {
		for width in widths {
			g: Rig
			if !rig_open(t, &g) {continue}
			term.session_insert_text(&g.s, "x")
			req, st, _ := term.session_submit(&g.s, 2)
			if testing.expect_value(t, st, term.Submit_Status.Dispatched) {
				img, ok := render(t, &g, width, LH, scale)
				testing.expect(t, ok)
				mode_found, hint_found := false, false
				mode_w := 0.0
				for key, l in g.v.labels {
					if strings.has_prefix(key, "TERM: ") {mode_found = true; mode_w = l.w}
					if strings.has_prefix(key, HINT_TEXT) {hint_found = true}
				}
				testing.expect_value(t, mode_found, width == 1200)
				testing.expect_value(t, hint_found, width == 1200)
				if ok {
					ink := narrow_header_ink(img, scale)
					fmt.printf("narrow_header labels_with_space scale=%v width=%v ink=%d mode_w=%v\n", scale, width, ink, mode_w)
					if width == 1200 {
						// Mode badge accent ink at the left, hint ink beside it,
						// running status drawn: all as rendered pixels.
						testing.expectf(t, count(img, box_of(PAD, 0, mode_w, HEADER_H, scale), narrow_accent_px) > 5, "mode badge pixels scale=%v mode_w=%v", scale, mode_w)
						testing.expectf(t, ink > 10, "header ink at wide control=%d scale=%v", ink, scale)
						testing.expect(t, narrow_status_drawn(&g.v, "TERM: "), "mode badge drawn")
						testing.expect(t, narrow_status_drawn(&g.v, HINT_TEXT), "hint drawn")
						testing.expect(t, narrow_status_drawn(&g.v, "running…"), "running status drawn")
					} else {
						testing.expect_value(t, ink, 0)
					}
				}
				term.request_destroy(&req)
			}
			rig_close(t, &g)
		}
	}
}
