#+build darwin
#+test
package emaki_workspace_host

import "core:testing"
import page "../page"
import strip "../strip"

scans_test_page_count :: proc(state: rawptr) -> u32 {return (^u32)(state)^}

// A Scans pane needs a borrowed source with at least one page. A refusal takes
// no ownership, so the same workspace accepts the corrected configuration.
@(test)
scans_pane_requires_a_nonempty_source :: proc(t: ^testing.T) {
	specs := [?]Pane_Spec{{kind = .Scans, title = "Scans", width = strip.proportion(1, 2)}}
	count: u32
	table := page.Page_Source_Table{page_count = scans_test_page_count}
	cfg := Config{scans = {state = &count, table = &table}}
	ws: Workspace
	testing.expect_value(t, init(&ws, {}, specs[:]), Error.Invalid)
	testing.expect_value(t, init(&ws, cfg, specs[:]), Error.Invalid)
	testing.expect(t, !ws.modal_ok && ws.nboxes == 0)
	count = 2
	if !testing.expect_value(t, init(&ws, cfg, specs[:]), Error.None) {return}
	testing.expect(t, ws.nboxes == 1 && ws.boxes[0].kind == .Scans)
	testing.expect_value(t, destroy(&ws), Error.None)
}
