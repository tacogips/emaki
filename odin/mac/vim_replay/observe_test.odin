#+build darwin
#+test
package main

// The observer reads the live history only: a front eviction leaves dead slots behind.

import "core:slice"
import "core:testing"
import "../../document"
import "../../editor"

@(test)
observer_reads_the_live_history :: proc(t: ^testing.T) {
	// lifetime: this test owns the state; cleanup releases the engine and its history.
	s: State
	if !testing.expect(t, apply_init(&s, Action{op = "init", iln = 3, iv = true})) {return}
	defer cleanup(&s)
	h := editor.engine_history(&s.eng)
	if !testing.expect_value(t, editor.engine_set_doc(&s.eng, "a"), editor.Error.None) {return}
	editor.engine_set_selection(&s.eng, {1, 1})
	h.budget = 5 * 129
	for _ in 0 ..< 6 {
		ok, err := editor.engine_insert_text(&s.eng, "x")
		if !testing.expect(t, ok && err == .None) {return}
	}	o := observe(&s, context.temp_allocator)
	testing.expectf(t, slice.equal(o.us, []int{6, 5, 4, 3, 2}), "undo lengths %v", o.us)
	testing.expect_value(t, len(o.rs), 0)

	for _ in 0 ..< 4 {
		found, err := editor.engine_undo(&s.eng)
		testing.expect(t, found && err == .None)
	}
	h.budget = 3 * 129 + 25
	ok, err := editor.engine_apply_edit(&s.eng, {0, 0, "z"}, {}, .Programmatic, false)
	if !testing.expect(t, ok && err == .None) {return}
	testing.expect(t, h.undone_head > 0, "the redo stack must hold a dead slot")
	o = observe(&s, context.temp_allocator)
	testing.expectf(t, len(o.us) == 0, "undo lengths %v", o.us)
	// entries 2, 3, 4 remain (after lengths 4, 5, 6), the next redo first
	testing.expectf(t, slice.equal(o.rs, []int{4, 5, 6}), "redo lengths %v", o.rs)

	// A compact clone is observed the same way.
	compact: document.Edit_History
	if !testing.expect_value(t, document.edit_history_clone(&compact, h), document.Error.None) {return}
	original := h^
	h^ = compact
	c := observe(&s, context.temp_allocator)
	h^ = original
	document.edit_history_destroy(&compact)
	testing.expect(t, slice.equal(o.us, c.us) && slice.equal(o.rs, c.rs), "the compact clone is observed differently")
}
