#+test
#+build darwin
package terminal_view

import "core:strings"
import "core:testing"

// A wide header must display the button, not merely cache its label.  The
// expected gold is specified independently of the production color constant.
@(test)
parity_header_button_pixels :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		g: Rig
		if !rig_open(t, &g) {continue}
		img, ok := render(t, &g, 1200, LH, scale)
		if ok {
			found := false
			for key in g.v.labels {
				if strings.has_prefix(key, "Hop Jump (f)\x00") {found = true}
			}
			testing.expect(t, found, "wide header creates button label")
			gold, dark := 0, 0
			// Search the button's independently specified right-hand region.
			for y in 0 ..< int(32 * scale) {
				for x in int(1080 * scale) ..< img.w {
					p := pixel(img, x, y)
					if abs(p[0] - 235) <= 3 && abs(p[1] - 203) <= 3 && abs(p[2] - 139) <= 3 {
						gold += 1
					}
					// Dark ink must occur inside the gold sprite, away from its
					// edges so the header background cannot satisfy this check.
					if x > int(1100 * scale) && x < int(1178 * scale) &&
					   y > int(8 * scale) && y < int(24 * scale) &&
					   p[0] < 100 && p[1] < 100 && p[2] < 100 {
						// Require gold on both sides to exclude the sprite edge.
						left, right := false, false
						for dx in 1 ..= int(4 * scale) {
							l, r := pixel(img, x - dx, y), pixel(img, x + dx, y)
							if abs(l[0] - 235) <= 3 && abs(l[1] - 203) <= 3 && abs(l[2] - 139) <= 3 {left = true}
							if abs(r[0] - 235) <= 3 && abs(r[1] - 203) <= 3 && abs(r[2] - 139) <= 3 {right = true}
						}
						if left && right {dark += 1}
					}
				}
			}
			testing.expectf(t, gold > int(100 * scale * scale), "button gold pixels at scale %v: %d", scale, gold)
			testing.expectf(t, dark > int(5 * scale * scale), "button dark text pixels at scale %v: %d", scale, dark)
		}
		rig_close(t, &g)
		// A fresh narrow frame cannot show any of the button's gold sprite.
		if !rig_open(t, &g) {continue}
		img, ok = render(t, &g, 100, LH, scale)
		if ok {
			gold := 0
			for y in 0 ..< int(32 * scale) {
				for x in 0 ..< img.w {
					p := pixel(img, x, y)
					if abs(p[0] - 235) <= 3 && abs(p[1] - 203) <= 3 && abs(p[2] - 139) <= 3 {gold += 1}
				}
			}
			testing.expect_value(t, gold, 0)
		}
		rig_close(t, &g)
	}
}
