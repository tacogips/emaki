#+build darwin
#+test
package metalview

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "../editor"
import "../document"
import hl "../highlight"

@(test)
test_refinement_budget_for_a_cold_jump :: proc(t: ^testing.T) {
	h: Harness
	source := strings.concatenate({rust_rows(120_000), "/*\n", rust_rows(80_000)}, context.temp_allocator)
	if !harness_init(t, &h, source) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "big.rs"), Error.None)
	editor.engine_scroll_to(&h.eng, f32(199_941) * 20)
	p := params_for(280, 1200, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	if !testing.expect(t, refinement_pending(&h.view)) {return}
	start := time.tick_now()
	worst: time.Duration
	ticks := 0
	for refinement_pending(&h.view) && ticks < 120 {
		tick := time.tick_now()
		pending, err := refine(&h.view, 4 * time.Millisecond)
		testing.expect_value(t, err, Error.None)
		worst = max(worst, time.tick_since(tick))
		ticks += 1
		if !pending {
			testing.expect_value(t, prepare(&h.view, p), Error.None)
		}
	}
	fmt.printf("cold jump: %d catchups, %d reused frames, %d passes, %v active, %v max pass\n",
		h.view.syntax.stats.catchups, h.view.syntax.stats.reused_frames, ticks, time.tick_since(start), worst)
	testing.expect(t, !refinement_pending(&h.view))
	testing.expect(t, h.view.syntax.stats.reused_frames <= 2, "no intermediate redraws")
	row := row_entry(&h.view, 199_941)
	cm, _ := palette_color(hl.TAG_COMMENT)
	if testing.expect_value(t, len(row.raster.runs), 1) {
		testing.expect_value(t, row.raster.runs[0].rgba, cm)
	}
}

@(test)
test_refine_waits_for_a_new_demand_after_an_edit :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, rust_rows(9000)) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "big.rs"), Error.None)
	p := params_for(240, 100, 1)
	editor.engine_scroll_to(&h.eng, f32(8000) * 20)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	if !testing.expect(t, refinement_pending(&h.view)) {return}

	syntax_hold_progress(&h.view)
	pending, err := refine(&h.view, time.Millisecond)
	testing.expect(t, pending && err == .None)
	testing.expect_value(t, h.view.syntax.stats.catchups, 0)
	testing.expect_value(t, prepare(&h.view, p), Error.None)

	applied, edit_err := editor.engine_apply_edit(&h.eng, document.Edit{0, 0, "/*"}, document.selection_cursor(0), .Input_Type, true)
	if !testing.expect(t, applied && edit_err == .None) {return}
	pending, err = refine(&h.view, time.Millisecond)
	testing.expect(t, !pending && err == .None)
	testing.expect_value(t, h.view.syntax.stats.catchups, 0)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, h.view.syntax.commit.revision, h.eng.revision)
}
