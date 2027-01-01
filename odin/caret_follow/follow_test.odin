#+test
package emaki_caret_follow

import "core:math"
import "core:testing"
import ime "../gekko/ime"

@(test)
step_table :: proc(t: ^testing.T) {
	old: Anchors = {{1, 0, 0, 1}, {2, 0, 0, 1}}
	for valid in ([]bool{false, true}) {
		for at in ([]Anchors{old, {{1, 0, 0, 1}, {3, 0, 0, 1}}}) {
			for look in Look {
				f := Follow{seen = old, valid = valid}
				tell := look == .Marked && (!valid || at != old)
				testing.expect(t, step(&f, look, at) == tell, "only a new marked rectangle is told")
				testing.expect_value(t, f.valid, tell || (valid && look != .Unmarked))
				testing.expect_value(t, f.seen, at if tell else old)
			}
		}
	}
}

@(test)
clamp_grid :: proc(t: ^testing.T) {
	for a in -4..=8 {
		for n in 0..=4 {
			for p in 0..=3 {
				for m in 0..=4 {
					r, ok := clamp_visible({f64(a), f64(a), f64(n), f64(n)}, {f64(p), f64(p), f64(m), f64(m)})
					testing.expect_value(t, ok, m > 0)
					if !ok {continue}
					testing.expect(t, r.x >= f64(p) && r.x + r.w <= f64(p + m))
					testing.expect(t, r.x == r.y && r.w == r.h)
					if n == 0 && p <= a && a <= p + m {
						testing.expect(t, r.x == f64(a) && r.w == 0)
						continue
					}
					common := 0
					for cell in p ..< (p+m) {
						if a <= cell && cell < a + n {common += 1}
					}
					if common != 0 {
						testing.expect_value(t, r.w, f64(common))
						for cell in p ..< (p+m) {
							testing.expect_value(t, r.x <= f64(cell) && f64(cell) < r.x + r.w, a <= cell && cell < a + n)
						}
					} else {
						testing.expect_value(t, r.w, 1.0)
						distance := max(f64(a) - (r.x + r.w), r.x - f64(a+n), 0)
						for point in p ..= (p+m) {
							testing.expect(t, distance <= f64(max(a - point, point - (a+n), 0)))
						}
					}
				}
			}
		}
	}
	for invalid in ([]f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}) {
		for r in ([]ime.Rect{{invalid, 0, 1, 1}, {0, invalid, 1, 1}, {0, 0, invalid, 1}, {0, 0, 1, invalid}}) {
			_, input_ok := clamp_visible(r, {0, 0, 1, 1})
			_, clip_ok := clamp_visible({0, 0, 1, 1}, r)
			testing.expect(t, !input_ok && !clip_ok)
		}
	}
}
