#+test
#+build darwin
package terminal_view

import "core:fmt"
import "core:testing"
import term ".."
import gm "../../../vendor/gekko/gpu"

@(private)
run_membership :: proc(t: ^testing.T, width, a, b: int) {
	origin :: 17
	left, right := rebase_run(a, b, origin, origin+width)
	flags: [5]u8
	for x, i in ([5]int{0, 1, width-1, width, width+1}) {
		inside := left <= x && x < right
		testing.expect(t, inside == (x < width && a <= origin+x && origin+x < b))
		flags[i] = '1' if inside else '0'
	}
	if #config(STRIP_VECTORS, false) {
		fmt.printfln("strip rebase %d %d %d %s", width, a, b, string(flags[:]))
	}
}

@(private)
geometry_vectors :: proc(t: ^testing.T) {
	s: term.Session
	if !testing.expect(t, term.session_init(&s, term.Config{cwd = "/"}) == .None) {return}
	defer term.session_destroy(&s)
	v: View
	if !testing.expect(t, view_init(&v, &s)) {return}
	defer view_destroy(&v)
	if !testing.expect(t, view_measure(&v)) {return}
	view_sync(&v)
	total := f64(view_rows(&v))*v.row_h
	for limit in ([3]int{0, 1, 7}) {
		for saved in ([5]int{0, 1, max(0, limit-1), limit, limit+1}) {
			testing.expect(t, view_resize(&v, {scale = 1}))
			v.scroll_y, v.follow = f64(saved), .Anchor
			testing.expect(t, view_resize(&v, {scale = 2}))
			testing.expect_value(t, v.scroll_y, f64(saved))
			h := HEADER_H + 2*PAD + total - f64(limit)
			testing.expect(t, view_resize(&v, {width = 400, height = h, scale = 2}))
			testing.expect_value(t, v.scroll_y, f64(min(saved, limit)))
			if #config(STRIP_VECTORS, false) {
				fmt.printfln("strip restore %d %d %d", limit, saved, int(v.scroll_y))
			}
		}
	}
	for width in ([7]int{1, 4095, 4096, 4097, 262143, 262144, 262145}) {
		origin :: 17
		hi := origin+width
		for a in ([4]int{0, origin-1, origin, hi-1}) {
			for b in hi..=hi+1 {run_membership(t, width, a, b)}
		}
		run_membership(t, width, 0, origin+1)
		run_membership(t, width, 0, max(origin+1, hi-1))
	}
	for scale in 1..=2 {
		for l in ([3]int{0, 1, 37}) {
			for width in ([7]int{0, 1, 4095, 4096, 4097, 8191, 8192}) {
				r := l+width
				k := f64(scale)
				target := Strip_Coverage{
					content = {f64(l)/k, 0, f64(width)/k, 1},
					size = {9000/k, 1}, pixels = {9000, scale},
				}
				mid := strip_end(l, r)
				flags := [8]u8{'-', '-', '-', '-', '-', '-', '-', '-'}
				for a, i in ([2]int{l, mid}) {
					b := strip_end(a, r)
					if a == b {continue}
					q := gm.Quad{bounds = {0, 0, 9000/k, 1}, clip = strip_clip(target, a, b), rgba = {1,1,1,1}}
					box, visible := gm.quad_pixel_box(q, 9000/k, 1, 9000, scale)
					testing.expect(t, visible && box.left == a && box.right == b)
					for x, j in ([8]int{0, l, max(0, mid-1), mid, mid+1, max(0, r-1), r, r+1}) {
						if box.left <= x && x < box.right {
							testing.expect(t, flags[j] == '-')
							flags[j] = 'L' if i == 0 else 'R'
						}
					}
				}
				if #config(STRIP_VECTORS, false) {
					fmt.printfln("strip partition %d %d %d %s", scale, l, width, string(flags[:]))
				}
			}
		}
	}
}
