#+build darwin
#+test
package metalview

// A committed row is reused for as long as its source bytes, line feed, font and size are
// the same, whatever the engine revision.

import "core:slice"
import "core:strings"
import "core:testing"
import "../document"
import "../editor"

@(private = "file")
ROWS :: 60

@(private = "file")
sixty_rows :: proc(t: ^testing.T, h: ^Harness, p: ^Prepare_Params, line: string) -> bool {
	src := strings.repeat(line, ROWS, context.temp_allocator)
	if !harness_init(t, h, src[:len(src) - 1]) {
		return false
	}
	p^ = params_for(320, 3000, 1)
	return true
}

@(private = "file")
type_at :: proc(t: ^testing.T, h: ^Harness, row: uint, text: string) {
	at := document.document_line_range(editor.engine_doc(&h.eng), row).from
	applied, err := editor.engine_apply_edit(&h.eng, document.Edit{at, at, text}, document.selection_cursor(at), .Input_Type, true)
	testing.expect(t, applied && err == .None, "edit applies")
}

@(test)
test_cache_one_key_shapes_one_row :: proc(t: ^testing.T) {
	h: Harness
	p: Prepare_Params
	if !sixty_rows(t, &h, &p, "plain row\n") {return}
	defer harness_destroy(&h)
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	testing.expect_value(t, window_count(resident_rows(&h.view)), uint(ROWS))
	before := h.view.stats
	kept := row_entry(&h.view, 10)

	type_at(t, &h, 30, "x")
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	testing.expect_value(t, h.view.stats.shaped - before.shaped, 1)
	testing.expect_value(t, h.view.stats.reused - before.reused, ROWS - 1)
	testing.expect(t, row_entry(&h.view, 10) == kept, "an untouched row keeps its entry")
	testing.expect_value(t, row_line(&h.view, 30).text, "xplain row")
}

@(test)
test_cache_recolored_rows_are_rasterized_not_reshaped :: proc(t: ^testing.T) {
	h: Harness
	p: Prepare_Params
	if !sixty_rows(t, &h, &p, "let a = 1;\n") {return}
	defer harness_destroy(&h)
	if !testing.expect_value(t, syntax_bind(&h.view, "m.rs"), Error.None) {return}
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	testing.expect_value(t, window_count(resident_rows(&h.view)), uint(ROWS))
	before := h.view.stats
	kept := row_entry(&h.view, 20)
	colors := slice.clone(row_runs(&h.view, 20), context.temp_allocator)

	// Opening a comment in the first row changes the colors of every row below it.
	type_at(t, &h, 0, "/*")
	for _ in 0 ..< 4 {
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	}
	testing.expect_value(t, h.view.stats.shaped - before.shaped, 1)
	testing.expect(t, h.view.stats.styled - before.styled >= ROWS - 1, "the rows below are rasterized again")
	testing.expect(t, row_entry(&h.view, 20) == kept, "a recolored row keeps its entry")
	testing.expect(t, !slice.equal(row_runs(&h.view, 20), colors), "its colors changed")
	expect_rows_match_full(t, &h)
}
