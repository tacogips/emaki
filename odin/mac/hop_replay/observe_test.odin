#+build darwin
#+test
package main

// The observer counts the live history only: a front eviction leaves dead slots behind.

import "core:testing"
import "../../document"
import "../../editor"

@(test)
observer_counts_the_live_history :: proc(t: ^testing.T) {
	// lifetime: this test owns the state; cleanup releases the engine, the view and the fixture.
	s := new(State)
	defer free(s)
	if !testing.expect(t, apply_init(s, Action{op = "init", in_n = 1, in_m = 0})) {return}
	defer cleanup(s)
	h := editor.engine_history(&s.eng)
	if !testing.expect_value(t, editor.engine_set_doc(&s.eng, "a"), editor.Error.None) {return}
	editor.engine_set_selection(&s.eng, {1, 1})
	h.budget = 5 * 129
	for _ in 0 ..< 6 {
		ok, err := editor.engine_insert_text(&s.eng, "x")
		if !testing.expect(t, ok && err == .None) {return}
	}	testing.expect(t, h.done_head > 0, "the undo stack must hold a dead slot")
	testing.expect_value(t, observe(s, context.temp_allocator).hist, 5)

	compact: document.Edit_History
	if !testing.expect_value(t, document.edit_history_clone(&compact, h), document.Error.None) {return}
	original := h^
	h^ = compact
	testing.expect_value(t, observe(s, context.temp_allocator).hist, 5)
	h^ = original
	document.edit_history_destroy(&compact)
}
