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
	document.history_destroy(h)
	document.history_init(h, 500)
	text := "abcdefghijklmnopqrstuvwxyz"
	for i in 0 ..< 6 {
		e: document.History_Entry
		if !testing.expect_value(t, document.entry_init_with_bytes(&e, text[:i + 1], text[:i + 10], {}, {}, 100), document.Error.None) {return}
		if !testing.expect_value(t, document.history_push(h, &e), document.Error.None) {document.entry_destroy(&e); return}
	}
	testing.expect(t, h.done_head > 0, "the undo stack must hold a dead slot")
	testing.expect_value(t, observe(s, context.temp_allocator).hist, 5)

	compact: document.History
	if !testing.expect_value(t, document.history_clone(&compact, h), document.Error.None) {return}
	original := h^
	h^ = compact
	testing.expect_value(t, observe(s, context.temp_allocator).hist, 5)
	h^ = original
	document.history_destroy(&compact)
}
