#+build darwin
package render_consumer

// A badge whose edges fall between device pixels. The outer edges snap to floor(v*scale + 0.5),
// so the first border column is fully painted and the pixel outside it is untouched backdrop.

import "core:testing"
import bv "../.."
import bi "../../interaction"

check_panel_edges :: proc(t: ^testing.T, f: ^Fixture, e: ^Env) {
	ctrls := [1]bv.Standalone{{kind = .Badge, rect = {20.3, 40, 60, 24}, tone = .Positive}}
	img, ok := render_env(t, f, e, ctrls[:])
	if !ok {
		return
	}
	// 20.3 -> 20 and 80.3 -> 80 at 1x; 40.6 -> 41 and 160.6 -> 161 at 2x.
	x0, x1 := 20, 80
	if e.scale == 2 {x0, x1 = 41, 161}
	y := 52 * e.scale
	fill := over(e.bd, bi.with_opacity(e.th.positive, 0.16))
	edge := over(fill, bi.with_opacity(e.th.positive, 0.38))
	testing.expect(t, !near(edge, fill, 8) && !near(fill, e.bd, 4), "oracle separates the three colours")
	at :: proc(img: Image, x, y: int) -> [3]int {
		i := 4 * (y * img.w + x)
		return {int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
	}
	Probe :: struct {
		x:    int,
		want: [3]int,
	}
	probes := [6]Probe{{x0 - 1, e.bd}, {x0, edge}, {x0 + 1 + e.scale, fill}, {x1 - 2 - e.scale, fill}, {x1 - 1, edge}, {x1, e.bd}}
	for p in probes {
		got := at(img, p.x, y)
		testing.expectf(t, near(got, p.want, 3), "x%d column %d: got %v want %v", e.scale, p.x, got, p.want)
	}
}

@(test)
test_panel_edges_fill_whole_device_pixels :: proc(t: ^testing.T) {
	each_env(t, check_panel_edges)
}
