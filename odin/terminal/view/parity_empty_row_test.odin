#+test
#+build darwin
package terminal_view

import "core:testing"
import window "../../../vendor/gekko/window"

// Empty output rows must be cacheable without a texture or a submitted draw,
// and dropping them must not consume retirement capacity.
@(test)
parity_empty_rows_have_no_draw_or_pin :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = "\n\n") {return}
	defer rig_close(t, &g)
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	empty := 0
	for row in g.v.first ..< g.v.end {
		e, found := g.v.cache[row]
		if !found || len(e.layout.disp) != 0 {continue}
		empty += 1
		testing.expect(t, e.sprite_ok && e.empty_upload && e.sprite.texture == nil)
		for draw in g.v.draws {
			testing.expect(t, draw.sprite != &e.sprite, "empty row submitted a draw")
		}
	}
	if !testing.expect(t, empty >= 2, "fixture must expose two empty rows") {return}
	view_release_rows(&g.v)
	for retired in g.v.retired {
		testing.expect(t, retired.sprite.texture != nil, "empty row consumed a retirement pin")
	}
	view_collect(&g.v, window.Gpu_Snapshot{settled = true})
}
