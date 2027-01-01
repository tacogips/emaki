#+build darwin
#+test
package rich_paint

import "core:log"
import "core:math"
import "core:testing"
import cm "../rich_commands"
import rl "../rich_layout"
import ty "../typography"

@(test)
fractional_scroll_rasters :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	editor: cm.Rich_Commands
	body :: "The quick brown fox jumps over the lazy dog, 12345. Pack my box with five dozen liquor jugs."
	if !testing.expect_value(tt, cm.init(&editor, body), cm.Error.None) {return}
	defer cm.destroy(&editor)

	font, status := ty.named_font("Helvetica")
	if !testing.expect_value(tt, status, ty.Status.Ok) {return}
	logical := [2]f64{180, 70}
	scale :: 2
	counts: [2][2][2]u64 // run, frame endpoint, {glyph misses, uploads}
	for run in 0 ..< len(counts) {
		painter_trim(&rig.painter)
		rig.painter.stats = {}
		options := rl.Options {
			inputs = {viewport = {0, 0, 180, 70}, wrap_width = 180, wrap = true},
			font = {family = font, size = 16, weight = 400, line_height = 20},
			foreground = {0, 0, 0, 1},
		}
		if run == 0 {options.inputs.pixel_scale = scale}
		if !testing.expect_value(tt, rl.build_commands(&lay.plan, &lay.work, &editor, options), rl.Error.None) {return}
		if !testing.expect(tt, len(rl.view(&lay.plan).rows) > 1) {return}
		for step in 0 ..= 16 {
			if step > 0 {
				scroll := f32(step) / 8
				if run == 1 {scroll = math.round(scroll * scale) / scale}
				options.inputs.scroll_y = scroll
				rl.invalidate(&lay.plan)
				pending: rl.Pending_Build
				// lifetime: lay.plan owns the retained data until commit or discard.
				defer rl.pending_discard(&pending)
				if !testing.expect_value(tt, rl.stage_refreshed_commands(&pending, &lay.plan, lay.plan.revision, &lay.work, &editor, options), rl.Error.None) ||
				   !testing.expect_value(tt, rl.pending_commit(&pending, &lay.plan), rl.Error.None) {return}
			}
			view := rl.view(&lay.plan)
			_, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, default_params(view, logical)}})
			if !ok {return}
			if step == 0 || step == 16 {
				stats := painter_stats(&rig.painter)
				counts[run][step / 16] = {stats.glyph_misses, stats.uploads}
			}
		}
	}
	log.infof("scroll raster counts (misses, uploads), frame 0 and 16: A=%v B=%v", counts[0], counts[1])
	testing.expect(tt, counts[1][0][0] > 0 && counts[1][0][1] > 0)
	testing.expect_value(tt, counts[0], counts[1])
}
